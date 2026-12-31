import 'dart:convert';

import 'package:inkpaper/models/note_model.dart';
import 'package:inkpaper/services/mcp/mcp_privacy_filter.dart';
import 'package:inkpaper/services/mcp/mcp_protocol.dart';
import 'package:inkpaper/services/tag_stats_service.dart';

/// 桌面端当前激活笔记上下文的轻量快照。
class McpActiveContext {
  const McpActiveContext({
    this.noteId,
    this.content,
    this.tags = const <String>[],
    this.activeTagFilter,
    this.viewMode,
  });

  final String? noteId;
  final String? content;
  final List<String> tags;
  final String? activeTagFilter;
  final String? viewMode;

  Map<String, dynamic> toJson() => <String, dynamic>{
        if (noteId != null) 'note_id': noteId,
        if (content != null) 'content': content,
        'tags': tags,
        if (activeTagFilter != null) 'active_tag_filter': activeTagFilter,
        if (viewMode != null) 'view_mode': viewMode,
      };
}

/// MCP 读取单条笔记图片附件的返回数据。
class McpNoteImageData {
  const McpNoteImageData({
    required this.base64Data,
    required this.mimeType,
    this.filename,
    this.width,
    this.height,
    this.sizeBytes,
  });

  final String base64Data;
  final String mimeType;
  final String? filename;
  final int? width;
  final int? height;
  final int? sizeBytes;
}

/// MCP 笔记工具抽象数据源接口。
///
/// 生产环境可对接 `AppProvider` / `DatabaseService` / `NoteEditHistoryService`
/// / `LocalReferenceService`；单元测试可直接注入内存 Fake 实现。
abstract class McpNoteDataSource {
  Future<List<Note>> listNotes();

  Future<Note?> getNoteById(String id);

  Future<McpActiveContext?> getActiveContext();

  Future<List<String>> getRecordingTranscripts(String noteId) async =>
      const <String>[];

  Future<McpNoteImageData?> loadNoteImage(
    Note note,
    int attachmentIndex,
  ) async =>
      null;

  Future<bool> linkNotes(String fromNoteId, String toNoteId) async => false;

  Future<Note> createNote({
    required String content,
    bool isPinned = false,
    DateTime? reminderTime,
    List<String> relatedNoteIds = const <String>[],
  });

  Future<Note> updateNoteContent(Note note, String newContent);
}

/// MCP 基础笔记检索、阅读、关联与写入工具处理器。
class McpNoteHandlers {
  McpNoteHandlers({
    required this.dataSource,
    required this.privacyFilterProvider,
    this.wordTokenizer,
  });

  final McpNoteDataSource dataSource;
  final McpPrivacyFilter Function() privacyFilterProvider;
  final Iterable<String> Function(String text)? wordTokenizer;

  static final RegExp _todoLineRegex =
      RegExp(r'^(\s*[-*]\s+)\[([ xX])\](?:\s+(.*))?$');
  static final RegExp _whitespaceOrPunctRegex =
      RegExp(r'[\s,，。、;；:：！!？?()（）\[\]【】"“”' "'" r'‘’/\\|]+');
  static final RegExp _cjkRunRegex = RegExp(r'[\u4e00-\u9fff]+');

  static const Set<String> _audioExtensions = <String>{
    '.m4a',
    '.mp3',
    '.wav',
    '.aac',
    '.ogg',
    '.opus',
    '.flac',
    '.amr',
    '.webm',
  };

