import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/models/note_model.dart';
import 'package:inkpaper/services/mcp/mcp_note_handlers.dart';
import 'package:inkpaper/services/mcp/mcp_privacy_filter.dart';
import 'package:inkpaper/services/mcp/mcp_protocol.dart';

class _FakeNoteDataSource extends McpNoteDataSource {
  _FakeNoteDataSource({
    List<Note>? initialNotes,
    Map<String, List<String>>? transcripts,
  })  : notes = List<Note>.from(initialNotes ?? const <Note>[]),
        transcripts = Map<String, List<String>>.from(
          transcripts ?? const <String, List<String>>{},
        );

  final List<Note> notes;
  final Map<String, List<String>> transcripts;
  final Map<String, McpNoteImageData> images = <String, McpNoteImageData>{};
  final List<(String, String)> linkedPairs = <(String, String)>[];
  McpActiveContext? activeContext;
  int _nextId = 1;

  @override
  Future<List<Note>> listNotes() async => List<Note>.from(notes);

  @override
  Future<Note?> getNoteById(String id) async {
    for (final note in notes) {
      if (note.id == id) {
        return note;
      }
    }
    return null;
  }

  @override
  Future<McpActiveContext?> getActiveContext() async => activeContext;

  @override
  Future<List<String>> getRecordingTranscripts(String noteId) async =>
      transcripts[noteId] ?? const <String>[];

  @override
  Future<McpNoteImageData?> loadNoteImage(
    Note note,
    int attachmentIndex,
  ) async =>
      images['${note.id}:$attachmentIndex'];

  @override
  Future<bool> linkNotes(String fromNoteId, String toNoteId) async {
    linkedPairs.add((fromNoteId, toNoteId));
    return true;
  }

  @override
  Future<Note> createNote({
    required String content,
    bool isPinned = false,
    DateTime? reminderTime,
    List<String> relatedNoteIds = const <String>[],
  }) async {
    final now = DateTime(2026, 12, 30, 10);
    final note = Note(
      id: 'created_${_nextId++}',
      content: content,
      createdAt: now,
      updatedAt: now,
      tags: Note.extractTagsFromContent(content),
      isPinned: isPinned,
      reminderTime: reminderTime,
      relations: relatedNoteIds
          .map((id) => <String, dynamic>{'relatedMemoId': id})
          .toList(growable: false),
    );
    notes.add(note);
    return note;
  }

  @override
  Future<Note> updateNoteContent(Note note, String newContent) async {
    final index = notes.indexWhere((item) => item.id == note.id);
    final updated = note.copyWith(
      content: newContent,
      updatedAt: note.updatedAt.add(const Duration(minutes: 1)),
      tags: Note.extractTagsFromContent(newContent),
    );
    if (index >= 0) {
      notes[index] = updated;
    } else {
      notes.add(updated);
    }
    return updated;
  }
}

Map<String, dynamic> _decodeResult(McpToolResult result) {
  expect(result.isError, isFalse, reason: 'Expected success result');
  return jsonDecode(result.content.first['text'] as String)
      as Map<String, dynamic>;
}

