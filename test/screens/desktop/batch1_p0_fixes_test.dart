import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:inkpaper/l10n/app_localizations_simple.dart';
import 'package:inkpaper/models/app_config_model.dart';
import 'package:inkpaper/models/note_model.dart';
import 'package:inkpaper/models/sort_order.dart';
import 'package:inkpaper/models/webdav_config.dart';
import 'package:inkpaper/models/webdav_transfer_result.dart';
import 'package:inkpaper/providers/app_provider.dart';
import 'package:inkpaper/screens/ai_insight_screen.dart';
import 'package:inkpaper/screens/desktop/desktop_editor_pane.dart';
import 'package:inkpaper/screens/desktop/desktop_nav_panel.dart';
import 'package:inkpaper/screens/desktop/desktop_shell.dart';
import 'package:inkpaper/screens/desktop/desktop_style.dart';
import 'package:inkpaper/screens/desktop/editor/editor_voice_bar.dart';
import 'package:inkpaper/screens/desktop/shell/desktop_pushed_route_frame.dart';
import 'package:inkpaper/screens/desktop/shell/desktop_resizable_divider.dart';
import 'package:inkpaper/screens/desktop/shell/desktop_shell_body.dart';
import 'package:inkpaper/screens/desktop/shell/desktop_title_bar.dart';
import 'package:inkpaper/screens/desktop/shell/desktop_workspace_panel.dart';
import 'package:inkpaper/screens/desktop/state/desktop_layout_controller.dart';
import 'package:inkpaper/screens/desktop/state/desktop_search_controller.dart';
import 'package:inkpaper/screens/desktop/state/desktop_tag_index_controller.dart';
import 'package:inkpaper/screens/desktop/state/desktop_workspace_controller.dart';
import 'package:inkpaper/screens/note_chat_screen.dart';
import 'package:inkpaper/screens/random_walk_screen.dart';
import 'package:inkpaper/services/note_search_pager.dart';
import 'package:inkpaper/services/notes_qa_service.dart';
import 'package:inkpaper/services/random_walk_index.dart';
import 'package:inkpaper/widgets/settings_kit.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

Note _note(String id, String content) {
  final date = DateTime(2026, 12, 20, 10);
  return Note(
    id: id,
    content: content,
    tags: Note.extractTagsFromContent(content),
    createdAt: date,
    updatedAt: date,
  );
}

class _FakeProvider extends AppProvider {
  _FakeProvider([List<Note>? notes])
      : _items = notes ?? <Note>[_note('n1', '第一篇笔记 #工作')];

  final List<Note> _items;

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
  WebDavConfig get webDavConfig => const WebDavConfig();

  @override
  WebDavTransferResult? get lastWebDavResult => null;

  @override
  AppConfig get appConfig => AppConfig(aiApiPreset: AppConfig.AI_PRESET_CUSTOM);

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
  Future<List<Note>> getAllVisibleNotes() async => List<Note>.of(_items);

  @override
  Future<List<Note>> loadAllNotesSnapshot() async => List<Note>.of(_items);

  @override
  Set<String> getAllTags() => const <String>{'工作'};

  @override
  Note? getNoteById(String noteId) {
    for (final n in _items) {
      if (n.id == noteId) {
        return n;
      }
    }
    return null;
  }

  @override
  Future<NoteSearchPage> searchNotesPage(
    String query, {
    String? afterCreatedAt,
    String? afterId,
    int limit = AppProvider.searchPageSize,
  }) async {
    return NoteSearchPage(notes: List<Note>.of(_items), hasMore: false);
  }

  @override
  Future<RandomWalkIndex> loadNoteDiscoveryIndex() =>
      Future<RandomWalkIndex>.error(StateError('test without walk index'));
}

Widget _localizedApp(Widget home) {
  return MaterialApp(
    locale: const Locale('zh'),
    supportedLocales: const [Locale('zh'), Locale('en')],
    localizationsDelegates: const [
      AppLocalizationsSimple.delegate,
      GlobalMaterialLocalizations.delegate,
      GlobalWidgetsLocalizations.delegate,
      GlobalCupertinoLocalizations.delegate,
    ],
    theme: ThemeData(
      useMaterial3: true,
      colorSchemeSeed: const Color(0xFF2C9678),
    ),
    home: home,
  );
}

Future<void> _pumpFullShell(WidgetTester tester, AppProvider provider) async {
  tester.view.physicalSize = const Size(1280, 800);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    ChangeNotifierProvider<AppProvider>.value(
      value: provider,
      child: _localizedApp(const DesktopShell()),
    ),
  );
  await tester.pumpAndSettle();
}

