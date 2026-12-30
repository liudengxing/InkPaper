import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';
import 'package:liquid_glass_renderer/liquid_glass_renderer.dart';

/// 桌面端浅色/液态玻璃纸面皮肤（深色模式独立由主题 Brightness 控制）。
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

/// 在桌面壳子树内注入当前纸面皮肤；未挂载时默认回退为 [DesktopPaperSkin.cleanWhite]。
///
/// 同时维护一个进程级 [activeSkin] 通知器供 Windows 根层 `MaterialApp.builder`
/// 订阅，确保根 Navigator 弹出的对话框、二级 push 路由与 Toast 浮层同样获得
/// 完整的液态玻璃皮肤与 iOS 系统蓝主题。
class DesktopPaperSkinScope extends InheritedWidget {
  const DesktopPaperSkinScope({
    required this.skin,
    required super.child,
    super.key,
  });

  /// 当前桌面壳生效的皮肤（由 `DesktopShell` 同步，仅 Windows 根 builder 监听）。
  static final ValueNotifier<DesktopPaperSkin> activeSkin =
      ValueNotifier<DesktopPaperSkin>(DesktopPaperSkin.cleanWhite);

  final DesktopPaperSkin skin;

  static DesktopPaperSkin of(BuildContext context) {
    final scope =
        context.dependOnInheritedWidgetOfExactType<DesktopPaperSkinScope>();
    return scope?.skin ?? DesktopPaperSkin.cleanWhite;
  }

  /// 当前上下文是否处于液态玻璃皮肤（同时涵盖浅色与深色液态玻璃）。
  static bool isLiquidGlass(BuildContext context) =>
      of(context) == DesktopPaperSkin.liquidGlass;

  @override
  bool updateShouldNotify(covariant DesktopPaperSkinScope oldWidget) =>
      skin != oldWidget.skin;
}

/// 将任意基础 [ThemeData] 转换为纯正 iOS 26 / macOS Tahoe 液态玻璃主题：
/// 彻底剥离 InkPaper 主题绿，统一为 Apple System Blue（浅 `#007AFF` / 深 `#0A84FF`），
/// 覆盖所有设置页、弹层、输入框、开关、复选框、按钮、进度条与文本选区。
class DesktopLiquidGlassTheme {
  const DesktopLiquidGlassTheme._();

  static ThemeData apply(ThemeData base) {
    final isDark = base.brightness == Brightness.dark;
    final accent = isDark
        ? DesktopDarkLiquidGlassTokens.systemAccent
        : DesktopLiquidGlassTokens.systemAccent;
    final colors = base.colorScheme.copyWith(
      primary: accent,
      onPrimary: Colors.white,
      primaryContainer: accent.withValues(alpha: isDark ? 0.24 : 0.14),
      onPrimaryContainer: isDark ? Colors.white : accent,
      secondary: accent,
      onSecondary: Colors.white,
      secondaryContainer: accent.withValues(alpha: isDark ? 0.20 : 0.12),
      onSecondaryContainer: isDark ? Colors.white : accent,
      tertiary: accent,
      onTertiary: Colors.white,
      surfaceTint: Colors.transparent,
    );

    return base.copyWith(
      primaryColor: accent,
      colorScheme: colors,
      textSelectionTheme: TextSelectionThemeData(
        cursorColor: accent,
        selectionColor: accent.withValues(alpha: isDark ? 0.34 : 0.22),
        selectionHandleColor: accent,
      ),
      progressIndicatorTheme: ProgressIndicatorThemeData(
        color: accent,
        linearTrackColor:
            colors.onSurface.withValues(alpha: isDark ? 0.14 : 0.08),
      ),
      checkboxTheme: CheckboxThemeData(
        fillColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) {
            return accent;
          }
          return Colors.transparent;
        }),
        checkColor: const WidgetStatePropertyAll<Color>(Colors.white),
        side: BorderSide(
          color: colors.onSurface.withValues(alpha: isDark ? 0.34 : 0.26),
          width: 1.4,
        ),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(5)),
      ),
      radioTheme: RadioThemeData(
        fillColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) {
            return accent;
          }
          return colors.onSurface.withValues(alpha: 0.45);
        }),
      ),
      sliderTheme: base.sliderTheme.copyWith(
        activeTrackColor: accent,
        thumbColor: Colors.white,
        overlayColor: accent.withValues(alpha: 0.14),
        inactiveTrackColor:
            colors.onSurface.withValues(alpha: isDark ? 0.16 : 0.12),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: accent,
          foregroundColor: Colors.white,
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
        ),
      ),
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: ElevatedButton.styleFrom(
          backgroundColor: accent,
          foregroundColor: Colors.white,
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: accent,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
          ),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: colors.onSurface,
          side: BorderSide(
            color: isDark
                ? Colors.white.withValues(alpha: 0.18)
                : const Color(0x1E0F172A),
          ),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
        ),
      ),
      dialogTheme: base.dialogTheme.copyWith(
        surfaceTintColor: Colors.transparent,
      ),
      bottomSheetTheme: BottomSheetThemeData(
        backgroundColor:
            isDark ? const Color(0xEE1C1F26) : const Color(0xF5F6F8FC),
        surfaceTintColor: Colors.transparent,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
        ),
      ),
    );
  }
}

