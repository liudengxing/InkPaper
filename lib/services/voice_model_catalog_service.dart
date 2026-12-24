import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:inkpaper/services/voice_model_store.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// 一次成功解析的清单及其版本信息。
///
/// 版本优先使用顶层 `updatedAt`；相同/缺失时用模型修订号作次级比较。
class _CatalogSnapshot {
  const _CatalogSnapshot({required this.models, required this.version});

  final List<VoiceModelDescriptor> models;
  final _CatalogVersion version;
}

class _CatalogVersion {
  const _CatalogVersion({required this.revisions, this.updatedAt});

  final DateTime? updatedAt;
  final Map<String, String> revisions;
}

int _compareNaturalVersion(String a, String b) {
  if (a == b) {
    return 0;
  }
  var i = 0;
  var j = 0;
  while (i < a.length && j < b.length) {
    final ca = a.codeUnitAt(i);
    final cb = b.codeUnitAt(j);
    final da = ca >= 48 && ca <= 57;
    final db = cb >= 48 && cb <= 57;
    if (da && db) {
      final si = i;
      final sj = j;
      while (i < a.length && a.codeUnitAt(i) >= 48 && a.codeUnitAt(i) <= 57) {
        i++;
      }
      while (j < b.length && b.codeUnitAt(j) >= 48 && b.codeUnitAt(j) <= 57) {
        j++;
      }
      final na = int.tryParse(a.substring(si, i));
      final nb = int.tryParse(b.substring(sj, j));
      if (na != null && nb != null && na != nb) {
        return na.compareTo(nb);
      }
      if (na == null || nb == null) {
        final c = a.substring(si, i).compareTo(b.substring(sj, j));
        if (c != 0) {
          return c;
        }
      }
      continue;
    }
    if (ca != cb) {
      return ca.compareTo(cb);
    }
    i++;
    j++;
  }
  if (i < a.length) {
    return 1;
  }
  if (j < b.length) {
    return -1;
  }
  return 0;
}

/// 比较两份清单版本：>0 表示 [a] 比 [b] 新，<0 更旧，0 相同/不可比较。
int _compareCatalogVersion(_CatalogVersion a, _CatalogVersion b) {
  if (a.updatedAt != null && b.updatedAt != null) {
    final c = a.updatedAt!.compareTo(b.updatedAt!);
    if (c != 0) {
      return c;
    }
  } else if (a.updatedAt != null) {
    return 1;
  } else if (b.updatedAt != null) {
    return -1;
  }
  // updatedAt 相同或都缺失：仅当模型集合一致时按修订号比较，避免新增/下架
  // 模型时被误判为版本倒退。
  if (a.revisions.length != b.revisions.length) {
    return 0;
  }
  final keys = a.revisions.keys.toList()..sort();
  for (final key in keys) {
    if (!b.revisions.containsKey(key)) {
      return 0;
    }
    final c = _compareNaturalVersion(a.revisions[key]!, b.revisions[key]!);
    if (c != 0) {
      return c;
    }
  }
  return 0;
}

int _compareCatalogSnapshot(_CatalogSnapshot a, _CatalogSnapshot b) =>
    _compareCatalogVersion(a.version, b.version);

/// 两份快照是否对应完全相同的模型集合与修订号。
///
/// 版本号只由 `updatedAt` + 各模型 `revision` 组成；同版本但模型参数或
/// 展示名称被云端修改时，需要靠这个判断优先采用内存中后接受的新快照。
bool _hasSameModelRevisions(_CatalogSnapshot a, _CatalogSnapshot b) {
  if (a.version.revisions.length != b.version.revisions.length) {
    return false;
  }
  for (final entry in a.version.revisions.entries) {
    if (b.version.revisions[entry.key] != entry.value) {
      return false;
    }
  }
  return true;
}

