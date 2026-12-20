import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/models/note_model.dart';
import 'package:inkpaper/models/sort_order.dart';
import 'package:inkpaper/models/webdav_config.dart';
import 'package:inkpaper/models/webdav_transfer_result.dart';
import 'package:inkpaper/providers/app_provider.dart';
import 'package:inkpaper/screens/about_screen.dart';
import 'package:inkpaper/screens/desktop/desktop_nav_panel.dart';
import 'package:inkpaper/screens/desktop/desktop_note_list.dart';
import 'package:inkpaper/screens/desktop/desktop_shell.dart';
import 'package:inkpaper/screens/desktop/desktop_style.dart';
import 'package:inkpaper/screens/preferences_screen.dart';
import 'package:inkpaper/screens/sidebar_customization_screen.dart';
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

/// 只实现桌面壳真正用到的成员：数据在内存里，不回库，不碰平台通道。
class _DesktopProvider extends AppProvider {
  _DesktopProvider(List<Note> notes) : _items = [...notes];

  final List<Note> _items;
  SortOrder _sortOrder = SortOrder.newest;
  int _created = 0;
  final List<String> savedContents = <String>[];
  int deleteCalls = 0;

  /// 模拟真实 `AppProvider`：删除是「乐观更新」——先记进待删除集合并
  /// `notifyListeners`，过一会儿（等界面重建、编辑区卸载）才落库返回。
  final Set<String> _pendingDeleted = <String>{};

  @override
  bool get isInitialized => true;

  @override
  bool get isLoading => false;

  @override
  bool get hasMoreData => false;

  @override
  int get totalNotesCount => _items.length;

  @override
  List<Note> get notes => List<Note>.unmodifiable(
        _items.where((n) => !_pendingDeleted.contains(n.id)),
      );

  @override
  SortOrder get sortOrder => _sortOrder;

  @override
  Set<String> get pendingDeletedNoteIds =>
      Set<String>.unmodifiable(_pendingDeleted);

  @override
  WebDavConfig get webDavConfig => const WebDavConfig(
        serverUrl: '',
        username: '',
        password: '',
      );

  @override
  WebDavTransferResult? get lastWebDavResult => null;

  @override
  Future<void> initializeApp() async {}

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
  Future<List<Note>> getAllVisibleNotes() async => List<Note>.of(
        _items.where((n) => !_pendingDeleted.contains(n.id)),
      );

  @override
  Future<Note> createNote(
    String content, {
    DateTime? createdAt,
    DateTime? updatedAt,
  }) async {
    final now = DateTime.now();
    final normalized = content.trimRight();
    final note = Note(
      id: 'created-${++_created}',
      content: normalized,
      tags: Note.extractTagsFromContent(normalized),
      createdAt: createdAt ?? now,
      updatedAt: updatedAt ?? now,
    );
    _items.insert(0, note);
    savedContents.add(normalized);
    notifyListeners();
    return note;
  }

  @override
  Future<bool> updateNote(Note note, String newContent) async {
    final normalized = newContent.trimRight();
    final updated = Note(
      id: note.id,
      content: normalized,
      tags: Note.extractTagsFromContent(normalized),
      createdAt: note.createdAt,
      updatedAt: DateTime.now(),
      isPinned: note.isPinned,
    );
    final index = _items.indexWhere((n) => n.id == note.id);
    if (index >= 0) {
      _items[index] = updated;
    } else {
      _items.insert(0, updated);
    }
    savedContents.add(normalized);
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
    deleteCalls++;
    _pendingDeleted.add(id);
    _items.removeWhere((n) => n.id == id);
    notifyListeners();
    // 等一帧重建跑完（真实实现是在等一次 SQLite 写入）：期间编辑区会因
    // 选中态被清空而卸载，它 await 之后的 `onDeleted` 回调不会触发。
    await Future<void>.delayed(const Duration(milliseconds: 20));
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
        .where((n) => !_pendingDeleted.contains(n.id))
        .where((n) => n.content.toLowerCase().contains(q))
        .toList(growable: false);
    return NoteSearchPage(notes: hits, hasMore: false);
  }
}

