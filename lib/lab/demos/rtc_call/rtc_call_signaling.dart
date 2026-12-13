// RTC 视频通话 Demo —— 信令 WS 客户端。
//
// 只做三件事：连 `/ws3/rtc/{code}`、把收到的帧解码成 [RtcCallMessage]、
// 把要发的帧编码后交给 sink。SDP / ICE 的编排属于 controller 的职责。

import 'dart:async';
import 'dart:convert';

import 'package:web_socket_channel/web_socket_channel.dart';

import 'rtc_call_models.dart';

class RtcCallSignaling {
  RtcCallSignaling(this.uri);

  final Uri uri;

  WebSocketChannel? _channel;
  StreamSubscription<dynamic>? _subscription;
  final StreamController<RtcCallMessage> _messages =
      StreamController<RtcCallMessage>.broadcast();

  bool _disposed = false;

  /// 连接错误（升级失败：404 房间不存在 / 423 房间满 / 网络不可达）。
  void Function(Object error)? onError;

  /// 连接被关闭（终端 close code，服务端断开会带 4400 join 超时等）。
  void Function(int? closeCode)? onClosed;

  Stream<RtcCallMessage> get messages => _messages.stream;

  bool get isOpen => _channel != null && !_disposed;

  /// 连上并把 `join` 作为首帧发出（服务端要求 first message 必须是 join）。
  Future<void> connect(String peerId) async {
    if (_disposed) return;
    final channel = WebSocketChannel.connect(uri);
    _channel = channel;
    _subscription = channel.stream.listen(
      (raw) {
        final message = RtcCallMessage.tryDecode(raw);
        if (message == null) return;
        if (!_messages.isClosed) _messages.add(message);
      },
      onError: (Object error) {
        if (!_disposed) onError?.call(error);
      },
      onDone: () {
        if (!_disposed) onClosed?.call(channel.closeCode);
      },
      cancelOnError: false,
    );
    // `ready` 才会把 HTTP 层的拒绝（404 / 423）抛出来。
    await channel.ready;
    send(RtcCallMessage(type: 'join', from: peerId));
  }

  void send(RtcCallMessage message) {
    if (_disposed) return;
    final channel = _channel;
    if (channel == null) return;
    channel.sink.add(jsonEncode(message.toJson()));
  }

  Future<void> close() async {
    if (_disposed) return;
    _disposed = true;
    await _subscription?.cancel();
    _subscription = null;
    try {
      await _channel?.sink.close();
    } on Exception {
      // 对端已断开时 sink.close 可能抛；关闭路径不再向上扩散。
    }
    _channel = null;
    if (!_messages.isClosed) await _messages.close();
  }
}