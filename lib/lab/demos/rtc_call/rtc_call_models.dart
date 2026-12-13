// RTC 视频通话 Demo —— 纯数据模型与信令消息。
//
// 信令协议与 dev_ctr_hello 的 rtc/v1 后端一致（只读参考 Go 实现）：
//   client → server: {type, from, to?, sdp?, candidate?}
//   server → client: peer_joined / peer_left / error / 转发的 offer/answer/candidate
// type 枚举：join | offer | answer | candidate | leave | bye | error |
//           peer_joined | peer_left

import 'dart:convert';

/// 通话阶段（驱动 UI）。
enum RtcCallPhase {
  /// 未开始 / 已回到初始态。
  idle,

  /// 正在向后端申请房间。
  creating,

  /// 正在连信令 WS。
  joining,

  /// 信令已连上，等对方进房间 / 等 SDP。
  waitingPeer,

  /// 已在交换 SDP / ICE，连接尚未建立。
  connecting,

  /// ICE 已连上，通话中。
  connected,

  /// 已挂断。
  ended,

  /// 出错（房间不存在、房间已满、媒体不可用等）。
  failed,
}

/// 日志级别（只影响日志行颜色）。
enum RtcCallLogLevel { info, warn, error, ok }

/// 一条本地日志。时间由展示层格式化，模型只留文本与级别。
class RtcCallLogEntry {
  const RtcCallLogEntry(this.text, this.level);

  final String text;
  final RtcCallLogLevel level;
}

/// 服务端下发的 ICE 服务器条目（STUN / TURN）。
class RtcIceServerConfig {
  const RtcIceServerConfig({
    required this.urls,
    this.username,
    this.credential,
  });

  factory RtcIceServerConfig.fromJson(Map<String, dynamic> json) {
    return RtcIceServerConfig(
      urls: json['urls'] as String? ?? '',
      username: json['username'] as String?,
      credential: json['credential'] as String?,
    );
  }

  final String urls;
  final String? username;
  final String? credential;

  /// 转成 `createPeerConnection` 需要的 `iceServers` 条目。
  Map<String, dynamic> toMap() {
    final map = <String, dynamic>{'urls': urls};
    final user = username;
    final pass = credential;
    if (user != null && user.isNotEmpty) map['username'] = user;
    if (pass != null && pass.isNotEmpty) map['credential'] = pass;
    return map;
  }
}

/// `POST /api/rtc/v1/rooms` 的结果。
class RtcRoomInfo {
  const RtcRoomInfo({required this.code, required this.iceServers});

  /// 8 位房间号（大写字母 + 2-9）。
  final String code;

  /// 后端下发的 ICE 配置（STUN + TURN）。
  final List<RtcIceServerConfig> iceServers;
}

/// 一条信令消息（wire 格式，字段与 Go 侧 SignalingMessage 对齐）。
class RtcCallMessage {
  const RtcCallMessage({
    required this.type,
    this.from,
    this.to,
    this.sdp,
    this.candidate,
    this.reason,
  });

  factory RtcCallMessage.fromJson(Map<String, dynamic> json) {
    return RtcCallMessage(
      type: json['type'] as String? ?? '',
      from: json['from'] as String?,
      to: json['to'] as String?,
      sdp: json['sdp'] as String?,
      candidate: (json['candidate'] as Map?)?.cast<String, dynamic>(),
      reason: json['reason'] as String?,
    );
  }

  /// 解析失败返回 null（服务端可能夹带非信令帧，不能因此崩掉监听流）。
  static RtcCallMessage? tryDecode(Object? raw) {
    if (raw is! String) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map<String, dynamic>) {
        return RtcCallMessage.fromJson(decoded);
      }
    } on FormatException {
      return null;
    }
    return null;
  }

  final String type;
  final String? from;
  final String? to;
  final String? sdp;
  final Map<String, dynamic>? candidate;
  final String? reason;

  Map<String, dynamic> toJson() {
    final map = <String, dynamic>{'type': type};
    final fromPeer = from;
    final toPeer = to;
    final description = sdp;
    final ice = candidate;
    final why = reason;
    if (fromPeer != null) map['from'] = fromPeer;
    if (toPeer != null) map['to'] = toPeer;
    if (description != null) map['sdp'] = description;
    if (ice != null) map['candidate'] = ice;
    if (why != null) map['reason'] = why;
    return map;
  }
}