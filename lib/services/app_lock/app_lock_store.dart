import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:inkpaper/services/app_lock/app_lock_record.dart';
import 'package:inkpaper/utils/logger.dart';

/// 启动锁记录的读写入口。抽成接口是为了让单元测试可以塞内存实现，
/// 不必去 mock secure storage 的 MethodChannel。
abstract class AppLockStore {
  Future<AppLockRecord?> read();

  Future<void> write(AppLockRecord record);

  Future<void> clear();
}

/// 生产实现：flutter_secure_storage（Android EncryptedSharedPreferences）。
///
/// 单独一个 prefs 文件（`inkpaper_app_lock`）：Android 的备份规则只能按文件排除，
/// 如果和同步 token 等其它密钥混在默认的 `FlutterSecureStorage.xml` 里，要么
/// 整份一起被备份（锁跟着换机跑过去），要么整份排除（顺带丢掉别的凭据）。独立
/// 文件后，`backup_rules.xml` / `data_extraction_rules.xml` 只排除这一个文件即可。
class SecureAppLockStore implements AppLockStore {
  SecureAppLockStore({FlutterSecureStorage? storage})
      : _storage = storage ??
            const FlutterSecureStorage(
              aOptions: AndroidOptions(
                encryptedSharedPreferences: true,
                sharedPreferencesName: 'inkpaper_app_lock',
              ),
            );

  static const String storageKey = 'app_lock_record_v1';

  final FlutterSecureStorage _storage;

  @override
  Future<AppLockRecord?> read() async {
    try {
      final raw = await _storage.read(key: storageKey);
      if (raw == null || raw.isEmpty) {
        return null;
      }
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) {
        return null;
      }
      return AppLockRecord.fromJson(decoded);
    } on Object catch (error) {
      // 读坏了就把锁当成没开：宁可少一道门，也不能让用户被一份坏记录永久挡在
      // 自己的笔记外面。写入端每次都是整份覆盖，下一次保存会自愈。
      Log.custom('AppLock').error('读取启动锁记录失败', error: error);
      return null;
    }
  }

  @override
  Future<void> write(AppLockRecord record) async {
    await _storage.write(
      key: storageKey,
      value: jsonEncode(record.toJson()),
    );
  }

  @override
  Future<void> clear() async {
    await _storage.delete(key: storageKey);
  }
}

/// 测试用内存实现。
@visibleForTesting
class InMemoryAppLockStore implements AppLockStore {
  InMemoryAppLockStore([this.record]);

  AppLockRecord? record;

  @override
  Future<AppLockRecord?> read() async => record;

  @override
  Future<void> write(AppLockRecord record) async {
    this.record = record;
  }

  @override
  Future<void> clear() async {
    record = null;
  }
}
