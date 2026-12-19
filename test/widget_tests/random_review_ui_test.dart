import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/l10n/app_localizations_simple.dart';
import 'package:inkpaper/models/note_model.dart';
import 'package:inkpaper/providers/app_provider.dart';
import 'package:inkpaper/screens/random_review_screen.dart';
import 'package:inkpaper/services/database_service.dart';
import 'package:inkpaper/widgets/settings_date_range_dialog.dart';
import 'package:inkpaper/widgets/settings_icons.dart';
import 'package:inkpaper/widgets/settings_kit.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// RandomReviewScreen 只读 `getNotes()`；其余数据库成员不应被这条界面路径碰到。
class _ReviewDatabase implements DatabaseService {
  _ReviewDatabase(this.notes);

  final List<Note> notes;

  @override
  Future<List<Note>> getNotes() async => notes;

  @override
  dynamic noSuchMethod(Invocation invocation) {
    throw UnimplementedError(
      'Unexpected DatabaseService call: ${invocation.memberName}',
    );
  }
}

class _ReviewProvider extends AppProvider {
  _ReviewProvider(this.samples)
      : super(
          initialFeed: samples,
          databaseService: _ReviewDatabase(samples),
        );

  final List<Note> samples;

  @override
  bool get isLoading => false;

  @override
  List<Note> get notes => samples;

  @override
  Future<List<Note>> loadNotesOnThisDay({
    DateTime? today,
    bool forceRefresh = false,
  }) async =>
      const <Note>[];
}

List<Note> _reviewSamples() {
  final now = DateTime.now();
  return [
    Note(
      id: 'review-work',
      content: '今天回看的一段工作记录，用合成内容验证布局。',
      createdAt: now.subtract(const Duration(days: 1)),
      updatedAt: now.subtract(const Duration(days: 1)),
      tags: const ['work'],
    ),
    Note(
      id: 'review-read',
      content: '昨晚读到的句子，留在纸上，也留在标签里。',
      createdAt: now.subtract(const Duration(days: 2)),
      updatedAt: now.subtract(const Duration(days: 2)),
      tags: const ['read'],
    ),
  ];
}

Future<(_ReviewProvider, SharedPreferences)> _mountReview(
  WidgetTester tester, {
  Map<String, Object>? settings,
}) async {
  SharedPreferences.setMockInitialValues(
    settings ??
        <String, Object>{
          'random_review_days': 30,
          'random_review_count': 5,
          'random_review_tags': <String>['work'],
        },
  );
  final prefs = await SharedPreferences.getInstance();
  final provider = _ReviewProvider(_reviewSamples());
  addTearDown(provider.dispose);

  tester.view.physicalSize = const Size(1080, 2000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);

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
        home: RandomReviewScreen(),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return (provider, prefs);
}

SettingsFilterChip _chip(WidgetTester tester, String label) =>
    tester.widget<SettingsFilterChip>(
      find.byWidgetPredicate(
        (widget) => widget is SettingsFilterChip && widget.label == label,
      ),
    );

