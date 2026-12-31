import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/models/cognitive_map_models.dart';
import 'package:inkpaper/models/note_model.dart';
import 'package:inkpaper/services/mcp/mcp_cognitive_map_handler.dart';
import 'package:inkpaper/services/mcp/mcp_privacy_filter.dart';
import 'package:inkpaper/services/mcp/mcp_protocol.dart';

class _FakeCognitiveMapDataSource implements McpCognitiveMapDataSource {
  _FakeCognitiveMapDataSource({
    required this.notes,
    this.mapData,
  });

  final CognitiveMapData? mapData;
  final List<Note> notes;
  bool? lastRebuildIfMissing;

  @override
  Future<CognitiveMapData?> loadMapData({bool rebuildIfMissing = true}) async {
    lastRebuildIfMissing = rebuildIfMissing;
    return mapData;
  }

  @override
  Future<Map<String, Note>> loadNotesByIds(Iterable<String> ids) async {
    final idSet = ids.toSet();
    return <String, Note>{
      for (final note in notes)
        if (idSet.contains(note.id)) note.id: note,
    };
  }

  @override
  Future<List<Note>> listAllNotes() async => List<Note>.unmodifiable(notes);
}

Note _note(
  String id,
  String content,
  DateTime createdAt, {
  List<String> tags = const <String>[],
  String rowStatus = 'NORMAL',
  DateTime? deletedAt,
}) {
  return Note(
    id: id,
    content: content,
    createdAt: createdAt,
    updatedAt: createdAt,
    tags: tags,
    rowStatus: rowStatus,
    deletedAt: deletedAt,
  );
}

Map<String, dynamic> _decodeResult(McpToolResult result) {
  expect(result.isError, isFalse);
  final text = result.content.first['text'] as String;
  return jsonDecode(text) as Map<String, dynamic>;
}

