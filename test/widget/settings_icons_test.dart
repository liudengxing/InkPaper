import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/widgets/settings_icons.dart';

void main() {
  testWidgets('语言经线闭合，用户名肩线延伸到右肩', (tester) async {
    await tester.pumpWidget(
      const Directionality(
        textDirection: TextDirection.ltr,
        child: Row(
          children: [
            SettingsIcon(SettingsGlyph.language, size: 24),
            SettingsIcon(SettingsGlyph.user, size: 24),
          ],
        ),
      ),
    );

    List<ui.PathMetric> contours(SettingsGlyph glyph) {
      final icon = find.byWidgetPredicate(
        (widget) => widget is SettingsIcon && widget.glyph == glyph,
      );
      final paint = tester.widget<CustomPaint>(
        find.descendant(of: icon, matching: find.byType(CustomPaint)),
      );
      final canvas = TestRecordingCanvas();
      paint.painter!.paint(canvas, const Size(24, 24));
      final invocation = canvas.invocations.single.invocation;
      expect(invocation.memberName, #drawPath);
      return (invocation.positionalArguments.first as ui.Path)
          .computeMetrics()
          .toList();
    }

    final meridian = contours(SettingsGlyph.language)[1];
    expect(meridian.isClosed, isTrue);
    final bottom = meridian.getTangentForOffset(meridian.length / 2)!.position;
    expect(bottom.dx, closeTo(12, 0.05));
    expect(bottom.dy, closeTo(20.6, 0.05));

    final shoulders = contours(SettingsGlyph.user)[1];
    final end = shoulders.getTangentForOffset(shoulders.length)!.position;
    expect(end.dx, closeTo(19.1, 0.05));
    expect(end.dy, closeTo(20.2, 0.05));
  });
}
