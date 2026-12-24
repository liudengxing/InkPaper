// ============================================================================
// WP-11 · DesktopRemoteTrashView 组件测试
// 覆盖：列表渲染、刷新回调、单条恢复、批量恢复、空态、错误态 + 重试、
// 窄宽（600px）无溢出且不抛异常。
// ============================================================================

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/screens/desktop/views/desktop_remote_trash_view.dart';

class _Recorder {
  final List<RemoteTrashEntry> restored = <RemoteTrashEntry>[];
  final List<List<RemoteTrashEntry>> batchCalls = <List<RemoteTrashEntry>>[];
  int loadCount = 0;
  bool failNextLoad = false;
}

RemoteTrashEntry _entry({String id = 't1', String title = '旧笔记', int? size}) {
  return RemoteTrashEntry(
    noteId: id,
    archiveFileName: '$id.json',
    title: title,
    content: '正文内容',
    tags: const ['工作'],
    deletedAt: DateTime(2026, 1, 2, 8, 30),
    updatedAt: DateTime(2026, 1, 2, 8),
    sizeBytes: size,
  );
}

Future<_Recorder> _pump(
  WidgetTester tester, {
  List<RemoteTrashEntry> entries = const [],
  bool useBatchCallback = false,
  double? width,
}) async {
  final recorder = _Recorder();
  final list = entries;
  await tester.pumpWidget(
    MaterialApp(
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF2C9678)),
        useMaterial3: true,
      ),
      home: Scaffold(
        body: SizedBox(
          width: width ?? 800,
          height: 700,
          child: DesktopRemoteTrashView(
            key: ValueKey(useBatchCallback ? 'batch' : 'default'),
            onLoad: () async {
              recorder.loadCount += 1;
              if (recorder.failNextLoad) {
                recorder.failNextLoad = false;
                throw Exception('网络不可用');
              }
              return list;
            },
            onRestore: (entry) async {
              recorder.restored.add(entry);
            },
            onRestoreBatch: useBatchCallback
                ? (batch) async {
                    recorder.batchCalls.add(batch);
                  }
                : null,
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  return recorder;
}

void main() {
  testWidgets('渲染：标题、删除时间、标签与体积展示齐全', (tester) async {
    await _pump(
      tester,
      entries: [_entry(size: 2048)],
    );

    expect(find.text('远端归档回收站'), findsOneWidget);
    expect(find.text('1 条归档'), findsOneWidget);
    expect(find.text('旧笔记'), findsOneWidget);
    expect(find.text('#工作'), findsOneWidget);
    expect(find.textContaining('删除于'), findsOneWidget);
    expect(find.textContaining('KB'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('刷新按钮再次触发加载回调', (tester) async {
    final recorder = await _pump(tester, entries: [_entry()]);

    await tester.tap(find.byTooltip('刷新远端归档列表'));
    await tester.pump();

    expect(recorder.loadCount, 2);
  });

  testWidgets('单条恢复：回调透传条目，成功后移出列表', (tester) async {
    final recorder = await _pump(
      tester,
      entries: [_entry(), _entry(id: 't2', title: '第二篇')],
    );

    await tester.tap(find.text('恢复').first);
    await tester.pump();

    expect(recorder.restored, hasLength(1));
    expect(recorder.restored.first.noteId, 't1');
    expect(find.text('旧笔记'), findsNothing);
    expect(find.text('第二篇'), findsOneWidget);
  });

  testWidgets('批量恢复：勾选两条后逐条回调（默认），批量回调路径也透传集合', (tester) async {
    // 默认：逐条 onRestore。
    final recorder = await _pump(
      tester,
      entries: [_entry(), _entry(id: 't2', title: '第二篇')],
    );

    await tester.tap(find.byTooltip('选择').at(1));
    await tester.tap(find.byTooltip('选择').at(2));
    await tester.pump();
    await tester.tap(find.text('恢复选中'));
    await tester.pump();

    expect(recorder.restored.map((e) => e.noteId), <String>{'t1', 't2'});
    expect(find.text('旧笔记'), findsNothing);
    expect(find.text('第二篇'), findsNothing);

    // 注入批量回调时走 onRestoreBatch。
    final batchRecorder = await _pump(
      tester,
      entries: [_entry(id: 'b1'), _entry(id: 'b2', title: '第二篇')],
      useBatchCallback: true,
    );
    await tester.tap(find.byTooltip('选择').at(1));
    await tester.tap(find.byTooltip('选择').at(2));
    await tester.pump();
    await tester.tap(find.text('恢复选中'));
    await tester.pump();

    expect(batchRecorder.batchCalls, hasLength(1));
    expect(
      batchRecorder.batchCalls.first.map((e) => e.noteId),
      <String>{'b1', 'b2'},
    );
  });

  testWidgets('空态：展示「远端没有归档笔记」', (tester) async {
    await _pump(tester);

    expect(find.text('远端没有归档笔记'), findsOneWidget);
    expect(find.text('恢复'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('错误态：内联错误条 + 重试，重试成功后渲染列表', (tester) async {
    final recorder = _Recorder();
    final list = [_entry(title: '重试后可见')];
    var failFirst = true;
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(
          colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF2C9678)),
          useMaterial3: true,
        ),
        home: Scaffold(
          body: SizedBox(
            width: 800,
            height: 700,
            child: DesktopRemoteTrashView(
              key: const ValueKey('error-state'),
              onLoad: () async {
                recorder.loadCount += 1;
                if (failFirst) {
                  failFirst = false;
                  throw Exception('网络不可用');
                }
                return list;
              },
              onRestore: (entry) async {},
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.textContaining('网络不可用'), findsOneWidget);
    expect(find.text('重试'), findsOneWidget);

    await tester.tap(find.text('重试'));
    await tester.pump();

    expect(recorder.loadCount, 2);
    expect(find.text('重试后可见'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('窄宽 600px：列表与批量条不溢出，无异常', (tester) async {
    await _pump(
      tester,
      entries: [_entry(id: 'n1'), _entry(id: 'n2', title: '第二篇')],
      width: 600,
    );

    await tester.tap(find.byTooltip('选择').at(1));
    await tester.pump();

    expect(find.text('已选 1 条'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
