import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/services/sync/webdav_v2.dart';
import 'package:inkpaper/services/sync/webdav_v2_queue.dart';
import 'package:inkpaper/services/sync/webdav_v2_session.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _Remote implements WebDavV2Transport {
  final files = <String, WebDavV2Response>{};
  final ready = Completer<void>();
  int collisions = 0;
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
    final manifest = path == 'manifest.json';
    if (manifest && !ready.isCompleted) {
      if (_waiting) {
        ready.complete();
      } else {
        _waiting = true;
      }
      await ready.future;
    }
    if (ifMatch != files[path]?.etag ||
        (ifMatch == null && ifNoneMatch != '*')) {
      collisions++;
      return const WebDavV2Response(statusCode: 412);
    }
    files[path] =
        WebDavV2Response(statusCode: 200, body: body, etag: '"v${++writes}"');
    if (manifest) {
      await afterPublish?.call();
    }
    return const WebDavV2Response(statusCode: 201);
  }

  bool _waiting = false;
}

void main() {
  test('两套 SQLite 同时提交、回滚后重试、同步期间新编辑均可收敛', () async {
    sqfliteFfiInit();
    final remote = _Remote();
    Future<Database> open() async {
      final db = await databaseFactoryFfi.openDatabase(
        inMemoryDatabasePath,
        options: OpenDatabaseOptions(singleInstance: false),
      );
      addTearDown(db.close);
      await db
          .execute('CREATE TABLE local_notes (id TEXT PRIMARY KEY, body TEXT)');
      await WebDavV2Queue.createSchema(db);
      return db;
    }

    final a = await open();
    final b = await open();
    Future<void> write(DatabaseExecutor db, String id, String body) async {
      await db.insert(
        'local_notes',
        {'id': id, 'body': body},
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    }

    Future<void> edit(Database db, String id, String body) =>
        db.transaction((txn) async {
          await write(txn, id, body);
          await WebDavV2Queue(txn)
              .enqueue(libraryId: 'lib', noteId: id, body: body);
        });
    Future<WebDavV2Result> run(
      Database db, {
      bool create = false,
      bool fail = false,
    }) =>
        WebDavV2Session(
          db,
          WebDavV2(remote, deviceId: db == a ? 'phone' : 'pc'),
          libraryId: 'lib',
        ).run(
          confirmedEmptyForCreation: create,
          apply: (txn, r) async {
            await write(txn, r.noteId, r.body);
            if (fail) {
              throw StateError('disk full');
            }
          },
        );
    Future<List<Object?>> values(Database db) async =>
        (await db.query('local_notes', orderBy: 'id'))
            .map((r) => r['body'])
            .toList();
    await edit(a, 'a', '手机');
    await edit(b, 'b', '电脑');
    await Future.wait([run(a, create: true), run(b, create: true)]);
    expect(remote.collisions, 1);
    final writes = remote.writes;
    await run(a);
    await run(b);
    expect(await values(a), ['手机', '电脑']);
    expect(await values(b), await values(a));
    expect(remote.writes, writes);

    final head = (await WebDavV2Queue(a).readBaseline('lib', 'b'))!;
    final path = 'notes/b/${head.revisionId}.json';
    final stored = remote.files.remove(path)!;
    await edit(a, 'a', '改一');
    await expectLater(run(a), throwsA(isA<WebDavV2Exception>()));
    expect(remote.writes, writes);
    remote.files[path] = stored;
    await expectLater(run(a, fail: true), throwsStateError);
    expect(await WebDavV2Queue(a).pending('lib'), hasLength(1));
    final committed = remote.writes;
    await run(a);
    expect(remote.writes, committed);
    expect(await WebDavV2Queue(a).pending('lib'), isEmpty);

    await edit(a, 'a', '改二');
    remote.afterPublish = () async {
      remote.afterPublish = null;
      await edit(a, 'a', '改三');
    };
    await run(a);
    expect(await values(a), ['改三', '电脑']);
    expect(await WebDavV2Queue(a).pending('lib'), hasLength(1));
    await run(a);
    await run(b);
    expect(await values(b), ['改三', '电脑']);
    // A 领取了与基线相同的编辑，随后继续写，期间不能把尚未看到的 B 版当作父版本。
    await edit(a, 'a', '改三');
    final original = (await WebDavV2Queue(a).claim('lib')).single;
    await edit(a, 'a', 'A离线');
    await edit(b, 'a', 'B离线');
    await run(b);
    await run(a);
    expect(
      (await WebDavV2Queue(a).pending('lib')).single.edit.baseRevisionId,
      original.edit.baseRevisionId,
    );
    expect(await values(a), ['A离线', '电脑']);
    await run(a);
    await run(b);
    await run(a);
    for (final db in [a, b]) {
      final conflict = (await WebDavV2Queue(db).readConflicts('lib')).single;
      expect({conflict.first.body, conflict.second.body}, {'A离线', 'B离线'});
    }
  });
}
