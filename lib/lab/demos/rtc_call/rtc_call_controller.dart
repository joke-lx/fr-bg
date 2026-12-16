// RTC 视频通话 Demo —— 通话控制器。
//
// 职责：媒体获取、信令编排（join/offer/answer/candidate）、PeerConnection 生命周期、
// 以及给 UI 用的可监听状态。协议与 dev_ctr_hello 的 rtc/v1 后端对齐：
//   · 首帧必须是 {type:'join', from:peerId}，服务端把 from 当作 peer id
//   · offer 由先建房的一方在收到 peer_joined 后发出（对端角色被动回 answer）
//   · candidate 走广播（to 为空），服务端转发给房间内其他 peer
// ICE 配置来源（双方必须有 STUN/TURN，否则跨 NAT 打不通）：
//   · 房主：createRoom 响应里的 ice_servers（STUN + TURN）
//   · 访客：offer 帧搭载的同一份配置（candidate map 原样转发，见 _sendOffer）
//   · 都拿不到时：内置 STUN-only 兜底（_kFallbackIceServers）
//
// 设计取舍（MVP）：页面级生命周期 —— 离开页面即挂断，不做后台保活。
// 若后续要「离开页面通话不断」，应把本控制器接到 demoSessionHost（scope=session）。

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import 'rtc_call_api.dart';
import 'rtc_call_models.dart';
import 'rtc_call_signaling.dart';

/// 本地日志最多保留的条数（长通话不无限涨）。
const int _kMaxLogEntries = 200;

/// 兜底 ICE 配置：只含 STUN（纯地址，不含凭据，可安全内置）。
///
/// 正常路径下双方都能拿到后端下发的完整配置（STUN + TURN，含凭据）：
/// 房主在 createRoom 响应里直接拿到；访客从 offer 帧里拿到房主转达的
/// 同一份配置（dev_ctr_hello 的 SignalingMessage 只原样转发 `candidate`
/// 这个 map 字段，所以用它搭载 `ice_servers`；后端 GET /rooms/{code}
/// 目前不下发 ice_servers，等后端补齐后应优先改为 join 时直取）。
/// 只有对端不转达配置（旧版本 / 测试页）时才落到这里的 STUN 兜底，
/// 此时跨对称 NAT 仍可能失败，但同 NAT 直连与常见 NAT 场景可用。
const List<RtcIceServerConfig> _kFallbackIceServers = [
  RtcIceServerConfig(urls: 'stun:47.110.80.47:3478'),
];

class RtcCallController extends ChangeNotifier {
  RtcCallController({RtcCallApi? api}) : _api = api ?? RtcCallApi();

  final RtcCallApi _api;

  /// 本地预览渲染器（页面用 RTCVideoView 显示）。
  final RTCVideoRenderer localRenderer = RTCVideoRenderer();

  /// 远端画面渲染器。
  final RTCVideoRenderer remoteRenderer = RTCVideoRenderer();

  final List<RtcCallLogEntry> _logs = [];

  RtcCallPhase _phase = RtcCallPhase.idle;
  String? _roomCode;
  String? _errorMessage;
  bool _micOn = true;
  bool _camOn = true;
  bool _remoteJoined = false;
  bool _offerer = false;
  bool _renderersReady = false;
  bool _disposed = false;

  MediaStream? _localStream;
  MediaStream? _remoteStream;
  RTCPeerConnection? _pc;
  RtcCallSignaling? _signaling;
  List<RtcIceServerConfig> _iceServers = const [];
  final List<RTCIceCandidate> _pendingCandidates = [];
  bool _remoteDescriptionSet = false;

  /// 本地 peer id：房主 A、加入方 B（服务端只要求房间内唯一）。
  String _peerId = 'A';

  /// 会话代号：每次开始/挂断自增，异步回调靠它丢弃过期结果。
  int _session = 0;

  // ── UI 读状态 ────────────────────────────────────────────

  RtcCallPhase get phase => _phase;
  String? get roomCode => _roomCode;
  String? get errorMessage => _errorMessage;
  bool get micOn => _micOn;
  bool get camOn => _camOn;
  bool get remoteJoined => _remoteJoined;
  bool get isOfferer => _offerer;
  bool get hasLocalVideo => _localStream != null;
  bool get hasRemoteVideo => _remoteStream != null;
  List<RtcCallLogEntry> get logs => List.unmodifiable(_logs);

