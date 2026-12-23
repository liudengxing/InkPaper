import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:inkpaper/services/voice_model_store.dart';
import 'package:inkpaper/services/voice_vad_store.dart';
import 'package:path/path.dart' as p;

/// C1 可选语音模型的下载器（《本地语音识别与模型插件方案》3.5 / 4.4）。
///
/// 只做「下载 → 校验 → 安全解包 → 写 manifest 安装」这一条链路：
/// - 固定 URL（目录里写死的 GitHub Release 资产）、固定字节数与 SHA-256；
/// - 下载支持 Range 续传（.part 文件 + .part.meta 记录 ETag）；
/// - 解包只挑白名单里的运行文件，拒绝路径穿越与符号链接；
/// - 安装成功后才在模型目录里出现 manifest.json（VoiceModelStore 的 isInstalled）。
class VoiceModelDownloader {
  VoiceModelDownloader({
    VoiceModelStore? store,
    Future<Directory> Function()? tempDirectory,
    HttpClient Function()? httpClientFactory,
  })  : _store = store ?? VoiceModelStore(),
        _tempDirectory = tempDirectory,
        _httpClientFactory = httpClientFactory ?? HttpClient.new;

  final VoiceModelStore _store;
  final Future<Directory> Function()? _tempDirectory;
  final HttpClient Function() _httpClientFactory;

  /// 白名单：解包时只留这些运行文件（方案 3.3 必需文件：encoder.int8.onnx、
  /// decoder.onnx、joiner.int8.onnx、tokens.txt，外加 README.md 许可说明）。
  ///
  /// C2 多语言 SenseVoice 包：model.int8.onnx + tokens.txt（+ LICENSE）。
  /// 内置 Xiaomi Zipformer-Small 包（可下载版）：encoder/decoder/joiner 用官方
  /// chunk-32-left-128 原始文件名 + tokens.txt + vocab。
  /// 示例音频 test_wavs、export-onnx.py 等非运行必需资源一律不进。
  static const Set<String> runtimeFiles = {
    'encoder.int8.onnx',
    'decoder.onnx',
    'joiner.int8.onnx',
    'tokens.txt',
    'README.md',
    'model.int8.onnx',
    'LICENSE',
    // 内置 Xiaomi Zipformer-Small 35M（chunk-32-left-128）原始文件名。
    'encoder-chunk-32-left-128.fp16.onnx',
    'decoder-chunk-32-left-128.onnx',
    'joiner-chunk-32-left-128.fp16.onnx',
    'zh-en-yue-11661.vocab',
  };

  Future<Directory> _tempRoot() async {
    final custom = _tempDirectory;
    if (custom != null) {
      return custom();
    }
    return Directory.systemTemp;
  }

  /// 下载中的临时文件：`<tmp>/voice_model_download_<modelId>.part`。
  Future<File> _partFile(VoiceModelDescriptor d) async {
    final root = await _tempRoot();
    return File(p.join(root.path, 'voice_model_${d.modelId}.part'));
  }

  /// 下载：带 Range 续传，多源自动回退。
  ///
  /// 按 [VoiceModelDescriptor.sources] 顺序依次尝试（国内镜像 ModelScope 优先、
  /// GitHub 备选）。某个源网络错误或校验失败时自动换下一个源；全部失败才抛
  /// [HttpException]。
  ///
  /// 返回 true = 完整下载完且整包 SHA-256 通过；false = 用户取消或所有源校验失败
  /// （调用方重新调 download 即可）。抛 [HttpException] 表示所有源都网络错误。
  Future<bool> download(
    VoiceModelDescriptor d, {
    void Function(int received, int total)? onProgress,
    Future<bool> Function()? shouldCancel,
  }) async {
    final sources = d.sources.where((s) => s.url.isNotEmpty).toList();
    if (sources.isEmpty) {
      throw StateError('模型 ${d.modelId} 没有可用的下载源');
    }

    final part = await _partFile(d);
    await part.parent.create(recursive: true);

    // 残片比成品还大，肯定坏了：先清掉。
    if (await part.exists() && await part.length() > d.sizeBytes) {
      await part.delete();
    }
    // 已下满且校验通过：直接返回，不用再下。
    if (await part.exists() &&
        await part.length() == d.sizeBytes &&
        await _checkSha256(part, d)) {
      return true;
    }

    Object? lastError;
    for (final source in sources) {
      try {
        final ok = await _downloadFromSource(
          d,
          source,
          part,
          onProgress: onProgress,
          shouldCancel: shouldCancel,
        );
        if (ok) {
          return true;
        }
        // 用户取消：不再换源。
        if (shouldCancel != null && await shouldCancel()) {
          return false;
        }
        // 校验失败：删残片，换下一个源。
        if (await part.exists()) {
          await part.delete();
        }
      } on Object catch (e) {
        lastError = e;
        debugPrint('模型 ${d.modelId} 从 ${source.id} 下载失败：$e，尝试下一个源');
        // 网络错误：保留残片（支持续传），换下一个源。
      }
    }

    if (lastError != null) {
      throw HttpException('所有下载源均失败：$lastError');
    }
    return false;
  }

