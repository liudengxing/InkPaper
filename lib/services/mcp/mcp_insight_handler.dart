import 'package:inkpaper/models/insight_lens.dart';
import 'package:inkpaper/models/note_model.dart';
import 'package:inkpaper/services/ai_insight_service.dart';
import 'package:inkpaper/services/insight_history_service.dart';
import 'package:inkpaper/services/mcp/mcp_privacy_filter.dart';
import 'package:inkpaper/services/mcp/mcp_protocol.dart';

/// 六视角洞察 MCP Handler 的抽象数据源接口。
///
/// 通过依赖倒置隔离 SQLite / SharedPreferences / 认知地图快照，便于单元测试。
abstract class McpInsightDataSource {
  /// 返回当前全部可用洞察视角（内置视角 + 用户自定义视角）。
  Future<List<InsightLens>> listLenses();

  /// 返回所有候选笔记（Handler 会统一经过隐私过滤与 scope 筛选）。
  Future<List<Note>> listAllNotes();

  /// 根据认知地图主题 ID 获取对应笔记 ID 集合；主题不存在时返回 null。
  Future<Set<String>?> getThemeNoteIds(String themeId);

  /// 读取历史洞察报告，按时间倒序排列。
  Future<List<InsightReportEntry>> listHistory({
    String? lensId,
    int limit = 10,
  });

  /// 保存一份洞察报告，返回新记录 ID；失败时返回 null。
  Future<int?> saveReport({
    required String lensId,
    required String lensName,
    required String scopeLabel,
    required int noteCount,
    required String content,
    String title = '',
    String summary = '',
    String reasoning = '',
    List<String> sourceIds = const <String>[],
  });
}

/// 六视角洞察工具 Handler。
class McpInsightHandler {
  McpInsightHandler({
    required this.dataSource,
    required this.privacyFilterProvider,
  });

  static const int _defaultMaxNotes = 60;
  static const int _minMaxNotes = 1;
  static const int _maxMaxNotes = 150;

  static const int _defaultMaxCharsPerNote = 500;
  static const int _minMaxCharsPerNote = 100;
  static const int _maxMaxCharsPerNote = 2000;

  static const int _defaultHistoryLimit = 10;
  static const int _maxHistoryLimit = 30;

  static const String _truncatedSuffix = '…（已截断）';
  static const String _defaultScopeLabel = 'MCP 外部洞察';

  final McpInsightDataSource dataSource;
  final McpPrivacyFilter Function() privacyFilterProvider;

  /// 工具：`list_insight_lenses`
  Future<McpToolResult> listInsightLenses(Map<String, dynamic> args) async {
    final lenses = await dataSource.listLenses();
    final payload = lenses
        .map(
          (lens) => <String, dynamic>{
            'id': lens.id,
            'name': lens.name,
            'description': lens.description,
            'built_in': lens.builtIn,
            'edited': lens.edited,
            'author': lens.authorLabel,
          },
        )
        .toList(growable: false);
    return McpToolResult.json(payload);
  }

  /// 工具：`prepare_insight_context`
  Future<McpToolResult> prepareInsightContext(Map<String, dynamic> args) async {
    final lensId = _readRequiredString(args, 'lens_id');
    final scope = _readOptionalMap(args, 'scope');
    final maxNotes = _readClampedInt(
      args['max_notes'],
      fallback: _defaultMaxNotes,
      min: _minMaxNotes,
      max: _maxMaxNotes,
    );
    final maxCharsPerNote = _readClampedInt(
      args['max_chars_per_note'],
      fallback: _defaultMaxCharsPerNote,
      min: _minMaxCharsPerNote,
      max: _maxMaxCharsPerNote,
    );

    final payload = await buildInsightPromptPayload(
      lensId: lensId,
      scope: scope,
      maxNotes: maxNotes,
      maxCharsPerNote: maxCharsPerNote,
    );
    return McpToolResult.json(payload);
  }

