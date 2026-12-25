// 首页下拉快捷区与拆卡入口。

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:inkpaper/config/app_config.dart';
import 'package:inkpaper/models/note_media_filter.dart';
import 'package:inkpaper/models/note_model.dart';
import 'package:inkpaper/providers/app_provider.dart';
import 'package:inkpaper/routes/app_router.dart';
import 'package:inkpaper/screens/home_screen.dart';
import 'package:inkpaper/services/database_service.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

Note _note(String id, String content) {
  final date = DateTime(2026, 11, 1, 10);
  return Note(id: id, content: content, createdAt: date, updatedAt: date);
}

/// 首页其余部分都按「已初始化、有几条笔记」处理，只记录刷新次数。
class _PillProvider extends AppProvider {
  _PillProvider({DatabaseService? database})
      : super(
          initialFeed: <Note>[_note('n1', '一条笔记')],
          databaseService: database,
        );

  int refreshCalls = 0;
  NoteMediaFilter _localMediaFilter = NoteMediaFilter.all;

  @override
  NoteMediaFilter get mediaFilter => _localMediaFilter;

  @override
  bool get isMediaFilterActive => _localMediaFilter != NoteMediaFilter.all;

  /// 测试不接 sqflite 平台通道：媒体筛选只更新本地状态，不触发真实查库，
  /// 否则 `getNotesByMedia` 会一直等待平台响应导致整个测试文件挂起。
  @override
  Future<void> setMediaFilter(NoteMediaFilter filter) async {
    if (_localMediaFilter == filter) {
      return;
    }
    _localMediaFilter = filter;
    notifyListeners();
  }

  @override
  bool get isInitialized => true;

  @override
  Future<void> refreshLoadedNotesWindow() async {
    refreshCalls++;
  }

  @override
  Future<void> loadMoreNotes() async {}

  @override
  Future<List<Note>> loadNotesOnThisDay({
    DateTime? today,
    bool forceRefresh = false,
  }) async =>
      <Note>[];
}