/// 液态玻璃底层背景来源（纯净银雾 / Windows 11 原生 DWM 透视桌面）。
enum DesktopGlassBackdropMode {
  /// 极简轻盈银白基底（无彩色壁纸、无厚重框感，默认）。
  aurora('纯净银雾'),

  /// Windows 11 原生 DWM Mica 材质（柔和采样真实桌面壁纸）。
  desktopMica('透视桌面（Mica）'),

  /// Windows 11 原生 DWM Acrylic 材质（实时毛玻璃透视背后窗口与壁纸）。
  desktopAcrylic('透视桌面（Acrylic）');

  const DesktopGlassBackdropMode(this.label);

  final String label;

  String get persistenceName => name;

  static DesktopGlassBackdropMode fromPersistenceName(String? value) {
    for (final mode in DesktopGlassBackdropMode.values) {
      if (mode.name == value) {
        return mode;
      }
    }
    return DesktopGlassBackdropMode.aurora;
  }
}

/// Windows 桌面端「浅色液态玻璃（Liquid Glass）」视觉色板与光学参数。
///
/// 严格遵循 Apple macOS Tahoe / iOS 26 HIG「禁止玻璃叠玻璃」原则：
/// - 主内容区（笔记列表、正文书写面）保持无框平铺的高净度画布；
/// - 仅左侧导航栏与小型悬浮控制层（顶部搜索胶囊、底部悬浮格式条、弹出菜单、命令面板）
///   使用单层超薄液态玻璃 + 1px 极细镜面高光边与极轻羽毛阴影，彻底杜绝厚重叠层感。
class DesktopLiquidGlassTokens {
  const DesktopLiquidGlassTokens._();

  // ── iOS 26 系统蓝强调色（无 InkPaper 绿色主题染色） ─────────────────────────
  static const Color systemAccent = Color(0xFF007AFF);

  // ── 浅色轻盈银白基底（衬托单层 iOS 27 SDF 液态玻璃侧栏与顶栏悬浮胶囊） ──────
  static const Color backdropBase = Color(0xFFE7ECF2);
  static const Color backdropTop = Color(0xFFEDF1F6);
  static const Color backdropBottom = Color(0xFFE1E6EE);

  // ── 浅色单层超薄表面 ───────────────────────────────────────────────────
  static const Color titleBarSurface = Color(0x00FFFFFF);
  static const Color navSurface = Color(0xCCF4F6FA);
  static const Color listSurface = Color(0xFFF6F7F9);
  static const Color noteCardSurface = Color(0x00FFFFFF);
  static const Color noteCardHoverSurface = Color(0x99FFFFFF);
  static const Color noteCardBorder = Color(0x120F172A);
  static const Color contentCardSurface = Color(0xB8FFFFFF);
  static const Color contentCardBorder = Color(0x160F172A);
  static const Color paperSurface = Color(0xFFFFFFFF);
  static const Color elevatedSurface = Color(0xC2FFFFFF);
  static const Color hairline = Color(0x120F172A);
  static const Color subtleDivider = Color(0x120F172A);

