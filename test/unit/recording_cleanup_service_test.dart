// ============================================================
// B3 「最近删除 → 永久删除」时录音的连带清理（6.2 第 5 条）
//   - 软删（进最近删除）：录音保留、恢复后仍在
//   - 彻底删除（单条 / 批量 / 到期）：录音行 + 文件一起清掉
//   - 孤儿清扫：没行引用的录音文件要能被扫掉
// ============================================================

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/models/note_recording.dart';
import 'package:inkpaper/services/database_service.dart';
import 'package:inkpaper/services/note_recording_repository.dart';
import 'package:inkpaper/services/recording_cleanup_service.dart';
import 'package:inkpaper/services/recording_storage_service.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

Future<Database> _openTestDb() async {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;
  return databaseFactory.openDatabase(
    inMemoryDatabasePath,
    options: OpenDatabaseOptions(
      version: DatabaseService.schemaVersion,
      singleInstance: false,
      onCreate: (db, v) async {
        await DatabaseService.createSchema(db);
      },
    ),
  );
}

void main() {
  late Database db;
  late Directory tmp;
  late NoteRecordingRepository repo;
  late RecordingStorageService storage;
  late RecordingCleanupService cleanup;

  setUp(() async {
    db = await _openTestDb();
    DatabaseService.debugOverrideDatabase(db);
    repo = NoteRecordingRepository();
    tmp = await Directory.systemTemp.createTemp('inkpaper_cleanclew_');
    storage = RecordingStorageService(documentsDirectory: () async => tmp);
    cleanup = RecordingCleanupService(repository: repo, storage: storage);
  });

  tearDown(() async {
    DatabaseService.debugOverrideDatabase(null);
    await db.close();
    if (await tmp.exists()) {
      await tmp.delete(recursive: true);
    }
  });

  Future<void> addRec(String id, String noteId, {int sort = 0}) async {
    await repo.save(
      NoteRecording(
        recordingId: id,
        noteId: noteId,
        relativePath: RecordingStorageService.relativePathFor(id),
        durationMs: 1000,
        byteLength: 100,
        sortOrder: sort,
      ),
    );
    final f = await storage.newRecordingFile(id);
    await f.writeAsBytes(List<int>.filled(100, 7));
  }

  Future<void> addNote(
    String id, {
    String rowStatus = 'NORMAL',
    String? deletedAt,
  }) async {
    await db.insert('notes', <String, Object?>{
      'id': id,
      'content': '正文 $id',
      'createdAt': '2026-12-19T00:00:00.000',
      'updatedAt': '2026-12-19T00:00:00.000',
      'rowStatus': rowStatus,
      'deleted_at': deletedAt,
    });
  }

  test('软删（最近删除）保留录音；恢复后录音还在', () async {
    await addNote('n1');
    await addRec('r1', 'n1');
    await addRec('r2', 'n1', sort: 1);

    final ds = DatabaseService();
    await ds.softDeleteNote('n1');

    expect((await repo.listForNote('n1')).length, 2);
    expect(await storage.exists('recordings/r1.wav'), isTrue);

    await ds.restoreDeletedNote('n1');
    expect((await repo.listForNote('n1')).length, 2);
    expect(await storage.exists('recordings/r2.wav'), isTrue);
  });

  test('彻底删除一条：该笔记录音行 + 文件全没，其它笔记录音不动', () async {
    await addNote(
      'n1',
      rowStatus: 'DELETED',
      deletedAt: '2026-12-19T00:00:00.000',
    );
    await addNote('n2');
    await addRec('r1', 'n1');
    await addRec('r2', 'n1', sort: 1);
    await addRec('r9', 'n2');

    await DatabaseService().purgeDeletedNote('n1');
    final removed = await cleanup.purgeForNotes(['n1']);

    expect(removed, 2);
    expect(await repo.listForNote('n1'), isEmpty);
    expect(await storage.exists('recordings/r1.wav'), isFalse);
    expect(await storage.exists('recordings/r2.wav'), isFalse);
    // 别的笔记不受影响
    expect((await repo.listForNote('n2')).length, 1);
    expect(await storage.exists('recordings/r9.wav'), isTrue);
  });

  test('清空最近删除：多条笔记的录音都清掉', () async {
    await addNote(
      'n1',
      rowStatus: 'DELETED',
      deletedAt: '2026-12-19T00:00:00.000',
    );
    await addNote(
      'n2',
      rowStatus: 'DELETED',
      deletedAt: '2026-12-19T00:00:00.000',
    );
    await addRec('r1', 'n1');
    await addRec('r2', 'n2');

    await DatabaseService().purgeAllDeletedNotes();
    final removed = await cleanup.purgeForNotes(['n1', 'n2']);

    expect(removed, 2);
    expect(await repo.listAll(), isEmpty);
    expect(await storage.exists('recordings/r1.wav'), isFalse);
    expect(await storage.exists('recordings/r2.wav'), isFalse);
  });

  test('到期清理：getDeletedNoteIdsOlderThan 找出过期 id，然后清录音', () async {
    await addNote(
      'n1',
      rowStatus: 'DELETED',
      deletedAt: '2020-01-01T00:00:00.000',
    );
    await addNote(
      'n2',
      rowStatus: 'DELETED',
      deletedAt: '2026-12-18T00:00:00.000',
    );
    await addRec('r1', 'n1');
    await addRec('r2', 'n2');

    final ds = DatabaseService();
    final ids = await ds.getDeletedNoteIdsOlderThan(const Duration(days: 30));
    expect(ids, ['n1']);

    await ds.purgeDeletedNotesOlderThan(const Duration(days: 30));
    await cleanup.purgeForNotes(ids);

    expect(await repo.listForNote('n1'), isEmpty);
    expect(await storage.exists('recordings/r1.wav'), isFalse);
    // 没到期的还在
    expect((await repo.listForNote('n2')).length, 1);
    expect(await storage.exists('recordings/r2.wav'), isTrue);
  });

  test('孤儿清扫：数据库没行的录音文件被扫掉，有行的保留', () async {
    await addNote('n1');
    await addRec('r1', 'n1');
    final orphan = await storage.newRecordingFile('orphan1');
    await orphan.writeAsBytes(List<int>.filled(10, 0));

    final removed = await cleanup.sweepOrphanFiles();

    expect(removed, ['orphan1.wav']);
    expect(await storage.exists('recordings/orphan1.wav'), isFalse);
    expect(await storage.exists('recordings/r1.wav'), isTrue);
  });
}
