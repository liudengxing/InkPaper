import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:inkpaper/models/webdav_config.dart';
import 'package:webdav_client/webdav_client.dart' as webdav;
import 'package:xml/xml.dart';

/// WebDAV 请求失败。
///
/// 统一封装 HTTP 状态码、错误类型与可读路径信息，避免底层异常丢失上下文。
class WebDavException implements Exception {
  WebDavException(this.action, this.path, this.cause, {int? statusCode})
      : statusCode = statusCode ?? _responseStatusCode(cause);

  final String action;
  final String path;
  final Object cause;
  final int? statusCode;

  @override
  String toString() {
    final details = _describeCause(cause);
    // 只留文件名：完整路径会把提示撑爆，手机上一行都显示不完。
    final trimmed = path.endsWith('/') && path.length > 1
        ? path.substring(0, path.length - 1)
        : path;
    final name = trimmed.split('/').last;
    return '$action $name 失败${details.isEmpty ? '' : '：$details'}';
  }
}

class _WebDavHttpStatusException implements Exception {
  const _WebDavHttpStatusException(
    this.method,
    this.statusCode, {
    this.reasonPhrase,
    this.retryAfter,
  });

  final String method;
  final int statusCode;
  final String? reasonPhrase;
  final String? retryAfter;

  @override
  String toString() {
    final reason = reasonPhrase?.trim() ?? '';
    return reason.isEmpty
        ? '$method HTTP $statusCode'
        : '$method HTTP $statusCode $reason';
  }
}

int? _responseStatusCode(Object cause) {
  if (cause is WebDavException) {
    return cause.statusCode;
  }
  if (cause is _WebDavHttpStatusException) {
    return cause.statusCode;
  }
  try {
    final dynamic error = cause;
    // ignore: avoid_dynamic_calls
    final Object? status = error.response?.statusCode;
    return status is int ? status : null;
  } on Object {
    return null;
  }
}

const Set<int> _transientWebDavStatusCodes = <int>{
  HttpStatus.tooManyRequests,
  HttpStatus.badGateway,
  HttpStatus.serviceUnavailable,
  HttpStatus.gatewayTimeout,
};

Duration? _parseRetryAfter(Object cause, Duration maxDelay) {
  String? raw;
  if (cause is _WebDavHttpStatusException) {
    raw = cause.retryAfter;
  } else if (cause is WebDavException) {
    return _parseRetryAfter(cause.cause, maxDelay);
  } else {
    try {
      final dynamic error = cause;
      // ignore: avoid_dynamic_calls
      final Object? headers = error.response?.headers;
      if (headers == null) {
        return null;
      }

      if (headers is Map) {
        for (final entry in headers.entries) {
          if (entry.key.toString().toLowerCase() == 'retry-after') {
            final value = entry.value;
            if (value is List && value.isNotEmpty) {
              raw = value.first?.toString();
            } else {
              raw = value?.toString();
            }
            break;
          }
        }
      } else {
        final dynamic headerObj = headers;
        // ignore: avoid_dynamic_calls
        final Object? value = headerObj.value('retry-after');
        raw = value?.toString();
      }
    } on Object {
      return null;
    }
  }

  if (raw == null) {
    return null;
  }
  final trimmed = raw.trim();
  if (trimmed.isEmpty) {
    return null;
  }
  final seconds = int.tryParse(trimmed);
  if (seconds == null || seconds < 0) {
    return null;
  }
  if (seconds > maxDelay.inSeconds + 1) {
    return maxDelay;
  }
  final parsed = Duration(seconds: seconds);
  return parsed > maxDelay ? maxDelay : parsed;
}

bool _isTransientNetworkError(Object cause) {
  if (cause is WebDavException) {
    return _isTransientNetworkError(cause.cause);
  }
  return cause is SocketException ||
      cause is HttpException ||
      cause is TimeoutException ||
      cause is HandshakeException;
}

