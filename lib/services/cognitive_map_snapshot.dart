import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:inkpaper/models/cognitive_map_models.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// 认知地图快照：一份可以直接画出来的地图 + 它对应的输入指纹。
///
/// 快照只存派生结果，不存原文、附件和倒排表 —— 那些都能从库里重新读出来，
/// 存进去只会让文件膨胀、还得跟着备份一起搬。这里保留 [entries] 的唯一目的
/// 是「跨重启校验」：每条笔记一行 `id:摘要`，按建图时的读取顺序排列，启动后
/// 按同样的顺序再算一遍就能判断语料有没有变，而不必真的重跑一次聚类。
class CognitiveMapSnapshot {
  const CognitiveMapSnapshot({
    required this.algorithmVersion,
    required this.generatedAt,
    required this.fingerprint,
    required this.entries,
    required this.data,
    this.formatVersion = currentFormat,
  });

  /// 当前落盘格式版本。字段有不兼容变化时自增，旧文件按「不认识」处理。
  static const int currentFormat = 1;

  final int formatVersion;

  /// 产出这份快照的算法版本。算法参数变了就该重建，不能拿旧图糊弄。
  final String algorithmVersion;

  final DateTime generatedAt;

  /// 整份输入的指纹，[entries] 的滚动哈希。只用于「同一份输入」的快速比对。
  final String fingerprint;

  /// 按读取顺序排列的 `id:摘要`。
  final List<String> entries;

  final CognitiveMapData data;

  Map<String, Object?> toJson() {
    return <String, Object?>{
      'format': formatVersion,
      'algorithm': algorithmVersion,
      'generatedAt': generatedAt.toIso8601String(),
      'fingerprint': fingerprint,
      'noteCount': entries.length,
      'entries': entries,
      'points': <Map<String, Object?>>[
        for (final point in data.points)
          <String, Object?>{
            'id': point.noteId,
            'theme': point.themeId,
            'month': point.monthKey,
            'tags': point.tags,
            'x': point.x,
            'y': point.y,
          },
      ],
      'themes': <Map<String, Object?>>[
        for (final theme in data.themes)
          <String, Object?>{
            'id': theme.id,
            'title': theme.title,
            'keywords': theme.keywords,
            'representatives': theme.representativeNoteIds,
            'x': theme.x,
            'y': theme.y,
          },
      ],
    };
  }

  /// 解析快照；任何一处不合法都返回 null，交给调用方重建。
  ///
  /// 缓存坏了不该让功能不可用，所以这里一律「宽松读取、严格丢弃」：宁可整份
  /// 不要，也不要带着半张错图去画。
  static CognitiveMapSnapshot? fromJson(
    Object? raw, {
    required String algorithmVersion,
  }) {
    if (raw is! Map) {
      return null;
    }
    if (raw['format'] != currentFormat) {
      return null;
    }
    if (raw['algorithm'] != algorithmVersion) {
      return null;
    }
    final rawGeneratedAt = raw['generatedAt'];
    final generatedAt =
        rawGeneratedAt is String ? DateTime.tryParse(rawGeneratedAt) : null;
    if (generatedAt == null) {
      return null;
    }
    final fingerprint = raw['fingerprint'];
    if (fingerprint is! String || fingerprint.isEmpty) {
      return null;
    }
    final rawEntries = raw['entries'];
    if (rawEntries is! List) {
      return null;
    }
    final entries = <String>[];
    for (final item in rawEntries) {
      if (item is! String || item.isEmpty) {
        return null;
      }
      entries.add(item);
    }

    final rawThemes = raw['themes'];
    if (rawThemes is! List) {
      return null;
    }
    final themes = <CognitiveMapTheme>[];
    final themeIds = <String>{};
    for (final item in rawThemes) {
      final theme = _themeFromJson(item);
      if (theme == null) {
        return null;
      }
      if (!themeIds.add(theme.id)) {
        return null;
      }
      themes.add(theme);
    }

    final rawPoints = raw['points'];
    if (rawPoints is! List) {
      return null;
    }
    final points = <CognitiveMapPoint>[];
    final pointIds = <String>{};
    for (final item in rawPoints) {
      final point = _pointFromJson(item);
      if (point == null) {
        return null;
      }
      if (!pointIds.add(point.noteId)) {
        return null;
      }
      // 指向不存在主题的点按「未归组」处理，别让它挂着一个查不到的主题。
      points.add(
        point.themeId != null && !themeIds.contains(point.themeId)
            ? point.copyWith(clearTheme: true)
            : point,
      );
    }

    return CognitiveMapSnapshot(
      algorithmVersion: algorithmVersion,
      generatedAt: generatedAt,
      fingerprint: fingerprint,
      entries: entries,
      data: CognitiveMapData(points: points, themes: themes),
    );
  }

