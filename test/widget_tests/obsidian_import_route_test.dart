import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/l10n/app_localizations_simple.dart';
import 'package:inkpaper/providers/app_provider.dart';
import 'package:inkpaper/routes/app_router.dart';
import 'package:inkpaper/services/database_service.dart';
import 'package:inkpaper/services/obsidian_vault_directory_service.dart';
import 'package:inkpaper/widgets/settings_kit.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:provider/provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _Documents extends PathProviderPlatform {
  _Documents(this.path);
  final String path;

  @override
  Future<String> getApplicationDocumentsPath() async => path;
}

class _AppProvider extends AppProvider {
  int refreshCalls = 0;

  @override
  Future<void> refreshLoadedNotesWindow() async {
    refreshCalls += 1;
    throw StateError('synthetic refresh failure');
  }
}

Future<void> _waitFor(WidgetTester tester, Finder finder) async {
  final deadline = DateTime.now().add(const Duration(seconds: 25));
  while (finder.evaluate().isEmpty && DateTime.now().isBefore(deadline)) {
    await tester.pump(const Duration(milliseconds: 20));
    await tester.runAsync(
      () => Future<void>.delayed(
        const Duration(milliseconds: 10),
      ),
    );
  }
  expect(
    finder,
    findsOneWidget,
    reason: tester
        .widgetList<Text>(find.byType(Text))
        .map((widget) => widget.data)
        .join(' | '),
  );
}

void main() {
  testWidgets('正式路由经过目录通道与真实落库，刷新失败仍保留结果且重导不刷新', (tester) async {
    tester.view.physicalSize = const Size(1200, 3200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final files = await tester.runAsync(() async {
      sqfliteFfiInit();
      final root = await Directory.systemTemp.createTemp('obsidian_route_');
      final snapshot = await Directory(p.join(root.path, 'snapshot')).create();
      await File(p.join(snapshot.path, '测试笔记.md'))
          .writeAsString('---\ntags: [\n---\n合成正文 #测试');
      final db = await databaseFactoryFfi.openDatabase(
        p.join(root.path, 'notes.db'),
        options: OpenDatabaseOptions(
          version: DatabaseService.schemaVersion,
          onCreate: (db, _) => DatabaseService.createSchema(db),
        ),
      );
      await db.execute(
        'CREATE TRIGGER reject_binding BEFORE INSERT ON ${DatabaseService.tableObsidianBindings} '
        "BEGIN SELECT RAISE(ABORT, 'synthetic binding failure'); END",
      );
      return (root, snapshot, db);
    });
    final (root, snapshot, db) = files!;
    DatabaseService.debugOverrideDatabase(db);
    final originalPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _Documents(root.path);
    addTearDown(() async {
      DatabaseService.debugOverrideDatabase(null);
      PathProviderPlatform.instance = originalPaths;
      await db.close();
      await root.delete(recursive: true);
    });

    const channel = MethodChannel(ObsidianVaultDirectoryService.channelName);
    final messenger = tester.binding.defaultBinaryMessenger;
    final methods = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      methods.add(call.method);
      switch (call.method) {
        case 'pickVault':
          return <String, Object?>{
            'sessionId': 'synthetic-session',
            'localRootPath': snapshot.path,
            'scannedNotes': 1,
          };
        case 'releaseVault':
          expect(call.arguments, {'sessionId': 'synthetic-session'});
          return null;
        default:
          fail('Unexpected channel method ${call.method}');
      }
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    final provider = _AppProvider();
    final router = AppRouter(provider).router;
    addTearDown(provider.dispose);
    addTearDown(router.dispose);
    router.goNamed('obsidianImport');
    await tester.pumpWidget(
      ChangeNotifierProvider<AppProvider>.value(
        value: provider,
        child: MaterialApp.router(
          routerConfig: router,
          locale: const Locale('zh'),
          supportedLocales: const [Locale('zh'), Locale('en')],
          localizationsDelegates: const [
            AppLocalizationsSimple.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();

    Future<void> tap(String label, {Type type = SettingsPrimaryButton}) async {
      final button = find
          .ancestor(
            of: find.text(label),
            matching: find.byWidgetPredicate(
              (widget) =>
                  widget.runtimeType == type &&
                  ((widget is SettingsPrimaryButton &&
                          widget.onPressed != null) ||
                      (widget is SettingsSecondaryButton &&
                          widget.onPressed != null)),
            ),
          )
          .hitTestable();
      await _waitFor(tester, button);
      await tester.ensureVisible(button);
      await tester.pump(const Duration(milliseconds: 200));
      await tester.runAsync(() => tester.tap(button));
      await tester.pump();
    }

    await tap('选择文件夹');
    await tap('确认来源');
    await tap('预览导入');
    await tap('查看警告', type: SettingsSecondaryButton);
    expect(find.textContaining('属性无法解析'), findsOneWidget);
    expect(find.textContaining('测试笔记.md'), findsWidgets);
    Navigator.of(tester.element(find.textContaining('属性无法解析'))).pop();
    await tester.pumpAndSettle();
    await tap('开始导入');
    await _waitFor(tester, find.text('导入完成'));
    expect(find.text('笔记已写入，1 条来源映射未保存。'), findsOneWidget);
    await _waitFor(tester, find.textContaining('笔记已写入，但刷新笔记列表失败'));
    expect(provider.refreshCalls, 1);
    await tap('查看警告', type: SettingsSecondaryButton);
    expect(find.textContaining('属性无法解析'), findsOneWidget);
    Navigator.of(tester.element(find.textContaining('属性无法解析'))).pop();
    await tester.pumpAndSettle();
    final notes = (await tester.runAsync(() => db.query('notes')))!;
    expect(notes.single['content'], contains('# 测试笔记'));

    await tap('重新预览', type: SettingsSecondaryButton);
    final duplicate = find.text('计划里没有可新增的记录，提交不会写入任何内容。');
    await _waitFor(tester, duplicate);
    expect(
      tester
          .widget<SettingsPrimaryButton>(
            find.widgetWithText(SettingsPrimaryButton, '开始导入'),
          )
          .onPressed,
      isNull,
    );
    expect(provider.refreshCalls, 1);
    await tap('查看警告', type: SettingsSecondaryButton);
    expect(find.textContaining('属性无法解析'), findsOneWidget);
    Navigator.of(tester.element(find.textContaining('属性无法解析'))).pop();
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    expect(methods, ['pickVault', 'releaseVault']);
  });
}
