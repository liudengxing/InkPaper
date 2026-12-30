import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';
import 'package:liquid_glass_renderer/liquid_glass_renderer.dart';

/// 液态玻璃底层背景来源（内置柔雾极光 / Windows 11 原生 DWM 透视桌面）。
enum DesktopGlassBackdropMode {
  /// 内置四角极光柔雾 + 物理微粒防色带画布（全系统一致，默认）。
  aurora('内置极光'),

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
/// 对齐 iOS 26 / macOS Tahoe Liquid Glass 及主流开源实现：
/// - 底层铺设低饱和度极光柔雾 + 物理微粒防色带噪点画布（`RepaintBoundary` 静态缓存），
///   亦可在 Windows 11 切换为原生 DWM Mica / Acrylic 透视真实桌面壁纸；
/// - 宏观玻璃岛采用 Apple 连续曲率超椭圆（`ClipRSuperellipse` / `RSuperellipse`）、
///   `BackdropFilter` 模糊，以及 **鼠标跟随动态镜面高光描边**（仅重绘局部 1.2px 边线）；
/// - 核心悬浮控件（底部格式条 / 顶栏命令胶囊）接入 `liquid_glass_renderer` 的
///   `ios27Regular` + 微色散（`dispersion`）+ `GlassGlow` 按压内发光 + `LiquidStretch`
///   果冻弹性反馈 + `LiquidGlassBlendGroup` 流体液滴融合。
class DesktopLiquidGlassTokens {
  const DesktopLiquidGlassTokens._();

  // ── 浅色环境底图（冷瓷珠光 + 四角均衡玉青/冰蓝/淡紫/暖珠光柔雾） ─────────
  static const Color backdropBase = Color(0xFFE7EFF6);
  static const Color backdropJadeOrb = Color(0xFF82DEC2);
  static const Color backdropSkyOrb = Color(0xFF8CCBFF);
  static const Color backdropAquaOrb = Color(0xFFA6E5DB);
  static const Color backdropWisteriaOrb = Color(0xFFC8BEF8);
  static const Color backdropPearlOrb = Color(0xFFF7DFCA);

  // ── 浅色玻璃表面透明度（底板清透、卡片晶白、书写面高净度） ────────────────
  static const Color titleBarSurface = Color(0x00FFFFFF);
  static const Color navSurface = Color(0x78FFFFFF);
  static const Color listSurface = Color(0x54FFFFFF);
  static const Color noteCardSurface = Color(0xCCFFFFFF);
  static const Color noteCardHoverSurface = Color(0xEBFFFFFF);
  static const Color noteCardBorder = Color(0xDBFFFFFF);
  static const Color paperSurface = Color(0xC4FFFFFF);
  static const Color elevatedSurface = Color(0xB8FFFFFF);
  static const Color hairline = Color(0x96FFFFFF);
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

  // ── 深色星云极光底图（深海曜石 + 翠玉/靛蓝/紫罗兰微光） ──────────────────
  static const Color backdropBase = Color(0xFF0B1018);
  static const Color backdropJadeOrb = Color(0xFF17725D);
  static const Color backdropSkyOrb = Color(0xFF1C5394);
  static const Color backdropAquaOrb = Color(0xFF165B6B);
  static const Color backdropWisteriaOrb = Color(0xFF3E2D7A);
  static const Color backdropPearlOrb = Color(0xFF4F314C);

  // ── 深色烟熏玻璃表面 ───────────────────────────────────────────────────
  static const Color titleBarSurface = Color(0x00000000);
  static const Color navSurface = Color(0x8A141A24);
  static const Color listSurface = Color(0x6E111722);
  static const Color noteCardSurface = Color(0xA61D2533);
  static const Color noteCardHoverSurface = Color(0xCC253042);
  static const Color noteCardBorder = Color(0x2EFFFFFF);
  static const Color paperSurface = Color(0xBA141B25);
  static const Color elevatedSurface = Color(0xC21A2230);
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
/// - 内置极光模式：渲染四角极光柔雾 + 极细物理磨砂防色带微粒噪点（静态 `RepaintBoundary` 缓存）；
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
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: isDark
            ? const <Color>[
                Color(0xFF0A1219),
                DesktopDarkLiquidGlassTokens.backdropBase,
                Color(0xFF121022),
              ]
            : const <Color>[
                Color(0xFFE2F1EE),
                DesktopLiquidGlassTokens.backdropBase,
                Color(0xFFE9E6F6),
              ],
        stops: const <double>[0.0, 0.50, 1.0],
      ).createShader(rect);
    canvas.drawRect(rect, basePaint);

