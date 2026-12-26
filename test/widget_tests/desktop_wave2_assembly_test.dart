// Wave 2 整波装配级集成测试：标题栏交互、列表筛选与批量操作条显隐、
// 编辑区 `#` 触发补全，以及窄栏 240px 下筛选条 / 批量条无溢出。

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/models/note_model.dart';
import 'package:inkpaper/models/sort_order.dart';
import 'package:inkpaper/models/webdav_config.dart';
import 'package:inkpaper/models/webdav_transfer_result.dart';
import 'package:inkpaper/providers/app_provider.dart';
import 'package:inkpaper/screens/desktop/desktop_note_list.dart';
import 'package:inkpaper/screens/desktop/desktop_shell.dart';
import 'package:inkpaper/screens/desktop/editor/editor_autocomplete_overlay.dart';
import 'package:inkpaper/screens/desktop/list/desktop_batch_action_bar.dart';
import 'package:inkpaper/screens/desktop/list/desktop_filter_bar.dart';
import 'package:inkpaper/screens/desktop/shell/desktop_command_palette.dart';
import 'package:inkpaper/screens/desktop/shell/desktop_title_bar.dart';
import 'package:inkpaper/services/note_search_pager.dart';
import 'package:provider/provider.dart';

Note _note(String id, String content, {bool pinned = false}) {
  final date = DateTime(2026, 12, 20, 10);
  return Note(
    id: id,
    content: content,
    tags: Note.extractTagsFromContent(content),
    createdAt: date,
    updatedAt: date,
    isPinned: pinned,
  );
}

class _AssemblyProvider extends AppProvider {
  _AssemblyProvider(List<Note> notes) : _items = [...notes];

  final List<Note> _items;
  SortOrder _sortOrder = SortOrder.newest;

  @override
  bool get isInitialized => true;

  @override
  bool get isLoading => false;

  @override
  bool get hasMoreData => false;

  @override
  int get totalNotesCount => _items.length;

  @override
  List<Note> get notes => List<Note>.unmodifiable(_items);

  @override
  SortOrder get sortOrder => _sortOrder;

  @override
  Set<String> get pendingDeletedNoteIds => const <String>{};

  @override
  WebDavConfig get webDavConfig => const WebDavConfig();

  @override
  WebDavTransferResult? get lastWebDavResult => null;

  @override
  Future<void> initializeApp() async {}

  @override
  Future<int> countRecentlyDeletedNotes() async => 0;

  @override
  Future<List<Note>> loadRecentlyDeletedNotes() async => const <Note>[];

  @override
  Future<List<Map<String, dynamic>>> readDesktopSyncConflictLog() async =>
      const <Map<String, dynamic>>[];

  @override
  Future<void> loadNotesFromLocal({bool reset = false}) async {}

  @override
  Future<void> loadMoreNotes() async {}

  @override
  Future<void> setSortOrder(SortOrder sortOrder) async {
    _sortOrder = sortOrder;
    notifyListeners();
  }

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
  Future<List<Note>> getAllVisibleNotes() async => List<Note>.of(_items);

  @override
  Future<Note> createNote(
    String content, {
    DateTime? createdAt,
    DateTime? updatedAt,
  }) async {
    final now = DateTime.now();
    final normalized = content.trimRight();
    final note = Note(
      id: 'created-${_items.length + 1}',
      content: normalized,
      tags: Note.extractTagsFromContent(normalized),
      createdAt: createdAt ?? now,
      updatedAt: updatedAt ?? now,
    );
    _items.insert(0, note);
    notifyListeners();
    return note;
  }

  @override
  Future<bool> updateNote(Note note, String newContent) async {
    final normalized = newContent.trimRight();
    final index = _items.indexWhere((n) => n.id == note.id);
    if (index < 0) {
      return false;
    }
    final current = _items[index];
    _items[index] = Note(
      id: current.id,
      content: normalized,
      tags: Note.extractTagsFromContent(normalized),
      createdAt: current.createdAt,
      updatedAt: DateTime.now(),
      isPinned: current.isPinned,
    );
    notifyListeners();
    return true;
  }

  @override
  Future<bool> togglePinStatus(Note note) async {
    final index = _items.indexWhere((n) => n.id == note.id);
    if (index < 0) {
      return false;
    }
    final current = _items[index];
    _items[index] = Note(
      id: current.id,
      content: current.content,
      tags: current.tags,
      createdAt: current.createdAt,
      updatedAt: current.updatedAt,
      isPinned: !current.isPinned,
    );
    notifyListeners();
    return true;
  }

  @override
  Future<bool> deleteNote(String id, {bool showSnackBar = false}) async {
    _items.removeWhere((n) => n.id == id);
    notifyListeners();
    return true;
  }

  @override
  Future<NoteSearchPage> searchNotesPage(
    String query, {
    String? afterCreatedAt,
    String? afterId,
    int limit = AppProvider.searchPageSize,
  }) async {
    final q = query.toLowerCase();
    final hits = _items
        .where((n) => n.content.toLowerCase().contains(q))
        .toList(growable: false);
    return NoteSearchPage(notes: hits, hasMore: false);
  }
}