class _CardSourceDatabase implements DatabaseService {
  @override
  Future<List<Map<String, dynamic>>> noteRowsAfter({
    required int limit,
    String? afterCreatedAt,
    String? afterId,
  }) async =>
      [_note('card-source', '来源笔记正文').toMap()];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<_PillProvider> _pumpHome(
  WidgetTester tester, {
  Size size = const Size(1200, 2200),
  double textScale = 1,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  debugResetShortcutPillsRevealed();

  final provider = _PillProvider();
  await tester.pumpWidget(
    ChangeNotifierProvider<AppProvider>.value(
      value: provider,
      child: MediaQuery(
        data: MediaQueryData(
          size: size,
          textScaler: TextScaler.linear(textScale),
        ),
        child: const MaterialApp(home: HomeScreen()),
      ),
    ),
  );
  // 首页有常驻动画（欢迎卡淡入、玻璃层），`pumpAndSettle` 等不到静止，
  // 这里固定推几帧把首屏铺开。
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
  return provider;
}

/// 第一层下拉：拖过快捷区高度就松手，入口留在列表顶部。
///
/// 一行时快捷区高 60，两行时 108；再往下 110 才开始累计刷新进度，
/// 所以取值落在 [快捷区高度, 快捷区高度 + 110) 之间就不会顺手触发刷新。
Future<void> _revealPills(WidgetTester tester, {double distance = 100}) async {
  await tester.drag(find.byType(ListView).first, Offset(0, distance));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}

/// 首页有个 10 秒后刷新通知的定时器，测试结束前要先把它推过去，
/// 否则框架会报「A Timer is still pending」。
Future<void> _tearDown(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(seconds: 10));
}

double _topOf(WidgetTester tester, String label) =>
    tester.getTopLeft(find.text(label)).dy;

double _leftOf(WidgetTester tester, String label) =>
    tester.getTopLeft(find.text(label)).dx;

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({
      AppConfig.prefKeyFirstLaunch: false,
    });
  });

  testWidgets('首页只给 InkPaper 品牌名使用思源宋体', (tester) async {
    final provider = await _pumpHome(tester, size: const Size(360, 800));
    expect(
      tester.widget<Text>(find.text('InkPaper')).style?.fontFamily,
      'InkPaperBrand',
    );
    expect(tester.widget<Text>(find.text('InkPaper')).style?.fontSize, 20);
    await provider.setMediaFilter(NoteMediaFilter.images);
    await tester.pump();
    expect(tester.widget<Text>(find.text('有图片')).style?.fontFamily, isNull);
    await _tearDown(tester);
  });

  testWidgets('CARD-PILL-01 首页下拉只保留洞察、漫步和回顾', (tester) async {
    await _pumpHome(tester);
    await _revealPills(tester);

    for (final label in <String>['AI 洞察', '随机漫步', '随机回顾']) {
      expect(find.text(label), findsOneWidget, reason: '缺少入口 $label');
    }
    expect(find.text('拆成卡片'), findsNothing);

    // 宽屏一行：三个入口同高，横向依次向右。
    final rowTop = _topOf(tester, 'AI 洞察');
    for (final label in <String>['随机漫步', '随机回顾']) {
      expect(
        _topOf(tester, label),
        closeTo(rowTop, 0.5),
        reason: '$label 应该和 AI 洞察在同一行',
      );
    }
    expect(_leftOf(tester, 'AI 洞察'), lessThan(_leftOf(tester, '随机漫步')));
    expect(_leftOf(tester, '随机漫步'), lessThan(_leftOf(tester, '随机回顾')));

    await _tearDown(tester);
  });

  testWidgets('CARD-PILL-02 窄屏仍可找到三个首页入口', (tester) async {
    await _pumpHome(tester, size: const Size(360, 1600));
    await _revealPills(tester, distance: 150);

    for (final label in ['AI 洞察', '随机漫步', '随机回顾']) {
      expect(find.text(label), findsOneWidget);
    }
    expect(find.text('拆成卡片'), findsNothing);

    await _tearDown(tester);
  });

  testWidgets('CARD-PILL-03 大字体同样折成两行', (tester) async {
    // 430 宽下把字体放大到 2 倍：文案变宽，一行同样放不下。
    await _pumpHome(tester, size: const Size(430, 1600), textScale: 2);
    await _revealPills(tester, distance: 150);

    expect(find.text('拆成卡片'), findsNothing);
    expect(_topOf(tester, '随机回顾'), greaterThan(_topOf(tester, 'AI 洞察') + 20));

    await _tearDown(tester);
  });

  testWidgets('CARD-PILL-04 第二段下拉能刷新，提示落在快捷区下面', (tester) async {
    // 一次手势连过两层：先露出快捷区，再拉出刷新提示。
    final provider =
        await _pumpHome(tester, size: const Size(430, 1600), textScale: 2);

    await tester.drag(find.byType(ListView).first, const Offset(0, 260));
    await tester.pump();

    expect(find.text('松开刷新'), findsOneWidget);

    // 两行模式下快捷区更高，刷新提示必须让开它，不能压在入口上。
    final pillsBottom = tester.getBottomLeft(find.text('随机回顾')).dy;
    final hintTop = tester.getTopLeft(find.text('松开刷新')).dy;
    expect(hintTop, greaterThan(pillsBottom), reason: '刷新提示要让开已经展开的快捷入口');

    await tester.pump();
    await tester.pump(const Duration(milliseconds: 800));
    expect(provider.refreshCalls, 1);

    await _tearDown(tester);
  });

  testWidgets('设置中从实验室选材并用配置的 AI 生成草稿', (tester) async {
    const storage =
        MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(storage, (call) async {
      final args = call.arguments as Map<Object?, Object?>;
      return args['key'] == 'ai_api_key' ? 'test-key' : null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(storage, null));
    SharedPreferences.setMockInitialValues({
      AppConfig.prefKeyFirstLaunch: false,
      AppConfig.prefKeyAppConfig: jsonEncode({
        'aiEnabled': true,
        'aiApiUrl': 'https://example.test/v1',
        'aiModel': 'test-model',
      }),
    });
    tester.view.physicalSize = const Size(430, 1400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    debugResetShortcutPillsRevealed();
    final provider = _PillProvider(database: _CardSourceDatabase());
    final router = AppRouter(provider).router;
    addTearDown(provider.dispose);
    addTearDown(router.dispose);
    final calls = <http.Request>[];

    await http.runWithClient(
      () async {
        await tester.pumpWidget(
          ChangeNotifierProvider<AppProvider>.value(
            value: provider,
            child: MaterialApp.router(routerConfig: router),
          ),
        );
        await tester.pump(const Duration(milliseconds: 400));
        router.go('/settings');
        await tester.pumpAndSettle();
        await tester.tap(find.text('实验室'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('拆成卡片'));
        await tester.pumpAndSettle();
        await tester
            .tap(find.byKey(const ValueKey('noteCardSplitNote_card-source')));
        await tester.pumpAndSettle();
        await tester
            .tap(find.byKey(const ValueKey('noteCardSplitConfirmButton')));
        await tester.pumpAndSettle();
        expect(find.textContaining('发给已配置的 AI 服务'), findsOneWidget);
        expect(calls, isEmpty);

        await tester.tap(find.text('生成卡片草稿'));
        await tester.pumpAndSettle();

        expect(calls.single.url.path, '/v1/chat/completions');
        expect(calls.single.body, contains('来源笔记正文'));
        expect(calls.single.body, isNot(contains('一条笔记')));
        expect(find.text('生成的卡片标题'), findsOneWidget);
        expect(find.text('保存选中的 1 张'), findsOneWidget);
        await _tearDown(tester);
      },
      () => MockClient((request) async {
        calls.add(request);
        return http.Response(
          jsonEncode({
            'choices': [
              {
                'message': {
                  'content': jsonEncode({
                    'drafts': [
                      {
                        'title': '生成的卡片标题',
                        'body': '生成的卡片正文',
                        'excerpt': '来源笔记',
                      },
                    ],
                  }),
                },
                'finish_reason': 'stop',
              },
            ],
          }),
          200,
          headers: const {'content-type': 'application/json; charset=utf-8'},
        );
      }),
    );
  });

  testWidgets('问笔记只保留原图标与触达面，不加底框、不随宽度改版式', (tester) async {
    final currentSize = ValueNotifier(const Size(1200, 1300));
    addTearDown(currentSize.dispose);
    final provider = _PillProvider();
    await tester.pumpWidget(
      ChangeNotifierProvider<AppProvider>.value(
        value: provider,
        child: MaterialApp(
          home: ValueListenableBuilder<Size>(
            valueListenable: currentSize,
            builder: (context, size, child) => MediaQuery(
              data: MediaQueryData(size: size),
              child: child!,
            ),
            child: const HomeScreen(),
          ),
        ),
      ),
    );
    await tester.pump();
    final action = find.byKey(const ValueKey('home_ask_notes'));
    expect(tester.getSize(action), const Size(48, 48));
    expect(
      find.descendant(of: action, matching: find.byType(Image)),
      findsOneWidget,
    );
    expect(
      find.descendant(of: action, matching: find.text('问笔记')),
      findsNothing,
    );
    final button = tester.widget<IconButton>(action);
    expect(button.style?.backgroundColor?.resolve({}), Colors.transparent);
    expect(button.style?.side?.resolve({}), BorderSide.none);
    expect(button.highlightColor, isNot(Colors.transparent));
    expect(find.byTooltip('问笔记'), findsOneWidget);

    currentSize.value = const Size(360, 800);
    await tester.pump();
    expect(find.byTooltip('问笔记'), findsOneWidget);
    expect(tester.getSize(action), const Size(48, 48));
    await _tearDown(tester);
  });
}
