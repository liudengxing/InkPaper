import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';
import 'package:liquid_glass_renderer/liquid_glass_renderer.dart';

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

  // ── 浅色轻盈基底 ───────────────────────────────────────────────────────
  static const Color backdropBase = Color(0xFFF3F5F8);
  static const Color backdropTop = Color(0xFFF7F8FA);
  static const Color backdropBottom = Color(0xFFEEF1F5);

  // ── 浅色单层超薄表面 ───────────────────────────────────────────────────
  static const Color titleBarSurface = Color(0x00FFFFFF);
  static const Color navSurface = Color(0xCCF4F6FA);
  static const Color listSurface = Color(0xFFF6F7F9);
  static const Color noteCardSurface = Color(0x00FFFFFF);
  static const Color noteCardHoverSurface = Color(0x99FFFFFF);
  static const Color noteCardBorder = Color(0x120F172A);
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

/// 单层超薄液态玻璃表面（对齐 iOS 26 / macOS Tahoe Liquid Glass）：
/// - 连续曲率 Apple 超椭圆（`ClipRSuperellipse`）；
/// - 单层 Apple Vibrancy 增饱和磨砂模糊（`ImageFilter.compose`），零多层堆叠厚重感；
/// - 极细 1px 镜面发丝描边 + 轻柔鼠标追光，无厚内框、无双层框。
class LiquidGlassSurface extends StatefulWidget {
  const LiquidGlassSurface({
    required this.child,
    super.key,
    this.borderRadius = DesktopLiquidGlassTokens.paneRadius,
    this.blurSigma = 18,
    this.enableBlur = true,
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
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final resolvedTint = widget.tintColor ??
        (isDark
            ? DesktopDarkLiquidGlassTokens.navSurface
            : DesktopLiquidGlassTokens.navSurface);
    final resolvedShadows = widget.shadows ??
        (isDark
            ? DesktopDarkLiquidGlassTokens.paneShadow
            : DesktopLiquidGlassTokens.paneShadow);

    final radius = BorderRadius.circular(widget.borderRadius);
    final shape = RoundedSuperellipseBorder(borderRadius: radius);
    final topSheen = Colors.white.withValues(
      alpha:
          ((isDark ? 0.05 : 0.18) * widget.specularIntensity).clamp(0.0, 0.30),
    );

    final foreground = CustomPaint(
      foregroundPainter: _LiquidGlassRimPainter(
        borderRadius: widget.borderRadius,
        strokeWidth: widget.borderWidth,
        specularIntensity: widget.specularIntensity,
        accentTint: widget.accentTint,
        isDark: isDark,
        cursorNotifier: widget.enableCursorSpecular ? _cursorLocal : null,
      ),
      child: widget.padding != null
          ? Padding(padding: widget.padding!, child: widget.child)
          : widget.child,
    );

    Widget surface = DecoratedBox(
      decoration: ShapeDecoration(
        shape: shape,
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: <Color>[
            Color.alphaBlend(topSheen, resolvedTint),
            resolvedTint,
          ],
        ),
      ),
      child: foreground,
    );

    if (widget.enableBlur && widget.blurSigma > 0) {
      final vibrancyFilter = ImageFilter.compose(
        outer: ImageFilter.blur(
          sigmaX: widget.blurSigma,
          sigmaY: widget.blurSigma,
          tileMode: TileMode.clamp,
        ),
        inner: ColorFilter.matrix(_appleVibrancyMatrix(isDark: isDark)),
      );
      surface = BackdropFilter(
        filter: vibrancyFilter,
        child: surface,
      );
    }

    Widget framed = DecoratedBox(
      decoration: ShapeDecoration(
        shape: shape,
        shadows: resolvedShadows,
      ),
      child: ClipRSuperellipse(
        borderRadius: radius,
        child: surface,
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

/// 单层轻薄水晶液态玻璃胶囊（不叠双层边框，直接走 `liquid_glass_renderer` `ios27Regular`
/// 低白度微磨砂 + `GlassGlow` + `LiquidStretch`，轻盈如水滴）。
class LiquidGlassRefractionPill extends StatelessWidget {
  const LiquidGlassRefractionPill({
    required this.child,
    super.key,
    this.borderRadius = 20,
    this.refractionHeight = 12,
    this.refractionAmount = 36,
    this.dispersion = 0.14,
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
          glowColor: Colors.white.withValues(alpha: isDark ? 0.18 : 0.34),
          glowRadius: 0.85,
          hitTestBehavior: HitTestBehavior.translucent,
          child: inner,
        ),
      );
    }

    Widget glass = LiquidGlassLayer(
      settings: LiquidGlassSettings.ios27Regular(
        brightness: brightness,
        tintAmount: tintAmount ?? (isDark ? 0.20 : 0.14),
      ).copyWith(
        refractionHeight: refractionHeight,
        refractionAmount: refractionAmount,
        dispersion: dispersion,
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
        interactionScale: 1.02,
        stretch: 0.14,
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
    this.refractionHeight = 12,
    this.refractionAmount = 36,
    this.dispersion = 0.14,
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
        tintAmount: tintAmount ?? (isDark ? 0.20 : 0.14),
      ).copyWith(
        refractionHeight: refractionHeight,
        refractionAmount: refractionAmount,
        dispersion: dispersion,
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
                interactionScale: 1.02,
                stretch: 0.14,
                resistance: 0.12,
                hitTestBehavior: HitTestBehavior.translucent,
                child: LiquidGlass.grouped(
                  shape: LiquidRoundedSuperellipse(borderRadius: borderRadius),
                  shadows: resolvedShadows,
                  child: GlassGlowLayer(
                    child: GlassGlow(
                      glowColor:
                          Colors.white.withValues(alpha: isDark ? 0.18 : 0.34),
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

/// 极细单层 1px 镜面发丝描边 + 轻柔鼠标追光（杜绝厚边框与双层塑料框感）。
class _LiquidGlassRimPainter extends CustomPainter {
  _LiquidGlassRimPainter({
    required this.borderRadius,
    required this.strokeWidth,
    required this.specularIntensity,
    required this.isDark,
    this.accentTint,
    this.cursorNotifier,
  }) : super(repaint: cursorNotifier);

  final double borderRadius;
  final double strokeWidth;
  final double specularIntensity;
  final bool isDark;
  final Color? accentTint;
  final ValueNotifier<Offset?>? cursorNotifier;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) {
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

    final intensity = specularIntensity.clamp(0.2, 1.25);
    final glintPeak = Colors.white.withValues(
      alpha: ((isDark ? 0.22 : 0.82) * intensity).clamp(0.0, 0.90),
    );
    final midSoft = Colors.white.withValues(
      alpha: ((isDark ? 0.05 : 0.22) * intensity).clamp(0.0, 0.42),
    );
    final oppositeSoft = (accentTint ?? Colors.white).withValues(
      alpha: ((isDark ? 0.14 : 0.50) * intensity).clamp(0.0, 0.68),
    );

    final rimPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..shader = LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: <Color>[glintPeak, midSoft, oppositeSoft],
        stops: const <double>[0.0, 0.48, 1.0],
      ).createShader(rect);
    canvas.drawRSuperellipse(superellipse, rimPaint);

    // 极轻外缘发丝线（仅 0.5px，勾勒玻璃物理边缘但不显厚）
    final outerPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.5
      ..color = isDark ? const Color(0x40000000) : const Color(0x140F172A);
    canvas.drawRSuperellipse(superellipse, outerPaint);

    // 鼠标跟随轻柔高光
    final cursor = cursorNotifier?.value;
    if (cursor != null) {
      final glowRadius = (size.shortestSide * 0.5).clamp(90.0, 220.0);
      final cursorPaint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = strokeWidth + 0.3
        ..shader = RadialGradient(
          center: Alignment(
            (cursor.dx / size.width) * 2 - 1,
            (cursor.dy / size.height) * 2 - 1,
          ),
          radius: glowRadius / size.longestSide,
          colors: <Color>[
            Colors.white.withValues(alpha: isDark ? 0.38 : 0.88),
            Colors.white.withValues(alpha: 0),
          ],
        ).createShader(rect);
      canvas.drawRSuperellipse(superellipse, cursorPaint);
    }
  }

  @override
  bool shouldRepaint(covariant _LiquidGlassRimPainter oldDelegate) =>
      oldDelegate.borderRadius != borderRadius ||
      oldDelegate.strokeWidth != strokeWidth ||
      oldDelegate.specularIntensity != specularIntensity ||
      oldDelegate.isDark != isDark ||
      oldDelegate.accentTint != accentTint ||
      oldDelegate.cursorNotifier != cursorNotifier;
}
