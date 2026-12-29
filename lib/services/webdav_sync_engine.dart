import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:inkpaper/models/note_model.dart';
import 'package:inkpaper/models/note_recording.dart';
import 'package:inkpaper/platform/app_storage.dart';
import 'package:inkpaper/services/database_service.dart';
import 'package:inkpaper/services/note_recording_repository.dart';
import 'package:inkpaper/services/webdav_service.dart';
import 'package:inkpaper/utils/attachment_cache.dart';
import 'package:inkpaper/utils/attachment_maintenance.dart';
import 'package:inkpaper/utils/local_file_uri.dart';
import 'package:inkpaper/utils/media_paths.dart';
import 'package:inkpaper/utils/memos_content_helper.dart';
import 'package:inkpaper/utils/note_dedupe.dart';
import 'package:inkpaper/utils/thumb_cache.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// 同步状态
enum SyncStatus {
  idle, // 空闲
  syncing, // 同步中
  success, // 成功
  failed, // 失败
}

/// 同步统计信息
class SyncStats {
  // 错误数量

  const SyncStats({
    this.uploaded = 0,
    this.resourceUploaded = 0,
    this.resourceSkipped = 0,
    this.resourcesUnavailable = 0,
    this.downloaded = 0,
    this.deleted = 0,
    this.conflicts = 0,
    this.errors = 0,
    this.errorSamples = const [],
    this.videoUploaded = 0,
    this.videoSkipped = 0,
    this.videoRestored = 0,
    this.resourceRestored = 0,
    this.videoDeferred = 0,
    this.recordingUploaded = 0,
    this.recordingSkipped = 0,
    this.recordingRestored = 0,
    this.rateLimited = false,
  });
  final int uploaded; // 上传数量
  final int resourceUploaded; // 图片等资源上传数量
  final int resourceSkipped; // 远端已存在、本次跳过的资源数量

  /// 其中属于视频的部分（已包含在 [resourceUploaded] / [resourceSkipped] 里）。
  final int videoUploaded;
  final int videoSkipped;

  /// 本次恢复落地的视频数。
  final int videoRestored;

  /// 本次恢复落地的附件总数（图片 + 视频）。
  final int resourceRestored;

  /// 用户选择「不恢复视频」而跳过的视频数。
  final int videoDeferred;

  /// WebDAV「包含录音」开启时，本次上传 / 跳过 / 恢复的录音段数。
  final int recordingUploaded;
  final int recordingSkipped;
  final int recordingRestored;

  /// 本地没有副本、也没有可用的服务器来源，本次无法备份的附件数。
  ///
  /// 与 [errors] 区分：这是「本来就没下载过、服务器又没配置/不可达」，
  /// 不是上传失败。把它们混进错误数会让每次备份都显示「部分完成 + 错误 46」。
  final int resourcesUnavailable;
  final int downloaded; // 下载数量
  final int deleted; // 删除数量
  final int conflicts; // 冲突数量
  final int errors;

  /// 前若干条失败明细（资源路径 + 原因），用于在界面直接展示定位。
  final List<String> errorSamples;

  /// 是否因 WebDAV 服务限流（HTTP 503/429）而安全暂停。
  final bool rateLimited;

  SyncStats copyWith({
    int? uploaded,
    int? resourceUploaded,
    int? resourceSkipped,
    int? resourcesUnavailable,
    int? downloaded,
    int? deleted,
    int? conflicts,
    int? errors,
    List<String>? errorSamples,
    int? videoUploaded,
    int? videoSkipped,
    int? videoRestored,
    int? resourceRestored,
    int? videoDeferred,
    int? recordingUploaded,
    int? recordingSkipped,
    int? recordingRestored,
    bool? rateLimited,
  }) =>
      SyncStats(
        uploaded: uploaded ?? this.uploaded,
        resourceUploaded: resourceUploaded ?? this.resourceUploaded,
        resourceSkipped: resourceSkipped ?? this.resourceSkipped,
        resourcesUnavailable: resourcesUnavailable ?? this.resourcesUnavailable,
        downloaded: downloaded ?? this.downloaded,
        deleted: deleted ?? this.deleted,
        conflicts: conflicts ?? this.conflicts,
        errors: errors ?? this.errors,
        errorSamples: errorSamples ?? this.errorSamples,
        videoUploaded: videoUploaded ?? this.videoUploaded,
        videoSkipped: videoSkipped ?? this.videoSkipped,
        videoRestored: videoRestored ?? this.videoRestored,
        resourceRestored: resourceRestored ?? this.resourceRestored,
        videoDeferred: videoDeferred ?? this.videoDeferred,
        recordingUploaded: recordingUploaded ?? this.recordingUploaded,
        recordingSkipped: recordingSkipped ?? this.recordingSkipped,
        recordingRestored: recordingRestored ?? this.recordingRestored,
        rateLimited: rateLimited ?? this.rateLimited,
      );

  @override
  String toString() =>
      'SyncStats(上传: $uploaded, 资源上传: $resourceUploaded, 资源跳过: $resourceSkipped, '
      '视频上传: $videoUploaded, 视频跳过: $videoSkipped, 下载: $downloaded, '
      '删除: $deleted, 冲突: $conflicts, 错误: $errors)';
}

final RegExp _backupBundleNamePattern = RegExp(r'^bundle_[a-f0-9]{16}\.zip$');
final RegExp _backupBundleEntryPattern =
    RegExp(r'^[a-f0-9]{40}\.[a-z0-9]{1,8}$');

Uint8List _encodeBackupResourceBundleZip(
  List<({String entryName, String localPath})> items,
) {
  final archive = Archive();
  for (final item in items) {
    final bytes = File(item.localPath).readAsBytesSync();
    archive.addFile(
      ArchiveFile.noCompress(item.entryName, bytes.length, bytes),
    );
  }
  return Uint8List.fromList(ZipEncoder().encode(archive)!);
}

Set<String> _extractBackupResourceBundleToTargets(
  ({
    String zipPath,
    Map<String, List<String>> entryTargets,
    int maxEntryBytes,
  }) input,
) {
  final zipBytes = File(input.zipPath).readAsBytesSync();
  final archive = ZipDecoder().decodeBytes(zipBytes);
  final extractedTargets = <String>{};
  for (final file in archive) {
    if (!file.isFile) {
      continue;
    }
    final entryName = p.basename(file.name);
    if (!_backupBundleEntryPattern.hasMatch(entryName)) {
      continue;
    }
    final targets = input.entryTargets[entryName];
    if (targets == null || targets.isEmpty) {
      continue;
    }
    final raw = file.content as List<int>;
    if (raw.isEmpty || raw.length > input.maxEntryBytes) {
      continue;
    }
    final expectedDigest = entryName.substring(0, 40);
    if (sha1.convert(raw).toString() != expectedDigest) {
      continue;
    }
    for (final targetPath in targets) {
      final targetFile = File(targetPath);
      if (!targetFile.existsSync() || targetFile.lengthSync() != raw.length) {
        targetFile.parent.createSync(recursive: true);
        final tmp = File(
          '$targetPath.tmp.${DateTime.now().microsecondsSinceEpoch}',
        );
        try {
          tmp.writeAsBytesSync(raw, flush: true);
          tmp.renameSync(targetPath);
        } on Object {
          try {
            if (tmp.existsSync()) {
              tmp.deleteSync();
            }
          } on Object {
            // 忽略临时文件清理失败。
          }
          rethrow;
        }
      }
      extractedTargets.add(targetPath);
    }
  }
  return extractedTargets;
}

class _WebDavResourceRecord {
  const _WebDavResourceRecord({
    required this.originalPath,
    required this.webdavPath,
    required this.filename,
    required this.source,
    this.isVideo = false,
    this.sizeBytes = 0,
    this.bundle,
    this.bundleEntry,
  });

  factory _WebDavResourceRecord.fromJson(Map<String, dynamic> json) =>
      _WebDavResourceRecord(
        originalPath: json['originalPath']?.toString() ?? '',
        webdavPath: json['webdavPath']?.toString() ?? '',
        filename: json['filename']?.toString() ?? '',
        source: json['source']?.toString() ?? 'unknown',
        // 旧备份没有这两个字段：isVideo 留 false，靠路径/文件名二次判定兜底，
        // sizeBytes 为 0 时界面不展示体积。
        isVideo: json['isVideo'] as bool? ?? false,
        sizeBytes: (json['sizeBytes'] as num?)?.toInt() ?? 0,
        bundle: json['bundle']?.toString(),
        bundleEntry: json['bundleEntry']?.toString(),
      );

  final String originalPath;
  final String webdavPath;
  final String filename;
  final String source;

  /// 是否视频。旧备份没有该字段，判定时还要回退到扩展名。
  final bool isVideo;

  /// 文件字节数；0 表示旧备份未记录。
  final int sizeBytes;

  /// 可选：批量备份时归属的不可变 ZIP 分包名（位于 `resources/bundles/`）。
  final String? bundle;

  /// 可选：在 [bundle] ZIP 内的内容寻址条目名（`<sha1>.<ext>`）。
  final String? bundleEntry;

  Map<String, dynamic> toJson() => {
        'originalPath': originalPath,
        'webdavPath': webdavPath,
        'filename': filename,
        'source': source,
        'isVideo': isVideo,
        'sizeBytes': sizeBytes,
        if (bundle != null && bundle!.isNotEmpty) 'bundle': bundle,
        if (bundleEntry != null && bundleEntry!.isNotEmpty)
          'bundleEntry': bundleEntry,
      };

  bool get isValid => originalPath.isNotEmpty && webdavPath.isNotEmpty;

  bool get hasValidBundle =>
      bundle != null &&
      bundleEntry != null &&
      _backupBundleNamePattern.hasMatch(bundle!) &&
      _backupBundleEntryPattern.hasMatch(bundleEntry!);

  /// 是否是视频资源：新记录看标记，旧记录按扩展名兜底。
  bool get videoLike => MediaPaths.isVideoAttachment(
        path: originalPath,
        filename: filename,
        markedVideo: isVideo,
      );
}

class _PendingBundleMedia {
  const _PendingBundleMedia({
    required this.originalPath,
    required this.remoteName,
    required this.remotePath,
    required this.filename,
    required this.source,
    required this.sizeBytes,
    required this.local,
  });

  final String originalPath;
  final String remoteName;
  final String remotePath;
  final String filename;
  final String source;
  final int sizeBytes;
  final _LocalMediaFile local;
}

class _PendingRestoreResource {
  const _PendingRestoreResource({
    required this.record,
    required this.action,
    required this.targetPath,
  });