/// 执行 WebDAV 请求，在可重试的瞬态 HTTP 状态码（429/502/503/504）下退避重试；
/// 对幂等读请求（[retryOnNetworkError] 为 true）同时容忍保活连接断开/超时重试。
///
/// 优先尊重响应头里的数值型 `Retry-After`（秒），并限制在 [maxDelay] 内；
/// 其余情况按指数退避（`initialDelay * 2^(attempt-1)`）等待。
Future<T> runWebDavWithRetry<T>(
  Future<T> Function() action, {
  int maxAttempts = 5,
  Duration initialDelay = const Duration(seconds: 1),
  Duration maxDelay = const Duration(seconds: 16),
  bool retryOnNetworkError = false,
  Future<void> Function(Duration)? sleep,
}) async {
  assert(maxAttempts >= 1, 'maxAttempts must be at least 1');
  final delayFn = sleep ?? Future<void>.delayed;

  var attempt = 1;
  while (true) {
    try {
      return await action();
    } on Object catch (e) {
      final statusCode = _responseStatusCode(e);
      final isTransientStatus = statusCode != null &&
          _transientWebDavStatusCodes.contains(statusCode);
      final isTransientNet = retryOnNetworkError && _isTransientNetworkError(e);
      if ((!isTransientStatus && !isTransientNet) || attempt >= maxAttempts) {
        rethrow;
      }

      final retryAfter = _parseRetryAfter(e, maxDelay);
      final computed = retryAfter ?? (initialDelay * (1 << (attempt - 1)));
      final wait = computed > maxDelay ? maxDelay : computed;
      await delayFn(wait);
      attempt++;
    }
  }
}

String _normalizeDirKey(String path) {
  final parts = path.split('/').where((p) => p.isNotEmpty);
  if (parts.isEmpty) {
    return '/';
  }
  return '/${parts.join('/')}';
}

/// 是否是 gzip 内容（魔数 `1f 8b`）。用于兼容旧版明文备份。
bool isGzipPayload(List<int> bytes) =>
    bytes.length >= 2 && bytes[0] == 0x1f && bytes[1] == 0x8b;

String _describeCause(Object cause) {
  if (cause is _WebDavHttpStatusException) {
    return cause.toString();
  }
  if (cause is WebDavException) {
    return _describeCause(cause.cause);
  }
  if (cause is SocketException) {
    return cause.message.isNotEmpty ? cause.message : cause.toString();
  }
  if (cause is TimeoutException) {
    return cause.message ?? '请求超时';
  }
  if (cause is HttpException) {
    return cause.message;
  }
  final parts = <String>[];
  try {
    // 兼容测试或外层传入的 dio 风格异常结构。
    final dynamic e = cause;
    // ignore: avoid_dynamic_calls
    final type = e.type?.toString();
    // ignore: avoid_dynamic_calls
    final status = e.response?.statusCode?.toString();
    // ignore: avoid_dynamic_calls
    final message = e.message?.toString();
    // ignore: avoid_dynamic_calls
    final inner = e.error?.toString();
    if (type != null && type.isNotEmpty) {
      parts.add(type.replaceFirst('DioExceptionType.', ''));
    }
    if (status != null) {
      parts.add('HTTP $status');
    }
    if (message != null && message.isNotEmpty) {
      parts.add(message);
    }
    if (inner != null && inner.isNotEmpty) {
      parts.add(inner);
    }
  } on Object {
    // 不是 dio 异常，或字段结构变了，退回原始描述
  }
  if (parts.isEmpty) {
    parts.add(cause.toString());
  }
  return parts.join('; ');
}

const String _propfindBody = '<?xml version="1.0" encoding="utf-8"?>'
    '<d:propfind xmlns:d="DAV:">'
    '<d:prop>'
    '<d:resourcetype/>'
    '<d:getcontentlength/>'
    '<d:getcontenttype/>'
    '<d:getetag/>'
    '<d:getlastmodified/>'
    '<d:creationdate/>'
    '</d:prop>'
    '</d:propfind>';

final Uint8List _propfindBodyBytes =
    Uint8List.fromList(utf8.encode(_propfindBody));

const Duration _connectTimeout = Duration(seconds: 30);
const Duration _headerTimeout = Duration(seconds: 30);
const Duration _chunkIdleTimeout = Duration(seconds: 45);
const Duration _streamUploadTimeout = Duration(minutes: 15);
const int _maxRedirects = 5;

