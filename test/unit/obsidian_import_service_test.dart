// OBS-02 · Obsidian 导入的持久化服务
//
// 真 SQLite（sqflite_common_ffi 内存库）+ 真实临时目录 + 注入的假解析回调。
// 真实解析器由 OBS-04 集成，这里只验 B 的责任：查重、附件落盘、事务关系、
// 失败回滚与 summary 口径。
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/models/obsidian_import_models.dart';
import 'package:inkpaper/services/database_service.dart';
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
      expect(plan.noteCount, 1);
      expect(
        plan.diagnostics.map((diagnostic) => diagnostic.code),
        contains(ObsidianDiagnosticCode.fileUnreadable),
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
}
