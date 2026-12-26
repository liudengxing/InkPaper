import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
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
import 'package:inkpaper/screens/desktop/desktop_style.dart';
import 'package:inkpaper/screens/desktop/desktop_tag_tree.dart';
import 'package:inkpaper/screens/desktop/shell/desktop_title_bar.dart';
import 'package:inkpaper/screens/desktop/state/desktop_workspace_controller.dart';
import 'package:inkpaper/services/note_search_pager.dart';
import 'package:provider/provider.dart';

class _P1FakeProvider extends AppProvider {
  _P1FakeProvider({this.webDavResult});

  final WebDavTransferResult? webDavResult;
  final List<Note> _items = <Note>[
    Note(
      id: 'n1',
      content: '正文 #标签甲',
      tags: const <String>['标签甲'],
      createdAt: DateTime(2026, 12, 20),
      updatedAt: DateTime(2026, 12, 20),
    ),
  ];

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
  WebDavTransferResult? get lastWebDavResult => webDavResult;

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
  Future<List<Note>> loadAllNotesSnapshot() async => List<Note>.of(_items);

  @override
  Set<String> getAllTags() => const <String>{'标签甲'};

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

Widget _app(Widget child, {Brightness brightness = Brightness.light}) {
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
      brightness: brightness,
      colorSchemeSeed: const Color(0xFF2C9678),
    ),
    home: Scaffold(body: child),
  );
}

