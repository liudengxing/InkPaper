// ============================================================================
// WP-10 · 桌面待办中心 Widget 测试
// 覆盖：按笔记分组渲染、勾选写回回调、定位原笔记、状态/标签筛选、两类空态、
// 窄宽无溢出。
// ============================================================================

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/screens/desktop/views/desktop_todo_view.dart';

class _Recorder {
  final List<DesktopTodoToggle> toggles = <DesktopTodoToggle>[];
  final List<String> opened = <String>[];
}

const _entries = <DesktopTodoEntry>[
  DesktopTodoEntry(
    noteId: 'n1',
    noteTitle: '项目笔记',
    todoText: '整理需求清单',
    lineIndex: 2,
    checked: false,
    tagLabels: <String>['工作'],
  ),
  DesktopTodoEntry(
    noteId: 'n1',
    noteTitle: '项目笔记',
    todoText: '回顾上次会议纪要',
    lineIndex: 5,
    checked: true,
    tagLabels: <String>['工作'],
  ),
  DesktopTodoEntry(
    noteId: 'n2',
    noteTitle: '生活备忘',
    todoText: '买牛奶',
    lineIndex: 1,
    checked: false,
    tagLabels: <String>['生活'],
  ),
];

Future<_Recorder> _pump(
  WidgetTester tester, {
  List<DesktopTodoEntry> entries = _entries,
  double width = 600,
  double height = 600,
}) async {
  tester.view.physicalSize = Size(width, height);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);

  final recorder = _Recorder();
  await tester.pumpWidget(
    MaterialApp(
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF2C9678)),
        useMaterial3: true,
      ),
      home: Scaffold(
        body: DesktopTodoView(
          entries: entries,
          onToggleTodo: recorder.toggles.add,
          onOpenNote: recorder.opened.add,
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return recorder;
}

void main() {
  testWidgets('按笔记分组渲染：标题、条目与完成进度', (tester) async {
    await _pump(tester);

    expect(find.text('项目笔记'), findsOneWidget);
    expect(find.text('生活备忘'), findsOneWidget);
    expect(find.text('整理需求清单'), findsOneWidget);
    expect(find.text('回顾上次会议纪要'), findsOneWidget);
    expect(find.text('买牛奶'), findsOneWidget);
    expect(find.text('1/2'), findsOneWidget);
    expect(find.text('0/1'), findsOneWidget);
  });

  testWidgets('勾选回调透传 noteId / lineIndex / 目标状态', (tester) async {
    final recorder = await _pump(tester);

    // 未完成 → 完成
    await tester.tap(find.byTooltip('标记为完成').first);
    await tester.pumpAndSettle();
    expect(
      recorder.toggles.last,
      const DesktopTodoToggle(
        noteId: 'n1',
        lineIndex: 2,
        checked: true,
      ),
    );

    // 已完成 → 未完成
    await tester.tap(find.byTooltip('标记为未完成').first);
    await tester.pumpAndSettle();
    expect(
      recorder.toggles.last,
      const DesktopTodoToggle(
        noteId: 'n1',
        lineIndex: 5,
        checked: false,
      ),
    );
  });

  testWidgets('点击条目行或打开按钮定位原笔记', (tester) async {
    final recorder = await _pump(tester);

    await tester.tap(find.text('买牛奶'));
    await tester.pumpAndSettle();
    expect(recorder.opened, <String>['n2']);

    await tester.tap(find.byTooltip('打开原笔记').first);
    await tester.pumpAndSettle();
    expect(recorder.opened, <String>['n2', 'n1']);
  });

  testWidgets('状态筛选：未完成 / 已完成', (tester) async {
    await _pump(tester);

    await tester.tap(find.text('未完成'));
    await tester.pumpAndSettle();
    expect(find.text('整理需求清单'), findsOneWidget);
    expect(find.text('买牛奶'), findsOneWidget);
    expect(find.text('回顾上次会议纪要'), findsNothing);

    await tester.tap(find.text('已完成'));
    await tester.pumpAndSettle();
    expect(find.text('回顾上次会议纪要'), findsOneWidget);
    expect(find.text('整理需求清单'), findsNothing);
  });

  testWidgets('标签筛选：点选标签过滤，再次点选清除', (tester) async {
    final recorder = await _pump(tester);

    await tester.tap(find.byTooltip('按标签筛选：工作'));
    await tester.pumpAndSettle();
    expect(find.text('整理需求清单'), findsOneWidget);
    expect(find.text('回顾上次会议纪要'), findsOneWidget);
    expect(find.text('买牛奶'), findsNothing);

    await tester.tap(find.byTooltip('清除标签筛选：工作'));
    await tester.pumpAndSettle();
    expect(find.text('买牛奶'), findsOneWidget);
    expect(recorder.opened, isEmpty);
  });

  testWidgets('空态：无待办与筛选后无结果分别展示', (tester) async {
    await _pump(tester, entries: const []);
    expect(find.text('还没有待办事项'), findsOneWidget);

    await _pump(tester);
    await tester.tap(find.text('已完成'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('按标签筛选：生活'));
    await tester.pumpAndSettle();
    expect(find.text('当前筛选下没有待办'), findsOneWidget);
  });

  testWidgets('600 与 360 窄宽下无溢出且无异常', (tester) async {
    for (final width in <double>[600, 360]) {
      await _pump(tester, width: width);
      expect(tester.takeException(), isNull);
    }
  });
}
