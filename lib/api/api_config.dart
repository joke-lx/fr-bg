/// API 配置：baseUrl、超时、重试策略等。
///
/// `production()` 是 fr 业务后端的生产地址，供 goframe 端点（kv / ai /
/// file 等）及 receipt / novel 等模块使用。
/// 注意：APK 自动更新已改为直连 GitHub Releases（见
/// `ApiService.getApkUpdateTarget`），不再经过本配置。
class ApiConfig {
  final String baseUrl;
  final Duration timeout;
  final int maxRetries;

  const ApiConfig({
    required this.baseUrl,
    this.timeout = const Duration(seconds: 240),
    this.maxRetries = 3,
  });

  /// 预置生产环境：fr 业务后端。
  factory ApiConfig.production() => const ApiConfig(
        baseUrl: 'https://43.143.58.89',
      );

  ApiConfig copyWith({
    String? baseUrl,
    Duration? timeout,
    int? maxRetries,
  }) =>
      ApiConfig(
        baseUrl: baseUrl ?? this.baseUrl,
        timeout: timeout ?? this.timeout,
        maxRetries: maxRetries ?? this.maxRetries,
      );
}
