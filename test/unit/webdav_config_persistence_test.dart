import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/models/webdav_config.dart';
import 'package:inkpaper/providers/app_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    const channel =
        MethodChannel('plugins.it_nomads.com/flutter_secure_storage');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'read') {
        return 'secret';
      }
      if (call.method == 'readAll') {
        return <String, String>{};
      }
      return null;
    });
  });

  test('恢复使用临时连接，地址非法或恢复中断都不覆盖原配置', () async {
    final provider = AppProvider();
    addTearDown(provider.dispose);
    const saved = WebDavConfig(
      serverUrl: 'https://saved.example.org/',
      username: 'old',
      password: 'secret',
      syncPath: '/backup/',
      enabled: true,
    );
    await provider.updateWebDavConfig(saved, skipInitialize: true);
    final prefs = await SharedPreferences.getInstance();
    final original = prefs.getString('webdav_config');
    final invalid = saved.copyWith(serverUrl: 'http://outside.example.org/');
    expect(await provider.restoreFromWebDav(candidate: invalid), isNull);

    final draft = saved.copyWith(serverUrl: 'https://draft.example.org/');
    // 在第一次进度回调中打断，不发出网络请求。第二次也应能进入恢复。
    for (var i = 0; i < 2; i++) {
      final interruption = StateError('interrupted');
      await expectLater(
        provider.restoreFromWebDav(
          candidate: draft,
          onProgress: (_, __) {
            expect(provider.webDavConfig.serverUrl, saved.serverUrl);
            throw interruption;
          },
        ),
        throwsA(same(interruption)),
      );
      expect(provider.webDavConfig.serverUrl, saved.serverUrl);
      expect(prefs.getString('webdav_config'), original);
    }
  });

  test('保存后重新加载仍保留同步模式、自动备份开关与时机', () async {
    final first = AppProvider();
    await first.updateWebDavConfig(
      const WebDavConfig(
        serverUrl: 'https://dav.jianguoyun.com/dav/',
        username: 'u',
        password: 'secret',
        syncPath: '/inkpaper/',
        syncV2Enabled: true,
        autoSync: true,
        autoSyncInterval: 0,
      ),
      skipInitialize: true,
    );

    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString('webdav_config');
    expect(raw, isNotNull);
    expect(raw, contains('"autoSync":true'));
    expect(raw, contains('"autoSyncInterval":0'));
    expect(raw, contains('"syncV2Enabled":true'));

    final second = AppProvider();
    await second.loadWebDavConfig();
    expect(second.webDavConfig.autoSync, isTrue);
    expect(second.webDavConfig.autoSyncInterval, 0);
    expect(second.webDavConfig.syncV2Enabled, isTrue);
    expect(second.webDavConfig.enabled, isFalse);
  });

  test('只切 WebDAV 开关也立即落盘，且不动服务器地址和上次备份时间', () async {
    final lastSync = DateTime(2026, 10, 20, 8, 30);
    final first = AppProvider();
    await first.updateWebDavConfig(
      WebDavConfig(
        serverUrl: 'https://dav.jianguoyun.com/dav/',
        username: 'u',
        password: 'secret',
        syncPath: '/inkpaper/',
        lastSyncTime: lastSync,
      ),
      skipInitialize: true,
    );

    await first.updateWebDavBackupPolicy(
      enabled: true,
      syncV2Enabled: true,
      backupImages: false,
      backupRecordings: true,
      autoSync: true,
      autoSyncInterval: 0,
    );

    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString('webdav_config');
    expect(raw, contains('"enabled":true'));
    expect(raw, contains('"syncV2Enabled":true'));
    expect(raw, contains('"backupImages":false'));
    expect(raw, contains('"backupRecordings":true'));
    expect(raw, contains('"autoSync":true'));
    expect(raw, contains('"autoSyncInterval":0'));
    expect(raw, contains('https://dav.jianguoyun.com/dav/'));
    expect(raw, contains(lastSync.toIso8601String()));

    final second = AppProvider();
    await second.loadWebDavConfig();
    expect(second.webDavConfig.enabled, isTrue);
    expect(second.webDavConfig.syncV2Enabled, isTrue);
    expect(second.webDavConfig.backupImages, isFalse);
    expect(second.webDavConfig.backupRecordings, isTrue);
    expect(second.webDavConfig.autoSync, isTrue);
    expect(second.webDavConfig.autoSyncInterval, 0);
    expect(second.webDavConfig.serverUrl, 'https://dav.jianguoyun.com/dav/');
    expect(second.webDavConfig.lastSyncTime, lastSync);
  });
}
