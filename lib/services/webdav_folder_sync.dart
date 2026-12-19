import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:inkpaper/config/app_config.dart';
import 'package:inkpaper/models/note_model.dart';
import 'package:inkpaper/platform/app_storage.dart';
import 'package:inkpaper/platform/platform_capabilities.dart';
import 'package:inkpaper/services/database_service.dart';
import 'package:inkpaper/services/webdav_service.dart';
import 'package:inkpaper/services/webdav_sync_engine.dart' show SyncStats;
import 'package:inkpaper/utils/logger.dart';
import 'package:path/path.dart' as p;
import 'package:uuid/uuid.dart';

/// 远端同步协议版本高于当前应用时抛出（不可静默降级，避免写坏远端数据）。
class WebDavSyncProtocolException implements Exception {
  const WebDavSyncProtocolException(this.message);

  final String message;

  @override
  String toString() => message;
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

/// 软删笔记（墓碑）的指纹：只与 id 有关，保证各设备对同一条删除得到相同 hash。
String deletedNoteHash(String noteId) =>
    sha1.convert(utf8.encode('DELETED|$noteId')).toString();

final RegExp _localFileRefPattern = RegExp(r'file://[^\s)]+');

/// 从正文中提取所有本地 `file://` 引用（图片、附件），保持出现顺序并去重。
List<String> extractLocalFileRefs(String content) {
  final seen = <String>{};
  final refs = <String>[];
  for (final match in _localFileRefPattern.allMatches(content)) {
    final ref = match.group(0)!;
    if (seen.add(ref)) {
      refs.add(ref);
    }
  }
  return refs;
}

/// `file://C:\a\b.png` / `file:///data/...` → 本地文件系统路径。
String localPathFromFileRef(String ref) {
  var path = ref;
  if (path.startsWith('file://')) {
    path = path.substring('file://'.length);
  }
  if (path.endsWith(')')) {
    path = path.substring(0, path.length - 1);
  }
  return path;
}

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
    return RemoteNoteEntry(
      hash: json['hash']?.toString() ?? '',
      updatedAt: DateTime.tryParse(json['updatedAt']?.toString() ?? '') ??
          DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
      deleted: json['deleted'] == true,
      deletedAt: DateTime.tryParse(json['deletedAt']?.toString() ?? ''),
      deviceId: json['deviceId']?.toString() ?? '',
      rev: (json['rev'] as num?)?.toInt() ?? 0,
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
  });

  /// 上传设备正文里出现的原始引用（`file://...`）。
  final String ref;

  /// 内容寻址文件名：`<sha1 前 24 位><扩展名>`。
  final String name;
  final int size;

  Map<String, dynamic> toJson() =>
      <String, dynamic>{'ref': ref, 'name': name, 'size': size};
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
      notes: notes,
      conflicts: (json['conflicts'] as List<dynamic>? ?? const [])
          .whereType<Map<Object?, Object?>>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList(),
    );
  }

  String deviceId;
  String deviceName;
  String platform;
  String appVersion;
  DateTime? lastSyncAt;
  final Map<String, SyncBase> notes;
  final List<Map<String, dynamic>> conflicts;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'protocol': WebDavFolderSyncEngine.protocolVersion,
        'deviceId': deviceId,
        'deviceName': deviceName,
        'platform': platform,
        'appVersion': appVersion,
        'lastSyncAt': lastSyncAt?.toUtc().toIso8601String(),
        'notes': notes.map((key, value) => MapEntry(key, value.toJson())),
        'conflicts': conflicts,
      };
}

class _LocalSnapshot {
  _LocalSnapshot({
    required this.note,
    required this.deleted,
    required this.hash,
  });

  factory _LocalSnapshot.fromNote(Note note) {
    final deleted = note.rowStatus == 'DELETED' || note.isDeleted;
    return _LocalSnapshot(
      note: note,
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
    );
  }

