import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:inkpaper/platform/app_storage.dart';
import 'package:inkpaper/services/sync/webdav_v2.dart';
import 'package:inkpaper/utils/attachment_maintenance.dart';
import 'package:inkpaper/utils/local_file_uri.dart';
import 'package:path/path.dart' as p;

enum WebDavV2AssetFailure { unavailable, unsafeLocalPath, tooLarge }

class WebDavV2AssetException implements Exception {
  const WebDavV2AssetException(this.failure);

  final WebDavV2AssetFailure failure;

  @override
  String toString() => 'WebDavV2AssetException(${failure.name})';
}

/// Translates attachment destinations between the local app and sync-v2.
class WebDavV2Assets {
  WebDavV2Assets(
    this._transport, {
    Future<Directory> Function()? dataDirectory,
  }) : _dataDirectory = dataDirectory ?? getAppDataDirectory;

  static const _remoteScheme = 'inkpaper-asset://';
  static const _unavailable = 'inkpaper-asset-unavailable:';
  static const _maxBytes = 64 * 1024 * 1024;
  static const _maxCachedDigests = 4096;
  static const _markdownPathPrefix =
      r'(?:file:|inkpaper-asset://|(?:\.[/\\])?(?:images|assets|attachments|webdav_images)[/\\]|[a-zA-Z]:[/\\])';
  static final _references = RegExp(
    '\\]\\([ \\t]*(?:<($_markdownPathPrefix[^>\\r\\n]*)>|'
    '($_markdownPathPrefix'
    r'''(?:[^()\r\n]|\([^()\r\n]*\))*?))'''
    r'''(?:[ \t]+(?:"[^"\r\n]*"|'[^'\r\n]*'))?[ \t]*\)|'''
    r'''(?<![\w/=:?&%#.-])((?:file://|inkpaper-asset://)[^\s)<>"']*)''',
    caseSensitive: false,
  );
  static const _attachmentFolders = [
    'images',
    'attachments',
    'assets',
    'webdav_images',
  ];
  static final _relativeAttachment = RegExp(
    r'^(?:\.[/\\])?(?:images|assets|attachments|webdav_images)[/\\]',
    caseSensitive: false,
  );
  static final _upDirectory = RegExp(r'(^|[/\\])\.\.(?:[/\\]|$)');
  static final _assetName = RegExp(r'^([a-f0-9]{64})(\.[a-z0-9]{1,12})$');
  static final _extension = RegExp(r'^\.[a-z0-9]{1,12}$');
  static final _windowsDrive = RegExp(r'^/?[a-zA-Z]:[/\\]');

  final WebDavV2Transport _transport;
  final Future<Directory> Function() _dataDirectory;
  final Set<String> _verifiedDigests = <String>{};

  void _rememberVerifiedDigest(String digest) {
    _verifiedDigests
      ..remove(digest)
      ..add(digest);
    while (_verifiedDigests.length > _maxCachedDigests) {
      _verifiedDigests.remove(_verifiedDigests.first);
    }
  }

  /// Uploads readable app attachments before returning their remote references.
  Future<String> encode(
    String content, {
    void Function(String reference, WebDavV2AssetException error)? onError,
  }) {
    final uploads = <String>{};
    return _rewrite(content, (reference) async {
      try {
        return await _encodePath(reference, uploads);
      } on WebDavV2AssetException catch (error) {
        if (onError == null) {
          rethrow;
        }
        onError(reference, error);
        return reference;
      }
    });
  }

  Future<String> encodePath(
    String path, {
    void Function(String reference, WebDavV2AssetException error)? onError,
  }) async {
    try {
      return await _encodePath(path, <String>{});
    } on WebDavV2AssetException catch (error) {
      if (onError == null) {
        rethrow;
      }
      onError(path, error);
      return path;
    }
  }

