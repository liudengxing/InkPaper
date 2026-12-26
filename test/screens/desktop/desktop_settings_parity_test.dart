import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/l10n/app_localizations_simple.dart';
import 'package:inkpaper/models/app_config_model.dart';
import 'package:inkpaper/models/note_model.dart';
import 'package:inkpaper/models/sort_order.dart';
import 'package:inkpaper/models/webdav_config.dart';
import 'package:inkpaper/models/webdav_transfer_result.dart';
import 'package:inkpaper/providers/app_provider.dart';
import 'package:inkpaper/screens/desktop/desktop_nav_panel.dart';
import 'package:inkpaper/screens/desktop/desktop_shell.dart';
import 'package:inkpaper/screens/desktop/shell/desktop_note_visibility.dart';
import 'package:inkpaper/screens/preferences_screen.dart';
import 'package:inkpaper/services/note_search_pager.dart';
import 'package:provider/provider.dart';

Note _makeNote(
  String id,
  String content, {
  List<String>? tags,
  DateTime? updatedAt,
  bool pinned = false,
}) {
  final date = updatedAt ?? DateTime(2026, 12, 20, 10);
  return Note(
    id: id,
    content: content,
    tags: tags ?? Note.extractTagsFromContent(content),
    createdAt: date,
    updatedAt: date,
    isPinned: pinned,
  );
}

class _ParityProvider extends AppProvider {
  _ParityProvider({
    List<Note> notes = const <Note>[],
    AppConfig? config,
    Set<String> hiddenTags = const <String>{},
  })  : _items = [...notes],
        _config = config ?? AppConfig(locale: AppConfig.LOCALE_ZH_CN),
        _hiddenTags = Set<String>.unmodifiable(hiddenTags);

  final List<Note> _items;
  AppConfig _config;
  Set<String> _hiddenTags;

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
  SortOrder get sortOrder => SortOrder.newest;

  @override
  Set<String> get pendingDeletedNoteIds => const <String>{};

  @override
  Set<String> get hiddenHomeTags => _hiddenTags;

  @override
  AppConfig get appConfig => _config;

  @override
  WebDavConfig get webDavConfig => const WebDavConfig();

  @override
  WebDavTransferResult? get lastWebDavResult => null;

  void setHiddenTagsForTest(Set<String> next) {
    _hiddenTags = Set<String>.unmodifiable(next);
    notifyListeners();
  }

  @override
  Future<void> initializeApp() async {}

  @override
  Future<void> updateConfig(AppConfig next) async {
    _config = next;
    notifyListeners();
  }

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
  Future<List<Note>> getAllVisibleNotes() async => List<Note>.of(_items);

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
  Future<NoteSearchPage> searchNotesPage(
    String query, {
    int limit = 20,
    String? afterCreatedAt,
    String? afterId,
  }) async =>
      const NoteSearchPage(
        notes: <Note>[],
        hasMore: false,
      );
}