  static CognitiveMapTheme? _themeFromJson(Object? raw) {
    if (raw is! Map) {
      return null;
    }
    final id = raw['id'];
    final title = raw['title'];
    if (id is! String || id.isEmpty || title is! String) {
      return null;
    }
    final x = _toDouble(raw['x']);
    final y = _toDouble(raw['y']);
    if (x == null || y == null || !_inRange(x) || !_inRange(y)) {
      return null;
    }
    return CognitiveMapTheme(
      id: id,
      title: title,
      keywords: _toStringList(raw['keywords']),
      representativeNoteIds: _toStringList(raw['representatives']),
      x: x,
      y: y,
    );
  }

  static CognitiveMapPoint? _pointFromJson(Object? raw) {
    if (raw is! Map) {
      return null;
    }
    final id = raw['id'];
    if (id is! String || id.isEmpty) {
      return null;
    }
    final x = _toDouble(raw['x']);
    final y = _toDouble(raw['y']);
    if (x == null || y == null || !_inRange(x) || !_inRange(y)) {
      return null;
    }
    final themeId = raw['theme'];
    final monthKey = raw['month'];
    return CognitiveMapPoint(
      noteId: id,
      themeId: themeId is String && themeId.isNotEmpty ? themeId : null,
      monthKey: monthKey is String && monthKey.isNotEmpty ? monthKey : null,
      tags: _toStringList(raw['tags']),
      x: x,
      y: y,
    );
  }

  static bool _inRange(double value) => value >= 0 && value <= 1;

  static double? _toDouble(Object? value) =>
      value is num ? value.toDouble() : null;

  static List<String> _toStringList(Object? value) {
    if (value is! List) {
      return const <String>[];
    }
    final result = <String>[];
    for (final item in value) {
      if (item is String && item.isNotEmpty) {
        result.add(item);
      }
    }
    return result;
  }
}

/// 快照目录的来源。测试注入临时目录，生产走应用私有目录。
typedef CognitiveMapDirectoryProvider = Future<Directory> Function();

/// 测试用：在暂存文件写完之后、正式替换之前插一段等待。
///
/// 只有这样才能把「写入途中被作废」这个时序稳定复现出来 —— 否则那段窗口在
/// 真机上只有几毫秒，测试永远踩不准。默认 null，不影响生产路径。
@visibleForTesting
Future<void> Function()? debugSnapshotCommitGate;

/// 快照的落盘读写。
///
/// 两个硬要求：
/// - 文件在**应用私有目录**（`getApplicationSupportDirectory`），不进备份导出，
///   也不和用户可见的文档混在一起 —— 它是可重建的缓存，丢了不影响数据。
/// - 写入先落到同目录临时文件再改名替换，中途被杀进程只会留下一个临时文件，
///   正式文件永远是一份完整的旧快照。
class CognitiveMapSnapshotStore {
  const CognitiveMapSnapshotStore({
    this.directoryProvider,
    this.fileName = 'cognitive_map_snapshot.json',
  });

  /// 快照目录来源。null 时用应用私有目录。
  final CognitiveMapDirectoryProvider? directoryProvider;
  final String fileName;

  Future<File> _file() async {
    final directory =
        await (directoryProvider ?? getApplicationSupportDirectory)();
    return File(p.join(directory.path, fileName));
  }

