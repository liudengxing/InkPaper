import 'dart:typed_data' show Float64List;
import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';
import 'package:liquid_glass_renderer/liquid_glass_renderer.dart';

/// 液态玻璃底层背景来源（纯净光影 / Windows 11 原生 DWM 透视桌面）。
enum DesktopGlassBackdropMode {
  /// 纯净无色建筑光影画布 + 物理微粒防色带（零彩色污染，全系统一致，默认）。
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

  // ── iOS 26 系统蓝强调色（无 InkPaper 绿色主题染色） ─────────────────────────
  static const Color systemAccent = Color(0xFF007AFF);

  // ── 浅色无色建筑光影底图（纯冷银与天光斜影，让玻璃通透感一眼可见且零彩色干扰） ─
  static const Color backdropBase = Color(0xFFD9DFE8);
  static const Color backdropTop = Color(0xFFEBEFF5);
  static const Color backdropBottom = Color(0xFFE2E7F0);

  // ── 浅色通透水晶玻璃表面（低白度通透侧栏与悬浮条 + 晶白悬浮卡片） ───────────
  static const Color titleBarSurface = Color(0x00FFFFFF);
  static const Color navSurface = Color(0x5CFFFFFF);
  static const Color listSurface = Color(0x46FFFFFF);
  static const Color noteCardSurface = Color(0xCCFFFFFF);
  static const Color noteCardHoverSurface = Color(0xEBFFFFFF);
  static const Color noteCardBorder = Color(0xEBFFFFFF);
  static const Color paperSurface = Color(0xCCFFFFFF);
  static const Color elevatedSurface = Color(0x58FFFFFF);
  static const Color hairline = Color(0xA8FFFFFF);
  static const Color subtleDivider = Color(0x160F172A);

  // ── 浅色清晰墨色 ───────────────────────────────────────────────────────
  static const Color inkPrimary = Color(0xFF0F1116);
  static const Color inkSecondary = Color(0xFF47505E);
  static const Color inkTertiary = Color(0xFF758090);

  // ── 几何圆角 ───────────────────────────────────────────────────────────
  static const double paneRadius = 22;
  static const double cardRadius = 16;
  static const double pillRadius = 999;
  static const double menuRadius = 16;
  static const double modalRadius = 22;

  // ── 浅色玻璃漫反射投影 ─────────────────────────────────────────────────
  static const List<BoxShadow> paneShadow = <BoxShadow>[
    BoxShadow(
      color: Color(0x1A0B1220),
      blurRadius: 28,
      offset: Offset(0, 10),
    ),
    BoxShadow(
      color: Color(0x0C0B1220),
      blurRadius: 6,
      offset: Offset(0, 2),
    ),
  ];

  static const List<BoxShadow> floatingPillShadow = <BoxShadow>[
    BoxShadow(
      color: Color(0x260A1322),
      blurRadius: 30,
      offset: Offset(0, 10),
    ),
    BoxShadow(
      color: Color(0x120A1322),
      blurRadius: 6,
      offset: Offset(0, 2),
    ),
  ];

  static const List<BoxShadow> cardShadow = <BoxShadow>[
    BoxShadow(
      color: Color(0x120D1726),
      blurRadius: 14,
      offset: Offset(0, 4),
    ),
  ];

  static const List<BoxShadow> selectedCardShadow = <BoxShadow>[
    BoxShadow(
      color: Color(0x24007AFF),
      blurRadius: 18,
      offset: Offset(0, 6),
    ),
    BoxShadow(
      color: Color(0x120B1220),
      blurRadius: 6,
      offset: Offset(0, 2),
    ),
  ];
}

/// Windows 桌面端「深色液态玻璃（Dark Liquid Glass）」视觉色板。
class DesktopDarkLiquidGlassTokens {
  const DesktopDarkLiquidGlassTokens._();

  // ── iOS 26 深色系统蓝 ──────────────────────────────────────────────────
  static const Color systemAccent = Color(0xFF0A84FF);

  // ── 深色纯净曜石光影底图（无彩色光斑，纯净石墨光带衬托烟熏水晶边缘高光） ────
  static const Color backdropBase = Color(0xFF090B10);
  static const Color backdropTop = Color(0xFF141820);
  static const Color backdropBottom = Color(0xFF0E1118);

