import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

enum FontSource {
  gitee('Gitee', 'https://gitee.com/liudengxing233/ink-paper/raw/main/fonts/'),
  github(
    'GitHub',
    'https://raw.githubusercontent.com/liudengxing/InkPaper/main/fonts/',
  );

  const FontSource(this.label, this.base);
  final String label;
  final String base;
}

class FontPack {
  FontPack.fromJson(Map<String, dynamic> json)
      : id = json['id'] as String,
        family = json['family'] as String,
        label = json['label'] as String,
        faces = (json['faces'] as List).map((face) {
          final item = face as Map<String, dynamic>;
          return (
            name: item['name'] as String,
            bytes: item['bytes'] as int,
            sha256: item['sha256'] as String,
          );
        }).toList(growable: false);

  final String id;
  final String family;
  final String label;
  final List<({String name, int bytes, String sha256})> faces;
  int get size => faces.fold(0, (total, face) => total + face.bytes);
}

class FontPackService {
  FontPackService({Future<Directory> Function()? supportDirectory})
      : _supportDirectory = supportDirectory ?? getApplicationSupportDirectory;

  final Future<Directory> Function() _supportDirectory;

  static final instance = FontPackService();
  static const _githubContents =
      'https://api.github.com/repos/liudengxing/InkPaper/contents/fonts/';
  static const _timeout = Duration(seconds: 25);
  Future<List<FontPack>>? _catalog;
  final _ready = <String>{};
  final _loading = <String, Future<bool>>{};
  bool launchPromptShown = false;

  Future<List<FontPack>> catalog() => _catalog ??= _loadCatalog();

  Future<List<FontPack>> _loadCatalog() async {
    final raw = await rootBundle.loadString('fonts/catalog.json');
    return (jsonDecode(raw) as List)
        .map((pack) => FontPack.fromJson(pack as Map<String, dynamic>))
        .toList(growable: false);
  }