/// WebDAV 客户端服务
///
/// 直接基于 `dart:io` [HttpClient] 实现轻量 WebDAV 协议传输：
/// - 预发送 Basic 认证，避免每次读写额外的 `OPTIONS` 与 `MKCOL` 探针请求；
/// - `PUT`/`GET` 直接按分块流式收发，无逐字节分配与大文件内存缓冲；
/// - `getFileInfo` 发送不带尾部 `/` 的 `PROPFIND Depth: 0`，正确返回文件 ETag/大小；
/// - `dispose()` 立即关闭底层 `HttpClient` 连接池。
class WebDavService {
  HttpClient? _httpClient;
  Uri? _baseUri;
  List<String> _basePathSegments = const <String>[];
  String? _authorization;
  WebDavConfig? _config;

  /// 本次会话里已确认存在的目录，避免每上传一个文件都 mkdir 一次。
  /// 几十张图逐个检查目录会让备份在慢速或限流 WebDAV 上失败。
  final Set<String> _ensuredDirs = <String>{};

  HttpClient _requireClient() {
    final client = _httpClient;
    if (client == null || _baseUri == null) {
      throw Exception('客户端未初始化');
    }
    return client;
  }

  String? _parentDir(String remotePath) {
    final normalized = _normalizeDirKey(remotePath);
    final slash = normalized.lastIndexOf('/');
    if (slash <= 0) {
      return null;
    }
    final parent = normalized.substring(0, slash);
    return parent.isEmpty || parent == '/' ? null : parent;
  }

  void _evictDirOnMissingParent(String? parentDir, Object error) {
    if (parentDir == null) {
      return;
    }
    final status = _responseStatusCode(error);
    if (status == HttpStatus.notFound || status == HttpStatus.conflict) {
      final key = _normalizeDirKey(parentDir);
      final prefix = '$key/';
      _ensuredDirs.removeWhere((dir) => dir == key || dir.startsWith(prefix));
    }
  }

  Uri _resolveUri(String remotePath, {bool trailingSlash = false}) {
    final base = _baseUri!;
    final remoteSegments =
        remotePath.split('/').where((s) => s.isNotEmpty).toList();
    final combined = <String>[..._basePathSegments, ...remoteSegments];
    if (combined.isEmpty) {
      return Uri(
        scheme: base.scheme,
        host: base.host,
        port: base.hasPort ? base.port : null,
        path: '/',
      );
    }
    if (trailingSlash) {
      combined.add('');
    }
    return Uri(
      scheme: base.scheme,
      host: base.host,
      port: base.hasPort ? base.port : null,
      pathSegments: combined,
    );
  }

  bool _isSameOrigin(Uri target) {
    final base = _baseUri!;
    return target.scheme == base.scheme &&
        target.host == base.host &&
        target.port == base.port;
  }

  void _applyCommonHeaders(
    HttpClientRequest request, {
    Map<String, String>? headers,
    bool includeAuth = true,
  }) {
    request.followRedirects = false;
    final auth = _authorization;
    if (includeAuth && auth != null) {
      request.headers.set(HttpHeaders.authorizationHeader, auth);
    }
    if (headers != null) {
      headers.forEach(request.headers.set);
    }
  }

  static bool _isRedirectStatus(int statusCode) =>
      statusCode == HttpStatus.movedPermanently ||
      statusCode == HttpStatus.found ||
      statusCode == HttpStatus.seeOther ||
      statusCode == HttpStatus.temporaryRedirect ||
      statusCode == HttpStatus.permanentRedirect;

  Future<HttpClientResponse> _openAndSend(
    String method,
    Uri initialUri, {
    Map<String, String>? headers,
    Uint8List? bodyBytes,
    Duration timeout = _headerTimeout,
  }) async {
    final client = _requireClient();
    var uri = initialUri;
    final allowCrossOriginRedirect = method == 'GET' || method == 'HEAD';

    for (var hop = 0; hop <= _maxRedirects; hop++) {
      final request =
          await client.openUrl(method, uri).timeout(_connectTimeout);
      final sameOrigin = _isSameOrigin(uri);
      _applyCommonHeaders(
        request,
        headers: headers,
        includeAuth: sameOrigin,
      );
      if (bodyBytes != null) {
        request.contentLength = bodyBytes.length;
        request.add(bodyBytes);
      } else if (method != 'GET' && method != 'HEAD' && method != 'DELETE') {
        request.contentLength = 0;
      }

      final response = await request.close().timeout(timeout);
      if (_isRedirectStatus(response.statusCode) && hop < _maxRedirects) {
        final location = response.headers.value(HttpHeaders.locationHeader);
        await response.drain<void>();
        if (location != null && location.trim().isNotEmpty) {
          final nextUri = uri.resolve(location.trim());
          if (_isSameOrigin(nextUri) || allowCrossOriginRedirect) {
            uri = nextUri;
            continue;
          }
        }
        throw _WebDavHttpStatusException(
          method,
          response.statusCode,
          reasonPhrase: response.reasonPhrase,
        );
      }
      return response;
    }

    throw _WebDavHttpStatusException(method, HttpStatus.movedPermanently);
  }

