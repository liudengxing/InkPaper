import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/models/mcp_config.dart';
import 'package:inkpaper/models/note_model.dart';
import 'package:inkpaper/services/mcp/mcp_privacy_filter.dart';

Note _buildNote({
  required String id,
  String content = 'normal note',
  List<String> tags = const <String>[],
  String rowStatus = 'NORMAL',
  DateTime? deletedAt,
}) {
  final now = DateTime(2026, 12, 31, 12);
  return Note(
    id: id,
    content: content,
    createdAt: now,
    updatedAt: now,
    tags: tags,
    rowStatus: rowStatus,
    deletedAt: deletedAt,
  );
}

void main() {
  group('McpPrivacyFilter.isNoteAllowed', () {
    final filter = McpPrivacyFilter(
      const McpConfig(excludedTags: <String>['#私密', 'Secret']),
    );

    test('filters soft-deleted notes', () {
      final deleted = _buildNote(id: 'n1', deletedAt: DateTime(2026, 12, 30));
      expect(filter.isNoteAllowed(deleted), isFalse);
      expect(filter.isNoteAllowed(deleted, includeArchived: true), isFalse);
    });

    test('filters archived notes unless includeArchived is true', () {
      final archived = _buildNote(id: 'n2', rowStatus: 'ARCHIVED');
      expect(filter.isNoteAllowed(archived), isFalse);
      expect(filter.isNoteAllowed(archived, includeArchived: true), isTrue);
    });

    test('filters excluded tags with hierarchy, hash prefix, and case folding',
        () {
      expect(
        filter.isNoteAllowed(_buildNote(id: 'n3', tags: <String>['私密'])),
        isFalse,
      );
      expect(
        filter.isNoteAllowed(_buildNote(id: 'n4', tags: <String>['私密/日记'])),
        isFalse,
      );
      expect(
        filter
            .isNoteAllowed(_buildNote(id: 'n5', tags: <String>['#secret/ops'])),
        isFalse,
      );
      expect(
        filter.isNoteAllowed(_buildNote(id: 'n6', content: 'body #私密/想法')),
        isFalse,
      );
      expect(
        filter.isNoteAllowed(_buildNote(id: 'n7', tags: <String>['私密笔记'])),
        isTrue,
      );
    });

    test('filters WeRead notes only when excludeWeRead is true', () {
      final zhWeRead = _buildNote(id: 'n8', tags: <String>['微信读书/历史']);
      final enWeRead = _buildNote(id: 'n9', tags: <String>['WeRead/Fiction']);

      expect(filter.isNoteAllowed(zhWeRead), isTrue);
      expect(filter.isNoteAllowed(enWeRead), isTrue);

      expect(filter.isNoteAllowed(zhWeRead, excludeWeRead: true), isFalse);
      expect(filter.isNoteAllowed(enWeRead, excludeWeRead: true), isFalse);
    });

    test('filterNotes preserves order of allowed notes', () {
      final notes = <Note>[
        _buildNote(id: 'keep-1', tags: <String>['工作']),
        _buildNote(id: 'drop-secret', tags: <String>['私密/随想']),
        _buildNote(id: 'drop-archived', rowStatus: 'ARCHIVED'),
        _buildNote(id: 'drop-weread', tags: <String>['微信读书']),
        _buildNote(id: 'keep-2', tags: <String>['思考']),
      ];

      final allowed = filter.filterNotes(notes, excludeWeRead: true);
      expect(allowed.map((n) => n.id).toList(), <String>['keep-1', 'keep-2']);
    });

    test(
        'supports includedTags whitelist with hierarchy, hash prefix, and case folding',
        () {
      final whitelistFilter = McpPrivacyFilter(
        const McpConfig(
          excludedTags: <String>[],
          includedTags: <String>['#工作', 'Public'],
        ),
      );

      expect(
        whitelistFilter
            .isNoteAllowed(_buildNote(id: 'w1', tags: <String>['工作'])),
        isTrue,
      );
      expect(
        whitelistFilter
            .isNoteAllowed(_buildNote(id: 'w2', tags: <String>['工作/项目A'])),
        isTrue,
      );
      expect(
        whitelistFilter.isNoteAllowed(
          _buildNote(id: 'w3', tags: <String>['#public/note']),
        ),
        isTrue,
      );
      expect(
        whitelistFilter
            .isNoteAllowed(_buildNote(id: 'w4', content: '正文包含 #工作/子标签')),
        isTrue,
      );
      expect(
        whitelistFilter
            .isNoteAllowed(_buildNote(id: 'w5', tags: <String>['生活'])),
        isFalse,
      );
      expect(
        whitelistFilter
            .isNoteAllowed(_buildNote(id: 'w6', tags: <String>['工作日记'])),
        isFalse,
      );
      expect(
        whitelistFilter.isNoteAllowed(_buildNote(id: 'w7')),
        isFalse,
      );
    });

    test('excludedTags takes precedence over includedTags whitelist', () {
      final combinedFilter = McpPrivacyFilter(
        const McpConfig(
          includedTags: <String>['工作'],
          excludedTags: <String>['工作/保密', '私密'],
        ),
      );

      expect(
        combinedFilter
            .isNoteAllowed(_buildNote(id: 'c1', tags: <String>['工作/项目'])),
        isTrue,
      );
      expect(
        combinedFilter
            .isNoteAllowed(_buildNote(id: 'c2', tags: <String>['工作/保密'])),
        isFalse,
      );
      expect(
        combinedFilter.isNoteAllowed(
          _buildNote(id: 'c3', tags: <String>['工作', '私密']),
        ),
        isFalse,
      );
      expect(
        combinedFilter
            .isNoteAllowed(_buildNote(id: 'c4', tags: <String>['思考'])),
        isFalse,
      );
    });
  });

  group('McpPrivacyFilter.maskText', () {
    test('redacts common secrets when enabled', () {
      final filter = McpPrivacyFilter.custom(excludedTags: const <String>[]);
      const raw = 'openai=sk-1234567890abcdef1234 '
          'github=ghp_1234567890abcdefghij1234 '
          'auth="Bearer eyJhbGciOiJIUzI1NiJ9.abcdef123456" '
          'gemini=AIzaSyA1234567890_abcdefg-1234';

      final masked = filter.maskText(raw);

      expect(masked, isNot(contains('sk-1234567890abcdef1234')));
      expect(masked, isNot(contains('ghp_1234567890abcdefghij1234')));
      expect(masked, isNot(contains('eyJhbGciOiJIUzI1NiJ9.abcdef123456')));
      expect(masked, isNot(contains('AIzaSyA1234567890_abcdefg-1234')));
      expect(RegExp(r'\[REDACTED\]').allMatches(masked).length, 4);
    });

    test('leaves text unchanged when masking is disabled', () {
      final filter = McpPrivacyFilter.custom(
        excludedTags: const <String>[],
        maskSensitiveData: false,
      );
      const raw = 'token=sk-1234567890abcdef1234';
      expect(filter.maskText(raw), raw);
    });
  });
}