void main() {
  late List<Note> notes;
  late CognitiveMapData mapData;
  late _FakeCognitiveMapDataSource dataSource;
  late McpCognitiveMapHandler handler;

  setUp(() {
    notes = <Note>[
      _note(
        'n1',
        '本地优先同步架构与 SQLite WAL 设计',
        DateTime(2026, 10, 12, 10),
        tags: const <String>['工作/架构'],
      ),
      _note(
        'n2',
        'WebDAV 增量同步冲突解决策略',
        DateTime(2026, 11, 5, 9),
        tags: const <String>['工作/同步'],
      ),
      _note(
        'n3',
        'MCP 工具调用协议草案 sk-1234567890abcdefghij',
        DateTime(2026, 12, 20, 14),
        tags: const <String>['工作/架构'],
      ),
      _note(
        'n4',
        '私密想法 #私密 不应该被暴露',
        DateTime(2026, 12, 21, 15),
        tags: const <String>['私密'],
      ),
      _note(
        'n5',
        '阅读摘录：系统思维入门',
        DateTime(2026, 10, 18, 20),
        tags: const <String>['阅读'],
      ),
      _note(
        'n6',
        '阅读笔记：复杂适应系统',
        DateTime(2026, 12, 1, 21),
        tags: const <String>['阅读'],
      ),
      _note(
        'n7',
        '每日晨跑与拉伸记录',
        DateTime(2026, 11, 2, 7),
        tags: const <String>['健康'],
      ),
      _note(
        'n8',
        '咖啡冲煮水温实验',
        DateTime(2026, 12, 10, 8),
        tags: const <String>['生活'],
      ),
      _note(
        'n9',
        '临时灵感碎片：写一篇关于工具设计的文章',
        DateTime(2026, 11, 15, 12),
        tags: const <String>['随想'],
      ),
      _note(
        'n10',
        '孤立想法二：周末去爬山',
        DateTime(2026, 12, 25, 18),
        tags: const <String>['生活'],
      ),
      _note(
        'n11',
        '私密孤立笔记 #私密/日记',
        DateTime(2026, 12, 26, 22),
      ),
      _note(
        'n12',
        '已归档的旧记录',
        DateTime(2026, 10, 1, 9),
        rowStatus: 'ARCHIVED',
      ),
      _note(
        'n13',
        '只有私密笔记的主题点 #私密',
        DateTime(2026, 12, 2, 9),
        tags: const <String>['私密'],
      ),
    ];

    mapData = CognitiveMapData(
      themes: const <CognitiveMapTheme>[
        CognitiveMapTheme(
          id: 't-arch',
          title: '本地优先架构 sk-abcdefghijklmnopqrst',
          keywords: <String>['SQLite', 'WebDAV', 'sk-123456789012345678'],
          representativeNoteIds: <String>['n1', 'n4', 'n3'],
          x: 0.1,
          y: 0.1,
        ),
        CognitiveMapTheme(
          id: 't-read',
          title: '系统思维与阅读',
          keywords: <String>['系统', '阅读'],
          representativeNoteIds: <String>['n5', 'n6'],
          x: 0.2,
          y: 0.15,
        ),
        CognitiveMapTheme(
          id: 't-health',
          title: '健康习惯',
          keywords: <String>['晨跑'],
          representativeNoteIds: <String>['n7'],
          x: 0.4,
          y: 0.2,
        ),
        CognitiveMapTheme(
          id: 't-life',
          title: '生活方式',
          keywords: <String>['咖啡'],
          representativeNoteIds: <String>['n8'],
          x: 0.85,
          y: 0.85,
        ),
        CognitiveMapTheme(
          id: 't-secret',
          title: '纯私密主题',
          keywords: <String>['秘密'],
          representativeNoteIds: <String>['n13'],
          x: 0.12,
          y: 0.12,
        ),
      ],
      points: const <CognitiveMapPoint>[
        CognitiveMapPoint(
          noteId: 'n1',
          themeId: 't-arch',
          monthKey: '2026-10',
          tags: <String>['工作/架构'],
          x: 0.1,
          y: 0.1,
        ),
        CognitiveMapPoint(
          noteId: 'n2',
          themeId: 't-arch',
          monthKey: '2026-11',
          tags: <String>['工作/同步'],
          x: 0.11,
          y: 0.1,
        ),
        CognitiveMapPoint(
          noteId: 'n3',
          themeId: 't-arch',
          monthKey: '2026-12',
          tags: <String>['工作/架构'],
          x: 0.12,
          y: 0.11,
        ),
        CognitiveMapPoint(
          noteId: 'n4',
          themeId: 't-arch',
          monthKey: '2026-12',
          tags: <String>['私密'],
          x: 0.1,
          y: 0.12,
        ),
        CognitiveMapPoint(
          noteId: 'n5',
          themeId: 't-read',
          monthKey: '2026-10',
          tags: <String>['阅读'],
          x: 0.2,
          y: 0.15,
        ),
        CognitiveMapPoint(
          noteId: 'n6',
          themeId: 't-read',
          monthKey: '2026-12',
          tags: <String>['阅读'],
          x: 0.22,
          y: 0.16,
        ),
        CognitiveMapPoint(
          noteId: 'n7',
          themeId: 't-health',
          monthKey: '2026-11',
          tags: <String>['健康'],
          x: 0.4,
          y: 0.2,
        ),
        CognitiveMapPoint(
          noteId: 'n8',
          themeId: 't-life',
          monthKey: '2026-12',
          tags: <String>['生活'],
          x: 0.85,
          y: 0.85,
        ),
        CognitiveMapPoint(
          noteId: 'n9',
          monthKey: '2026-11',
          tags: <String>['随想'],
          x: 0.5,
          y: 0.5,
        ),
        CognitiveMapPoint(
          noteId: 'n10',
          monthKey: '2026-12',
          tags: <String>['生活'],
          x: 0.6,
          y: 0.6,
        ),
        CognitiveMapPoint(
          noteId: 'n11',
          monthKey: '2026-12',
          tags: <String>['私密/日记'],
          x: 0.65,
          y: 0.65,
        ),
        CognitiveMapPoint(
          noteId: 'n12',
          monthKey: '2026-10',
          x: 0.7,
          y: 0.7,
        ),
        CognitiveMapPoint(
          noteId: 'n13',
          themeId: 't-secret',
          monthKey: '2026-12',
          tags: <String>['私密'],
          x: 0.12,
          y: 0.12,
        ),
      ],
    );

    dataSource = _FakeCognitiveMapDataSource(mapData: mapData, notes: notes);
    handler = McpCognitiveMapHandler(
      dataSource: dataSource,
      privacyFilterProvider: () => McpPrivacyFilter.custom(
        excludedTags: const <String>['私密'],
      ),
    );
  });

  group('getCognitiveMap', () {
    test('returns empty status when snapshot is missing', () async {
      final emptyHandler = McpCognitiveMapHandler(
        dataSource: _FakeCognitiveMapDataSource(notes: notes),
        privacyFilterProvider: () => McpPrivacyFilter.custom(
          excludedTags: const <String>['私密'],
        ),
      );

      final result = await emptyHandler.getCognitiveMap(<String, dynamic>{});
      final payload = _decodeResult(result);

      expect(payload['status'], 'empty');
      expect(payload['total_notes'], 0);
      expect(payload['themes'], isEmpty);
    });

    test('filters private notes, masks secrets, computes stats and neighbors',
        () async {
      final result = await handler.getCognitiveMap(<String, dynamic>{
        'rebuild_if_missing': false,
      });
      final payload = _decodeResult(result);

      expect(dataSource.lastRebuildIfMissing, isFalse);
      expect(payload['status'], 'ok');
      // Visible: n1, n2, n3, n5, n6, n7, n8 (grouped=7) + n9, n10 (ungrouped=2)
      expect(payload['total_notes'], 9);
      expect(payload['grouped_notes'], 7);
      expect(payload['ungrouped_notes'], 2);

      final themes = List<Map<String, dynamic>>.from(
        payload['themes'] as List<dynamic>,
      );
      // t-secret should be completely removed
      expect(themes.any((t) => t['id'] == 't-secret'), isFalse);
      expect(themes.length, 4);

      // Sorted by note_count descending: t-arch (3), t-read (2), t-health/t-life (1)
      expect(themes[0]['id'], 't-arch');
      expect(themes[0]['note_count'], 3);
      expect(themes[0]['title'], '本地优先架构 [REDACTED]');
      expect(themes[0]['keywords'], <String>['SQLite', 'WebDAV', '[REDACTED]']);
      // n4 (#私密) must be stripped from representative_note_ids
      expect(themes[0]['representative_note_ids'], <String>['n1', 'n3']);
      expect(themes[0]['month_distribution'], <String, int>{
        '2026-10': 1,
        '2026-11': 1,
        '2026-12': 1,
      });
      // Nearest neighbors to t-arch (0.1, 0.1): t-read, t-health, t-life
      expect(
        themes[0]['neighbor_theme_ids'],
        <String>['t-read', 't-health', 't-life'],
      );
    });

    test('filters points by month_from, month_to, and hierarchical tag prefix',
        () async {
      final byMonth = _decodeResult(
        await handler.getCognitiveMap(<String, dynamic>{
          'month_from': '2026-11',
          'month_to': '2026-11',
        }),
      );
      // Nov visible: n2 (t-arch), n7 (t-health), n9 (ungrouped)
      expect(byMonth['total_notes'], 3);
      expect(byMonth['grouped_notes'], 2);
      expect(byMonth['ungrouped_notes'], 1);

      final byTag = _decodeResult(
        await handler.getCognitiveMap(<String, dynamic>{
          'tag': '#工作',
        }),
      );
      // 工作/* matches n1, n2, n3 (all in t-arch)
      expect(byTag['total_notes'], 3);
      expect(byTag['grouped_notes'], 3);
      expect(byTag['ungrouped_notes'], 0);
      final themes = List<Map<String, dynamic>>.from(
        byTag['themes'] as List<dynamic>,
      );
      expect(themes.length, 1);
      expect(themes[0]['id'], 't-arch');
      expect(themes[0]['neighbor_theme_ids'], isEmpty);
    });
  });

  group('getCognitiveThemeNotes', () {
    test('returns theme notes sorted newest first without private notes',
        () async {
      final payload = _decodeResult(
        await handler.getCognitiveThemeNotes(<String, dynamic>{
          'theme_id': 't-arch',
        }),
      );

      final theme = payload['theme'] as Map<String, dynamic>;
      expect(theme['id'], 't-arch');
      expect(theme['title'], '本地优先架构 [REDACTED]');
      expect(theme['is_ungrouped'], isFalse);

      expect(payload['total_matched'], 3);
      expect(payload['next_cursor'], isNull);

      final items = List<Map<String, dynamic>>.from(
        payload['items'] as List<dynamic>,
      );
      expect(items.map((item) => item['id']).toList(), <String>[
        'n3',
        'n2',
        'n1',
      ]);
      expect(items[0]['is_representative'], isTrue);
      expect(items[0]['snippet'], contains('[REDACTED]'));
      expect(items[1]['is_representative'], isFalse);
      expect(items[2]['is_representative'], isTrue);
    });

    test('supports month filter and cursor pagination', () async {
      final firstPage = _decodeResult(
        await handler.getCognitiveThemeNotes(<String, dynamic>{
          'theme_id': 't-arch',
          'limit': 2,
        }),
      );
      expect(firstPage['total_matched'], 3);
      expect(firstPage['next_cursor'], isNotNull);
      final firstItems = List<Map<String, dynamic>>.from(
        firstPage['items'] as List<dynamic>,
      );
      expect(firstItems.map((i) => i['id']).toList(), <String>['n3', 'n2']);

      final secondPage = _decodeResult(
        await handler.getCognitiveThemeNotes(<String, dynamic>{
          'theme_id': 't-arch',
          'limit': 2,
          'cursor': firstPage['next_cursor'],
        }),
      );
      expect(secondPage['total_matched'], 3);
      expect(secondPage['next_cursor'], isNull);
      final secondItems = List<Map<String, dynamic>>.from(
        secondPage['items'] as List<dynamic>,
      );
      expect(secondItems.map((i) => i['id']).toList(), <String>['n1']);

      final monthFiltered = _decodeResult(
        await handler.getCognitiveThemeNotes(<String, dynamic>{
          'theme_id': 't-arch',
          'month': '2026-11',
        }),
      );
      expect(monthFiltered['total_matched'], 1);
      final monthItems = List<Map<String, dynamic>>.from(
        monthFiltered['items'] as List<dynamic>,
      );
      expect(monthItems.single['id'], 'n2');
    });

    test('supports __ungrouped__ pool and excludes private/archived notes',
        () async {
      final payload = _decodeResult(
        await handler.getCognitiveThemeNotes(<String, dynamic>{
          'theme_id': ungroupedThemeId,
        }),
      );

      final theme = payload['theme'] as Map<String, dynamic>;
      expect(theme['id'], ungroupedThemeId);
      expect(theme['is_ungrouped'], isTrue);

      // Visible ungrouped: n10 (2026-12-25), n9 (2026-11-15)
      // Excluded: n11 (#私密/日记), n12 (ARCHIVED)
      expect(payload['total_matched'], 2);
      final items = List<Map<String, dynamic>>.from(
        payload['items'] as List<dynamic>,
      );
      expect(items.map((item) => item['id']).toList(), <String>['n10', 'n9']);
    });

    test('throws McpException(notFound) for unknown theme_id', () async {
      expect(
        () => handler.getCognitiveThemeNotes(<String, dynamic>{
          'theme_id': 'missing-theme',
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
}