  /// 供 MCP Prompts 与 `prepare_insight_context` 复用的上下文组装方法。
  Future<Map<String, dynamic>> buildInsightPromptPayload({
    required String lensId,
    Map<String, dynamic>? scope,
    int maxNotes = _defaultMaxNotes,
    int maxCharsPerNote = _defaultMaxCharsPerNote,
  }) async {
    final trimmedLensId = lensId.trim();
    if (trimmedLensId.isEmpty) {
      throw const McpException(
        code: McpErrorCodes.invalidParams,
        message: 'lens_id 不能为空',
      );
    }

    final lenses = await dataSource.listLenses();
    final lens = _findLensById(lenses, trimmedLensId);
    if (lens == null) {
      throw McpException(
        code: McpErrorCodes.notFound,
        message: '未找到洞察视角: $trimmedLensId',
      );
    }

    final clampedMaxNotes = maxNotes.clamp(_minMaxNotes, _maxMaxNotes);
    final clampedMaxChars =
        maxCharsPerNote.clamp(_minMaxCharsPerNote, _maxMaxCharsPerNote);

    final excludeWeRead =
        scope?['exclude_weread'] is! bool || scope!['exclude_weread'] as bool;
    final tagRules = _normalizeTagRules(_readStringList(scope?['tags']));
    final noteIds = _readStringList(scope?['note_ids']);
    final noteIdSet = noteIds?.toSet();
    final themeId = _readOptionalString(scope?['theme_id']);
    final dateFrom = _parseDate(scope?['date_from'], endOfDay: false);
    final dateTo = _parseDate(scope?['date_to'], endOfDay: true);

    Set<String>? themeNoteIds;
    if (themeId != null && themeId.isNotEmpty) {
      themeNoteIds = await dataSource.getThemeNoteIds(themeId);
      if (themeNoteIds == null) {
        throw McpException(
          code: McpErrorCodes.notFound,
          message: '未找到认知地图主题: $themeId',
        );
      }
    }

    final privacyFilter = privacyFilterProvider();
    final allNotes = await dataSource.listAllNotes();
    final allowedNotes = privacyFilter.filterNotes(
      allNotes,
      excludeWeRead: excludeWeRead,
    );

    final filtered = allowedNotes.where((note) {
      if (noteIdSet != null && !noteIdSet.contains(note.id)) {
        return false;
      }
      if (themeNoteIds != null && !themeNoteIds.contains(note.id)) {
        return false;
      }
      if (tagRules.isNotEmpty && !_matchesAnyTagRule(note, tagRules)) {
        return false;
      }
      if (dateFrom != null && note.createdAt.isBefore(dateFrom)) {
        return false;
      }
      if (dateTo != null && note.createdAt.isAfter(dateTo)) {
        return false;
      }
      return true;
    }).toList();

    filtered.sort((a, b) {
      final byDate = b.createdAt.compareTo(a.createdAt);
      if (byDate != 0) {
        return byDate;
      }
      return b.id.compareTo(a.id);
    });

    final totalCandidates = filtered.length;
    final selected = filtered.take(clampedMaxNotes).toList(growable: false);
    final truncated = totalCandidates > selected.length;

    final sourceIds = <String>[];
    final blocks = <String>[];
    for (var i = 0; i < selected.length; i++) {
      final note = selected[i];
      sourceIds.add(note.id);

      final maskedContent = privacyFilter.maskText(note.content).trim();
      final body = maskedContent.length > clampedMaxChars
          ? '${maskedContent.substring(0, clampedMaxChars)}$_truncatedSuffix'
          : maskedContent;

      final tagHeader = _formatNoteTags(note);
      final dateText = _formatDateYmd(note.createdAt);
      final header = tagHeader.isEmpty
          ? '[${i + 1}] $dateText'
          : '[${i + 1}] $dateText $tagHeader';
      blocks.add('$header\n$body');
    }

    final timeRange = selected.isEmpty
        ? ''
        : '${_formatDateYmd(selected.last.createdAt)} ~ '
            '${_formatDateYmd(selected.first.createdAt)}';

    final scopeLabel = _buildScopeLabel(
      tags: _readStringList(scope?['tags']),
      themeId: themeId,
      noteIds: noteIds,
      dateFromRaw: _readOptionalString(scope?['date_from']),
      dateToRaw: _readOptionalString(scope?['date_to']),
      excludeWeRead: excludeWeRead,
    );

    return <String, dynamic>{
      'lens': <String, dynamic>{
        'id': lens.id,
        'name': lens.name,
      },
      'scope_label': scopeLabel,
      'system_rules': AiInsightService.systemPrompt,
      'lens_prompt': lens.prompt,
      'metadata': <String, dynamic>{
        'included_count': selected.length,
        'total_candidates': totalCandidates,
        'truncated': truncated,
        'time_range': timeRange,
      },
      'source_ids': sourceIds,
      'numbered_notes_markdown': blocks.join('\n\n'),
    };
  }