/// 云端语音模型清单（catalog）加载器。
///
/// 目标：把「模型列表 + 每个模型的识别参数」从编译期常量改成**运行期从云端拉取**。
/// - 首选从 [defaultCatalogUrl] 拉 `catalog.json`（ModelScope 仓库，免登录）；
/// - 拉取成功后缓存到本地 `voice_models/catalog.json`（离线可用）；
/// - 拉取失败时回退到本地缓存；本地也没有则回退到编译期兜底清单
///   `VoiceModelCatalog.optional`（保证首启无网时设置页仍有可下载的模型列表）。
///
/// 每次拿到清单后会调用 [VoiceModelCatalog.setActive] 设为当前清单，
/// 设置页 / 识别层 / 标签展示统一走 `VoiceModelCatalog.find`。
///
/// catalog.json 结构：
/// ```json
/// {
///   "schemaVersion": 1,
///   "updatedAt": "2026-12-20T00:00:00Z",
///   "models": [ { ...VoiceModelDescriptor.toJson()... } ]
/// }
/// ```
class VoiceModelCatalogService {
  VoiceModelCatalogService({
    http.Client? client,
    Future<Directory> Function()? supportDirectory,
    String? catalogUrl,
    Duration refreshInterval = const Duration(hours: 24),
    DateTime Function()? clock,
  })  : _client = client ?? http.Client(),
        _supportDirectory = supportDirectory ?? getApplicationSupportDirectory,
        _catalogUrl = catalogUrl ?? defaultCatalogUrl,
        _refreshInterval = refreshInterval,
        _clock = clock ?? DateTime.now;

  final http.Client _client;
  final Future<Directory> Function() _supportDirectory;
  final String _catalogUrl;

  /// 缓存多久后视为过期、需要在后台向云端校验一次（修复 07）。
  final Duration _refreshInterval;
  final DateTime Function() _clock;

  /// 默认云端清单地址（ModelScope 公开仓库，下载免登录）。
  static const String defaultCatalogUrl =
      'https://modelscope.cn/models/starstorm/inkpaper-asr-models/resolve/master/catalog.json';

  /// 本地缓存文件：`<support>/voice_models/catalog.json`。
  Future<File> _cacheFile() async {
    final root = await _supportDirectory();
    return File(p.join(root.path, 'voice_models', 'catalog.json'));
  }

  /// 同进程内按缓存路径共享的串行队列：多个服务实例并发刷新时，
  /// 读改写与固定的 `.tmp` / `.bak` 切换必须串行，避免互相覆盖或损坏。
  static final Map<String, Future<void>> _cacheQueues = {};

  /// 每缓存路径已提交/已发出/已结束的请求序号，用于乱序保护：
  /// 较新请求发出后，更早请求的迟到响应不得再落地（即使新请求最终失败）。
  static final Map<String, int> _committedRequestSeq = {};
  static final Map<String, int> _latestIssuedSeq = {};
  static final Map<String, int> _latestFinishedSeq = {};
  static int _requestSeqCounter = 0;

  void _markRequestIssued(String path, int seq) {
    if (seq > (_latestIssuedSeq[path] ?? 0)) {
      _latestIssuedSeq[path] = seq;
    }
  }

  void _markRequestFinished(String path, int seq) {
    if (seq > (_latestFinishedSeq[path] ?? 0)) {
      _latestFinishedSeq[path] = seq;
    }
  }

  /// 每缓存路径最近一次已接受的内存快照（磁盘写失败时仍可阻止版本倒退）。
  static final Map<String, _CatalogSnapshot> _latestSnapshots = {};

  Future<T> _withCacheLock<T>(String path, Future<T> Function() action) {
    final previous = _cacheQueues[path] ?? Future<void>.value();
    final completer = Completer<T>();
    late final Future<void> current;
    Future<void> run() async {
      try {
        completer.complete(await action());
      } on Object catch (e, st) {
        completer.completeError(e, st);
      }
    }

    current =
        previous.then((_) => run(), onError: (_) => run()).whenComplete(() {
      if (identical(_cacheQueues[path], current)) {
        _cacheQueues.remove(path);
      }
    });
    _cacheQueues[path] = current;
    return completer.future;
  }