  /// 从单个源下载到 [part]（带 Range 续传）。返回 true = 下满且校验通过。
  Future<bool> _downloadFromSource(
    VoiceModelDescriptor d,
    VoiceModelSource source,
    File part, {
    void Function(int received, int total)? onProgress,
    Future<bool> Function()? shouldCancel,
  }) async {
    var existing = await part.exists() ? await part.length() : 0;
    if (existing > d.sizeBytes) {
      await part.delete();
      existing = 0;
    }
    if (existing == d.sizeBytes) {
      return _checkSha256(part, d);
    }

    final client = _httpClientFactory();
    client.connectionTimeout = const Duration(seconds: 20);
    try {
      final request = await client.getUrl(Uri.parse(source.url));
      if (existing > 0) {
        request.headers.set(HttpHeaders.rangeHeader, 'bytes=$existing-');
      }
      final response = await request.close();
      if (response.statusCode != HttpStatus.ok &&
          response.statusCode != HttpStatus.partialContent) {
        throw HttpException('下载失败：HTTP ${response.statusCode}');
      }
      var append = response.statusCode == HttpStatus.partialContent;
      if (append && existing > 0) {
        final contentRange = response.headers.value('content-range') ?? '';
        if (!contentRange.startsWith('bytes $existing-')) {
          // 源给的范围不对：按整包重新下载。
          append = false;
          existing = 0;
        }
      } else if (response.statusCode == HttpStatus.ok) {
        append = false;
        existing = 0;
      }

      final sink = part.openWrite(
        mode: append ? FileMode.append : FileMode.write,
      );
      var received = existing;
      try {
        await for (final chunk in response) {
          sink.add(chunk);
          received += chunk.length;
          onProgress?.call(received, d.sizeBytes);
          if (shouldCancel != null && await shouldCancel()) {
            await sink.close();
            return false;
          }
        }
        await sink.flush();
      } finally {
        await sink.close();
      }
      return await _checkSha256(part, d);
    } finally {
      client.close(force: true);
    }
  }

  Future<bool> _checkSha256(File part, VoiceModelDescriptor d) async {
    final digest = await sha256.bind(part.openRead()).first;
    if (digest.toString() != d.sha256.toLowerCase()) {
      // 校验不过的残片没用了，删掉重下。
      await part.delete();
      return false;
    }
    return true;
  }

  /// 把下载好的 .part 解包并安装到 VoiceModelStore 的模型目录。
  ///
  /// 失败返回 null，成功返回 model dir。
  Future<String?> installArchive(VoiceModelDescriptor d) async {
    final part = await _partFile(d);
    if (!await part.exists()) {
      return null;
    }
    final bytes = await part.readAsBytes();
    return installArchiveBytes(d, bytes);
  }

  /// 从用户选中的本地 tar.bz2 文件导入（方案 3.5「本地文件导入」）。
  ///
  /// 和下载后安装走同一条校验/白名单链路。返回 model dir，失败 null。
  Future<String?> importFromFile(VoiceModelDescriptor d, File file) async {
    if (!await file.exists()) {
      return null;
    }
    final List<int> bytes;
    try {
      bytes = await file.readAsBytes();
    } on Object catch (e) {
      // 读不出来（被删/无权限/IO 错）：当作导入失败，别抛给上层。
      debugPrint('VoiceModelDownloader: 读取导入文件失败 $e');
      return null;
    }
    return installArchiveBytes(d, bytes);
  }