  /// 1) `search_notes`：多条件检索并返回精简摘要与分页游标。
  Future<McpToolResult> searchNotes(Map<String, dynamic> args) async {
    final filter = privacyFilterProvider();
    final query = (args['query'] as String?)?.trim() ?? '';
    final queryTerms = _tokenizeText(query);
    final rawTags = _readStringList(args['tags']);
    final normalizedFilterTags = rawTags
        .map(_normalizeTag)
        .where((tag) => tag.isNotEmpty)
        .toList(growable: false);
    final dateFrom = _parseDateParam(args['date_from'], endOfDay: false);
    final dateTo = _parseDateParam(args['date_to'], endOfDay: true);
    final hasTodo = args['has_todo'] as bool?;
    final onlyPinned = args['only_pinned'] as bool? ?? false;
    final includeArchived = args['include_archived'] as bool? ?? false;
    final excludeWeRead = args['exclude_weread'] as bool? ?? false;
    final limit = _clampInt(args['limit'], fallback: 20, min: 1, max: 50);
    final offset = _decodeCursorOffset(args['cursor'] as String?);

    final allNotes = await dataSource.listNotes();
    final candidates = filter.filterNotes(
      allNotes,
      includeArchived: includeArchived,
      excludeWeRead: excludeWeRead,
    );

    final matched = <_ScoredNote>[];
    for (final note in candidates) {
      if (onlyPinned && !note.isPinned) {
        continue;
      }
      if (dateFrom != null && note.createdAt.isBefore(dateFrom)) {
        continue;
      }
      if (dateTo != null && note.createdAt.isAfter(dateTo)) {
        continue;
      }

      final noteTags = _collectNoteTags(note);
      if (normalizedFilterTags.isNotEmpty) {
        final matchesAllTags = normalizedFilterTags.every(
          (rule) => _matchesTagRule(noteTags, rule),
        );
        if (!matchesAllTags) {
          continue;
        }
      }

      final todoCounts = _countTodos(note.content);
      if (hasTodo != null) {
        final noteHasTodo = (todoCounts.open + todoCounts.done) > 0;
        if (noteHasTodo != hasTodo) {
          continue;
        }
      }

      var score = 0;
      if (query.isNotEmpty) {
        score = _scoreQueryMatch(note.content, noteTags, query, queryTerms);
        if (score <= 0) {
          continue;
        }
      }

      matched.add(
        _ScoredNote(
          note: note,
          tags: noteTags,
          todos: todoCounts,
          score: score,
        ),
      );
    }

    matched.sort((a, b) {
      if (query.isNotEmpty) {
        final byScore = b.score.compareTo(a.score);
        if (byScore != 0) {
          return byScore;
        }
      }
      if (a.note.isPinned != b.note.isPinned) {
        return a.note.isPinned ? -1 : 1;
      }
      return b.note.updatedAt.compareTo(a.note.updatedAt);
    });

    final totalMatched = matched.length;
    final safeOffset = offset.clamp(0, totalMatched);
    final page = matched.skip(safeOffset).take(limit).toList(growable: false);
    final nextOffset = safeOffset + page.length;
    final nextCursor =
        nextOffset < totalMatched ? _encodeCursorOffset(nextOffset) : null;

    final items = page.map((entry) {
      final note = entry.note;
      final rawSnippet =
          _buildSnippet(note.content, query, queryTerms, maxLen: 160);
      return <String, dynamic>{
        'id': note.id,
        'created_at': note.createdAt.toIso8601String(),
        'updated_at': note.updatedAt.toIso8601String(),
        'tags': entry.tags,
        'is_pinned': note.isPinned,
        'snippet': filter.maskText(rawSnippet),
        'char_count': note.content.length,
        'todo_open': entry.todos.open,
        'todo_done': entry.todos.done,
        'attachment_count': note.resourceList.length,
        'has_recording': _hasRecordingAttachment(note.resourceList),
      };
    }).toList(growable: false);

    return McpToolResult.json(<String, dynamic>{
      'total_matched': totalMatched,
      if (nextCursor != null) 'next_cursor': nextCursor,
      'items': items,
    });
  }

  /// 2) `get_notes`：批量读取完整笔记内容（1..10 条），隐私拦截不泄露正文。
  Future<McpToolResult> getNotes(Map<String, dynamic> args) async {
    final ids = _readStringList(args['ids']);
    if (ids.isEmpty || ids.length > 10) {
      return McpToolResult.error('ids 参数必须包含 1 到 10 个笔记 ID');
    }

    final includeRelations = args['include_relations'] as bool? ?? true;
    final includeRecordingTranscript =
        args['include_recording_transcript'] as bool? ?? true;
    final filter = privacyFilterProvider();

    final notes = <Map<String, dynamic>>[];
    final restrictedIds = <String>[];
    final notFoundIds = <String>[];
    final seen = <String>{};

    for (final id in ids) {
      if (!seen.add(id)) {
        continue;
      }
      final note = await dataSource.getNoteById(id);
      if (note == null ||
          note.deletedAt != null ||
          note.rowStatus == 'DELETED') {
        notFoundIds.add(id);
        continue;
      }
      if (!filter.isNoteAllowed(note, includeArchived: true)) {
        restrictedIds.add(id);
        continue;
      }

      var transcripts = const <String>[];
      if (includeRecordingTranscript) {
        final rawTranscripts =
            await dataSource.getRecordingTranscripts(note.id);
        transcripts =
            rawTranscripts.map(filter.maskText).toList(growable: false);
      }

      final payload = <String, dynamic>{
        'id': note.id,
        'content': filter.maskText(note.content),
        'tags': _collectNoteTags(note),
        'created_at': note.createdAt.toIso8601String(),
        'updated_at': note.updatedAt.toIso8601String(),
        'reminder_time': note.reminderTime?.toIso8601String(),
        'is_pinned': note.isPinned,
        'row_status': note.rowStatus,
        'attachments': _sanitizeAttachments(note.resourceList),
        if (includeRelations) 'relations': _extractRelationIds(note),
        if (includeRecordingTranscript) 'recording_transcripts': transcripts,
      };
      notes.add(payload);
    }

    return McpToolResult.json(<String, dynamic>{
      'notes': notes,
      if (restrictedIds.isNotEmpty) 'restricted_ids': restrictedIds,
      if (notFoundIds.isNotEmpty) 'not_found_ids': notFoundIds,
    });
  }