Future<void> _pumpShell(
  WidgetTester tester,
  _AssemblyProvider provider, {
  double width = 1280,
  double height = 720,
}) async {
  tester.view.physicalSize = Size(width, height);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    ChangeNotifierProvider<AppProvider>.value(
      value: provider,
      child: MaterialApp(
        theme: ThemeData(
          colorSchemeSeed: const Color(0xFF2C9678),
        ),
        home: const DesktopShell(),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

const _editorFieldKey = Key('desktop-editor-field');

void main() {
  testWidgets('W2-INT-01 标题栏：折叠侧边栏联动、命令框打开命令面板', (tester) async {
    final provider = _AssemblyProvider([_note('note-1', '第一篇笔记')]);
    addTearDown(provider.dispose);
    await _pumpShell(tester, provider);

    expect(find.byType(DesktopTitleBar), findsOneWidget);
    expect(find.byTooltip('折叠侧边栏'), findsOneWidget);
    expect(find.byTooltip('最大化'), findsOneWidget);
    expect(tester.takeException(), isNull);

    // 点击折叠按钮：标题栏提示切换为「展开侧边栏」。
    await tester.tap(find.byTooltip('折叠侧边栏'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('展开侧边栏'), findsOneWidget);
    expect(tester.takeException(), isNull);

    // 点击命令框：打开命令面板（等价 Ctrl+K）。
    await tester.tap(find.text('搜索或输入命令…'));
    await tester.pumpAndSettle();
    expect(find.byType(DesktopCommandPalette), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('W2-INT-02 列表：筛选条过滤 + Ctrl+Click 多选唤出批量操作条与删除确认', (tester) async {
    final provider = _AssemblyProvider([
      _note('note-1', '置顶笔记\n- [ ] 跟进', pinned: true),
      _note('note-2', '普通笔记二'),
      _note('note-3', '普通笔记三'),
    ]);
    addTearDown(provider.dispose);
    await _pumpShell(tester, provider);

    expect(find.byType(DesktopBatchActionBar), findsNothing);

    // 展开筛选条后筛选「已置顶」：只保留置顶笔记。
    await tester.tap(find.byTooltip('搜索与筛选'));
    await tester.pumpAndSettle();
    expect(find.byType(DesktopFilterBar), findsOneWidget);
    await tester.tap(find.text('已置顶'));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('desktop-note-tile-note-1')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('desktop-note-tile-note-2')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('desktop-note-tile-note-3')),
      findsNothing,
    );

    // 再点一次取消筛选：三篇恢复。
    await tester.tap(find.text('已置顶'));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('desktop-note-tile-note-2')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('desktop-note-tile-note-3')),
      findsOneWidget,
    );

    // Ctrl+Click 选中两篇：批量操作条出现。
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.tap(find.byKey(const ValueKey('desktop-note-tile-note-1')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('desktop-note-tile-note-2')));
    await tester.pump();
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(find.byType(DesktopBatchActionBar), findsOneWidget);
    expect(find.text('已选 2 条'), findsOneWidget);

    // 批量删除先弹二次确认，取消后不删除。
    await tester.ensureVisible(find.text('删除'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除'));
    await tester.pumpAndSettle();
    expect(find.text('删除选中的 2 篇笔记？'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(provider.notes, hasLength(3));
    expect(find.byType(DesktopBatchActionBar), findsOneWidget);

    // 取消选择：批量条隐藏。
    await tester.ensureVisible(find.byTooltip('取消选择 (Esc)'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('取消选择 (Esc)'));
    await tester.pumpAndSettle();
    expect(find.byType(DesktopBatchActionBar), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('W2-INT-03 编辑区：输入 `#` 触发标签补全浮层，Enter 提交且不抢正文焦点', (tester) async {
    final provider = _AssemblyProvider([
      _note('note-1', '已有笔记 #工作/项目'),
      _note('note-2', '另一篇 #生活'),
    ]);
    addTearDown(provider.dispose);
    await _pumpShell(tester, provider);

    await tester.tap(find.byKey(const ValueKey('desktop-note-tile-note-1')));
    await tester.pumpAndSettle();
    expect(find.byKey(_editorFieldKey), findsOneWidget);

    await tester.enterText(find.byKey(_editorFieldKey), '记录 #工');
    await tester.pump();
    expect(find.byType(EditorAutocompleteOverlay), findsOneWidget);
    expect(find.textContaining('工作/项目'), findsWidgets);
    // 浮层弹出期间焦点仍在正文输入框。
    final editable = tester.widget<EditableText>(
      find.descendant(
        of: find.byKey(_editorFieldKey),
        matching: find.byType(EditableText),
      ),
    );
    expect(editable.focusNode.hasFocus, isTrue);
    expect(FocusManager.instance.primaryFocus, same(editable.focusNode));

    // Enter 由编辑区 onKeyEvent 截获，替换为完整标签并保持可继续输入。
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(
      tester.widget<TextField>(find.byKey(_editorFieldKey)).controller?.text,
      '记录 #工作/项目 ',
    );
    expect(find.byType(EditorAutocompleteOverlay), findsNothing);
    await tester.pump(const Duration(milliseconds: 1200));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('W2-INT-04 窄栏 240px：筛选条与批量操作条同时展示无溢出', (tester) async {
    final controller = TextEditingController();
    final focusNode = FocusNode();
    addTearDown(controller.dispose);
    addTearDown(focusNode.dispose);
    final notes = [
      _note('note-1', '置顶笔记\n- [ ] 跟进', pinned: true),
      _note('note-2', '普通笔记二'),
    ];
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(
          colorSchemeSeed: const Color(0xFF2C9678),
        ),
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 240,
              height: 600,
              child: DesktopNoteList(
                title: '全部笔记',
                notes: notes,
                selectedNoteId: 'note-1',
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
                multiSelectIds: const <String>{'note-1', 'note-2'},
                filter: const DesktopNoteFilter(hasTodo: true, hasImage: true),
                onFilterChanged: (_) {},
                onCtrlSelect: (_) {},
                onShiftSelect: (_) {},
                onBatchAddTags: (_) {},
                onBatchPin: (_) {},
                onBatchExportMarkdown: (_) {},
                onBatchDelete: (_) {},
                onClearMultiSelect: () {},
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(DesktopFilterBar), findsOneWidget);
    expect(find.byType(DesktopBatchActionBar), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