  final _WebDavResourceRecord record;
  final RestoreAttachmentAction action;
  final String targetPath;
}

/// 一次备份里资源的来源与体积。
class _LocalMediaFile {
  const _LocalMediaFile(this.file, {this.temporary = false});

  final File file;

  /// 是否本次为上传临时落盘、用完要删。
  final bool temporary;
}

/// WebDAV 备份里的一段录音清单记录（方案 6.3 的「包含录音」）。
class _WebDavRecordingRecord {
  const _WebDavRecordingRecord({
    required this.recordingId,
    required this.noteId,
    required this.webdavPath,
    required this.filename,
    this.mimeType = 'audio/wav',
    this.durationMs = 0,
    this.byteLength = 0,
    this.sha256 = '',
    this.sortOrder = 0,
    this.transcriptionStatus = 'done',
    this.modelVersion,
    this.createdAt,
  });

  factory _WebDavRecordingRecord.fromJson(Map<String, dynamic> json) =>
      _WebDavRecordingRecord(
        recordingId: json['recordingId']?.toString() ?? '',
        noteId: json['noteId']?.toString() ?? '',
        webdavPath: json['webdavPath']?.toString() ?? '',
        filename: json['filename']?.toString() ?? '',
        mimeType: json['mimeType']?.toString() ?? 'audio/wav',
        durationMs: (json['durationMs'] as num?)?.toInt() ?? 0,
        byteLength: (json['byteLength'] as num?)?.toInt() ?? 0,
        sha256: json['sha256']?.toString() ?? '',
        sortOrder: (json['sortOrder'] as num?)?.toInt() ?? 0,
        transcriptionStatus: json['transcriptionStatus']?.toString() ?? 'done',
        modelVersion: json['modelVersion']?.toString(),
        createdAt: json['createdAt'] == null
            ? null
            : DateTime.tryParse(json['createdAt'].toString()),
      );

  final String recordingId;
  final String noteId;
  final String webdavPath;
  final String filename;
  final String mimeType;
  final int durationMs;
  final int byteLength;
  final String sha256;
  final int sortOrder;
  final String transcriptionStatus;
  final String? modelVersion;
  final DateTime? createdAt;

  Map<String, dynamic> toJson() => {
        'recordingId': recordingId,
        'noteId': noteId,
        'webdavPath': webdavPath,
        'filename': filename,
        'mimeType': mimeType,
        'durationMs': durationMs,
        'byteLength': byteLength,
        'sha256': sha256,
        'sortOrder': sortOrder,
        'transcriptionStatus': transcriptionStatus,
        'modelVersion': modelVersion,
        'createdAt': createdAt?.toIso8601String(),
      };

  bool get isValid => recordingId.isNotEmpty && webdavPath.isNotEmpty;
}

/// 正文里的一条媒体引用（图片或视频）。
class _MarkdownMedia {
  const _MarkdownMedia({required this.path, required this.isVideo});

  final String path;
  final bool isVideo;
}

/// 收集流式哈希的结果。
///
/// `sha1.startChunkedConversion` 需要一个 `Sink<Digest>` 接住最终摘要，
/// crypto 包自带的 `AccumulatorSink` 在 package:convert 里，为二十行代码
/// 新增一个直接依赖不划算。
class _DigestCollector implements Sink<Digest> {
  Digest? value;

  @override
  void add(Digest data) {
    value = data;
  }

  @override
  void close() {}
}

/// 资源同步的计数器，避免在 `_syncResources` 里堆十几个局部变量。
class _ResourceSyncCounters {
  int uploaded = 0;
  int skipped = 0;
  int unavailable = 0;
  int errors = 0;
  int videoUploaded = 0;
  int videoSkipped = 0;
  final List<String> errorSamples = <String>[];

  void recordUpload({required bool isVideo}) {
    uploaded++;
    if (isVideo) {
      videoUploaded++;
    }
  }

  void recordSkip({required bool isVideo}) {
    skipped++;
    if (isVideo) {
      videoSkipped++;
    }
  }

  void recordUnavailable({
    required String path,
    required bool fromServer,
    required bool isVideo,
  }) {
    unavailable++;
    if (unavailable <= 3) {
      debugPrint(
        fromServer
            ? 'WebDAV 备份：本地无副本且服务器取回失败，跳过 $path'
            : 'WebDAV 备份：本地无副本且未配置服务器，跳过 $path',
      );
    }
    if (isVideo) {
      debugPrint('WebDAV 备份：视频未备份 $path');
    }
  }

  void recordError(String message) {
    errors++;
    if (errorSamples.length < 5) {
      errorSamples.add(message);
    }
    debugPrint('WebDAV 备份：$message');
  }
}

/// WebDAV 同步引擎
///
/// 使用单个 notes.json 文件同步所有笔记（类似导入导出格式）
class WebDavSyncEngine {
  WebDavSyncEngine(
    this._webdavService,
    this._databaseService, {
    String? memosBaseUrl,
    String? memosToken,
    int assetBundleThreshold = 10,
    int maxAssetBundleBytes = 16 * 1024 * 1024,
    int maxBundledSingleAssetBytes = 2 * 1024 * 1024,
  })  : _memosBaseUrl = memosBaseUrl,
        _memosToken = memosToken,
        _assetBundleThreshold = assetBundleThreshold,
        _maxAssetBundleBytes = maxAssetBundleBytes,
        _maxBundledSingleAssetBytes = maxBundledSingleAssetBytes;
  final WebDavService _webdavService;
  final DatabaseService _databaseService;
  final int _assetBundleThreshold;
  final int _maxAssetBundleBytes;
  final int _maxBundledSingleAssetBytes;

  /// Memos 服务器地址与 token，用于把服务端附件取回来一起备份。
  ///
  /// MI-01 起账号体系退役，这两个值恒为 null：`_memosResourceUrl` 一律返回
  /// null，只有服务器一份的旧附件在备份里按「未缓存」跳过，本地已有的附件
  /// （`AttachmentCache` / 离线副本）照旧备份，行为与无账号时完全一致。
  /// 真正的历史附件搬迁由 MI-03B 的导入链路负责，届时一并删掉这条死路径。
  String? _memosBaseUrl;
  String? _memosToken;

  /// 刷新 Memos 凭据（登录、切换服务器后调用）。
  void updateMemosCredentials({String? baseUrl, String? token}) {
    if (baseUrl != null && baseUrl.isNotEmpty) {
      _memosBaseUrl = baseUrl.endsWith('/')
          ? baseUrl.substring(0, baseUrl.length - 1)
          : baseUrl;
    }
    if (token != null && token.isNotEmpty) {
      _memosToken = token;
    }
  }

  SyncStatus _status = SyncStatus.idle;
  SyncStats _stats = const SyncStats();
  String _syncMessage = '';

  /// 当前同步状态
  SyncStatus get status => _status;

  /// 当前同步统计
  SyncStats get stats => _stats;

  /// 同步消息
  String get syncMessage => _syncMessage;

  static final RegExp _safeRecordingId = RegExp(r'^[A-Za-z0-9_-]{1,128}$');

  /// 初始化同步环境
  Future<void> initialize() async {
    try {
      final config = _webdavService.config;
      if (config == null) {
        throw Exception('WebDAV 配置未设置');
      }

      // 创建必要的文件夹结构
      final basePath = config.fullSyncPath;
      await _webdavService.createFolder(basePath);

      // 创建 resources 文件夹用于存储图片
      await _webdavService.createFolder('${basePath}resources/');
    } on Object {
      rethrow;
    }
  }

  /// 执行增量同步
  Future<SyncStats> sync() async {
    // 🔧 改进：检查并自动重置异常状态
    if (_status == SyncStatus.syncing) {
      throw Exception('同步正在进行中，请稍后再试');
    }

    _status = SyncStatus.syncing;
    _stats = const SyncStats();
    _syncMessage = '准备同步...';

    try {
      final config = _webdavService.config;
      if (config == null) {
        throw Exception('WebDAV 配置未设置');
      }

      final notesPath = '${config.fullSyncPath}notes.json';
      final now = DateTime.now();

      // 1. 获取本地所有笔记
      _syncMessage = '读取本地笔记...';
      final localNotes = await _databaseService.getNotes();

      // 2. 下载远程笔记数据
      _syncMessage = '下载远程备份...';
      var remoteNotes = <Note>[];

      try {
        final remoteContent = await _webdavService.downloadFile(notesPath);
        final remoteData = jsonDecode(remoteContent) as Map<String, dynamic>;
        if (remoteData['notes'] is List) {
          remoteNotes = (remoteData['notes'] as List<dynamic>)
              .map((json) => Note.fromJson(json as Map<String, dynamic>))
              .toList();
        }
      } on WebDavException catch (error) {
        if (error.statusCode != HttpStatus.notFound) {
          rethrow;
        }
        // 远程文件不存在，首次同步
      }

      // 3. 🚀 增量同步：只处理有变化的笔记
      _syncMessage = '增量合并笔记...';
      final mergedNotes = await _mergeNotesIncremental(
        localNotes,
        remoteNotes,
      );

      // 4. 同步图片资源
      _syncMessage = '同步图片资源...';
      final resourceManifest = await _syncResources(mergedNotes);

      // 4b. 包含录音（默认关，方案 6.3）
      final recordingManifest = await _syncRecordings(mergedNotes);

      // 5. 上传合并后的笔记（全量，但标记了同步时间）
      _syncMessage = '上传到云端...';
      final backupData = {
        'version': '2.0', // 增量同步版本
        'lastSync': now.toIso8601String(),
        'noteCount': mergedNotes.length,
        'notes': mergedNotes.map((note) => note.toJson()).toList(),
        'resourceManifest':
            resourceManifest.map((record) => record.toJson()).toList(),
        if (recordingManifest.isNotEmpty)
          'recordingManifest':
              recordingManifest.map((record) => record.toJson()).toList(),
      };

      await _webdavService.uploadFile(notesPath, jsonEncode(backupData));

      _status = SyncStatus.success;
      _syncMessage = '同步完成';

      return _stats;
    } on Object catch (e) {
      _status = SyncStatus.failed;
      _syncMessage = '同步失败: $e';

      rethrow;
    } finally {
      // 🔧 大厂标准：无论成功失败，确保状态最终回到稳定态
      // 防止异常中断导致状态卡住
      if (_status == SyncStatus.syncing) {
        _status = SyncStatus.failed;
      }
    }
  }

