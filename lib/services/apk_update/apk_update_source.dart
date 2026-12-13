/// APK 自动更新的本机文件名约定。
///
/// 更新源已切到 GitHub Releases（CI 推 v* tag 自动构建发布，见
/// .github/workflows/build-apk.yml 与 lib/api/github/releases/），下载产物
/// 在本机的临时 / 正式文件名与源解耦，固定用语义化 stem，主 isolate 与
/// 后台下载 isolate 双方必须引用同一常量（不能各写一份字符串字面量）。
const String kApkDownloadStem = 'dadouzi-update';

/// 临时下载文件名（断点续传载体）。
const String kApkTempFileName = 'download_$kApkDownloadStem.tmp';

/// 下载完成的正式 APK 文件名。
const String kApkOutputFileName = '$kApkDownloadStem.apk';
