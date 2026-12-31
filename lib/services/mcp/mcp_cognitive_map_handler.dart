import 'dart:convert';
import 'dart:math' as math;

import 'package:inkpaper/models/cognitive_map_models.dart';
import 'package:inkpaper/models/note_model.dart';
import 'package:inkpaper/services/mcp/mcp_privacy_filter.dart';
import 'package:inkpaper/services/mcp/mcp_protocol.dart';

/// 认知地图中未归组孤立笔记池的虚拟主题 ID。
const String ungroupedThemeId = '__ungrouped__';

/// 认知地图 MCP Handler 的数据访问抽象。
abstract class McpCognitiveMapDataSource {
  /// 读取本地认知地图快照；若无快照且 [rebuildIfMissing] 为 true，可触发一次本地建图。
  Future<CognitiveMapData?> loadMapData({bool rebuildIfMissing = true});

  /// 按笔记 ID 批量加载笔记详情。
  Future<Map<String, Note>> loadNotesByIds(Iterable<String> ids);

  /// 列出全部笔记（用于在无快照时兜底查看未归组笔记等场景）。
  Future<List<Note>> listAllNotes();
}

/// 认知地图 MCP 工具处理器（`get_cognitive_map`、`get_cognitive_theme_notes`）。
class McpCognitiveMapHandler {
  McpCognitiveMapHandler({
    required this.dataSource,
    required this.privacyFilterProvider,
  });

  static const int _defaultLimit = 25;
  static const int _maxLimit = 50;
  static const int _maxNeighbors = 3;
  static const int _maxSnippetLength = 160;
  static final RegExp _monthPattern = RegExp(r'^\d{4}-(0[1-9]|1[0-2])$');

  final McpCognitiveMapDataSource dataSource;
  final McpPrivacyFilter Function() privacyFilterProvider;

  /// 获取认知地图全局主题星图摘要与拓扑邻居关系。
  Future<McpToolResult> getCognitiveMap(Map<String, dynamic> args) async {
    final monthFrom = _parseOptionalMonth(args['month_from'], 'month_from');
    final monthTo = _parseOptionalMonth(args['month_to'], 'month_to');
    final tagFilter = _parseOptionalTag(args['tag']);
    final rebuildIfMissing = _parseOptionalBool(
          args['rebuild_if_missing'],
          'rebuild_if_missing',
        ) ??
        true;

    final mapData = await dataSource.loadMapData(
      rebuildIfMissing: rebuildIfMissing,
    );
    if (mapData == null || mapData.isEmpty) {
      return McpToolResult.json(<String, dynamic>{
        'status': 'empty',
        'message': '暂无可用的认知地图快照',
        'total_notes': 0,
        'grouped_notes': 0,
        'ungrouped_notes': 0,
        'themes': const <Map<String, dynamic>>[],
      });
    }

    final privacyFilter = privacyFilterProvider();
    final idsToLoad = <String>{
      for (final point in mapData.points) point.noteId,
      for (final theme in mapData.themes) ...theme.representativeNoteIds,
    };
    final notesById = await dataSource.loadNotesByIds(idsToLoad);

    final allowedNoteIds = <String>{};
    for (final entry in notesById.entries) {
      if (privacyFilter.isNoteAllowed(entry.value)) {
        allowedNoteIds.add(entry.key);
      }
    }

    final filteredPoints = <CognitiveMapPoint>[];
    for (final point in mapData.points) {
      if (!allowedNoteIds.contains(point.noteId)) {
        continue;
      }
      if (monthFrom != null &&
          (point.monthKey == null ||
              point.monthKey!.compareTo(monthFrom) < 0)) {
        continue;
      }
      if (monthTo != null &&
          (point.monthKey == null || point.monthKey!.compareTo(monthTo) > 0)) {
        continue;
      }
      if (tagFilter != null &&
          !_pointMatchesTag(point, notesById[point.noteId]!, tagFilter)) {
        continue;
      }
      filteredPoints.add(point);
    }

    final themesById = <String, CognitiveMapTheme>{
      for (final theme in mapData.themes) theme.id: theme,
    };
    final pointsByTheme = <String, List<CognitiveMapPoint>>{};
    final filteredPointIds = <String>{};
    var groupedCount = 0;

    for (final point in filteredPoints) {
      filteredPointIds.add(point.noteId);
      final themeId = point.themeId;
      if (themeId != null && themesById.containsKey(themeId)) {
        groupedCount++;
        pointsByTheme.putIfAbsent(themeId, () => <CognitiveMapPoint>[]).add(
              point,
            );
      }
    }

    final visibleThemes = <CognitiveMapTheme>[
      for (final theme in mapData.themes)
        if ((pointsByTheme[theme.id]?.length ?? 0) > 0) theme,
    ]..sort((left, right) {
        final countCompare = (pointsByTheme[right.id]?.length ?? 0)
            .compareTo(pointsByTheme[left.id]?.length ?? 0);
        if (countCompare != 0) {
          return countCompare;
        }
        final titleCompare = left.title.compareTo(right.title);
        return titleCompare != 0 ? titleCompare : left.id.compareTo(right.id);
      });

    final themePayloads = <Map<String, dynamic>>[];
    for (final theme in visibleThemes) {
      final themePoints = pointsByTheme[theme.id]!;
      final themePointIds = themePoints.map((p) => p.noteId).toSet();

      final monthDistribution = <String, int>{};
      for (final point in themePoints) {
        final monthKey = point.monthKey;
        if (monthKey != null && monthKey.isNotEmpty) {
          monthDistribution.update(
            monthKey,
            (count) => count + 1,
            ifAbsent: () => 1,
          );
        }
      }
      final sortedMonthKeys = monthDistribution.keys.toList()..sort();
      final sortedMonthDistribution = <String, int>{
        for (final key in sortedMonthKeys) key: monthDistribution[key]!,
      };

      final representativeNoteIds = theme.representativeNoteIds
          .where(
            (id) =>
                allowedNoteIds.contains(id) &&
                (themePointIds.contains(id) || filteredPointIds.contains(id)),
          )
          .toList(growable: false);

      themePayloads.add(<String, dynamic>{
        'id': theme.id,
        'title': privacyFilter.maskText(theme.title),
        'note_count': themePoints.length,
        'keywords':
            theme.keywords.map(privacyFilter.maskText).toList(growable: false),
        'representative_note_ids': representativeNoteIds,
        'month_distribution': sortedMonthDistribution,
        'neighbor_theme_ids': _computeNeighborThemeIds(theme, visibleThemes),
      });
    }

    return McpToolResult.json(<String, dynamic>{
      'status': 'ok',
      'total_notes': filteredPoints.length,
      'grouped_notes': groupedCount,
      'ungrouped_notes': filteredPoints.length - groupedCount,
      'themes': themePayloads,
    });
  }

