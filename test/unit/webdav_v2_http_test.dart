import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/models/webdav_config.dart';
import 'package:inkpaper/services/sync/webdav_v2_http.dart';

const _username = 'dav-user';
const _password = 'dav-password';
const _namespace = '/dav/库/Ink Paper/sync-v2/';

void main() {
  late _LoopbackWebDav server;
  late WebDavV2HttpTransport transport;

  setUp(() async {
    server = await _LoopbackWebDav.start();
    transport = _transportFor(server);
  });

  tearDown(() async {
    transport.close();
    await server.close();
  });

  test('preserves validators and statuses across real conditional requests',
      () async {
    const path = 'notes/note-a/revision-a.json';
    expect((await transport.get(path)).statusCode, HttpStatus.notFound);
    expect(server.collections, isEmpty);

    final create = await transport.put(path, <int>[0, 255], ifNoneMatch: '*');
    expect(create.statusCode, HttpStatus.created);
    expect(server.collections, <String>{
      _namespace,
      '${_namespace}notes/',
      '${_namespace}notes/note-a/',
    });

    final before = await transport.get(path);
    expect(before.statusCode, HttpStatus.ok);
    expect(before.body, <int>[0, 255]);
    expect(before.etag, '"version-1"');
    final cached = await transport.get(path, ifNoneMatch: before.etag);
    expect(cached.statusCode, HttpStatus.notModified);
    expect(cached.body, isEmpty);
    expect(cached.etag, before.etag);

    final update = await transport.put(path, <int>[42], ifMatch: before.etag);
    expect(update.statusCode, HttpStatus.noContent);
    expect(server.requests.last.ifMatch, before.etag);
    final stale = await transport.put(path, <int>[9], ifMatch: before.etag);
    expect(stale.statusCode, HttpStatus.preconditionFailed);
    final duplicate = await transport.put(path, <int>[9], ifNoneMatch: '*');
    expect(duplicate.statusCode, HttpStatus.preconditionFailed);
    expect(server.requests.last.ifNoneMatch, '*');
    expect((await transport.get(path)).body, <int>[42]);
  });

  test('rejects unsafe paths and unsafe write conditions before I/O', () async {
    for (final path in <String>[
      '',
      '/manifest.json',
      '../notes.json',
      'notes/./manifest.json',
      'notes//manifest.json',
      'notes/%2e%2e/manifest.json',
      'notes/a%2Fmanifest.json',
      r'notes\manifest.json',
      'manifest.json?other',
      'https://example.invalid/manifest.json',
      '_probes/payload',
    ]) {
      await expectLater(
        () => transport.get(path),
        throwsArgumentError,
        reason: path,
      );
    }
    await expectLater(
      transport.put('manifest.json', <int>[1]),
      throwsArgumentError,
    );
    await expectLater(
      transport.put('manifest.json', <int>[1], ifMatch: 'W/"old"'),
      throwsArgumentError,
    );
    await expectLater(
      transport.put(
        'manifest.json',
        <int>[1],
        ifMatch: '"old"',
        ifNoneMatch: '*',
      ),
      throwsArgumentError,
    );
    expect(server.requests, isEmpty);
  });

  test('rejects redirects without requesting their targets', () async {
    server.redirectPath = '${_namespace}manifest.json';
    server.redirectTarget = '${server.url}/$_password/outside';
    final failure = isA<WebDavV2HttpException>()
        .having(
          (error) => error.statusCode,
          'status',
          HttpStatus.temporaryRedirect,
        )
        .having(
          (error) => error.toString(),
          'description',
          isNot(contains(_password)),
        )
        .having(
          (error) => error.toString(),
          'description',
          isNot(contains(server.url)),
        );
    await expectLater(transport.get('manifest.json'), throwsA(failure));
    await expectLater(
      transport.put('manifest.json', <int>[1], ifNoneMatch: '*'),
      throwsA(failure),
    );
    expect(server.requests.map((request) => request.path), <String>[
      '${_namespace}manifest.json',
      _namespace,
      '${_namespace}manifest.json',
    ]);
  });

  test('probes a random isolated object and cleans it up', () async {
    expect((await transport.probe()).supported, isTrue);
    expect((await transport.probe()).supported, isTrue);
    final objectRequests = server.requests.where(
      (request) => request.method != 'MKCOL',
    );
    final paths = objectRequests.map((request) => request.path).toSet();
    expect(paths, hasLength(2));
    for (final path in paths) {
      expect(path, startsWith('${_namespace}_probes/'));
      expect(
        objectRequests
            .where((request) => request.path == path)
            .map((request) => request.method),
        <String>[
          'PUT',
          'GET',
          'PUT',
          'GET',
          'PUT',
          'PUT',
          'GET',
          'PUT',
          'PUT',
          'GET',
          'DELETE',
        ],
      );
    }
    expect(server.files, isEmpty);
  });

  test('requires a strong validator for the probe object', () async {
    server.weakEtag = true;
    final result = await transport.probe();
    expect(result.supported, isFalse);
    expect(result.failure, WebDavV2ProbeFailure.invalidEtag);
    expect(server.files, isEmpty);
  });

  test('detects a server that ignores If-Match', () async {
    server.ignoreIfMatch = true;
    final result = await transport.probe();
    expect(result.supported, isFalse);
    expect(result.failure, WebDavV2ProbeFailure.staleUpdateAccepted);
    expect(server.files, isEmpty);
  });

  test('detects a server that ignores If-None-Match', () async {
    server.ignoreIfNoneMatch = true;
    final result = await transport.probe();
    expect(result.supported, isFalse);
    expect(result.failure, WebDavV2ProbeFailure.duplicateCreateAccepted);
    expect(server.files, isEmpty);
  });

  test('detects side effects even when a stale write returns 412', () async {
    server.mutateOnStaleWrite = true;
    final result = await transport.probe();
    expect(result.supported, isFalse);
    expect(result.failure, WebDavV2ProbeFailure.invalidRepresentation);
    expect(server.files, isEmpty);
  });

  test('rejects a server that accepts both concurrent conditional writes',
      () async {
    server.allowConcurrentWrites = true;
    final result = await transport.probe();
    expect(result.supported, isFalse);
    expect(result.failure, WebDavV2ProbeFailure.concurrentUpdateFailed);
    expect(server.files, isEmpty);
  });

  test('bounds both declared and chunked GET responses', () async {
    transport.close();
    transport = _transportFor(server, manifestMaxBytes: 8, revisionMaxBytes: 8);
    server.overrideGet = (path, response) async {
      if (path.endsWith('manifest.json')) {
        response.contentLength = 9;
        response.add(List<int>.filled(9, 1));
      } else {
        response.headers.chunkedTransferEncoding = true;
        response.add(List<int>.filled(8, 1));
        await response.flush();
        response.add(<int>[2]);
      }
    };
    for (final path in <String>['manifest.json', 'notes/note/revision.json']) {
      await expectLater(
        transport.get(path),
        throwsA(
          isA<WebDavV2HttpException>().having(
            (error) => error.failure,
            'failure',
            WebDavV2HttpFailure.responseTooLarge,
          ),
        ),
      );
    }
    server.overrideGet = null;
    expect(
      (await transport.get('manifest.json')).statusCode,
      HttpStatus.notFound,
    );
  });

  test('rejects oversized writes before creating any collections', () async {
    transport.close();
    transport = _transportFor(server, manifestMaxBytes: 8, revisionMaxBytes: 8);
    for (final path in <String>['manifest.json', 'notes/note/revision.json']) {
      await expectLater(
        transport.put(path, List<int>.filled(9, 1), ifNoneMatch: '*'),
        throwsA(
          isA<WebDavV2HttpException>().having(
            (error) => error.failure,
            'failure',
            WebDavV2HttpFailure.requestTooLarge,
          ),
        ),
      );
    }
    expect(server.requests, isEmpty);
  });

  test('uses a small independent limit for the probe', () async {
    server.overrideGet = (_, response) async {
      response.contentLength = 1025;
      response.add(List<int>.filled(1025, 1));
    };
    final result = await transport.probe();
    expect(result.failure, WebDavV2ProbeFailure.invalidRepresentation);
    expect(server.files, isEmpty);
  });

  test('limits total GET duration while response chunks keep arriving',
      () async {
    transport.close();
    transport = _transportFor(
      server,
      requestTimeout: const Duration(milliseconds: 500),
    );
    final sentChunk = Completer<void>();
    server.overrideGet = (_, response) async {
      response.headers.chunkedTransferEncoding = true;
      for (var index = 0; index < 25; index++) {
        response.add(<int>[1]);
        await response.flush();
        if (!sentChunk.isCompleted) {
          sentChunk.complete();
        }
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
    };
    await expectLater(
      transport.get('manifest.json'),
      throwsA(
        isA<WebDavV2HttpException>().having(
          (error) => error.failure,
          'failure',
          WebDavV2HttpFailure.timeout,
        ),
      ),
    );
    expect(sentChunk.isCompleted, isTrue);
    server.overrideGet = null;
    expect(
      (await transport.get('manifest.json')).statusCode,
      HttpStatus.notFound,
    );
  });

  test('creates missing parent collection from fullSyncPath on MKCOL 409',
      () async {
    server.requireParentForMkcol = true;
    final create = await transport.put(
      'manifest.json',
      <int>[1, 2, 3],
      ifNoneMatch: '*',
    );
    expect(create.statusCode, HttpStatus.created);
    expect(server.collections, contains('/dav/库/Ink Paper/'));
    expect(server.collections, contains(_namespace));
  });

  test('supports bounded gzip decoding and rejects zip bombs', () async {
    transport.close();
    transport =
        _transportFor(server, manifestMaxBytes: 32, revisionMaxBytes: 32);
    final small = utf8.encode('hello gzip world');
    server.overrideGet = (path, response) async {
      response.headers.set(HttpHeaders.contentEncodingHeader, 'gzip');
      final payload =
          path.endsWith('manifest.json') ? small : List<int>.filled(100, 65);
      final encoded = gzip.encode(payload);
      response.contentLength = encoded.length;
      response.add(encoded);
    };

    final ok = await transport.get('manifest.json');
    expect(ok.statusCode, HttpStatus.ok);
    expect(ok.body, small);

    await expectLater(
      transport.get('notes/n/r.json'),
      throwsA(
        isA<WebDavV2HttpException>().having(
          (error) => error.failure,
          'failure',
          WebDavV2HttpFailure.responseTooLarge,
        ),
      ),
    );
  });

  test(
      'namespaceIsEmpty handles responsedescription, whitespace, http/https, and bad XML',
      () async {
    const nsPath = _namespace;
    server.overridePropfind = (response) async {
      response.statusCode = HttpStatus.multiStatus;
      response.add(
        utf8.encode('''
<d:multistatus xmlns:d="DAV:">
  <d:response>
    <d:href>  https://127.0.0.1:${server.port}$nsPath  </d:href>
  </d:response>
  <d:responsedescription>OK</d:responsedescription>
</d:multistatus>'''),
      );
    };
    expect(await transport.namespaceIsEmpty(), isTrue);

    server.overridePropfind = (response) async {
      response.statusCode = HttpStatus.multiStatus;
      response.add(utf8.encode('<broken xml'));
    };
    expect(await transport.namespaceIsEmpty(), isFalse);
  });
}

WebDavV2HttpTransport _transportFor(
  _LoopbackWebDav server, {
  Duration requestTimeout = const Duration(minutes: 5),
  int manifestMaxBytes = 16 * 1024 * 1024,
  int revisionMaxBytes = 16 * 1024 * 1024,
}) =>
    HttpOverrides.runWithHttpOverrides(
      () => WebDavV2HttpTransport(
        WebDavConfig(
          serverUrl: '${server.url}/dav/%E5%BA%93',
          syncPath: '/Ink Paper/',
          username: _username,
          password: _password,
        ),
        requestTimeout: requestTimeout,
        manifestMaxBytes: manifestMaxBytes,
        revisionMaxBytes: revisionMaxBytes,
      ),
      _RealHttpOverrides(),
    );

class _RealHttpOverrides extends HttpOverrides {}

class _LoopbackWebDav {
  _LoopbackWebDav(this._server) {
    _server.listen(_handle);
  }

  static Future<_LoopbackWebDav> start() async =>
      _LoopbackWebDav(await HttpServer.bind(InternetAddress.loopbackIPv4, 0));

  final HttpServer _server;
  final collections = <String>{};
  final files = <String, ({String etag, List<int> body})>{};
  final requests =
      <({String method, String path, String? ifMatch, String? ifNoneMatch})>[];
  var _version = 0;
  bool weakEtag = false;
  bool ignoreIfMatch = false;
  bool ignoreIfNoneMatch = false;
  bool mutateOnStaleWrite = false;
  bool allowConcurrentWrites = false;
  bool requireParentForMkcol = false;
  Future<void> Function(String, HttpResponse)? overrideGet;
  Future<void> Function(HttpResponse)? overridePropfind;
  String? redirectPath;
  String? redirectTarget;
  final _race = Completer<void>();
  var _racingWrites = 0;

  int get port => _server.port;

  String get url => 'http://127.0.0.1:${_server.port}';

  Future<void> close() async {
    await _server.close(force: true);
  }

  Future<void> _handle(HttpRequest request) async {
    final path = '/${request.uri.pathSegments.join('/')}';
    final method = request.method;
    final ifMatch = request.headers.value(HttpHeaders.ifMatchHeader);
    final ifNoneMatch = request.headers.value(HttpHeaders.ifNoneMatchHeader);
    requests.add(
      (method: method, path: path, ifMatch: ifMatch, ifNoneMatch: ifNoneMatch),
    );
    final body =
        await request.fold(<int>[], (result, bytes) => result..addAll(bytes));
    final response = request.response;
    final auth = request.headers.value(HttpHeaders.authorizationHeader);
    if (auth != 'Basic ${base64Encode(utf8.encode('$_username:$_password'))}') {
      response.statusCode = HttpStatus.unauthorized;
    } else if (path == redirectPath) {
      response.statusCode = HttpStatus.temporaryRedirect;
      response.headers.set(HttpHeaders.locationHeader, redirectTarget!);
    } else {
      final current = files[path];
      switch (method) {
        case 'PROPFIND':
          final override = overridePropfind;
          if (override != null) {
            await override(response);
            await response.close();
            return;
          }
          response.statusCode = HttpStatus.notFound;
        case 'MKCOL':
          if (requireParentForMkcol && path == _namespace) {
            const parent = '/dav/库/Ink Paper/';
            if (!collections.contains(parent)) {
              response.statusCode = HttpStatus.conflict;
              break;
            }
          }
          response.statusCode = collections.add(path)
              ? HttpStatus.created
              : HttpStatus.methodNotAllowed;
        case 'GET':
          final override = overrideGet;
          if (override != null) {
            try {
              await override(path, response);
              await response.close();
            } on IOException {
              // Size and timeout tests close the response before it finishes.
            }
            return;
          }
          if (current == null) {
            response.statusCode = HttpStatus.notFound;
          } else {
            final etag = weakEtag ? 'W/${current.etag}' : current.etag;
            response.headers.set(HttpHeaders.etagHeader, etag);
            if (ifNoneMatch == etag) {
              response.statusCode = HttpStatus.notModified;
            } else {
              response.add(current.body);
            }
          }
        case 'PUT':
          final parent = path.substring(0, path.lastIndexOf('/') + 1);
          if (allowConcurrentWrites && body.length == 1 && body.single >= 4) {
            _racingWrites++;
            if (_racingWrites == 2) {
              _race.complete();
            }
            await _race.future;
          }
          if (!collections.contains(parent)) {
            response.statusCode = HttpStatus.conflict;
          } else if (!ignoreIfMatch &&
              ifMatch != null &&
              ifMatch != current?.etag) {
            response.statusCode = HttpStatus.preconditionFailed;
            if (mutateOnStaleWrite && current != null) {
              files[path] = (etag: current.etag, body: body);
            }
          } else if (!ignoreIfNoneMatch &&
              ifNoneMatch == '*' &&
              current != null) {
            response.statusCode = HttpStatus.preconditionFailed;
          } else {
            files[path] = (etag: '"version-${++_version}"', body: body);
            response.statusCode =
                current == null ? HttpStatus.created : HttpStatus.noContent;
          }
        case 'DELETE':
          files.remove(path);
          response.statusCode = HttpStatus.noContent;
        default:
          response.statusCode = HttpStatus.methodNotAllowed;
      }
    }
    await response.close();
  }
}
