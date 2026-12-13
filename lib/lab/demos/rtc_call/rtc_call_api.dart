// RTC 视频通话 Demo —— HTTP 控制面（创建房间 + 推导信令 WS 地址）。
//
// 后端契约（dev_ctr_hello rtc/v1，只读参考）：
//   POST /api/rtc/v1/rooms            → GoFrame 包裹 {code, message, data:{code, ice_servers, expires_at}}
//   GET  /ws3/rtc/{code}              → WebSocket 升级（房间不存在 404 / 房间满 423）

import 'dart:convert';

import 'package:http/http.dart' as http;

import '../../../api/goframe/goframe_config.dart';
import 'rtc_call_models.dart';

/// 创建房间失败 / 后端不可达。
class RtcCallApiException implements Exception {
  RtcCallApiException(this.message);

  final String message;

  @override
  String toString() => message;
}

class RtcCallApi {
  RtcCallApi({String? baseUrl, http.Client? httpClient})
      : baseUrl = _normalize(baseUrl ?? GoframeConfig.baseUrl),
        _client = httpClient ?? http.Client();

  /// 后端根地址，末尾不带斜杠（与 [GoframeConfig.baseUrl] 一致）。
  final String baseUrl;

  final http.Client _client;

  static String _normalize(String url) => url.replaceAll(RegExp(r'/+$'), '');

  /// 信令 WS 地址：http → ws / https → wss，路径固定 `/ws3/rtc/{code}`。
  Uri signalingUri(String code) {
    final base = Uri.parse(baseUrl);
    final scheme = base.scheme == 'https' ? 'wss' : 'ws';
    return base.replace(
      scheme: scheme,
      path: '/ws3/rtc/$code',
      query: null,
      fragment: null,
    );
  }

  /// 申请一个 8 位房间号，并取回后端下发的 ICE 配置。
  Future<RtcRoomInfo> createRoom() async {
    final http.Response resp;
    try {
      resp = await _client
          .post(
            Uri.parse('$baseUrl/api/rtc/v1/rooms'),
            headers: const {'Content-Type': 'application/json'},
            body: '{}',
          )
          .timeout(const Duration(seconds: 10));
    } on Exception catch (e) {
      throw RtcCallApiException('连接后端失败：$e');
    }

    if (resp.statusCode != 200) {
      throw RtcCallApiException('创建房间失败：HTTP ${resp.statusCode}');
    }

    final Map<String, dynamic> body;
    try {
      final decoded = jsonDecode(utf8.decode(resp.bodyBytes));
      body = decoded is Map<String, dynamic> ? decoded : <String, dynamic>{};
    } on FormatException {
      throw RtcCallApiException('创建房间响应不是合法 JSON');
    }

    // GoFrame 标准包裹 {code:0, message:'', data:{...}}；兼容裸对象。
    final rawData = body['data'];
    final data = rawData is Map<String, dynamic> ? rawData : body;
    final code = (data['code'] as String? ?? '').toUpperCase();
    if (code.isEmpty) {
      throw RtcCallApiException('创建房间响应缺少 code');
    }

    final iceServers = (data['ice_servers'] as List?)
            ?.whereType<Map<String, dynamic>>()
            .map(RtcIceServerConfig.fromJson)
            .where((server) => server.urls.isNotEmpty)
            .toList() ??
        const <RtcIceServerConfig>[];

    return RtcRoomInfo(code: code, iceServers: iceServers);
  }

  void dispose() => _client.close();
}