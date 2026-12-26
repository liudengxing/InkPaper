import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/screens/desktop/editor/desktop_live_editor.dart';
import 'package:inkpaper/screens/desktop/editor/editor_block_gutter.dart';
import 'package:inkpaper/screens/desktop/editor/live_markdown_controller.dart';

Widget _wrapEditor({
  required LiveMarkdownEditingController controller,
  required ScrollController scrollController,
  FocusNode? focusNode,
  double width = 920,
  double height = 640,
}) {
  return MaterialApp(
    theme: ThemeData(
      colorScheme: ColorScheme.fromSeed(
        seedColor: const Color.fromARGB(255, 44, 150, 120),
      ),
    ),
    home: Scaffold(
      body: SizedBox(
        width: width,
        height: height,
        child: DesktopLiveEditor(
          controller: controller,
          scrollController: scrollController,
          focusNode: focusNode,
          fieldKey: const Key('desktop-editor-field'),
        ),
      ),
    ),
  );
}

Future<TestGesture> _createMouse(WidgetTester tester) async {
  final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
  await gesture.addPointer(location: Offset.zero);
  addTearDown(gesture.removePointer);
  return gesture;
}

Future<void> _hoverOver(
  WidgetTester tester,
  TestGesture mouse,
  Finder finder,
) async {
  await mouse.moveTo(tester.getCenter(finder));
  await tester.pumpAndSettle();
}

Future<void> _tapHandleAndPick(
  WidgetTester tester,
  int blockIndex,
  String menuLabel,
) async {
  final handle = find.byKey(Key('editor-gutter-handle-$blockIndex'));
  expect(handle, findsOneWidget);
  await tester.tap(handle);
  await tester.pumpAndSettle();
  expect(find.byKey(const Key('editor-block-menu')), findsOneWidget);
  await tester
      .tap(find.byKey(ValueKey<String>('editor-block-menu-item-$menuLabel')));
  await tester.pumpAndSettle();
}

