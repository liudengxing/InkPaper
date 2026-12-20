// ============================================================
// 桌面端刷新后的分页收尾回归测试
//
// `AppProvider.loadNotesFromLocal(reset: true)` 会把整库读进 `notes`。
// 旧实现顺手把分页状态重置成 `initialNotesPaginationState()`，留下
// `hasMoreData = true`：列表底部一直显示「加载更多」转圈（桌面壳把
// `provider.hasMoreData` 直接传给 `DesktopNoteList.showFooter`），
// 下一次滚动还会从 OFFSET 50 再续一页重复数据。
// ============================================================

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/providers/app_provider.dart';
import 'package:inkpaper/services/database_service.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void _mockSecureStorage() {
  const channel = MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(channel, (call) async {
    if (call.method == 'readAll') {
      return <String, String>{};
    }
    return null;
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Database db;

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    _mockSecureStorage();
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    db = await databaseFactory.openDatabase(
      inMemoryDatabasePath,
      options: OpenDatabaseOptions(
        version: DatabaseService.schemaVersion,
        singleInstance: false,
        onCreate: (db, version) => DatabaseService.createSchema(db),
      ),
    );
    DatabaseService.debugOverrideDatabase(db);
  });

  tearDown(() async {
    DatabaseService.debugOverrideDatabase(null);
    await db.close();
  });

  test('PAGE-DESK-01 全量刷新后分页应结束：hasMoreData=false 且不再处于加载中', () async {
    final provider = AppProvider();
    await provider.initializeApp();
    await provider.createNote('第一条 #测试');
    await provider.createNote('第二条 #测试');

    await provider.loadNotesFromLocal(reset: true);

    expect(provider.notes, hasLength(2));
    expect(
      provider.hasMoreData,
      isFalse,
      reason: '整库已全部读入列表，不应再提示还有下一页（桌面列表底部会常驻转圈）',
    );
    expect(provider.isLoadingMore, isFalse);
    expect(provider.isLoading, isFalse);
  });

  test('PAGE-DESK-02 删除后总数变化会再次通知（头部/侧栏计数不滞留）', () async {
    final provider = AppProvider();
    await provider.initializeApp();
    await provider.createNote('甲');
    await provider.createNote('乙');
    await provider.loadNotesFromLocal(reset: true);
    expect(provider.totalNotesCount, 2);

    var sawNotifyWithNewCount = false;
    provider.addListener(() {
      if (provider.totalNotesCount == 1) {
        sawNotifyWithNewCount = true;
      }
    });

    final ok = await provider.deleteNote(provider.notes.first.id);
    expect(ok, isTrue);

    // 总数是在后台收尾里查出来的，等它落地并确认通知到了监听者
    for (var i = 0; i < 100 && !sawNotifyWithNewCount; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(provider.totalNotesCount, 1);
    expect(
      sawNotifyWithNewCount,
      isTrue,
      reason: '总数从 2 变成 1 之后必须 notifyListeners，否则界面停留在「2 篇」',
    );
  });
}
