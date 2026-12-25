// ============================================================================
// WP-09 · DesktopBatchActionBar 组件测试
// 覆盖：空选择不渲染、已选条数文案、4 个动作回调透传选中集合、取消选择回调。
// ============================================================================

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/screens/desktop/list/desktop_batch_action_bar.dart';

class _Recorder {
  final Map<String, Set<String>> calls = <String, Set<String>>{};
  int clearCount = 0;
}

Future<_Recorder> _pumpBar(
  WidgetTester tester, {
  Set<String> selectedIds = const <String>{},
}) async {
  final recorder = _Recorder();
  await tester.pumpWidget(
    MaterialApp(
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF2C9678)),
        useMaterial3: true,
      ),
      home: Scaffold(
        body: DesktopBatchActionBar(
          selectedIds: selectedIds,
          onAddTags: (ids) => recorder.calls['addTags'] = ids,
          onPin: (ids) => recorder.calls['pin'] = ids,
          onExportMarkdown: (ids) => recorder.calls['export'] = ids,
          onDelete: (ids) => recorder.calls['delete'] = ids,
          onClearSelection: () => recorder.clearCount++,
        ),
      ),
    ),
  );
  return recorder;
}

void main() {
  testWidgets('selectedCount == 0 时返回 SizedBox.shrink，无条数文案', (tester) async {
    final recorder = await _pumpBar(tester);

    expect(find.text('已选 0 条'), findsNothing);
    expect(find.text('加标签'), findsNothing);
    expect(recorder.calls, isEmpty);
    expect(recorder.clearCount, 0);
  });

  testWidgets('选中 2 条：显示已选条数与 4 个动作按钮', (tester) async {
    await _pumpBar(tester, selectedIds: <String>{'a', 'b'});

    expect(find.text('已选 2 条'), findsOneWidget);
    expect(find.text('加标签'), findsOneWidget);
    expect(find.text('置顶'), findsOneWidget);
    expect(find.text('导出 Markdown'), findsOneWidget);
    expect(find.text('删除'), findsOneWidget);
  });

  testWidgets('4 个动作回调透传同一选中集合', (tester) async {
    final recorder = await _pumpBar(tester, selectedIds: <String>{'a', 'b'});

    await tester.tap(find.byTooltip('为选中的 2 条笔记添加标签'));
    await tester.tap(find.byTooltip('置顶 / 取消置顶选中的 2 条笔记'));
    await tester.tap(find.byTooltip('把选中的 2 条笔记导出为 Markdown'));
    await tester.tap(find.byTooltip('删除选中的 2 条笔记'));

    expect(recorder.calls['addTags'], <String>{'a', 'b'});
    expect(recorder.calls['pin'], <String>{'a', 'b'});
    expect(recorder.calls['export'], <String>{'a', 'b'});
    expect(recorder.calls['delete'], <String>{'a', 'b'});
  });

  testWidgets('取消选择按钮触发 onClearSelection', (tester) async {
    final recorder = await _pumpBar(tester, selectedIds: <String>{'a'});

    await tester.tap(find.byTooltip('取消选择 (Esc)'));
    expect(recorder.clearCount, 1);
    expect(recorder.calls, isEmpty);
  });
}
