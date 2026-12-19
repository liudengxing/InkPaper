// 首页标题下的排序与筛选弹层，统一为纸本目录。

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/config/app_config.dart';
import 'package:inkpaper/models/note_media_filter.dart';
import 'package:inkpaper/models/note_model.dart';
import 'package:inkpaper/models/sort_order.dart';
import 'package:inkpaper/providers/app_provider.dart';
import 'package:inkpaper/screens/home_screen.dart';
import 'package:inkpaper/widgets/settings_icons.dart';
import 'package:inkpaper/widgets/settings_kit.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FeedOptionsProvider extends AppProvider {
  _FeedOptionsProvider()
      : super(
          initialFeed: [
            Note(
              id: 'n1',
              content: '一条普通笔记',
              createdAt: DateTime(2026, 12, 1, 10),
              updatedAt: DateTime(2026, 12, 1, 10),
            ),
          ],
        );

  SortOrder _sort = SortOrder.newest;
  NoteMediaFilter _filter = NoteMediaFilter.all;
  final sortRequests = <SortOrder>[];
  final filterRequests = <NoteMediaFilter>[];

  @override
  bool get isInitialized => true;

  @override
  SortOrder get sortOrder => _sort;

  @override
  NoteMediaFilter get mediaFilter => _filter;

  @override
  Future<void> setSortOrder(SortOrder sortOrder) async {
    sortRequests.add(sortOrder);
    _sort = sortOrder;
    notifyListeners();
  }

  @override
  Future<void> setMediaFilter(NoteMediaFilter filter) async {
    filterRequests.add(filter);
    _filter = filter;
    notifyListeners();
  }

  @override
  Future<void> refreshLoadedNotesWindow() async {}

  @override
  Future<void> loadMoreNotes() async {}

  @override
  Future<List<Note>> loadNotesOnThisDay({
    DateTime? today,
    bool forceRefresh = false,
  }) async =>
      <Note>[];
}

Future<_FeedOptionsProvider> _pumpHome(WidgetTester tester) async {
  tester.view.physicalSize = const Size(1000, 2000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  debugResetShortcutPillsRevealed();

  final provider = _FeedOptionsProvider();
  addTearDown(provider.dispose);
  await tester.pumpWidget(
    ChangeNotifierProvider<AppProvider>.value(
      value: provider,
      child: const MaterialApp(home: HomeScreen()),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
  return provider;
}

Future<void> _openOptions(WidgetTester tester) async {
  await tester.tap(find.byKey(const ValueKey('home_title')));
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
}

Future<void> _settleDialog(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 350));
  await tester.pump(const Duration(milliseconds: 100));
}

Future<void> _tearDown(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(seconds: 10));
}

bool _isSelected(WidgetTester tester, String label) {
  // 筛选生效后首页标题也可能叫「有图片」，菜单行在 Overlay 里排在最后。
  final text = tester.widget<Text>(find.text(label).last);
  final context = tester.element(find.text(label).last);
  return text.style?.color == SettingsPalette.accent(context);
}

int _selectedCheckCount(WidgetTester tester) => tester
    .widgetList<SettingsIcon>(find.byType(SettingsIcon))
    .where((icon) => icon.glyph == SettingsGlyph.check)
    .length;

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({
      AppConfig.prefKeyFirstLaunch: false,
    });
  });

  testWidgets('首页标题展开贴在标题下方的紧凑小菜单，而不是整张 Dialog', (tester) async {
    await _pumpHome(tester);
    await _openOptions(tester);

    expect(find.byType(SettingsDialog), findsNothing);
    expect(find.byType(SettingsChoiceRow), findsNothing);
    expect(find.text('排序与筛选'), findsNothing);
    expect(find.text('排序方式'), findsOneWidget);
    expect(find.text('筛选'), findsOneWidget);
    for (final label in [
      '创建时间：从新到旧',
      '创建时间：从旧到新',
      '编辑时间：从新到旧',
      '编辑时间：从旧到新',
      '全部笔记',
      '有图片',
      '有视频',
    ]) {
      expect(find.text(label), findsOneWidget);
    }
    expect(_isSelected(tester, '创建时间：从新到旧'), isTrue);
    expect(_isSelected(tester, '全部笔记'), isTrue);
    expect(_isSelected(tester, '编辑时间：从旧到新'), isFalse);
    expect(_selectedCheckCount(tester), 2);
    expect(
      tester
          .widget<Container>(
            find.byKey(const ValueKey('home-feed-row-newest')),
          )
          .decoration,
      isNull,
    );
    expect(find.byIcon(Icons.check_rounded), findsNothing);

    final titleRect = tester.getRect(find.byKey(const ValueKey('home_title')));
    final menuFirstRect = tester.getRect(find.text('排序方式'));
    expect(menuFirstRect.top, greaterThan(titleRect.bottom));
    expect(menuFirstRect.left, greaterThanOrEqualTo(titleRect.left));

    await tester.tapAt(const Offset(500, 1800));
    await _settleDialog(tester);
    expect(find.text('排序方式'), findsNothing);
    await _tearDown(tester);
  });

  testWidgets('点选排序或媒体筛选后立即生效并收起弹窗', (tester) async {
    final provider = await _pumpHome(tester);
    await _openOptions(tester);

    await tester.tap(find.text('编辑时间：从旧到新'));
    await _settleDialog(tester);
    expect(find.text('排序方式'), findsNothing);
    expect(provider.sortRequests, [SortOrder.updatedOldest]);

    await _openOptions(tester);
    expect(_isSelected(tester, '编辑时间：从旧到新'), isTrue);
    expect(_isSelected(tester, '全部笔记'), isTrue);
    expect(_isSelected(tester, '创建时间：从新到旧'), isFalse);
    expect(_selectedCheckCount(tester), 2);
    expect(
      tester
          .widget<Container>(
            find.byKey(const ValueKey('home-feed-row-updatedOldest')),
          )
          .decoration,
      isNull,
    );
    await tester.tap(find.text('有图片'));
    await _settleDialog(tester);
    expect(find.text('排序方式'), findsNothing);
    expect(provider.filterRequests, [NoteMediaFilter.images]);

    await _openOptions(tester);
    expect(_isSelected(tester, '编辑时间：从旧到新'), isTrue);
    expect(_isSelected(tester, '有图片'), isTrue);
    expect(_selectedCheckCount(tester), 2);
    await _tearDown(tester);
  });
}
