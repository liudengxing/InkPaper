import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:inkpaper/config/app_config.dart';
import 'package:inkpaper/models/note_model.dart';
import 'package:inkpaper/platform/app_storage.dart';
import 'package:inkpaper/platform/platform_capabilities.dart';
import 'package:inkpaper/services/database_service.dart';
import 'package:inkpaper/services/webdav_service.dart';
import 'package:inkpaper/services/webdav_sync_engine.dart' show SyncStats;
import 'package:inkpaper/utils/local_file_uri.dart';
import 'package:inkpaper/utils/logger.dart';
import 'package:path/path.dart' as p;
import 'package:uuid/uuid.dart';
import 'package:webdav_client/webdav_client.dart' as webdav;

/// WebDAV 服务触发 HTTP 503/429 限流时对外展示的暂停提示。
const String kWebDavRateLimitPausedMessage =
    'WebDAV 服务达到请求限流上限，已安全保存当前进度，冷却后可继续断点续传';

bool _isRateLimitError(Object error) =>
    error is WebDavException &&
    (error.statusCode == HttpStatus.serviceUnavailable ||
        error.statusCode == HttpStatus.tooManyRequests);

/// 远端同步协议版本高于当前应用时抛出（不可静默降级，避免写坏远端数据）。
class WebDavSyncProtocolException implements Exception {
  const WebDavSyncProtocolException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// WebDAV 文件级同步的实时进度快照。
Uint8List _encodeCompactedShardGzip(
  ({int protocol, String updatedAtIso, Map<String, String> rawNotes}) input,
) {
  final payload = <String, dynamic>{
    'protocol': input.protocol,
    'updatedAt': input.updatedAtIso,
    'notes': <String, dynamic>{
      for (final entry in input.rawNotes.entries)
        entry.key: jsonDecode(entry.value),
    },
  };
  return Uint8List.fromList(gzip.encode(utf8.encode(jsonEncode(payload))));
}

Uint8List _encodeAssetBundleZip(
  List<({String name, String resolvedPath})> items,
) {
  final archive = Archive();
  for (final item in items) {
    final bytes = File(item.resolvedPath).readAsBytesSync();
    archive.addFile(ArchiveFile(item.name, bytes.length, bytes));
  }
  return Uint8List.fromList(ZipEncoder().encode(archive)!);
}

final RegExp _bundleEntryAssetPattern =
    RegExp(r'^[a-f0-9]{24}\.[a-z0-9]{1,8}$');

Set<String> _extractAssetBundleToDir(
  ({Uint8List zipBytes, String targetDir}) input,
) {
  final archive = ZipDecoder().decodeBytes(input.zipBytes);
  final extracted = <String>{};
  for (final file in archive) {
    if (!file.isFile) {
      continue;
    }
    final name = p.basename(file.name);
    if (!_bundleEntryAssetPattern.hasMatch(name)) {
      continue;
    }
    final raw = file.content as List<int>;
    if (raw.isEmpty || raw.length > WebDavFolderSyncEngine.maxAssetBytes) {
      continue;
    }
    final digestPrefix = sha1.convert(raw).toString().substring(0, 24);
    if (!name.startsWith(digestPrefix)) {
      continue;
    }
    final targetPath = p.join(input.targetDir, 'sync_$name');
    final targetFile = File(targetPath);
    if (!targetFile.existsSync() || targetFile.lengthSync() != raw.length) {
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
    extracted.add(name);
  }
  return extracted;
}

class WebDavSyncProgress {
  const WebDavSyncProgress({
    required this.processed,
    required this.total,
    required this.uploaded,
    required this.downloaded,
    required this.stage,
  });

  final int processed;
  final int total;
  final int uploaded;
  final int downloaded;
  final String stage;
}

/// 笔记内容指纹：只包含「内容 + 置顶 + 标签 + 提醒」，不含时间戳。
///
/// 两台设备只要内容语义一致就得到同一个指纹，用来做三方合并的「基线」对比。
String syncNoteHash({
  required String content,
  required bool isPinned,
  required List<String> tags,
  DateTime? reminderTime,
}) {
  final sortedTags = [...tags]..sort();
  final payload = jsonEncode(<String, Object?>{
    'c': content,
    'p': isPinned,
    't': sortedTags,
    'r': reminderTime?.toUtc().toIso8601String(),
  });
  return sha1.convert(utf8.encode(payload)).toString();
}

/// 笔记分片快照 key：取 `sha1(noteId)` 十六进制字符串的首字符（`0`–`f`，共 16 个分片）。
String syncSnapshotShardKey(String noteId) =>
    sha1.convert(utf8.encode(noteId)).toString()[0];

/// 软删笔记（墓碑）的指纹：只与 id 有关，保证各设备对同一条删除得到相同 hash。
String deletedNoteHash(String noteId) =>
    sha1.convert(utf8.encode('DELETED|$noteId')).toString();

final RegExp _localFileRefPattern = RegExp(
  r'''\]\([ \t]*(?:<(file://[^>\r\n]+)>|(file://(?:[^()\r\n]|\([^()\r\n]*\))+?))'''
  r'''(?:[ \t]+(?:"[^"\r\n]*"|'[^'\r\n]*'))?[ \t]*\)|(file://(?:[^\s()]|\([^\s()]*\))+)''',
);
final RegExp _noteHashPattern = RegExp(r'^[a-f0-9]{40}$');
final RegExp _syncFileDigestPattern = RegExp(r'^[a-f0-9]{64}$');

final RegExp _invalidPathSegmentPattern = RegExp(r'[/\\%?#\x00-\x20]');
final RegExp _assetExtPattern = RegExp(r'^\.[a-z0-9]+$');

bool _isPathSegment(String value) =>
    value.isNotEmpty &&
    value != '.' &&
    value != '..' &&
    !_invalidPathSegmentPattern.hasMatch(value);

DateTime? _parseDate(Object? value) =>
    value is String ? DateTime.tryParse(value) : null;

String _syncFileDigest(String value) =>
    sha256.convert(utf8.encode(value)).toString();

bool _isFileDigest(Object? value) =>
    value is String && _syncFileDigestPattern.hasMatch(value);

Object? _orderedJson(Object? value) => switch (value) {
      final Map<String, dynamic> fields => <String, dynamic>{
          for (final key in fields.keys.toList()..sort())
            key: _orderedJson(fields[key]),
        },
      final List<dynamic> elements => elements.map(_orderedJson).toList(),
      _ => value,
    };

Future<String?> _downloadIfPresent(WebDavService service, String path) async {
  try {
    return await service.downloadFile(path);
  } on WebDavException catch (error) {
    if (error.statusCode != HttpStatus.notFound) {
      rethrow;
    }
    return null;
  }
}

/// 从正文中提取所有本地 `file://` 引用（图片、附件），保持出现顺序并去重。
List<String> extractLocalFileRefs(String content) {
  final seen = <String>{};
  final refs = <String>[];
  for (final match in _localFileRefPattern.allMatches(content)) {
    final ref = match.group(1) ?? match.group(2) ?? match.group(3)!;
    if (seen.add(ref)) {
      refs.add(ref);
    }
  }
  return refs;
}

/// `file:///C:/a/b.png` / `file://C:\a\b.png` / `file:///data/...` → 本地文件系统路径。
String localPathFromFileRef(String ref) => localPathFromFileUri(ref.trim());

/// 远程同步目录下的一条笔记元数据（记录在 manifest.json 中）。
class RemoteNoteEntry {
  const RemoteNoteEntry({
    required this.hash,
    required this.updatedAt,
    required this.deleted,
    required this.deviceId,
    required this.rev,
    this.deletedAt,
  });

  factory RemoteNoteEntry.fromJson(Map<String, dynamic> json) {
    final hash = json['hash'];
    final updatedAt = _parseDate(json['updatedAt']);
    final deleted = json['deleted'];
    final deletedAt = _parseDate(json['deletedAt']);
    final deviceId = json['deviceId'];
    final rev = json['rev'];
    if (hash is! String ||
        !_noteHashPattern.hasMatch(hash) ||
        updatedAt == null ||
        deleted is! bool ||
        (json['deletedAt'] != null && deletedAt == null) ||
        (!deleted && deletedAt != null) ||
        deviceId is! String ||
        deviceId.isEmpty ||
        rev is! int ||
        rev < 1) {
      throw const FormatException('无效的远端清单笔记条目');
    }
    return RemoteNoteEntry(
      hash: hash,
      updatedAt: updatedAt,
      deleted: deleted,
      deletedAt: deletedAt,
      deviceId: deviceId,
      rev: rev,
    );
  }

  final String hash;
  final DateTime updatedAt;
  final bool deleted;
  final DateTime? deletedAt;
  final String deviceId;
  final int rev;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'hash': hash,
        'updatedAt': updatedAt.toUtc().toIso8601String(),
        'deleted': deleted,
        if (deletedAt != null)
          'deletedAt': deletedAt!.toUtc().toIso8601String(),
        'deviceId': deviceId,
        'rev': rev,
      };
}

/// 一条笔记在 WebDAV 上的完整文件（`sync/notes/<id>.json`）。
class SyncNoteFile {
  const SyncNoteFile({
    required this.id,
    required this.content,
    required this.createdAt,
    required this.updatedAt,
    required this.tags,
    required this.isPinned,
    required this.reminderTime,
    required this.deleted,
    required this.deletedAt,
    required this.hash,
    required this.deviceId,
    required this.rev,
    required this.assets,
  });

  factory SyncNoteFile.fromJson(Map<String, dynamic> json) {
    return SyncNoteFile(
      id: json['id']?.toString() ?? '',
      content: json['content']?.toString() ?? '',
      createdAt: DateTime.tryParse(json['createdAt']?.toString() ?? '') ??
          DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
      updatedAt: DateTime.tryParse(json['updatedAt']?.toString() ?? '') ??
          DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
      tags: (json['tags'] as List<dynamic>? ?? const [])
          .map((e) => e.toString())
          .toList(),
      isPinned: json['isPinned'] == true,
      reminderTime: DateTime.tryParse(json['reminderTime']?.toString() ?? ''),
      deleted: json['deleted'] == true,
      deletedAt: DateTime.tryParse(json['deletedAt']?.toString() ?? ''),
      hash: json['hash']?.toString() ?? '',
      deviceId: json['deviceId']?.toString() ?? '',
      rev: (json['rev'] as num?)?.toInt() ?? 0,
      assets: (json['assets'] as List<dynamic>? ?? const [])
          .whereType<Map<Object?, Object?>>()
          .map(
            (e) => SyncAssetRef(
              ref: e['ref']?.toString() ?? '',
              name: e['name']?.toString() ?? '',
              size: (e['size'] as num?)?.toInt() ?? 0,
              bundle: e['bundle']?.toString(),
            ),
          )
          .where((a) => a.ref.isNotEmpty && a.name.isNotEmpty)
          .toList(),
    );
  }

  final String id;
  final String content;
  final DateTime createdAt;
  final DateTime updatedAt;
  final List<String> tags;
  final bool isPinned;
  final DateTime? reminderTime;
  final bool deleted;
  final DateTime? deletedAt;
  final String hash;
  final String deviceId;
  final int rev;
  final List<SyncAssetRef> assets;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'protocol': WebDavFolderSyncEngine.protocolVersion,
        'id': id,
        'content': content,
        'createdAt': createdAt.toUtc().toIso8601String(),
        'updatedAt': updatedAt.toUtc().toIso8601String(),
        'tags': tags,
        'isPinned': isPinned,
        if (reminderTime != null)
          'reminderTime': reminderTime!.toUtc().toIso8601String(),
        'deleted': deleted,
        if (deletedAt != null)
          'deletedAt': deletedAt!.toUtc().toIso8601String(),
        'hash': hash,
        'deviceId': deviceId,
        'rev': rev,
        'assets': assets.map((a) => a.toJson()).toList(),
      };
}

/// 笔记正文里一个本地文件引用在远端 `sync/assets/` 下的副本。
class SyncAssetRef {
  const SyncAssetRef({
    required this.ref,
    required this.name,
    required this.size,
    this.bundle,
  });

  /// 上传设备正文里出现的原始引用（`file://...`）。
  final String ref;

  /// 内容寻址文件名：`<sha1 前 24 位><扩展名>`。
  final String name;
  final int size;

  /// 可选：若附件随批量压缩包上传，则记录 `sync/asset_bundles/` 下的 zip 文件名。
  final String? bundle;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'ref': ref,
        'name': name,
        'size': size,
        if (bundle != null && bundle!.isNotEmpty) 'bundle': bundle,
      };
}

/// 本设备对某条笔记的同步基线。
class SyncBase {
  const SyncBase({
    required this.baseHash,
    required this.remoteHash,
    required this.syncedAt,
  });

  factory SyncBase.fromJson(Map<String, dynamic> json) => SyncBase(
        baseHash: json['baseHash']?.toString() ?? '',
        remoteHash: json['remoteHash']?.toString() ?? '',
        syncedAt: DateTime.tryParse(json['syncedAt']?.toString() ?? ''),
      );

  /// 上次同步时双方一致的内容指纹。
  final String baseHash;

  /// 上次同步时远端清单里的指纹（用于跳过未变化的远端文件下载）。
  final String remoteHash;
  final DateTime? syncedAt;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'baseHash': baseHash,
        'remoteHash': remoteHash,
        'syncedAt': syncedAt?.toUtc().toIso8601String(),
      };
}

/// 同步状态（设备 ID、基线与冲突日志），存放在本地应用数据目录。
class LocalSyncState {
  LocalSyncState({
    required this.deviceId,
    required this.deviceName,
    required this.platform,
    required this.appVersion,
    required this.lastSyncAt,
    required this.notes,
    required this.conflicts,
    this.lastManifestEtag,
    this.lastManifestMtime,
    this.lastGcAt,
  });

  factory LocalSyncState.blank({
    required String deviceId,
    required String deviceName,
    required String platform,
    required String appVersion,
  }) =>
      LocalSyncState(
        deviceId: deviceId,
        deviceName: deviceName,
        platform: platform,
        appVersion: appVersion,
        lastSyncAt: null,
        notes: <String, SyncBase>{},
        conflicts: <Map<String, dynamic>>[],
      );

