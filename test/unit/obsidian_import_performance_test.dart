import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/models/obsidian_import_models.dart';
import 'package:inkpaper/services/database_service.dart';
import 'package:inkpaper/services/obsidian_import_contract.dart';
import 'package:inkpaper/services/obsidian_import_service.dart';
import 'package:inkpaper/services/obsidian_local_id.dart';
import 'package:inkpaper/services/obsidian_markdown_parser.dart';
import 'package:inkpaper/services/obsidian_source_registry_store.dart';
import 'package:inkpaper/services/obsidian_staging_reader.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '_obs_samples/obsidian_vault_samples.dart';

const _sourceId = 'perf-vault';
const _sharedImagePath = 'assets/shared.png';

final _sharedImageBytes = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGNgWOUGAAGeAPFZzf6KAAAAAElFTkSuQmCC',
);

void main() {
  for (final noteCount in const <int>[100, 1000]) {
    test(
      '真实解析与临时 SQLite：$noteCount 条记录分阶段计时',
      () async {
        sqfliteFfiInit();
        databaseFactory = databaseFactoryFfi;
        final sandbox = await Directory.systemTemp.createTemp(
          'obsidian_perf_${noteCount}_',
        );
        final vault = await SyntheticVault.create(
          prefix: 'obsidian_perf_vault_${noteCount}_',
        );
        final images = Directory(p.join(sandbox.path, 'images'));
        final db = await databaseFactoryFfi.openDatabase(
          p.join(sandbox.path, 'notes.db'),
          options: OpenDatabaseOptions(
            version: DatabaseService.schemaVersion,
            onCreate: (db, _) => DatabaseService.createSchema(db),
          ),
        );

        addTearDown(() async {
          DatabaseService.debugOverrideDatabase(null);
          await db.close();
          if (await images.exists()) {
            await images.delete(recursive: true);
          }
          if (await sandbox.exists()) {
            await sandbox.delete(recursive: true);
          }
          await vault.dispose();
        });

        await _writeSyntheticVault(vault, noteCount);

        DatabaseService.debugOverrideDatabase(db);
        final database = DatabaseService();
        final registry = SqliteObsidianSourceRegistry(
          database: database,
          now: () => DateTime(2026, 12, 7, 10),
        );
        final source = await registry.register(
          sourceId: _sourceId,
          displayName: '合成性能库',
        );
        final service = LocalObsidianImportService(
          database: database,
          registry: registry,
          parseMarkdown: const ObsidianMarkdownParserImpl().parse,
          imagesDirectoryProvider: () async => images,
          now: () => DateTime(2026, 12, 7, 10),
        );

        final firstSnapshot = await _measure(
          () => readObsidianStagingSnapshot(
            sourceId: source.sourceId,
            rootPath: vault.path,
            now: () => DateTime(2026, 12, 7, 10),
          ),
        );
        final firstPrepare = await _measure(
          () => service.prepare(
            ObsidianPrepareRequest(
              source: source,
              snapshot: firstSnapshot.value,
            ),
          ),
        );
        final firstCommit = await _measure(
          () => service.commit(ObsidianCommitRequest(plan: firstPrepare.value)),
        );

        expect(firstPrepare.value.noteCount, noteCount);
        expect(firstPrepare.value.duplicates, isEmpty);
        expect(
          firstPrepare.value.diagnostics,
          isEmpty,
          reason: firstPrepare.value.diagnostics
              .map((diagnostic) => '${diagnostic.code}: ${diagnostic.message}')
              .join('\n'),
        );
        expect(firstCommit.value.importedNotes, noteCount);
        expect(firstCommit.value.failedNotes, 0);
        expect(firstCommit.value.missingImages, 0);
        expect(
          await registry.bindingsForSource(source.sourceId),
          hasLength(noteCount),
        );
        expect(await _noteCount(db), noteCount);
        expect(
          images.listSync().whereType<File>().toList(growable: false),
          hasLength(1),
          reason: '同一字节的共享图片只能落一份',
        );

        final firstNoteId = _localId(_notePath(0));
        final firstNote = (await database.getNoteById(firstNoteId))!;
        expect(firstNote.content, contains('合成长文段落 000000-47'));
        expect(firstNote.relations, hasLength(2));
        expect(
          firstNote.relations.map((relation) => relation['type']),
          everyElement('REFERENCE'),
        );

        final reimportSnapshot = await _measure(
          () => readObsidianStagingSnapshot(
            sourceId: source.sourceId,
            rootPath: vault.path,
            now: () => DateTime(2026, 12, 7, 10, 1),
          ),
        );
        final reimportPrepare = await _measure(
          () => service.prepare(
            ObsidianPrepareRequest(
              source: source,
              snapshot: reimportSnapshot.value,
            ),
          ),
        );
        final reimportCommit = await _measure(
          () => service
              .commit(ObsidianCommitRequest(plan: reimportPrepare.value)),
        );

        expect(reimportPrepare.value.pendingNoteCount, 0);
        expect(reimportPrepare.value.duplicates, hasLength(noteCount));
        expect(reimportCommit.value.importedNotes, 0);
        expect(reimportCommit.value.skippedDuplicates, noteCount);
        expect(reimportCommit.value.failedNotes, 0);
        expect(
          await registry.bindingsForSource(source.sourceId),
          hasLength(noteCount),
        );
        expect(await _noteCount(db), noteCount);
        expect(
          images.listSync().whereType<File>().toList(growable: false),
          hasLength(1),
        );

        stdout.writeln(
          'OBS-PERF-2 notes=$noteCount '
          'snapshot=${_milliseconds(firstSnapshot.elapsedMicroseconds)}ms '
          'prepare=${_milliseconds(firstPrepare.elapsedMicroseconds)}ms '
          'commit=${_milliseconds(firstCommit.elapsedMicroseconds)}ms '
          'reimportSnapshot='
          '${_milliseconds(reimportSnapshot.elapsedMicroseconds)}ms '
          'reimportPrepare='
          '${_milliseconds(reimportPrepare.elapsedMicroseconds)}ms '
          'reimportCommit='
          '${_milliseconds(reimportCommit.elapsedMicroseconds)}ms',
        );
      },
      timeout: const Timeout(Duration(minutes: 12)),
    );
  }
}