  /// 🚀 增量合并本地和远程笔记
  Future<List<Note>> _mergeNotesIncremental(
    List<Note> localNotes,
    List<Note> remoteNotes,
  ) async {
    final mergedMap = <String, Note>{};
    var uploaded = 0;
    var downloaded = 0;
    var conflicts = 0;
    final now = DateTime.now();

    // 远程笔记映射：本地 id 与 remoteId 两套索引。
    // 匹配优先级 = remoteId（服务端 uid，跨设备/跨通道稳定）→ id（本地 uuid）→ 内容指纹。
    final remoteNoteMap = <String, Note>{};
    final remoteByRemoteId = <String, Note>{};
    for (final note in remoteNotes) {
      remoteNoteMap[note.id] = note;
      final remoteId = note.remoteId;
      if (remoteId != null && remoteId.isNotEmpty) {
        remoteByRemoteId[remoteId] = note;
      }
    }

    final mergedRemoteIds = <String>{};
    final notesToSave = <Note>[];

    void recordMerged(Note note, {bool dirty = false}) {
      mergedMap[note.id] = note;
      final rid = note.remoteId;
      if (rid != null && rid.isNotEmpty) {
        mergedRemoteIds.add(rid);
      }
      if (dirty) {
        notesToSave.add(note);
      }
    }

    // 处理本地笔记
    for (final localNote in localNotes) {
      final localRemoteId = localNote.remoteId;
      // 匹配优先级：remoteId（服务端 uid，跨设备稳定）→ id（本地 uuid）
      final remoteNote = (localRemoteId != null && localRemoteId.isNotEmpty
              ? remoteByRemoteId[localRemoteId]
              : null) ??
          remoteNoteMap[localNote.id];

      if (remoteNote == null) {
        // 本地独有的笔记
        // 检查是否需要上传（本地修改时间 > 上次同步时间）
        if (localNote.lastSyncTime == null ||
            localNote.updatedAt.isAfter(localNote.lastSyncTime!)) {
          // 需要上传
          final syncedNote = localNote.copyWith(lastSyncTime: now);
          recordMerged(syncedNote, dirty: true);
          uploaded++;
        } else {
          // 已同步过，保持不变
          recordMerged(localNote);
        }
      } else {
        // 本地和远程都有的笔记，比较更新时间。
        // 以 lastSyncTime 为基准做三方判断：两边在上次同步之后都改过、且时间戳
        // 不同，说明这是一次真冲突 —— 下面无论选哪边，另一边的改动都会丢。
        final lastSync = localNote.lastSyncTime;
        final localChangedAfterSync =
            lastSync == null || localNote.updatedAt.isAfter(lastSync);
        final remoteChangedAfterSync =
            lastSync == null || remoteNote.updatedAt.isAfter(lastSync);
        if (localChangedAfterSync &&
            remoteChangedAfterSync &&
            !remoteNote.updatedAt.isAtSameMomentAs(localNote.updatedAt)) {
          conflicts++;
        }

        if (remoteNote.updatedAt.isAfter(localNote.updatedAt)) {
          // 远程更新，使用远程版本，但主键仍写回本地 id（否则库里会多出一条）
          final syncedNote = remoteNote.copyWith(
            id: localNote.id,
            remoteId: remoteNote.remoteId ?? localRemoteId ?? remoteNote.id,
            lastSyncTime: now,
          );
          recordMerged(syncedNote, dirty: true);
          downloaded++;
        } else if (localNote.updatedAt.isAfter(remoteNote.updatedAt)) {
          // 本地更新，上传本地版本
          final syncedNote = localNote.copyWith(lastSyncTime: now);
          recordMerged(syncedNote, dirty: true);
          uploaded++;
        } else {
          // 时间相同：已有同步时间戳时无需重复写库。
          if (localNote.lastSyncTime == null) {
            final syncedNote = localNote.copyWith(lastSyncTime: now);
            recordMerged(syncedNote, dirty: true);
          } else {
            recordMerged(localNote);
          }
        }
      }
    }

    // 处理远程独有的笔记（可能是其他设备新增的）
    //
    // 注意：远程「独有」只是 id 不在本地，不代表笔记是新的。
    // 同时开启 Memos 同步时，服务端会给同一条笔记重新签发 id（uid），
    // 云端 notes.json 里仍是上一次的本地 uuid —— 只按 id 匹配就会把同一条
    // 笔记再插一份，用户看到的就是「两份一样的笔记」。
    // 这里按「remoteId → 内容指纹」两级认领，命中就保留本地 id，
    // 只把远程的内容与本地元数据合并，不新增记录。
    final mergedByHash = groupNotesByContentHash(mergedMap.values);
    for (final remoteNote in remoteNotes) {
      // 同一条笔记可能已经被别的本地 id 认领过（remoteId 相同）
      final remoteId = remoteNote.remoteId;
      var alreadyMerged = mergedMap.containsKey(remoteNote.id);
      if (!alreadyMerged && remoteId != null && remoteId.isNotEmpty) {
        alreadyMerged = mergedRemoteIds.contains(remoteId);
      }
      if (alreadyMerged) {
        continue;
      }

      final localTwin = findContentDuplicate(
        candidate: remoteNote,
        poolByHash: mergedByHash,
      );
      if (localTwin != null) {
        final reconciled = remoteNote.copyWith(
          id: localTwin.id,
          remoteId: remoteId ?? localTwin.remoteId,
          isPinned: localTwin.isPinned,
          reminderTime: localTwin.reminderTime,
          relations: localTwin.relations.isNotEmpty
              ? localTwin.relations
              : remoteNote.relations,
          lastSyncTime: now,
        );
        recordMerged(reconciled, dirty: true);

        // 更新索引，避免同一条被认领两次
        final bucket = mergedByHash[noteContentHash(remoteNote)];
        if (bucket != null) {
          bucket
            ..removeWhere((note) => note.id == localTwin.id)
            ..add(reconciled);
        }
        downloaded++;
        continue;
      }

      final syncedNote = remoteNote.copyWith(lastSyncTime: now);
      recordMerged(syncedNote, dirty: true);
      downloaded++;
    }

    if (notesToSave.isNotEmpty) {
      await _databaseService.saveNotes(notesToSave);
    }

    // 库内自去重：把「同内容、不同 id」的历史残留合并成一条并清掉副本。
    // 只对「内容完全一致 + 创建时间相差 ≤5 分钟」的组合生效。
    final deduped = dedupeDuplicateNotes(mergedMap.values.toList());
    if (deduped.updatedNotes.isNotEmpty) {
      await _databaseService.saveNotes(deduped.updatedNotes);
    }
    for (final id in deduped.removedIds) {
      await _databaseService.deleteNote(id);
    }

    _stats = SyncStats(
      uploaded: uploaded,
      downloaded: downloaded,
      deleted: deduped.removedIds.length,
      conflicts: conflicts,
    );

    return deduped.notes;
  }

  /// 读取远端既有 `notes.json` 中仍然有效的分包归属映射（`bundleEntry -> bundleName`），
  /// 使已打进不可变 ZIP 包的图片在后续备份里直接复用，无需拆包或重传。
  Future<Map<String, String>> _loadExistingBundledEntries(
    String notesPath,
    Set<String> existingBundleNames,
  ) async {
    if (existingBundleNames.isEmpty) {
      return const <String, String>{};
    }
    try {
      final raw = await _webdavService.downloadFile(notesPath);
      if (raw.isEmpty) {
        return const <String, String>{};
      }
      final decoded = jsonDecode(raw);
      if (decoded is! Map) {
        return const <String, String>{};
      }
      final records = _parseResourceManifest(decoded['resourceManifest']);
      final map = <String, String>{};
      for (final record in records) {
        if (record.hasValidBundle &&
            existingBundleNames.contains(record.bundle)) {
          map.putIfAbsent(record.bundleEntry!, () => record.bundle!);
        }
      }
      return map;
    } on Object {
      return const <String, String>{};
    }
  }

