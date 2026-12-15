// 应用更新页 —— 自动更新机制的用户入口。
//
// 布局与信息结构对齐姐妹项目 fr 的 APK 下载页（fr/lib/lab/demos/
// api_test_demo.dart 是基准，2026-12-15 第 2 轮反馈对齐）：
//   标题行 → 文件大小/上传时间 → 自动下载卡（服务器最新版本 / 本地已处理
//   版本两个槽位）→ 状态提示 → 进度条 → 操作按钮（检查更新 / 浏览器下载 /
//   内部下载·暂停·继续 / 取消）→ 已下载文件卡 → 下载地址 → 安装步骤。
//
// 背景：自动检查 / 下载 / 断点续传都在 ApkDownloadManager（单例），主屏的
// ApkAutoUpdateHost 负责启动期与回前台的自动触发，以及下载完成后的安装提示。
// 本页补上用户可见的控制面。
//
// 设计取舍：安装只能由用户点击触发（Android 侧载不允许静默安装），所以
// 「自动」的边界是：自动检查 + 自动下载 + 主动弹安装提示。

import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:open_filex/open_filex.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/nav/nav_route.dart';
import '../../core/ui/global/button/main.dart';
import '../../core/utils/format/main.dart';
import '../../services/apk_update/api_download_manager.dart';
import '../../services/apk_update/apk_install_prompt.dart';
import '../../services/apk_update/apk_update_source.dart';

class AppUpdatePage extends StatefulWidget {
  const AppUpdatePage({super.key});

  @override
  State<AppUpdatePage> createState() => _AppUpdatePageState();
}

class _AppUpdatePageState extends State<AppUpdatePage> {
  final _mgr = ApkDownloadManager();

  /// 当前安装版本展示串（versionName + versionCode），读取失败显示占位。
  String _versionLabel = '—';

  @override
  void initState() {
    super.initState();
    unawaited(_mgr.loadSavedState());
    unawaited(_loadVersion());
  }

  Future<void> _loadVersion() async {
    try {
      final info = await PackageInfo.fromPlatform();
      if (!mounted) return;
      setState(() {
        _versionLabel = info.buildNumber.isEmpty
            ? info.version
            : '${info.version} (${info.buildNumber})';
      });
    } catch (_) {
      // 测试 / 桌面环境拿不到包信息：保持占位，不影响更新功能本身。
    }
  }

  // ---------- 操作 ----------

  Future<void> _check() => _mgr.checkUpdate();

  Future<void> _download() => _mgr.startDownload();

  Future<void> _pause() => _mgr.pauseDownload();

  Future<void> _resume() => _mgr.resumeDownload();

  Future<void> _cancel() => _mgr.cancelDownload();

  /// 浏览器打开服务器直链（不经过内置下载器，适合分享 / 手动另存）。
  Future<void> _downloadWithBrowser() async {
    try {
      await launchUrl(
        Uri.parse(kApkServerDownloadUrl),
        mode: LaunchMode.externalApplication,
      );
    } catch (e) {
      _toast('打开浏览器失败：$e');
    }
  }

  Future<void> _toggleAuto(bool enabled) async {
    await _mgr.setAutoDownloadEnabled(enabled);
    _toast(enabled ? '已开启自动更新：启动与回前台时自动检查' : '已关闭自动更新，可手动检查');
  }

