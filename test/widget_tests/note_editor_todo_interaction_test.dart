import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/providers/app_provider.dart';
import 'package:inkpaper/widgets/note_editor.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

Widget _buildApp({
  required String initialContent,
  required ValueChanged<String> onSaved,
}) =>
    ChangeNotifierProvider(
      create: (_) => AppProvider(),
      child: MaterialApp(
        home: Scaffold(
          body: NoteEditor(
            fullScreen: true,
            initialContent: initialContent,
            onSave: (content) async => onSaved(content),
          ),
        ),
      ),
    );

final Finder _editorField = find.byWidgetPredicate(
  (widget) => widget is TextField && widget.autofocus,
);

TextEditingController _controller(WidgetTester tester) =>
    tester.widget<TextField>(_editorField).controller!;

Offset _checkboxCenter(WidgetTester tester, int boxOffset) {
  final editableState = tester.state<EditableTextState>(
    find.byType(EditableText),
  );
  final renderEditable = editableState.renderEditable;
  final startRect =
      renderEditable.getLocalRectForCaret(TextPosition(offset: boxOffset));
  final endRect =
      renderEditable.getLocalRectForCaret(TextPosition(offset: boxOffset + 2));
  final centerLocal = Offset(
    (startRect.left + endRect.left) / 2,
    (startRect.top + startRect.bottom) / 2,
  );
  return renderEditable.localToGlobal(centerLocal);
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  testWidgets('点击复选框可在未完成与已完成之间切换，并按 Markdown 保存', (tester) async {
    String? saved;
    await tester.pumpWidget(
      _buildApp(
        initialContent: '- [ ] 买牛奶',
        onSaved: (content) => saved = content,
      ),
    );
    await tester.pumpAndSettle();

    final controller = _controller(tester);
    expect(controller.text, '☐ 买牛奶');

    await tester.tapAt(_checkboxCenter(tester, 0));
    await tester.pumpAndSettle();
    expect(controller.text, '☑ 买牛奶');

    await tester.tapAt(_checkboxCenter(tester, 0));
    await tester.pumpAndSettle();
    expect(controller.text, '☐ 买牛奶');

    await tester.tapAt(_checkboxCenter(tester, 0));
    await tester.pumpAndSettle();
    expect(controller.text, '☑ 买牛奶');

    await tester.tap(find.text('完成'));
    await tester.pumpAndSettle();
    expect(saved, '- [x] 买牛奶');
  });

  testWidgets('点击待办正文文字不会切换复选框状态', (tester) async {
    await tester.pumpWidget(
      _buildApp(
        initialContent: '- [ ] 买牛奶',
        onSaved: (_) {},
      ),
    );
    await tester.pumpAndSettle();

    final controller = _controller(tester);
    final editableState = tester.state<EditableTextState>(
      find.byType(EditableText),
    );
    final renderEditable = editableState.renderEditable;
    final textRect =
        renderEditable.getLocalRectForCaret(const TextPosition(offset: 4));
    final textTap = renderEditable.localToGlobal(textRect.center);

    await tester.tapAt(textTap);
    await tester.pumpAndSettle();
    expect(controller.text, '☐ 买牛奶');
  });

  testWidgets('待办回车自动续写，空待办回车干净退出', (tester) async {
    await tester.pumpWidget(
      _buildApp(
        initialContent: '- [ ] 第一项',
        onSaved: (_) {},
      ),
    );
    await tester.pumpAndSettle();

    final controller = _controller(tester);
    controller.selection =
        TextSelection.collapsed(offset: controller.text.length);

    tester.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: '☐ 第一项\n',
        selection: TextSelection.collapsed(offset: 6),
      ),
    );
    await tester.pump();
    expect(controller.text, '☐ 第一项\n☐ ');
    expect(controller.selection, const TextSelection.collapsed(offset: 8));

    tester.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: '☐ 第一项\n☐ \n',
        selection: TextSelection.collapsed(offset: 9),
      ),
    );
    await tester.pump();
    expect(controller.text, '☐ 第一项\n');
    expect(controller.selection, const TextSelection.collapsed(offset: 6));
  });

  testWidgets('在待办正文行首退格干净移除待办前缀不留空格', (tester) async {
    await tester.pumpWidget(
      _buildApp(
        initialContent: '- [ ] 买牛奶',
        onSaved: (_) {},
      ),
    );
    await tester.pumpAndSettle();

    final controller = _controller(tester);
    controller.selection = const TextSelection.collapsed(offset: 2);

    tester.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: '☐买牛奶',
        selection: TextSelection.collapsed(offset: 1),
      ),
    );
    await tester.pump();
    expect(controller.text, '买牛奶');
    expect(controller.selection, const TextSelection.collapsed(offset: 0));
  });

  testWidgets('工具栏待办按钮再次点击可干净取消当前行待办', (tester) async {
    await tester.pumpWidget(
      _buildApp(
        initialContent: '买牛奶',
        onSaved: (_) {},
      ),
    );
    await tester.pumpAndSettle();

    final controller = _controller(tester);
    await tester.tap(find.byIcon(Icons.check_box_outlined));
    await tester.pump();
    expect(controller.text, '☐ 买牛奶');

    await tester.tap(find.byIcon(Icons.check_box_outlined));
    await tester.pump();
    expect(controller.text, '买牛奶');
  });
}
