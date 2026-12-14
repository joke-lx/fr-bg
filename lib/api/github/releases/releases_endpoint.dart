import 'dart:async';
import 'dart:convert';
import 'package:http/http.dart' as http;
import '../github_config.dart';
import '../github_exception.dart';
import 'releases_models.dart';

/// GitHub Releases API 端点 —— APK 自动更新的版本源。
///
/// 为什么是 Releases：CI（build-apk.yml）推 v* tag 时自动构建 APK 并挂到
/// Release 附件（资产名 app-arm64-v8a-release.apk），发布后没有任何手动
/// 上传环节。静态分发通道（43.143.58.89，Caddy）仍在服务 ≤v1.0.2 存量
/// 安装 + 浏览器直装，CI 会在同一次构建末尾自动刷新该静态包（临时名上传
/// → 备份 → 原子替换，见 build-apk.yml「Refresh 43.143.58.89 …」步骤）。
///
/// 公开仓库匿名可读（本机已验证 `/releases/latest` 无 token 返回 200），
/// 匿名限额 60 次/小时/IP；自动检查 15 分钟节流 + 手动检查，额度足够。
class GithubReleasesEndpoint {
  final http.Client _client;

  GithubReleasesEndpoint({http.Client? client})
      : _client = client ?? http.Client();

  /// 匿名读公开仓库，无 Authorization；其余头与 Actions/Issues 端点一致。
  Map<String, String> get _headers => {
        'Accept': GithubConfig.acceptHeader,
        'X-GitHub-Api-Version': GithubConfig.version,
      };

  /// 最新正式 Release（GitHub 语义：不含 draft / prerelease）。
  ///
  /// 仓库还没有任何 Release 时返回 null（HTTP 404）；其余 >=400 抛
  /// [GithubApiException]，网络异常原样向上抛，由调用方决定降级方式。
  Future<GithubReleaseModel?> latest({
    required String owner,
    required String repo,
    Duration timeout = const Duration(seconds: 30),
  }) async {
    final response = await _client
        .get(
          Uri.parse(
            '${GithubConfig.baseUrl}/repos/$owner/$repo/releases/latest',
          ),
          headers: _headers,
        )
        .timeout(timeout);
    if (response.statusCode == 404) return null;
    _checkError(response);
    return GithubReleaseModel.fromJson(
      json.decode(response.body) as Map<String, dynamic>,
    );
  }

  void dispose() => _client.close();

  static void _checkError(http.Response response) {
    if (response.statusCode >= 400) {
      String msg = 'HTTP ${response.statusCode}';
      try {
        final body = json.decode(response.body) as Map<String, dynamic>;
        msg = body['message'] as String? ?? msg;
      } catch (_) {}
      throw GithubApiException(response.statusCode, msg);
    }
  }
}

/// 从 Release 资产里挑 APK 下载目标。
///
/// CI 用 `--split-per-abi` + `--target-platform android-arm64`，产物名固定
/// 为 `app-arm64-v8a-release.apk`；万一附件里出现多个 ABI 的 APK（比如
/// 流水线改动后），优先 arm64，绝不把 x86_64 / armeabi-v7a 死重推给手机。
/// 没有 APK 资产返回 null。
GithubReleaseAssetModel? pickApkAsset(GithubReleaseModel release) {
  final apks = release.assets
      .where((a) => a.name.toLowerCase().endsWith('.apk'))
      .toList();
  if (apks.isEmpty) return null;
  final arm64 = apks
      .where((a) => a.name.toLowerCase().contains('arm64'))
      .toList();
  return arm64.isNotEmpty ? arm64.first : apks.first;
}
