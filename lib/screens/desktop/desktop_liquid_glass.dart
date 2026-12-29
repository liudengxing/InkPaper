import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';

/// Windows 桌面端「液态玻璃（Liquid Glass）」视觉色板与光学参数。
///
/// 对齐 iOS 26 / macOS Tahoe Liquid Glass 质感：
/// - 底层铺设低饱和度极光柔雾画布（静态 `RepaintBoundary` 缓存，零空转能耗），
///   为上层半透明玻璃提供自然漫反射与柔和折射色差；
/// - 宏观容器（顶栏 / 悬浮侧栏 / 列表岛 / 书写岛 / 悬浮工具条 / 命令面板）使用
///   `BackdropFilter` + 镜面高光描边（左上纯白强高光 → 侧面半透冰银 → 右下微弱回光）；
/// - 高频滚动列表项不逐卡叠 `BackdropFilter`，仅用半透玻璃渐变 + 镜面边框 + 柔影，
///   确保大库滚动与编辑输入保持满帧流畅。
class DesktopLiquidGlassTokens {
  const DesktopLiquidGlassTokens._();

  // ── 环境底图（浅色冷瓷珠光 + 玉青/冰蓝/淡紫柔雾光斑） ───────────────────
  static const Color backdropBase = Color(0xFFEAF0F5);
  static const Color backdropJadeOrb = Color(0xFF9DE3CE);
  static const Color backdropSkyOrb = Color(0xFFB7DCFF);
  static const Color backdropWisteriaOrb = Color(0xFFDAD2F8);
  static const Color backdropPearlOrb = Color(0xFFF6EBE0);

  // ── 玻璃表面透明度（兼顾通透感与长文可读性） ────────────────────────────
  static const Color titleBarSurface = Color(0x78FFFFFF);
  static const Color navSurface = Color(0x80FFFFFF);
  static const Color listSurface = Color(0x6CFFFFFF);
  static const Color noteCardSurface = Color(0xAEFFFFFF);
  static const Color noteCardHoverSurface = Color(0xDBFFFFFF);
  static const Color noteCardBorder = Color(0xC7FFFFFF);
  static const Color paperSurface = Color(0xCCFFFFFF);
  static const Color elevatedSurface = Color(0xBDFFFFFF);
  static const Color hairline = Color(0x8CFFFFFF);
  static const Color subtleDivider = Color(0x18151B22);

  // ── 清晰墨色（玻璃之上保持高对比度） ───────────────────────────────────
  static const Color inkPrimary = Color(0xFF151B22);
  static const Color inkSecondary = Color(0xFF475361);
  static const Color inkTertiary = Color(0xFF748190);

  // ── 几何圆角 ───────────────────────────────────────────────────────────
  static const double paneRadius = 18;
  static const double cardRadius = 14;
  static const double pillRadius = 999;
  static const double menuRadius = 14;
  static const double modalRadius = 20;

  // ── 玻璃漫反射投影 ─────────────────────────────────────────────────────
  static const List<BoxShadow> paneShadow = <BoxShadow>[
    BoxShadow(
      color: Color(0x12102030),
      blurRadius: 24,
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
      color: Color(0x1C0E2235),
      blurRadius: 26,
      offset: Offset(0, 10),
    ),
    BoxShadow(
      color: Color(0x0C0E2235),
      blurRadius: 6,
      offset: Offset(0, 2),
    ),
  ];

  static const List<BoxShadow> cardShadow = <BoxShadow>[
    BoxShadow(
      color: Color(0x0D122234),
      blurRadius: 12,
      offset: Offset(0, 4),
    ),
  ];

  static const List<BoxShadow> selectedCardShadow = <BoxShadow>[
    BoxShadow(
      color: Color(0x1A2C9678),
      blurRadius: 16,
      offset: Offset(0, 6),
    ),
  ];
}

/// 液态玻璃底层环境光画布：静态渲染并包在 [RepaintBoundary] 内，不占用空转帧率。
class DesktopLiquidGlassBackdrop extends StatelessWidget {
  const DesktopLiquidGlassBackdrop({super.key});

  @override
  Widget build(BuildContext context) {
    return const RepaintBoundary(
      child: IgnorePointer(
        child: SizedBox.expand(
          child: CustomPaint(
            key: ValueKey<String>('desktop-liquid-glass-backdrop'),
            painter: _LiquidGlassBackdropPainter(),
          ),
        ),
      ),
    );
  }
}

