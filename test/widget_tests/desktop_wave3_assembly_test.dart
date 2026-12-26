// Wave 3 整波装配级集成测试：待办中心 / 最近删除切换、内嵌工作区
// scrollable:false 无 unbounded height 异常、编辑区多标签切换与关闭、
// 同步冲突入口角标与切换。

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/models/note_model.dart';
import 'package:inkpaper/models/sort_order.dart';
import 'package:inkpaper/models/webdav_config.dart';
import 'package:inkpaper/models/webdav_transfer_result.dart';
import 'package:inkpaper/providers/app_provider.dart';
import 'package:inkpaper/screens/desktop/desktop_nav_panel.dart';
import 'package:inkpaper/screens/desktop/desktop_shell.dart';
import 'package:inkpaper/screens/desktop/editor/desktop_editor_tabs.dart';
import 'package:inkpaper/screens/desktop/views/desktop_embedded_workspace.dart';
import 'package:inkpaper/screens/desktop/views/desktop_sync_conflict_view.dart';
import 'package:inkpaper/screens/desktop/views/desktop_todo_view.dart';
import 'package:inkpaper/screens/desktop/views/desktop_trash_view.dart';
import 'package:provider/provider.dart';

Note _note(
  String id,
  String content, {
  bool pinned = false,
  DateTime? deletedAt,
}) {
  final date = DateTime(2026, 12, 20, 10);
  return Note(
    id: id,
    content: content,
    tags: Note.extractTagsFromContent(content),
    createdAt: date,
    updatedAt: date,
    isPinned: pinned,
    deletedAt: deletedAt,
  );
}

class _Wave3Provider extends AppProvider {
  _Wave3Provider(
    List<Note> notes, {
    List<Note> trash = const <Note>[],
    List<Map<String, dynamic>> conflicts = const <Map<String, dynamic>>[],
  })  : _items = [...notes],
        _trash = [...trash],
        _conflicts = [...conflicts];

  final List<Note> _items;
  final List<Note> _trash;
  final List<Map<String, dynamic>> _conflicts;
  final SortOrder _sortOrder = SortOrder.newest;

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
  Future<void> loadNotesFromLocal({bool reset = false}) async {}

  @override
  Future<void> loadMoreNotes() async {}

  @override
  Future<int> countRecentlyDeletedNotes() async => _trash.length;

  @override
  Future<List<Note>> loadRecentlyDeletedNotes() async => List<Note>.of(_trash);

  @override
  Future<List<Map<String, dynamic>>> readDesktopSyncConflictLog() async =>
      List<Map<String, dynamic>>.of(_conflicts);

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
  Future<bool> updateNote(Note note, String newContent) async {
    final normalized = newContent.trimRight();
    final index = _items.indexWhere((n) => n.id == note.id);
    if (index < 0) {
      return false;
    }
    final current = _items[index];
    _items[index] = current.copyWith(
      content: normalized,
      tags: Note.extractTagsFromContent(normalized),
      updatedAt: DateTime.now(),
    );
    notifyListeners();
    return true;
  }
}

