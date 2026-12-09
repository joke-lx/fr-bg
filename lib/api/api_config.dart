/// API 配置：baseUrl、超时、重试策略等。
///
/// `production()` 供 APK 更新元数据探测使用，指向大豆子分发服务器
/// （43.143.58.89，Caddy file_server）；goframe 业务后端走独立配置，
/// 两者互不影响。
class ApiConfig {
  final String baseUrl;
  final Duration timeout;
  final int maxRetries;

  const ApiConfig({
    required this.baseUrl,
    this.timeout = const Duration(seconds: 240),
    this.maxRetries = 3,
  });

  /// 预置生产环境：大豆子 APK 分发服务器。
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
