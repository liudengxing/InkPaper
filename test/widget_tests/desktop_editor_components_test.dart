import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/screens/desktop/editor/editor_find_replace_bar.dart';
import 'package:inkpaper/screens/desktop/editor/editor_split_view.dart';
import 'package:inkpaper/screens/desktop/editor/editor_status_bar.dart';
import 'package:inkpaper/themes/app_theme.dart';

Widget _wrap(Widget child) => MaterialApp(
      home: Scaffold(body: child),
    );

const Key _findField = Key('editor-find-field');
const Key _replaceField = Key('editor-replace-field');

Future<void> _sendCtrlH(WidgetTester tester) async {
  await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
  await tester.sendKeyEvent(LogicalKeyboardKey.keyH);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
}

void main() {
  group('EditorFindReplaceBar 浮条交互', () {
    testWidgets('显示匹配计数，下一个 / 上一个循环切换', (tester) async {
      final controller = TextEditingController(text: 'foo foo foo');
      var closed = false;
      await tester.pumpWidget(
        _wrap(
          EditorFindReplaceBar(
            controller: controller,
            onClose: () => closed = true,
          ),
        ),
      );

      await tester.enterText(find.byKey(_findField), 'foo');
      await tester.pump();
      expect(find.text('1/3'), findsOneWidget);

      await tester.tap(find.byTooltip('下一个 (Ctrl+G)'));
      await tester.pump();
      expect(find.text('2/3'), findsOneWidget);

      await tester.tap(find.byTooltip('上一个 (Ctrl+Shift+G)'));
      await tester.pump();
      expect(find.text('1/3'), findsOneWidget);
      expect(closed, isFalse);
    });

    testWidgets('Ctrl+H 展开替换行，替换当前匹配并回调结果', (tester) async {
      final controller = TextEditingController(text: 'foo foo foo');
      FindReplaceResult? applied;
      await tester.pumpWidget(
        _wrap(
          EditorFindReplaceBar(
            controller: controller,
            onReplaceApplied: (result) => applied = result,
          ),
        ),
      );

      await tester.enterText(find.byKey(_findField), 'foo');
      await tester.pump();

      await _sendCtrlH(tester);
      await tester.pump();
      expect(find.byKey(_replaceField), findsOneWidget);

      await tester.enterText(find.byKey(_replaceField), 'bar');
      await tester.tap(find.text('替换'));
      await tester.pump();

      expect(applied, isNotNull);
      expect(applied!.replacedCount, 1);
      expect(applied!.text, 'bar foo foo');
    });

    testWidgets('全部替换回调全部条数', (tester) async {
      final controller = TextEditingController(text: 'foo foo foo');
      FindReplaceResult? applied;
      await tester.pumpWidget(
        _wrap(
          EditorFindReplaceBar(
            controller: controller,
            onReplaceApplied: (result) => applied = result,
          ),
        ),
      );

      await tester.enterText(find.byKey(_findField), 'foo');
      await tester.pump();
      await _sendCtrlH(tester);
      await tester.pump();
      await tester.enterText(find.byKey(_replaceField), 'bar');
      await tester.tap(find.text('全部替换'));
      await tester.pump();

      expect(applied!.replacedCount, 3);
      expect(applied!.text, 'bar bar bar');
    });

    testWidgets('Esc 关闭浮条并回调 onClose', (tester) async {
      final controller = TextEditingController(text: 'foo');
      var closed = false;
      await tester.pumpWidget(
        _wrap(
          EditorFindReplaceBar(
            controller: controller,
            onClose: () => closed = true,
          ),
        ),
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      expect(closed, isTrue);
    });

    testWidgets('选区变化但文本未变时，下一个 / 上一个不会跳回 1/N', (tester) async {
      final controller = TextEditingController(text: 'foo foo foo');
      await tester.pumpWidget(
        _wrap(
          EditorFindReplaceBar(
            controller: controller,
            onCurrentMatch: (range) {
              if (range != null) {
                controller.selection = TextSelection(
                  baseOffset: range.start,
                  extentOffset: range.end,
                );
              }
            },
          ),
        ),
      );

      await tester.enterText(find.byKey(_findField), 'foo');
      await tester.pump();
      expect(find.text('1/3'), findsOneWidget);

      await tester.tap(find.byTooltip('下一个 (Ctrl+G)'));
      await tester.pump();
      expect(find.text('2/3'), findsOneWidget);

      await tester.tap(find.byTooltip('下一个 (Ctrl+G)'));
      await tester.pump();
      expect(find.text('3/3'), findsOneWidget);

      await tester.tap(find.byTooltip('上一个 (Ctrl+Shift+G)'));
      await tester.pump();
      expect(find.text('2/3'), findsOneWidget);
    });

    testWidgets('空搜索词显示 0/0 不崩溃', (tester) async {
      final controller = TextEditingController(text: '任意正文');
      await tester
          .pumpWidget(_wrap(EditorFindReplaceBar(controller: controller)));
      await tester.pump();
      expect(find.text('0/0'), findsOneWidget);
    });

    testWidgets('Ctrl+G / Ctrl+Shift+G 与查找框 Enter 切换匹配项', (tester) async {
      final controller = TextEditingController(text: 'foo foo foo');
      await tester
          .pumpWidget(_wrap(EditorFindReplaceBar(controller: controller)));

      await tester.enterText(find.byKey(_findField), 'foo');
      await tester.pump();
      expect(find.text('1/3'), findsOneWidget);

      // Ctrl+G 下一个
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyG);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();
      expect(find.text('2/3'), findsOneWidget);

      // Enter 下一个
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(find.text('3/3'), findsOneWidget);

      // Ctrl+Shift+G 上一个
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyG);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();
      expect(find.text('2/3'), findsOneWidget);
    });
  });

  group('EditorStatusBar 状态栏', () {
    testWidgets('显示字数与预计阅读时长', (tester) async {
      final text = 'a' * 350;
      await tester.pumpWidget(
        _wrap(
          EditorStatusBar(
            text: text,
            saveStatus: EditorSaveStatus.saved,
            mode: EditorViewMode.edit,
            zoom: 1.0,
          ),
        ),
      );
      expect(find.text('350 字'), findsOneWidget);
      expect(find.text('约 1 分钟'), findsOneWidget);
      expect(find.text('已保存'), findsOneWidget);
    });

    testWidgets('模式按钮点击回调切换模式', (tester) async {
      EditorViewMode? picked;
      await tester.pumpWidget(
        _wrap(
          EditorStatusBar(
            text: '正文',
            saveStatus: EditorSaveStatus.dirty,
            mode: EditorViewMode.edit,
            zoom: 1.0,
            onModeChanged: (mode) => picked = mode,
          ),
        ),
      );
      await tester.tap(find.byTooltip('阅读预览 (Ctrl+E)'));
      await tester.pump();
      expect(picked, EditorViewMode.preview);
      expect(find.text('未保存'), findsOneWidget);
    });

    testWidgets('缩放 +/- 按钮按 10% 步进回调并夹取', (tester) async {
      double? zoom;
      await tester.pumpWidget(
        _wrap(
          EditorStatusBar(
            text: '正文',
            saveStatus: EditorSaveStatus.saving,
            mode: EditorViewMode.split,
            zoom: 1.0,
            onZoomChanged: (value) => zoom = value,
          ),
        ),
      );
      await tester.tap(find.byTooltip('放大字号'));
      await tester.pump();
      expect(zoom, 1.1);

      await tester.tap(find.byTooltip('缩小字号'));
      await tester.pump();
      expect(zoom, 0.9);
      expect(find.text('保存中…'), findsOneWidget);

      await tester.tap(find.byTooltip('重置字号 (Ctrl+0)'));
      await tester.pump();
      expect(zoom, 1.0);
    });
  });

  group('EditorSplitView 分栏视图', () {
    testWidgets('编辑模式渲染输入框与占位预览', (tester) async {
      final controller = TextEditingController(text: '正文内容');
      await tester.pumpWidget(
        _wrap(
          EditorSplitView(
            controller: controller,
            mode: EditorViewMode.edit,
            previewBuilder: (context, text) => Text(text),
          ),
        ),
      );
      expect(find.byType(TextField), findsOneWidget);
      expect(find.text('正文内容'), findsOneWidget);
    });

    testWidgets('分栏模式同时渲染编辑器与预览', (tester) async {
      final controller = TextEditingController(text: '分栏正文');
      await tester.pumpWidget(
        _wrap(
          EditorSplitView(
            controller: controller,
            mode: EditorViewMode.split,
            previewBuilder: (context, text) => Text('预览:$text'),
          ),
        ),
      );
      expect(find.byType(TextField), findsOneWidget);
      expect(find.text('预览:分栏正文'), findsOneWidget);
    });

    testWidgets('纯阅读模式只渲染预览', (tester) async {
      final controller = TextEditingController(text: '阅读正文');
      await tester.pumpWidget(
        _wrap(
          EditorSplitView(
            controller: controller,
            mode: EditorViewMode.preview,
            previewBuilder: (context, text) => Text('预览:$text'),
          ),
        ),
      );
      expect(find.byType(TextField), findsNothing);
      expect(find.text('预览:阅读正文'), findsOneWidget);
    });

    testWidgets('全局 InputDecorationTheme 有描边时聚焦也不画框、光标不外突', (tester) async {
      final controller = TextEditingController();
      final focusNode = FocusNode();
      addTearDown(focusNode.dispose);
      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.lightTheme(),
          home: Scaffold(
            body: EditorSplitView(
              controller: controller,
              focusNode: focusNode,
              mode: EditorViewMode.edit,
            ),
          ),
        ),
      );
      focusNode.requestFocus();
      await tester.pump();

      final textField = tester.widget<TextField>(find.byType(TextField));
      final context = tester.element(find.byType(TextField));
      final effective = textField.decoration!.applyDefaults(
        Theme.of(context).inputDecorationTheme,
      );
      expect(effective.border, InputBorder.none);
      expect(effective.enabledBorder, InputBorder.none);
      expect(effective.focusedBorder, InputBorder.none);
      expect(effective.disabledBorder, InputBorder.none);
      expect(effective.errorBorder, InputBorder.none);
      expect(effective.focusedErrorBorder, InputBorder.none);

      final editableElement = tester.element(
        find.descendant(
          of: find.byType(TextField),
          matching: find.byType(EditableText),
        ),
      );
      RenderEditable? foundEditable;
      void visitRenderObject(Element element) {
        if (foundEditable != null) {
          return;
        }
        final renderObject = element.renderObject;
        if (renderObject is RenderEditable) {
          foundEditable = renderObject;
          return;
        }
        element.visitChildElements(visitRenderObject);
      }

      visitRenderObject(editableElement);
      final renderEditable = foundEditable!;
      expect(renderEditable, isNotNull);
      final caret = renderEditable.getLocalRectForCaret(
        const TextPosition(offset: 0),
      );
      expect(caret.left, greaterThanOrEqualTo(0));
      expect(caret.top, greaterThanOrEqualTo(0));
      expect(caret.bottom, lessThanOrEqualTo(renderEditable.size.height));
    });
  });
}