  /// 3) `get_active_context`：读取桌面端当前打开的笔记上下文。
  Future<McpToolResult> getActiveContext(Map<String, dynamic> args) async {
    final context = await dataSource.getActiveContext();
    if (context == null) {
      return McpToolResult.json(<String, dynamic>{
        'active': false,
        'restricted': false,
        'context': null,
      });
    }

    final filter = privacyFilterProvider();
    final noteId = context.noteId;
    if (noteId != null && noteId.isNotEmpty) {
      final note = await dataSource.getNoteById(noteId);
      if (note != null && !filter.isNoteAllowed(note, includeArchived: true)) {
        return McpToolResult.json(<String, dynamic>{
          'active': true,
          'restricted': true,
          'context': null,
        });
      }
    }

    final syntheticNote = Note(
      id: noteId ?? '__active__',
      content: context.content ?? '',
      createdAt: DateTime.fromMillisecondsSinceEpoch(0),
      updatedAt: DateTime.fromMillisecondsSinceEpoch(0),
      tags: context.tags,
    );
    if (!filter.isNoteAllowed(syntheticNote, includeArchived: true)) {
      return McpToolResult.json(<String, dynamic>{
        'active': true,
        'restricted': true,
        'context': null,
      });
    }

    final maskedContext = McpActiveContext(
      noteId: context.noteId,
      content:
          context.content == null ? null : filter.maskText(context.content!),
      tags: context.tags,
      activeTagFilter: context.activeTagFilter,
      viewMode: context.viewMode,
    );

    return McpToolResult.json(<String, dynamic>{
      'active': true,
      'restricted': false,
      'context': maskedContext.toJson(),
    });
  }

  /// 4) `find_related_notes`：优先显式双链，结合共现标签与词项重叠打分。
  Future<McpToolResult> findRelatedNotes(Map<String, dynamic> args) async {
    final noteId = (args['note_id'] as String?)?.trim();
    final inputText = (args['text'] as String?)?.trim();
    if ((noteId == null || noteId.isEmpty) &&
        (inputText == null || inputText.isEmpty)) {
      return McpToolResult.error('必须提供 note_id 或 text 参数');
    }

    final limit = _clampInt(args['limit'], fallback: 10, min: 1, max: 20);
    final filter = privacyFilterProvider();

    Note? sourceNote;
    if (noteId != null && noteId.isNotEmpty) {
      sourceNote = await dataSource.getNoteById(noteId);
      if (sourceNote == null ||
          sourceNote.deletedAt != null ||
          sourceNote.rowStatus == 'DELETED') {
        return McpToolResult.error('未找到指定的笔记: $noteId');
      }
      if (!filter.isNoteAllowed(sourceNote, includeArchived: true)) {
        return McpToolResult.error('该笔记受隐私过滤保护，无法检索关联笔记');
      }
    }

    final sourceText = sourceNote != null
        ? '${sourceNote.content}\n${inputText ?? ''}'
        : inputText!;
    final sourceTags = sourceNote != null
        ? _collectNoteTags(sourceNote)
        : Note.extractTagsFromContent(sourceText);
    final sourceNormalizedTags = sourceTags
        .map((t) => _normalizeTag(t).toLowerCase())
        .where((t) => t.isNotEmpty)
        .toSet();
    final sourceRelations = sourceNote != null
        ? _extractRelationIds(sourceNote).toSet()
        : const <String>{};
    final sourceTerms = _tokenizeText(sourceText).toSet();

    final allNotes = await dataSource.listNotes();
    final candidates = filter.filterNotes(allNotes, includeArchived: true);

    final scored = <_RelatedCandidate>[];
    for (final candidate in candidates) {
      if (sourceNote != null && candidate.id == sourceNote.id) {
        continue;
      }

      var score = 0.0;
      final reasons = <String>[];

      final candidateRelations = _extractRelationIds(candidate).toSet();
      final explicitLink = sourceRelations.contains(candidate.id) ||
          (sourceNote != null && candidateRelations.contains(sourceNote.id));
      if (explicitLink) {
        score += 100.0;
        reasons.add('显式引用');
      }

      final candidateTags = _collectNoteTags(candidate);
      final sharedTags = <String>[];
      for (final tag in candidateTags) {
        if (sourceNormalizedTags.contains(_normalizeTag(tag).toLowerCase())) {
          sharedTags.add(tag);
        }
      }
      if (sharedTags.isNotEmpty) {
        score += sharedTags.length * 10.0;
        reasons.add('共同标签: ${sharedTags.take(3).join('、')}');
      }

      if (sourceTerms.isNotEmpty) {
        final candidateTerms = _tokenizeText(candidate.content).toSet();
        final overlap = sourceTerms.intersection(candidateTerms);
        if (overlap.isNotEmpty) {
          score += overlap.length * 2.0;
          final preview = overlap.take(3).join('、');
          reasons.add('关键词重叠: $preview');
        }
      }

      if (score <= 0) {
        continue;
      }

      scored.add(
        _RelatedCandidate(
          note: candidate,
          tags: candidateTags,
          score: score,
          reasons: reasons,
        ),
      );
    }

    scored.sort((a, b) {
      final byScore = b.score.compareTo(a.score);
      if (byScore != 0) {
        return byScore;
      }
      return b.note.updatedAt.compareTo(a.note.updatedAt);
    });

    final items = scored.take(limit).map((entry) {
      final snippet =
          _buildSnippet(entry.note.content, '', const <String>[], maxLen: 160);
      return <String, dynamic>{
        'id': entry.note.id,
        'snippet': filter.maskText(snippet),
        'tags': entry.tags,
        'score': entry.score,
        'reasons': entry.reasons,
      };
    }).toList(growable: false);

    return McpToolResult.json(<String, dynamic>{
      'total_matched': scored.length,
      'items': items,
    });
  }