  /// 同步图片与视频资源，返回可恢复的资源清单。
  ///
  /// 视频和图片走同一条内容寻址通道：本地有副本就流式算 sha1，远端同名即
  /// 同内容 → 本次直接跳过。新增的小图片数量达到 [_assetBundleThreshold] 时，
  /// 按 [_maxAssetBundleBytes]（默认 16MB）打成不可变 ZIP 包上传到
  /// `resources/bundles/`，大幅减少 WebDAV 请求次数、降低限流概率。
  Future<List<_WebDavResourceRecord>> _syncResources(List<Note> notes) async {
    final config = _webdavService.config;
    if (config == null) {
      return const [];
    }
    if (!config.backupImages) {
      return const [];
    }

    final resourcesPath = '${config.fullSyncPath}resources/';
    final bundlesPath = '${resourcesPath}bundles/';
    final notesPath = '${config.fullSyncPath}notes.json';
    final counters = _ResourceSyncCounters();
    final manifest = <String, _WebDavResourceRecord>{};
    final pendingBundle = <_PendingBundleMedia>[];
    var rateLimited = false;

    // 每次备份重新扫描本地图片目录，避免用到过期的文件索引
    _localImageNameIndex = null;
    _digestCache.clear();

    // 先把远端 resources/ 与 resources/bundles/ 目录各列一次，后续靠内存集合去重。
    final existingResourceNames = await _listResourceNames(resourcesPath);
    final existingBundleNames = await _listResourceNames(bundlesPath);
    final existingBundledEntries = await _loadExistingBundledEntries(
      notesPath,
      existingBundleNames,
    );

    // 服务端资源路径（`/o/r/<uid>`）没有扩展名，靠 resourceList 里的真实
    // 文件名把扩展名补齐：否则同一段 mov 视频会因正文通道猜成 mp4 而存成两份。
    final resourceFileNames = _resourceFileNameIndex(notes);

    try {
      for (final note in notes) {
        if (rateLimited) {
          break;
        }
        for (final resource in note.resourceList) {
          if (rateLimited) {
            break;
          }
          final resourcePath = _resourcePathFromResource(resource);
          if (resourcePath == null ||
              resourcePath.isEmpty ||
              manifest.containsKey(resourcePath)) {
            continue;
          }
          final record = await _backupMedia(
            originalPath: resourcePath,
            filename: resource['filename']?.toString(),
            isVideo: MemosContentHelper.isVideoResource(resource) ||
                MediaPaths.isVideoPath(resourcePath),
            source: 'resourceList',
            resourcesPath: resourcesPath,
            existingNames: existingResourceNames,
            existingBundledEntries: existingBundledEntries,
            pendingBundle: pendingBundle,
            counters: counters,
            onRateLimited: () => rateLimited = true,
          );
          if (record != null) {
            manifest.putIfAbsent(resourcePath, () => record);
          }
        }

        for (final media in _extractMarkdownMedia(note.content)) {
          if (rateLimited) {
            break;
          }
          if (manifest.containsKey(media.path)) {
            continue;
          }
          final record = await _backupMedia(
            originalPath: media.path,
            filename: resourceFileNames[media.path],
            isVideo: media.isVideo,
            source: 'markdown',
            resourcesPath: resourcesPath,
            existingNames: existingResourceNames,
            existingBundledEntries: existingBundledEntries,
            pendingBundle: pendingBundle,
            counters: counters,
            onRateLimited: () => rateLimited = true,
          );
          if (record != null) {
            manifest.putIfAbsent(media.path, () => record);
          }
        }
      }

      if (pendingBundle.isNotEmpty && !rateLimited) {
        // 按内容寻址名去重：多条笔记引用同一张图时，ZIP 内只打包一份。
        final uniqueByRemoteName = <String, _PendingBundleMedia>{};
        for (final item in pendingBundle) {
          uniqueByRemoteName.putIfAbsent(item.remoteName, () => item);
        }

        if (uniqueByRemoteName.length >= _assetBundleThreshold) {
          // 达到分包阈值：按 maxAssetBundleBytes 切分成不可变 ZIP 包上传。
          final chunks = <List<_PendingBundleMedia>>[];
          var currentChunk = <_PendingBundleMedia>[];
          var currentBytes = 0;
          for (final item in uniqueByRemoteName.values) {
            if (currentChunk.isNotEmpty &&
                currentBytes + item.sizeBytes > _maxAssetBundleBytes) {
              chunks.add(currentChunk);
              currentChunk = <_PendingBundleMedia>[];
              currentBytes = 0;
            }
            currentChunk.add(item);
            currentBytes += item.sizeBytes;
          }
          if (currentChunk.isNotEmpty) {
            chunks.add(currentChunk);
          }

          final uploadedBundleByEntry = <String, String>{};
          for (final chunk in chunks) {
            if (rateLimited) {
              break;
            }
            final sortedNames = chunk.map((e) => e.remoteName).toList()..sort();
            final bundleHash = sha1
                .convert(utf8.encode(sortedNames.join('\n')))
                .toString()
                .substring(0, 16);
            final bundleName = 'bundle_$bundleHash.zip';
            final bundleRemotePath = '$bundlesPath$bundleName';
            try {
              if (!existingBundleNames.contains(bundleName)) {
                final encodeInput = <({String entryName, String localPath})>[
                  for (final item in chunk)
                    (
                      entryName: item.remoteName,
                      localPath: item.local.file.path,
                    ),
                ];
                final zipBytes = await Isolate.run(
                  () => _encodeBackupResourceBundleZip(encodeInput),
                );
                await _webdavService.uploadBinaryFile(
                  bundleRemotePath,
                  zipBytes,
                );
                existingBundleNames.add(bundleName);
              }
              for (final item in chunk) {
                uploadedBundleByEntry[item.remoteName] = bundleName;
              }
            } on Object catch (e) {
              if (_isRateLimitException(e)) {
                rateLimited = true;
              }
              counters.recordError('附件包上传失败 $bundleName: $e');
            }
          }

          for (final item in pendingBundle) {
            final bundleName = uploadedBundleByEntry[item.remoteName];
            if (bundleName == null) {
              continue;
            }
            manifest.putIfAbsent(
              item.originalPath,
              () => _WebDavResourceRecord(
                originalPath: item.originalPath,
                webdavPath: item.remotePath,
                filename: item.filename,
                source: item.source,
                sizeBytes: item.sizeBytes,
                bundle: bundleName,
                bundleEntry: item.remoteName,
              ),
            );
            counters.recordUpload(isVideo: false);
          }
        } else {
          // 少量新增图片不打新包，直接增量上传独立文件。
          for (final item in pendingBundle) {
            if (rateLimited) {
              break;
            }
            try {
              if (!existingResourceNames.contains(item.remoteName)) {
                await _webdavService.uploadFileFromPath(
                  item.remotePath,
                  item.local.file.path,
                );
                existingResourceNames.add(item.remoteName);
                counters.recordUpload(isVideo: false);
              } else {
                counters.recordSkip(isVideo: false);
              }
              manifest.putIfAbsent(
                item.originalPath,
                () => _WebDavResourceRecord(
                  originalPath: item.originalPath,
                  webdavPath: item.remotePath,
                  filename: item.filename,
                  source: item.source,
                  sizeBytes: item.sizeBytes,
                ),
              );
            } on Object catch (e) {
              if (_isRateLimitException(e)) {
                rateLimited = true;
              }
              counters.recordError('图片上传失败 ${item.originalPath}: $e');
            }
          }
        }
      }
    } finally {
      for (final item in pendingBundle) {
        if (item.local.temporary) {
          try {
            if (await item.local.file.exists()) {
              await item.local.file.delete();
            }
          } on Object {
            // 临时文件清理失败不影响结果。
          }
        }
      }
    }

    // 更新统计
    _stats = _stats.copyWith(
      resourceUploaded: _stats.resourceUploaded + counters.uploaded,
      resourceSkipped: _stats.resourceSkipped + counters.skipped,
      resourcesUnavailable: _stats.resourcesUnavailable + counters.unavailable,
      errors: _stats.errors + counters.errors,
      errorSamples: [..._stats.errorSamples, ...counters.errorSamples],
      videoUploaded: _stats.videoUploaded + counters.videoUploaded,
      videoSkipped: _stats.videoSkipped + counters.videoSkipped,
      rateLimited: _stats.rateLimited || rateLimited,
    );

    return manifest.values.where((record) => record.isValid).toList();
  }

  /// 方案 6.3 的「包含录音」（默认关）：把 note_recordings 里的录音上传到
  /// `<fullSyncPath>recordings/<recordingId>.wav`，并返回清单条目。
  ///
  /// 远端同名（且 size 相同）视为已备份 → 跳过（增量）。重名不同内容时
  /// 换 `_<sha前8位>` 后缀，避免旧快照被覆盖。
  Future<List<_WebDavRecordingRecord>> _syncRecordings(List<Note> notes) async {
    final config = _webdavService.config;
    if (config == null || !config.backupRecordings) {
      return const [];
    }
    final recordingsPath = '${config.fullSyncPath}recordings/';
    final appDir = await getAppDataDirectory();
    final recordingsDir = Directory(p.join(appDir.path, 'recordings'));
    final recordingIds = {for (final n in notes) n.id};
    final all = await NoteRecordingRepository().listAll();
    final records = <_WebDavRecordingRecord>[];
    var uploaded = 0;
    var skipped = 0;

    // 一次列目录拿到所有已备份录音及其大小，避免逐条发 exists + getFileInfo 请求。
    final remoteSizes = <String, int?>{};
    try {
      final remoteFiles = await _webdavService.listFiles(recordingsPath);
      for (final remote in remoteFiles) {
        final name = remote.name;
        if (name != null && name.isNotEmpty) {
          remoteSizes[name] = remote.size;
        }
      }
    } on Object {
      // 目录不存在或列出失败时按未备份处理。
    }

    for (final rec in all) {
      if (!recordingIds.contains(rec.noteId) ||
          !_safeRecordingId.hasMatch(rec.recordingId)) {
        continue; // 已删除的笔记录音不进新备份（方案 6.3）
      }
      final fileName = p.basename(rec.relativePath);
      final file = File(p.join(recordingsDir.path, fileName));
      if (!await file.exists()) {
        continue;
      }
      final remoteName = '${rec.recordingId}.wav';
      final remotePath = '$recordingsPath$remoteName';
      final localLength = await file.length();
      // 仅当远端存在且大小明确吻合时跳过，避免远端 0 字节或半截文件被误判为已备份。
      final remoteSize = remoteSizes[remoteName];
      final needUpload = remoteSize == null || remoteSize != localLength;
      try {
        if (needUpload) {
          await _webdavService.uploadFileFromPath(remotePath, file.path);
          uploaded++;
        } else {
          skipped++;
        }
      } on Object catch (e) {
        _stats = _stats.copyWith(
          errors: _stats.errors + 1,
          errorSamples: [
            ..._stats.errorSamples,
            '录音上传失败 ${rec.recordingId}: $e',
          ],
        );
        continue;
      }
      records.add(
        _WebDavRecordingRecord(
          recordingId: rec.recordingId,
          noteId: rec.noteId,
          webdavPath: remotePath,
          filename: fileName,
          mimeType: rec.mimeType,
          durationMs: rec.durationMs,
          byteLength: rec.byteLength,
          sha256: rec.sha256,
          sortOrder: rec.sortOrder,
          transcriptionStatus: rec.transcriptionStatus,
          modelVersion: rec.modelVersion,
          createdAt: rec.createdAt,
        ),
      );
    }
    _stats = _stats.copyWith(
      recordingUploaded: _stats.recordingUploaded + uploaded,
      recordingSkipped: _stats.recordingSkipped + skipped,
    );
    return records;
  }