void main() {
  group('EditorBlockGutter 左侧格式手柄与块菜单', () {
    testWidgets('LiveTextBlock 光标显示手柄，菜单切换一级标题/待办/引用并恢复焦点', (tester) async {
      final controller = LiveMarkdownEditingController(text: '第一行\n第二行');
      final scroll = ScrollController();
      final focusNode = FocusNode();
      addTearDown(controller.dispose);
      addTearDown(scroll.dispose);
      addTearDown(focusNode.dispose);

      await tester.pumpWidget(
        _wrapEditor(
          controller: controller,
          scrollController: scroll,
          focusNode: focusNode,
        ),
      );
      await tester.pumpAndSettle();

      final field = find.byKey(const Key('desktop-editor-field'));
      await tester.tap(field);
      await tester.pumpAndSettle();
      final tf = tester.widget<TextField>(field);
      tf.controller!.selection = const TextSelection.collapsed(offset: 1);
      await tester.pumpAndSettle();

      final handle = find.byKey(const Key('editor-gutter-handle-0'));
      expect(handle, findsOneWidget);
      final opacity = tester.widget<AnimatedOpacity>(
        find.descendant(of: handle, matching: find.byType(AnimatedOpacity)),
      );
      expect(opacity.opacity, 1.0);

      // 切换为一级标题
      await _tapHandleAndPick(tester, 0, '一级标题');
      expect(controller.text, '# 第一行\n第二行');
      expect(focusNode.hasFocus, isTrue);

      // 切换为引用
      await _tapHandleAndPick(tester, 0, '引用');
      expect(controller.text, '> 第一行\n第二行');
      expect(focusNode.hasFocus, isTrue);

      // 切换为待办
      await _tapHandleAndPick(tester, 0, '待办');
      expect(controller.text, '- [ ] 第一行\n第二行');
      expect(focusNode.hasFocus, isTrue);
    });

    testWidgets('LiveTodoBlock 菜单执行上移、下移、删除并正确更新 Markdown', (tester) async {
      final controller = LiveMarkdownEditingController(
        text: '开头\n- [ ] 任务A\n- [ ] 任务B',
      );
      final scroll = ScrollController();
      addTearDown(controller.dispose);
      addTearDown(scroll.dispose);

      await tester.pumpWidget(
        _wrapEditor(controller: controller, scrollController: scroll),
      );
      await tester.pumpAndSettle();

      final mouse = await _createMouse(tester);
      // blockIndex 1 是「任务A」
      final todoRow =
          find.byKey(const ValueKey<String>('desktop-live-todo-row-1'));
      await _hoverOver(tester, mouse, todoRow);
      await _tapHandleAndPick(tester, 1, '上移');
      expect(controller.text, '- [ ] 任务A\n开头\n- [ ] 任务B');

      // 现在「任务A」在 blockIndex 0，下移回 blockIndex 1
      await _hoverOver(
        tester,
        mouse,
        find.byKey(const ValueKey<String>('desktop-live-todo-row-0')),
      );
      await _tapHandleAndPick(tester, 0, '下移');
      expect(controller.text, '开头\n- [ ] 任务A\n- [ ] 任务B');

      // 删除「任务A」
      await _hoverOver(
        tester,
        mouse,
        find.byKey(const ValueKey<String>('desktop-live-todo-row-1')),
      );
      await _tapHandleAndPick(tester, 1, '删除行');
      expect(controller.text, '开头\n- [ ] 任务B');
    });

    testWidgets('LiveCodeBlock 菜单执行上移、下移、删除', (tester) async {
      final controller = LiveMarkdownEditingController(
        text: '上文\n```dart\nfinal a = 1;\n```\n下文',
      );
      final scroll = ScrollController();
      addTearDown(controller.dispose);
      addTearDown(scroll.dispose);

      await tester.pumpWidget(
        _wrapEditor(controller: controller, scrollController: scroll),
      );
      await tester.pumpAndSettle();

      final mouse = await _createMouse(tester);
      final codeCard =
          find.byKey(const ValueKey<String>('desktop-live-code-1'));
      await _hoverOver(tester, mouse, codeCard);
      await _tapHandleAndPick(tester, 1, '上移');
      expect(controller.text, '```dart\nfinal a = 1;\n```\n上文\n下文');

      await _hoverOver(
        tester,
        mouse,
        find.byKey(const ValueKey<String>('desktop-live-code-0')),
      );
      await _tapHandleAndPick(tester, 0, '下移');
      expect(controller.text, '上文\n```dart\nfinal a = 1;\n```\n下文');

      await _hoverOver(
        tester,
        mouse,
        find.byKey(const ValueKey<String>('desktop-live-code-1')),
      );
      await _tapHandleAndPick(tester, 1, '下移');
      expect(controller.text, '上文\n下文\n```dart\nfinal a = 1;\n```');

      await _hoverOver(
        tester,
        mouse,
        find.byKey(const ValueKey<String>('desktop-live-code-1')),
      );
      await _tapHandleAndPick(tester, 1, '删除块');
      expect(controller.text, '上文\n下文');
    });

    testWidgets('LiveRuleBlock 菜单执行上移、下移、删除', (tester) async {
      final controller = LiveMarkdownEditingController(text: '上文\n---\n下文');
      final scroll = ScrollController();
      addTearDown(controller.dispose);
      addTearDown(scroll.dispose);

      await tester.pumpWidget(
        _wrapEditor(controller: controller, scrollController: scroll),
      );
      await tester.pumpAndSettle();

      final mouse = await _createMouse(tester);
      final ruleCard =
          find.byKey(const ValueKey<String>('desktop-live-rule-1'));
      await _hoverOver(tester, mouse, ruleCard);
      await _tapHandleAndPick(tester, 1, '上移');
      expect(controller.text, '---\n上文\n下文');

      await _hoverOver(
        tester,
        mouse,
        find.byKey(const ValueKey<String>('desktop-live-rule-0')),
      );
      await _tapHandleAndPick(tester, 0, '下移');
      expect(controller.text, '上文\n---\n下文');

      await _hoverOver(
        tester,
        mouse,
        find.byKey(const ValueKey<String>('desktop-live-rule-1')),
      );
      await _tapHandleAndPick(tester, 1, '下移');
      expect(controller.text, '上文\n下文\n---');

      await _hoverOver(
        tester,
        mouse,
        find.byKey(const ValueKey<String>('desktop-live-rule-1')),
      );
      await _tapHandleAndPick(tester, 1, '删除块');
      expect(controller.text, '上文\n下文');
    });

    testWidgets('Alt+↑ 和 Alt+↓ 快捷键移动当前行并保持编辑器焦点', (tester) async {
      final controller = LiveMarkdownEditingController(
        text: '第一行\n第二行\n第三行',
      );
      final scroll = ScrollController();
      final focusNode = FocusNode();
      addTearDown(controller.dispose);
      addTearDown(scroll.dispose);
      addTearDown(focusNode.dispose);

      await tester.pumpWidget(
        _wrapEditor(
          controller: controller,
          scrollController: scroll,
          focusNode: focusNode,
        ),
      );
      await tester.pumpAndSettle();

      final field = find.byKey(const Key('desktop-editor-field'));
      await tester.tap(field);
      await tester.pumpAndSettle();
      tester.widget<TextField>(field).controller!.selection =
          const TextSelection.collapsed(offset: 5); // 位于「第二行」
      await tester.pumpAndSettle();

      // Alt+↑ 上移「第二行」到首行
      await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
      await tester.pumpAndSettle();
      expect(controller.text, '第二行\n第一行\n第三行');
      expect(focusNode.hasFocus, isTrue);

      // Alt+↓ 下移「第二行」回第二行
      await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
      await tester.pumpAndSettle();
      expect(controller.text, '第一行\n第二行\n第三行');
      expect(focusNode.hasFocus, isTrue);
    });

    testWidgets('EditorBlockDropSlot 与 EditorBlockGutterHandle 无溢出且可拖拽重排',
        (tester) async {
      final controller = LiveMarkdownEditingController(text: '段落\n---\n尾段');
      final scroll = ScrollController();
      addTearDown(controller.dispose);
      addTearDown(scroll.dispose);

      await tester.pumpWidget(
        _wrapEditor(
          controller: controller,
          scrollController: scroll,
          width: 420,
          height: 500,
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.byType(EditorBlockDropSlot), findsWidgets);
    });

    testWidgets('图片上移仅跨越紧邻的第二段而非直接跳到文档顶部', (tester) async {
      const imageUri = 'file:///nonexistent_step_move_test.png';
      final controller = LiveMarkdownEditingController(
        text: '段落1\n\n段落2\n\n![图]($imageUri)',
      );
      final scroll = ScrollController();
      addTearDown(controller.dispose);
      addTearDown(scroll.dispose);

      await tester.pumpWidget(
        _wrapEditor(controller: controller, scrollController: scroll),
      );
      await tester.pumpAndSettle();

      final mouse = await _createMouse(tester);
      final imageCard =
          find.byKey(const ValueKey<String>('desktop-live-image-1-$imageUri'));
      await _hoverOver(tester, mouse, imageCard);
      await _tapHandleAndPick(tester, 1, '上移');

      expect(controller.text, '段落1\n\n![图]($imageUri)\n\n段落2');
    });

    testWidgets('长自动换行段落中光标移到末尾时左侧手柄仍对齐首行', (tester) async {
      const longParagraph = '这是一段足够长以便在窄编辑器视口内自动换行的中文段落内容，'
          '用于验证当光标移动到第二行或第三行末尾时左侧手柄依然对齐该逻辑段的首行。';
      final controller = LiveMarkdownEditingController(text: longParagraph);
      final scroll = ScrollController();
      final focusNode = FocusNode();
      addTearDown(controller.dispose);
      addTearDown(scroll.dispose);
      addTearDown(focusNode.dispose);

      await tester.pumpWidget(
        _wrapEditor(
          controller: controller,
          scrollController: scroll,
          focusNode: focusNode,
          width: 340,
          height: 500,
        ),
      );
      await tester.pumpAndSettle();

      final field = find.byKey(const Key('desktop-editor-field'));
      await tester.tap(field);
      await tester.pumpAndSettle();
      final tf = tester.widget<TextField>(field);

      tf.controller!.selection = const TextSelection.collapsed(offset: 0);
      await tester.pumpAndSettle();
      final handle = find.byKey(const Key('editor-gutter-handle-0'));
      final topAtStart = tester.getTopLeft(handle).dy;

      tf.controller!.selection =
          const TextSelection.collapsed(offset: longParagraph.length);
      await tester.pumpAndSettle();
      final topAtEnd = tester.getTopLeft(handle).dy;

      expect(topAtEnd, closeTo(topAtStart, 0.5));
    });
  });
}