  // ── 深色烟熏水晶玻璃表面 ───────────────────────────────────────────────
  static const Color titleBarSurface = Color(0x00000000);
  static const Color navSurface = Color(0x6616181F);
  static const Color listSurface = Color(0x4C111319);
  static const Color noteCardSurface = Color(0xA61E212B);
  static const Color noteCardHoverSurface = Color(0xCC282D3A);
  static const Color noteCardBorder = Color(0x33FFFFFF);
  static const Color paperSurface = Color(0xB814161D);
  static const Color elevatedSurface = Color(0x74181B24);
  static const Color hairline = Color(0x2EFFFFFF);
  static const Color subtleDivider = Color(0x1FFFFFFF);

  // ── 深色清晰墨色 ───────────────────────────────────────────────────────
  static const Color inkPrimary = Color(0xFFF4F6FA);
  static const Color inkSecondary = Color(0xFFAAB4C4);
  static const Color inkTertiary = Color(0xFF7A8698);

  // ── 深色玻璃投影 ───────────────────────────────────────────────────────
  static const List<BoxShadow> paneShadow = <BoxShadow>[
    BoxShadow(
      color: Color(0x5A000000),
      blurRadius: 30,
      offset: Offset(0, 12),
    ),
    BoxShadow(
      color: Color(0x2E000000),
      blurRadius: 6,
      offset: Offset(0, 2),
    ),
  ];

  static const List<BoxShadow> floatingPillShadow = <BoxShadow>[
    BoxShadow(
      color: Color(0x6E000000),
      blurRadius: 32,
      offset: Offset(0, 12),
    ),
    BoxShadow(
      color: Color(0x38000000),
      blurRadius: 8,
      offset: Offset(0, 2),
    ),
  ];

  static const List<BoxShadow> cardShadow = <BoxShadow>[
    BoxShadow(
      color: Color(0x38000000),
      blurRadius: 14,
      offset: Offset(0, 4),
    ),
  ];

  static const List<BoxShadow> selectedCardShadow = <BoxShadow>[
    BoxShadow(
      color: Color(0x360A84FF),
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
      // 系统 DWM Mica / Acrylic 生效时，底图近乎全透明，让真实的桌面壁纸与背后窗口清晰穿透。
      final veilPaint = Paint()
        ..color = isDark
            ? const Color(0xFF0A0D12).withValues(alpha: 0.08)
            : Colors.white.withValues(alpha: 0.05);
      canvas.drawRect(rect, veilPaint);
      _paintMicroGrain(canvas, size, isDark: isDark, alphaScale: 0.45);
      return;
    }

    final basePaint = Paint()
      ..shader = LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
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
        stops: const <double>[0.0, 0.52, 1.0],
      ).createShader(rect);
    canvas.drawRect(rect, basePaint);

    // 100% 无色建筑光影带（纯白/冷银明暗斜射光束，零彩色污染）：
    // 赋予静止底层柔和的物理天光纵深，让半透侧栏与玻璃岛边界一眼可见通透层次。
    void paintLightShaft({
      required double cx,
      required double cy,
      required double widthFactor,
      required double angle,
      required Color color,
      required double alpha,
    }) {
      canvas.save();
      canvas.translate(size.width * cx, size.height * cy);
      canvas.rotate(angle);
      final bandW = size.width * widthFactor;
      final bandH = size.longestSide * 1.6;
      final bandRect = Rect.fromCenter(
        center: Offset.zero,
        width: bandW,
        height: bandH,
      );
      final paint = Paint()
        ..shader = LinearGradient(
          colors: <Color>[
            color.withValues(alpha: 0),
            color.withValues(alpha: alpha),
            color.withValues(alpha: alpha * 0.45),
            color.withValues(alpha: 0),
          ],
          stops: const <double>[0.0, 0.42, 0.62, 1.0],
        ).createShader(bandRect);
      canvas.drawRect(bandRect, paint);
      canvas.restore();
    }

