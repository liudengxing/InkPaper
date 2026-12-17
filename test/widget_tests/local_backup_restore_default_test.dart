// ============================================================
// OBS-RESTORE-DEFAULT · 本地备份恢复：导入选项默认值
//
// 恢复 Obsidian 备份时若默认「作为新笔记导入」，会替换掉原有的
// local_obsidian ID，导致正文双链断开。这里锁定默认保留原始 ID：
// 两个导入开关（覆盖现有笔记 / 作为新笔记导入）初始都为关，
// 且二者互斥——打开一个会关闭另一个。
//
// 用 mock SharedPreferences + FFI 临时库把整个页面泵起来，只读地
// 检查「导入选项」卡片内的开关，不触碰真实 vault 或设备数据。
// ============================================================

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/l10n/app_localizations_simple.dart';
import 'package:inkpaper/screens/local_backup_restore_screen.dart';
import 'package:inkpaper/services/database_service.dart';
import 'package:inkpaper/widgets/settings_kit.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  late Directory sandbox;
  late Database db;

  setUpAll(sqfliteFfiInit);

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    sandbox =
        await Directory.systemTemp.createTemp('inkpaper_restore_default_');
    db = await databaseFactoryFfi.openDatabase(
      p.join(sandbox.path, 'notes.db'),
      options: OpenDatabaseOptions(
        version: DatabaseService.schemaVersion,
        onCreate: (db, _) => DatabaseService.createSchema(db),
      ),
    );
    DatabaseService.debugOverrideDatabase(db);
  });

  tearDown(() async {
    DatabaseService.debugOverrideDatabase(null);
    await db.close();
    await sandbox.delete(recursive: true);
  });

  // 泵起页面并切到「导入恢复」标签；全程只用有界 pump。
  Future<void> pumpImportTab(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1200, 3200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      const MaterialApp(
        locale: Locale('zh'),
        supportedLocales: [Locale('zh'), Locale('en')],
        localizationsDelegates: [
          AppLocalizationsSimple.delegate,
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        home: LocalBackupRestoreScreen(),
      ),
    );

    // 首帧建立 MaterialApp，再让本地化与 initState 的异步加载跑完。
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    // 第二个标签即「导入恢复」；用索引定位，避开本地化文案差异。
    await tester.tap(find.byType(Tab).at(1));
    await tester.pump();
    // TabBarView 的切换动画用固定时长推完，避免无限 pumpAndSettle。
    await tester.pump(const Duration(milliseconds: 400));
  }

  // 「导入选项」卡片：以卡片标题定位，再取卡片内的开关。
  Finder importOptionsCard() {
    final l10n = AppLocalizationsSimple(const Locale('zh'));
    return find.ancestor(
      of: find.text(l10n.importOptions),
      matching: find.byType(SettingsSection),
    );
  }

  testWidgets('恢复导入默认保留原始 ID：两个开关初始均为关', (tester) async {
    await pumpImportTab(tester);

    final card = importOptionsCard();
    expect(card, findsOneWidget);

    final switches = find.descendant(of: card, matching: find.byType(Switch));
    expect(switches, findsNWidgets(2));

    // 卡片内顺序固定为：先「覆盖现有笔记」，后「作为新笔记导入」。
    expect(
      tester.widget<Switch>(switches.at(0)).value,
      isFalse,
      reason: '覆盖现有笔记默认应为关',
    );
    expect(
      tester.widget<Switch>(switches.at(1)).value,
      isFalse,
      reason: '作为新笔记导入默认应为关，以保留原始 local_obsidian ID',
    );
  });

  testWidgets('两个导入开关互斥：打开一个会关闭另一个', (tester) async {
    await pumpImportTab(tester);

    final switches = find.descendant(
      of: importOptionsCard(),
      matching: find.byType(Switch),
    );
    final overwrite = switches.at(0);
    final importAsNew = switches.at(1);

    // 打开「覆盖现有笔记」→「作为新笔记导入」应被关闭。
    await tester.tap(overwrite);
    await tester.pump();
    expect(tester.widget<Switch>(overwrite).value, isTrue);
    expect(tester.widget<Switch>(importAsNew).value, isFalse);

    // 打开「作为新笔记导入」→「覆盖现有笔记」应被关闭。
    await tester.tap(importAsNew);
    await tester.pump();
    expect(tester.widget<Switch>(importAsNew).value, isTrue);
    expect(tester.widget<Switch>(overwrite).value, isFalse);

    // 收敛 Switch 的隐式动画，避免残留动画帧。
    await tester.pump(const Duration(milliseconds: 300));
  });
}
