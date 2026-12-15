// APK 更新源单测（2026-12-15：服务器直链优先 + GitHub Releases 兜底）。
//
// 覆盖两层：
//   1. apk_update_source.dart 的纯解析：Content-Range 总大小、Last-Modified
//      转 UTC ISO（版本信号格式必须与旧源 published_at 一致）
//   2. ApiService.getApkUpdateTarget 的优先级：直链 206 → 用服务器目标；
//      直链失败 → 退回 GitHub Release；两者都失败 → null
//
// 全部走 MockClient，不依赖网络与凭据。
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:dadouzi_fr/services/api_client.dart';
import 'package:dadouzi_fr/services/apk_update/apk_update_source.dart';

/// 43.xxx 直链探包（Range: bytes=0-0）的真实响应头裁剪版（2026-12-14 实测）。
Map<String, String> serverProbeHeaders({int total = 51356882}) => {
  'content-range': 'bytes 0-0/$total',
  'last-modified': 'Mon, 14 Dec 2026 13:19:28 GMT',
  'accept-ranges': 'bytes',
};

/// /repos/{owner}/{repo}/releases/latest 的响应裁剪版（兜底源）。
String githubReleaseJson() => json.encode({
  'tag_name': 'v1.0.5',
  'name': 'v1.0.5',
  'published_at': '2026-12-15T02:00:00Z',
  'assets': [
    {
      'name': 'app-arm64-v8a-release.apk',
      'size': 51900000,
      'browser_download_url':
          'https://github.com/joke-lx/fr-bg/releases/download/v1.0.5/'
          'app-arm64-v8a-release.apk',
    },
  ],
});

void main() {
  group('apkTotalSizeFromContentRange', () {
    test('从 `bytes 0-0/<total>` 取总大小', () {
      expect(apkTotalSizeFromContentRange('bytes 0-0/51356882'), 51356882);
    });

    test('缺失 / 空串 / 格式不符 → null', () {
      expect(apkTotalSizeFromContentRange(null), isNull);
      expect(apkTotalSizeFromContentRange(''), isNull);
      expect(apkTotalSizeFromContentRange('bytes 0-0/*'), isNull);
      expect(apkTotalSizeFromContentRange('bytes 0-0/'), isNull);
    });

    test('总大小为 0 → null（0 字节包不是有效更新）', () {
      expect(apkTotalSizeFromContentRange('bytes 0-0/0'), isNull);
    });
  });

  group('apkUploadTimeUtcFromLastModified', () {
    test('RFC1123 GMT → UTC ISO 串（与 published_at 同格式）', () {
      expect(
        apkUploadTimeUtcFromLastModified('Mon, 14 Dec 2026 13:19:28 GMT'),
        '2026-12-14T13:19:28.000Z',
      );
    });

    test('缺失 / 非法日期 → null', () {
      expect(apkUploadTimeUtcFromLastModified(null), isNull);
      expect(apkUploadTimeUtcFromLastModified(''), isNull);
      expect(apkUploadTimeUtcFromLastModified('not-a-date'), isNull);
    });
  });

  group('ApiService.getApkUpdateTarget 优先级', () {
    test('直链探包成功（206）→ 服务器目标，不走 GitHub', () async {
      var githubCalled = false;
      final server = MockClient((req) async {
        // 探包必须是带 Range 的 GET（该服务器 HEAD 无 Range 会 404）
        expect(req.method, 'GET');
        expect(req.headers['Range'], 'bytes=0-0');
        expect(req.url.toString(), kApkServerDownloadUrl);
        return http.Response('x', 206, headers: serverProbeHeaders());
      });
      final github = MockClient((req) async {
        githubCalled = true;
        return http.Response('{}', 500);
      });

      final target = await ApiService.getApkUpdateTarget(
        serverClient: server,
        githubClient: github,
      );

      expect(target, isNotNull);
      expect(target!.downloadUrl, kApkServerDownloadUrl);
      expect(target.size, 51356882);
      expect(target.publishedAtUtc, '2026-12-14T13:19:28.000Z');
      expect(githubCalled, isFalse);
    });

    test('直链失败（非 206）→ 退回 GitHub Release', () async {
      final server = MockClient((req) async => http.Response('', 404));
      final github = MockClient(
        (req) async => http.Response(
          githubReleaseJson(),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        ),
      );

      final target = await ApiService.getApkUpdateTarget(
        serverClient: server,
        githubClient: github,
      );

      expect(target, isNotNull);
      expect(
        target!.downloadUrl,
        startsWith('https://github.com/joke-lx/fr-bg/releases/download/'),
      );
      expect(target.size, 51900000);
      expect(target.publishedAtUtc, '2026-12-15T02:00:00.000Z');
    });

    test('直链缺 Content-Range（拿不到大小）→ 同样退回 GitHub', () async {
      final server = MockClient(
        (req) async => http.Response(
          'x',
          206,
          headers: {'last-modified': 'Mon, 14 Dec 2026 13:19:28 GMT'},
        ),
      );
      final github = MockClient(
        (req) async => http.Response(githubReleaseJson(), 200),
      );

      final target = await ApiService.getApkUpdateTarget(
        serverClient: server,
        githubClient: github,
      );

      expect(target, isNotNull);
      expect(target!.tagName, 'v1.0.5');
    });

    test('两条通道都失败 → null（上层按「检查不到新版本」降级）', () async {
      final server = MockClient((req) async => http.Response('', 503));
      final github = MockClient((req) async => http.Response('', 404));

      expect(
        await ApiService.getApkUpdateTarget(
          serverClient: server,
          githubClient: github,
        ),
        isNull,
      );
    });
  });
}