    if (isDark) {
      paintLightShaft(
        cx: 0.16,
        cy: 0.35,
        widthFactor: 0.42,
        angle: -0.46,
        color: const Color(0xFFD8E0EC),
        alpha: 0.085,
      );
      paintLightShaft(
        cx: 0.68,
        cy: 0.42,
        widthFactor: 0.36,
        angle: -0.46,
        color: const Color(0xFFE8EEF7),
        alpha: 0.065,
      );
      paintLightShaft(
        cx: 0.44,
        cy: 0.78,
        widthFactor: 0.28,
        angle: -0.46,
        color: Colors.black,
        alpha: 0.35,
      );
    } else {
      // 柔和的纯白斜射天光 + 极克制冷银阴影带（像苹果零售店磨砂玻璃幕墙的自然漫射光）
      paintLightShaft(
        cx: 0.14,
        cy: 0.32,
        widthFactor: 0.36,
        angle: -0.48,
        color: Colors.white,
        alpha: 0.78,
      );
      paintLightShaft(
        cx: 0.40,
        cy: 0.46,
        widthFactor: 0.24,
        angle: -0.48,
        color: const Color(0xFF94A3B8),
        alpha: 0.19,
      );
      paintLightShaft(
        cx: 0.66,
        cy: 0.38,
        widthFactor: 0.34,
        angle: -0.48,
        color: Colors.white,
        alpha: 0.72,
      );
      paintLightShaft(
        cx: 0.88,
        cy: 0.64,
        widthFactor: 0.24,
        angle: -0.48,
        color: const Color(0xFF8C9BB0),
        alpha: 0.16,
      );
    }