  // ── 浅色清晰墨色 ───────────────────────────────────────────────────────
  static const Color inkPrimary = Color(0xFF111318);
  static const Color inkSecondary = Color(0xFF545E6E);
  static const Color inkTertiary = Color(0xFF8690A0);

  // ── 几何圆角 ───────────────────────────────────────────────────────────
  static const double paneRadius = 18;
  static const double cardRadius = 12;
  static const double pillRadius = 999;
  static const double menuRadius = 14;
  static const double modalRadius = 18;

  // ── 浅色超轻羽毛投影 ───────────────────────────────────────────────────
  static const List<BoxShadow> paneShadow = <BoxShadow>[
    BoxShadow(
      color: Color(0x0D0B1220),
      blurRadius: 16,
      offset: Offset(0, 4),
    ),
    BoxShadow(
      color: Color(0x060B1220),
      blurRadius: 3,
      offset: Offset(0, 1),
    ),
  ];

  static const List<BoxShadow> floatingPillShadow = <BoxShadow>[
    BoxShadow(
      color: Color(0x120A1322),
      blurRadius: 18,
      offset: Offset(0, 6),
    ),
    BoxShadow(
      color: Color(0x080A1322),
      blurRadius: 3,
      offset: Offset(0, 1),
    ),
  ];

  static const List<BoxShadow> cardShadow = <BoxShadow>[];

  static const List<BoxShadow> selectedCardShadow = <BoxShadow>[
    BoxShadow(
      color: Color(0x120B1220),
      blurRadius: 10,
      offset: Offset(0, 2),
    ),
  ];
}

/// Windows 桌面端「深色液态玻璃（Dark Liquid Glass）」视觉色板。
class DesktopDarkLiquidGlassTokens {
  const DesktopDarkLiquidGlassTokens._();

  // ── iOS 26 深色系统蓝 ──────────────────────────────────────────────────
  static const Color systemAccent = Color(0xFF0A84FF);

  // ── 深色纯净炭黑基底 ───────────────────────────────────────────────────
  static const Color backdropBase = Color(0xFF14161B);
  static const Color backdropTop = Color(0xFF181A20);
  static const Color backdropBottom = Color(0xFF111318);

  // ── 深色单层超薄烟熏玻璃表面 ───────────────────────────────────────────
  static const Color titleBarSurface = Color(0x00000000);
  static const Color navSurface = Color(0xCC1C1F26);
  static const Color listSurface = Color(0xFF17191F);
  static const Color noteCardSurface = Color(0x00000000);
  static const Color noteCardHoverSurface = Color(0x14FFFFFF);
  static const Color noteCardBorder = Color(0x16FFFFFF);
  static const Color contentCardSurface = Color(0x1CFFFFFF);
  static const Color contentCardBorder = Color(0x1EFFFFFF);
  static const Color paperSurface = Color(0xFF13151A);
  static const Color elevatedSurface = Color(0xC21D202A);
  static const Color hairline = Color(0x18FFFFFF);
  static const Color subtleDivider = Color(0x16FFFFFF);

  // ── 深色清晰墨色 ───────────────────────────────────────────────────────
  static const Color inkPrimary = Color(0xFFF3F5F9);
  static const Color inkSecondary = Color(0xFFA6B0C0);
  static const Color inkTertiary = Color(0xFF778294);

  // ── 深色超轻投影 ───────────────────────────────────────────────────────
  static const List<BoxShadow> paneShadow = <BoxShadow>[
    BoxShadow(
      color: Color(0x36000000),
      blurRadius: 18,
      offset: Offset(0, 5),
    ),
  ];

  static const List<BoxShadow> floatingPillShadow = <BoxShadow>[
    BoxShadow(
      color: Color(0x42000000),
      blurRadius: 20,
      offset: Offset(0, 6),
    ),
  ];