  factory LocalSyncState.fromJson(Map<String, dynamic> json) {
    final notes = <String, SyncBase>{};
    final rawNotes = json['notes'];
    if (rawNotes is Map) {
      rawNotes.forEach((key, value) {
        if (key != null && value is Map) {
          notes[key.toString()] =
              SyncBase.fromJson(Map<String, dynamic>.from(value));
        }
      });
    }
    return LocalSyncState(
      deviceId: json['deviceId']?.toString() ?? '',
      deviceName: json['deviceName']?.toString() ?? '',
      platform: json['platform']?.toString() ?? '',
      appVersion: json['appVersion']?.toString() ?? '',
      lastSyncAt: DateTime.tryParse(json['lastSyncAt']?.toString() ?? ''),
      lastManifestEtag: json['lastManifestEtag']?.toString(),
      lastManifestMtime:
          DateTime.tryParse(json['lastManifestMtime']?.toString() ?? ''),
      lastGcAt: DateTime.tryParse(json['lastGcAt']?.toString() ?? ''),
      notes: notes,
      conflicts: (json['conflicts'] as List<dynamic>? ?? const [])
          .whereType<Map<Object?, Object?>>()
          .map(Map<String, dynamic>.from)
          .toList(),
    );
  }

  String deviceId;
  String deviceName;
  String platform;
  String appVersion;
  DateTime? lastSyncAt;
  String? lastManifestEtag;
  DateTime? lastManifestMtime;
  DateTime? lastGcAt;
  final Map<String, SyncBase> notes;
  final List<Map<String, dynamic>> conflicts;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'protocol': WebDavFolderSyncEngine.protocolVersion,
        'deviceId': deviceId,
        'deviceName': deviceName,
        'platform': platform,
        'appVersion': appVersion,
        'lastSyncAt': lastSyncAt?.toUtc().toIso8601String(),
        if (lastManifestEtag != null) 'lastManifestEtag': lastManifestEtag,
        if (lastManifestMtime != null)
          'lastManifestMtime': lastManifestMtime!.toUtc().toIso8601String(),
        if (lastGcAt != null) 'lastGcAt': lastGcAt!.toUtc().toIso8601String(),
        'notes': notes.map((key, value) => MapEntry(key, value.toJson())),
        'conflicts': conflicts,
      };
}

class _LocalSnapshot {
  _LocalSnapshot({
    required this.id,
    required this.deleted,
    required this.hash,
    Note? note,
  }) : _note = note;

  factory _LocalSnapshot.fromNote(Note note, {bool retainNote = true}) {
    final deleted = note.rowStatus == 'DELETED' || note.isDeleted;
    return _LocalSnapshot(
      id: note.id,
      deleted: deleted,
      hash: deleted
          ? deletedNoteHash(note.id)
          : syncNoteHash(
              content: note.content,
              isPinned: note.isPinned,
              // 标签一律从正文重新提取：历史数据里 note.tags 可能没回填，直接
              // 用存储值会让同一篇笔记在两台设备上算出不同指纹。
              tags: Note.extractTagsFromContent(note.content),
              reminderTime: note.reminderTime,
            ),
      note: retainNote ? note : null,
    );
  }

  final String id;
  final bool deleted;
  final String hash;
  Note? _note;

  _LocalSnapshot withNote(Note note) => _LocalSnapshot(
        id: id,
        deleted: deleted,
        hash: hash,
        note: note,
      );

  Note? get cachedNote => _note;

  Future<Note> requireNote(DatabaseService db) async {
    final existing = _note;
    if (existing != null) {
      return existing;
    }
    final fetched = await db.getNoteByIdIncludingDeleted(id);
    if (fetched == null) {
      throw StateError('本地笔记已不存在：$id');
    }
    _note = fetched;
    return fetched;
  }
}

class _SyncRunLog {
  int errors = 0;
  final List<String> errorSamples = <String>[];

  void error(String message) {
    errors++;
    Log.custom('WebDavSync').warning(message);
    if (errorSamples.length < 20) {
      errorSamples.add(message);
    }
  }
}

typedef _RemoteManifest = ({
  String? raw,
  Map<String, dynamic> payload,
  Map<String, dynamic> rawNotes,
  Map<String, RemoteNoteEntry> notes,
  Map<String, dynamic> devices,
});

class _PendingNoteWrites {
  _PendingNoteWrites(
    this.directory,
    _RemoteManifest manifest, {
    this.lowRequestMode = false,
    this.knownRemoteNoteFiles,
  })  : manifestDigest = _syncFileDigest(manifest.raw!),
        previousNotes = manifest.rawNotes;

  final Directory directory;
  final String manifestDigest;
  final Map<String, dynamic> previousNotes;
  final bool lowRequestMode;
  final Set<String>? knownRemoteNoteFiles;
  final _completed = <String, ({File file, String bodyDigest})>{};
  bool writeInFlight = false;

  int get completedCount => _completed.length;

  Future<void> upload(
    WebDavService service,
    String notesDirectory,
    String id,
    String body,
    RemoteNoteEntry entry, {
    required String? previousBody,
    RemoteNoteEntry? expectedPreviousEntry,
  }) async {
    final path = '$notesDirectory$id.json';
    var effectivePreviousBody = previousBody;
    final skipPreUploadCheck = lowRequestMode &&
        previousBody == null &&
        knownRemoteNoteFiles != null &&
        !knownRemoteNoteFiles!.contains('$id.json');
    if (!skipPreUploadCheck) {
      final remoteBody = await _downloadIfPresent(service, path);
      if (remoteBody != previousBody) {
        // 整理快照中断可能遗留已合并入分片但尚未删除的 notes/<id>.json：
        // 若遗留文件内容校验通过且与 manifest 期望版本一致，按原基线继续写入，避免永久锁死。
        var acceptedCompactionLeftover = false;
        if (previousBody == null &&
            remoteBody != null &&
            expectedPreviousEntry != null) {
          try {
            _SyncSession._decodeRecord(
              id,
              remoteBody,
              expected: expectedPreviousEntry,
            );
            effectivePreviousBody = remoteBody;
            acceptedCompactionLeftover = true;
          } on Object {
            acceptedCompactionLeftover = false;
          }
        }
        if (!acceptedCompactionLeftover) {
          throw StateError('远端正文已变化，请重试：$id');
        }
      }
    }
    await directory.create(recursive: true);
    final file = File(p.join(directory.path, '${_syncFileDigest(id)}.json'));
    if (await file.exists()) {
      throw StateError('本地 WebDAV 写入意图尚未完成：$id');
    }
    final bodyDigest = _syncFileDigest(body);
    final temporary = File('${file.path}.tmp');
    await temporary.writeAsString(
      jsonEncode(<String, dynamic>{
        'id': id,
        'manifest': manifestDigest,
        'previousEntry': previousNotes[id],
        'previousBody': effectivePreviousBody == null
            ? null
            : _syncFileDigest(effectivePreviousBody),
        'body': bodyDigest,
        'entry': entry.toJson(),
      }),
      flush: true,
    );
    await temporary.rename(file.path);
    writeInFlight = true;
    try {
      await service.uploadFile(path, body);
    } on WebDavException catch (error) {
      final status = error.statusCode;
      if (status != null &&
          status >= 400 &&
          status < 500 &&
          status != HttpStatus.requestTimeout &&
          status != 499) {
        try {
          if (await _downloadIfPresent(service, path) == previousBody) {
            await file.delete();
            writeInFlight = false;
          }
        } on Object {
          // 无法确认或清理时，保留意图并停止本轮提交。
        }
      }
      // 超时、连接异常和服务端错误可能发生在远端实际落盘之后。
      rethrow;
    }
    if (knownRemoteNoteFiles != null) {
      knownRemoteNoteFiles!.add('$id.json');
    }
    _completed[id] = (file: file, bodyDigest: bodyDigest);
    writeInFlight = false;
  }

  Future<void> verifyBodies(WebDavService service, String syncRoot) async {
    if (lowRequestMode) {
      return;
    }
    for (final MapEntry(key: id, value: intent) in _completed.entries) {
      final raw =
          await _downloadIfPresent(service, '${syncRoot}notes/$id.json');
      if (raw == null || _syncFileDigest(raw) != intent.bodyDigest) {
        throw StateError('远端正文已变化，清单未提交：$id');
      }
    }
  }

  Future<void> clearCompleted() async {
    for (final intent in _completed.values) {
      await intent.file.delete();
    }
  }
}

/// WebDAV 文件级双向同步引擎（InkPaper Sync Protocol v1）。
///
/// 与旧的 `notes.json` 整包备份/恢复完全独立：数据放在
/// `<fullSyncPath>sync/` 下，一条笔记一个 JSON 文件，manifest.json 是提交点。
/// 复用现有 [WebDavService] 做全部网络通信，不引入新的服务端组件。
///
/// 合并规则（三方对比：本地指纹 / 远端指纹 / 本地基线指纹）：
/// - 只有一边变化：上传或下载那一边。
/// - 两边都改：保留本地版本为原笔记，另建一条「冲突副本」保存对方版本，两边都不丢。
/// - 一边删除、另一边没改：传播删除（远端记录墓碑并归档到 trash/，本端进最近删除）。
/// - 一边删除、另一边有修改：保留修改版本并记录冲突。
class WebDavFolderSyncEngine {
  WebDavFolderSyncEngine(
    this._service,
    this._database, {
    String? stateFilePath,
    String? deviceName,
    DateTime Function()? clock,
    int? checkpointBatchSize,
    Duration? requestPacingDelay,
    Future<void> Function(Duration)? sleep,
    bool? lowRequestMode,
    int snapshotThreshold = 20,
    int compactionThreshold = 300,
    int? maxCompactionPerRun,
    int? shardConcurrency,
    int assetBundleThreshold = 10,
    int maxAssetBundleBytes = 16 * 1024 * 1024,
    int maxBundledSingleAssetBytes = 2 * 1024 * 1024,
  })  : assert(
          checkpointBatchSize == null || checkpointBatchSize >= 1,
          'checkpointBatchSize must be >= 1',
        ),
        assert(snapshotThreshold >= 1, 'snapshotThreshold must be >= 1'),
        assert(compactionThreshold >= 1, 'compactionThreshold must be >= 1'),
        assert(
          maxCompactionPerRun == null || maxCompactionPerRun >= 1,
          'maxCompactionPerRun must be >= 1',
        ),
        assert(
          shardConcurrency == null || shardConcurrency >= 1,
          'shardConcurrency must be >= 1',
        ),
        assert(assetBundleThreshold >= 1, 'assetBundleThreshold must be >= 1'),
        _stateFilePathOverride = stateFilePath,
        _deviceNameOverride = deviceName,
        _clock = clock ?? DateTime.now,
        _checkpointBatchSizeOverride = checkpointBatchSize,
        _requestPacingDelayOverride = requestPacingDelay,
        _sleep = sleep ?? Future<void>.delayed,
        _lowRequestModeOverride = lowRequestMode,
        _snapshotThreshold = snapshotThreshold,
        _compactionThreshold = compactionThreshold,
        _maxCompactionPerRunOverride = maxCompactionPerRun,
        _shardConcurrencyOverride = shardConcurrency,
        _assetBundleThreshold = assetBundleThreshold,
        _maxAssetBundleBytes = maxAssetBundleBytes,
        _maxBundledSingleAssetBytes = maxBundledSingleAssetBytes;

  static const int protocolVersion = 1;
  static const int _maxConflictLog = 30;
  static const Duration _tombstoneRetention = Duration(days: 180);
  static const Duration _gcInterval = Duration(days: 7);

  /// 单个附件参与同步的体积上限（超过的大视频跳过并计入 unavailable）。
  static const int maxAssetBytes = 64 * 1024 * 1024;

  static final Map<String, DateTime> _missingAssetCooldown =
      <String, DateTime>{};
  static const Duration missingAssetCooldownDuration = Duration(minutes: 30);

  /// 清除缺失附件冷却缓存（手动触发同步时调用）。
  static void clearMissingAssetCooldown() => _missingAssetCooldown.clear();

  /// 判断某个附件 key（本地引用或远端文件名）是否处于缺失冷却期内。
  static bool isAssetInCooldown(String key, {DateTime? now}) {
    final recorded = _missingAssetCooldown[key];
    if (recorded == null) {
      return false;
    }
    final current = now ?? DateTime.now();
    if (current.difference(recorded) >= missingAssetCooldownDuration) {
      _missingAssetCooldown.remove(key);
      return false;
    }
    return true;
  }

  /// 记录缺失附件，避免短期内反复重试并刷屏错误日志。
  static void recordMissingAsset(String key, {DateTime? now}) {
    _missingAssetCooldown[key] = now ?? DateTime.now();
  }

  final WebDavService _service;
  final DatabaseService _database;
  final String? _stateFilePathOverride;
  final String? _deviceNameOverride;
  final DateTime Function() _clock;
  final int? _checkpointBatchSizeOverride;
  final Duration? _requestPacingDelayOverride;
  final Future<void> Function(Duration) _sleep;
  final bool? _lowRequestModeOverride;
  final int _snapshotThreshold;
  final int _compactionThreshold;
  final int? _maxCompactionPerRunOverride;
  final int? _shardConcurrencyOverride;
  final int _assetBundleThreshold;
  final int _maxAssetBundleBytes;
  final int _maxBundledSingleAssetBytes;
  bool _running = false;

  Future<SyncStats> sync({
    void Function(WebDavSyncProgress progress)? onProgress,
  }) async {
    if (_running) {
      throw StateError('WebDAV 同步正在进行中，请稍后再试');
    }
    _running = true;
    try {
      return await _run(onProgress: onProgress);
    } finally {
      _running = false;
    }
  }

  Future<String> _stateFilePath() async {
    final override = _stateFilePathOverride;
    if (override != null && override.isNotEmpty) {
      return override;
    }
    final appData = await getAppDataDirectory();
    final dir = Directory(p.join(appData.path, 'sync'));
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return p.join(dir.path, 'state.json');
  }

  Future<LocalSyncState> readState() async {
    final path = await _stateFilePath();
    final file = File(path);
    final tmp = File('$path.tmp');
    final File source;
    if (await file.exists()) {
      source = file;
    } else if (await tmp.exists()) {
      // Recover from an interrupted atomic state write.
      var renamed = false;
      try {
        await tmp.rename(path);
        renamed = true;
      } on FileSystemException {
        renamed = false;
      }
      source = renamed ? file : tmp;
    } else {
      return _createState();
    }
    try {
      final decoded = jsonDecode(await source.readAsString());
      if (decoded is! Map) {
        return _createState();
      }
      final state = LocalSyncState.fromJson(
        Map<String, dynamic>.from(decoded),
      );
      if (state.deviceId.isEmpty) {
        // 状态文件损坏/不完整：保留冲突日志，重新签发设备 ID。
        final fresh = _createState();
        fresh.conflicts.addAll(state.conflicts);
        return fresh;
      }
      state.deviceName = _deviceNameOverride ??
          (state.deviceName.isEmpty ? _defaultDeviceName() : state.deviceName);
      state.platform = _platformLabel();
      state.appVersion = AppConfig.appVersion;
      return state;
    } on Object catch (error) {
      Log.custom('WebDavSync').warning('读取同步状态失败，将重新初始化: $error');
      return _createState();
    }
  }

