import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';
import 'package:liquid_glass_renderer/liquid_glass_renderer.dart';

/// 液态玻璃底层背景来源（纯净银雾 / Windows 11 原生 DWM 透视桌面）。
enum DesktopGlassBackdropMode {
  /// 极简中性银雾画布 + 物理微粒防色带（无彩色壁纸干扰，全系统一致，默认）。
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
/// 对齐 iOS 26 / macOS Tahoe Liquid Glass 设计哲学：
/// - 底层采用克制的中性银雾画布 + 顶光微渐与物理蚀刻微粒（`RepaintBoundary` 静态缓存），
///   不铺花哨彩色壁纸，亦可于 Windows 11 切换原生 DWM Mica / Acrylic 透视真实桌面；
/// - 宏观玻璃岛采用 Apple 连续曲率超椭圆（`ClipRSuperellipse` / `RSuperellipse`）、
///   `BackdropFilter` 模糊、明度层级与 **鼠标跟随动态镜面高光描边**；
/// - 核心悬浮控件（底部格式条 / 顶栏命令胶囊）接入 `liquid_glass_renderer` 的
///   `ios27Regular` + 微色散（`dispersion`）+ `GlassGlow` 按压内发光 + `LiquidStretch`
///   果冻弹性反馈 + `LiquidGlassBlendGroup` 流体液滴融合，直接折射底层笔记内容。
class DesktopLiquidGlassTokens {
  const DesktopLiquidGlassTokens._();

  // ── 浅色纯净银雾底图（中性冷银建筑底色，让纯白通透玻璃岛自然浮起） ────────
  static const Color backdropBase = Color(0xFFE3E7EE);
  static const Color backdropTop = Color(0xFFEDF0F5);
  static const Color backdropBottom = Color(0xFFE8ECF2);

  // ── 浅色玻璃表面透明度（侧栏轻透、列表凹槽留呼吸感、卡片晶白、书写面高净度） ─
  static const Color titleBarSurface = Color(0x00FFFFFF);
  static const Color navSurface = Color(0xA6FFFFFF);
  static const Color listSurface = Color(0x72FFFFFF);
  static const Color noteCardSurface = Color(0xE8FFFFFF);
  static const Color noteCardHoverSurface = Color(0xF7FFFFFF);
  static const Color noteCardBorder = Color(0xF5FFFFFF);
  static const Color paperSurface = Color(0xDEFFFFFF);
  static const Color elevatedSurface = Color(0xCCFFFFFF);
  static const Color hairline = Color(0xA8FFFFFF);
  static const Color subtleDivider = Color(0x16151B22);

  // ── 浅色清晰墨色 ───────────────────────────────────────────────────────
  static const Color inkPrimary = Color(0xFF151B22);
  static const Color inkSecondary = Color(0xFF475361);
  static const Color inkTertiary = Color(0xFF748190);

  // ── 几何圆角 ───────────────────────────────────────────────────────────
  static const double paneRadius = 20;
  static const double cardRadius = 15;
  static const double pillRadius = 999;
  static const double menuRadius = 15;
  static const double modalRadius = 22;

  // ── 浅色玻璃漫反射投影 ─────────────────────────────────────────────────
  static const List<BoxShadow> paneShadow = <BoxShadow>[
    BoxShadow(
      color: Color(0x14102234),
      blurRadius: 26,
      offset: Offset(0, 8),
    ),
    BoxShadow(
      color: Color(0x080F1D2C),
      blurRadius: 6,
      offset: Offset(0, 2),
    ),
  ];

  static const List<BoxShadow> floatingPillShadow = <BoxShadow>[
    BoxShadow(
      color: Color(0x200E2235),
      blurRadius: 28,
      offset: Offset(0, 10),
    ),
    BoxShadow(
      color: Color(0x0D0E2235),
      blurRadius: 6,
      offset: Offset(0, 2),
    ),
  ];

  static const List<BoxShadow> cardShadow = <BoxShadow>[
    BoxShadow(
      color: Color(0x0F122234),
      blurRadius: 14,
      offset: Offset(0, 4),
    ),
  ];

  static const List<BoxShadow> selectedCardShadow = <BoxShadow>[
    BoxShadow(
      color: Color(0x222C9678),
      blurRadius: 18,
      offset: Offset(0, 6),
    ),
  ];
}

/// Windows 桌面端「深色液态玻璃（Dark Liquid Glass）」视觉色板。
class DesktopDarkLiquidGlassTokens {
  const DesktopDarkLiquidGlassTokens._();