  Never _throwForResponse(String method, HttpClientResponse response) {
    throw _WebDavHttpStatusException(
      method,
      response.statusCode,
      reasonPhrase: response.reasonPhrase,
      retryAfter: response.headers.value('retry-after'),
    );
  }

  Future<Uint8List> _readResponseBytes(
    HttpClientResponse response, {
    Duration timeout = _chunkIdleTimeout,
  }) async {
    final builder = BytesBuilder(copy: false);
    await for (final chunk in response.timeout(timeout)) {
      builder.add(chunk);
    }
    return builder.takeBytes();
  }

  /// 初始化客户端
  Future<void> initialize(WebDavConfig config) async {
    if (!config.isValid) {
      throw Exception('WebDAV 配置无效');
    }

    final parsed = Uri.tryParse(config.serverUrl.trim());
    if (parsed == null || !parsed.hasScheme || parsed.host.isEmpty) {
      throw Exception('WebDAV 服务器地址无效');
    }

    _httpClient?.close(force: true);
    _config = config;
    _baseUri = parsed;
    _basePathSegments =
        parsed.pathSegments.where((s) => s.isNotEmpty).toList(growable: false);
    _authorization = (config.username.isNotEmpty || config.password.isNotEmpty)
        ? 'Basic ${base64Encode(utf8.encode('${config.username}:${config.password}'))}'
        : null;
    _ensuredDirs.clear();
    _httpClient = HttpClient()
      ..connectionTimeout = _connectTimeout
      ..idleTimeout = const Duration(seconds: 15)
      ..autoUncompress = false;
  }

  /// 测试连接
  Future<bool> testConnection() async {
    try {
      _requireClient();
      final config = _config;
      if (config == null) {
        throw Exception('WebDAV 配置缺失');
      }

      // 尝试列出根目录
      await listFiles('/');
      final probePath =
          '${config.fullSyncPath}.InkPaper-connection-${DateTime.now().millisecondsSinceEpoch}.txt';
      await uploadFile(probePath, 'InkPaper WebDAV connection test');
      try {
        await deleteFile(probePath);
      } on Object {
        // 删除探测文件是清理动作；连接测试只要求目录可写。
      }

      return true;
    } on Object {
      return false;
    }
  }

  /// 创建文件夹
  Future<void> createFolder(String path) async {
    try {
      _requireClient();
      await _ensureDirectoryExists(path);
    } on Object catch (e) {
      throw WebDavException('创建目录', path, e);
    }
  }

  /// 检查文件/文件夹是否存在
  Future<bool> exists(String path) async {
    _requireClient();

    try {
      final isDirHint = path.endsWith('/');
      final uri = _resolveUri(path, trailingSlash: isDirHint);
      return await runWebDavWithRetry<bool>(() async {
        final response = await _openAndSend(
          'PROPFIND',
          uri,
          headers: const <String, String>{
            'Depth': '0',
            HttpHeaders.contentTypeHeader: 'application/xml; charset=utf-8',
          },
          bodyBytes: _propfindBodyBytes,
        );
        final status = response.statusCode;
        await response.drain<void>();
        if (status == HttpStatus.notFound) {
          return false;
        }
        if (status == HttpStatus.multiStatus ||
            (status >= 200 && status < 300)) {
          return true;
        }
        _throwForResponse('PROPFIND', response);
      });
    } on Object catch (e) {
      if (_responseStatusCode(e) == HttpStatus.notFound) {
        return false;
      }
      throw WebDavException('检查存在性', path, e);
    }
  }

  static bool _isMkcolPresentStatus(int status) =>
      status == HttpStatus.ok ||
      status == HttpStatus.created ||
      status == HttpStatus.noContent ||
      status == HttpStatus.methodNotAllowed;

