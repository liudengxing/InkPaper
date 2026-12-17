import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:inkpaper/l10n/app_localizations_simple.dart';
import 'package:inkpaper/models/app_config_model.dart';
import 'package:inkpaper/providers/app_provider.dart';
import 'package:inkpaper/screens/import_export_main_screen.dart';
import 'package:inkpaper/screens/preferences_screen.dart';
import 'package:inkpaper/screens/settings_screen.dart';
import 'package:inkpaper/widgets/menu_list.dart';
import 'package:inkpaper/widgets/settings_kit.dart';
import 'package:provider/provider.dart';

class _PreferencesProvider extends AppProvider {
  AppConfig config = AppConfig(locale: AppConfig.LOCALE_EN_US);
  int writes = 0;

  @override
  AppConfig get appConfig => config;

  @override
  Future<void> updateConfig(AppConfig next) async {
    writes++;
    config = next;
    notifyListeners();
  }

  @override
  Future<void> setLocale(String? locale) =>
      updateConfig(config.copyWith(locale: locale, updateLocale: true));
}

void main() {
  testWidgets('菜单开关可左右拖动，也可点击整行', (tester) async {
    var value = false;
    final changes = <bool>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) => MenuSwitch(
              icon: Icons.auto_awesome_outlined,
              title: '菜单选项',
              subtitle: '选项说明',
              value: value,
              onChanged: (next) => setState(() {
                changes.add(next);
                value = next;
              }),
            ),
          ),
        ),
      ),
    );
    final control = find.byType(Switch);
    await tester.drag(control, const Offset(34, 0));
    await tester.pumpAndSettle();
    expect(tester.widget<Switch>(control).value, isTrue);

    await tester.drag(control, const Offset(-34, 0));
    await tester.pumpAndSettle();
    expect(tester.widget<Switch>(control).value, isFalse);

    await tester.tap(find.text('菜单选项'));
    await tester.pumpAndSettle();
    expect(changes, [true, false, true]);
  });

  testWidgets('选择仅预览，确认后保存，跟随系统可正常提交', (tester) async {
    final provider = _PreferencesProvider();
    addTearDown(provider.dispose);
    await tester.pumpWidget(
      ChangeNotifierProvider<AppProvider>.value(
        value: provider,
        child: MaterialApp(
          supportedLocales: const [Locale('zh', 'CN')],
          locale: const Locale('zh', 'CN'),
          localizationsDelegates: const [
            AppLocalizationsSimple.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          home: PreferencesScreen(prepareFont: (_) async {}),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(Card), findsNothing);
    expect(find.byType(Divider), findsNothing);
    expect(
      find.widgetWithText(SettingsRow, '笔记正文字体'),
      findsOneWidget,
    );
    Future<void> tapText(String text) async {
      await tester.tap(find.text(text).last);
      await tester.pumpAndSettle();
    }

    await tapText('笔记正文字体');
    expect(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.text('导入字体（TTF / OTF）'),
      ),
      findsOneWidget,
    );
    await tapText('思源宋体 · 书页');
    expect(provider.writes, 0);
    await tapText('取消');
    expect(provider.appConfig.noteBodyFont, NoteBodyFont.followInterface);

    await tapText('笔记正文字体');
    await tapText('思源黑体');
    await tester.tap(find.byType(FilledButton));
    await tester.pumpAndSettle();
    expect(provider.appConfig.noteBodyFont, NoteBodyFont.sourceHanSans);

    await tapText('界面字体');
    final dialog = find.byType(AlertDialog);
    expect(
      find.descendant(of: dialog, matching: find.text('导入字体（TTF / OTF）')),
      findsOneWidget,
    );
    expect(find.text('楷体风格'), findsNothing);
    expect(find.text('站酷小薇'), findsNothing);
    await tapText('思源宋体 · 书页');
    await tester.tap(find.byType(FilledButton));
    await tester.pumpAndSettle();
    expect(provider.appConfig.fontFamily, NoteBodyFont.sourceHanSerif.family);
    expect(provider.appConfig.noteBodyFont, NoteBodyFont.sourceHanSans);

    await tapText('语言');
    await tester.tap(find.widgetWithText(ListTile, '跟随系统').last);
    await tester.pumpAndSettle();
    await tester.tap(find.byType(FilledButton));
    await tester.pumpAndSettle();
    expect(provider.appConfig.locale, AppConfig.LOCALE_SYSTEM);
    expect(provider.writes, 3);
    expect(tester.takeException(), isNull);
  });

  testWidgets('设置和备份入口复用紧凑行并保留导航目标', (tester) async {
    final router = GoRouter(
      routes: [
        GoRoute(path: '/', builder: (_, __) => const SettingsScreen()),
        GoRoute(
          path: '/settings/import-export',
          builder: (_, __) => const ImportExportMainScreen(),
        ),
        GoRoute(
          path: '/settings/memos-import',
          builder: (_, __) => const Scaffold(body: Text('Memos destination')),
        ),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(MaterialApp.router(routerConfig: router));
    await tester.pumpAndSettle();

    Future<void> tapRow(Finder inside) async {
      final row = find.ancestor(
        of: inside,
        matching: find.byType(SettingsRow),
      );
      await tester.ensureVisible(row);
      await tester.tap(row);
      await tester.pumpAndSettle();
    }

    // 设置页与备份导入页的行统一走 SettingsRow + 自绘线框图标。
    await tapRow(find.text('备份与导入'));
    expect(find.byType(ImportExportMainScreen), findsOneWidget);
    expect(find.byType(Card), findsNothing);
    await tapRow(find.text('从 Memos 导入'));
    expect(find.text('Memos destination'), findsOneWidget);
  });
}