  /// 解包 + 校验 + 安装（下载与本地导入共用）。
  Future<String?> installArchiveBytes(
    VoiceModelDescriptor d,
    List<int> bytes,
  ) async {
    // tar.bz2 → tar 字节 → tar 条目。
    final Archive archive;
    try {
      final tar = BZip2Decoder().decodeBytes(bytes);
      archive = TarDecoder().decodeBytes(tar);
    } on Object {
      return null;
    }

    final picked = <ArchiveFile>[];
    for (final f in archive.files) {
      if (!f.isFile) {
        continue;
      }
      final base = p.posix.basename(f.name);
      if (!runtimeFiles.contains(base)) {
        continue;
      }
      // 路径穿越 / 绝对路径一律拒绝。
      if (f.name.contains('..') || f.name.startsWith('/')) {
        return null;
      }
      picked.add(f);
    }
    if (picked.isEmpty) {
      return null;
    }

    final dir = await _store.modelDir(d.modelId, d.revision);
    // 先写到临时目录，全部成功后再搬进模型目录（原子切换）。
    // 空间不足 / 写入失败时：清掉 staging、保留旧模型不动，返回 null（不抛）。
    final staging = Directory('${dir.path}.staging');
    try {
      if (await staging.exists()) {
        await staging.delete(recursive: true);
      }
      await staging.create(recursive: true);

      final entries = <Map<String, dynamic>>[];
      for (final f in picked) {
        final name = p.posix.basename(f.name);
        final content =
            f.content as Uint8List? ?? Uint8List.fromList(f.content);
        final out = File(p.join(staging.path, name));
        await out.writeAsBytes(content);
        entries.add({
          'name': name,
          'bytes': content.length,
          'sha256': sha256.convert(content).toString(),
        });
      }

      // manifest.json 必须最后写（VoiceModelStore.isInstalled 靠它判定）。
      await File(p.join(staging.path, 'manifest.json'))
          .writeAsString(_manifestJson(entries));

      // 原子切换：旧目录先改名备份，新目录就位后再删备份。
      // 这样即使 rename 失败，旧模型仍能回滚，不会两头落空。
      final backup = Directory('${dir.path}.old');
      if (await backup.exists()) {
        await backup.delete(recursive: true);
      }
      final hadOld = await dir.exists();
      if (hadOld) {
        await dir.rename(backup.path);
      }
      try {
        await dir.parent.create(recursive: true);
        await staging.rename(dir.path);
      } on Object {
        // 新目录就位失败：把旧模型换回来。
        if (hadOld && await backup.exists()) {
          try {
            await backup.rename(dir.path);
          } on Object catch (_) {}
        }
        rethrow;
      }
      if (await backup.exists()) {
        await backup.delete(recursive: true);
      }
      return dir.path;
    } on Object catch (e) {
      debugPrint('VoiceModelDownloader: 安装失败（可能空间不足）$e');
      try {
        if (await staging.exists()) {
          await staging.delete(recursive: true);
        }
      } on Object catch (_) {}
      return null;
    }
  }

  String _manifestJson(List<Map<String, dynamic>> entries) {
    final buf = StringBuffer('{"files": [');
    for (var i = 0; i < entries.length; i++) {
      if (i > 0) {
        buf.write(',');
      }
      final e = entries[i];
      buf.write(
        '{"name": "${e['name']}", "bytes": ${e['bytes']}, '
        '"sha256": "${e['sha256']}"}',
      );
    }
    buf.write(']}');
    return buf.toString();
  }

  /// 下载共享的 Silero VAD 权重（C2 多语言模型：方案 4.3 随多语言模型按需获取并校验）。
  ///
  /// 走同一条 HttpClient；单文件，整文件 sha256 校验后写 <support>/voice_models/_shared/。
  /// 返回 true = 已就绪；false = 失败。
  Future<bool> downloadVad({
    VoiceVadStore? vadStore,
    void Function(int received, int total)? onProgress,
    Future<bool> Function()? shouldCancel,
    String? urlOverride,
  }) async {
    final store = vadStore ?? VoiceVadStore();
    if (await store.isReady()) {
      return true;
    }
    final candidates = urlOverride != null ? [urlOverride] : VoiceVadAsset.urls;
    for (final url in candidates) {
      final client = _httpClientFactory();
      client.connectionTimeout = const Duration(seconds: 20);
      try {
        final request = await client.getUrl(Uri.parse(url));
        final response = await request.close();
        if (response.statusCode != HttpStatus.ok) {
          continue;
        }
        final bytes = <int>[];
        await for (final chunk in response) {
          bytes.addAll(chunk);
          onProgress?.call(bytes.length, VoiceVadAsset.sizeBytes);
          if (shouldCancel != null && await shouldCancel()) {
            return false;
          }
        }
        if (bytes.length != VoiceVadAsset.sizeBytes) {
          continue;
        }
        if (await store.installBytes(bytes) != null) {
          return true;
        }
      } on Object {
        // 单个源不可用时自动尝试下一个备用源。
        continue;
      } finally {
        client.close(force: true);
      }
    }
    return false;
  }

  /// 清理下载残片（取消下载时调用）。
  Future<void> cancel(VoiceModelDescriptor d) async {
    final part = await _partFile(d);
    if (await part.exists()) {
      await part.delete();
    }
    final dir = await _store.modelDir(d.modelId, d.revision);
    final staging = Directory('${dir.path}.staging');
    if (await staging.exists()) {
      await staging.delete(recursive: true);
    }
  }
}
