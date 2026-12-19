import 'dart:async';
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
    final unblockFonts = Completer<void>();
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
          home:
              PreferencesScreen(prepareFont: (_) async => unblockFonts.future),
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
    final fontDialog = find.byType(SettingsDialog);
    expect(
      find.descendant(of: fontDialog, matching: find.text('导入字体（TTF / OTF）')),
      findsOneWidget,
    );
    expect(find.byType(ListTile), findsNothing);
    expect(find.byType(FilledButton), findsNothing);
    expect(
      tester.getTopLeft(find.byType(SettingsDialogActions)),
      isNot(Offset.zero),
    );
    await tester.ensureVisible(
      find.byKey(const ValueKey<String>('settings-choice-思源黑体')),
    );
    await tester.pumpAndSettle();
    expect(provider.writes, 0);
    await tester.tap(
      find.byKey(const ValueKey<String>('settings-choice-思源黑体')),
    );
    await tester.pump(const Duration(milliseconds: 100));
    expect(provider.writes, 0, reason: '尚未准备完的字体选择不应保存');
    // A selection may prepare a font in the background; until the user
    // confirms it, that preparation must not commit the preference.
    unblockFonts.complete();
    // A pending font-preparation future must finish before the dialog can
    // leave its waiting state. The explicit pump avoids pumpAndSettle's
    // 600-frame timeout while the progress indicator is animating.
    await tester.pump(const Duration(milliseconds: 350));
    expect(provider.writes, 0);
    expect(provider.appConfig.noteBodyFont, NoteBodyFont.followInterface);
    await tester.tap(
      find.byType(SettingsPrimaryButton).last,
    );
    await tester.pump(const Duration(milliseconds: 350));

    expect(provider.appConfig.noteBodyFont, NoteBodyFont.sourceHanSans);
    expect(provider.writes, 1);

    await tapText('界面字体');
    final dialog = find.byType(SettingsDialog);
    expect(
      find.descendant(of: dialog, matching: find.text('导入字体（TTF / OTF）')),
      findsOneWidget,
    );
    expect(find.text('楷体风格'), findsNothing);
    expect(find.text('站酷小薇'), findsNothing);
    await tapText('思源宋体 · 书页');
    await tester.scrollUntilVisible(
      find.descendant(
        of: dialog,
        matching: find.byType(SettingsPrimaryButton),
      ),
      100,
      scrollable: find.byType(Scrollable).last,
    );
    await tester.tap(find.byType(SettingsPrimaryButton).last);
    await tester.pumpAndSettle();
    expect(provider.appConfig.fontFamily, NoteBodyFont.sourceHanSerif.family);
    expect(provider.appConfig.noteBodyFont, NoteBodyFont.sourceHanSans);
    expect(provider.writes, 2);

    await tapText('语言');
    final languageChoice = find.byKey(
      const ValueKey<String>('settings-choice-跟随系统'),
    );
    await tester.ensureVisible(languageChoice);
    await tester.pumpAndSettle();
    await tester.tap(languageChoice);
    await tester.pumpAndSettle();
    final languageConfirm = find.byType(SettingsPrimaryButton).last;
    await tester.ensureVisible(languageConfirm);
    await tester.pumpAndSettle();
    await tester.tap(languageConfirm);
    await tester.pumpAndSettle();
    expect(provider.appConfig.locale, AppConfig.LOCALE_SYSTEM);
    expect(provider.writes, 3);
    expect(tester.takeException(), isNull);
  });

  testWidgets('主题弹窗逐层沿用目录版式，选色与确认分离，取消不保存', (tester) async {
    final provider = _PreferencesProvider();
    addTearDown(provider.dispose);
    await tester.pumpWidget(
      ChangeNotifierProvider<AppProvider>.value(
        value: provider,
        child: MaterialApp(
          theme: ThemeData(useMaterial3: true),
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
    Future<void> openTheme() async {
      await tester.tap(find.text('主题'));
      await tester.pumpAndSettle();
    }

    Future<void> openSettingsDisplay() async {
      await tester.scrollUntilVisible(
        find.text('随机回顾范围'),
        180,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('随机回顾范围').last);
      await tester.pumpAndSettle();
    }

    await openTheme();
    expect(find.text('主题'), findsWidgets);
    expect(find.byType(SettingsDialog), findsOneWidget);
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.byType(ListTile), findsNothing);
    for (final option in ['跟随系统', '纸白', '幽谷']) {
      final row = tester.getRect(
        find.byKey(ValueKey<String>('settings-choice-$option')),
      );
      expect(row.height, greaterThanOrEqualTo(52));
    }
    expect(
      find.descendant(
        of: find.byKey(const ValueKey<String>('settings-choice-跟随系统')),
        matching: find.text('跟随系统设置'),
      ),
      findsOneWidget,
    );
    final cancel =
        tester.getRect(find.widgetWithText(SettingsSecondaryButton, '取消'));
    final confirm =
        tester.getRect(find.widgetWithText(SettingsPrimaryButton, '确认'));
    expect(cancel.width, confirm.width);
    expect(cancel.height, 44);
    expect(confirm.height, 48);
    expect(cancel.right, lessThan(confirm.left));
    expect(tester.getCenter(find.text('取消')).dx, cancel.center.dx);
    expect(tester.getCenter(find.text('确认')).dx, confirm.center.dx);

    await tester.tap(find.byKey(const ValueKey<String>('settings-choice-纸白')));
    await tester.pumpAndSettle();
    expect(provider.writes, 0);
    expect(provider.appConfig.themeSelection, AppConfig.THEME_SYSTEM);
    await tester.tap(find.byTooltip('关闭'));
    await tester.pumpAndSettle();
    expect(find.byType(SettingsDialog), findsNothing);
    expect(provider.writes, 0);

    await openTheme();
    await tester.tap(find.byKey(const ValueKey<String>('settings-choice-幽谷')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('确认'));
    await tester.pumpAndSettle();
    expect(provider.appConfig.themeSelection, AppConfig.THEME_DARK);
    expect(provider.writes, 1);

    await openSettingsDisplay();
    expect(find.byType(SettingsDialog), findsWidgets);
    expect(find.text('随机回顾范围'), findsWidgets);
    expect(find.byType(ListTile), findsNothing);
    expect(find.byType(SettingsPrimaryButton), findsOneWidget);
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
