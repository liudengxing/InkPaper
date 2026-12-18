/// 笔记录音（`note_recordings`）的领域模型。
///
/// 设计依据《本地语音识别与模型插件方案》6.1：
/// - 独立关联表，一条笔记对应零到多段录音。
/// - 文件名用稳定 ID（`relativePath`），不把用户正文写进路径。
/// - `noteId` 建索引；导入时跟随笔记 ID 重映射。
class NoteRecording {
  const NoteRecording({
    required this.recordingId,
    required this.noteId,
    required this.relativePath,
    this.mimeType = 'audio/wav',
    this.durationMs = 0,
    this.byteLength = 0,
    this.sha256 = '',
    this.createdAt,
    this.sortOrder = 0,
    this.transcriptionStatus = transcriptionStatusDone,
    this.modelVersion,
  });

  factory NoteRecording.fromMap(Map<String, Object?> map) => NoteRecording(
        recordingId: map['recording_id']! as String,
        noteId: map['note_id']! as String,
        relativePath: map['relative_path']! as String,
        mimeType: (map['mime_type'] as String?) ?? 'audio/wav',
        durationMs: (map['duration_ms'] as int?) ?? 0,
        byteLength: (map['byte_length'] as int?) ?? 0,
        sha256: (map['sha256'] as String?) ?? '',
        createdAt: map['created_at'] == null
            ? null
            : DateTime.tryParse(map['created_at']! as String),
        sortOrder: (map['sort_order'] as int?) ?? 0,
        transcriptionStatus:
            (map['transcription_status'] as String?) ?? transcriptionStatusDone,
        modelVersion: map['model_version'] as String?,
      );

  /// 稳定附件 ID（`rec_<micros>`）。
  final String recordingId;

  /// 所属本地笔记 ID。
  final String noteId;

  /// 私有录音根目录下的相对路径（如 `recordings/<id>.wav`）。
  final String relativePath;

  /// 实际编码格式。
  final String mimeType;

  /// 展示时长（毫秒）。
  final int durationMs;

  /// 占用空间（字节）。
  final int byteLength;

  /// 备份完整性核验。
  final String sha256;

  final DateTime? createdAt;

  /// 同一笔记多段录音顺序稳定。
  final int sortOrder;

  /// 已转写 / 部分完成 / 失败 / 仅录音。
  final String transcriptionStatus;

  /// 模型版本（可选，仅本地诊断用）。
  final String? modelVersion;

  Map<String, Object?> toMap() => {
        'recording_id': recordingId,
        'note_id': noteId,
        'relative_path': relativePath,
        'mime_type': mimeType,
        'duration_ms': durationMs,
        'byte_length': byteLength,
        'sha256': sha256,
        'created_at': createdAt?.toIso8601String(),
        'sort_order': sortOrder,
        'transcription_status': transcriptionStatus,
        'model_version': modelVersion,
      };

  NoteRecording copyWith({
    String? noteId,
    String? relativePath,
    String? mimeType,
    int? durationMs,
    int? byteLength,
    String? sha256,
    int? sortOrder,
    String? transcriptionStatus,
    String? modelVersion,
  }) =>
      NoteRecording(
        recordingId: recordingId,
        noteId: noteId ?? this.noteId,
        relativePath: relativePath ?? this.relativePath,
        mimeType: mimeType ?? this.mimeType,
        durationMs: durationMs ?? this.durationMs,
        byteLength: byteLength ?? this.byteLength,
        sha256: sha256 ?? this.sha256,
        createdAt: createdAt,
        sortOrder: sortOrder ?? this.sortOrder,
        transcriptionStatus: transcriptionStatus ?? this.transcriptionStatus,
        modelVersion: modelVersion ?? this.modelVersion,
      );

  // 转写状态常量。
  static const String transcriptionStatusDone = 'done';
  static const String transcriptionStatusPartial = 'partial';
  static const String transcriptionStatusFailed = 'failed';
  static const String transcriptionStatusAudioOnly = 'audio_only';
}
