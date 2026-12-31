import 'package:inkpaper/models/mcp_config.dart';
import 'package:inkpaper/models/note_model.dart';

/// MCP 统一隐私过滤与敏感凭据脱敏器。
class McpPrivacyFilter {
  McpPrivacyFilter(McpConfig config)
      : _excludedTags = _normalizeTagList(config.excludedTags),
        _includedTags = _normalizeTagList(config.includedTags),
        maskSensitiveData = config.maskSensitiveData;

  McpPrivacyFilter.custom({
    required List<String> excludedTags,
    List<String> includedTags = const <String>[],
    this.maskSensitiveData = true,
  })  : _excludedTags = _normalizeTagList(excludedTags),
        _includedTags = _normalizeTagList(includedTags);

  static const List<String> _weReadTags = <String>['微信读书', 'weread'];

  static final List<RegExp> _sensitivePatterns = <RegExp>[
    RegExp(r'Bearer\s+[A-Za-z0-9._-]{16,}'),
    RegExp('sk-[A-Za-z0-9_-]{16,}'),
    RegExp('ghp_[A-Za-z0-9]{20,}'),
    RegExp(r'AIza[0-9A-Za-z\-_]{20,}'),
  ];

  final List<String> _excludedTags;
  final List<String> _includedTags;
  final bool maskSensitiveData;

  /// 判断单条笔记是否允许通过 MCP 暴露。
  bool isNoteAllowed(
    Note note, {
    bool includeArchived = false,
    bool excludeWeRead = false,
  }) {
    if (note.deletedAt != null || note.rowStatus == 'DELETED') {
      return false;
    }
    if (!includeArchived && note.rowStatus == 'ARCHIVED') {
      return false;
    }

    final normalizedTags = _collectNoteTags(note);
    if (_excludedTags.isNotEmpty &&
        _matchesAnyRule(normalizedTags, _excludedTags)) {
      return false;
    }
    if (_includedTags.isNotEmpty &&
        !_matchesAnyRule(normalizedTags, _includedTags)) {
      return false;
    }
    if (excludeWeRead && _matchesAnyRule(normalizedTags, _weReadTags)) {
      return false;
    }
    return true;
  }

  /// 过滤一批笔记，仅保留允许通过 MCP 暴露的笔记。
  List<Note> filterNotes(
    Iterable<Note> notes, {
    bool includeArchived = false,
    bool excludeWeRead = false,
  }) =>
      notes
          .where(
            (note) => isNoteAllowed(
              note,
              includeArchived: includeArchived,
              excludeWeRead: excludeWeRead,
            ),
          )
          .toList();

  /// 当 [maskSensitiveData] 开启时，将常见密钥串替换为 `[REDACTED]`。
  String maskText(String text) {
    if (!maskSensitiveData || text.isEmpty) {
      return text;
    }
    var result = text;
    for (final pattern in _sensitivePatterns) {
      result = result.replaceAll(pattern, '[REDACTED]');
    }
    return result;
  }

  static List<String> _normalizeTagList(Iterable<String> rawTags) => rawTags
      .map(_normalizeTag)
      .where((tag) => tag.isNotEmpty)
      .toList(growable: false);

  static String _normalizeTag(String tag) {
    var normalized = tag.trim();
    while (normalized.startsWith('#')) {
      normalized = normalized.substring(1);
    }
    return normalized.trim().toLowerCase();
  }

  static Set<String> _collectNoteTags(Note note) {
    final result = <String>{};
    for (final tag in note.tags) {
      final normalized = _normalizeTag(tag);
      if (normalized.isNotEmpty) {
        result.add(normalized);
      }
    }
    for (final tag in Note.extractTagsFromContent(note.content)) {
      final normalized = _normalizeTag(tag);
      if (normalized.isNotEmpty) {
        result.add(normalized);
      }
    }
    return result;
  }

  static bool _matchesAnyRule(
    Set<String> noteTags,
    List<String> rules,
  ) {
    for (final tag in noteTags) {
      for (final rule in rules) {
        if (tag == rule || tag.startsWith('$rule/')) {
          return true;
        }
      }
    }
    return false;
  }
}