    // 物理磨砂微粒层：消除大屏 8-bit 渐变色带，赋予实体蚀刻磨砂触感（仅随尺寸重绘一次）。
    _paintMicroGrain(canvas, size, isDark: isDark, alphaScale: 0.75);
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

/// 构造 Apple `CABackdropLayer` 风格的 Vibrancy 色彩矩阵（增饱和 + 微微提亮），
/// 让穿透玻璃的文字、卡片与桌面壁纸保持通透鲜活，不再发灰发闷。
List<double> _appleVibrancyMatrix({
  required bool isDark,
  double? saturationOverride,
  double? gainOverride,
  double? biasOverride,
}) {
  final s = saturationOverride ?? (isDark ? 1.45 : 1.62);
  final g = gainOverride ?? (isDark ? 0.96 : 1.04);
  final b = biasOverride ?? (isDark ? -4.0 : 7.0);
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

final Float64List _kBevelRefractionMatrix = Float64List.fromList(<double>[
  1,
  0,
  0,
  0,
  0,
  1,
  0,
  0,
  0,
  0,
  1,
  0,
  0,
  -2.2,
  0,
  1,
]);

/// 裁出外缘 6.5px 的连续超椭圆环形倒角带，用来模拟真实厚玻璃弯曲边缘的局部折射透镜。
class _BevelRingClipper extends CustomClipper<Path> {
  const _BevelRingClipper({required this.borderRadius});

  static const double _ringWidth = 6.5;

  final double borderRadius;

  @override
  Path getClip(Size size) {
    if (size.isEmpty) {
      return Path();
    }
    final outerRadius = borderRadius.clamp(0.0, size.shortestSide / 2);
    final outer = Path()
      ..addRSuperellipse(
        RSuperellipse.fromRectAndRadius(
          Offset.zero & size,
          Radius.circular(outerRadius),
        ),
      );
    final inset = _ringWidth.clamp(1.0, size.shortestSide / 2 - 0.5);
    final innerRect = Rect.fromLTRB(
      inset,
      inset,
      (size.width - inset).clamp(inset, size.width),
      (size.height - inset).clamp(inset, size.height),
    );
    if (innerRect.width <= 1 || innerRect.height <= 1) {
      return outer;
    }
    final innerRadius = (outerRadius - inset * 0.85).clamp(
      0.0,
      innerRect.shortestSide / 2,
    );
    final inner = Path()
      ..addRSuperellipse(
        RSuperellipse.fromRectAndRadius(
          innerRect,
          Radius.circular(innerRadius),
        ),
      );
    return Path.combine(PathOperation.difference, outer, inner);
  }

  @override
  bool shouldReclip(covariant _BevelRingClipper oldClipper) =>
      oldClipper.borderRadius != borderRadius;
}

/// 液态玻璃光学表面（对齐 iOS 26 / macOS Tahoe Liquid Glass）：
/// - 连续曲率 Apple 超椭圆（`ClipRSuperellipse` + `RoundedSuperellipseBorder`）；
/// - 可选 Apple Vibrancy 增饱和磨砂模糊（`ImageFilter.compose`）+ 6.5px 弯曲边缘折射透镜环；
/// - 三层物理倒角描边（外轮廓发丝线 + 对向双壁强镜面高光 + 极微色散棱光 + 内发光/底内影）；
/// - 鼠标跟随动态镜面高光描边（通过 `ValueNotifier<Offset?>` 驱动局部重绘，零树重建）。
class LiquidGlassSurface extends StatefulWidget {
  const LiquidGlassSurface({
    required this.child,
    super.key,
    this.borderRadius = DesktopLiquidGlassTokens.paneRadius,
    this.blurSigma = 18,
    this.enableBlur = true,
    this.enableBevelLensing = false,
    this.enableCursorSpecular = true,
    this.tintColor,
    this.accentTint,
    this.specularIntensity = 1.0,
    this.borderWidth = 1.35,
    this.shadows,
    this.padding,
  });

  final Widget child;
  final double borderRadius;
  final double blurSigma;
  final bool enableBlur;

  /// 是否启用 6.5px 外缘折射透镜环（悬浮栏、浮层与菜单开启，清晰呈现边缘光学弯曲）。
  final bool enableBevelLensing;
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
          ((isDark ? 0.11 : 0.34) * widget.specularIntensity).clamp(0.0, 0.56),
    );
    final midSheen = Colors.white.withValues(
      alpha:
          ((isDark ? 0.02 : 0.04) * widget.specularIntensity).clamp(0.0, 0.22),
    );
    final bottomGlow = (widget.accentTint ??
            (isDark ? const Color(0xFF282E3A) : const Color(0xFFE8EDF5)))
        .withValues(
      alpha:
          ((isDark ? 0.08 : 0.14) * widget.specularIntensity).clamp(0.0, 0.26),
    );

    final foreground = CustomPaint(
      foregroundPainter: _LiquidGlassRimPainter(
        borderRadius: widget.borderRadius,
        strokeWidth: widget.borderWidth,
        specularIntensity: widget.specularIntensity,
        accentTint: widget.accentTint,
        isDark: isDark,
        showPrismaticCaustic: widget.enableBevelLensing,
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
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: <Color>[
            Color.alphaBlend(topSheen, resolvedTint),
            Color.alphaBlend(midSheen, resolvedTint),
            Color.alphaBlend(bottomGlow, resolvedTint),
          ],
          stops: const <double>[0.0, 0.45, 1.0],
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

      if (widget.enableBevelLensing) {
        final bevelFilter = ImageFilter.compose(
          outer: ImageFilter.blur(
            sigmaX: 2.2,
            sigmaY: 2.2,
            tileMode: TileMode.clamp,
          ),
          inner: ImageFilter.compose(
            outer: ColorFilter.matrix(
              _appleVibrancyMatrix(
                isDark: isDark,
                saturationOverride: isDark ? 1.65 : 1.85,
                gainOverride: isDark ? 1.04 : 1.09,
                biasOverride: isDark ? 2.0 : 12.0,
              ),
            ),
            inner: ImageFilter.matrix(_kBevelRefractionMatrix),
          ),
        );
        surface = Stack(
          fit: StackFit.passthrough,
          children: <Widget>[
            surface,
            Positioned.fill(
              child: IgnorePointer(
                child: ClipPath(
                  clipper: _BevelRingClipper(borderRadius: widget.borderRadius),
                  child: BackdropFilter(
                    filter: bevelFilter,
                    child: const SizedBox.expand(),
                  ),
                ),
              ),
            ),
          ],
        );
      }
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

/// 真实通透水晶液态玻璃胶囊（iOS 26 Clear Glass + `liquid_glass_renderer` `GlassGlow`
/// 按压内发光 + `LiquidStretch` 果冻弹性反馈 + Apple Vibrancy + 6.5px 弯曲折射透镜环）。
class LiquidGlassRefractionPill extends StatelessWidget {
  const LiquidGlassRefractionPill({
    required this.child,
    super.key,
    this.borderRadius = 20,
    this.refractionHeight = 14,
    this.refractionAmount = 42,
    this.dispersion = 0.24,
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

    Widget inner = LiquidGlassSurface(
      borderRadius: borderRadius,
      blurSigma: 14,
      enableBevelLensing: true,
      specularIntensity: 1.2,
      borderWidth: 1.45,
      tintColor: isDark ? const Color(0x52161922) : const Color(0x4AFFFFFF),
      shadows: const <BoxShadow>[],
      child: Material(
        color: Colors.transparent,
        child: child,
      ),
    );
    if (enableGlow) {
      inner = GlassGlowLayer(
        child: GlassGlow(
          glowColor: Colors.white.withValues(alpha: isDark ? 0.26 : 0.52),
          glowRadius: 0.95,
          hitTestBehavior: HitTestBehavior.translucent,
          child: inner,
        ),
      );
    }

    Widget glass = LiquidGlassLayer(
      settings: LiquidGlassSettings.ios27Clear(
        tintAmount: tintAmount ?? (isDark ? 0.08 : 0.05),
      ).copyWith(
        refractionHeight: refractionHeight,
        refractionAmount: refractionAmount,
        dispersion: dispersion,
      ),
      defaultAppearance: const LiquidGlassAppearance.ios27Clear(),
      child: LiquidGlass(
        shape: LiquidRoundedSuperellipse(borderRadius: borderRadius),
        shadows: resolvedShadows,
        child: inner,
      ),
    );

    if (enableStretch) {
      glass = LiquidStretch(
        interactionScale: 1.024,
        stretch: 0.18,
        resistance: 0.12,
        hitTestBehavior: HitTestBehavior.translucent,
        child: glass,
      );
    }

    return glass;
  }
}

/// 流体液滴融合胶囊组（`LiquidGlassLayer` + `LiquidGlassBlendGroup` + Clear Crystal Optics）：
/// 呈现 iOS 26 底部悬浮工具栏标志性的高通透水晶双胶囊与边缘折射光学。
class LiquidGlassBlendCluster extends StatelessWidget {
  const LiquidGlassBlendCluster({
    required this.children,
    super.key,
    this.spacing = 6,
    this.blend = 16,
    this.borderRadius = 20,
    this.refractionHeight = 14,
    this.refractionAmount = 42,
    this.dispersion = 0.24,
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
      settings: LiquidGlassSettings.ios27Clear(
        tintAmount: tintAmount ?? (isDark ? 0.08 : 0.05),
      ).copyWith(
        refractionHeight: refractionHeight,
        refractionAmount: refractionAmount,
        dispersion: dispersion,
      ),
      defaultAppearance: const LiquidGlassAppearance.ios27Clear(),
      child: LiquidGlassBlendGroup(
        blend: blend,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            for (var i = 0; i < children.length; i++) ...<Widget>[
              if (i > 0) SizedBox(width: spacing),
              LiquidStretch(
                interactionScale: 1.024,
                stretch: 0.18,
                resistance: 0.12,
                hitTestBehavior: HitTestBehavior.translucent,
                child: LiquidGlass.grouped(
                  shape: LiquidRoundedSuperellipse(borderRadius: borderRadius),
                  shadows: resolvedShadows,
                  child: GlassGlowLayer(
                    child: GlassGlow(
                      glowColor:
                          Colors.white.withValues(alpha: isDark ? 0.26 : 0.52),
                      glowRadius: 0.95,
                      hitTestBehavior: HitTestBehavior.translucent,
                      child: LiquidGlassSurface(
                        borderRadius: borderRadius,
                        blurSigma: 14,
                        enableBevelLensing: true,
                        specularIntensity: 1.25,
                        borderWidth: 1.45,
                        tintColor: isDark
                            ? const Color(0x52161922)
                            : const Color(0x46FFFFFF),
                        shadows: const <BoxShadow>[],
                        child: Material(
                          color: Colors.transparent,
                          child: children[i],
                        ),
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

/// 绘制 iOS 26 标志性的三层物理光学倒角描边：
/// 1. 顶部柔和立体内发光 + 底部立体内倒角微影（赋予厚玻璃圆顶体积感）；
/// 2. 对向双壁强镜面高光（左上与右下同时接光）+ 可选拐角极微色散棱光；
/// 3. 鼠标跟随动态高光 + 极细外缘物理轮廓线。
class _LiquidGlassRimPainter extends CustomPainter {
  _LiquidGlassRimPainter({
    required this.borderRadius,
    required this.strokeWidth,
    required this.specularIntensity,
    required this.isDark,
    this.accentTint,
    this.showPrismaticCaustic = false,
    this.cursorNotifier,
  }) : super(repaint: cursorNotifier);

  final double borderRadius;
  final double strokeWidth;
  final double specularIntensity;
  final bool isDark;
  final Color? accentTint;
  final bool showPrismaticCaustic;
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

    final intensity = specularIntensity.clamp(0.2, 1.5);

    // 1) 内部 3D 圆顶体积感：顶部柔白内倒角光晕 + 底部微暗倒角阴影
    if (size.shortestSide >= 18) {
      final bevelInset = strokeWidth + 1.2;
      final innerRect = Rect.fromLTWH(
        bevelInset,
        bevelInset,
        (size.width - bevelInset * 2).clamp(0, double.infinity),
        (size.height - bevelInset * 2).clamp(0, double.infinity),
      );
      final innerRadius = (effectiveRadius - 1.2).clamp(
        0.0,
        innerRect.shortestSide / 2,
      );
      final innerBevel = RSuperellipse.fromRectAndRadius(
        innerRect,
        Radius.circular(innerRadius),
      );
      final volumePaint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.4
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: <Color>[
            Colors.white.withValues(
              alpha: ((isDark ? 0.16 : 0.64) * intensity).clamp(0.0, 0.85),
            ),
            Colors.transparent,
            Colors.transparent,
            Colors.black.withValues(alpha: isDark ? 0.28 : 0.06),
          ],
          stops: const <double>[0.0, 0.26, 0.74, 1.0],
        ).createShader(innerRect);
      canvas.drawRSuperellipse(innerBevel, volumePaint);
    }

    // 2) 对向双壁强镜面高光（iOS 26 Liquid Glass 核心辨识特征：左上 + 右下双壁反光）
    final glintPeak = Colors.white.withValues(
      alpha: ((isDark ? 0.46 : 0.98) * intensity).clamp(0.0, 1.0),
    );
    final sideFalloff = Colors.white.withValues(
      alpha: ((isDark ? 0.10 : 0.28) * intensity).clamp(0.0, 0.55),
    );
    final waistMin = Colors.white.withValues(
      alpha: ((isDark ? 0.04 : 0.12) * intensity).clamp(0.0, 0.35),
    );
    final oppositeGlint = (accentTint ?? Colors.white).withValues(
      alpha: ((isDark ? 0.32 : 0.84) * intensity).clamp(0.0, 0.96),
    );

    final rimPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..shader = LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: <Color>[
          glintPeak,
          sideFalloff,
          waistMin,
          sideFalloff,
          oppositeGlint,
        ],
        stops: const <double>[0.0, 0.24, 0.50, 0.76, 1.0],
      ).createShader(rect);

    canvas.drawRSuperellipse(superellipse, rimPaint);

    // 3) 悬浮透镜专属：沿弯曲拐角叠加 0.9px 极微冷暖折射色散棱光（不染底色，仅强化玻璃光学真实感）
    if (showPrismaticCaustic) {
      final causticPaint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 0.9
        ..shader = LinearGradient(
          begin: Alignment.topRight,
          end: Alignment.bottomLeft,
          colors: <Color>[
            const Color(0xFF7DD3FC).withValues(alpha: isDark ? 0.24 : 0.30),
            Colors.transparent,
            Colors.transparent,
            const Color(0xFFD8B4FE).withValues(alpha: isDark ? 0.20 : 0.22),
          ],
          stops: const <double>[0.0, 0.28, 0.72, 1.0],
        ).createShader(rect);
      canvas.drawRSuperellipse(superellipse, causticPaint);
    }

    // 4) 鼠标跟随动态高光：仅在指针落于面板内时叠加一道柔白径向反光沿着超椭圆边缘流动
    final cursor = cursorNotifier?.value;
    if (cursor != null) {
      final glowRadius = (size.shortestSide * 0.55).clamp(110.0, 260.0);
      final cursorPaint = Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = strokeWidth + 0.6
        ..shader = RadialGradient(
          center: Alignment(
            (cursor.dx / size.width) * 2 - 1,
            (cursor.dy / size.height) * 2 - 1,
          ),
          radius: glowRadius / size.longestSide,
          colors: <Color>[
            Colors.white.withValues(alpha: isDark ? 0.70 : 1.0),
            Colors.white.withValues(alpha: isDark ? 0.22 : 0.45),
            Colors.white.withValues(alpha: 0),
          ],
          stops: const <double>[0.0, 0.45, 1.0],
        ).createShader(rect);
      canvas.drawRSuperellipse(superellipse, cursorPaint);
    }

    // 5) 极细外缘轮廓线：赋予实体玻璃厚度边界，在纯白底上也清晰立体
    final outerPaint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 0.75
      ..color = isDark ? const Color(0x70000000) : const Color(0x220F172A);
    canvas.drawRSuperellipse(superellipse, outerPaint);
  }

  @override
  bool shouldRepaint(covariant _LiquidGlassRimPainter oldDelegate) =>
      oldDelegate.borderRadius != borderRadius ||
      oldDelegate.strokeWidth != strokeWidth ||
      oldDelegate.specularIntensity != specularIntensity ||
      oldDelegate.isDark != isDark ||
      oldDelegate.accentTint != accentTint ||
      oldDelegate.showPrismaticCaustic != showPrismaticCaustic ||
      oldDelegate.cursorNotifier != cursorNotifier;
}