    final shortest = size.shortestSide <= 0 ? 800.0 : size.shortestSide;
    void drawOrb(
      Offset fractionalCenter,
      double radiusFactor,
      Color color,
      double alpha,
    ) {
      final center = Offset(
        size.width * fractionalCenter.dx,
        size.height * fractionalCenter.dy,
      );
      final radius = shortest * radiusFactor;
      final paint = Paint()
        ..shader = RadialGradient(
          colors: <Color>[
            color.withValues(alpha: alpha),
            color.withValues(alpha: alpha * 0.36),
            color.withValues(alpha: 0),
          ],
          stops: const <double>[0.0, 0.52, 1.0],
        ).createShader(Rect.fromCircle(center: center, radius: radius));
      canvas.drawCircle(center, radius, paint);
    }

    if (isDark) {
      drawOrb(
        const Offset(0.08, 0.14),
        0.74,
        DesktopDarkLiquidGlassTokens.backdropJadeOrb,
        0.58,
      );
      drawOrb(
        const Offset(0.84, 0.12),
        0.74,
        DesktopDarkLiquidGlassTokens.backdropSkyOrb,
        0.58,
      );
      drawOrb(
        const Offset(0.62, 0.54),
        0.58,
        DesktopDarkLiquidGlassTokens.backdropAquaOrb,
        0.40,
      );
      drawOrb(
        const Offset(0.24, 0.88),
        0.68,
        DesktopDarkLiquidGlassTokens.backdropWisteriaOrb,
        0.54,
      );
      drawOrb(
        const Offset(0.88, 0.88),
        0.66,
        DesktopDarkLiquidGlassTokens.backdropPearlOrb,
        0.42,
      );
    } else {
      // 左上：玉青品牌雾光（呼应 InkPaper 青墨绿，透射过侧栏玻璃）
      drawOrb(
        const Offset(0.08, 0.14),
        0.74,
        DesktopLiquidGlassTokens.backdropJadeOrb,
        0.56,
      );
      // 右上：冰川天蓝（补强右半区顶栏与编辑器右上角的折射层次）
      drawOrb(
        const Offset(0.86, 0.12),
        0.74,
        DesktopLiquidGlassTokens.backdropSkyOrb,
        0.58,
      );
      // 右中：淡青水色雾光（让右侧书写岛与悬浮工具条周围也有通透色彩过渡）
      drawOrb(
        const Offset(0.64, 0.52),
        0.56,
        DesktopLiquidGlassTokens.backdropAquaOrb,
        0.40,
      );
      // 左下：淡紫罗兰雾（为中栏笔记卡片底部提供温柔折射）
      drawOrb(
        const Offset(0.24, 0.88),
        0.68,
        DesktopLiquidGlassTokens.backdropWisteriaOrb,
        0.54,
      );
      // 右下：微暖珠光（平衡冷色调，久写不冰冷）
      drawOrb(
        const Offset(0.90, 0.88),
        0.66,
        DesktopLiquidGlassTokens.backdropPearlOrb,
        0.58,
      );
    }

    // 物理磨砂微粒层：消除大屏 8-bit 渐变色带，赋予实体蚀刻磨砂触感（仅随尺寸重绘一次）。
    _paintMicroGrain(canvas, size, isDark: isDark, alphaScale: 1.0);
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
            (isDark ? const Color(0xFF3E6899) : const Color(0xFFD6E9FA)))
        .withValues(
      alpha:
          ((isDark ? 0.08 : 0.15) * widget.specularIntensity).clamp(0.0, 0.30),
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
