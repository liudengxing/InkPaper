import 'dart:async';

import 'package:inkpaper/models/note_recording.dart';
import 'package:inkpaper/services/database_service.dart';
import 'package:inkpaper/services/note_recording_repository.dart';
import 'package:inkpaper/services/recording_storage_service.dart';

/// 录音清理：笔记被「彻底删除」后，连同录音关联行与物理文件一起清掉。
///
/// 设计依据《本地语音识别与模型插件方案》6.2 第 5 条：
/// 「整条笔记进入最近删除时保留录音，撤销或恢复时一并恢复；永久删除、批量清空、
/// 到期清理均复用无引用检查」。
///
/// 语义：
/// - 「最近删除」只是把 note 行打 `rowStatus = DELETED`，录音行与文件原样保留；
///   撤销（restore）时不需要做任何事——录音本来就在。
/// - 彻底删除（单条 / 批量 / 到期）后调用 [purgeForNotes]：
///   先按 note_id 找到录音行 → 删文件 → 删关联行。文件删除失败不影响行删除
///   （重启后由孤儿扫描兜底）。
class RecordingCleanupService {
  RecordingCleanupService({
    NoteRecordingRepository? repository,
    RecordingStorageService? storage,
  })  : _repository = repository ?? NoteRecordingRepository(),
        _storage = storage ?? RecordingStorageService();

  final NoteRecordingRepository _repository;
  final RecordingStorageService _storage;

  /// 把一组已彻底删除的笔记的录音（行 + 文件）清掉。返回清理的录音条数。
  ///
  /// 顺序：先读出行（含 relativePath），删 DB 行，再删文件。DB 行删掉后
  /// 就算文件删失败，重启后的孤儿扫描也能清掉。
  Future<int> purgeForNotes(Iterable<String> noteIds) async {
    var removed = 0;
    for (final noteId in noteIds) {
      final List<NoteRecording> list;
      try {
        list = await _repository.listForNote(noteId);
      } on Object catch (_) {
        continue;
      }
      if (list.isEmpty) {
        continue;
      }
      try {
        await _repository.deleteAllForNote(noteId);
      } on Object catch (_) {
        continue;
      }
      removed += list.length;
      for (final rec in list) {
        await _storage.delete(rec.relativePath);
      }
    }
    return removed;
  }

  /// 孤儿录音文件清扫（数据库里已经没有任何录音行的文件）。
  ///
  /// 用于「永久删除后文件删失败 / 进程被杀」的重启兜底。返回删掉的文件名。
  Future<List<String>> sweepOrphanFiles() async {
    final db = await DatabaseService().database;
    final rows = await db.query(
      DatabaseService.tableNoteRecordings,
      columns: ['relative_path'],
    );
    final referenced = rows
        .map((r) => r['relative_path'] as String?)
        .whereType<String>()
        .toSet();
    final names = await _storage.listFileNames();
    final removed = <String>[];
    for (final name in names) {
      if (referenced.contains(RecordingStorageService.relativePrefix + name)) {
        continue;
      }
      // 只扫 recordings/ 目录下我们自己的文件名，其他文件不碰。
      await _storage.delete(RecordingStorageService.relativePrefix + name);
      removed.add(name);
    }
    return removed;
  }
}
