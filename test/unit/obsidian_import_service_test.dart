// OBS-02 · Obsidian 导入的持久化服务
//
// 真 SQLite（sqflite_common_ffi 内存库）+ 真实临时目录 + 注入的假解析回调。
// 真实解析器由 OBS-04 集成，这里只验 B 的责任：查重、附件落盘、事务关系、
// 失败回滚与 summary 口径。
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/models/note_model.dart';
import 'package:inkpaper/models/obsidian_import_models.dart';
import 'package:inkpaper/services/database_service.dart';
import 'package:inkpaper/services/obsidian_attachment_persister.dart';
import 'package:inkpaper/services/obsidian_import_contract.dart';
import 'package:inkpaper/services/obsidian_import_service.dart';
import 'package:inkpaper/services/obsidian_local_id.dart';
import 'package:inkpaper/services/obsidian_source_registry_store.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const String _sourceId = 'vault-a';

Future<Database> _openTestDb() async {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;
  return databaseFactory.openDatabase(
    inMemoryDatabasePath,
    options: OpenDatabaseOptions(
      version: DatabaseService.schemaVersion,
      singleInstance: false,
      onCreate: (db, version) async {
        await DatabaseService.createSchema(db);
      },
    ),
  );
}

ObsidianRelativePath _path(String value) {
  final path = ObsidianRelativePath.tryParseScanned(value);
  expect(path, isNotNull, reason: '样本路径必须合法：$value');
  return path!;
}

ObsidianNoteIdentity _identity(String path) => ObsidianNoteIdentity(
      sourceId: _sourceId,
      relativePath: _path(path),
    );

String _localId(String path) => ObsidianLocalIdScheme.resolve(_identity(path));

ObsidianImportSource get _source =>
    ObsidianImportSource(sourceId: _sourceId, displayName: '测试库');

/// 造一条带链接的草稿；链接区间按 [content] 里的原文位置算。
ObsidianNoteDraft _draft({
  required ObsidianParseRequest request,
  required String content,
  List<ObsidianLinkTarget> links = const <ObsidianLinkTarget>[],
  List<ObsidianImportDiagnostic> diagnostics =
      const <ObsidianImportDiagnostic>[],
  ObsidianFrontmatter? frontmatter,
  String? leadingHeading,
  DateTime? createdAt,
}) {
  return ObsidianNoteDraft(
    identity: request.identity,
    title: p.basenameWithoutExtension(request.identity.relativePath.value),
    content: content,
    rawMarkdown: content,
    frontmatter: frontmatter ?? const ObsidianFrontmatter.absent(),
    fileFingerprint: request.fileFingerprint,
    links: links,
    leadingHeading: leadingHeading,
    createdAt: createdAt,
    diagnostics: diagnostics,
  );
}

/// 在 [content] 里定位 [raw] 并造一条已解析的笔记链接。
ObsidianLinkTarget _noteLink(String content, String raw, String targetPath) {
  final start = content.indexOf(raw);
  expect(start, greaterThanOrEqualTo(0), reason: '原文里找不到 $raw');
  return ObsidianLinkTarget(
    kind: ObsidianLinkKind.wikilink,
    span: ObsidianSyntaxSpan(
      start: start,
      end: start + raw.length,
      kind: ObsidianSpanKind.wikilink,
    ),
    rawText: raw,
    target: targetPath,
    resolution: ObsidianLinkResolution.resolved,
    resolvedRelativePath: _path(targetPath),
  );
}

/// 在 [content] 里定位 `![[name]]` 并造一条已解析的图片嵌入。
ObsidianLinkTarget _imageLink(String content, String raw, String imagePath) {
  final start = content.indexOf(raw);
  expect(start, greaterThanOrEqualTo(0), reason: '原文里找不到 $raw');
  return ObsidianLinkTarget(
    kind: ObsidianLinkKind.imageEmbed,
    span: ObsidianSyntaxSpan(
      start: start,
      end: start + raw.length,
      kind: ObsidianSpanKind.embed,
    ),
    rawText: raw,
    target: imagePath,
    resolution: ObsidianLinkResolution.resolved,
    resolvedRelativePath: _path(imagePath),
  );
}

/// 造一条**没有落点**的媒体引用：真实解析器遇到缺图/外链/不支持附件时就是
/// 这个形态（`resolvedRelativePath` 为 null），不会再带一个假的源路径。
ObsidianLinkTarget _mediaLink(
  String content,
  String raw,
  String target, {
  ObsidianLinkKind kind = ObsidianLinkKind.imageEmbed,
  ObsidianLinkResolution resolution = ObsidianLinkResolution.missing,
  List<String> candidates = const <String>[],
  String? resolvedPath,
}) {
  final start = content.indexOf(raw);
  expect(start, greaterThanOrEqualTo(0), reason: '原文里找不到 $raw');
  return ObsidianLinkTarget(
    kind: kind,
    span: ObsidianSyntaxSpan(
      start: start,
      end: start + raw.length,
      kind: kind == ObsidianLinkKind.markdownImage
          ? ObsidianSpanKind.markdownImage
          : ObsidianSpanKind.embed,
    ),
    rawText: raw,
    target: target,
    resolution: resolution,
    candidates: candidates,
    resolvedRelativePath: resolvedPath == null
        ? null
        : ObsidianRelativePath.tryParseScanned(resolvedPath),
  );
}