  static const List<BoxShadow> cardShadow = <BoxShadow>[];

  static const List<BoxShadow> selectedCardShadow = <BoxShadow>[
    BoxShadow(
      color: Color(0x28000000),
      blurRadius: 10,
      offset: Offset(0, 2),
    ),
  ];
}

/// 液态玻璃底层环境画布：
/// - 纯净银雾模式：轻盈极简的浅银白/曜石炭黑单色渐变，衬托单层悬浮玻璃侧栏；
/// - 系统 DWM 透视模式（[systemBackdropActive] 为 true）：完全透明，让真实桌面壁纸透出。
class DesktopLiquidGlassBackdrop extends StatelessWidget {
  const DesktopLiquidGlassBackdrop({
    this.systemBackdropActive = false,
    super.key,
  });

  final bool systemBackdropActive;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return RepaintBoundary(
      child: IgnorePointer(
        child: SizedBox.expand(
          child: CustomPaint(
            key: const ValueKey<String>('desktop-liquid-glass-backdrop'),
            painter: _LiquidGlassBackdropPainter(
              isDark: isDark,
              systemBackdropActive: systemBackdropActive,
            ),
          ),
        ),
      ),
    );
  }
}

class _LiquidGlassBackdropPainter extends CustomPainter {
  const _LiquidGlassBackdropPainter({
    required this.isDark,
    required this.systemBackdropActive,
  });

  final bool isDark;
  final bool systemBackdropActive;

  @override
  void paint(Canvas canvas, Size size) {
    if (systemBackdropActive || size.isEmpty) {
      return;
    }
    final rect = Offset.zero & size;
    final basePaint = Paint()
      ..shader = LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: isDark
            ? const <Color>[
                DesktopDarkLiquidGlassTokens.backdropTop,
                DesktopDarkLiquidGlassTokens.backdropBase,
                DesktopDarkLiquidGlassTokens.backdropBottom,
              ]
            : const <Color>[
                DesktopLiquidGlassTokens.backdropTop,
                DesktopLiquidGlassTokens.backdropBase,
                DesktopLiquidGlassTokens.backdropBottom,
              ],
        stops: const <double>[0.0, 0.5, 1.0],
      ).createShader(rect);
    canvas.drawRect(rect, basePaint);
  }

  @override
  bool shouldRepaint(covariant _LiquidGlassBackdropPainter oldDelegate) =>
      oldDelegate.isDark != isDark ||
      oldDelegate.systemBackdropActive != systemBackdropActive;
}

/// 构造 Apple `CABackdropLayer` 风格的 Vibrancy 色彩矩阵（柔和增饱和），
/// 让穿透玻璃的文字与内容保持清透鲜活而不发灰。
List<double> _appleVibrancyMatrix({required bool isDark}) {
  final s = isDark ? 1.35 : 1.48;
  final g = isDark ? 0.98 : 1.02;
  final b = isDark ? -2.0 : 3.0;
  const rw = 0.2126;
  const gw = 0.7152;
  const bw = 0.0722;
  final sr = (1 - s) * rw;
  final sg = (1 - s) * gw;
  final sb = (1 - s) * bw;
  return <double>[
    (sr + s) * g,
    sg * g,
    sb * g,
    0,
    b,
    sr * g,
    (sg + s) * g,
    sb * g,
    0,
    b,
    sr * g,
    sg * g,
    (sb + s) * g,
    0,
    b,
    0,
    0,
    0,
    1,
    0,
  ];
}

/// 极薄单层无框毛玻璃条（用于中栏顶部、编辑区顶部等全宽吸顶玻璃条，
/// 避免在容器内部再套圆角重框，只保留柔和 Vibrancy 模糊 + 1px 底发丝线）。
class LiquidGlassFrostedStrip extends StatelessWidget {
  const LiquidGlassFrostedStrip({
    required this.child,
    super.key,
    this.blurSigma = 18,
    this.tintColor,
    this.showBottomHairline = true,
  });

