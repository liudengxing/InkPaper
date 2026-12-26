import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/models/note_model.dart';
import 'package:inkpaper/providers/app_provider.dart';
import 'package:inkpaper/screens/desktop/desktop_editor_pane.dart';
import 'package:inkpaper/screens/desktop/editor/desktop_live_editor.dart';
import 'package:inkpaper/screens/desktop/editor/editor_split_view.dart';
import 'package:inkpaper/screens/desktop/editor/live_markdown_controller.dart';
import 'package:provider/provider.dart';

Note _makeNote(String id, String content) {
  final now = DateTime(2026, 12, 26, 14);
  return Note(
    id: id,
    content: content,
    tags: Note.extractTagsFromContent(content),
    createdAt: now,
    updatedAt: now,
  );
}

class _FakeProvider extends AppProvider {
  _FakeProvider(this._notes);

  final List<Note> _notes;
  final List<String> updatedContents = <String>[];

  @override
  List<Note> get notes => List<Note>.unmodifiable(_notes);

  @override
  Note? getNoteById(String noteId) {
    for (final note in _notes) {
      if (note.id == noteId) {
        return note;
      }
    }
    return null;
  }

  @override
  Future<bool> updateNote(Note note, String newContent) async {
    updatedContents.add(newContent);
    return true;
  }
}

void main() {
  group('DesktopLiveEditor 与单画布 Live Preview 集成', () {
    testWidgets('DesktopEditorPane 默认进入单画布实时渲染且无 Icons.*', (tester) async {
      final note = _makeNote('n1', '# 标题\n\n正文内容');
      final provider = _FakeProvider(<Note>[note]);
      addTearDown(provider.dispose);

      await tester.pumpWidget(
        ChangeNotifierProvider<AppProvider>.value(
          value: provider,
          child: MaterialApp(
            theme: ThemeData(
              colorScheme:
                  ColorScheme.fromSeed(seedColor: const Color(0xFF2C9678)),
            ),
            home: Scaffold(
              body: DesktopEditorPane(
                note: note,
                onCreated: (_) {},
                onDeleted: (_) {},
                onCancelDraft: () {},
                onTagTap: (_) {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final splitView =
          tester.widget<EditorSplitView>(find.byType(EditorSplitView));
      expect(splitView.mode, EditorViewMode.edit);
      expect(splitView.livePreviewEnabled, isTrue);
      expect(find.byType(DesktopLiveEditor), findsOneWidget);
      expect(find.byType(Icon), findsNothing);
    });

    testWidgets('点击内联待办复选框直接写回 [ ] ↔ [x] 并触发自动保存', (tester) async {
      final note = _makeNote('n1', '- [ ] 买牛奶\n- [x] 写报告');
      final provider = _FakeProvider(<Note>[note]);
      addTearDown(provider.dispose);

      await tester.pumpWidget(
        ChangeNotifierProvider<AppProvider>.value(
          value: provider,
          child: MaterialApp(
            theme: ThemeData(
              colorScheme:
                  ColorScheme.fromSeed(seedColor: const Color(0xFF2C9678)),
            ),
            home: Scaffold(
              body: DesktopEditorPane(
                note: note,
                onCreated: (_) {},
                onDeleted: (_) {},
                onCancelDraft: () {},
                onTagTap: (_) {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('desktop-live-todo-list')), findsOneWidget);
      await tester
          .tap(find.byKey(const ValueKey<String>('desktop-live-todo-0')));
      await tester.pump(const Duration(milliseconds: 1000));

      final field = tester
          .widget<TextField>(find.byKey(const Key('desktop-editor-field')));
      expect(field.controller!.text, '- [x] 买牛奶\n- [x] 写报告');
      expect(provider.updatedContents, isNotEmpty);
      expect(provider.updatedContents.last, '- [x] 买牛奶\n- [x] 写报告');
    });

    testWidgets('Windows file:/// 图片卡片可点击回调且悬停删除按钮移除 Markdown 引用',
        (tester) async {
      const uri = 'file:///C:/tmp/nonexistent_demo.png';
      const initial = '开头文字\n\n![示例]($uri)\n\n结尾文字';
      final controller = LiveMarkdownEditingController(text: initial);
      final scrollController = ScrollController();
      final focusNode = FocusNode();
      addTearDown(controller.dispose);
      addTearDown(scrollController.dispose);
      addTearDown(focusNode.dispose);

      String? tappedUri;
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(
            colorScheme:
                ColorScheme.fromSeed(seedColor: const Color(0xFF2C9678)),
          ),
          home: Scaffold(
            body: DesktopLiveEditor(
              controller: controller,
              scrollController: scrollController,
              focusNode: focusNode,
              fieldKey: const Key('desktop-editor-field'),
              onImageTap: (value) => tappedUri = value,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(Icon), findsNothing);
      final cardFinder = find.byKey(const Key('desktop-live-image-gallery'));
      expect(cardFinder, findsOneWidget);

      await tester.tap(find.text('示例'));
      await tester.pump();
      expect(tappedUri, uri);

      // 悬停显示操作浮层并点击删除
      final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
      addTearDown(gesture.removePointer);
      await gesture.addPointer(location: tester.getCenter(find.text('示例')));
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('删除图片引用'));
      await tester.pumpAndSettle();

      expect(controller.text.contains('![示例]'), isFalse);
      expect(controller.text.contains('开头文字'), isTrue);
      expect(controller.text.contains('结尾文字'), isTrue);
    });

    testWidgets('Ctrl+/ 在实时渲染与纯源码模式之间切换', (tester) async {
      final note = _makeNote('n1', '# 标题\n\n内容');
      final provider = _FakeProvider(<Note>[note]);
      addTearDown(provider.dispose);

      await tester.pumpWidget(
        ChangeNotifierProvider<AppProvider>.value(
          value: provider,
          child: MaterialApp(
            theme: ThemeData(
              colorScheme:
                  ColorScheme.fromSeed(seedColor: const Color(0xFF2C9678)),
            ),
            home: Scaffold(
              body: DesktopEditorPane(
                note: note,
                onCreated: (_) {},
                onDeleted: (_) {},
                onCancelDraft: () {},
                onTagTap: (_) {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(DesktopLiveEditor), findsOneWidget);

      await tester.tap(find.byKey(const Key('desktop-editor-field')));
      await tester.pump();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.slash);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();

      expect(find.byType(DesktopLiveEditor), findsNothing);
      expect(
        tester
            .widget<EditorSplitView>(find.byType(EditorSplitView))
            .livePreviewEnabled,
        isFalse,
      );

      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.slash);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();

      expect(find.byType(DesktopLiveEditor), findsOneWidget);
    });
  });
}
