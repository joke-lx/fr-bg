import 'package:flutter/material.dart';

import '../../../core/theme/context/colors.dart';
import '../../../design_tokens/radius.dart';

/// APPGate 各列表页共用的过滤搜索框——样式单一来源。
///
/// 配方：filled + `surfaceContainerLowest` 底、[AppRadius.md] 圆角、无边框，
/// 与列表工具行同款；此前 4 处（抓包 / 明文 / 应用 / 解密目标应用）各抄一份
/// InputDecoration，本轮收敛为一个样式组件。
class AppGateSearchField extends StatelessWidget {
  const AppGateSearchField({
    super.key,
    required this.hintText,
    required this.onChanged,
  });

  final String hintText;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return TextField(
      onChanged: onChanged,
      decoration: InputDecoration(
        hintText: hintText,
        prefixIcon: const Icon(Icons.search, size: 18),
        isDense: true,
        filled: true,
        fillColor: c.scheme.surfaceContainerLowest,
        contentPadding: const EdgeInsets.symmetric(vertical: 10),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(AppRadius.md),
          borderSide: BorderSide.none,
        ),
      ),
    );
  }
}