  final Widget child;
  final double blurSigma;
  final Color? tintColor;
  final bool showBottomHairline;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final fill = tintColor ??
        (isDark ? const Color(0xB817191F) : const Color(0xB8F8F9FB));
    final filter = ImageFilter.compose(
      outer: ImageFilter.blur(
        sigmaX: blurSigma,
        sigmaY: blurSigma,
        tileMode: TileMode.clamp,
      ),
      inner: ColorFilter.matrix(_appleVibrancyMatrix(isDark: isDark)),
    );
    return ClipRect(
      child: BackdropFilter(
        filter: filter,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: fill,
            border: showBottomHairline
                ? Border(
                    bottom: BorderSide(
                      color: isDark
                          ? DesktopDarkLiquidGlassTokens.subtleDivider
                          : DesktopLiquidGlassTokens.subtleDivider,
                    ),
                  )
                : null,
          ),
          child: child,
        ),
      ),
    );
  }
}

/// 单层超薄液态玻璃表面（直接复用 `liquid_glass_renderer` 的 iOS 27 SDF 着色器引擎，
/// 与底部编辑工具条保持完全一致的锐利双壁镜面高光、亚像素外轮廓与柔和内倒角阴影，
/// 彻底告别厚重自绘双框，并保留连续超椭圆裁切与悬停鼠标追光）。
class LiquidGlassSurface extends StatefulWidget {
  const LiquidGlassSurface({
    required this.child,
    super.key,
    this.borderRadius = DesktopLiquidGlassTokens.paneRadius,
    this.blurSigma = 18,
    this.enableBlur = true,
    this.useBackdropGroup = false,
    this.enableCursorSpecular = true,
    this.tintColor,
    this.accentTint,
    this.specularIntensity = 1.0,
    this.borderWidth = 1.0,
    this.shadows,
    this.padding,
  });

  final Widget child;
  final double borderRadius;
  final double blurSigma;
  final bool enableBlur;
  final bool useBackdropGroup;
  final bool enableCursorSpecular;
  final Color? tintColor;
  final Color? accentTint;
  final double specularIntensity;
  final double borderWidth;
  final List<BoxShadow>? shadows;
  final EdgeInsetsGeometry? padding;

  @override
  State<LiquidGlassSurface> createState() => _LiquidGlassSurfaceState();
}

class _LiquidGlassSurfaceState extends State<LiquidGlassSurface> {
  final ValueNotifier<Offset?> _cursorLocal = ValueNotifier<Offset?>(null);

  @override
  void dispose() {
    _cursorLocal.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final brightness = Theme.of(context).brightness;
    final isDark = brightness == Brightness.dark;
    final resolvedShadows = widget.shadows ??
        (isDark
            ? DesktopDarkLiquidGlassTokens.paneShadow
            : DesktopLiquidGlassTokens.paneShadow);
    final tintAlpha = widget.tintColor == null
        ? (isDark ? 0.24 : 0.18)
        : (widget.tintColor!.a * 0.34).clamp(0.08, 0.36);

    var content = widget.padding != null
        ? Padding(padding: widget.padding!, child: widget.child)
        : widget.child;

    if (widget.enableCursorSpecular) {
      content = CustomPaint(
        foregroundPainter: _LiquidGlassCursorGlowPainter(
          borderRadius: widget.borderRadius,
          strokeWidth: widget.borderWidth,
          isDark: isDark,
          cursorNotifier: _cursorLocal,
        ),
        child: content,
      );
    }

    Widget framed = LiquidGlassLayer(
      useBackdropGroup: widget.useBackdropGroup,
      settings: LiquidGlassSettings.ios27Regular(
        brightness: brightness,
        tintAmount: tintAlpha,
        frost: widget.enableBlur
            ? (widget.blurSigma * 0.45).clamp(4.0, 18.0)
            : 0.0,
      ).copyWith(
        highlight: (0.88 * widget.specularIntensity).clamp(0.45, 1.15),
        contourStrength: isDark ? 0.90 : 0.56,
        bevelShadowStrength: 0.045,
      ),
      defaultAppearance: LiquidGlassAppearance.ios27Regular(
        brightness: brightness,
      ),
      child: LiquidGlass(
        shape: LiquidRoundedSuperellipse(borderRadius: widget.borderRadius),
        shadows: resolvedShadows,
        child: Material(
          type: MaterialType.transparency,
          child: content,
        ),
      ),
    );

    if (widget.enableCursorSpecular) {
      framed = MouseRegion(
        opaque: false,
        onHover: (event) => _cursorLocal.value = event.localPosition,
        onExit: (_) => _cursorLocal.value = null,
        child: framed,
      );
    }

    return framed;
  }
}

