// ============================================================================
// WP-09 · DesktopFilterBar 组件测试
// 覆盖：初始无激活条件不显示清除按钮、三个布尔 chip 切换回调、清除筛选复位、
// 时间范围下拉选择、高亮 spans 拼进 RichText 不抛错。
// ============================================================================

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/screens/desktop/list/desktop_filter_bar.dart';

class _Recorder {
  final List<DesktopNoteFilter> changes = <DesktopNoteFilter>[];
}

Future<_Recorder> _pumpBar(
  WidgetTester tester, {
  DesktopNoteFilter? initial,
}) async {
  final recorder = _Recorder();
  var filter = initial ?? const DesktopNoteFilter();
  await tester.pumpWidget(
    MaterialApp(
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF2C9678)),
        useMaterial3: true,
      ),
      home: Scaffold(
        body: StatefulBuilder(
          builder: (context, setState) => DesktopFilterBar(
            filter: filter,
            onChanged: (next) {
              setState(() => filter = next);
              recorder.changes.add(next);
            },
          ),
        ),
      ),
    ),
  );
  return recorder;
}

void main() {
  testWidgets('初始空筛选：4 个筛选入口在，清除按钮不显示', (tester) async {
    await _pumpBar(tester);

    expect(find.text('含图片'), findsOneWidget);
    expect(find.text('含待办'), findsOneWidget);
    expect(find.text('已置顶'), findsOneWidget);
    expect(find.text('全部时间'), findsOneWidget);
    expect(find.text('清除筛选'), findsNothing);
  });

  testWidgets('点击「含图片」切换 hasImage 并出现清除按钮', (tester) async {
    final recorder = await _pumpBar(tester);

    await tester.tap(find.text('含图片'));
    await tester.pump();

    expect(recorder.changes, hasLength(1));
    expect(recorder.changes.last.hasImage, isTrue);
    expect(recorder.changes.last.activeFilterCount, 1);
    expect(find.text('清除筛选'), findsOneWidget);
  });

  testWidgets('再次点击取消条件；清除筛选复位全部条件', (tester) async {
    final recorder = await _pumpBar(tester);

    await tester.tap(find.text('含待办'));
    await tester.pump();
    expect(recorder.changes.last.hasTodo, isTrue);

    await tester.tap(find.text('清除筛选'));
    await tester.pump();
    expect(recorder.changes.last.isEmpty, isTrue);
    expect(recorder.changes.last.activeFilterCount, 0);
    expect(find.text('清除筛选'), findsNothing);
  });

  testWidgets('时间范围下拉选择「近 7 天」', (tester) async {
    final recorder = await _pumpBar(tester);

    await tester.tap(find.text('全部时间'));
    await tester.pumpAndSettle();

    expect(find.text('今天'), findsOneWidget);
    expect(find.text('近 7 天'), findsOneWidget);
    expect(find.text('近 30 天'), findsOneWidget);

    await tester.tap(find.text('近 7 天'));
    await tester.pumpAndSettle();

    expect(
      recorder.changes.last.dateRange.kind,
      DesktopDateRangeKind.last7Days,
    );
    expect(find.text('近 7 天'), findsOneWidget);
  });

  testWidgets('高亮 spans 拼进 RichText 不抛错', (tester) async {
    const base = TextStyle(fontSize: 13);
    final spans = highlightSearchTerms('会议纪要与读书清单', '读书');

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(
          colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF2C9678)),
          useMaterial3: true,
        ),
        home: Scaffold(
          body: RichText(
            text: TextSpan(style: base, children: spans),
          ),
        ),
      ),
    );

    final richText = tester.widget<RichText>(find.byType(RichText));
    expect(richText.text.toPlainText(), contains('读书'));
    expect(tester.takeException(), isNull);
  });
}
