import 'package:flutter/material.dart';
import 'package:inkpaper/widgets/settings_kit.dart';

/// 搜索引导线稿：一页带折角的纸，右下角压着一把放大镜。
///
/// 跟设置页图标同一套语言：1.5px 左右的线宽、圆头圆角、一个强调色。
/// 不画整块圆底，也不叠阴影，让空态看起来像纸页上的小幅速写。
class SearchNotebookIllustration extends StatelessWidget {
  const SearchNotebookIllustration({super.key, this.width = 184});

  final double width;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return ExcludeSemantics(
      child: SizedBox(
        width: width,
        height: width * 116 / 184,
        child: CustomPaint(
          painter: _SearchNotebookPainter(
            ink: scheme.onSurface,
            accent: SettingsPalette.accent(context),
            surface: scheme.surface,
          ),
        ),
      ),
    );
  }
}

class _SearchNotebookPainter extends CustomPainter {
  const _SearchNotebookPainter({
    required this.ink,
    required this.accent,
    required this.surface,
  });

  final Color ink;
  final Color accent;
  final Color surface;

  Paint _stroke(Color color, double width) => Paint()
    ..color = color
    ..style = PaintingStyle.stroke
    ..strokeWidth = width
    ..strokeCap = StrokeCap.round
    ..strokeJoin = StrokeJoin.round
    ..isAntiAlias = true;

  Paint _fill(Color color) => Paint()
    ..color = color
    ..style = PaintingStyle.fill
    ..isAntiAlias = true;

  @override
  void paint(Canvas canvas, Size size) {
    final scale = size.width / 184;
    canvas.save();
    canvas.scale(scale);
    final paperFill =
        Color.alphaBlend(accent.withValues(alpha: 0.045), surface);

    // 后面压着一张略向右探出的纸，只留一层很淡的边，交代「一叠笔记」。
    canvas.save();
    canvas.translate(92, 60);
    canvas.rotate(0.045);
    canvas.translate(-92, -60);
    final back = RRect.fromRectAndRadius(
      const Rect.fromLTWH(43, 14, 104, 90),
      const Radius.circular(6),
    );
    canvas.drawRRect(
      back,
      _fill(Color.alphaBlend(accent.withValues(alpha: 0.035), surface)),
    );
    canvas.drawRRect(back, _stroke(accent.withValues(alpha: 0.13), 1.1));
    canvas.restore();

    // 前面这页：折角、三行字与标题短线都随纸面轻微倾斜。
    canvas.save();
    canvas.translate(85, 61);
    canvas.rotate(-0.055);
    canvas.translate(-85, -61);

    final page = Path()
      ..moveTo(38, 16)
      ..lineTo(118, 16)
      ..lineTo(138, 36)
      ..lineTo(138, 100)
      ..quadraticBezierTo(138, 106, 132, 106)
      ..lineTo(38, 106)
      ..quadraticBezierTo(32, 106, 32, 100)
      ..lineTo(32, 22)
      ..quadraticBezierTo(32, 16, 38, 16)
      ..close();
    canvas.drawPath(page, _fill(paperFill));

    final fold = Path()
      ..moveTo(118, 16)
      ..lineTo(118, 36)
      ..lineTo(138, 36)
      ..close();
    canvas.drawPath(fold, _fill(accent.withValues(alpha: 0.07)));
    canvas.drawPath(page, _stroke(ink.withValues(alpha: 0.18), 1.25));
    canvas.drawPath(fold, _stroke(ink.withValues(alpha: 0.14), 1.1));

    final heading = _stroke(accent.withValues(alpha: 0.62), 2.4);
    canvas.drawLine(const Offset(48, 37), const Offset(83, 37), heading);
    final body = _stroke(ink.withValues(alpha: 0.16), 1.5);
    canvas.drawLine(const Offset(48, 53), const Offset(112, 53), body);
    canvas.drawLine(const Offset(48, 66), const Offset(99, 66), body);
    canvas.drawLine(const Offset(48, 79), const Offset(80, 79), body);

    // 一枚小小的书签折线，给纸页一个落点，不抢放大镜。
    final tab = Path()
      ..moveTo(48, 91)
      ..lineTo(48, 99)
      ..lineTo(54, 95.5)
      ..lineTo(60, 99)
      ..lineTo(60, 91);
    canvas.drawPath(tab, _stroke(ink.withValues(alpha: 0.12), 1.3));
    canvas.restore();

    // 放大镜：先画柄，再盖镜片。镜片填纸色，把底下的字线轻轻遮住。
    const lens = Offset(136, 73);
    const radius = 20.0;
    const handleStart = Offset(150.1421356, 87.1421356);
    final handleEnd = handleStart + const Offset(11.5, 11.5);
    canvas.drawLine(
      handleStart,
      handleEnd,
      _stroke(accent.withValues(alpha: 0.92), 3),
    );
    canvas.drawCircle(
      lens,
      radius,
      _fill(Color.alphaBlend(accent.withValues(alpha: 0.05), surface)),
    );
    canvas.drawCircle(
      lens,
      radius,
      _stroke(accent.withValues(alpha: 0.92), 2.2),
    );
    canvas.drawArc(
      Rect.fromCircle(center: lens, radius: 14.8),
      -2.58,
      0.72,
      false,
      _stroke(accent.withValues(alpha: 0.38), 1.35),
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(covariant _SearchNotebookPainter oldDelegate) =>
      oldDelegate.ink != ink ||
      oldDelegate.accent != accent ||
      oldDelegate.surface != surface;
}
