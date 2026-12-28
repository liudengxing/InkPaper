import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:inkpaper/models/app_config_model.dart';
import 'package:inkpaper/models/note_model.dart';
import 'package:inkpaper/providers/app_provider.dart';
import 'package:inkpaper/screens/home_screen.dart';
import 'package:inkpaper/screens/laboratory_screen.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

Note _sampleNote() {
  final date = DateTime(2026, 11, 1, 10);
  return Note(id: 'n1', content: '一条测试笔记', createdAt: date, updatedAt: date);
}

class _HintProvider extends AppProvider {
  _HintProvider({AppConfig? initialConfig})
      : _localConfig = initialConfig ?? AppConfig(),
        super(initialFeed: <Note>[_sampleNote()]);

  AppConfig _localConfig;

  @override
  AppConfig get appConfig => _localConfig;

  @override
  Future<void> updateConfig(AppConfig newConfig) async {
    _localConfig = newConfig;
    notifyListeners();
  }

  @override
  bool get isInitialized => true;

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

Future<_HintProvider> _pumpHomeWithRouter(
  WidgetTester tester, {
  AppConfig? initialConfig,
}) async {
  tester.view.physicalSize = const Size(1000, 1800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);

  final provider = _HintProvider(initialConfig: initialConfig);
  addTearDown(provider.dispose);

  final router = GoRouter(
    routes: [
      GoRoute(
        path: '/',
        builder: (_, __) => const HomeScreen(),
      ),
      GoRoute(
        path: '/note-chat',
        name: 'noteChat',
        builder: (_, state) => Scaffold(
          body: Center(
            child: Text('mode=${state.uri.queryParameters['mode']}'),
          ),
        ),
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
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
  return provider;
}

Future<void> _tearDownHome(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(seconds: 10));
}

void main() {
  testWidgets(
      'shows tip bubble and red dot on first visit; dismissing tip keeps dot',
      (tester) async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await _pumpHomeWithRouter(tester);

    expect(
      find.byKey(const ValueKey('home_annual_letter_tip')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('home_annual_letter_dot')),
      findsOneWidget,
    );
    expect(find.text('这一年，你的笔记能告诉你什么？'), findsOneWidget);

    await tester
        .tap(find.byKey(const ValueKey('home_annual_letter_tip_close')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));

    expect(find.byKey(const ValueKey('home_annual_letter_tip')), findsNothing);
    expect(
      find.byKey(const ValueKey('home_annual_letter_dot')),
      findsOneWidget,
    );

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool('annual_letter_2026_tip_dismissed'), isTrue);
    expect(prefs.getBool('annual_letter_2026_seen'), isNot(true));

    await _tearDownHome(tester);
  });

  testWidgets('tapping gift icon opens annual letter and persists seen state',
      (tester) async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    await _pumpHomeWithRouter(tester);

    expect(
      find.byKey(const ValueKey('home_annual_letter_tip')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('home_annual_letter_dot')),
      findsOneWidget,
    );

    await tester.tap(find.byKey(const ValueKey('home_annual_letter')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text('mode=annual_letter'), findsOneWidget);

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getBool('annual_letter_2026_seen'), isTrue);
    expect(prefs.getBool('annual_letter_2026_tip_dismissed'), isTrue);

    await _tearDownHome(tester);
  });

  testWidgets('does not show tip bubble or dot once seen', (tester) async {
    SharedPreferences.setMockInitialValues(<String, Object>{
      'annual_letter_2026_seen': true,
      'annual_letter_2026_tip_dismissed': true,
    });
    await _pumpHomeWithRouter(tester);

    expect(find.byKey(const ValueKey('home_annual_letter_tip')), findsNothing);
    expect(find.byKey(const ValueKey('home_annual_letter_dot')), findsNothing);

    await _tearDownHome(tester);
  });

  testWidgets('long-pressing gift icon hides entry after confirmation',
      (tester) async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final provider = await _pumpHomeWithRouter(tester);

    expect(find.byKey(const ValueKey('home_annual_letter')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('home_annual_letter_tip')),
      findsOneWidget,
    );

    await tester.longPress(find.byKey(const ValueKey('home_annual_letter')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text('隐藏「2026 年终来信」入口？'), findsOneWidget);
    await tester.tap(find.text('隐藏'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(provider.appConfig.annualLetterEntryOverride, isFalse);
    expect(provider.appConfig.isAnnualLetterEntryVisible(), isFalse);
    expect(find.byKey(const ValueKey('home_annual_letter')), findsNothing);
    expect(find.byKey(const ValueKey('home_annual_letter_tip')), findsNothing);

    await _tearDownHome(tester);
  });

  testWidgets('laboratory switch re-enables hidden annual letter entry',
      (tester) async {
    final provider = _HintProvider(
      initialConfig: AppConfig(annualLetterEntryOverride: false),
    );
    addTearDown(provider.dispose);

    await tester.pumpWidget(
      ChangeNotifierProvider<AppProvider>.value(
        value: provider,
        child: const MaterialApp(home: LaboratoryScreen()),
      ),
    );
    await tester.pumpAndSettle();

    final switchRow = find.byKey(const ValueKey('lab_annual_letter_switch'));
    expect(switchRow, findsOneWidget);

    await tester.tap(switchRow);
    await tester.pumpAndSettle();

    expect(provider.appConfig.annualLetterEntryOverride, isTrue);
    expect(provider.appConfig.isAnnualLetterEntryVisible(), isTrue);
  });
}
