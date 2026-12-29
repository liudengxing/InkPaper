import 'package:inkpaper/models/note_recording.dart';
import 'package:inkpaper/services/database_service.dart';

/// 笔记录音的仓储（`note_recordings`，schema v18）。
///
/// 设计依据《本地语音识别与模型插件方案》6.1 / 6.2：
/// - 独立关联表，一条笔记对应零到多段录音；
/// - 按 noteId 建索引；
/// - 已保存笔记按附件 ID 移除引用（禁止基于转写文本匹配删除）；
/// - 新录音在确认前可直接选择仅保留文字。
class NoteRecordingRepository {
  NoteRecordingRepository({DatabaseService? databaseService})
      : _db = databaseService ?? DatabaseService();

  /// 录音表发生增删时的轻量钩子（由视图缓存按需挂载，不强耦合 UI 层）。
  /// 参数为受影响的 `noteId`，为 `null` 时表示未知具体笔记（全量失效）。
  static void Function(String? noteId)? onMutated;

  final DatabaseService _db;

  /// 至少有一段录音的笔记 ID 集合（单次索引查询，避免列表每张卡片各自查库）。
  Future<Set<String>> listNoteIdsWithRecordings() async {
    final db = await _db.database;
    final rows = await db.rawQuery(
      'SELECT DISTINCT note_id FROM ${DatabaseService.tableNoteRecordings}',
    );
    return {
      for (final row in rows)
        if (row['note_id'] case final String id) id,
    };
  }

  /// 某条笔记的全部录音（按 sortOrder、createdAt 顺序）。
  Future<List<NoteRecording>> listForNote(String noteId) async {
    final db = await _db.database;
    final rows = await db.query(
      DatabaseService.tableNoteRecordings,
      where: 'note_id = ?',
      whereArgs: [noteId],
      orderBy: 'sort_order ASC, created_at ASC',
    );
    return rows.map(NoteRecording.fromMap).toList(growable: false);
  }

  /// 全部录音（用于备份/统计等）。
  Future<List<NoteRecording>> listAll() async {
    final db = await _db.database;
    final rows = await db.query(
      DatabaseService.tableNoteRecordings,
      orderBy: 'note_id ASC, sort_order ASC',
    );
    return rows.map(NoteRecording.fromMap).toList(growable: false);
  }

  /// 按 recordingId 查一条。
  Future<NoteRecording?> getById(String recordingId) async {
    final db = await _db.database;
    final rows = await db.query(
      DatabaseService.tableNoteRecordings,
      where: 'recording_id = ?',
      whereArgs: [recordingId],
      limit: 1,
    );
    if (rows.isEmpty) {
      return null;
    }
    return NoteRecording.fromMap(rows.first);
  }

  /// 新增或更新一段录音（按 recording_id upsert）。
  Future<void> save(NoteRecording recording) async {
    final db = await _db.database;
    final existing = await getById(recording.recordingId);
    if (existing == null) {
      await db.insert(
        DatabaseService.tableNoteRecordings,
        recording.toMap(),
      );
    } else {
      await db.update(
        DatabaseService.tableNoteRecordings,
        recording.toMap(),
        where: 'recording_id = ?',
        whereArgs: [recording.recordingId],
      );
    }
    onMutated?.call(recording.noteId);
  }

  /// 删除一段录音的引用（只删关联表的行 —— 文件由调用方按需处理）。
  Future<void> delete(String recordingId) async {
    final db = await _db.database;
    await db.delete(
      DatabaseService.tableNoteRecordings,
      where: 'recording_id = ?',
      whereArgs: [recordingId],
    );
    onMutated?.call(null);
  }

  /// 删除某条笔记的全部录音引用（笔记被彻底删除时）。
  Future<void> deleteAllForNote(String noteId) async {
    final db = await _db.database;
    await db.delete(
      DatabaseService.tableNoteRecordings,
      where: 'note_id = ?',
      whereArgs: [noteId],
    );
    onMutated?.call(noteId);
  }

  /// 该笔记的录音数量与总时长（列表摘要用）。
  Future<({int count, int totalDurationMs})> summaryForNote(
    String noteId,
  ) async {
    final db = await _db.database;
    final rows = await db.rawQuery(
      'SELECT COUNT(*) AS c, IFNULL(SUM(duration_ms), 0) AS d '
      'FROM ${DatabaseService.tableNoteRecordings} WHERE note_id = ?',
      [noteId],
    );
    final row = rows.first;
    return (
      count: (row['c'] as int?) ?? 0,
      totalDurationMs: (row['d'] as int?) ?? 0,
    );
  }

  /// 该笔记下一段的 sortOrder（0 起）。
  Future<int> nextSortOrder(String noteId) async {
    final db = await _db.database;
    final rows = await db.rawQuery(
      'SELECT IFNULL(MAX(sort_order), -1) AS m '
      'FROM ${DatabaseService.tableNoteRecordings} WHERE note_id = ?',
      [noteId],
    );
    return ((rows.first['m'] as int?) ?? -1) + 1;
  }
}
