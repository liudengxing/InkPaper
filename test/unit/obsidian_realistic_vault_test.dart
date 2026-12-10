// OBS-R2: deterministic synthetic-vault regression for the real Obsidian
// parser, SQLite persistence service, source registry, and attachment writer.
//
// The vault is recreated under the system temporary directory for every test
// that needs it. No external generator, optional skip, real vault, or persistent
// report path is involved.

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/models/obsidian_import_models.dart';
import 'package:inkpaper/services/database_service.dart';
import 'package:inkpaper/services/obsidian_import_contract.dart';
import 'package:inkpaper/services/obsidian_import_service.dart';
import 'package:inkpaper/services/obsidian_local_id.dart';
import 'package:inkpaper/services/obsidian_markdown_parser.dart';
import 'package:inkpaper/services/obsidian_source_registry_store.dart';
import 'package:inkpaper/services/obsidian_staging_reader.dart';
import 'package:inkpaper/utils/note_reference.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import '_obs_samples/obsidian_realistic_vault_fixture.dart';

const _sourceId = 'realistic-vault';
const _importedNoteTotal = 26;
const _failedNoteTotal = 2;
const _missingImageTotal = 2;

void main() {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  test(
    '仿真实 vault：真实解析与 SQLite 全链路、只读、双链和重导',
    () async {
      final vault = await buildRealisticObsidianVault();
      final harness = await _ImportHarness.create(
        sourceId: _sourceId,
        displayName: '自动生成仿真实库',
      );
      addTearDown(() async {
        await harness.dispose();
        await vault.dispose();
      });

      final before = await _hashTree(vault.root);
      expect(before, hasLength(realisticVaultFileTotal));
      expect(
        before.keys.where((path) => path.endsWith('.md')),
        hasLength(realisticVaultMarkdownTotal),
      );

      final snapshot = await readObsidianStagingSnapshot(
        sourceId: harness.source.sourceId,
        rootPath: vault.path,
        now: _fixedNow,
      );
      expect(snapshot.files, hasLength(realisticVaultSnapshotFileTotal));
      expect(
        snapshot.files.where((file) => file.kind == ObsidianFileKind.markdown),
        hasLength(realisticVaultScannedMarkdownTotal),
      );
      expect(
        snapshot.files.map((file) => file.relativePath.value),
        isNot(
          anyElement(
            anyOf(
              startsWith('.trash/'),
              startsWith('.hidden-dir/'),
              startsWith('.obsidian/'),
              startsWith('.git/'),
            ),
          ),
        ),
      );
      expect(
        snapshot.files.map((file) => file.relativePath.value),
        containsAll(<String>[
          '05-paths/中文 空格 100% #完成 😀.md',
          '05-paths/百分号%20不是空格.md',
          '10-unreadable/01-not-utf8.md',
        ]),
      );

      final plan = await harness.service.prepare(
        ObsidianPrepareRequest(source: harness.source, snapshot: snapshot),
      );
      final summary = await harness.service.commit(
        ObsidianCommitRequest(plan: plan),
      );

      expect(
        plan.noteCount,
        realisticVaultScannedMarkdownTotal -
            realisticVaultRejectedMarkdownTotal,
      );
      expect(plan.pendingNoteCount, plan.noteCount);
      expect(plan.duplicates, isEmpty);
      expect(plan.resolvedImageCount, 4);
      expect(plan.unresolvedLinkCount, 10);
      expect(plan.unsupportedCount, 7);

      expect(summary.importedNotes, _importedNoteTotal);
      expect(summary.skippedDuplicates, 0);
      expect(summary.failedNotes, _failedNoteTotal);
      expect(summary.savedImages, 3);
      expect(summary.missingImages, _missingImageTotal);
      expect(summary.unresolvedLinks, 10);
      expect(summary.unsupportedItems, 7);
      expect(
        summary.failedSourceKeys,
        unorderedEquals(<String>[
          '$_sourceId|03-images/04-missing-two.md',
          '$_sourceId|10-unreadable/01-not-utf8.md',
        ]),
      );

      _expectDiagnosticAt(
        plan,
        '01-frontmatter/02-invalid-yaml.md',
        ObsidianDiagnosticCode.frontmatterInvalid,
      );
      _expectDiagnosticAt(
        plan,
        '01-frontmatter/03-not-mapping.md',
        ObsidianDiagnosticCode.frontmatterNotMapping,
      );
      _expectDiagnosticAt(
        plan,
        '01-frontmatter/05-time-missing.md',
        ObsidianDiagnosticCode.timeMissing,
      );
      _expectDiagnosticAt(
        plan,
        '01-frontmatter/06-time-invalid.md',
        ObsidianDiagnosticCode.timeInvalid,
      );
      _expectDiagnosticAt(
        plan,
        '02-links/02-ambiguous-source.md',
        ObsidianDiagnosticCode.linkAmbiguous,
      );
      _expectDiagnosticAt(
        plan,
        '02-links/03-missing-and-case.md',
        ObsidianDiagnosticCode.linkMissing,
      );
      _expectDiagnosticAt(
        plan,
        '02-links/03-missing-and-case.md',
        ObsidianDiagnosticCode.linkCaseMismatch,
      );
      _expectDiagnosticAt(
        plan,
        '02-links/04-outside-vault.md',
        ObsidianDiagnosticCode.linkOutsideVault,
      );
      _expectDiagnosticAt(
        plan,
        '02-links/01-wikilink-and-anchor.md',
        ObsidianDiagnosticCode.linkUnsupportedAnchor,
      );
      _expectDiagnosticAt(
        plan,
        '02-links/01-wikilink-and-anchor.md',
        ObsidianDiagnosticCode.noteEmbedDegraded,
      );
      _expectDiagnosticAt(
        plan,
        '03-images/05-unsupported-attachments.md',
        ObsidianDiagnosticCode.unsupportedAttachment,
      );
      _expectDiagnosticAt(
        plan,
        '04-unsupported/01-dataview.md',
        ObsidianDiagnosticCode.unsupportedSyntax,
      );
      _expectDiagnosticAt(
        plan,
        '04-unsupported/02-math-and-comment.md',
        ObsidianDiagnosticCode.unsupportedSyntax,
      );
      for (final path in <String>[
        '06-edge/01-empty.md',
        '06-edge/02-whitespace.md',
        '06-edge/03-only-frontmatter.md',
      ]) {
        _expectDiagnosticAt(plan, path, ObsidianDiagnosticCode.emptyNote);
      }

      final byCode = <ObsidianDiagnosticCode, int>{};
      for (final diagnostic in plan.diagnostics) {
        byCode[diagnostic.code] = (byCode[diagnostic.code] ?? 0) + 1;
      }
      const unreachableBySnapshot = <ObsidianDiagnosticCode>{
        ObsidianDiagnosticCode.pathInvalid,
        ObsidianDiagnosticCode.pathOutsideVault,
        ObsidianDiagnosticCode.duplicatePath,
        ObsidianDiagnosticCode.bindingWriteFailed,
      };
      for (final code in ObsidianDiagnosticCode.values) {
        if (unreachableBySnapshot.contains(code)) {
          expect(
            byCode[code] ?? 0,
            0,
            reason: '${code.name} 需要绕过真实文件清单或替换部分生产依赖，'
                '不属于本全链路样本',
          );
          continue;
        }
        expect(
          byCode[code] ?? 0,
          greaterThan(0),
          reason: '真实全链路样本未覆盖 ${code.name}',
        );
      }

      final unreadable = plan.diagnostics
          .where(
            (diagnostic) =>
                diagnostic.code == ObsidianDiagnosticCode.fileUnreadable,
          )
          .toList();
      expect(unreadable, hasLength(1));
      expect(
        unreadable.single.relativePath?.value,
        '10-unreadable/01-not-utf8.md',
      );
      expect(
        unreadable.single.sourceKey,
        '$_sourceId|10-unreadable/01-not-utf8.md',
      );
      expect(unreadable.single.severity, ObsidianDiagnosticSeverity.error);

      final placeholder = plan.drafts.firstWhere(
        (draft) => draft.relativePath.value == '10-unreadable/01-not-utf8.md',
      );
      expect(placeholder.content, isEmpty);
      expect(
        placeholder.fileFingerprint,
        snapshot.fileFor(placeholder.relativePath)?.fingerprint,
      );
      expect(
        await harness.database.getNoteById(
          _noteId(_sourceId, '10-unreadable/01-not-utf8.md'),
        ),
        isNull,
      );
      expect(
        await harness.database.getNoteById(
          _noteId(_sourceId, '10-unreadable/02-neighbor-ok.md'),
        ),
        isNotNull,
        reason: '一条读取失败不能连坐同目录的正常笔记',
      );
      expect(
        await harness.database.getNoteById(
          _noteId(_sourceId, '03-images/04-missing-two.md'),
        ),
        isNull,
        reason: '有缺图的记录整条阻断，不得写成空笔记',
      );

      expect(await _noteCount(harness.db), _importedNoteTotal);
      expect(
        await harness.registry.bindingsForSource(_sourceId),
        hasLength(_importedNoteTotal),
      );
      expect(await harness.registry.find(_sourceId), isNotNull);

      final imageFiles = await _imageFiles(harness.images);
      expect(imageFiles, hasLength(1));
      expect(imageFiles.single.lengthSync(), 69);
      expect(
        (await imageFiles.single.readAsBytes()).take(8),
        <int>[137, 80, 78, 71, 13, 10, 26, 10],
        reason: '共享图必须是可识别的 PNG，而不是凑长度的随机字节',
      );

      const sourcePath = '02-links/01-wikilink-and-anchor.md';
      const targetPath = '02-links/05-anchor-target.md';
      final sourceNoteId = _noteId(_sourceId, sourcePath);
      final targetNoteId = _noteId(_sourceId, targetPath);
      final sourceNote = await harness.database.getNoteById(sourceNoteId);
      final targetNote = await harness.database.getNoteById(targetNoteId);
      expect(sourceNote, isNotNull);
      expect(targetNote, isNotNull);
      expect(
        NoteReference.containsTarget(sourceNote!.content, targetNoteId),
        isTrue,
        reason: 'Wiki 链接应序列化为正式 NoteReference',
      );
      expect(
        NoteReference.containsTarget(targetNote!.content, sourceNoteId),
        isTrue,
        reason: '反向双链应保留并可解析到稳定本地 ID',
      );
      expect(
        await _relatedIds(harness.db, sourceNoteId, type: 'REFERENCE'),
        contains(targetNoteId),
      );
      expect(
        await _hasRelation(
          harness.db,
          rowId: targetNoteId,
          type: 'REFERENCED_BY',
          memoId: sourceNoteId,
          relatedMemoId: targetNoteId,
        ),
        isTrue,
      );

      for (final path in <String>[
        '05-paths/中文 空格 100% #完成 😀.md',
        '05-paths/百分号%20不是空格.md',
        '06-large/01-long.md',
      ]) {
        expect(
          await harness.database.getNoteById(_noteId(_sourceId, path)),
          isNotNull,
          reason: '路径或长文样本没有被正常导入：$path',
        );
      }

      expect(
        await _hashTree(vault.root),
        equals(before),
        reason: '导入前后文件内容和数量必须逐字节一致',
      );

      final secondSnapshot = await readObsidianStagingSnapshot(
        sourceId: harness.source.sourceId,
        rootPath: vault.path,
        now: _fixedNow,
      );
      final secondPlan = await harness.service.prepare(
        ObsidianPrepareRequest(
          source: harness.source,
          snapshot: secondSnapshot,
        ),
      );
      final secondSummary = await harness.service.commit(
        ObsidianCommitRequest(plan: secondPlan),
      );

      expect(secondPlan.noteCount, plan.noteCount);
      expect(secondPlan.duplicates, hasLength(_importedNoteTotal));
      expect(secondPlan.pendingNoteCount, _failedNoteTotal);
      expect(secondSummary.importedNotes, 0);
      expect(secondSummary.skippedDuplicates, _importedNoteTotal);
      expect(secondSummary.failedNotes, _failedNoteTotal);
      expect(await _noteCount(harness.db), _importedNoteTotal);
      expect(
        await harness.registry.bindingsForSource(_sourceId),
        hasLength(_importedNoteTotal),
      );
      expect(await _imageFiles(harness.images), hasLength(1));
      expect(
        await _hashTree(vault.root),
        equals(before),
        reason: '重导也必须保持 vault 只读',
      );

      stdout.writeln(
        'OBS-R2 realistic vault: files=${before.length}, '
        'notes=${plan.noteCount}, imported=${summary.importedNotes}, '
        'failed=${summary.failedNotes}, missingImages=${summary.missingImages}, '
        'reimported=${secondSummary.importedNotes}',
      );
    },
    timeout: const Timeout(Duration(minutes: 10)),
  );

  test('pathInvalid / pathOutsideVault：非法路径在构造期即被拒绝', () {
    const illegal = <String>[
      '',
      '   ',
      '/abs/path.md',
      r'\abs\path.md',
      'C:/vault/a.md',
      r'C:\vault\a.md',
      'file:///etc/passwd',
      '../outside.md',
      'a/../../outside.md',
      './../outside.md',
    ];
    for (final raw in illegal) {
      expect(
        ObsidianRelativePath.tryParseScanned(raw),
        isNull,
        reason: '「$raw」必须被判非法',
      );
      expect(
        () => ObsidianRelativePath.fromScannedPath(raw),
        throwsArgumentError,
      );
    }
    expect(
      ObsidianRelativePath.fromScannedPath('a/../b.md').value,
      'b.md',
      reason: 'vault 内部的 .. 归一化仍是合法路径',
    );
  });

  test('duplicatePath：手工注入重复路径，prepare 报诊断且只保留第一条', () async {
    final vault = await buildRealisticObsidianVault();
    final harness = await _ImportHarness.create(
      sourceId: 'dup-source',
      displayName: '重复路径注入',
    );
    addTearDown(() async {
      await harness.dispose();
      await vault.dispose();
    });

    final real = await readObsidianStagingSnapshot(
      sourceId: harness.source.sourceId,
      rootPath: vault.path,
      now: _fixedNow,
    );
    final markdown = real.files.firstWhere(
      (file) =>
          file.relativePath.value == '01-frontmatter/04-no-frontmatter.md',
    );
    final snapshot = ObsidianVaultSnapshot(
      sourceId: harness.source.sourceId,
      rootPath: real.rootPath,
      files: <ObsidianVaultFile>[
        markdown,
        ObsidianVaultFile.infer(
          relativePath: markdown.relativePath,
          fingerprint: 'deadbeef' * 5,
          sizeInBytes: markdown.sizeInBytes,
        ),
      ],
      capturedAt: real.capturedAt,
    );

    final plan = await harness.service.prepare(
      ObsidianPrepareRequest(source: harness.source, snapshot: snapshot),
    );
    final duplicateDiagnostics = plan.diagnostics
        .where(
          (diagnostic) =>
              diagnostic.code == ObsidianDiagnosticCode.duplicatePath,
        )
        .toList();
    expect(duplicateDiagnostics, hasLength(1));
    expect(
      duplicateDiagnostics.single.message,
      contains('01-frontmatter/04-no-frontmatter.md'),
    );
    expect(plan.drafts.map((draft) => draft.relativePath.value), <String>[
      '01-frontmatter/04-no-frontmatter.md',
    ]);
    expect(plan.duplicateSourceKeys, isEmpty);
  });

  test('bindingWriteFailed：真实注册表成功保存来源映射', () async {
    final vault = await buildRealisticObsidianVault();
    final harness = await _ImportHarness.create(
      sourceId: 'binding-source',
      displayName: '映射登记',
    );
    addTearDown(() async {
      await harness.dispose();
      await vault.dispose();
    });

    final snapshot = await readObsidianStagingSnapshot(
      sourceId: harness.source.sourceId,
      rootPath: vault.path,
      now: _fixedNow,
    );
    const relativePath = '10-unreadable/02-neighbor-ok.md';
    final plan = await harness.service.prepare(
      ObsidianPrepareRequest(
        source: harness.source,
        snapshot: snapshot,
        onlySourceKeys: <String>{'binding-source|$relativePath'},
      ),
    );
    final summary = await harness.service.commit(
      ObsidianCommitRequest(plan: plan),
    );

    expect(summary.importedNotes, 1);
    expect(
      summary.diagnostics.where(
        (diagnostic) =>
            diagnostic.code == ObsidianDiagnosticCode.bindingWriteFailed,
      ),
      isEmpty,
    );
    final bindings = await harness.registry.bindingsForSource(
      harness.source.sourceId,
    );
    expect(bindings, hasLength(summary.importedNotes));
    expect(bindings.single.relativePath.value, relativePath);
    expect(
      await harness.database.getNoteById(bindings.single.localNoteId),
      isNotNull,
    );
  });
}

