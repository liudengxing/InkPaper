import 'dart:convert';

import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/models/note_model.dart';
import 'package:inkpaper/services/database_service.dart';
import 'package:inkpaper/services/sync/webdav_v2.dart';
import 'package:inkpaper/services/sync/webdav_v2_notes.dart';
import 'package:inkpaper/services/sync/webdav_v2_queue.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _Remote implements WebDavV2Transport {
  final files = <String, WebDavV2Response>{};
  int writes = 0;
  Future<void> Function()? afterPublish;

  @override
  Future<WebDavV2Response> get(String path) async =>
      files[path] ?? const WebDavV2Response(statusCode: 404);

  @override
  Future<WebDavV2Response> put(
    String path,
    List<int> body, {
    String? ifMatch,
    String? ifNoneMatch,
  }) async {
    if (ifMatch != files[path]?.etag ||
        (ifMatch == null && ifNoneMatch != '*')) {
      return const WebDavV2Response(statusCode: 412);
    }
    files[path] = WebDavV2Response(
      statusCode: 200,
      body: body,
      etag: '"v${++writes}"',
    );
    if (path == WebDavV2.manifestPath) {
      final callback = afterPublish;
      afterPublish = null;
      await callback?.call();
    }
    return const WebDavV2Response(statusCode: 201);
  }
}

const _id = 'local_note';
const _library = 'library';

Future<Database> _openDb() async {
  final db = await databaseFactoryFfi.openDatabase(
    inMemoryDatabasePath,
    options: OpenDatabaseOptions(singleInstance: false),
  );
  addTearDown(db.close);
  await DatabaseService.createSchema(db);
  return db;
}

Future<_Remote> _openRemote() async {
  final remote = _Remote();
  final manifest = {
    'protocol': 2,
    'libraryId': _library,
    'generation': 1,
    'commitId': 'setup',
    'notes': {},
    'conflicts': {},
  };
  await remote.put(
    WebDavV2.manifestPath,
    utf8.encode(jsonEncode(manifest)),
    ifNoneMatch: '*',
  );
  return remote;
}

WebDavV2Notes _sync(Database db, _Remote remote, String device) {
  DatabaseService.debugOverrideDatabase(db);
  return WebDavV2Notes(
    DatabaseService(),
    remote,
    deviceId: device,
    libraryId: _library,
  );
}

Note _note(String content) => Note(
      id: _id,
      content: content,
      createdAt: DateTime(2024, 1, 2),
      updatedAt: DateTime(2024, 1, 3),
      isPinned: true,
      tags: ['webdav'],
      visibility: 'PUBLIC',
      resourceList: [
        {
          'externalLink': 'https://example.com/photo.png',
          'filename': 'photo.png',
        },
      ],
      relations: [
        {'type': 'REFERENCE', 'target': 'other-note'},
      ],
      reminderTime: DateTime(2024, 1, 4),
      remoteId: 'local-memos-binding',
    );