  /// 还原 WebDAV 清单里的录音（方案 6.3 的「包含录音」的恢复侧）。
  ///
  /// 下载到 `<documents>/recordings/<recordingId>.wav`，sha256 不符的跳过，
  /// 然后 upsert note_recordings 关联行（以 recordingId 去重）。
  Future<int> _restoreRecordings(
    List<_WebDavRecordingRecord> manifest, {
    void Function(double progress, String message)? onProgress,
  }) async {
    if (manifest.isEmpty) {
      return 0;
    }
    final appDir = await getAppDataDirectory();
    final recordingsDir = Directory(p.join(appDir.path, 'recordings'));
    if (!await recordingsDir.exists()) {
      await recordingsDir.create(recursive: true);
    }
    final repo = NoteRecordingRepository();
    var restored = 0;
    for (var i = 0; i < manifest.length; i++) {
      final rec = manifest[i];
      if (!rec.isValid || !_safeRecordingId.hasMatch(rec.recordingId)) {
        continue;
      }
      try {
        final target = File(
          p.join(recordingsDir.path, '${rec.recordingId}.wav'),
        );
        var alreadyValid = false;
        if (await target.exists()) {
          if (rec.sha256.isNotEmpty) {
            alreadyValid = await _sha256OfFile(target) == rec.sha256;
          } else if (rec.byteLength > 0) {
            alreadyValid = await target.length() == rec.byteLength;
          }
        }
        if (!alreadyValid) {
          await _webdavService.downloadFileToPath(rec.webdavPath, target.path);
          if (rec.sha256.isNotEmpty) {
            final digest = await _sha256OfFile(target);
            if (digest != rec.sha256) {
              try {
                await target.delete();
              } on Object {
                // 删不掉残留文件不影响下一段；下次恢复会覆盖
              }
              continue;
            }
          }
        }
        await repo.save(
          NoteRecording(
            recordingId: rec.recordingId,
            noteId: rec.noteId,
            relativePath: 'recordings/${rec.recordingId}.wav',
            mimeType: rec.mimeType,
            durationMs: rec.durationMs,
            byteLength: rec.byteLength,
            sha256: rec.sha256,
            createdAt: rec.createdAt ?? DateTime.now(),
            sortOrder: rec.sortOrder,
            transcriptionStatus: rec.transcriptionStatus,
            modelVersion: rec.modelVersion,
          ),
        );
        restored++;
      } on Object catch (e) {
        if (_isRateLimitException(e)) {
          final remaining = manifest.length - i;
          _stats = _stats.copyWith(
            errors: _stats.errors + remaining,
            rateLimited: true,
            errorSamples: [
              ..._stats.errorSamples,
              'WebDAV 限流，已暂停剩余 $remaining 段录音恢复',
            ],
          );
          break;
        }
        _stats = _stats.copyWith(
          errors: _stats.errors + 1,
          errorSamples: [
            ..._stats.errorSamples,
            '录音恢复失败 ${rec.recordingId}: $e',
          ],
        );
      }
      onProgress?.call(
        0.7 + (i + 1) / manifest.length * 0.2,
        '恢复录音 ${i + 1}/${manifest.length}',
      );
    }
    _stats =
        _stats.copyWith(recordingRestored: _stats.recordingRestored + restored);
    return restored;
  }

  Future<String> _sha256OfFile(File file) async {
    final digest = await sha256.bind(file.openRead()).first;
    return digest.toString();
  }

  /// 备份单个媒体（图片或视频）并返回它在恢复清单里的记录；
  /// 若该文件为待批量打包的新增小图片，则暂存到 [pendingBundle] 并返回 `null`。
  Future<_WebDavResourceRecord?> _backupMedia({
    required String originalPath,
    required String? filename,
    required bool isVideo,
    required String source,
    required String resourcesPath,
    required Set<String> existingNames,
    required Map<String, String> existingBundledEntries,
    required List<_PendingBundleMedia> pendingBundle,
    required _ResourceSyncCounters counters,
    VoidCallback? onRateLimited,
  }) async {
    _LocalMediaFile? local;
    var ownedByPendingBundle = false;
    try {
      local = await _materializeMedia(originalPath, isVideo: isVideo);
      if (local == null) {
        counters.recordUnavailable(
          path: originalPath,
          fromServer: _memosResourceUrl(originalPath) != null ||
              originalPath.startsWith('http'),
          isVideo: isVideo,
        );
        return null;
      }

      final size = await local.file.length();
      final extension = _mediaExtension(
        filename: filename,
        path: originalPath,
        isVideo: isVideo,
      );
      final digest = await _sha1OfFile(local.file);
      final remoteName = contentAddressedAttachmentNameFromDigest(
        digest,
        extension,
      );
      final remotePath = '$resourcesPath$remoteName';
      final resolvedFilename =
          filename?.isNotEmpty ?? false ? filename! : remoteName;

      // 1. 远端独立文件已存在：直接跳过上传（增量去重）。
      if (existingNames.contains(remoteName)) {
        counters.recordSkip(isVideo: isVideo);
        return _WebDavResourceRecord(
          originalPath: originalPath,
          webdavPath: remotePath,
          filename: resolvedFilename,
          source: source,
          isVideo: isVideo,
          sizeBytes: size,
        );
      }

      // 2. 已归属远端某个现存不可变 ZIP 分包：直接复用旧包，无需重打重传。
      final existingBundle = existingBundledEntries[remoteName];
      if (existingBundle != null) {
        counters.recordSkip(isVideo: isVideo);
        return _WebDavResourceRecord(
          originalPath: originalPath,
          webdavPath: remotePath,
          filename: resolvedFilename,
          source: source,
          isVideo: isVideo,
          sizeBytes: size,
          bundle: existingBundle,
          bundleEntry: remoteName,
        );
      }

      // 3. 新增小图片先进入批量分包候选队列（视频与超大文件仍走独立流式上传）。
      if (!isVideo && size > 0 && size <= _maxBundledSingleAssetBytes) {
        pendingBundle.add(
          _PendingBundleMedia(
            originalPath: originalPath,
            remoteName: remoteName,
            remotePath: remotePath,
            filename: resolvedFilename,
            source: source,
            sizeBytes: size,
            local: local,
          ),
        );
        ownedByPendingBundle = true;
        return null;
      }

      await _webdavService.uploadFileFromPath(remotePath, local.file.path);
      existingNames.add(remoteName);
      counters.recordUpload(isVideo: isVideo);
      return _WebDavResourceRecord(
        originalPath: originalPath,
        webdavPath: remotePath,
        filename: resolvedFilename,
        source: source,
        isVideo: isVideo,
        sizeBytes: size,
      );
    } on Object catch (e) {
      if (_isRateLimitException(e)) {
        onRateLimited?.call();
      }
      counters.recordError(
        '${isVideo ? '视频' : '图片'}上传失败 $originalPath: $e',
      );
      return null;
    } finally {
      // 只为这一趟上传临时落盘的文件，结束就删；已交给分包队列的由队列统一清理。
      final temporary = local;
      if (!ownedByPendingBundle && temporary != null && temporary.temporary) {
        try {
          if (await temporary.file.exists()) {
            await temporary.file.delete();
          }
        } on Object {
          // 删不掉不影响备份结果，临时目录本身也会被系统回收
        }
      }
    }
  }

  /// 拿到媒体的本地文件：本地已有副本直接用，服务端/外链才下载。
  Future<_LocalMediaFile?> _materializeMedia(
    String path, {
    required bool isVideo,
  }) async {
    final existing = await _existingLocalMediaFile(path);
    if (existing != null) {
      return _LocalMediaFile(existing);
    }

    final serverUrl = _memosResourceUrl(path);
    final isHttp = path.startsWith('http://') || path.startsWith('https://');
    if (serverUrl == null && !isHttp) {
      return null;
    }
    final url = serverUrl ?? path;

    if (serverUrl != null) {
      // 服务端附件：直接落到附件缓存（`images/memos_*`），一次下载同时完成
      // 「备份源」和「离线副本」两件事，之后离线看图不必再跑一趟服务器。
      final appDir = await getAppDataDirectory();
      final imagesDir = Directory('${appDir.path}/images');
      if (!await imagesDir.exists()) {
        await imagesDir.create(recursive: true);
      }
      final cacheFile = File(
        '${imagesDir.path}/${localFileNameForAttachment(path)}',
      );
      if (await cacheFile.exists() && await cacheFile.length() > 0) {
        return _LocalMediaFile(cacheFile);
      }
      if (!await _downloadUrlToFile(url, cacheFile, authorized: true)) {
        return null;
      }
      AttachmentCache.instance.invalidate();
      _localImageNameIndex = null;
      if (!isVideo) {
        unawaited(ThumbCache.instance.ensure(cacheFile.path));
      }
      return _LocalMediaFile(cacheFile);
    }

    // 第三方图片/视频：只为一趟上传临时落盘，结束就删
    final tempDir = await getTemporaryDirectory();
    final extension = _mediaExtension(
      filename: null,
      path: path,
      isVideo: isVideo,
    );
    final tempFile = File(
      '${tempDir.path}/webdav_media_'
      '${DateTime.now().microsecondsSinceEpoch}.$extension',
    );
    if (!await _downloadUrlToFile(url, tempFile)) {
      return null;
    }
    return _LocalMediaFile(tempFile, temporary: true);
  }

  /// 本机已有的副本（不触发网络）。
  Future<File?> _existingLocalMediaFile(String path) async {
    if (path.toLowerCase().startsWith('file:')) {
      return _confinedAppDataFile(localPathFromFileUri(path));
    }

    if (_isAppRelativeImagePath(path)) {
      final appDir = await getAppDataDirectory();
      return _confinedAppDataFile(p.join(appDir.path, path));
    }

    // 服务端附件先查本地离线副本（数据维护里缓存过、或上次恢复落地过）。
    // 没登录服务器 / 服务器不可达时，这是把图带进备份的唯一来源；漏掉这一步
    // 会导致备份静默丢图，换设备恢复后图片全裂。
    if (isRemoteAttachmentPath(path) || _isMemosResourcePath(path)) {
      await AttachmentCache.instance.prepare();
      final cached = AttachmentCache.instance.fileFor(path);
      if (cached != null && await cached.exists()) {
        return cached;
      }
      return _localMediaFileByFileName(path);
    }

    return null;
  }

  Future<File?> _confinedAppDataFile(String candidatePath) async {
    try {
      final file = File(candidatePath);
      if (await FileSystemEntity.type(file.path, followLinks: false) !=
          FileSystemEntityType.file) {
        return null;
      }
      final appDir = await getAppDataDirectory();
      final resolvedRoot = await appDir.resolveSymbolicLinks();
      final resolvedPath = await file.resolveSymbolicLinks();
      if (!p.isWithin(resolvedRoot, resolvedPath)) {
        return null;
      }
      return File(resolvedPath);
    } on FileSystemException {
      return null;
    }
  }

  /// 流式计算文件的 sha1，用于内容寻址命名。
  ///
  /// 同一次备份里同一个文件可能被 resourceList 与正文两条通道各引用一次，
  /// 视频几百 MB，重复读盘算哈希太贵——按「路径 + 大小 + 修改时间」缓存。
  Future<Digest> _sha1OfFile(File file) async {
    final stat = await file.stat();
    final key =
        '${file.path}|${stat.size}|${stat.modified.millisecondsSinceEpoch}';
    final cached = _digestCache[key];
    if (cached != null) {
      return cached;
    }

    final sink = _DigestCollector();
    final input = sha1.startChunkedConversion(sink);
    await for (final chunk in file.openRead()) {
      input.add(chunk);
    }
    input.close();
    final digest = sink.value;
    if (digest == null) {
      throw StateError('计算文件摘要失败: ${file.path}');
    }
    _digestCache[key] = digest;
    return digest;
  }

  /// 本次备份已算过的文件摘要，[SyncStats] 一轮结束即失效。
  final Map<String, Digest> _digestCache = <String, Digest>{};

