import 'package:flutter/material.dart';
import 'package:inkpaper/screens/desktop/desktop_liquid_glass.dart';
import 'package:inkpaper/widgets/settings_kit.dart';

/// 桌面端浅色纸面皮肤（深色模式独立由主题 Brightness 控制）。
enum DesktopPaperSkin {
  /// 素白：冷中性极简纸面（默认）。
  cleanWhite,

  /// 暖纸：柔和微暖阅读纸面。
  warmPaper,

  /// 液态玻璃：iOS 26 / macOS 风格通透悬浮磨砂玻璃与镜面高光质感。
  liquidGlass;

  String get persistenceName => name;

  static DesktopPaperSkin fromPersistenceName(String? value) {
    for (final skin in DesktopPaperSkin.values) {
      if (skin.name == value) {
        return skin;
      }
    }
    return DesktopPaperSkin.cleanWhite;
  }
}

/// 在桌面壳子树内注入当前浅色纸面皮肤；未挂载时默认回退为 [DesktopPaperSkin.cleanWhite]。
class DesktopPaperSkinScope extends InheritedWidget {
  const DesktopPaperSkinScope({
    required this.skin,
    required super.child,
    super.key,
  });

  final DesktopPaperSkin skin;

  static DesktopPaperSkin of(BuildContext context) {
    final scope =
        context.dependOnInheritedWidgetOfExactType<DesktopPaperSkinScope>();
    return scope?.skin ?? DesktopPaperSkin.cleanWhite;
  }

  @override
  bool updateShouldNotify(covariant DesktopPaperSkinScope oldWidget) =>
      skin != oldWidget.skin;
}

/// 桌面三栏壳的版式与配色，对齐「素白工作台 · Clean Paper Desk」规范 v2.0
/// （`docs/windows/WINDOWS_UI_AESTHETIC_SPEC.md`）：纯白书写面、中性浅灰分层、
/// 轻圆角卡片、发丝线、线框图标，强调色只给选中的导航项、选中卡片、主操作、
/// 标签胶囊和焦点描边。
///
/// 页面里不要再写魔法数字或硬编码颜色；缺什么先加到这里或 `desktop_paper.dart`。
class DesktopTokens {
  const DesktopTokens._();

  static bool _isWarmPaper(BuildContext context) =>
      Theme.of(context).brightness != Brightness.dark &&
      DesktopPaperSkinScope.of(context) == DesktopPaperSkin.warmPaper;

  /// 当前是否处于液态玻璃皮肤（同时支持浅色液态玻璃与深色液态玻璃）。
  static bool isLiquidGlass(BuildContext context) =>
      DesktopPaperSkinScope.of(context) == DesktopPaperSkin.liquidGlass;

  /// 当前是否处于深色液态玻璃皮肤。
  static bool isDarkLiquidGlass(BuildContext context) =>
      Theme.of(context).brightness == Brightness.dark && isLiquidGlass(context);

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

  /// 通用圆角半径（4px 网格收敛：6/8/10/12）。
  static const double tileRadius = 8;