  // ── 深色纯净炭灰底图（无彩色光斑，纯净曜石炭灰衬托烟熏玻璃边缘高光） ───────
  static const Color backdropBase = Color(0xFF0C0F14);
  static const Color backdropTop = Color(0xFF13171F);
  static const Color backdropBottom = Color(0xFF0F131A);

  // ── 深色烟熏玻璃表面 ───────────────────────────────────────────────────
  static const Color titleBarSurface = Color(0x00000000);
  static const Color navSurface = Color(0xA0161A21);
  static const Color listSurface = Color(0x7811151B);
  static const Color noteCardSurface = Color(0xBA1E232C);
  static const Color noteCardHoverSurface = Color(0xD8272E3A);
  static const Color noteCardBorder = Color(0x2EFFFFFF);
  static const Color paperSurface = Color(0xCC161A22);
  static const Color elevatedSurface = Color(0xCC1A202A);
  static const Color hairline = Color(0x26FFFFFF);
  static const Color subtleDivider = Color(0x1FFFFFFF);

  // ── 深色清晰墨色 ───────────────────────────────────────────────────────
  static const Color inkPrimary = Color(0xFFF2F6FA);
  static const Color inkSecondary = Color(0xFFAAB6C6);
  static const Color inkTertiary = Color(0xFF7B899C);

  // ── 深色玻璃投影 ───────────────────────────────────────────────────────
  static const List<BoxShadow> paneShadow = <BoxShadow>[
    BoxShadow(
      color: Color(0x52000000),
      blurRadius: 28,
      offset: Offset(0, 10),
    ),
    BoxShadow(
      color: Color(0x29000000),
      blurRadius: 6,
      offset: Offset(0, 2),
    ),
  ];

  static const List<BoxShadow> floatingPillShadow = <BoxShadow>[
    BoxShadow(
      color: Color(0x66000000),
      blurRadius: 30,
      offset: Offset(0, 12),
    ),
    BoxShadow(
      color: Color(0x33000000),
      blurRadius: 8,
      offset: Offset(0, 2),
    ),
  ];

  static const List<BoxShadow> cardShadow = <BoxShadow>[
    BoxShadow(
      color: Color(0x33000000),
      blurRadius: 14,
      offset: Offset(0, 4),
    ),
  ];

  static const List<BoxShadow> selectedCardShadow = <BoxShadow>[
    BoxShadow(
      color: Color(0x3847B995),
      blurRadius: 18,
      offset: Offset(0, 6),
    ),
  ];
}

/// 液态玻璃底层环境光画布：
/// - 纯净银雾模式：渲染克制的中性银雾/曜石炭灰底色 + 顶光微渐与物理磨砂微粒
///   （静态 `RepaintBoundary` 缓存，零彩色壁纸干扰）；
/// - 系统 DWM 透视模式（[systemBackdropActive] 为 true）：仅保留一层极淡通透玻璃雾膜与微粒，
///   让真实的 Windows 桌面壁纸与背后窗口透过窗口材质折射出来。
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
    final rect = Offset.zero & size;

