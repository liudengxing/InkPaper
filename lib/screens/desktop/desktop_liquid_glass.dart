import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';
import 'package:liquid_glass_renderer/liquid_glass_renderer.dart';

/// Windows 桌面端「浅色液态玻璃（Liquid Glass）」视觉色板与光学参数。
///
/// 对齐 iOS 26 / macOS Tahoe Liquid Glass 质感：
/// - 底层铺设低饱和度极光柔雾画布（静态 `RepaintBoundary` 缓存，零空转能耗），
///   四角与右中均衡分布柔雾光斑，为上层玻璃提供细腻自然的色彩折射；
/// - 宏观容器（悬浮侧栏 / 列表岛 / 书写岛 / 命令面板 / 弹窗）使用
///   `BackdropFilter` + 镜面高光描边；
/// - 核心悬浮控件（底部悬浮格式条 / 顶栏命令胶囊）在 Windows Impeller 下接入
///   `liquid_glass_renderer` 的 `ios27Regular` 真实倒角折射与高光反光；
/// - 高频滚动列表项不逐卡叠 `BackdropFilter`，仅用晶透玻璃渐变 + 镜面边框 + 柔影，
///   确保大库滚动与编辑输入保持满帧流畅。
class DesktopLiquidGlassTokens {
  const DesktopLiquidGlassTokens._();

  // ── 浅色环境底图（冷瓷珠光 + 四角均衡玉青/冰蓝/淡紫/暖珠光柔雾） ─────────
  static const Color backdropBase = Color(0xFFE7EFF6);
  static const Color backdropJadeOrb = Color(0xFF82DEC2);
  static const Color backdropSkyOrb = Color(0xFF8CCBFF);
  static const Color backdropAquaOrb = Color(0xFFA6E5DB);
  static const Color backdropWisteriaOrb = Color(0xFFC8BEF8);
  static const Color backdropPearlOrb = Color(0xFFF7DFCA);

  // ── 浅色玻璃表面透明度（层次清晰：底板清透、卡片晶白、书写面高净度） ─────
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
  static const double paneRadius = 18;
  static const double cardRadius = 14;
  static const double pillRadius = 999;
  static const double menuRadius = 14;
  static const double modalRadius = 20;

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

/// 液态玻璃底层环境光画布：自动适配浅色/深色极光色板，静态 `RepaintBoundary` 缓存。
class DesktopLiquidGlassBackdrop extends StatelessWidget {
  const DesktopLiquidGlassBackdrop({super.key});

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return RepaintBoundary(
      child: IgnorePointer(
        child: SizedBox.expand(
          child: CustomPaint(
            key: const ValueKey<String>('desktop-liquid-glass-backdrop'),
            painter: _LiquidGlassBackdropPainter(isDark: isDark),
          ),
        ),
      ),
    );
  }
}

class _LiquidGlassBackdropPainter extends CustomPainter {
  const _LiquidGlassBackdropPainter({required this.isDark});

  final bool isDark;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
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
      return;
    }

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

  @override
  bool shouldRepaint(covariant _LiquidGlassBackdropPainter oldDelegate) =>
      oldDelegate.isDark != isDark;
}

/// 液态玻璃光学表面：支持浅/深色自动适配、`BackdropFilter` 模糊、顶部折射高光与镜面描边。
class LiquidGlassSurface extends StatelessWidget {
  const LiquidGlassSurface({
    required this.child,
    super.key,
    this.borderRadius = DesktopLiquidGlassTokens.paneRadius,
    this.blurSigma = 22,
    this.enableBlur = true,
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
  final Color? tintColor;
  final Color? accentTint;
  final double specularIntensity;
  final double borderWidth;
  final List<BoxShadow>? shadows;
  final EdgeInsetsGeometry? padding;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final resolvedTint = tintColor ??
        (isDark
            ? DesktopDarkLiquidGlassTokens.navSurface
            : DesktopLiquidGlassTokens.navSurface);
    final resolvedShadows = shadows ??
        (isDark
            ? DesktopDarkLiquidGlassTokens.paneShadow
            : DesktopLiquidGlassTokens.paneShadow);

    final radius = BorderRadius.circular(borderRadius);
    final topSheen = Colors.white.withValues(
      alpha: ((isDark ? 0.10 : 0.48) * specularIntensity).clamp(0.0, 0.72),
    );
    final midSheen = Colors.white.withValues(
      alpha: ((isDark ? 0.02 : 0.08) * specularIntensity).clamp(0.0, 0.30),
    );
    final bottomGlow = (accentTint ??
            (isDark ? const Color(0xFF3E6899) : const Color(0xFFD6E9FA)))
        .withValues(
      alpha: ((isDark ? 0.08 : 0.15) * specularIntensity).clamp(0.0, 0.30),
    );

    Widget body = DecoratedBox(
      decoration: BoxDecoration(
        color: resolvedTint,
        borderRadius: radius,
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
          borderRadius: borderRadius,
          strokeWidth: borderWidth,
          specularIntensity: specularIntensity,
          accentTint: accentTint,
          isDark: isDark,
        ),
        child:
            padding != null ? Padding(padding: padding!, child: child) : child,
      ),
    );

    if (enableBlur && blurSigma > 0) {
      body = BackdropFilter(
        filter: ImageFilter.blur(sigmaX: blurSigma, sigmaY: blurSigma),
        child: body,
      );
    }

    return DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: radius,
        boxShadow: resolvedShadows,
      ),
      child: ClipRRect(
        borderRadius: radius,
        child: body,
      ),
    );
  }
}

