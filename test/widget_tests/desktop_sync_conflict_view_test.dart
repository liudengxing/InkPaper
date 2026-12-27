// ============================================================================
// WP-11 · DesktopSyncConflictView 组件测试
// 覆盖：正常渲染双侧内容与标签、四条决策回调、合并编辑器回传合并结果、
// 空态、窄宽（600px）无溢出且不抛异常。
// ============================================================================

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/screens/desktop/views/desktop_sync_conflict_view.dart';

class _Recorder {
  String? keepLocal;
  String? keepRemote;
  String? keepBoth;
  String? mergeId;
  String? mergeText;
}

SyncConflictEntry _entry({
  String id = 'n1',
  String title = '会议纪要',
  bool hasRemoteCopy = true,
  String remoteDeviceName = 'Android 手机',
}) {
  return SyncConflictEntry(
    id: id,
    title: title,
    localContent: '标题\n本地一行\n本地二行',
    remoteContent: hasRemoteCopy ? '标题\n远端一行\n远端二行' : '',
    localTags: const ['工作'],
    remoteTags: hasRemoteCopy ? const ['项目'] : const [],
    localUpdatedAt: DateTime(2026, 1, 1, 9),
    remoteUpdatedAt: hasRemoteCopy ? DateTime(2026, 1, 1, 8, 30) : null,
    reason: '两台设备同时修改了这篇笔记',
    remoteDeviceName: remoteDeviceName,
    hasRemoteCopy: hasRemoteCopy,
  );
}

Future<_Recorder> _pump(
  WidgetTester tester, {
  List<SyncConflictEntry> entries = const [],
  double? width,
}) async {
  final recorder = _Recorder();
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
          child: DesktopSyncConflictView(
            entries: entries,
            onKeepLocal: (id) => recorder.keepLocal = id,
            onKeepRemote: (id) => recorder.keepRemote = id,
            onMergeAndSave: (id, text) {
              recorder.mergeId = id;
              recorder.mergeText = text;
            },
            onKeepBoth: (id) => recorder.keepBoth = id,
          ),
        ),
      ),
    ),
  );
  return recorder;
}

void main() {
  testWidgets('渲染：双侧标题、标签、冲突原因与设备信息齐全', (tester) async {
    await _pump(tester, entries: [_entry()]);

    expect(find.text('同步冲突'), findsOneWidget);
    expect(find.text('1 待处理'), findsOneWidget);
    expect(find.text('本机版本'), findsOneWidget);
    expect(find.text('远端版本 · Android 手机'), findsOneWidget);
    expect(find.text('#工作'), findsOneWidget);
    expect(find.text('#项目'), findsOneWidget);
    expect(find.text('两台设备同时修改了这篇笔记'), findsNWidgets(2));
    expect(find.text('本地一行'), findsOneWidget);
    expect(find.text('远端一行'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('保留本地 / 保留远端 / 保留双份 回调透传条目 ID', (tester) async {
    final recorder = await _pump(tester, entries: [_entry()]);

    await tester.tap(find.text('保留本地'));
    await tester.tap(find.text('保留远端'));
    await tester.tap(find.text('保留双份'));

    expect(recorder.keepLocal, 'n1');
    expect(recorder.keepRemote, 'n1');
    expect(recorder.keepBoth, 'n1');
  });

  testWidgets('合并后保存：编辑器文本随回调回传', (tester) async {
    final recorder = await _pump(tester, entries: [_entry()]);

    await tester.enterText(find.byType(TextField), '合并后的正文');
    await tester.tap(find.text('合并后保存'));

    expect(recorder.mergeId, 'n1');
    expect(recorder.mergeText, '合并后的正文');
  });

  testWidgets('多冲突条目：切换到第二条后决策回调携带第二条 ID', (tester) async {
    final recorder = await _pump(
      tester,
      entries: [
        _entry(),
        _entry(id: 'n2', title: '购物清单'),
      ],
    );

    await tester.tap(find.text('购物清单'));
    await tester.pump();
    await tester.tap(find.text('保留本地'));

    expect(recorder.keepLocal, 'n2');
  });

  testWidgets('hasRemoteCopy 为 false 时禁用保留远端按钮', (tester) async {
    final recorder = await _pump(
      tester,
      entries: [_entry(hasRemoteCopy: false)],
    );

    await tester.tap(find.text('保留远端'));
    await tester.pump();
    expect(recorder.keepRemote, isNull);
  });

  testWidgets('父级重建但 localContent 未变时不覆盖用户正在编辑的合并文本', (tester) async {
    await _pump(tester, entries: [_entry()]);
    await tester.enterText(find.byType(TextField), '用户合并草稿');
    await tester.pump();

    await _pump(tester, entries: [_entry(remoteDeviceName: '新设备名')]);
    await tester.pump();

    final field = tester.widget<TextField>(find.byType(TextField));
    expect(field.controller?.text, '用户合并草稿');
  });

  testWidgets('空态：展示「暂无同步冲突」提示', (tester) async {
    await _pump(tester);

    expect(find.text('暂无同步冲突'), findsOneWidget);
    expect(find.text('保留本地'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('窄宽 600px：双栏堆叠不溢出，无异常', (tester) async {
    await _pump(tester, entries: [_entry()], width: 600);
    await tester.pump();

    expect(find.text('本机版本'), findsOneWidget);
    expect(find.text('远端版本 · Android 手机'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