  /// 从文件名 / 路径推断扩展名；都没有时按媒体类型兜底。
  ///
  /// 服务端资源路径（`/o/r/<uid>`）是没有扩展名的，视频必须兜成 mp4，
  /// 否则恢复出来的文件叫 `.jpg`，播放器直接认不出来。
  String _mediaExtension({
    required String? filename,
    required String path,
    required bool isVideo,
  }) {
    final fromName = filename == null || filename.isEmpty
        ? null
        : _extensionOrNull(filename);
    if (fromName != null) {
      return fromName;
    }
    final fromPath = _extensionOrNull(path);
    if (fromPath != null) {
      return fromPath;
    }
    return isVideo ? 'mp4' : 'jpg';
  }

  /// `resourceList` 的「资源路径 → 真实文件名」索引，用于补齐扩展名。
  Map<String, String> _resourceFileNameIndex(List<Note> notes) {
    final index = <String, String>{};
    for (final note in notes) {
      for (final resource in note.resourceList) {
        final filename = resource['filename']?.toString();
        if (filename == null || filename.isEmpty) {
          continue;
        }
        for (final candidate in _resourcePathCandidates(resource)) {
          index.putIfAbsent(candidate, () => filename);
        }
      }
    }
    return index;
  }

  /// 把 URL 流式写入本地文件，返回是否成功。
  ///
  /// 整块 `http.get` 会把视频整个放进内存；这里按流写盘，几百 MB 也只是
  /// 分块缓冲。超时只卡「等响应头」这一段：大文件传输本来就慢，用整体
  /// 超时会稳定误杀下载。
  Future<bool> _downloadUrlToFile(
    String url,
    File target, {
    bool authorized = false,
  }) async {
    final client = http.Client();
    IOSink? sink;
    try {
      final request = http.Request('GET', Uri.parse(url));
      final token = _memosToken;
      if (authorized && token != null && token.isNotEmpty) {
        request.headers['Authorization'] = 'Bearer $token';
      }
      final response =
          await client.send(request).timeout(const Duration(seconds: 30));
      if (response.statusCode != 200) {
        debugPrint('WebDAV 备份：下载返回 ${response.statusCode} $url');
        return false;
      }
      await target.parent.create(recursive: true);
      sink = target.openWrite();
      // 整体不设上限（大视频就是慢），但「连续 60 秒一个字节都没来」直接
      // 判定链路已死：否则网络假死时整个备份会永远挂在这里。
      await sink.addStream(
        response.stream.timeout(const Duration(seconds: 60)),
      );
      await sink.flush();
      await sink.close();
      sink = null;
      return true;
    } on Object catch (e) {
      debugPrint('WebDAV 备份：下载失败 $url [$e]');
      // 半截文件不能留着当缓存，否则之后会命中一个坏文件
      try {
        if (await target.exists()) {
          await target.delete();
        }
      } on Object {
        // 删不掉就算了，下次下载会覆盖
      }
      return false;
    } finally {
      try {
        await sink?.close();
      } on Object {
        // 已经关闭或写入失败，忽略
      }
      client.close();
    }
  }

  /// 列出远端资源目录里的文件名。
  ///
  /// 目录不存在（首次备份）或请求失败时返回空集合，后续上传会按需创建目录。
  Future<Set<String>> _listResourceNames(String resourcesPath) async {
    try {
      final files = await _webdavService.listFiles(resourcesPath);
      return files.map((file) => file.name).whereType<String>().toSet();
    } on Object catch (e) {
      debugPrint('WebDAV 备份：读取资源目录失败，按全新备份处理: $e');
      return <String>{};
    }
  }

  /// 正文里的媒体引用：图片和视频共用 `![alt](path)`，靠 alt/扩展名分流。
  Iterable<_MarkdownMedia> _extractMarkdownMedia(String content) sync* {
    for (final match
        in MemosContentHelper.markdownMediaRegex.allMatches(content)) {
      final path = match.group(2)?.trim() ?? '';
      if (path.isEmpty) {
        continue;
      }
      yield _MarkdownMedia(
        path: path,
        isVideo: MediaPaths.isVideoMarkdown(
          path: path,
          alt: match.group(1) ?? '',
        ),
      );
    }
  }

  /// 本机 images/ 目录的「文件名 → 绝对路径」索引，只在首次用到时构建。
  Map<String, String>? _localImageNameIndex;

  /// 按文件名在本机 images/ 目录里找同一个文件。
  ///
  /// 附件缓存按「整条路径的 sha1」命名，同一张图在正文（`/file/attachments/...`）
  /// 和资源列表 externalLink 里可能形态不同，算出的缓存名对不上——只按路径查
  /// 会误判成「本机没有」，然后去网络重新下载，慢网下直接超时失败。
  /// 同一附件的文件名是稳定的，这里按文件名兜一次底。
  Future<File?> _localMediaFileByFileName(String remotePath) async {
    final clean = remotePath.split('?').first.split('#').first;
    final name = clean.split('/').last;
    if (name.isEmpty) {
      return null;
    }

    var index = _localImageNameIndex;
    if (index == null) {
      index = <String, String>{};
      try {
        final appDir = await getAppDataDirectory();
        final dir = Directory('${appDir.path}/images');
        if (await dir.exists()) {
          await for (final entity in dir.list()) {
            if (entity is File) {
              final fileName = p.basename(entity.path);
              index.putIfAbsent(fileName, () => entity.path);
              // 缓存文件是 `memos_<原名>_<8位hash>.<ext>`，还要用归一化名建一份索引，
              // 否则远端 `image_123.jpg` 永远匹配不到本地 `memos_image_123_ab12cd34.jpg`。
              index.putIfAbsent(
                canonicalAttachmentKey(fileName),
                () => entity.path,
              );
            }
          }
        }
      } on Object catch (e) {
        debugPrint('WebDAV 备份：扫描本地图片目录失败 $e');
      }
      _localImageNameIndex = index;
    }

    // 先按原文件名命中；命不中再用归一化键（抹掉 `memos_` 前缀与短哈希）兜底，
    // 让远端 `image_123.jpg` 命中本地 `memos_image_123_ab12cd34.jpg`。
    final path = index[name] ?? index[canonicalAttachmentKey(name)];
    if (path == null) {
      return null;
    }
    final file = File(path);
    return await file.exists() ? file : null;
  }

  bool _isMemosResourcePath(String path) =>
      path.startsWith('/o/r/') ||
      path.startsWith('/file/') ||
      path.startsWith('attachments/') ||
      path.startsWith('/resource/') ||
      path.startsWith('/api/v1/attachments/') ||
      path.startsWith('/api/v1/resource/');

  String? _memosResourceUrl(String path) {
    final baseUrl = _memosBaseUrl;
    if (baseUrl == null || baseUrl.isEmpty) {
      return null;
    }
    if (path.startsWith('attachments/')) {
      return '$baseUrl/file/$path';
    }
    return '$baseUrl$path';
  }

  bool _isAppRelativeImagePath(String path) =>
      path.startsWith('images/') || path.startsWith('webdav_images/');

  /// 路径上的扩展名；取不到返回 null。
  ///
  /// 只认 2~5 位纯字母数字：服务端 uid 里偶尔带点（`abc.def123`），
  /// 不能把后半截当扩展名。
  String? _extensionOrNull(String path) {
    final cleanPath = path.split('?').first.split('#').first;
    final name = cleanPath.split('/').last;
    final dot = name.lastIndexOf('.');
    if (dot <= 0 || dot >= name.length - 1) {
      return null;
    }
    final ext = _sanitizeFileComponent(name.substring(dot + 1)).toLowerCase();
    if (!RegExp(r'^[a-z0-9]{2,5}$').hasMatch(ext)) {
      return null;
    }
    return ext;
  }

  String _sanitizeFileComponent(String value) {
    final safe = value.replaceAll(RegExp('[^a-zA-Z0-9._-]'), '_');
    return safe.isEmpty ? 'image' : safe;
  }

  String? _resourcePathFromResource(Map<String, dynamic> resource) {
    // 视频不再跳过：以前这里直接 return null，备份里没有视频副本，换机
    // 恢复后视频全丢且界面没有任何提示。现在与图片走同一条内容寻址通道。
    final externalLink = resource['externalLink']?.toString();
    if (externalLink != null && externalLink.isNotEmpty) {
      return externalLink;
    }

    final name = resource['name']?.toString();
    final filename = resource['filename']?.toString();
    if (name != null &&
        name.startsWith('attachments/') &&
        filename != null &&
        filename.isNotEmpty) {
      return '/file/$name/$filename';
    }

    final uid = resource['uid']?.toString() ?? name?.split('/').last;
    if (uid != null && uid.isNotEmpty) {
      return '/o/r/$uid';
    }

    final id = resource['id']?.toString();
    if (id != null && id.isNotEmpty) {
      return '/o/r/$id';
    }

    return null;
  }

  List<String> _resourcePathCandidates(Map<String, dynamic> resource) {
    final candidates = <String>[];
    void add(String? value) {
      if (value != null && value.isNotEmpty && !candidates.contains(value)) {
        candidates.add(value);
      }
    }

    add(resource['externalLink']?.toString());
    final name = resource['name']?.toString();
    final filename = resource['filename']?.toString();
    if (name != null &&
        name.startsWith('attachments/') &&
        filename != null &&
        filename.isNotEmpty) {
      add('/file/$name/$filename');
      add(name);
    }

    final uid = resource['uid']?.toString() ?? name?.split('/').last;
    if (uid != null && uid.isNotEmpty) {
      add('/o/r/$uid');
    }

    final id = resource['id']?.toString();
    if (id != null && id.isNotEmpty) {
      add('/o/r/$id');
    }

    return candidates;
  }

  List<_WebDavResourceRecord> _parseResourceManifest(rawManifest) {
    if (rawManifest is! List) {
      return const [];
    }

    return rawManifest
        .whereType<Map>()
        .map(
          (item) => _WebDavResourceRecord.fromJson(
            Map<String, dynamic>.from(item),
          ),
        )
        .where((record) => record.isValid)
        .toList();
  }

  List<_WebDavRecordingRecord> _parseRecordingManifest(rawManifest) {
    if (rawManifest is! List) {
      return const [];
    }

    return rawManifest
        .whereType<Map>()
        .map(
          (item) => _WebDavRecordingRecord.fromJson(
            Map<String, dynamic>.from(item),
          ),
        )
        .where((record) => record.isValid)
        .toList();
  }

  static bool _isRateLimitException(Object error) {
    if (error is WebDavException) {
      return error.statusCode == HttpStatus.tooManyRequests ||
          error.statusCode == HttpStatus.serviceUnavailable;
    }
    return false;
  }

