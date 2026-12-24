// ============================================================================
// WP-08 · DesktopResizableDivider 组件测试
// 覆盖：发丝线渲染 / 光标 / 悬停强调微线 / 拖拽改宽 / 夹取边界 / 双击复位 / 纯函数夹取。
// ============================================================================

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/screens/desktop/shell/desktop_resizable_divider.dart';

void main() {
  group('clampDividerWidth 纯函数', () {
    test('落在区间内原样返回', () {
      expect(
        clampDividerWidth(224, min: 180, max: 320),
        224,
      );
    });

    test('超出上限夹取到 max', () {
      expect(
        clampDividerWidth(400, min: 180, max: 320),
        320,
      );
    });

    test('低于下限夹取到 min', () {
      expect(
        clampDividerWidth(100, min: 180, max: 320),
        180,
      );
    });

    test('NaN 回落 min', () {
      expect(
        clampDividerWidth(double.nan, min: 180, max: 320),
        180,
      );
    });

    test('左右栏常量与规划一致', () {
      expect(kDesktopListWidthMin, 240);
      expect(kDesktopListWidthMax, 460);
      expect(kDesktopListWidthDefault, 316);
      expect(kDesktopNavWidthMin, 180);
      expect(kDesktopNavWidthMax, 320);
      expect(kDesktopNavWidthDefault, 224);
    });
  });

  group('DesktopResizableDivider 组件', () {
    Future<_Recorder> pumpHarness(
      WidgetTester tester, {
      double currentWidth = kDesktopNavWidthDefault,
    }) async {
      final recorder = _Recorder();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: _Harness(
              recorder: recorder,
              currentWidth: currentWidth,
              minWidth: kDesktopNavWidthMin,
              maxWidth: kDesktopNavWidthMax,
              defaultWidth: kDesktopNavWidthDefault,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      return recorder;
    }

    testWidgets('默认渲染 1px 发丝线，光标为 resizeColumn', (tester) async {
      await pumpHarness(tester);

      final mouseRegion = tester.widget<MouseRegion>(
        find.descendant(
          of: find.byType(DesktopResizableDivider),
          matching: find.byWidgetPredicate(
            (widget) =>
                widget is MouseRegion &&
                widget.cursor == SystemMouseCursors.resizeColumn,
          ),
        ),
      );
      expect(mouseRegion.cursor, SystemMouseCursors.resizeColumn);

      final line = tester.widget<Container>(
        find.descendant(
          of: find.byType(DesktopResizableDivider),
          matching: find.byType(Container),
        ),
      );
      expect(tester.getSize(find.byWidget(line)).width, 1);
    });

    testWidgets('悬停后亮起 2px 强调色微线', (tester) async {
      await pumpHarness(tester);

      final center = tester.getCenter(find.byType(DesktopResizableDivider));
      final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await gesture.addPointer(location: const Offset(-100, -100));
      await tester.pump();
      await gesture.moveTo(center);
      await tester.pump(const Duration(milliseconds: 120));

      final line = tester.widget<Container>(
        find.descendant(
          of: find.byType(DesktopResizableDivider),
          matching: find.byType(Container),
        ),
      );
      expect(tester.getSize(find.byWidget(line)).width, 2);

      await gesture.removePointer();
    });

    testWidgets('拖拽后 onChanged 回传夹取后的新宽度', (tester) async {
      final recorder = await pumpHarness(tester);

      await tester.drag(
        find.byType(DesktopResizableDivider),
        const Offset(60, 0),
      );
      await tester.pumpAndSettle();

      expect(recorder.changes, isNotEmpty);
      expect(recorder.changes.last, greaterThan(kDesktopNavWidthDefault));
      expect(recorder.changes.last, lessThanOrEqualTo(kDesktopNavWidthMax));
    });

    testWidgets('向右拖过头被夹取到上限', (tester) async {
      final recorder = await pumpHarness(tester);

      await tester.drag(
        find.byType(DesktopResizableDivider),
        const Offset(600, 0),
      );
      await tester.pumpAndSettle();

      expect(recorder.changes.last, kDesktopNavWidthMax);
    });

    testWidgets('向左拖过头被夹取到下限', (tester) async {
      final recorder = await pumpHarness(tester);

      await tester.drag(
        find.byType(DesktopResizableDivider),
        const Offset(-600, 0),
      );
      await tester.pumpAndSettle();

      expect(recorder.changes.last, kDesktopNavWidthMin);
    });

    testWidgets('双击触发复位回调', (tester) async {
      final recorder = await pumpHarness(tester, currentWidth: 300);

      final center = tester.getCenter(find.byType(DesktopResizableDivider));
      await tester.tapAt(center);
      await tester.pump(const Duration(milliseconds: 80));
      await tester.tapAt(center);
      await tester.pumpAndSettle();

      expect(recorder.resetCalls, 1);
    });
  });
}

/// 回调记录器：与 State 解耦，便于测试断言。
class _Recorder {
  final List<double> changes = <double>[];
  int resetCalls = 0;
}

/// 测试装配壳：持有当前宽度并把回调写入 [_Recorder]。
class _Harness extends StatefulWidget {
  const _Harness({
    required this.recorder,
    required this.currentWidth,
    required this.minWidth,
    required this.maxWidth,
    required this.defaultWidth,
  });

  final _Recorder recorder;
  final double currentWidth;
  final double minWidth;
  final double maxWidth;
  final double defaultWidth;

  @override
  State<_Harness> createState() => _HarnessState();
}

class _HarnessState extends State<_Harness> {
  late double _width = widget.currentWidth;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: <Widget>[
        SizedBox(width: _width, child: const ColoredBox(color: Colors.white)),
        DesktopResizableDivider(
          currentWidth: _width,
          minWidth: widget.minWidth,
          maxWidth: widget.maxWidth,
          defaultWidth: widget.defaultWidth,
          onChanged: (next) {
            widget.recorder.changes.add(next);
            setState(() => _width = next);
          },
          onReset: () {
            widget.recorder.resetCalls++;
            setState(() => _width = widget.defaultWidth);
          },
        ),
        const Expanded(child: ColoredBox(color: Colors.white)),
      ],
    );
  }
}
