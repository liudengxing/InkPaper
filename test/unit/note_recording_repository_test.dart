// ============================================================
// B2 note_recordings：NoteRecordingRepository 的 CRUD 行为
// ============================================================

import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/models/note_recording.dart';
import 'package:inkpaper/services/database_service.dart';
import 'package:inkpaper/services/note_recording_repository.dart';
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

NoteRecording _rec(String id, String noteId, {int sort = 0, int ms = 1000}) =>
    NoteRecording(
      recordingId: id,
      noteId: noteId,
      relativePath: 'recordings/$id.wav',
      durationMs: ms,
      byteLength: ms * 32,
      sha256: 'sha-$id',
      createdAt: DateTime(2026, 12, 19),
      sortOrder: sort,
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

  test('save 后 listForNote 按 sort_order 排序返回', () async {
    await repo.save(_rec('r2', 'n1', sort: 2));
    await repo.save(_rec('r1', 'n1', sort: 1));
    await repo.save(_rec('rx', 'n2'));

    final list = await repo.listForNote('n1');
    expect(list.map((r) => r.recordingId), ['r1', 'r2']);
    expect(list.first.durationMs, 1000);
    expect(list.first.sha256, 'sha-r1');
  });

  test('save 再次同 id 是更新而非重复', () async {
    await repo.save(_rec('r1', 'n1'));
    await repo.save(_rec('r1', 'n1', ms: 2000));
    final list = await repo.listForNote('n1');
    expect(list, hasLength(1));
    expect(list.first.durationMs, 2000);
  });

  test('delete 只删一段；deleteAllForNote 删整条笔记的', () async {
    await repo.save(_rec('r1', 'n1'));
    await repo.save(_rec('r2', 'n1'));
    await repo.save(_rec('r3', 'n2'));

    await repo.delete('r1');
    expect((await repo.listForNote('n1')).map((r) => r.recordingId), ['r2']);

    await repo.deleteAllForNote('n1');
    expect(await repo.listForNote('n1'), isEmpty);
    expect(await repo.listForNote('n2'), hasLength(1));
  });

  test('summaryForNote 返回数量与总时长', () async {
    await repo.save(_rec('r1', 'n1', ms: 1500));
    await repo.save(_rec('r2', 'n1', ms: 2500));

    final s = await repo.summaryForNote('n1');
    expect(s.count, 2);
    expect(s.totalDurationMs, 4000);
    final empty = await repo.summaryForNote('n-nothing');
    expect(empty.count, 0);
    expect(empty.totalDurationMs, 0);
  });

  test('nextSortOrder 取最大 +1', () async {
    expect(await repo.nextSortOrder('n1'), 0);
    await repo.save(_rec('r1', 'n1'));
    expect(await repo.nextSortOrder('n1'), 1);
    await repo.save(_rec('r2', 'n1', sort: 5));
    expect(await repo.nextSortOrder('n1'), 6);
  });

  test('getById 未找到返回 null', () async {
    await repo.save(_rec('r1', 'n1'));
    final got = await repo.getById('r1');
    expect(got!.noteId, 'n1');
    expect(await repo.getById('missing'), isNull);
  });

  // B3 验收「多段」：模拟 note_editor._bindPendingRecordings 的保存循环——
  // 每段都取 nextSortOrder(noteId) 再 save，两段应各自落库、sort_order 递增、顺序稳定。
  test('多段录音按 _bindPendingRecordings 循环保存：两段都在且 sort_order 递增', () async {
    // 第一段
    await repo.save(_rec('seg-1', 'n1', sort: await repo.nextSortOrder('n1')));
    // 第二段
    await repo.save(_rec('seg-2', 'n1', sort: await repo.nextSortOrder('n1')));

    final list = await repo.listForNote('n1');
    expect(list.map((r) => r.recordingId), ['seg-1', 'seg-2']);
    expect(list.map((r) => r.sortOrder), [0, 1]);
    // 两段各自独立，删一段另一段仍在
    await repo.delete('seg-1');
    final after = await repo.listForNote('n1');
    expect(after.map((r) => r.recordingId), ['seg-2']);
  });
}