  /// 工具：`list_insight_history`
  Future<McpToolResult> listInsightHistory(Map<String, dynamic> args) async {
    final lensId = _readOptionalString(args['lens_id']);
    final limit = _readClampedInt(
      args['limit'],
      fallback: _defaultHistoryLimit,
      min: 1,
      max: _maxHistoryLimit,
    );
    final includeContent = args['include_content'] == true;

    final entries = await dataSource.listHistory(
      lensId: (lensId == null || lensId.isEmpty) ? null : lensId,
      limit: limit,
    );
    final privacyFilter = privacyFilterProvider();

    final items = entries.map((entry) {
      final item = <String, dynamic>{
        'id': entry.id,
        'lens_id': entry.lensId,
        'lens_name': entry.lensName,
        'title': privacyFilter.maskText(entry.title),
        'scope_label': privacyFilter.maskText(entry.scopeLabel),
        'note_count': entry.noteCount,
        'summary': privacyFilter.maskText(entry.summary),
        'preview': privacyFilter.maskText(entry.preview),
        'created_at': entry.createdAt.toIso8601String(),
      };
      if (includeContent) {
        item['content'] = privacyFilter.maskText(entry.content);
        item['reasoning'] = privacyFilter.maskText(entry.reasoning);
        item['source_ids'] = entry.sourceIds;
      }
      return item;
    }).toList(growable: false);

    return McpToolResult.json(<String, dynamic>{
      'count': items.length,
      'items': items,
    });
  }

  /// 工具：`save_insight_report`
  Future<McpToolResult> saveInsightReport(Map<String, dynamic> args) async {
    final lensId = _readRequiredString(args, 'lens_id');
    final content = _readRequiredString(args, 'content');

    final rawLensName = _readOptionalString(args['lens_name']);
    final String lensName;
    if (rawLensName != null && rawLensName.isNotEmpty) {
      lensName = rawLensName;
    } else {
      final lenses = await dataSource.listLenses();
      lensName = _findLensById(lenses, lensId)?.name ?? lensId;
    }

    final rawScopeLabel = _readOptionalString(args['scope_label']);
    final scopeLabel = (rawScopeLabel == null || rawScopeLabel.isEmpty)
        ? _defaultScopeLabel
        : rawScopeLabel;

    final sourceIds = _readStringList(args['source_ids'])
            ?.where((id) => id.isNotEmpty)
            .toList(growable: false) ??
        const <String>[];
    final rawNoteCount = args['note_count'];
    final noteCount = rawNoteCount is num && rawNoteCount >= 0
        ? rawNoteCount.toInt()
        : sourceIds.length;

    final title = _readOptionalString(args['title']) ?? '';
    final summary = _readOptionalString(args['summary']) ?? '';
    final reasoning = _readOptionalString(args['reasoning']) ?? '';

    final reportId = await dataSource.saveReport(
      lensId: lensId,
      lensName: lensName,
      scopeLabel: scopeLabel,
      noteCount: noteCount,
      content: content,
      title: title,
      summary: summary,
      reasoning: reasoning,
      sourceIds: sourceIds,
    );

    if (reportId == null) {
      return McpToolResult.error('保存洞察报告失败');
    }

    return McpToolResult.json(<String, dynamic>{
      'report_id': reportId,
      'status': 'saved',
      'lens_id': lensId,
      'lens_name': lensName,
      'note_count': noteCount,
    });
  }

  static InsightLens? _findLensById(List<InsightLens> lenses, String lensId) {
    for (final lens in lenses) {
      if (lens.id == lensId) {
        return lens;
      }
    }
    return null;
  }

  static String _readRequiredString(Map<String, dynamic> args, String key) {
    final value = args[key];
    if (value is! String || value.trim().isEmpty) {
      throw McpException(
        code: McpErrorCodes.invalidParams,
        message: '缺少必填参数或参数为空: $key',
      );
    }
    return value.trim();
  }

