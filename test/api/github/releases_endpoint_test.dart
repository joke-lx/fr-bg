// GithubReleasesEndpoint 单测 —— APK 自动更新源（GitHub Releases）的
// 解析与资产挑选逻辑。全部走 MockClient，不依赖网络与凭据。
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:dadouzi_fr/api/github/github.dart';

/// 按 /repos/{owner}/{repo}/releases/latest 的真实响应结构裁剪的夹具
/// （v1.0.2，2026-12-10 CI 发布）。
Map<String, dynamic> fixtureRelease({
  List<Map<String, dynamic>> assets = const [],
}) =>
    {
      'id': 476268661,
      'tag_name': 'v1.0.2',
      'name': 'v1.0.2',
      'draft': false,
      'prerelease': false,
      'created_at': '2026-12-10T06:30:16Z',
      'published_at': '2026-12-10T06:41:49Z',
      'assets': assets,
    };

Map<String, dynamic> fixtureAsset({
  String name = 'app-arm64-v8a-release.apk',
  int size = 38543220,
}) =>
    {
      'id': 859053947,
      'name': name,
      'label': '',
      'size': size,
      'updated_at': '2026-12-10T06:41:48Z',
      'browser_download_url':
          'https://github.com/joke-lx/fr-bg/releases/download/v1.0.2/$name',
    };

GithubReleasesEndpoint endpointWith(http.Client client) =>
    GithubReleasesEndpoint(client: client);

void main() {
  group('GithubReleasesEndpoint.latest', () {
    test('解析 tag / published_at / 资产字段', () async {
      late http.Request captured;
      final ep = endpointWith(MockClient((req) async {
        captured = req;
        return http.Response(
          json.encode(fixtureRelease(assets: [fixtureAsset()])),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      }));

      final release = await ep.latest(owner: 'joke-lx', repo: 'fr-bg');

      expect(release, isNotNull);
      expect(release!.tagName, 'v1.0.2');
      expect(release.publishedAt, DateTime.utc(2026, 12, 10, 6, 41, 49));
      expect(release.assets, hasLength(1));
      expect(release.assets.first.name, 'app-arm64-v8a-release.apk');
      expect(release.assets.first.size, 38543220);
      expect(
        release.assets.first.browserDownloadUrl,
        'https://github.com/joke-lx/fr-bg/releases/download/v1.0.2/'
        'app-arm64-v8a-release.apk',
      );
      // 匿名读公开仓库：带版本头，不带 Authorization
      expect(captured.url.path, '/repos/joke-lx/fr-bg/releases/latest');
      expect(captured.headers['X-GitHub-Api-Version'],
          GithubConfig.version);
      expect(captured.headers.containsKey('Authorization'), isFalse);
    });

    test('仓库还没有任何 Release（404）→ null', () async {
      final ep = endpointWith(MockClient(
        (req) async => http.Response('{"message":"Not Found"}', 404),
      ));
      expect(await ep.latest(owner: 'joke-lx', repo: 'fr-bg'), isNull);
    });

    test('服务端错误（500）→ 抛 GithubApiException', () async {
      final ep = endpointWith(MockClient(
        (req) async => http.Response('{"message":"boom"}', 500),
      ));
      expect(
        () => ep.latest(owner: 'joke-lx', repo: 'fr-bg'),
        throwsA(isA<GithubApiException>()
            .having((e) => e.statusCode, 'statusCode', 500)
            .having((e) => e.message, 'message', 'boom')),
      );
    });
  });

  group('pickApkAsset', () {
    GithubReleaseModel releaseOf(List<GithubReleaseAssetModel> assets) =>
        GithubReleaseModel(
          tagName: 'v1.0.0',
          name: 'v1.0.0',
          assets: assets,
        );

    test('多 ABI 共存时优先 arm64，不把 x86_64 死重推给手机', () {
      final asset = pickApkAsset(releaseOf([
        GithubReleaseAssetModel.fromJson(
            fixtureAsset(name: 'app-x86_64-release.apk', size: 42)),
        GithubReleaseAssetModel.fromJson(fixtureAsset()),
      ]));
      expect(asset, isNotNull);
      expect(asset!.name, 'app-arm64-v8a-release.apk');
    });

    test('没有 arm64 命名时回落到首个 .apk', () {
      final asset = pickApkAsset(releaseOf([
        GithubReleaseAssetModel.fromJson(
            fixtureAsset(name: 'app-release.apk', size: 7)),
      ]));
      expect(asset, isNotNull);
      expect(asset!.name, 'app-release.apk');
    });

    test('没有 APK 资产 → null', () {
      final asset = pickApkAsset(releaseOf([
        GithubReleaseAssetModel.fromJson(
            fixtureAsset(name: 'debug-symbols.zip', size: 9)),
      ]));
      expect(asset, isNull);
    });
  });
}