  LocalSyncState _createState() {
    return LocalSyncState.blank(
      deviceId: const Uuid().v4(),
      deviceName: _deviceNameOverride ?? _defaultDeviceName(),
      platform: _platformLabel(),
      appVersion: AppConfig.appVersion,
    );
  }

  String _defaultDeviceName() {
    var host = '';
    try {
      host = Platform.localHostname;
    } on Object {
      host = '';
    }
    if (host.trim().isEmpty) {
      host = '${_platformLabel()} 设备';
    }
    return host.trim();
  }

  String _platformLabel() {
    if (PlatformCapabilities.isWindows) {
      return 'windows';
    }
    if (PlatformCapabilities.isAndroid) {
      return 'android';
    }
    if (PlatformCapabilities.isMacOS) {
      return 'macos';
    }
    if (PlatformCapabilities.isIOS) {
      return 'ios';
    }
    if (PlatformCapabilities.isLinux) {
      return 'linux';
    }
    return 'unknown';
  }

  Future<void> _saveState(LocalSyncState state) async {
    final path = await _stateFilePath();
    final tmp = File('$path.tmp');
    await tmp.writeAsString(jsonEncode(state.toJson()), flush: true);
    try {
      await tmp.rename(path);
    } on FileSystemException {
      // 某些平台不允许 rename 覆盖已存在文件：先删再改名。
      final target = File(path);
      if (await target.exists()) {
        await target.delete();
      }
      await tmp.rename(path);
    }
  }

  Future<SyncStats> _run({
    void Function(WebDavSyncProgress progress)? onProgress,
  }) async {
    final config = _service.config;
    if (config == null || !config.isValid) {
      throw Exception('WebDAV 配置未设置');
    }
    onProgress?.call(
      const WebDavSyncProgress(
        processed: 0,
        total: 0,
        uploaded: 0,
        downloaded: 0,
        stage: '正在读取远端同步清单...',
      ),
    );
    final now = _clock();
    final log = _SyncRunLog();
    final statePath = await _stateFilePath();
    final hadStateFile = await File(statePath).exists();
    final state = await readState();
    final needsInitialBackup = state.lastSyncAt == null && state.notes.isEmpty;

    final baseDir = config.fullSyncPath.endsWith('/')
        ? config.fullSyncPath
        : '${config.fullSyncPath}/';
    final syncRoot = '${baseDir}sync/';
    final pendingDirectory = Directory(
      p.join(
        '$statePath.pending',
        _syncFileDigest(
          jsonEncode([config.serverUrl, config.username, syncRoot]),
        ),
      ),
    );
    final useLowRequestMode = _lowRequestModeOverride ??
        config.serverUrl.toLowerCase().contains('jianguoyun.com');
    final effectiveBatchSize =
        _checkpointBatchSizeOverride ?? (useLowRequestMode ? 30 : 40);
    final effectivePacingDelay = _requestPacingDelayOverride ??
        (useLowRequestMode
            ? const Duration(milliseconds: 250)
            : const Duration(milliseconds: 120));
    final effectiveMaxCompactionPerRun =
        _maxCompactionPerRunOverride ?? (useLowRequestMode ? 60 : 300);
    final effectiveShardConcurrency =
        _shardConcurrencyOverride ?? (useLowRequestMode ? 1 : 3);

    // 本地快照：分块读取并仅对相对基线有变化的笔记保留完整 Note 对象。
    final local = await _loadLocalSnapshots(state);

    // Fast no-op short-circuit: 无待恢复写入且无本地改动时，仅 HEAD/PROPFIND manifest.json。
    if (state.lastSyncAt != null &&
        !await _hasPendingWrites(pendingDirectory)) {
      final hasLocalChanges = local.length != state.notes.length ||
          local.entries.any(
            (e) => state.notes[e.key]?.baseHash != e.value.hash,
          );
      if (!hasLocalChanges &&
          (state.lastManifestEtag != null || state.lastManifestMtime != null)) {
        try {
          final info = await _service.getFileInfo('${syncRoot}manifest.json');
          final etagMatched = state.lastManifestEtag != null &&
              info?.eTag != null &&
              info!.eTag!.isNotEmpty &&
              info.eTag == state.lastManifestEtag;
          final mtimeMatched = state.lastManifestEtag == null &&
              state.lastManifestMtime != null &&
              info?.mTime != null &&
              info!.mTime!.isAtSameMomentAs(state.lastManifestMtime!);
          if (etagMatched || mtimeMatched) {
            return const SyncStats();
          }
        } on Object {
          // 探测失败时回退到正常读取 manifest.json 流程。
        }
      }
    }

    _RemoteManifest manifest;
    try {
      manifest = await _readManifest(
        syncRoot,
        allowInitialize:
            !hadStateFile && state.lastSyncAt == null && state.notes.isEmpty,
      );
    } on Object catch (error) {
      if (_isRateLimitError(error)) {
        return const SyncStats(
          rateLimited: true,
          errors: 1,
          errorSamples: <String>[kWebDavRateLimitPausedMessage],
        );
      }
      rethrow;
    }
    var manifestDirty = manifest.raw == null;

    // 备份失败时中止，避免在无法恢复本地数据的情况下开始首次同步。
    if (needsInitialBackup) {
      await _backupLocalBeforeFirstSync(now);
    }

    // 清单通过校验后才允许创建远端目录。
    try {
      await _service.createFolder(syncRoot);
      if (manifest.raw == null) {
        final emptyManifest = _encodeManifest(
          manifest.notes,
          manifest.devices,
          state.deviceId,
          now,
        );
        await _writeManifest(syncRoot, emptyManifest, previous: null);
        manifest = _decodeManifest(emptyManifest);
      }
    } on Object catch (error) {
      if (_isRateLimitError(error)) {
        return const SyncStats(
          rateLimited: true,
          errors: 1,
          errorSamples: <String>[kWebDavRateLimitPausedMessage],
        );
      }
      rethrow;
    }

    final recovery = await _recoverPendingWrites(
      pendingDirectory,
      syncRoot,
      manifest,
      state,
      now,
      requestPacingDelay: effectivePacingDelay,
      sleep: _sleep,
      onProgress: onProgress,
    );
    if (recovery.committed != null) {
      manifest = _decodeManifest(recovery.committed!);
    }
    if (recovery.rateLimited) {
      return SyncStats(
        uploaded: recovery.recoveredCount,
        rateLimited: true,
        errors: 1,
        errorSamples: const <String>[kWebDavRateLimitPausedMessage],
      );
    }
    // 正文意图绑定到设备 ID，首次同步也要在写正文之前保存该 ID。
    if (!hadStateFile || state.lastSyncAt == null) {
      await _saveState(state);
    }
    final remoteEntries = manifest.notes;
    final devices = manifest.devices;
    try {
      for (final dir in _syncSubdirectories) {
        await _service.createFolder('$syncRoot$dir/');
      }
    } on Object catch (error) {
      if (_isRateLimitError(error)) {
        return SyncStats(
          uploaded: recovery.recoveredCount,
          rateLimited: true,
          errors: 1,
          errorSamples: const <String>[kWebDavRateLimitPausedMessage],
        );
      }
      rethrow;
    }

    // 5. 远端资源文件列表（内容寻址，存在即同内容）。
    var remoteAssets = <String>{};
    try {
      final files = await _service.listFiles('${syncRoot}assets/');
      remoteAssets = files.map((f) => f.name).whereType<String>().toSet();
    } on Object catch (error) {
      Log.custom('WebDavSync').warning('列出远端资源失败: $error');
    }

    Set<String>? knownRemoteNoteFiles;
    if (useLowRequestMode) {
      try {
        final noteFiles = await _service.listFiles('${syncRoot}notes/');
        knownRemoteNoteFiles =
            noteFiles.map((f) => f.name).whereType<String>().toSet();
      } on Object catch (error) {
        Log.custom('WebDavSync').warning('列出远端笔记目录失败: $error');
      }
    }

    final session = _SyncSession(
      service: _service,
      database: _database,
      state: state,
      now: now,
      log: log,
      syncRoot: syncRoot,
      remoteEntries: Map<String, RemoteNoteEntry>.from(remoteEntries),
      manifestNotes: Map<String, RemoteNoteEntry>.from(remoteEntries),
      devices: devices,
      local: local,
      remoteAssets: remoteAssets,
      pendingWrites: _PendingNoteWrites(
        pendingDirectory,
        manifest,
        lowRequestMode: useLowRequestMode,
        knownRemoteNoteFiles: knownRemoteNoteFiles,
      ),
    );

    final ids = <String>{
      ...local.keys,
      ...remoteEntries.keys,
      ...state.notes.keys,
    }.toList()
      ..sort();

    var persistedBaselines = Map<String, SyncBase>.of(state.notes);
    final persistedLastSyncAt = state.lastSyncAt;
    var stateCommitted = false;

    Future<void> commitCheckpoint(int processed, int total) async {
      onProgress?.call(
        WebDavSyncProgress(
          processed: processed,
          total: total,
          uploaded: session.uploaded,
          downloaded: session.downloaded,
          stage: '保存同步进度...',
        ),
      );
      await session.pendingWrites.verifyBodies(_service, syncRoot);
      final checkpointManifestJson = _encodeManifest(
        session.manifestNotes,
        devices,
        state.deviceId,
        now,
        previous: manifest,
      );
      await _writeManifest(
        syncRoot,
        checkpointManifestJson,
        previous: manifest.raw,
      );
      manifest = _decodeManifest(checkpointManifestJson);
      state.lastSyncAt = persistedLastSyncAt;
      await _saveState(state);
      persistedBaselines = Map<String, SyncBase>.of(state.notes);
      session.downloadedBaselines.clear();
      await session.pendingWrites.clearCompleted();
      session.pendingWrites = _PendingNoteWrites(
        pendingDirectory,
        manifest,
        lowRequestMode: useLowRequestMode,
        knownRemoteNoteFiles: knownRemoteNoteFiles,
      );
      session.committedUploaded = session.uploaded;
      session.committedDeleted = session.deleted;
      session.committedConflicts = session.conflicts;
    }

    try {
      final total = ids.length;

      // 批量下载前预加载需要的分片快照（gzip），把 N 次 GET 合并成至多 16 次。
      final downloadIds = ids.where((id) {
        final remote = remoteEntries[id];
        return remote != null &&
            !remote.deleted &&
            remote.hash != state.notes[id]?.remoteHash &&
            local[id]?.hash != remote.hash;
      }).toList();
      if (downloadIds.length >= _snapshotThreshold) {
        final neededShards = <String>{
          for (final id in downloadIds) syncSnapshotShardKey(id),
        }.toList()
          ..sort();
        var loadedCount = 0;
        var downloadRateLimited = false;
        await _runWithConcurrency<String>(
          neededShards,
          effectiveShardConcurrency,
          (shard, _) async {
            if (downloadRateLimited) {
              return;
            }
            try {
              await session.ensureShardLoaded(shard);
            } on Object catch (error) {
              if (_isRateLimitError(error)) {
                downloadRateLimited = true;
                return;
              }
              rethrow;
            }
            loadedCount++;
            onProgress?.call(
              WebDavSyncProgress(
                processed: loadedCount,
                total: neededShards.length,
                uploaded: session.uploaded,
                downloaded: session.downloaded,
                stage: '正在下载分片快照',
              ),
            );
          },
        );
        if (downloadRateLimited) {
          log.error(kWebDavRateLimitPausedMessage);
          return session.stats(committed: false, rateLimited: true);
        }
      }

      // 批量新增上传：按 noteId 哈希分片打包到 sync/snapshots/<shard>.json.gz，
      // 附件达到阈值时打包成 sync/asset_bundles/*.zip，避免首传逐条 PUT 触发限流。
      final bulkNewUploadIds = ids
          .where(
            (id) =>
                local[id] != null &&
                !local[id]!.deleted &&
                remoteEntries[id] == null &&
                !session.touchedIds.contains(id),
          )
          .toList();
      if (bulkNewUploadIds.length >= _snapshotThreshold) {
        onProgress?.call(
          WebDavSyncProgress(
            processed: 0,
            total: bulkNewUploadIds.length,
            uploaded: session.uploaded,
            downloaded: session.downloaded,
            stage: '正在打包分片快照...',
          ),
        );
        final Map<
            String,
            List<
                ({
                  String ref,
                  String name,
                  int size,
                  String resolvedPath,
                })>> perNoteAssetRefs;
        final Map<String, String> assetToBundle;
        try {
          final collected = await session._collectAndUploadBulkAssets(
            bulkNewUploadIds,
            assetBundleThreshold: _assetBundleThreshold,
            maxAssetBundleBytes: _maxAssetBundleBytes,
            maxBundledSingleAssetBytes: _maxBundledSingleAssetBytes,
            onProgress: onProgress,
          );
          perNoteAssetRefs = collected.perNoteRefs;
          assetToBundle = collected.assetToBundle;
        } on Object catch (error) {
          if (_isRateLimitError(error)) {
            log.error(kWebDavRateLimitPausedMessage);
            return session.stats(committed: false, rateLimited: true);
          }
          rethrow;
        }

        final newRecords = <String, SyncNoteFile>{};
        final newEntries = <String, RemoteNoteEntry>{};
        for (var i = 0; i < bulkNewUploadIds.length; i++) {
          final id = bulkNewUploadIds[i];
          if (!_isPathSegment(id)) {
            throw FormatException('本地笔记 ID 无效：$id');
          }
          final snap = local[id]!;
          final note = await snap.requireNote(_database);
          final refs = perNoteAssetRefs[id] ?? const [];
          final assets = refs
              .map(
                (r) => SyncAssetRef(
                  ref: r.ref,
                  name: r.name,
                  size: r.size,
                  bundle: assetToBundle[r.name],
                ),
              )
              .toList();
          newRecords[id] = SyncNoteFile(
            id: id,
            content: note.content,
            createdAt: note.createdAt,
            updatedAt: note.updatedAt,
            tags: note.tags,
            isPinned: note.isPinned,
            reminderTime: note.reminderTime,
            deleted: false,
            deletedAt: null,
            hash: snap.hash,
            deviceId: state.deviceId,
            rev: 1,
            assets: assets,
          );
          newEntries[id] = RemoteNoteEntry(
            hash: snap.hash,
            updatedAt: note.updatedAt,
            deleted: false,
            deviceId: state.deviceId,
            rev: 1,
          );
          final done = i + 1;
          if (done == 1 || done == bulkNewUploadIds.length || done % 50 == 0) {
            onProgress?.call(
              WebDavSyncProgress(
                processed: done,
                total: bulkNewUploadIds.length,
                uploaded: session.uploaded,
                downloaded: session.downloaded,
                stage: '正在准备分片快照',
              ),
            );
          }
        }

        final groupedIds = <String, List<String>>{};
        for (final id in bulkNewUploadIds) {
          groupedIds
              .putIfAbsent(syncSnapshotShardKey(id), () => <String>[])
              .add(id);
        }
        final sortedShards = groupedIds.keys.toList()..sort();
        var uploadedAnyShard = false;

        Future<void> commitBulkManifest() async {
          final bulkManifestJson = _encodeManifest(
            session.manifestNotes,
            devices,
            state.deviceId,
            now,
            previous: manifest,
          );
          await _writeManifest(
            syncRoot,
            bulkManifestJson,
            previous: manifest.raw,
          );
          manifest = _decodeManifest(bulkManifestJson);
          state.lastSyncAt = persistedLastSyncAt;
          await _saveState(state);
          persistedBaselines = Map<String, SyncBase>.of(state.notes);
          session.pendingWrites = _PendingNoteWrites(
            pendingDirectory,
            manifest,
            lowRequestMode: useLowRequestMode,
            knownRemoteNoteFiles: knownRemoteNoteFiles,
          );
          session.committedUploaded = session.uploaded;
        }

        var uploadedShardCount = 0;
        var uploadRateLimited = false;
        await _runWithConcurrency<String>(
          sortedShards,
          effectiveShardConcurrency,
          (shard, _) async {
            if (uploadRateLimited) {
              return;
            }
            final shardIds = groupedIds[shard]!;
            var existingShard =
                const <String, ({String raw, SyncNoteFile record})>{};
            if (remoteEntries.isNotEmpty) {
              try {
                existingShard = await session.ensureShardLoaded(shard);
              } on Object catch (error) {
                if (_isRateLimitError(error)) {
                  uploadRateLimited = true;
                  return;
                }
                rethrow;
              }
            }
            final mergedNotes = <String, dynamic>{
              for (final e in existingShard.entries)
                e.key: jsonDecode(e.value.raw),
              for (final id in shardIds) id: newRecords[id]!.toJson(),
            };
            final gzBytes = gzip.encode(
              utf8.encode(
                jsonEncode(<String, dynamic>{
                  'protocol': protocolVersion,
                  'updatedAt': now.toUtc().toIso8601String(),
                  'notes': mergedNotes,
                }),
              ),
            );
            try {
              await _service.uploadBinaryFile(
                '${syncRoot}snapshots/$shard.json.gz',
                gzBytes,
              );
            } on Object catch (error) {
              if (_isRateLimitError(error)) {
                uploadRateLimited = true;
                return;
              }
              rethrow;
            }
            uploadedAnyShard = true;
            final updatedShard =
                Map<String, ({String raw, SyncNoteFile record})>.from(
              existingShard,
            );
            for (final id in shardIds) {
              final record = newRecords[id]!;
              final entry = newEntries[id]!;
              final snap = local[id]!;
              session.manifestNotes[id] = entry;
              state.notes[id] = SyncBase(
                baseHash: snap.hash,
                remoteHash: snap.hash,
                syncedAt: now,
              );
              session.touchedIds.add(id);
              session.uploaded++;
              updatedShard[id] = (
                raw: jsonEncode(record.toJson()),
                record: record,
              );
            }
            session.remoteShards[shard] = updatedShard;
            session.loadedShards.add(shard);
            uploadedShardCount++;
            onProgress?.call(
              WebDavSyncProgress(
                processed: uploadedShardCount,
                total: sortedShards.length,
                uploaded: session.uploaded,
                downloaded: session.downloaded,
                stage: '正在上传分片快照',
              ),
            );
          },
        );

        if (uploadRateLimited) {
          if (uploadedAnyShard) {
            try {
              await commitBulkManifest();
            } on Object catch (commitError) {
              if (!_isRateLimitError(commitError)) {
                log.error('限流时提交分片清单失败：$commitError');
              }
            }
          }
          log.error(kWebDavRateLimitPausedMessage);
          return session.stats(committed: false, rateLimited: true);
        }

        try {
          await commitBulkManifest();
          manifestDirty = false;
        } on Object catch (error) {
          if (_isRateLimitError(error)) {
            log.error(kWebDavRateLimitPausedMessage);
            return session.stats(committed: false, rateLimited: true);
          }
          rethrow;
        }
      }

      var processed = 0;
      onProgress?.call(
        WebDavSyncProgress(
          processed: 0,
          total: total,
          uploaded: session.uploaded,
          downloaded: session.downloaded,
          stage: '正在扫描笔记...',
        ),
      );
      for (final id in ids) {
        final prevUploaded = session.uploaded;
        final prevDownloaded = session.downloaded;
        final prevDeleted = session.deleted;
        final prevConflicts = session.conflicts;
        try {
          await session.processNote(id);
        } on Object catch (error) {
          if (_isRateLimitError(error)) {
            log.error(kWebDavRateLimitPausedMessage);
            return session.stats(committed: false, rateLimited: true);
          }
          log.error('笔记 $id 同步失败：$error');
          if (session.pendingWrites.writeInFlight) {
            // PUT 报错时远端可能已经落盘，保留原清单供下次核验。
            return session.stats(committed: false);
          }
        }
        processed++;
        if (session.uploaded > prevUploaded ||
            session.deleted > prevDeleted ||
            session.conflicts > prevConflicts) {
          manifestDirty = true;
        }
        final transferred = session.uploaded > prevUploaded ||
            session.downloaded > prevDownloaded;
        final didChange = transferred || session.deleted > prevDeleted;
        if (transferred ||
            processed == 1 ||
            processed == total ||
            processed % 25 == 0) {
          onProgress?.call(
            WebDavSyncProgress(
              processed: processed,
              total: total,
              uploaded: session.uploaded,
              downloaded: session.downloaded,
              stage: '正在同步笔记...',
            ),
          );
        }
        if (session.pendingWrites.completedCount >= effectiveBatchSize) {
          try {
            await commitCheckpoint(processed, total);
          } on Object catch (error) {
            if (_isRateLimitError(error)) {
              log.error(kWebDavRateLimitPausedMessage);
              return session.stats(committed: false, rateLimited: true);
            }
            rethrow;
          }
        }
        if (effectivePacingDelay > Duration.zero && didChange) {
          await _sleep(effectivePacingDelay);
        }
      }

      // 6. 清理超过保留期的墓碑（仅清理既不在本地也不在本轮改动中的）。
      final pruned = session.manifestNotes;
      final expiredIds = <String>[];
      pruned.forEach((id, entry) {
        if (!entry.deleted || session.touchedIds.contains(id)) {
          return;
        }
        final deletedAt = entry.deletedAt ?? entry.updatedAt;
        if (now.difference(deletedAt) > _tombstoneRetention &&
            !local.containsKey(id)) {
          expiredIds.add(id);
        }
      });
      for (final id in expiredIds) {
        pruned.remove(id);
      }
      if (expiredIds.isNotEmpty) {
        manifestDirty = true;
      }

      // 7. 写设备信息 + manifest（提交点：所有笔记文件先落盘，manifest 最后写）。
      onProgress?.call(
        WebDavSyncProgress(
          processed: total,
          total: total,
          uploaded: session.uploaded,
          downloaded: session.downloaded,
          stage: '正在写入同步清单...',
        ),
      );
      final hasSyncChanges = manifestDirty ||
          session.pendingWrites.completedCount > 0 ||
          session.uploaded > 0 ||
          session.downloaded > 0 ||
          session.deleted > 0 ||
          session.conflicts > 0 ||
          session.newConflicts.isNotEmpty;
      final existingDevice = devices[state.deviceId];
      final existingDeviceAt = existingDevice is Map
          ? _parseDate(existingDevice['lastSyncAt'])
          : null;
      final needsDeviceHeartbeat = existingDevice == null ||
          existingDeviceAt == null ||
          now.difference(existingDeviceAt).abs() >= const Duration(hours: 24);
      final shouldWriteManifest =
          manifestDirty || session.pendingWrites.completedCount > 0;

      try {
        if (hasSyncChanges || needsDeviceHeartbeat) {
          final nowIso = now.toUtc().toIso8601String();
          devices[state.deviceId] = <String, dynamic>{
            'name': state.deviceName,
            'platform': state.platform,
            'lastSyncAt': nowIso,
            'appVersion': state.appVersion,
          };
          await _service.uploadFile(
            '${syncRoot}devices/${state.deviceId}.json',
            jsonEncode(<String, dynamic>{
              'protocol': protocolVersion,
              'deviceId': state.deviceId,
              'name': state.deviceName,
              'platform': state.platform,
              'appVersion': state.appVersion,
              'lastSyncAt': nowIso,
            }),
          );
        }
        await session.pendingWrites.verifyBodies(_service, syncRoot);
        if (shouldWriteManifest) {
          final manifestJson = _encodeManifest(
            pruned,
            devices,
            state.deviceId,
            now,
            previous: manifest,
          );
          await _writeManifest(syncRoot, manifestJson, previous: manifest.raw);
        }
      } on Object catch (error) {
        if (_isRateLimitError(error)) {
          log.error(kWebDavRateLimitPausedMessage);
          return session.stats(committed: false, rateLimited: true);
        }
        rethrow;
      }

      // 8. 保存本地状态（基线与冲突日志）。
      var manifestMetaChanged = false;
      if (shouldWriteManifest ||
          (state.lastManifestEtag == null && state.lastManifestMtime == null)) {
        try {
          final info = await _service.getFileInfo('${syncRoot}manifest.json');
          if (info != null) {
            if (state.lastManifestEtag != info.eTag ||
                state.lastManifestMtime != info.mTime) {
              state.lastManifestEtag = info.eTag;
              state.lastManifestMtime = info.mTime;
              manifestMetaChanged = true;
            }
          }
        } on Object {
          // 读取清单元信息失败不影响同步提交。
        }
      }
      if (hasSyncChanges ||
          needsDeviceHeartbeat ||
          manifestMetaChanged ||
          state.lastSyncAt == null) {
        state.lastSyncAt = now;
        state.conflicts.addAll(session.newConflicts);
        if (state.conflicts.length > _maxConflictLog) {
          state.conflicts.removeRange(
            0,
            state.conflicts.length - _maxConflictLog,
          );
        }
        await _saveState(state);
      }
      stateCommitted = true;
      await session.pendingWrites.clearCompleted();

      // 9. 一致性检查：本轮涉及的笔记，本地指纹必须与写入 manifest 的指纹一致。
      final mismatches = await session.verifyConsistency(pruned);
      for (final message in mismatches) {
        log.error(message);
      }

      // 10. 自动整理快照：当 sync/notes/ 下单条 JSON 达到阈值时合并回 16 个分片并清理。
      if (log.errors == 0) {
        await _compactIndividualNotesIfNeeded(
          session: session,
          syncRoot: syncRoot,
          pruned: pruned,
          knownRemoteNoteFiles: knownRemoteNoteFiles,
          now: now,
          maxCompactionPerRun: effectiveMaxCompactionPerRun,
          requestPacingDelay: effectivePacingDelay,
          sleep: _sleep,
          onProgress: onProgress,
        );

        // 11. 低频清理过期历史版本归档（每 7 天最多跑一次）。
        if (state.lastGcAt == null ||
            now.difference(state.lastGcAt!) >= _gcInterval) {
          final gcOk = await _gcExpiredTrashVersionsIfNeeded(
            syncRoot: syncRoot,
            now: now,
            maxDeletes: useLowRequestMode ? 20 : 100,
            requestPacingDelay: effectivePacingDelay,
            sleep: _sleep,
          );
          if (gcOk) {
            state.lastGcAt = now;
            await _saveState(state);
          }
        }
      }

      Log.custom('WebDavSync').info(
        '同步完成：上传 ${session.uploaded}，下载 ${session.downloaded}，'
        '删除 ${session.deleted}，冲突 ${session.conflicts}，错误 ${log.errors}',
      );

      return session.stats(committed: true);
    } finally {
      if (!stateCommitted && session.downloadedBaselines.isNotEmpty) {
        final checkpoint = LocalSyncState(
          deviceId: state.deviceId,
          deviceName: state.deviceName,
          platform: state.platform,
          appVersion: state.appVersion,
          lastSyncAt: persistedLastSyncAt,
          notes: <String, SyncBase>{
            ...persistedBaselines,
            ...session.downloadedBaselines,
          },
          conflicts: List<Map<String, dynamic>>.of(state.conflicts),
        );
        try {
          await _saveState(checkpoint);
        } on Object catch (error) {
          log.error('保存已下载基线失败：$error');
        }
      }
    }
  }