class _LiquidGlassBackdropPainter extends CustomPainter {
  const _LiquidGlassBackdropPainter();

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    // 基底：极淡冷瓷到珠光渐变
    final basePaint = Paint()
      ..shader = const LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: <Color>[
          Color(0xFFE7F2F0),
          DesktopLiquidGlassTokens.backdropBase,
          Color(0xFFEAEAF5),
        ],
        stops: <double>[0.0, 0.52, 1.0],
      ).createShader(rect);
    canvas.drawRect(rect, basePaint);

    // 柔雾环境光斑：赋予上方玻璃真实的色彩折射与景深层次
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
            color.withValues(alpha: alpha * 0.35),
            color.withValues(alpha: 0),
          ],
          stops: const <double>[0.0, 0.5, 1.0],
        ).createShader(Rect.fromCircle(center: center, radius: radius));
      canvas.drawCircle(center, radius, paint);
    }

    // 左上：玉青品牌雾光（呼应 InkPaper 青墨绿，透射过侧栏玻璃）
    drawOrb(
      const Offset(0.08, 0.14),
      0.72,
      DesktopLiquidGlassTokens.backdropJadeOrb,
      0.52,
    );
    // 右上：冰川天蓝（透射过顶栏命令框与编辑器右上）
    drawOrb(
      const Offset(0.84, 0.10),
      0.68,
      DesktopLiquidGlassTokens.backdropSkyOrb,
      0.54,
    );
    // 左下：淡紫罗兰雾（为中栏笔记卡片底部提供温柔折射）
    drawOrb(
      const Offset(0.26, 0.88),
      0.66,
      DesktopLiquidGlassTokens.backdropWisteriaOrb,
      0.48,
    );
    // 右下：微暖珠光（平衡冷色调，久写不冰冷）
    drawOrb(
      const Offset(0.88, 0.86),
      0.62,
      DesktopLiquidGlassTokens.backdropPearlOrb,
      0.58,
    );
  }

  @override
  bool shouldRepaint(covariant _LiquidGlassBackdropPainter oldDelegate) =>
      false;
}

/// 液态玻璃光学表面：支持可选 `BackdropFilter` 模糊、顶部折射高光层与镜面渐变描边。
class LiquidGlassSurface extends StatelessWidget {
  const LiquidGlassSurface({
    required this.child,
    super.key,
    this.borderRadius = DesktopLiquidGlassTokens.paneRadius,
    this.blurSigma = 22,
    this.enableBlur = true,
    this.tintColor = DesktopLiquidGlassTokens.navSurface,
    this.accentTint,
    this.specularIntensity = 1.0,
    this.borderWidth = 1.15,
    this.shadows = DesktopLiquidGlassTokens.paneShadow,
    this.padding,
  });

  final Widget child;
  final double borderRadius;
  final double blurSigma;
  final bool enableBlur;
  final Color tintColor;
  final Color? accentTint;
  final double specularIntensity;
  final double borderWidth;
  final List<BoxShadow> shadows;
  final EdgeInsetsGeometry? padding;

  @override
  Widget build(BuildContext context) {
    final radius = BorderRadius.circular(borderRadius);
    final topSheen = Colors.white.withValues(
      alpha: (0.46 * specularIntensity).clamp(0.0, 0.72),
    );
    final midSheen = Colors.white.withValues(
      alpha: (0.08 * specularIntensity).clamp(0.0, 0.30),
    );
    final bottomGlow = (accentTint ?? const Color(0xFFDCEBF8)).withValues(
      alpha: (0.14 * specularIntensity).clamp(0.0, 0.30),
    );

    Widget body = DecoratedBox(
      decoration: BoxDecoration(
        color: tintColor,
        borderRadius: radius,
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: <Color>[
            Color.alphaBlend(topSheen, tintColor),
            Color.alphaBlend(midSheen, tintColor),
            Color.alphaBlend(bottomGlow, tintColor),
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
        boxShadow: shadows,
      ),
      child: ClipRRect(
        borderRadius: radius,
        child: body,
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
    this.accentTint,
  });

  final double borderRadius;
  final double strokeWidth;
  final double specularIntensity;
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
    final highlightTop =
        Colors.white.withValues(alpha: (0.92 * intensity).clamp(0.0, 1.0));
    final sideMid =
        Colors.white.withValues(alpha: (0.34 * intensity).clamp(0.0, 0.7));
    final bottomBounce = (accentTint ?? Colors.white)
        .withValues(alpha: (0.58 * intensity).clamp(0.0, 0.85));

    final rimPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..shader = LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: <Color>[
          highlightTop,
          sideMid,
          Colors.white.withValues(alpha: (0.20 * intensity).clamp(0.0, 0.5)),
          bottomBounce,
        ],
        stops: const <double>[0.0, 0.36, 0.68, 1.0],
      ).createShader(rect);

    canvas.drawRRect(rrect, rimPaint);

    // 极细外缘轮廓线：防止纯白亮区与浅色背景融化，保持物理玻璃边缘清晰
    final outerPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.6
      ..color = const Color(0x16142334);
    canvas.drawRRect(rrect, outerPaint);
  }

  @override
  bool shouldRepaint(covariant _LiquidGlassRimPainter oldDelegate) =>
      oldDelegate.borderRadius != borderRadius ||
      oldDelegate.strokeWidth != strokeWidth ||
      oldDelegate.specularIntensity != specularIntensity ||
      oldDelegate.accentTint != accentTint;
}