  Future<int> _mkcol(String dirKey) async {
    final uri = _resolveUri(dirKey, trailingSlash: true);
    return runWebDavWithRetry<int>(() async {
      final response = await _openAndSend('MKCOL', uri);
      final status = response.statusCode;
      await response.drain<void>();
      if (_isMkcolPresentStatus(status) || status == HttpStatus.conflict) {
        return status;
      }
      _throwForResponse('MKCOL', response);
    });
  }

  void _markDirAndAncestorsEnsured(String normalized) {
    final parts = normalized.split('/').where((p) => p.isNotEmpty).toList();
    var current = '';
    for (final part in parts) {
      current = '$current/$part';
      _ensuredDirs.add(current);
    }
  }

  /// 递归创建文件夹路径（已确认存在过的目录会被记住，不重复请求）
  Future<void> _ensureDirectoryExists(String path) async {
    final normalized = _normalizeDirKey(path);
    if (normalized == '/') {
      return;
    }

    if (_ensuredDirs.contains(normalized)) {
      return;
    }

    // 优先一次 MKCOL 目标目录：已存在（405）或父目录已存在（201）均只需 1 次请求。
    final directStatus = await _mkcol(normalized);
    if (_isMkcolPresentStatus(directStatus)) {
      _markDirAndAncestorsEnsured(normalized);
      return;
    }

    // 409 Conflict 表示中间父目录缺失：自顶向下逐级创建。
    final parts = normalized.split('/').where((p) => p.isNotEmpty).toList();
    var current = '';
    for (final part in parts) {
      current = '$current/$part';
      if (_ensuredDirs.contains(current)) {
        continue;
      }
      final status = await _mkcol(current);
      if (!_isMkcolPresentStatus(status)) {
        throw _WebDavHttpStatusException('MKCOL', status);
      }
      _ensuredDirs.add(current);
    }
  }

  Future<void> _putBytesWithAutoParent(
    String remotePath,
    Uint8List bytes,
  ) async {
    final parentDir = _parentDir(remotePath);
    if (parentDir != null) {
      await _ensureDirectoryExists('$parentDir/');
    }

    Future<void> sendOnce() async {
      final uri = _resolveUri(remotePath);
      await runWebDavWithRetry<void>(() async {
        final response = await _openAndSend(
          'PUT',
          uri,
          headers: const <String, String>{
            HttpHeaders.contentTypeHeader: 'application/octet-stream',
          },
          bodyBytes: bytes,
        );
        final status = response.statusCode;
        await response.drain<void>();
        if (status >= 200 && status < 300) {
          return;
        }
        _throwForResponse('PUT', response);
      });
    }

    try {
      await sendOnce();
    } on Object catch (e) {
      final status = _responseStatusCode(e);
      if (parentDir != null &&
          (status == HttpStatus.conflict || status == HttpStatus.notFound)) {
        _evictDirOnMissingParent(parentDir, e);
        await _ensureDirectoryExists('$parentDir/');
        await sendOnce();
        return;
      }
      _evictDirOnMissingParent(parentDir, e);
      rethrow;
    }
  }

  /// 上传文件（文本）
  ///
  /// 内容先 gzip 再上传：笔记备份动辄几百 KB，移动网络上行只有几 KB/s 时
  /// 明文上传会直接撞发送超时。下载侧按文件头自动识别是否压缩，旧备份
  /// （明文 JSON）仍然可以正常读取。
  Future<void> uploadFile(String remotePath, String content) async {
    try {
      _requireClient();
      final bytes = Uint8List.fromList(gzip.encode(utf8.encode(content)));
      await _putBytesWithAutoParent(remotePath, bytes);
    } on Object catch (e) {
      throw WebDavException('上传', remotePath, e);
    }
  }

  /// 上传二进制文件（图片等）
  Future<void> uploadBinaryFile(String remotePath, List<int> bytes) async {
    try {
      _requireClient();
      final uint8List = bytes is Uint8List ? bytes : Uint8List.fromList(bytes);
      await _putBytesWithAutoParent(remotePath, uint8List);
    } on Object catch (e) {
      throw WebDavException('上传', remotePath, e);
    }
  }

