import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/services/sync/webdav_v2.dart';
import 'package:inkpaper/services/sync/webdav_v2_queue.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  late Database database;
  late WebDavV2Queue queue;

  setUpAll(sqfliteFfiInit);
  setUp(() async {
    database = await databaseFactoryFfi.openDatabase(
      inMemoryDatabasePath,
      options: OpenDatabaseOptions(singleInstance: false),
    );
    await WebDavV2Queue.createSchema(database);
    queue = WebDavV2Queue(database);
  });
  tearDown(() async => database.close());

  test('retries the claimed snapshot while preserving a later local edit',
      () async {
    await queue.saveBaselineIfIdle('library', _revision('base', body: '原文'));
    final original = await queue.enqueue(
      libraryId: 'library',
      noteId: 'note',
      body: '第一次编辑',
      fields: {
        'tags': ['同步', '测试'],
      },
    );
    final firstClaim = (await queue.claim('library')).single;
    final successor = await queue.enqueue(
      libraryId: 'library',
      noteId: 'note',
      body: '第二次编辑',
    );

    final reopened = WebDavV2Queue(database);
    final retry = (await reopened.claim('library')).single;
    expect(retry.sequence, firstClaim.sequence);
    expect(retry.edit.operationId, original.edit.operationId);
    expect(retry.edit.baseRevisionId, 'base');
    expect(retry.edit.body, '第一次编辑');
    expect(retry.edit.fields, {
      'tags': ['同步', '测试'],
    });
    expect(await reopened.hasPending('library', 'note'), isTrue);
    expect(
      await reopened.saveBaselineIfIdle(
        'library',
        _revision('remote', body: '并发远端编辑'),
      ),
      isFalse,
    );

    // The operation can be acknowledged by an existing equivalent revision.
    final acknowledged = _revision('equivalent', body: retry.edit.body);
    expect(await reopened.acknowledge(original, acknowledged), isFalse);
    expect(await reopened.acknowledge(retry, acknowledged), isTrue);
    final nextClaim = (await reopened.claim('library')).single;
    expect(nextClaim.edit.operationId, successor.edit.operationId);
    expect(nextClaim.edit.baseRevisionId, 'equivalent');
    expect(nextClaim.edit.body, '第二次编辑');
    expect(await reopened.acknowledge(retry, acknowledged), isFalse);
    expect(
      (await reopened.readBaseline('library', 'note'))!.revisionId,
      'equivalent',
    );
    expect(await reopened.hasPending('library', 'note'), isTrue);
    expect(
      await reopened.acknowledge(
        nextClaim,
        _revision(nextClaim.edit.operationId, body: nextClaim.edit.body),
      ),
      isTrue,
    );
    expect(await reopened.hasPending('library', 'note'), isFalse);
  });

  test('coalesces unsent versions and scopes edits and baselines by library',
      () async {
    await queue.saveBaselineIfIdle('one', _revision('baseline'));
    await queue.enqueue(libraryId: 'one', noteId: 'note', body: 'older');
    final deletion = await queue.enqueue(
      libraryId: 'one',
      noteId: 'note',
      body: '',
      deleted: true,
    );
    await queue.enqueue(libraryId: 'one', noteId: 'other', body: 'other note');
    final secondLibrary = await queue.enqueue(
      libraryId: 'two',
      noteId: 'note',
      body: 'another library',
    );

    final claimed = await queue.claim('one');
    expect(claimed.map((snapshot) => snapshot.edit.noteId), ['note', 'other']);
    expect(claimed.first.edit.operationId, deletion.edit.operationId);
    expect(claimed.first.edit.deleted, isTrue);
    expect(claimed.first.edit.baseRevisionId, 'baseline');
    expect(await queue.readBaseline('two', 'note'), isNull);
    expect((await queue.pending('two')).single.inFlight, isFalse);
    expect(
      (await queue.claim('two')).single.edit.operationId,
      secondLibrary.edit.operationId,
    );

    await queue.acknowledge(
      claimed.first,
      _revision(deletion.edit.operationId, deleted: true),
    );
    expect((await queue.readBaseline('one', 'note'))!.deleted, isTrue);
    expect((await queue.readBaselines('one')).single.deleted, isTrue);
    expect(await queue.readBaselines('two'), isEmpty);
    expect(await queue.hasPending('one', 'other'), isTrue);
    expect(await queue.hasPending('two', 'note'), isTrue);
  });

  test('shares atomic commit and rollback with the local note transaction',
      () async {
    await database.execute('CREATE TABLE notes (body TEXT NOT NULL)');
    Future<void> save(Transaction transaction) async {
      await transaction.insert('notes', {'body': 'saved note'});
      await WebDavV2Queue(transaction).enqueue(
        libraryId: 'library',
        noteId: 'note',
        body: 'saved note',
      );
    }

    await expectLater(
      database.transaction<void>((transaction) async {
        await save(transaction);
        throw StateError('rollback');
      }),
      throwsStateError,
    );
    expect(await database.query('notes'), isEmpty);
    expect(await queue.pending('library'), isEmpty);

    await database.transaction(save);
    expect((await database.query('notes')).single['body'], 'saved note');
    final snapshot = (await queue.claim('library')).single;
    await expectLater(
      database.transaction<void>((transaction) async {
        await WebDavV2Queue(transaction).acknowledge(
          snapshot,
          _revision(snapshot.edit.operationId),
        );
        throw StateError('rollback acknowledgment');
      }),
      throwsStateError,
    );
    expect(await queue.readBaseline('library', 'note'), isNull);
    expect((await queue.claim('library')).single.sequence, snapshot.sequence);
  });

  test('stores both unresolved conflict revisions and scopes their replacement',
      () async {
    final remote = _MemoryTransport();
    final sync = WebDavV2(remote, deviceId: 'device');
    await sync.synchronize(
      libraryId: 'one',
      confirmedEmptyForCreation: true,
      edits: [
        WebDavV2Edit(
          noteId: 'note',
          operationId: 'base',
          baseRevisionId: null,
          body: 'original',
        ),
      ],
    );
    await sync.synchronize(
      libraryId: 'one',
      edits: [
        WebDavV2Edit(
          noteId: 'note',
          operationId: 'first',
          baseRevisionId: 'base',
          body: 'first body',
          fields: {'value': 2},
        ),
      ],
    );
    final result = await sync.synchronize(
      libraryId: 'one',
      edits: [
        WebDavV2Edit(
          noteId: 'note',
          operationId: 'second',
          baseRevisionId: 'base',
          body: 'second body',
        ),
      ],
    );
    await queue.replaceConflicts(result);
    await queue.replaceConflicts(result);
    final empty =
        await WebDavV2(_MemoryTransport(), deviceId: 'device').synchronize(
      libraryId: 'two',
      confirmedEmptyForCreation: true,
      edits: [],
    );
    await queue.replaceConflicts(empty);

    final reopened = WebDavV2Queue(database);
    final conflict = (await reopened.readConflicts('one')).single;
    expect(conflict.conflictId, result.manifest.conflicts.keys.single);
    expect(conflict.noteId, 'note');
    expect(conflict.first.body, 'first body');
    expect(conflict.first.fields, {'value': 2});
    expect(conflict.second.body, 'second body');
    expect(await reopened.readConflicts('two'), isEmpty);
  });
}

WebDavV2Revision _revision(
  String id, {
  String body = '',
  bool deleted = false,
}) =>
    WebDavV2Revision.fromJson({
      'noteId': 'note',
      'revisionId': id,
      'parents': [],
      'deviceId': 'device',
      'body': body,
      'deleted': deleted,
      'fields': <String, Object?>{},
    });

class _MemoryTransport implements WebDavV2Transport {
  final _objects = <String, WebDavV2Response>{};
  int _etag = 0;

  @override
  Future<WebDavV2Response> get(String path, {String? ifNoneMatch}) async =>
      _objects[path] ?? const WebDavV2Response(statusCode: 404);

  @override
  Future<WebDavV2Response> put(
    String path,
    List<int> body, {
    String? ifMatch,
    String? ifNoneMatch,
  }) async {
    final current = _objects[path];
    if ((ifNoneMatch == '*' && current != null) ||
        (ifMatch != null && ifMatch != current?.etag)) {
      return const WebDavV2Response(statusCode: 412);
    }
    _objects[path] = WebDavV2Response(
      statusCode: 200,
      body: List.of(body),
      etag: '"${++_etag}"',
    );
    return const WebDavV2Response(statusCode: 201);
  }
}
