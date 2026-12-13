// RTC 视频通话 Demo —— 页面（fr-bg 风格：全局 Base* 组件 + design_tokens）。
//
// 两个界面：
//   · 初始界面：创建房间 / 输入房间号加入，附错误提示与日志
//   · 通话界面：远端主画面 + 本地小窗、麦克风/摄像头开关、挂断、信令日志

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import '../../../core/theme/colors/strategy/color_strategy/color_strategy.dart';
import '../../../core/theme/context/colors.dart';
import '../../../core/ui/global/button/main.dart';
import '../../../core/ui/global/dot/main.dart';
import '../../../core/ui/global/empty_state/main.dart';
import '../../../core/ui/global/notification/main.dart';
import '../../../core/ui/global/section/main.dart';
import '../../../design_tokens/radius.dart';
import '../../../design_tokens/spacing.dart';
import '../../../design_tokens/typography.dart';
import 'rtc_call_controller.dart';
import 'rtc_call_models.dart';

class RtcCallPage extends StatefulWidget {
  const RtcCallPage({super.key});

  @override
  State<RtcCallPage> createState() => _RtcCallPageState();
}

class _RtcCallPageState extends State<RtcCallPage> {
  final RtcCallController _controller = RtcCallController();
  final TextEditingController _codeController = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    _codeController.dispose();
    super.dispose();
  }

  Future<void> _copyRoomCode() async {
    final code = _controller.roomCode;
    if (code == null || code.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: code));
    if (!mounted) return;
    AppNotification.show(
      context,
      '房间号已复制：$code',
      type: AppNotificationType.success,
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _controller,
      builder: (context, _) {
        if (_controller.inCall) {
          return _CallView(
            controller: _controller,
            onHangup: () => unawaited(_controller.hangup()),
            onCopyRoomCode: _copyRoomCode,
          );
        }
        return _LobbyView(
          controller: _controller,
          codeController: _codeController,
          onCopyRoomCode: _copyRoomCode,
        );
      },
    );
  }
}

// ── 初始界面：创建 / 加入 ─────────────────────────────────

class _LobbyView extends StatelessWidget {
  const _LobbyView({
    required this.controller,
    required this.codeController,
    required this.onCopyRoomCode,
  });

  final RtcCallController controller;
  final TextEditingController codeController;
  final Future<void> Function() onCopyRoomCode;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final busy = controller.phase == RtcCallPhase.creating ||
        controller.phase == RtcCallPhase.joining;
    final error = controller.errorMessage;

    return ListView(
      padding: const EdgeInsets.all(AppSpacing.md),
      children: [
        BaseSection(
          title: '发起通话',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              BaseButton(
                label: '创建房间',
                icon: Icons.add_comment_outlined,
                onPressed: busy ? null : controller.startAsHost,
                foreground: colors.accent,
                border: colors.accent,
                fullWidth: true,
              ),
              const SizedBox(height: AppSpacing.xs),
              Text(
                '创建后得到一个 8 位房间号，把它发给对方即可开始通话。',
                style: TextStyle(color: colors.textMuted, fontSize: 12),
              ),
            ],
          ),
        ),
        const SizedBox(height: AppSpacing.sm),
        BaseSection(
          title: '加入通话',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                controller: codeController,
                textCapitalization: TextCapitalization.characters,
                maxLength: 8,
                inputFormatters: [
                  FilteringTextInputFormatter.allow(RegExp('[A-Za-z0-9]')),
                ],
                style: const TextStyle(
                  fontFamily: AppFontFamily.mono,
                  fontWeight: AppFontWeight.semibold,
                  fontSize: 18,
                  letterSpacing: 3,
                ),
                decoration: InputDecoration(
                  hintText: '输入 8 位房间号',
                  counterText: '',
                  isDense: true,
                  border: OutlineInputBorder(
                    borderRadius: AppBorderRadius.allMd,
                  ),
                ),
              ),
              const SizedBox(height: AppSpacing.xs),
              BaseButton(
                label: '加入房间',
                icon: Icons.login,
                onPressed: busy
                    ? null
                    : () => controller.joinAsGuest(codeController.text),
                fullWidth: true,
              ),
            ],
          ),
        ),
        if (error != null) ...[
          const SizedBox(height: AppSpacing.sm),
          _ErrorBanner(message: error),
        ],
        const SizedBox(height: AppSpacing.sm),
        _LogSection(logs: controller.logs),
        const SizedBox(height: AppSpacing.sm),
        BaseSection(
          title: '说明',
          child: Text(
            '信令经由小豆子后端（GoFrame rtc/v1）转发，媒体点对点直连；'
            '房间只在通话期间存在，离开页面即挂断。',
            style: TextStyle(color: colors.textMuted, fontSize: 12, height: 1.5),
          ),
        ),
      ],
    );
  }
}

