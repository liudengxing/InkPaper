import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/models/note_model.dart';
import 'package:inkpaper/providers/app_provider.dart';
import 'package:inkpaper/screens/desktop/desktop_editor_pane.dart';
import 'package:inkpaper/screens/desktop/desktop_style.dart';
import 'package:inkpaper/screens/desktop/editor/desktop_live_editor.dart';
import 'package:inkpaper/screens/desktop/editor/editor_autocomplete_overlay.dart';
import 'package:inkpaper/screens/desktop/editor/editor_split_view.dart';
import 'package:inkpaper/screens/desktop/editor/live_markdown_controller.dart';
import 'package:inkpaper/screens/desktop/state/desktop_tag_index_controller.dart';
import 'package:inkpaper/utils/attachment_cache.dart';
import 'package:path/path.dart' as p;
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

      expect(provider.updatedContents, isNotEmpty);
      expect(provider.updatedContents.last, '- [x] 买牛奶\n- [x] 写报告');

      // 切回纯源码模式验证宿主控制器中完整无损的 Markdown。
      await tester.tap(find.byKey(const Key('desktop-editor-field')));
      await tester.pump();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.slash);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();

      final field = tester
          .widget<TextField>(find.byKey(const Key('desktop-editor-field')));
      expect(field.controller!.text, '- [x] 买牛奶\n- [x] 写报告');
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

    testWidgets('单张图片保持 vertical: 12 留白与 maxHeight: 380', (tester) async {
      const uri = 'file:///C:/tmp/nonexistent_single.png';
      final controller = LiveMarkdownEditingController(text: '![单图]($uri)');
      final scrollController = ScrollController();
      addTearDown(controller.dispose);
      addTearDown(scrollController.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: DesktopLiveEditor(
              controller: controller,
              scrollController: scrollController,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final constrainedFinder = find.ancestor(
        of: find.text('单图'),
        matching: find.byWidgetPredicate(
          (w) =>
              w is ConstrainedBox &&
              w.constraints.maxWidth == 560 &&
              w.constraints.maxHeight == 380,
        ),
      );
      expect(constrainedFinder, findsOneWidget);
      final constrained = tester.widget<ConstrainedBox>(constrainedFinder);
      expect(constrained.constraints.maxHeight, 380);
      expect(constrained.constraints.maxWidth, 560);

      final padding = tester.widget<Padding>(
        find
            .ancestor(
              of: constrainedFinder,
              matching: find.byType(Padding),
            )
            .first,
      );
      expect(padding.padding, const EdgeInsets.symmetric(vertical: 12));
    });

    testWidgets('4 张连续图片聚合为 2×2 网格，点击打开灯箱，删除 1 张保留其余 3 张', (tester) async {
      const md = '前文\n'
          '![图1](file:///C:/tmp/1.png)\n'
          '![图2](file:///C:/tmp/2.png)\n'
          '![图3](file:///C:/tmp/3.png)\n'
          '![图4](file:///C:/tmp/4.png)\n'
          '后文';
      final controller = LiveMarkdownEditingController(text: md);
      final scrollController = ScrollController();
      addTearDown(controller.dispose);
      addTearDown(scrollController.dispose);

      String? tapped;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: DesktopLiveEditor(
              controller: controller,
              scrollController: scrollController,
              onImageTap: (uri) => tapped = uri,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final grid =
          find.byKey(const ValueKey<String>('desktop-live-image-grid-1-4'));
      expect(grid, findsOneWidget);

      // 2×2 排布：图1 与图2 同行，图3 与图4 同行且在下方。
      final p1 = tester.getTopLeft(find.text('图1'));
      final p2 = tester.getTopLeft(find.text('图2'));
      final p3 = tester.getTopLeft(find.text('图3'));
      final p4 = tester.getTopLeft(find.text('图4'));
      expect(p1.dy, moreOrLessEquals(p2.dy, epsilon: 1.0));
      expect(p3.dy, moreOrLessEquals(p4.dy, epsilon: 1.0));
      expect(p1.dx, lessThan(p2.dx));
      expect(p3.dy, greaterThan(p1.dy));

      await tester.tap(find.text('图2'));
      await tester.pump();
      expect(tapped, 'file:///C:/tmp/2.png');

      // 悬停图2 并删除：仅移除图2，其余 3 张完整保留。
      final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
      addTearDown(gesture.removePointer);
      await gesture.addPointer(location: tester.getCenter(find.text('图2')));
      await tester.pumpAndSettle();

      await tester.tap(
        find.descendant(
          of: find.byKey(
            const ValueKey<String>(
              'desktop-live-image-2-file:///C:/tmp/2.png',
            ),
          ),
          matching: find.byTooltip('删除'),
        ),
      );
      await tester.pumpAndSettle();

      expect(controller.text.contains('![图1]'), isTrue);
      expect(controller.text.contains('![图2]'), isFalse);
      expect(controller.text.contains('![图3]'), isTrue);
      expect(controller.text.contains('![图4]'), isTrue);
    });

    test('resolveDesktopLocalImageFile 优先走 AttachmentCache 并回退 file:///', () {
      final tempDir = Directory.systemTemp.createTempSync('inkpaper_img_test_');
      addTearDown(() {
        AttachmentCache.instance.debugSetImagesDir(null);
        if (tempDir.existsSync()) {
          tempDir.deleteSync(recursive: true);
        }
      });

      final cachedImg = File(p.join(tempDir.path, 'sample.png'))
        ..writeAsBytesSync(const <int>[0x89, 0x50, 0x4E, 0x47]);
      AttachmentCache.instance.debugSetImagesDir(tempDir.path);

      final byRelative = resolveDesktopLocalImageFile('images/sample.png');
      expect(byRelative?.path, cachedImg.path);

      final byFileUri =
          resolveDesktopLocalImageFile(Uri.file(cachedImg.path).toString());
      expect(byFileUri?.path, cachedImg.path);

      expect(resolveDesktopLocalImageFile('images/missing.png'), isNull);
    });

    testWidgets('初始加载或切换至以 #tag 结尾的笔记时不弹出标签补全，且顶栏显示时间戳而无顶部标签行', (tester) async {
      final noteA = _makeNote('a', '笔记 A\n#碎碎念');
      final noteB = _makeNote('b', '笔记 B\n#碎碎念');
      final provider = _FakeProvider(<Note>[noteA, noteB]);
      final tagIndex = DesktopTagIndexController(
        fetchVisibleNotes: () async => <Note>[noteA, noteB],
      );
      addTearDown(provider.dispose);
      addTearDown(tagIndex.dispose);
      await tagIndex.reload();

      Widget buildEditor(Note note) {
        return MultiProvider(
          providers: [
            ChangeNotifierProvider<AppProvider>.value(value: provider),
            ChangeNotifierProvider<DesktopTagIndexController>.value(
              value: tagIndex,
            ),
          ],
          child: MaterialApp(
            theme: ThemeData(
              colorScheme:
                  ColorScheme.fromSeed(seedColor: const Color(0xFF2C9678)),
            ),
            home: Scaffold(
              body: SizedBox(
                width: 900,
                height: 600,
                child: DesktopEditorPane(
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
      }

      await tester.pumpWidget(buildEditor(noteA));
      await tester.pumpAndSettle();
      expect(find.byType(EditorAutocompleteOverlay), findsNothing);
      expect(find.textContaining('创建 '), findsOneWidget);
      expect(find.text('标签'), findsNothing);

      await tester.pumpWidget(buildEditor(noteB));
      await tester.pumpAndSettle();
      expect(find.byType(EditorAutocompleteOverlay), findsNothing);
      expect(find.textContaining('创建 '), findsOneWidget);
    });

    testWidgets('--- 渲染为 1px 水平分割线（不显示原始 ---），支持点击选中与删除', (tester) async {
      const initial = '上文\n---\n下文';
      final controller = LiveMarkdownEditingController(text: initial);
      final scrollController = ScrollController();
      addTearDown(controller.dispose);
      addTearDown(scrollController.dispose);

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
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final fields =
          tester.widgetList<TextField>(find.byType(TextField)).toList();
      for (final f in fields) {
        expect(f.controller!.text.contains('---'), isFalse);
      }

      final ruleFinder =
          find.byKey(const ValueKey<String>('desktop-live-rule-1'));
      expect(ruleFinder, findsOneWidget);

      await tester.tap(ruleFinder);
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('删除分割线'));
      await tester.pumpAndSettle();

      expect(controller.text, '上文\n下文');
    });

    testWidgets('围栏代码块渲染为代码卡片（语言标签 + 复制 + 删除），代码体编辑无损同步宿主控制器', (tester) async {
      const initial = '前文\n```dart\nfinal x = 1;\n```\n后文';
      final controller = LiveMarkdownEditingController(text: initial);
      final scrollController = ScrollController();
      addTearDown(controller.dispose);
      addTearDown(scrollController.dispose);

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
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('dart'), findsOneWidget);
      expect(find.byTooltip('复制代码'), findsOneWidget);
      expect(find.byTooltip('删除代码块'), findsOneWidget);

      final codeField =
          find.byKey(const ValueKey<String>('desktop-live-code-field-0'));
      expect(codeField, findsOneWidget);
      expect(
        tester.widget<TextField>(codeField).controller!.text,
        'final x = 1;',
      );

      await tester.enterText(codeField, 'final x = 42;');
      await tester.pumpAndSettle();
      expect(controller.text, '前文\n```dart\nfinal x = 42;\n```\n后文');
    });

    testWidgets('悬浮工具栏在空行插入 H1/H2/引用/列表/待办/代码块/分割线/下划线/链接', (tester) async {
      final note = _makeNote('n-empty', '');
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
              body: SizedBox(
                width: 960,
                height: 640,
                child: DesktopEditorPane(
                  note: note,
                  onCreated: (_) {},
                  onDeleted: (_) {},
                  onCancelDraft: () {},
                  onTagTap: (_) {},
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final paneState = tester.state<DesktopEditorPaneState>(
        find.byType(DesktopEditorPane),
      );
      // H1 空行插入
      await tester.tap(find.text('H1'));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<TextField>(find.byKey(const Key('desktop-editor-field')))
            .controller!
            .text,
        '# ',
      );

      // 切回纯源码方便逐个断言精确原文。
      await tester.tap(find.byKey(const Key('desktop-editor-field')));
      await tester.pump();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.slash);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();

      TextField rawField() => tester
          .widget<TextField>(find.byKey(const Key('desktop-editor-field')));

      // 清空并测 H2
      await tester.enterText(find.byKey(const Key('desktop-editor-field')), '');
      await tester.tap(find.text('H2'));
      await tester.pump();
      expect(rawField().controller!.text, '## ');

      // 下划线
      await tester.enterText(find.byKey(const Key('desktop-editor-field')), '');
      await tester.tap(find.text('U'));
      await tester.pump();
      expect(rawField().controller!.text, '<u>下划线文字</u>');

      // 链接
      await tester.enterText(find.byKey(const Key('desktop-editor-field')), '');
      await tester.tap(find.byTooltip('插入链接 (Ctrl+K)'));
      await tester.pump();
      expect(rawField().controller!.text, '[链接文字](https://)');

      // 更多 -> 引用 / 列表 / 待办 / 代码块（光标位于中间空行）/ 分割线
      Future<void> triggerMore(String label) async {
        await tester.tap(find.byTooltip('更多格式'));
        await tester.pumpAndSettle();
        await tester.tap(find.text(label));
        await tester.pumpAndSettle();
      }

      await tester.enterText(find.byKey(const Key('desktop-editor-field')), '');
      await triggerMore('引用');
      expect(rawField().controller!.text, '> ');

      await tester.enterText(find.byKey(const Key('desktop-editor-field')), '');
      await triggerMore('无序列表');
      expect(rawField().controller!.text, '- ');

      await tester.enterText(find.byKey(const Key('desktop-editor-field')), '');
      await triggerMore('待办');
      expect(rawField().controller!.text, '- [ ] ');

      await tester.enterText(find.byKey(const Key('desktop-editor-field')), '');
      await triggerMore('代码块');
      expect(rawField().controller!.text, '```\n\n```');
      expect(rawField().controller!.selection.baseOffset, 4);

      await tester.enterText(find.byKey(const Key('desktop-editor-field')), '');
      await triggerMore('分割线');
      expect(rawField().controller!.text, '---');
      expect(paneState, isNotNull);
    });

    testWidgets('切换笔记后 Ctrl+Z 不会回退到上一篇笔记的内容', (tester) async {
      final noteA = _makeNote('note-a', 'LEGACY_FILE_URI_TEST');
      final noteB = _makeNote('note-b', '当前笔记正文');
      final provider = _FakeProvider(<Note>[noteA, noteB]);
      addTearDown(provider.dispose);

      Widget buildEditor(Note note) {
        return ChangeNotifierProvider<AppProvider>.value(
          value: provider,
          child: MaterialApp(
            theme: ThemeData(
              colorScheme:
                  ColorScheme.fromSeed(seedColor: const Color(0xFF2C9678)),
            ),
            home: Scaffold(
              body: SizedBox(
                width: 900,
                height: 600,
                child: DesktopEditorPane(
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
      }

      await tester.pumpWidget(buildEditor(noteA));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<TextField>(find.byKey(const Key('desktop-editor-field')))
            .controller!
            .text,
        'LEGACY_FILE_URI_TEST',
      );

      // 切换到笔记 B。
      await tester.pumpWidget(buildEditor(noteB));
      await tester.pumpAndSettle();

      final fieldFinder = find.byKey(const Key('desktop-editor-field'));
      expect(
        tester.widget<TextField>(fieldFinder).controller!.text,
        '当前笔记正文',
      );

      // 聚焦编辑器并按下 Ctrl+Z，不应回退到笔记 A 的内容。
      await tester.tap(fieldFinder);
      await tester.pump();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();

      expect(
        tester.widget<TextField>(fieldFinder).controller!.text,
        '当前笔记正文',
      );
    });

    testWidgets('顶栏右侧操作区贴齐右边缘，且切换不同字数/时间戳的笔记时水平位置不变', (tester) async {
      const width = 900.0;
      final noteShort = Note(
        id: 'short',
        content: '短',
        tags: const <String>[],
        createdAt: DateTime(2026, 12, 26, 9, 5),
        updatedAt: DateTime(2026, 12, 26, 9, 5),
      );
      final noteLong = Note(
        id: 'long',
        content: List<String>.filled(80, '长文本测试内容').join(' '),
        tags: const <String>[],
        createdAt: DateTime(2024, 1, 12, 23, 59),
        updatedAt: DateTime(2026, 12, 26, 18, 30),
      );
      final provider = _FakeProvider(<Note>[noteShort, noteLong]);
      addTearDown(provider.dispose);

      Widget buildEditor(Note note) {
        return ChangeNotifierProvider<AppProvider>.value(
          value: provider,
          child: MaterialApp(
            theme: ThemeData(
              colorScheme:
                  ColorScheme.fromSeed(seedColor: const Color(0xFF2C9678)),
            ),
            home: Scaffold(
              body: SizedBox(
                width: width,
                height: 600,
                child: DesktopEditorPane(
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
      }

      await tester.pumpWidget(buildEditor(noteShort));
      await tester.pumpAndSettle();
      final paneWidth = tester.getSize(find.byType(DesktopEditorPane)).width;
      final moreShortRect = tester.getRect(find.byTooltip('更多操作'));
      expect(moreShortRect.right, greaterThanOrEqualTo(paneWidth - 16));

      await tester.pumpWidget(buildEditor(noteLong));
      await tester.pumpAndSettle();
      final moreLongRect = tester.getRect(find.byTooltip('更多操作'));
      expect(moreLongRect.right, greaterThanOrEqualTo(paneWidth - 16));
      expect(moreLongRect.left, moreShortRect.left);
    });

    testWidgets('DesktopLiveEditor 将 noteFontFamily 应用到正文 TextField',
        (tester) async {
      final controller = LiveMarkdownEditingController(text: '正文字体测试');
      final scrollController = ScrollController();
      addTearDown(controller.dispose);
      addTearDown(scrollController.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: DesktopLiveEditor(
              controller: controller,
              scrollController: scrollController,
              fieldKey: const Key('desktop-editor-field'),
              noteFontFamily: 'LXGW WenKai',
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final field = tester
          .widget<TextField>(find.byKey(const Key('desktop-editor-field')));
      expect(field.style?.fontFamily, 'LXGW WenKai');
    });

    testWidgets('DesktopLiveEditor 输入 "- [ ] " 后即时升级为交互式待办复选框', (tester) async {
      final controller = LiveMarkdownEditingController();
      final scrollController = ScrollController();
      addTearDown(controller.dispose);
      addTearDown(scrollController.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: DesktopLiveEditor(
              controller: controller,
              scrollController: scrollController,
              fieldKey: const Key('desktop-editor-field'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // 未输入尾随空格前不提前转块，避免打断输入。
      await tester.enterText(
        find.byKey(const Key('desktop-editor-field')),
        '- [ ]',
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey<String>('desktop-live-todo-0')),
        findsNothing,
      );

      // 输入尾随空格后立即升级为可勾选待办块并保留焦点。
      await tester.enterText(
        find.byKey(const Key('desktop-editor-field')),
        '- [ ] ',
      );
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey<String>('desktop-live-todo-0')),
        findsOneWidget,
      );
      expect(controller.text, '- [ ] ');
    });
  });
}