  static const _syncSubdirectories = {
    'notes',
    'devices',
    'trash',
    'assets',
    'snapshots',
    'asset_bundles',
  };

  Future<bool> _hasPendingWrites(Directory dir) async {
    if (!await dir.exists()) {
      return false;
    }
    await for (final entity in dir.list(followLinks: false)) {
      if (entity is File && entity.path.endsWith('.json')) {
        return true;
      }
    }
    return false;
  }

  Future<Map<String, _LocalSnapshot>> _loadLocalSnapshots(
    LocalSyncState state,
  ) async {
    const pageSize = 500;
    var offset = 0;
    final local = <String, _LocalSnapshot>{};
    while (true) {
      final page =
          await _database.getNotesPage(limit: pageSize, offset: offset);
      for (final note in page) {
        final snap = _LocalSnapshot.fromNote(note, retainNote: false);
        final needsNote = state.notes[note.id]?.baseHash != snap.hash;
        local[note.id] = needsNote ? snap.withNote(note) : snap;
      }
      if (page.length < pageSize) {
        break;
      }
      offset += pageSize;
    }
    return local;
  }

  Future<void> _runWithConcurrency<T>(
    List<T> items,
    int concurrency,
    Future<void> Function(T item, int index) task,
  ) async {
    if (items.isEmpty) {
      return;
    }
    if (concurrency <= 1 || items.length == 1) {
      for (var i = 0; i < items.length; i++) {
        await task(items[i], i);
      }
      return;
    }
    var nextIndex = 0;
    Object? firstError;
    StackTrace? firstStack;
    final workerCount = concurrency < items.length ? concurrency : items.length;
    Future<void> worker() async {
      while (firstError == null) {
        final i = nextIndex++;
        if (i >= items.length) {
          return;
        }
        try {
          await task(items[i], i);
        } on Object catch (error, stack) {
          if (firstError == null) {
            firstError = error;
            firstStack = stack;
          }
          return;
        }
      }
    }

    await Future.wait(
      List<Future<void>>.generate(workerCount, (_) => worker()),
    );
    if (firstError != null) {
      Error.throwWithStackTrace(firstError!, firstStack!);
    }
  }

