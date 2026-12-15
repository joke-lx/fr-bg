import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../core/theme/colors/strategy/color_strategy/color_strategy.dart';
import '../../../core/theme/context/colors.dart';
import '../../../core/ui/global/button/main.dart';
import '../../../core/ui/global/notification/main.dart';
import '../../../core/ui/global/settings/main.dart';
import '../../../design_tokens/radius.dart';
import 'appgate_mitm_apps_page.dart';
import 'appgate_models.dart';
import 'appgate_service.dart';

/// 网关 Tab：VPN 启停、实时状态、抓包统计与使用说明。
class AppGateGatewayTab extends StatefulWidget {
  final VpnStatus status;
  final Map<dynamic, dynamic> stats;
  final VoidCallback onRefreshStats;

  const AppGateGatewayTab({
    super.key,
    required this.status,
    required this.stats,
    required this.onRefreshStats,
  });

  @override
  State<AppGateGatewayTab> createState() => _AppGateGatewayTabState();
}

class _AppGateGatewayTabState extends State<AppGateGatewayTab> {
  final _svc = AppGateService.instance;
  bool _busy = false;
  bool _mitmEnabled = false;
  List<String> _mitmHosts = const [];
  List<String> _mitmPackages = const [];
  Map<String, AppGateApp> _appsByName = const {};
  bool _mitmLoading = true;
  String _caPath = '';

  @override
  void initState() {
    super.initState();
    _loadMitm();
  }

  Future<void> _loadMitm() async {
    final status = await _svc.mitmStatus();
    // 应用名映射：让「目标应用」行显示应用名而不是包名；已选的系统应用
    // 可能在默认（不含系统）列表之外，所以这里固定拉全量。
    final apps = await _svc.listApps(includeSystem: true);
    if (!mounted) return;
    setState(() {
      _mitmEnabled = status['enabled'] == true;
      _mitmHosts =
          (status['hosts'] as List?)?.whereType<String>().toList() ?? const [];
      _mitmPackages =
          (status['packages'] as List?)?.whereType<String>().toList() ??
          const [];
      _appsByName = {for (final a in apps) a.packageName: a};
      _mitmLoading = false;
    });
  }

  Future<void> _toggleMitm(bool value) async {
    setState(() => _mitmEnabled = value);
    try {
      await _svc.setMitmEnabled(value);
      if (mounted) {
        AppNotification.show(
          context,
          value ? '已开启 HTTPS 解密（对新连接即时生效）' : '已关闭 HTTPS 解密',
          type: AppNotificationType.info,
        );
      }
    } catch (e) {
      setState(() => _mitmEnabled = !value);
      if (mounted) {
        AppNotification.show(
          context,
          '设置失败: $e',
          type: AppNotificationType.error,
        );
      }
    }
  }

