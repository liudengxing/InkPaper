import 'package:flutter/material.dart';
import 'package:inkpaper/widgets/settings_kit.dart';

/// 桌面三栏壳的版式与配色，全部对齐「纸本目录」规范
/// （`docs/开发维护/UI设计规范.md`）：纯色纸面、发丝线、线框图标，
/// 强调色只给选中的导航项、主操作和焦点描边。
///
/// 页面里不要再写魔法数字或硬编码颜色；缺什么先加到这里或 `desktop_paper.dart`。
class DesktopTokens {
  const DesktopTokens._();

  // ── 几何 ───────────────────────────────────────────────────────────────
  static const double navExpandedWidth = 224;
  static const double navCollapsedWidth = 64;
  static const double listWidth = 316;
  static const double compactBreakpoint = 1000;
  static const double navCollapseBreakpoint = 860;

  /// 行内边距（对齐设置页的行内边距 4 + 发丝线缩进 40 的节奏）。
  static const double paneHorizontalPadding = 12;
  static const double hairlineWidth = 1;

  /// 导航项高度：桌面密度取 40，比设置页的 52 紧，但保持整行可点。
  static const double navItemHeight = 40;
  static const double navIconSize = 18;
  static const double navIconGap = 10;

  /// 保留给外部引用；纸本不用可见圆角底色，这个半径只用于焦点/水波纹裁剪。
  static const double tileRadius = 8;

  // ── 颜色（全部从主题与 SettingsPalette 取值，不硬编码） ───────────────────
  static Color hairline(BuildContext context) =>
      SettingsPalette.divider(context);

  static Color accent(BuildContext context) => SettingsPalette.accent(context);

  static Color onAccent(BuildContext context) =>
      SettingsPalette.onAccent(context);

  static Color icon(BuildContext context) => SettingsPalette.icon(context);

  static Color muted(BuildContext context) => SettingsPalette.subtitle(context);

  static Color faint(BuildContext context) => SettingsPalette.chevron(context);

  /// 危险动作（删除笔记 / 删除标签）：沿用 SettingsRow 的错误色。
  static Color danger(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return dark ? const Color(0xFFE08A78) : const Color(0xFFB4533F);
  }

  static Color hover(BuildContext context) =>
      Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.035);

  /// 警示 / 同步冲突 / 未保存标点：浅色 #B87D28，深色 #E0B05C。
  static Color warning(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return dark ? const Color(0xFFE0B05C) : const Color(0xFFB87D28);
  }

  /// 浮层纸卡底色（右键菜单 / 命令面板 / 补全浮层 / 弹窗）：
  /// 浅色 #FFFFFF，深色 #252525；使用方须配 1px 描边与轻投影。
  static Color elevatedSurface(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return dark ? const Color(0xFF252525) : const Color(0xFFFFFFFF);
  }

  /// 导航栏与标题栏纸面底色：浅色 #FAF9F7，深色 #1A1A1A，
  /// 与正文纸面 `scheme.surface` 形成克制的明暗微区分。
  static Color navSurface(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return dark ? const Color(0xFF1A1A1A) : const Color(0xFFFAF9F7);
  }

  static Color selectedWash(BuildContext context) =>
      accent(context).withValues(alpha: 0.055);

  static BoxDecoration paneDivider(BuildContext context) => BoxDecoration(
        border: Border(
          right: BorderSide(color: hairline(context)),
        ),
      );

  static Widget hairlineDivider(BuildContext context) =>
      Container(height: hairlineWidth, color: hairline(context));
}

/// 桌面壳的文字口径（与 SettingsPalette / SettingsMetrics 对齐）。
class DesktopText {
  const DesktopText._();

  /// 组标题：12.5 / w600 / 字距 0.75 / onSurface 55%。
  static TextStyle sectionLabel(BuildContext context) => TextStyle(
        fontSize: 12.5,
        fontWeight: FontWeight.w600,
        letterSpacing: 0.75,
        height: 1.3,
        color: SettingsPalette.sectionTitle(context),
      );

  static TextStyle title(BuildContext context) => TextStyle(
        fontSize: 17,
        fontWeight: FontWeight.w600,
        letterSpacing: 0.2,
        height: 1.3,
        color: Theme.of(context).colorScheme.onSurface,
      );

  static TextStyle body(BuildContext context) => TextStyle(
        fontSize: 14,
        height: 1.5,
        color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.86),
      );

  static TextStyle meta(BuildContext context) => TextStyle(
        fontSize: 12.5,
        height: 1.4,
        color: SettingsPalette.subtitle(context),
      );

  /// 导航项文字：未选 onSurface 86%，选中换成强调色 + w600，不铺整行底色。
  static TextStyle navItem(BuildContext context, {required bool selected}) =>
      TextStyle(
        fontSize: 14,
        height: 1.3,
        fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
        color: selected
            ? SettingsPalette.accent(context)
            : Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.86),
      );

  /// 笔记列表标题。
  static TextStyle rowTitle(BuildContext context, {bool selected = false}) =>
      TextStyle(
        fontSize: 14.5,
        height: 1.35,
        fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
        color: selected
            ? SettingsPalette.accent(context)
            : Theme.of(context).colorScheme.onSurface,
      );

  static TextStyle rowSnippet(BuildContext context) => TextStyle(
        fontSize: 12.5,
        height: 1.5,
        color: SettingsPalette.subtitle(context),
      );

  static TextStyle rowMeta(BuildContext context) => TextStyle(
        fontSize: 11.5,
        height: 1.3,
        color: SettingsPalette.value(context),
      );
}
