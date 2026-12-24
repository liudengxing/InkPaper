import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:inkpaper/models/webdav_config.dart';
import 'package:inkpaper/services/sync/webdav_v2.dart';
import 'package:xml/xml.dart';

enum WebDavV2ProbeFailure {
  requestFailed,
  invalidEtag,
  invalidRepresentation,
  currentUpdateRejected,
  staleUpdateAccepted,
  duplicateCreateAccepted,
  concurrentUpdateFailed,
}

class WebDavV2ProbeResult {
  const WebDavV2ProbeResult({this.failure, this.statusCode});

  final WebDavV2ProbeFailure? failure;
  final int? statusCode;

  bool get supported => failure == null;
}

enum WebDavV2HttpFailure {
  requestFailed,
  redirect,
  timeout,
  requestTooLarge,
  responseTooLarge,
}

class WebDavV2HttpException implements Exception {
  const WebDavV2HttpException(
    this.method, {
    this.statusCode,
    this.failure = WebDavV2HttpFailure.requestFailed,
  });

  final String method;
  final int? statusCode;
  final WebDavV2HttpFailure failure;

  @override
  String toString() {
    final status = statusCode;
    return 'WebDAV V2 $method ${failure.name}${status == null ? '' : ' (HTTP $status)'}';
  }
}

/// A client scoped to the `sync-v2/` collection inside the configured folder.
class WebDavV2HttpTransport implements WebDavV2Transport {
  WebDavV2HttpTransport(
    WebDavConfig config, {
    Duration requestTimeout = const Duration(minutes: 5),
    int manifestMaxBytes = 16 * 1024 * 1024,
    int revisionMaxBytes = 16 * 1024 * 1024,
  })  : _namespace = _namespaceUri(config),
        _authorization =
            'Basic ${base64Encode(utf8.encode('${config.username}:${config.password}'))}',
        _requestTimeout = requestTimeout,
        _manifestMaxBytes = manifestMaxBytes,
        _revisionMaxBytes = revisionMaxBytes,
        _client = HttpClient()
          ..connectionTimeout = _connectionTimeout(requestTimeout)
          ..autoUncompress = false;

  static const _probeDirectory = '_probes';
  static const _probeMaxBytes = 1024;
  static const _assetMaxBytes = 64 * 1024 * 1024;
  static final _pathSegment = RegExp(r'^[A-Za-z0-9._~-]+$');
  static final _unsafePathCharacters = RegExp(r'[/\\\x00-\x1f\x7f]');

  final Uri _namespace;
  final String _authorization;
  final Duration _requestTimeout;
  final int _manifestMaxBytes;
  final int _revisionMaxBytes;
  final HttpClient _client;
  final Set<String> _knownCollections = <String>{};

  /// A missing manifest alone is not proof that it is safe to initialize.
  Future<bool> namespaceIsEmpty() async {
    final reply = await _request('PROPFIND', ['']);
    if (reply.statusCode == 404) {
      return true;
    }
    if (reply.statusCode != 207) {
      return false;
    }
    final root = XmlDocument.parse(utf8.decode(reply.body)).rootElement;
    if (root.name.local != 'multistatus') {
      return false;
    }
    var sawSelf = false;
    for (final child in root.childElements) {
      if (child.name.local != 'response') {
        return false;
      }
      final href = child.childElements
          .where((e) => e.name.local == 'href')
          .single
          .innerText;
      final location =
          _namespace.replace(path: '${_namespace.path}/').resolve(href);
      final parts = location.pathSegments.where((s) => s.isNotEmpty).toList();
      final base = _namespace.pathSegments.where((s) => s.isNotEmpty).toList();
      if (location.origin != _namespace.origin ||
          parts.length < base.length ||
          !List.generate(base.length, (i) => parts[i] == base[i])
              .every((e) => e)) {
        return false;
      }
      if (parts.length == base.length) {
        sawSelf = true;
      } else if (parts.length != base.length + 1 ||
          parts.last != _probeDirectory) {
        return false;
      }
    }
    return sawSelf;
  }

  void close() => _client.close(force: true);

  /// A conditional GET preserves a 304 response for callers with a cached body.
  @override
  Future<WebDavV2Response> get(String path, {String? ifNoneMatch}) => _request(
        'GET',
        _resourceSegments(path),
        ifNoneMatch: ifNoneMatch,
      );

