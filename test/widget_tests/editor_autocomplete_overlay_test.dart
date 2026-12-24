import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/screens/desktop/editor/editor_autocomplete_overlay.dart';
import 'package:inkpaper/screens/desktop/editor/editor_slash_commands.dart';
import 'package:inkpaper/screens/desktop/editor/editor_tag_suggestions.dart';

Widget _wrap(Widget child) => MaterialApp(
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF2C9678)),
        useMaterial3: true,
      ),
      home: Scaffold(body: Center(child: child)),
    );

final List<TagSuggestion> _tags = <TagSuggestion>[
  const TagSuggestion(
    fullPath: '工作/项目A',
    label: '项目A',
    depth: 1,
    matchedIndexes: <int>[],
    score: 100,
  ),
  const TagSuggestion(
    fullPath: '生活/读书笔记',
    label: '读书笔记',
    depth: 1,
    matchedIndexes: <int>[],
    score: 80,
  ),
  const TagSuggestion(
    fullPath: '工作/日常',
    label: '日常',
    depth: 1,
    matchedIndexes: <int>[],
    score: 50,
  ),
];

void main() {
  testWidgets('标签浮层渲染全部候选项，显示标签名与多级路径', (tester) async {
    await tester.pumpWidget(
      _wrap(
        EditorAutocompleteOverlay(
          items: _tags,
          selectedIndex: 0,
          onSelect: (_) {},
          onDismiss: () {},
        ),
      ),
    );
    await tester.pump();

    expect(find.text('项目A'), findsOneWidget);
    expect(find.text('读书笔记'), findsOneWidget);
    expect(find.text('日常'), findsOneWidget);
    expect(find.text('工作/项目A'), findsOneWidget);
  });

  testWidgets('↓ 移动高亮，Enter 接受当前高亮项', (tester) async {
    int? highlighted;
    TagSuggestion? selected;
    await tester.pumpWidget(
      _wrap(
        EditorAutocompleteOverlay(
          items: _tags,
          selectedIndex: 0,
          onHighlightChanged: (index) => highlighted = index,
          onSelect: (item) => selected = item,
          onDismiss: () {},
        ),
      ),
    );
    await tester.pump();

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    expect(highlighted, 1);

    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(selected, _tags[1]);
  });

  testWidgets('Esc 关闭浮层', (tester) async {
    var dismissed = false;
    await tester.pumpWidget(
      _wrap(
        EditorAutocompleteOverlay(
          items: _tags,
          selectedIndex: 0,
          onSelect: (_) {},
          onDismiss: () => dismissed = true,
        ),
      ),
    );
    await tester.pump();

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    expect(dismissed, isTrue);
  });

  testWidgets('斜杠菜单渲染命令，点击条目回调选择', (tester) async {
    final commands = filterSlashCommands('');
    SlashCommand? selected;
    await tester.pumpWidget(
      _wrap(
        SlashCommandMenu(
          items: commands,
          selectedIndex: 0,
          onSelect: (command) => selected = command,
          onDismiss: () {},
        ),
      ),
    );
    await tester.pump();

    expect(find.text('标题'), findsOneWidget);
    expect(find.text('AI 续写'), findsOneWidget);

    await tester.tap(find.text('待办'));
    await tester.pump();
    expect(selected?.id, SlashCommandId.todo);
  });

  testWidgets('无候选显示空态文案', (tester) async {
    await tester.pumpWidget(
      _wrap(
        EditorAutocompleteOverlay(
          items: const <TagSuggestion>[],
          selectedIndex: -1,
          onSelect: (_) {},
          onDismiss: () {},
        ),
      ),
    );
    await tester.pump();
    expect(find.text('无匹配标签'), findsOneWidget);
  });
}