  Future<String> _encodePath(String reference, Set<String> uploads) async {
    if (!_isLocalReference(reference)) {
      return reference;
    }
    final File file;
    final List<int>? bytes;
    try {
      file = await _localAttachment(reference);
      bytes = await _readBounded(file);
    } on FileSystemException {
      throw const WebDavV2AssetException(WebDavV2AssetFailure.unavailable);
    }
    if (bytes == null) {
      throw const WebDavV2AssetException(WebDavV2AssetFailure.unavailable);
    }
    final digest = sha256.convert(bytes).toString();
    if (!_verifiedDigests.contains(digest) && uploads.add(digest)) {
      final path = 'assets/$digest';
      final response = await _transport.put(path, bytes, ifNoneMatch: '*');
      if (response.statusCode == HttpStatus.preconditionFailed) {
        // Content-addressed key matches the SHA-256 we just computed locally.
        _rememberVerifiedDigest(digest);
      } else if (response.statusCode >= 200 && response.statusCode < 300) {
        _rememberVerifiedDigest(digest);
      } else {
        _unexpected(response.statusCode);
      }
    }
    final extension = p.extension(file.path).toLowerCase();
    final suffix = _extension.hasMatch(extension) ? extension : '.bin';
    return '$_remoteScheme$digest$suffix';
  }

  /// Materializes verified remote objects into the app's media directory.
  Future<String> decode(String content) => _rewrite(content, decodePath);

  Future<String> decodePath(String reference) async {
    if (_isLocalReference(reference)) {
      return _unavailable;
    }
    if (!reference.toLowerCase().startsWith(_remoteScheme)) {
      return reference;
    }
    final name = reference.substring(_remoteScheme.length);
    final asset = _assetName.firstMatch(name);
    if (asset == null || asset.end != name.length) {
      throw const WebDavV2Exception(WebDavV2Failure.corruptData);
    }
    final digest = asset.group(1)!;
    final root = await _dataDirectory();
    final images = await _attachmentDirectory(root, 'images', create: true);
    if (images == null) {
      throw const WebDavV2Exception(WebDavV2Failure.corruptData);
    }
    final local = File(p.join(images, 'sync_v2_$name'));
    List<int>? localBytes;
    try {
      localBytes = await _readBounded(local);
    } on WebDavV2AssetException {
      // An oversized cache entry can be replaced by the verified object.
    }
    if (localBytes == null || sha256.convert(localBytes).toString() != digest) {
      final bytes = await _download(digest);
      final staging = await Directory(images).createTemp('.sync-v2-');
      try {
        final file = File(p.join(staging.path, 'asset'));
        await file.writeAsBytes(bytes, flush: true);
        await _renameWithRetry(file, local.path);
      } finally {
        try {
          if (await staging.exists()) {
            await staging.delete(recursive: true);
          }
        } on FileSystemException {
          // Best-effort cleanup; Windows antivirus/indexers can briefly hold handles.
        }
      }
    }
    return toLocalFileUri(local.path);
  }

  static Future<String> _rewrite(
    String content,
    Future<String> Function(String) replace,
  ) async {
    final replacements = <String, String>{};
    final output = StringBuffer();
    var offset = 0;
    for (final match in _references.allMatches(content)) {
      final reference = match.group(1) ?? match.group(2) ?? match.group(3)!;
      final start = match.start + match.group(0)!.indexOf(reference);
      final replacement = replacements[reference] ??= await replace(reference);
      output
        ..write(content.substring(offset, start))
        ..write(replacement);
      offset = start + reference.length;
    }
    output.write(content.substring(offset));
    return output.toString();
  }

  static final RegExp _queryOrFragment = RegExp('[?#]');

  static bool _isLocalReference(String reference) {
    if (isRemoteAttachmentPath(reference)) {
      return _upDirectory.hasMatch(reference.split(_queryOrFragment).first);
    }
    return reference.toLowerCase().startsWith('file:') ||
        _windowsDrive.hasMatch(reference) ||
        _relativeAttachment.hasMatch(reference);
  }