/// 搜索可以被测试卡住：发「旧词」时返回一个未完成的 Future，模拟旧查询
/// 还在飞的时候用户已经改了关键词。
class _GatedSearchProvider extends _DesktopProvider {
  _GatedSearchProvider(super.notes);

  final Completer<NoteSearchPage> stalePage = Completer<NoteSearchPage>();
  String? gatedQuery;

  @override
  Future<NoteSearchPage> searchNotesPage(
    String query, {
    String? afterCreatedAt,
    String? afterId,
    int limit = AppProvider.searchPageSize,
  }) {
    if (query == '旧词') {
      gatedQuery = query;
      return stalePage.future;
    }
    return super.searchNotesPage(
      query,
      afterCreatedAt: afterCreatedAt,
      afterId: afterId,
      limit: limit,
    );
  }
}

Future<void> _pumpShell(
  WidgetTester tester,
  _DesktopProvider provider, {
  required double width,
  required double height,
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
          useMaterial3: true,
          colorSchemeSeed: const Color(0xFF2C9678),
        ),
        home: const DesktopShell(),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

final Finder _searchField = find.byWidgetPredicate(
  (widget) =>
      widget is TextField &&
      (widget.decoration?.hintText?.contains('搜索笔记') ?? false),
);

final Finder _editorField = find.byKey(const Key('desktop-editor-field'));

void main() {
  testWidgets('DESK-01 三栏布局：导航 + 列表 + 编辑区，选中笔记可编辑并自动保存', (tester) async {
    final provider = _DesktopProvider([
      _note('note-1', '第一篇笔记\n#工作'),
      _note('note-2', '第二篇笔记 #生活'),
    ]);
    addTearDown(provider.dispose);
    await _pumpShell(tester, provider, width: 1280, height: 720);

    // 1280 宽：导航展开 224，列表 316，右侧是空态。
    expect(
      tester.getSize(find.byType(DesktopNavPanel)).width,
      DesktopTokens.navExpandedWidth,
    );
    expect(
      tester.getSize(find.byType(DesktopNoteList)).width,
      DesktopTokens.listWidth,
    );
    expect(find.text('选择一篇笔记开始阅读或编辑'), findsOneWidget);
    expect(_editorField, findsNothing);
    expect(
        find.byKey(const ValueKey('desktop-note-tile-note-1')), findsOneWidget);
    expect(
        find.byKey(const ValueKey('desktop-note-tile-note-2')), findsOneWidget);
    expect(tester.takeException(), isNull);

    // 点列表里的笔记：右侧进入编辑区，显示正文与保存状态。
    await tester.tap(find.byKey(const ValueKey('desktop-note-tile-note-1')));
    await tester.pumpAndSettle();
    expect(_editorField, findsOneWidget);
    expect(
      tester.widget<TextField>(_editorField).controller?.text,
      '第一篇笔记\n#工作',
    );
    expect(find.textContaining('已保存'), findsOneWidget);

    // 输入后不立即保存，超过防抖时间后自动落库。
    await tester.enterText(_editorField, '第一篇笔记（改）\n#工作 #重要');
    await tester.pump(const Duration(milliseconds: 100));
    expect(provider.savedContents, isEmpty);
    await tester.pump(const Duration(milliseconds: 1100));
    await tester.pumpAndSettle();
    expect(provider.savedContents, hasLength(1));
    expect(provider.savedContents.single, '第一篇笔记（改）\n#工作 #重要');
    expect(provider.getNoteById('note-1')!.content, '第一篇笔记（改）\n#工作 #重要');
    expect(find.textContaining('已保存'), findsOneWidget);
  });

  testWidgets('DESK-02 新建笔记：草稿态输入后保存，生成笔记并出现在列表', (tester) async {
    final provider = _DesktopProvider([_note('note-1', '已有笔记')]);
    addTearDown(provider.dispose);
    await _pumpShell(tester, provider, width: 1366, height: 768);

    await tester.tap(find.text('新建笔记').first);
    await tester.pumpAndSettle();
    expect(_editorField, findsOneWidget);
    expect(tester.widget<TextField>(_editorField).controller?.text, '');
    // 草稿态有取消与保存按钮。
    expect(find.text('保存'), findsOneWidget);
    expect(find.text('取消'), findsOneWidget);

    await tester.enterText(_editorField, '会议纪要\n- [ ] 跟进 #工作');
    await tester.pump();
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();

    expect(provider.notes.length, 2);
    final created = provider.notes.first;
    expect(created.id, 'created-1');
    expect(created.content, '会议纪要\n- [ ] 跟进 #工作');
    expect(created.tags, contains('工作'));
    // 列表里出现新笔记，编辑器仍是已保存状态。
    expect(
      find.byKey(ValueKey('desktop-note-tile-${created.id}')),
      findsOneWidget,
    );
    expect(find.textContaining('已保存'), findsOneWidget);
    expect(find.text('新建笔记'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('DESK-03 搜索：输入关键词后只显示命中笔记，清空恢复完整列表', (tester) async {
    final provider = _DesktopProvider([
      _note('note-1', '周末爬山的记录'),
      _note('note-2', '晚餐做了咖喱饭'),
      _note('note-3', '爬山装备清单'),
    ]);
    addTearDown(provider.dispose);
    await _pumpShell(tester, provider, width: 1280, height: 720);

    expect(_searchField, findsOneWidget);
    await tester.enterText(_searchField, '爬山');
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();

    expect(
        find.byKey(const ValueKey('desktop-note-tile-note-1')), findsOneWidget);
    expect(
        find.byKey(const ValueKey('desktop-note-tile-note-3')), findsOneWidget);
    expect(
        find.byKey(const ValueKey('desktop-note-tile-note-2')), findsNothing);
    expect(find.text('搜索'), findsOneWidget);

    await tester.enterText(_searchField, '');
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
    expect(
        find.byKey(const ValueKey('desktop-note-tile-note-2')), findsOneWidget);
    expect(find.text('全部笔记'), findsWidgets);
  });

  testWidgets('DESK-04 标签筛选：点左侧标签只显示带该标签的笔记', (tester) async {
    final provider = _DesktopProvider([
      _note('note-1', '读书记录 #读书/小说'),
      _note('note-2', '晚饭记录 #生活'),
    ]);
    addTearDown(provider.dispose);
    await _pumpShell(tester, provider, width: 1280, height: 720);

    // 标签树：顶层「读书」有子标签，默认展开顶层。
    expect(find.text('读书'), findsOneWidget);
    expect(find.text('小说'), findsOneWidget);
    expect(find.text('生活'), findsOneWidget);

    await tester.tap(find.text('读书'));
    await tester.pumpAndSettle();
    expect(find.text('#读书'), findsWidgets);
    expect(
        find.byKey(const ValueKey('desktop-note-tile-note-1')), findsOneWidget);
    expect(
        find.byKey(const ValueKey('desktop-note-tile-note-2')), findsNothing);
  });

  testWidgets('DESK-05 删除笔记：更多菜单 → 确认 → 从列表移除并回到空态', (tester) async {
    final provider = _DesktopProvider([_note('note-1', '待删除的笔记')]);
    addTearDown(provider.dispose);
    await _pumpShell(tester, provider, width: 1280, height: 720);

    await tester.tap(find.byKey(const ValueKey('desktop-note-tile-note-1')));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('更多操作'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除笔记'));
    await tester.pumpAndSettle();
    expect(find.text('删除这篇笔记？'), findsOneWidget);

    await tester.tap(find.text('删除'));
    await tester.pumpAndSettle();
    expect(provider.deleteCalls, 1);
    expect(provider.notes, isEmpty);
    expect(
        find.byKey(const ValueKey('desktop-note-tile-note-1')), findsNothing);
    expect(find.text('选择一篇笔记开始阅读或编辑'), findsOneWidget);
  });

  testWidgets('DESK-06 自适应：小窗口切换为两栏（选中笔记后列表让位给编辑区）', (tester) async {
    final provider = _DesktopProvider([_note('note-1', '小窗口里的笔记')]);
    addTearDown(provider.dispose);
    await _pumpShell(tester, provider, width: 800, height: 600);

    // < 1120：导航折叠成图标栏；< 820：紧凑两栏，只显示导航 + 列表。
    expect(
      tester.getSize(find.byType(DesktopNavPanel)).width,
      DesktopTokens.navCollapsedWidth,
    );
    expect(find.byType(DesktopNoteList), findsOneWidget);
    expect(_editorField, findsNothing);

    await tester.tap(find.byKey(const ValueKey('desktop-note-tile-note-1')));
    await tester.pumpAndSettle();
    expect(_editorField, findsOneWidget);
    expect(find.byType(DesktopNoteList), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('DESK-07 常见桌面分辨率（1366×768 / 1920×1080）三栏完整且无溢出', (tester) async {
    for (final size in const <Size>[Size(1366, 768), Size(1920, 1080)]) {
      final provider = _DesktopProvider([
        _note('note-1', '分辨率检查 #测试'),
      ]);
      addTearDown(provider.dispose);
      await _pumpShell(tester, provider,
          width: size.width, height: size.height);
      expect(tester.takeException(), isNull, reason: '$size 不应有布局溢出');
      expect(
        tester.getSize(find.byType(DesktopNavPanel)).width,
        DesktopTokens.navExpandedWidth,
        reason: '$size 导航应展开',
      );
      expect(
        tester.getSize(find.byType(DesktopNoteList)).width,
        DesktopTokens.listWidth,
        reason: '$size 列表宽度固定',
      );
      // 编辑区拿到剩下的宽度，且足够宽。
      final editorWidth = size.width -
          DesktopTokens.navExpandedWidth -
          DesktopTokens.listWidth -
          2;
      expect(editorWidth, greaterThan(600));

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 1));
    }
  });

  testWidgets('DESK-08 编辑区有焦点时 Ctrl+F 仍能把焦点移到搜索框', (tester) async {
    final provider = _DesktopProvider([
      _note('note-1', '快捷键检查 #测试'),
    ]);
    addTearDown(provider.dispose);
    await _pumpShell(tester, provider, width: 1280, height: 720);

    await tester.tap(find.textContaining('快捷键检查').first);
    await tester.pumpAndSettle();
    await tester.tap(_editorField);
    await tester.pump();
    expect(
      tester.widget<TextField>(_editorField).focusNode?.hasFocus ?? true,
      isTrue,
      reason: '先确认焦点在编辑区',
    );

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();

    expect(
      tester.widget<TextField>(_searchField).focusNode?.hasFocus,
      isTrue,
      reason: 'Ctrl+F 应把焦点移到搜索框',
    );
  });

  testWidgets('DESK-09 删除笔记后左侧标签计数自动刷新，不用手动点刷新', (tester) async {
    final provider = _DesktopProvider([
      _note('note-1', '读书记录 #读书'),
      _note('note-2', '晚饭记录 #生活'),
    ]);
    addTearDown(provider.dispose);
    await _pumpShell(tester, provider, width: 1280, height: 720);

    expect(find.text('生活'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('desktop-note-tile-note-2')));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('更多操作'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除笔记'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除'));
    await tester.pumpAndSettle();

    expect(provider.notes.map((n) => n.id), <String>['note-1']);
    expect(find.text('生活'), findsNothing, reason: '删光后标签树不应再挂着「生活」');
    expect(find.text('读书'), findsOneWidget);
  });

  testWidgets('DESK-10 换关键词后旧搜索的迟到结果不会写进新结果', (tester) async {
    final provider = _GatedSearchProvider([
      _note('note-old', '旧词命中笔记'),
      _note('note-new', '新词命中笔记'),
    ]);
    addTearDown(provider.dispose);
    await _pumpShell(tester, provider, width: 1280, height: 720);

    await tester.enterText(_searchField, '旧词');
    await tester.pump(const Duration(milliseconds: 300));
    expect(provider.gatedQuery, '旧词', reason: '旧关键词的查询已发出并卡在半路');

    await tester.enterText(_searchField, '新词');
    await tester.pump(const Duration(milliseconds: 50));
    provider.stalePage.complete(
      NoteSearchPage(
        notes: [provider.getNoteById('note-old')!],
        hasMore: false,
      ),
    );
    await tester.pump(const Duration(milliseconds: 50));

    expect(
      find.byKey(const ValueKey('desktop-note-tile-note-old')),
      findsNothing,
      reason: '旧关键词的迟到结果应被丢弃',
    );

    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('desktop-note-tile-note-new')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('desktop-note-tile-note-old')),
      findsNothing,
    );
  });

  testWidgets('DESK-11 设置进入左侧常驻目录 + 右侧内容页工作区，二级页在右侧栈内打开', (
    tester,
  ) async {
    final provider = _DesktopProvider([_note('note-1', '第一篇笔记 #工作')]);
    addTearDown(provider.dispose);
    await _pumpShell(tester, provider, width: 1280, height: 720);

    expect(
      find.byKey(const Key('desktop-settings-page')),
      findsNothing,
      reason: '设置工作区初始不应出现',
    );

    await tester.tap(find.text('设置'));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('desktop-settings-page')), findsOneWidget);
    expect(find.byKey(const Key('desktop-settings-rail')), findsOneWidget);
    expect(find.byKey(const Key('desktop-settings-content')), findsOneWidget);
    expect(find.byType(PreferencesScreen), findsOneWidget);
    expect(
      find.byKey(const Key('desktop-settings-back')),
      findsNothing,
      reason: '根页不应出现返回箭头',
    );

    // 左侧目录切换一级页：关于。
    await tester.tap(
      find.byKey(const ValueKey('desktop-settings-rail-/settings/about')),
    );
    await tester.pumpAndSettle();
    expect(find.byType(AboutScreen), findsOneWidget);
    expect(find.byType(PreferencesScreen), findsNothing);

    // 回到偏好设置，再打开二级页：侧边栏定制。
    await tester.tap(
      find.byKey(const ValueKey('desktop-settings-rail-/preferences')),
    );
    await tester.pumpAndSettle();
    expect(find.byType(PreferencesScreen), findsOneWidget);
    final contentScrollable = find
        .descendant(
          of: find.byKey(const Key('desktop-settings-content')),
          matching: find.byType(Scrollable),
        )
        .first;
    await tester.scrollUntilVisible(
      find.text('侧边栏'),
      220,
      scrollable: contentScrollable,
    );
    await tester.tap(find.text('侧边栏'));
    await tester.pumpAndSettle();
    expect(find.byType(SidebarCustomizationScreen), findsOneWidget);
    expect(
      find.byKey(const Key('desktop-settings-back')),
      findsOneWidget,
      reason: '二级页应出现桌面页头返回箭头',
    );
    expect(
      find.byKey(const Key('desktop-settings-rail')),
      findsOneWidget,
      reason: '二级页仍保留左侧目录',
    );

    await tester.tap(find.byKey(const Key('desktop-settings-back')));
    await tester.pumpAndSettle();
    expect(find.byType(SidebarCustomizationScreen), findsNothing);
    expect(find.byType(PreferencesScreen), findsOneWidget);
    expect(find.byKey(const Key('desktop-settings-back')), findsNothing);

    // 左上「返回笔记」退出设置工作区，回到三栏壳。
    await tester.tap(find.byTooltip('返回笔记'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('desktop-settings-page')), findsNothing);
    expect(_searchField, findsOneWidget, reason: '退出后回到三栏壳');
  });
}