void main() {
  testWidgets('随机回顾页眉换线框菜单与设置入口，不再使用旧灰色方块图标', (tester) async {
    await _mountReview(tester);

    final glyphs = tester
        .widgetList<SettingsIcon>(find.byType(SettingsIcon))
        .map((icon) => icon.glyph)
        .toList();
    expect(
      glyphs,
      containsAll(<SettingsGlyph>[
        SettingsGlyph.menu,
        SettingsGlyph.settings,
      ]),
    );
    expect(find.byTooltip('菜单'), findsOneWidget);
    expect(find.byTooltip('回顾设置'), findsOneWidget);
    expect(find.byIcon(Icons.menu_rounded), findsNothing);
    expect(find.byIcon(Icons.settings), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('回顾设置与时间、数量子选择统一为纸本目录，选择即保存', (tester) async {
    final (provider, prefs) = await _mountReview(tester);

    await tester.tap(find.byTooltip('回顾设置'));
    await tester.pumpAndSettle();

    expect(find.byType(SettingsDialog), findsOneWidget);
    expect(find.byType(BottomSheet), findsNothing);
    expect(find.text('选择即保存，关闭后按新范围抽一批'), findsOneWidget);
    expect(find.byType(SettingsRow), findsNWidgets(2));
    expect(find.text('时间范围'), findsOneWidget);
    expect(find.text('30 天'), findsOneWidget);
    expect(find.text('笔记数量'), findsOneWidget);
    expect(find.text('5 条'), findsOneWidget);
    expect(find.text('标签筛选'), findsOneWidget);
    expect(_chip(tester, '#work').selected, isTrue);
    expect(_chip(tester, '#read').selected, isFalse);

    // 时间范围：外层保留，子选择是同一套目录弹窗。
    await tester.tap(find.text('时间范围'));
    await tester.pumpAndSettle();
    expect(find.text('自定义'), findsOneWidget);
    final selectedDays = tester.widget<SettingsChoiceRow>(
      find.byWidgetPredicate(
        (widget) => widget is SettingsChoiceRow && widget.label == '30 天',
      ),
    );
    expect(selectedDays.selected, isTrue);

    await tester.tap(find.text('7 天'));
    await tester.pumpAndSettle();
    expect(find.text('自定义'), findsNothing);
    expect(
      tester
          .widget<SettingsRow>(
            find.byWidgetPredicate(
              (widget) => widget is SettingsRow && widget.title == '时间范围',
            ),
          )
          .value,
      '7 天',
    );
    expect(prefs.getInt('random_review_days'), 7);

    // 笔记数量：同样点选即写回，弹层自动收起。
    await tester.tap(find.text('笔记数量'));
    await tester.pumpAndSettle();
    expect(find.text('选择笔记数量'), findsOneWidget);
    final selectedCount = tester.widget<SettingsChoiceRow>(
      find.byWidgetPredicate(
        (widget) => widget is SettingsChoiceRow && widget.label == '5 条',
      ),
    );
    expect(selectedCount.selected, isTrue);

    await tester.tap(find.text('10 条'));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<SettingsRow>(
            find.byWidgetPredicate(
              (widget) => widget is SettingsRow && widget.title == '笔记数量',
            ),
          )
          .value,
      '10 条',
    );
    expect(prefs.getInt('random_review_count'), 10);

    // 标签：平铺索引标签，多选不关窗；搜索只过滤当前清单。
    await tester.tap(find.text('#read'));
    await tester.pumpAndSettle();
    expect(_chip(tester, '#read').selected, isTrue);
    expect(
      prefs.getStringList('random_review_tags'),
      containsAll(<String>[
        'work',
        'read',
      ]),
    );

    final searchField = find.descendant(
      of: find.byType(SettingsDialog),
      matching: find.byType(TextField),
    );
    await tester.enterText(searchField, 'wo');
    await tester.pumpAndSettle();
    expect(find.text('#work'), findsOneWidget);
    expect(find.text('#read'), findsNothing);

    await tester.enterText(searchField, 'zzz');
    await tester.pumpAndSettle();
    expect(find.text('没有匹配的标签'), findsOneWidget);

    // 关闭面板；选择已经直接写回，不需要「完成」。
    await tester.tap(find.byKey(const ValueKey('review_settings_close')));
    await tester.pumpAndSettle();
    expect(find.byType(SettingsDialog), findsNothing);
    expect(provider.notes, hasLength(2));
    expect(tester.takeException(), isNull);
  });

  testWidgets('自定义时间范围使用同一套纸本日历并写回设置', (tester) async {
    final (_, prefs) = await _mountReview(tester);
    await tester.tap(find.byTooltip('回顾设置'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('时间范围'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('自定义'));
    await tester.pumpAndSettle();

    expect(find.byType(SettingsDateRangeDialog), findsOneWidget);
    expect(find.text('选择回顾日期范围'), findsOneWidget);

    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final previous = DateTime(now.year, now.month - 1);
    final start = DateTime(previous.year, previous.month);
    String key(DateTime day) =>
        '${day.year}-${day.month.toString().padLeft(2, '0')}-'
        '${day.day.toString().padLeft(2, '0')}';

    await tester.tap(
      find.byKey(const ValueKey('settings-date-range-prev-month')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(ValueKey('settings-date-day-${key(start)}')));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('settings-date-range-next-month')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(ValueKey('settings-date-day-${key(today)}')));
    await tester.pumpAndSettle();

    final dateDialog = find.byType(SettingsDateRangeDialog);
    await tester.tap(
      find.descendant(of: dateDialog, matching: find.text('确定')),
    );
    await tester.pumpAndSettle();
    expect(find.byType(SettingsDateRangeDialog), findsNothing);

    final timeRow = tester
        .widgetList<SettingsRow>(find.byType(SettingsRow))
        .singleWhere((row) => row.title == '时间范围');
    String short(DateTime day) => '${day.month}.${day.day}';
    expect(timeRow.value, '${short(start)} – ${short(today)}');
    expect(prefs.getString('random_review_custom_start'), isNotNull);
    expect(prefs.getString('random_review_custom_end'), isNotNull);
  });
}
