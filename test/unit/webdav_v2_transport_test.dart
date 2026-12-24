import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/models/note_model.dart';
import 'package:inkpaper/models/webdav_config.dart';
import 'package:inkpaper/services/database_service.dart';
import 'package:inkpaper/services/sync/webdav_v2_client.dart';
import 'package:inkpaper/services/sync/webdav_v2_http.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const _config = WebDavConfig(
  serverUrl: 'https://example.invalid/dav',
  syncPath: '/Backup Folder/',
  username: 'test-user',
  password: 'test-password',
);
const _root = '/dav/Backup Folder/sync-v2/';

void main() {
  late _MemoryDav server;
  late WebDavV2HttpTransport transport;

  setUp(() {
    server = _MemoryDav();
    transport = HttpOverrides.runWithHttpOverrides(
      () => WebDavV2HttpTransport(
        _config,
        manifestMaxBytes: 4,
        revisionMaxBytes: 4,
      ),
      _ClientOverride(server),
    );
  });

  tearDown(() => transport.close());

  test(
      'explicit setup, two real note databases, automatic pull and missing manifest protection',
      () async {
    sqfliteFfiInit();
    final root = await Directory.systemTemp.createTemp('ip_v2_setup');
    addTearDown(() => root.delete(recursive: true));
    final service = DatabaseService();
    final config = _config.copyWith(enabled: true);
    transport.close();
    transport = HttpOverrides.runWithHttpOverrides(
      () => WebDavV2HttpTransport(config),
      _ClientOverride(server),
    );
    final client = WebDavV2Client(
      service,
      config,
      transport: transport,
      backupRoot: root,
    );
    Future<Database> open() async {
      final db = await databaseFactoryFfi.openDatabase(
        inMemoryDatabasePath,
        options: OpenDatabaseOptions(
          singleInstance: false,
          version: DatabaseService.schemaVersion,
          onCreate: (db, _) => DatabaseService.createSchema(db),
        ),
      );
      addTearDown(db.close);
      DatabaseService.debugOverrideDatabase(db);
      return db;
    }

    final a = await open();
    addTearDown(() => DatabaseService.debugOverrideDatabase(null));
    await expectLater(client.sync(), throwsA(isA<WebDavV2SetupRequired>()));
    expect(server.requests, isEmpty);
    final now = DateTime(2026, 12, 20);
    await service.saveNote(
      Note(id: 'note-a', content: '手机正文', createdAt: now, updatedAt: now),
    );
    await client.sync(allowSetup: true);
    expect(server.files, contains('${_root}manifest.json'));
    final b = await open();
    await client.sync(allowSetup: true);
    final imported = (await service.getNotes()).single;
    expect(imported.content, '手机正文');
    await service.saveNote(
      imported.copyWith(
        content: '电脑编辑',
        updatedAt: now.add(const Duration(minutes: 1)),
      ),
    );
    await client.sync();
    DatabaseService.debugOverrideDatabase(a);
    await client.sync();
    expect((await service.getNotes()).single.content, '电脑编辑');
    expect(
      await root.list(recursive: true).where((f) => f is File).length,
      2,
    );
    DatabaseService.debugOverrideDatabase(b);
    server.files.remove('${_root}manifest.json');
    await expectLater(client.sync(allowSetup: true), throwsStateError);
    expect(server.files.containsKey('${_root}manifest.json'), isFalse);
    final changed = WebDavV2Client(
      service,
      config.copyWith(username: 'other'),
      transport: transport,
      backupRoot: root,
    );
    await expectLater(changed.sync(), throwsA(isA<WebDavV2SetupRequired>()));
  });

  test('creates scoped collections and preserves conditional headers',
      () async {
    const path = 'notes/id/rev.json';
    expect((await transport.get(path)).statusCode, HttpStatus.notFound);
    expect(server.collections, isEmpty);
    await transport.put(path, <int>[1, 2], ifNoneMatch: '*');
    expect(
        server.requests
            .take(5)
            .map((request) => '${request.method} ${request.path}'),
        <String>[
          'GET $_root$path',
          'MKCOL $_root',
          'MKCOL ${_root}notes/',
          'MKCOL ${_root}notes/id/',
          'PUT $_root$path',
        ]);
    // ignore: close_sinks
    final creation = server.requests.last;
    expect(creation.headers[HttpHeaders.ifNoneMatchHeader], <String>['*']);
    expect(creation.headers[HttpHeaders.authorizationHeader], <String>[
      'Basic dGVzdC11c2VyOnRlc3QtcGFzc3dvcmQ=',
    ]);
    final before = await transport.get(path);
    expect(before.body, <int>[1, 2]);
    expect(before.etag, '"1:raw-tag"');
    final cached = await transport.get(path, ifNoneMatch: before.etag);
    expect(cached.statusCode, HttpStatus.notModified);
    expect(cached.etag, before.etag);
    expect(
      server.requests.last.headers[HttpHeaders.ifNoneMatchHeader],
      <String>[before.etag!],
    );
    await transport.put(path, <int>[3], ifMatch: before.etag);
    expect(
      server.requests.last.headers[HttpHeaders.ifMatchHeader],
      <String>[before.etag!],
    );
    final stale = await transport.put(path, <int>[4], ifMatch: before.etag);
    expect(stale.statusCode, HttpStatus.preconditionFailed);
    expect((await transport.get(path)).body, <int>[3]);
  });

  test('requires one atomic winner in the concurrent probe', () async {
    final result = await transport.probe();
    expect(result.supported, isTrue);
    final racing = server.requests.where(
      (request) =>
          request.method == 'PUT' &&
          request.body.length == 1 &&
          request.body.single >= 4,
    );
    expect(racing, hasLength(2));
    expect(
      racing.first.headers[HttpHeaders.ifMatchHeader],
      racing.last.headers[HttpHeaders.ifMatchHeader],
    );
    expect(racing.first.path, racing.last.path);
    expect(racing.first.path, startsWith('${_root}_probes/'));
    expect(
      server.concurrentStatuses,
      unorderedEquals(<int>[
        HttpStatus.noContent,
        HttpStatus.preconditionFailed,
      ]),
    );
    expect(server.files, isEmpty);

    server.allowBothConcurrentWrites = true;
    final broken = await transport.probe();
    expect(broken.supported, isFalse);
    expect(broken.failure, WebDavV2ProbeFailure.concurrentUpdateFailed);
    expect(
      server.concurrentStatuses.skip(2),
      <int>[HttpStatus.noContent, HttpStatus.noContent],
    );
    expect(server.files, isEmpty);
  });

  test('blocks redirects and invalid relative paths', () async {
    server.overrideResponse = (_) => _Response(
          HttpStatus.temporaryRedirect,
          headers: _Headers()
            ..set(
              HttpHeaders.locationHeader,
              'https://test-password.example.invalid/',
            ),
        );
    await expectLater(
      transport.get('manifest.json'),
      throwsA(
        _httpFailure(WebDavV2HttpFailure.redirect).having(
          (error) => error.toString(),
          'diagnostic',
          isNot(contains(_config.password)),
        ),
      ),
    );
    expect(server.requests.single.followRedirects, isFalse);
    expect(() => transport.get('../manifest.json'), throwsArgumentError);
    expect(() => transport.get('notes/%2fmanifest.json'), throwsArgumentError);
    expect(server.requests, hasLength(1));
  });

  test('checks declared lengths, streamed bytes and local writes', () async {
    server.overrideResponse = (_) => _Response(HttpStatus.ok, contentLength: 5);
    await expectLater(
      transport.get('manifest.json'),
      throwsA(_httpFailure(WebDavV2HttpFailure.responseTooLarge)),
    );
    server.overrideResponse = (_) => _Response(
          HttpStatus.ok,
          chunks: Stream<List<int>>.fromIterable(<List<int>>[
            <int>[1, 2, 3, 4],
            <int>[5],
          ]),
        );
    await expectLater(
      transport.get('notes/id/rev.json'),
      throwsA(_httpFailure(WebDavV2HttpFailure.responseTooLarge)),
    );
    await expectLater(
      transport.put('manifest.json', <int>[1, 2, 3, 4, 5], ifNoneMatch: '*'),
      throwsA(_httpFailure(WebDavV2HttpFailure.requestTooLarge)),
    );
    expect(server.requests, hasLength(2));
  });

  test('cancels its response stream on the total deadline', () async {
    transport.close();
    transport = HttpOverrides.runWithHttpOverrides(
      () => WebDavV2HttpTransport(
        _config,
        requestTimeout: const Duration(milliseconds: 120),
      ),
      _ClientOverride(server),
    );
    final cancelled = Completer<void>();
    var chunks = 0;
    Timer? timer;
    final response = StreamController<List<int>>();
    response.onListen = () {
      timer = Timer.periodic(const Duration(milliseconds: 10), (_) {
        chunks++;
        response.add(<int>[1]);
      });
    };
    response.onCancel = () {
      timer?.cancel();
      cancelled.complete();
    };
    server.overrideResponse =
        (_) => _Response(HttpStatus.ok, chunks: response.stream);
    await expectLater(
      transport.get('manifest.json'),
      throwsA(_httpFailure(WebDavV2HttpFailure.timeout)),
    );
    expect(chunks, greaterThan(0));
    expect(cancelled.isCompleted, isTrue);
    await response.close();
  });
}