  Future<bool> _gcExpiredTrashVersionsIfNeeded({
    required String syncRoot,
    required DateTime now,
    required int maxDeletes,
    required Duration requestPacingDelay,
    required Future<void> Function(Duration) sleep,
  }) async {
    final prefix = '${syncRoot}trash/versions/';
    List<webdav.File> entries;
    try {
      entries = await _service.listFiles(prefix);
    } on Object catch (error) {
      if (_isRateLimitError(error)) {
        return false;
      }
      return true;
    }

    final candidates = <webdav.File>[];
    for (final entry in entries) {
      final entryPath = entry.path;
      if (entryPath == null || entryPath.isEmpty) {
        continue;
      }
      if (entry.isDir ?? false) {
        try {
          final children = await _service.listFiles(entryPath);
          for (final child in children) {
            if (child.isDir != true && child.path != null) {
              candidates.add(child);
            }
          }
        } on Object catch (error) {
          if (_isRateLimitError(error)) {
            return false;
          }
        }
      } else if (entryPath.contains('/trash/versions/')) {
        candidates.add(entry);
      }
    }

    var deletedCount = 0;
    for (final file in candidates) {
      if (deletedCount >= maxDeletes) {
        break;
      }
      final mTime = file.mTime;
      final filePath = file.path;
      if (mTime == null ||
          filePath == null ||
          now.difference(mTime) <= _tombstoneRetention) {
        continue;
      }
      try {
        await _service.deleteFile(filePath);
        deletedCount++;
        if (requestPacingDelay > Duration.zero) {
          await sleep(requestPacingDelay);
        }
      } on Object catch (error) {
        if (_isRateLimitError(error)) {
          return false;
        }
        Log.custom('WebDavSync').warning('清理过期历史版本 $filePath 失败: $error');
      }
    }
    return true;
  }

  Future<void> _compactIndividualNotesIfNeeded({
    required _SyncSession session,
    required String syncRoot,
    required Map<String, RemoteNoteEntry> pruned,
    required Set<String>? knownRemoteNoteFiles,
    required DateTime now,
    required int maxCompactionPerRun,
    required Duration requestPacingDelay,
    required Future<void> Function(Duration) sleep,
    void Function(WebDavSyncProgress progress)? onProgress,
  }) async {
    var noteFiles = knownRemoteNoteFiles;
    if (noteFiles == null) {
      if (pruned.length < _compactionThreshold) {
        return;
      }
      try {
        final listed = await _service.listFiles('${syncRoot}notes/');
        noteFiles = listed.map((f) => f.name).whereType<String>().toSet();
      } on Object catch (error) {
        Log.custom('WebDavSync').warning('快照整理列出 notes 目录失败: $error');
        return;
      }
    }

    final compactableIds = <String>[];
    for (final name in noteFiles) {
      if (!name.endsWith('.json')) {
        continue;
      }
      final id = name.substring(0, name.length - 5);
      final entry = pruned[id];
      if (entry != null && !entry.deleted && _isPathSegment(id)) {
        compactableIds.add(id);
      }
    }
    if (compactableIds.length < _compactionThreshold) {
      return;
    }

    compactableIds.sort();
    final targetIds = compactableIds.length > maxCompactionPerRun
        ? compactableIds.sublist(0, maxCompactionPerRun)
        : compactableIds;
    onProgress?.call(
      WebDavSyncProgress(
        processed: 0,
        total: targetIds.length,
        uploaded: session.uploaded,
        downloaded: session.downloaded,
        stage: '正在整理同步快照...',
      ),
    );

    final byShard = <String, List<String>>{};
    for (final id in targetIds) {
      byShard.putIfAbsent(syncSnapshotShardKey(id), () => <String>[]).add(id);
    }
    final sortedShards = byShard.keys.toList()..sort();
    var processed = 0;

    for (final shard in sortedShards) {
      final shardIds = byShard[shard]!;
      // 整理前总是重新拉取最新分片，避免用本轮早期缓存的旧分片覆盖其它设备刚整理完的内容。
      session.loadedShards.remove(shard);
      session.remoteShards.remove(shard);
      Map<String, ({String raw, SyncNoteFile record})> existingShard;
      try {
        existingShard = await session.ensureShardLoaded(shard);
      } on Object catch (error) {
        if (_isRateLimitError(error)) {
          return;
        }
        Log.custom('WebDavSync').warning('快照整理加载分片 $shard 失败: $error');
        continue;
      }

      final mergedShard =
          Map<String, ({String raw, SyncNoteFile record})>.from(existingShard);
      final compactedIds = <String>[];
      var shardChanged = false;
      var hitRateLimit = false;

      for (final id in shardIds) {
        final entry = pruned[id]!;
        final current = mergedShard[id];
        if (current != null &&
            _SyncSession._matchesExpected(current.record, entry)) {
          compactedIds.add(id);
          continue;
        }
        try {
          final raw = await _service.downloadFile('${syncRoot}notes/$id.json');
          if (requestPacingDelay > Duration.zero) {
            await sleep(requestPacingDelay);
          }
          final record = _SyncSession._decodeRecord(id, raw, expected: entry);
          mergedShard[id] = (raw: raw, record: record);
          compactedIds.add(id);
          shardChanged = true;
        } on Object catch (error) {
          if (_isRateLimitError(error)) {
            hitRateLimit = true;
            break;
          }
          Log.custom('WebDavSync').warning('快照整理读取笔记 $id 失败: $error');
        }
      }

      if (shardChanged) {
        final rawNotes = <String, String>{
          for (final e in mergedShard.entries) e.key: e.value.raw,
        };
        final gzBytes = await Isolate.run(
          () => _encodeCompactedShardGzip(
            (
              protocol: protocolVersion,
              updatedAtIso: now.toUtc().toIso8601String(),
              rawNotes: rawNotes,
            ),
          ),
        );
        try {
          await _service.uploadBinaryFile(
            '${syncRoot}snapshots/$shard.json.gz',
            gzBytes,
          );
          session.remoteShards[shard] = mergedShard;
          session.loadedShards.add(shard);
        } on Object catch (error) {
          if (_isRateLimitError(error)) {
            return;
          }
          Log.custom('WebDavSync').warning('快照整理上传分片 $shard 失败: $error');
          continue;
        }
      }

      if (hitRateLimit) {
        return;
      }

      for (final id in compactedIds) {
        try {
          await _service.deleteFile('${syncRoot}notes/$id.json');
          noteFiles.remove('$id.json');
          if (requestPacingDelay > Duration.zero) {
            await sleep(requestPacingDelay);
          }
        } on Object catch (error) {
          if (_isRateLimitError(error)) {
            return;
          }
          Log.custom('WebDavSync').warning('快照整理删除旧单条 $id 失败: $error');
        }
        processed++;
        onProgress?.call(
          WebDavSyncProgress(
            processed: processed,
            total: targetIds.length,
            uploaded: session.uploaded,
            downloaded: session.downloaded,
            stage: '正在整理同步快照...',
          ),
        );
      }
    }
  }

  Future<_RemoteManifest> _readManifest(
    String syncRoot, {
    required bool allowInitialize,
  }) async {
    final raw = await _downloadIfPresent(_service, '${syncRoot}manifest.json');
    if (raw == null) {
      if (!allowInitialize) {
        throw StateError('远端同步清单缺失，请恢复清单后重试');
      }
      await _verifyEmptySyncDirectory(syncRoot);
      return (
        raw: null,
        payload: <String, dynamic>{},
        rawNotes: <String, dynamic>{},
        notes: <String, RemoteNoteEntry>{},
        devices: <String, dynamic>{},
      );
    }
    return _decodeManifest(raw);
  }

  _RemoteManifest _decodeManifest(String raw) {
    final decoded = jsonDecode(raw);
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('无效的远端同步清单');
    }
    final protocol = decoded['protocol'];
    if (protocol is int && protocol > protocolVersion) {
      throw WebDavSyncProtocolException(
        '远端同步协议版本 $protocol 高于当前应用支持的 $protocolVersion，请先升级应用',
      );
    }
    if (protocol is! int || protocol != protocolVersion) {
      throw WebDavSyncProtocolException('无效的远端同步协议版本：$protocol');
    }

    final notes = decoded['notes'];
    final devices = decoded['devices'];
    if (notes is! Map<String, dynamic> || devices is! Map<String, dynamic>) {
      throw const FormatException('远端同步清单缺少有效的笔记或设备映射');
    }
    final entries = <String, RemoteNoteEntry>{};
    for (final MapEntry(key: id, value: value) in notes.entries) {
      if (!_isPathSegment(id) || value is! Map<String, dynamic>) {
        throw FormatException('无效的远端清单笔记条目：$id');
      }
      final entry = RemoteNoteEntry.fromJson(value);
      if (entry.deleted && entry.hash != deletedNoteHash(id)) {
        throw FormatException('远端清单墓碑指纹不匹配：$id');
      }
      entries[id] = entry;
    }
    for (final MapEntry(key: id, value: value) in devices.entries) {
      if (!_isPathSegment(id) || value is! Map<String, dynamic>) {
        throw FormatException('无效的远端清单设备条目：$id');
      }
    }
    return (
      raw: raw,
      payload: decoded,
      rawNotes: notes,
      notes: entries,
      devices: Map<String, dynamic>.of(devices),
    );
  }

  String _encodeManifest(
    Map<String, RemoteNoteEntry> notes,
    Map<String, dynamic> devices,
    String deviceId,
    DateTime now, {
    _RemoteManifest? previous,
  }) {
    final ids = notes.keys.toList()..sort();
    return jsonEncode(<String, dynamic>{
      ...?previous?.payload,
      'protocol': protocolVersion,
      'updatedAt': now.toUtc().toIso8601String(),
      'updatedBy': deviceId,
      'devices': devices,
      'notes': <String, dynamic>{
        for (final id in ids)
          id: identical(notes[id], previous?.notes[id])
              ? previous!.rawNotes[id]
              : notes[id]!.toJson(),
      },
    });
  }

  Future<void> _writeManifest(
    String syncRoot,
    String raw, {
    required String? previous,
  }) async {
    final path = '${syncRoot}manifest.json';
    if (await _downloadIfPresent(_service, path) != previous) {
      throw StateError('远端同步清单已变化，请重试');
    }
    await _service.uploadFile(path, raw);
  }

  Future<({String? committed, int recoveredCount, bool rateLimited})>
      _recoverPendingWrites(
    Directory directory,
    String syncRoot,
    _RemoteManifest manifest,
    LocalSyncState state,
    DateTime now, {
    required Duration requestPacingDelay,
    required Future<void> Function(Duration) sleep,
    void Function(WebDavSyncProgress progress)? onProgress,
  }) async {
    if (!await directory.exists()) {
      return (committed: null, recoveredCount: 0, rateLimited: false);
    }
    final pendingFiles = <File>[];
    await for (final entity in directory.list(followLinks: false)) {
      if (entity is File && entity.path.endsWith('.json')) {
        pendingFiles.add(entity);
      }
    }
    pendingFiles.sort((a, b) => a.path.compareTo(b.path));
    if (pendingFiles.isEmpty) {
      return (committed: null, recoveredCount: 0, rateLimited: false);
    }
    final manifestDigest = _syncFileDigest(manifest.raw!);
    final recovered = Map<String, RemoteNoteEntry>.of(manifest.notes);
    final synced = <String, RemoteNoteEntry>{};
    final completed = <File>[];
    var needsCommit = false;
    var rateLimited = false;
    var recoveredCount = 0;
    for (var idx = 0; idx < pendingFiles.length; idx++) {
      final file = pendingFiles[idx];
      onProgress?.call(
        WebDavSyncProgress(
          processed: idx + 1,
          total: pendingFiles.length,
          uploaded: recoveredCount,
          downloaded: 0,
          stage: '正在恢复上次未完成条目',
        ),
      );
      final intent = jsonDecode(await file.readAsString());
      if (intent is! Map<String, dynamic> ||
          intent['id'] is! String ||
          !_isPathSegment(intent['id'] as String) ||
          p.basename(file.path) !=
              '${_syncFileDigest(intent['id'] as String)}.json' ||
          !_isFileDigest(intent['manifest']) ||
          !_isFileDigest(intent['body']) ||
          (intent['previousEntry'] != null &&
              intent['previousEntry'] is! Map<String, dynamic>) ||
          (intent['previousBody'] != null &&
              !_isFileDigest(intent['previousBody'])) ||
          intent['entry'] is! Map<String, dynamic>) {
        throw const FormatException('本地 WebDAV 写入意图无效');
      }
      final id = intent['id'] as String;
      final entry = RemoteNoteEntry.fromJson(
        intent['entry'] as Map<String, dynamic>,
      );
      if (entry.deviceId != state.deviceId || entry.deleted) {
        throw StateError('本地 WebDAV 写入意图设备不匹配：$id');
      }
      final String? raw;
      try {
        raw = await _downloadIfPresent(_service, '${syncRoot}notes/$id.json');
      } on Object catch (error) {
        if (_isRateLimitError(error)) {
          rateLimited = true;
          break;
        }
        rethrow;
      }
      final digest = raw == null ? null : _syncFileDigest(raw);
      final alreadyCommitted = jsonEncode(manifest.notes[id]?.toJson()) ==
          jsonEncode(entry.toJson());
      if (raw != null && digest == intent['body']) {
        _SyncSession._decodeRecord(id, raw, expected: entry);
        if (!alreadyCommitted) {
          final targetUnchanged = intent.containsKey('previousEntry') &&
              jsonEncode(_orderedJson(intent['previousEntry'])) ==
                  jsonEncode(_orderedJson(manifest.rawNotes[id]));
          if (manifestDigest != intent['manifest'] && !targetUnchanged) {
            throw StateError('远端清单的笔记条目已变化，无法恢复写入：$id');
          }
          recovered[id] = entry;
          needsCommit = true;
        }
        synced[id] = entry;
        recoveredCount++;
      } else if (digest == intent['previousBody']) {
        // 中断的 PUT 未覆盖远端，清理过期意图。
      } else if (!alreadyCommitted &&
          raw != null &&
          manifest.notes[id] != null &&
          _matchesCommittedManifestEntry(id, raw, manifest.notes[id]!)) {
        // 远端正文与当前已提交清单条目一致（如另一台设备已完成提交），删除陈旧意图。
      } else if (alreadyCommitted || digest != intent['previousBody']) {
        throw StateError('远端正文已变化，无法恢复笔记写入：$id');
      }
      completed.add(file);
      if (requestPacingDelay > Duration.zero && idx + 1 < pendingFiles.length) {
        await sleep(requestPacingDelay);
      }
    }
    String? committed;
    if (needsCommit) {
      onProgress?.call(
        WebDavSyncProgress(
          processed: completed.length,
          total: pendingFiles.length,
          uploaded: recoveredCount,
          downloaded: 0,
          stage: '正在提交已恢复进度...',
        ),
      );
      committed = _encodeManifest(
        recovered,
        manifest.devices,
        state.deviceId,
        now,
        previous: manifest,
      );
      try {
        await _writeManifest(syncRoot, committed, previous: manifest.raw);
      } on Object catch (error) {
        if (_isRateLimitError(error)) {
          return (committed: null, recoveredCount: 0, rateLimited: true);
        }
        rethrow;
      }
    }
    if (synced.isNotEmpty) {
      for (final MapEntry(key: id, value: entry) in synced.entries) {
        state.notes[id] = SyncBase(
          baseHash: entry.hash,
          remoteHash: entry.hash,
          syncedAt: now,
        );
      }
      await _saveState(state);
    }
    for (final file in completed) {
      await file.delete();
    }
    return (
      committed: committed,
      recoveredCount: recoveredCount,
      rateLimited: rateLimited,
    );
  }

  bool _matchesCommittedManifestEntry(
    String id,
    String raw,
    RemoteNoteEntry expected,
  ) {
    if (expected.deleted) {
      return false;
    }
    try {
      _SyncSession._decodeRecord(id, raw, expected: expected);
      return true;
    } on Object {
      return false;
    }
  }

  Future<void> _verifyEmptySyncDirectory(String syncRoot) async {
    final List<webdav.File> children;
    try {
      children = await _service.listFiles(syncRoot);
    } on WebDavException catch (error) {
      if (error.statusCode != HttpStatus.notFound) {
        rethrow;
      }
      return;
    }
    for (final child in children) {
      if (child.isDir != true || !_syncSubdirectories.contains(child.name)) {
        throw StateError('远端同步目录已有数据，请恢复清单后重试');
      }
      try {
        final files = await _service.listFiles('$syncRoot${child.name}/');
        if (files.isNotEmpty) {
          throw StateError('远端同步目录已有数据，请恢复清单后重试');
        }
      } on WebDavException catch (error) {
        if (error.statusCode != HttpStatus.notFound) {
          rethrow;
        }
      }
    }
  }

  /// 首次同步前把全部本地笔记导出为 JSON 文件存到 `<appData>/sync/backups/`。
  Future<String> _backupLocalBeforeFirstSync(DateTime now) async {
    final appData = await getAppDataDirectory();
    final dir = Directory(p.join(appData.path, 'sync', 'backups'));
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    final json = await _database.exportNotesToJson();
    final stamp = now.toUtc().toIso8601String().replaceAll(RegExp('[:.]'), '-');
    final file = File(p.join(dir.path, 'pre_sync_$stamp.json'));
    await file.writeAsString(json, flush: true);
    return file.path;
  }
}

