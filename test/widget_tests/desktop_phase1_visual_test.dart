// ============================================================================
// Windows Desktop Phase 1 Visual Refresh (v2.0 素白工作台) 针对性 Widget 测试
// 覆盖：
//   - DesktopTokens 浅/深色值与 DesktopWarmPaperTokens 常量
//   - EditorFloatingToolbar 渲染、回调、Tooltip、点击光标与窄宽（360px）无溢出
//   - DesktopNoteList 圆角卡片装饰、选中描边、标签胶囊与 260px 窄栏无溢出
//   - DesktopEditorPane 极简顶栏 + 更多菜单视图切换 + Ctrl+/ 快捷键循环
// ============================================================================

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/models/note_model.dart';
import 'package:inkpaper/models/sort_order.dart';
import 'package:inkpaper/providers/app_provider.dart';
import 'package:inkpaper/screens/desktop/desktop_editor_pane.dart';
import 'package:inkpaper/screens/desktop/desktop_note_list.dart';
import 'package:inkpaper/screens/desktop/desktop_style.dart';
import 'package:inkpaper/screens/desktop/desktop_typography.dart';
import 'package:inkpaper/screens/desktop/editor/desktop_editor_tabs.dart';
import 'package:inkpaper/screens/desktop/editor/editor_floating_toolbar.dart';
import 'package:inkpaper/screens/desktop/editor/editor_split_view.dart';
import 'package:inkpaper/screens/desktop/editor/editor_status_bar.dart';
import 'package:provider/provider.dart';

Note _note(String id, String content, {bool pinned = false}) {
  final date = DateTime(2026, 12, 20, 10, 30);
  return Note(
    id: id,
    content: content,
    tags: Note.extractTagsFromContent(content),
    createdAt: date,
    updatedAt: date,
    isPinned: pinned,
  );
}

class _StubProvider extends AppProvider {
  _StubProvider(this._items);

  final List<Note> _items;

  @override
  List<Note> get notes => List<Note>.unmodifiable(_items);

  @override
  Note? getNoteById(String noteId) {
    for (final note in _items) {
      if (note.id == noteId) {
        return note;
      }
    }
    return null;
  }

  @override
  Future<bool> updateNote(Note note, String newContent) async => true;

  @override
  Future<bool> togglePinStatus(Note note) async => true;
}