void main() {
  late Database db;
  late DatabaseService database;
  late SqliteObsidianSourceRegistry registry;
  late Directory tempDir;
  late Directory snapshotRoot;
  late Directory imagesDir;

  setUp(() async {
    db = await _openTestDb();
    DatabaseService.debugOverrideDatabase(db);
    database = DatabaseService();
    registry = SqliteObsidianSourceRegistry(
      database: database,
      now: () => DateTime(2026, 12, 6, 10),
    );
    tempDir = await Directory.systemTemp.createTemp('obsidian_import_test');
    snapshotRoot = Directory(p.join(tempDir.path, 'staging'))
      ..createSync(recursive: true);
    imagesDir = Directory(p.join(tempDir.path, 'images'));
  });

  tearDown(() async {
    DatabaseService.debugOverrideDatabase(null);
    await db.close();
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  Future<void> writeSnapshotFile(String relative, String content) async {
    final file = File(p.join(snapshotRoot.path, relative));
    await file.parent.create(recursive: true);
    await file.writeAsString(content);
  }

  Future<void> writeSnapshotImage(String relative, List<int> bytes) async {
    final file = File(p.join(snapshotRoot.path, relative));
    await file.parent.create(recursive: true);
    await file.writeAsBytes(bytes);
  }

  ObsidianVaultSnapshot snapshotOf(
    List<String> paths, {
    Map<String, String>? fingerprints,
  }) {
    return ObsidianVaultSnapshot(
      sourceId: _sourceId,
      rootPath: snapshotRoot.path,
      files: <ObsidianVaultFile>[
        for (final path in paths)
          ObsidianVaultFile.infer(
            relativePath: _path(path),
            fingerprint: fingerprints?[path] ?? 'fp-$path',
          ),
      ],
      capturedAt: DateTime(2026, 12, 6, 10),
    );
  }

  LocalObsidianImportService buildService({
    ObsidianNoteDraft? Function(ObsidianParseRequest request, String path)?
        draftFor,
    ObsidianParseResult Function(ObsidianParseRequest request, String path)?
        parseFor,
    int maxNotesPerPlan = 20000,
  }) {
    return LocalObsidianImportService(
      database: database,
      registry: registry,
      parseMarkdown: (request) async {
        final path = request.identity.relativePath.value;
        if (parseFor != null) {
          return parseFor(request, path);
        }
        final draft = draftFor?.call(request, path);
        return ObsidianParseResult(draft: draft);
      },
      imagesDirectoryProvider: () async => imagesDir,
      now: () => DateTime(2026, 12, 6, 12),
      maxNotesPerPlan: maxNotesPerPlan,
    );
  }

  Future<List<Map<String, Object?>>> rawRows(String id) async {
    return db.query('notes', where: 'id = ?', whereArgs: <Object?>[id]);
  }

  group('prepare', () {
    test('整份快照产出草稿；空集合是零范围，不是全量', () async {
      await writeSnapshotFile('a.md', 'A');
      await writeSnapshotFile('b.md', 'B');
      final service = buildService(
        draftFor: (request, path) => _draft(
          request: request,
          content: '正文 $path',
        ),
      );
      final snapshot = snapshotOf(<String>['a.md', 'b.md', 'cover.png']);

      final all = await service.prepare(
        ObsidianPrepareRequest(source: _source, snapshot: snapshot),
      );
      expect(all.noteCount, 2);
      expect(all.pendingNoteCount, 2);
      expect(all.duplicates, isEmpty);

      final none = await service.prepare(
        ObsidianPrepareRequest(
          source: _source,
          snapshot: snapshot,
          onlySourceKeys: const <String>{},
        ),
      );
      expect(none.noteCount, 0);
      expect(none.drafts, isEmpty);

      final one = await service.prepare(
        ObsidianPrepareRequest(
          source: _source,
          snapshot: snapshot,
          onlySourceKeys: <String>{'$_sourceId|b.md'},
        ),
      );
      expect(one.noteCount, 1);
      expect(one.drafts.single.relativePath.value, 'b.md');
    });

    test('读不出来的文件记诊断，不连坐整批', () async {
      await writeSnapshotFile('ok.md', 'OK');
      final service = buildService(
        draftFor: (request, path) => _draft(request: request, content: '正文'),
      );
      final plan = await service.prepare(
        ObsidianPrepareRequest(
          source: _source,
          snapshot: snapshotOf(<String>['ok.md', 'ghost.md']),
        ),
      );
      // 读不出来的记录不连坐整批，但也不能从计划里消失：它留一条空草稿，
      // 带着身份与指纹，commit 会按诊断跳过并计入失败。
      expect(plan.noteCount, 2);
      final ghost = plan.draftFor('$_sourceId|ghost.md');
      expect(ghost, isNotNull);
      expect(ghost!.content, isEmpty);
      expect(ghost.fileFingerprint, 'fp-ghost.md');
      expect(
        ghost.diagnostics.map((diagnostic) => diagnostic.code),
        contains(ObsidianDiagnosticCode.fileUnreadable),
      );
      expect(plan.draftFor('$_sourceId|ok.md')!.content, '正文');
      expect(
        plan.diagnostics.map((diagnostic) => diagnostic.code),
        contains(ObsidianDiagnosticCode.fileUnreadable),
      );
    });

    test('解析成功的草稿，其诊断必须汇总到计划层', () async {
      // 回归：早先只在 draft == null 时 addAll(result.diagnostics)，导致
      // frontmatterInvalid / linkAmbiguous / linkCaseMismatch 这类「解析成功但
      // 有问题」的诊断全部丢失，页面与摘要一律看不到，用户会误以为导入零问题。
      await writeSnapshotFile('a.md', '正文');
      final service = buildService(
        parseFor: (request, path) => ObsidianParseResult(
          draft: _draft(
            request: request,
            content: '正文',
            diagnostics: <ObsidianImportDiagnostic>[
              ObsidianImportDiagnostic(
                code: ObsidianDiagnosticCode.frontmatterInvalid,
                message: 'YAML 属性无法解析，原文已保留在正文中',
                sourceKey: request.identity.sourceKey,
                relativePath: request.identity.relativePath,
              ),
              ObsidianImportDiagnostic(
                code: ObsidianDiagnosticCode.linkAmbiguous,
                message: '目标「同名」有多个候选文件，保留原文未转换',
                sourceKey: request.identity.sourceKey,
                relativePath: request.identity.relativePath,
              ),
            ],
          ),
          diagnostics: <ObsidianImportDiagnostic>[
            ObsidianImportDiagnostic(
              code: ObsidianDiagnosticCode.frontmatterInvalid,
              message: 'YAML 属性无法解析，原文已保留在正文中',
              sourceKey: request.identity.sourceKey,
              relativePath: request.identity.relativePath,
            ),
            ObsidianImportDiagnostic(
              code: ObsidianDiagnosticCode.linkAmbiguous,
              message: '目标「同名」有多个候选文件，保留原文未转换',
              sourceKey: request.identity.sourceKey,
              relativePath: request.identity.relativePath,
            ),
          ],
        ),
      );
      final plan = await service.prepare(
        ObsidianPrepareRequest(
          source: _source,
          snapshot: snapshotOf(<String>['a.md']),
        ),
      );
      final codes = plan.diagnostics.map((d) => d.code).toList();
      expect(codes, contains(ObsidianDiagnosticCode.frontmatterInvalid));
      expect(codes, contains(ObsidianDiagnosticCode.linkAmbiguous));
      // 草稿本身仍带一份，两处都能读到。
      expect(
        plan.draftFor('$_sourceId|a.md')!.diagnostics.map((d) => d.code),
        contains(ObsidianDiagnosticCode.frontmatterInvalid),
      );
      // 汇总不应重复：每条草稿诊断在计划层只出现一次。
      expect(
        codes.where((c) => c == ObsidianDiagnosticCode.frontmatterInvalid),
        hasLength(1),
      );
    });

    test('清单里出现重复路径：报 duplicatePath 且只保留第一条', () async {
      // 契约写的是「同一来源的清单里出现重复路径，不静默覆盖」。真实目录扫描
      // 不会产生重复，但手工构造或换清单来源就会；两条同路径记录算出同一个
      // 笔记 ID，后写覆盖先写，用户毫不知情。
      await writeSnapshotFile('a.md', '正文');
      final service = buildService(
        draftFor: (request, path) => _draft(request: request, content: '正文'),
      );
      final base = snapshotOf(<String>['a.md', 'b.md']);
      final snapshot = ObsidianVaultSnapshot(
        sourceId: _sourceId,
        rootPath: snapshotRoot.path,
        files: <ObsidianVaultFile>[
          ...base.files,
          // 与 a.md 同路径、不同指纹
          ObsidianVaultFile.infer(
            relativePath: _path('a.md'),
            fingerprint: 'fp-a-second',
          ),
        ],
        capturedAt: DateTime(2026, 12, 6, 10),
      );
      final plan = await service.prepare(
        ObsidianPrepareRequest(source: _source, snapshot: snapshot),
      );
      final dup = plan.diagnostics
          .where((d) => d.code == ObsidianDiagnosticCode.duplicatePath)
          .toList();
      expect(dup, hasLength(1), reason: '重复路径报一条总量，不逐条刷屏');
      expect(dup.single.message, contains('a.md'));
      expect(
        plan.drafts.map((d) => d.relativePath.value).toList(),
        <String>['a.md', 'b.md'],
        reason: '重复的 a.md 只留一条，b.md 不受影响',
      );
      expect(
        plan.drafts.first.fileFingerprint,
        'fp-a.md',
        reason: '保留的是清单里靠前的那条',
      );
    });

    test('超过上限明确抛错，不静默截断', () async {
      await writeSnapshotFile('a.md', 'A');
      await writeSnapshotFile('b.md', 'B');
      final service = buildService(
        draftFor: (request, path) => _draft(request: request, content: '正文'),
        maxNotesPerPlan: 1,
      );
      await expectLater(
        service.prepare(
          ObsidianPrepareRequest(
            source: _source,
            snapshot: snapshotOf(<String>['a.md', 'b.md']),
          ),
        ),
        throwsA(isA<ObsidianImportLimitExceeded>()),
      );
    });

    test('快照来源与来源身份不一致直接拒绝', () async {
      final service = buildService();
      final other = ObsidianVaultSnapshot(
        sourceId: 'vault-b',
        rootPath: snapshotRoot.path,
        files: const <ObsidianVaultFile>[],
        capturedAt: DateTime(2026, 12, 6),
      );
      await expectLater(
        service
            .prepare(ObsidianPrepareRequest(source: _source, snapshot: other)),
        throwsArgumentError,
      );
    });
  });

  group('commit', () {
    test('图片落到正式目录并改写引用，映射在事务成功后登记', () async {
      await writeSnapshotFile('a.md', '看图');
      await writeSnapshotImage('img.png', <int>[1, 2, 3, 4]);
      final service = buildService(
        draftFor: (request, path) => _draft(
          request: request,
          content: '看图 ![[img.png]]',
          links: <ObsidianLinkTarget>[
            _imageLink('看图 ![[img.png]]', '![[img.png]]', 'img.png'),
          ],
        ),
      );
      final plan = await service.prepare(
        ObsidianPrepareRequest(
          source: _source,
          snapshot: snapshotOf(<String>['a.md', 'img.png']),
        ),
      );
      final summary = await service.commit(ObsidianCommitRequest(plan: plan));

      expect(summary.outcome, ObsidianImportOutcome.completed);
      expect(summary.importedNotes, 1);
      expect(summary.savedImages, 1);
      expect(summary.failedSourceKeys, isEmpty);

      final id = _localId('a.md');
      final note = (await database.getNoteById(id))!;
      expect(note.content, contains('# a'));
      expect(note.content, contains('![图片](images/'));
      expect(
        note.content,
        contains('看图 ![图片](images/'),
        reason: '图片要留在正文原来的位置，不是一律追加到末尾',
      );
      expect(note.content, isNot(contains('![[img.png]]')));

      final savedImage = Directory(imagesDir.path)
          .listSync()
          .whereType<File>()
          .toList(growable: false);
      expect(savedImage, hasLength(1));

      final binding = await registry.bindingFor('$_sourceId|a.md');
      expect(binding, isNotNull);
      expect(binding!.localNoteId, id);
      expect(binding.fileFingerprint, 'fp-a.md');
      expect(binding.contentFingerprint, isNotEmpty);
    });

    test('重导零新增：全部判重复，不写库也不推进修订号', () async {
      await writeSnapshotFile('a.md', 'A');
      final service = buildService(
        draftFor: (request, path) => _draft(request: request, content: '正文 A'),
      );
      final snapshot = snapshotOf(<String>['a.md']);
      final first = await service.prepare(
        ObsidianPrepareRequest(source: _source, snapshot: snapshot),
      );
      final firstSummary =
          await service.commit(ObsidianCommitRequest(plan: first));
      expect(firstSummary.importedNotes, 1);

      final second = await service.prepare(
        ObsidianPrepareRequest(source: _source, snapshot: snapshot),
      );
      expect(second.duplicates, hasLength(1));
      expect(second.duplicates.single.kind, ObsidianDuplicateKind.exact);
      expect(second.pendingNoteCount, 0);

      final revisionBefore = DatabaseService.notesRevision;
      final secondSummary =
          await service.commit(ObsidianCommitRequest(plan: second));
      expect(secondSummary.outcome, ObsidianImportOutcome.allDuplicates);
      expect(secondSummary.importedNotes, 0);
      expect(secondSummary.skippedDuplicates, 1);
      expect(DatabaseService.notesRevision, revisionBefore);
      expect(await rawRows(_localId('a.md')), hasLength(1));
    });

    test('importAll 首版不覆盖已有笔记', () async {
      await writeSnapshotFile('a.md', 'A');
      final service = buildService(
        draftFor: (request, path) => _draft(request: request, content: '正文 A'),
      );
      final snapshot = snapshotOf(<String>['a.md']);
      final plan = await service.prepare(
        ObsidianPrepareRequest(source: _source, snapshot: snapshot),
      );
      await service.commit(ObsidianCommitRequest(plan: plan));

      final again = await service.prepare(
        ObsidianPrepareRequest(source: _source, snapshot: snapshot),
      );
      final summary = await service.commit(
        ObsidianCommitRequest(plan: again, importAll: true),
      );
      expect(summary.importedNotes, 0);
      expect(summary.outcome, ObsidianImportOutcome.allDuplicates);
      expect(await rawRows(_localId('a.md')), hasLength(1));
    });

    test('用户跳过的记录不提交，也不算失败', () async {
      await writeSnapshotFile('a.md', 'A');
      await writeSnapshotFile('b.md', 'B');
      final service = buildService(
        draftFor: (request, path) => _draft(request: request, content: '正文'),
      );
      final plan = await service.prepare(
        ObsidianPrepareRequest(
          source: _source,
          snapshot: snapshotOf(<String>['a.md', 'b.md']),
        ),
      );
      final summary = await service.commit(
        ObsidianCommitRequest(
          plan: plan,
          skippedSourceKeys: <String>{'$_sourceId|b.md'},
        ),
      );
      expect(summary.importedNotes, 1);
      expect(summary.failedNotes, 0);
      expect(summary.outcome, ObsidianImportOutcome.completed);
      expect(await rawRows(_localId('b.md')), isEmpty);
    });

    test('缺图不提交该条：记 failedSourceKeys，且不留孤儿附件', () async {
      await writeSnapshotFile('a.md', '缺图');
      final service = buildService(
        draftFor: (request, path) => _draft(
          request: request,
          content: '缺图 ![[missing.png]]',
          links: <ObsidianLinkTarget>[
            _imageLink(
              '缺图 ![[missing.png]]',
              '![[missing.png]]',
              'missing.png',
            ),
          ],
        ),
      );
      final plan = await service.prepare(
        ObsidianPrepareRequest(
          source: _source,
          snapshot: snapshotOf(<String>['a.md', 'missing.png']),
        ),
      );
      final summary = await service.commit(ObsidianCommitRequest(plan: plan));

      expect(summary.outcome, ObsidianImportOutcome.failed);
      expect(summary.importedNotes, 0);
      expect(summary.missingImages, 1);
      expect(summary.failedSourceKeys, <String>['$_sourceId|a.md']);
      expect(await rawRows(_localId('a.md')), isEmpty);
      expect(
        imagesDir.existsSync() ? imagesDir.listSync() : const <File>[],
        isEmpty,
      );
    });

    test('关闭图片导入：引用保持原文，仍可导入正文', () async {
      await writeSnapshotFile('a.md', '看图');
      await writeSnapshotImage('img.png', <int>[9, 9, 9]);
      final service = buildService(
        draftFor: (request, path) => _draft(
          request: request,
          content: '看图 ![[img.png]]',
          links: <ObsidianLinkTarget>[
            _imageLink('看图 ![[img.png]]', '![[img.png]]', 'img.png'),
          ],
        ),
      );
      final plan = await service.prepare(
        ObsidianPrepareRequest(
          source: _source,
          snapshot: snapshotOf(<String>['a.md', 'img.png']),
          options: const ObsidianImportOptions(importImages: false),
        ),
      );
      final summary = await service.commit(ObsidianCommitRequest(plan: plan));
      expect(summary.outcome, ObsidianImportOutcome.completed);
      expect(summary.savedImages, 0);
      final note = (await database.getNoteById(_localId('a.md')))!;
      expect(note.content, contains('![[img.png]]'));
    });

    test('同一相对路径在两来源下是两条独立笔记，不按目录同名合并', () async {
      await writeSnapshotFile('日记/2026.md', '同路径');
      final service = buildService(
        draftFor: (request, path) => _draft(request: request, content: '正文'),
      );
      const otherSourceId = 'vault-b';
      final otherSource = ObsidianImportSource(
        sourceId: otherSourceId,
        displayName: '另一个库',
      );
      final otherSnapshot = ObsidianVaultSnapshot(
        sourceId: otherSourceId,
        rootPath: snapshotRoot.path,
        files: <ObsidianVaultFile>[
          ObsidianVaultFile.infer(
            relativePath: _path('日记/2026.md'),
            fingerprint: 'fp-other',
          ),
        ],
        capturedAt: DateTime(2026, 12, 6, 10),
      );

      final planA = await service.prepare(
        ObsidianPrepareRequest(
          source: _source,
          snapshot: snapshotOf(<String>['日记/2026.md']),
        ),
      );
      await service.commit(ObsidianCommitRequest(plan: planA));
      final planB = await service.prepare(
        ObsidianPrepareRequest(source: otherSource, snapshot: otherSnapshot),
      );
      final summaryB = await service.commit(ObsidianCommitRequest(plan: planB));

      expect(summaryB.importedNotes, 1);
      final idA = _localId('日记/2026.md');
      final idB = ObsidianLocalIdScheme.resolve(
        ObsidianNoteIdentity(
          sourceId: otherSourceId,
          relativePath: _path('日记/2026.md'),
        ),
      );
      expect(idA, isNot(idB));
      expect(await rawRows(idA), hasLength(1));
      expect(await rawRows(idB), hasLength(1));
    });

    test('frontmatter 原块以可读 YAML 代码块附回正文末尾', () async {
      await writeSnapshotFile('a.md', '正文');
      final service = buildService(
        draftFor: (request, path) => _draft(
          request: request,
          content: '正文',
          leadingHeading: 'a',
          frontmatter: ObsidianFrontmatter(
            present: true,
            rawBlock: '---\naliases: [别名]\n---',
          ),
        ),
      );
      final plan = await service.prepare(
        ObsidianPrepareRequest(
          source: _source,
          snapshot: snapshotOf(<String>['a.md']),
        ),
      );
      await service.commit(ObsidianCommitRequest(plan: plan));
      final note = (await database.getNoteById(_localId('a.md')))!;
      expect(note.content, startsWith('正文'));
      expect(note.content, contains('```yaml\n---\naliases: [别名]\n---\n```'));
    });
  });

  group('查重口径', () {
    Future<LocalObsidianImportService> preparedOnce() async {
      await writeSnapshotFile('a.md', 'A');
      final service = buildService(
        draftFor: (request, path) => _draft(request: request, content: '正文 A'),
      );
      final plan = await service.prepare(
        ObsidianPrepareRequest(
          source: _source,
          snapshot: snapshotOf(<String>['a.md']),
        ),
      );
      await service.commit(ObsidianCommitRequest(plan: plan));
      return service;
    }

    test('软删的笔记算重复，重导不复活', () async {
      final service = await preparedOnce();
      await db.update(
        'notes',
        <String, Object?>{'rowStatus': 'DELETED', 'deleted_at': '2026-12-06'},
        where: 'id = ?',
        whereArgs: <Object?>[_localId('a.md')],
      );
      final plan = await service.prepare(
        ObsidianPrepareRequest(
          source: _source,
          snapshot: snapshotOf(<String>['a.md']),
        ),
      );
      expect(plan.duplicates.single.kind, ObsidianDuplicateKind.exact);

      final summary = await service.commit(ObsidianCommitRequest(plan: plan));
      expect(summary.importedNotes, 0);
      final rows = await rawRows(_localId('a.md'));
      expect(rows.single['rowStatus'], 'DELETED');
    });

    test('本地改过正文判 localEdited，不自动覆盖', () async {
      final service = await preparedOnce();
      await db.update(
        'notes',
        <String, Object?>{'content': '# a\n\n用户改过了'},
        where: 'id = ?',
        whereArgs: <Object?>[_localId('a.md')],
      );
      final plan = await service.prepare(
        ObsidianPrepareRequest(
          source: _source,
          snapshot: snapshotOf(<String>['a.md']),
        ),
      );
      expect(plan.duplicates.single.kind, ObsidianDuplicateKind.localEdited);
      await service.commit(ObsidianCommitRequest(plan: plan));
      final note = (await database.getNoteById(_localId('a.md')))!;
      expect(note.content, contains('用户改过了'));
    });

    test('源文指纹变了判 contentChanged', () async {
      final service = await preparedOnce();
      final plan = await service.prepare(
        ObsidianPrepareRequest(
          source: _source,
          snapshot: snapshotOf(
            <String>['a.md'],
            fingerprints: <String, String>{'a.md': 'fp-changed'},
          ),
        ),
      );
      expect(plan.duplicates.single.kind, ObsidianDuplicateKind.contentChanged);
    });
  });

  group('关系', () {
    test('同批互相引用写双向关系；已有目标只补入边、保留原关系', () async {
      await writeSnapshotFile('a.md', 'A');
      await writeSnapshotFile('b.md', 'B');
      await writeSnapshotFile('c.md', 'C');
      await writeSnapshotFile('existing.md', '旧笔记');
      const aContent = '见 [[b]]';
      const cContent = '见 [[existing]]';
      final service = buildService(
        draftFor: (request, path) {
          if (path == 'a.md') {
            return _draft(
              request: request,
              content: aContent,
              links: <ObsidianLinkTarget>[
                _noteLink(aContent, '[[b]]', 'b.md'),
              ],
            );
          }
          if (path == 'c.md') {
            return _draft(
              request: request,
              content: cContent,
              links: <ObsidianLinkTarget>[
                _noteLink(cContent, '[[existing]]', 'existing.md'),
              ],
            );
          }
          return _draft(request: request, content: '正文 $path');
        },
      );

      final existingId = _localId('existing.md');
      await db.insert('notes', <String, Object?>{
        'id': existingId,
        'content': '旧笔记正文',
        'createdAt': '2026-12-01T00:00:00.000',
        'updatedAt': '2026-12-01T00:00:00.000',
        'relations': jsonEncode(<Map<String, Object?>>[
          <String, Object?>{
            'memoId': existingId,
            'relatedMemoId': 'old-target',
            'type': 'REFERENCE',
            'synced': false,
            'createdAt': '2026-12-01T00:00:00.000',
          },
        ]),
      });

      final snapshot = snapshotOf(
        <String>['a.md', 'b.md', 'c.md', 'existing.md'],
      );
      final plan = await service.prepare(
        ObsidianPrepareRequest(
          source: _source,
          snapshot: snapshot,
          onlySourceKeys: <String>{
            '$_sourceId|a.md',
            '$_sourceId|b.md',
            '$_sourceId|c.md',
          },
        ),
      );
      await service.commit(ObsidianCommitRequest(plan: plan));

      final aRows = await rawRows(_localId('a.md'));
      final aRelations =
          jsonDecode(aRows.single['relations']! as String) as List<dynamic>;
      expect(
        aRelations.cast<Map<String, dynamic>>().any(
              (relation) =>
                  relation['type'] == 'REFERENCE' &&
                  relation['relatedMemoId'] == _localId('b.md'),
            ),
        isTrue,
      );

      final bRows = await rawRows(_localId('b.md'));
      final bRelations =
          jsonDecode(bRows.single['relations']! as String) as List<dynamic>;
      expect(
        bRelations.cast<Map<String, dynamic>>().any(
              (relation) =>
                  relation['type'] == 'REFERENCED_BY' &&
                  relation['memoId'] == _localId('a.md'),
            ),
        isTrue,
      );

      final existingRows = await rawRows(existingId);
      final existingRelations = (jsonDecode(
        existingRows.single['relations']! as String,
      ) as List<dynamic>)
          .cast<Map<String, dynamic>>();
      expect(
        existingRelations
            .any((relation) => relation['relatedMemoId'] == 'old-target'),
        isTrue,
        reason: '已有关系不能被覆盖',
      );
      expect(
        existingRelations.any(
          (relation) =>
              relation['type'] == 'REFERENCED_BY' &&
              relation['memoId'] == _localId('c.md'),
        ),
        isTrue,
      );

      final cRows = await rawRows(_localId('c.md'));
      expect(
        cRows.single['content']! as String,
        contains('[[$existingId?text=existing]]'),
      );
    });
  });

  group('事务与失败面', () {
    test('同一计划重复提交：第二次全部判已存在，不推进修订号', () async {
      await writeSnapshotFile('a.md', 'A');
      final service = buildService(
        draftFor: (request, path) => _draft(request: request, content: '正文 A'),
      );
      final plan = await service.prepare(
        ObsidianPrepareRequest(
          source: _source,
          snapshot: snapshotOf(<String>['a.md']),
        ),
      );
      final first = await service.commit(ObsidianCommitRequest(plan: plan));
      expect(first.importedNotes, 1);

      final revisionBefore = DatabaseService.notesRevision;
      final second = await service.commit(ObsidianCommitRequest(plan: plan));
      expect(second.importedNotes, 0);
      expect(second.skippedDuplicates, greaterThanOrEqualTo(1));
      expect(second.failedSourceKeys, isEmpty);
      expect(second.outcome, ObsidianImportOutcome.allDuplicates);
      expect(DatabaseService.notesRevision, revisionBefore);
      expect(await rawRows(_localId('a.md')), hasLength(1));
    });

    test('SQL 中途失败：整批回滚、本次附件清掉、失败 keys 齐全', () async {
      await writeSnapshotFile('a.md', 'A');
      await writeSnapshotFile('b.md', 'B');
      await writeSnapshotImage('a.png', <int>[1, 2, 3]);
      final service = buildService(
        draftFor: (request, path) {
          if (path == 'a.md') {
            return _draft(
              request: request,
              content: 'A ![[a.png]]',
              links: <ObsidianLinkTarget>[
                _imageLink('A ![[a.png]]', '![[a.png]]', 'a.png'),
              ],
            );
          }
          return _draft(request: request, content: 'B');
        },
      );
      final plan = await service.prepare(
        ObsidianPrepareRequest(
          source: _source,
          snapshot: snapshotOf(<String>['a.md', 'b.md', 'a.png']),
        ),
      );
      // 第二条插入时炸掉：整批必须回滚，而不是留下前一条。
      await db.execute(
        'CREATE TRIGGER obs_fail BEFORE INSERT ON notes '
        "WHEN NEW.id = '${_localId('b.md')}' "
        "BEGIN SELECT RAISE(ABORT, '模拟写入失败'); END",
      );
      addTearDown(() async {
        await db.execute('DROP TRIGGER IF EXISTS obs_fail');
      });

      final revisionBefore = DatabaseService.notesRevision;
      final summary = await service.commit(ObsidianCommitRequest(plan: plan));

      expect(summary.outcome, ObsidianImportOutcome.failed);
      expect(summary.importedNotes, 0);
      expect(summary.failedNotes, 2);
      expect(
        summary.failedSourceKeys,
        unorderedEquals(<String>['$_sourceId|a.md', '$_sourceId|b.md']),
      );
      expect(DatabaseService.notesRevision, revisionBefore);
      expect(await rawRows(_localId('a.md')), isEmpty);
      expect(await rawRows(_localId('b.md')), isEmpty);
      expect(
        imagesDir.existsSync() ? imagesDir.listSync() : const <File>[],
        isEmpty,
        reason: '本次新建的附件不该留在正式目录里',
      );
      expect(await registry.bindingsForSource(_sourceId), isEmpty);
    });

    test('磁盘复制失败：该条不提交，其他记录照常，缺图计入摘要', () async {
      await writeSnapshotFile('ok.md', 'OK');
      await writeSnapshotFile('bad.md', '缺图');
      // 同名位置放一个目录：读取必然失败，模拟磁盘侧的坏文件。
      await Directory(
        '${snapshotRoot.path}/broken.png',
      ).create(recursive: true);
      final service = buildService(
        draftFor: (request, path) {
          if (path == 'bad.md') {
            return _draft(
              request: request,
              content: '缺图 ![[broken.png]]',
              links: <ObsidianLinkTarget>[
                _imageLink(
                  '缺图 ![[broken.png]]',
                  '![[broken.png]]',
                  'broken.png',
                ),
              ],
            );
          }
          return _draft(request: request, content: '正文');
        },
      );
      final plan = await service.prepare(
        ObsidianPrepareRequest(
          source: _source,
          snapshot: snapshotOf(<String>['ok.md', 'bad.md', 'broken.png']),
        ),
      );
      final summary = await service.commit(ObsidianCommitRequest(plan: plan));

      expect(summary.outcome, ObsidianImportOutcome.partial);
      expect(summary.importedNotes, 1);
      expect(summary.failedSourceKeys, <String>['$_sourceId|bad.md']);
      expect(summary.missingImages, 1);
      expect(await rawRows(_localId('bad.md')), isEmpty);
      expect(await rawRows(_localId('ok.md')), hasLength(1));
    });

    test('共享图片只落一份，两条笔记引用同一路径', () async {
      await writeSnapshotFile('a.md', 'A');
      await writeSnapshotFile('b.md', 'B');
      await writeSnapshotImage('shared.png', <int>[7, 7, 7, 7]);
      final service = buildService(
        draftFor: (request, path) {
          if (path == 'a.md' || path == 'b.md') {
            final content = '$path ![[shared.png]]';
            return _draft(
              request: request,
              content: content,
              links: <ObsidianLinkTarget>[
                _imageLink(content, '![[shared.png]]', 'shared.png'),
              ],
            );
          }
          return _draft(request: request, content: '正文');
        },
      );
      final plan = await service.prepare(
        ObsidianPrepareRequest(
          source: _source,
          snapshot: snapshotOf(<String>['a.md', 'b.md', 'shared.png']),
        ),
      );
      final summary = await service.commit(ObsidianCommitRequest(plan: plan));

      expect(summary.outcome, ObsidianImportOutcome.completed);
      expect(summary.importedNotes, 2);
      expect(summary.savedImages, 2, reason: '按落库条数累计，不是文件数');
      final files = imagesDir.listSync().whereType<File>().toList();
      expect(files, hasLength(1), reason: '同一份字节只该存一次');

      final pattern = RegExp(r'!\[图片\]\((images/[^)]+)\)');
      final aTarget = pattern
          .firstMatch(
            (await database.getNoteById(_localId('a.md')))!.content,
          )!
          .group(1);
      final bTarget = pattern
          .firstMatch(
            (await database.getNoteById(_localId('b.md')))!.content,
          )!
          .group(1);
      expect(aTarget, bTarget);
    });

    test('不同目录同名图片各存一份，不互相覆盖', () async {
      await writeSnapshotFile('a.md', 'A');
      await writeSnapshotFile('b.md', 'B');
      await writeSnapshotImage(
        'x/p.png',
        <int>[1, 1, 1],
      );
      await writeSnapshotImage(
        'y/p.png',
        <int>[9, 9, 9],
      );
      final service = buildService(
        draftFor: (request, path) {
          if (path == 'a.md') {
            return _draft(
              request: request,
              content: 'A ![[x/p.png]]',
              links: <ObsidianLinkTarget>[
                _imageLink('A ![[x/p.png]]', '![[x/p.png]]', 'x/p.png'),
              ],
            );
          }
          if (path == 'b.md') {
            return _draft(
              request: request,
              content: 'B ![[y/p.png]]',
              links: <ObsidianLinkTarget>[
                _imageLink('B ![[y/p.png]]', '![[y/p.png]]', 'y/p.png'),
              ],
            );
          }
          return _draft(request: request, content: '正文');
        },
      );
      final plan = await service.prepare(
        ObsidianPrepareRequest(
          source: _source,
          snapshot: snapshotOf(<String>['a.md', 'b.md', 'x/p.png', 'y/p.png']),
        ),
      );
      final summary = await service.commit(ObsidianCommitRequest(plan: plan));

      expect(summary.outcome, ObsidianImportOutcome.completed);
      final files = imagesDir.listSync().whereType<File>().toList();
      expect(files, hasLength(2));
      final contents = <String>{
        for (final file in files) (await file.readAsBytes()).join(','),
      };
      expect(contents, <String>{'1,1,1', '9,9,9'});
    });

    test('图片退出来源会话后仍可读取', () async {
      await writeSnapshotFile('a.md', 'A');
      await writeSnapshotImage('keep.png', <int>[5, 4, 3]);
      final service = buildService(
        draftFor: (request, path) => _draft(
          request: request,
          content: 'A ![[keep.png]]',
          links: <ObsidianLinkTarget>[
            _imageLink('A ![[keep.png]]', '![[keep.png]]', 'keep.png'),
          ],
        ),
      );
      final plan = await service.prepare(
        ObsidianPrepareRequest(
          source: _source,
          snapshot: snapshotOf(<String>['a.md', 'keep.png']),
        ),
      );
      await service.commit(ObsidianCommitRequest(plan: plan));

      await snapshotRoot.delete(recursive: true);
      expect(snapshotRoot.existsSync(), isFalse);

      final note = (await database.getNoteById(_localId('a.md')))!;
      final target = RegExp(
        r'!\[图片\]\((images/[^)]+)\)',
      ).firstMatch(note.content)!.group(1)!;
      final saved =
          File('${imagesDir.path}/${target.substring('images/'.length)}');
      expect(saved.existsSync(), isTrue);
      expect(await saved.readAsBytes(), <int>[5, 4, 3]);
    });

    test('空范围提交：零新增、不推进修订号、不登记映射', () async {
      await writeSnapshotFile('a.md', 'A');
      final service = buildService(
        draftFor: (request, path) => _draft(request: request, content: '正文'),
      );
      final plan = await service.prepare(
        ObsidianPrepareRequest(
          source: _source,
          snapshot: snapshotOf(<String>['a.md']),
          onlySourceKeys: const <String>{},
        ),
      );
      final revisionBefore = DatabaseService.notesRevision;
      final summary = await service.commit(ObsidianCommitRequest(plan: plan));

      expect(summary.importedNotes, 0);
      expect(summary.outcome, ObsidianImportOutcome.allDuplicates);
      expect(DatabaseService.notesRevision, revisionBefore);
      expect(await registry.bindingsForSource(_sourceId), isEmpty);
    });
  });

  group('补图重试', () {
    test('缺图失败 → 刷新快照 → 只重试失败范围并补上图片', () async {
      await writeSnapshotFile('a.md', '缺图');
      await writeSnapshotFile('b.md', '好');
      final service = buildService(
        draftFor: (request, path) {
          if (path == 'a.md') {
            return _draft(
              request: request,
              content: '缺图 ![[missing.png]]',
              links: <ObsidianLinkTarget>[
                _imageLink(
                  '缺图 ![[missing.png]]',
                  '![[missing.png]]',
                  'missing.png',
                ),
              ],
            );
          }
          return _draft(request: request, content: '正文');
        },
      );
      final plan = await service.prepare(
        ObsidianPrepareRequest(
          source: _source,
          snapshot: snapshotOf(<String>['a.md', 'b.md']),
        ),
      );
      final first = await service.commit(ObsidianCommitRequest(plan: plan));
      expect(first.importedNotes, 1, reason: 'b.md 不该被 a.md 的缺图连坐');
      expect(first.failedSourceKeys, <String>['$_sourceId|a.md']);

      // 用户把缺的图片补进 vault 后刷新快照：a.md 本身没变。
      await writeSnapshotImage('missing.png', <int>[2, 4, 6]);
      final refreshed = snapshotOf(<String>['a.md', 'b.md', 'missing.png']);
      final rebind = rebindPlan(plan: plan, snapshot: refreshed);
      expect(rebind.requiresPreview, isEmpty);
      final retry = retrySourceKeysAfterRebind(
        plan: plan,
        rebind: rebind,
        failedSourceKeys: first.failedSourceKeys,
      );
      expect(retry, <String>{'$_sourceId|a.md'});

      final retried = await service.prepare(
        ObsidianPrepareRequest(
          source: _source,
          snapshot: refreshed,
          onlySourceKeys: retry,
        ),
      );
      expect(retried.noteCount, 1);
      final second = await service.commit(ObsidianCommitRequest(plan: retried));
      expect(second.outcome, ObsidianImportOutcome.completed);
      expect(second.importedNotes, 1);
      expect(second.savedImages, 1);

      final note = (await database.getNoteById(_localId('a.md')))!;
      expect(note.content, contains('![图片](images/'));
      expect(note.content, isNot(contains('![[missing.png]]')));
    });

    test('源文变了的记录进 requiresPreview，不进重试集合', () async {
      await writeSnapshotFile('a.md', '缺图');
      final service = buildService(
        draftFor: (request, path) => _draft(
          request: request,
          content: '缺图 ![[missing.png]]',
          links: <ObsidianLinkTarget>[
            _imageLink(
              '缺图 ![[missing.png]]',
              '![[missing.png]]',
              'missing.png',
            ),
          ],
        ),
      );
      final plan = await service.prepare(
        ObsidianPrepareRequest(
          source: _source,
          snapshot: snapshotOf(<String>['a.md']),
        ),
      );
      final first = await service.commit(ObsidianCommitRequest(plan: plan));
      expect(first.failedSourceKeys, <String>['$_sourceId|a.md']);

      final refreshed = snapshotOf(
        <String>['a.md'],
        fingerprints: <String, String>{'a.md': 'fp-changed'},
      );
      final rebind = rebindPlan(plan: plan, snapshot: refreshed);
      expect(rebind.requiresPreview, <String>{'$_sourceId|a.md'});
      expect(
        retrySourceKeysAfterRebind(
          plan: plan,
          rebind: rebind,
          failedSourceKeys: first.failedSourceKeys,
        ),
        isEmpty,
        reason: '源文变了必须重新预览，不能直接重试旧解析结果',
      );
    });
  });

  // 首轮独立审查（build/review/obs02_independent_review_test.dart）抓到的五个
  // 缺陷，逐条转成正式回归。样本用的是真实契约输入：缺图就是 missing、没有
  // resolvedRelativePath，不是「造一个不存在的源路径」。
  group('返修回归：独立审查样本', () {
    test('BR-01 缺图是失败而不是成功：missing 媒体让该条不写库', () async {
      const content = 'Body ![[missing.png]]';
      await writeSnapshotFile('a.md', content);
      final service = buildService(
        draftFor: (request, path) => _draft(
          request: request,
          content: content,
          links: <ObsidianLinkTarget>[
            _mediaLink(content, '![[missing.png]]', 'missing.png'),
          ],
        ),
      );
      final plan = await service.prepare(
        ObsidianPrepareRequest(
          source: _source,
          snapshot: snapshotOf(<String>['a.md']),
        ),
      );
      final summary = await service.commit(ObsidianCommitRequest(plan: plan));

      expect(summary.importedNotes, 0);
      expect(summary.failedSourceKeys, <String>['$_sourceId|a.md']);
      expect(summary.missingImages, 1);
      expect(summary.outcome, ObsidianImportOutcome.failed);
      expect(await rawRows(_localId('a.md')), isEmpty);
    });

    test('BR-01 外链与首版不支持的附件不算缺图', () async {
      const content = '外链 ![](https://example.com/x.png) 附件 ![[doc.pdf]]';
      await writeSnapshotFile('a.md', content);
      final service = buildService(
        draftFor: (request, path) => _draft(
          request: request,
          content: content,
          links: <ObsidianLinkTarget>[
            _mediaLink(
              content,
              '![](https://example.com/x.png)',
              'https://example.com/x.png',
              kind: ObsidianLinkKind.markdownImage,
              resolution: ObsidianLinkResolution.external,
            ),
            _mediaLink(
              content,
              '![[doc.pdf]]',
              'doc.pdf',
              resolution: ObsidianLinkResolution.unsupported,
            ),
          ],
          diagnostics: <ObsidianImportDiagnostic>[
            ObsidianImportDiagnostic(
              code: ObsidianDiagnosticCode.unsupportedAttachment,
              message: 'PDF 附件首版不支持',
              sourceKey: '$_sourceId|a.md',
              relativePath: _path('a.md'),
            ),
          ],
        ),
      );
      final plan = await service.prepare(
        ObsidianPrepareRequest(
          source: _source,
          snapshot: snapshotOf(<String>['a.md']),
        ),
      );
      final summary = await service.commit(ObsidianCommitRequest(plan: plan));

      expect(summary.outcome, ObsidianImportOutcome.completed);
      expect(summary.importedNotes, 1);
      expect(summary.missingImages, 0);
      expect(summary.failedSourceKeys, isEmpty);
      expect(summary.unsupportedItems, 1);
      final note = (await database.getNoteById(_localId('a.md')))!;
      expect(note.content, contains('![](https://example.com/x.png)'));
      expect(note.content, contains('![[doc.pdf]]'));
    });

    test('BR-01 只有缺图的笔记也报失败，不被当成空笔记略过', () async {
      const content = '![[missing.png]]';
      await writeSnapshotFile('a.md', content);
      final service = buildService(
        draftFor: (request, path) => _draft(
          request: request,
          content: content,
          links: <ObsidianLinkTarget>[
            _mediaLink(content, '![[missing.png]]', 'missing.png'),
          ],
        ),
      );
      final plan = await service.prepare(
        ObsidianPrepareRequest(
          source: _source,
          snapshot: snapshotOf(<String>['a.md']),
        ),
      );
      expect(
        plan.diagnostics.any(
          (diagnostic) =>
              diagnostic.code == ObsidianDiagnosticCode.imageMissing &&
              diagnostic.severity == ObsidianDiagnosticSeverity.error,
        ),
        isTrue,
        reason: '缺图要在 prepare 阶段就留下错误级诊断',
      );

      final summary = await service.commit(ObsidianCommitRequest(plan: plan));
      expect(summary.importedNotes, 0);
      expect(summary.failedSourceKeys, <String>['$_sourceId|a.md']);
      expect(summary.missingImages, 1);
      expect(summary.outcome, ObsidianImportOutcome.failed);
    });

    test('BR-01 补上图片后重新 prepare 能导入', () async {
      const content = 'Body ![[missing.png]]';
      await writeSnapshotFile('a.md', content);
      final service = buildService(
        draftFor: (request, path) {
          // 模拟真实解析器：先在快照索引里找图，找不到才是 missing。
          final found = request.index.exact('missing.png') != null;
          return _draft(
            request: request,
            content: content,
            links: <ObsidianLinkTarget>[
              _mediaLink(
                content,
                '![[missing.png]]',
                'missing.png',
                resolution: found
                    ? ObsidianLinkResolution.resolved
                    : ObsidianLinkResolution.missing,
                resolvedPath: found ? 'missing.png' : null,
              ),
            ],
          );
        },
      );
      final first = await service.prepare(
        ObsidianPrepareRequest(
          source: _source,
          snapshot: snapshotOf(<String>['a.md']),
        ),
      );
      final failed = await service.commit(ObsidianCommitRequest(plan: first));
      expect(failed.failedSourceKeys, <String>['$_sourceId|a.md']);

      await writeSnapshotImage('missing.png', <int>[7, 8, 9]);
      final retried = await service.prepare(
        ObsidianPrepareRequest(
          source: _source,
          snapshot: snapshotOf(<String>['a.md', 'missing.png']),
          onlySourceKeys: <String>{'$_sourceId|a.md'},
        ),
      );
      expect(retried.noteCount, 1);
      final second = await service.commit(ObsidianCommitRequest(plan: retried));
      expect(second.outcome, ObsidianImportOutcome.completed);
      expect(second.importedNotes, 1);
      expect(second.missingImages, 0);

      final note = (await database.getNoteById(_localId('a.md')))!;
      expect(note.content, contains('![图片](images/'));
      expect(note.content, isNot(contains('![[missing.png]]')));
    });

    test('BR-02 准备阶段读取失败贯穿最终结果', () async {
      await writeSnapshotFile('a.md', 'A');
      final service = buildService(
        draftFor: (request, path) => _draft(request: request, content: '正文'),
      );
      final plan = await service.prepare(
        ObsidianPrepareRequest(
          source: _source,
          snapshot: snapshotOf(<String>['a.md', 'unreadable.md']),
        ),
      );
      expect(
        plan.diagnostics.any(
          (diagnostic) =>
              diagnostic.code == ObsidianDiagnosticCode.fileUnreadable,
        ),
        isTrue,
      );

      final summary = await service.commit(ObsidianCommitRequest(plan: plan));
      expect(summary.outcome, ObsidianImportOutcome.partial);
      expect(summary.importedNotes, 1);
      expect(summary.failedNotes, 1);
      expect(summary.failedSourceKeys, <String>['$_sourceId|unreadable.md']);
      expect(await rawRows(_localId('a.md')), hasLength(1));
      expect(await rawRows(_localId('unreadable.md')), isEmpty);
    });

    test('BR-02 读取失败的记录能按 key 重新读取', () async {
      await writeSnapshotFile('a.md', 'A');
      final service = buildService(
        draftFor: (request, path) => _draft(request: request, content: '正文'),
      );
      final snapshot = snapshotOf(<String>['a.md', 'unreadable.md']);
      final plan = await service.prepare(
        ObsidianPrepareRequest(source: _source, snapshot: snapshot),
      );
      final first = await service.commit(ObsidianCommitRequest(plan: plan));
      expect(first.failedSourceKeys, <String>['$_sourceId|unreadable.md']);

      // 用户处理好文件后，重试只需要把失败的那条重新读一遍。
      await writeSnapshotFile('unreadable.md', 'U');
      final retried = await service.prepare(
        ObsidianPrepareRequest(
          source: _source,
          snapshot: snapshot,
          onlySourceKeys: <String>{'$_sourceId|unreadable.md'},
        ),
      );
      expect(retried.noteCount, 1);
      final second = await service.commit(ObsidianCommitRequest(plan: retried));
      expect(second.outcome, ObsidianImportOutcome.completed);
      expect(second.importedNotes, 1);
      expect(await rawRows(_localId('unreadable.md')), hasLength(1));
    });

    test('BR-03 失败目标的引用保留原文，不造悬空 ID 与假关系', () async {
      await writeSnapshotFile('a.md', '[[b]]');
      await writeSnapshotFile('b.md', 'B ![[missing.png]]');
      final service = buildService(
        draftFor: (request, path) {
          if (path == 'a.md') {
            return _draft(
              request: request,
              content: '[[b]]',
              links: <ObsidianLinkTarget>[
                _noteLink('[[b]]', '[[b]]', 'b.md'),
              ],
            );
          }
          const content = 'B ![[missing.png]]';
          return _draft(
            request: request,
            content: content,
            links: <ObsidianLinkTarget>[
              _mediaLink(content, '![[missing.png]]', 'missing.png'),
            ],
          );
        },
      );
      final plan = await service.prepare(
        ObsidianPrepareRequest(
          source: _source,
          snapshot: snapshotOf(<String>['a.md', 'b.md']),
        ),
      );
      final summary = await service.commit(ObsidianCommitRequest(plan: plan));

      expect(summary.importedNotes, 1);
      expect(summary.failedNotes, 1);
      expect(summary.outcome, ObsidianImportOutcome.partial);

      final aRow = (await rawRows(_localId('a.md'))).single;
      expect(aRow['content'], contains('[[b]]'));
      expect(
        aRow['content'],
        isNot(contains(_localId('b.md'))),
        reason: '目标没写进库，本地 ID 点不到任何东西',
      );
      final relations = aRow['relations'] is String
          ? (jsonDecode(aRow['relations']! as String) as List<dynamic>)
          : const <dynamic>[];
      expect(
        relations.cast<Map<String, dynamic>>().any(
              (relation) => relation['relatedMemoId'] == _localId('b.md'),
            ),
        isFalse,
      );
      expect(
        summary.diagnostics.any(
          (diagnostic) =>
              diagnostic.code == ObsidianDiagnosticCode.linkMissing &&
              diagnostic.sourceKey == '$_sourceId|a.md',
        ),
        isTrue,
        reason: '保留原引用时要给出诊断，不能静默',
      );
    });

    test('BR-03 目标在 prepare 后进了回收站：保留原引用，不写悬空边', () async {
      final existingId = _localId('existing.md');
      await db.insert(
        'notes',
        Note(
          id: existingId,
          content: '已有笔记',
          createdAt: DateTime(2026),
          updatedAt: DateTime(2026),
        ).toMap(),
      );
      await writeSnapshotFile('a.md', '去 [[existing]]');
      final service = buildService(
        draftFor: (request, path) => _draft(
          request: request,
          content: '去 [[existing]]',
          links: <ObsidianLinkTarget>[
            _noteLink('去 [[existing]]', '[[existing]]', 'existing.md'),
          ],
        ),
      );
      final plan = await service.prepare(
        ObsidianPrepareRequest(
          source: _source,
          snapshot: snapshotOf(<String>['a.md']),
        ),
      );
      // prepare 之后、commit 之前目标被软删：它已不是「有效本地笔记」。
      await db.update(
        'notes',
        <String, Object?>{'rowStatus': 'DELETED'},
        where: 'id = ?',
        whereArgs: <Object?>[existingId],
      );

      final summary = await service.commit(ObsidianCommitRequest(plan: plan));
      expect(summary.importedNotes, 1);
      final aRow = (await rawRows(_localId('a.md'))).single;
      expect(aRow['content'], contains('[[existing]]'));
      expect(aRow['content'], isNot(contains(existingId)));
      final relations = aRow['relations'] is String
          ? (jsonDecode(aRow['relations']! as String) as List<dynamic>)
          : const <dynamic>[];
      expect(
        relations.cast<Map<String, dynamic>>().any(
              (relation) => relation['relatedMemoId'] == existingId,
            ),
        isFalse,
      );
      expect(await rawRows(existingId), hasLength(1));
      expect((await rawRows(existingId)).single['rowStatus'], 'DELETED');
    });

    test('BR-03 只重试失败子集：已存在的目标仍改成本地引用并补双向关系', () async {
      await writeSnapshotFile('a.md', 'A');
      const bContent = '回到 [[a]] ![[img.png]]';
      await writeSnapshotFile('b.md', bContent);
      final service = buildService(
        draftFor: (request, path) {
          if (path == 'a.md') {
            return _draft(request: request, content: 'A');
          }
          final found = request.index.exact('img.png') != null;
          return _draft(
            request: request,
            content: bContent,
            links: <ObsidianLinkTarget>[
              _noteLink(bContent, '[[a]]', 'a.md'),
              _mediaLink(
                bContent,
                '![[img.png]]',
                'img.png',
                resolution: found
                    ? ObsidianLinkResolution.resolved
                    : ObsidianLinkResolution.missing,
                resolvedPath: found ? 'img.png' : null,
              ),
            ],
          );
        },
      );
      final snapshot = snapshotOf(<String>['a.md', 'b.md']);
      final first = await service.prepare(
        ObsidianPrepareRequest(source: _source, snapshot: snapshot),
      );
      final firstSummary = await service.commit(
        ObsidianCommitRequest(plan: first),
      );
      expect(firstSummary.importedNotes, 1);
      expect(firstSummary.failedSourceKeys, <String>['$_sourceId|b.md']);

      await writeSnapshotImage('img.png', <int>[9, 9, 9]);
      final refreshed = snapshotOf(<String>['a.md', 'b.md', 'img.png']);
      final retried = await service.prepare(
        ObsidianPrepareRequest(
          source: _source,
          snapshot: refreshed,
          onlySourceKeys: <String>{'$_sourceId|b.md'},
        ),
      );
      final second = await service.commit(ObsidianCommitRequest(plan: retried));
      expect(second.outcome, ObsidianImportOutcome.completed);
      expect(second.importedNotes, 1);

      final bRow = (await rawRows(_localId('b.md'))).single;
      final aId = _localId('a.md');
      expect(bRow['content'], contains('[[$aId?text=a]]'));
      expect(bRow['content'], contains('![图片](images/'));

      final aRelations = jsonDecode(
        (await rawRows(aId)).single['relations']! as String,
      ) as List<dynamic>;
      expect(
        aRelations.cast<Map<String, dynamic>>().any(
              (relation) =>
                  relation['type'] == 'REFERENCED_BY' &&
                  relation['memoId'] == _localId('b.md') &&
                  relation['relatedMemoId'] == aId,
            ),
        isTrue,
      );
    });

    test('BR-04 跳过已存在笔记时不能删掉它引用的图片', () async {
      const content = 'Body ![[a.png]]';
      final bytes = <int>[1, 2, 3, 4, 5];
      await writeSnapshotFile('a.md', content);
      await writeSnapshotImage('a.png', bytes);
      final service = buildService(
        draftFor: (request, path) => _draft(
          request: request,
          content: content,
          links: <ObsidianLinkTarget>[
            _imageLink(content, '![[a.png]]', 'a.png'),
          ],
        ),
      );

      final plan = await service.prepare(
        ObsidianPrepareRequest(
          source: _source,
          snapshot: snapshotOf(<String>['a.md', 'a.png']),
        ),
      );

      // 先有一条「已提交」的笔记引用这个内容寻址图片，再把文件删掉，模拟
      // 「prepare 之后文件被清理、commit 补拷」的时序。
      final initial = await persistObsidianAttachments(
        sourceRoot: snapshotRoot,
        imagesDir: imagesDir,
        sourceRelativePaths: <String>['a.png'],
      );
      final local = initial.copies.single.localRelativePath;
      final stored = File(p.join(imagesDir.path, p.basename(local)));
      await stored.delete();
      await db.insert(
        'notes',
        Note(
          id: _localId('a.md'),
          content: '![图片]($local)',
          createdAt: DateTime(2026),
          updatedAt: DateTime(2026),
        ).toMap(),
      );

      final summary = await service.commit(ObsidianCommitRequest(plan: plan));
      expect(summary.importedNotes, 0);
      expect(await stored.exists(), isTrue, reason: '已有行还引用着 $local');
    });

    test('BR-04 事务失败时同样保留已有行引用的图片', () async {
      const content = 'Body ![[a.png]]';
      final bytes = <int>[1, 2, 3, 4, 5];
      await writeSnapshotFile('a.md', content);
      await writeSnapshotImage('a.png', bytes);
      final service = buildService(
        draftFor: (request, path) => path == 'a.md'
            ? _draft(
                request: request,
                content: content,
                links: <ObsidianLinkTarget>[
                  _imageLink(content, '![[a.png]]', 'a.png'),
                ],
              )
            : _draft(request: request, content: 'C'),
      );

      await writeSnapshotFile('c.md', 'C');
      final plan = await service.prepare(
        ObsidianPrepareRequest(
          source: _source,
          snapshot: snapshotOf(<String>['a.md', 'c.md', 'a.png']),
        ),
      );

      final initial = await persistObsidianAttachments(
        sourceRoot: snapshotRoot,
        imagesDir: imagesDir,
        sourceRelativePaths: <String>['a.png'],
      );
      final local = initial.copies.single.localRelativePath;
      final stored = File(p.join(imagesDir.path, p.basename(local)));
      await stored.delete();
      await db.insert(
        'notes',
        Note(
          id: _localId('a.md'),
          content: '![图片]($local)',
          createdAt: DateTime(2026),
          updatedAt: DateTime(2026),
        ).toMap(),
      );

      const triggerName = 'obs_fail_br04';
      await db.execute(
        'CREATE TRIGGER $triggerName BEFORE INSERT ON notes '
        "WHEN NEW.id = '${_localId('c.md')}' "
        "BEGIN SELECT RAISE(ABORT, '模拟写入失败'); END",
      );
      addTearDown(() async {
        await db.execute('DROP TRIGGER IF EXISTS $triggerName');
      });

      final summary = await service.commit(ObsidianCommitRequest(plan: plan));
      expect(summary.outcome, ObsidianImportOutcome.failed);
      expect(await stored.exists(), isTrue, reason: '整批回滚也不能动旧笔记在用的图');
    });

    test('BR-05 等长坏文件不能被静默复用', () async {
      await writeSnapshotImage('a.png', <int>[1, 2, 3]);
      final initial = await persistObsidianAttachments(
        sourceRoot: snapshotRoot,
        imagesDir: imagesDir,
        sourceRelativePaths: <String>['a.png'],
      );
      final target = File(
        p.join(
          imagesDir.path,
          p.basename(initial.copies.single.localRelativePath),
        ),
      );
      await target.writeAsBytes(<int>[4, 5, 6]);

      final second = await persistObsidianAttachments(
        sourceRoot: snapshotRoot,
        imagesDir: imagesDir,
        sourceRelativePaths: <String>['a.png'],
      );
      expect(second.failures, isNotEmpty);
      expect(await target.readAsBytes(), <int>[4, 5, 6]);
    });

    test('BR-05 同字节复用仍然成功且不重写', () async {
      await writeSnapshotImage('a.png', <int>[1, 2, 3]);
      final initial = await persistObsidianAttachments(
        sourceRoot: snapshotRoot,
        imagesDir: imagesDir,
        sourceRelativePaths: <String>['a.png'],
      );
      expect(initial.copies.single.created, isTrue);

      final second = await persistObsidianAttachments(
        sourceRoot: snapshotRoot,
        imagesDir: imagesDir,
        sourceRelativePaths: <String>['a.png'],
      );
      expect(second.failures, isEmpty);
      expect(second.copies.single.created, isFalse);
      expect(
        second.copies.single.localRelativePath,
        initial.copies.single.localRelativePath,
      );
    });
  });

  group('返修回归：第二轮衔接样本', () {
    /// 模拟真实解析器：按快照索引决定图片是不是 missing。
    ObsidianNoteDraft missingAwareDraft(
      ObsidianParseRequest request,
      String content,
      String raw,
      String target,
    ) {
      final found = request.index.exact(target) != null;
      return _draft(
        request: request,
        content: content,
        links: <ObsidianLinkTarget>[
          _mediaLink(
            content,
            raw,
            target,
            resolution: found
                ? ObsidianLinkResolution.resolved
                : ObsidianLinkResolution.missing,
            resolvedPath: found ? target : null,
          ),
        ],
      );
    }

    test('BRR-01 缺图失败能经公开 rebind 流程重试并补上一条', () async {
      const content = 'Body ![[missing.png]]';
      await writeSnapshotFile('a.md', content);
      final service = buildService(
        draftFor: (request, path) => missingAwareDraft(
          request,
          content,
          '![[missing.png]]',
          'missing.png',
        ),
      );

      final first = await service.prepare(
        ObsidianPrepareRequest(
          source: _source,
          snapshot: snapshotOf(<String>['a.md']),
        ),
      );
      // 失败身份必须留在计划里，指纹可核对；页面才不会丢掉范围。
      final retained = first.drafts.single;
      expect(retained.sourceKey, '$_sourceId|a.md');
      expect(retained.fileFingerprint, 'fp-a.md');

      final summary = await service.commit(ObsidianCommitRequest(plan: first));
      expect(summary.failedSourceKeys, <String>['$_sourceId|a.md']);
      expect(summary.missingImages, 1);
      expect(summary.importedNotes, 0);

      await writeSnapshotImage('missing.png', <int>[1, 2, 3]);
      final fresh = snapshotOf(<String>['a.md', 'missing.png']);
      final rebound = rebindPlan(plan: first, snapshot: fresh);
      expect(rebound.requiresPreview, isEmpty);
      expect(
        retrySourceKeysAfterRebind(
          plan: first,
          rebind: rebound,
          failedSourceKeys: summary.failedSourceKeys,
        ),
        <String>{'$_sourceId|a.md'},
      );

      final retry = retrySourceKeysAfterRebind(
        plan: first,
        rebind: rebound,
        failedSourceKeys: summary.failedSourceKeys,
      );
      final plan = await service.prepare(
        ObsidianPrepareRequest(
          source: _source,
          snapshot: fresh,
          onlySourceKeys: retry,
        ),
      );
      expect(plan.drafts, hasLength(1));
      final done = await service.commit(ObsidianCommitRequest(plan: plan));
      expect(done.importedNotes, 1);
      expect(done.savedImages, 1);
      expect(
        (await rawRows(_localId('a.md'))).single['content'],
        contains('![图片](images/'),
      );
    });

    test('BRR-01 源文变了仍要求重新预览，不进重试集合', () async {
      const content = 'Body ![[missing.png]]';
      await writeSnapshotFile('a.md', content);
      final service = buildService(
        draftFor: (request, path) => missingAwareDraft(
          request,
          content,
          '![[missing.png]]',
          'missing.png',
        ),
      );
      final first = await service.prepare(
        ObsidianPrepareRequest(
          source: _source,
          snapshot: snapshotOf(<String>['a.md']),
        ),
      );
      final summary = await service.commit(ObsidianCommitRequest(plan: first));
      await writeSnapshotFile('a.md', '正文改过了');
      final fresh = snapshotOf(
        <String>['a.md'],
        fingerprints: <String, String>{'a.md': 'fp-changed'},
      );
      final rebound = rebindPlan(plan: first, snapshot: fresh);
      expect(rebound.requiresPreview, <String>{'$_sourceId|a.md'});
      expect(
        retrySourceKeysAfterRebind(
          plan: first,
          rebind: rebound,
          failedSourceKeys: summary.failedSourceKeys,
        ),
        isEmpty,
      );
    });

    test('BRR-01 读取失败的记录保留身份，补文件后可经公开流程重试', () async {
      final service = buildService(
        draftFor: (request, path) =>
            _draft(request: request, content: '补上以后读到的正文'),
      );
      final first = await service.prepare(
        ObsidianPrepareRequest(
          source: _source,
          snapshot: snapshotOf(<String>['unreadable.md']),
        ),
      );
      expect(first.drafts.map((draft) => draft.relativePath.value), <String>[
        'unreadable.md',
      ]);
      expect(
        first.diagnostics.map((diagnostic) => diagnostic.code),
        contains(ObsidianDiagnosticCode.fileUnreadable),
      );
      final summary = await service.commit(ObsidianCommitRequest(plan: first));
      expect(summary.failedSourceKeys, <String>['$_sourceId|unreadable.md']);
      expect(summary.failedNotes, 1);

      await writeSnapshotFile('unreadable.md', '补上以后读到的正文');
      final fresh = snapshotOf(<String>['unreadable.md']);
      final rebound = rebindPlan(plan: first, snapshot: fresh);
      expect(rebound.requiresPreview, isEmpty);
      final retry = retrySourceKeysAfterRebind(
        plan: first,
        rebind: rebound,
        failedSourceKeys: summary.failedSourceKeys,
      );
      expect(retry, <String>{'$_sourceId|unreadable.md'});
      final plan = await service.prepare(
        ObsidianPrepareRequest(
          source: _source,
          snapshot: fresh,
          onlySourceKeys: retry,
        ),
      );
      final done = await service.commit(ObsidianCommitRequest(plan: plan));
      expect(done.importedNotes, 1);
      expect(
        (await rawRows(_localId('unreadable.md'))).single['content'],
        contains('补上以后读到的正文'),
      );
    });

    test('BRR-02 关闭图片导入：正文照常导入，图片语法保留，不计缺图', () async {
      const content = 'Body ![[missing.png]]';
      await writeSnapshotFile('a.md', content);
      final service = buildService(
        draftFor: (request, path) => _draft(
          request: request,
          content: content,
          links: <ObsidianLinkTarget>[
            _mediaLink(content, '![[missing.png]]', 'missing.png'),
          ],
        ),
      );
      final plan = await service.prepare(
        ObsidianPrepareRequest(
          source: _source,
          snapshot: snapshotOf(<String>['a.md']),
          options: const ObsidianImportOptions(importImages: false),
        ),
      );
      expect(plan.drafts, hasLength(1));
      expect(
        plan.diagnostics.where(
          (diagnostic) =>
              diagnostic.code == ObsidianDiagnosticCode.imageMissing,
        ),
        isEmpty,
      );
      final summary = await service.commit(ObsidianCommitRequest(plan: plan));
      expect(summary.importedNotes, 1);
      expect(summary.failedNotes, 0);
      expect(summary.missingImages, 0);
      expect(summary.outcome, ObsidianImportOutcome.completed);
      final stored =
          (await rawRows(_localId('a.md'))).single['content']! as String;
      expect(stored, contains('![[missing.png]]'));
      expect(
        imagesDir.existsSync() && imagesDir.listSync().isNotEmpty,
        isFalse,
      );
    });

    test('BRR-03 源图片消失后重导：判重复而不是失败', () async {
      const content = 'Body ![[a.png]]';
      await writeSnapshotFile('a.md', content);
      await writeSnapshotImage('a.png', <int>[1, 2, 3]);
      final service = buildService(
        draftFor: (request, path) =>
            missingAwareDraft(request, content, '![[a.png]]', 'a.png'),
      );
      final first = await service.prepare(
        ObsidianPrepareRequest(
          source: _source,
          snapshot: snapshotOf(<String>['a.md', 'a.png']),
        ),
      );
      expect(
        (await service.commit(ObsidianCommitRequest(plan: first)))
            .importedNotes,
        1,
      );

      await File(p.join(snapshotRoot.path, 'a.png')).delete();
      final repeat = await service.prepare(
        ObsidianPrepareRequest(
          source: _source,
          snapshot: snapshotOf(<String>['a.md']),
        ),
      );
      final summary = await service.commit(
        ObsidianCommitRequest(plan: repeat),
      );
      expect(summary.failedNotes, 0);
      expect(summary.skippedDuplicates, 1);
      expect(summary.missingImages, 0);
      expect(await rawRows(_localId('a.md')), hasLength(1));
      // 本地已复制的图片仍有效，被判重时不该被清理。
      expect(imagesDir.listSync().whereType<File>(), hasLength(1));
    });

    test('BRR-03 软删的笔记在源图消失后重导仍是重复，不复活', () async {
      const content = 'Body ![[a.png]]';
      await writeSnapshotFile('a.md', content);
      await writeSnapshotImage('a.png', <int>[1, 2, 3]);
      final service = buildService(
        draftFor: (request, path) =>
            missingAwareDraft(request, content, '![[a.png]]', 'a.png'),
      );
      final first = await service.prepare(
        ObsidianPrepareRequest(
          source: _source,
          snapshot: snapshotOf(<String>['a.md', 'a.png']),
        ),
      );
      await service.commit(ObsidianCommitRequest(plan: first));
      await db.update(
        'notes',
        <String, Object?>{'rowStatus': 'DELETED'},
        where: 'id = ?',
        whereArgs: <Object?>[_localId('a.md')],
      );
      await File(p.join(snapshotRoot.path, 'a.png')).delete();

      final repeat = await service.prepare(
        ObsidianPrepareRequest(
          source: _source,
          snapshot: snapshotOf(<String>['a.md']),
        ),
      );
      expect(repeat.duplicates.single.kind, ObsidianDuplicateKind.exact);
      final summary = await service.commit(
        ObsidianCommitRequest(plan: repeat),
      );
      expect(summary.failedNotes, 0);
      expect(summary.skippedDuplicates, 1);
      expect((await rawRows(_localId('a.md'))).single['rowStatus'], 'DELETED');
    });

    test('BRR-03 本地改过的笔记在源图消失后重导：保留编辑，不报失败', () async {
      const content = 'Body ![[a.png]]';
      await writeSnapshotFile('a.md', content);
      await writeSnapshotImage('a.png', <int>[1, 2, 3]);
      final service = buildService(
        draftFor: (request, path) =>
            missingAwareDraft(request, content, '![[a.png]]', 'a.png'),
      );
      final first = await service.prepare(
        ObsidianPrepareRequest(
          source: _source,
          snapshot: snapshotOf(<String>['a.md', 'a.png']),
        ),
      );
      await service.commit(ObsidianCommitRequest(plan: first));
      await db.update(
        'notes',
        <String, Object?>{'content': '# a\n\n我自己改的'},
        where: 'id = ?',
        whereArgs: <Object?>[_localId('a.md')],
      );
      await File(p.join(snapshotRoot.path, 'a.png')).delete();

      final repeat = await service.prepare(
        ObsidianPrepareRequest(
          source: _source,
          snapshot: snapshotOf(<String>['a.md']),
        ),
      );
      expect(repeat.duplicates.single.kind, ObsidianDuplicateKind.localEdited);
      final summary = await service.commit(
        ObsidianCommitRequest(plan: repeat),
      );
      expect(summary.failedNotes, 0);
      expect(summary.skippedDuplicates, 1);
      expect(
        (await rawRows(_localId('a.md'))).single['content'],
        contains('我自己改的'),
      );
    });

    test('BRR-03 缺图只计本次真正待导入的记录', () async {
      const content = 'Body ![[a.png]]';
      await writeSnapshotFile('a.md', content);
      await writeSnapshotImage('a.png', <int>[1, 2, 3]);
      await writeSnapshotFile('b.md', '新记录 ![[gone.png]]');
      final service = buildService(
        draftFor: (request, path) {
          if (request.identity.relativePath.value == 'b.md') {
            return missingAwareDraft(
              request,
              '新记录 ![[gone.png]]',
              '![[gone.png]]',
              'gone.png',
            );
          }
          return missingAwareDraft(request, content, '![[a.png]]', 'a.png');
        },
      );
      final first = await service.prepare(
        ObsidianPrepareRequest(
          source: _source,
          snapshot: snapshotOf(<String>['a.md', 'a.png', 'b.md']),
        ),
      );
      final firstSummary = await service.commit(
        ObsidianCommitRequest(plan: first),
      );
      expect(firstSummary.importedNotes, 1);
      await File(p.join(snapshotRoot.path, 'a.png')).delete();

      final repeat = await service.prepare(
        ObsidianPrepareRequest(
          source: _source,
          snapshot: snapshotOf(<String>['a.md', 'b.md']),
        ),
      );
      final summary = await service.commit(
        ObsidianCommitRequest(plan: repeat),
      );
      expect(summary.skippedDuplicates, 1);
      expect(summary.failedSourceKeys, <String>['$_sourceId|b.md']);
      expect(summary.missingImages, 1);
      expect(summary.importedNotes, 0);
    });
  });
}
