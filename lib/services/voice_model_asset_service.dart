import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// 内置语音模型的资产清单（assets/models/voice-chunk-32-left-128/manifest.json）。
@immutable
class VoiceModelFile {
  const VoiceModelFile({
    required this.name,
    required this.bytes,
    required this.sha256,
  });

  factory VoiceModelFile.fromJson(Map<String, dynamic> json) => VoiceModelFile(
        name: json['name'] as String,
        bytes: json['bytes'] as int,
        sha256: (json['sha256'] as String).toLowerCase(),
      );

  final String name;
  final int bytes;
  final String sha256;
}

@immutable
class VoiceModelManifest {
  const VoiceModelManifest({
    required this.modelId,
    required this.revision,
    required this.files,
  });

  factory VoiceModelManifest.fromJson(Map<String, dynamic> json) =>
      VoiceModelManifest(
        modelId: json['modelId'] as String,
        revision: json['revision'] as String,
        files: (json['files'] as List)
            .map((f) => VoiceModelFile.fromJson(f as Map<String, dynamic>))
            .toList(growable: false),
      );

  final String modelId;
  final String revision;
  final List<VoiceModelFile> files;

  static const String assetRoot = 'assets/models/voice-chunk-32-left-128';
}

/// 内置语音模型从 APK 资产释放到应用私有目录。
///
/// 方案 3.0：sherpa-onnx 需要文件路径 → 首次点录音时按版本流式复制到
/// 应用私有（排除备份）的目录，校验后原子启用；升级后清理无引用的旧副本。
class VoiceModelAssetService {
  VoiceModelAssetService({
    Future<Directory> Function()? supportDirectory,
    Future<ByteData> Function(String)? loadAsset,
  })  : _supportDirectory = supportDirectory ?? getApplicationSupportDirectory,
        _loadAsset = loadAsset ?? rootBundle.load;

  final Future<Directory> Function() _supportDirectory;
  final Future<ByteData> Function(String) _loadAsset;

  Future<VoiceModelManifest> loadManifest() async {
    final data =
        await _loadAsset('${VoiceModelManifest.assetRoot}/manifest.json');
    final json = jsonDecode(utf8.decode(data.buffer.asUint8List()))
        as Map<String, dynamic>;
    return VoiceModelManifest.fromJson(json);
  }

  /// 释放目录：<support>/voice_models/<revision>/。
  Future<Directory> _targetDir(VoiceModelManifest m) async {
    final root = await _supportDirectory();
    return Directory(p.join(root.path, 'voice_models', m.revision));
  }

  /// 校验文件（存在 + 大小 + sha256）。
  Future<bool> _verifyFile(File f, VoiceModelFile spec) async {
    if (!await f.exists()) {
      return false;
    }
    if (await f.length() != spec.bytes) {
      return false;
    }
    final digest = await sha256.bind(f.openRead()).first;
    return digest.toString() == spec.sha256;
  }

  /// 是否已经释放且校验通过。
  Future<bool> isReady() async {
    try {
      final m = await loadManifest();
      final dir = await _targetDir(m);
      for (final f in m.files) {
        if (!await _verifyFile(File(p.join(dir.path, f.name)), f)) {
          return false;
        }
      }
      return true;
    } on Object catch (_) {
      return false;
    }
  }

  /// 把资产复制到私有目录（先写临时后缀，全部校验后原子改名）。
  Future<Directory?> prepare() async {
    final m = await loadManifest();
    final dir = await _targetDir(m);
    if (await isReady()) {
      return dir;
    }

    final tmp = Directory('${dir.path}.tmp');
    if (await tmp.exists()) {
      await tmp.delete(recursive: true);
    }
    await tmp.create(recursive: true);

    try {
      for (final f in m.files) {
        final data =
            await _loadAsset('${VoiceModelManifest.assetRoot}/${f.name}');
        final bytes =
            data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
        final file = File(p.join(tmp.path, f.name));
        final sink = file.openWrite();
        sink.add(bytes);
        await sink.close();

        if (await file.length() != f.bytes) {
          throw StateError('模型文件大小不符: ${f.name}');
        }
        final digest = (await sha256.bind(file.openRead()).first).toString();
        if (digest != f.sha256) {
          throw StateError('模型文件校验失败: ${f.name}');
        }
      }

      if (await dir.exists()) {
        await dir.delete(recursive: true);
      }
      await tmp.rename(dir.path);
      return dir;
    } on Object catch (e) {
      debugPrint('VoiceModelAssetService: 释放失败 $e');
      try {
        if (await tmp.exists()) {
          await tmp.delete(recursive: true);
        }
      } on Object catch (_) {}
      return null;
    }
  }

  /// 清理旧 revision 的副本（升级后）。
  Future<void> pruneOldRevisions(String keepRevision) async {
    try {
      final root = await _supportDirectory();
      final base = Directory(p.join(root.path, 'voice_models'));
      if (!await base.exists()) {
        return;
      }
      await for (final entity in base.list()) {
        if (entity is Directory &&
            p.basename(entity.path) != keepRevision &&
            !p.basename(entity.path).endsWith('.tmp')) {
          await entity.delete(recursive: true);
        }
      }
    } on Object catch (_) {}
  }
}
