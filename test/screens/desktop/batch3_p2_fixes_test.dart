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
import 'package:inkpaper/screens/desktop/desktop_editor_pane.dart';
import 'package:inkpaper/screens/desktop/desktop_shell.dart';
import 'package:inkpaper/screens/desktop/shell/desktop_nav_connector.dart';
import 'package:inkpaper/screens/desktop/state/desktop_workspace_controller.dart';
import 'package:inkpaper/services/database_service.dart';
import 'package:inkpaper/services/note_search_pager.dart';
import 'package:provider/provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

Note _note(String id, String content, {DateTime? reminderTime}) {
  final date = DateTime(2026, 12, 20, 10);
  return Note(
    id: id,
    content: content,
    tags: const <String>[],
    createdAt: date,
    updatedAt: date,
    reminderTime: reminderTime,
  );
}

class _P2FakeProvider extends AppProvider {
  _P2FakeProvider([List<Note>? notes]) : _items = notes ?? [_note('n1', 'abc')];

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
  Future<List<Note>> getAllVisibleNotes() async => List<Note>.of(_items);

  @override
  Future<List<Note>> loadAllNotesSnapshot() async => List<Note>.of(_items);

  @override
  Set<String> getAllTags() => const <String>{};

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
    theme: ThemeData(
      useMaterial3: true,
      colorSchemeSeed: const Color(0xFF2C9678),
    ),
    home: Scaffold(body: child),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('P2-1 选笔记不触发全壳重建', () {
    testWidgets('workspace.selectNote 通知后壳层 Selector 与 ShellBody 不重建',
        (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final note = _note('n1', '正文内容');
      final provider = _P2FakeProvider([note]);
      addTearDown(provider.dispose);

      await tester.pumpWidget(
        ChangeNotifierProvider<AppProvider>.value(
          value: provider,
          child: _app(const DesktopShell()),
        ),
      );
      await tester.pumpAndSettle();

      final shellChildBefore = tester.widget<CallbackShortcuts>(
        find.byType(CallbackShortcuts).first,
      );
      final navConnectorBefore = tester.widget<DesktopNavConnector>(
        find.byType(DesktopNavConnector),
      );

      final bodyContext = tester.element(find.byType(DesktopNavConnector));
      bodyContext.read<DesktopWorkspaceController>().selectNote(note);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      final shellChildAfter = tester.widget<CallbackShortcuts>(
        find.byType(CallbackShortcuts).first,
      );
      final navConnectorAfter = tester.widget<DesktopNavConnector>(
        find.byType(DesktopNavConnector),
      );

      expect(
        identical(shellChildBefore, shellChildAfter),
        isTrue,
        reason: 'DesktopShell 内层 CallbackShortcuts 未重建，说明壳 State 未 setState',
      );
      expect(
        identical(navConnectorBefore, navConnectorAfter),
        isTrue,
        reason: 'DesktopShellBody 未因 selectNote 重建，NavConnector 实例保持不变',
      );
      expect(tester.takeException(), isNull);
    });
  });

