import 'package:inkpaper/models/note_recording.dart';
import 'package:inkpaper/services/backup_archive_service.dart';
import 'package:inkpaper/services/note_recording_repository.dart';

/// 把完整 ZIP 里还原出来的录音写回 `note_recordings` 关联表（方案 6.3）。
///
/// 解包只负责把音频文件落回 recordings 目录；这里负责把清单补成
/// 关联表的行。规则：
/// - 用 idMap（导入后「原 noteId → 新 noteId」）改写 noteId；映射里没有
///   的（这条笔记没落库）跳过，不入孤儿行；
/// - 同一笔记的 sortOrder 已占用的，改为接在末尾（nextSortOrder）。
class RecordingBackupRestoreService {
  RecordingBackupRestoreService({NoteRecordingRepository? repository})
      : _repository = repository ?? NoteRecordingRepository();

  final NoteRecordingRepository _repository;

  /// 返回成功写进关联表的录音数量。
  Future<int> bindRestored({
    required List<RestoredRecording> restored,
    required Map<String, String> idMap,
  }) async {
    var bound = 0;
    for (final r in restored) {
      final noteId = idMap[r.noteId];
      if (noteId == null || noteId.isEmpty) {
        continue;
      }
      final existing = await _repository.getById(r.recordingId);
      if (existing != null) {
        continue;
      }
      var sortOrder = r.sortOrder;
      try {
        final next = await _repository.nextSortOrder(noteId);
        if (sortOrder < 0 || sortOrder > next) {
          sortOrder = next;
        }
      } on Object {
        // 查不出来就按包里原值
      }
      final record = NoteRecording(
        recordingId: r.recordingId,
        noteId: noteId,
        relativePath: r.relativePath,
        mimeType: r.mimeType,
        durationMs: r.durationMs,
        byteLength: r.byteLength,
        sha256: r.sha256,
        createdAt: r.createdAt ?? DateTime.now(),
        sortOrder: sortOrder,
        transcriptionStatus: r.transcriptionStatus,
        modelVersion: r.modelVersion,
      );
      try {
        await _repository.save(record);
        bound++;
      } on Object {
        // 单段失败不拖垮整批
      }
    }
    return bound;
  }
}
