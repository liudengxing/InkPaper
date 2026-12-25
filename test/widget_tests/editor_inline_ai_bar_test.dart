import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/screens/desktop/editor/editor_inline_ai_bar.dart';

Widget _wrap(Widget child) => MaterialApp(
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF2C9678)),
        useMaterial3: true,
      ),
      home: Scaffold(body: Center(child: child)),
    );

void main() {
  testWidgets('点击润色：加载态 → 结果态，替换回调收到生成文本', (tester) async {
    String? replaced;
    final actions = <InlineAiAction>[];
    await tester.pumpWidget(
      _wrap(
        EditorInlineAiBar(
          selectedText: '原文内容',
          onReplace: (value) => replaced = value,
          onInsertBelow: (_) {},
          onDiscard: () {},
          onClose: () {},
          aiRequest: (action, text, {context}) async {
            actions.add(action);
            await Future.delayed(const Duration(milliseconds: 20));
            return '润色后：$text';
          },
        ),
      ),
    );
    await tester.pump();

    expect(find.text('润色'), findsOneWidget);
    expect(find.text('总结'), findsOneWidget);
    expect(find.text('扩写'), findsOneWidget);
    expect(find.text('提取待办'), findsOneWidget);

    await tester.tap(find.text('润色'));
    await tester.pump();
    expect(find.text('AI 生成中…'), findsOneWidget);

    await tester.pump(const Duration(milliseconds: 30));
    expect(find.text('润色后：原文内容'), findsOneWidget);

    await tester.tap(find.text('替换'));
    await tester.pump();
    expect(replaced, '润色后：原文内容');
    expect(actions.single, InlineAiAction.polish);
  });

  testWidgets('AI 抛异常进入错误态，重试成功后出结果', (tester) async {
    var calls = 0;
    await tester.pumpWidget(
      _wrap(
        EditorInlineAiBar(
          selectedText: '原文',
          onReplace: (_) {},
          onInsertBelow: (_) {},
          onDiscard: () {},
          onClose: () {},
          aiRequest: (action, text, {context}) async {
            calls++;
            await Future.delayed(const Duration(milliseconds: 20));
            if (calls == 1) {
              throw Exception('网络断开');
            }
            return '重试成功的内容';
          },
        ),
      ),
    );
    await tester.pump();

    await tester.tap(find.text('润色'));
    await tester.pump(const Duration(milliseconds: 30));
    expect(find.textContaining('生成失败'), findsOneWidget);

    await tester.tap(find.text('重试'));
    await tester.pump(const Duration(milliseconds: 30));
    expect(find.text('重试成功的内容'), findsOneWidget);
  });

  testWidgets('结果态 Esc 等同丢弃', (tester) async {
    var discarded = 0;
    await tester.pumpWidget(
      _wrap(
        EditorInlineAiBar(
          selectedText: '原文',
          onReplace: (_) {},
          onInsertBelow: (_) {},
          onDiscard: () => discarded++,
          onClose: () {},
          aiRequest: (action, text, {context}) async => '结果文本',
        ),
      ),
    );
    await tester.pump();

    await tester.tap(find.text('润色'));
    await tester.pump(const Duration(milliseconds: 20));
    expect(find.text('结果文本'), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    expect(discarded, 1);
  });

  testWidgets('续写模式仅保留插入下方 / 丢弃，插入下方回调收到结果', (tester) async {
    String? inserted;
    await tester.pumpWidget(
      _wrap(
        EditorInlineAiBar(
          selectedText: '当前正文',
          continueWrite: true,
          onReplace: (_) {},
          onInsertBelow: (value) => inserted = value,
          onDiscard: () {},
          onClose: () {},
          aiRequest: (action, text, {context}) async => '续写内容',
        ),
      ),
    );
    await tester.pump();

    // 标题与续写动作 chip 同为「AI 续写」，动作 chip 取最后一个。
    expect(find.text('AI 续写'), findsNWidgets(2));
    expect(find.text('润色'), findsNothing);

    await tester.tap(find.text('AI 续写').last);
    await tester.pump(const Duration(milliseconds: 20));
    expect(find.text('续写内容'), findsOneWidget);
    expect(find.text('替换'), findsNothing);

    await tester.tap(find.text('插入下方'));
    await tester.pump();
    expect(inserted, '续写内容');
  });

  testWidgets('AI 返回空内容进入错误态', (tester) async {
    await tester.pumpWidget(
      _wrap(
        EditorInlineAiBar(
          selectedText: '原文',
          onReplace: (_) {},
          onInsertBelow: (_) {},
          onDiscard: () {},
          onClose: () {},
          aiRequest: (action, text, {context}) async => '   ',
        ),
      ),
    );
    await tester.pump();

    await tester.tap(find.text('润色'));
    await tester.pump(const Duration(milliseconds: 20));
    expect(find.text('AI 未返回有效内容，请重试'), findsOneWidget);
  });
}
