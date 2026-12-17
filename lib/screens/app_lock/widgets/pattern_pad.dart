import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:inkpaper/l10n/app_localizations_simple.dart';

/// 3×3 九点图案盘。
///
/// 手指按下后经过的点会依次连起来；抬手时如果点数 ≥ 4 就回调 [onCompleted]。
/// 盘面自己不清空选择——调用方通过改变 [resetToken] 来清空，这样校验期间
/// 用户还能看到刚才画的图案。
class PatternPad extends StatefulWidget {
  const PatternPad({
    required this.onCompleted,
    this.onInputStarted,
    this.enabled = true,
    this.error = false,
    this.size = 280,
    this.resetToken = 0,
    super.key,
  });

  final ValueChanged<List<int>> onCompleted;
  final VoidCallback? onInputStarted;
  final bool enabled;
  final bool error;
  final double size;
  final int resetToken;

  /// 点与点之间的间距（与绘制/命中判定共用）。
  static const double padding = 34;
  static const double hitRadius = 30;
  static const double dotRadius = 7;
  static const double selectedDotRadius = 9;
  static const double ringRadius = 21;

  static Offset centerOf(int index, double size) {
    final step = (size - padding * 2) / 2;
    return Offset(
      padding + (index % 3) * step,
      padding + (index ~/ 3) * step,
    );
  }

  @override
  State<PatternPad> createState() => _PatternPadState();
}

class _PatternPadState extends State<PatternPad> {
  final List<int> _selected = <int>[];
  Offset? _cursor;

  @override
  void didUpdateWidget(covariant PatternPad oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.resetToken != widget.resetToken ||
        (!widget.enabled && _selected.isNotEmpty)) {
      _selected.clear();
      _cursor = null;
    }
  }

  int? _hitTest(Offset position) {
    for (var i = 0; i < 9; i++) {
      final center = PatternPad.centerOf(i, widget.size);
      if ((center - position).distance <= PatternPad.hitRadius) {
        return i;
      }
    }
    return null;
  }

  void _addAt(Offset position) {
    if (!widget.enabled) {
      return;
    }
    final index = _hitTest(position);
    if (index == null || _selected.contains(index)) {
      return;
    }
    HapticFeedback.selectionClick();
    setState(() {
      _selected.add(index);
      _cursor = position;
    });
  }

  void _handleEnd() {
    final pattern = List<int>.unmodifiable(_selected);
    setState(() => _cursor = null);
    if (!widget.enabled) {
      return;
    }
    if (pattern.length >= 4) {
      widget.onCompleted(pattern);
    } else if (pattern.isNotEmpty) {
      HapticFeedback.lightImpact();
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final active = widget.error ? colors.error : colors.primary;
    // 语义标签跟随界面语言（以前写死中文，英文界面下读屏会念中文）。
    final l10n = AppLocalizationsSimple.of(context);
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onPanDown: widget.enabled && widget.onInputStarted != null
          ? (_) => widget.onInputStarted!()
          : null,
      onPanStart: (details) => _addAt(details.localPosition),
      onPanUpdate: (details) => _addAt(details.localPosition),
      onPanEnd: (_) => _handleEnd(),
      onPanCancel: () {
        setState(() {
          _selected.clear();
          _cursor = null;
        });
      },
      child: Semantics(
        label: l10n?.appLockMethodPattern ?? '九点图案',
        enabled: widget.enabled,
        child: CustomPaint(
          size: Size.square(widget.size),
          painter: _PatternPainter(
            size: widget.size,
            selected: List<int>.unmodifiable(_selected),
            cursor: _cursor,
            active: active,
            idle: colors.onSurface.withValues(alpha: 0.18),
            enabled: widget.enabled,
          ),
        ),
      ),
    );
  }
}

class _PatternPainter extends CustomPainter {
  _PatternPainter({
    required this.size,
    required this.selected,
    required this.cursor,
    required this.active,
    required this.idle,
    required this.enabled,
  });

  final double size;
  final List<int> selected;
  final Offset? cursor;
  final Color active;
  final Color idle;
  final bool enabled;

  @override
  void paint(Canvas canvas, Size canvasSize) {
    final centers = <Offset>[
      for (var i = 0; i < 9; i++) PatternPad.centerOf(i, size),
    ];

    final points = <Offset>[for (final index in selected) centers[index]];
    if (points.isNotEmpty) {
      final linePaint = Paint()
        ..color = active.withValues(alpha: 0.55)
        ..strokeWidth = 5
        ..strokeCap = StrokeCap.round
        ..style = PaintingStyle.stroke;
      final path = Path()..moveTo(points.first.dx, points.first.dy);
      for (var i = 1; i < points.length; i++) {
        path.lineTo(points[i].dx, points[i].dy);
      }
      if (cursor != null) {
        path.lineTo(cursor!.dx, cursor!.dy);
      }
      canvas.drawPath(path, linePaint);
    }

    for (var i = 0; i < centers.length; i++) {
      final isSelected = selected.contains(i);
      final center = centers[i];
      if (isSelected) {
        canvas.drawCircle(
          center,
          PatternPad.ringRadius,
          Paint()..color = active.withValues(alpha: 0.12),
        );
        canvas.drawCircle(
          center,
          PatternPad.ringRadius,
          Paint()
            ..color = active.withValues(alpha: 0.9)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.2,
        );
      }
      canvas.drawCircle(
        center,
        isSelected ? PatternPad.selectedDotRadius : PatternPad.dotRadius,
        Paint()
          ..color =
              isSelected ? active : idle.withValues(alpha: enabled ? 1 : 0.5)
          ..style = PaintingStyle.fill,
      );
    }
  }

  @override
  bool shouldRepaint(covariant _PatternPainter oldDelegate) {
    return !listEquals(oldDelegate.selected, selected) ||
        oldDelegate.cursor != cursor ||
        oldDelegate.active != active ||
        oldDelegate.enabled != enabled;
  }
}