  Future<void> _install() async {
    final s = _mgr.state.value;
    final path = s.downloadedPath;
    if (path == null) return;
    if (!Platform.isAndroid) {
      _toast('当前平台不支持 APK 安装');
      return;
    }
    if (!await File(path).exists()) {
      _toast('安装包已不存在，请重新下载');
      return;
    }
    // 记录「已提示过」：避免回到主屏后宿主再为同一个安装包弹一次对话框。
    final size = s.downloadedSize;
    if (size != null) {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        kApkInstallPromptedPrefKey,
        apkInstallPromptKey(path: path, size: size),
      );
    }
    try {
      final result = await OpenFilex.open(path);
      if (!mounted) return;
      if (result.type == ResultType.noAppToOpen) {
        _toast('没有找到可安装的应用');
      } else if (result.type != ResultType.done) {
        _toast('唤起安装器失败：${result.message}');
      }
    } catch (e) {
      if (mounted) _toast('唤起安装器异常：$e');
    }
  }

  Future<void> _share() async {
    final path = _mgr.state.value.downloadedPath;
    if (path == null) return;
    try {
      await Share.shareXFiles([XFile(path)], text: '大豆子 APK 安装包');
    } catch (e) {
      if (mounted) _toast('分享失败：$e');
    }
  }

  Future<void> _clear() async {
    await _mgr.clearDownloaded();
    _toast('已清除下载记录');
  }

  void _toast(String message) {
    if (!mounted) return;
    ScaffoldMessenger.maybeOf(
      context,
    )?.showSnackBar(SnackBar(content: Text(message)));
  }

  // ---------- 展示辅助 ----------

  /// 把已本地化的时间串截成 `YYYY-MM-DD HH:MM`；空值给占位符。
  String _fmtTime(String? s) {
    if (s == null || s.isEmpty) return '—';
    return s.length >= 16 ? s.substring(0, 16) : s;
  }

  /// 进度条下方的文字：百分比 + 已下载/总大小（若可知）。
  String _progressText(ApkDownloadState s) {
    final pct = (s.progress * 100).toStringAsFixed(1);
    if (s.totalBytes <= 0) return '$pct%';
    return '$pct%  (${formatFileSize(s.receivedBytes)} / '
        '${formatFileSize(s.totalBytes)})';
  }

  /// 操作按钮的功能色（与 fr 基准一致：按操作语义分色，不按主题色）。
  ButtonStyle _outlinedBtnStyle(Color color) =>
      EmphasisButton.borderEmphasis(context, color: color);

  // ---------- Build ----------

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Scaffold(
      backgroundColor: cs.surfaceContainerHighest,
      appBar: AppBar(
        title: const Text('应用更新'),
        centerTitle: true,
        automaticallyImplyLeading: navCanPop(context),
      ),
      body: ValueListenableBuilder<ApkDownloadState>(
        valueListenable: _mgr.state,
        builder: (context, s, _) {
          return SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _buildUpdateCard(s),
                const SizedBox(height: 16),
                _buildInstallGuideCard(),
              ],
            ),
          );
        },
      ),
    );
  }

  // --- 更新主卡片（信息结构对齐 fr） ---
  Widget _buildUpdateCard(ApkDownloadState s) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          children: [
            // 标题行
            Row(
              children: [
                const Icon(Icons.update, size: 32, color: Colors.blue),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        '大豆子最新版 APK',
                        style: TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '当前版本 $_versionLabel',
                        style: TextStyle(fontSize: 12, color: Colors.grey[600]),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            // APK 信息（文件大小 / 上传时间）
            if (s.apkMetadata != null) ...[
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: Colors.grey.withValues(alpha: 0.10),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(
                    color: Colors.grey.withValues(alpha: 0.35),
                    width: 1.5,
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('文件大小: ${s.apkMetadata}'),
                    if (s.apkUpdateTime != null)
                      Text('上传时间: ${s.apkUpdateTime}'),
                  ],
                ),
              ),
              const SizedBox(height: 16),
            ],
            // 自动更新设置 + 版本槽位
            _buildAutoDownloadCard(s),
            const SizedBox(height: 16),
            // 状态信息
            if (s.statusMessage != null) ...[
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: s.statusMessage!.contains('完成')
                      ? Colors.green[50]
                      : Colors.blue[50],
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  s.statusMessage!,
                  style: TextStyle(
                    color: s.statusMessage!.contains('完成')
                        ? Colors.green[700]
                        : Colors.blue[700],
                  ),
                ),
              ),
              const SizedBox(height: 16),
            ],
            // 下载进度条（下载中或已暂停都显示，便于查看续传进度）
            if (s.isDownloading || s.isPaused) ...[
              LinearProgressIndicator(value: s.progress),
              const SizedBox(height: 8),
              Text(
                _progressText(s),
                style: const TextStyle(fontSize: 12, color: Colors.grey),
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 8),
            ],
            // 操作按钮
            Wrap(
              spacing: 8,
              runSpacing: 8,
              alignment: WrapAlignment.center,
              children: [
                OutlinedButton.icon(
                  onPressed: s.isCheckingUpdate ? null : _check,
                  icon: s.isCheckingUpdate
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.indigo,
                          ),
                        )
                      : const Icon(Icons.refresh),
                  label: const Text('检查更新'),
                  style: _outlinedBtnStyle(Colors.indigo),
                ),
                OutlinedButton.icon(
                  onPressed: _downloadWithBrowser,
                  icon: const Icon(Icons.open_in_browser),
                  label: const Text('浏览器下载'),
                  style: _outlinedBtnStyle(Colors.deepPurple),
                ),
                // 三态主操作：内部下载 / 暂停 / 继续
                if (s.isDownloading)
                  OutlinedButton.icon(
                    onPressed: _pause,
                    icon: const Icon(Icons.pause),
                    label: const Text('暂停'),
                    style: _outlinedBtnStyle(Colors.orange),
                  )
                else if (s.isPaused)
                  OutlinedButton.icon(
                    onPressed: _resume,
                    icon: const Icon(Icons.play_arrow),
                    label: const Text('继续下载'),
                    style: _outlinedBtnStyle(Colors.teal),
                  )
                else
                  OutlinedButton.icon(
                    onPressed: _download,
                    icon: const Icon(Icons.download_for_offline),
                    label: const Text('内部下载'),
                    style: _outlinedBtnStyle(Colors.blue),
                  ),
                // 取消按钮：下载中或暂停时都可用
                if (s.isDownloading || s.isPaused)
                  OutlinedButton.icon(
                    onPressed: _cancel,
                    icon: const Icon(Icons.cancel),
                    label: const Text('取消'),
                    style: _outlinedBtnStyle(Colors.red),
                  ),
              ],
            ),
            const SizedBox(height: 12),
            // 已下载的 APK 文件卡片
            if (s.downloadedPath != null) ...[
              _buildApkFileCard(s),
              const SizedBox(height: 12),
            ],
            // 下载地址信息
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: Colors.blue.withValues(alpha: 0.10),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: Colors.blue.withValues(alpha: 0.35),
                  width: 1.5,
                ),
              ),
              child: const Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('下载地址:', style: TextStyle(fontWeight: FontWeight.bold)),
                  SizedBox(height: 4),
                  SelectableText(
                    kApkServerDownloadUrl,
                    style: TextStyle(
                      fontSize: 12,
                      color: Colors.blue,
                      fontFamily: 'monospace',
                    ),
                  ),
                  SizedBox(height: 4),
                  Text(
                    'Key: $kApkServerFileKey (覆盖更新) | 永不过期',
                    style: TextStyle(fontSize: 11, color: Colors.grey),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 自动更新设置卡：Switch 开关 + 「服务器最新版本 / 本地已处理版本」槽位。
  /// 版式与 fr 基准一致（开启 teal / 关闭灰，两个时间的胶囊标签）。
  Widget _buildAutoDownloadCard(ApkDownloadState s) {
    final isOn = s.autoDownloadOnUpdate;
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: isOn
            ? Colors.teal.withValues(alpha: 0.08)
            : Colors.grey.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: isOn
              ? Colors.teal.withValues(alpha: 0.45)
              : Colors.grey.withValues(alpha: 0.30),
          width: 1.5,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(
                isOn ? Icons.bolt : Icons.power_settings_new,
                size: 20,
                color: isOn ? Colors.teal : Colors.grey[600],
              ),
              const SizedBox(width: 8),
              const Expanded(
                child: Text(
                  '自动更新',
                  style: TextStyle(fontWeight: FontWeight.w600, fontSize: 14),
                ),
              ),
              Switch(
                value: isOn,
                onChanged: s.isDownloading || s.isPaused ? null : _toggleAuto,
                activeThumbColor: Colors.teal,
              ),
            ],
          ),
          Padding(
            padding: const EdgeInsets.only(left: 28),
            child: Text(
              isOn ? '启动与回前台时自动检查，发现新版本自动下载' : '已关闭：仅在手动点击「检查更新」时触发',
              style: TextStyle(fontSize: 11, color: Colors.grey[600]),
            ),
          ),
          const SizedBox(height: 10),
          // 槽位：服务器最新版本（每次检查刷新）
          Row(
            children: [
              const Icon(Icons.schedule, size: 14, color: Colors.grey),
              const SizedBox(width: 6),
              const Text(
                '服务器最新版本',
                style: TextStyle(fontSize: 11, color: Colors.grey),
              ),
              const Spacer(),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(
                  color: Colors.blue.withValues(alpha: 0.10),
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(
                    color: Colors.blue.withValues(alpha: 0.35),
                    width: 1,
                  ),
                ),
                child: Text(
                  _fmtTime(s.apkUpdateTime),
                  style: const TextStyle(
                    fontSize: 12,
                    color: Colors.blue,
                    fontFamily: 'monospace',
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          // 槽位：本地已处理版本（成功下载后记录）
          Row(
            children: [
              const Icon(Icons.history, size: 14, color: Colors.grey),
              const SizedBox(width: 6),
              const Text(
                '本地已处理版本',
                style: TextStyle(fontSize: 11, color: Colors.grey),
              ),
              const Spacer(),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(
                  color: s.lastSeenUploadTime != null
                      ? Colors.green.withValues(alpha: 0.10)
                      : Colors.grey.withValues(alpha: 0.10),
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(
                    color: s.lastSeenUploadTime != null
                        ? Colors.green.withValues(alpha: 0.35)
                        : Colors.grey.withValues(alpha: 0.35),
                    width: 1,
                  ),
                ),
                child: Text(
                  s.lastSeenUploadTime != null
                      ? _fmtTime(s.lastSeenUploadTime)
                      : '尚未下载',
                  style: TextStyle(
                    fontSize: 12,
                    color: s.lastSeenUploadTime != null
                        ? Colors.green[700]
                        : Colors.grey[600],
                    fontFamily: 'monospace',
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  /// 已下载的 APK 文件卡（绿色，安装 / 分享 / 清除）。
  Widget _buildApkFileCard(ApkDownloadState s) {
    final path = s.downloadedPath!;
    final name = path.split('/').last.split('\\').last;
    final sizeStr = s.downloadedSize != null
        ? formatFileSize(s.downloadedSize!)
        : '';

    return Container(
      decoration: BoxDecoration(
        color: Colors.green[50],
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.green[200]!),
      ),
      child: ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
        leading: Container(
          width: 44,
          height: 44,
          decoration: BoxDecoration(
            color: Colors.green.withValues(alpha: 0.10),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: Colors.green.withValues(alpha: 0.35),
              width: 1.5,
            ),
          ),
          child: const Icon(Icons.android, color: Colors.green),
        ),
        title: Text(
          name,
          style: const TextStyle(fontWeight: FontWeight.w600),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        subtitle: Text(
          '$sizeStr\n$path',
          style: TextStyle(fontSize: 11, color: Colors.grey[600]),
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
        ),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            OutlinedButton(
              onPressed: _install,
              style: EmphasisButton.borderEmphasis(
                context,
                color: Colors.green,
              ),
              child: const Text('安装'),
            ),
            const SizedBox(width: 4),
            IconButton(
              onPressed: _share,
              icon: const Icon(Icons.share),
              tooltip: '分享',
              color: Colors.blue,
            ),
            IconButton(
              onPressed: _clear,
              icon: const Icon(Icons.delete_outline),
              tooltip: '清除',
              color: Colors.red,
            ),
          ],
        ),
      ),
    );
  }

  /// 安装步骤说明（版式同 fr 基准）。
  Widget _buildInstallGuideCard() {
    return const Card(
      child: Padding(
        padding: EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.info_outline, size: 20, color: Colors.blue),
                SizedBox(width: 8),
                Text(
                  '安装步骤',
                  style: TextStyle(fontSize: 14, fontWeight: FontWeight.bold),
                ),
              ],
            ),
            SizedBox(height: 8),
            Text(
              '1. 点击"内部下载"下载 APK\n'
              '2. 下载完成后点击绿色卡片的"安装"按钮\n'
              '3. 系统弹出应用选择面板，选择 APK 安装器\n'
              '4. 如遇问题，点击"分享"按钮用其他方式打开',
              style: TextStyle(fontSize: 12, color: Colors.grey),
            ),
          ],
        ),
      ),
    );
  }
}
