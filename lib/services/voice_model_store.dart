import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// 语音模型的目录条目（《本地语音识别与模型插件方案》4.4）。
///
/// 模型列表与识别参数由云端 `catalog.json` 下发（见 voice_model_catalog_service.dart），
/// 编译期只保留一份兜底清单（[VoiceModelCatalog.optional]）；权重按需下载或从
/// 本地文件导入。`modelId` 全局唯一。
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
    this.params = const {},
  });

  /// 从云端 catalog.json 的一个条目反序列化。
  factory VoiceModelDescriptor.fromJson(Map<String, dynamic> json) {
    final sourcesJson = (json['sources'] as List?) ?? const [];
    final langsJson = (json['languages'] as List?) ?? const [];
    return VoiceModelDescriptor(
      modelId: json['modelId'] as String,
      revision: json['revision'] as String,
      label: json['label'] as String,
      languages: langsJson.map((e) => e as String).toList(growable: false),
      streaming: json['streaming'] as bool? ?? true,
      sizeBytes: (json['sizeBytes'] as num).toInt(),
      sha256: json['sha256'] as String,
      recognizerFamily:
          json['recognizerFamily'] as String? ?? 'zipformer-transducer',
      sources: sourcesJson
          .map((e) => VoiceModelSource.fromJson(e as Map<String, dynamic>))
          .toList(growable: false),
      license: json['license'] as String? ?? '',
      note: json['note'] as String? ?? '',
      params: (json['params'] as Map?)?.cast<String, Object?>() ?? const {},
    );
  }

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

  /// 识别运行参数（云端配置驱动，不再硬编码）。
  ///
  /// 约定键（缺省时用识别器内置默认值）：
  /// - `numThreads` (int)：推理线程数，默认 2；
  /// - `language` (String)：SenseVoice 语言，'' = auto；
  /// - `sampleRate` (int)：采样率，默认 16000；
  /// - `vadThreshold` / `vadMinSilence` 等：VAD 参数（多语言）。
  final Map<String, Object?> params;

  /// 取整型参数（缺省返回 [fallback]）。
  int intParam(String key, int fallback) {
    final v = params[key];
    if (v is int) {
      return v;
    }
    if (v is num) {
      return v.toInt();
    }
    if (v is String) {
      return int.tryParse(v) ?? fallback;
    }
    return fallback;
  }

  /// 取字符串参数（缺省返回 [fallback]）。
  String stringParam(String key, String fallback) {
    final v = params[key];
    return v is String ? v : fallback;
  }

  /// 取浮点参数（缺省返回 [fallback]）。
  double doubleParam(String key, double fallback) {
    final v = params[key];
    if (v is num) {
      return v.toDouble();
    }
    if (v is String) {
      return double.tryParse(v) ?? fallback;
    }
    return fallback;
  }

  Map<String, dynamic> toJson() => {
        'modelId': modelId,
        'revision': revision,
        'label': label,
        'languages': languages,
        'streaming': streaming,
        'sizeBytes': sizeBytes,
        'sha256': sha256,
        'recognizerFamily': recognizerFamily,
        'sources': sources.map((s) => s.toJson()).toList(growable: false),
        'license': license,
        'note': note,
        'params': params,
      };
}

/// 一个下载源：固定 URL + 可选镜像说明。
@immutable
class VoiceModelSource {
  const VoiceModelSource({
    required this.id,
    required this.url,
    required this.label,
  });

  factory VoiceModelSource.fromJson(Map<String, dynamic> json) =>
      VoiceModelSource(
        id: json['id'] as String,
        url: json['url'] as String,
        label: json['label'] as String? ?? json['id'] as String,
      );

  final String id;
  final String url;
  final String label;

  Map<String, dynamic> toJson() => {'id': id, 'url': url, 'label': label};
}

/// 语音模型目录：编译期兜底清单 + 运行期"当前清单"。
///
/// 运行期由 VoiceModelCatalogService 从云端 `catalog.json` 拉取并调用
/// [setActive] 设为当前清单；拉取失败时保留兜底清单，保证首启无网时设置页仍
/// 能展示可下载的模型（只是下载本身需要联网）。
class VoiceModelCatalog {
  const VoiceModelCatalog._();

  /// 默认模型 id（`voiceModelId == null` 时使用；以前是随包内置模型的角色）。
  static const String defaultModelId = 'xiaomi-zipformer-small-35m';

  /// 标准中文模型 id。
  static const String standardZhId = 'zipformer-zh-int8-2025-06-30';

  /// 多语言模型 id。
  static const String multiLangId =
      'sense-voice-zh-en-ja-ko-yue-int8-2024-07-17';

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
    params: {'numThreads': 2, 'sampleRate': 16000},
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
    params: {'numThreads': 2, 'sampleRate': 16000, 'language': ''},
  );

  /// 轻量模型（原随包内置 Xiaomi Zipformer-Small 35M，现改为按需下载）。
  ///
  /// chunk-32-left-128, fp16 权重，文件名沿用官方原始名。默认模型
  /// （`voiceModelId == null`）即它；首次使用前需联网下载。
  static const lightweight = VoiceModelDescriptor(
    modelId: defaultModelId,
    revision: 'chunk-32-left-128',
    label: '轻量模型',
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
    note: '轻量实时模型（中英粤），首次使用前需下载。',
    params: {'numThreads': 2, 'sampleRate': 16000},
  );

  /// 编译期兜底清单（云端 `catalog.json` 与本地缓存都不可用时使用）。
  static const List<VoiceModelDescriptor> optional = [
    lightweight,
    standardZh,
    multiLang,
  ];

  /// 运行期当前清单（云端拉取成功后由 [setActive] 替换）。
  static List<VoiceModelDescriptor> _active = optional;

  /// 当前生效的模型清单。
  static List<VoiceModelDescriptor> get models => _active;

  /// 设置运行期清单；传 null 或空列表恢复编译期兜底清单。
  static void setActive(List<VoiceModelDescriptor>? models) {
    _active = (models == null || models.isEmpty) ? optional : models;
  }

  /// 在指定清单里按 modelId 查找；未知 id 返回 null。
  static VoiceModelDescriptor? findIn(
    List<VoiceModelDescriptor> models,
    String? modelId,
  ) {
    if (modelId == null) {
      return null;
    }
    for (final d in models) {
      if (d.modelId == modelId) {
        return d;
      }
    }
    return null;
  }

  /// 在指定清单里找默认模型：优先 [defaultModelId]；云端若下掉了它，
  /// 则退而取第一个流式模型，再不行取第一个。
  static VoiceModelDescriptor? findDefault(
    List<VoiceModelDescriptor> models,
  ) {
    final preferred = findIn(models, defaultModelId);
    if (preferred != null) {
      return preferred;
    }
    for (final d in models) {
      if (d.streaming) {
        return d;
      }
    }
    return models.isEmpty ? null : models.first;
  }

  /// 当前清单里的默认模型。
  static VoiceModelDescriptor? get defaultModel => findDefault(_active);

  /// 在当前清单里按 modelId 查找。
  static VoiceModelDescriptor? find(String? modelId) =>
      findIn(_active, modelId);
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

  /// 快速校验（运行期启动用）：只检查 manifest.json 与各文件是否存在且字节数一致。
  /// 完整 SHA-256 已在下载/导入落盘时校验过，运行期避免每次点麦都重算 80~160MB 哈希。
  Future<bool> verifyQuick(VoiceModelDescriptor d) async {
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
        final file = File(p.join(dir.path, name));
        if (!await file.exists() || await file.length() != bytes) {
          return false;
        }
      }
      return true;
    } on Object {
      return false;
    }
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
