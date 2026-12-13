// 应用更新页 —— 自动更新机制的用户入口。
//
// 背景：自动检查 / 下载 / 断点续传都在 ApkDownloadManager（单例），主屏的
// ApkAutoUpdateHost 负责启动期与回前台的自动触发，以及下载完成后的安装提示。
// 本页补上用户可见的控制面：
//   - 当前版本 + 自动更新开关（持久化）
//   - 手动检查更新 / 下载 / 暂停 / 继续 / 取消
//   - 已下载安装包的「安装 / 分享 / 清除」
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

import '../../core/nav/nav_route.dart';
import '../../core/utils/format/main.dart';
import '../../services/apk_update/api_download_manager.dart';
import '../../services/apk_update/apk_install_prompt.dart';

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

  String _progressText(ApkDownloadState s) {
    final pct = (s.progress * 100).toStringAsFixed(1);
    if (s.totalBytes <= 0) return '$pct%';
    return '$pct%  (${formatFileSize(s.receivedBytes)} / '
        '${formatFileSize(s.totalBytes)})';
  }

  /// 一句话更新状态：待安装 > 服务器有新版本 > 已最新 > 未检查。
  ({String text, IconData icon}) _updateHint(ApkDownloadState s) {
    if (s.downloadedPath != null) {
      return (text: '新版本已下载，待安装', icon: Icons.system_update_alt);
    }
    if (s.apkUpdateTime != null &&
        s.apkUpdateTime!.isNotEmpty &&
        s.apkUpdateTime != s.lastSeenUploadTime) {
      return (text: '发现新版本', icon: Icons.new_releases_outlined);
    }
    if (s.lastSeenUploadTime != null && s.lastSeenUploadTime!.isNotEmpty) {
      return (text: '已是最新版本', icon: Icons.verified_outlined);
    }
    return (text: '尚未检查', icon: Icons.schedule);
  }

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
          return ListView(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
            children: [
              _buildVersionCard(cs, s),
              if (s.downloadedPath != null) ...[
                const SizedBox(height: 12),
                _buildDownloadedCard(cs, s),
              ],
              const SizedBox(height: 12),
              _buildSourceCard(cs),
            ],
          );
        },
      ),
    );
  }

  Widget _buildVersionCard(ColorScheme cs, ApkDownloadState s) {
    final hint = _updateHint(s);
    return Card(
      elevation: 0,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Icon(Icons.system_update_alt, size: 32, color: cs.primary),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        '大豆子',
                        style: TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        '当前版本 $_versionLabel',
                        style: TextStyle(
                          fontSize: 12,
                          color: cs.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(hint.icon, size: 16, color: cs.primary),
                    const SizedBox(width: 4),
                    Text(
                      hint.text,
                      style: TextStyle(fontSize: 12, color: cs.primary),
                    ),
                  ],
                ),
              ],
            ),
            const SizedBox(height: 8),
            SwitchListTile.adaptive(
              contentPadding: EdgeInsets.zero,
              title: const Text('自动更新'),
              subtitle: Text(
                s.autoDownloadOnUpdate
                    ? '启动与回前台时自动检查，发现新版本自动下载'
                    : '已关闭：仅在手动点击「检查更新」时触发',
                style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
              ),
              value: s.autoDownloadOnUpdate,
              onChanged: s.isDownloading || s.isPaused ? null : _toggleAuto,
            ),
            const Divider(height: 20),
            _buildInfoRow(cs, '最新发布版本', _fmtTime(s.apkUpdateTime)),
            const SizedBox(height: 6),
            _buildInfoRow(
              cs,
              '本地已处理版本',
              s.lastSeenUploadTime != null
                  ? _fmtTime(s.lastSeenUploadTime)
                  : '尚未下载',
            ),
            if (s.apkSizeLine != null) ...[
              const SizedBox(height: 6),
              _buildInfoRow(cs, '安装包大小', s.apkSizeLine!),
            ],
            if (s.statusMessage != null) ...[
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: cs.secondaryContainer,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  s.statusMessage!,
                  style: TextStyle(
                    fontSize: 12,
                    color: cs.onSecondaryContainer,
                  ),
                ),
              ),
            ],
            if (s.hasProgress) ...[
              const SizedBox(height: 12),
              LinearProgressIndicator(value: s.progress.clamp(0.0, 1.0)),
              const SizedBox(height: 6),
              Text(
                _progressText(s),
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
              ),
            ],
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FilledButton.tonalIcon(
                  onPressed: s.isCheckingUpdate ? null : _check,
                  icon: s.isCheckingUpdate
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.refresh),
                  label: const Text('检查更新'),
                ),
                if (s.isDownloading)
                  OutlinedButton.icon(
                    onPressed: _pause,
                    icon: const Icon(Icons.pause),
                    label: const Text('暂停'),
                  )
                else if (s.isPaused)
                  OutlinedButton.icon(
                    onPressed: _resume,
                    icon: const Icon(Icons.play_arrow),
                    label: const Text('继续下载'),
                  )
                else
                  OutlinedButton.icon(
                    onPressed: _download,
                    icon: const Icon(Icons.download_for_offline),
                    label: const Text('下载最新版'),
                  ),
                if (s.hasProgress)
                  OutlinedButton.icon(
                    onPressed: _cancel,
                    icon: const Icon(Icons.close),
                    label: const Text('取消'),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildInfoRow(ColorScheme cs, String label, String value) {
    return Row(
      children: [
        Text(label, style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
        const Spacer(),
        Text(
          value,
          style: TextStyle(
            fontSize: 12,
            color: cs.onSurface,
            fontFamily: 'monospace',
          ),
        ),
      ],
    );
  }

  Widget _buildDownloadedCard(ColorScheme cs, ApkDownloadState s) {
    final path = s.downloadedPath!;
    final name = path.split('/').last.split('\\').last;
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: cs.secondaryContainer,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: cs.outlineVariant),
      ),
      child: Row(
        children: [
          Icon(Icons.android, color: cs.onSecondaryContainer),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  s.downloadedSize != null
                      ? formatFileSize(s.downloadedSize!)
                      : '大小未知',
                  style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant),
                ),
              ],
            ),
          ),
          FilledButton.icon(
            onPressed: _install,
            icon: const Icon(Icons.install_mobile, size: 18),
            label: const Text('安装'),
          ),
          IconButton(
            onPressed: _share,
            icon: const Icon(Icons.share_outlined),
            tooltip: '分享',
          ),
          IconButton(
            onPressed: _clear,
            icon: const Icon(Icons.delete_outline),
            tooltip: '清除',
          ),
        ],
      ),
    );
  }

  Widget _buildSourceCard(ColorScheme cs) {
    return Card(
      elevation: 0,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '更新机制',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: cs.onSurface,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              '更新包由 GitHub Actions 在推送 v* 标签时自动构建，发布到 '
              'GitHub Releases 附件；本页检查与下载直接读取最新 Release，'
              '带断点续传，完成时在主屏弹出安装提示。安装包由系统安装器确认，'
              '卸载/覆盖不会丢失本地数据。',
              style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
            ),
            const SizedBox(height: 10),
            SelectableText(
              'https://github.com/joke-lx/fr-bg/releases',
              style: TextStyle(
                fontSize: 11,
                color: cs.primary,
                fontFamily: 'monospace',
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// [ApkDownloadState.apkMetadata] 已经是格式化后的大小串（如 `36.8 MB`），
/// 直接展示；为空时返回 null 表示整行不渲染。
extension on ApkDownloadState {
  String? get apkSizeLine {
    final m = apkMetadata;
    if (m == null || m.isEmpty) return null;
    return m;
  }
}
