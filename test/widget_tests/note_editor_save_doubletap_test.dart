// ============================================================
// 方案 §7.2「保存与重试」必测场景：首页连点完成只生成一条笔记。
//
// NoteEditor 的保存按钮有 `_isSaving` 连点保护（note_editor.dart:978）：
// 保存进行中再点保存直接 return，不会写第二条。这里用「慢 onSave」把保存
// 卡在飞行中，连点两次，断言 onSave 只被调用一次。
// ============================================================

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/providers/app_provider.dart';
import 'package:inkpaper/widgets/note_editor.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

Widget _app({
  required Future<void> Function(String content) onSave,
  String? initialContent,
}) =>
    ChangeNotifierProvider(
      create: (_) => AppProvider(),
      child: MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: ElevatedButton(
                onPressed: () => showGeneralDialog<void>(
                  context: context,
                  barrierDismissible: true,
                  barrierLabel: 'note-composer',
                  barrierColor: Colors.transparent,
                  pageBuilder: (_, __, ___) => NoteEditor(
                    initialContent: initialContent,
                    onSave: (content) async {
                      await onSave(content);
                      return null;
                    },
                  ),
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  testWidgets('保存进行中连点两次 → onSave 只调用一次（只生成一条笔记）', (tester) async {
    // 用一个未完成的 Completer 把保存卡在「飞行中」。
    final gate = Completer<void>();
    var saveCalls = 0;
    await tester.pumpWidget(
      _app(
        onSave: (content) async {
          saveCalls++;
          await gate.future; // 卡住，直到测试放行
        },
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField).first, '连点保存测试内容');
    await tester.pump();

    // 找到保存按钮（发送箭头）。保存中会换成转圈并禁用。
    final saveButton = find.byIcon(Icons.send);
    expect(saveButton, findsOneWidget, reason: '应有保存/发送按钮');

    // 第一次点：进入保存中（onSave 被调用一次，卡在 gate）。
    await tester.tap(saveButton);
    await tester.pump();
    expect(saveCalls, 1, reason: '第一次点击触发保存');

    // 保存中：按钮换成转圈、onPressed=null（连点保护）。
    expect(
      find.byIcon(Icons.send),
      findsNothing,
      reason: '保存中发送图标应被转圈替换',
    );
    expect(
      find.byType(CircularProgressIndicator),
      findsWidgets,
      reason: '保存中显示转圈',
    );

    // 第二次点原位置（此时是转圈，不可点）：不应再调用 onSave。
    await tester.tap(
      find.byType(CircularProgressIndicator).last,
      warnIfMissed: false,
    );
    await tester.pump();
    expect(saveCalls, 1, reason: '保存进行中连点不应再写第二条');

    // 放行保存，收尾。
    gate.complete();
    await tester.pumpAndSettle();
    expect(saveCalls, 1, reason: '全程只保存一次');
  });
}