class _SyncSession {
  _SyncSession({
    required this.service,
    required this.database,
    required this.state,
    required this.now,
    required this.log,
    required this.syncRoot,
    required this.remoteEntries,
    required this.manifestNotes,
    required this.devices,
    required this.local,
    required this.remoteAssets,
    required this.pendingWrites,
  });

  final WebDavService service;
  final DatabaseService database;
  final LocalSyncState state;
  final DateTime now;
  final _SyncRunLog log;
  final String syncRoot;
  final Map<String, RemoteNoteEntry> remoteEntries;
  final Map<String, RemoteNoteEntry> manifestNotes;
  final Map<String, dynamic> devices;
  final Map<String, _LocalSnapshot> local;
  final Set<String> remoteAssets;
  final Map<String, String> bundledAssets = <String, String>{};
  _PendingNoteWrites pendingWrites;
  final Set<String> touchedIds = <String>{};
  final Map<String, SyncBase> downloadedBaselines = <String, SyncBase>{};
  final List<Map<String, dynamic>> newConflicts = <Map<String, dynamic>>[];
  final Map<String, Map<String, ({String raw, SyncNoteFile record})>>
      remoteShards =
      <String, Map<String, ({String raw, SyncNoteFile record})>>{};
  final Set<String> loadedShards = <String>{};
  final Set<String> extractedBundleNames = <String>{};
  Map<String, ({String raw, SyncNoteFile record})>? remoteSnapshot;
  bool remoteSnapshotLoaded = false;

  int uploaded = 0;
  int downloaded = 0;
  int deleted = 0;
  int conflicts = 0;
  int committedUploaded = 0;
  int committedDeleted = 0;
  int committedConflicts = 0;
  int assetsUploaded = 0;
  int assetsSkipped = 0;
  int assetsUnavailable = 0;

  SyncStats stats({required bool committed, bool rateLimited = false}) =>
      SyncStats(
        uploaded: committed ? uploaded : committedUploaded,
        downloaded: downloaded,
        deleted: committed ? deleted : committedDeleted,
        conflicts: committed ? conflicts : committedConflicts,
        errors: log.errors,
        errorSamples: List<String>.unmodifiable(log.errorSamples),
        resourceUploaded: assetsUploaded,
        resourceSkipped: assetsSkipped,
        resourcesUnavailable: assetsUnavailable,
        rateLimited: rateLimited,
      );

  Future<Map<String, ({String raw, SyncNoteFile record})>> ensureShardLoaded(
    String shard,
  ) async {
    if (loadedShards.contains(shard) && remoteShards.containsKey(shard)) {
      return remoteShards[shard]!;
    }
    final loaded = <String, ({String raw, SyncNoteFile record})>{};
    try {
      final bytes = await service
          .downloadBinaryFile('${syncRoot}snapshots/$shard.json.gz');
      final rawBytes = isGzipPayload(bytes) ? gzip.decode(bytes) : bytes;
      final decoded = jsonDecode(utf8.decode(rawBytes));
      if (decoded is! Map<String, dynamic>) {
        throw FormatException('无效的远端分片快照：$shard');
      }
      final protocol = decoded['protocol'];
      if (protocol is int &&
          protocol > WebDavFolderSyncEngine.protocolVersion) {
        throw WebDavSyncProtocolException(
          '远端分片快照协议版本 $protocol 高于当前应用支持的 '
          '${WebDavFolderSyncEngine.protocolVersion}，请先升级应用',
        );
      }
      if (protocol is! int ||
          protocol != WebDavFolderSyncEngine.protocolVersion) {
        throw WebDavSyncProtocolException('无效的远端分片快照协议版本：$protocol');
      }
      final rawNotes = decoded['notes'];
      if (rawNotes is! Map<String, dynamic>) {
        throw FormatException('远端分片快照缺少有效的 notes 映射：$shard');
      }
      for (final MapEntry(key: id, value: value) in rawNotes.entries) {
        if (!_isPathSegment(id) || value is! Map<String, dynamic>) {
          continue;
        }
        final noteRaw = jsonEncode(value);
        try {
          final record = _decodeRecord(id, noteRaw);
          loaded[id] = (raw: noteRaw, record: record);
        } on Object catch (error) {
          log.error('分片快照 $shard 中的笔记 $id 校验失败：$error');
        }
      }
    } on WebDavException catch (error) {
      if (error.statusCode != HttpStatus.notFound) {
        rethrow;
      }
    }
    remoteShards[shard] = loaded;
    loadedShards.add(shard);
    return loaded;
  }

  Future<Map<String, ({String raw, SyncNoteFile record})>>
      ensureRemoteSnapshotLoaded() async {
    if (remoteSnapshotLoaded && remoteSnapshot != null) {
      return remoteSnapshot!;
    }
    final loaded = <String, ({String raw, SyncNoteFile record})>{};
    try {
      final bytes =
          await service.downloadBinaryFile('${syncRoot}snapshot.json.gz');
      final rawBytes = isGzipPayload(bytes) ? gzip.decode(bytes) : bytes;
      final decoded = jsonDecode(utf8.decode(rawBytes));
      if (decoded is! Map<String, dynamic>) {
        throw const FormatException('无效的远端全量快照');
      }
      final protocol = decoded['protocol'];
      if (protocol is int &&
          protocol > WebDavFolderSyncEngine.protocolVersion) {
        throw WebDavSyncProtocolException(
          '远端快照协议版本 $protocol 高于当前应用支持的 '
          '${WebDavFolderSyncEngine.protocolVersion}，请先升级应用',
        );
      }
      if (protocol is! int ||
          protocol != WebDavFolderSyncEngine.protocolVersion) {
        throw WebDavSyncProtocolException('无效的远端快照协议版本：$protocol');
      }
      final rawNotes = decoded['notes'];
      if (rawNotes is! Map<String, dynamic>) {
        throw const FormatException('远端全量快照缺少有效的 notes 映射');
      }
      for (final MapEntry(key: id, value: value) in rawNotes.entries) {
        if (!_isPathSegment(id) || value is! Map<String, dynamic>) {
          continue;
        }
        final noteRaw = jsonEncode(value);
        try {
          final record = _decodeRecord(id, noteRaw);
          loaded[id] = (raw: noteRaw, record: record);
        } on Object catch (error) {
          log.error('快照中的笔记 $id 校验失败：$error');
        }
      }
    } on WebDavException catch (error) {
      if (error.statusCode != HttpStatus.notFound) {
        rethrow;
      }
    }
    remoteSnapshot = loaded;
    remoteSnapshotLoaded = true;
    return loaded;
  }

  String get _notesDir => '${syncRoot}notes/';
  String get _trashDir => '${syncRoot}trash/';
  String get _assetsDir => '${syncRoot}assets/';

  Future<void> processNote(String id) async {
    if (touchedIds.contains(id)) {
      return;
    }
    final localSnap = local[id];
    final remote = remoteEntries[id];
    final base = state.notes[id]?.baseHash;

    // ── 本地没有这条笔记 ──────────────────────────────────────────────────
    if (localSnap == null) {
      if (remote == null) {
        state.notes.remove(id);
        return;
      }
      if (remote.deleted) {
        state.notes[id] = SyncBase(
          baseHash: remote.hash,
          remoteHash: remote.hash,
          syncedAt: now,
        );
        return;
      }
      await _applyRemoteNote(id, remote, expected: null);
      return;
    }

    // ── 远端没有这条笔记 ──────────────────────────────────────────────────
    if (remote == null) {
      if (localSnap.deleted) {
        if (base != null) {
          // 远端曾经有、现在 manifest 里没了：补写墓碑，避免对端复活。
          await _propagateTombstone(localSnap);
        } else {
          state.notes.remove(id);
        }
        return;
      }
      await _uploadLocalNote(localSnap);
      return;
    }

    // ── 两边都有 ──────────────────────────────────────────────────────────
    final localHash = localSnap.hash;
    final changedLocal = localHash != base;
    final changedRemote = remote.hash != state.notes[id]?.remoteHash;

    if (localHash == remote.hash) {
      state.notes[id] = SyncBase(
        baseHash: localHash,
        remoteHash: remote.hash,
        syncedAt: now,
      );
      return;
    }

    // 两边都没动过（例如下载时把图片引用改写成了本机路径，本地指纹天然与
    // 远端不同，但基线记录的正是改写后的本地指纹）：不需要任何操作。
    if (!changedLocal && !changedRemote) {
      return;
    }

    if (!localSnap.deleted && !remote.deleted) {
      if (changedLocal && !changedRemote) {
        await _uploadLocalNote(localSnap);
        return;
      }
      if (!changedLocal && changedRemote) {
        final localNote = await localSnap.requireNote(database);
        await _applyRemoteNote(id, remote, expected: localNote);
        return;
      }
      // 两边都改过（或从未建立基线）：冲突，两个版本都保留。
      await _resolveKeepBothConflict(localSnap, remote);
      return;
    }

    if (localSnap.deleted && !remote.deleted) {
      if (base != null && !changedRemote) {
        await _propagateTombstone(localSnap, remote: remote);
        return;
      }
      // 删除 vs 修改：保留修改版本（远端内容恢复到本地）。
      final localNote = await localSnap.requireNote(database);
      await _applyRemoteNote(id, remote, expected: localNote);
      conflicts++;
      _recordConflict(
        noteId: id,
        kind: 'delete_vs_edit',
        deviceId: remote.deviceId,
        message: '一台设备删除了笔记，另一台设备有修改：已保留修改版本',
      );
      return;
    }

    if (!localSnap.deleted && remote.deleted) {
      if (changedLocal || base == null) {
        // 本地有改动、远端已删除：保留本地修改并重新上传（覆盖墓碑）。
        await _uploadLocalNote(localSnap);
        conflicts++;
        _recordConflict(
          noteId: id,
          kind: 'edit_vs_delete',
          deviceId: remote.deviceId,
          message: '另一台设备删除了笔记，但本机有修改：已保留本机版本',
        );
        return;
      }
      final deletedAt = remote.deletedAt ?? now;
      final localNote = await localSnap.requireNote(database);
      await database.applyWebDavNoteIfUnchanged(
        expected: localNote,
        incoming: localNote,
        deleteAt: deletedAt,
      );
      deleted++;
      touchedIds.add(id);
      state.notes[id] = SyncBase(
        baseHash: remote.hash,
        remoteHash: remote.hash,
        syncedAt: now,
      );
      return;
    }

    // 两边都已删除：对齐墓碑即可。
    state.notes[id] = SyncBase(
      baseHash: remote.hash,
      remoteHash: remote.hash,
      syncedAt: now,
    );
  }

  void _recordConflict({
    required String noteId,
    required String kind,
    required String deviceId,
    required String message,
    String? conflictCopyId,
  }) {
    newConflicts.add(<String, dynamic>{
      'noteId': noteId,
      if (conflictCopyId != null) 'conflictCopyId': conflictCopyId,
      'kind': kind,
      'deviceId': deviceId,
      'at': now.toUtc().toIso8601String(),
      'message': message,
    });
  }

  String _deviceLabel(String deviceId) {
    if (deviceId == state.deviceId) {
      return state.deviceName;
    }
    final info = devices[deviceId];
    if (info is Map) {
      final name = info['name']?.toString();
      if (name != null && name.isNotEmpty) {
        return name;
      }
    }
    if (deviceId.isEmpty) {
      return '另一台设备';
    }
    return '设备 ${deviceId.length > 8 ? deviceId.substring(0, 8) : deviceId}';
  }