    if (systemBackdropActive) {
      // 系统 DWM Mica / Acrylic 生效时，保持主底图透明，仅铺一层极淡柔光薄膜增强文字对比度。
      final veilPaint = Paint()
        ..shader = LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: isDark
              ? <Color>[
                  const Color(0xFF0E1520).withValues(alpha: 0.24),
                  const Color(0xFF101824).withValues(alpha: 0.16),
                ]
              : <Color>[
                  Colors.white.withValues(alpha: 0.22),
                  const Color(0xFFEAF2F8).withValues(alpha: 0.14),
                ],
        ).createShader(rect);
      canvas.drawRect(rect, veilPaint);
      _paintMicroGrain(canvas, size, isDark: isDark, alphaScale: 0.65);
      return;
    }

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
        stops: const <double>[0.0, 0.54, 1.0],
      ).createShader(rect);
    canvas.drawRect(rect, basePaint);

    // 极克制的无色顶光漫射（模拟自然天光轻洒在玻璃面板顶部，无任何彩色色斑）。
    final longest = size.longestSide <= 0 ? 1200.0 : size.longestSide;
    final skylightCenter = Offset(size.width * 0.5, -size.height * 0.14);
    final skylightPaint = Paint()
      ..shader = RadialGradient(
        colors: isDark
            ? <Color>[
                const Color(0xFFD8E0EC).withValues(alpha: 0.055),
                const Color(0xFFD8E0EC).withValues(alpha: 0.015),
                Colors.transparent,
              ]
            : <Color>[
                Colors.white.withValues(alpha: 0.55),
                Colors.white.withValues(alpha: 0.18),
                Colors.transparent,
              ],
        stops: const <double>[0.0, 0.45, 1.0],
      ).createShader(
        Rect.fromCircle(center: skylightCenter, radius: longest * 0.62),
      );
    canvas.drawRect(rect, skylightPaint);

    // 物理磨砂微粒层：消除大屏 8-bit 渐变色带，赋予实体蚀刻磨砂触感（仅随尺寸重绘一次）。
    _paintMicroGrain(canvas, size, isDark: isDark, alphaScale: 0.85);
  }

  static void _paintMicroGrain(
    Canvas canvas,
    Size size, {
    required bool isDark,
    required double alphaScale,
  }) {
    if (size.isEmpty) {
      return;
    }
    // 确定性 LCG 伪随机微粒：无额外贴图资源，随 RepaintBoundary 一次光栅化缓存。
    final area = size.width * size.height;
    final count = (area / 520).round().clamp(400, 2600);
    final brightPaint = Paint()
      ..color = Colors.white.withValues(
        alpha: (isDark ? 0.032 : 0.048) * alphaScale,
      )
      ..strokeWidth = 1.0;
    final darkPaint = Paint()
      ..color = Colors.black.withValues(
        alpha: (isDark ? 0.045 : 0.018) * alphaScale,
      )
      ..strokeWidth = 1.0;

    var seed = 0x5F3759DF;
    int nextRand() {
      seed = (seed * 1664525 + 1013904223) & 0x7FFFFFFF;
      return seed;
    }

    for (var i = 0; i < count; i++) {
      final x = (nextRand() / 0x7FFFFFFF) * size.width;
      final y = (nextRand() / 0x7FFFFFFF) * size.height;
      final isBright = (nextRand() & 1) == 0;
      canvas.drawRect(
        Rect.fromLTWH(x, y, 1.2, 1.2),
        isBright ? brightPaint : darkPaint,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _LiquidGlassBackdropPainter oldDelegate) =>
      oldDelegate.isDark != isDark ||
      oldDelegate.systemBackdropActive != systemBackdropActive;
}

/// 液态玻璃光学表面：
/// - 连续曲率 Apple 超椭圆（`ClipRSuperellipse` + `RoundedSuperellipseBorder`）；
/// - 可选 `BackdropFilter` 磨砂模糊 + 顶部折射高光渐变；
/// - 鼠标跟随动态镜面高光描边（通过 `ValueNotifier<Offset?>` 驱动局部重绘，零树重建）。
class LiquidGlassSurface extends StatefulWidget {
  const LiquidGlassSurface({
    required this.child,
    super.key,
    this.borderRadius = DesktopLiquidGlassTokens.paneRadius,
    this.blurSigma = 22,
    this.enableBlur = true,
    this.enableCursorSpecular = true,
    this.tintColor,
    this.accentTint,
    this.specularIntensity = 1.0,
    this.borderWidth = 1.15,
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
          ((isDark ? 0.10 : 0.48) * widget.specularIntensity).clamp(0.0, 0.72),
    );
    final midSheen = Colors.white.withValues(
      alpha:
          ((isDark ? 0.02 : 0.08) * widget.specularIntensity).clamp(0.0, 0.30),
    );
    final bottomGlow = (widget.accentTint ??
            (isDark ? const Color(0xFF28303D) : const Color(0xFFE4E9F0)))
        .withValues(
      alpha:
          ((isDark ? 0.08 : 0.12) * widget.specularIntensity).clamp(0.0, 0.25),
    );

    Widget body = DecoratedBox(
      decoration: ShapeDecoration(
        shape: shape,
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: <Color>[
            Color.alphaBlend(topSheen, resolvedTint),
            Color.alphaBlend(midSheen, resolvedTint),
            Color.alphaBlend(bottomGlow, resolvedTint),
          ],
          stops: const <double>[0.0, 0.42, 1.0],
        ),
      ),
      child: CustomPaint(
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
      ),
    );

    if (widget.enableBlur && widget.blurSigma > 0) {
      body = BackdropFilter(
        filter: ImageFilter.blur(
          sigmaX: widget.blurSigma,
          sigmaY: widget.blurSigma,
        ),
        child: body,
      );
    }

    Widget framed = DecoratedBox(
      decoration: ShapeDecoration(
        shape: shape,
        shadows: resolvedShadows,
      ),
      child: ClipRSuperellipse(
        borderRadius: radius,
        child: body,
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

/// 真实边缘光学折射液态玻璃胶囊（接入 `liquid_glass_renderer` 的 `ios27Regular` +
/// 微色散 `dispersion` + `GlassGlow` 按压内部溢光 + `LiquidStretch` 果冻弹性反馈）。
class LiquidGlassRefractionPill extends StatelessWidget {
  const LiquidGlassRefractionPill({
    required this.child,
    super.key,
    this.borderRadius = 20,
    this.refractionHeight = 10,
    this.refractionAmount = 32,
    this.dispersion = 0.18,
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
          glowColor: Colors.white.withValues(alpha: isDark ? 0.22 : 0.42),
          glowRadius: 0.9,
          hitTestBehavior: HitTestBehavior.translucent,
          child: inner,
        ),
      );
    }

    Widget glass = LiquidGlassLayer(
      settings: LiquidGlassSettings.ios27Regular(
        brightness: brightness,
        tintAmount: tintAmount ?? (isDark ? 0.38 : 0.32),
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
        interactionScale: 1.022,
        stretch: 0.16,
        resistance: 0.12,
        hitTestBehavior: HitTestBehavior.translucent,
        child: glass,
      );
    }

    return glass;
  }
}

/// 流体液滴融合胶囊组（`LiquidGlassLayer` + `LiquidGlassBlendGroup`）：
/// 共享单次 Backdrop 采样，让相邻的多个液态玻璃胶囊在边界处呈现水银般的有机粘连融合。
class LiquidGlassBlendCluster extends StatelessWidget {
  const LiquidGlassBlendCluster({
    required this.children,
    super.key,
    this.spacing = 6,
    this.blend = 16,
    this.borderRadius = 20,
    this.refractionHeight = 10,
    this.refractionAmount = 32,
    this.dispersion = 0.18,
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
        tintAmount: tintAmount ?? (isDark ? 0.38 : 0.32),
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
                interactionScale: 1.022,
                stretch: 0.16,
                resistance: 0.12,
                hitTestBehavior: HitTestBehavior.translucent,
                child: LiquidGlass.grouped(
                  shape: LiquidRoundedSuperellipse(borderRadius: borderRadius),
                  shadows: resolvedShadows,
                  child: GlassGlowLayer(
                    child: GlassGlow(
                      glowColor:
                          Colors.white.withValues(alpha: isDark ? 0.22 : 0.42),
                      glowRadius: 0.9,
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

/// 绘制液态玻璃标志性的连续曲率超椭圆镜面描边 + 鼠标跟随动态高光。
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

    final intensity = specularIntensity.clamp(0.2, 1.4);
    final highlightTop = Colors.white.withValues(
      alpha: ((isDark ? 0.34 : 0.94) * intensity).clamp(0.0, 1.0),
    );
    final sideMid = Colors.white.withValues(
      alpha: ((isDark ? 0.12 : 0.36) * intensity).clamp(0.0, 0.7),
    );
    final lowMid = Colors.white.withValues(
      alpha: ((isDark ? 0.06 : 0.22) * intensity).clamp(0.0, 0.5),
    );
    final bottomBounce = (accentTint ?? Colors.white).withValues(
      alpha: ((isDark ? 0.20 : 0.62) * intensity).clamp(0.0, 0.85),
    );

    final rimPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..shader = LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: <Color>[
          highlightTop,
          sideMid,
          lowMid,
          bottomBounce,
        ],
        stops: const <double>[0.0, 0.36, 0.68, 1.0],
      ).createShader(rect);

    canvas.drawRSuperellipse(superellipse, rimPaint);

    // 鼠标跟随动态高光：仅在指针落于面板内时叠加一道柔白径向反光沿着超椭圆边缘流动。
    final cursor = cursorNotifier?.value;
    if (cursor != null) {
      final glowRadius = (size.shortestSide * 0.55).clamp(110.0, 260.0);
      final cursorPaint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = strokeWidth + 0.55
        ..shader = RadialGradient(
          center: Alignment(
            (cursor.dx / size.width) * 2 - 1,
            (cursor.dy / size.height) * 2 - 1,
          ),
          radius: glowRadius / size.longestSide,
          colors: <Color>[
            Colors.white.withValues(alpha: isDark ? 0.62 : 1.0),
            Colors.white.withValues(alpha: isDark ? 0.20 : 0.42),
            Colors.white.withValues(alpha: 0),
          ],
          stops: const <double>[0.0, 0.45, 1.0],
        ).createShader(rect);
      canvas.drawRSuperellipse(superellipse, cursorPaint);
    }

    // 极细外缘轮廓线：防止纯白/纯暗边缘与背景融化，保持物理玻璃厚度感
    final outerPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.6
      ..color = isDark ? const Color(0x40000000) : const Color(0x16142334);
    canvas.drawRSuperellipse(superellipse, outerPaint);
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