  /// 读取快照。文件不存在、内容损坏、格式或算法版本不认识都返回 null。
  Future<CognitiveMapSnapshot?> load({required String algorithmVersion}) async {
    final file = await _file();
    if (!await file.exists()) {
      return null;
    }
    final raw = await file.readAsString();
    if (raw.trim().isEmpty) {
      return null;
    }
    Object? decoded;
    try {
      decoded = raw.length > 32768
          ? await Isolate.run(() => _decodeSnapshotJson(raw))
          : jsonDecode(raw);
    } on FormatException catch (e) {
      debugPrint('CognitiveMapSnapshotStore: 快照不是合法 JSON: $e');
      return null;
    }
    final snapshot = CognitiveMapSnapshot.fromJson(
      decoded,
      algorithmVersion: algorithmVersion,
    );
    if (snapshot == null) {
      debugPrint('CognitiveMapSnapshotStore: 快照不可用（格式或算法版本不符）');
    }
    return snapshot;
  }

  /// 覆盖写入快照。失败时原快照保持不变（临时文件写坏了也只是多一个垃圾文件）。
  ///
  /// [isStillCurrent] 是提交前的最后一道闸：暂存文件写完之后、正式替换之前调一次，
  /// 返回 false 就不替换、清掉暂存文件并返回 false。调用方据此判断「这份结果还算
  /// 不算数」—— 建图可能跑很久，等它跑完再发现已经作废就晚了：正式文件早被换成
  /// 了过期数据，下次启动会拿着它当有效缓存。
  ///
  /// 返回 true 表示正式快照已被这份数据替换；返回 false 表示没提交（被闸拦下）。
  Future<bool> save(
    CognitiveMapSnapshot snapshot, {
    bool Function()? isStillCurrent,
  }) async {
    final file = await _file();
    final parent = file.parent;
    if (!await parent.exists()) {
      await parent.create(recursive: true);
    }
    final staging = File('${file.path}.part');
    try {
      final jsonMap = snapshot.toJson();
      final encoded = snapshot.entries.length > 200
          ? await Isolate.run(() => _encodeSnapshotJson(jsonMap))
          : jsonEncode(jsonMap);
      await staging.writeAsString(
        encoded,
        flush: true,
      );
      final pause = debugSnapshotCommitGate;
      if (pause != null) {
        await pause();
      }
      final guard = isStillCurrent;
      if (guard != null && !guard()) {
        await _deleteQuietly(staging);
        return false;
      }
      // 暂存已经异步写完。正式替换紧跟同步检查，避免两者之间发生失效。
      staging.renameSync(file.path);
      return true;
    } on Object {
      // 临时文件留在原地没有意义，能删就删掉；删不掉也不影响正式文件。
      try {
        if (await staging.exists()) {
          await staging.delete();
        }
      } on Object catch (e) {
        debugPrint('CognitiveMapSnapshotStore: 清理临时文件失败: $e');
      }
      rethrow;
    }
  }

  /// 删除快照（例如库被清空、地图不再有意义）。
  Future<void> clear() async {
    final file = await _file();
    await _deleteQuietly(file);
    await _deleteQuietly(File('${file.path}.part'));
  }

  /// 删文件，被占用时短暂重试。
  ///
  /// Windows 上刚写完的文件可能还被索引/杀软短暂持有，第一次 delete 会抛
  /// `PathAccessException`；缓存删不掉不该让调用方失败，重试几次仍然不行就
  /// 放弃（下次写入会覆盖它）。
  static Future<void> _deleteQuietly(File file) async {
    for (var attempt = 0; attempt < 3; attempt++) {
      try {
        if (await file.exists()) {
          await file.delete();
        }
        return;
      } on FileSystemException catch (e) {
        if (attempt == 2) {
          debugPrint('CognitiveMapSnapshotStore: 删除快照失败: $e');
          return;
        }
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
    }
  }
}

Object? _decodeSnapshotJson(String raw) => jsonDecode(raw);

String _encodeSnapshotJson(Map<String, dynamic> map) => jsonEncode(map);
