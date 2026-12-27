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
import 'package:inkpaper/screens/desktop/desktop_shell.dart';
import 'package:inkpaper/screens/desktop/shell/desktop_shell_actions.dart';
import 'package:inkpaper/screens/desktop/state/desktop_search_controller.dart';
import 'package:inkpaper/screens/desktop/state/desktop_tag_index_controller.dart';
import 'package:inkpaper/screens/desktop/state/desktop_workspace_controller.dart';
import 'package:inkpaper/services/note_search_pager.dart';
import 'package:inkpaper/services/sync/webdav_v2_client.dart';
import 'package:inkpaper/services/webdav_folder_sync.dart';
import 'package:inkpaper/services/webdav_sync_engine.dart';
import 'package:provider/provider.dart';

class _SetupFakeProvider extends AppProvider {
  _SetupFakeProvider(this.config);

  final WebDavConfig config;
  bool throwSetup = true;
  int syncCalls = 0;

  @override
  WebDavConfig get webDavConfig => config;

  @override
  Future<SyncStats?> syncWithWebDav({
    WebDavConfig? candidate,
    Future<bool> Function()? confirmV2Setup,
    void Function(WebDavSyncProgress progress)? onProgress,
  }) async {
    syncCalls++;
    if (throwSetup) {
      throw const WebDavV2SetupRequired();
    }
    return const SyncStats();
  }

  @override
  bool get isInitialized => true;

  @override
  bool get isLoading => false;

  @override
  bool get hasMoreData => false;

  @override
  int get totalNotesCount => 0;

  @override
  List<Note> get notes => const <Note>[];

  @override
  SortOrder get sortOrder => SortOrder.newest;

  @override
  Set<String> get pendingDeletedNoteIds => const <String>{};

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
  Future<List<Note>> getAllVisibleNotes() async => const <Note>[];

  @override
  Future<List<Note>> loadAllNotesSnapshot() async => const <Note>[];

  @override
  Set<String> getAllTags() => const <String>{};

  @override
  Note? getNoteById(String noteId) => null;

  @override
  Future<NoteSearchPage> searchNotesPage(
    String query, {
    String? afterCreatedAt,
    String? afterId,
    int limit = AppProvider.searchPageSize,
  }) async {
    return const NoteSearchPage(notes: <Note>[], hasMore: false);
  }
}

Widget _app(Widget child) {
  return MaterialApp(
    locale: const Locale('zh'),
    supportedLocales: const [Locale('zh'), Locale('en')],
    localizationsDelegates: const [
      AppLocalizationsSimple.delegate,
      GlobalMaterialLocalizations.delegate,
      GlobalWidgetsLocalizations.delegate,
      GlobalCupertinoLocalizations.delegate,
    ],
    home: child,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('syncNow 遇 WebDavV2SetupRequired 弹出提示并跳转 WebDAV 设置页',
      (tester) async {
    final provider = _SetupFakeProvider(
      const WebDavConfig(
        serverUrl: 'https://dav.example.com',
        syncPath: '/inkpaper',
        username: 'u',
        password: 'p',
        enabled: true,
      ),
    );
    addTearDown(provider.dispose);

    final openedRoutes = <String>[];
    final syncingStates = <bool>[];
    var flushed = 0;

    await tester.pumpWidget(
      ChangeNotifierProvider<AppProvider>.value(
        value: provider,
        child: _app(
          const Scaffold(
            body: SizedBox.expand(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final pageContext = tester.element(find.byType(Scaffold));

    final workspace = DesktopWorkspaceController();
    final tagIndex =
        DesktopTagIndexController(fetchVisibleNotes: () async => const []);
    final search = DesktopSearchController();
    addTearDown(() {
      workspace.dispose();
      tagIndex.dispose();
      search.dispose();
    });

    final actions = DesktopShellActions(
      context: pageContext,
      provider: provider,
      workspace: workspace,
      tagIndex: tagIndex,
      search: search,
      flushEditor: () async => flushed++,
      onSelectNote: (_) async {},
      onNoteDeleted: (_) async {},
      onOpenRoute: openedRoutes.add,
    );

    await actions.syncNow(setSyncing: syncingStates.add);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(flushed, 1);
    expect(syncingStates, <bool>[true, false]);
    expect(provider.syncCalls, 1);
    expect(openedRoutes, <String>['webdavSettings']);
    expect(find.textContaining('请先在 WebDAV 设置中手动确认多端同步'), findsWidgets);
    expect(find.textContaining('WebDAV 同步失败'), findsNothing);

    // 清理 SnackBar 自动关闭定时器。
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 6));
  });

  testWidgets('DesktopShell 自动同步遇 WebDavV2SetupRequired 静默跳过且不进入退避重试',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final provider = _SetupFakeProvider(
      const WebDavConfig(
        serverUrl: 'https://dav.example.com',
        syncPath: '/inkpaper',
        username: 'u',
        password: 'p',
        enabled: true,
        autoSync: true,
        syncV2Enabled: true,
      ),
    );
    addTearDown(provider.dispose);

    await tester.pumpWidget(
      ChangeNotifierProvider<AppProvider>.value(
        value: provider,
        child: _app(
          DesktopShell(
            reminderLoader: () async => const <Note>[],
            reminderNotifier: (_) async {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 模拟后台自动同步触发（前台恢复 -> foreground 触发 _handleAutoSync）。
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(provider.syncCalls, 1);
    expect(tester.takeException(), isNull);

    // 推进远超指数退避基础间隔（10s/20s/40s）的时间：不得发生 retry 自动重试。
    await tester.pump(const Duration(seconds: 35));
    await tester.pump();
    await tester.pump(const Duration(seconds: 30));
    await tester.pump();
    expect(provider.syncCalls, 1, reason: 'SetupRequired 已静默跳过，不应触发退避重试');
    expect(tester.takeException(), isNull);

    // 模拟用户在设置页完成手动 V2 绑定：同一 provider 的手动同步立即恢复正常。
    // （注：调度器 clock 为真实 DateTime.now()，fake_async 下不推进 2 分钟前台宽限，
    // 因此绑定后的恢复通过手动 syncNow 验证，调度器 localChange/foreground 机制
    // 由 webdav_auto_sync_scheduler_test.dart 覆盖。）
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();

    await tester.pumpWidget(_app(const Scaffold(body: SizedBox.expand())));
    await tester.pumpAndSettle();
    final pageContext = tester.element(find.byType(Scaffold));
    provider.throwSetup = false;
    final syncingStates = <bool>[];
    final actions = DesktopShellActions(
      context: pageContext,
      provider: provider,
      workspace: DesktopWorkspaceController(),
      tagIndex: DesktopTagIndexController(
        fetchVisibleNotes: () async => const <Note>[],
      ),
      search: DesktopSearchController(),
      flushEditor: () async {},
      onSelectNote: (_) async {},
      onNoteDeleted: (_) async {},
      onOpenRoute: (_) {},
    );
    await actions.syncNow(setSyncing: syncingStates.add);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));

    expect(provider.syncCalls, 2);
    expect(syncingStates, <bool>[true, false]);
    expect(find.textContaining('WebDAV 同步完成'), findsWidgets);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 6));
  });
}