TypeMatcher<WebDavV2HttpException> _httpFailure(WebDavV2HttpFailure reason) =>
    isA<WebDavV2HttpException>()
        .having((error) => error.failure, 'failure', reason);

class _ClientOverride extends HttpOverrides {
  _ClientOverride(this.server);

  final _MemoryDav server;

  @override
  HttpClient createHttpClient(SecurityContext? context) => _Client(server);
}

class _Client implements HttpClient {
  _Client(this.server);

  final _MemoryDav server;

  @override
  Duration? connectionTimeout;

  @override
  bool autoUncompress = true;

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) async =>
      _Request(server, method, url);

  @override
  void close({bool force = false}) {}

  @override
  Object? noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Request implements HttpClientRequest {
  _Request(this.server, this.method, this.uri);

  final _MemoryDav server;

  @override
  final String method;

  @override
  final Uri uri;

  @override
  final headers = _Headers();

  final body = <int>[];

  String get path => '/${uri.pathSegments.join('/')}';

  @override
  bool followRedirects = true;

  @override
  int contentLength = -1;

  @override
  void add(List<int> data) => body.addAll(data);

  @override
  Future<HttpClientResponse> close() => server.respond(this);

  @override
  Object? noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Headers implements HttpHeaders {
  final _values = <String, List<String>>{};

  @override
  ContentType? contentType;

  @override
  List<String>? operator [](String name) => _values[name.toLowerCase()];

  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {
    _values[name.toLowerCase()] = <String>[value.toString()];
  }

  @override
  Object? noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Response extends Stream<List<int>> implements HttpClientResponse {
  _Response(
    this.statusCode, {
    this.contentLength = -1,
    _Headers? headers,
    Stream<List<int>>? chunks,
  })  : headers = headers ?? _Headers(),
        _chunks = chunks ?? const Stream<List<int>>.empty();

  @override
  final int statusCode;

  @override
  final int contentLength;

  @override
  final _Headers headers;

  final Stream<List<int>> _chunks;

  @override
  StreamSubscription<List<int>> listen(
    void Function(List<int>)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) =>
      _chunks.listen(
        onData,
        onError: onError,
        onDone: onDone,
        cancelOnError: cancelOnError,
      );

  @override
  Object? noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _MemoryDav {
  final requests = <_Request>[];
  final collections = <String>{};
  final files = <String, ({String etag, List<int> body})>{};
  final concurrentStatuses = <int>[];
  _Response Function(_Request)? overrideResponse;
  bool allowBothConcurrentWrites = false;
  var _version = 0;
  Completer<void>? _firstRacingWrite;

  Future<_Response> respond(_Request request) async {
    requests.add(request);
    final override = overrideResponse;
    if (override != null) {
      return override(request);
    }
    final path = request.path;
    switch (request.method) {
      case 'PROPFIND':
        final locations = {
          path,
          ...collections.where((key) => key.startsWith(path)),
          ...files.keys.where((key) => key.startsWith(path)),
        };
        final xml =
            '<d:multistatus xmlns:d="DAV:">${locations.map((location) => '<d:response><d:href>${Uri(path: location)}</d:href></d:response>').join()}</d:multistatus>';
        return _Response(207, chunks: Stream.value(utf8.encode(xml)));
      case 'MKCOL':
        return _Response(
          collections.add(path)
              ? HttpStatus.created
              : HttpStatus.methodNotAllowed,
        );
      case 'GET':
        final file = files[path];
        if (file == null) {
          return _Response(HttpStatus.notFound);
        }
        final headers = _Headers()..set(HttpHeaders.etagHeader, file.etag);
        if (request.headers[HttpHeaders.ifNoneMatchHeader]?.single ==
            file.etag) {
          return _Response(HttpStatus.notModified, headers: headers);
        }
        return _Response(
          HttpStatus.ok,
          headers: headers,
          contentLength: file.body.length,
          chunks: Stream<List<int>>.value(file.body),
        );
      case 'PUT':
        return _put(request);
      case 'DELETE':
        files.remove(path);
        return _Response(HttpStatus.noContent);
      default:
        throw StateError('Unexpected WebDAV method');
    }
  }

  Future<_Response> _put(_Request request) async {
    final path = request.path;
    if (!collections.contains(path.substring(0, path.lastIndexOf('/') + 1))) {
      return _Response(HttpStatus.conflict);
    }
    final racing = path.startsWith('${_root}_probes/') &&
        request.body.length == 1 &&
        request.body.single >= 4;
    final original = files[path];
    if (racing) {
      final first = _firstRacingWrite;
      if (first == null) {
        final gate = Completer<void>();
        _firstRacingWrite = gate;
        await gate.future.timeout(const Duration(seconds: 2));
      } else {
        _firstRacingWrite = null;
        first.complete();
      }
    }

    final current =
        racing && allowBothConcurrentWrites ? original : files[path];
    final ifMatch = request.headers[HttpHeaders.ifMatchHeader]?.single;
    final ifNoneMatch = request.headers[HttpHeaders.ifNoneMatchHeader]?.single;
    final int status;
    if ((ifMatch != null && ifMatch != current?.etag) ||
        (ifNoneMatch == '*' && current != null)) {
      status = HttpStatus.preconditionFailed;
    } else {
      files[path] = (etag: '"${++_version}:raw-tag"', body: request.body);
      status = current == null ? HttpStatus.created : HttpStatus.noContent;
    }
    if (racing) {
      concurrentStatuses.add(status);
    }
    return _Response(status);
  }
}
