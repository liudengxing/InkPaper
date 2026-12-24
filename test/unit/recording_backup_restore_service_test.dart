// ============================================================
// B3 完整备份导入：还原出来的录音写回 note_recordings（方案 6.3）
//   - 用 lastImportIdMap（asNewNotes 换新 id）把 noteId 改写后入库
//   - 映射里没有的（笔记没落库）不入孤儿行
//   - recordingId 已被本机占用时跳过，不覆盖本机既有录音
//   - asNewNotes 导入后 lastImportIdMap 有 原→新 id
// ============================================================

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/models/note_model.dart';
import 'package:inkpaper/models/note_recording.dart';
import 'package:inkpaper/services/backup_archive_service.dart';
import 'package:inkpaper/services/database_service.dart';
import 'package:inkpaper/services/note_recording_repository.dart';
import 'package:inkpaper/services/recording_backup_restore_service.dart';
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

RestoredRecording _rr(String id, String noteId, {int sort = 0}) =>
    RestoredRecording(
      recordingId: id,
      noteId: noteId,
      relativePath: 'recordings/$id.wav',
      mimeType: 'audio/wav',
      durationMs: 1200,
      byteLength: 4000,
      sha256: 'sha-$id',
      sortOrder: sort,
      transcriptionStatus: 'done',
      createdAt: DateTime(2026, 12, 19),
      modelVersion: 'v1',
    );

void main() {
  late Database db;
  late NoteRecordingRepository repo;

  setUp(() async {
    db = await _openTestDb();
    DatabaseService.debugOverrideDatabase(db);
    repo = NoteRecordingRepository();
  });

  tearDown(() async {
    DatabaseService.debugOverrideDatabase(null);
    await db.close();
  });

  test('idMap 把 noteId 改写成新 id 后写入关联表', () async {
    final n = await RecordingBackupRestoreService().bindRestored(
      restored: [_rr('r1', 'n-old')],
      idMap: {'n-old': 'local_1_0'},
    );
    expect(n, 1);
    final list = await repo.listForNote('local_1_0');
    expect(list.single.recordingId, 'r1');
    expect(list.single.sha256, 'sha-r1');
    expect(await repo.listForNote('n-old'), isEmpty);
  });

  test('映射里没有 → 不入孤儿行', () async {
    final n = await RecordingBackupRestoreService().bindRestored(
      restored: [_rr('r1', 'n-gone')],
      idMap: {'other': 'x'},
    );
    expect(n, 0);
    expect(await repo.getById('r1'), isNull);
  });

  test('recordingId 已被本机占用 → 跳过，不覆盖既有行', () async {
    await repo.save(
      const NoteRecording(
        recordingId: 'r1',
        noteId: 'note-local',
        relativePath: 'recordings/r1.wav',
        durationMs: 999,
        sha256: 'sha-local',
      ),
    );
    final n = await RecordingBackupRestoreService().bindRestored(
      restored: [_rr('r1', 'n-old')],
      idMap: {'n-old': 'note-local'},
    );
    expect(n, 0);
    final got = await repo.getById('r1');
    expect(got!.sha256, 'sha-local');
    expect(got.durationMs, 999);
  });

  test('asNewNotes 导入 → lastImportIdMap 记下原→新 id', () async {
    final ds = DatabaseService();
    final note = Note(
      id: 'note-orig',
      content: '带录音的笔记',
      createdAt: DateTime(2026, 12, 19),
      updatedAt: DateTime(2026, 12, 19),
    );
    final imported = await ds.importNotesFromJson(
      jsonEncode({
        'notes': [note.toJson()],
      }),
    );
    expect(imported, 1);
    expect(ds.lastImportIdMap.containsKey('note-orig'), isTrue);
    expect(ds.lastImportIdMap['note-orig'], isNot('note-orig'));

    final rec = await RecordingBackupRestoreService().bindRestored(
      restored: [_rr('r1', 'note-orig')],
      idMap: ds.lastImportIdMap,
    );
    expect(rec, 1);
    expect(
      (await repo.listForNote(ds.lastImportIdMap['note-orig']!))
          .single
          .recordingId,
      'r1',
    );
  });
}
