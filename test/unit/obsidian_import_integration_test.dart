import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/models/obsidian_import_models.dart';
import 'package:inkpaper/services/backup_archive_service.dart';
import 'package:inkpaper/services/database_service.dart';
import 'package:inkpaper/services/obsidian_import_contract.dart';
import 'package:inkpaper/services/obsidian_import_service.dart';
import 'package:inkpaper/services/obsidian_local_id.dart';
import 'package:inkpaper/services/obsidian_markdown_parser.dart';
import 'package:inkpaper/services/obsidian_source_registry_store.dart';
import 'package:inkpaper/services/obsidian_staging_reader.dart';
import 'package:inkpaper/utils/note_reference.dart';
import 'package:inkpaper/utils/thumb_cache.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

final _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGNgWOUGAAGeAPFZzf6KAAAAAElFTkSuQmCC',
);

void main() {
  late Directory sandbox;
  late Directory vault;
  late Directory images;
  late Database db;
  late DatabaseService database;
  late SqliteObsidianSourceRegistry registry;
  late ObsidianImportSource source;
  late LocalObsidianImportService service;

  final openedDatabases = <Database>[];

  Future<Database> openDatabaseAt(String path) async {
    // Keep real SQLite I/O without scheduling a separate FFI worker.
    final db = await databaseFactoryFfiNoIsolate.openDatabase(
      path,
      options: OpenDatabaseOptions(
        version: DatabaseService.schemaVersion,
        onCreate: (db, _) => DatabaseService.createSchema(db),
      ),
    );
    openedDatabases.add(db);
    return db;
  }

  void testWithDatabase(
    String description,
    Future<void> Function() body, {
    Timeout? timeout,
  }) {
    Future<void> run() async {
      sqfliteFfiInit();
      final directory =
          await Directory.systemTemp.createTemp('obsidian_combined_');
      sandbox = directory;
      try {
        vault = await Directory(p.join(sandbox.path, 'vault')).create();
        images = Directory(p.join(sandbox.path, 'images'));
        db = await openDatabaseAt(p.join(sandbox.path, 'notes.db'));
        DatabaseService.debugOverrideDatabase(db);
        database = DatabaseService();
        registry = SqliteObsidianSourceRegistry(database: database);
        source = ObsidianImportSource(sourceId: 'vault-a', displayName: '合成库');
        service = LocalObsidianImportService(
          database: database,
          registry: registry,
          parseMarkdown: const ObsidianMarkdownParserImpl().parse,
          imagesDirectoryProvider: () async => images,
        );
        await body();
      } finally {
        DatabaseService.debugOverrideDatabase(null);
        final databases = openedDatabases.toList().reversed;
        openedDatabases.clear();
        await Future.wait(databases.map((db) => db.close()));
        await directory.delete(recursive: true);
      }
    }

    test(
      description,
      () {
        final work = run();
        // A runner timeout does not cancel work. Wait for its cleanup before
        // the next case uses the database override and fixture.
        addTearDown(
          () => work.then<void>((_) {}, onError: (Object _, StackTrace __) {}),
        );
        return work;
      },
      timeout: timeout,
    );
  }

  Future<void> write(String path, List<int> bytes) async {
    final file = File(p.join(vault.path, path));
    await file.parent.create(recursive: true);
    await file.writeAsBytes(bytes);
  }

  Future<void> markdown(String path, String text) =>
      write(path, utf8.encode(text));

  String id(String path, {ObsidianImportSource? from}) =>
      ObsidianLocalIdScheme.resolve(
        ObsidianNoteIdentity(
          sourceId: (from ?? source).sourceId,
          relativePath: ObsidianRelativePath.fromScannedPath(path),
        ),
      );

  Future<ObsidianVaultSnapshot> snapshot(ObsidianImportSource from) =>
      readObsidianStagingSnapshot(
        sourceId: from.sourceId,
        rootPath: vault.path,
      );

  Future<ObsidianImportPlan> prepare({ObsidianImportSource? from}) async {
    final selected = from ?? source;
    return service.prepare(
      ObsidianPrepareRequest(
        source: selected,
        snapshot: await snapshot(selected),
      ),
    );
  }

  Future<ObsidianImportSummary> commit(ObsidianImportPlan plan) =>
      service.commit(ObsidianCommitRequest(plan: plan));

  testWithDatabase(
    '真实路径：身份去重、原属性、双链和退出暂存后的共享图片',
    () async {
      const target = '资料/进度 100%.md';
      await markdown('入口.md', '''
---
tags: [项目/读书]
custom: {保留: true}
---
开头 [[资料/进度%20100%25|进度 * 100%]] #正文
![[图/共用.png]]
结尾 `[[不处理]] #代码`
''');
      await markdown(target, '# 进度 100%\n图前 ![[图/共用.png]] 图后');
      await write('图/共用.png', _png);

      final plan = await prepare();
      expect(
        await registry.find(source.sourceId),
        isNull,
        reason: 'prepare 只读',
      );
      await registry.register(
        sourceId: source.sourceId,
        displayName: source.displayName,
      );
      final first = await commit(plan);
      expect(first.importedNotes, 2);
      expect(first.failedNotes, 0);
      expect(await registry.bindingsForSource(source.sourceId), hasLength(2));

      final entry = (await database.getNoteById(id('入口.md')))!;
      final linked = (await database.getNoteById(id(target)))!;
      expect(entry.tags, unorderedEquals(['项目/读书', '正文']));
      expect(entry.content, contains('custom: {保留: true}'));
      expect(entry.content, contains('```yaml'));
      expect(entry.content, contains('`[[不处理]] #代码`'));
      final match =
          RegExp(r'\[\[(local_obsidian_[^\]]+)\]\]').firstMatch(entry.content)!;
      final reference = NoteReference.parse(match.group(1)!);
      expect(reference.noteId, linked.id);
      expect(reference.title, '进度 * 100%');
      expect(entry.relations.single['type'], 'REFERENCE');
      expect(linked.relations.single['type'], 'REFERENCED_BY');
      expect(_linkedImage(entry.content), _linkedImage(linked.content));
      expect(
        linked.content,
        contains('图前 ![图片](${_linkedImage(entry.content)}) 图后'),
      );
      final persistentImage =
          File(p.join(sandbox.path, _linkedImage(entry.content)));
      expect(await images.list().length, 1);

      await database.updateNote(entry.copyWith(content: '本地编辑'));
      await database.updateNote(linked.copyWith(rowStatus: 'DELETED'));
      await File(p.join(vault.path, '图/共用.png')).delete();
      final revision = DatabaseService.notesRevision;
      final duplicate = await commit(await prepare());
      expect(duplicate.outcome, ObsidianImportOutcome.allDuplicates);
      expect(duplicate.skippedDuplicates, 2);
      expect(duplicate.failedNotes, 0);
      expect(DatabaseService.notesRevision, revision);
      expect((await database.getNoteById(entry.id))!.content, '本地编辑');
      expect(
        (await db.query('notes', where: 'id = ?', whereArgs: [linked.id]))
            .single['rowStatus'],
        'DELETED',
      );

      final second = await registry.register(
        sourceId: 'vault-b',
        displayName: source.displayName,
      );
      await write('图/共用.png', _png);
      expect((await commit(await prepare(from: second))).importedNotes, 2);
      expect(id(target, from: second), isNot(linked.id));
      await vault.delete(recursive: true);
      expect(
        await persistentImage.readAsBytes(),
        _png,
      );
    },
    timeout: const Timeout(Duration(minutes: 2)),
  );

  testWithDatabase('软删继续判重，彻底删除后同源恢复稳定 ID 与映射', () async {
    const sourceKey = 'vault-a|恢复.md';
    await registry.register(
      sourceId: source.sourceId,
      displayName: source.displayName,
    );
    await markdown('恢复.md', '# 恢复\n\n合成正文');

    final firstPlan = await prepare();
    expect(firstPlan.duplicates, isEmpty);
    final first = await commit(firstPlan);
    expect(first.importedNotes, 1);
    expect(first.failedNotes, 0);
    final localId = id('恢复.md');
    final firstBinding = await registry.bindingFor(sourceKey);
    expect(firstBinding, isNotNull);
    expect(firstBinding!.localNoteId, localId);

    await database.softDeleteNote(localId);
    final softDeletedPlan = await prepare();
    expect(softDeletedPlan.duplicates, hasLength(1));
    expect(
      softDeletedPlan.duplicates.single.kind,
      ObsidianDuplicateKind.exact,
    );
    final softDeletedCommit = await commit(softDeletedPlan);
    expect(softDeletedCommit.importedNotes, 0);
    expect(softDeletedCommit.skippedDuplicates, 1);
    expect(
      (await db.query(
        'notes',
        columns: ['id', 'rowStatus'],
        where: 'id = ?',
        whereArgs: [localId],
      ))
          .single['rowStatus'],
      'DELETED',
    );

    await database.purgeDeletedNote(localId);
    expect(
      await db.query(
        'notes',
        columns: ['id'],
        where: 'id = ?',
        whereArgs: [localId],
      ),
      isEmpty,
    );
    final reimportPlan = await prepare();
    expect(reimportPlan.duplicates, isEmpty);
    final reimported = await commit(reimportPlan);
    expect(reimported.importedNotes, 1);
    expect(reimported.failedNotes, 0);
    expect((await database.getNoteById(localId))!.id, localId);
    final restoredBinding = await registry.bindingFor(sourceKey);
    expect(restoredBinding, isNotNull);
    expect(restoredBinding!.localNoteId, localId);
  });

  testWithDatabase('纯缺图保留失败身份，补图只重读未变的失败记录', () async {
    await registry.register(sourceId: source.sourceId);
    await markdown('成功.md', '保留这里，指向暂未可用的 [[纯图片]]');
    await markdown('纯图片.md', '![[补图.png]]');
    await markdown('变更.md', '未改内容 ![[另一张.png]]');
    await markdown('指向已有.md', '[[成功|已入库]] ![[补图.png]]');
    final firstPlan = await prepare();
    final first = await commit(firstPlan);
    expect(first.importedNotes, 1);
    expect(
      first.failedSourceKeys,
      unorderedEquals([
        'vault-a|纯图片.md',
        'vault-a|变更.md',
        'vault-a|指向已有.md',
      ]),
    );
    expect(first.missingImages, 3);
    expect(first.unresolvedLinks, 4, reason: '包含事务中找不到目标的已解析链接');
    final successful = (await database.getNoteById(id('成功.md')))!;
    expect(successful.content, contains('[[纯图片]]'));
    expect(successful.relations, isEmpty);
    await write('补图.png', _png);
    await markdown('变更.md', '源文件内容改变');
    final fresh = await snapshot(source);
    final rebind = rebindPlan(plan: firstPlan, snapshot: fresh);
    expect(rebind.requiresPreview, {'vault-a|变更.md'});
    final keys = retrySourceKeysAfterRebind(
      plan: firstPlan,
      rebind: rebind,
      failedSourceKeys: first.failedSourceKeys,
    );
    expect(keys, {'vault-a|纯图片.md', 'vault-a|指向已有.md'});
    final result = await commit(
      await service.prepare(
        ObsidianPrepareRequest(
          source: source,
          snapshot: fresh,
          onlySourceKeys: keys,
        ),
      ),
    );
    expect(result.importedNotes, 2);
    expect(result.failedNotes, 0);
    expect(await database.getNoteById(id('变更.md')), isNull);
    expect(
      (await database.getNoteById(successful.id))!.content,
      successful.content,
    );
    final linked = (await database.getNoteById(id('指向已有.md')))!;
    expect(
      linked.content,
      contains(NoteReference(id('成功.md'), title: '已入库').payload),
    );
    expect(
      (await database.getNoteById(id('成功.md')))!.relations.single['type'],
      'REFERENCED_BY',
    );
  });

  testWithDatabase('SQL 故障整批回滚，保留已引用图片，映射失败保留实际新增计数', () async {
    await registry.register(sourceId: source.sourceId);
    await markdown('a.md', '正文 ![[共享.png]]');
    await markdown('b.md', '正文 ![[独有.png]]');
    await write('共享.png', _png);
    await write('独有.png', [..._png, 0]);
    final plan = await prepare();
    // 用预先导入的独立来源取得共享图正式路径，然后模拟文件被移走。
    final prior = await registry.register(sourceId: 'prior');
    final priorPlan = await service.prepare(
      ObsidianPrepareRequest(
        source: prior,
        snapshot: await snapshot(prior),
        onlySourceKeys: {'prior|a.md'},
      ),
    );
    expect((await commit(priorPlan)).importedNotes, 1);
    final referencedFile = File(
      p.join(
        sandbox.path,
        _linkedImage(
          (await database.getNoteById(id('a.md', from: prior)))!.content,
        ),
      ),
    );
    await referencedFile.delete();
    await db.execute(
      "CREATE TRIGGER reject_b BEFORE INSERT ON notes WHEN NEW.id = '${id('b.md')}' "
      "BEGIN SELECT RAISE(ABORT, 'synthetic write failure'); END",
    );
    final revision = DatabaseService.notesRevision;
    final failed = await commit(plan);
    expect(failed.importedNotes, 0);
    expect(failed.failedNotes, 2);
    expect(DatabaseService.notesRevision, revision);
    expect(await database.getNoteById(id('a.md')), isNull);
    expect(await registry.bindingsForSource(source.sourceId), isEmpty);
    expect(
      await referencedFile.readAsBytes(),
      _png,
    );
    expect(await images.list().length, 1);

    await db.execute('DROP TRIGGER reject_b');
    await db.execute(
      'CREATE TRIGGER reject_binding BEFORE INSERT ON ${DatabaseService.tableObsidianBindings} '
      "BEGIN SELECT RAISE(ABORT, 'synthetic binding failure'); END",
    );
    final committed = await commit(plan);
    expect(committed.importedNotes, 2);
    expect(committed.failedNotes, 0);
    expect(
      committed.diagnostics.where(
        (item) => item.code == ObsidianDiagnosticCode.bindingWriteFailed,
      ),
      hasLength(2),
    );
    expect((await commit(await prepare())).skippedDuplicates, 2);
  });
  testWithDatabase(
    'JSON 备份恢复 Obsidian 笔记、双链和正式图片到独立库',
    () async {
      await registry.register(sourceId: source.sourceId);
      await markdown('入口.md', '[[目标|打开目标]] ![[图片.png]]');
      await markdown('目标.md', '合成目标正文');
      await write('图片.png', _png);
      expect((await commit(await prepare())).importedNotes, 2);

      final entryId = id('入口.md');
      final targetId = id('目标.md');
      final archive = File(p.join(sandbox.path, 'roundtrip.zip'));
      final export = BackupArchiveService(
        imagesDirectoryProvider: () async => images,
        tempDirectoryProvider: () async => sandbox,
      );
      final backup = await export.buildArchiveToFile(
        target: archive,
        notes: [
          (await database.getNoteById(entryId))!,
          (await database.getNoteById(targetId))!,
        ],
        format: BackupContentFormat.json,
        includeImages: true,
      );
      expect(backup.imageCount, 1);

      final restoreDb =
          await openDatabaseAt(p.join(sandbox.path, 'restore.db'));
      final restoreImages = Directory(p.join(sandbox.path, 'restored-images'));
      final thumbs = ThumbCache.instance;
      final thumbsDirectory =
          await Directory(p.join(sandbox.path, 'thumbs')).create();
      thumbs.debugSeed(dirPath: thumbsDirectory.path);
      thumbs.debugSetNativeDecoder((_, __) async => null);
      final restore = BackupArchiveService(
        imagesDirectoryProvider: () async => restoreImages,
        tempDirectoryProvider: () async => sandbox,
      );
      DatabaseService.debugOverrideDatabase(restoreDb);
      try {
        final decoded = await restore.decodeArchiveFile(archive);
        final imported = await database.importNotesFromJson(
          decoded.entries.single.content,
          asNewNotes: false,
        );
        expect(imported, 2);
        expect(
          await restore.finalizeRestore(decoded, importedCount: imported),
          0,
        );
        final entry = (await database.getNoteById(entryId))!;
        final target = (await database.getNoteById(targetId))!;
        expect(
          entry.content,
          contains(NoteReference(target.id, title: '打开目标').payload),
        );
        expect(entry.relations.single['type'], 'REFERENCE');
        expect(target.relations.single['type'], 'REFERENCED_BY');
        expect(decoded.restoredImageCount, 1);
        final restoredImage = File(decoded.restoredLocalPaths.single);
        expect(entry.content, contains(p.basename(restoredImage.path)));
        expect(
          await restoredImage.readAsBytes(),
          _png,
        );
      } finally {
        await thumbs.debugSettle();
      }
    },
    timeout: const Timeout(Duration(minutes: 2)),
  );
}

String _linkedImage(String content) =>
    RegExp(r'!\[[^\]]*\]\((images/[^)]+)\)').firstMatch(content)!.group(1)!;