  /// 拉取云端清单（带超时）。成功返回模型列表、写本地缓存并设为当前清单；
  /// 失败返回 null（不动缓存与当前清单）。
  ///
  /// 版本判断、持久化与激活在同一个按缓存路径共享的临界区内完成：
  /// - 晚到的旧版本响应不会覆盖已落盘/已激活的新版本；
  /// - 相同版本时以请求发出顺序为准，后发请求已提交后旧请求不会回写。
  Future<List<VoiceModelDescriptor>?> fetchRemote() async {
    // 同步分配请求序号，保证与实际调用顺序一致，不受 supportDirectory 异步解析影响。
    final requestSeq = ++_requestSeqCounter;
    String? path;
    try {
      final f = await _cacheFile();
      final cachePath = f.path;
      path = cachePath;
      _markRequestIssued(cachePath, requestSeq);

      final resp = await _client
          .get(Uri.parse(_catalogUrl))
          .timeout(const Duration(seconds: 15));
      if (resp.statusCode != 200) {
        _markRequestFinished(cachePath, requestSeq);
        debugPrint('VoiceModelCatalogService: catalog HTTP ${resp.statusCode}');
        return null;
      }
      final text = utf8.decode(resp.bodyBytes);
      final candidate = _parseSnapshot(text);
      if (candidate == null) {
        _markRequestFinished(cachePath, requestSeq);
        return null;
      }
      // 拉取成功 → 在临界区内完成版本判断、写缓存与激活。
      return await _withCacheLock(cachePath, () async {
        final memory = _latestSnapshots[cachePath];
        _CatalogSnapshot? disk;
        final main = await _readSnapshot(f);
        if (main != null) {
          disk = main;
        } else {
          final fromBackup = await _readSnapshot(File('${f.path}.bak'));
          if (fromBackup != null) {
            disk = fromBackup;
          }
        }
        _CatalogSnapshot? existing;
        if (memory != null && disk != null) {
          existing = _compareCatalogSnapshot(memory, disk) >= 0 ? memory : disk;
        } else {
          existing = memory ?? disk;
        }
        final issued = _latestIssuedSeq[cachePath] ?? 0;
        final finished = _latestFinishedSeq[cachePath] ?? 0;
        if (requestSeq < issued || requestSeq < finished) {
          // 已有更新的请求发出/结束，丢弃更早请求的迟到响应，绝不回写/激活。
          final newerFinished = requestSeq < finished;
          debugPrint('VoiceModelCatalogService: 忽略乱序迟到的旧请求响应');
          if (existing != null) {
            VoiceModelCatalog.setActive(existing.models);
            return existing.models;
          }
          if (newerFinished) {
            // 新请求已结束（成功或失败）且无旧缓存：旧响应直接作废。
            return null;
          }
          // 新请求仍在途且尚未有缓存：不落盘、不激活，但保留本次结果
          // 供并发刷新调用方读取，避免破坏现有并发刷新契约。
          return candidate.models;
        }

        var accept = true;
        if (existing != null) {
          final cmp = _compareCatalogSnapshot(candidate, existing);
          if (cmp > 0) {
            accept = true;
          } else if (cmp < 0) {
            accept = false;
          } else {
            // 版本相同：只有比已提交请求更新的请求才允许覆盖。
            accept = requestSeq > (_committedRequestSeq[cachePath] ?? 0);
          }
        }
        if (!accept) {
          final current = existing!;
          _markRequestFinished(cachePath, requestSeq);
          debugPrint('VoiceModelCatalogService: 忽略旧版本/乱序清单响应');
          VoiceModelCatalog.setActive(current.models);
          return current.models;
        }

        try {
          await _writeCacheAtomicallyLocked(f, text);
        } on Object catch (e) {
          debugPrint('VoiceModelCatalogService: 写缓存失败 $e');
        }
        _committedRequestSeq[cachePath] = requestSeq;
        _markRequestFinished(cachePath, requestSeq);
        _latestSnapshots[cachePath] = candidate;
        VoiceModelCatalog.setActive(candidate.models);
        return candidate.models;
      });
    } on Object catch (e) {
      if (path != null) {
        _markRequestFinished(path, requestSeq);
      }
      debugPrint('VoiceModelCatalogService: 拉取云端清单失败 $e');
      return null;
    }
  }