  // ── 上传 ────────────────────────────────────────────────────────────────

  Future<void> _uploadLocalNote(
    _LocalSnapshot snap, {
    bool requireAssets = false,
  }) async {
    final note = await snap.requireNote(database);
    final id = note.id;
    if (id.isEmpty) {
      return;
    }
    if (!_isPathSegment(id)) {
      throw FormatException('本地笔记 ID 无效：$id');
    }
    final remote = remoteEntries[id] ?? manifestNotes[id];
    final previous = remote == null
        ? null
        : await _archiveActiveVersion(
            id,
            expected: remote.deleted ? null : remote,
          );
    final assets = await _collectUploadAssets(
      note.content,
      requireAssets: requireAssets,
    );
    var lastRev = remote?.rev ?? 0;
    if (previous != null && previous.record.rev > lastRev) {
      lastRev = previous.record.rev;
    }
    final rev = lastRev + 1;
    final record = SyncNoteFile(
      id: id,
      content: note.content,
      createdAt: note.createdAt,
      updatedAt: note.updatedAt,
      tags: note.tags,
      isPinned: note.isPinned,
      reminderTime: note.reminderTime,
      deleted: false,
      deletedAt: null,
      hash: snap.hash,
      deviceId: state.deviceId,
      rev: rev,
      assets: assets,
    );
    final entry = RemoteNoteEntry(
      hash: snap.hash,
      updatedAt: note.updatedAt,
      deleted: false,
      deviceId: state.deviceId,
      rev: rev,
    );
    await pendingWrites.upload(
      service,
      _notesDir,
      id,
      jsonEncode(record.toJson()),
      entry,
      previousBody:
          (previous?.fromIndividualFile ?? false) ? previous!.raw : null,
      expectedPreviousEntry: previous != null &&
              !previous.fromIndividualFile &&
              remote != null &&
              !remote.deleted
          ? remote
          : null,
    );
    manifestNotes[id] = entry;
    state.notes[id] = SyncBase(
      baseHash: snap.hash,
      remoteHash: snap.hash,
      syncedAt: now,
    );
    touchedIds.add(id);
    uploaded++;
  }

  Future<List<SyncAssetRef>> _collectUploadAssets(
    String content, {
    required bool requireAssets,
  }) async {
    final refs = extractLocalFileRefs(content);
    if (refs.isEmpty) {
      return const <SyncAssetRef>[];
    }
    final appData = await getAppDataDirectory();
    final resolvedAppData = await appData.resolveSymbolicLinks();
    final result = <SyncAssetRef>[];
    for (final ref in refs) {
      final path = localPathFromFileRef(ref);
      if (path.startsWith('http://') || path.startsWith('https://')) {
        continue;
      }
      try {
        final file = File(path);
        final entityType =
            await FileSystemEntity.type(file.path, followLinks: false);
        if (entityType != FileSystemEntityType.file) {
          if (requireAssets) {
            throw StateError('冲突版本附件不存在：$ref');
          }
          WebDavFolderSyncEngine.recordMissingAsset(ref, now: now);
          assetsUnavailable++;
          continue;
        }
        final resolvedPath = await file.resolveSymbolicLinks();
        if (!p.isWithin(resolvedAppData, resolvedPath)) {
          if (requireAssets) {
            throw StateError('冲突版本附件不在应用数据目录内：$ref');
          }
          assetsUnavailable++;
          log.error('拒绝上传应用数据目录外的附件：$ref');
          continue;
        }
        final confinedFile = File(resolvedPath);
        final size = await confinedFile.length();
        if (size <= 0 || size > WebDavFolderSyncEngine.maxAssetBytes) {
          if (requireAssets) {
            throw StateError('冲突版本附件大小无效：$ref');
          }
          assetsUnavailable++;
          continue;
        }
        final digest =
            (await sha1.bind(confinedFile.openRead()).first).toString();
        final name =
            '${digest.substring(0, 24)}${_assetExtension(resolvedPath)}';
        final existingBundle = bundledAssets[name];
        if (existingBundle != null) {
          assetsSkipped++;
          result.add(
            SyncAssetRef(
              ref: ref,
              name: name,
              size: size,
              bundle: existingBundle,
            ),
          );
          continue;
        }
        if (!remoteAssets.contains(name)) {
          await service.uploadFileFromPath('$_assetsDir$name', resolvedPath);
          remoteAssets.add(name);
          assetsUploaded++;
        } else {
          assetsSkipped++;
        }
        result.add(SyncAssetRef(ref: ref, name: name, size: size));
      } on Object catch (error) {
        assetsUnavailable++;
        if (requireAssets || _isRateLimitError(error)) {
          rethrow;
        }
        log.error('附件上传失败 $ref：$error');
      }
    }
    return result;
  }

  Future<
      ({
        Map<
            String,
            List<
                ({
                  String ref,
                  String name,
                  int size,
                  String resolvedPath,
                })>> perNoteRefs,
        Map<String, String> assetToBundle,
      })> _collectAndUploadBulkAssets(
    List<String> noteIds, {
    required int assetBundleThreshold,
    required int maxAssetBundleBytes,
    required int maxBundledSingleAssetBytes,
    void Function(WebDavSyncProgress progress)? onProgress,
  }) async {
    final perNoteRefs = <String,
        List<({String ref, String name, int size, String resolvedPath})>>{};
    final uniqueNewAssets =
        <String, ({String name, int size, String resolvedPath})>{};
    final assetToBundle = <String, String>{};

    Directory? appData;
    String? resolvedAppData;

    for (final id in noteIds) {
      final snap = local[id];
      if (snap == null) {
        continue;
      }
      final note = await snap.requireNote(database);
      final refs = extractLocalFileRefs(note.content);
      if (refs.isEmpty) {
        continue;
      }
      appData ??= await getAppDataDirectory();
      resolvedAppData ??= await appData.resolveSymbolicLinks();
      final noteRefs =
          <({String ref, String name, int size, String resolvedPath})>[];
      for (final ref in refs) {
        final path = localPathFromFileRef(ref);
        if (path.startsWith('http://') || path.startsWith('https://')) {
          continue;
        }
        try {
          final file = File(path);
          final entityType =
              await FileSystemEntity.type(file.path, followLinks: false);
          if (entityType != FileSystemEntityType.file) {
            WebDavFolderSyncEngine.recordMissingAsset(ref, now: now);
            assetsUnavailable++;
            continue;
          }
          final resolvedPath = await file.resolveSymbolicLinks();
          if (!p.isWithin(resolvedAppData, resolvedPath)) {
            assetsUnavailable++;
            log.error('拒绝上传应用数据目录外的附件：$ref');
            continue;
          }
          final confinedFile = File(resolvedPath);
          final size = await confinedFile.length();
          if (size <= 0 || size > WebDavFolderSyncEngine.maxAssetBytes) {
            assetsUnavailable++;
            continue;
          }
          final digest =
              (await sha1.bind(confinedFile.openRead()).first).toString();
          final name =
              '${digest.substring(0, 24)}${_assetExtension(resolvedPath)}';
          noteRefs.add(
            (
              ref: ref,
              name: name,
              size: size,
              resolvedPath: resolvedPath,
            ),
          );
          if (remoteAssets.contains(name)) {
            assetsSkipped++;
          } else {
            uniqueNewAssets.putIfAbsent(
              name,
              () => (name: name, size: size, resolvedPath: resolvedPath),
            );
          }
        } on Object catch (error) {
          assetsUnavailable++;
          if (_isRateLimitError(error)) {
            rethrow;
          }
          log.error('附件准备失败 $ref：$error');
        }
      }
      if (noteRefs.isNotEmpty) {
        perNoteRefs[id] = noteRefs;
      }
    }

    if (uniqueNewAssets.isEmpty) {
      return (perNoteRefs: perNoteRefs, assetToBundle: assetToBundle);
    }

    final bundleCandidates = <({String name, int size, String resolvedPath})>[];
    final individualUploads =
        <({String name, int size, String resolvedPath})>[];
    for (final item in uniqueNewAssets.values) {
      if (item.size <= maxBundledSingleAssetBytes) {
        bundleCandidates.add(item);
      } else {
        individualUploads.add(item);
      }
    }

    final failedAssets = <String>{};

    for (final item in individualUploads) {
      try {
        await service.uploadFileFromPath(
          '$_assetsDir${item.name}',
          item.resolvedPath,
        );
        remoteAssets.add(item.name);
        assetsUploaded++;
      } on Object catch (error) {
        if (_isRateLimitError(error)) {
          rethrow;
        }
        assetsUnavailable++;
        failedAssets.add(item.name);
        log.error('附件上传失败 ${item.name}：$error');
      }
    }

    if (bundleCandidates.length >= assetBundleThreshold) {
      final stamp =
          now.toUtc().toIso8601String().replaceAll(RegExp('[:.]'), '-');
      final chunks = <List<({String name, int size, String resolvedPath})>>[];
      var currentChunk = <({String name, int size, String resolvedPath})>[];
      var currentBytes = 0;
      for (final item in bundleCandidates) {
        if (currentChunk.isNotEmpty &&
            currentBytes + item.size > maxAssetBundleBytes) {
          chunks.add(currentChunk);
          currentChunk = <({String name, int size, String resolvedPath})>[];
          currentBytes = 0;
        }
        currentChunk.add(item);
        currentBytes += item.size;
      }
      if (currentChunk.isNotEmpty) {
        chunks.add(currentChunk);
      }

      for (var chunkIdx = 0; chunkIdx < chunks.length; chunkIdx++) {
        final chunk = chunks[chunkIdx];
        onProgress?.call(
          WebDavSyncProgress(
            processed: chunkIdx,
            total: chunks.length,
            uploaded: uploaded,
            downloaded: downloaded,
            stage: '正在打包上传附件...',
          ),
        );
        final zipItems = <({String name, String resolvedPath})>[
          for (final item in chunk)
            (name: item.name, resolvedPath: item.resolvedPath),
        ];
        final zipBytes = await Isolate.run(
          () => _encodeAssetBundleZip(zipItems),
        );
        final bundleName = 'bundle_${stamp}_$chunkIdx.zip';
        await service.uploadBinaryFile(
          '${syncRoot}asset_bundles/$bundleName',
          zipBytes,
        );
        for (final item in chunk) {
          assetToBundle[item.name] = bundleName;
          bundledAssets[item.name] = bundleName;
          assetsUploaded++;
        }
        onProgress?.call(
          WebDavSyncProgress(
            processed: chunkIdx + 1,
            total: chunks.length,
            uploaded: uploaded,
            downloaded: downloaded,
            stage: '正在打包上传附件...',
          ),
        );
      }
    } else {
      for (final item in bundleCandidates) {
        try {
          await service.uploadFileFromPath(
            '$_assetsDir${item.name}',
            item.resolvedPath,
          );
          remoteAssets.add(item.name);
          assetsUploaded++;
        } on Object catch (error) {
          if (_isRateLimitError(error)) {
            rethrow;
          }
          assetsUnavailable++;
          failedAssets.add(item.name);
          log.error('附件上传失败 ${item.name}：$error');
        }
      }
    }

    if (failedAssets.isNotEmpty) {
      perNoteRefs.removeWhere((_, refs) {
        refs.removeWhere((r) => failedAssets.contains(r.name));
        return refs.isEmpty;
      });
    }

    return (perNoteRefs: perNoteRefs, assetToBundle: assetToBundle);
  }

  String _assetExtension(String path) {
    var ext = p.extension(path).toLowerCase();
    if (ext.isEmpty || ext.length > 9 || !_assetExtPattern.hasMatch(ext)) {
      ext = '.bin';
    }
    return ext;
  }

  // ── 下载 ────────────────────────────────────────────────────────────────

  static bool _matchesExpected(
    SyncNoteFile record,
    RemoteNoteEntry? expected,
  ) =>
      expected == null ||
      (record.hash == expected.hash &&
          record.rev == expected.rev &&
          record.deviceId == expected.deviceId &&
          record.updatedAt.isAtSameMomentAs(expected.updatedAt));

  Future<({String raw, SyncNoteFile record, bool fromIndividualFile})>
      _downloadRecord(
    String id, {
    RemoteNoteEntry? expected,
  }) async {
    final shard = syncSnapshotShardKey(id);
    if (loadedShards.contains(shard)) {
      final shardEntry = remoteShards[shard]?[id];
      if (shardEntry != null && _matchesExpected(shardEntry.record, expected)) {
        return (
          raw: shardEntry.raw,
          record: shardEntry.record,
          fromIndividualFile: false,
        );
      }
    }
    final cached = remoteSnapshot?[id];
    if (cached != null && _matchesExpected(cached.record, expected)) {
      return (
        raw: cached.raw,
        record: cached.record,
        fromIndividualFile: false,
      );
    }
    try {
      final raw = await service.downloadFile('$_notesDir$id.json');
      return (
        raw: raw,
        record: _decodeRecord(id, raw, expected: expected),
        fromIndividualFile: true,
      );
    } on WebDavException catch (error) {
      if (error.statusCode == HttpStatus.notFound) {
        if (!loadedShards.contains(shard)) {
          final shardMap = await ensureShardLoaded(shard);
          final shardEntry = shardMap[id];
          if (shardEntry != null &&
              _matchesExpected(shardEntry.record, expected)) {
            return (
              raw: shardEntry.raw,
              record: shardEntry.record,
              fromIndividualFile: false,
            );
          }
        }
        if (!remoteSnapshotLoaded) {
          final snapshot = await ensureRemoteSnapshotLoaded();
          final entry = snapshot[id];
          if (entry != null && _matchesExpected(entry.record, expected)) {
            return (
              raw: entry.raw,
              record: entry.record,
              fromIndividualFile: false,
            );
          }
        }
      }
      rethrow;
    }
  }