void main() {
  group('DesktopTokens v2.0 素白与深色口径', () {
    testWidgets('浅色与深色表面 token 与规范一致', (tester) async {
      late Color lightNav;
      late Color lightList;
      late Color lightCard;
      late Color lightBorder;
      late Color lightPaper;
      late Color lightElevated;

      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(
            brightness: Brightness.light,
            colorScheme:
                ColorScheme.fromSeed(seedColor: const Color(0xFF2C9678)),
          ),
          home: Builder(
            builder: (context) {
              lightNav = DesktopTokens.navSurface(context);
              lightList = DesktopTokens.listSurface(context);
              lightCard = DesktopTokens.noteCardSurface(context);
              lightBorder = DesktopTokens.noteCardBorder(context);
              lightPaper = DesktopTokens.paperSurface(context);
              lightElevated = DesktopTokens.elevatedSurface(context);
              return const SizedBox.shrink();
            },
          ),
        ),
      );

      expect(lightNav, const Color(0xFFF6F7F8));
      expect(lightList, const Color(0xFFFAFAFA));
      expect(lightCard, const Color(0xFFFFFFFF));
      expect(lightBorder, const Color(0xFFE5E7EB));
      expect(lightPaper, const Color(0xFFFFFFFF));
      expect(lightElevated, const Color(0xFFFFFFFF));

      late Color darkNav;
      late Color darkList;
      late Color darkCard;
      late Color darkPaper;
      late Color darkElevated;

      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(
            brightness: Brightness.dark,
            colorScheme: ColorScheme.fromSeed(
              brightness: Brightness.dark,
              seedColor: const Color(0xFF47B995),
            ),
          ),
          home: Builder(
            key: const ValueKey('dark-token-probe'),
            builder: (context) {
              darkNav = DesktopTokens.navSurface(context);
              darkList = DesktopTokens.listSurface(context);
              darkCard = DesktopTokens.noteCardSurface(context);
              darkPaper = DesktopTokens.paperSurface(context);
              darkElevated = DesktopTokens.elevatedSurface(context);
              return const SizedBox.shrink();
            },
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(darkNav, const Color(0xFF18181A));
      expect(darkList, const Color(0xFF1C1C1F));
      expect(darkCard, const Color(0xFF232326));
      expect(darkPaper, const Color(0xFF1E1E21));
      expect(darkElevated, const Color(0xFF252528));
    });

    test('DesktopWarmPaperTokens 预留暖纸色板常量', () {
      expect(DesktopWarmPaperTokens.navSurface, const Color(0xFFF7F6F3));
      expect(DesktopWarmPaperTokens.listSurface, const Color(0xFFFBFBF9));
      expect(DesktopWarmPaperTokens.noteCardSurface, const Color(0xFFFFFFFF));
      expect(DesktopWarmPaperTokens.noteCardBorder, const Color(0xFFE8E6DF));
      expect(DesktopWarmPaperTokens.paperSurface, const Color(0xFFFFFFFF));
      expect(DesktopWarmPaperTokens.hairline, const Color(0xFFE8E6DF));
      expect(DesktopWarmPaperTokens.inkPrimary, const Color(0xFF24221F));
      expect(DesktopWarmPaperTokens.inkSecondary, const Color(0xFF63605A));
      expect(DesktopWarmPaperTokens.inkTertiary, const Color(0xFF8F8B82));
    });

    testWidgets('DesktopPaperSkinScope 仅影响浅色模式，深色模式保持不变', (tester) async {
      late Color warmNav;
      late Color warmHairline;
      late Color darkWarmNav;

      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(
            brightness: Brightness.light,
            colorScheme:
                ColorScheme.fromSeed(seedColor: const Color(0xFF2C9678)),
          ),
          home: DesktopPaperSkinScope(
            skin: DesktopPaperSkin.warmPaper,
            child: Builder(
              builder: (context) {
                warmNav = DesktopTokens.navSurface(context);
                warmHairline = DesktopTokens.hairline(context);
                return const SizedBox.shrink();
              },
            ),
          ),
        ),
      );
      expect(warmNav, const Color(0xFFF7F6F3));
      expect(warmHairline, const Color(0xFFE8E6DF));

      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(
            brightness: Brightness.dark,
            colorScheme: ColorScheme.fromSeed(
              brightness: Brightness.dark,
              seedColor: const Color(0xFF47B995),
            ),
          ),
          home: DesktopPaperSkinScope(
            skin: DesktopPaperSkin.warmPaper,
            child: Builder(
              key: const ValueKey('dark-warm-probe'),
              builder: (context) {
                darkWarmNav = DesktopTokens.navSurface(context);
                return const SizedBox.shrink();
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(darkWarmNav, const Color(0xFF18181A));
    });
  });

  group('EditorFloatingToolbar 悬浮格式条', () {
    testWidgets('渲染全部控件、触发回调、无 Icons.* 且在 360px 窄宽下无溢出', (tester) async {
      final calls = <String>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 360,
                child: EditorFloatingToolbar(
                  onH1: () => calls.add('h1'),
                  onH2: () => calls.add('h2'),
                  onBold: () => calls.add('bold'),
                  onItalic: () => calls.add('italic'),
                  onUnderline: () => calls.add('underline'),
                  onStrikethrough: () => calls.add('strike'),
                  onInlineCode: () => calls.add('code'),
                  onLink: () => calls.add('link'),
                  onImage: () => calls.add('image'),
                  onVoice: () => calls.add('voice'),
                  onAi: () => calls.add('ai'),
                  onMoreAction: (action) => calls.add('more:${action.name}'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.byType(Icon), findsNothing);
      expect(find.byTooltip('一级标题'), findsOneWidget);
      expect(find.byTooltip('加粗 (Ctrl+B)'), findsOneWidget);
      expect(find.byTooltip('下划线'), findsOneWidget);
      expect(find.byTooltip('删除线 (Ctrl+Shift+X)'), findsOneWidget);
      expect(find.byTooltip('更多格式'), findsOneWidget);

      await tester.tap(find.byTooltip('加粗 (Ctrl+B)'));
      await tester.tap(find.byTooltip('下划线'));
      await tester.tap(find.byTooltip('删除线 (Ctrl+Shift+X)'));
      await tester.pump();
      expect(calls, <String>['bold', 'underline', 'strike']);

      final mouseRegions = tester.widgetList<MouseRegion>(
        find.descendant(
          of: find.byType(EditorFloatingToolbar),
          matching: find.byType(MouseRegion),
        ),
      );
      expect(
        mouseRegions.any((r) => r.cursor == SystemMouseCursors.click),
        isTrue,
      );
    });
  });

  group('DesktopNoteList 轻圆角卡片', () {
    testWidgets('渲染圆角卡片、选中描边、标签胶囊且 260px 窄栏无溢出', (tester) async {
      final controller = TextEditingController();
      final focusNode = FocusNode();
      addTearDown(controller.dispose);
      addTearDown(focusNode.dispose);
      final notes = <Note>[
        _note(
          'n1',
          '第一篇超长标题笔记用来验证窄栏裁切表现\n摘要内容第一行\n摘要第二行 #设计 #开发',
          pinned: true,
        ),
        _note('n2', '第二篇普通笔记\n普通摘要 #记录'),
      ];

      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(
            colorScheme:
                ColorScheme.fromSeed(seedColor: const Color(0xFF2C9678)),
          ),
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: 260,
                height: 640,
                child: DesktopNoteList(
                  title: '全部笔记',
                  totalCount: notes.length,
                  notes: notes,
                  selectedNoteId: 'n1',
                  searchController: controller,
                  searchFocusNode: focusNode,
                  onSearchChanged: (_) {},
                  onClearSearch: () {},
                  onSelect: (_) {},
                  onContextMenu: (_, __) {},
                  onNewNote: () {},
                  onLoadMore: () {},
                  onRefresh: () {},
                  sortOrder: SortOrder.newest,
                  onSortChanged: (_) {},
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.byType(Icon), findsNothing);
      expect(find.text('新建笔记'), findsOneWidget);
      expect(find.text('#设计'), findsOneWidget);
      expect(find.text('#记录'), findsOneWidget);

      final selectedTile = find.byKey(const ValueKey('desktop-note-tile-n1'));
      final animated = tester.widget<AnimatedContainer>(
        find.descendant(
          of: selectedTile,
          matching: find.byType(AnimatedContainer),
        ),
      );
      final decoration = animated.decoration! as BoxDecoration;
      expect(decoration.borderRadius, BorderRadius.circular(10));
      final context = tester.element(selectedTile);
      expect(decoration.color, DesktopTokens.selectedWash(context));
      expect(
        (decoration.border! as Border).top.color,
        DesktopTokens.selectedBorder(context),
      );
    });
  });

  group('DesktopEditorPane v2.0 极简顶栏与快捷键', () {
    testWidgets('更多菜单可切换视图模式，Ctrl+E 循环视图模式，Ctrl+/ 切换实时渲染与纯源码', (tester) async {
      final note = _note('n1', '# 测试标题\n\n正文内容');
      final provider = _StubProvider(<Note>[note]);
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

      EditorSplitView currentSplitView() =>
          tester.widget<EditorSplitView>(find.byType(EditorSplitView));
      EditorViewMode currentMode() => currentSplitView().mode;

      expect(currentMode(), EditorViewMode.edit);
      expect(currentSplitView().livePreviewEnabled, isTrue);
      expect(find.byType(EditorFloatingToolbar), findsOneWidget);
      expect(find.text('全部笔记'), findsOneWidget);
      expect(find.text('全部笔记 / '), findsNothing);

      // Ctrl+/ 在实时渲染与纯源码模式之间切换
      await tester.tap(find.byKey(const Key('desktop-editor-field')));
      await tester.pump();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.slash);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      expect(currentMode(), EditorViewMode.edit);
      expect(currentSplitView().livePreviewEnabled, isFalse);

      // 再按 Ctrl+/ 切回实时渲染
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.slash);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      expect(currentMode(), EditorViewMode.edit);
      expect(currentSplitView().livePreviewEnabled, isTrue);

      // 更多菜单切换分栏预览
      await tester.tap(find.byTooltip('更多操作'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('分栏预览'));
      await tester.pumpAndSettle();
      expect(currentMode(), EditorViewMode.split);

      // Ctrl+E 循环到纯阅读模式，悬浮格式条自动隐藏
      await tester.tap(find.byKey(const Key('desktop-editor-field')));
      await tester.pump();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyE);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();

      expect(currentMode(), EditorViewMode.preview);
      expect(find.byType(EditorFloatingToolbar), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });

  group('Phase 1.5 视觉减噪与层级优化', () {
    test('kDesktopFontFallback 无衬线优先', () {
      expect(
        kDesktopFontFallback.take(3).toList(),
        <String>['Source Han Sans SC', 'Segoe UI', 'Microsoft YaHei UI'],
      );
    });

    testWidgets('单标签时 DesktopEditorTabs 隐藏不占位', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: DesktopEditorTabs(
              tabs: const <DesktopEditorTab>[
                DesktopEditorTab(id: 'only', title: '唯一标签'),
              ],
              activeId: 'only',
              onSelect: (_) {},
              onClose: (_) {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('唯一标签'), findsNothing);
      expect(tester.getSize(find.byType(DesktopEditorTabs)).height, 0);
    });

    testWidgets('选中笔记卡片标题保持深炭墨色 inkPrimary，不染绿', (tester) async {
      final controller = TextEditingController();
      final focusNode = FocusNode();
      addTearDown(controller.dispose);
      addTearDown(focusNode.dispose);
      final notes = <Note>[
        _note('n1', '选中卡片标题\n摘要正文 #设计'),
      ];

      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(
            brightness: Brightness.light,
            colorScheme:
                ColorScheme.fromSeed(seedColor: const Color(0xFF2C9678)),
          ),
          home: Scaffold(
            body: SizedBox(
              width: 248,
              height: 480,
              child: DesktopNoteList(
                title: '全部笔记',
                totalCount: 1,
                notes: notes,
                selectedNoteId: 'n1',
                searchController: controller,
                searchFocusNode: focusNode,
                onSearchChanged: (_) {},
                onClearSearch: () {},
                onSelect: (_) {},
                onContextMenu: (_, __) {},
                onNewNote: () {},
                onLoadMore: () {},
                onRefresh: () {},
                sortOrder: SortOrder.newest,
                onSortChanged: (_) {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      final titleWidget = tester.widget<Text>(
        find.descendant(
          of: find.byKey(const ValueKey('desktop-note-tile-n1')),
          matching: find.byWidgetPredicate(
            (w) =>
                w is Text &&
                w.textSpan != null &&
                w.textSpan!.toPlainText() == '选中卡片标题',
          ),
        ),
      );
      final span = titleWidget.textSpan! as TextSpan;
      final firstChild = span.children!.first as TextSpan;
      expect(firstChild.style?.color, const Color(0xFF1F2328));
    });

    testWidgets('DesktopNoteList 搜索筛选区默认折叠，点击筛选按钮或聚焦搜索框展开', (tester) async {
      final controller = TextEditingController();
      final focusNode = FocusNode();
      addTearDown(controller.dispose);
      addTearDown(focusNode.dispose);

      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(
            colorScheme:
                ColorScheme.fromSeed(seedColor: const Color(0xFF2C9678)),
          ),
          home: Scaffold(
            body: SizedBox(
              width: 260,
              height: 480,
              child: DesktopNoteList(
                title: '全部笔记',
                totalCount: 0,
                notes: const <Note>[],
                selectedNoteId: null,
                searchController: controller,
                searchFocusNode: focusNode,
                onSearchChanged: (_) {},
                onClearSearch: () {},
                onSelect: (_) {},
                onContextMenu: (_, __) {},
                onNewNote: () {},
                onLoadMore: () {},
                onRefresh: () {},
                sortOrder: SortOrder.newest,
                onSortChanged: (_) {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final alignFinder = find.descendant(
        of: find.byType(DesktopNoteList),
        matching: find.byType(AnimatedAlign),
      );
      expect(tester.widget<AnimatedAlign>(alignFinder).heightFactor, 0.0);

      // 点击筛选按钮展开
      await tester.tap(find.byTooltip('搜索与筛选'));
      await tester.pumpAndSettle();
      expect(tester.widget<AnimatedAlign>(alignFinder).heightFactor, 1.0);

      // 再次点击收起
      await tester.tap(find.byTooltip('搜索与筛选'));
      await tester.pumpAndSettle();
      expect(tester.widget<AnimatedAlign>(alignFinder).heightFactor, 0.0);

      // 程序化聚焦搜索框（模拟 Ctrl+F）自动展开
      focusNode.requestFocus();
      await tester.pumpAndSettle();
      expect(tester.widget<AnimatedAlign>(alignFinder).heightFactor, 1.0);
    });

    testWidgets('DesktopEditorPane 移除底部状态栏，更多菜单和 Ctrl+=/- /0 控制缩放',
        (tester) async {
      final note = _note('n1', '正文缩放测试 #标签');
      final provider = _StubProvider(<Note>[note]);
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

      expect(find.byType(EditorStatusBar), findsNothing);
      double currentZoom() =>
          tester.widget<EditorSplitView>(find.byType(EditorSplitView)).zoom;

      expect(currentZoom(), 1.0);

      // 更多菜单包含缩放项
      await tester.tap(find.byTooltip('更多操作'));
      await tester.pumpAndSettle();
      expect(find.text('放大字号'), findsOneWidget);
      expect(find.text('缩小字号'), findsOneWidget);
      expect(find.text('重置字号 (100%)'), findsOneWidget);
      await tester.tap(find.text('放大字号'));
      await tester.pumpAndSettle();
      expect(currentZoom(), closeTo(1.1, 0.001));

      // Ctrl+= 放大、Ctrl+- 缩小、Ctrl+0 重置
      await tester.tap(find.byKey(const Key('desktop-editor-field')));
      await tester.pump();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.equal);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      expect(currentZoom(), closeTo(1.2, 0.001));

      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.minus);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      expect(currentZoom(), closeTo(1.1, 0.001));

      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.digit0);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      expect(currentZoom(), closeTo(1.0, 0.001));
    });
  });
}