  Future<void> _writeCacheAtomicallyLocked(File f, String text) async {
    await f.parent.create(recursive: true);
    final tmp = File('${f.path}.tmp');
    final backup = File('${f.path}.bak');
    try {
      if (await tmp.exists() &&
          await tmp
              .stat()
              .then((s) => s.type == FileSystemEntityType.directory)) {
        // 被占位目录挡住时让调用方感知失败，不删用户数据。
        throw FileSystemException('缓存临时路径不可写', tmp.path);
      }
      await tmp.writeAsString(text, flush: true);
      if (_parse(await tmp.readAsString()) == null) {
        throw const FormatException('缓存临时文件校验失败');
      }
      final hadOld = await f.exists();
      if (hadOld) {
        if (await backup.exists()) {
          await backup.delete();
        }
        await f.rename(backup.path);
      }
      try {
        await tmp.rename(f.path);
      } on Object {
        if (hadOld && await backup.exists()) {
          try {
            await backup.rename(f.path);
          } on Object catch (_) {}
        }
        rethrow;
      }
      if (await backup.exists()) {
        try {
          await backup.delete();
        } on Object catch (_) {}
      }
    } finally {
      try {
        if (await tmp.exists() &&
            await tmp.stat().then((s) => s.type == FileSystemEntityType.file)) {
          await tmp.delete();
        }
      } on Object catch (_) {}
    }
  }

  Future<_CatalogSnapshot?> _readSnapshot(File f) async {
    if (!await f.exists()) {
      return null;
    }
    return _parseSnapshot(await f.readAsString());
  }

  /// 读本地缓存的清单（离线，不联网）。没有/损坏返回 null。
  ///
  /// 同一进程内已经通过云端刷新激活了更新的内存快照时（例如写缓存失败，
  /// 磁盘仍停留在旧版本），优先返回内存快照，绝不能用旧磁盘缓存把当前
  /// 激活版本降级。
  Future<List<VoiceModelDescriptor>?> loadCached() async {
    String? cachePath;
    try {
      final f = await _cacheFile();
      cachePath = f.path;
      return await _withCacheLock(f.path, () async {
        final main = await _readSnapshot(f);
        _CatalogSnapshot? disk;
        if (main != null) {
          disk = main;
        } else {
          // 主缓存损坏/切换中断时，尝试上次有效备份。
          final fromBackup = await _readSnapshot(File('${f.path}.bak'));
          if (fromBackup != null) {
            disk = fromBackup;
          }
        }
        final memory = _latestSnapshots[f.path];
        if (memory != null && disk != null) {
          final cmp = _compareCatalogSnapshot(memory, disk);
          // 同版本（updatedAt 与各模型 revision 相同）但参数/名称已更新时，
          // 内存里后接受的快照才是最新配置；缓存写入失败也不能退回旧磁盘内容。
          if (cmp > 0 || (cmp == 0 && _hasSameModelRevisions(memory, disk))) {
            return memory.models;
          }
        } else if (memory != null) {
          // 没有可读磁盘缓存：内存快照是当前进程内唯一有效版本。
          return memory.models;
        }
        if (disk != null) {
          if (memory == null || _compareCatalogSnapshot(disk, memory) > 0) {
            _latestSnapshots[f.path] = disk;
          }
          return disk.models;
        }
        return null;
      });
    } on Object catch (e) {
      debugPrint('VoiceModelCatalogService: 读缓存失败 $e');
      if (cachePath != null) {
        final memory = _latestSnapshots[cachePath];
        if (memory != null) {
          return memory.models;
        }
      }
      return null;
    }
  }

  Future<bool> _isCacheStale() async {
    try {
      final f = await _cacheFile();
      if (!await f.exists()) {
        return true;
      }
      final st = await f.stat();
      final age = _clock().difference(st.modified);
      return !age.isNegative && age >= _refreshInterval;
    } on Object {
      return true;
    }
  }

  /// 取本地可用清单（缓存 → 编译期兜底），**不联网**；同时设为当前清单。
  ///
  /// 设置页先用它立即渲染，再在后台调 [fetchRemote] 升级到云端最新清单。
  Future<List<VoiceModelDescriptor>> loadLocal() async {
    final cached = await loadCached();
    if (cached != null) {
      VoiceModelCatalog.setActive(cached);
      return cached;
    }
    debugPrint('VoiceModelCatalogService: 无本地缓存，使用编译期兜底清单');
    VoiceModelCatalog.setActive(null);
    return VoiceModelCatalog.optional;
  }