  /// 5) `get_knowledge_overview`：统计笔记总数、标签分布、未完成待办与近期活跃度。
  Future<McpToolResult> getKnowledgeOverview(Map<String, dynamic> args) async {
    final filter = privacyFilterProvider();
    final allNotes = await dataSource.listNotes();

    final normalNotes = filter.filterNotes(allNotes);
    final allAllowed = filter.filterNotes(allNotes, includeArchived: true);
    final archivedCount = allAllowed.length - normalNotes.length;

    final notesJson = normalNotes
        .map(
          (note) => <String, dynamic>{
            'id': note.id,
            'tags': _collectNoteTags(note),
          },
        )
        .toList(growable: false);

    final tagStats = buildTagStatsPayloadFromNoteJson(notesJson);
    final tagTree = buildTagTreePayloadFromNoteJson(notesJson);

    var todoOpenTotal = 0;
    var todoDoneTotal = 0;
    final now = DateTime.now();
    final sevenDaysAgo = now.subtract(const Duration(days: 7));
    final thirtyDaysAgo = now.subtract(const Duration(days: 30));
    var recent7dCount = 0;
    var recent30dCount = 0;

    for (final note in normalNotes) {
      final counts = _countTodos(note.content);
      todoOpenTotal += counts.open;
      todoDoneTotal += counts.done;
      if (!note.createdAt.isBefore(sevenDaysAgo)) {
        recent7dCount++;
      }
      if (!note.createdAt.isBefore(thirtyDaysAgo)) {
        recent30dCount++;
      }
    }

    return McpToolResult.json(<String, dynamic>{
      'total_notes': normalNotes.length,
      'archived_notes': archivedCount,
      'todo_open_total': todoOpenTotal,
      'todo_done_total': todoDoneTotal,
      'recent_7d_count': recent7dCount,
      'recent_30d_count': recent30dCount,
      'total_unique_tags': tagStats['totalUniqueTags'],
      'top_tags': tagStats['topTags'],
      'tag_counts': tagStats['counts'],
      'tag_tree': tagTree['roots'],
    });
  }

  /// 6) `list_todos`：解析 Markdown 待办行并支持状态/标签/日期过滤。
  Future<McpToolResult> listTodos(Map<String, dynamic> args) async {
    final status = ((args['status'] as String?) ?? 'open').trim().toLowerCase();
    if (status != 'open' && status != 'done' && status != 'all') {
      return McpToolResult.error('status 参数仅支持 open / done / all');
    }

    final rawTag = (args['tag'] as String?)?.trim() ?? '';
    final normalizedTag = _normalizeTag(rawTag);
    final dateFrom = _parseDateParam(args['date_from'], endOfDay: false);
    final limit = _clampInt(args['limit'], fallback: 30, min: 1, max: 100);

    final filter = privacyFilterProvider();
    final allNotes = await dataSource.listNotes();
    final allowedNotes = filter.filterNotes(allNotes);

    final sortedNotes = List<Note>.from(allowedNotes)
      ..sort((a, b) => b.createdAt.compareTo(a.createdAt));

    final todos = <Map<String, dynamic>>[];
    var totalMatched = 0;

    for (final note in sortedNotes) {
      if (dateFrom != null && note.createdAt.isBefore(dateFrom)) {
        continue;
      }
      final noteTags = _collectNoteTags(note);
      if (normalizedTag.isNotEmpty &&
          !_matchesTagRule(noteTags, normalizedTag)) {
        continue;
      }

      final lines = note.content.split('\n');
      for (var i = 0; i < lines.length; i++) {
        final match = _todoLineRegex.firstMatch(lines[i]);
        if (match == null) {
          continue;
        }
        final completed = (match.group(2) ?? '').toLowerCase() == 'x';
        if (status == 'open' && completed) {
          continue;
        }
        if (status == 'done' && !completed) {
          continue;
        }

        totalMatched++;
        if (todos.length < limit) {
          todos.add(<String, dynamic>{
            'note_id': note.id,
            'line_index': i,
            'text': filter.maskText((match.group(3) ?? '').trim()),
            'completed': completed,
            'tags': noteTags,
            'note_created_at': note.createdAt.toIso8601String(),
          });
        }
      }
    }

    return McpToolResult.json(<String, dynamic>{
      'total_matched': totalMatched,
      'items': todos,
    });
  }

