import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/services/sync/webdav_v2.dart';

const _library = 'test-library';
const _manifest = WebDavV2.manifestPath;

void main() {
  test('two devices rebase from the same manifest for 100 consecutive rounds',
      () async {
    final remote = _MemoryWebDav();
    final a = WebDavV2(remote, deviceId: 'device-a');
    final b = WebDavV2(remote, deviceId: 'device-b');
    final first = await _sync(
      a,
      [
        _edit('note-a', 'a-0', body: 'A 0'),
        _edit('note-b', 'b-0', body: 'B 0'),
      ],
      create: true,
    );
    expect(first.manifest.generation, 1);
    expect(remote.manifestWrites.single.ifNoneMatch, '*');

    for (var round = 1; round <= 100; round++) {
      final failedBefore = remote.failedManifestPuts;
      final barrier = _PairBarrier();
      remote.beforeManifestPut = barrier.arrive;
      await Future.wait([
        _sync(a, [
          _edit('note-a', 'a-$round', base: 'a-${round - 1}', body: 'A $round'),
        ]),
        _sync(b, [
          _edit('note-b', 'b-$round', base: 'b-${round - 1}', body: 'B $round'),
        ]),
      ]);
      expect(barrier.firstTwo.ifMatches.toSet().length, 1);
      expect(barrier.firstTwo.ifMatches.first, isNotNull);
      expect(remote.failedManifestPuts, failedBefore + 1);
      remote.beforeManifestPut = null;
      final writes = remote.writes;
      final finalSnapshots = await Future.wait([_sync(a, []), _sync(b, [])]);
      for (final result in finalSnapshots) {
        expect(result.manifest.generation, 1 + (round * 2));
        expect(result.manifest.conflicts, isEmpty);
        expect(
          result.manifest.notes.keys,
          unorderedEquals(['note-a', 'note-b']),
        );
        expect(result.manifest.notes['note-a']!.revisionId, 'a-$round');
        expect(result.manifest.notes['note-b']!.revisionId, 'b-$round');
        expect(result.revisions['note-a']!.body, 'A $round');
        expect(result.revisions['note-b']!.body, 'B $round');
      }
      expect(remote.writes, writes);
    }
    expect(remote.files['notes/note-a/a-0.json'], isNotNull);
    expect(remote.files['notes/note-b/b-0.json'], isNotNull);
    expect(remote.unconditionalPuts, 0);
    expect(remote.successfulRevisionPuts, 202);
    expect(remote.failedManifestPuts, 100);
  });

  test('concurrent creation for the same library requires If-None-Match',
      () async {
    final remote = _MemoryWebDav();
    final barrier = _PairBarrier();
    remote.beforeManifestPut = barrier.arrive;
    final a = WebDavV2(remote, deviceId: 'device-a');
    final b = WebDavV2(remote, deviceId: 'device-b');
    await Future.wait([
      _sync(a, [_edit('note-a', 'a-1', body: 'A')], create: true),
      _sync(b, [_edit('note-b', 'b-1', body: 'B')], create: true),
    ]);
    expect(barrier.firstTwo.ifMatches, [null, null]);
    expect(
      remote.manifestWrites.take(2).map((write) => write.ifNoneMatch),
      ['*', '*'],
    );
    expect(remote.failedManifestPuts, 1);
    final result = await _sync(a, []);
    expect(result.manifest.generation, 2);
    expect(
      result.revisions.values.map((revision) => revision.body),
      unorderedEquals(['A', 'B']),
    );
  });

  test('concurrent edits of one note preserve both branches once', () async {
    final remote = _MemoryWebDav();
    final a = WebDavV2(remote, deviceId: 'device-a');
    final b = WebDavV2(remote, deviceId: 'device-b');
    await _sync(a, [_edit('note', 'base', body: 'original')], create: true);
    final aEdit = _edit('note', 'a-edit', base: 'base', body: 'A');
    final bEdit = _edit('note', 'b-edit', base: 'base', body: 'B');
    remote.beforeManifestPut = _PairBarrier().arrive;
    await Future.wait([
      _sync(a, [aEdit]),
      _sync(b, [bEdit]),
    ]);

    final writes = remote.writes;
    final result = await _sync(a, [aEdit]);
    await _sync(b, [bEdit]);
    expect(result.manifest.conflicts, hasLength(1));
    final conflict = result.manifest.conflicts.values.single;
    expect(conflict.noteId, 'note');
    expect(conflict.first.revisionId, 'a-edit');
    expect(conflict.second.revisionId, 'b-edit');
    expect(result.operationRevisions['a-edit']!.body, 'A');
    expect(result.conflictRevisions[('note', 'a-edit')]!.body, 'A');
    expect(result.conflictRevisions[('note', 'b-edit')]!.body, 'B');
    final aFile = remote.jsonAt('notes/note/a-edit.json');
    final bFile = remote.jsonAt('notes/note/b-edit.json');
    expect(aFile['body'], 'A');
    expect(bFile['body'], 'B');
    expect(aFile['parents'], ['base']);
    expect(bFile['parents'], ['base']);
    expect(remote.writes, writes);
  });

  test('a concurrent edit stays visible when the existing head is deleted',
      () async {
    final remote = _MemoryWebDav();
    final a = WebDavV2(remote, deviceId: 'device-a');
    final b = WebDavV2(remote, deviceId: 'device-b');
    await _sync(a, [_edit('note', 'base', body: 'original')], create: true);
    await _sync(
      a,
      [_edit('note', 'deleted', base: 'base', body: '', deleted: true)],
    );
    final result =
        await _sync(b, [_edit('note', 'edited', base: 'base', body: 'edited')]);
    expect(result.revisions['note']!.body, 'edited');
    expect(result.manifest.notes['note']!.deleted, isFalse);
    expect(result.manifest.conflicts.values.single.first.deleted, isTrue);
    expect(result.manifest.conflicts.values.single.second.deleted, isFalse);
  });

  test('an unchanged queued edit keeps the baseline of a newer local edit',
      () async {
    final remote = _MemoryWebDav();
    final a = WebDavV2(remote, deviceId: 'device-a');
    final b = WebDavV2(remote, deviceId: 'device-b');
    await _sync(a, [_edit('note', 'base', body: 'O')], create: true);
    await _sync(b, [_edit('note', 'remote-edit', base: 'base', body: 'B')]);
    final writes = remote.writes;

    final result = await _sync(a, [
      _edit('note', 'unchanged', base: 'base', body: 'O'),
    ]);
    final baseline = result.operationRevisions['unchanged']!;
    expect(baseline.revisionId, 'base');
    expect(result.revisions['note']!.body, 'B');
    expect(remote.writes, writes);

    final next = await _sync(a, [
      _edit('note', 'new-local', base: baseline.revisionId, body: 'N'),
    ]);
    expect(next.revisions['note']!.body, 'B');
    expect(next.conflictRevisions[('note', 'remote-edit')]!.body, 'B');
    expect(next.conflictRevisions[('note', 'new-local')]!.body, 'N');
  });

  test('lost successful manifest response does not publish twice', () async {
    final remote = _MemoryWebDav();
    final a = WebDavV2(remote, deviceId: 'device-a', maxRebases: 0);
    final change = _edit('note', 'operation', body: 'kept');
    remote.afterManifestPut = () async {
      remote.afterManifestPut = null;
      throw TimeoutException('Response lost after successful PUT');
    };
    final result = await _sync(a, [change], create: true);
    expect(result.manifest.generation, 1);
    expect(result.revisions['note']!.body, 'kept');
    final writes = remote.writes;
    final restarted = WebDavV2(remote, deviceId: 'device-a');
    final replay = await _sync(restarted, [change]);
    expect(replay.manifest.commitId, result.manifest.commitId);
    expect(remote.writes, writes);
  });

  test('lost response resolves against a descendant from another writer',
      () async {
    final remote = _MemoryWebDav();
    final a = WebDavV2(remote, deviceId: 'device-a', maxRebases: 0);
    final b = WebDavV2(remote, deviceId: 'device-b');
    final change = _edit('note', 'operation', body: 'first');
    remote.afterManifestPut = () async {
      remote.afterManifestPut = null;
      await _sync(
        b,
        [_edit('note', 'descendant', base: 'operation', body: 'next')],
      );
      throw TimeoutException('Response lost after next commit');
    };
    final result = await _sync(a, [change], create: true);
    expect(result.manifest.generation, 2);
    expect(result.revisions['note']!.body, 'next');
    expect(result.manifest.conflicts, isEmpty);
    final writes = remote.writes;
    final restarted = WebDavV2(remote, deviceId: 'device-a');
    final replay = await _sync(restarted, [change]);
    expect(replay.revisions['note']!.body, 'next');
    expect(replay.operationRevisions['operation']!.body, 'first');
    expect(remote.writes, writes);
  });

  test('a timeout before CAS is retried against a fresh manifest', () async {
    final remote = _MemoryWebDav();
    final a = WebDavV2(remote, deviceId: 'device-a');
    await _sync(a, [_edit('note', 'base', body: 'original')], create: true);
    remote.beforeManifestPut = (_) async {
      remote.beforeManifestPut = null;
      throw TimeoutException('PUT never reached server');
    };
    final result =
        await _sync(a, [_edit('note', 'new', base: 'base', body: 'new')]);
    expect(result.manifest.generation, 2);
    expect(result.revisions['note']!.body, 'new');
    expect(remote.successfulRevisionPuts, 2);
  });

  test('bounds repeated 412 and leaves the published manifest intact',
      () async {
    final remote = _MemoryWebDav();
    final a = WebDavV2(remote, deviceId: 'device-a', maxRebases: 2);
    final original =
        await _sync(a, [_edit('note', 'base', body: 'A')], create: true);
    remote.rejectManifestPuts = true;
    await expectLater(
      _sync(a, [_edit('note', 'new', base: 'base', body: 'B')]),
      throwsA(_failure(WebDavV2Failure.contention)),
    );
    expect(remote.failedManifestPuts, 3);
    expect(remote.successfulRevisionPuts, 2);
    final published = await _sync(a, []);
    expect(published.manifest.commitId, original.manifest.commitId);
    expect(published.revisions['note']!.body, 'A');
    remote.rejectManifestPuts = false;
    final recovered =
        await _sync(a, [_edit('note', 'new', base: 'base', body: 'B')]);
    expect(recovered.revisions['note']!.body, 'B');
    expect(remote.successfulRevisionPuts, 2);
  });

  test('only a confirmed fresh 404 can initialize and empty sync never writes',
      () async {
    final remote = _MemoryWebDav();
    final a = WebDavV2(remote, deviceId: 'device-a');
    final edit = _edit('note', 'operation', body: 'A');
    await expectLater(
      _sync(a, [edit]),
      throwsA(_failure(WebDavV2Failure.missingManifest)),
    );
    final empty = await _sync(a, [], create: true);
    expect(empty.manifest.generation, 0);
    expect(remote.writes, 0);
    await _sync(a, [edit], create: true);
    final writes = remote.writes;
    remote.files.remove(_manifest);
    await expectLater(
      _sync(a, [edit]),
      throwsA(_failure(WebDavV2Failure.missingManifest)),
    );
    expect(remote.writes, writes);
  });

  test('read statuses, timeout, invalid ETag, and corrupt manifest stop writes',
      () async {
    final remote = _MemoryWebDav();
    final a = WebDavV2(remote, deviceId: 'device-a');
    final edit = _edit('local', 'operation', body: 'A');
    for (final status in [304, 401, 403, 500]) {
      remote.overrideManifestGet = WebDavV2Response(statusCode: status);
      await expectLater(
        _sync(a, [edit], create: true),
        throwsA(_failure(WebDavV2Failure.unexpectedStatus)),
      );
    }

    remote.failManifestGet = true;
    await expectLater(
      _sync(a, [edit], create: true),
      throwsA(isA<TimeoutException>()),
    );
    remote.failManifestGet = false;

    for (final tag in [null, 'abc', 'W/"weak"', '"x", "y"', '"valid"\n']) {
      remote.overrideManifestGet = WebDavV2Response(statusCode: 200, etag: tag);
      await expectLater(
        _sync(a, [edit], create: true),
        throwsA(_failure(WebDavV2Failure.invalidEtag)),
      );
    }
    for (final entry in <(String, WebDavV2Failure)>[
      ('{', WebDavV2Failure.corruptData),
      ('{"protocol":2}', WebDavV2Failure.corruptData),
      ('{"protocol":3}', WebDavV2Failure.unsupportedProtocol),
      (
        '{"protocol":2,"libraryId":"other","generation":1,"commitId":"c","notes":{},"conflicts":{}}',
        WebDavV2Failure.libraryMismatch,
      ),
      (
        '{"protocol":2,"libraryId":"test-library","generation":1,"commitId":"c","notes":{"../v1":{}},"conflicts":{}}',
        WebDavV2Failure.corruptData,
      ),
    ]) {
      remote.overrideManifestGet = WebDavV2Response(
        statusCode: 200,
        body: utf8.encode(entry.$1),
        etag: '"strong"',
      );
      await expectLater(
        _sync(a, [edit], create: true),
        throwsA(_failure(entry.$2)),
      );
    }
    expect(remote.writes, 0);
  });

  test('missing or changed referenced body prevents an unrelated write',
      () async {
    final remote = _MemoryWebDav();
    final a = WebDavV2(remote, deviceId: 'device-a');
    await _sync(a, [_edit('note', 'base', body: 'original')], create: true);
    final writes = remote.writes;
    const version = 'notes/note/base.json';
    final old = remote.jsonAt(version);
    remote.files.remove(version);
    for (final replace in [false, true]) {
      if (replace) {
        remote.files[version] =
            utf8.encode(jsonEncode({...old, 'body': 'changed'}));
      }
      await expectLater(
        _sync(a, [_edit('other', 'operation', body: 'new')]),
        throwsA(_failure(WebDavV2Failure.corruptData)),
      );
      expect(remote.writes, writes);
    }
  });

  test('repeated empty sync reuses verified cached heads without body GETs',
      () async {
    final remote = _MemoryWebDav();
    final a = WebDavV2(remote, deviceId: 'device-a');
    final first = await _sync(
      a,
      [
        _edit('note-a', 'a-1', body: 'A'),
        _edit('note-b', 'b-1', body: 'B'),
      ],
      create: true,
    );
    final writes = remote.writes;
    for (var replay = 0; replay < 2; replay++) {
      final before = remote.gets.length;
      final result = await _sync(a, [], cached: first.revisions.values);
      expect(remote.gets.skip(before), [_manifest]);
      expect(result.revisions['note-a']!.body, 'A');
      expect(result.revisions['note-b']!.body, 'B');
      expect(result.manifest.commitId, first.manifest.commitId);
    }
    expect(remote.writes, writes);
  });

  test('mismatched cached content falls back to the immutable remote body',
      () async {
    final remote = _MemoryWebDav();
    final a = WebDavV2(remote, deviceId: 'device-a');
    final first = await _sync(
      a,
      [
        _edit('note-a', 'a-1', body: 'A'),
        _edit('note-b', 'b-1', body: 'B'),
      ],
      create: true,
    );
    final corrupted = WebDavV2Revision.fromJson({
      ...first.revisions['note-a']!.toJson(),
      'body': 'corrupted locally',
    });
    final before = remote.gets.length;
    final writes = remote.writes;
    final result = await _sync(
      a,
      [],
      cached: [corrupted, first.revisions['note-b']!],
    );
    expect(remote.gets.skip(before), [_manifest, 'notes/note-a/a-1.json']);
    expect(result.revisions['note-a']!.body, 'A');
    expect(result.revisions['note-b']!.body, 'B');
    expect(remote.writes, writes);
  });

  test('an unpublished cache entry cannot suppress immutable creation',
      () async {
    final remote = _MemoryWebDav();
    final a = WebDavV2(remote, deviceId: 'device-a');
    final edit = _edit('new-note', 'queued', body: 'local body');
    final cached = WebDavV2Revision.fromJson({
      'noteId': edit.noteId,
      'revisionId': edit.operationId,
      'parents': [],
      'deviceId': a.deviceId,
      'body': edit.body,
      'deleted': edit.deleted,
      'fields': edit.fields,
    });
    final result = await _sync(a, [edit], create: true, cached: [cached]);
    const object = 'notes/new-note/queued.json';
    expect(remote.gets, [_manifest, object]);
    expect(remote.successfulRevisionPuts, 1);
    expect(remote.jsonAt(object)['body'], 'local body');
    expect(result.manifest.notes['new-note']!.revisionId, 'queued');
  });

  test(
      'an operation ID cannot reuse an immutable version with different content',
      () async {
    final remote = _MemoryWebDav();
    final a = WebDavV2(remote, deviceId: 'device-a');
    await _sync(a, [_edit('note', 'operation', body: 'A')], create: true);
    final writes = remote.writes;
    await expectLater(
      _sync(a, [_edit('note', 'operation', body: 'B')]),
      throwsA(_failure(WebDavV2Failure.corruptData)),
    );
    expect(remote.writes, writes);
    expect(remote.jsonAt('notes/note/operation.json')['body'], 'A');
  });
}