  final Note note;
  final bool deleted;
  final String hash;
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
  })  : _stateFilePathOverride = stateFilePath,
        _deviceNameOverride = deviceName,
        _clock = clock ?? DateTime.now;

  static const int protocolVersion = 1;
  static const int _maxConflictLog = 30;
  static const Duration _tombstoneRetention = Duration(days: 180);

  /// 单个附件参与同步的体积上限（超过的大视频跳过并计入 unavailable）。
  static const int maxAssetBytes = 64 * 1024 * 1024;

  final WebDavService _service;
  final DatabaseService _database;
  final String? _stateFilePathOverride;
  final String? _deviceNameOverride;
  final DateTime Function() _clock;
  bool _running = false;

  Future<SyncStats> sync() async {
    if (_running) {
      throw StateError('WebDAV 同步正在进行中，请稍后再试');
    }
    _running = true;
    try {
      return await _run();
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
    if (!await file.exists()) {
      return _createState();
    }
    try {
      final decoded = jsonDecode(await file.readAsString());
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
    String host = '';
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

  Future<SyncStats> _run() async {
    final config = _service.config;
    if (config == null || !config.isValid) {
      throw Exception('WebDAV 配置未设置');
    }
    final now = _clock();
    final log = _SyncRunLog();
    var state = await readState();
    final isFirstSyncForDevice = state.lastSyncAt == null;

    final baseDir = config.fullSyncPath.endsWith('/')
        ? config.fullSyncPath
        : '${config.fullSyncPath}/';
    final syncRoot = '${baseDir}sync/';

    // 1. 首次同步前先做一份本地 JSON 备份，任何同步逻辑出错都能找回原始数据。
    if (isFirstSyncForDevice) {
      try {
        final backupPath = await _backupLocalBeforeFirstSync(now);
        Log.custom('WebDavSync').info('首次同步前本地备份：$backupPath');
      } on Object catch (error) {
        log.error('首次同步前本地备份失败：$error');
      }
    }

    // 2. 建立远端目录结构（已存在时服务端返回 405，WebDavService 会吞掉）。
    for (final dir in <String>[
      syncRoot,
      '${syncRoot}notes/',
      '${syncRoot}devices/',
      '${syncRoot}trash/',
      '${syncRoot}assets/',
    ]) {
      try {
        await _service.createFolder(dir);
      } on Object catch (error) {
        Log.custom('WebDavSync').warning('创建目录失败 $dir: $error');
      }
    }

    // 3. 读取远端 manifest.json（首次同步时不存在）。
    Map<String, RemoteNoteEntry> remoteEntries = <String, RemoteNoteEntry>{};
    Map<String, dynamic> devices = <String, dynamic>{};
    try {
      final raw = await _service.downloadFile('${syncRoot}manifest.json');
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        final protocol = (decoded['protocol'] as num?)?.toInt();
        if (protocol != null && protocol > protocolVersion) {
          throw WebDavSyncProtocolException(
            '远端同步协议版本 $protocol 高于当前应用支持的 $protocolVersion，请先升级应用',
          );
        }
        final notes = decoded['notes'];
        if (notes is Map) {
          notes.forEach((key, value) {
            if (key != null && value is Map) {
              remoteEntries[key.toString()] = RemoteNoteEntry.fromJson(
                Map<String, dynamic>.from(value),
              );
            }
          });
        }
        final remoteDevices = decoded['devices'];
        if (remoteDevices is Map) {
          devices = Map<String, dynamic>.from(remoteDevices);
        }
      }
    } on WebDavSyncProtocolException {
      rethrow;
    } on Object {
      // 远端还没有 manifest：第一次同步。
      remoteEntries = <String, RemoteNoteEntry>{};
    }

    // 4. 本地快照（含软删行，用来传播删除）。
    final local = <String, _LocalSnapshot>{};
    for (final note in await _database.getNotes()) {
      local[note.id] = _LocalSnapshot.fromNote(note);
    }
    for (final note in await _database.getDeletedNotes()) {
      local[note.id] = _LocalSnapshot.fromNote(note);
    }

    // 5. 远端资源文件列表（内容寻址，存在即同内容）。
    var remoteAssets = <String>{};
    try {
      final files = await _service.listFiles('${syncRoot}assets/');
      remoteAssets = files.map((f) => f.name).whereType<String>().toSet();
    } on Object catch (error) {
      Log.custom('WebDavSync').warning('列出远端资源失败: $error');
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
    );

    final ids = <String>{
      ...local.keys,
      ...remoteEntries.keys,
      ...state.notes.keys,
    }.toList()
      ..sort();

    for (final id in ids) {
      try {
        await session.processNote(id);
      } on Object catch (error) {
        log.error('笔记 $id 同步失败：$error');
        Log.custom('WebDavSync').warning('笔记 $id 同步失败: $error');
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

    // 7. 写设备信息 + manifest（提交点：所有笔记文件先落盘，manifest 最后写）。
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
    final sortedNoteIds = pruned.keys.toList()..sort();
    final manifestJson = <String, dynamic>{
      'protocol': protocolVersion,
      'updatedAt': nowIso,
      'updatedBy': state.deviceId,
      'devices': devices,
      'notes': <String, dynamic>{
        for (final id in sortedNoteIds) id: pruned[id]!.toJson(),
      },
    };
    await _service.uploadFile(
        '${syncRoot}manifest.json', jsonEncode(manifestJson));

    // 8. 保存本地状态（基线与冲突日志）。
    state.lastSyncAt = now;
    state.conflicts.addAll(session.newConflicts);
    if (state.conflicts.length > _maxConflictLog) {
      state.conflicts.removeRange(
        0,
        state.conflicts.length - _maxConflictLog,
      );
    }
    await _saveState(state);

    // 9. 一致性检查：本轮涉及的笔记，本地指纹必须与写入 manifest 的指纹一致。
    final mismatches = await session.verifyConsistency(pruned);
    for (final message in mismatches) {
      log.error(message);
    }

    Log.custom('WebDavSync').info(
      '同步完成：上传 ${session.uploaded}，下载 ${session.downloaded}，'
      '删除 ${session.deleted}，冲突 ${session.conflicts}，错误 ${log.errors}',
    );

    return SyncStats(
      uploaded: session.uploaded,
      downloaded: session.downloaded,
      deleted: session.deleted,
      conflicts: session.conflicts,
      errors: log.errors,
      errorSamples: List<String>.unmodifiable(log.errorSamples),
      resourceUploaded: session.assetsUploaded,
      resourceSkipped: session.assetsSkipped,
      resourcesUnavailable: session.assetsUnavailable,
    );
  }

  /// 首次同步前把全部本地笔记导出为 JSON 文件存到 `<appData>/sync/backups/`。
  Future<String> _backupLocalBeforeFirstSync(DateTime now) async {
    final appData = await getAppDataDirectory();
    final dir = Directory(p.join(appData.path, 'sync', 'backups'));
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    final json = await _database.exportNotesToJson();
    final stamp =
        now.toUtc().toIso8601String().replaceAll(RegExp(r'[:.]'), '-');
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
  final Set<String> touchedIds = <String>{};
  final List<Map<String, dynamic>> newConflicts = <Map<String, dynamic>>[];

  int uploaded = 0;
  int downloaded = 0;
  int deleted = 0;
  int conflicts = 0;
  int assetsUploaded = 0;
  int assetsSkipped = 0;
  int assetsUnavailable = 0;

  String get _notesDir => '${syncRoot}notes/';
  String get _trashDir => '${syncRoot}trash/';
  String get _assetsDir => '${syncRoot}assets/';

  Future<void> processNote(String id) async {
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
      await _applyRemoteNote(id, remote, resurrect: false);
      return;
    }

    // ── 远端没有这条笔记 ──────────────────────────────────────────────────
    if (remote == null) {
      if (localSnap.deleted) {
        if (base != null) {
          // 远端曾经有、现在 manifest 里没了：补写墓碑，避免对端复活。
          await _propagateTombstone(localSnap, existingRev: 0);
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
    final changedRemote = remote.hash != base;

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
        await _applyRemoteNote(id, remote, resurrect: false);
        return;
      }
      // 两边都改过（或从未建立基线）：冲突，两个版本都保留。
      await _resolveKeepBothConflict(localSnap, remote);
      return;
    }

    if (localSnap.deleted && !remote.deleted) {
      if (base != null && !changedRemote) {
        await _propagateTombstone(localSnap, existingRev: remote.rev);
        return;
      }
      // 删除 vs 修改：保留修改版本（远端内容恢复到本地）。
      conflicts++;
      _recordConflict(
        noteId: id,
        kind: 'delete_vs_edit',
        deviceId: remote.deviceId,
        message: '一台设备删除了笔记，另一台设备有修改：已保留修改版本',
      );
      await _applyRemoteNote(id, remote, resurrect: true);
      return;
    }

    if (!localSnap.deleted && remote.deleted) {
      if (changedLocal || base == null) {
        // 本地有改动、远端已删除：保留本地修改并重新上传（覆盖墓碑）。
        conflicts++;
        _recordConflict(
          noteId: id,
          kind: 'edit_vs_delete',
          deviceId: remote.deviceId,
          message: '另一台设备删除了笔记，但本机有修改：已保留本机版本',
        );
        await _uploadLocalNote(localSnap);
        return;
      }
      final deletedAt = remote.deletedAt ?? now;
      await database.softDeleteNote(id, deletedAt: deletedAt);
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

  Future<void> _uploadLocalNote(_LocalSnapshot snap) async {
    final note = snap.note;
    final id = note.id;
    if (id.isEmpty) {
      return;
    }
    final assets = await _collectUploadAssets(note.content);
    final rev = (remoteEntries[id]?.rev ?? manifestNotes[id]?.rev ?? 0) + 1;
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
    final json = jsonEncode(record.toJson());
    await service.uploadFile('$_notesDir$id.json', json);
    manifestNotes[id] = RemoteNoteEntry(
      hash: snap.hash,
      updatedAt: note.updatedAt,
      deleted: false,
      deviceId: state.deviceId,
      rev: rev,
    );
    state.notes[id] = SyncBase(
      baseHash: snap.hash,
      remoteHash: snap.hash,
      syncedAt: now,
    );
    touchedIds.add(id);
    uploaded++;
  }

  Future<List<SyncAssetRef>> _collectUploadAssets(String content) async {
    final refs = extractLocalFileRefs(content);
    if (refs.isEmpty) {
      return const <SyncAssetRef>[];
    }
    final result = <SyncAssetRef>[];
    for (final ref in refs) {
      final path = localPathFromFileRef(ref);
      if (path.startsWith('http://') || path.startsWith('https://')) {
        continue;
      }
      try {
        final file = File(path);
        if (!await file.exists()) {
          assetsUnavailable++;
          continue;
        }
        final size = await file.length();
        if (size <= 0 || size > WebDavFolderSyncEngine.maxAssetBytes) {
          assetsUnavailable++;
          continue;
        }
        final bytes = await file.readAsBytes();
        final digest = sha1.convert(bytes).toString();
        final name = '${digest.substring(0, 24)}${_assetExtension(path)}';
        if (!remoteAssets.contains(name)) {
          await service.uploadFileFromPath('$_assetsDir$name', path);
          remoteAssets.add(name);
          assetsUploaded++;
        } else {
          assetsSkipped++;
        }
        result.add(SyncAssetRef(ref: ref, name: name, size: size));
      } on Object catch (error) {
        assetsUnavailable++;
        log.error('附件上传失败 $ref：$error');
      }
    }
    return result;
  }

  String _assetExtension(String path) {
    var ext = p.extension(path).toLowerCase();
    if (ext.isEmpty ||
        ext.length > 9 ||
        !RegExp(r'^\.[a-z0-9]+$').hasMatch(ext)) {
      ext = '.bin';
    }
    return ext;
  }

  // ── 下载 ────────────────────────────────────────────────────────────────

  Future<SyncNoteFile> _downloadRecord(String id) async {
    final raw = await service.downloadFile('$_notesDir$id.json');
    final decoded = jsonDecode(raw);
    if (decoded is! Map) {
      throw FormatException('远端笔记文件格式错误：$id');
    }
    final record = SyncNoteFile.fromJson(Map<String, dynamic>.from(decoded));
    if (record.id != id) {
      throw FormatException('远端笔记 id 不匹配：期望 $id，实际 ${record.id}');
    }
    return record;
  }

  /// 下载笔记并校验指纹，然后把正文里的资源引用本地化。
  Future<({SyncNoteFile record, String localizedContent})> _fetchAndLocalize(
    String id,
    RemoteNoteEntry remote,
  ) async {
    final record = await _downloadRecord(id);
    final computed = record.deleted
        ? deletedNoteHash(id)
        : syncNoteHash(
            content: record.content,
            isPinned: record.isPinned,
            tags: Note.extractTagsFromContent(record.content),
            reminderTime: record.reminderTime,
          );
    if (computed != record.hash || record.hash != remote.hash) {
      throw StateError('远端笔记校验失败（指纹不一致）：$id');
    }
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
          if (!await localFile.exists()) {
            final bytes = await service.downloadBinaryFile(
              '$_assetsDir${asset.name}',
            );
            if (bytes.isEmpty) {
              continue;
            }
            await localFile.writeAsBytes(bytes, flush: true);
          }
          content = content.replaceAll(asset.ref, 'file://$localPath');
        } on Object catch (error) {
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
    required bool resurrect,
  }) async {
    final fetched = await _fetchAndLocalize(id, remote);
    final record = fetched.record;
    final content = fetched.localizedContent;
    final previous = local[id]?.note;
    final wasDeletedLocally = local[id]?.deleted ?? false;

    final note = Note(
      id: id,
      content: content,
      createdAt: record.createdAt,
      updatedAt: record.updatedAt,
      tags: Note.extractTagsFromContent(content),
      creator: previous?.creator ?? 'local',
      isSynced: true,
      isPinned: record.isPinned,
      visibility: previous?.visibility ?? 'PRIVATE',
      rowStatus: 'NORMAL',
      resourceList: previous?.resourceList ?? const <Map<String, dynamic>>[],
      relations: previous?.relations ?? const <Map<String, dynamic>>[],
      reminderTime: record.reminderTime,
      lastSyncTime: now,
      deletedAt: null,
      remoteId: previous?.remoteId,
    );
    if (wasDeletedLocally) {
      // 软删行在库里是 DELETED 状态，saveNote 的 UPDATE 不会命中，必须先恢复成
      // 活动行再写入远端内容。
      await database.restoreDeletedNote(id);
    }
    await database.saveNote(note);
    final savedSnap = _LocalSnapshot.fromNote(note);
    local[id] = savedSnap;
    state.notes[id] = SyncBase(
      // 基线记「本机落地后的指纹」：带图片的笔记下载后正文里的资源引用被改写为
      // 本机路径，本地指纹不再等于远端指纹，但基线对齐后不会被误判为本地修改。
      baseHash: savedSnap.hash,
      remoteHash: remote.hash,
      syncedAt: now,
    );
    touchedIds.add(id);
    downloaded++;
  }

  /// 两边都修改：本地版本继续作为原笔记（上传），远端版本在本机另存为冲突副本。
  Future<void> _resolveKeepBothConflict(
    _LocalSnapshot localSnap,
    RemoteNoteEntry remote,
  ) async {
    conflicts++;
    final noteId = localSnap.note.id;
    String? copyId;
    String copyError = '';
    try {
      final fetched = await _fetchAndLocalize(noteId, remote);
      final remoteRecord = fetched.record;
      final deviceLabel = _deviceLabel(remote.deviceId);
      final stamp = _formatTime(remote.updatedAt);
      final banner = '> ⚠️ 同步冲突副本：本机与「$deviceLabel」的修改发生冲突，'
          '这里保留的是对方的版本（$stamp）。\n\n';
      copyId = const Uuid().v4();
      final copyNote = Note(
        id: copyId,
        content: banner + fetched.localizedContent,
        createdAt: now,
        updatedAt: now,
        tags: Note.extractTagsFromContent(fetched.localizedContent),
        creator: 'local',
        isSynced: false,
        isPinned: false,
        visibility: 'PRIVATE',
        rowStatus: 'NORMAL',
        reminderTime: remoteRecord.reminderTime,
        lastSyncTime: now,
      );
      await database.saveNote(copyNote);
      final copySnap = _LocalSnapshot.fromNote(copyNote);
      local[copyId] = copySnap;
      await _uploadLocalNote(copySnap);
    } on Object catch (error) {
      copyError = error.toString();
      log.error('保存冲突副本失败 $noteId：$error');
    }
    await _uploadLocalNote(localSnap);
    _recordConflict(
      noteId: noteId,
      conflictCopyId: copyId,
      kind: 'both_edited',
      deviceId: remote.deviceId,
      message: copyId == null
          ? '两台设备同时修改了这篇笔记：已保留本机版本，对方版本未能落盘（$copyError）'
          : '两台设备同时修改了这篇笔记：本机版本保留原笔记，对方版本已另存为冲突副本',
    );
  }

  Future<void> _propagateTombstone(
    _LocalSnapshot localSnap, {
    required int existingRev,
  }) async {
    final note = localSnap.note;
    final id = note.id;
    final deletedAt = note.deletedAt ?? now;
    final rev = existingRev + 1;
    final archive = SyncNoteFile(
      id: id,
      content: note.content,
      createdAt: note.createdAt,
      updatedAt: note.updatedAt,
      tags: note.tags,
      isPinned: note.isPinned,
      reminderTime: note.reminderTime,
      deleted: true,
      deletedAt: deletedAt,
      hash: localSnap.hash,
      deviceId: state.deviceId,
      rev: rev,
      assets: const <SyncAssetRef>[],
    );
    try {
      // 先归档到 trash/（可恢复），再删除 notes/ 下的活动文件。
      await service.uploadFile(
        '$_trashDir$id.json',
        jsonEncode(archive.toJson()),
      );
    } on Object catch (error) {
      log.error('归档已删除笔记失败 $id：$error');
    }
    try {
      await service.deleteFile('$_notesDir$id.json');
    } on Object catch (error) {
      // 文件可能已被别的设备删除；记录日志但不阻断墓碑写入。
      Log.custom('WebDavSync').info('删除远端笔记文件跳过 $id: $error');
    }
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
    for (final note in await database.getNotes()) {
      final id = note.id;
      if (touchedIds.contains(id)) {
        fresh[id] = _LocalSnapshot.fromNote(note);
      }
    }
    for (final note in await database.getDeletedNotes()) {
      final id = note.id;
      if (touchedIds.contains(id)) {
        fresh[id] = _LocalSnapshot.fromNote(note);
      }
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
        final n = localSnap.note;
        problems.add(
          '一致性检查：笔记 $id 本地指纹与远端清单不一致'
          '（local=${localSnap.hash} manifest=${entry.hash} base=$expectedBase '
          'pinned=${n.isPinned} tags=${n.tags} content=${jsonEncode(n.content)}）',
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
          .map((e) => Map<String, dynamic>.from(e))
          .toList();
    }
  } on Object {
    // 状态文件损坏时直接当作没有冲突记录。
  }
  return const <Map<String, dynamic>>[];
}