Widget _navPanel({
  DesktopSection section = DesktopSection.all,
  DesktopWorkspaceView view = DesktopWorkspaceView.notes,
  String? activeTag = '标签甲',
}) {
  return DesktopNavPanel(
    section: section,
    view: view,
    activeTag: activeTag,
    collapsed: false,
    totalNotes: 3,
    trashCount: 0,
    conflictCount: 0,
    tagTree: [
      DesktopTagNode(name: '标签甲', path: '标签甲'),
    ],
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

bool _isItemSelected(WidgetTester tester, String label) {
  final semantics = tester.widgetList<Semantics>(
    find.ancestor(
      of: find.text(label),
      matching: find.byType(Semantics),
    ),
  );
  for (final s in semantics) {
    if (s.properties.label == label && s.properties.selected != null) {
      return s.properties.selected!;
    }
  }
  return false;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('P1-1 标题栏居中、拖动零迟滞与窄窗不溢出', () {
    Future<void> pumpBar(
      WidgetTester tester,
      double width, {
      VoidCallback? onBeginDrag,
      VoidCallback? onDoubleTapTitle,
    }) async {
      tester.view.physicalSize = Size(width, 300);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        _app(
          Align(
            alignment: Alignment.topCenter,
            child: SizedBox(
              width: width,
              child: DesktopTitleBar(
                onBeginDrag: onBeginDrag,
                onDoubleTapTitle: onDoubleTapTitle,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    testWidgets('命令框相对整条标题栏水平居中且宽度不超过 380', (tester) async {
      await pumpBar(tester, 1280);
      final barCenter = tester.getCenter(find.byType(DesktopTitleBar)).dx;
      final commandBox = find.byWidgetPredicate(
        (w) => w is SizedBox && w.height == kDesktopCommandBoxHeight,
      );
      expect(tester.getSize(commandBox).width, kDesktopCommandBoxMaxWidth);
      expect(
        tester.getCenter(commandBox).dx,
        moreOrLessEquals(barCenter, epsilon: 0.5),
      );
    });

    testWidgets('窄窗下命令框自动缩窄到 160 且不溢出', (tester) async {
      for (final width in const [420.0, 360.0, 320.0]) {
        await pumpBar(tester, width);
        expect(tester.takeException(), isNull, reason: '宽度 $width 不应溢出');
        final commandBox = find.byWidgetPredicate(
          (w) => w is SizedBox && w.height == kDesktopCommandBoxHeight,
        );
        expect(tester.getSize(commandBox).width, 160);
      }
    });

    testWidgets('鼠标按下立即触发 onBeginDrag，双击第二击不重复触发 beginDrag', (tester) async {
      var drags = 0;
      var doubleTaps = 0;
      await pumpBar(
        tester,
        1280,
        onBeginDrag: () => drags++,
        onDoubleTapTitle: () => doubleTaps++,
      );
      final barCenter = tester.getCenter(find.byType(DesktopTitleBar));
      final center = Offset(barCenter.dx - 300, barCenter.dy);

      // 命令框区域属于按钮控件，不触发窗口拖动。
      final cmdGesture = await tester.startGesture(
        barCenter,
        kind: PointerDeviceKind.mouse,
      );
      await tester.pump();
      await cmdGesture.up();
      expect(drags, 0);

      final gesture = await tester.startGesture(
        center,
        kind: PointerDeviceKind.mouse,
      );
      await tester.pump();
      expect(drags, 1, reason: '按下瞬间即触发拖动，无需移动越过 slop');
      await gesture.up();
      await tester.pump(const Duration(milliseconds: 400));

      await tester.tapAt(center);
      await tester.pump(const Duration(milliseconds: 60));
      await tester.tapAt(center);
      await tester.pump(const Duration(milliseconds: 400));

      expect(doubleTaps, 1);
      expect(drags, 2, reason: '独立拖动 1 次 + 双击首击 1 次，双击第二击被抑制');
      expect(tester.takeException(), isNull);
    });
  });

  group('P1-2 分区导航选中态不残留', () {
    testWidgets('进入随机漫步视图后全部笔记/标签不再高亮', (tester) async {
      await tester.pumpWidget(
        _app(
          _navPanel(
            view: DesktopWorkspaceView.randomWalk,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(_isItemSelected(tester, '全部笔记'), isFalse);
      expect(_isItemSelected(tester, '最近笔记'), isFalse);
      expect(_isItemSelected(tester, '置顶笔记'), isFalse);
      expect(_isItemSelected(tester, '标签甲'), isFalse);
      expect(_isItemSelected(tester, '随机漫步'), isTrue);

      await tester.pumpWidget(
        _app(
          _navPanel(
            section: DesktopSection.pinned,
            view: DesktopWorkspaceView.todo,
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(_isItemSelected(tester, '置顶笔记'), isFalse);
      expect(_isItemSelected(tester, '待办事项'), isTrue);
    });
  });

  group('P1-4 禅模式顶栏与同步状态点', () {
    testWidgets('zenMode 隐藏命令框、品牌与同步点，保留退出入口与三键', (tester) async {
      var exitCount = 0;
      await tester.pumpWidget(
        _app(
          DesktopTitleBar(
            zenMode: true,
            syncState: DesktopTitleSyncState.error,
            onExitZenMode: () => exitCount++,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('InkPaper'), findsNothing);
      expect(find.text('搜索或输入命令…'), findsNothing);
      expect(find.byTooltip('已同步'), findsNothing);
      expect(find.byTooltip('同步出错，点击重试'), findsNothing);
      expect(find.byTooltip('退出禅模式'), findsOneWidget);
      expect(find.byTooltip('最小化'), findsOneWidget);
      expect(find.byTooltip('最大化'), findsOneWidget);
      expect(find.byTooltip('关闭'), findsOneWidget);

      await tester.tap(find.text('退出禅模式'));
      await tester.pumpAndSettle();
      expect(exitCount, 1);
      expect(tester.takeException(), isNull);
    });

    testWidgets('DesktopShell 进入禅模式后标题栏 zenMode 生效，Esc 退出恢复', (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final provider = _P1FakeProvider();
      addTearDown(provider.dispose);

      await tester.pumpWidget(
        ChangeNotifierProvider<AppProvider>.value(
          value: provider,
          child: const MaterialApp(
            locale: Locale('zh'),
            supportedLocales: [Locale('zh'), Locale('en')],
            localizationsDelegates: [
              AppLocalizationsSimple.delegate,
              GlobalMaterialLocalizations.delegate,
              GlobalWidgetsLocalizations.delegate,
              GlobalCupertinoLocalizations.delegate,
            ],
            home: DesktopShell(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        tester.widget<DesktopTitleBar>(find.byType(DesktopTitleBar)).zenMode,
        isFalse,
      );

      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();

      expect(
        tester.widget<DesktopTitleBar>(find.byType(DesktopTitleBar)).zenMode,
        isTrue,
      );
      expect(find.text('退出禅模式'), findsOneWidget);
      expect(find.text('InkPaper'), findsNothing);

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(
        tester.widget<DesktopTitleBar>(find.byType(DesktopTitleBar)).zenMode,
        isFalse,
      );
      expect(find.text('InkPaper'), findsOneWidget);
    });

    testWidgets('lastWebDavResult.success == false 时标题栏显示 error 同步态',
        (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final provider = _P1FakeProvider(
        webDavResult: WebDavTransferResult(
          isBackup: true,
          success: false,
          finishedAt: DateTime(2026, 12, 24, 10),
        ),
      );
      addTearDown(provider.dispose);

      await tester.pumpWidget(
        ChangeNotifierProvider<AppProvider>.value(
          value: provider,
          child: const MaterialApp(
            locale: Locale('zh'),
            supportedLocales: [Locale('zh'), Locale('en')],
            localizationsDelegates: [
              AppLocalizationsSimple.delegate,
              GlobalMaterialLocalizations.delegate,
              GlobalWidgetsLocalizations.delegate,
              GlobalCupertinoLocalizations.delegate,
            ],
            home: DesktopShell(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        tester.widget<DesktopTitleBar>(find.byType(DesktopTitleBar)).syncState,
        DesktopTitleSyncState.error,
      );
      expect(find.byTooltip('同步出错，点击重试'), findsOneWidget);
    });
  });

  group('P1-5 导航与标题栏纸面 Token 统一', () {
    testWidgets('浅/深色下 DesktopNavPanel 与标题栏均使用 navSurface', (tester) async {
      for (final brightness in const [Brightness.light, Brightness.dark]) {
        await tester.pumpWidget(
          _app(
            Row(
              children: [
                SizedBox(width: 200, child: _navPanel()),
                const Expanded(child: DesktopTitleBar()),
              ],
            ),
            brightness: brightness,
          ),
        );
        await tester.pumpAndSettle();

        final expected = DesktopTokens.navSurface(
          tester.element(find.byType(DesktopNavPanel)),
        );
        final navMaterial = tester.widget<Material>(
          find
              .descendant(
                of: find.byType(DesktopNavPanel),
                matching: find.byType(Material),
              )
              .first,
        );
        expect(navMaterial.color, expected);
        expect(
          expected,
          brightness == Brightness.dark
              ? const Color(0xFF18181A)
              : const Color(0xFFF6F7F8),
        );

        final barContext = tester.element(find.byType(DesktopTitleBar));
        expect(DesktopTokens.navSurface(barContext), expected);
      }
    });
  });
}