Future<void> _pumpShell(
  WidgetTester tester,
  _Wave3Provider provider, {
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
        theme: ThemeData(colorSchemeSeed: const Color(0xFF2C9678)),
        home: const DesktopShell(),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('W3-INT-01 左栏常驻：待办中心 → 最近删除在工作区直接切换', (tester) async {
    final deleted = _note(
      'deleted-1',
      '已删笔记',
      deletedAt: DateTime.now().subtract(const Duration(days: 1)),
    );
    final provider = _Wave3Provider(
      [_note('note-1', '购物清单\n- [ ] 买牛奶')],
      trash: [deleted],
    );
    addTearDown(provider.dispose);
    await _pumpShell(tester, provider);

    // 切到待办中心：左栏仍在，右侧渲染待办聚合视图。
    await tester.tap(find.text('待办事项'));
    await tester.pumpAndSettle();
    expect(find.byType(DesktopTodoView), findsOneWidget);
    expect(find.text('买牛奶'), findsOneWidget);
    expect(find.byType(DesktopNavPanel), findsOneWidget);
    expect(tester.takeException(), isNull);

    // 切到最近删除：右侧渲染回收站，左栏仍常驻（无全屏路由覆盖）。
    await tester.tap(find.text('最近删除'));
    await tester.pumpAndSettle();
    expect(find.byType(DesktopTrashView), findsOneWidget);
    expect(find.text('已删笔记'), findsOneWidget);
    expect(find.byType(DesktopNavPanel), findsOneWidget);
    expect(tester.takeException(), isNull);

    // 待办中心 → 最近删除不会影响三栏笔记视图切换回来。
    await tester.tap(find.text('全部笔记'));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('desktop-note-tile-note-1')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'W3-INT-02 DesktopEmbeddedWorkspace(scrollable:false) 内嵌 ListView 无 unbounded 异常',
      (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: DesktopEmbeddedWorkspace(
            title: '内嵌测试页',
            maxContentWidth: 1040,
            scrollable: false,
            child: Scaffold(
              body: Column(
                children: <Widget>[
                  const Text('内嵌页头部'),
                  Expanded(
                    child: ListView(
                      children: const <Widget>[Text('列表项一'), Text('列表项二')],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('内嵌页头部'), findsOneWidget);
    expect(find.text('列表项一'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('W3-INT-03 编辑区多标签：中键打开新标签、切换标签、关闭后回退', (tester) async {
    final provider = _Wave3Provider([
      _note('note-1', '第一篇笔记'),
      _note('note-2', '第二篇笔记'),
    ]);
    addTearDown(provider.dispose);
    await _pumpShell(tester, provider);

    await tester.tap(find.byKey(const ValueKey('desktop-note-tile-note-1')));
    await tester.pumpAndSettle();
    expect(find.byType(DesktopEditorTabs), findsNothing);

    // 中键点击第二篇：在编辑区顶部打开第二个标签并激活。
    await tester.tap(
      find.byKey(const ValueKey('desktop-note-tile-note-2')),
      buttons: kMiddleMouseButton,
    );
    await tester.pumpAndSettle();
    expect(find.byType(DesktopEditorTabs), findsOneWidget);
    final tabsFinder = find.byType(DesktopEditorTabs);
    expect(
      find.descendant(of: tabsFinder, matching: find.text('第一篇笔记')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: tabsFinder, matching: find.text('第二篇笔记')),
      findsOneWidget,
    );
    expect(
      tester
          .widget<TextField>(find.byKey(const Key('desktop-editor-field')))
          .controller!
          .text,
      contains('第二篇笔记'),
    );

    // 点击第一个标签切回，再关闭当前标签：自动切到剩下的第二篇。
    await tester.tap(
      find.descendant(of: tabsFinder, matching: find.text('第一篇笔记')),
    );
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<TextField>(find.byKey(const Key('desktop-editor-field')))
          .controller!
          .text,
      contains('第一篇笔记'),
    );
    await tester.tap(find.byTooltip('关闭标签').first);
    await tester.pumpAndSettle();
    expect(find.byType(DesktopEditorTabs), findsNothing);
    expect(
      tester
          .widget<TextField>(find.byKey(const Key('desktop-editor-field')))
          .controller!
          .text,
      contains('第二篇笔记'),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('W3-INT-04 同步冲突入口：非空冲突日志在左栏显示角标并可切入冲突视图', (tester) async {
    final provider = _Wave3Provider(
      [_note('note-1', '冲突笔记正文')],
      conflicts: <Map<String, dynamic>>[
        <String, dynamic>{
          'noteId': 'note-1',
          'at': '2026-12-24T10:00:00.000Z',
          'message': '本机与远端同时修改',
        },
      ],
    );
    addTearDown(provider.dispose);
    await _pumpShell(tester, provider);

    expect(find.text('同步冲突 1 项'), findsOneWidget);
    await tester.tap(find.text('同步冲突 1 项'));
    await tester.pumpAndSettle();
    expect(find.byType(DesktopSyncConflictView), findsOneWidget);
    expect(find.byType(DesktopNavPanel), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
