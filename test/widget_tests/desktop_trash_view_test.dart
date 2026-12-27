// ============================================================================
// WP-10 · 桌面回收站视图 Widget 测试
// 覆盖：正常渲染（标题/摘要/删除时间/剩余天数/标签）、单选与全选、单篇恢复、
// 批量恢复、单篇与批量彻底删除（二次确认弹窗）、清空回收站、空态、窄宽无溢出。
// ============================================================================

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/screens/desktop/views/desktop_trash_view.dart';

class _Recorder {
  final List<String> restored = <String>[];
  final List<Set<String>> restoredMany = <Set<String>>[];
  final List<String> purged = <String>[];
  final List<Set<String>> purgedMany = <Set<String>>[];
  int emptyTrashCalls = 0;
}

final _items = <DesktopTrashItem>[
  DesktopTrashItem(
    id: 'x1',
    title: '季度复盘',
    snippet: '整理本季度的目标完成情况与缺口',
    deletedAt: DateTime(2026, 12, 20),
    remainingDays: 26,
    tagLabels: <String>['工作'],
  ),
  DesktopTrashItem(
    id: 'x2',
    title: '采购清单',
    snippet: '日用品补货清单',
    deletedAt: DateTime(2026, 12, 10),
    remainingDays: 16,
  ),
  const DesktopTrashItem(
    id: 'x3',
    title: '无标题笔记',
    snippet: '',
  ),
];

Future<_Recorder> _pump(
  WidgetTester tester, {
  List<DesktopTrashItem>? items,
  double width = 600,
  double height = 600,
}) async {
  final resolvedItems = items ?? _items;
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
        body: DesktopTrashView(
          items: resolvedItems,
          onRestore: recorder.restored.add,
          onRestoreMany: recorder.restoredMany.add,
          onPurge: recorder.purged.add,
          onPurgeMany: recorder.purgedMany.add,
          onEmptyTrash: () => recorder.emptyTrashCalls++,
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return recorder;
}

void main() {
  testWidgets('正常渲染：标题、摘要、删除时间、剩余天数、标签均展示', (tester) async {
    await _pump(tester);

    expect(find.text('季度复盘'), findsOneWidget);
    expect(find.text('整理本季度的目标完成情况与缺口'), findsOneWidget);
    expect(find.text('采购清单'), findsOneWidget);
    expect(find.text('删除于 2026-12-20 00:00'), findsOneWidget);
    expect(find.text('剩余 26 天'), findsOneWidget);
    expect(find.text('工作'), findsOneWidget);
    expect(find.text('删除时间未知'), findsOneWidget);
    expect(find.text('最近删除是空的'), findsNothing);
  });

  testWidgets('点击行单选后可批量恢复，回调透传选中集合', (tester) async {
    final recorder = await _pump(tester);

    await tester.tap(find.text('季度复盘'));
    await tester.pumpAndSettle();

    expect(find.text('已选 1 条'), findsOneWidget);

    await tester.tap(find.text('批量恢复'));
    await tester.pumpAndSettle();

    expect(recorder.restoredMany, <Set<String>>[
      <String>{'x1'},
    ]);
    expect(recorder.restored, isEmpty);
    expect(recorder.purged, isEmpty);
  });

  testWidgets('全选后批量恢复全部条目', (tester) async {
    final recorder = await _pump(tester);

    await tester.tap(find.text('全选'));
    await tester.pumpAndSettle();
    expect(find.text('已选 3 条'), findsOneWidget);

    await tester.tap(find.text('批量恢复'));
    await tester.pumpAndSettle();

    expect(recorder.restoredMany, <Set<String>>[
      <String>{'x1', 'x2', 'x3'},
    ]);
  });

  testWidgets('单篇恢复按钮回调透传笔记 id', (tester) async {
    final recorder = await _pump(tester);

    await tester.tap(find.byTooltip('恢复').first);
    await tester.pumpAndSettle();

    expect(recorder.restored, <String>['x1']);
    expect(recorder.restoredMany, isEmpty);
  });

  testWidgets('单篇彻底删除：二次确认后回调透传 id', (tester) async {
    final recorder = await _pump(tester);

    await tester.tap(find.byTooltip('彻底删除').first);
    await tester.pumpAndSettle();

    expect(find.text('「季度复盘」将被永久删除，无法恢复。'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, '彻底删除'));
    await tester.pumpAndSettle();

    expect(recorder.purged, <String>['x1']);
  });

  testWidgets('批量彻底删除：二次确认后回调透传选中集合', (tester) async {
    final recorder = await _pump(tester);

    await tester.tap(find.text('季度复盘'));
    await tester.tap(find.text('采购清单'));
    await tester.pumpAndSettle();
    expect(find.text('已选 2 条'), findsOneWidget);

    await tester.tap(find.text('批量删除'));
    await tester.pumpAndSettle();

    expect(find.text('选中的 2 条笔记将被永久删除，无法恢复。'), findsOneWidget);
    await tester.tap(find.text('全部删除'));
    await tester.pumpAndSettle();

    expect(recorder.purgedMany, <Set<String>>[
      <String>{'x1', 'x2'},
    ]);
  });

  testWidgets('清空回收站：二次确认后触发 onEmptyTrash', (tester) async {
    final recorder = await _pump(tester);

    await tester.tap(find.byTooltip('清空回收站'));
    await tester.pumpAndSettle();

    expect(find.text('最近删除中的 3 条笔记将被永久删除，无法恢复。'), findsOneWidget);
    await tester.tap(find.text('全部删除'));
    await tester.pumpAndSettle();

    expect(recorder.emptyTrashCalls, 1);
  });

  testWidgets('空态展示克制空态，无列表项', (tester) async {
    await _pump(tester, items: const []);

    expect(find.text('最近删除是空的'), findsOneWidget);
    expect(find.byTooltip('清空回收站'), findsNothing);
    expect(find.text('季度复盘'), findsNothing);
  });

  testWidgets('单选后点击取消选择清空选中，而非全选', (tester) async {
    await _pump(tester);

    await tester.tap(find.text('季度复盘'));
    await tester.pumpAndSettle();
    expect(find.text('已选 1 条'), findsOneWidget);

    await tester.tap(find.text('取消选择'));
    await tester.pumpAndSettle();

    expect(find.text('已选 1 条'), findsNothing);
    expect(find.text('已选 3 条'), findsNothing);
    expect(find.text('批量恢复'), findsNothing);
  });

  testWidgets('600 与 360 窄宽下无溢出且无异常', (tester) async {
    for (final width in <double>[600, 360]) {
      await _pump(tester, width: width);
      expect(tester.takeException(), isNull);
    }
  });
}