Future<WebDavV2Result> _sync(
  WebDavV2 client,
  List<WebDavV2Edit> edits, {
  bool create = false,
  Iterable<WebDavV2Revision> cached = const [],
}) =>
    client.synchronize(
      libraryId: _library,
      edits: edits,
      confirmedEmptyForCreation: create,
      cachedRevisions: cached,
    );

WebDavV2Edit _edit(
  String noteId,
  String id, {
  required String body,
  String? base,
  bool deleted = false,
}) =>
    WebDavV2Edit(
      noteId: noteId,
      operationId: id,
      baseRevisionId: base,
      body: body,
      deleted: deleted,
    );

Matcher _failure(WebDavV2Failure failure) => isA<WebDavV2Exception>()
    .having((error) => error.failure, 'failure', failure);

class _PairBarrier {
  final _ready = Completer<void>();
  final firstTwo = <_ManifestPut>[];

  Future<void> arrive(_ManifestPut write) async {
    if (firstTwo.length >= 2) {
      return;
    }
    firstTwo.add(write);
    if (firstTwo.length == 2) {
      _ready.complete();
    }
    await _ready.future;
  }
}

extension on List<_ManifestPut> {
  Iterable<String?> get ifMatches => map((value) => value.ifMatch);
}

class _ManifestPut {
  const _ManifestPut(this.ifMatch, this.ifNoneMatch);