  group('P2-2 顶部面包屑去重与标签行精简', () {
    testWidgets('非草稿顶栏仅显示全部笔记（不重复正文首行标题），字数统计实时刷新且标签行不含字数', (tester) async {
      final provider = _P2FakeProvider([_note('n1', 'abc')]);
      addTearDown(provider.dispose);

      await tester.pumpWidget(
        ChangeNotifierProvider<AppProvider>.value(
          value: provider,
          child: _app(
            DesktopEditorPane(
              note: _note('n1', 'abc'),
              onCreated: (_) {},
              onDeleted: (_) {},
              onCancelDraft: () {},
              onTagTap: (_) {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('全部笔记'), findsOneWidget);
      expect(
        find.byWidgetPredicate((w) => w is Text && w.data == 'abc'),
        findsNothing,
      );
      expect(find.textContaining('字 · 创建'), findsNothing);
      expect(find.textContaining('创建 '), findsOneWidget);

      await tester.enterText(find.byType(TextField).first, '实时首行标题\n正文内容');
      await tester.pump(); // 仅一帧，不推进防抖落盘

      expect(find.text('全部笔记'), findsOneWidget);
      expect(
        find.byWidgetPredicate((w) => w is Text && w.data == '实时首行标题'),
        findsNothing,
      );
      expect(find.textContaining('字 · 创建'), findsNothing);

      // 卸载并推进防抖时间，清理后台保存定时器。
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 5));
    });
  });

  group('P2-3 提醒窄查询与去重键', () {
    final now = DateTime(2026, 12, 24, 12);

    test('selectDueDesktopReminders 过滤未到点提醒与已触发键，覆盖老笔记提醒', () {
      final r1 = _note(
        'r1',
        '两小时前提醒',
        reminderTime: now.subtract(const Duration(hours: 2)),
      );
      final oldOverdue = _note(
        'old',
        '25小时前旧提醒',
        reminderTime: now.subtract(const Duration(hours: 25)),
      );
      final future = _note(
        'fut',
        '未来提醒',
        reminderTime: now.add(const Duration(minutes: 5)),
      );
      final plain = _note('plain', '无提醒笔记');

      final triggered = <String>{desktopReminderDedupKey(r1, r1.reminderTime!)};
      final due = selectDueDesktopReminders(
        <Note>[r1, oldOverdue, future, plain],
        now,
        triggered,
      );

      expect(due.map((n) => n.id).toList(), <String>['old']);

      final dueFresh = selectDueDesktopReminders(<Note>[r1], now, <String>{});
      expect(dueFresh.single.id, 'r1');
    });

    test('去重键为 id|iso8601：同一笔记改期后可再次触发', () {
      final t1 = DateTime(2026, 12, 24, 10);
      final t2 = DateTime(2026, 12, 24, 15);
      final note = _note('r1', '改期提醒', reminderTime: t1);
      expect(
        desktopReminderDedupKey(note, t1),
        'r1|${t1.toIso8601String()}',
      );
      final keys = <String>{desktopReminderDedupKey(note, t1)};

      final afterReschedule = selectDueDesktopReminders(
        <Note>[note.copyWith(reminderTime: t2)],
        t2,
        keys,
      );
      expect(afterReschedule.length, 1);
      expect(
        desktopReminderDedupKey(note, t1),
        isNot(desktopReminderDedupKey(note, t2)),
      );
    });

    test('getNotesWithReminders 的 SQL 条件只取 reminder_time 非空的活跃笔记', () async {
      sqfliteFfiInit();
      final factory = databaseFactoryFfi;
      final db = await factory.openDatabase(
        inMemoryDatabasePath,
        options: OpenDatabaseOptions(
          version: DatabaseService.schemaVersion,
          singleInstance: false,
          onCreate: (db, version) => DatabaseService.createSchema(db),
        ),
      );
      addTearDown(db.close);

      await db.insert(
        'notes',
        _note(
          'has-remind',
          '有提醒',
          reminderTime: DateTime(2026, 12, 24, 12),
        ).toMap(),
      );
      await db.insert('notes', _note('no-remind', '无提醒').toMap());
      final deleted = Note(
        id: 'deleted-remind',
        content: '已删有提醒',
        createdAt: DateTime(2026, 12, 20),
        updatedAt: DateTime(2026, 12, 20),
        reminderTime: DateTime(2026, 12, 24, 12),
        rowStatus: 'DELETED',
      );
      await db.insert('notes', deleted.toMap());

      final maps = await db.query(
        DatabaseService.viewActiveNotes,
        where: 'reminder_time IS NOT NULL',
        orderBy: 'reminder_time ASC',
      );
      final notes = maps.map(Note.fromMap).toList();
      expect(notes.map((n) => n.id).toList(), <String>['has-remind']);
    });

    testWidgets('DesktopShell 轮询走注入 loader 并按 id|iso8601 去重', (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      var loaderCalls = 0;
      final dispatched = <String>[];
      final dueTime = DateTime.now().subtract(const Duration(minutes: 1));
      var loaderItems = <Note>[
        _note('r1', '到点提醒', reminderTime: dueTime),
        _note(
          'old',
          '两天前旧提醒',
          reminderTime: DateTime.now().subtract(const Duration(hours: 30)),
        ),
      ];
      final provider = _P2FakeProvider([
        _note(
          'provider-only',
          'provider 里的到点提醒',
          reminderTime: DateTime.now().subtract(const Duration(minutes: 1)),
        ),
      ]);
      addTearDown(provider.dispose);

      await tester.pumpWidget(
        ChangeNotifierProvider<AppProvider>.value(
          value: provider,
          child: _app(
            DesktopShell(
              reminderLoader: () async {
                loaderCalls++;
                return List<Note>.of(loaderItems);
              },
              reminderNotifier: (note) async {
                dispatched.add(note.id);
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // bootstrap 已执行首轮检查：只派发 loader 里的提醒，不读 provider.notes。
      expect(dispatched, unorderedEquals(<String>['r1', 'old']));
      expect(loaderCalls, greaterThanOrEqualTo(1));
      final firstCalls = loaderCalls;

      await tester.pump(const Duration(seconds: 31));
      await tester.pump();
      expect(loaderCalls, greaterThan(firstCalls));
      expect(dispatched.length, 2, reason: '同一 id|iso8601 不重复派发');

      // 改期产生新的 reminderTime ISO8601 -> 新去重键可再次触发。
      loaderItems = <Note>[
        _note(
          'r1',
          '改期后的提醒',
          reminderTime: DateTime.now().subtract(const Duration(seconds: 30)),
        ),
      ];
      await tester.pump(const Duration(seconds: 31));
      await tester.pump();
      expect(dispatched.where((id) => id == 'r1').length, 2);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    });
  });
}