  /// 7) `create_note`：创建新笔记，并自动补全缺失的 `#tag`。
  Future<McpToolResult> createNote(Map<String, dynamic> args) async {
    final rawContent = (args['content'] as String?) ?? '';
    if (rawContent.trim().isEmpty) {
      return McpToolResult.error('content 不能为空');
    }

    final tags = _readStringList(args['tags'])
        .map(_normalizeTag)
        .where((tag) => tag.isNotEmpty)
        .toList(growable: false);
    final isPinned = args['is_pinned'] as bool? ?? false;
    final reminderTimeRaw = (args['reminder_time'] as String?)?.trim();
    DateTime? reminderTime;
    if (reminderTimeRaw != null && reminderTimeRaw.isNotEmpty) {
      reminderTime = DateTime.tryParse(reminderTimeRaw);
      if (reminderTime == null) {
        return McpToolResult.error('reminder_time 不是合法的 ISO-8601 时间格式');
      }
    }
    final relatedNoteIds = _readStringList(args['related_note_ids']);

    final existingLowerTags = Note.extractTagsFromContent(rawContent)
        .map((tag) => _normalizeTag(tag).toLowerCase())
        .toSet();
    final tagsToAppend = <String>[];
    for (final tag in tags) {
      final lower = tag.toLowerCase();
      if (existingLowerTags.add(lower)) {
        tagsToAppend.add('#$tag');
      }
    }

    final finalContent = tagsToAppend.isEmpty
        ? rawContent
        : '${rawContent.trimRight()}\n\n${tagsToAppend.join(' ')}';

    final created = await dataSource.createNote(
      content: finalContent,
      isPinned: isPinned,
      reminderTime: reminderTime,
      relatedNoteIds: relatedNoteIds,
    );

    final filter = privacyFilterProvider();
    return McpToolResult.json(<String, dynamic>{
      'id': created.id,
      'content': filter.maskText(created.content),
      'tags': _collectNoteTags(created),
      'is_pinned': created.isPinned,
      'reminder_time': created.reminderTime?.toIso8601String(),
      'created_at': created.createdAt.toIso8601String(),
      'updated_at': created.updatedAt.toIso8601String(),
    });
  }

  /// 8) `append_to_note`：向现有笔记末尾追加内容。
  Future<McpToolResult> appendToNote(Map<String, dynamic> args) async {
    final noteId = (args['note_id'] as String?)?.trim() ?? '';
    final appendContent = (args['content'] as String?) ?? '';
    final separator = (args['separator'] as String?) ?? '\n\n';

    if (noteId.isEmpty) {
      return McpToolResult.error('note_id 不能为空');
    }
    if (appendContent.trim().isEmpty) {
      return McpToolResult.error('content 不能为空');
    }

    final noteResult = await _loadWritableNote(noteId);
    if (noteResult.error != null) {
      return noteResult.error!;
    }
    final note = noteResult.note!;

    final newContent = note.content.isEmpty
        ? appendContent
        : '${note.content}$separator$appendContent';
    final updated = await dataSource.updateNoteContent(note, newContent);

    return McpToolResult.json(<String, dynamic>{
      'id': updated.id,
      'updated_at': updated.updatedAt.toIso8601String(),
      'char_count': updated.content.length,
    });
  }

  /// 9) `edit_note`：精确局部替换，避免盲改破坏正文。
  Future<McpToolResult> editNote(Map<String, dynamic> args) async {
    final noteId = (args['note_id'] as String?)?.trim() ?? '';
    final oldText = args['old_text'] as String?;
    final newText = args['new_text'] as String?;
    final replaceAll = args['replace_all'] as bool? ?? false;

    if (noteId.isEmpty) {
      return McpToolResult.error('note_id 不能为空');
    }
    if (oldText == null || oldText.isEmpty) {
      return McpToolResult.error('old_text 不能为空');
    }
    if (newText == null) {
      return McpToolResult.error('new_text 必须是字符串');
    }

    final noteResult = await _loadWritableNote(noteId);
    if (noteResult.error != null) {
      return noteResult.error!;
    }
    final note = noteResult.note!;

    final occurrences = _countOccurrences(note.content, oldText);
    if (occurrences == 0) {
      return McpToolResult.error('未找到匹配的 old_text，请先调用 get_notes 核对最新内容');
    }
    if (occurrences > 1 && !replaceAll) {
      return McpToolResult.error(
        'old_text 匹配到 $occurrences 处，请提供更多上下文或开启 replace_all',
      );
    }

    final updatedContent = replaceAll
        ? note.content.replaceAll(oldText, newText)
        : note.content.replaceFirst(oldText, newText);
    final updated = await dataSource.updateNoteContent(note, updatedContent);

    return McpToolResult.json(<String, dynamic>{
      'id': updated.id,
      'replaced_count': replaceAll ? occurrences : 1,
      'updated_at': updated.updatedAt.toIso8601String(),
      'char_count': updated.content.length,
    });
  }