Future<void> _writeSyntheticVault(SyntheticVault vault, int noteCount) async {
  await vault.writeBinary(_sharedImagePath, bytes: _sharedImageBytes);
  for (var start = 0; start < noteCount; start += 50) {
    final end = (start + 50).clamp(0, noteCount);
    await Future.wait(<Future<void>>[
      for (var index = start; index < end; index++)
        vault.writeMarkdown(_notePath(index), _noteMarkdown(index, noteCount)),
    ]);
  }
}

String _noteMarkdown(int index, int noteCount) {
  final buffer = StringBuffer()
    ..writeln('# 性能样本 $index')
    ..writeln()
    ..writeln('共享图片：![[$_sharedImagePath]]');

  // 少量同一批内的双链用于覆盖真实解析与事务内关系落库。链接目标固定为
  // 相邻两条，不形成全量互链，避免人为制造二次复杂度。
  if (index == 0 && noteCount > 2) {
    buffer
      ..writeln(
        '同批关系：[[${_noteStem(index + 1)}|相邻一]] '
        '与 [[${_noteStem(index + 2)}|相邻二]]',
      )
      ..writeln();
  }

  // 每个规模留一篇约十余 KB 的长文，覆盖文本块和多个段落。
  if (index == 0) {
    for (var paragraph = 0; paragraph < 48; paragraph++) {
      buffer.writeln(
        '合成长文段落 ${index.toString().padLeft(6, '0')}-$paragraph：'
        '这是用于性能回归的确定性文本，包含中文标点、数字 0123456789 '
        '以及不会触发额外解析分支的普通正文。',
      );
    }
  }

  return buffer.toString();
}

String _noteStem(int index) => p.basenameWithoutExtension(_notePath(index));

String _notePath(int index) =>
    'notes/note-${index.toString().padLeft(4, '0')}.md';

String _localId(String path) {
  return ObsidianLocalIdScheme.resolve(
    ObsidianNoteIdentity(
      sourceId: _sourceId,
      relativePath: ObsidianRelativePath.fromScannedPath(path),
    ),
  );
}

Future<int> _noteCount(Database db) async {
  final rows = await db.rawQuery('SELECT COUNT(*) AS count FROM notes');
  return rows.single['count']! as int;
}

Future<_Measurement<T>> _measure<T>(Future<T> Function() action) async {
  final stopwatch = Stopwatch()..start();
  final value = await action();
  stopwatch.stop();
  return _Measurement<T>(
    value: value,
    elapsedMicroseconds: stopwatch.elapsedMicroseconds,
  );
}

String _milliseconds(int microseconds) =>
    (microseconds / Duration.microsecondsPerMillisecond).toStringAsFixed(1);

class _Measurement<T> {
  const _Measurement({required this.value, required this.elapsedMicroseconds});

  final T value;
  final int elapsedMicroseconds;
}