  Future<FontSource> source() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString('fontPackSource') == FontSource.github.name
        ? FontSource.github
        : FontSource.gitee;
  }

  Future<void> setSource(FontSource source) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('fontPackSource', source.name);
  }

  Future<FontPack?> find(String id) async {
    return (await catalog())
        .where((pack) => pack.id == id || pack.family == id)
        .firstOrNull;
  }

  bool isReady(FontPack pack) => _ready.contains(pack.family);

  Future<bool> prepare(FontPack pack, {FontSource? downloadFrom}) async {
    return prepareWithProgress(pack, downloadFrom: downloadFrom);
  }

  /// 下载并校验整包，报告 [0, 1] 的总进度。字体在全部校验完成后才注册。
  Future<bool> prepareWithProgress(
    FontPack pack, {
    FontSource? downloadFrom,
    ValueChanged<double>? onProgress,
  }) async {
    if (isReady(pack)) {
      onProgress?.call(1);
      return true;
    }
    final pending = _loading[pack.family];
    if (pending != null) {
      final ready = await pending;
      if (ready || downloadFrom == null) {
        return ready;
      }
    }
    final operation = _loading.putIfAbsent(
      pack.family,
      () => _prepare(pack, downloadFrom, onProgress ?? (_) {}),
    );
    try {
      final ready = await operation;
      return ready;
    } finally {
      if (identical(_loading[pack.family], operation)) {
        unawaited(_loading.remove(pack.family));
      }
    }
  }

  Future<bool> _prepare(
    FontPack pack,
    FontSource? downloadFrom,
    ValueChanged<double> report,
  ) async {
    final total = pack.size;
    var completed = 0;
    double progress(int loaded) =>
        total <= 0 ? 0 : (completed + loaded).clamp(0, total) / total;
    var shown = -1.0;
    void reportProgress(double value) {
      if (value > shown) {
        shown = value;
        report(value);
      }
    }

    reportProgress(0);
    final root = await _supportDirectory();
    final directory = Directory(p.join(root.path, 'font_packs', pack.id));
    final loader = FontLoader(pack.family);
    if (downloadFrom == null) {
      // 冷启动离线加载路径：多字重并行读盘并在后台 Isolate 做 SHA-256 校验，避免阻塞 UI 线程。
      final loadedFaces = await Future.wait<Uint8List?>(
        pack.faces.map((face) async {
          final file = File(p.join(directory.path, face.name));
          if (!await file.exists() || await file.length() != face.bytes) {
            return null;
          }
          final cached = await file.readAsBytes();
          final digest = await Isolate.run(
            () => sha256.convert(cached).toString(),
          );
          return digest == face.sha256 ? cached : null;
        }),
      );
      if (loadedFaces.any((faceData) => faceData == null)) {
        return false;
      }
      for (final data in loadedFaces) {
        loader.addFont(Future.value(ByteData.sublistView(data!)));
      }
      await loader.load();
      _ready.add(pack.id);
      reportProgress(1);
      return true;
    }

    for (final face in pack.faces) {
      final file = File(p.join(directory.path, face.name));
      Uint8List? data;
      if (await file.exists() && await file.length() == face.bytes) {
        final cached = await file.readAsBytes();
        final digest = await Isolate.run(
          () => sha256.convert(cached).toString(),
        );
        if (digest == face.sha256) {
          data = cached;
        }
      }
      if (data == null) {
        final path =
            '${Uri.encodeComponent(pack.id)}/${Uri.encodeComponent(face.name)}';
        final compressed =
            downloadFrom == FontSource.gitee && face.bytes > 10000000;
        var uri = Uri.parse(downloadFrom.base)
            .resolve(compressed ? '$path.gz' : path);
        try {
          data = await _download(
            uri,
            face.bytes,
            onProgress: total == 0 ? null : (n) => reportProgress(progress(n)),
          );
        } catch (error) {
          if (downloadFrom != FontSource.github ||
              !(error is TimeoutException ||
                  error is SocketException ||
                  (error is HttpException &&
                      error.message ==
                          'Connection closed before response was received'))) {
            rethrow;
          }
          uri = Uri.parse(_githubContents).resolve('$path?ref=main');
          data = await _download(
            uri,
            face.bytes,
            githubContents: true,
            onProgress: total == 0 ? null : (n) => reportProgress(progress(n)),
          );
        }
        final signature = switch (p.extension(face.name)) {
          '.otf' => 0x4F54544F,
          '.ttf' => 0x00010000,
          _ => null,
        };
        if (data.length < 4 ||
            ByteData.sublistView(data).getUint32(0) != signature) {
          throw const FormatException('Invalid font signature');
        }
        if (sha256.convert(data).toString() != face.sha256) {
          throw const FormatException('Font checksum mismatch');
        }
        await directory.create(recursive: true);
        final staging = await directory.createTemp('download-');
        try {
          final temporary = File(p.join(staging.path, 'font'));
          await temporary.writeAsBytes(data, flush: true);
          await temporary.rename(file.path);
          debugPrint('Font downloaded from $uri');
        } finally {
          await staging.delete(recursive: true);
        }
      }
      completed += face.bytes;
      reportProgress(progress(0));
      loader.addFont(Future.value(ByteData.sublistView(data)));
    }
    await loader.load();
    _ready.add(pack.family);
    return true;
  }

  Future<Uint8List> _download(
    Uri uri,
    int expected, {
    bool githubContents = false,
    ValueChanged<int>? onProgress,
  }) async {
    final client = HttpClient()
      ..connectionTimeout = _timeout
      ..autoUncompress = false;
    try {
      return await _receive(
        client,
        uri,
        expected,
        githubContents,
        onProgress,
      ).timeout(
        const Duration(minutes: 3),
      );
    } finally {
      client.close(force: true);
    }
  }

  Future<Uint8List> _receive(
    HttpClient client,
    Uri original,
    int expected,
    bool githubContents,
    ValueChanged<int>? onProgress,
  ) async {
    var uri = original;
    for (var hop = 0;; hop++) {
      final request = await client.getUrl(uri).timeout(_timeout);
      request.followRedirects = false;
      request.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
      if (githubContents) {
        request.headers
            .set(HttpHeaders.acceptHeader, 'application/vnd.github.raw+json');
        request.headers
            .set(HttpHeaders.userAgentHeader, 'InkPaper-Release-Check');
      }
      final response = await request.close().timeout(_timeout);
      if (!response.isRedirect) {
        return _readFont(
          response,
          expected,
          original.path.endsWith('.gz'),
          onProgress,
        );
      }

      final locations = response.headers[HttpHeaders.locationHeader];
      if (locations == null || locations.length != 1 || hop == 3) {
        throw const FormatException(
          'Missing, ambiguous, or excessive redirects',
        );
      }
      uri = uri.resolve(locations.single);
      if (uri.scheme != original.scheme ||
          (uri.origin != original.origin &&
              !(original.host == 'gitee.com' &&
                  uri.origin == 'https://raw.giteeusercontent.com')) ||
          (githubContents && uri.query != original.query) ||
          uri.userInfo.isNotEmpty ||
          uri.path != original.path ||
          (githubContents && uri.query != original.query) ||
          uri.hasFragment) {
        throw const FormatException('Unsafe font download redirect');
      }
      await response.drain<void>().timeout(_timeout);
    }
  }

  Future<Uint8List> _readFont(
    HttpClientResponse response,
    int expected,
    bool compressed,
    ValueChanged<int>? onProgress,
  ) async {
    final encoding = response.headers.value(HttpHeaders.contentEncodingHeader);
    final mediaType = response.headers.contentType?.mimeType;
    if (response.statusCode != HttpStatus.ok ||
        mediaType == 'text/html' ||
        mediaType == 'application/xhtml+xml' ||
        (encoding != null && encoding.toLowerCase() != 'identity') ||
        (response.contentLength >= 0 &&
            (compressed
                ? response.contentLength > expected
                : response.contentLength != expected))) {
      throw const FormatException('Font download returned unexpected content');
    }
    final data = BytesBuilder(copy: false);
    var received = 0;
    var decoded = 0;
    final wire = response.timeout(_timeout).map((chunk) {
      received += chunk.length;
      if (received > expected) {
        throw const FormatException('Font exceeds download limit');
      }
      return chunk;
    });
    final stream = compressed ? gzip.decoder.bind(wire) : wire;
    await for (final chunk in stream) {
      if (data.length + chunk.length > expected) {
        throw const FormatException('Font download exceeded expected size');
      }
      data.add(chunk);
      // 压缩包按解压后的字体字节计，进度不会超过校验完成后的 100%。
      decoded += chunk.length;
      if (onProgress != null && decoded < expected && received != expected) {
        onProgress(decoded.clamp(0, expected - 1));
      }
    }
    if (data.length != expected) {
      throw const FormatException('Incomplete font download');
    }
    return data.takeBytes();
  }
}