  /// 是否处于「通话界面」（而不是初始的建房/加入界面）。
  bool get inCall => switch (_phase) {
        RtcCallPhase.creating ||
        RtcCallPhase.joining ||
        RtcCallPhase.waitingPeer ||
        RtcCallPhase.connecting ||
        RtcCallPhase.connected =>
          true,
        RtcCallPhase.idle || RtcCallPhase.ended || RtcCallPhase.failed => false,
      };

  // ── 入口 ────────────────────────────────────────────────

  /// 创建房间并作为 offerer 等待对方。
  Future<void> startAsHost() => _start(isOfferer: true);

  /// 输入房间号作为 callee 加入。
  Future<void> joinAsGuest(String roomCode) async {
    final code = roomCode.trim().toUpperCase();
    if (!RegExp(r'^[A-Z0-9]{8}$').hasMatch(code)) {
      _fail('房间号应为 8 位字母或数字');
      return;
    }
    await _start(isOfferer: false, code: code);
  }

  Future<void> _start({required bool isOfferer, String? code}) async {
    await _teardownSession();
    _session++;
    final session = _session;
    _errorMessage = null;
    _remoteJoined = false;
    _offerer = isOfferer;
    _peerId = isOfferer ? 'A' : 'B';
    _micOn = true;
    _camOn = true;
    _iceServers = const [];
    _logs.clear();

    await _ensureRenderers();
    if (!_alive(session)) return;

    if (isOfferer) {
      _phase = RtcCallPhase.creating;
      _log('正在申请房间…');
      _notify();
      try {
        final room = await _api.createRoom();
        if (!_alive(session)) return;
        _roomCode = room.code;
        _iceServers = room.iceServers;
        _log(
          '房间已创建：${room.code}（ICE ${room.iceServers.length} 条）',
          RtcCallLogLevel.ok,
        );
      } on RtcCallApiException catch (e) {
        if (_alive(session)) _fail(e.message);
        return;
      }
    } else {
      _roomCode = code;
      _log('加入房间：$code');
      _notify();
    }

    final mediaReady = await _prepareMedia();
    if (!_alive(session)) return;
    if (!mediaReady) {
      _fail('无法访问摄像头或麦克风，请检查系统权限后重试');
      return;
    }

    _phase = RtcCallPhase.joining;
    _notify();
    await _connectSignaling(session);
  }

  // ── 媒体 ────────────────────────────────────────────────

  Future<void> _ensureRenderers() async {
    if (_renderersReady || _disposed) return;
    await localRenderer.initialize();
    await remoteRenderer.initialize();
    _renderersReady = true;
  }

  Future<bool> _prepareMedia() async {
    try {
      final stream = await navigator.mediaDevices.getUserMedia({
        'audio': true,
        'video': {
          'mandatory': <String, dynamic>{},
          'facingMode': 'user',
        },
      });
      if (_disposed) {
        await stream.dispose();
        return false;
      }
      _localStream = stream;
      localRenderer.srcObject = stream;
      _log('摄像头与麦克风已就绪', RtcCallLogLevel.ok);
      _notify();
      return true;
    } on Object catch (e) {
      _log('获取媒体失败：$e', RtcCallLogLevel.error);
      return false;
    }
  }

  void toggleMic() {
    _micOn = !_micOn;
    final tracks = _localStream?.getAudioTracks() ?? const <MediaStreamTrack>[];
    for (final track in tracks) {
      track.enabled = _micOn;
    }
    _log(_micOn ? '麦克风已打开' : '麦克风已静音', RtcCallLogLevel.info);
    _notify();
  }

  void toggleCamera() {
    _camOn = !_camOn;
    final tracks = _localStream?.getVideoTracks() ?? const <MediaStreamTrack>[];
    for (final track in tracks) {
      track.enabled = _camOn;
    }
    _log(_camOn ? '摄像头已打开' : '摄像头已关闭', RtcCallLogLevel.info);
    _notify();
  }

  // ── 信令 ────────────────────────────────────────────────

