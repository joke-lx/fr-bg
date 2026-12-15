import 'dart:io';

/// APK 自动更新的源与本地文件名约定。
///
/// 更新源（2026-12-15 起，与姐妹项目 fr 的「服务器下载」模式对齐）：
///   1. 主源：43.143.58.89 的 Caddy 静态分发直链 `/files/by-key/<key>`
///      （CI 推 v* tag 时上传并原子替换，见 .github/workflows/build-apk.yml
///      末段「Refresh 43.143.58.89 static APK channel」）
///   2. 兜底：GitHub Releases（同一条 CI 流水线发布；服务器通道不可达 /
///      未探到有效包时退回，见 lib/api/github/releases/）
///   版本信号 = 服务器文件的 Last-Modified（统一转 UTC ISO 串持久化），
///   与 GitHub 源使用的 published_at 格式一致，上层无需感知来源差异。
///
/// 本机的临时 / 正式文件名与源解耦，固定用语义化 stem，主 isolate 与
/// 后台下载 isolate 双方必须引用同一常量（不能各写一份字符串字面量）。
const String kApkDownloadStem = 'dadouzi-update';

/// 临时下载文件名（断点续传载体）。
const String kApkTempFileName = 'download_$kApkDownloadStem.tmp';

/// 下载完成的正式 APK 文件名。
const String kApkOutputFileName = '$kApkDownloadStem.apk';

/// 服务器直链的 Caddy by-key 键名（`/files/by-key/<key>` 的 key）。
const String kApkServerFileKey = 'dadouzi_latest_apk';

/// 服务器静态分发 base（43.143.58.89，Caddy）。
///
/// **只走 https**：该服务器的明文 http 实测返回 `200 OK` +
/// `Content-Length: 0`（空包），下载链路会拿到 0 字节产物；https 证书为
/// Let's Encrypt（IP SAN），服务端下发完整链并锚定 ISRG Root X1
/// （Android 7.1+ 系统信任），App 侧无需放宽网络安全配置。
///
/// 探包注意：该文件服务器对**不带 Range 的 HEAD 请求返回 404**（不是服务
/// 不可用）。元数据探测必须用 `Range: bytes=0-0` 的 GET：
///   `GET <url>` + `Range: bytes=0-0` → 206
///     - `Content-Range: bytes 0-0/<total>` → 文件总大小
///     - `Last-Modified: <RFC1123 GMT>`     → 上传时间（版本信号）
const String kApkServerBaseUrl = 'https://43.143.58.89';

/// 服务器直链 —— 检查更新与下载共用同一个稳定地址（不随版本变化）。
const String kApkServerDownloadUrl =
    '$kApkServerBaseUrl/files/by-key/$kApkServerFileKey';

/// 从 `Content-Range: bytes 0-0/<total>` 响应头取文件总大小。
///
/// 解析失败（头缺失 / 格式不符）返回 null，调用方按「探不到有效包」降级。
int? apkTotalSizeFromContentRange(String? contentRange) {
  if (contentRange == null || contentRange.isEmpty) return null;
  final match = RegExp(r'/(\d+)\s*$').firstMatch(contentRange);
  if (match == null) return null;
  final size = int.tryParse(match.group(1)!);
  return size != null && size > 0 ? size : null;
}

/// 从 `Last-Modified`（RFC1123 GMT，如 `Mon, 14 Dec 2026 13:19:28 GMT`）
/// 取上传时间，统一转成 UTC ISO 串（如 `2026-12-14T13:19:28.000Z`）。
///
/// 该格式与旧 GitHub 源的 `published_at` 持久化格式一致：上层的
/// lastSeen / 版本比对逻辑无需知道版本信号来自哪个通道。
/// 头缺失或解析失败返回 null。
String? apkUploadTimeUtcFromLastModified(String? lastModified) {
  if (lastModified == null || lastModified.isEmpty) return null;
  try {
    return HttpDate.parse(lastModified).toUtc().toIso8601String();
  } catch (_) {
    return null;
  }
}
