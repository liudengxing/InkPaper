/// 非 IO 平台（Web / 测试替身）的空实现。
Future<void> initializePlatformDatabase() async {}

Future<String> resolvePlatformDatabaseDirectory() async {
  throw UnsupportedError('当前平台不支持 SQLite 数据库');
}
