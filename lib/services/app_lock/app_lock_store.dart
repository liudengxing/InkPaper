import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:inkpaper/services/app_lock/app_lock_record.dart';
import 'package:inkpaper/utils/logger.dart';

/// 读取启动锁记录的结果。
///
/// 必须区分「确认没有记录」和「读取失败 / 记录损坏」：前者可以当作没开锁直接
/// 进入，后者不能悄悄放行——已经开了锁的用户遇到暂时读取故障时，应当仍然看到
/// 锁屏并允许重试。
sealed class AppLockReadResult {
  const AppLockReadResult();
}

/// 确认没有启动锁记录（全新安装，或用户关闭过启动锁）。
class AppLockRecordMissing extends AppLockReadResult {
  const AppLockRecordMissing();
}

/// 读到了有效的启动锁记录。
class AppLockRecordFound extends AppLockReadResult {
  const AppLockRecordFound(this.record);

  final AppLockRecord record;
}

/// 记录存在但解析不出来（数据损坏）。
class AppLockRecordCorrupt extends AppLockReadResult {
  const AppLockRecordCorrupt(this.error);

  final Object error;
}

/// 读取本身失败（安全存储抛错等）——不代表没有记录。
class AppLockReadFailed extends AppLockReadResult {
  const AppLockReadFailed(this.error);

  final Object error;
}

/// 启动锁记录的读写入口。抽成接口是为了让单元测试可以塞内存实现，
/// 不必去 mock secure storage 的 MethodChannel。
abstract class AppLockStore {
  Future<AppLockReadResult> read();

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
  Future<AppLockReadResult> read() async {
    String? raw;
    try {
      raw = await _storage.read(key: storageKey);
    } on Object catch (error) {
      Log.custom('AppLock').error('读取启动锁记录失败', error: error);
      return AppLockReadFailed(error);
    }
    if (raw == null) {
      return const AppLockRecordMissing();
    }
    if (raw.trim().isEmpty) {
      // 键在、内容却空了（写到一半、或者被人抹掉）：这不是「从没开过锁」。
      return const AppLockRecordCorrupt(
        FormatException('启动锁记录为空'),
      );
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) {
        return const AppLockRecordCorrupt(
          FormatException('启动锁记录不是 JSON 对象'),
        );
      }
      final record = AppLockRecord.fromJson(decoded);
      if (record == null) {
        // 结构对得上但缺字段/类型不符：同样是「读不懂」，不能当成没开锁。
        return const AppLockRecordCorrupt(
          FormatException('启动锁记录缺少必要字段'),
        );
      }
      return AppLockRecordFound(record);
    } on Object catch (error) {
      // 有数据但读不懂：绝不当作「没开锁」直接放行。
      Log.custom('AppLock').error('启动锁记录已损坏', error: error);
      return AppLockRecordCorrupt(error);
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
  Future<AppLockReadResult> read() async {
    final current = record;
    if (current == null) {
      return const AppLockRecordMissing();
    }
    return AppLockRecordFound(current);
  }

  @override
  Future<void> write(AppLockRecord record) async {
    this.record = record;
  }

  @override
  Future<void> clear() async {
    record = null;
  }
}