/// 单层轻薄水晶液态玻璃胶囊（统一走 `liquid_glass_renderer` `ios27Regular` SDF 着色器
/// + `GlassGlow` + `LiquidStretch`，与底部格式条质感完全同源）。
class LiquidGlassRefractionPill extends StatelessWidget {
  const LiquidGlassRefractionPill({
    required this.child,
    super.key,
    this.borderRadius = 20,
    this.refractionHeight = 14,
    this.refractionAmount = 40,
    this.dispersion = 0.16,
    this.tintAmount,
    this.shadows,
    this.enableGlow = true,
    this.enableStretch = true,
  });

  final Widget child;
  final double borderRadius;
  final double refractionHeight;
  final double refractionAmount;
  final double dispersion;
  final double? tintAmount;
  final List<BoxShadow>? shadows;
  final bool enableGlow;
  final bool enableStretch;

  @override
  Widget build(BuildContext context) {
    final brightness = Theme.of(context).brightness;
    final isDark = brightness == Brightness.dark;
    final resolvedShadows = shadows ??
        (isDark
            ? DesktopDarkLiquidGlassTokens.floatingPillShadow
            : DesktopLiquidGlassTokens.floatingPillShadow);

    Widget inner = Material(
      color: Colors.transparent,
      child: child,
    );
    if (enableGlow) {
      inner = GlassGlowLayer(
        child: GlassGlow(
          glowColor: Colors.white.withValues(alpha: isDark ? 0.20 : 0.38),
          glowRadius: 0.85,
          hitTestBehavior: HitTestBehavior.translucent,
          child: inner,
        ),
      );
    }

    Widget glass = LiquidGlassLayer(
      useBackdropGroup: true,
      settings: LiquidGlassSettings.ios27Regular(
        brightness: brightness,
        tintAmount: tintAmount ?? (isDark ? 0.22 : 0.15),
      ).copyWith(
        refractionHeight: refractionHeight,
        refractionAmount: refractionAmount,
        dispersion: dispersion,
        highlight: 0.90,
        contourStrength: isDark ? 0.92 : 0.58,
        bevelShadowStrength: 0.045,
      ),
      defaultAppearance:
          LiquidGlassAppearance.ios27Regular(brightness: brightness),
      child: LiquidGlass(
        shape: LiquidRoundedSuperellipse(borderRadius: borderRadius),
        shadows: resolvedShadows,
        child: inner,
      ),
    );

    if (enableStretch) {
      glass = LiquidStretch(
        interactionScale: 1.022,
        stretch: 0.15,
        resistance: 0.12,
        hitTestBehavior: HitTestBehavior.translucent,
        child: glass,
      );
    }

    return glass;
  }
}

/// 单层流体液滴融合胶囊组（`LiquidGlassLayer` + `LiquidGlassBlendGroup`，无双层套壳）：
/// 用于底部悬浮格式化工具条，呈现 Apple 原生轻薄水滴双胶囊。
class LiquidGlassBlendCluster extends StatelessWidget {
  const LiquidGlassBlendCluster({
    required this.children,
    super.key,
    this.spacing = 6,
    this.blend = 16,
    this.borderRadius = 20,
    this.refractionHeight = 14,
    this.refractionAmount = 40,
    this.dispersion = 0.16,
    this.tintAmount,
  });

  final List<Widget> children;
  final double spacing;
  final double blend;
  final double borderRadius;
  final double refractionHeight;
  final double refractionAmount;
  final double dispersion;
  final double? tintAmount;

