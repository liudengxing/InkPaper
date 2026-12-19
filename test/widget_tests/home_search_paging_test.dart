// OPT-05 首页搜索分页：首批、自动补页、换词防串台、续页失败重试。

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/config/app_config.dart';
import 'package:inkpaper/models/note_model.dart';
import 'package:inkpaper/providers/app_provider.dart';
import 'package:inkpaper/screens/home_screen.dart';
import 'package:inkpaper/services/note_search_pager.dart';
import 'package:inkpaper/widgets/search_notebook_illustration.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

Note _note(String id, String content) {
  final date = DateTime(2026, 11, 1, 10);
  return Note(
    id: id,
    content: content,
    createdAt: date,
    updatedAt: date,
  );
}

/// 一页结果的简写：游标按 id 递增编，测试只关心「有没有拿到新一页」。
NoteSearchPage _page(
  List<Note> notes, {
  required bool hasMore,
  String? cursor,
}) =>
    NoteSearchPage(
      notes: notes,
      hasMore: hasMore,
      nextCreatedAt: hasMore ? '2026-11-01T10:00:00.000' : null,
      nextId: hasMore ? cursor : null,
    );

class _SearchCall {
  const _SearchCall(this.query, this.afterId, this.limit);

  final String query;
  final String? afterId;
  final int limit;
}

/// 只接管 `searchNotesPage` 的 provider：首页其余数据都按空信息流处理。
class _SearchProvider extends AppProvider {
  _SearchProvider(this.handler);

  final Future<NoteSearchPage> Function(
    String query,
    String? afterCreatedAt,
    String? afterId,
    int limit,
  ) handler;

  final List<_SearchCall> calls = <_SearchCall>[];

  @override
  bool get isInitialized => true;

  @override
  List<Note> get notes => <Note>[];

  @override
  int get loadedNotesCount => 0;

  @override
  int get totalNotesCount => 0;

  @override
  bool get hasMoreData => false;

  @override
  Future<NoteSearchPage> searchNotesPage(
    String query, {
    String? afterCreatedAt,
    String? afterId,
    int limit = AppProvider.searchPageSize,
  }) {
    calls.add(_SearchCall(query, afterId, limit));
    return handler(query, afterCreatedAt, afterId, limit);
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

Future<void> _pumpHome(WidgetTester tester, AppProvider provider) async {
  await tester.pumpWidget(
    ChangeNotifierProvider<AppProvider>.value(
      value: provider,
      child: const MaterialApp(home: HomeScreen()),
    ),
  );
  await tester.pumpAndSettle();
}

/// 有「还有下一页」时列表尾部挂的是无限转圈，pumpAndSettle 会一直等不到静止，
/// 所以这里按帧推进：防抖 → 首批落地 → 自动补页那一帧。
Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 50));
  await tester.pump(const Duration(milliseconds: 50));
}

Future<void> _search(WidgetTester tester, String text) async {
  await tester.tap(find.byTooltip('搜索').first);
  await tester.pumpAndSettle();
  await tester.enterText(find.byType(TextField).first, text);
  // 跳过 240ms 防抖
  await tester.pump(const Duration(milliseconds: 300));
  await _settle(tester);
}