  // ── 颜色（素白 / 暖纸 / 墨夜 / 浅色与深色液态玻璃） ─────────────────────────
  static Color hairline(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    if (isLiquidGlass(context)) {
      return dark
          ? DesktopDarkLiquidGlassTokens.subtleDivider
          : DesktopLiquidGlassTokens.subtleDivider;
    }
    if (dark) {
      return Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.09);
    }
    return _isWarmPaper(context)
        ? DesktopWarmPaperTokens.hairline
        : const Color(0xFFE5E7EB);
  }

  static Color accent(BuildContext context) {
    if (isLiquidGlass(context)) {
      final dark = Theme.of(context).brightness == Brightness.dark;
      return dark
          ? DesktopDarkLiquidGlassTokens.systemAccent
          : DesktopLiquidGlassTokens.systemAccent;
    }
    return SettingsPalette.accent(context);
  }

  static Color onAccent(BuildContext context) {
    if (isLiquidGlass(context)) {
      return Colors.white;
    }
    return SettingsPalette.onAccent(context);
  }

  static Color icon(BuildContext context) => SettingsPalette.icon(context);

  static Color muted(BuildContext context) => SettingsPalette.subtitle(context);

  static Color faint(BuildContext context) => SettingsPalette.chevron(context);

  /// 危险动作（删除笔记 / 删除标签）：陶土朱红。
  static Color danger(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return dark ? const Color(0xFFE08A78) : const Color(0xFFB4533F);
  }

  static Color hover(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    if (isLiquidGlass(context)) {
      return Colors.white.withValues(alpha: dark ? 0.10 : 0.56);
    }
    return Theme.of(context)
        .colorScheme
        .onSurface
        .withValues(alpha: dark ? 0.06 : 0.04);
  }

  /// 警示 / 同步冲突 / 未保存标点：浅色 #B87D28，深色 #E0B05C。
  static Color warning(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return dark ? const Color(0xFFE0B05C) : const Color(0xFFB87D28);
  }

  /// 导航栏与标题栏底面：素白 #F6F7F8，暖纸 #F7F6F3，液态玻璃半透层，深色 #18181A。
  static Color navSurface(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    if (isLiquidGlass(context)) {
      return dark
          ? DesktopDarkLiquidGlassTokens.navSurface
          : DesktopLiquidGlassTokens.navSurface;
    }
    if (dark) {
      return const Color(0xFF18181A);
    }
    return _isWarmPaper(context)
        ? DesktopWarmPaperTokens.navSurface
        : const Color(0xFFF6F7F8);
  }

  /// 中栏笔记列表容器底面：素白 #FAFAFA，暖纸 #FBFBF9，液态玻璃清透层，深色 #1C1C1F。
  static Color listSurface(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    if (isLiquidGlass(context)) {
      return dark
          ? DesktopDarkLiquidGlassTokens.listSurface
          : DesktopLiquidGlassTokens.listSurface;
    }
    if (dark) {
      return const Color(0xFF1C1C1F);
    }
    return _isWarmPaper(context)
        ? DesktopWarmPaperTokens.listSurface
        : const Color(0xFFFAFAFA);
  }

  /// 中栏未选中笔记卡片底面：浅色 #FFFFFF，液态玻璃晶透卡，深色 #232326。
  static Color noteCardSurface(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    if (isLiquidGlass(context)) {
      return dark
          ? DesktopDarkLiquidGlassTokens.noteCardSurface
          : DesktopLiquidGlassTokens.noteCardSurface;
    }
    if (dark) {
      return const Color(0xFF232326);
    }
    return _isWarmPaper(context)
        ? DesktopWarmPaperTokens.noteCardSurface
        : const Color(0xFFFFFFFF);
  }

  /// 中栏卡片 / 轻量输入框 / 浮层 1px 细描边：素白 #E5E7EB，暖纸 #E8E6DF，液态玻璃高光边，深色 onSurface 9%。
  static Color noteCardBorder(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    if (isLiquidGlass(context)) {
      return dark
          ? DesktopDarkLiquidGlassTokens.noteCardBorder
          : DesktopLiquidGlassTokens.noteCardBorder;
    }
    if (dark) {
      return Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.09);
    }
    return _isWarmPaper(context)
        ? DesktopWarmPaperTokens.noteCardBorder
        : const Color(0xFFE5E7EB);
  }

  /// 右栏纯净书写纸面：浅色 #FFFFFF，液态玻璃高净度磨砂层，深色 #1E1E21。
  static Color paperSurface(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    if (isLiquidGlass(context)) {
      return dark
          ? DesktopDarkLiquidGlassTokens.paperSurface
          : DesktopLiquidGlassTokens.paperSurface;
    }
    if (dark) {
      return const Color(0xFF1E1E21);
    }
    return _isWarmPaper(context)
        ? DesktopWarmPaperTokens.paperSurface
        : const Color(0xFFFFFFFF);
  }

  /// 浮层纸卡底色（悬浮格式条 / 右键菜单 / 命令面板 / 补全浮层 / 弹窗）：
  /// 浅色 #FFFFFF，液态玻璃半透层，深色 #252528；使用方须配 1px 描边与轻投影。
  static Color elevatedSurface(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    if (isLiquidGlass(context)) {
      return dark
          ? DesktopDarkLiquidGlassTokens.elevatedSurface
          : DesktopLiquidGlassTokens.elevatedSurface;
    }
    return dark ? const Color(0xFF252528) : const Color(0xFFFFFFFF);
  }

  /// 浮层极柔和扩散投影（blurRadius 18, offset (0, 6), alpha 0.08）。
  static List<BoxShadow> elevatedShadow(BuildContext context) {
    if (isLiquidGlass(context)) {
      final dark = Theme.of(context).brightness == Brightness.dark;
      return dark
          ? DesktopDarkLiquidGlassTokens.floatingPillShadow
          : DesktopLiquidGlassTokens.floatingPillShadow;
    }
    return const <BoxShadow>[
      BoxShadow(
        color: Color(0x14000000),
        blurRadius: 18,
        offset: Offset(0, 6),
      ),
    ];
  }

  /// 选中极浅底（导航项 / 选中笔记卡片）：素白/暖纸用 accent 7%；液态玻璃用纯净 iOS 晶白/烟熏抬升，无绿色染色。
  static Color selectedWash(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    if (isLiquidGlass(context)) {
      return dark ? const Color(0xD6262932) : const Color(0xF5FFFFFF);
    }
    return accent(context).withValues(alpha: dark ? 0.11 : 0.07);
  }

  /// 选中卡片细描边：素白/暖纸用 accent 35%；液态玻璃用纯净强镜面高光边 + iOS 微蓝提示。
  static Color selectedBorder(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    if (isLiquidGlass(context)) {
      return dark
          ? Colors.white.withValues(alpha: 0.44)
          : const Color(0x70007AFF);
    }
    return accent(context).withValues(alpha: dark ? 0.40 : 0.35);
  }

  /// 标签胶囊底色：素白/暖纸用 accent 8%；液态玻璃用无色中性磨砂玻璃微底（对齐 iOS 26）。
  static Color tagPillBg(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    if (isLiquidGlass(context)) {
      return dark
          ? Colors.white.withValues(alpha: 0.11)
          : const Color(0x0E0F172A);
    }
    return accent(context).withValues(alpha: dark ? 0.14 : 0.08);
  }

  /// 主墨色（正文 / 标题）：素白 #1F2328，暖纸 #24221F，液态玻璃高对比墨色，深色 onSurface 92%。
  static Color inkPrimary(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    if (isLiquidGlass(context)) {
      return dark
          ? DesktopDarkLiquidGlassTokens.inkPrimary
          : DesktopLiquidGlassTokens.inkPrimary;
    }
    if (dark) {
      return Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.92);
    }
    return _isWarmPaper(context)
        ? DesktopWarmPaperTokens.inkPrimary
        : const Color(0xFF1F2328);
  }

  /// 次墨色（摘要 / 辅助描述）：素白 #57606A，暖纸 #63605A，液态玻璃高对比次墨色，深色 onSurface 60%。
  static Color inkSecondary(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    if (isLiquidGlass(context)) {
      return dark
          ? DesktopDarkLiquidGlassTokens.inkSecondary
          : DesktopLiquidGlassTokens.inkSecondary;
    }
    if (dark) {
      return Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.60);
    }
    return _isWarmPaper(context)
        ? DesktopWarmPaperTokens.inkSecondary
        : const Color(0xFF57606A);
  }

  /// 弱墨色（时间戳 / 占位 / 元信息）：素白 #8C959F，暖纸 #8F8B82，液态玻璃弱墨色，深色 onSurface 42%。
  static Color inkTertiary(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    if (isLiquidGlass(context)) {
      return dark
          ? DesktopDarkLiquidGlassTokens.inkTertiary
          : DesktopLiquidGlassTokens.inkTertiary;
    }
    if (dark) {
      return Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.42);
    }
    return _isWarmPaper(context)
        ? DesktopWarmPaperTokens.inkTertiary
        : const Color(0xFF8C959F);
  }

  static BoxDecoration paneDivider(BuildContext context) => BoxDecoration(
        border: Border(
          right: BorderSide(color: hairline(context)),
        ),
      );

  static Widget hairlineDivider(BuildContext context) =>
      Container(height: hairlineWidth, color: hairline(context));
}