  @override
  Widget build(BuildContext context) {
    final brightness = Theme.of(context).brightness;
    final isDark = brightness == Brightness.dark;
    final resolvedShadows = isDark
        ? DesktopDarkLiquidGlassTokens.floatingPillShadow
        : DesktopLiquidGlassTokens.floatingPillShadow;

    return LiquidGlassLayer(
      settings: LiquidGlassSettings.ios27Regular(
        brightness: brightness,
        tintAmount: tintAmount ?? (isDark ? 0.22 : 0.15),
      ).copyWith(
        refractionHeight: refractionHeight,
        refractionAmount: refractionAmount,
        dispersion: dispersion,
        highlight: 0.90,
        contourStrength: isDark ? 0.92 : 0.58,
        bevelShadowStrength: 0.045,
      ),
      defaultAppearance:
          LiquidGlassAppearance.ios27Regular(brightness: brightness),
      child: LiquidGlassBlendGroup(
        blend: blend,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            for (var i = 0; i < children.length; i++) ...<Widget>[
              if (i > 0) SizedBox(width: spacing),
              LiquidStretch(
                interactionScale: 1.022,
                stretch: 0.15,
                resistance: 0.12,
                hitTestBehavior: HitTestBehavior.translucent,
                child: LiquidGlass.grouped(
                  shape: LiquidRoundedSuperellipse(borderRadius: borderRadius),
                  shadows: resolvedShadows,
                  child: GlassGlowLayer(
                    child: GlassGlow(
                      glowColor:
                          Colors.white.withValues(alpha: isDark ? 0.20 : 0.38),
                      glowRadius: 0.85,
                      hitTestBehavior: HitTestBehavior.translucent,
                      child: Material(
                        color: Colors.transparent,
                        child: children[i],
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// 仅在鼠标悬停时叠加一道极轻柔的沿边动态反光（静态边框完全交给 iOS 27 SDF 着色器）。
class _LiquidGlassCursorGlowPainter extends CustomPainter {
  _LiquidGlassCursorGlowPainter({
    required this.borderRadius,
    required this.strokeWidth,
    required this.isDark,
    this.cursorNotifier,
  }) : super(repaint: cursorNotifier);

  final double borderRadius;
  final double strokeWidth;
  final bool isDark;
  final ValueNotifier<Offset?>? cursorNotifier;

  @override
  void paint(Canvas canvas, Size size) {
    final cursor = cursorNotifier?.value;
    if (cursor == null || size.isEmpty) {
      return;
    }
    final inset = strokeWidth / 2;
    final rect = Rect.fromLTWH(
      inset,
      inset,
      (size.width - strokeWidth).clamp(0, double.infinity),
      (size.height - strokeWidth).clamp(0, double.infinity),
    );
    final effectiveRadius = borderRadius > size.shortestSide / 2
        ? size.shortestSide / 2
        : borderRadius;
    final superellipse =
        RSuperellipse.fromRectAndRadius(rect, Radius.circular(effectiveRadius));
    final glowRadius = (size.shortestSide * 0.5).clamp(90.0, 220.0);
    final cursorPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth + 0.35
      ..shader = RadialGradient(
        center: Alignment(
          (cursor.dx / size.width) * 2 - 1,
          (cursor.dy / size.height) * 2 - 1,
        ),
        radius: glowRadius / size.longestSide,
        colors: <Color>[
          Colors.white.withValues(alpha: isDark ? 0.38 : 0.85),
          Colors.white.withValues(alpha: 0),
        ],
      ).createShader(rect);
    canvas.drawRSuperellipse(superellipse, cursorPaint);
  }

  @override
  bool shouldRepaint(covariant _LiquidGlassCursorGlowPainter oldDelegate) =>
      oldDelegate.borderRadius != borderRadius ||
      oldDelegate.strokeWidth != strokeWidth ||
      oldDelegate.isDark != isDark ||
      oldDelegate.cursorNotifier != cursorNotifier;
}
