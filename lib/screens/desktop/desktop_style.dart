import 'package:flutter/material.dart';

/// 桌面端统一的设计刻度：安静、内容优先、低视觉噪声。
///
/// 颜色全部取自 [ThemeData.colorScheme] / [ThemeData.dividerColor]，
/// 自动跟随应用的浅色/深色主题，不另起一套配色。
abstract final class DesktopTokens {
  const DesktopTokens._();

  static const double navExpandedWidth = 224;
  static const double navCollapsedWidth = 60;
  static const double listWidth = 316;
  static const double listMinWidth = 252;
  static const double listMaxWidth = 380;

  /// 低于该宽度时导航栏收成图标条。
  static const double navCollapseBreakpoint = 1120;

  /// 低于该宽度时列表与编辑区二选一显示（小窗口兜底）。
  static const double compactBreakpoint = 820;

  static const double panePadding = 16;
  static const double tileRadius = 8;

  static BoxDecoration paneDivider(BuildContext context) => BoxDecoration(
        border: Border(
          right: BorderSide(color: Theme.of(context).dividerColor),
        ),
      );
}

/// 桌面端常用文字样式（基于当前主题的 textTheme 微调）。
abstract final class DesktopText {
  const DesktopText._();

  static TextStyle sectionLabel(BuildContext context) =>
      Theme.of(context).textTheme.labelSmall!.copyWith(
            color: Theme.of(context).colorScheme.onSurfaceVariant,
            fontWeight: FontWeight.w600,
            letterSpacing: 0.6,
          );

  static TextStyle title(BuildContext context) =>
      Theme.of(context).textTheme.titleMedium!.copyWith(
            fontWeight: FontWeight.w600,
            height: 1.35,
          );

  static TextStyle body(BuildContext context) =>
      Theme.of(context).textTheme.bodyMedium!.copyWith(height: 1.6);

  static TextStyle meta(BuildContext context) =>
      Theme.of(context).textTheme.bodySmall!.copyWith(
            color: Theme.of(context).colorScheme.onSurfaceVariant,
            fontSize: 12,
          );
}

/// 统一的悬浮/选中底色（避免到处写带透明度的 primary）。
Color desktopHoverColor(BuildContext context) {
  final scheme = Theme.of(context).colorScheme;
  return scheme.onSurface.withValues(alpha: 0.05);
}

Color desktopSelectedColor(BuildContext context) {
  final scheme = Theme.of(context).colorScheme;
  return scheme.primary.withValues(alpha: 0.12);
}