  Future<
      ({
        Map<String, String> pathMap,
        int videoRestored,
        int resourceRestored,
      })> _restoreResources(
    List<_WebDavResourceRecord> manifest, {
    void Function(double progress, String message)? onProgress,
  }) async {
    final appDir = await getAppDataDirectory();
    final imagesDir = Directory(p.join(appDir.path, 'images'));
    if (!await imagesDir.exists()) {
      await imagesDir.create(recursive: true);
    }

    final config = _webdavService.config;
    final bundlesPath =
        config == null ? null : '${config.fullSyncPath}resources/bundles/';
    final restoredPathMap = <String, String>{};
    final errorSamples = <String>[];
    var errorCount = 0;
    var videoRestored = 0;
    var resourceRestored = 0;
    var rateLimited = false;
    var completed = 0;
    final total = manifest.length;

    void markSuccess(_PendingRestoreResource item, {required bool isNew}) {
      if (item.action == RestoreAttachmentAction.materialize) {
        restoredPathMap[item.record.originalPath] =
            toLocalFileUri(item.targetPath);
      }
      resourceRestored++;
      if (item.record.videoLike) {
        videoRestored++;
      }
      if (isNew) {
        unawaited(ThumbCache.instance.ensure(item.targetPath));
      }
    }

    // 1. 预扫清单：外链 / 服务端视频直接跳过，本地已落盘的非空文件零网络跳过；
    //    剩余待下载项按「归属分包」与「独立单文件」分流。
    final bundledGroups = <String, List<_PendingRestoreResource>>{};
    final standaloneItems = <_PendingRestoreResource>[];

    for (final record in manifest) {
      final action = restoreActionFor(record.originalPath);
      if (action == RestoreAttachmentAction.skipExternal ||
          (action == RestoreAttachmentAction.cacheServerCopy &&
              record.videoLike)) {
        completed++;
        continue;
      }

      final targetPath = action == RestoreAttachmentAction.cacheServerCopy
          ? p.join(
              imagesDir.path,
              localFileNameForAttachment(record.originalPath),
            )
          : p.join(imagesDir.path, _restoredLocalFileName(record));

      final targetFile = File(targetPath);
      final pending = _PendingRestoreResource(
        record: record,
        action: action,
        targetPath: targetPath,
      );
      if (await targetFile.exists() && await targetFile.length() > 0) {
        markSuccess(pending, isNew: false);
        completed++;
        continue;
      }

      if (bundlesPath != null && record.hasValidBundle) {
        bundledGroups
            .putIfAbsent(record.bundle!, () => <_PendingRestoreResource>[])
            .add(pending);
      } else {
        standaloneItems.add(pending);
      }
    }

    if (completed > 0 && total > 0) {
      onProgress?.call(completed / total, '恢复附件 $completed/$total');
    }

    // 2. 优先按不可变 ZIP 分包批量恢复：1 次 GET 可在后台 Isolate 校验并解压几十张图。
    if (bundledGroups.isNotEmpty && bundlesPath != null) {
      final tempDir = await getTemporaryDirectory();
      var bundleIdx = 0;
      final bundleEntries = bundledGroups.entries.toList();

      for (var g = 0; g < bundleEntries.length; g++) {
        final bundleName = bundleEntries[g].key;
        final group = bundleEntries[g].value;
        bundleIdx++;
        onProgress?.call(
          total == 0 ? 1 : completed / total,
          '下载附件包 $bundleIdx/${bundleEntries.length}（${group.length} 个文件）…',
        );

        final zipFile = File(
          p.join(
            tempDir.path,
            'webdav_restore_${DateTime.now().microsecondsSinceEpoch}_$bundleName',
          ),
        );
        try {
          await _webdavService.downloadFileToPath(
            '$bundlesPath$bundleName',
            zipFile.path,
          );
          final entryTargets = <String, List<String>>{};
          for (final item in group) {
            entryTargets
                .putIfAbsent(item.record.bundleEntry!, () => <String>[])
                .add(item.targetPath);
          }
          final maxEntryBytes = _maxBundledSingleAssetBytes * 4;
          final extracted = await Isolate.run(
            () => _extractBackupResourceBundleToTargets(
              (
                zipPath: zipFile.path,
                entryTargets: entryTargets,
                maxEntryBytes: maxEntryBytes,
              ),
            ),
          );
          for (final item in group) {
            if (extracted.contains(item.targetPath)) {
              markSuccess(item, isNew: true);
              completed++;
            } else {
              // 分包内缺失或校验未通过时，降级回退单文件下载兜底。
              standaloneItems.add(item);
            }
          }
          onProgress?.call(
            total == 0 ? 1 : completed / total,
            '恢复附件 $completed/$total',
          );
        } on Object catch (e) {
          if (_isRateLimitException(e)) {
            var remaining = standaloneItems.length;
            for (var rest = g; rest < bundleEntries.length; rest++) {
              remaining += bundleEntries[rest].value.length;
            }
            errorCount += remaining;
            rateLimited = true;
            errorSamples.add(
              'WebDAV 限流（HTTP ${(e as WebDavException).statusCode}），'
              '已暂停剩余 $remaining 个附件恢复，稍后重试会自动续传未下载文件',
            );
            debugPrint('WebDAV 恢复：下载附件包触发限流，熔断剩余 $remaining 个附件 [$e]');
            onProgress?.call(
              1,
              'WebDAV 触发限流，已暂停剩余 $remaining 个附件恢复',
            );
            break;
          }
          // 若分包本身 404（例如远端只保留单文件副本），回退单文件下载；否则记错。
          if (e is WebDavException && e.statusCode == HttpStatus.notFound) {
            standaloneItems.addAll(group);
          } else {
            errorCount += group.length;
            completed += group.length;
            if (errorSamples.length < 5) {
              errorSamples.add('$e');
            }
            debugPrint('WebDAV 恢复：附件包失败 $bundleName [$e]');
          }
        } finally {
          try {
            if (await zipFile.exists()) {
              await zipFile.delete();
            }
          } on Object {
            // 忽略临时 zip 清理失败。
          }
        }
      }
    }

    // 3. 下载未打包的独立附件（旧备份、少量增量图片或大图/视频）。
    if (!rateLimited) {
      for (var i = 0; i < standaloneItems.length; i++) {
        final item = standaloneItems[i];
        onProgress?.call(
          total == 0 ? 1 : completed / total,
          '恢复附件 ${completed + 1}/$total…',
        );
        try {
          await _webdavService.downloadFileToPath(
            item.record.webdavPath,
            item.targetPath,
          );
          markSuccess(item, isNew: true);
        } on Object catch (e) {
          if (_isRateLimitException(e)) {
            final remaining = standaloneItems.length - i;
            errorCount += remaining;
            rateLimited = true;
            errorSamples.add(
              'WebDAV 限流（HTTP ${(e as WebDavException).statusCode}），'
              '已暂停剩余 $remaining 个附件恢复，稍后重试会自动续传未下载文件',
            );
            debugPrint('WebDAV 恢复：触发服务端限流，熔断剩余 $remaining 个附件 [$e]');
            onProgress?.call(
              1,
              'WebDAV 触发限流，已暂停剩余 $remaining 个附件恢复',
            );
            break;
          }
          errorCount++;
          if (errorSamples.length < 5) {
            errorSamples.add('$e');
          }
          debugPrint('WebDAV 恢复：附件失败 ${item.record.originalPath} [$e]');
        }
        completed++;
        onProgress?.call(
          total == 0 ? 1 : completed / total,
          '恢复附件 $completed/$total',
        );
      }
    }

    if (errorCount > 0 || rateLimited) {
      _stats = _stats.copyWith(
        errors: _stats.errors + errorCount,
        rateLimited: _stats.rateLimited || rateLimited,
        errorSamples: [..._stats.errorSamples, ...errorSamples],
      );
    }
    return (
      pathMap: restoredPathMap,
      videoRestored: videoRestored,
      resourceRestored: resourceRestored,
    );
  }

  String _restoredLocalFileName(_WebDavResourceRecord record) {
    final sourceName =
        record.filename.isNotEmpty ? record.filename : record.webdavPath;
    final ext = _mediaExtension(
      filename: record.filename,
      path: record.webdavPath,
      isVideo: record.videoLike,
    );
    final digest = sha1
        .convert(utf8.encode('${record.originalPath}:${record.webdavPath}'))
        .toString()
        .substring(0, 12);
    final base = _sanitizeFileComponent(
      sourceName.split('/').last.split('.').first,
    );
    return 'webdav_${base}_$digest.$ext';
  }

  /// 笔记是否引用了需要服务器才能取到的附件。
  bool _hasServerBackedImageRef(Note note) {
    for (final ref in extractImageRefs(note.content)) {
      if (isServerBackedImagePath(ref)) {
        return true;
      }
    }
    for (final resource in note.resourceList) {
      final link = resource['externalLink']?.toString() ?? '';
      if (isServerBackedImagePath(link)) {
        return true;
      }
    }
    return false;
  }

  Note _rewriteNoteImagePaths(Note note, Map<String, String> restoredPathMap) {
    // 服务端图片 / 外链图永远不改成 file://：正文要和服务器一致，否则下一次
    // 同步会把本地路径推回服务端，其它设备全变裂图。判断集中在
    // `restoreActionFor`，只有真本地图才允许改写。
    final content = rewriteMarkdownImagePaths(note.content, restoredPathMap);

    var resourceChanged = false;
    final resourceList = note.resourceList.map((resource) {
      final updated = Map<String, dynamic>.from(resource);
      for (final candidate in _resourcePathCandidates(resource)) {
        if (restoreActionFor(candidate) !=
            RestoreAttachmentAction.materialize) {
          continue;
        }
        final localPath = restoredPathMap[candidate];
        if (localPath == null) {
          continue;
        }
        updated['externalLink'] = localPath;
        resourceChanged = true;
        break;
      }
      return updated;
    }).toList();

    if (content == note.content && !resourceChanged) {
      return note;
    }

    return note.copyWith(
      content: content,
      resourceList: resourceChanged ? resourceList : note.resourceList,
    );
  }