  /// 10) `toggle_todo`：按 `line_index` 或 `todo_text` 切换待办完成状态。
  Future<McpToolResult> toggleTodo(Map<String, dynamic> args) async {
    final noteId = (args['note_id'] as String?)?.trim() ?? '';
    if (noteId.isEmpty) {
      return McpToolResult.error('note_id 不能为空');
    }

    final rawLineIndex = args['line_index'];
    final todoText = (args['todo_text'] as String?)?.trim();
    final targetCompleted = args['completed'] as bool?;

    if (rawLineIndex == null && (todoText == null || todoText.isEmpty)) {
      return McpToolResult.error('必须提供 line_index 或 todo_text 参数');
    }

    final noteResult = await _loadWritableNote(noteId);
    if (noteResult.error != null) {
      return noteResult.error!;
    }
    final note = noteResult.note!;

    final lines = note.content.split('\n');
    int? targetIndex;

    if (rawLineIndex != null) {
      if (rawLineIndex is! int ||
          rawLineIndex < 0 ||
          rawLineIndex >= lines.length) {
        return McpToolResult.error('line_index 超出笔记行数范围');
      }
      if (!_todoLineRegex.hasMatch(lines[rawLineIndex])) {
        return McpToolResult.error('指定行不是有效的 Markdown 待办项');
      }
      targetIndex = rawLineIndex;
    } else {
      final needle = todoText!.toLowerCase();
      for (var i = 0; i < lines.length; i++) {
        final match = _todoLineRegex.firstMatch(lines[i]);
        if (match == null) {
          continue;
        }
        final itemText = (match.group(3) ?? '').trim().toLowerCase();
        if (itemText == needle || itemText.contains(needle)) {
          targetIndex = i;
          break;
        }
      }
      if (targetIndex == null) {
        return McpToolResult.error('未找到匹配的待办项: $todoText');
      }
    }

    final match = _todoLineRegex.firstMatch(lines[targetIndex])!;
    final prefix = match.group(1)!;
    final currentCompleted = (match.group(2) ?? '').toLowerCase() == 'x';
    final nextCompleted = targetCompleted ?? !currentCompleted;
    final itemText = match.group(3);
    final marker = nextCompleted ? '[x]' : '[ ]';
    lines[targetIndex] =
        itemText == null ? '$prefix$marker' : '$prefix$marker $itemText';

    final updated = await dataSource.updateNoteContent(note, lines.join('\n'));
    final filter = privacyFilterProvider();

    return McpToolResult.json(<String, dynamic>{
      'note_id': updated.id,
      'line_index': targetIndex,
      'text': filter.maskText((itemText ?? '').trim()),
      'completed': nextCompleted,
      'updated_at': updated.updatedAt.toIso8601String(),
    });
  }

  /// `get_note_image`：读取指定笔记的图片附件并返回 MCP image content block。
  Future<McpToolResult> getNoteImage(Map<String, dynamic> args) async {
    final noteId = (args['note_id'] as String?)?.trim() ?? '';
    if (noteId.isEmpty) {
      return McpToolResult.error('note_id 不能为空');
    }

    final rawIndex = args['attachment_index'];
    final int attachmentIndex;
    if (rawIndex == null) {
      attachmentIndex = 0;
    } else if (rawIndex is int) {
      attachmentIndex = rawIndex;
    } else if (rawIndex is num) {
      attachmentIndex = rawIndex.toInt();
    } else {
      return McpToolResult.error('attachment_index 必须是整数');
    }
    if (attachmentIndex < 0) {
      return McpToolResult.error('attachment_index 不能为负数');
    }

    final note = await dataSource.getNoteById(noteId);
    if (note == null || note.deletedAt != null || note.rowStatus == 'DELETED') {
      return McpToolResult.error('未找到指定的笔记: $noteId');
    }
    final filter = privacyFilterProvider();
    if (!filter.isNoteAllowed(note, includeArchived: true)) {
      return McpToolResult.error('该笔记受隐私过滤保护，无法读取图片附件');
    }

    final image = await dataSource.loadNoteImage(note, attachmentIndex);
    if (image == null) {
      return McpToolResult.error(
        '未找到笔记 $noteId 的第 $attachmentIndex 个图片附件',
      );
    }

    final captionParts = <String>[
      if (image.filename != null && image.filename!.trim().isNotEmpty)
        image.filename!.trim(),
      if (image.width != null && image.height != null)
        '${image.width}x${image.height}',
      if (image.sizeBytes != null) '${image.sizeBytes} bytes',
    ];
    final caption = captionParts.isEmpty ? null : captionParts.join(' · ');

    return McpToolResult.image(
      base64Data: image.base64Data,
      mimeType: image.mimeType,
      caption: caption,
    );
  }

  /// `link_notes`：在两条笔记之间建立关联。
  Future<McpToolResult> linkNotes(Map<String, dynamic> args) async {
    final fromId = (args['from_note_id'] as String?)?.trim() ?? '';
    final toId = (args['to_note_id'] as String?)?.trim() ?? '';
    if (fromId.isEmpty || toId.isEmpty) {
      return McpToolResult.error('from_note_id 和 to_note_id 均不能为空');
    }
    if (fromId == toId) {
      return McpToolResult.error('from_note_id 与 to_note_id 不能相同');
    }

    final fromResult = await _loadWritableNote(fromId);
    if (fromResult.error != null) {
      return fromResult.error!;
    }
    final toResult = await _loadWritableNote(toId);
    if (toResult.error != null) {
      return toResult.error!;
    }

    final linked = await dataSource.linkNotes(fromId, toId);
    return McpToolResult.json(<String, dynamic>{
      'from_note_id': fromId,
      'to_note_id': toId,
      'linked': linked,
    });
  }