Future<Note> _readNote(Database db) async => Note.fromMap(
      (await db.query('notes', where: 'id = ?', whereArgs: [_id])).single,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    sqfliteFfiInit();
    final temp = await Directory.systemTemp.createTemp('ip_v2_notes_docs_');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (call) async => temp.path,
    );
  });
  tearDown(() => DatabaseService.debugOverrideDatabase(null));

  test('two real note stores converge through create, delete and restore',
      () async {
    final phone = await _openDb();
    final desktop = await _openDb();
    final remote = await _openRemote();
    final original = _note('正文');
    await DatabaseService.upsertNote(phone, original);

    expect((await _sync(phone, remote, 'phone').run()).uploaded, 1);
    expect((await _sync(desktop, remote, 'desktop').run()).downloaded, 1);
    final pulled = await _readNote(desktop);
    expect(pulled.content, original.content);
    expect(pulled.tags, original.tags);
    expect(pulled.isPinned, isTrue);
    expect(pulled.visibility, original.visibility);
    expect(pulled.resourceList, original.resourceList);
    expect(pulled.relations, original.relations);
    expect(pulled.reminderTime, original.reminderTime);
    expect(pulled.remoteId, isNull);
    expect((await _readNote(phone)).remoteId, original.remoteId);

    final writes = remote.writes;
    expect((await _sync(desktop, remote, 'desktop').run()).uploaded, 0);
    expect(remote.writes, writes);

    final removedAt = DateTime.now();
    await DatabaseService()
        .softDeleteNote(_id, executor: phone, deletedAt: removedAt);
    await _sync(phone, remote, 'phone').run();
    expect((await _sync(desktop, remote, 'desktop').run()).deleted, 1);
    expect(await desktop.query(DatabaseService.viewActiveNotes), isEmpty);
    expect((await _readNote(desktop)).deletedAt, removedAt);
    expect((await _readNote(desktop)).content, original.content);

    await DatabaseService().restoreDeletedNote(_id, executor: desktop);
    await _sync(desktop, remote, 'desktop').run();
    await _sync(phone, remote, 'phone').run();
    expect((await _readNote(phone)).isDeleted, isFalse);
    expect((await _readNote(phone)).deletedAt, isNull);
    expect((await _readNote(phone)).remoteId, original.remoteId);
  });

  test('changes during a push survive and both conflict versions stay visible',
      () async {
    final phone = await _openDb();
    final desktop = await _openDb();
    final remote = await _openRemote();
    await DatabaseService.upsertNote(phone, _note('初稿'));
    await _sync(phone, remote, 'phone').run();
    await _sync(desktop, remote, 'desktop').run();

    await DatabaseService.upsertNote(phone, _note('上传中'));
    remote.afterPublish =
        () => DatabaseService.upsertNote(phone, _note('同步时改写'));
    await _sync(phone, remote, 'phone').run();
    await _sync(desktop, remote, 'desktop').run();
    expect((await _readNote(desktop)).content, '同步时改写');
    expect(await WebDavV2Queue(phone).pending(_library), isEmpty);

    await DatabaseService.upsertNote(phone, _note('手机离线'));
    await DatabaseService.upsertNote(desktop, _note('电脑离线'));
    await _sync(phone, remote, 'phone').run();
    expect((await _sync(desktop, remote, 'desktop').run()).conflicts, 1);
    expect((await _sync(phone, remote, 'phone').run()).conflicts, 1);
    for (final db in [phone, desktop]) {
      final rows = await db.query(DatabaseService.viewActiveNotes);
      final copy = Note.fromMap(rows.singleWhere((row) => row['id'] != _id));
      expect((await _readNote(db)).content, '手机离线');
      expect(copy.content, endsWith('电脑离线'));
      await DatabaseService.upsertNote(db, copy.copyWith(content: '保留手动编辑'));
      await _sync(db, remote, db == phone ? 'phone' : 'desktop').run();
      final next = await db.query(DatabaseService.viewActiveNotes);
      expect(next, hasLength(2));
      expect(
        next.singleWhere((row) => row['id'] == copy.id)['content'],
        '保留手动编辑',
      );
    }
  });

  test('a missing active row never becomes a remote tombstone', () async {
    final phone = await _openDb();
    final desktop = await _openDb();
    final remote = await _openRemote();
    await DatabaseService.upsertNote(phone, _note('仍应存在'));
    await _sync(phone, remote, 'phone').run();
    final writes = remote.writes;
    await DatabaseService().deleteNote(_id);
    await expectLater(_sync(phone, remote, 'phone').run(), throwsStateError);
    expect(remote.writes, writes);
    await _sync(desktop, remote, 'desktop').run();
    expect((await _readNote(desktop)).content, '仍应存在');
  });

  test('an unavailable asset keeps the original ref without aborting sync',
      () async {
    final phone = await _openDb();
    final remote = await _openRemote();
    const content = '![仅本地](file://relative.png)';
    await DatabaseService.upsertNote(phone, _note(content));
    final stats = await _sync(phone, remote, 'phone').run();
    expect(stats.uploaded, 1);
    expect((await _readNote(phone)).content, content);
  });

  test('deleted note skips asset encode and deleted conflict side skips copy',
      () async {
    final phone = await _openDb();
    final desktop = await _openDb();
    final remote = await _openRemote();
    await DatabaseService.upsertNote(phone, _note('初稿'));
    await _sync(phone, remote, 'phone').run();
    await _sync(desktop, remote, 'desktop').run();

    // Phone updates content with a missing asset ref while desktop deletes.
    await DatabaseService.upsertNote(
      phone,
      _note('保留内容 ![missing](file://missing.png)'),
    );
    await DatabaseService().softDeleteNote(_id, executor: desktop);
    await _sync(desktop, remote, 'desktop').run();

    final stats = await _sync(phone, remote, 'phone').run();
    expect(stats.uploaded, 1);
    // Deleted conflict side must not create a conflict copy in active notes.
    final active = await phone.query(DatabaseService.viewActiveNotes);
    expect(active, hasLength(1));
    expect(
      (await _readNote(phone)).content,
      '保留内容 ![missing](file://missing.png)',
    );

    // Deleting a note containing an unavailable asset ref succeeds cleanly.
    await DatabaseService().softDeleteNote(_id, executor: phone);
    await _sync(phone, remote, 'phone').run();
    await _sync(desktop, remote, 'desktop').run();
    expect((await _readNote(desktop)).isDeleted, isTrue);
  });
}