  /// 综合解析：云端 → 本地缓存 → 编译期兜底清单。
  ///
  /// [preferRemote] 为 false 时先读缓存（省流量/离线优先）；缓存过期时再向云端
  /// 后台校验一次，失败仍返回缓存，不阻塞启动（修复 07）。
  Future<List<VoiceModelDescriptor>> resolve({
    bool preferRemote = true,
  }) async {
    if (preferRemote) {
      final remote = await fetchRemote();
      if (remote != null) {
        return remote;
      }
      final cached = await loadCached();
      if (cached != null) {
        VoiceModelCatalog.setActive(cached);
        return cached;
      }
    } else {
      final cached = await loadCached();
      if (cached != null) {
        VoiceModelCatalog.setActive(cached);
        if (await _isCacheStale()) {
          // 过期：向云端校验一次；离线失败仍保留缓存可用。
          final remote = await fetchRemote();
          if (remote != null) {
            return remote;
          }
        }
        return cached;
      }
      final remote = await fetchRemote();
      if (remote != null) {
        return remote;
      }
    }
    // 兜底：编译期清单（首启无网也能看到可下载的模型列表）。
    debugPrint('VoiceModelCatalogService: 云端与缓存均不可用，回退编译期兜底清单');
    VoiceModelCatalog.setActive(null);
    return VoiceModelCatalog.optional;
  }

  /// 解析 catalog.json 文本 → 模型列表。失败返回 null。
  ///
  /// 校验（修复 04 / 05）：
  /// - 只接受 [kSupportedCatalogSchemaVersion]；
  /// - 模型 ID 唯一（重复 ID 整份拒绝）；
  /// - 单条模型字段/参数非法时跳过该条，不拖垮整份清单（云端编辑容错）。
  List<VoiceModelDescriptor>? _parse(String text) =>
      _parseSnapshot(text)?.models;

  _CatalogSnapshot? _parseSnapshot(String text) {
    try {
      final json = jsonDecode(text) as Map<String, dynamic>;
      final schema = json['schemaVersion'];
      if (schema is! int || schema != kSupportedCatalogSchemaVersion) {
        debugPrint('VoiceModelCatalogService: 不支持的 schemaVersion: $schema');
        return null;
      }
      final modelsJson = json['models'];
      if (modelsJson is! List) {
        return null;
      }
      final models = <VoiceModelDescriptor>[];
      final seenIds = <String>{};
      for (final e in modelsJson) {
        try {
          final d = VoiceModelDescriptor.fromJson(
            Map<String, dynamic>.from(e as Map),
          );
          final invalid = validateVoiceModelDescriptorForCatalog(d);
          if (invalid != null) {
            debugPrint('VoiceModelCatalogService: 跳过无效模型条目 $invalid');
            continue;
          }
          if (!seenIds.add(d.modelId)) {
            debugPrint('VoiceModelCatalogService: 重复的模型 ID: ${d.modelId}');
            return null;
          }
          models.add(d);
        } on Object catch (err) {
          debugPrint('VoiceModelCatalogService: 跳过无效模型条目 $err');
        }
      }
      if (models.isEmpty) {
        return null;
      }
      DateTime? updatedAt;
      final rawUpdatedAt = json['updatedAt'];
      if (rawUpdatedAt is String) {
        updatedAt = DateTime.tryParse(rawUpdatedAt)?.toUtc();
      } else if (rawUpdatedAt is int) {
        updatedAt =
            DateTime.fromMillisecondsSinceEpoch(rawUpdatedAt, isUtc: true);
      }
      return _CatalogSnapshot(
        models: models,
        version: _CatalogVersion(
          updatedAt: updatedAt,
          revisions: {for (final m in models) m.modelId: m.revision},
        ),
      );
    } on Object catch (e) {
      debugPrint('VoiceModelCatalogService: 解析清单失败 $e');
      return null;
    }
  }

  void dispose() {
    _client.close();
  }
}