/// 预留「暖纸」皮肤色板（v2.0 规范）：暂不切换默认素白外观，供后续主题切换复用。
class DesktopWarmPaperTokens {
  const DesktopWarmPaperTokens._();

  static const Color navSurface = Color(0xFFF7F6F3);
  static const Color listSurface = Color(0xFFFBFBF9);
  static const Color noteCardSurface = Color(0xFFFFFFFF);
  static const Color noteCardBorder = Color(0xFFE8E6DF);
  static const Color paperSurface = Color(0xFFFFFFFF);
  static const Color hairline = Color(0xFFE8E6DF);
  static const Color inkPrimary = Color(0xFF24221F);
  static const Color inkSecondary = Color(0xFF63605A);
  static const Color inkTertiary = Color(0xFF8F8B82);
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

  /// 导航项文字：未选 onSurface 86%；液态玻璃选中保持高对比纯粹墨色（靠水晶胶囊与图标蓝区分），普通皮肤用强调色。
  static TextStyle navItem(BuildContext context, {required bool selected}) =>
      TextStyle(
        fontSize: 14,
        height: 1.3,
        fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
        color: selected
            ? (DesktopTokens.isLiquidGlass(context)
                ? DesktopTokens.inkPrimary(context)
                : DesktopTokens.accent(context))
            : Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.86),
      );

  /// 笔记列表标题（选中态保持深炭墨色，不染绿）。
  static TextStyle rowTitle(BuildContext context, {bool selected = false}) =>
      TextStyle(
        fontSize: 13.5,
        height: 1.35,
        fontWeight: FontWeight.w600,
        color: DesktopTokens.inkPrimary(context),
      );

  static TextStyle rowSnippet(BuildContext context) => TextStyle(
        fontSize: 12,
        height: 1.5,
        color: DesktopTokens.inkSecondary(context),
      );

  static TextStyle rowMeta(BuildContext context) => TextStyle(
        fontSize: 11.5,
        height: 1.3,
        color: SettingsPalette.value(context),
        fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
      );
}
