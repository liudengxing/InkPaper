import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// 可选语音模型的目录条目（《本地语音识别与模型插件方案》4.4）。
///
/// 内置轻量模型走 VoiceModelAssetService（随包资产释放）；这里只描述
/// 「按需下载或本地导入」的可选模型。`modelId` 与内置模型共用同一命名空间。
@immutable
class VoiceModelDescriptor {
  const VoiceModelDescriptor({
    required this.modelId,
    required this.revision,
    required this.label,
    required this.languages,
    required this.streaming,
    required this.sizeBytes,
    required this.sha256,
    required this.recognizerFamily,
    required this.sources,
    this.license = '',
    this.note = '',
  });

  /// 稳定 ID（如 `zipformer-zh-int8-2025-06-30`）。
  final String modelId;
  final String revision;

  /// 用户看到的名称。
  final String label;
  final List<String> languages;

  /// 是否流式（实时出字）；false 表示按语音段转写。
  final bool streaming;

  /// 安装占用估算（字节）。
  final int sizeBytes;

  /// 制品整包 SHA-256（用来做下载后校验）。
  final String sha256;
  final String recognizerFamily;

  /// 下载源，按优先级排列。
  final List<VoiceModelSource> sources;
  final String license;
  final String note;
}

/// 一个下载源：固定 URL + 可选镜像说明。
@immutable
class VoiceModelSource {
  const VoiceModelSource({
    required this.id,
    required this.url,
    required this.label,
  });

  final String id;
  final String url;
  final String label;
}

/// 可选模型目录（内置可信清单的「可选」部分）。
///
/// 列「标准中文」与「多语言」（方案 2.1 表）。
class VoiceModelCatalog {
  const VoiceModelCatalog._();

  static const standardZh = VoiceModelDescriptor(
    modelId: 'zipformer-zh-int8-2025-06-30',
    revision: '2025-06-30',
    label: '标准中文',
    languages: ['zh'],
    streaming: true,
    // GitHub Release 资产的大小（132,634,597 B）。
    sizeBytes: 132634597,
    sha256: '5a2832047ea1f97dd0dc595b816c230c4bafad65cfc0341fa57517cadc50afd0',
    recognizerFamily: 'zipformer-transducer',
    sources: [
      // 国内镜像（首选）：InkPaper 在 ModelScope 的公开镜像仓库，下载免登录。
      VoiceModelSource(
        id: 'modelscope',
        url:
            'https://modelscope.cn/models/starstorm/inkpaper-asr-models/resolve/master/'
            'sherpa-onnx-streaming-zipformer-zh-int8-2025-06-30.tar.bz2',
        label: 'ModelScope 国内镜像',
      ),
      // 国外备选：GitHub Releases。
      VoiceModelSource(
        id: 'github',
        url:
            'https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/'
            'sherpa-onnx-streaming-zipformer-zh-int8-2025-06-30.tar.bz2',
        label: 'GitHub Releases',
      ),
    ],
    license: 'Apache-2.0',
    note: '首次下载或从本地文件导入后，可在「设置 → 语音输入」里切到标准中文。',
  );

  /// 多语言（方案 2.1 / 3.1）：SenseVoiceSmall INT8 2024-07-17，按语音段转写。
  static const multiLang = VoiceModelDescriptor(
    modelId: 'sense-voice-zh-en-ja-ko-yue-int8-2024-07-17',
    revision: '2024-07-17',
    label: '多语言',
    languages: ['zh', 'en', 'ja', 'ko', 'yue'],
    streaming: false,
    // GitHub Release 资产的大小（163,002,883 B）。
    sizeBytes: 163002883,
    sha256: '7d1efa2138a65b0b488df37f8b89e3d91a60676e416f515b952358d83dfd347e',
    recognizerFamily: 'sense-voice',
    sources: [
      // 国内镜像（首选）：InkPaper 在 ModelScope 的公开镜像仓库，下载免登录。
      VoiceModelSource(
        id: 'modelscope',
        url:
            'https://modelscope.cn/models/starstorm/inkpaper-asr-models/resolve/master/'
            'sherpa-onnx-sense-voice-zh-en-ja-ko-yue-int8-2024-07-17.tar.bz2',
        label: 'ModelScope 国内镜像',
      ),
      // 国外备选：GitHub Releases。
      VoiceModelSource(
        id: 'github',
        url:
            'https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/'
            'sherpa-onnx-sense-voice-zh-en-ja-ko-yue-int8-2024-07-17.tar.bz2',
        label: 'GitHub Releases',
      ),
    ],
    license: 'Apache-2.0',
    note: '多语言按语音段转写（分段出字），不是实时出字；普通话、粤语、英语、日语、韩语。',
  );

