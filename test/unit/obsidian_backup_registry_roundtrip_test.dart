import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive_io.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/models/note_model.dart';
import 'package:inkpaper/models/obsidian_import_models.dart';
import 'package:inkpaper/services/backup_archive_service.dart';
import 'package:inkpaper/services/database_service.dart';
import 'package:inkpaper/services/obsidian_import_contract.dart';
import 'package:inkpaper/services/obsidian_import_service.dart';
import 'package:inkpaper/services/obsidian_local_id.dart';
import 'package:inkpaper/services/obsidian_markdown_parser.dart';
import 'package:inkpaper/services/obsidian_source_registry_store.dart';
import 'package:inkpaper/services/obsidian_staging_reader.dart';
import 'package:inkpaper/utils/thumb_cache.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

final _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGNgWOUGAAGeAPFZ'
  'zf6KAAAAAElFTkSuQmCC',
);

void main() {
  late Directory sandbox;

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
          await Directory.systemTemp.createTemp('obsidian_backup_registry_');
      sandbox = directory;
      try {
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

  Future<void> writeBytes(String path, List<int> bytes) async {
    final file = File(path);
    await file.parent.create(recursive: true);
    await file.writeAsBytes(bytes, flush: true);
  }

  Note note(String id, String content) => Note(
        id: id,
        content: content,
        createdAt: DateTime(2026, 12, 7),
        updatedAt: DateTime(2026, 12, 7),
      );

  testWithDatabase(
    'JSON ZIP 恢复 Obsidian 来源身份、映射和真实重导判重',
    () async {
      final vault = Directory(p.join(sandbox.path, 'vault'));
      final sourceImages = Directory(p.join(sandbox.path, 'images'));
      final restoreImages = Directory(p.join(sandbox.path, 'restore-images'));
      await vault.create();
      await writeBytes(
        p.join(vault.path, '入口.md'),
        utf8.encode('[[目标|打开目标]] ![[图片.png]]'),
      );
      await writeBytes(p.join(vault.path, '目标.md'), utf8.encode('合成目标正文'));
      await writeBytes(p.join(vault.path, '图片.png'), _png);

      final sourceDb = await openDatabaseAt(p.join(sandbox.path, 'source.db'));
      final restoreDb =
          await openDatabaseAt(p.join(sandbox.path, 'restore.db'));
      final thumbs = ThumbCache.instance;
      final thumbsDirectory =
          await Directory(p.join(sandbox.path, 'thumbs')).create();
      thumbs.debugSeed(dirPath: thumbsDirectory.path);
      thumbs.debugSetNativeDecoder((_, __) async => null);

      try {
        DatabaseService.debugOverrideDatabase(sourceDb);
        final database = DatabaseService();
        final sourceRegistry = SqliteObsidianSourceRegistry(database: database);
        final source = ObsidianImportSource(
          sourceId: 'vault-backup',
          displayName: '备份合成库',
        );
        final sourceService = LocalObsidianImportService(
          database: database,
          registry: sourceRegistry,
          parseMarkdown: const ObsidianMarkdownParserImpl().parse,
          imagesDirectoryProvider: () async => sourceImages,
        );

        Future<ObsidianVaultSnapshot> snapshot() => readObsidianStagingSnapshot(
              sourceId: source.sourceId,
              rootPath: vault.path,
            );

        await sourceRegistry.register(
          sourceId: source.sourceId,
          displayName: source.displayName,
        );
        final first = await sourceService.commit(
          ObsidianCommitRequest(
            plan: await sourceService.prepare(
              ObsidianPrepareRequest(
                source: source,
                snapshot: await snapshot(),
              ),
            ),
          ),
        );
        expect(first.importedNotes, 2);
        expect(first.failedNotes, 0);

        final sourceBindings = await sourceRegistry.bindingsForSource(
          source.sourceId,
        );
        expect(sourceBindings, hasLength(2));
        final metadata = BackupObsidianRegistry(
          sources: await sourceRegistry.list(),
          bindings: sourceBindings,
        );

        final archive = File(p.join(sandbox.path, 'roundtrip.zip'));
        final backup = BackupArchiveService(
          imagesDirectoryProvider: () async => sourceImages,
          tempDirectoryProvider: () async => sandbox,
          now: () => DateTime(2026, 12, 7, 12),
        );
        final built = await backup.buildArchiveToFile(
          target: archive,
          notes: [
            (await database.getNoteById(
              ObsidianLocalIdScheme.resolve(
                ObsidianNoteIdentity(
                  sourceId: source.sourceId,
                  relativePath: ObsidianRelativePath.fromScannedPath('入口.md'),
                ),
              ),
            ))!,
            (await database.getNoteById(
              ObsidianLocalIdScheme.resolve(
                ObsidianNoteIdentity(
                  sourceId: source.sourceId,
                  relativePath: ObsidianRelativePath.fromScannedPath('目标.md'),
                ),
              ),
            ))!,
          ],
          format: BackupContentFormat.json,
          includeImages: true,
          obsidianRegistry: metadata,
        );
        expect(built.imageCount, 1);

        DatabaseService.debugOverrideDatabase(restoreDb);
        final restoreDatabase = DatabaseService();
        final restore = BackupArchiveService(
          imagesDirectoryProvider: () async => restoreImages,
          tempDirectoryProvider: () async => sandbox,
          now: () => DateTime(2026, 12, 7, 12),
        );
        final decoded = await restore.decodeArchiveFile(archive);
        expect(decoded.obsidianRegistry, isNotNull);
        expect(decoded.obsidianRegistry!.sources, hasLength(1));
        expect(decoded.obsidianRegistry!.bindings, hasLength(2));
        expect(decoded.restoredLocalPaths, hasLength(1));
        expect(
          await File(decoded.restoredLocalPaths.single).readAsBytes(),
          _png,
        );

        final imported = await restoreDatabase.importNotesFromJson(
          decoded.entries.single.content,
          asNewNotes: false,
        );
        expect(imported, 2);
        expect(
          await restore.finalizeRestore(decoded, importedCount: imported),
          0,
        );

        final restoreRegistry = SqliteObsidianSourceRegistry(
          database: restoreDatabase,
        );
        await restoreRegistry.restoreBackup(
          sources: decoded.obsidianRegistry!.sources,
          bindings: decoded.obsidianRegistry!.bindings,
          asNewNotes: false,
        );
        final restoredSource = await restoreRegistry.find(source.sourceId);
        expect(restoredSource, isNotNull);
        expect(restoredSource!.displayName, source.displayName);
        final restoredBindings = await restoreRegistry.bindingsForSource(
          source.sourceId,
        );
        expect(restoredBindings, hasLength(2));
        for (final binding in restoredBindings) {
          expect(
            await restoreDatabase.getNoteById(binding.localNoteId),
            isNotNull,
            reason: '只有本地 note 存在时才保留映射',
          );
        }

        final restoreService = LocalObsidianImportService(
          database: restoreDatabase,
          registry: restoreRegistry,
          parseMarkdown: const ObsidianMarkdownParserImpl().parse,
          imagesDirectoryProvider: () async => restoreImages,
        );
        final repeated = await restoreService.prepare(
          ObsidianPrepareRequest(
            source: source,
            snapshot: await snapshot(),
          ),
        );
        expect(repeated.pendingNoteCount, 0);
        expect(repeated.duplicates, hasLength(2));
      } finally {
        await thumbs.debugSettle();
      }
    },
    timeout: const Timeout(Duration(minutes: 2)),
  );

  testWithDatabase('合并备份元数据只补缺失来源和映射，不覆盖已有项', () async {
    final db = await openDatabaseAt(p.join(sandbox.path, 'merge.db'));
    DatabaseService.debugOverrideDatabase(db);
    final database = DatabaseService();
    final registry = SqliteObsidianSourceRegistry(
      database: database,
      now: () => DateTime(2026, 12, 7, 13),
    );

    await db.insert('notes', note('note-existing', '已有').toMap());
    await db.insert('notes', note('note-new', '新笔记').toMap());
    await db.insert(DatabaseService.tableObsidianSources, {
      'source_id': 'source-existing',
      'display_name': '原显示名',
      'created_at': '2026-12-01T00:00:00.000',
      'last_used_at': '2026-12-02T00:00:00.000',
    });
    await db.insert(DatabaseService.tableObsidianBindings, {
      'source_key': 'source-existing|same.md',
      'source_id': 'source-existing',
      'relative_path': 'same.md',
      'local_note_id': 'note-existing',
      'file_fingerprint': 'existing-file',
      'content_fingerprint': 'existing-content',
      'imported_at': '2026-12-02T00:00:00.000',
    });

    final sources = [
      ObsidianImportSource(sourceId: 'source-existing', displayName: '备份显示名'),
      ObsidianImportSource(sourceId: 'source-new', displayName: '新来源'),
      ObsidianImportSource(sourceId: 'source-new-note', displayName: '新映射来源'),
    ];
    ObsidianImportBinding binding({
      required String sourceId,
      required String path,
      required String noteId,
      String fingerprint = 'backup',
    }) =>
        ObsidianImportBinding(
          sourceId: sourceId,
          relativePath: ObsidianRelativePath.fromScannedPath(path),
          localNoteId: noteId,
          fileFingerprint: fingerprint,
          contentFingerprint: '$fingerprint-content',
          importedAt: DateTime(2026, 12, 7, 14),
        );
    final bindings = [
      binding(
        sourceId: 'source-existing',
        path: 'same.md',
        noteId: 'note-existing',
      ),
      binding(sourceId: 'source-new', path: 'new.md', noteId: 'note-new'),
      binding(
        sourceId: 'source-new',
        path: 'missing.md',
        noteId: 'note-missing',
      ),
      binding(
        sourceId: 'source-new-note',
        path: 'safe.md',
        noteId: 'note-existing',
      ),
    ];

    await registry.restoreBackup(
      sources: sources,
      bindings: bindings,
      asNewNotes: false,
    );

    expect((await registry.find('source-existing'))!.displayName, '原显示名');
    expect((await registry.find('source-new'))!.displayName, '新来源');
    final existing = await registry.bindingFor('source-existing|same.md');
    expect(existing, isNotNull);
    expect(existing!.fileFingerprint, 'existing-file');
    expect(existing.contentFingerprint, 'existing-content');
    expect(await registry.bindingFor('source-existing|same.md'), isNotNull);
    expect(await registry.bindingFor('source-new|new.md'), isNotNull);
    expect(await registry.bindingFor('source-new|missing.md'), isNull);
    expect(await registry.bindingFor('source-new-note|safe.md'), isNotNull);

    await registry.restoreBackup(
      sources: [
        ObsidianImportSource(sourceId: 'source-as-new', displayName: '不应出现'),
      ],
      bindings: [
        binding(
          sourceId: 'source-as-new',
          path: 'new-id.md',
          noteId: 'note-new',
        ),
      ],
      asNewNotes: true,
    );
    expect(await registry.find('source-as-new'), isNull);
    expect(await registry.bindingFor('source-as-new|new-id.md'), isNull);
  });

  testWithDatabase('无元数据的旧 JSON ZIP 照常恢复，且非 JSON 不写来源身份', () async {
    final db = await openDatabaseAt(p.join(sandbox.path, 'legacy.db'));
    final images = Directory(p.join(sandbox.path, 'legacy-images'));
    DatabaseService.debugOverrideDatabase(db);
    final database = DatabaseService();
    final backup = BackupArchiveService(
      imagesDirectoryProvider: () async => images,
      tempDirectoryProvider: () async => sandbox,
    );

    final old = await backup.buildArchive(
      notes: [note('legacy-note', '旧 JSON 正文')],
      format: BackupContentFormat.json,
      includeImages: false,
    );
    final decoded = await backup.decodeArchive(old.bytes);
    expect(decoded.obsidianRegistry, isNull);
    expect(
      await database.importNotesFromJson(
        decoded.entries.single.content,
        asNewNotes: false,
      ),
      1,
    );

    final markdown = await backup.buildArchive(
      notes: [note('markdown-note', 'Markdown 正文')],
      format: BackupContentFormat.markdown,
      includeImages: false,
      obsidianRegistry: BackupObsidianRegistry(
        sources: [
          ObsidianImportSource(
            sourceId: 'must-not-leak',
            displayName: '不应写入 Markdown',
          ),
        ],
        bindings: const [],
      ),
    );
    final decodedMarkdown = await backup.decodeArchive(markdown.bytes);
    expect(decodedMarkdown.obsidianRegistry, isNull);
  });

  testWithDatabase('损坏的来源元数据不阻断 JSON 笔记恢复', () async {
    final db = await openDatabaseAt(p.join(sandbox.path, 'corrupt.db'));
    final images = Directory(p.join(sandbox.path, 'corrupt-images'));
    DatabaseService.debugOverrideDatabase(db);
    final database = DatabaseService();
    final backup = BackupArchiveService(
      imagesDirectoryProvider: () async => images,
      tempDirectoryProvider: () async => sandbox,
    );

    final manifest = utf8.encode(
      jsonEncode({
        'version': BackupArchiveService.archiveVersion,
        'format': BackupContentFormat.json.label,
      }),
    );
    final notes = utf8.encode(
      jsonEncode({
        'version': '1.0',
        'notes': [note('corrupt-note', '正文仍可恢复').toJson()],
      }),
    );
    final corruptRegistry = utf8.encode(
      '{"version":"1.0","sources":',
    );
    final archive = Archive()
      ..addFile(
        ArchiveFile(
          BackupArchiveService.manifestName,
          manifest.length,
          manifest,
        ),
      )
      ..addFile(
        ArchiveFile(
          'notes.json',
          notes.length,
          notes,
        ),
      )
      ..addFile(
        ArchiveFile(
          BackupArchiveService.obsidianRegistryName,
          corruptRegistry.length,
          corruptRegistry,
        ),
      );
    final bytes = Uint8List.fromList(ZipEncoder().encode(archive)!);

    final decoded = await backup.decodeArchive(bytes);
    expect(decoded.obsidianRegistry, isNull);
    expect(
      await database.importNotesFromJson(
        decoded.entries.single.content,
        asNewNotes: false,
      ),
      1,
    );
  });
}