Finder _screenScaffold(Type screenType) => find
    .descendant(
      of: find.byType(screenType),
      matching: find.byType(Scaffold),
    )
    .first;

Widget _navPanel({
  required bool collapsed,
  bool showBrand = false,
  DesktopSection section = DesktopSection.all,
  DesktopWorkspaceView view = DesktopWorkspaceView.notes,
}) {
  return DesktopNavPanel(
    section: section,
    view: view,
    activeTag: null,
    collapsed: collapsed,
    showBrand: showBrand,
    totalNotes: 3,
    trashCount: 0,
    conflictCount: 0,
    tagTree: const [],
    expandedTags: const {},
    webDavConfig: const WebDavConfig(),
    lastWebDavResult: null,
    webDavSyncing: false,
    onNewNote: () {},
    onSelectSection: (_) {},
    onSelectView: (_) {},
    onSelectTag: (_) {},
    onToggleTagExpanded: (_) {},
    onTagContextMenu: (_, __) {},
    onOpenSettings: () {},
    onSyncNow: () {},
    onOpenWebDav: () {},
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('P0-1 标题栏折叠侧边栏按钮', () {
    testWidgets('宽屏下 layout.setNavCollapsed(true) 后导航宽度为 64 且隐藏拖拽分隔线',
        (tester) async {
      final provider = _FakeProvider();
      final layout = DesktopLayoutController();
      final workspace = DesktopWorkspaceController();
      final search = DesktopSearchController();
      final tags = DesktopTagIndexController(fetchVisibleNotes: () async => []);
      addTearDown(provider.dispose);
      addTearDown(layout.dispose);
      addTearDown(workspace.dispose);
      addTearDown(search.dispose);
      addTearDown(tags.dispose);

      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<AppProvider>.value(value: provider),
            ChangeNotifierProvider<DesktopLayoutController>.value(
              value: layout,
            ),
            ChangeNotifierProvider<DesktopWorkspaceController>.value(
              value: workspace,
            ),
            ChangeNotifierProvider<DesktopSearchController>.value(
              value: search,
            ),
            ChangeNotifierProvider<DesktopTagIndexController>.value(
              value: tags,
            ),
          ],
          child: _localizedApp(
            Scaffold(
              body: Builder(
                builder: (context) => DesktopShellBody(
                  searchController: TextEditingController(),
                  searchFocusNode: FocusNode(),
                  editorKey: GlobalKey<DesktopEditorPaneState>(),
                  syncing: false,
                  onNewNote: () {},
                  onSelectSection: (_) {},
                  onSelectTag: (_) {},
                  onSelectNote: (_) {},
                  onNoteContextMenu: (_, __) {},
                  onTagContextMenu: (_, __) {},
                  onLoadMore: () {},
                  onRefresh: () {},
                  onSyncNow: () {},
                  onOpenRoute: (_) {},
                  onOpenSettings: () {},
                  onOpenWebDav: () {},
                  onSelectView: (_) {},
                  workspacePanel: const SizedBox.shrink(),
                  trashCount: 0,
                  conflictCount: 0,
                  onOpenInNewTab: (_) {},
                  editorDirtyNotifier: ValueNotifier<bool>(false),
                  onSelectTab: (_) {},
                  onCloseTab: (_) {},
                  onCloseOthers: (_) {},
                  onCloseAll: () {},
                  onEditorCreated: (_) {},
                  onEditorDeleted: (_) {},
                  onCancelDraft: () {},
                  onTagTap: (_) {},
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        tester.getSize(find.byType(DesktopNavPanel)).width,
        DesktopTokens.navExpandedWidth,
      );
      expect(find.byType(DesktopResizableDivider), findsNWidgets(2));

      layout.setNavCollapsed(true);
      await tester.pumpAndSettle();

      expect(layout.navCollapsed, isTrue);
      expect(
        tester.getSize(find.byType(DesktopNavPanel)).width,
        DesktopTokens.navCollapsedWidth,
      );
      expect(tester.getSize(find.byType(DesktopNavPanel)).width, 64);
      expect(
        find.byType(DesktopResizableDivider),
        findsNothing,
        reason: '手动折叠态下不得保留导航右侧拖拽分隔线',
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('DesktopShell 点击标题栏折叠按钮后 DesktopNavPanel 变为 64 宽',
        (tester) async {
      final provider = _FakeProvider();
      addTearDown(provider.dispose);
      await _pumpFullShell(tester, provider);

      expect(tester.getSize(find.byType(DesktopNavPanel)).width, 224);

      await tester.tap(find.byTooltip('折叠侧边栏'));
      await tester.pumpAndSettle();

      expect(tester.getSize(find.byType(DesktopNavPanel)).width, 64);
      expect(find.byType(DesktopResizableDivider), findsNothing);

      await tester.tap(find.byTooltip('展开侧边栏'));
      await tester.pumpAndSettle();
      expect(tester.getSize(find.byType(DesktopNavPanel)).width, 224);
    });
  });

  group('P0-2 导航宽度由外层控制且无双重品牌头', () {
    testWidgets('DesktopNavPanel 不写死内部宽度，且默认不渲染品牌头', (tester) async {
      await tester.pumpWidget(
        _localizedApp(
          Scaffold(
            body: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: 188,
                child: _navPanel(collapsed: false),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.getSize(find.byType(DesktopNavPanel)).width, 188);
      expect(
        tester.getSize(find.byType(DesktopNavPanel)).width,
        isNot(DesktopTokens.navExpandedWidth),
      );
      expect(find.text('InkPaper'), findsNothing);
      expect(find.byType(Image), findsNothing);
      expect(tester.takeException(), isNull);

      // 最小拖拽宽度 180 下「新建笔记」按钮也不溢出。
      await tester.pumpWidget(
        _localizedApp(
          Scaffold(
            body: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: 180,
                child: _navPanel(collapsed: false),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.getSize(find.byType(DesktopNavPanel)).width, 180);
      expect(tester.takeException(), isNull);
    });

    testWidgets('DesktopShell 全壳只渲染一处 InkPaper 品牌（标题栏）', (tester) async {
      final provider = _FakeProvider();
      addTearDown(provider.dispose);
      await _pumpFullShell(tester, provider);

      expect(find.text('InkPaper'), findsOneWidget);
      expect(tester.getSize(find.byType(DesktopNavPanel)).width, 224);
    });
  });

  group('P0-3 内嵌工作区三页面无移动端 AppBar / Drawer', () {
    testWidgets('RandomWalkScreen embedded 与默认模式对照', (tester) async {
      final provider = _FakeProvider();
      addTearDown(provider.dispose);

      await tester.pumpWidget(
        ChangeNotifierProvider<AppProvider>.value(
          value: provider,
          child: _localizedApp(
            const Scaffold(body: RandomWalkScreen(embedded: true)),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(AppBar), findsNothing);
      expect(
        tester.widget<Scaffold>(_screenScaffold(RandomWalkScreen)).drawer,
        isNull,
      );
      expect(find.byTooltip('随机漫步'), findsNothing, reason: '内嵌态不带移动端返回箭头');

      await tester.pumpWidget(
        ChangeNotifierProvider<AppProvider>.value(
          value: provider,
          child: _localizedApp(const Scaffold(body: RandomWalkScreen())),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(AppBar), findsOneWidget);
    });

    testWidgets('AiInsightScreen embedded 无 AppBar/Drawer 但保留历史入口',
        (tester) async {
      SharedPreferences.setMockInitialValues({});
      final provider = _FakeProvider();
      addTearDown(provider.dispose);

      await tester.pumpWidget(
        ChangeNotifierProvider<AppProvider>.value(
          value: provider,
          child: _localizedApp(
            const Scaffold(body: AiInsightScreen(embedded: true)),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(AppBar), findsNothing);
      expect(
        tester.widget<Scaffold>(_screenScaffold(AiInsightScreen)).drawer,
        isNull,
      );
      expect(find.byTooltip('历史记录'), findsOneWidget);
      expect(find.byTooltip('展开侧边栏'), findsNothing);

      await tester.pumpWidget(
        ChangeNotifierProvider<AppProvider>.value(
          value: provider,
          child: _localizedApp(const Scaffold(body: AiInsightScreen())),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(AppBar), findsOneWidget);
      expect(
        tester.widget<Scaffold>(_screenScaffold(AiInsightScreen)).drawer,
        isNotNull,
      );
    });

    testWidgets('NoteChatScreen embedded 无 AppBar/Drawer 但保留范围筛选',
        (tester) async {
      final provider = _FakeProvider();
      addTearDown(provider.dispose);

      await tester.pumpWidget(
        ChangeNotifierProvider<AppProvider>.value(
          value: provider,
          child: _localizedApp(
            Scaffold(
              body: NoteChatScreen(embedded: true, service: NotesQaService()),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(AppBar), findsNothing);
      expect(
        tester.widget<Scaffold>(_screenScaffold(NoteChatScreen)).drawer,
        isNull,
      );
      expect(find.text('全部时间'), findsOneWidget);
      expect(find.byType(AppBarNavButton), findsNothing);

      await tester.pumpWidget(
        ChangeNotifierProvider<AppProvider>.value(
          value: provider,
          child: _localizedApp(
            Scaffold(body: NoteChatScreen(service: NotesQaService())),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(AppBar), findsOneWidget);
      expect(
        tester.widget<Scaffold>(_screenScaffold(NoteChatScreen)).drawer,
        isNotNull,
      );
    });

    testWidgets('DesktopWorkspacePanel 内嵌三视图均传入 embedded: true',
        (tester) async {
      final provider = _FakeProvider();
      final workspace = DesktopWorkspaceController();
      addTearDown(provider.dispose);
      addTearDown(workspace.dispose);

      for (final entry in const [
        (DesktopWorkspaceView.randomWalk, RandomWalkScreen),
        (DesktopWorkspaceView.aiInsight, AiInsightScreen),
        (DesktopWorkspaceView.noteChat, NoteChatScreen),
      ]) {
        workspace.setView(entry.$1);
        await tester.pumpWidget(
          MultiProvider(
            providers: [
              ChangeNotifierProvider<AppProvider>.value(value: provider),
              ChangeNotifierProvider<DesktopWorkspaceController>.value(
                value: workspace,
              ),
            ],
            child: _localizedApp(
              Scaffold(
                body: DesktopWorkspacePanel(onOpenNote: (_) async {}),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final screen = tester.widget<StatefulWidget>(find.byType(entry.$2));
        expect(
          switch (screen) {
            final RandomWalkScreen s => s.embedded,
            final AiInsightScreen s => s.embedded,
            final NoteChatScreen s => s.embedded,
            _ => false,
          },
          isTrue,
          reason: '${entry.$1} 应以 embedded: true 挂载',
        );
        expect(find.byType(AppBar), findsNothing);
      }
    });
  });

  group('P0-4 编辑区二级跳转不丢失标题栏', () {
    testWidgets('DesktopPushedRouteFrame 自带标题栏、三键与可返回按钮', (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        _localizedApp(
          Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: TextButton(
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => const DesktopPushedRouteFrame(
                        title: '历史版本',
                        child: Scaffold(body: Text('内层页面')),
                      ),
                    ),
                  ),
                  child: const Text('打开'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('打开'));
      await tester.pumpAndSettle();

      expect(find.byType(DesktopTitleBar), findsOneWidget);
      expect(find.text('历史版本'), findsOneWidget);
      expect(find.text('内层页面'), findsOneWidget);
      expect(find.byTooltip('返回'), findsOneWidget);
      expect(find.byTooltip('最小化'), findsOneWidget);
      expect(find.byTooltip('最大化'), findsOneWidget);
      expect(find.byTooltip('关闭'), findsOneWidget);

      await tester.tap(find.byTooltip('返回'));
      await tester.pumpAndSettle();
      expect(find.byType(DesktopTitleBar), findsNothing);
      expect(find.text('打开'), findsOneWidget);
    });

    testWidgets('DesktopEditorPane 语音模型设置优先走注入回调而非 push 路由', (tester) async {
      final provider = _FakeProvider();
      addTearDown(provider.dispose);
      final key = GlobalKey<DesktopEditorPaneState>();
      var openSettingsCalls = 0;
      final router = GoRouter(
        initialLocation: '/',
        routes: [
          GoRoute(
            path: '/',
            builder: (_, __) => Scaffold(
              body: DesktopEditorPane(
                key: key,
                note: _note('n1', '正文内容'),
                onCreated: (_) {},
                onDeleted: (_) {},
                onCancelDraft: () {},
                onTagTap: (_) {},
                onOpenVoiceModelSettings: () => openSettingsCalls++,
              ),
            ),
          ),
          GoRoute(
            path: '/voice-model-settings',
            name: 'voiceModelSettings',
            builder: (_, __) => const Scaffold(body: Text('路由语音设置')),
          ),
        ],
      );
      addTearDown(router.dispose);

      await tester.pumpWidget(
        ChangeNotifierProvider<AppProvider>.value(
          value: provider,
          child: MaterialApp.router(routerConfig: router),
        ),
      );
      await tester.pumpAndSettle();

      await key.currentState!.startVoiceInput();
      await tester.pumpAndSettle();
      expect(find.byType(EditorVoiceBar), findsOneWidget);

      final bar = tester.widget<EditorVoiceBar>(find.byType(EditorVoiceBar));
      bar.onRequestOpenModelSettings!();
      expect(openSettingsCalls, 1);
      expect(find.text('路由语音设置'), findsNothing);

      // 关闭语音浮条会触发底层录音器 stop 的 2s + 3s 串行超时链，卸载后分两步排空。
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 5));
      await tester.pump(const Duration(seconds: 5));
    });
  });
}