  Future<void> _connectSignaling(int session) async {
    final code = _roomCode;
    if (code == null) {
      _fail('房间号缺失');
      return;
    }
    final signaling = RtcCallSignaling(_api.signalingUri(code));
    _signaling = signaling;
    _log('信令地址：${signaling.uri}');
    signaling.onError = (error) {
      if (_alive(session)) _log('信令错误：$error', RtcCallLogLevel.warn);
    };
    signaling.onClosed = (closeCode) {
      if (!_alive(session)) return;
      _log('信令已断开（code=$closeCode）', RtcCallLogLevel.warn);
      if (_phase == RtcCallPhase.connected ||
          _phase == RtcCallPhase.connecting ||
          _phase == RtcCallPhase.waitingPeer ||
          _phase == RtcCallPhase.joining) {
        _fail('信令连接已断开');
      }
    };
    signaling.messages.listen((message) {
      if (_alive(session)) unawaited(_handleMessage(message));
    });

    try {
      await signaling.connect(_peerId);
    } on Object catch (e) {
      if (!_alive(session)) return;
      _fail(_describeConnectError(e));
      return;
    }
    if (!_alive(session)) return;
    _phase = RtcCallPhase.waitingPeer;
    _remoteJoined = false;
    _notify();
    _log('信令已连接，等待对方…', RtcCallLogLevel.ok);
  }

  String _describeConnectError(Object error) {
    final text = error.toString();
    if (text.contains('404')) return '房间不存在：${_roomCode ?? ''}';
    if (text.contains('423')) return '房间已满（只支持一对一）';
    return '信令连接失败：$error';
  }

  Future<void> _handleMessage(RtcCallMessage message) async {
    switch (message.type) {
      case 'peer_joined':
        _remoteJoined = true;
        _log('对方已加入房间', RtcCallLogLevel.ok);
        _notify();
        if (_offerer) await _sendOffer();
        break;
      case 'offer':
        await _handleOffer(message);
        break;
      case 'answer':
        await _handleAnswer(message);
        break;
      case 'candidate':
        await _handleRemoteCandidate(message);
        break;
      case 'peer_left':
        await _handlePeerLeft();
        break;
      case 'error':
        _log(
          '信令错误：${message.reason ?? 'unknown'}',
          RtcCallLogLevel.error,
        );
        _notify();
        break;
      default:
        _log('忽略信令帧：${message.type}', RtcCallLogLevel.warn);
    }
  }

  Future<void> _sendOffer() async {
    try {
      final pc = await _ensurePeerConnection();
      if (pc == null) return;
      final offer = await pc.createOffer();
      await pc.setLocalDescription(offer);
      // 把后端下发的 ICE 配置搭载在 offer 帧上转达给访客：
      // 服务端 SignalingMessage 只保留 type/from/to/sdp/candidate/reason，
      // `candidate` 是 map[string]any，原样转发，正好用来携带 ice_servers。
      // 没有这一步，访客拿不到 STUN/TURN 配置，跨 NAT 必然 ICE 失败。
      _signaling?.send(
        RtcCallMessage(
          type: 'offer',
          from: _peerId,
          sdp: offer.sdp,
          candidate: _iceConfigPayload(),
        ),
      );
      _phase = RtcCallPhase.connecting;
      _log('已发送 Offer', RtcCallLogLevel.ok);
      _notify();
    } on Object catch (e) {
      _fail('发送 Offer 失败：$e');
    }
  }

  /// offer 帧搭载的 ICE 配置（服务端会原样转发这个 map）。
  Map<String, dynamic> _iceConfigPayload() => <String, dynamic>{
        'ice_servers': _iceServers.map((server) => server.toMap()).toList(),
      };

  /// 从 offer 帧里取对方转达的 ICE 配置（访客侧）。
  void _adoptRelayedIceConfig(RtcCallMessage message) {
    final raw = message.candidate?['ice_servers'];
    if (raw is! List) return;
    final servers = raw
        .whereType<Map>()
        .map((m) => RtcIceServerConfig.fromJson(m.cast<String, dynamic>()))
        .where((server) => server.urls.isNotEmpty)
        .toList();
    if (servers.isEmpty) return;
    _iceServers = servers;
    _log('已采用对方转达的 ICE 配置（${servers.length} 条）', RtcCallLogLevel.ok);
  }

