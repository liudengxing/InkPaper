// OBS-02 · 来源注册表（SQLite 实现）
//
// 契约见 `obsidian_import_contract.dart` 的 `ObsidianSourceRegistry`。这一层只做
// 身份持久化：来源（sourceId + 展示名）与「已导入记录 → 本地笔记」的映射。
//
// 三个刻意的口径：
// * `register` 已存在时**只更新展示名**，sourceId 一旦确认就不再变；
// * `remove` 只删注册信息与映射，**不动已导入的笔记**（用户删来源不等于删笔记）；
// * `saveBinding` 由调用方在笔记事务成功之后调用，本类不判断业务成败。
import 'package:inkpaper/models/obsidian_import_models.dart';
import 'package:inkpaper/services/database_service.dart';
import 'package:inkpaper/services/obsidian_import_contract.dart';
import 'package:sqflite/sqflite.dart' show ConflictAlgorithm;

/// 落在 `notes.db` 里的来源注册表。
class SqliteObsidianSourceRegistry implements ObsidianSourceRegistry {
  SqliteObsidianSourceRegistry({
    DatabaseService? database,
    DateTime Function()? now,
  })  : _database = database ?? DatabaseService(),
        _now = now ?? DateTime.now;

  final DatabaseService _database;
  final DateTime Function() _now;

  @override
  Future<ObsidianImportSource> register({
    required String sourceId,
    String displayName = '',
  }) async {
    // 先过一遍契约的校验：空 ID / 含 `|` 的 ID 会污染记录身份，不能入库。
    final source = ObsidianImportSource(
      sourceId: sourceId,
      displayName: displayName,
    );
    final db = await _database.database;
    final timestamp = _now().toIso8601String();
    final existing = await db.query(
      DatabaseService.tableObsidianSources,
      columns: const <String>['source_id', 'display_name'],
      where: 'source_id = ?',
      whereArgs: <Object?>[source.sourceId],
      limit: 1,
    );
    if (existing.isEmpty) {
      await db.insert(
        DatabaseService.tableObsidianSources,
        <String, Object?>{
          'source_id': source.sourceId,
          'display_name': source.displayName,
          'created_at': timestamp,
          'last_used_at': timestamp,
        },
        conflictAlgorithm: ConflictAlgorithm.ignore,
      );
      return source;
    }
    if (source.displayName.isNotEmpty &&
        source.displayName != existing.single['display_name']) {
      await db.update(
        DatabaseService.tableObsidianSources,
        <String, Object?>{'display_name': source.displayName},
        where: 'source_id = ?',
        whereArgs: <Object?>[source.sourceId],
      );
    }
    return source;
  }

  @override
  Future<ObsidianImportSource?> find(String sourceId) async {
    final db = await _database.database;
    final rows = await db.query(
      DatabaseService.tableObsidianSources,
      columns: const <String>['source_id', 'display_name'],
      where: 'source_id = ?',
      whereArgs: <Object?>[sourceId],
      limit: 1,
    );
    if (rows.isEmpty) {
      return null;
    }
    return _toSource(rows.first);
  }

  @override
  Future<List<ObsidianImportSource>> list() async {
    final db = await _database.database;
    final rows = await db.query(
      DatabaseService.tableObsidianSources,
      columns: const <String>['source_id', 'display_name'],
      orderBy: 'COALESCE(last_used_at, created_at) DESC, source_id ASC',
    );
    return <ObsidianImportSource>[
      for (final row in rows) _toSource(row),
    ];
  }

  @override
  Future<void> remove(String sourceId) async {
    final db = await _database.database;
    await db.transaction((txn) async {
      await txn.delete(
        DatabaseService.tableObsidianBindings,
        where: 'source_id = ?',
        whereArgs: <Object?>[sourceId],
      );
      await txn.delete(
        DatabaseService.tableObsidianSources,
        where: 'source_id = ?',
        whereArgs: <Object?>[sourceId],
      );
    });
  }

  @override
  Future<ObsidianImportBinding?> bindingFor(String sourceKey) async {
    final db = await _database.database;
    final rows = await db.query(
      DatabaseService.tableObsidianBindings,
      where: 'source_key = ?',
      whereArgs: <Object?>[sourceKey],
      limit: 1,
    );
    if (rows.isEmpty) {
      return null;
    }
    return _toBinding(rows.first);
  }

  @override
  Future<List<ObsidianImportBinding>> bindingsForSource(String sourceId) async {
    final db = await _database.database;
    final rows = await db.query(
      DatabaseService.tableObsidianBindings,
      where: 'source_id = ?',
      whereArgs: <Object?>[sourceId],
    );
    return <ObsidianImportBinding>[
      for (final row in rows) _toBinding(row),
    ];
  }