// ── 通话界面 ─────────────────────────────────────────────

class _CallView extends StatelessWidget {
  const _CallView({
    required this.controller,
    required this.onHangup,
    required this.onCopyRoomCode,
  });

  final RtcCallController controller;
  final VoidCallback onHangup;
  final Future<void> Function() onCopyRoomCode;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;

    return Column(
      children: [
        _StatusBar(
          controller: controller,
          onCopyRoomCode: onCopyRoomCode,
        ),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
            child: Stack(
              children: [
                Positioned.fill(
                  child: _RemoteSurface(controller: controller),
                ),
                if (controller.hasLocalVideo)
                  Positioned(
                    top: AppSpacing.sm,
                    right: AppSpacing.sm,
                    child: _LocalPreview(controller: controller),
                  ),
              ],
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(vertical: AppSpacing.sm),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              BaseIconButton(
                icon: controller.micOn ? Icons.mic : Icons.mic_off,
                tooltip: controller.micOn ? '麦克风已开' : '麦克风已静音',
                variant: BaseIconButtonVariant.tint,
                color: controller.micOn ? colors.accent : colors.textMuted,
                onTap: controller.toggleMic,
              ),
              const SizedBox(width: AppSpacing.lg),
              BaseIconButton(
                icon: controller.camOn ? Icons.videocam : Icons.videocam_off,
                tooltip: controller.camOn ? '摄像头已开' : '摄像头已关',
                variant: BaseIconButtonVariant.tint,
                color: controller.camOn ? colors.accent : colors.textMuted,
                onTap: controller.toggleCamera,
              ),
              const SizedBox(width: AppSpacing.lg),
              BaseIconButton(
                icon: Icons.call_end,
                tooltip: '挂断',
                variant: BaseIconButtonVariant.hero,
                color: colors.danger,
                size: 56,
                iconSize: 26,
                onTap: onHangup,
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.md,
            0,
            AppSpacing.md,
            AppSpacing.md,
          ),
          child: _LogSection(logs: controller.logs),
        ),
      ],
    );
  }
}

class _StatusBar extends StatelessWidget {
  const _StatusBar({required this.controller, required this.onCopyRoomCode});

