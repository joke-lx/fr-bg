// APK 自动更新宿主 —— 常驻主屏（MainScreen）Stack 的隐藏组件。
//
// 与 fr 旧实现不同：这里**不再按开关条件挂载**。开关只决定「是否自动检查 /
// 下载」；而「已下载待安装」的提示对任何来源的下载都成立（自动下载或设置页
// 手动下载），只有常驻才能保证自动更新闭环的最后一环（提示安装）不依赖用户
// 主动去设置页找入口。
//
// 职责：
//   1. 冷启动：先 hydrate 状态（与 main() 的 fire-and-forget 启动钩子并行，
//      loadSavedState 幂等），再触发自动检查（15min 节流；开关关闭时内部直接返回）
//   2. App 回前台 → 自动检查（节流）
//   3. 存在「已下载且未提示过」的 APK → 弹「立即安装 / 稍后」对话框
//      （判据见 services/apk_update/apk_install_prompt.dart）
//   4. 下载执行在 ApkDownloadManager 单例（Android 走 Foreground Service），
//      组件销毁不中断进行中的下载
//
// 为什么用隐藏组件而不是 main.dart 的 observer：
//   - 生命周期逻辑与 UI 树同生共死，一处内聚
//   - DevTools widget 树里可见，易于调试
//   - 不污染 main.dart / MyApp

import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:open_filex/open_filex.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../core/utils/format/main.dart';
import '../services/apk_update/api_download_manager.dart';
import '../services/apk_update/apk_install_prompt.dart';

/// 主屏挂载点：常驻隐藏宿主（开关判断都在 manager 内部）。
class ApkAutoUpdateMount extends StatelessWidget {
  const ApkAutoUpdateMount({super.key});

  @override
  Widget build(BuildContext context) => const ApkAutoUpdateHost();
}

/// 隐藏宿主本体：不可见（SizedBox.shrink），只承载生命周期与安装提示逻辑。
class ApkAutoUpdateHost extends StatefulWidget {
  const ApkAutoUpdateHost({super.key});

  @override
  State<ApkAutoUpdateHost> createState() => _ApkAutoUpdateHostState();
}

class _ApkAutoUpdateHostState extends State<ApkAutoUpdateHost>
    with WidgetsBindingObserver {
  final _mgr = ApkDownloadManager();

  /// 防止对话框还没结束又被生命周期回调 / 状态监听重复触发。
  bool _prompting = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // 下载在进程中完成时立即提示（不必等到下一次回前台 / 冷启动）。
    _mgr.state.addListener(_onStateChanged);
    unawaited(_coldStart());
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(_onResumed());
    }
  }

  @override
  void dispose() {
    _mgr.state.removeListener(_onStateChanged);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  /// 状态变化：出现已下载文件 → 尝试弹安装提示（判据与去重都在
  /// _maybePromptInstall 内部，这里只做触发）。
  void _onStateChanged() {
    final s = _mgr.state.value;
    if (!s.isDownloading && s.downloadedPath != null) {
      unawaited(_maybePromptInstall());
    }
  }

  /// 冷启动：hydrate → 安装提示 → 自动检查（检查不阻塞提示）。
  Future<void> _coldStart() async {
    try {
      // 与启动钩子并行也不怕：loadSavedState 幂等，只从 SP 读。
      await _mgr.loadSavedState();
    } catch (_) {}
    if (!mounted) return;
    // 网络慢时自动检查可能要等超时——安装提示不该排在它后面。
    unawaited(_safeAutoCheck());
    await _maybePromptInstall();
  }

  /// 回前台：自动检查（节流）与安装提示并行（覆盖「下载在后台完成」的场景）。
  Future<void> _onResumed() async {
    unawaited(_safeAutoCheck());
    if (!mounted) return;
    await _maybePromptInstall();
  }

  /// 自动检查失败不抛给 UI；管理器内部已发系统消息。
  Future<void> _safeAutoCheck() async {
    try {
      await _mgr.maybeAutoCheck();
    } catch (_) {}
  }

  /// 已下载且未提示过 → 弹安装对话框；用户点「安装」唤起系统安装器。
  Future<void> _maybePromptInstall() async {
    // 同步占位：状态监听与生命周期回调可能在 prefs 读取期间并发进来，
    // 先放 guard 再 await，避免同时弹两个对话框。
    if (_prompting) return;
    _prompting = true;
    try {
      final s = _mgr.state.value;
      final prefs = await SharedPreferences.getInstance();
      final prompted = shouldPromptApkInstall(
        isAndroid: Platform.isAndroid,
        downloadedPath: s.downloadedPath,
        downloadedSize: s.downloadedSize,
        lastPromptedKey: prefs.getString(kApkInstallPromptedPrefKey),
      );
      if (!prompted) return;

      final path = s.downloadedPath!;
      final size = s.downloadedSize!;
      // 文件可能被系统清理 / 用户手动删除：不存在就不打扰。
      if (!await File(path).exists()) return;
      if (!mounted) return;

      final install = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('新版本已下载'),
          content: Text(
            '安装包（${formatFileSize(size)}）已就绪。\n'
            '安装完成后应用会自动重启。',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('稍后'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text('立即安装'),
            ),
          ],
        ),
      );
      // 「稍后」也记为已提示：同一个安装包只打扰一次（新版本体积不同 → 新 key）。
      await prefs.setString(
        kApkInstallPromptedPrefKey,
        apkInstallPromptKey(path: path, size: size),
      );
      if (install == true && mounted) {
        await _openInstaller(path);
      }
    } finally {
      _prompting = false;
    }
  }

  /// 唤起系统包安装器（Android 上由 open_filex 走 FileProvider + ACTION_VIEW）。
  Future<void> _openInstaller(String path) async {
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

  void _toast(String message) {
    ScaffoldMessenger.maybeOf(
      context,
    )?.showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}