  /// 内置 Xiaomi Zipformer-Small 35M 的「可下载版」。
  ///
  /// 与随包内置版是**同一份模型权重**（chunk-32-left-128, fp16），只是改成从
  /// 仓库下载。用途：未来若要精简安装包（去掉随包内置模型），可直接用这个
  /// 描述符让用户按需下载内置模型；也可作为内置资产损坏时的兜底重装来源。
  /// 文件名与内置版完全一致（encoder/decoder/joiner 用官方原始名 + tokens + vocab），
  /// 因此下载安装后识别器可无缝加载。
  static const builtinDownload = VoiceModelDescriptor(
    modelId: 'xiaomi-zipformer-small-35m',
    revision: 'chunk-32-left-128',
    label: '内置轻量模型（可下载）',
    languages: ['zh', 'en', 'yue'],
    streaming: true,
    // 打包后 tar.bz2 大小：73,486,726 B（确定性打包，sha 稳定）。
    sizeBytes: 73486726,
    sha256: 'a3bddb2062d54bd4a32208e9255e6bcc8c568884b943b02b915a6eb32be4a209',
    recognizerFamily: 'zipformer-transducer',
    sources: [
      // 国内镜像（首选）：InkPaper 在 ModelScope 的公开镜像仓库，下载免登录。
      VoiceModelSource(
        id: 'modelscope',
        url:
            'https://modelscope.cn/models/starstorm/inkpaper-asr-models/resolve/master/'
            'xiaomi-zipformer-small-35m-chunk-32-left-128.tar.bz2',
        label: 'ModelScope 国内镜像',
      ),
    ],
    license: 'Apache-2.0',
    note: '与随包内置模型同一份权重；用于精简安装包后按需下载，或内置资产损坏时重装。',
  );

  /// 可选的模型列表。
  static const List<VoiceModelDescriptor> optional = [
    standardZh,
    multiLang,
    builtinDownload,
  ];

  static VoiceModelDescriptor? find(String? modelId) {
    if (modelId == null) {
      return null;
    }
    for (final d in optional) {
      if (d.modelId == modelId) {
        return d;
      }
    }
    return null;
  }
}

/// 可选模型的安装状态（方案 4.4 的状态机）。
enum VoiceModelInstallState {
  notInstalled,
  downloading,
  paused,
  verifying,
  installing,
  ready,
  failed,
  corrupted,
}

/// 「已下载但还没安装好」的落点：`<support>/voice_models/<modelId>/<revision>/`。
class VoiceModelStore {
  VoiceModelStore({Future<Directory> Function()? supportDirectory})
      : _supportDirectory = supportDirectory ??
            _debugSupportDirectory ??
            getApplicationSupportDirectory;

  /// 测试用：覆盖默认 support 目录（传 null 清除）。仅影响未显式传
  /// supportDirectory 的实例，便于给内部 `VoiceModelStore()` 的页面做 widget 测试。
  static Future<Directory> Function()? _debugSupportDirectory;

  static void debugOverrideSupportDirectory(
    Future<Directory> Function()? fn,
  ) {
    _debugSupportDirectory = fn;
  }

  final Future<Directory> Function() _supportDirectory;

  /// 测试用：覆盖 isInstalled 的判定（传 null 清除）。widget 测试里 fake-async
  /// 区无法完成真实文件 I/O，用这个直接指定「哪些模型算已安装」。
  static bool Function(VoiceModelDescriptor d)? _debugIsInstalled;

  static void debugOverrideIsInstalled(
    bool Function(VoiceModelDescriptor d)? fn,
  ) {
    _debugIsInstalled = fn;
  }

  /// 模型私有目录（按 modelId/revision 隔离）。
  Future<Directory> modelDir(String modelId, String revision) async {
    final root = await _supportDirectory();
    return Directory(p.join(root.path, 'voice_models', modelId, revision));
  }

  Future<bool> isInstalled(VoiceModelDescriptor d) async {
    final override = _debugIsInstalled;
    if (override != null) {
      return override(d);
    }
    final dir = await modelDir(d.modelId, d.revision);
    if (!await dir.exists()) {
      return false;
    }
    final manifest = File(p.join(dir.path, 'manifest.json'));
    return manifest.exists();
  }

  /// 校验目录里每个文件的大小与 sha256。
  Future<bool> verify(VoiceModelDescriptor d) async {
    final dir = await modelDir(d.modelId, d.revision);
    final manifestFile = File(p.join(dir.path, 'manifest.json'));
    if (!await manifestFile.exists()) {
      return false;
    }
    try {
      final manifest =
          jsonDecode(await manifestFile.readAsString()) as Map<String, dynamic>;
      final files = (manifest['files'] as List)
          .map((e) => e as Map<String, dynamic>)
          .toList(growable: false);
      if (files.isEmpty) {
        return false;
      }
      for (final f in files) {
        final name = f['name'] as String;
        final bytes = f['bytes'] as int;
        final sha = (f['sha256'] as String).toLowerCase();
        final file = File(p.join(dir.path, name));
        if (!await file.exists() || await file.length() != bytes) {
          return false;
        }
        final digest = await sha256.bind(file.openRead()).first;
        if (digest.toString() != sha) {
          return false;
        }
      }
      return true;
    } on Object {
      return false;
    }
  }

  /// 安装完成的模型目录（未安装返回 null）。
  Future<String?> installedPath(VoiceModelDescriptor d) async {
    if (!await isInstalled(d)) {
      return null;
    }
    final dir = await modelDir(d.modelId, d.revision);
    return dir.path;
  }

  /// 卸载：只删该 modelId 的目录。
  Future<void> uninstall(VoiceModelDescriptor d) async {
    final dir = await modelDir(d.modelId, d.revision);
    if (await dir.exists()) {
      await dir.delete(recursive: true);
    }
  }

  /// 已安装模型总占用（字节）。
  Future<int> usedBytes() async {
    final root = await _supportDirectory();
    final base = Directory(p.join(root.path, 'voice_models'));
    if (!await base.exists()) {
      return 0;
    }
    var total = 0;
    await for (final e in base.list(recursive: true, followLinks: false)) {
      if (e is File) {
        total += await e.length();
      }
    }
    return total;
  }
}