DateTime _fixedNow() => DateTime(2026, 12, 8, 10);

String _noteId(String sourceId, String relativePath) {
  return ObsidianLocalIdScheme.resolve(
    ObsidianNoteIdentity(
      sourceId: sourceId,
      relativePath: ObsidianRelativePath.fromScannedPath(relativePath),
    ),
  );
}

void _expectDiagnosticAt(
  ObsidianImportPlan plan,
  String relativePath,
  ObsidianDiagnosticCode code,
) {
  expect(
    plan.diagnostics.any(
      (diagnostic) =>
          diagnostic.relativePath?.value == relativePath &&
          diagnostic.code == code,
    ),
    isTrue,
    reason: '$relativePath 缺少 ${code.name}',
  );
}

Future<Map<String, String>> _hashTree(Directory root) async {
  final result = <String, String>{};
  await for (final entity in root.list(recursive: true, followLinks: false)) {
    if (entity is! File) {
      continue;
    }
    final relative =
        p.relative(entity.path, from: root.path).replaceAll(r'\', '/');
    final bytes = await entity.readAsBytes();
    result[relative] = '${sha1.convert(bytes)}:${bytes.length}';
  }
  return result;
}

Future<int> _noteCount(Database db) async {
  final rows = await db.rawQuery('SELECT COUNT(*) AS count FROM notes');
  return rows.single['count']! as int;
}

Future<List<File>> _imageFiles(Directory images) async {
  if (!await images.exists()) {
    return const <File>[];
  }
  return images
      .list(recursive: true, followLinks: false)
      .where((entity) => entity is File)
      .cast<File>()
      .toList();
}

Future<Set<String>> _relatedIds(
  Database db,
  String memoId, {
  required String type,
}) async {
  final rows = await db.query(
    'notes',
    columns: <String>['relations'],
    where: 'id = ?',
    whereArgs: <Object?>[memoId],
  );
  if (rows.isEmpty || rows.single['relations'] is! String) {
    return <String>{};
  }
  final decoded = jsonDecode(rows.single['relations']! as String);
  if (decoded is! List) {
    return <String>{};
  }
  return <String>{
    for (final relation in decoded)
      if (relation is Map &&
          relation['type'] == type &&
          relation['memoId'] == memoId &&
          relation['relatedMemoId'] is String)
        relation['relatedMemoId']! as String,
  };
}

Future<bool> _hasRelation(
  Database db, {
  required String rowId,
  required String type,
  required String memoId,
  required String relatedMemoId,
}) async {
  final rows = await db.query(
    'notes',
    columns: <String>['relations'],
    where: 'id = ?',
    whereArgs: <Object?>[rowId],
  );
  if (rows.isEmpty || rows.single['relations'] is! String) {
    return false;
  }
  final decoded = jsonDecode(rows.single['relations']! as String);
  return decoded is List &&
      decoded.any(
        (relation) =>
            relation is Map &&
            relation['type'] == type &&
            relation['memoId'] == memoId &&
            relation['relatedMemoId'] == relatedMemoId,
      );
}

class _ImportHarness {
  _ImportHarness._({
    required this.sandbox,
    required this.images,
    required this.db,
    required this.database,
    required this.registry,
    required this.service,
    required this.source,
  });

  static Future<_ImportHarness> create({
    required String sourceId,
    required String displayName,
  }) async {
    final sandbox = await Directory.systemTemp.createTemp('obs_realistic_db_');
    final images = Directory(p.join(sandbox.path, 'images'));
    final db = await databaseFactoryFfi.openDatabase(
      p.join(sandbox.path, 'notes.db'),
      options: OpenDatabaseOptions(
        version: DatabaseService.schemaVersion,
        onCreate: (db, _) => DatabaseService.createSchema(db),
      ),
    );
    try {
      DatabaseService.debugOverrideDatabase(db);
      final database = DatabaseService();
      final registry = SqliteObsidianSourceRegistry(
        database: database,
        now: _fixedNow,
      );
      final source = await registry.register(
        sourceId: sourceId,
        displayName: displayName,
      );
      final service = LocalObsidianImportService(
        database: database,
        registry: registry,
        parseMarkdown: const ObsidianMarkdownParserImpl().parse,
        imagesDirectoryProvider: () async => images,
        now: _fixedNow,
      );
      return _ImportHarness._(
        sandbox: sandbox,
        images: images,
        db: db,
        database: database,
        registry: registry,
        service: service,
        source: source,
      );
    } on Object {
      DatabaseService.debugOverrideDatabase(null);
      await db.close();
      if (await sandbox.exists()) {
        await sandbox.delete(recursive: true);
      }
      rethrow;
    }
  }

  final Directory sandbox;
  final Directory images;
  final Database db;
  final DatabaseService database;
  final SqliteObsidianSourceRegistry registry;
  final LocalObsidianImportService service;
  final ObsidianImportSource source;

  Future<void> dispose() async {
    DatabaseService.debugOverrideDatabase(null);
    await db.close();
    if (await sandbox.exists()) {
      await sandbox.delete(recursive: true);
    }
  }
}
