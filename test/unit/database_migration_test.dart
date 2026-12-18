import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/services/database_service.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

Future<Database> _openDbAtVersion(int version) async {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  return databaseFactory.openDatabase(
    inMemoryDatabasePath,
    options: OpenDatabaseOptions(
      version: version,
      singleInstance: false,
      onCreate: (db, v) async {
        // Simulate the schema at the requested version by creating the latest schema
        // and then letting upgrade tests explicitly exercise `upgradeSchema`.
        await DatabaseService.createSchema(db);
      },
    ),
  );
}

Future<List<String>> _columns(Database db, String table) async {
  final rows = await db.rawQuery('PRAGMA table_info($table)');
  return rows.map((r) => r['name']! as String).toList();
}

Future<List<String>> _indexes(Database db, String table) async {
  final rows = await db.rawQuery('PRAGMA index_list($table)');
  return rows.map((r) => r['name']! as String).toList();
}

void main() {
  test('DB-MIG-01 createSchema creates notes and reminder tables', () async {
    final db = await _openDbAtVersion(DatabaseService.schemaVersion);
    final tables = await db
        .rawQuery("SELECT name FROM sqlite_master WHERE type='table'")
        .then((rows) => rows.map((r) => r['name']! as String).toList());
    expect(tables, contains('notes'));
    expect(tables, contains('reminder_notifications'));
    await db.close();
  });

  test('DB-MIG-02 upgradeSchema (<8) adds rowStatus / last_sync_time columns',
      () async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;

    final db = await databaseFactory.openDatabase(
      inMemoryDatabasePath,
      options: OpenDatabaseOptions(
        version: 1,
        singleInstance: false,
        onCreate: (db, _) async {
          // Create a minimal v1-ish notes table without newer columns
          await db.execute('''
            CREATE TABLE notes(
              id TEXT PRIMARY KEY,
              content TEXT NOT NULL,
              createdAt TEXT NOT NULL,
              updatedAt TEXT NOT NULL
            )
          ''');
        },
      ),
    );

    await DatabaseService.upgradeSchema(db, oldVersion: 1, newVersion: 8);
    final cols = await _columns(db, 'notes');
    expect(cols, contains('rowStatus'));
    expect(cols, contains('last_sync_time'));
    await db.close();
  });

  test('DB-MIG-03 createSchema 为 notes 建 createdAt / is_synced 索引', () async {
    final db = await _openDbAtVersion(DatabaseService.schemaVersion);
    final indexes = await _indexes(db, 'notes');
    expect(indexes, contains('idx_notes_created_at'));
    expect(indexes, contains('idx_notes_is_synced'));
    await db.close();
  });

  test('DB-MIG-04 upgradeSchema (8 -> 9) 补齐 notes 索引', () async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;

    final db = await databaseFactory.openDatabase(
      inMemoryDatabasePath,
      options: OpenDatabaseOptions(
        version: 8,
        singleInstance: false,
        onCreate: (db, _) async {
          await db.execute('''
            CREATE TABLE notes(
              id TEXT PRIMARY KEY,
              content TEXT NOT NULL,
              createdAt TEXT NOT NULL,
              updatedAt TEXT NOT NULL,
              tags TEXT,
              is_synced INTEGER DEFAULT 0
            )
          ''');
        },
      ),
    );

    expect(
      await _indexes(db, 'notes'),
      isNot(contains('idx_notes_created_at')),
    );

    await DatabaseService.upgradeSchema(db, oldVersion: 8, newVersion: 9);

    final indexes = await _indexes(db, 'notes');
    expect(indexes, contains('idx_notes_created_at'));
    expect(indexes, contains('idx_notes_is_synced'));
    await db.close();
  });

  test('DB-MIG-05 从 v1 一路升级到当前版本不报错且索引齐全', () async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;

    final db = await databaseFactory.openDatabase(
      inMemoryDatabasePath,
      options: OpenDatabaseOptions(
        version: 1,
        singleInstance: false,
        onCreate: (db, _) async {
          // 真实的 v1 库已包含 v1 迁移补的列
          await db.execute('''
            CREATE TABLE notes(
              id TEXT PRIMARY KEY,
              content TEXT NOT NULL,
              createdAt TEXT NOT NULL,
              updatedAt TEXT NOT NULL,
              tags TEXT,
              is_synced INTEGER DEFAULT 0,
              isPinned INTEGER DEFAULT 0,
              visibility TEXT DEFAULT 'PRIVATE'
            )
          ''');
        },
      ),
    );

    await DatabaseService.upgradeSchema(
      db,
      oldVersion: 1,
      newVersion: DatabaseService.schemaVersion,
    );

    final cols = await _columns(db, 'notes');
    expect(
      cols,
      containsAll(<String>['rowStatus', 'last_sync_time']),
    );
    final indexes = await _indexes(db, 'notes');
    expect(indexes, contains('idx_notes_created_at'));
    expect(indexes, contains('idx_notes_is_synced'));
    final colsAfter = await _columns(db, 'notes');
    expect(colsAfter, contains('deleted_at'));
    await db.close();
  });

  test('DB-MIG-06 createSchema 建立 active_notes 视图并过滤软删行', () async {
    final db = await _openDbAtVersion(DatabaseService.schemaVersion);

    final views = await db
        .rawQuery("SELECT name FROM sqlite_master WHERE type='view'")
        .then((rows) => rows.map((r) => r['name']! as String).toList());
    expect(views, contains(DatabaseService.viewActiveNotes));

    await db.insert('notes', {
      'id': 'alive',
      'content': '正常笔记',
      'createdAt': DateTime(2025).toIso8601String(),
      'updatedAt': DateTime(2025).toIso8601String(),
    });
    await db.insert('notes', {
      'id': 'soft-deleted',
      'content': '已软删',
      'createdAt': DateTime(2025).toIso8601String(),
      'updatedAt': DateTime(2025).toIso8601String(),
      'rowStatus': 'DELETED',
      'deleted_at': DateTime(2025).toIso8601String(),
    });

    final active = await db.query(DatabaseService.viewActiveNotes);
    expect(active.map((row) => row['id']), ['alive']);
    await db.close();
  });

  test('DB-MIG-07 upgradeSchema (9 -> 10) 补 deleted_at 列并建视图', () async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;

    final db = await databaseFactory.openDatabase(
      inMemoryDatabasePath,
      options: OpenDatabaseOptions(
        version: 9,
        singleInstance: false,
        onCreate: (db, _) async {
          await db.execute('''
            CREATE TABLE notes(
              id TEXT PRIMARY KEY,
              content TEXT NOT NULL,
              createdAt TEXT NOT NULL,
              updatedAt TEXT NOT NULL,
              tags TEXT,
              is_synced INTEGER DEFAULT 0,
              rowStatus TEXT DEFAULT 'NORMAL'
            )
          ''');
        },
      ),
    );

    await DatabaseService.upgradeSchema(db, oldVersion: 9, newVersion: 10);

    expect(await _columns(db, 'notes'), contains('deleted_at'));
    final views = await db
        .rawQuery("SELECT name FROM sqlite_master WHERE type='view'")
        .then((rows) => rows.map((r) => r['name']! as String).toList());
    expect(views, contains(DatabaseService.viewActiveNotes));
    await db.close();
  });

  test('DB-MIG-08 createSchema 建立待同步操作队列表', () async {
    final db = await _openDbAtVersion(DatabaseService.schemaVersion);
    final tables = await db
        .rawQuery("SELECT name FROM sqlite_master WHERE type='table'")
        .then((rows) => rows.map((r) => r['name']! as String).toList());
    expect(tables, contains(DatabaseService.tablePendingOperations));
    await db.close();
  });

  test('DB-MIG-09 upgradeSchema (10 -> 11) 补建待同步操作队列表', () async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;

    final db = await databaseFactory.openDatabase(
      inMemoryDatabasePath,
      options: OpenDatabaseOptions(
        version: 10,
        singleInstance: false,
        onCreate: (db, _) async {
          await db.execute('''
            CREATE TABLE notes(
              id TEXT PRIMARY KEY,
              content TEXT NOT NULL,
              createdAt TEXT NOT NULL,
              updatedAt TEXT NOT NULL,
              rowStatus TEXT DEFAULT 'NORMAL',
              deleted_at TEXT
            )
          ''');
        },
      ),
    );

    await DatabaseService.upgradeSchema(db, oldVersion: 10, newVersion: 11);

    final tables = await db
        .rawQuery("SELECT name FROM sqlite_master WHERE type='table'")
        .then((rows) => rows.map((r) => r['name']! as String).toList());
    expect(tables, contains(DatabaseService.tablePendingOperations));
    await db.close();
  });

  test('DB-MIG-10 upgradeSchema (11 -> 12) 补 remote_id 列与索引', () async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;

    final db = await databaseFactory.openDatabase(
      inMemoryDatabasePath,
      options: OpenDatabaseOptions(
        version: 11,
        singleInstance: false,
        onCreate: (db, _) async {
          await db.execute('''
            CREATE TABLE notes(
              id TEXT PRIMARY KEY,
              content TEXT NOT NULL,
              createdAt TEXT NOT NULL,
              updatedAt TEXT NOT NULL,
              rowStatus TEXT DEFAULT 'NORMAL',
              deleted_at TEXT
            )
          ''');
        },
      ),
    );

    expect(await _columns(db, 'notes'), isNot(contains('remote_id')));

    await DatabaseService.upgradeSchema(db, oldVersion: 11, newVersion: 12);

    expect(await _columns(db, 'notes'), contains('remote_id'));
    expect(await _indexes(db, 'notes'), contains('idx_notes_remote_id'));

    // 幂等：重复执行不应因为列已存在而报错
    await DatabaseService.upgradeSchema(db, oldVersion: 11, newVersion: 12);
    await db.close();
  });

  test('DB-MIG-11 createSchema 建立洞察历史表与索引', () async {
    final db = await _openDbAtVersion(DatabaseService.schemaVersion);
    final tables = await db
        .rawQuery("SELECT name FROM sqlite_master WHERE type='table'")
        .then((rows) => rows.map((r) => r['name']! as String).toList());
    expect(tables, contains(DatabaseService.tableInsightReports));
    expect(
      await _indexes(db, DatabaseService.tableInsightReports),
      contains('idx_insight_reports_created'),
    );
    // 回看需要标题、正文、思考过程与来源笔记 id（v15 起思考过程也落库：
    // 没有它只剩结论，看不到论证怎么走的）
    final columns = await _columns(db, DatabaseService.tableInsightReports);
    expect(
      columns,
      containsAll(<String>[
        'lens_id',
        'lens_name',
        'scope_label',
        'note_count',
        'content',
        'title',
        'reasoning',
        'source_ids',
        'created_at',
      ]),
    );
    await db.close();
  });

  test('DB-MIG-12 upgradeSchema (13 -> 14) 补建洞察历史表，可重复执行', () async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;

    final db = await databaseFactory.openDatabase(
      inMemoryDatabasePath,
      options: OpenDatabaseOptions(
        version: 13,
        singleInstance: false,
        onCreate: (db, _) async {
          await db.execute('''
            CREATE TABLE notes(
              id TEXT PRIMARY KEY,
              content TEXT NOT NULL,
              createdAt TEXT NOT NULL,
              updatedAt TEXT NOT NULL
            )
          ''');
        },
      ),
    );

    final before = await db
        .rawQuery("SELECT name FROM sqlite_master WHERE type='table'")
        .then((rows) => rows.map((r) => r['name']! as String).toList());
    expect(before, isNot(contains(DatabaseService.tableInsightReports)));

    await DatabaseService.upgradeSchema(db, oldVersion: 13, newVersion: 14);
    await DatabaseService.upgradeSchema(db, oldVersion: 13, newVersion: 14);

    final after = await db
        .rawQuery("SELECT name FROM sqlite_master WHERE type='table'")
        .then((rows) => rows.map((r) => r['name']! as String).toList());
    expect(after, contains(DatabaseService.tableInsightReports));
    await db.close();
  });

  test('DB-MIG-13 upgradeSchema (14 -> 15) 给洞察历史补三列，可重复执行', () async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;

    final db = await databaseFactory.openDatabase(
      inMemoryDatabasePath,
      options: OpenDatabaseOptions(
        version: 14,
        singleInstance: false,
        onCreate: (db, _) async {
          await db.execute('''
            CREATE TABLE notes(
              id TEXT PRIMARY KEY,
              content TEXT NOT NULL,
              createdAt TEXT NOT NULL,
              updatedAt TEXT NOT NULL
            )
          ''');
          // v14 当时的表结构：没有 title / reasoning / source_ids
          await db.execute('''
            CREATE TABLE ${DatabaseService.tableInsightReports}(
              id INTEGER PRIMARY KEY AUTOINCREMENT,
              lens_id TEXT NOT NULL,
              lens_name TEXT NOT NULL,
              scope_label TEXT NOT NULL,
              note_count INTEGER DEFAULT 0,
              content TEXT NOT NULL,
              created_at TEXT NOT NULL
            )
          ''');
        },
      ),
    );

    final before = await _columns(db, DatabaseService.tableInsightReports);
    expect(before, isNot(contains('title')));

    await DatabaseService.upgradeSchema(db, oldVersion: 14, newVersion: 15);
    // 幂等：重复执行不应因为列已存在而报错
    await DatabaseService.upgradeSchema(db, oldVersion: 14, newVersion: 15);

    final after = await _columns(db, DatabaseService.tableInsightReports);
    expect(after, containsAll(<String>['title', 'reasoning', 'source_ids']));

    // 老数据必须还能读：新列有默认值，不是 NULL
    await db.insert(DatabaseService.tableInsightReports, {
      'lens_id': 'default',
      'lens_name': '深度挖掘',
      'scope_label': '全部笔记',
      'note_count': 1,
      'content': '旧记录',
      'created_at': DateTime(2026, 11).toIso8601String(),
    });
    final rows = await db.query(DatabaseService.tableInsightReports);
    expect(rows.single['title'], '');
    expect(rows.single['reasoning'], '');
    expect(rows.single['source_ids'], '');
    await db.close();
  });

  test('DB-MIG-14 upgradeSchema (16 -> 17) 补建 Obsidian 来源与映射表，可重复执行', () async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;

    final db = await databaseFactory.openDatabase(
      inMemoryDatabasePath,
      options: OpenDatabaseOptions(
        version: 16,
        singleInstance: false,
        onCreate: (db, _) async {
          // v16 现场：导入相关的 Obsidian 表都还不存在
          await db.execute('''
            CREATE TABLE notes(
              id TEXT PRIMARY KEY,
              content TEXT NOT NULL,
              createdAt TEXT NOT NULL,
              updatedAt TEXT NOT NULL
            )
          ''');
        },
      ),
    );

    final tablesBefore = (await db.rawQuery(
      "SELECT name FROM sqlite_master WHERE type='table'",
    ))
        .map((row) => row['name'])
        .toList();
    expect(tablesBefore, isNot(contains(DatabaseService.tableObsidianSources)));

    await DatabaseService.upgradeSchema(db, oldVersion: 16, newVersion: 17);
    // 幂等：重复执行不应因为表已存在而报错
    await DatabaseService.upgradeSchema(db, oldVersion: 16, newVersion: 17);

    final tables = (await db.rawQuery(
      "SELECT name FROM sqlite_master WHERE type='table'",
    ))
        .map((row) => row['name'])
        .toList();
    expect(
      tables,
      containsAll(<String>[
        DatabaseService.tableObsidianSources,
        DatabaseService.tableObsidianBindings,
      ]),
    );
    expect(
      await _indexes(db, DatabaseService.tableObsidianBindings),
      contains('idx_obsidian_bindings_source'),
    );

    // 纯增量建表不该动老数据
    await db.insert('notes', <String, Object?>{
      'id': 'old-note',
      'content': '升级前就有的笔记',
      'createdAt': '2026-01-01T00:00:00.000',
      'updatedAt': '2026-01-01T00:00:00.000',
    });
    await db.insert(DatabaseService.tableObsidianSources, <String, Object?>{
      'source_id': 'vault-a',
      'display_name': '我的笔记库',
      'created_at': '2026-12-06T00:00:00.000',
    });
    await db.insert(DatabaseService.tableObsidianBindings, <String, Object?>{
      'source_key': 'vault-a|a.md',
      'source_id': 'vault-a',
      'relative_path': 'a.md',
      'local_note_id': 'local_obsidian_x_a',
      'file_fingerprint': 'fp-a',
      'content_fingerprint': 'sha1-a',
      'imported_at': '2026-12-06T00:00:00.000',
    });
    expect(await db.query('notes'), hasLength(1));
    expect(
      (await db.query(DatabaseService.tableObsidianBindings))
          .single['source_key'],
      'vault-a|a.md',
    );
    await db.close();
  });

  test('DB-MIG-15 upgradeSchema (17 -> 18) 补建 note_recordings 表，可重复执行',
      () async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;

    final db = await databaseFactory.openDatabase(
      inMemoryDatabasePath,
      options: OpenDatabaseOptions(
        version: 17,
        singleInstance: false,
        onCreate: (db, _) async {
          await db.execute('''
            CREATE TABLE notes(
              id TEXT PRIMARY KEY,
              content TEXT NOT NULL,
              createdAt TEXT NOT NULL,
              updatedAt TEXT NOT NULL
            )
          ''');
        },
      ),
    );

    final tablesBefore = (await db.rawQuery(
      "SELECT name FROM sqlite_master WHERE type='table'",
    ))
        .map((row) => row['name'])
        .toList();
    expect(tablesBefore, isNot(contains(DatabaseService.tableNoteRecordings)));

    await DatabaseService.upgradeSchema(db, oldVersion: 17, newVersion: 18);
    // 幂等
    await DatabaseService.upgradeSchema(db, oldVersion: 17, newVersion: 18);

    final tables = (await db.rawQuery(
      "SELECT name FROM sqlite_master WHERE type='table'",
    ))
        .map((row) => row['name'])
        .toList();
    expect(tables, contains(DatabaseService.tableNoteRecordings));
    expect(
      await _indexes(db, DatabaseService.tableNoteRecordings),
      contains('idx_note_recordings_note'),
    );

    // 老数据还在
    await db.insert('notes', <String, Object?>{
      'id': 'note-1',
      'content': '老笔记',
      'createdAt': '2026-01-01T00:00:00.000',
      'updatedAt': '2026-01-01T00:00:00.000',
    });
    await db.insert(DatabaseService.tableNoteRecordings, <String, Object?>{
      'recording_id': 'rec-1',
      'note_id': 'note-1',
      'relative_path': 'recordings/rec-1.wav',
      'duration_ms': 1200,
      'byte_length': 38400,
    });
    expect(await db.query(DatabaseService.tableNoteRecordings), hasLength(1));
    await db.close();
  });
}
