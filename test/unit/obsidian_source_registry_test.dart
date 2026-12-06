// OBS-02 · 来源注册表（SQLite）
//
// 真 SQLite（sqflite_common_ffi 内存库）：验的是落库与读回，不是内存里的假对象。
import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/models/obsidian_import_models.dart';
import 'package:inkpaper/services/database_service.dart';
import 'package:inkpaper/services/obsidian_source_registry_store.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

Future<Database> _openTestDb() async {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;
  return databaseFactory.openDatabase(
    inMemoryDatabasePath,
    options: OpenDatabaseOptions(
      version: DatabaseService.schemaVersion,
      singleInstance: false,
      onCreate: (db, version) async {
        await DatabaseService.createSchema(db);
      },
    ),
  );
}

void main() {
  late Database db;
  late DatabaseService database;
  late SqliteObsidianSourceRegistry registry;

  setUp(() async {
    db = await _openTestDb();
    DatabaseService.debugOverrideDatabase(db);
    database = DatabaseService();
    registry = SqliteObsidianSourceRegistry(
      database: database,
      now: () => DateTime(2026, 12, 6, 10),
    );
  });

  tearDown(() async {
    DatabaseService.debugOverrideDatabase(null);
    await db.close();
  });

  test('register 落库，同名重复登记只更新展示名、不改身份', () async {
    final created = await registry.register(
      sourceId: 'vault-a',
      displayName: '我的笔记库',
    );
    expect(created.sourceId, 'vault-a');
    expect(created.displayName, '我的笔记库');

    final renamed = await registry.register(
      sourceId: 'vault-a',
      displayName: '改名后的库',
    );
    expect(renamed.sourceId, 'vault-a');
    expect((await registry.find('vault-a'))!.displayName, '改名后的库');
    expect(await registry.list(), hasLength(1));
  });

  test('空展示名不覆盖已有名字', () async {
    await registry.register(sourceId: 'vault-a', displayName: '保留的名字');
    await registry.register(sourceId: 'vault-a');
    expect((await registry.find('vault-a'))!.displayName, '保留的名字');
  });

  test('非法 sourceId 直接拒绝，不写进身份表', () async {
    expect(
      () => registry.register(sourceId: ' '),
      throwsArgumentError,
    );
    expect(
      () => registry.register(sourceId: 'a|b'),
      throwsArgumentError,
    );
    expect(await registry.list(), isEmpty);
  });

  test('映射按 sourceKey 与来源两个维度读回', () async {
    final path = ObsidianRelativePath.tryParseScanned('目录/a.md')!;
    final binding = ObsidianImportBinding(
      sourceId: 'vault-a',
      relativePath: path,
      localNoteId: 'local_obsidian_x',
      fileFingerprint: 'file-fp',
      contentFingerprint: 'content-fp',
      importedAt: DateTime(2026, 12, 6, 9),
    );
    await registry.saveBinding(binding);

    final byKey = await registry.bindingFor('vault-a|目录/a.md');
    expect(byKey, isNotNull);
    expect(byKey!.localNoteId, 'local_obsidian_x');
    expect(byKey.fileFingerprint, 'file-fp');
    expect(byKey.contentFingerprint, 'content-fp');
    expect(byKey.importedAt, DateTime(2026, 12, 6, 9));

    final bySource = await registry.bindingsForSource('vault-a');
    expect(bySource, hasLength(1));
    expect(await registry.bindingsForSource('vault-b'), isEmpty);
  });

  test('重复保存同一 sourceKey 覆盖为最新映射，不产生第二行', () async {
    final path = ObsidianRelativePath.tryParseScanned('a.md')!;
    for (final fingerprint in <String>['v1', 'v2']) {
      await registry.saveBinding(
        ObsidianImportBinding(
          sourceId: 'vault-a',
          relativePath: path,
          localNoteId: 'local_obsidian_x',
          fileFingerprint: fingerprint,
          importedAt: DateTime(2026, 12, 6, 9),
        ),
      );
    }
    final all = await registry.bindingsForSource('vault-a');
    expect(all, hasLength(1));
    expect(all.single.fileFingerprint, 'v2');
  });

  test('remove 清掉来源与映射，但不动已导入的笔记', () async {
    await registry.register(sourceId: 'vault-a', displayName: '库');
    await registry.saveBinding(
      ObsidianImportBinding(
        sourceId: 'vault-a',
        relativePath: ObsidianRelativePath.tryParseScanned('a.md')!,
        localNoteId: 'local_obsidian_x',
        fileFingerprint: 'fp',
        importedAt: DateTime(2026, 12, 6, 9),
      ),
    );
    await db.insert('notes', <String, Object?>{
      'id': 'local_obsidian_x',
      'content': '正文',
      'createdAt': '2026-12-06T09:00:00.000',
      'updatedAt': '2026-12-06T09:00:00.000',
    });

    await registry.remove('vault-a');

    expect(await registry.find('vault-a'), isNull);
    expect(await registry.bindingsForSource('vault-a'), isEmpty);
    expect(await database.getNoteById('local_obsidian_x'), isNotNull);
  });
}