  /// 钻取某一个具体主题（或 `__ungrouped__` 孤立笔记池）下的笔记摘要列表。
  Future<McpToolResult> getCognitiveThemeNotes(
    Map<String, dynamic> args,
  ) async {
    final rawThemeId = args['theme_id'];
    if (rawThemeId is! String || rawThemeId.trim().isEmpty) {
      throw const McpException(
        code: McpErrorCodes.invalidParams,
        message: 'Missing or invalid required parameter: theme_id',
      );
    }
    final themeId = rawThemeId.trim();
    final month = _parseOptionalMonth(args['month'], 'month');
    final limit = _parseLimit(args['limit']);
    final offset = _parseCursor(args['cursor']);

    final mapData = await dataSource.loadMapData();
    final isUngrouped = themeId == ungroupedThemeId;
    CognitiveMapTheme? theme;

    if (!isUngrouped) {
      if (mapData != null) {
        for (final candidate in mapData.themes) {
          if (candidate.id == themeId) {
            theme = candidate;
            break;
          }
        }
      }
      if (theme == null) {
        throw McpException(
          code: McpErrorCodes.notFound,
          message: 'Cognitive theme not found: $themeId',
        );
      }
    }

    final privacyFilter = privacyFilterProvider();
    final List<Note> candidateNotes;
    if (mapData == null && isUngrouped) {
      candidateNotes = await dataSource.listAllNotes();
    } else {
      final targetPoints = mapData!.points.where((point) {
        if (isUngrouped) {
          return !point.isGrouped;
        }
        return point.themeId == themeId;
      }).where((point) {
        return month == null || point.monthKey == month;
      }).toList(growable: false);

      final noteIds = targetPoints.map((p) => p.noteId).toSet();
      final notesById = await dataSource.loadNotesByIds(noteIds);
      candidateNotes = <Note>[
        for (final id in noteIds)
          if (notesById[id] case final note?) note,
      ];
    }

    final visibleNotes = candidateNotes.where((note) {
      if (!privacyFilter.isNoteAllowed(note)) {
        return false;
      }
      if (month != null && _noteMonthKey(note) != month) {
        return false;
      }
      return true;
    }).toList(growable: false)
      ..sort((left, right) {
        final byTime = right.createdAt.compareTo(left.createdAt);
        return byTime != 0 ? byTime : left.id.compareTo(right.id);
      });

    final totalMatched = visibleNotes.length;
    final start = math.min(offset, totalMatched);
    final end = math.min(start + limit, totalMatched);
    final pageNotes = visibleNotes.sublist(start, end);
    final nextCursor = end < totalMatched ? _encodeCursor(end) : null;

    final representativeIds =
        theme?.representativeNoteIds.toSet() ?? const <String>{};

    final items = pageNotes
        .map(
          (note) => <String, dynamic>{
            'id': note.id,
            'created_at': note.createdAt.toIso8601String(),
            'tags': List<String>.unmodifiable(note.tags),
            'snippet': _buildSnippet(privacyFilter.maskText(note.content)),
            'is_representative': representativeIds.contains(note.id),
          },
        )
        .toList(growable: false);

    return McpToolResult.json(<String, dynamic>{
      'theme': <String, dynamic>{
        'id': themeId,
        'title': isUngrouped ? '未归组笔记' : privacyFilter.maskText(theme!.title),
        'keywords': isUngrouped
            ? const <String>[]
            : theme!.keywords
                .map(privacyFilter.maskText)
                .toList(growable: false),
        'is_ungrouped': isUngrouped,
      },
      'total_matched': totalMatched,
      'next_cursor': nextCursor,
      'items': items,
    });
  }