  @override
  Future<void> saveBinding(ObsidianImportBinding binding) async {
    final db = await _database.database;
    await db.insert(
      DatabaseService.tableObsidianBindings,
      <String, Object?>{
        'source_key': binding.sourceKey,
        'source_id': binding.sourceId,
        'relative_path': binding.relativePath.value,
        'local_note_id': binding.localNoteId,
        'file_fingerprint': binding.fileFingerprint,
        'content_fingerprint': binding.contentFingerprint,
        'imported_at': binding.importedAt.toIso8601String(),
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
    await db.update(
      DatabaseService.tableObsidianSources,
      <String, Object?>{'last_used_at': _now().toIso8601String()},
      where: 'source_id = ?',
      whereArgs: <Object?>[binding.sourceId],
    );
  }

  /// 批量保存来源映射：单事务 + batch 落库，并只刷新一次来源的 last_used_at。
  Future<void> saveBindings(Iterable<ObsidianImportBinding> bindings) async {
    final list = bindings.toList(growable: false);
    if (list.isEmpty) {
      return;
    }
    final db = await _database.database;
    final timestamp = _now().toIso8601String();
    final sourceIds = <String>{};
    await db.transaction((txn) async {
      final batch = txn.batch();
      for (final binding in list) {
        sourceIds.add(binding.sourceId);
        batch.insert(
          DatabaseService.tableObsidianBindings,
          <String, Object?>{
            'source_key': binding.sourceKey,
            'source_id': binding.sourceId,
            'relative_path': binding.relativePath.value,
            'local_note_id': binding.localNoteId,
            'file_fingerprint': binding.fileFingerprint,
            'content_fingerprint': binding.contentFingerprint,
            'imported_at': binding.importedAt.toIso8601String(),
          },
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
      for (final sourceId in sourceIds) {
        batch.update(
          DatabaseService.tableObsidianSources,
          <String, Object?>{'last_used_at': timestamp},
          where: 'source_id = ?',
          whereArgs: <Object?>[sourceId],
        );
      }
      await batch.commit(noResult: true);
    });
  }

  /// 合并备份里的来源与映射。已有项保留，指向不存在笔记的映射跳过。
  Future<void> restoreBackup({
    required Iterable<ObsidianImportSource> sources,
    required Iterable<ObsidianImportBinding> bindings,
    required bool asNewNotes,
  }) async {
    if (asNewNotes) {
      return;
    }
    final sourcesById = <String, ObsidianImportSource>{};
    for (final source in sources) {
      sourcesById.putIfAbsent(source.sourceId, () => source);
    }
    if (sourcesById.isEmpty) {
      return;
    }

    final db = await _database.database;
    final timestamp = _now().toIso8601String();
    await db.transaction((txn) async {
      final noteRows = await txn.query('notes', columns: const <String>['id']);
      final noteIds = <String>{
        for (final row in noteRows)
          if ((row['id']?.toString() ?? '').isNotEmpty) row['id'].toString(),
      };

      for (final source in sourcesById.values) {
        await txn.insert(
          DatabaseService.tableObsidianSources,
          <String, Object?>{
            'source_id': source.sourceId,
            'display_name': source.displayName,
            'created_at': timestamp,
            'last_used_at': timestamp,
          },
          conflictAlgorithm: ConflictAlgorithm.ignore,
        );
      }

      for (final binding in bindings) {
        if (!sourcesById.containsKey(binding.sourceId) ||
            !noteIds.contains(binding.localNoteId)) {
          continue;
        }
        await txn.insert(
          DatabaseService.tableObsidianBindings,
          <String, Object?>{
            'source_key': binding.sourceKey,
            'source_id': binding.sourceId,
            'relative_path': binding.relativePath.value,
            'local_note_id': binding.localNoteId,
            'file_fingerprint': binding.fileFingerprint,
            'content_fingerprint': binding.contentFingerprint,
            'imported_at': binding.importedAt.toIso8601String(),
          },
          conflictAlgorithm: ConflictAlgorithm.ignore,
        );
      }
    });
  }

  ObsidianImportSource _toSource(Map<String, Object?> row) {
    return ObsidianImportSource(
      sourceId: (row['source_id'] as String?) ?? '',
      displayName: (row['display_name'] as String?) ?? '',
    );
  }

  ObsidianImportBinding _toBinding(Map<String, Object?> row) {
    final rawPath = (row['relative_path'] as String?) ?? '';
    final relativePath = ObsidianRelativePath.tryParseScanned(rawPath);
    if (relativePath == null) {
      // 映射行坏了要明确报错：悄悄换成一个空路径会让下一次查重命中错误的记录。
      throw StateError('Obsidian 导入映射里的相对路径非法：$rawPath');
    }
    return ObsidianImportBinding(
      sourceId: (row['source_id'] as String?) ?? '',
      relativePath: relativePath,
      localNoteId: (row['local_note_id'] as String?) ?? '',
      fileFingerprint: (row['file_fingerprint'] as String?) ?? '',
      contentFingerprint: (row['content_fingerprint'] as String?) ?? '',
      importedAt: DateTime.tryParse((row['imported_at'] as String?) ?? '') ??
          DateTime.fromMillisecondsSinceEpoch(0),
    );
  }
}