  static SyncNoteFile _decodeRecord(
    String id,
    String raw, {
    RemoteNoteEntry? expected,
  }) {
    final decoded = jsonDecode(raw);
    if (decoded is! Map<String, dynamic> ||
        decoded['protocol'] != WebDavFolderSyncEngine.protocolVersion ||
        decoded['id'] != id ||
        decoded['content'] is! String ||
        _parseDate(decoded['createdAt']) == null ||
        _parseDate(decoded['updatedAt']) == null ||
        (decoded['reminderTime'] != null &&
            _parseDate(decoded['reminderTime']) == null) ||
        decoded['isPinned'] is! bool ||
        decoded['deleted'] != false ||
        decoded['deletedAt'] != null ||
        decoded['rev'] is! int ||
        (decoded['rev'] as int) < 1 ||
        decoded['deviceId'] is! String ||
        (decoded['deviceId'] as String).isEmpty) {
      throw FormatException('远端笔记文件格式错误：$id');
    }
    final rawAssets = decoded['assets'];
    if (rawAssets is! List ||
        rawAssets.any(
          (asset) =>
              asset is! Map<String, dynamic> ||
              asset['ref'] is! String ||
              !(asset['ref'] as String).startsWith('file://') ||
              asset['name'] is! String ||
              !_assetNamePattern.hasMatch(asset['name'] as String) ||
              asset['size'] is! int ||
              (asset['size'] as int) <= 0 ||
              (asset['size'] as int) > WebDavFolderSyncEngine.maxAssetBytes ||
              (asset['bundle'] != null &&
                  (asset['bundle'] is! String ||
                      !_isPathSegment(asset['bundle'] as String))),
        )) {
      throw FormatException('远端笔记附件索引格式错误：$id');
    }
    final record = SyncNoteFile.fromJson(decoded);
    final computed = syncNoteHash(
      content: record.content,
      isPinned: record.isPinned,
      tags: Note.extractTagsFromContent(record.content),
      reminderTime: record.reminderTime,
    );
    if (computed != record.hash ||
        (expected != null &&
            (record.hash != expected.hash ||
                record.rev != expected.rev ||
                record.deviceId != expected.deviceId ||
                !record.updatedAt.isAtSameMomentAs(expected.updatedAt)))) {
      throw StateError('远端笔记校验失败（指纹不一致）：$id');
    }
    return record;
  }

  Future<({String raw, SyncNoteFile record, bool fromIndividualFile})?>
      _archiveActiveVersion(
    String id, {
    RemoteNoteEntry? expected,
  }) async {
    final ({String raw, SyncNoteFile record, bool fromIndividualFile}) previous;
    try {
      previous = await _downloadRecord(id, expected: expected);
    } on WebDavException catch (error) {
      if (expected == null && error.statusCode == HttpStatus.notFound) {
        return null;
      }
      rethrow;
    }
    final record = previous.record;
    await service.uploadFile(
      '${_trashDir}versions/$id/${record.rev}-${record.hash}.json',
      previous.raw,
    );
    return previous;
  }

  static final _assetNamePattern = RegExp(r'^[a-f0-9]{24}\.[a-z0-9]{1,8}$');

  /// 下载笔记并校验指纹，然后把正文里的资源引用本地化。
  Future<({SyncNoteFile record, String localizedContent})> _fetchAndLocalize(
    String id,
    RemoteNoteEntry remote, {
    bool requireAssets = false,
  }) async {
    final record = (await _downloadRecord(id, expected: remote)).record;
    var content = record.content;
    if (record.assets.isNotEmpty) {
      final imagesDir = await getAppImagesDirectory();
      for (final asset in record.assets) {
        if (!content.contains(asset.ref)) {
          continue;
        }
        final localPath = p.join(imagesDir.path, 'sync_${asset.name}');
        final localFile = File(localPath);
        try {
          final alreadyLocal = await localFile.exists();
          if (!alreadyLocal || requireAssets) {
            if (!requireAssets &&
                WebDavFolderSyncEngine.isAssetInCooldown(
                  asset.name,
                  now: now,
                )) {
              assetsUnavailable++;
              continue;
            }
            final bundleName = asset.bundle;
            if (bundleName != null &&
                bundleName.isNotEmpty &&
                _isPathSegment(bundleName) &&
                !extractedBundleNames.contains(bundleName)) {
              try {
                final zipBytes = await service.downloadBinaryFile(
                  '${syncRoot}asset_bundles/$bundleName',
                );
                final payload = zipBytes is Uint8List
                    ? zipBytes
                    : Uint8List.fromList(zipBytes);
                await Isolate.run(
                  () => _extractAssetBundleToDir(
                    (
                      zipBytes: payload,
                      targetDir: imagesDir.path,
                    ),
                  ),
                );
                extractedBundleNames.add(bundleName);
              } on WebDavException catch (error) {
                if (error.statusCode == HttpStatus.notFound) {
                  extractedBundleNames.add(bundleName);
                } else {
                  rethrow;
                }
              } on Object {
                extractedBundleNames.add(bundleName);
              }
            }

            // 附件包直写磁盘后先校验本地文件；若包里没有该附件，流式下载单个文件到临时路径再校验改名。
            var satisfiedFromDisk = false;
            if (await localFile.exists() &&
                await localFile.length() == asset.size) {
              final digest = await sha1.bind(localFile.openRead()).first;
              if (asset.name.startsWith(digest.toString().substring(0, 24))) {
                satisfiedFromDisk = true;
              }
            }
            if (!satisfiedFromDisk) {
              final tmpFile = File(
                '$localPath.sync.tmp.${DateTime.now().microsecondsSinceEpoch}',
              );
              try {
                await service.downloadFileToPath(
                  '$_assetsDir${asset.name}',
                  tmpFile.path,
                );
                final downloadedSize = await tmpFile.length();
                final digest = await sha1.bind(tmpFile.openRead()).first;
                if (downloadedSize != asset.size ||
                    !asset.name.startsWith(
                      digest.toString().substring(0, 24),
                    )) {
                  throw StateError('远端附件校验失败：${asset.name}');
                }
                await tmpFile.rename(localPath);
              } on Object {
                try {
                  if (await tmpFile.exists()) {
                    await tmpFile.delete();
                  }
                } on Object {
                  // 忽略临时文件清理失败。
                }
                rethrow;
              }
            }
          }
          content = content.replaceAll(asset.ref, toLocalFileUri(localPath));
        } on WebDavException catch (error) {
          if (requireAssets) {
            rethrow;
          }
          if (error.statusCode == HttpStatus.notFound) {
            WebDavFolderSyncEngine.recordMissingAsset(asset.name, now: now);
            assetsUnavailable++;
          }
          log.error('附件下载失败 ${asset.name}：$error');
        } on Object catch (error) {
          if (requireAssets) {
            rethrow;
          }
          // 资源下载失败不阻断笔记同步：正文保留原引用，下次有变化时再试。
          log.error('附件下载失败 ${asset.name}：$error');
        }
      }
    }
    return (record: record, localizedContent: content);
  }

  Future<void> _applyRemoteNote(
    String id,
    RemoteNoteEntry remote, {
    required Note? expected,
  }) async {
    final fetched = await _fetchAndLocalize(id, remote);
    final record = fetched.record;
    final content = fetched.localizedContent;

    final note = Note(
      id: id,
      content: content,
      createdAt: record.createdAt,
      updatedAt: record.updatedAt,
      tags: Note.extractTagsFromContent(content),
      creator: expected?.creator ?? 'local',
      isSynced: true,
      isPinned: record.isPinned,
      visibility: expected?.visibility ?? 'PRIVATE',
      resourceList: expected?.resourceList ?? const <Map<String, dynamic>>[],
      relations: expected?.relations ?? const <Map<String, dynamic>>[],
      reminderTime: record.reminderTime,
      lastSyncTime: now,
      remoteId: expected?.remoteId,
    );
    await database.applyWebDavNoteIfUnchanged(
      expected: expected,
      incoming: note,
    );
    final savedSnap = _LocalSnapshot.fromNote(note);
    local[id] = savedSnap;
    final baseline = SyncBase(
      // 基线记「本机落地后的指纹」：带图片的笔记下载后正文里的资源引用被改写为
      // 本机路径，本地指纹不再等于远端指纹，但基线对齐后不会被误判为本地修改。
      baseHash: savedSnap.hash,
      remoteHash: remote.hash,
      syncedAt: now,
    );
    state.notes[id] = baseline;
    downloadedBaselines[id] = baseline;
    touchedIds.add(id);
    downloaded++;
  }

  /// 两边都修改：本地版本继续作为原笔记（上传），远端版本在本机另存为冲突副本。
  Future<void> _resolveKeepBothConflict(
    _LocalSnapshot localSnap,
    RemoteNoteEntry remote,
  ) async {
    final noteId = localSnap.id;
    final fetched =
        await _fetchAndLocalize(noteId, remote, requireAssets: true);
    final deviceLabel = _deviceLabel(remote.deviceId);
    final stamp = _formatTime(remote.updatedAt);
    final banner = '> ⚠️ 同步冲突副本：本机与「$deviceLabel」的修改发生冲突，'
        '这里保留的是对方的版本（$stamp）。\n\n';
    final copyTemplate = Note(
      id: '',
      content: banner + fetched.localizedContent,
      createdAt: now,
      updatedAt: now,
      tags: Note.extractTagsFromContent(fetched.localizedContent),
      creator: 'local',
      reminderTime: fetched.record.reminderTime,
      lastSyncTime: now,
    );
    final copyHash = _LocalSnapshot.fromNote(copyTemplate).hash;
    var attempt = 0;
    late _LocalSnapshot copySnap;
    while (true) {
      final copyId = const Uuid().v5(
        Namespace.url.value,
        jsonEncode([state.deviceId, noteId, remote.rev, remote.hash, attempt]),
      );
      final existing = local[copyId];
      final remoteCopy = manifestNotes[copyId];
      if (remoteCopy != null) {
        if (existing != null &&
            !existing.deleted &&
            existing.hash == copyHash &&
            !remoteCopy.deleted &&
            remoteCopy.hash == copyHash) {
          await _downloadRecord(copyId, expected: remoteCopy);
          copySnap = existing;
          break;
        }
        attempt++;
        continue;
      }
      if (await _downloadIfPresent(service, '$_notesDir$copyId.json') != null) {
        // 有正文但未列入清单，无法判断是哪台设备写入的。
        attempt++;
        continue;
      }
      if (existing != null && !existing.deleted && existing.hash == copyHash) {
        copySnap = existing;
        break;
      }
      if (existing == null) {
        final copyNote = copyTemplate.copyWith(id: copyId);
        await database.applyWebDavNoteIfUnchanged(
          expected: null,
          incoming: copyNote,
        );
        copySnap = _LocalSnapshot.fromNote(copyNote);
        local[copyId] = copySnap;
        break;
      }
      attempt++;
    }
    if (!manifestNotes.containsKey(copySnap.id)) {
      await _uploadLocalNote(copySnap, requireAssets: true);
    }
    await _uploadLocalNote(localSnap, requireAssets: true);
    conflicts++;
    _recordConflict(
      noteId: noteId,
      conflictCopyId: copySnap.id,
      kind: 'both_edited',
      deviceId: remote.deviceId,
      message: '两台设备同时修改了这篇笔记：本机版本保留原笔记，对方版本已另存为冲突副本',
    );
  }

  Future<void> _propagateTombstone(
    _LocalSnapshot localSnap, {
    RemoteNoteEntry? remote,
  }) async {
    final note = await localSnap.requireNote(database);
    final id = note.id;
    final deletedAt = note.deletedAt ?? now;
    final rev = (remote?.rev ?? 0) + 1;
    final active = remote == null
        ? null
        : (await _archiveActiveVersion(id, expected: remote))?.record;
    final archive = SyncNoteFile(
      id: id,
      content: active?.content ?? note.content,
      createdAt: active?.createdAt ?? note.createdAt,
      updatedAt: active?.updatedAt ?? note.updatedAt,
      tags: active?.tags ?? note.tags,
      isPinned: active?.isPinned ?? note.isPinned,
      reminderTime: active == null ? note.reminderTime : active.reminderTime,
      deleted: true,
      deletedAt: deletedAt,
      hash: localSnap.hash,
      deviceId: state.deviceId,
      rev: rev,
      assets: active?.assets ?? const <SyncAssetRef>[],
    );
    // 先归档到 trash/。墓碑随清单发布，保留活动文件供旧清单读取。
    await service.uploadFile(
      '$_trashDir$id.json',
      jsonEncode(archive.toJson()),
    );
    manifestNotes[id] = RemoteNoteEntry(
      hash: localSnap.hash,
      updatedAt: deletedAt,
      deleted: true,
      deletedAt: deletedAt,
      deviceId: state.deviceId,
      rev: rev,
    );
    state.notes[id] = SyncBase(
      baseHash: localSnap.hash,
      remoteHash: localSnap.hash,
      syncedAt: now,
    );
    touchedIds.add(id);
    deleted++;
  }

  // ── 一致性检查 ────────────────────────────────────────────────────────────

  Future<List<String>> verifyConsistency(
    Map<String, RemoteNoteEntry> finalManifestNotes,
  ) async {
    if (touchedIds.isEmpty) {
      return const <String>[];
    }
    final fresh = <String, _LocalSnapshot>{};
    for (final note in await database.getNotesByIdsIncludingDeleted(
      touchedIds,
    )) {
      fresh[note.id] = _LocalSnapshot.fromNote(note);
    }
    final problems = <String>[];
    for (final id in touchedIds) {
      final entry = finalManifestNotes[id];
      final localSnap = fresh[id];
      if (entry == null) {
        problems.add('一致性检查：笔记 $id 写入清单后又在本地消失');
        continue;
      }
      if (localSnap == null) {
        problems.add('一致性检查：笔记 $id 在清单中存在但本地找不到');
        continue;
      }
      final expectedBase = state.notes[id]?.baseHash;
      if (localSnap.hash != entry.hash && localSnap.hash != expectedBase) {
        final n = await localSnap.requireNote(database);
        problems.add(
          '一致性检查：笔记 $id 本地指纹与远端清单不一致'
          '（local=${localSnap.hash} manifest=${entry.hash} base=$expectedBase '
          'pinned=${n.isPinned} contentLength=${n.content.length}）',
        );
      }
    }
    return problems;
  }

  String _formatTime(DateTime time) {
    final local = time.toLocal();
    String two(int v) => v.toString().padLeft(2, '0');
    return '${local.year}-${two(local.month)}-${two(local.day)} '
        '${two(local.hour)}:${two(local.minute)}';
  }
}

/// 调试用：读取本地同步状态里的冲突日志（已按时间顺序保存最近 30 条）。
Future<List<Map<String, dynamic>>> readSyncConflictLog({
  String? stateFilePath,
}) async {
  final path = stateFilePath ??
      p.join((await getAppDataDirectory()).path, 'sync', 'state.json');
  final file = File(path);
  if (!await file.exists()) {
    return const <Map<String, dynamic>>[];
  }
  try {
    final decoded = jsonDecode(await file.readAsString());
    if (decoded is Map && decoded['conflicts'] is List) {
      return (decoded['conflicts'] as List<dynamic>)
          .whereType<Map<Object?, Object?>>()
          .map(Map<String, dynamic>.from)
          .toList();
    }
  } on Object {
    // 状态文件损坏时直接当作没有冲突记录。
  }
  return const <Map<String, dynamic>>[];
}