void main() {
  late _FakeNoteDataSource dataSource;
  late McpPrivacyFilter filter;
  late McpNoteHandlers handlers;

  final now = DateTime.now();

  setUp(() {
    filter = McpPrivacyFilter.custom(
      excludedTags: const <String>['私密', '日记'],
    );

    dataSource = _FakeNoteDataSource(
      initialNotes: <Note>[
        Note(
          id: 'n1',
          content: '设计本地优先同步架构 #工作/架构 #思考\n- [ ] 完成 MCP 协议\n- [x] 整理文档',
          createdAt: now.subtract(const Duration(days: 2)),
          updatedAt: now.subtract(const Duration(days: 1)),
          tags: const <String>['工作/架构', '思考'],
          isPinned: true,
          resourceList: <Map<String, dynamic>>[
            <String, dynamic>{
              'filename': 'voice_note.m4a',
              'type': 'audio/mp4',
              'size': 20480,
              'data': 'SHOULD_NOT_LEAK_BINARY',
            },
          ],
          relations: <Map<String, dynamic>>[
            <String, dynamic>{'relatedMemoId': 'n2'},
          ],
        ),
        Note(
          id: 'n2',
          content: 'WebDAV 增量队列与冲突解决笔记 sk-1234567890abcdefghijklmn #工作/架构',
          createdAt: now.subtract(const Duration(days: 5)),
          updatedAt: now.subtract(const Duration(days: 4)),
          tags: const <String>['工作/架构'],
        ),
        Note(
          id: 'n3',
          content: '读书笔记：卡片盒笔记法 #微信读书\n* [ ] 摘录第三章',
          createdAt: now.subtract(const Duration(days: 15)),
          updatedAt: now.subtract(const Duration(days: 15)),
          tags: const <String>['微信读书'],
        ),
        Note(
          id: 'n4',
          content: '归档的旧计划 #工作/旧项目',
          createdAt: now.subtract(const Duration(days: 60)),
          updatedAt: now.subtract(const Duration(days: 60)),
          tags: const <String>['工作/旧项目'],
          rowStatus: 'ARCHIVED',
        ),
        Note(
          id: 'n_secret',
          content: '私密密码 123456 #私密/银行',
          createdAt: now.subtract(const Duration(days: 1)),
          updatedAt: now.subtract(const Duration(days: 1)),
          tags: const <String>['私密/银行'],
        ),
        Note(
          id: 'n_deleted',
          content: '已删除笔记 #工作',
          createdAt: now.subtract(const Duration(days: 1)),
          updatedAt: now.subtract(const Duration(days: 1)),
          tags: const <String>['工作'],
          deletedAt: now,
        ),
      ],
      transcripts: const <String, List<String>>{
        'n1': <String>['这是一段包含 ghp_1234567890abcdefghij 的语音转写'],
      },
    );

    handlers = McpNoteHandlers(
      dataSource: dataSource,
      privacyFilterProvider: () => filter,
    );
  });

  group('searchNotes', () {
    test('filters by tag prefix, excludes privacy/deleted/archived by default',
        () async {
      final result = await handlers.searchNotes(<String, dynamic>{
        'tags': <String>['工作'],
      });
      final json = _decodeResult(result);
      final items = (json['items'] as List).cast<Map<String, dynamic>>();

      expect(json['total_matched'], 2);
      expect(items.map((e) => e['id']).toList(), <String>['n1', 'n2']);
      expect(items.first['is_pinned'], isTrue);
      expect(items.first['todo_open'], 1);
      expect(items.first['todo_done'], 1);
      expect(items.first['attachment_count'], 1);
      expect(items.first['has_recording'], isTrue);
      expect(items[1]['snippet'], contains('[REDACTED]'));
      expect(items[1]['snippet'], isNot(contains('sk-1234567890')));
    });

    test(
        'supports pagination cursor, exclude_weread, include_archived and query',
        () async {
      final page1 = _decodeResult(
        await handlers.searchNotes(<String, dynamic>{
          'limit': 1,
          'exclude_weread': true,
          'include_archived': true,
        }),
      );
      expect(page1['total_matched'], 3);
      expect(page1['next_cursor'], isNotNull);
      final firstItems = (page1['items'] as List).cast<Map<String, dynamic>>();
      expect(firstItems.length, 1);

      final page2 = _decodeResult(
        await handlers.searchNotes(<String, dynamic>{
          'limit': 2,
          'cursor': page1['next_cursor'],
          'exclude_weread': true,
          'include_archived': true,
        }),
      );
      expect(page2['next_cursor'], isNull);
      final secondItems = (page2['items'] as List).cast<Map<String, dynamic>>();
      expect(secondItems.length, 2);

      final search = _decodeResult(
        await handlers.searchNotes(<String, dynamic>{
          'query': '增量队列 冲突',
        }),
      );
      expect(search['total_matched'], 1);
      final searchItems =
          (search['items'] as List).cast<Map<String, dynamic>>();
      expect(searchItems.first['id'], 'n2');
    });

    test('supports has_todo and only_pinned filters', () async {
      final withTodo = _decodeResult(
        await handlers.searchNotes(<String, dynamic>{'has_todo': true}),
      );
      final withTodoItems =
          (withTodo['items'] as List).cast<Map<String, dynamic>>();
      expect(
        withTodoItems.map((e) => e['id']).toSet(),
        <String>{'n1', 'n3'},
      );

      final pinned = _decodeResult(
        await handlers.searchNotes(<String, dynamic>{'only_pinned': true}),
      );
      expect(pinned['total_matched'], 1);
      final pinnedItems =
          (pinned['items'] as List).cast<Map<String, dynamic>>();
      expect(pinnedItems.first['id'], 'n1');
    });
  });

  group('getNotes', () {
    test(
        'returns masked full content, attachment metadata only, and isolates restricted IDs',
        () async {
      final json = _decodeResult(
        await handlers.getNotes(<String, dynamic>{
          'ids': <String>['n1', 'n2', 'n_secret', 'missing'],
        }),
      );

      expect(json['restricted_ids'], <String>['n_secret']);
      expect(json['not_found_ids'], <String>['missing']);

      final notes = (json['notes'] as List).cast<Map<String, dynamic>>();
      expect(notes.length, 2);

      final n1 = notes.firstWhere((e) => e['id'] == 'n1');
      expect(n1['relations'], <String>['n2']);
      final attachments =
          (n1['attachments'] as List).cast<Map<String, dynamic>>();
      expect(attachments.single['filename'], 'voice_note.m4a');
      expect(attachments.single.containsKey('data'), isFalse);
      final transcripts = (n1['recording_transcripts'] as List).cast<String>();
      expect(transcripts.single, contains('[REDACTED]'));
      expect(transcripts.single, isNot(contains('ghp_')));

      final n2 = notes.firstWhere((e) => e['id'] == 'n2');
      expect(n2['content'], contains('[REDACTED]'));
    });

    test('validates ids count between 1 and 10', () async {
      final empty =
          await handlers.getNotes(<String, dynamic>{'ids': <String>[]});
      expect(empty.isError, isTrue);

      final tooMany = await handlers.getNotes(<String, dynamic>{
        'ids': List<String>.generate(11, (i) => 'id_$i'),
      });
      expect(tooMany.isError, isTrue);
    });
  });

  group('getActiveContext', () {
    test('hides content when active note is restricted', () async {
      dataSource.activeContext = const McpActiveContext(
        noteId: 'n_secret',
        content: '私密密码 123456',
        tags: <String>['私密/银行'],
        viewMode: 'edit',
      );
      final json = _decodeResult(await handlers.getActiveContext(const {}));
      expect(json['active'], isTrue);
      expect(json['restricted'], isTrue);
      expect(json['context'], isNull);
    });

    test('returns masked context for allowed active note', () async {
      dataSource.activeContext = const McpActiveContext(
        noteId: 'n2',
        content: '正在编辑 sk-1234567890abcdefghijklmn',
        tags: <String>['工作/架构'],
        activeTagFilter: '工作',
        viewMode: 'edit',
      );
      final json = _decodeResult(await handlers.getActiveContext(const {}));
      expect(json['active'], isTrue);
      expect(json['restricted'], isFalse);
      final ctx = json['context'] as Map<String, dynamic>;
      expect(ctx['content'], contains('[REDACTED]'));
      expect(ctx['active_tag_filter'], '工作');
    });
  });

  group('findRelatedNotes', () {
    test('ranks explicit relation and shared tags first', () async {
      final json = _decodeResult(
        await handlers.findRelatedNotes(<String, dynamic>{
          'note_id': 'n1',
          'limit': 5,
        }),
      );
      final items = (json['items'] as List).cast<Map<String, dynamic>>();
      expect(items.isNotEmpty, isTrue);
      expect(items.first['id'], 'n2');
      final reasons = (items.first['reasons'] as List).cast<String>();
      expect(reasons, contains('显式引用'));
      expect(reasons.any((r) => r.startsWith('共同标签:')), isTrue);
      expect(items.any((e) => e['id'] == 'n_secret'), isFalse);
    });
  });

  group('getKnowledgeOverview', () {
    test(
        'computes counts, tag stats, open todos, and recent activity without restricted notes',
        () async {
      final json = _decodeResult(await handlers.getKnowledgeOverview(const {}));
      expect(json['total_notes'], 3);
      expect(json['archived_notes'], 1);
      expect(json['todo_open_total'], 2);
      expect(json['todo_done_total'], 1);
      expect(json['recent_7d_count'], 2);
      expect(json['recent_30d_count'], 3);
      expect(json['top_tags'], contains('工作/架构'));
      expect(json['top_tags'], isNot(contains('私密/银行')));
    });
  });

  group('listTodos', () {
    test('parses markdown checkboxes and filters by status and tag', () async {
      final openJson = _decodeResult(
        await handlers.listTodos(<String, dynamic>{'status': 'open'}),
      );
      expect(openJson['total_matched'], 2);

      final doneJson = _decodeResult(
        await handlers.listTodos(<String, dynamic>{'status': 'done'}),
      );
      expect(doneJson['total_matched'], 1);
      final doneItem =
          (doneJson['items'] as List).single as Map<String, dynamic>;
      expect(doneItem['text'], '整理文档');

      final tagged = _decodeResult(
        await handlers.listTodos(<String, dynamic>{
          'status': 'all',
          'tag': '工作',
        }),
      );
      expect(tagged['total_matched'], 2);
    });
  });

  group('createNote / appendToNote / editNote / toggleTodo', () {
    test('createNote appends missing tags and parses options', () async {
      final json = _decodeResult(
        await handlers.createNote(<String, dynamic>{
          'content': '新的架构想法 #工作/架构',
          'tags': <String>['工作/架构', 'MCP'],
          'is_pinned': true,
          'reminder_time': '2026-12-31T09:00:00',
          'related_note_ids': <String>['n1'],
        }),
      );
      expect(json['content'], contains('#MCP'));
      expect(
        RegExp('#工作/架构').allMatches(json['content'] as String).length,
        1,
      );
      expect(json['is_pinned'], isTrue);
      expect(json['tags'], containsAll(<String>['工作/架构', 'MCP']));
    });

    test('appendToNote appends content and blocks restricted notes', () async {
      final ok = _decodeResult(
        await handlers.appendToNote(<String, dynamic>{
          'note_id': 'n2',
          'content': '补充内容',
        }),
      );
      expect(ok['id'], 'n2');
      final updated = await dataSource.getNoteById('n2');
      expect(updated!.content, endsWith('\n\n补充内容'));

      final blocked = await handlers.appendToNote(<String, dynamic>{
        'note_id': 'n_secret',
        'content': '试图写入',
      });
      expect(blocked.isError, isTrue);
    });

    test('editNote enforces exact 0-hit and multi-hit guards', () async {
      final target = await dataSource.createNote(content: 'alpha beta alpha');

      final zeroHit = await handlers.editNote(<String, dynamic>{
        'note_id': target.id,
        'old_text': 'gamma',
        'new_text': 'delta',
      });
      expect(zeroHit.isError, isTrue);
      expect(
        zeroHit.content.first['text'],
        '未找到匹配的 old_text，请先调用 get_notes 核对最新内容',
      );

      final multiHit = await handlers.editNote(<String, dynamic>{
        'note_id': target.id,
        'old_text': 'alpha',
        'new_text': 'ALPHA',
      });
      expect(multiHit.isError, isTrue);

      final replaceAll = _decodeResult(
        await handlers.editNote(<String, dynamic>{
          'note_id': target.id,
          'old_text': 'alpha',
          'new_text': 'ALPHA',
          'replace_all': true,
        }),
      );
      expect(replaceAll['replaced_count'], 2);
      final updated = await dataSource.getNoteById(target.id);
      expect(updated!.content, 'ALPHA beta ALPHA');
    });

    test('toggleTodo toggles by line_index and by todo_text', () async {
      final byIndex = _decodeResult(
        await handlers.toggleTodo(<String, dynamic>{
          'note_id': 'n1',
          'line_index': 1,
        }),
      );
      expect(byIndex['completed'], isTrue);

      final byText = _decodeResult(
        await handlers.toggleTodo(<String, dynamic>{
          'note_id': 'n1',
          'todo_text': '整理文档',
          'completed': false,
        }),
      );
      expect(byText['completed'], isFalse);

      final updated = await dataSource.getNoteById('n1');
      expect(updated!.content, contains('- [x] 完成 MCP 协议'));
      expect(updated.content, contains('- [ ] 整理文档'));
    });
  });

  group('custom wordTokenizer', () {
    test(
        'uses custom tokenizer in searchNotes and findRelatedNotes with fallback',
        () async {
      final tokenizerCalls = <String>[];
      final customHandlers = McpNoteHandlers(
        dataSource: dataSource,
        privacyFilterProvider: () => filter,
        wordTokenizer: (text) {
          tokenizerCalls.add(text);
          if (text.contains('__EMPTY__')) {
            return const <String>[];
          }
          if (text.contains('__THROW__')) {
            throw StateError('tokenizer failed');
          }
          if (text.contains('本地同步') ||
              (text.contains('本地优先') && text.contains('同步架构'))) {
            return const <String>['本地优先', '同步架构'];
          }
          return const <String>[];
        },
      );

      final searchJson = _decodeResult(
        await customHandlers.searchNotes(<String, dynamic>{
          'query': '本地同步',
        }),
      );
      expect(tokenizerCalls, contains('本地同步'));
      expect(searchJson['total_matched'], greaterThanOrEqualTo(1));
      final items = searchJson['items'] as List<dynamic>;
      expect((items.first as Map<String, dynamic>)['id'], 'n1');

      final relatedJson = _decodeResult(
        await customHandlers.findRelatedNotes(<String, dynamic>{
          'text': '本地同步',
        }),
      );
      final relatedItems = relatedJson['items'] as List<dynamic>;
      expect(relatedItems, isNotEmpty);
      expect((relatedItems.first as Map<String, dynamic>)['id'], 'n1');

      // Empty result and exception should gracefully fall back to default bigram logic.
      final emptyFallback = _decodeResult(
        await customHandlers.searchNotes(<String, dynamic>{
          'query': '__EMPTY__',
        }),
      );
      expect(emptyFallback['total_matched'], 0);

      final throwFallback = _decodeResult(
        await customHandlers.searchNotes(<String, dynamic>{
          'query': '__THROW__',
        }),
      );
      expect(throwFallback['total_matched'], 0);
    });
  });

  group('getNoteImage & linkNotes', () {
    test('getNoteImage returns MCP image block and enforces privacy filter',
        () async {
      dataSource.images['n1:0'] = const McpNoteImageData(
        base64Data: 'aW1hZ2U=',
        mimeType: 'image/png',
        filename: 'diagram.png',
        width: 800,
        height: 600,
        sizeBytes: 1024,
      );
      dataSource.images['n_secret:0'] = const McpNoteImageData(
        base64Data: 'c2VjcmV0',
        mimeType: 'image/png',
      );

      final ok = await handlers.getNoteImage(<String, dynamic>{
        'note_id': 'n1',
      });
      expect(ok.isError, isFalse);
      expect(ok.content.length, 2);
      expect(ok.content[0], <String, dynamic>{
        'type': 'image',
        'data': 'aW1hZ2U=',
        'mimeType': 'image/png',
      });
      expect(ok.content[1]['type'], 'text');
      expect(ok.content[1]['text'], contains('diagram.png'));

      final missingImage = await handlers.getNoteImage(<String, dynamic>{
        'note_id': 'n1',
        'attachment_index': 2,
      });
      expect(missingImage.isError, isTrue);

      final restricted = await handlers.getNoteImage(<String, dynamic>{
        'note_id': 'n_secret',
      });
      expect(restricted.isError, isTrue);

      final badIndex = await handlers.getNoteImage(<String, dynamic>{
        'note_id': 'n1',
        'attachment_index': -1,
      });
      expect(badIndex.isError, isTrue);
    });

    test('linkNotes validates IDs and blocks restricted notes', () async {
      final ok = _decodeResult(
        await handlers.linkNotes(<String, dynamic>{
          'from_note_id': 'n1',
          'to_note_id': 'n2',
        }),
      );
      expect(ok['from_note_id'], 'n1');
      expect(ok['to_note_id'], 'n2');
      expect(ok['linked'], isTrue);
      expect(dataSource.linkedPairs, <(String, String)>[('n1', 'n2')]);

      final selfLink = await handlers.linkNotes(<String, dynamic>{
        'from_note_id': 'n1',
        'to_note_id': 'n1',
      });
      expect(selfLink.isError, isTrue);

      final restricted = await handlers.linkNotes(<String, dynamic>{
        'from_note_id': 'n1',
        'to_note_id': 'n_secret',
      });
      expect(restricted.isError, isTrue);

      final missing = await handlers.linkNotes(<String, dynamic>{
        'from_note_id': 'n1',
        'to_note_id': 'missing',
      });
      expect(missing.isError, isTrue);
    });
  });
}