  /// 从本地文件流式上传（视频等大文件）。
  ///
  /// 直接把文件流交给 `HttpClientRequest.addStream`，内存占用只与分块缓冲有关。
  Future<void> uploadFileFromPath(String remotePath, String localPath) async {
    final parentDir = _parentDir(remotePath);
    try {
      final client = _requireClient();
      if (parentDir != null) {
        await _ensureDirectoryExists('$parentDir/');
      }

      final file = File(localPath);
      final length = await file.length();

      Future<void> streamOnce() async {
        final uri = _resolveUri(remotePath);
        await runWebDavWithRetry<void>(() async {
          final request =
              await client.openUrl('PUT', uri).timeout(_connectTimeout);
          _applyCommonHeaders(
            request,
            headers: const <String, String>{
              HttpHeaders.contentTypeHeader: 'application/octet-stream',
            },
          );
          request.contentLength = length;
          await request.addStream(file.openRead());
          final response = await request.close().timeout(_streamUploadTimeout);
          final status = response.statusCode;
          await response.drain<void>();
          if (status >= 200 && status < 300) {
            return;
          }
          _throwForResponse('PUT', response);
        });
      }

      try {
        await streamOnce();
      } on Object catch (e) {
        final status = _responseStatusCode(e);
        if (parentDir != null &&
            (status == HttpStatus.conflict || status == HttpStatus.notFound)) {
          _evictDirOnMissingParent(parentDir, e);
          await _ensureDirectoryExists('$parentDir/');
          await streamOnce();
          return;
        }
        rethrow;
      }
    } on Object catch (e) {
      _evictDirOnMissingParent(parentDir, e);
      throw WebDavException('上传', remotePath, e);
    }
  }

  /// 下载文件（文本），自动识别 gzip 压缩内容
  Future<String> downloadFile(String remotePath) async {
    try {
      _requireClient();
      final bytes = await _getBytes(remotePath);
      final raw = isGzipPayload(bytes) ? gzip.decode(bytes) : bytes;
      return utf8.decode(raw);
    } on Object catch (e) {
      throw WebDavException('下载', remotePath, e);
    }
  }

  /// 下载二进制文件（图片等）
  Future<List<int>> downloadBinaryFile(String remotePath) async {
    try {
      _requireClient();
      return await _getBytes(remotePath);
    } on Object catch (e) {
      throw WebDavException('下载', remotePath, e);
    }
  }

  Future<Uint8List> _getBytes(String remotePath) async {
    final uri = _resolveUri(remotePath);
    return runWebDavWithRetry<Uint8List>(
      () async {
        final response = await _openAndSend('GET', uri);
        final status = response.statusCode;
        if (status >= 200 && status < 300) {
          return _readResponseBytes(response);
        }
        await response.drain<void>();
        _throwForResponse('GET', response);
      },
      retryOnNetworkError: true,
    );
  }

  /// 流式下载二进制文件到本地路径（图片 / 视频 / 录音）。
  ///
  /// 写入临时文件后再原子改名到目标路径，避免半截文件污染缓存；使用
  /// [RandomAccessFile] 逐块背压落盘，避免 `IOSink` 异步打开失败时泄漏未捕获异常。
  Future<void> downloadFileToPath(
    String remotePath,
    String localPath,
  ) async {
    try {
      _requireClient();
      final uri = _resolveUri(remotePath);
      final target = File(localPath);
      await target.parent.create(recursive: true);

      await runWebDavWithRetry<void>(
        () async {
          final response = await _openAndSend('GET', uri);
          final status = response.statusCode;
          if (status < 200 || status >= 300) {
            await response.drain<void>();
            _throwForResponse('GET', response);
          }

          final tmp = File(
            '$localPath.part.${DateTime.now().microsecondsSinceEpoch}',
          );
          RandomAccessFile? raf;
          try {
            raf = await tmp.open(mode: FileMode.write);
            await for (final chunk in response.timeout(_chunkIdleTimeout)) {
              await raf.writeFrom(chunk);
            }
            await raf.flush();
            await raf.close();
            raf = null;
            await tmp.rename(localPath);
          } on Object {
            try {
              await raf?.close();
            } on Object {
              // 忽略清理异常，保留原始错误。
            }
            try {
              if (await tmp.exists()) {
                await tmp.delete();
              }
            } on Object {
              // 忽略临时文件清理异常。
            }
            rethrow;
          }
        },
        retryOnNetworkError: true,
      );
    } on Object catch (e) {
      throw WebDavException('下载', remotePath, e);
    }
  }