Future<void> _tearDown(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(seconds: 10));
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({
      AppConfig.prefKeyFirstLaunch: false,
    });
  });

  testWidgets('首批结果撑不满一屏时自动补页，结果不重复', (tester) async {
    final provider =
        _SearchProvider((query, afterCreatedAt, afterId, limit) async {
      if (afterId == null) {
        return _page(
          <Note>[_note('a', '工作 第一条'), _note('b', '工作 第二条')],
          hasMore: true,
          cursor: 'b',
        );
      }
      return _page(<Note>[_note('c', '工作 第三条')], hasMore: false);
    });
    addTearDown(provider.dispose);

    await _pumpHome(tester, provider);
    await _search(tester, '工作');

    // 第二次续页要接着首批最后一条已消费的行
    expect(provider.calls.map((call) => call.afterId), <String?>[null, 'b']);
    expect(find.text('工作 第一条', findRichText: true), findsOneWidget);
    expect(find.text('工作 第三条', findRichText: true), findsOneWidget);
    // 已加载全部：结果多于 10 条才挂尾巴，这里 3 条不显示
    expect(find.textContaining('已加载全部'), findsNothing);

    await _tearDown(tester);
  });

  testWidgets('换词后旧请求晚到也不会覆盖新结果', (tester) async {
    final pending = <String, Completer<NoteSearchPage>>{};
    final provider = _SearchProvider((query, afterCreatedAt, afterId, limit) {
      final completer = Completer<NoteSearchPage>();
      pending['$query|$afterId'] = completer;
      return completer.future;
    });
    addTearDown(provider.dispose);

    await _pumpHome(tester, provider);

    await tester.tap(find.byTooltip('搜索').first);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, '旧');
    await tester.pump(const Duration(milliseconds: 300));

    await tester.enterText(find.byType(TextField).first, '新');
    await tester.pump(const Duration(milliseconds: 300));

    // 新词先回来
    pending['新|null']!.complete(
      _page(<Note>[_note('new', '新词结果')], hasMore: false),
    );
    await tester.pumpAndSettle();
    expect(find.text('新词结果', findRichText: true), findsOneWidget);

    // 旧词晚到，必须被丢弃
    pending['旧|null']!.complete(
      _page(<Note>[_note('old', '旧词结果')], hasMore: false),
    );
    await tester.pumpAndSettle();
    expect(find.text('旧词结果', findRichText: true), findsNothing);
    expect(find.text('新词结果', findRichText: true), findsOneWidget);

    await _tearDown(tester);
  });

  testWidgets('零命中时显示空态，也不会去续页', (tester) async {
    final provider = _SearchProvider(
      (query, afterCreatedAt, afterId, limit) async => NoteSearchPage.empty,
    );
    addTearDown(provider.dispose);

    await _pumpHome(tester, provider);
    await _search(tester, '找不到的词');

    expect(provider.calls.map((call) => call.afterId), <String?>[null]);
    expect(find.textContaining('没有找到相关笔记'), findsWidgets);
    expect(find.byType(CircularProgressIndicator), findsNothing);

    await _tearDown(tester);
  });

  testWidgets('清空搜索框后不再保留旧结果，也不会继续续页', (tester) async {
    final provider = _SearchProvider(
      (query, afterCreatedAt, afterId, limit) async => _page(
        <Note>[_note('only', '工作 唯一结果')],
        hasMore: true,
        cursor: 'only',
      ),
    );
    addTearDown(provider.dispose);

    await _pumpHome(tester, provider);
    await _search(tester, '工作');

    expect(find.text('工作 唯一结果', findRichText: true), findsOneWidget);
    final callsBeforeClear = provider.calls.length;

    await tester.enterText(find.byType(TextField).first, '');
    await tester.pump(const Duration(milliseconds: 300));
    await _settle(tester);

    expect(find.text('工作 唯一结果', findRichText: true), findsNothing);
    expect(provider.calls.length, callsBeforeClear);

    await _tearDown(tester);
  });

  testWidgets('空输入搜索是搜索引导，不再显示“还没有笔记”', (tester) async {
    final provider = _SearchProvider(
      (query, afterCreatedAt, afterId, limit) async =>
          _page(const <Note>[], hasMore: false),
    );
    addTearDown(provider.dispose);

    await _pumpHome(tester, provider);
    await tester.tap(find.byTooltip('搜索').first);
    await tester.pumpAndSettle();

    expect(find.text('搜索你的笔记'), findsOneWidget);
    expect(find.text('输入关键词或标签，找回写下过的想法'), findsOneWidget);
    expect(find.byType(SearchNotebookIllustration), findsOneWidget);
    expect(find.text('还没有笔记'), findsNothing);
    expect(find.byIcon(Icons.note_add_rounded), findsNothing);
    expect(provider.calls, isEmpty);

    await tester.enterText(find.byType(TextField).first, '工作');
    await tester.pump(const Duration(milliseconds: 300));
    await _settle(tester);

    expect(find.text('没有找到相关笔记'), findsOneWidget);
    expect(find.text('“工作”'), findsOneWidget);
    expect(find.text('还没有笔记'), findsNothing);
    expect(find.byType(SearchNotebookIllustration), findsOneWidget);

    await tester.enterText(find.byType(TextField).first, '');
    await tester.pump(const Duration(milliseconds: 300));
    await _settle(tester);
    expect(find.text('搜索你的笔记'), findsOneWidget);
    expect(find.text('没有找到相关笔记'), findsNothing);

    await _tearDown(tester);
  });

  testWidgets('续页失败时保留已加载结果并给出重试，重试成功后接着加载', (tester) async {
    var failNext = true;
    final provider =
        _SearchProvider((query, afterCreatedAt, afterId, limit) async {
      if (afterId == null) {
        return _page(
          <Note>[_note('a', '工作 第一条'), _note('b', '工作 第二条')],
          hasMore: true,
          cursor: 'b',
        );
      }
      if (failNext) {
        failNext = false;
        throw StateError('模拟续页失败');
      }
      return _page(<Note>[_note('c', '工作 第三条')], hasMore: false);
    });
    addTearDown(provider.dispose);

    await _pumpHome(tester, provider);
    await _search(tester, '工作');

    // 失败后不清结果、也不显示「已加载全部」，而是给重试入口
    expect(find.text('工作 第一条', findRichText: true), findsOneWidget);
    expect(find.text('工作 第二条', findRichText: true), findsOneWidget);
    expect(find.textContaining('已加载全部'), findsNothing);
    final retryButton = find.widgetWithText(TextButton, '重试');
    expect(retryButton, findsOneWidget);
    // 失败态不会自己反复重试
    final callsAfterFailure = provider.calls.length;

    await tester.tap(retryButton);
    await _settle(tester);

    expect(provider.calls.length, callsAfterFailure + 1);
    expect(find.text('工作 第三条', findRichText: true), findsOneWidget);
    expect(find.widgetWithText(TextButton, '重试'), findsNothing);

    await _tearDown(tester);
  });

  testWidgets('换词之后旧的续页晚到，不会把旧结果追到新结果后面', (tester) async {
    final pending = <String, Completer<NoteSearchPage>>{};
    final provider = _SearchProvider((query, afterCreatedAt, afterId, limit) {
      final key = '$query|$afterId';
      final completer = Completer<NoteSearchPage>();
      pending[key] = completer;
      return completer.future;
    });
    addTearDown(provider.dispose);

    await _pumpHome(tester, provider);

    await tester.tap(find.byTooltip('搜索').first);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, '工作');
    await tester.pump(const Duration(milliseconds: 300));

    // 首批还挂着「还有下一页」，页面会自己发起补页请求
    pending['工作|null']!.complete(
      _page(<Note>[_note('a', '工作 第一条')], hasMore: true, cursor: 'a'),
    );
    await _settle(tester);
    expect(pending.containsKey('工作|a'), isTrue);
    expect(find.text('已显示 1 条结果'), findsOneWidget);

    await tester.enterText(find.byType(TextField).first, '灵感');
    await tester.pump(const Duration(milliseconds: 300));
    pending['灵感|null']!.complete(
      _page(<Note>[_note('x', '灵感 结果')], hasMore: false),
    );
    await _settle(tester);
    expect(find.text('灵感 结果', findRichText: true), findsOneWidget);
    expect(find.text('找到 1 条结果'), findsOneWidget);

    // 旧续页这时候才回来
    pending['工作|a']!.complete(
      _page(<Note>[_note('b', '工作 第二条')], hasMore: false),
    );
    await _settle(tester);

    expect(find.text('工作 第二条', findRichText: true), findsNothing);
    expect(find.text('灵感 结果', findRichText: true), findsOneWidget);

    await _tearDown(tester);
  });
}