  Future<File> _localAttachment(String reference) async {
    var path = reference;
    final root = await _dataDirectory();
    if (_relativeAttachment.hasMatch(reference)) {
      path = p.join(root.path, reference);
    } else if (reference.toLowerCase().startsWith('file:')) {
      path = localPathFromFileUri(reference);
    }
    if (Platform.isWindows &&
        _windowsDrive.hasMatch(path) &&
        path.startsWith('/')) {
      path = path.substring(1);
    }
    if (!p.isAbsolute(path) ||
        (Platform.isWindows &&
            (!_windowsDrive.hasMatch(path) ||
                path.substring(2).contains(':'))) ||
        _upDirectory.hasMatch(path) ||
        path.contains(RegExp(r'[\x00-\x1f\x7f]'))) {
      throw const WebDavV2AssetException(WebDavV2AssetFailure.unsafeLocalPath);
    }
    final normalized = p.normalize(path);
    // root.path 可能带 8.3 短路径名（如 Z:\BUILD-~1），而解码产出的 file URI
    // 基于 resolveSymbolicLinks() 后的长路径，预检两者都接受。
    final resolvedRootPath = await root.resolveSymbolicLinks();
    for (final name in _attachmentFolders) {
      final localDirectory = p.join(resolvedRootPath, name);
      final rawLocalDirectory = p.join(root.path, name);
      if (!p.isWithin(localDirectory, normalized) &&
          !p.isWithin(rawLocalDirectory, normalized)) {
        continue;
      }
      final directory = await _attachmentDirectory(root, name);
      if (directory == null) {
        throw const WebDavV2AssetException(WebDavV2AssetFailure.unavailable);
      }
      final file = File(normalized);
      if (await FileSystemEntity.type(file.path, followLinks: false) !=
          FileSystemEntityType.file) {
        throw const WebDavV2AssetException(WebDavV2AssetFailure.unavailable);
      }
      final resolvedPath = await file.resolveSymbolicLinks();
      if (p.isWithin(directory, resolvedPath)) {
        return File(resolvedPath);
      }
      break;
    }
    throw const WebDavV2AssetException(WebDavV2AssetFailure.unsafeLocalPath);
  }

  static Future<String?> _attachmentDirectory(
    Directory root,
    String name, {
    bool create = false,
  }) async {
    final directory = Directory(p.join(root.path, name));
    var type = await FileSystemEntity.type(directory.path, followLinks: false);
    if (create && type == FileSystemEntityType.notFound) {
      await directory.create(recursive: true);
      type = await FileSystemEntity.type(directory.path, followLinks: false);
    }
    if (type != FileSystemEntityType.directory) {
      return null;
    }
    final resolved = await directory.resolveSymbolicLinks();
    final expected = p.join(await root.resolveSymbolicLinks(), name);
    return p.equals(resolved, expected) ? resolved : null;
  }

  static Future<List<int>?> _readBounded(File file) async {
    if (await FileSystemEntity.type(file.path, followLinks: false) !=
        FileSystemEntityType.file) {
      return null;
    }
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in file.openRead()) {
      if (chunk.length > _maxBytes - bytes.length) {
        throw const WebDavV2AssetException(WebDavV2AssetFailure.tooLarge);
      }
      bytes.add(chunk);
    }
    return bytes.takeBytes();
  }

  Future<List<int>> _download(String digest) async {
    final response = await _transport.get('assets/$digest');
    if (response.statusCode != HttpStatus.ok) {
      _unexpected(response.statusCode);
    }
    if (response.body.length > _maxBytes ||
        sha256.convert(response.body).toString() != digest) {
      throw const WebDavV2Exception(WebDavV2Failure.corruptData);
    }
    _rememberVerifiedDigest(digest);
    return response.body;
  }

  static Future<void> _renameWithRetry(File source, String destination) async {
    const maxAttempts = 4;
    for (var attempt = 0; attempt < maxAttempts; attempt++) {
      try {
        await source.rename(destination);
        return;
      } on FileSystemException {
        if (attempt == maxAttempts - 1) {
          rethrow;
        }
        await Future<void>.delayed(Duration(milliseconds: 25 * (attempt + 1)));
      }
    }
  }

  static Never _unexpected(int status) => throw WebDavV2Exception(
        WebDavV2Failure.unexpectedStatus,
        statusCode: status,
      );
}