  /// 删除文件
  Future<void> deleteFile(String remotePath) async {
    try {
      _requireClient();
      final uri =
          _resolveUri(remotePath, trailingSlash: remotePath.endsWith('/'));
      await runWebDavWithRetry<void>(() async {
        final response = await _openAndSend('DELETE', uri);
        final status = response.statusCode;
        await response.drain<void>();
        if (status >= 200 && status < 300) {
          return;
        }
        _throwForResponse('DELETE', response);
      });
      if (remotePath.endsWith('/')) {
        final key = _normalizeDirKey(remotePath);
        final prefix = '$key/';
        _ensuredDirs.removeWhere((dir) => dir == key || dir.startsWith(prefix));
      }
    } on Object catch (e) {
      throw WebDavException('删除', remotePath, e);
    }
  }

  /// 列出文件夹内容
  Future<List<webdav.File>> listFiles(String path) async {
    try {
      _requireClient();
      final entries = await _propfind(path, depth: '1', trailingSlash: true);
      final selfKey = _normalizeDirKey(path);
      return entries
          .where((entry) => _normalizeDirKey(entry.path ?? '') != selfKey)
          .toList(growable: false);
    } on Object catch (e) {
      throw WebDavException('列出目录', path, e);
    }
  }

  /// 获取单个文件或目录的元信息（发送 `PROPFIND Depth: 0`，不强制补尾部 `/`）。
  Future<webdav.File?> getFileInfo(String path) async {
    try {
      _requireClient();
      final entries = await _propfind(
        path,
        depth: '0',
        trailingSlash: path.endsWith('/'),
      );
      if (entries.isEmpty) {
        return null;
      }
      final targetKey = _normalizeDirKey(path);
      for (final entry in entries) {
        if (_normalizeDirKey(entry.path ?? '') == targetKey) {
          return entry;
        }
      }
      return entries.first;
    } on Object {
      return null;
    }
  }

  Future<List<webdav.File>> _propfind(
    String path, {
    required String depth,
    required bool trailingSlash,
  }) async {
    final uri = _resolveUri(path, trailingSlash: trailingSlash);
    final bodyBytes = await runWebDavWithRetry<Uint8List>(() async {
      final response = await _openAndSend(
        'PROPFIND',
        uri,
        headers: <String, String>{
          'Depth': depth,
          HttpHeaders.contentTypeHeader: 'application/xml; charset=utf-8',
        },
        bodyBytes: _propfindBodyBytes,
      );
      final status = response.statusCode;
      if (status == HttpStatus.multiStatus || (status >= 200 && status < 300)) {
        return _readResponseBytes(response);
      }
      await response.drain<void>();
      _throwForResponse('PROPFIND', response);
    });

    if (bodyBytes.isEmpty) {
      return const <webdav.File>[];
    }
    return _parsePropfindMultistatus(utf8.decode(bodyBytes));
  }

  List<webdav.File> _parsePropfindMultistatus(String xmlText) {
    final document = XmlDocument.parse(xmlText);
    final root = document.rootElement;
    final results = <webdav.File>[];

    for (final responseEl in root.childElements) {
      if (responseEl.name.local.toLowerCase() != 'response') {
        continue;
      }

      String? rawHref;
      XmlElement? okProp;
      XmlElement? firstProp;

      for (final child in responseEl.childElements) {
        final localName = child.name.local.toLowerCase();
        if (localName == 'href') {
          rawHref = child.innerText.trim();
        } else if (localName == 'propstat') {
          XmlElement? propEl;
          String? statusText;
          for (final psChild in child.childElements) {
            final psLocal = psChild.name.local.toLowerCase();
            if (psLocal == 'prop') {
              propEl = psChild;
            } else if (psLocal == 'status') {
              statusText = psChild.innerText.trim();
            }
          }
          if (propEl != null) {
            firstProp ??= propEl;
            if (statusText != null && statusText.contains(' 200 ')) {
              okProp ??= propEl;
            }
          }
        }
      }

      if (rawHref == null || rawHref.isEmpty) {
        continue;
      }

      final prop = okProp ?? firstProp;
      var isDir = rawHref.endsWith('/');
      int? size;
      String? mimeType;
      String? eTag;
      DateTime? mTime;
      DateTime? cTime;

      if (prop != null) {
        for (final propChild in prop.childElements) {
          switch (propChild.name.local.toLowerCase()) {
            case 'resourcetype':
              if (propChild.childElements.any(
                (e) => e.name.local.toLowerCase() == 'collection',
              )) {
                isDir = true;
              }
              break;
            case 'getcontentlength':
              size = int.tryParse(propChild.innerText.trim());
              break;
            case 'getcontenttype':
              final value = propChild.innerText.trim();
              if (value.isNotEmpty) {
                mimeType = value;
              }
              break;
            case 'getetag':
              final value = propChild.innerText.trim();
              if (value.isNotEmpty) {
                eTag = value;
              }
              break;
            case 'getlastmodified':
              mTime = _parseWebDavDate(propChild.innerText.trim());
              break;
            case 'creationdate':
              cTime = _parseWebDavDate(propChild.innerText.trim());
              break;
          }
        }
      }

      final relativePath = _relativePathFromHref(rawHref, isDir: isDir);
      final segments =
          relativePath.split('/').where((s) => s.isNotEmpty).toList();
      final name = segments.isEmpty ? '' : segments.last;

      results.add(
        webdav.File(
          path: relativePath,
          isDir: isDir,
          name: name,
          mimeType: mimeType,
          size: size,
          eTag: eTag,
          cTime: cTime,
          mTime: mTime,
        ),
      );
    }

    return results;
  }

