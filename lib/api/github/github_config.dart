/// GitHub API 配置常量。
class GithubConfig {
  static const String baseUrl = 'https://api.github.com';
  static const String version = '2022-11-28';
  static const String acceptHeader = 'application/vnd.github+json';

  /// 本应用（大豆子）的发布仓库：CI（build-apk.yml）推 v* tag 时自动构建
  /// APK 并挂到 Release 附件，App 的自动更新直接消费该 Release，
  /// 见 lib/api/github/releases/ 与 .github/workflows/build-apk.yml。
  static const String releaseOwner = 'joke-lx';
  static const String releaseRepo = 'fr-bg';

  GithubConfig._();
}