/// 真实边缘光学折射液态玻璃胶囊（接入 `liquid_glass_renderer` 的 `ios27Regular` 预设）。
///
/// 在 Windows Impeller（OpenGLES）上呈现与移动端底栏同款的倒角透镜折射 + 边缘高光；
/// 在测试或非 Impeller 环境下自动安全降级为 `FakeGlass`，不崩溃且保持通透外观。
class LiquidGlassRefractionPill extends StatelessWidget {
  const LiquidGlassRefractionPill({
    required this.child,
    super.key,
    this.borderRadius = 20,
    this.refractionHeight = 10,
    this.refractionAmount = 32,
    this.tintAmount,
    this.shadows,
  });

  final Widget child;
  final double borderRadius;
  final double refractionHeight;
  final double refractionAmount;
  final double? tintAmount;
  final List<BoxShadow>? shadows;

  @override
  Widget build(BuildContext context) {
    final brightness = Theme.of(context).brightness;
    final isDark = brightness == Brightness.dark;
    final resolvedShadows = shadows ??
        (isDark
            ? DesktopDarkLiquidGlassTokens.floatingPillShadow
            : DesktopLiquidGlassTokens.floatingPillShadow);

    return LiquidGlassLayer(
      settings: LiquidGlassSettings.ios27Regular(
        brightness: brightness,
        tintAmount: tintAmount ?? (isDark ? 0.38 : 0.32),
      ).copyWith(
        refractionHeight: refractionHeight,
        refractionAmount: refractionAmount,
      ),
      defaultAppearance:
          LiquidGlassAppearance.ios27Regular(brightness: brightness),
      child: LiquidGlass(
        shape: LiquidRoundedSuperellipse(borderRadius: borderRadius),
        shadows: resolvedShadows,
        child: Material(
          color: Colors.transparent,
          child: child,
        ),
      ),
    );
  }
}

/// 绘制液态玻璃标志性的镜面渐变描边（左上强白高光 → 侧边透明玻璃 → 右下折射回光）。
class _LiquidGlassRimPainter extends CustomPainter {
  const _LiquidGlassRimPainter({
    required this.borderRadius,
    required this.strokeWidth,
    required this.specularIntensity,
    required this.isDark,
    this.accentTint,
  });

  final double borderRadius;
  final double strokeWidth;
  final double specularIntensity;
  final bool isDark;
  final Color? accentTint;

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
    final rrect =
        RRect.fromRectAndRadius(rect, Radius.circular(effectiveRadius));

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

    canvas.drawRRect(rrect, rimPaint);

    // 极细外缘轮廓线：防止纯白/纯暗边缘与背景融化，保持物理玻璃厚度感
    final outerPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.6
      ..color = isDark ? const Color(0x40000000) : const Color(0x16142334);
    canvas.drawRRect(rrect, outerPaint);
  }

  @override
  bool shouldRepaint(covariant _LiquidGlassRimPainter oldDelegate) =>
      oldDelegate.borderRadius != borderRadius ||
      oldDelegate.strokeWidth != strokeWidth ||
      oldDelegate.specularIntensity != specularIntensity ||
      oldDelegate.isDark != isDark ||
      oldDelegate.accentTint != accentTint;
}