  String _relativePathFromHref(String rawHref, {required bool isDir}) {
    final resolved = _baseUri!.resolve(rawHref);
    final segments = resolved.pathSegments.where((s) => s.isNotEmpty).toList();

    var startIndex = 0;
    if (_basePathSegments.isNotEmpty &&
        segments.length >= _basePathSegments.length) {
      var prefixMatches = true;
      for (var i = 0; i < _basePathSegments.length; i++) {
        if (segments[i] != _basePathSegments[i]) {
          prefixMatches = false;
          break;
        }
      }
      if (prefixMatches) {
        startIndex = _basePathSegments.length;
      }
    }

    final rel = segments.sublist(startIndex);
    if (rel.isEmpty) {
      return '/';
    }
    return isDir ? '/${rel.join('/')}/' : '/${rel.join('/')}';
  }

  static DateTime? _parseWebDavDate(String raw) {
    if (raw.isEmpty) {
      return null;
    }
    try {
      return HttpDate.parse(raw);
    } on Object {
      return DateTime.tryParse(raw);
    }
  }

  /// 移动/重命名文件
  Future<void> moveFile(String fromPath, String toPath) async {
    _requireClient();
    final sourceUri = _resolveUri(fromPath);
    final destUri = _resolveUri(toPath);
    try {
      await runWebDavWithRetry<void>(() async {
        final response = await _openAndSend(
          'MOVE',
          sourceUri,
          headers: <String, String>{
            'Destination': destUri.toString(),
            'Overwrite': 'T',
          },
        );
        final status = response.statusCode;
        await response.drain<void>();
        if (status >= 200 && status < 300) {
          return;
        }
        _throwForResponse('MOVE', response);
      });
    } on _WebDavHttpStatusException catch (e) {
      if (e.statusCode == HttpStatus.methodNotAllowed ||
          e.statusCode == HttpStatus.notImplemented) {
        await copyFile(fromPath, toPath, overwrite: true);
        await deleteFile(fromPath);
        return;
      }
      rethrow;
    }
  }

  /// 复制文件
  Future<void> copyFile(
    String fromPath,
    String toPath, {
    bool overwrite = false,
  }) async {
    _requireClient();
    final sourceUri = _resolveUri(fromPath);
    final destUri = _resolveUri(toPath);
    await runWebDavWithRetry<void>(() async {
      final response = await _openAndSend(
        'COPY',
        sourceUri,
        headers: <String, String>{
          'Destination': destUri.toString(),
          'Overwrite': overwrite ? 'T' : 'F',
        },
      );
      final status = response.statusCode;
      await response.drain<void>();
      if (status >= 200 && status < 300) {
        return;
      }
      _throwForResponse('COPY', response);
    });
  }

  /// 获取当前配置
  WebDavConfig? get config => _config;

  /// 释放资源
  void dispose() {
    _httpClient?.close(force: true);
    _httpClient = null;
    _baseUri = null;
    _basePathSegments = const <String>[];
    _authorization = null;
    _config = null;
    _ensuredDirs.clear();
  }
}