  /// 从 WebDAV 恢复（单向下载，完全覆盖本地）
  ///
  /// [onProgress] 进度回调：(progress, message) => void
  /// - progress: 0.0 ~ 1.0 的进度值
  /// - message: 当前操作描述
  ///
  /// [includeVideos] 为 false 时不恢复视频：视频动辄几十上百 MB，换机时
  /// 先把笔记和图片拉回来、视频按需再说，是很实际的用法。跳过的视频不改写
  /// 正文，数量记在 [SyncStats.videoDeferred] 里给用户一个明确交代。
  Future<SyncStats> restore({
    void Function(double progress, String message)? onProgress,
    bool includeVideos = true,
  }) async {
    // 🔧 改进：检查并自动重置异常状态
    if (_status == SyncStatus.syncing) {
      throw Exception('恢复正在进行中，请稍后再试');
    }

    _status = SyncStatus.syncing;
    _stats = const SyncStats();
    _syncMessage = '准备恢复...';
    onProgress?.call(0, '准备恢复...');

    try {
      final config = _webdavService.config;
      if (config == null) {
        throw Exception('WebDAV 配置未设置');
      }

      final notesPath = '${config.fullSyncPath}notes.json';

      // 1. 下载远程笔记 (0% ~ 50%)
      _syncMessage = '下载远程备份...';
      onProgress?.call(0.1, '检查远程备份...');
      var remoteNotes = <Note>[];
      var resourceManifest = <_WebDavResourceRecord>[];
      var recordingManifest = <_WebDavRecordingRecord>[];
      try {
        // 先检查文件是否存在
        final exists = await _webdavService.exists(notesPath);
        if (!exists) {
          throw Exception('远程备份文件不存在，请先执行"立即备份"创建备份');
        }

        onProgress?.call(0.2, '下载备份文件...');
        final remoteContent = await _webdavService.downloadFile(notesPath);
        if (remoteContent.isEmpty) {
          throw Exception('远程备份文件为空');
        }

        try {
          onProgress?.call(0.3, '解析备份数据...');
          final remoteData = jsonDecode(remoteContent);
          if (remoteData is! Map) {
            throw Exception('备份文件格式错误：不是有效的JSON对象');
          }

          if (remoteData['notes'] is List) {
            remoteNotes = (remoteData['notes'] as List)
                .map((json) => Note.fromJson(json))
                .toList();
          } else {
            throw Exception('备份文件格式错误：缺少notes字段或格式不正确');
          }
          resourceManifest = _parseResourceManifest(
            remoteData['resourceManifest'],
          );
          recordingManifest = _parseRecordingManifest(
            remoteData['recordingManifest'],
          );
          onProgress?.call(0.5, '备份数据解析完成，共 ${remoteNotes.length} 条笔记');
        } on Object catch (e) {
          throw Exception('解析备份文件失败: $e');
        }
      } on Object {
        rethrow;
      }

      if (remoteNotes.isEmpty) {
        throw Exception('远程备份为空，已取消恢复，避免覆盖本地数据');
      }

      // 2. 恢复图片资源并重写路径（兼容旧备份：没有 manifest 时跳过）
      if (config.backupImages && resourceManifest.isNotEmpty) {
        // 用户选择不恢复视频时，把视频记录整体滤掉：不下载、不改写正文，
        // 只在统计里报个数。
        final restoreManifest = includeVideos
            ? resourceManifest
            : resourceManifest.where((record) => !record.videoLike).toList();
        final deferredVideos = resourceManifest.length - restoreManifest.length;
        if (deferredVideos > 0) {
          _stats = _stats.copyWith(videoDeferred: deferredVideos);
        }

        final message = includeVideos ? '恢复图片与视频...' : '恢复图片资源...';
        _syncMessage = message;
        onProgress?.call(0.55, message);
        if (restoreManifest.isNotEmpty) {
          final restored = await _restoreResources(
            restoreManifest,
            onProgress: (progress, progressMessage) {
              onProgress?.call(0.55 + progress * 0.2, progressMessage);
            },
          );
          _stats = _stats.copyWith(
            videoRestored: restored.videoRestored,
            resourceRestored: restored.resourceRestored,
          );
          if (restored.pathMap.isNotEmpty) {
            remoteNotes = remoteNotes
                .map((note) => _rewriteNoteImagePaths(note, restored.pathMap))
                .toList();
          }
        }
        if (deferredVideos > 0) {
          _syncMessage = '已跳过 $deferredVideos 个视频';
        }
      } else if (remoteNotes.any(_hasServerBackedImageRef)) {
        // 备份里没有图片资源：旧备份、或备份时既没本地缓存也没登录服务器。
        // 正文里的服务端路径在本机无副本，未登录时这些图必然裂。必须明说，
        // 否则用户只会看到「恢复完成」和一堆裂图。
        _syncMessage = '备份中不含附件资源，图片和视频可能无法显示';
        onProgress?.call(0.55, '备份中不含附件资源，图片和视频可能无法显示');
      }

      // 3. 覆盖前保存本地应急备份，避免误操作造成不可恢复的数据损失。
      onProgress?.call(0.73, '保存本地应急备份...');
      await _uploadRestoreSafetyBackup();

      // 4. 合并远程笔记到本地（75% ~ 100%）
      //
      // 按 id 合并而不是整库替换：本地独有的笔记保留，两边都有的取较新版本。
      // 整库替换会把「备份之后在本地新建/编辑的笔记」直接抹掉。
      _syncMessage = '合并云备份笔记...';
      onProgress?.call(0.75, '写入本地数据库...');
      final (inserted, updated, keptLocal) =
          await _databaseService.mergeNotes(remoteNotes);
      // 附件缓存刚被写入/替换，让渲染层的查表重新落盘一次
      AttachmentCache.instance.invalidate();
      _stats = _stats.copyWith(downloaded: inserted + updated);

      // 5. 恢复录音（方案 6.3「包含录音」的恢复侧；旧备份没有该清单或已限流 → 跳过）
      if (recordingManifest.isNotEmpty && !_stats.rateLimited) {
        _syncMessage = '恢复录音...';
        await _restoreRecordings(recordingManifest, onProgress: onProgress);
      }

      onProgress?.call(
        1,
        '合并完成：新增 $inserted · 更新 $updated · 本地保留 $keptLocal',
      );

      _status = SyncStatus.success;
      _syncMessage = '合并完成：新增 $inserted 条 · 更新 $updated 条 · 本地保留 $keptLocal 条';
      onProgress?.call(1, '合并完成');

      return _stats;
    } on Object catch (e) {
      _status = SyncStatus.failed;
      _syncMessage = '恢复失败: $e';

      rethrow;
    } finally {
      // 🔧 大厂标准：无论成功失败，确保状态最终回到稳定态
      // 防止异常中断导致状态卡住
      if (_status == SyncStatus.syncing) {
        _status = SyncStatus.failed;
      }
    }
  }

  Future<void> _uploadRestoreSafetyBackup() async {
    final config = _webdavService.config;
    if (config == null) {
      return;
    }

    final localNotes = await _databaseService.getNotes();
    if (localNotes.isEmpty) {
      return;
    }

    final emergencyPath = '${config.fullSyncPath}emergency/';
    final timestamp = DateTime.now()
        .toIso8601String()
        .replaceAll(':', '-')
        .replaceAll('.', '-');
    final backupPath = '${emergencyPath}local-before-restore-$timestamp.json';
    final payload = {
      'version': '2.0',
      'type': 'local-before-webdav-restore',
      'createdAt': DateTime.now().toIso8601String(),
      'noteCount': localNotes.length,
      'notes': localNotes.map((note) => note.toJson()).toList(),
    };

    try {
      await _webdavService.createFolder(emergencyPath);
      await _webdavService.uploadFile(backupPath, jsonEncode(payload));
    } on Object {
      throw Exception('恢复前本地应急备份失败，已取消恢复以保护本地数据');
    }
  }

  /// 执行完整备份（单向上传）
  ///
  /// [onProgress] 进度回调：(progress, message) => void
  /// - progress: 0.0 ~ 1.0 的进度值
  /// - message: 当前操作描述
  Future<SyncStats> backup({
    void Function(double progress, String message)? onProgress,
  }) async {
    // 🔧 改进：检查并自动重置异常状态
    if (_status == SyncStatus.syncing) {
      throw Exception('备份正在进行中，请稍后再试');
    }

    _status = SyncStatus.syncing;
    _stats = const SyncStats();
    _syncMessage = '准备备份...';
    onProgress?.call(0, '准备备份...');

    try {
      final config = _webdavService.config;
      if (config == null) {
        throw Exception('WebDAV 配置未设置');
      }

      final notesPath = '${config.fullSyncPath}notes.json';

      // 1. 获取本地所有笔记 (0% ~ 20%)
      _syncMessage = '读取本地笔记...';
      onProgress?.call(0.1, '读取本地笔记...');
      final localNotes = await _databaseService.getNotes();
      onProgress?.call(0.2, '读取完成，共 ${localNotes.length} 条笔记');

      // 2. 备份图片资源 (20% ~ 60%)
      _syncMessage = '备份图片资源...';
      onProgress?.call(0.3, '开始备份图片资源...');
      final resourceManifest = await _syncResources(localNotes);
      onProgress?.call(0.6, '图片资源备份完成');

      // 2b. 包含录音（默认关，方案 6.3）
      final recordingManifest = await _syncRecordings(localNotes);

      // 3. 上传笔记数据 (60% ~ 100%)
      _syncMessage = '上传笔记数据...';
      onProgress?.call(0.7, '打包笔记数据...');
      final backupData = {
        'version': '2.0',
        'lastBackup': DateTime.now().toIso8601String(),
        'noteCount': localNotes.length,
        'notes': localNotes.map((note) => note.toJson()).toList(),
        'resourceManifest':
            resourceManifest.map((record) => record.toJson()).toList(),
        if (recordingManifest.isNotEmpty)
          'recordingManifest':
              recordingManifest.map((record) => record.toJson()).toList(),
      };

      onProgress?.call(0.8, '上传备份文件...');
      await _webdavService.uploadFile(notesPath, jsonEncode(backupData));

      _stats = _stats.copyWith(uploaded: _stats.uploaded + localNotes.length);

      _status = SyncStatus.success;
      _syncMessage = '备份完成';
      onProgress?.call(1, '备份完成');

      return _stats;
    } on Object catch (e) {
      _status = SyncStatus.failed;
      _syncMessage = '备份失败: $e';

      rethrow;
    } finally {
      // 🔧 大厂标准：无论成功失败，确保状态最终回到稳定态
      // 防止异常中断导致状态卡住
      if (_status == SyncStatus.syncing) {
        _status = SyncStatus.failed;
      }
    }
  }

  /// 重置同步状态
  void reset() {
    _status = SyncStatus.idle;
    _stats = const SyncStats();
    _syncMessage = '';
  }
}