  static List<String> _computeNeighborThemeIds(
    CognitiveMapTheme target,
    List<CognitiveMapTheme> visibleThemes,
  ) {
    final candidates = <({String id, double distSq})>[];
    for (final other in visibleThemes) {
      if (other.id == target.id) {
        continue;
      }
      final dx = other.x - target.x;
      final dy = other.y - target.y;
      candidates.add((id: other.id, distSq: dx * dx + dy * dy));
    }
    candidates.sort((left, right) {
      final byDist = left.distSq.compareTo(right.distSq);
      return byDist != 0 ? byDist : left.id.compareTo(right.id);
    });
    return candidates
        .take(_maxNeighbors)
        .map((item) => item.id)
        .toList(growable: false);
  }

  static bool _pointMatchesTag(
    CognitiveMapPoint point,
    Note note,
    String normalizedTagFilter,
  ) {
    final tags = <String>{
      for (final tag in point.tags) _normalizeTag(tag),
      for (final tag in note.tags) _normalizeTag(tag),
      for (final tag in Note.extractTagsFromContent(note.content))
        _normalizeTag(tag),
    };
    for (final tag in tags) {
      if (tag == normalizedTagFilter ||
          tag.startsWith('$normalizedTagFilter/')) {
        return true;
      }
    }
    return false;
  }

  static String? _parseOptionalMonth(Object? value, String name) {
    if (value == null) {
      return null;
    }
    if (value is! String) {
      throw McpException(
        code: McpErrorCodes.invalidParams,
        message: 'Invalid $name; expected yyyy-MM string',
      );
    }
    final trimmed = value.trim();
    if (trimmed.isEmpty) {
      return null;
    }
    if (!_monthPattern.hasMatch(trimmed)) {
      throw McpException(
        code: McpErrorCodes.invalidParams,
        message: 'Invalid $name format "$trimmed"; expected yyyy-MM',
      );
    }
    return trimmed;
  }

  static String? _parseOptionalTag(Object? value) {
    if (value == null) {
      return null;
    }
    if (value is! String) {
      throw const McpException(
        code: McpErrorCodes.invalidParams,
        message: 'Invalid tag; expected string',
      );
    }
    final normalized = _normalizeTag(value);
    return normalized.isEmpty ? null : normalized;
  }

  static bool? _parseOptionalBool(Object? value, String name) {
    if (value == null) {
      return null;
    }
    if (value is bool) {
      return value;
    }
    throw McpException(
      code: McpErrorCodes.invalidParams,
      message: 'Invalid $name; expected boolean',
    );
  }

  static int _parseLimit(Object? value) {
    if (value == null) {
      return _defaultLimit;
    }
    if (value is! num || value != value.roundToDouble()) {
      throw const McpException(
        code: McpErrorCodes.invalidParams,
        message: 'Invalid limit; expected integer',
      );
    }
    final parsed = value.toInt();
    if (parsed < 1) {
      return 1;
    }
    if (parsed > _maxLimit) {
      return _maxLimit;
    }
    return parsed;
  }

  static int _parseCursor(Object? value) {
    if (value == null) {
      return 0;
    }
    if (value is! String) {
      throw const McpException(
        code: McpErrorCodes.invalidParams,
        message: 'Invalid cursor; expected string',
      );
    }
    final trimmed = value.trim();
    if (trimmed.isEmpty) {
      return 0;
    }
    try {
      final decoded = utf8.decode(base64Url.decode(trimmed));
      final json = jsonDecode(decoded);
      if (json is Map && json['offset'] is int) {
        final offset = json['offset'] as int;
        if (offset >= 0) {
          return offset;
        }
      }
    } on Object {
      // Fall through to unified invalid cursor error.
    }
    throw const McpException(
      code: McpErrorCodes.invalidParams,
      message: 'Invalid cursor',
    );
  }

  static String _encodeCursor(int offset) => base64Url
      .encode(utf8.encode(jsonEncode(<String, int>{'offset': offset})));

  static String _normalizeTag(String tag) {
    var normalized = tag.trim();
    while (normalized.startsWith('#')) {
      normalized = normalized.substring(1);
    }
    return normalized.trim().toLowerCase();
  }

  static String _noteMonthKey(Note note) {
    final local = note.createdAt.toLocal();
    final month = local.month.toString().padLeft(2, '0');
    return '${local.year}-$month';
  }

  static String _buildSnippet(String content) {
    final collapsed = content.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (collapsed.length <= _maxSnippetLength) {
      return collapsed;
    }
    return '${collapsed.substring(0, _maxSnippetLength)}…';
  }
}