  final RtcCallController controller;
  final Future<void> Function() onCopyRoomCode;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final code = controller.roomCode;
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.md,
        AppSpacing.sm,
        AppSpacing.md,
        AppSpacing.xs,
      ),
      child: Row(
        children: [
          BaseDot(active: controller.phase == RtcCallPhase.connected),
          const SizedBox(width: AppSpacing.xs),
          Expanded(
            child: Text(
              _phaseLabel(controller),
              style: TextStyle(
                color: colors.text,
                fontSize: 13,
                fontWeight: AppFontWeight.medium,
              ),
            ),
          ),
          if (code != null && code.isNotEmpty)
            InkWell(
              onTap: onCopyRoomCode,
              borderRadius: AppBorderRadius.allSm,
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.xs,
                  vertical: AppSpacing.xxs,
                ),
                child: Row(
                  children: [
                    Text(
                      code,
                      style: TextStyle(
                        color: colors.accent,
                        fontFamily: AppFontFamily.mono,
                        fontWeight: AppFontWeight.semibold,
                        fontSize: 14,
                        letterSpacing: 2,
                      ),
                    ),
                    const SizedBox(width: AppSpacing.xxs),
                    Icon(Icons.copy, size: 14, color: colors.textMuted),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }

  String _phaseLabel(RtcCallController controller) {
    switch (controller.phase) {
      case RtcCallPhase.creating:
        return '正在申请房间…';
      case RtcCallPhase.joining:
        return '正在连接信令…';
      case RtcCallPhase.waitingPeer:
        return controller.remoteJoined ? '对方已加入，正在协商' : '等待对方加入';
      case RtcCallPhase.connecting:
        return '正在建立点对点连接…';
      case RtcCallPhase.connected:
        return '通话中';
      case RtcCallPhase.ended:
        return '已挂断';
      case RtcCallPhase.failed:
        return '出错了';
      case RtcCallPhase.idle:
        return '未开始';
    }
  }
}

class _RemoteSurface extends StatelessWidget {
  const _RemoteSurface({required this.controller});

  final RtcCallController controller;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return ClipRRect(
      borderRadius: AppBorderRadius.allXl,
      child: Container(
        color: colors.scheme.surfaceContainerHighest,
        child: controller.hasRemoteVideo
            ? RTCVideoView(
                controller.remoteRenderer,
                objectFit: RTCVideoViewObjectFit.RTCVideoViewObjectFitCover,
              )
            : BaseEmptyState(
                icon: Icons.videocam_outlined,
                title: controller.remoteJoined ? '正在建立画面…' : '等待对方加入',
                message: controller.roomCode == null
                    ? null
                    : '把房间号 ${controller.roomCode} 发给对方',
              ),
      ),
    );
  }
}

class _LocalPreview extends StatelessWidget {
  const _LocalPreview({required this.controller});

  final RtcCallController controller;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Container(
      width: 96,
      height: 132,
      decoration: BoxDecoration(
        borderRadius: AppBorderRadius.allLg,
        border: Border.all(color: colors.outline),
        color: colors.scheme.surfaceContainerHighest,
      ),
      clipBehavior: Clip.antiAlias,
      child: Stack(
        fit: StackFit.expand,
        children: [
          RTCVideoView(
            controller.localRenderer,
            objectFit: RTCVideoViewObjectFit.RTCVideoViewObjectFitCover,
            mirror: true,
          ),
          if (!controller.camOn)
            Container(
              color: colors.scheme.scrim.withValues(alpha: 0.55),
              child: Icon(
                Icons.videocam_off,
                color: colors.scheme.onInverseSurface,
                size: 24,
              ),
            ),
        ],
      ),
    );
  }
}

class _LogSection extends StatelessWidget {
  const _LogSection({required this.logs});

  final List<RtcCallLogEntry> logs;

  @override
  Widget build(BuildContext context) {
    if (logs.isEmpty) {
      return const SizedBox.shrink();
    }
    final colors = context.colors;
    // 最新的在最上面：面板高度有限，不必手动滚到底。
    final latest = logs.reversed.take(8).toList(growable: false);

    return BaseSection(
      title: '信令日志',
      child: SizedBox(
        height: 96,
        child: ListView.builder(
          padding: EdgeInsets.zero,
          itemCount: latest.length,
          itemBuilder: (context, index) {
            final entry = latest[index];
            return Padding(
              padding: const EdgeInsets.only(bottom: 2),
              child: Text(
                entry.text,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: _levelColor(entry.level, colors),
                  fontFamily: AppFontFamily.mono,
                  fontSize: 11,
                  height: 1.4,
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  Color _levelColor(RtcCallLogLevel level, ColorStrategy colors) {
    switch (level) {
      case RtcCallLogLevel.ok:
        return colors.accent;
      case RtcCallLogLevel.warn:
        return colors.scheme.tertiary;
      case RtcCallLogLevel.error:
        return colors.danger;
      case RtcCallLogLevel.info:
        return colors.textMuted;
    }
  }
}

class _ErrorBanner extends StatelessWidget {
  const _ErrorBanner({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    return Container(
      padding: const EdgeInsets.all(AppSpacing.sm),
      decoration: BoxDecoration(
        color: colors.surface,
        border: Border.all(color: colors.danger),
        borderRadius: AppBorderRadius.allSm,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.error_outline, size: 18, color: colors.danger),
          const SizedBox(width: AppSpacing.xs),
          Expanded(
            child: Text(
              message,
              style: TextStyle(color: colors.danger, fontSize: 12, height: 1.4),
            ),
          ),
        ],
      ),
    );
  }
}