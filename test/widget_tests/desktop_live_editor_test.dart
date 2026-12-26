import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/models/note_model.dart';
import 'package:inkpaper/providers/app_provider.dart';
import 'package:inkpaper/screens/desktop/desktop_editor_pane.dart';
import 'package:inkpaper/screens/desktop/desktop_style.dart';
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
  group('DesktopLiveEditor 与单画布 Live Preview 文档流', () {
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

    testWidgets('点击就近待办复选框直接写回 [ ] ↔ [x] 并触发自动保存', (tester) async {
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

    testWidgets('text -> image -> text 原地内联渲染，隐藏 raw file:///，且编辑后段落保持全文完整',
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
      final fields =
          tester.widgetList<TextField>(find.byType(TextField)).toList();
      expect(fields.length, 2);
      for (final f in fields) {
        expect(f.controller!.text.contains('file:///'), isFalse);
      }

      // 图片位于两个文本块之间（垂直顺序：开头文字 < 示例 < 结尾文字）。
      final topY =
          tester.getTopLeft(find.byKey(const Key('desktop-editor-field'))).dy;
      final imgY = tester.getTopLeft(find.text('示例')).dy;
      final bottomY = tester
          .getTopLeft(
            find.byKey(const ValueKey<String>('desktop-live-segment-1')),
          )
          .dy;
      expect(topY, lessThan(imgY));
      expect(imgY, lessThan(bottomY));

      // 图片外框为透明底 + ClipRRect(borderRadius: 10) + noteCardBorder。
      final clip = tester.widget<ClipRRect>(
        find
            .ancestor(
              of: find.text('示例'),
              matching: find.byType(ClipRRect),
            )
            .first,
      );
      expect(clip.borderRadius, BorderRadius.circular(10));
      final frameBox = tester.widget<DecoratedBox>(
        find
            .ancestor(
              of: find.byWidget(clip),
              matching: find.byType(DecoratedBox),
            )
            .first,
      );
      final frameDeco = frameBox.decoration as BoxDecoration;
      expect(frameDeco.color, Colors.transparent);

      // 编辑后段落，宿主控制器保留完整 Markdown（前段 + 图片 + 新后段）。
      final secondSeg =
          find.byKey(const ValueKey<String>('desktop-live-segment-1'));
      await tester.enterText(secondSeg, '\n结尾文字已更新');
      await tester.pumpAndSettle();
      expect(
        controller.text,
        '开头文字\n\n![示例]($uri)\n\n结尾文字已更新',
      );

      // 点击图片触发回调。
      await tester.tap(find.text('示例'));
      await tester.pump();
      expect(tappedUri, uri);

      // 悬停显示操作浮层并点击删除。
      final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
      addTearDown(gesture.removePointer);
      await gesture.addPointer(location: tester.getCenter(find.text('示例')));
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('删除'));
      await tester.pumpAndSettle();

      expect(controller.text.contains('![示例]'), isFalse);
      expect(controller.text.contains('开头文字'), isTrue);
      expect(controller.text.contains('结尾文字已更新'), isTrue);
    });

    testWidgets('图片后段 offset 0 连续两次 Backspace：先高亮选中图片，再删除图片', (tester) async {
      const uri = 'file:///C:/tmp/nonexistent_demo.png';
      const initial = '前文\n![图]($uri)\n后文';
      final controller = LiveMarkdownEditingController(text: initial);
      final scrollController = ScrollController();
      final focusNode = FocusNode();
      addTearDown(controller.dispose);
      addTearDown(scrollController.dispose);
      addTearDown(focusNode.dispose);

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
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final secondSeg =
          find.byKey(const ValueKey<String>('desktop-live-segment-1'));
      final secondField = tester.widget<TextField>(secondSeg);
      await tester.tap(secondSeg);
      await tester.pump();
      secondField.controller!.selection =
          const TextSelection.collapsed(offset: 0);
      await tester.pump();

      // 第一次 Backspace：选中图片（描边切换为 accent 色）。
      await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
      await tester.pumpAndSettle();

      final context = tester.element(find.text('图'));
      final clip = tester.widget<ClipRRect>(
        find
            .ancestor(of: find.text('图'), matching: find.byType(ClipRRect))
            .first,
      );
      final selectedBox = tester.widget<DecoratedBox>(
        find
            .ancestor(
              of: find.byWidget(clip),
              matching: find.byType(DecoratedBox),
            )
            .first,
      );
      final selectedDeco = selectedBox.decoration as BoxDecoration;
      expect(
        (selectedDeco.border! as Border).top.color,
        DesktopTokens.accent(context),
      );
      expect(controller.text.contains('![图]'), isTrue);

      // 第二次 Backspace：删除图片行。
      await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
      await tester.pumpAndSettle();

      expect(controller.text.contains('![图]'), isFalse);
      expect(controller.text, '前文\n后文');
    });

    testWidgets('悬停「编辑源码」可原地编辑图片 Markdown 并在点击「完成」后写回', (tester) async {
      const uri = 'file:///C:/tmp/nonexistent_demo.png';
      const initial = '前文\n![旧标题]($uri)\n后文';
      final controller = LiveMarkdownEditingController(text: initial);
      final scrollController = ScrollController();
      final focusNode = FocusNode();
      addTearDown(controller.dispose);
      addTearDown(scrollController.dispose);
      addTearDown(focusNode.dispose);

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
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
      addTearDown(gesture.removePointer);
      await gesture.addPointer(location: tester.getCenter(find.text('旧标题')));
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('编辑源码'));
      await tester.pumpAndSettle();

      final sourceField = find.byWidgetPredicate(
        (w) => w is TextField && w.controller?.text == '![旧标题]($uri)',
      );
      expect(sourceField, findsOneWidget);

      await tester.enterText(sourceField, '![新标题]($uri)');
      await tester.tap(find.text('完成'));
      await tester.pumpAndSettle();

      expect(controller.text, '前文\n![新标题]($uri)\n后文');
      expect(find.text('新标题'), findsOneWidget);
    });

    testWidgets('Ctrl+/ 在实时渲染与纯源码模式之间切换并显示完整 raw 图片语法', (tester) async {
      const uri = 'file:///C:/tmp/nonexistent_demo.png';
      final note = _makeNote('n1', '# 标题\n\n![图]($uri)\n\n内容');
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
      final rawField = tester
          .widget<TextField>(find.byKey(const Key('desktop-editor-field')));
      expect(rawField.controller!.text.contains('![图]($uri)'), isTrue);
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