void main() {
  group('desktopVisibleNotes hiddenTags', () {
    final parentHidden = _makeNote('n-parent', '读完一本书 #读书');
    final childHidden = _makeNote(
      'n-child',
      '摘抄一句 #读书/笔记',
      pinned: true,
    );
    final childTodo = _makeNote(
      'n-todo',
      '- [ ] 写书评 #读书/书评',
      updatedAt: DateTime(2026, 12, 21, 10),
    );
    final visibleNote = _makeNote(
      'n-visible',
      '今天写代码 #工作',
      updatedAt: DateTime(2026, 12, 19, 10),
    );
    final allNotes = [parentHidden, childHidden, childTodo, visibleNote];
    const hidden = {'读书'};

    test('在全部笔记中隐藏匹配标签及其子标签', () {
      final result = desktopVisibleNotes(
        notes: allNotes,
        section: DesktopSection.all,
        trimmedQuery: '',
        searchResults: const <Note>[],
        hiddenTags: hidden,
      );
      expect(result.map((n) => n.id), ['n-visible']);
    });

    test('在最近笔记中先过滤隐藏标签再截断到 60 条', () {
      final base = DateTime(2026, 12, 20, 12);
      final manyNotes = <Note>[
        for (var i = 0; i < 65; i++)
          _makeNote(
            'v-$i',
            '可见笔记 $i #工作',
            updatedAt: base.subtract(Duration(minutes: i + 10)),
          ),
        for (var i = 0; i < 5; i++)
          _makeNote(
            'h-$i',
            '最新但被屏蔽 $i #读书/笔记',
            updatedAt: base.add(Duration(minutes: i)),
          ),
      ];

      final result = desktopVisibleNotes(
        notes: manyNotes,
        section: DesktopSection.recent,
        trimmedQuery: '',
        searchResults: const <Note>[],
        hiddenTags: hidden,
      );
      expect(result, hasLength(60));
      expect(result.every((n) => n.id.startsWith('v-')), isTrue);
    });

    test('在标签视图、置顶、待办与搜索态仍显示命中屏蔽标签的笔记', () {
      final tagResult = desktopVisibleNotes(
        notes: allNotes,
        section: DesktopSection.tag,
        activeTag: '读书',
        trimmedQuery: '',
        searchResults: const <Note>[],
        hiddenTags: hidden,
      );
      expect(
        tagResult.map((n) => n.id),
        containsAll(['n-parent', 'n-child', 'n-todo']),
      );

      final pinnedResult = desktopVisibleNotes(
        notes: allNotes,
        section: DesktopSection.pinned,
        trimmedQuery: '',
        searchResults: const <Note>[],
        hiddenTags: hidden,
      );
      expect(pinnedResult.map((n) => n.id), ['n-child']);

      final todoResult = desktopVisibleNotes(
        notes: allNotes,
        section: DesktopSection.todo,
        trimmedQuery: '',
        searchResults: const <Note>[],
        hiddenTags: hidden,
      );
      expect(todoResult.map((n) => n.id), ['n-todo']);

      final searchResult = desktopVisibleNotes(
        notes: allNotes,
        section: DesktopSection.all,
        trimmedQuery: '读书',
        searchResults: [parentHidden, childHidden],
        hiddenTags: hidden,
      );
      expect(searchResult.map((n) => n.id), ['n-parent', 'n-child']);
    });
  });

  group('PreferencesScreen 平台显隐', () {
    Widget buildPrefs(_ParityProvider provider) {
      return ChangeNotifierProvider<AppProvider>.value(
        value: provider,
        child: const MaterialApp(
          supportedLocales: [Locale('zh', 'CN')],
          locale: Locale('zh', 'CN'),
          localizationsDelegates: [
            AppLocalizationsSimple.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          home: PreferencesScreen(),
        ),
      );
    }

    testWidgets('桌面端隐藏侧边栏与桌面小组件设置，保留标签屏蔽与自动弹编辑框', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final provider = _ParityProvider();
      addTearDown(provider.dispose);

      await tester.pumpWidget(buildPrefs(provider));
      await tester.pumpAndSettle();

      expect(find.text('侧边栏'), findsNothing);
      expect(find.text('桌面小组件'), findsNothing);
      expect(find.text('随机回顾刷新'), findsNothing);
      expect(find.text('随机回顾范围'), findsNothing);
      expect(find.text('首页标签屏蔽'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.text('启动自动弹出编辑框'),
        220,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('启动自动弹出编辑框'), findsOneWidget);

      debugDefaultTargetPlatformOverride = null;
    });
  });

  group('DesktopShell hiddenTags 与 autoShowEditorOnLaunch', () {
    Future<void> pumpShell(
      WidgetTester tester,
      _ParityProvider provider,
    ) async {
      tester.view.physicalSize = const Size(1280, 760);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        ChangeNotifierProvider<AppProvider>.value(
          value: provider,
          child: const MaterialApp(
            home: DesktopShell(),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pumpAndSettle();
    }

    testWidgets('开启 autoShowEditorOnLaunch 时启动自动进入草稿编辑态', (tester) async {
      final provider = _ParityProvider(
        notes: [_makeNote('n1', '已有笔记 #工作')],
        config: AppConfig(
          locale: AppConfig.LOCALE_ZH_CN,
          autoShowEditorOnLaunch: true,
        ),
      );
      addTearDown(provider.dispose);

      await pumpShell(tester, provider);

      final editorField = find.byKey(const Key('desktop-editor-field'));
      expect(editorField, findsOneWidget);
      expect(tester.widget<TextField>(editorField).controller?.text, '');
      expect(find.text('保存'), findsOneWidget);
      expect(find.text('取消'), findsOneWidget);
    });

    testWidgets('切换 hiddenHomeTags 会立即更新桌面笔记列表', (tester) async {
      final provider = _ParityProvider(
        notes: [
          _makeNote('n-show', '工作记录 #工作'),
          _makeNote('n-hide', '阅读笔记 #读书/笔记'),
        ],
      );
      addTearDown(provider.dispose);

      await pumpShell(tester, provider);
      expect(
        find.byKey(const ValueKey('desktop-note-tile-n-show')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('desktop-note-tile-n-hide')),
        findsOneWidget,
      );

      provider.setHiddenTagsForTest(const {'读书'});
      await tester.pumpAndSettle();

      expect(
        find.byKey(const ValueKey('desktop-note-tile-n-show')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey('desktop-note-tile-n-hide')),
        findsNothing,
      );
    });

    testWidgets('hiddenHomeTags 屏蔽 1/2 篇笔记时，全部笔记头部计数显示 1 篇', (tester) async {
      final provider = _ParityProvider(
        notes: [
          _makeNote('n-show', '工作记录 #工作'),
          _makeNote('n-hide', '阅读笔记 #读书/笔记'),
        ],
      );
      addTearDown(provider.dispose);

      await pumpShell(tester, provider);
      expect(find.text('2 篇'), findsOneWidget);

      provider.setHiddenTagsForTest(const {'读书'});
      await tester.pumpAndSettle();

      expect(find.text('1 篇'), findsOneWidget);
      expect(find.text('2 篇'), findsNothing);
    });
  });
}
