import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/models/insight_lens.dart';
import 'package:inkpaper/models/note_model.dart';
import 'package:inkpaper/services/ai_insight_service.dart';
import 'package:inkpaper/services/insight_history_service.dart';
import 'package:inkpaper/services/mcp/mcp_insight_handler.dart';
import 'package:inkpaper/services/mcp/mcp_privacy_filter.dart';
import 'package:inkpaper/services/mcp/mcp_protocol.dart';

class _FakeInsightDataSource implements McpInsightDataSource {
  _FakeInsightDataSource({
    required this.lenses,
    required this.notes,
    this.themeNoteIds = const <String, Set<String>>{},
    List<InsightReportEntry>? history,
  }) : _history = List<InsightReportEntry>.from(
          history ?? const <InsightReportEntry>[],
        );

  final List<InsightLens> lenses;
  final List<Note> notes;
  final Map<String, Set<String>> themeNoteIds;
  final List<InsightReportEntry> _history;
  int _nextId = 1;

  @override
  Future<List<InsightLens>> listLenses() async =>
      List<InsightLens>.from(lenses);

  @override
  Future<List<Note>> listAllNotes() async => List<Note>.from(notes);

  @override
  Future<Set<String>?> getThemeNoteIds(String themeId) async =>
      themeNoteIds[themeId];

  @override
  Future<List<InsightReportEntry>> listHistory({
    String? lensId,
    int limit = 10,
  }) async {
    final filtered = _history.where((entry) {
      if (lensId != null && entry.lensId != lensId) {
        return false;
      }
      return true;
    }).toList()
      ..sort((a, b) {
        final byTime = b.createdAt.compareTo(a.createdAt);
        if (byTime != 0) {
          return byTime;
        }
        return b.id.compareTo(a.id);
      });
    return filtered.take(limit).toList();
  }

  @override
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
  }) async {
    final id = _nextId++;
    _history.add(
      InsightReportEntry(
        id: id,
        lensId: lensId,
        lensName: lensName,
        scopeLabel: scopeLabel,
        noteCount: noteCount,
        content: content,
        title: title,
        summary: summary,
        reasoning: reasoning,
        sourceIds: sourceIds,
        createdAt: DateTime(2026, 12, 31, 10, id),
      ),
    );
    return id;
  }
}

Map<String, dynamic> _decodeJson(McpToolResult result) {
  expect(result.isError, isFalse);
  return jsonDecode(result.content.first['text'] as String)
      as Map<String, dynamic>;
}