  Future<void> _handleOffer(RtcCallMessage message) async {
    final sdp = message.sdp;
    if (sdp == null || sdp.isEmpty) return;
    try {
      // 必须在创建 PeerConnection 之前拿到 ICE 配置，否则一上来就是空配置。
      _adoptRelayedIceConfig(message);
      final pc = await _ensurePeerConnection();
      if (pc == null) return;
      await pc.setRemoteDescription(RTCSessionDescription(sdp, 'offer'));
      _remoteDescriptionSet = true;
      await _flushPendingCandidates();
      final answer = await pc.createAnswer();
      await pc.setLocalDescription(answer);
      _signaling?.send(
        RtcCallMessage(type: 'answer', from: _peerId, sdp: answer.sdp),
      );
      _phase = RtcCallPhase.connecting;
      _log('已回复 Answer', RtcCallLogLevel.ok);
      _notify();
    } on Object catch (e) {
      _fail('处理 Offer 失败：$e');
    }
  }

  Future<void> _handleAnswer(RtcCallMessage message) async {
    final sdp = message.sdp;
    if (sdp == null || sdp.isEmpty) return;
    final pc = _pc;
    if (pc == null) return;
    try {
      await pc.setRemoteDescription(RTCSessionDescription(sdp, 'answer'));
      _remoteDescriptionSet = true;
      await _flushPendingCandidates();
      _phase = RtcCallPhase.connecting;
      _log('已设置远端描述（answer）', RtcCallLogLevel.ok);
      _notify();
    } on Object catch (e) {
      _fail('处理 Answer 失败：$e');
    }
  }

  Future<void> _handleRemoteCandidate(RtcCallMessage message) async {
    final raw = message.candidate;
    if (raw == null) return;
    final index = raw['sdpMLineIndex'];
    final candidate = RTCIceCandidate(
      raw['candidate'] as String?,
      raw['sdpMid'] as String?,
      index is num ? index.toInt() : null,
    );
    final pc = _pc;
    if (pc == null || !_remoteDescriptionSet) {
      // 早到的 candidate 先缓冲：远端描述未设置时 addCandidate 会失败。
      _pendingCandidates.add(candidate);
      return;
    }
    try {
      await pc.addCandidate(candidate);
    } on Object catch (e) {
      _log('添加 ICE candidate 失败：$e', RtcCallLogLevel.warn);
    }
  }

  Future<void> _flushPendingCandidates() async {
    final pc = _pc;
    if (pc == null) return;
    final pending = List<RTCIceCandidate>.from(_pendingCandidates);
    _pendingCandidates.clear();
    for (final candidate in pending) {
      try {
        await pc.addCandidate(candidate);
      } on Object catch (e) {
        _log('回放缓冲 candidate 失败：$e', RtcCallLogLevel.warn);
      }
    }
    if (pending.isNotEmpty) {
      _log('已回放 ${pending.length} 条缓冲 candidate', RtcCallLogLevel.info);
    }
  }

  Future<void> _handlePeerLeft() async {
    _remoteJoined = false;
    await _closePeerConnection();
    _phase = RtcCallPhase.waitingPeer;
    _log('对方已离开，等待重新加入…', RtcCallLogLevel.warn);
    _notify();
  }

  // ── PeerConnection ──────────────────────────────────────

  Future<RTCPeerConnection?> _ensurePeerConnection() async {
    final existing = _pc;
    if (existing != null) return existing;

    // 空配置绝不直连裸建：至少要有 STUN，否则连自己的公网映射都拿不到。
    if (_iceServers.isEmpty) {
      _iceServers = _kFallbackIceServers;
      _log('未拿到后端 ICE 配置，使用内置 STUN 兜底', RtcCallLogLevel.warn);
    }
    final pc = await createPeerConnection({
      'iceServers': _iceServers.map((server) => server.toMap()).toList(),
      'sdpSemantics': 'unified-plan',
    });
    _pc = pc;

    pc.onIceCandidate = (candidate) {
      final value = candidate.candidate;
      if (value == null || value.isEmpty) return;
      _signaling?.send(
        RtcCallMessage(
          type: 'candidate',
          from: _peerId,
          candidate: {
            'candidate': value,
            'sdpMid': candidate.sdpMid,
            'sdpMLineIndex': candidate.sdpMLineIndex,
          },
        ),
      );
    };

    pc.onTrack = (event) {
      if (event.streams.isEmpty) return;
      final stream = event.streams.first;
      _remoteStream = stream;
      if (_renderersReady && !_disposed) {
        remoteRenderer.srcObject = stream;
      }
      _log('已收到远端媒体流', RtcCallLogLevel.ok);
      _notify();
    };

    pc.onConnectionState = (state) {
      _log('连接状态：${_connectionStateLabel(state)}');
      switch (state) {
        case RTCPeerConnectionState.RTCPeerConnectionStateConnecting:
          _phase = RtcCallPhase.connecting;
          _notify();
          break;
        case RTCPeerConnectionState.RTCPeerConnectionStateConnected:
          _phase = RtcCallPhase.connected;
          _notify();
          break;
        case RTCPeerConnectionState.RTCPeerConnectionStateFailed:
          _fail('P2P 连接失败（ICE 未打通，可重试或换网络）');
          break;
        case RTCPeerConnectionState.RTCPeerConnectionStateDisconnected:
          _log('连接暂时中断', RtcCallLogLevel.warn);
          break;
        case RTCPeerConnectionState.RTCPeerConnectionStateNew:
        case RTCPeerConnectionState.RTCPeerConnectionStateClosed:
          break;
      }
    };

    pc.onIceConnectionState = (state) {
      if (state == RTCIceConnectionState.RTCIceConnectionStateConnected ||
          state == RTCIceConnectionState.RTCIceConnectionStateCompleted) {
        _phase = RtcCallPhase.connected;
        _notify();
      } else if (state == RTCIceConnectionState.RTCIceConnectionStateFailed) {
        _log('ICE 失败', RtcCallLogLevel.error);
      }
    };

    final local = _localStream;
    if (local != null) {
      for (final track in local.getTracks()) {
        await pc.addTrack(track, local);
      }
    }
    return pc;
  }

