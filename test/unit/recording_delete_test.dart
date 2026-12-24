// ============================================================
// B2 「只删除录音」：单段删除的行为
//   删掉一行的 note_recordings + 文件，其他录音不动，文字不受影响
// ============================================================

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/models/note_recording.dart';
import 'package:inkpaper/services/database_service.dart';
import 'package:inkpaper/services/note_recording_repository.dart';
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

  setUp(() async {
    db = await _openTestDb();
    DatabaseService.debugOverrideDatabase(db);
    repo = NoteRecordingRepository();
    tmp = await Directory.systemTemp.createTemp('inkpaper_delrec_');
    storage = RecordingStorageService(documentsDirectory: () async => tmp);
  });

  tearDown(() async {
    DatabaseService.debugOverrideDatabase(null);
    await db.close();
    if (await tmp.exists()) {
      await tmp.delete(recursive: true);
    }
  });

  Future<NoteRecording> add(String id, String noteId, {int sort = 0}) async {
    final rec = NoteRecording(
      recordingId: id,
      noteId: noteId,
      relativePath: RecordingStorageService.relativePathFor(id),
      durationMs: 1000,
      byteLength: 100,
      sortOrder: sort,
    );
    await repo.save(rec);
    final f = await storage.newRecordingFile(id);
    await f.writeAsBytes(List<int>.filled(100, 7));
    return rec;
  }

  test('删掉一段：只有那段的记录和文件没了，其他段完好', () async {
    await add('r1', 'n1');
    await add('r2', 'n1', sort: 1);
    await add('r3', 'n1', sort: 2);

    // 模拟 _doDelete：先删表行，再删文件
    await repo.delete('r2');
    await storage.delete(RecordingStorageService.relativePathFor('r2'));

    final rows = await repo.listForNote('n1');
    expect(rows.map((r) => r.recordingId), ['r1', 'r3']);
    expect(await storage.exists('recordings/r2.wav'), isFalse);
    expect(await storage.exists('recordings/r1.wav'), isTrue);
    expect(await storage.exists('recordings/r3.wav'), isTrue);
  });

  test('删到只剩零段 → listForNote 空；重新读仍一致（重启一致）', () async {
    await add('r1', 'n1');
    await repo.delete('r1');
    await storage.delete(RecordingStorageService.relativePathFor('r1'));
    expect(await repo.listForNote('n1'), isEmpty);
    expect(await repo.summaryForNote('n1'), (count: 0, totalDurationMs: 0));
  });

  test('note_recordings 行不存被改过的文字 → 删录音不动正文', () async {
    // 文字在 notes 表里；删除录音路径只碰 note_recordings + 文件
    await db.insert('notes', <String, Object?>{
      'id': 'n1',
      'content': '用户改过分词的正文',
      'createdAt': '2026-12-19T00:00:00.000',
      'updatedAt': '2026-12-19T00:00:00.000',
    });
    await add('r1', 'n1');
    await repo.delete('r1');

    final row = await db.query('notes', where: 'id = ?', whereArgs: ['n1']);
    expect(row.single['content'], '用户改过分词的正文');
  });
}