  static String? _readOptionalString(Object? value) {
    if (value is! String) {
      return null;
    }
    final trimmed = value.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  static Map<String, dynamic>? _readOptionalMap(
    Map<String, dynamic> args,
    String key,
  ) {
    final value = args[key];
    if (value == null) {
      return null;
    }
    if (value is Map) {
      return Map<String, dynamic>.from(value);
    }
    throw McpException(
      code: McpErrorCodes.invalidParams,
      message: '参数 $key 必须是对象',
    );
  }

  static List<String>? _readStringList(Object? value) {
    if (value == null) {
      return null;
    }
    if (value is! List) {
      throw const McpException(
        code: McpErrorCodes.invalidParams,
        message: '列表参数必须是字符串数组',
      );
    }
    return value
        .whereType<String>()
        .map((item) => item.trim())
        .where((item) => item.isNotEmpty)
        .toList(growable: false);
  }

  static int _readClampedInt(
    Object? value, {
    required int fallback,
    required int min,
    required int max,
  }) {
    final raw = value is num ? value.toInt() : fallback;
    return raw.clamp(min, max);
  }

  static DateTime? _parseDate(Object? value, {required bool endOfDay}) {
    final raw = _readOptionalString(value);
    if (raw == null) {
      return null;
    }
    final parsed = DateTime.tryParse(raw);
    if (parsed == null) {
      throw McpException(
        code: McpErrorCodes.invalidParams,
        message: '无效的日期格式: $raw',
      );
    }
    final isDateOnly = RegExp(r'^\d{4}-\d{2}-\d{2}$').hasMatch(raw);
    if (endOfDay && isDateOnly) {
      return DateTime(
        parsed.year,
        parsed.month,
        parsed.day,
        23,
        59,
        59,
        999,
      );
    }
    return parsed;
  }

  static String _normalizeTag(String raw) {
    var tag = raw.trim();
    while (tag.startsWith('#')) {
      tag = tag.substring(1);
    }
    return tag.trim().toLowerCase();
  }

  static List<String> _normalizeTagRules(List<String>? rawTags) {
    if (rawTags == null || rawTags.isEmpty) {
      return const <String>[];
    }
    return rawTags
        .map(_normalizeTag)
        .where((tag) => tag.isNotEmpty)
        .toList(growable: false);
  }

  static bool _matchesAnyTagRule(Note note, List<String> rules) {
    final noteTags = <String>{
      for (final tag in note.tags) _normalizeTag(tag),
      for (final tag in Note.extractTagsFromContent(note.content))
        _normalizeTag(tag),
    }..removeWhere((tag) => tag.isEmpty);

    for (final tag in noteTags) {
      for (final rule in rules) {
        if (tag == rule || tag.startsWith('$rule/')) {
          return true;
        }
      }
    }
    return false;
  }

  static String _formatNoteTags(Note note) {
    final seen = <String>{};
    final displayTags = <String>[];
    for (final raw in note.tags) {
      var clean = raw.trim();
      while (clean.startsWith('#')) {
        clean = clean.substring(1);
      }
      clean = clean.trim();
      if (clean.isEmpty) {
        continue;
      }
      final key = clean.toLowerCase();
      if (seen.add(key)) {
        displayTags.add('#$clean');
      }
    }
    return displayTags.join(' ');
  }

  static String _formatDateYmd(DateTime date) {
    final month = date.month.toString().padLeft(2, '0');
    final day = date.day.toString().padLeft(2, '0');
    return '${date.year}-$month-$day';
  }

  static String _buildScopeLabel({
    required List<String>? tags,
    required String? themeId,
    required List<String>? noteIds,
    required String? dateFromRaw,
    required String? dateToRaw,
    required bool excludeWeRead,
  }) {
    final parts = <String>[];
    if (dateFromRaw != null || dateToRaw != null) {
      parts.add('${dateFromRaw ?? '不限'} ~ ${dateToRaw ?? '不限'}');
    }
    if (themeId != null && themeId.isNotEmpty) {
      parts.add('主题:$themeId');
    }
    if (tags != null && tags.isNotEmpty) {
      parts.add('标签:${tags.join(',')}');
    }
    if (noteIds != null && noteIds.isNotEmpty) {
      parts.add('指定${noteIds.length}条笔记');
    }
    parts.add(excludeWeRead ? '排除微信读书' : '含微信读书');
    return parts.join(' · ');
  }
}