  @override
  Future<WebDavV2Response> put(
    String path,
    List<int> body, {
    String? ifMatch,
    String? ifNoneMatch,
  }) async {
    final segments = _resourceSegments(path);
    final creates = ifMatch == null && ifNoneMatch == '*';
    final updates = isWebDavV2StrongEtag(ifMatch) && ifNoneMatch == null;
    if (!creates && !updates) {
      throw ArgumentError(
        'A V2 write requires a strong ETag or creation condition',
      );
    }
    return _put(segments, body, ifMatch: ifMatch, ifNoneMatch: ifNoneMatch);
  }

  /// Verifies both successful and failing preconditions on an isolated object.
  Future<WebDavV2ProbeResult> probe() async {
    final random = Random.secure();
    final id = List<String>.generate(
      16,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
    final path = <String>[_probeDirectory, '$id.tmp'];
    const original = 1;
    const updated = 2;
    const rejected = <int>[3];
    var created = false;
    try {
      final create = await _put(path, const <int>[original], ifNoneMatch: '*');
      if (!_isSuccessful(create.statusCode)) {
        return WebDavV2ProbeResult(
          failure: WebDavV2ProbeFailure.requestFailed,
          statusCode: create.statusCode,
        );
      }
      created = true;

      final before = await _request('GET', path);
      final beforeFailure = _probeReadFailure(before, original);
      if (beforeFailure != null) {
        return beforeFailure;
      }
      final replace =
          await _put(path, const <int>[updated], ifMatch: before.etag);
      if (!_isSuccessful(replace.statusCode)) {
        return WebDavV2ProbeResult(
          failure: WebDavV2ProbeFailure.currentUpdateRejected,
          statusCode: replace.statusCode,
        );
      }

      final current = await _request('GET', path);
      final currentFailure = _probeReadFailure(current, updated);
      if (currentFailure != null) {
        return currentFailure;
      }
      if (before.etag == current.etag) {
        return const WebDavV2ProbeResult(
          failure: WebDavV2ProbeFailure.invalidEtag,
        );
      }
      final stale = await _put(path, rejected, ifMatch: before.etag);
      if (stale.statusCode != HttpStatus.preconditionFailed) {
        return WebDavV2ProbeResult(
          failure: _isSuccessful(stale.statusCode)
              ? WebDavV2ProbeFailure.staleUpdateAccepted
              : WebDavV2ProbeFailure.requestFailed,
          statusCode: stale.statusCode,
        );
      }
      final duplicate = await _put(path, rejected, ifNoneMatch: '*');
      if (duplicate.statusCode != HttpStatus.preconditionFailed) {
        return WebDavV2ProbeResult(
          failure: _isSuccessful(duplicate.statusCode)
              ? WebDavV2ProbeFailure.duplicateCreateAccepted
              : WebDavV2ProbeFailure.requestFailed,
          statusCode: duplicate.statusCode,
        );
      }

      final after = await _request('GET', path);
      final afterFailure = _probeReadFailure(after, updated);
      if (afterFailure != null) {
        return afterFailure;
      }
      if (after.etag != current.etag) {
        return const WebDavV2ProbeResult(
          failure: WebDavV2ProbeFailure.invalidEtag,
        );
      }
      return await _probeConcurrentWrites(path, current.etag!);
    } on WebDavV2HttpException catch (error) {
      return WebDavV2ProbeResult(
        failure: error.failure == WebDavV2HttpFailure.responseTooLarge
            ? WebDavV2ProbeFailure.invalidRepresentation
            : WebDavV2ProbeFailure.requestFailed,
        statusCode: error.statusCode,
      );
    } finally {
      if (created) {
        try {
          await _request('DELETE', path);
        } on WebDavV2HttpException {
          // Only the randomly named probe object can be left behind.
        }
      }
    }
  }

  Future<WebDavV2ProbeResult> _probeConcurrentWrites(
    List<String> path,
    String etag,
  ) async {
    const left = 4;
    const right = 5;
    final results = await Future.wait(<Future<WebDavV2Response>>[
      _put(path, const <int>[left], ifMatch: etag),
      _put(path, const <int>[right], ifMatch: etag),
    ]);
    final winner = _isSuccessful(results.first.statusCode) ? 0 : 1;
    if (!_isSuccessful(results[winner].statusCode) ||
        results[1 - winner].statusCode != HttpStatus.preconditionFailed) {
      return const WebDavV2ProbeResult(
        failure: WebDavV2ProbeFailure.concurrentUpdateFailed,
      );
    }
    final stored = await _request('GET', path);
    final failure = _probeReadFailure(stored, winner == 0 ? left : right);
    if (failure != null) {
      return failure;
    }
    if (stored.etag == etag) {
      return const WebDavV2ProbeResult(
        failure: WebDavV2ProbeFailure.invalidEtag,
      );
    }
    return const WebDavV2ProbeResult();
  }

  Future<WebDavV2Response> _put(
    List<String> segments,
    List<int> body, {
    String? ifMatch,
    String? ifNoneMatch,
  }) async {
    if (body.length > _objectLimit(segments)) {
      throw const WebDavV2HttpException(
        'PUT',
        failure: WebDavV2HttpFailure.requestTooLarge,
      );
    }
    await _ensureCollections(segments);
    final response = await _request(
      'PUT',
      segments,
      body: body,
      ifMatch: ifMatch,
      ifNoneMatch: ifNoneMatch,
    );
    if (response.statusCode == HttpStatus.notFound ||
        response.statusCode == HttpStatus.conflict) {
      _knownCollections.clear();
    }
    return response;
  }

  Future<void> _ensureCollections(List<String> resource) async {
    for (var length = 0; length < resource.length; length++) {
      final segments = resource.take(length).toList();
      final collection = segments.join('/');
      if (_knownCollections.contains(collection)) {
        continue;
      }
      final response = await _request('MKCOL', <String>[...segments, '']);
      // RFC 4918 also uses 405 when the collection URL already exists.
      if (response.statusCode != HttpStatus.created &&
          response.statusCode != HttpStatus.methodNotAllowed) {
        _knownCollections.clear();
        throw WebDavV2HttpException('MKCOL', statusCode: response.statusCode);
      }
      _knownCollections.add(collection);
    }
  }

  Future<WebDavV2Response> _request(
    String method,
    List<String> segments, {
    List<int>? body,
    String? ifMatch,
    String? ifNoneMatch,
  }) async {
    final uri = _namespace.replace(
      pathSegments: <String>[..._namespace.pathSegments, ...segments],
    );
    final elapsed = Stopwatch()..start();
    Duration remaining() => _requestTimeout - elapsed.elapsed;
    var abandoned = false;
    try {
      final request = await _client.openUrl(method, uri).then((opened) {
        if (abandoned) {
          opened.done.ignore();
          opened.abort();
        }
        return opened;
      }).timeout(
        remaining(),
        onTimeout: () {
          abandoned = true;
          throw TimeoutException('WebDAV connection timed out');
        },
      );
      request.followRedirects = false;
      if (method == 'PROPFIND') {
        request.headers.set('Depth', '1');
      }
      request.headers.set(HttpHeaders.authorizationHeader, _authorization);
      request.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
      if (method == 'GET') {
        request.headers.set(HttpHeaders.cacheControlHeader, 'no-cache');
      }
      if (ifMatch != null) {
        request.headers.set(HttpHeaders.ifMatchHeader, ifMatch);
      }
      if (ifNoneMatch != null) {
        request.headers.set(HttpHeaders.ifNoneMatchHeader, ifNoneMatch);
      }
      if (body != null) {
        request.headers.contentType = ContentType.binary;
        request.contentLength = body.length;
        request.add(body);
      } else {
        request.contentLength = 0;
      }
      final response = await request.close().timeout(
        remaining(),
        onTimeout: () {
          request.abort();
          throw TimeoutException('WebDAV request timed out');
        },
      );
      final status = response.statusCode;
      if (status >= 300 && status < 400 && status != HttpStatus.notModified) {
        await response.listen(null).cancel();
        throw WebDavV2HttpException(
          method,
          statusCode: status,
          failure: WebDavV2HttpFailure.redirect,
        );
      }
      final etags = response.headers[HttpHeaders.etagHeader];
      final acceptsBody =
          (method == 'GET' || method == 'PROPFIND') && _isSuccessful(status);
      final limit = _objectLimit(segments);
      if (acceptsBody && response.contentLength > limit) {
        await response.listen(null).cancel();
        throw _oversize(method, status);
      }
      final encodings = response.headers[HttpHeaders.contentEncodingHeader];
      if (acceptsBody &&
          encodings != null &&
          (encodings.length != 1 ||
              encodings.single.toLowerCase() != 'identity')) {
        await response.listen(null).cancel();
        throw WebDavV2HttpException(method, statusCode: status);
      }

      final builder = acceptsBody ? BytesBuilder(copy: false) : null;
      final stream = StreamIterator<List<int>>(response);
      try {
        while (await stream.moveNext().timeout(remaining())) {
          if (elapsed.elapsed >= _requestTimeout) {
            throw TimeoutException('WebDAV response timed out');
          }
          if (builder != null) {
            final chunk = stream.current;
            if (chunk.length > limit - builder.length) {
              throw _oversize(method, status);
            }
            builder.add(chunk);
          }
        }
      } finally {
        await stream.cancel();
      }
      return WebDavV2Response(
        statusCode: status,
        body: builder?.takeBytes() ?? const <int>[],
        etag: etags?.length == 1 ? etags!.single : null,
      );
    } on WebDavV2HttpException {
      rethrow;
    } on TimeoutException {
      throw WebDavV2HttpException(method, failure: WebDavV2HttpFailure.timeout);
    } on Exception {
      // Socket and HTTP errors can include the configured URL or server body.
      throw WebDavV2HttpException(method);
    }
  }

  int _objectLimit(List<String> segments) {
    if (segments.first == _probeDirectory) {
      return _probeMaxBytes;
    }
    if (segments.first == WebDavV2.manifestPath) {
      return _manifestMaxBytes;
    }
    return segments.first == 'assets' ? _assetMaxBytes : _revisionMaxBytes;
  }

  static Duration _connectionTimeout(Duration requestTimeout) {
    const ceiling = Duration(seconds: 30);
    return requestTimeout < ceiling ? requestTimeout : ceiling;
  }

  static WebDavV2HttpException _oversize(String method, int status) =>
      WebDavV2HttpException(
        method,
        statusCode: status,
        failure: WebDavV2HttpFailure.responseTooLarge,
      );

  static Uri _namespaceUri(WebDavConfig config) {
    final rawUrl = config.serverUrl.trim();
    final endpoint = Uri.tryParse(rawUrl);
    if (!config.isValid ||
        !config.usesSecureTransport ||
        endpoint == null ||
        endpoint.userInfo.isNotEmpty ||
        endpoint.hasQuery ||
        endpoint.hasFragment ||
        rawUrl.contains(r'\') ||
        config.username.contains(':')) {
      throw ArgumentError('Invalid WebDAV V2 configuration');
    }
    final segments = <String>[
      ...endpoint.pathSegments.where((segment) => segment.isNotEmpty),
      ...config.fullSyncPath.split('/').where((segment) => segment.isNotEmpty),
    ];
    if (segments.any(_isUnsafeSegment)) {
      throw ArgumentError('Invalid WebDAV V2 collection path');
    }
    return endpoint.replace(pathSegments: <String>[...segments, 'sync-v2']);
  }

  static List<String> _resourceSegments(String path) {
    final segments = path.split('/');
    if (segments.first == _probeDirectory ||
        segments.any(
          (segment) =>
              _isUnsafeSegment(segment) ||
              _pathSegment.firstMatch(segment)?.end != segment.length,
        )) {
      throw ArgumentError('Invalid WebDAV V2 resource path');
    }
    return segments;
  }

  static bool _isUnsafeSegment(String segment) =>
      segment == '.' ||
      segment == '..' ||
      _unsafePathCharacters.hasMatch(segment);

  static bool _isSuccessful(int status) => status >= 200 && status < 300;

  static WebDavV2ProbeResult? _probeReadFailure(
    WebDavV2Response response,
    int expected,
  ) {
    if (response.statusCode != HttpStatus.ok) {
      return WebDavV2ProbeResult(
        failure: WebDavV2ProbeFailure.requestFailed,
        statusCode: response.statusCode,
      );
    }
    if (!isWebDavV2StrongEtag(response.etag)) {
      return const WebDavV2ProbeResult(
        failure: WebDavV2ProbeFailure.invalidEtag,
      );
    }
    if (response.body.length != 1 || response.body.single != expected) {
      return const WebDavV2ProbeResult(
        failure: WebDavV2ProbeFailure.invalidRepresentation,
      );
    }
    return null;
  }
}
