import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:inkpaper/models/webdav_config.dart';
import 'package:webdav_client/webdav_client.dart' as webdav;

/// WebDAV 请求失败。
///
/// webdav_client 底层是 dio，而 `DioException` 的 `toString()` 经常只有
/// 「DioException null」——类型、HTTP 状态码、内层错误全被丢掉，用户和日志
/// 都无从定位。这里把关键信息统一拼回来。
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
    final name = path.split('/').last;
    return '$action $name 失败${details.isEmpty ? '' : '：$details'}';
  }
}

int? _responseStatusCode(Object cause) {
  if (cause is WebDavException) {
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
  try {
    final dynamic error = cause;
    // ignore: avoid_dynamic_calls
    final Object? headers = error.response?.headers;
    if (headers == null) {
      return null;
    }

    String? raw;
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
  } on Object {
    return null;
  }
}

/// 执行 WebDAV 请求，仅在可重试的瞬态 HTTP 状态码（429/502/503/504）下退避重试。
///
/// 优先尊重响应头里的数值型 `Retry-After`（秒），并限制在 [maxDelay] 内；
/// 其余情况按指数退避（`initialDelay * 2^(attempt-1)`）等待。
Future<T> runWebDavWithRetry<T>(
  Future<T> Function() action, {
  int maxAttempts = 4,
  Duration initialDelay = const Duration(milliseconds: 600),
  Duration maxDelay = const Duration(seconds: 8),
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
      final isTransient = statusCode != null &&
          _transientWebDavStatusCodes.contains(statusCode);
      if (!isTransient || attempt >= maxAttempts) {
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
  final parts = <String>[];
  try {
    // webdav_client 底层是 dio；这里用 dynamic 取字段，避免为一个日志
    // 描述新增 dio 直接依赖。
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

/// WebDAV 客户端服务
///
/// 提供与 WebDAV 服务器通信的基础功能
class WebDavService {
  webdav.Client? _client;
  WebDavConfig? _config;

  /// 本次会话里已确认存在的目录，避免每上传一个文件都 readDir/mkdir 一次。
  /// 几十张图逐个检查目录会让备份在慢速或限流 WebDAV 上失败。
  final Set<String> _ensuredDirs = <String>{};

  String? _parentDir(String remotePath) {
    final slash = remotePath.lastIndexOf('/');
    if (slash <= 0) {
      return null;
    }
    final parent = _normalizeDirKey(remotePath.substring(0, slash));
    return parent == '/' ? null : parent;
  }

  void _evictDirOnMissingParent(String? parentDir, Object error) {
    if (parentDir == null) {
      return;
    }
    final status = _responseStatusCode(error);
    if (status == HttpStatus.notFound || status == HttpStatus.conflict) {
      _ensuredDirs.remove(_normalizeDirKey(parentDir));
    }
  }

  /// 初始化客户端
  Future<void> initialize(WebDavConfig config) async {
    if (!config.isValid) {
      throw Exception('WebDAV 配置无效');
    }

    _config = config;
    _ensuredDirs.clear();
    _client = webdav.newClient(
      config.serverUrl,
      user: config.username,
      password: config.password,
    );

    // 设置超时：移动网络上行常见只有几 KB/s，几百 KB 的备份要传几分钟，
    // 30/60 秒会稳定触发 sendTimeout。连接超时保持 30 秒（无响应就该报错）。
    //
    // sendTimeout 给到 15 分钟：视频备份是几百 MB 级别的上行，300 秒在
    // 1MB/s 的家宽上只能传 300MB，大视频必然撞线。真正卡死的连接由
    // receiveTimeout 与传输层的错误兜住。
    _client!.setConnectTimeout(30000);
    _client!.setSendTimeout(900000);
    _client!.setReceiveTimeout(300000);
  }

  /// 测试连接
  Future<bool> testConnection() async {
    try {
      if (_client == null) {
        throw Exception('客户端未初始化');
      }
      final config = _config;
      if (config == null) {
        throw Exception('WebDAV 配置缺失');
      }

      // 尝试列出根目录
      await runWebDavWithRetry(() => _client!.readDir('/'));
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
      if (_client == null) {
        throw Exception('客户端未初始化');
      }

      await _ensureDirectoryExists(path);
    } on Object catch (e) {
      throw WebDavException('创建目录', path, e);
    }
  }

  /// 检查文件/文件夹是否存在
  Future<bool> exists(String path) async {
    if (_client == null) {
      throw Exception('客户端未初始化');
    }

    try {
      // 如果是目录（以 / 结尾），使用 readDir
      if (path.endsWith('/')) {
        await runWebDavWithRetry(() => _client!.readDir(path));
        return true;
      }
      // 如果是文件，尝试读取父目录列表判断是否包含该文件
      final slash = path.lastIndexOf('/');
      final parentPath = slash >= 0 ? path.substring(0, slash + 1) : '/';
      final fileName = slash >= 0 ? path.substring(slash + 1) : path;
      final files =
          await runWebDavWithRetry(() => _client!.readDir(parentPath));
      return files.any((file) => file.name == fileName);
    } on Object catch (e) {
      if (_responseStatusCode(e) == HttpStatus.notFound) {
        return false;
      }
      throw WebDavException('检查存在性', path, e);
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

    // 检查路径是否已存在
    if (await exists('$normalized/')) {
      _ensuredDirs.add(normalized);
      return;
    }

    // 分割路径
    final parts = normalized.split('/').where((p) => p.isNotEmpty).toList();
    var currentPath = '/';

    // 递归创建每一级目录
    for (final part in parts) {
      currentPath += '$part/';
      final key = currentPath.substring(0, currentPath.length - 1);
      if (_ensuredDirs.contains(key)) {
        continue;
      }
      // webdav_client 的 mkdir 已处理表示目录已存在的 405。
      if (!await exists(currentPath)) {
        await runWebDavWithRetry(() => _client!.mkdir(currentPath));
      }
      _ensuredDirs.add(key);
    }
  }

  /// 上传文件（文本）
  ///
  /// 内容先 gzip 再上传：笔记备份动辄几百 KB，移动网络上行只有几 KB/s 时
  /// 明文上传会直接撞发送超时。下载侧按文件头自动识别是否压缩，旧备份
  /// （明文 JSON）仍然可以正常读取。
  Future<void> uploadFile(String remotePath, String content) async {
    final parentDir = _parentDir(remotePath);
    try {
      if (_client == null) {
        throw Exception('客户端未初始化');
      }

      final bytes = Uint8List.fromList(gzip.encode(utf8.encode(content)));

      // 自动创建所有必需的父目录
      if (parentDir != null) {
        await _ensureDirectoryExists('$parentDir/');
      }

      await runWebDavWithRetry(() => _client!.write(remotePath, bytes));
    } on Object catch (e) {
      _evictDirOnMissingParent(parentDir, e);
      throw WebDavException('上传', remotePath, e);
    }
  }

  /// 上传二进制文件（图片等）
  Future<void> uploadBinaryFile(String remotePath, List<int> bytes) async {
    final parentDir = _parentDir(remotePath);
    try {
      if (_client == null) {
        throw Exception('客户端未初始化');
      }

      // 自动创建所有必需的父目录
      if (parentDir != null) {
        await _ensureDirectoryExists('$parentDir/');
      }

      // 转换为 Uint8List
      final uint8List = bytes is Uint8List ? bytes : Uint8List.fromList(bytes);
      await runWebDavWithRetry(() => _client!.write(remotePath, uint8List));
    } on Object catch (e) {
      _evictDirOnMissingParent(parentDir, e);
      throw WebDavException('上传', remotePath, e);
    }
  }

  /// 从本地文件流式上传（视频等大文件）。
  ///
  /// [uploadBinaryFile] 要求把整个文件读进内存：一段 300MB 的视频在 2G 内存
  /// 的机器上会直接把 App 撑崩。这里交给 dio 的流式上传，内存占用只跟分块
  /// 缓冲有关。
  Future<void> uploadFileFromPath(String remotePath, String localPath) async {
    final parentDir = _parentDir(remotePath);
    try {
      if (_client == null) {
        throw Exception('客户端未初始化');
      }

      if (parentDir != null) {
        await _ensureDirectoryExists('$parentDir/');
      }

      await runWebDavWithRetry(
        () => _client!.writeFromFile(localPath, remotePath),
      );
    } on Object catch (e) {
      _evictDirOnMissingParent(parentDir, e);
      throw WebDavException('上传', remotePath, e);
    }
  }

  /// 下载文件（文本），自动识别 gzip 压缩内容
  Future<String> downloadFile(String remotePath) async {
    try {
      if (_client == null) {
        throw Exception('客户端未初始化');
      }

      final bytes = await runWebDavWithRetry(() => _client!.read(remotePath));
      final raw = isGzipPayload(bytes) ? gzip.decode(bytes) : bytes;

      return utf8.decode(raw);
    } on Object catch (e) {
      throw WebDavException('下载', remotePath, e);
    }
  }

  /// 下载二进制文件（图片等）
  Future<List<int>> downloadBinaryFile(String remotePath) async {
    try {
      if (_client == null) {
        throw Exception('客户端未初始化');
      }

      final bytes = await runWebDavWithRetry(() => _client!.read(remotePath));

      return bytes;
    } on Object catch (e) {
      throw WebDavException('下载', remotePath, e);
    }
  }

  /// 流式下载二进制文件到本地路径（视频等大文件）。
  ///
  /// 与 [downloadBinaryFile] 的差别只在内存占用：整块 read 会把几百 MB 全部
  /// 驻留内存，恢复一个大视频就可能被系统直接杀掉。
  Future<void> downloadFileToPath(
    String remotePath,
    String localPath,
  ) async {
    try {
      if (_client == null) {
        throw Exception('客户端未初始化');
      }

      await runWebDavWithRetry(
        () => _client!.read2File(remotePath, localPath),
      );
    } on Object catch (e) {
      throw WebDavException('下载', remotePath, e);
    }
  }

  /// 删除文件
  Future<void> deleteFile(String remotePath) async {
    try {
      if (_client == null) {
        throw Exception('客户端未初始化');
      }

      await runWebDavWithRetry(() => _client!.remove(remotePath));
    } on Object catch (e) {
      throw WebDavException('删除', remotePath, e);
    }
  }

  /// 列出文件夹内容
  Future<List<webdav.File>> listFiles(String path) async {
    try {
      if (_client == null) {
        throw Exception('客户端未初始化');
      }

      final list = await runWebDavWithRetry(() => _client!.readDir(path));

      return list;
    } on Object catch (e) {
      throw WebDavException('列出目录', path, e);
    }
  }

  /// 获取文件信息
  Future<webdav.File?> getFileInfo(String path) async {
    try {
      if (_client == null) {
        throw Exception('客户端未初始化');
      }

      final list = await runWebDavWithRetry(() => _client!.readDir(path));
      if (list.isNotEmpty) {
        return list.first;
      }
      return null;
    } on Object {
      return null;
    }
  }

  /// 移动/重命名文件
  Future<void> moveFile(String fromPath, String toPath) async {
    try {
      if (_client == null) {
        throw Exception('客户端未初始化');
      }

      await _client!.copy(fromPath, toPath, true);
      await runWebDavWithRetry(() => _client!.remove(fromPath));
    } on Object {
      rethrow;
    }
  }

  /// 复制文件
  Future<void> copyFile(
    String fromPath,
    String toPath, {
    bool overwrite = false,
  }) async {
    try {
      if (_client == null) {
        throw Exception('客户端未初始化');
      }

      await _client!.copy(fromPath, toPath, overwrite);
    } on Object {
      rethrow;
    }
  }

  /// 获取当前配置
  WebDavConfig? get config => _config;

  /// 释放资源
  void dispose() {
    _client = null;
    _config = null;
    _ensuredDirs.clear();
  }
}
