/// GitHub Releases API 模型 —— 只取 APK 自动更新需要的字段。
///
/// 本项目（大豆子）的 APK 由 CI（.github/workflows/build-apk.yml）在推送
/// v* tag 时自动构建并挂到 GitHub Release 附件上。「检查更新」以 43.xxx
/// 服务器直链为主源，本 Release 为兜底：版本信号 = published_at，
/// 下载地址 = 资产 browser_download_url。
class GithubReleaseModel {
  final String tagName;
  final String name;
  final DateTime? publishedAt;
  final List<GithubReleaseAssetModel> assets;

  const GithubReleaseModel({
    required this.tagName,
    required this.name,
    this.publishedAt,
    required this.assets,
  });

  factory GithubReleaseModel.fromJson(Map<String, dynamic> json) =>
      GithubReleaseModel(
        tagName: json['tag_name'] as String? ?? '',
        name: json['name'] as String? ?? '',
        publishedAt: DateTime.tryParse(json['published_at'] as String? ?? ''),
        assets: (json['assets'] as List<dynamic>? ?? const [])
            .map((e) =>
                GithubReleaseAssetModel.fromJson(e as Map<String, dynamic>))
            .toList(),
      );
}

class GithubReleaseAssetModel {
  final String name;
  final int size;
  final String browserDownloadUrl;
  final DateTime? updatedAt;

  const GithubReleaseAssetModel({
    required this.name,
    required this.size,
    required this.browserDownloadUrl,
    this.updatedAt,
  });

  factory GithubReleaseAssetModel.fromJson(Map<String, dynamic> json) =>
      GithubReleaseAssetModel(
        name: json['name'] as String? ?? '',
        size: json['size'] as int? ?? 0,
        browserDownloadUrl: json['browser_download_url'] as String? ?? '',
        updatedAt: DateTime.tryParse(json['updated_at'] as String? ?? ''),
      );
}