  Future<void> _editHosts() async {
    final controller = TextEditingController(text: _mitmHosts.join(', '));
    final saved = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('解密目标域名'),
        content: TextField(
          controller: controller,
          decoration: const InputDecoration(
            hintText: 'example.com, *.example.com',
            helperText: '逗号分隔；与目标应用任一命中即解密',
          ),
          maxLines: 3,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('保存'),
          ),
        ],
      ),
    );
    if (saved != true) return;
    final hosts = controller.text
        .split(RegExp(r'[,;\s]+'))
        .where((e) => e.trim().isNotEmpty)
        .map((e) => e.trim())
        .toList();
    final normalized = await _svc.setMitmHosts(hosts);
    setState(() => _mitmHosts = normalized);
  }

  /// 打开「解密目标应用」选择页（反馈第 2 轮：免域名、按应用解密）。
  /// 页面内勾选即时持久化，返回后重读一次原生状态对齐展示。
  Future<void> _pickApps() async {
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => AppGateMitmAppsPage(selected: _mitmPackages.toSet()),
      ),
    );
    final status = await _svc.mitmStatus();
    if (!mounted) return;
    setState(() {
      _mitmPackages =
          (status['packages'] as List?)?.whereType<String>().toList() ??
          const [];
    });
  }

  /// 导出 Root CA 到用户可见的下载目录（Download/APPGate/）。
  Future<void> _exportCa() async {
    try {
      final result = await _svc.exportCertificate();
      if (!mounted) return;
      final path = result['path'] ?? '';
      setState(() => _caPath = path);
      final c = context.colors;
      await showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('CA 已导出'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('证书已保存到：'),
              const SizedBox(height: 6),
              Text(
                path.isEmpty ? '（导出失败）' : path,
                style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
              ),
              const SizedBox(height: 10),
              Text(
                '指纹 ${result['fingerprint'] ?? ''}',
                style: TextStyle(
                  color: c.textMuted,
                  fontSize: 11,
                  fontFamily: 'monospace',
                ),
              ),
              const SizedBox(height: 10),
              const Text(
                '下一步：点「安装」直接唤起系统证书安装，或到系统设置手动安装该 CA。',
                style: TextStyle(fontSize: 12),
              ),
            ],
          ),
          actions: [
            TextButton.icon(
              onPressed: () {
                Clipboard.setData(ClipboardData(text: path));
                AppNotification.show(
                  context,
                  '路径已复制',
                  type: AppNotificationType.info,
                );
              },
              icon: const Icon(Icons.copy, size: 16),
              label: const Text('复制路径'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('好的'),
            ),
          ],
        ),
      );
    } catch (e) {
      if (mounted) {
        AppNotification.show(
          context,
          '导出失败: $e',
          type: AppNotificationType.error,
        );
      }
    }
  }

  /// 唤起系统证书安装页（证书已预填，确认命名即完成安装）。
  Future<void> _installCa() async {
    try {
      final launched = await _svc.installCertificate();
      if (!mounted) return;
      if (launched) {
        // 典型时序「先开解密抓不到 → 装 CA → 再试」：装完立刻清失败回退缓存，
        // 让之前被拒的主机重试解密（原生侧已同步清一次，这里幂等兜底）。
        await _svc.clearMitmFailures();
      } else {
        AppNotification.show(
          context,
          '系统未提供证书安装入口，请先用「导出」拿到证书文件再手动安装',
          type: AppNotificationType.warning,
        );
      }
    } catch (e) {
      if (mounted) {
        AppNotification.show(
          context,
          '安装失败: $e',
          type: AppNotificationType.error,
        );
      }
    }
  }

  Future<void> _shareCa() async {
    try {
      final launched = await _svc.shareCertificate();
      if (!mounted) return;
      if (!launched) {
        AppNotification.show(
          context,
          '没有可用的分享入口',
          type: AppNotificationType.warning,
        );
      }
    } catch (e) {
      if (mounted) {
        AppNotification.show(
          context,
          '分享失败: $e',
          type: AppNotificationType.error,
        );
      }
    }
  }

  /// 活动中（含启动中/停止中）：这些状态下主按钮都是「停止」——
  /// STARTING 时按钮若仍显示「启动网关」，重复点击无反馈，用户
  /// 既看不到已启动、也找不到停止入口（反馈第 4 轮）。
  bool get _active =>
      widget.status == VpnStatus.running || widget.status == VpnStatus.starting;

  Future<void> _toggle() async {
    if (!_svc.isSupported) {
      AppNotification.show(
        context,
        'APPGate 仅支持 Android',
        type: AppNotificationType.warning,
      );
      return;
    }
    setState(() => _busy = true);
    try {
      if (_active) {
        await _svc.stop();
      } else {
        final started = await _svc.start();
        if (!started) {
          // 需要用户授权 VPN
          final granted = await _svc.prepare();
          if (granted) {
            // prepare 返回 true = 已有权限，直接启动
            await _svc.start();
          } else {
            // 授权弹窗已由原生发起，等待 onActivityResult 回调启动
            if (mounted) {
              AppNotification.show(
                context,
                '请在系统弹窗中允许建立 VPN 连接',
                type: AppNotificationType.info,
              );
            }
          }
        }
      }
      widget.onRefreshStats();
    } catch (e) {
      if (mounted) {
        AppNotification.show(
          context,
          '操作失败: $e',
          type: AppNotificationType.error,
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    // 灰底画布：SettingsCard 家族靠「画布 vs 卡面」明度差分层（无投影无描边）。
    return ColoredBox(
      color: c.scheme.surfaceContainerHighest,
      child: ListView(
        padding: const EdgeInsets.only(bottom: 32),
        children: [
          _buildHero(context, c),
          _buildStats(context, c),
          _buildMitm(context, c),
          _buildGuide(context, c),
        ],
      ),
    );
  }

  Widget _buildHero(BuildContext context, ColorStrategy c) {
    final statusLabel = switch (widget.status) {
      VpnStatus.running => '运行中',
      VpnStatus.starting => '启动中…',
      VpnStatus.stopping => '停止中…',
      VpnStatus.error => '异常',
      VpnStatus.idle => '未启动',
    };
    final statusColor = switch (widget.status) {
      VpnStatus.running => c.accent,
      VpnStatus.error => c.danger,
      VpnStatus.idle => c.textMuted,
      _ => Colors.orange,
    };

    return Padding(
      // 首卡：与 SettingsCard 同款外距节奏（画布上 12 / 下 4）。
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 4),
      child: Container(
        padding: const EdgeInsets.all(24),
        decoration: BoxDecoration(
          gradient: LinearGradient(
            colors: [c.scheme.primaryContainer, c.scheme.surface],
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
          ),
          borderRadius: BorderRadius.circular(AppRadius.xxl),
        ),
        child: Column(
          children: [
            Container(
              width: 76,
              height: 76,
              decoration: BoxDecoration(
                color: statusColor.withValues(alpha: .14),
                shape: BoxShape.circle,
              ),
              child: Icon(
                _active ? Icons.shield : Icons.shield_outlined,
                size: 40,
                color: statusColor,
              ),
            ),
            const SizedBox(height: 14),
            Text(
              'APPGate',
              style: TextStyle(
                color: c.text,
                fontSize: 22,
                fontWeight: FontWeight.w800,
                letterSpacing: .5,
              ),
            ),
            const SizedBox(height: 4),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 8,
                  height: 8,
                  decoration: BoxDecoration(
                    color: statusColor,
                    shape: BoxShape.circle,
                  ),
                ),
                const SizedBox(width: 6),
                Text(
                  statusLabel,
                  style: TextStyle(
                    color: statusColor,
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 20),
            SizedBox(
              width: double.infinity,
              height: 48,
              child: FilledButton.icon(
                onPressed: _busy ? null : _toggle,
                icon: _busy
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : Icon(
                        _active ? Icons.power_settings_new : Icons.play_arrow,
                      ),
                label: Text(_active ? '停止网关' : '启动网关'),
                style: FilledButton.styleFrom(
                  backgroundColor: _active ? c.danger : c.accent,
                  foregroundColor: _active
                      ? c.scheme.onError
                      : c.scheme.onPrimary,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(AppRadius.lg),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildStats(BuildContext context, ColorStrategy c) {
    final captured = (widget.stats['packetsCaptured'] as num?)?.toInt() ?? 0;
    final blocked = (widget.stats['packetsBlocked'] as num?)?.toInt() ?? 0;
    final bytes = (widget.stats['bytesTotal'] as num?)?.toInt() ?? 0;
    return _section('实时统计', [
      _statTile(context, c, '已捕获', '$captured 个包', Icons.data_object),
      _statTile(context, c, '已拦截', '$blocked 个包', Icons.block),
      _statTile(context, c, '总流量', _formatBytes(bytes), Icons.data_usage),
    ]);
  }

  Widget _buildMitm(BuildContext context, ColorStrategy c) {
    if (_mitmLoading || !_svc.isSupported) return const SizedBox.shrink();
    return _section('HTTPS 明文解密', [
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        child: Row(
          children: [
            const Icon(
              Icons.enhanced_encryption_outlined,
              size: 20,
              color: Colors.teal,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                _mitmEnabled ? '已开启（命中目标域名或应用即解密）' : '关闭（原始抓包）',
                style: TextStyle(color: c.text, fontSize: 13),
              ),
            ),
            Switch(value: _mitmEnabled, onChanged: _toggleMitm),
          ],
        ),
      ),
      InkWell(
        onTap: _editHosts,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  _mitmHosts.isEmpty
                      ? '目标域名：未设置'
                      : '目标域名：${_mitmHosts.take(3).join('，')}${_mitmHosts.length > 3 ? ' 等 ${_mitmHosts.length} 个' : ''}',
                  style: TextStyle(color: c.textMuted, fontSize: 12),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              TextButton(onPressed: _editHosts, child: const Text('编辑')),
            ],
          ),
        ),
      ),
      // 目标应用（反馈第 2 轮）：域名不可知的应用改为按应用选择解密。
      InkWell(
        onTap: _pickApps,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
          child: Row(
            children: [
              const Icon(Icons.apps_outlined, size: 16, color: Colors.teal),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  _appRowLabel(),
                  style: TextStyle(
                    color: _mitmPackages.isEmpty ? c.textMuted : c.text,
                    fontSize: 12,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              TextButton(onPressed: _pickApps, child: const Text('选择')),
            ],
          ),
        ),
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '看明文的前提：目标应用必须信任此 Root CA（必读）',
              style: TextStyle(
                color: c.text,
                fontSize: 12,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              'Android 7 起第三方应用默认【不】信任用户安装的证书。不满足下面任意一条时，'
              '解密会被目标应用拒绝：抓包页出现「TLS 握手被拒绝」记录并自动回退透传，'
              '明文永远出不来——这是系统安全机制，不是 App 故障：',
              style: TextStyle(color: c.textMuted, fontSize: 11, height: 1.45),
            ),
            const SizedBox(height: 6),
            Text(
              '① Root / 可写系统分区：把 CA 装入系统证书区（一键脚本 '
              'scripts/appgate_install_system_ca.sh，见文档 §3.1；装完重启目标应用）；\n'
              '② 目标应用是自己构建的 debug 包：在其 networkSecurityConfig 信任 user 证书；\n'
              '③ 都办不到 → 该应用只能抓加密流量，无法看明文（平台限制）。\n'
              '没有 root 时可先用浏览器（Chrome 等信任用户证书）+ 目标域名验证链路。'
              '解密开启时会自动屏蔽 QUIC(UDP 443) 并把 IPv6 流量引导回 IPv4，避免流量绕过解密。',
              style: TextStyle(color: c.textMuted, fontSize: 11, height: 1.45),
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: BaseButton(
                    label: '导出',
                    icon: Icons.download_outlined,
                    onPressed: _exportCa,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: BaseButton(
                    label: '安装',
                    icon: Icons.verified_user_outlined,
                    onPressed: _installCa,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: BaseButton(
                    label: '分享',
                    icon: Icons.share_outlined,
                    onPressed: _shareCa,
                  ),
                ),
              ],
            ),
            if (_caPath.isNotEmpty) ...[
              const SizedBox(height: 8),
              Row(
                children: [
                  const Icon(
                    Icons.check_circle_outline,
                    size: 14,
                    color: Colors.teal,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      _caPath,
                      style: TextStyle(
                        color: c.textMuted,
                        fontSize: 11,
                        fontFamily: 'monospace',
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    tooltip: '复制路径',
                    icon: const Icon(Icons.copy, size: 14),
                    onPressed: () {
                      Clipboard.setData(ClipboardData(text: _caPath));
                      AppNotification.show(
                        context,
                        '路径已复制',
                        type: AppNotificationType.info,
                      );
                    },
                  ),
                ],
              ),
            ],
          ],
        ),
      ),
    ]);
  }

  /// 「目标应用」行文案：尽量显示应用名，查不到名的回落到包名。
  String _appRowLabel() {
    if (_mitmPackages.isEmpty) return '目标应用：未选择（按应用解密，免填域名）';
    final names = _mitmPackages
        .map((pkg) => _appsByName[pkg]?.appName ?? pkg)
        .toList();
    final shown = names.take(2).join('，');
    return '目标应用：$shown${names.length > 2 ? ' 等 ${names.length} 个' : ''}';
  }

  Widget _buildGuide(BuildContext context, ColorStrategy c) {
    return _section('使用说明', [
      _guideRow(context, c, '1', '启动网关', '点击上方按钮，首次使用需在系统弹窗中授权建立 VPN 连接。'),
      _guideRow(
        context,
        c,
        '2',
        '抓包',
        '切到「抓包」页，实时查看各应用连接；点条目查看协议摘要与原始二进制 Hex。',
      ),
      _guideRow(
        context,
        c,
        '3',
        '分应用联网控制',
        '切到「应用」页，为每个应用设置 WiFi / 移动数据开关；单击切换允许/拦截，长按恢复默认。',
      ),
      _guideRow(
        context,
        c,
        '说明',
        '隐私与范围',
        '流量仅在本地处理，不上传任何服务器。基于 Android VpnService，无需 root。',
      ),
    ]);
  }

  /// 设置页骨架配方（SettingsSectionHeader 卡外标题 + SettingsCard 卡面）：
  /// 「无边框色块」——层次靠画布与卡面的明度差，无投影无描边，取色走
  /// context.colors（ColorStrategy），与 fr 姐妹项目的设置卡观感一致。
  Widget _section(String title, List<Widget> children) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SettingsSectionHeader(title),
        SettingsCard(children: children),
      ],
    );
  }

  Widget _statTile(
    BuildContext context,
    ColorStrategy c,
    String label,
    String value,
    IconData icon,
  ) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: Row(
        children: [
          Icon(icon, size: 20, color: c.accent),
          const SizedBox(width: 12),
          Text(label, style: TextStyle(color: c.text, fontSize: 13)),
          const Spacer(),
          Text(
            value,
            style: TextStyle(
              color: c.text,
              fontSize: 14,
              fontWeight: FontWeight.w700,
              fontFamily: 'monospace',
            ),
          ),
        ],
      ),
    );
  }

  Widget _guideRow(
    BuildContext context,
    ColorStrategy c,
    String tag,
    String title,
    String desc,
  ) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 24,
            height: 24,
            decoration: BoxDecoration(
              color: c.accent.withValues(alpha: .14),
              borderRadius: BorderRadius.circular(AppRadius.xs),
            ),
            child: Center(
              child: Text(
                tag,
                style: TextStyle(
                  color: c.accent,
                  fontSize: 11,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    color: c.text,
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  desc,
                  style: TextStyle(
                    color: c.textMuted,
                    fontSize: 12,
                    height: 1.5,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  String _formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    return '${(bytes / 1024 / 1024).toStringAsFixed(1)} MB';
  }
}