  String _connectionStateLabel(RTCPeerConnectionState state) {
    switch (state) {
      case RTCPeerConnectionState.RTCPeerConnectionStateNew:
        return 'new';
      case RTCPeerConnectionState.RTCPeerConnectionStateConnecting:
        return 'connecting';
      case RTCPeerConnectionState.RTCPeerConnectionStateConnected:
        return 'connected';
      case RTCPeerConnectionState.RTCPeerConnectionStateDisconnected:
        return 'disconnected';
      case RTCPeerConnectionState.RTCPeerConnectionStateFailed:
        return 'failed';
      case RTCPeerConnectionState.RTCPeerConnectionStateClosed:
        return 'closed';
    }
  }

  // ── 挂断 / 清理 ─────────────────────────────────────────

  /// 用户主动挂断：结束本次通话，回到初始界面。
  Future<void> hangup() async {
    if (_phase == RtcCallPhase.idle || _phase == RtcCallPhase.ended) return;
    _session++;
    _log('已挂断', RtcCallLogLevel.warn);
    await _teardownSession();
    if (_disposed) return;
    _phase = RtcCallPhase.ended;
    _remoteJoined = false;
    _notify();
  }

  Future<void> _closePeerConnection() async {
    final pc = _pc;
    _pc = null;
    _pendingCandidates.clear();
    _remoteDescriptionSet = false;
    _remoteStream = null;
    if (_renderersReady && !_disposed) {
      remoteRenderer.srcObject = null;
    }
    if (pc != null) {
      await pc.close();
      await pc.dispose();
    }
  }

  Future<void> _releaseMedia() async {
    final stream = _localStream;
    _localStream = null;
    if (_renderersReady && !_disposed) {
      localRenderer.srcObject = null;
    }
    if (stream != null) {
      for (final track in stream.getTracks()) {
        await track.stop();
      }
      await stream.dispose();
    }
  }

  Future<void> _teardownSession() async {
    final signaling = _signaling;
    _signaling = null;
    await signaling?.close();
    await _closePeerConnection();
    await _releaseMedia();
  }

  void _fail(String message) {
    _errorMessage = message;
    _phase = RtcCallPhase.failed;
    _log(message, RtcCallLogLevel.error);
    unawaited(_teardownSession());
    _notify();
  }

  bool _alive(int session) => !_disposed && session == _session;

  void _log(String text, [RtcCallLogLevel level = RtcCallLogLevel.info]) {
    _logs.add(RtcCallLogEntry(text, level));
    if (_logs.length > _kMaxLogEntries) {
      _logs.removeRange(0, _logs.length - _kMaxLogEntries);
    }
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _session++;
    unawaited(_teardownSession());
    unawaited(_disposeRenderers());
    _api.dispose();
    super.dispose();
  }

  Future<void> _disposeRenderers() async {
    if (!_renderersReady) {
      _renderersReady = false;
      return;
    }
    _renderersReady = false;
    await localRenderer.dispose();
    await remoteRenderer.dispose();
  }
}