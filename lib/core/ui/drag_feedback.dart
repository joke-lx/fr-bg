// ReorderableBuilder 拖起反馈的缩放过渡。
//
// flutter_reorderable_grid_view v5.8.0 起，`feedbackScaleFactor`、
// `dragFeedbackDuration`、`dragFeedbackCurve` 三个参数废弃，统一改由
// `animationConfig.dragFeedback`（ReorderableItemTransition）表达。
//
// 这里把「1.0 → scale 的 ScaleTransition」封装成可复用的 transition：
// builder 收到的 animation 已应用 duration/curve（easeOutBack 会先过冲
// 再收敛），与旧 `feedbackScaleFactor + dragFeedbackCurve` 的行为一致。

import 'package:flutter/material.dart';
import 'package:flutter_reorderable_grid_view/entities/reorderable_animation_config.dart';

/// 拖起反馈的缩放过渡（替代废弃的 `feedbackScaleFactor`）。
///
/// [scale] 为拾起后的目标倍率；[duration] / [curve] 对应原
/// `dragFeedbackDuration` / `dragFeedbackCurve`。
ReorderableItemTransition dragFeedbackScale({
  required double scale,
  required Duration duration,
  Curve? curve,
}) {
  return ReorderableItemTransition(
    duration: duration,
    curve: curve,
    builder: (child, animation) => ScaleTransition(
      scale: Tween<double>(begin: 1.0, end: scale).animate(animation),
      child: child,
    ),
  );
}