  Future<_NoteLoadResult> _loadWritableNote(String noteId) async {
    final note = await dataSource.getNoteById(noteId);
    if (note == null || note.deletedAt != null || note.rowStatus == 'DELETED') {
      return _NoteLoadResult.error(McpToolResult.error('未找到指定的笔记: $noteId'));
    }
    final filter = privacyFilterProvider();
    if (!filter.isNoteAllowed(note, includeArchived: true)) {
      return _NoteLoadResult.error(
        McpToolResult.error('该笔记受隐私过滤保护，无法修改'),
      );
    }
    return _NoteLoadResult.ok(note);
  }

  static List<String> _readStringList(Object? raw) {
    if (raw is! List) {
      return const <String>[];
    }
    return raw
        .map((item) => item?.toString().trim() ?? '')
        .where((item) => item.isNotEmpty)
        .toList(growable: false);
  }

  static int _clampInt(
    Object? raw, {
    required int fallback,
    required int min,
    required int max,
  }) {
    final value = raw is int
        ? raw
        : raw is num
            ? raw.toInt()
            : fallback;
    if (value < min) {
      return min;
    }
    if (value > max) {
      return max;
    }
    return value;
  }

  static DateTime? _parseDateParam(Object? raw, {required bool endOfDay}) {
    if (raw is! String) {
      return null;
    }
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      return null;
    }
    final parsed = DateTime.tryParse(trimmed);
    if (parsed == null) {
      return null;
    }
    if (endOfDay && !trimmed.contains('T') && !trimmed.contains(' ')) {
      return DateTime(parsed.year, parsed.month, parsed.day, 23, 59, 59, 999);
    }
    return parsed;
  }

  static String _normalizeTag(String tag) {
    var normalized = tag.trim();
    while (normalized.startsWith('#')) {
      normalized = normalized.substring(1);
    }
    return normalized.trim();
  }

  static List<String> _collectNoteTags(Note note) {
    final seen = <String>{};
    final result = <String>[];
    void addTag(String raw) {
      final normalized = _normalizeTag(raw);
      if (normalized.isEmpty) {
        return;
      }
      if (seen.add(normalized.toLowerCase())) {
        result.add(normalized);
      }
    }

    for (final tag in note.tags) {
      addTag(tag);
    }
    for (final tag in Note.extractTagsFromContent(note.content)) {
      addTag(tag);
    }
    return result;
  }

  static bool _matchesTagRule(Iterable<String> noteTags, String rule) {
    final normalizedRule = _normalizeTag(rule).toLowerCase();
    if (normalizedRule.isEmpty) {
      return false;
    }
    for (final tag in noteTags) {
      final normalizedTag = _normalizeTag(tag).toLowerCase();
      if (normalizedTag == normalizedRule ||
          normalizedTag.startsWith('$normalizedRule/')) {
        return true;
      }
    }
    return false;
  }

  List<String> _tokenizeText(String text) {
    if (text.trim().isEmpty) {
      return const <String>[];
    }
    final tokenizer = wordTokenizer;
    if (tokenizer != null) {
      try {
        final tokens = <String>{};
        for (final raw in tokenizer(text)) {
          final normalized = raw.trim().toLowerCase();
          if (normalized.isNotEmpty) {
            tokens.add(normalized);
          }
        }
        if (tokens.isNotEmpty) {
          return tokens.toList(growable: false);
        }
      } on Object {
        // Fallback to bigram tokenization when custom tokenizer fails.
      }
    }
    return _tokenizeQuery(text);
  }

  static List<String> _tokenizeQuery(String query) {
    if (query.trim().isEmpty) {
      return const <String>[];
    }
    final tokens = <String>{};
    final parts = query.toLowerCase().split(_whitespaceOrPunctRegex);
    for (final part in parts) {
      final trimmed = part.trim();
      if (trimmed.isEmpty) {
        continue;
      }
      tokens.add(trimmed);
      for (final match in _cjkRunRegex.allMatches(trimmed)) {
        final run = match.group(0)!;
        if (run.length > 2) {
          for (var i = 0; i < run.length - 1; i++) {
            tokens.add(run.substring(i, i + 2));
          }
        }
      }
    }
    return tokens.toList(growable: false);
  }

  static int _scoreQueryMatch(
    String content,
    List<String> noteTags,
    String rawQuery,
    List<String> terms,
  ) {
    final lowerContent = content.toLowerCase();
    final lowerQuery = rawQuery.toLowerCase();
    final lowerTags = noteTags.map((t) => t.toLowerCase()).join(' ');

    var score = 0;
    if (lowerContent.contains(lowerQuery)) {
      score += 10;
    }
    if (lowerTags.contains(lowerQuery)) {
      score += 6;
    }
    for (final term in terms) {
      if (term.isEmpty) {
        continue;
      }
      if (lowerContent.contains(term)) {
        score += 3;
      }
      if (lowerTags.contains(term)) {
        score += 2;
      }
    }
    return score;
  }

  static String _buildSnippet(
    String content,
    String rawQuery,
    List<String> terms, {
    required int maxLen,
  }) {
    final singleLine = content.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (singleLine.length <= maxLen) {
      return singleLine;
    }

    final lower = singleLine.toLowerCase();
    var matchIndex = -1;
    if (rawQuery.isNotEmpty) {
      matchIndex = lower.indexOf(rawQuery.toLowerCase());
    }
    if (matchIndex < 0) {
      for (final term in terms) {
        final idx = lower.indexOf(term);
        if (idx >= 0) {
          matchIndex = idx;
          break;
        }
      }
    }

    if (matchIndex < 0) {
      return '${singleLine.substring(0, maxLen)}…';
    }

    final half = maxLen ~/ 2;
    var start = matchIndex - half;
    if (start < 0) {
      start = 0;
    }
    var end = start + maxLen;
    if (end > singleLine.length) {
      end = singleLine.length;
      start = (end - maxLen).clamp(0, end);
    }

    final prefix = start > 0 ? '…' : '';
    final suffix = end < singleLine.length ? '…' : '';
    return '$prefix${singleLine.substring(start, end)}$suffix';
  }

  static _TodoCounts _countTodos(String content) {
    var open = 0;
    var done = 0;
    for (final line in content.split('\n')) {
      final match = _todoLineRegex.firstMatch(line);
      if (match == null) {
        continue;
      }
      if ((match.group(2) ?? '').toLowerCase() == 'x') {
        done++;
      } else {
        open++;
      }
    }
    return _TodoCounts(open: open, done: done);
  }

  static bool _hasRecordingAttachment(List<Map<String, dynamic>> resources) {
    for (final res in resources) {
      final type = (res['type'] ?? res['mimeType'] ?? res['mime_type'] ?? '')
          .toString()
          .toLowerCase();
      if (type.startsWith('audio/')) {
        return true;
      }
      final filename =
          (res['filename'] ?? res['name'] ?? '').toString().toLowerCase();
      for (final ext in _audioExtensions) {
        if (filename.endsWith(ext)) {
          return true;
        }
      }
    }
    return false;
  }

  static List<Map<String, dynamic>> _sanitizeAttachments(
    List<Map<String, dynamic>> resources,
  ) {
    return resources.map((res) {
      final filename = (res['filename'] ?? res['name'] ?? '').toString();
      final mimeType =
          (res['type'] ?? res['mimeType'] ?? res['mime_type'] ?? '').toString();
      final size = res['size'];
      return <String, dynamic>{
        'filename': filename,
        if (mimeType.isNotEmpty) 'type': mimeType,
        if (size != null) 'size': size,
      };
    }).toList(growable: false);
  }

  static List<String> _extractRelationIds(Note note) {
    final ids = <String>{};
    for (final rel in note.relations) {
      final raw = rel['relatedMemoId'] ??
          rel['relatedNoteId'] ??
          rel['related_note_id'] ??
          rel['targetId'] ??
          rel['relatedMemo'] ??
          rel['id'];
      if (raw == null) {
        continue;
      }
      var id = raw.toString().trim();
      if (id.contains('/')) {
        id = id.split('/').last;
      }
      if (id.isNotEmpty && id != note.id) {
        ids.add(id);
      }
    }
    return ids.toList(growable: false);
  }

  static String _encodeCursorOffset(int offset) => base64Url
      .encode(utf8.encode(jsonEncode(<String, dynamic>{'offset': offset})));

  static int _decodeCursorOffset(String? cursor) {
    if (cursor == null || cursor.trim().isEmpty) {
      return 0;
    }
    try {
      final decoded = jsonDecode(utf8.decode(base64Url.decode(cursor.trim())));
      if (decoded is Map && decoded['offset'] is num) {
        return (decoded['offset'] as num).toInt();
      }
    } on FormatException {
      return 0;
    }
    return 0;
  }

  static int _countOccurrences(String text, String pattern) {
    var count = 0;
    var index = 0;
    while (true) {
      final found = text.indexOf(pattern, index);
      if (found < 0) {
        break;
      }
      count++;
      index = found + pattern.length;
    }
    return count;
  }
}

class _TodoCounts {
  const _TodoCounts({required this.open, required this.done});

  final int open;
  final int done;
}

class _ScoredNote {
  const _ScoredNote({
    required this.note,
    required this.tags,
    required this.todos,
    required this.score,
  });

  final Note note;
  final List<String> tags;
  final _TodoCounts todos;
  final int score;
}

class _RelatedCandidate {
  const _RelatedCandidate({
    required this.note,
    required this.tags,
    required this.score,
    required this.reasons,
  });

  final Note note;
  final List<String> tags;
  final double score;
  final List<String> reasons;
}

class _NoteLoadResult {
  const _NoteLoadResult._({this.note, this.error});

  const _NoteLoadResult.ok(Note note) : this._(note: note);

  const _NoteLoadResult.error(McpToolResult error) : this._(error: error);

  final Note? note;
  final McpToolResult? error;
}
