import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

bool _platformDatabaseInitialized = false;

/// 在应用启动最早期调用：桌面平台把 sqflite 的全局 factory 切换到 FFI 实现
/// （sqflite_common_ffi + sqlite3），Android/iOS 保持原生 sqflite 插件实现，
/// 不做任何改动。
Future<void> initializePlatformDatabase() async {
  if (_platformDatabaseInitialized) {
    return;
  }
  if (Platform.isAndroid || Platform.isIOS) {
    _platformDatabaseInitialized = true;
    return;
  }
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;
  _platformDatabaseInitialized = true;
}

/// 数据库目录。
///
/// - 移动端：沿用 sqflite 默认的数据库目录，与旧版本完全一致。
/// - 桌面端：应用支持目录下的 `database/`（Windows 为
///   `%APPDATA%\com.didichou\inkpaper\database`），与 Android 一样每台设备只
///   有一个库，不会因为平台切换重复建库。
Future<String> resolvePlatformDatabaseDirectory() async {
  if (Platform.isAndroid || Platform.isIOS) {
    return getDatabasesPath();
  }
  final support = await getApplicationSupportDirectory();
  final dir = Directory(p.join(support.path, 'database'));
  if (!await dir.exists()) {
    await dir.create(recursive: true);
  }
  return dir.path;
}