void main() {
  late InsightLens customLens;
  late List<Note> sampleNotes;
  late _FakeInsightDataSource dataSource;
  late McpInsightHandler handler;

  setUp(() {
    customLens = const InsightLens(
      id: 'custom_decision',
      name: '决策复盘',
      description: '检查重大选择的前提与结果。',
      prompt: '自定义决策复盘提示词',
      icon: InsightLensIcon.custom,
      author: '我',
    );

    sampleNotes = <Note>[
      Note(
        id: 'n-old',
        content: '早期一条普通笔记，密钥 sk-1234567890abcdef1234567890。',
        createdAt: DateTime(2026, 10, 1, 9),
        updatedAt: DateTime(2026, 10, 1, 9),
        tags: <String>['工作/项目A'],
      ),
      Note(
        id: 'n-new',
        content: '最新一条思考记录，非常长' * 30,
        createdAt: DateTime(2026, 12, 20, 18),
        updatedAt: DateTime(2026, 12, 20, 18),
        tags: <String>['思考'],
      ),
      Note(
        id: 'n-weread',
        content: '微信读书摘录内容',
        createdAt: DateTime(2026, 12, 25, 12),
        updatedAt: DateTime(2026, 12, 25, 12),
        tags: <String>['微信读书'],
      ),
      Note(
        id: 'n-private',
        content: '私密日记，不应该出现在洞察语料里',
        createdAt: DateTime(2026, 12, 28, 22),
        updatedAt: DateTime(2026, 12, 28, 22),
        tags: <String>['私密/财务'],
      ),
    ];

    dataSource = _FakeInsightDataSource(
      lenses: <InsightLens>[...builtInInsightLenses, customLens],
      notes: sampleNotes,
      themeNoteIds: <String, Set<String>>{
        'theme-1': <String>{'n-new', 'n-private'},
      },
    );

    handler = McpInsightHandler(
      dataSource: dataSource,
      privacyFilterProvider: () => McpPrivacyFilter.custom(
        excludedTags: <String>['私密'],
      ),
    );
  });

  group('listInsightLenses', () {
    test('returns 6 built-in lenses plus custom lenses', () async {
      final result = await handler.listInsightLenses(const <String, dynamic>{});
      final decoded =
          jsonDecode(result.content.first['text'] as String) as List<dynamic>;

      expect(decoded, hasLength(7));
      final ids = decoded
          .cast<Map<String, dynamic>>()
          .map((item) => item['id'] as String)
          .toList();
      expect(
        ids,
        containsAll(<String>[
          'default',
          'values',
          'inversion',
          'second_order',
          'cbt',
          'mbti',
          'custom_decision',
        ]),
      );

      final custom = decoded
          .cast<Map<String, dynamic>>()
          .firstWhere((item) => item['id'] == 'custom_decision');
      expect(custom['built_in'], isFalse);
      expect(custom['author'], '我');
    });
  });

  group('prepareInsightContext', () {
    test(
        'sorts desc, aligns source_ids, masks secrets, excludes WeRead & private',
        () async {
      final result = await handler.prepareInsightContext(<String, dynamic>{
        'lens_id': 'inversion',
        'max_chars_per_note': 100,
      });
      final payload = _decodeJson(result);

      final lens = payload['lens'] as Map<String, dynamic>;
      final metadata = payload['metadata'] as Map<String, dynamic>;
      expect(lens['id'], 'inversion');
      expect(payload['system_rules'], AiInsightService.systemPrompt);
      expect(
        payload['lens_prompt'],
        builtInInsightLenses
            .firstWhere((lens) => lens.id == 'inversion')
            .prompt,
      );
      expect(payload['source_ids'], <String>['n-new', 'n-old']);
      expect(metadata['included_count'], 2);
      expect(metadata['total_candidates'], 2);
      expect(metadata['truncated'], isFalse);
      expect(metadata['time_range'], '2026-10-01 ~ 2026-12-20');

      final markdown = payload['numbered_notes_markdown'] as String;
      expect(markdown, contains('[1] 2026-12-20 #思考\n'));
      expect(markdown, contains('…（已截断）'));
      expect(markdown, contains('[2] 2026-10-01 #工作/项目A\n'));
      expect(markdown, contains('[REDACTED]'));
      expect(markdown, isNot(contains('sk-1234567890abcdef1234567890')));
      expect(markdown, isNot(contains('微信读书摘录内容')));
      expect(markdown, isNot(contains('私密日记')));
    });

    test(
        'supports theme_id linkage, tag prefix, date range, and exclude_weread=false',
        () async {
      final themeResult = await handler.prepareInsightContext(<String, dynamic>{
        'lens_id': 'default',
        'scope': <String, dynamic>{'theme_id': 'theme-1'},
      });
      final themePayload = _decodeJson(themeResult);
      // n-private is filtered out by privacy filter even though it is in theme-1.
      expect(themePayload['source_ids'], <String>['n-new']);

      final tagResult = await handler.prepareInsightContext(<String, dynamic>{
        'lens_id': 'default',
        'scope': <String, dynamic>{
          'tags': <String>['工作'],
          'date_from': '2026-10-01',
          'date_to': '2026-10-01',
        },
      });
      final tagPayload = _decodeJson(tagResult);
      expect(tagPayload['source_ids'], <String>['n-old']);

      final withWeReadResult =
          await handler.prepareInsightContext(<String, dynamic>{
        'lens_id': 'default',
        'scope': <String, dynamic>{'exclude_weread': false},
      });
      final withWeReadPayload = _decodeJson(withWeReadResult);
      expect(
        withWeReadPayload['source_ids'],
        <String>['n-weread', 'n-new', 'n-old'],
      );
    });

    test('marks metadata.truncated when candidates exceed max_notes', () async {
      final result = await handler.prepareInsightContext(<String, dynamic>{
        'lens_id': 'default',
        'max_notes': 1,
      });
      final payload = _decodeJson(result);
      final metadata = payload['metadata'] as Map<String, dynamic>;
      expect(payload['source_ids'], <String>['n-new']);
      expect(metadata['included_count'], 1);
      expect(metadata['total_candidates'], 2);
      expect(metadata['truncated'], isTrue);
    });

    test('throws notFound when lens_id does not exist', () async {
      expect(
        () => handler.prepareInsightContext(const <String, dynamic>{
          'lens_id': 'missing_lens',
        }),
        throwsA(
          isA<McpException>().having(
            (e) => e.code,
            'code',
            McpErrorCodes.notFound,
          ),
        ),
      );
    });
  });

  group('history & save roundtrip', () {
    test('saveInsightReport persists and listInsightHistory reads it back',
        () async {
      final saveResult = await handler.saveInsightReport(<String, dynamic>{
        'lens_id': 'inversion',
        'title': '靠工具整理拖延交付',
        'summary': '关键发现包含密钥 sk-abcdefabcdefabcdef123456',
        'content': '报告正文 [1] 与 [2]，不含密钥泄露风险。',
        'source_ids': <String>['n-new', 'n-old'],
      });
      final saved = _decodeJson(saveResult);
      expect(saved['status'], 'saved');
      expect(saved['report_id'], 1);
      expect(saved['lens_name'], '逆向思考');
      expect(saved['note_count'], 2);

      final summaryList = await handler.listInsightHistory(
        const <String, dynamic>{'lens_id': 'inversion'},
      );
      final summaryPayload = _decodeJson(summaryList);
      expect(summaryPayload['count'], 1);
      final summaryItem = (summaryPayload['items'] as List<dynamic>).first
          as Map<String, dynamic>;
      expect(summaryItem['title'], '靠工具整理拖延交付');
      expect(summaryItem['summary'], contains('[REDACTED]'));
      expect(summaryItem['scope_label'], 'MCP 外部洞察');
      expect(summaryItem.containsKey('content'), isFalse);

      final fullList = await handler.listInsightHistory(
        const <String, dynamic>{'include_content': true},
      );
      final fullPayload = _decodeJson(fullList);
      final fullItem =
          (fullPayload['items'] as List<dynamic>).first as Map<String, dynamic>;
      expect(fullItem['content'], contains('[1] 与 [2]'));
      expect(fullItem['source_ids'], <String>['n-new', 'n-old']);
    });

    test('saveInsightReport rejects missing lens_id or content', () async {
      expect(
        () => handler.saveInsightReport(const <String, dynamic>{
          'lens_id': 'default',
          'content': '   ',
        }),
        throwsA(
          isA<McpException>().having(
            (e) => e.code,
            'code',
            McpErrorCodes.invalidParams,
          ),
        ),
      );
    });
  });
}
