// APK 安装提示的纯决策逻辑。
//
// 自动更新闭环：检查 → 下载 → **安装提示** → 用户确认唤起系统安装器。
// 没有最后一环时，下载完的 APK 只是躺在应用沙盒里的一份文件——用户不知道
// 更新已经就绪，机制等于没有跑完。
//
// 本文件只做「要不要弹安装提示」这类不含 Flutter / IO 的纯判断，便于单测；
// 真正的弹窗与唤起在 ApkAutoUpdateHost（冷启动 / 回前台）与应用更新页
// （用户手动点「安装」）。

/// SharedPreferences 里「已提示过安装」的 key（值为 [apkInstallPromptKey]）。
///
/// 弹窗宿主（ApkAutoUpdateHost）和应用更新页的手动「安装」都写同一个 key，
/// 避免同一安装包先手动安装、回到主屏又被弹窗问一次。
const kApkInstallPromptedPrefKey = 'apk_install_prompted_key';

/// 一次下载的唯一标识。
///
/// 下载目标是固定路径（`<documents>/dadouzi-update.apk`，见
/// apk_update_source.dart；新版本覆盖写），
/// 所以同路径不同版本靠**文件大小**区分——APK 每版体积几乎必然变化。
/// 这个 key 记录「该文件已提示过安装」，避免每次冷启动 / 回前台重复弹窗。
String apkInstallPromptKey({required String path, required int size}) =>
    '$path|$size';

/// 是否应弹出「新版本已下载，立即安装？」。
///
/// 判据（全部满足才弹）：
/// - 仅 Android：iOS / 桌面没有可唤起 APK 安装器的通道；
/// - 存在已下载文件且大小可知（[apkInstallPromptKey] 需要）；
/// - 该文件尚未提示过（[lastPromptedKey] 与当前 key 不同）；
/// - 用户点了「稍后」也算提示过——同一个安装包只打扰一次。
bool shouldPromptApkInstall({
  required bool isAndroid,
  required String? downloadedPath,
  required int? downloadedSize,
  required String? lastPromptedKey,
}) {
  if (!isAndroid) return false;
  final path = downloadedPath;
  if (path == null || path.isEmpty) return false;
  final size = downloadedSize;
  if (size == null || size <= 0) return false;
  return lastPromptedKey != apkInstallPromptKey(path: path, size: size);
}