  final String? ifMatch;
  final String? ifNoneMatch;
}

class _MemoryWebDav implements WebDavV2Transport {
  final files = <String, List<int>>{};
  final _etags = <String, String>{};
  final manifestWrites = <_ManifestPut>[];
  final gets = <String>[];
  var _version = 0;
  int failedManifestPuts = 0;
  int successfulRevisionPuts = 0;
  int unconditionalPuts = 0;
  int writes = 0;
  bool rejectManifestPuts = false;
  bool failManifestGet = false;
  Future<void> Function(_ManifestPut)? beforeManifestPut;
  Future<void> Function()? afterManifestPut;
  WebDavV2Response? overrideManifestGet;

  Map<String, dynamic> jsonAt(String path) =>
      jsonDecode(utf8.decode(files[path]!)) as Map<String, dynamic>;

  @override
  Future<WebDavV2Response> get(String path) async {
    gets.add(path);
    if (path == _manifest) {
      if (failManifestGet) {
        throw TimeoutException('Manifest read timed out');
      }
      final override = overrideManifestGet;
      if (override != null) {
        return override;
      }
    }
    final body = files[path];
    return body == null
        ? const WebDavV2Response(statusCode: 404)
        : WebDavV2Response(
            statusCode: 200,
            body: List.of(body),
            etag: _etags[path],
          );
  }

  @override
  Future<WebDavV2Response> put(
    String path,
    List<int> body, {
    String? ifMatch,
    String? ifNoneMatch,
  }) async {
    writes++;
    if (ifMatch == null && ifNoneMatch == null) {
      unconditionalPuts++;
    }
    final isManifest = path == _manifest;
    if (isManifest) {
      final write = _ManifestPut(ifMatch, ifNoneMatch);
      manifestWrites.add(write);
      await beforeManifestPut?.call(write);
    }

    final existed = files.containsKey(path);
    final stale = ifMatch != null && (!existed || ifMatch != _etags[path]);
    if (stale ||
        (existed && ifNoneMatch == '*') ||
        (isManifest && rejectManifestPuts)) {
      if (isManifest) {
        failedManifestPuts++;
      }
      return const WebDavV2Response(statusCode: 412);
    }
    files[path] = List.of(body);
    _etags[path] = '"etag-${++_version}"';
    if (isManifest) {
      await afterManifestPut?.call();
    } else {
      successfulRevisionPuts++;
    }
    return WebDavV2Response(statusCode: existed ? 204 : 201);
  }
}
