import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// 语音模型唯一支持的采样率（修复 05）。
///
/// 采集（RecordingService）、WAV 写入、VAD、推理与短样本自检全部按 16 kHz 工作；
/// 云端清单里出现其它采样率的候选一律视为无效并拒绝，避免参数与真实音频不一致。
const int kVoiceModelSampleRate = 16000;

/// 云端 catalog.json 当前支持的 schema 版本（修复 04）。
const int kSupportedCatalogSchemaVersion = 1;

/// 支持的模型族。
const Set<String> kVoiceRecognizerFamilies = {
  'zipformer-transducer',
  'sense-voice',
};

const Set<String> _kSupportedParams = {
  'numThreads',
  'sampleRate',
  'language',
  'vadThreshold',
  'vadMinSilenceDuration',
  'vadMinSpeechDuration',
  'vadMaxSpeechDuration',
};

const Set<String> _kSupportedLanguages = {
  '',
  'auto',
  'zh',
  'en',
  'ja',
  'ko',
  'yue',
};

final RegExp _safeSegmentPattern =
    RegExp(r'^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$');
final RegExp _sha256Pattern = RegExp(r'^[0-9a-fA-F]{64}$');
final RegExp _sourceIdPattern = RegExp(r'^[A-Za-z0-9][A-Za-z0-9_-]{0,31}$');

const Set<String> _windowsReservedNames = {
  'con',
  'prn',
  'aux',
  'nul',
  'com1',
  'com2',
  'com3',
  'com4',
  'com5',
  'com6',
  'com7',
  'com8',
  'com9',
  'lpt1',
  'lpt2',
  'lpt3',
  'lpt4',
  'lpt5',
  'lpt6',
  'lpt7',
  'lpt8',
  'lpt9',
};

/// 模型 ID / 修订号必须是安全的单个目录名（修复 04）。
bool isSafeVoicePathSegment(String value) {
  if (value.isEmpty || value.length > 128) {
    return false;
  }
  if (value == '.' || value == '..' || value.contains('..')) {
    return false;
  }
  if (value.contains('/') || value.contains(r'\') || value.contains('\x00')) {
    return false;
  }
  if (value.endsWith('.') || value.endsWith(' ')) {
    return false;
  }
  final lower = value.toLowerCase();
  // 下载器的未发布临时目录（.staging）与回滚备份（.old）不是合法模型段。
  if (lower.endsWith('.staging') || lower.endsWith('.old')) {
    return false;
  }
  if (!_safeSegmentPattern.hasMatch(value)) {
    return false;
  }
  final stem = value.split('.').first.toLowerCase();
  if (_windowsReservedNames.contains(stem)) {
    return false;
  }
  return true;
}

/// 校验云端清单条目（修复 04 / 05）。返回 null 表示合法，否则返回原因。
String? validateVoiceModelDescriptorForCatalog(VoiceModelDescriptor d) {
  if (!isSafeVoicePathSegment(d.modelId)) {
    return '非法 modelId: ${d.modelId}';
  }
  if (!isSafeVoicePathSegment(d.revision)) {
    return '非法 revision: ${d.revision}';
  }
  if (d.label.trim().isEmpty || d.label.length > 200) {
    return '非法 label';
  }
  if (d.languages.isEmpty ||
      d.languages.length > 16 ||
      d.languages.any((e) => e.trim().isEmpty || e.length > 16)) {
    return '非法 languages';
  }
  if (d.sizeBytes <= 0 || d.sizeBytes > 8 * 1024 * 1024 * 1024) {
    return '非法 sizeBytes';
  }
  if (!_sha256Pattern.hasMatch(d.sha256)) {
    return '非法 sha256';
  }
  if (!kVoiceRecognizerFamilies.contains(d.recognizerFamily)) {
    return '不支持的 recognizerFamily: ${d.recognizerFamily}';
  }
  if (d.sources.isEmpty || d.sources.length > 8) {
    return '非法 sources 数量';
  }
  for (final s in d.sources) {
    if (!_sourceIdPattern.hasMatch(s.id)) {
      return '非法 source id: ${s.id}';
    }
    final uri = Uri.tryParse(s.url);
    if (uri == null ||
        !(uri.scheme == 'https' || uri.scheme == 'http') ||
        uri.host.isEmpty) {
      return '非法 source url: ${s.url}';
    }
    if (s.label.length > 200) {
      return '非法 source label';
    }
  }
  for (final entry in d.params.entries) {
    final key = entry.key;
    final value = entry.value;
    if (!_kSupportedParams.contains(key)) {
      return '不支持的参数: $key';
    }
    switch (key) {
      case 'numThreads':
        if (value is! int || value < 1 || value > 8) {
          return 'numThreads 超出范围';
        }
        break;
      case 'sampleRate':
        if (value is! int || value != kVoiceModelSampleRate) {
          return '不支持的采样率: $value（仅支持 $kVoiceModelSampleRate）';
        }
        break;
      case 'language':
        if (value is! String || !_kSupportedLanguages.contains(value)) {
          return '不支持的 language: $value';
        }
        break;
      case 'vadThreshold':
        if (value is! num || value < 0 || value > 1) {
          return 'vadThreshold 超出范围';
        }
        break;
      case 'vadMinSilenceDuration':
        if (value is! num || value <= 0 || value > 10) {
          return 'vadMinSilenceDuration 超出范围';
        }
        break;
      case 'vadMinSpeechDuration':
        if (value is! num || value <= 0 || value > 10) {
          return 'vadMinSpeechDuration 超出范围';
        }
        break;
      case 'vadMaxSpeechDuration':
        if (value is! num || value <= 0 || value > 60) {
          return 'vadMaxSpeechDuration 超出范围';
        }
        break;
    }
  }
  return null;
}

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

  /// 目录唯一键（ID + 修订）。
  String get key => '$modelId@$revision';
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

  static const VoiceModelDescriptor standardZh = VoiceModelDescriptor(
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

  /// 当前清单变更通知：设置页等监听方据此在后台刷新完成后同步界面。
  static final ValueNotifier<List<VoiceModelDescriptor>> _activeNotifier =
      ValueNotifier<List<VoiceModelDescriptor>>(optional);

  /// 当前生效的模型清单。
  static List<VoiceModelDescriptor> get models => _active;

  /// 当前清单变更监听；[setActive] 真正切换清单时通知。
  static ValueListenable<List<VoiceModelDescriptor>> get changes =>
      _activeNotifier;

  /// 设置运行期清单；传 null 或空列表恢复编译期兜底清单。
  static void setActive(List<VoiceModelDescriptor>? models) {
    final next = (models == null || models.isEmpty) ? optional : models;
    if (identical(next, _active)) {
      return;
    }
    _active = next;
    _activeNotifier.value = next;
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

  /// 测试用：覆盖已安装模型清单（传 null 清除）。
  static List<VoiceModelDescriptor>? Function()? _debugInstalledModels;

  static void debugOverrideInstalledModels(
    List<VoiceModelDescriptor>? Function()? fn,
  ) {
    _debugInstalledModels = fn;
  }

  Future<Directory> _modelsRoot() async {
    final root = await _supportDirectory();
    return Directory(p.normalize(p.join(root.path, 'voice_models')));
  }

  /// 模型私有目录（按 modelId/revision 隔离）。
  ///
  /// 任何一段非法（路径穿越、分隔符、保留名等）都会抛出 [FormatException]，
  /// 并且规范化后的目录必须严格位于 `voice_models` 根目录之内（修复 04）。
  Future<Directory> modelDir(String modelId, String revision) async {
    final base = await _modelsRoot();
    if (!isSafeVoicePathSegment(modelId)) {
      throw FormatException('非法模型 ID: $modelId');
    }
    if (!isSafeVoicePathSegment(revision)) {
      throw FormatException('非法模型修订号: $revision');
    }
    final modelPath = p.normalize(p.join(base.path, modelId));
    final dirPath = p.normalize(p.join(modelPath, revision));
    if (!p.isWithin(base.path, modelPath) || !p.isWithin(modelPath, dirPath)) {
      throw FormatException('模型目录越界: $modelId/$revision');
    }
    return Directory(dirPath);
  }

  /// 进程在旧目录换名后、候选发布前中断时，恢复已验证的上一版。
  Future<Directory> recoverModelDirectory(
    String modelId,
    String revision,
  ) async {
    final dir = await modelDir(modelId, revision);
    if (dir.existsSync()) {
      return dir;
    }
    final backup = Directory('${dir.path}.old');
    if (FileSystemEntity.typeSync(backup.path, followLinks: false) ==
            FileSystemEntityType.directory &&
        await verifyDirectory(backup.path)) {
      // 同步复核与换名，避免并发恢复或发布后覆盖已存在的正式目录。
      if (!dir.existsSync() && backup.existsSync()) {
        backup.renameSync(dir.path);
      }
    }
    return dir;
  }

  Future<bool> isInstalled(VoiceModelDescriptor d) async {
    final override = _debugIsInstalled;
    if (override != null) {
      return override(d);
    }
    try {
      final dir = await recoverModelDirectory(d.modelId, d.revision);
      if (!await dir.exists()) {
        return false;
      }
      final manifest = File(p.join(dir.path, 'manifest.json'));
      return await manifest.exists();
    } on FormatException {
      return false;
    }
  }

  /// 独立维护的已安装索引：记录 ID、修订、完整参数和安装时间（修复 03）。
  ///
  /// 即使云端清单升级（r1 → r2）或下架某个模型，本地已安装的旧描述符仍保留在
  /// 索引里，离线冷启动也能识别、选择和显式卸载。
  Future<File> _indexFile() async {
    final base = await _modelsRoot();
    return File(p.join(base.path, 'installed_index.json'));
  }

  /// 同进程内按索引文件路径共享的串行队列：安装、卸载、扫描迁移的读改写
  /// 必须排队执行，避免多个 store 实例并发覆盖或损坏 installed_index.json。
  static final Map<String, Future<void>> _indexQueues = {};
  static int _indexTempCounter = 0;

  Future<T> _withIndexLock<T>(
    String path,
    Future<T> Function() action,
  ) {
    final previous = _indexQueues[path] ?? Future<void>.value();
    final completer = Completer<T>();
    late final Future<void> current;
    Future<void> run() async {
      try {
        completer.complete(await action());
      } on Object catch (e, st) {
        completer.completeError(e, st);
      }
    }

    current =
        previous.then((_) => run(), onError: (_) => run()).whenComplete(() {
      if (identical(_indexQueues[path], current)) {
        _indexQueues.remove(path);
      }
    });
    _indexQueues[path] = current;
    return completer.future;
  }

  /// 未发布/备份目录（下载器发布前使用 `<revision>.staging`，回滚备份用
  /// `<revision>.old`），扫描与索引读取都必须把它们当作不存在。
  bool _isUnpublishedDirectoryName(String value) =>
      value.endsWith('.staging') || value.endsWith('.old');

  Future<void> _restoreIndexBackup(File target) async {
    if (await target.exists() || !await target.parent.exists()) {
      return;
    }
    final pattern = RegExp(r'^installed_index\.json\.\d+\.\d+\.\d+\.bak$');
    final backups = await target.parent
        .list(followLinks: false)
        .where(
          (entry) => entry is File && pattern.hasMatch(p.basename(entry.path)),
        )
        .cast<File>()
        .toList();
    backups
        .sort((a, b) => b.lastModifiedSync().compareTo(a.lastModifiedSync()));
    for (final backup in backups) {
      try {
        final json = jsonDecode(await backup.readAsString());
        if (json is Map<String, dynamic> && json['models'] is List) {
          if (!target.existsSync()) {
            backup.renameSync(target.path);
          }
          return;
        }
      } on Object catch (e) {
        debugPrint('VoiceModelStore: 恢复安装索引备份失败 $e');
      }
    }
  }

  Future<List<Map<String, dynamic>>> _readIndexEntries() async {
    try {
      final f = await _indexFile();
      await _restoreIndexBackup(f);
      if (!await f.exists()) {
        return [];
      }
      final json = jsonDecode(await f.readAsString());
      if (json is! Map<String, dynamic>) {
        return [];
      }
      final raw = json['models'];
      if (raw is! List) {
        return [];
      }
      final out = <Map<String, dynamic>>[];
      for (final e in raw) {
        if (e is! Map) {
          continue;
        }
        final m = Map<String, dynamic>.from(e);
        final d = m['descriptor'];
        if (d is! Map) {
          continue;
        }
        final desc = Map<String, dynamic>.from(d);
        final id = desc['modelId'];
        final rev = desc['revision'];
        if (id is! String ||
            rev is! String ||
            !isSafeVoicePathSegment(id) ||
            !isSafeVoicePathSegment(rev) ||
            _isUnpublishedDirectoryName(id) ||
            _isUnpublishedDirectoryName(rev)) {
          continue;
        }
        out.add(m);
      }
      return out;
    } on Object catch (e) {
      debugPrint('VoiceModelStore: 读安装索引失败 $e');
      return [];
    }
  }

  Future<void> _writeIndexEntries(List<Map<String, dynamic>> entries) async {
    final f = await _indexFile();
    await f.parent.create(recursive: true);
    final token =
        '$pid.${DateTime.now().microsecondsSinceEpoch}.${_indexTempCounter++}';
    // 每次写入用独立临时文件，即使未来跨进程/异常退出也不会互相踩临时文件。
    final tmp = File('${f.path}.$token.tmp');
    final backup = File('${f.path}.$token.bak');
    try {
      final payload = jsonEncode({'version': 1, 'models': entries});
      await tmp.writeAsString(payload, flush: true);
      // Windows 下杀毒实时扫描或搜索索引器可能短暂持有刚生成的 json/tmp 句柄，
      // 导致 rename 报 ERROR_ACCESS_DENIED(5) / ERROR_SHARING_VIOLATION(32)。
      // 对这类瞬态 FileSystemException 做有界退避重试；若 tmp 提交失败则把 backup
      // 还原回正式索引，避免正式索引缺失后下一个写者基于空索引覆盖丢条目。
      const maxCommitAttempts = 8;
      var movedOldToBackup = false;
      for (var attempt = 1;; attempt++) {
        try {
          if (!movedOldToBackup && await f.exists()) {
            await f.rename(backup.path);
            movedOldToBackup = true;
          }
          try {
            await tmp.rename(f.path);
            break;
          } on FileSystemException {
            if (movedOldToBackup &&
                await backup.exists() &&
                !await f.exists()) {
              try {
                await backup.rename(f.path);
                movedOldToBackup = false;
              } on FileSystemException {
                // 回滚同样遇到瞬态锁时，保留 movedOldToBackup = true，
                // 让下一轮继续重试或由 finally 保留 backup 兜底。
              }
            }
            rethrow;
          }
        } on FileSystemException {
          if (attempt >= maxCommitAttempts) {
            if (movedOldToBackup &&
                await backup.exists() &&
                !await f.exists()) {
              try {
                await backup.rename(f.path);
                movedOldToBackup = false;
              } on FileSystemException {
                // 最后仍失败时保留 backup，供下次启动恢复。
              }
            }
            rethrow;
          }
          await Future<void>.delayed(Duration(milliseconds: 20 * attempt));
        }
      }
    } finally {
      try {
        if (await tmp.exists()) {
          await tmp.delete();
        }
      } on Object catch (_) {}
      try {
        if (await f.exists() && await backup.exists()) {
          await backup.delete();
        }
      } on Object catch (_) {}
    }
  }

  VoiceModelDescriptor? _descriptorFromEntry(Map<String, dynamic> entry) {
    try {
      return VoiceModelDescriptor.fromJson(
        Map<String, dynamic>.from(entry['descriptor'] as Map),
      );
    } on Object {
      return null;
    }
  }

  String _guessFamily(Directory dir) {
    try {
      final names = dir
          .listSync()
          .whereType<File>()
          .map((f) => p.basename(f.path).toLowerCase())
          .toList();
      if (names.contains('model.int8.onnx')) {
        return 'sense-voice';
      }
    } on Object catch (_) {}
    return 'zipformer-transducer';
  }

  VoiceModelDescriptor? _findKnownDescriptor(String modelId, String revision) {
    for (final list in [VoiceModelCatalog.models, VoiceModelCatalog.optional]) {
      for (final d in list) {
        if (d.modelId == modelId && d.revision == revision) {
          return d;
        }
      }
    }
    return null;
  }

  /// 扫描磁盘上的旧版本安装目录（索引引入前已存在的用户模型），补回索引。
  Future<List<Map<String, dynamic>>> _scanDiskEntries() async {
    final out = <Map<String, dynamic>>[];
    try {
      final base = await _modelsRoot();
      if (!await base.exists()) {
        return out;
      }
      await for (final modelEnt in base.list(followLinks: false)) {
        if (modelEnt is! Directory) {
          continue;
        }
        final modelId = p.basename(modelEnt.path);
        if (!isSafeVoicePathSegment(modelId) ||
            _isUnpublishedDirectoryName(modelId)) {
          continue;
        }
        await for (final revEnt in modelEnt.list(followLinks: false)) {
          if (revEnt is! Directory) {
            continue;
          }
          var revision = p.basename(revEnt.path);
          if (revision.endsWith('.old')) {
            revision = revision.substring(0, revision.length - 4);
          }
          if (!isSafeVoicePathSegment(revision) ||
              _isUnpublishedDirectoryName(revision)) {
            continue;
          }
          final dir = await recoverModelDirectory(modelId, revision);
          final manifest = File(p.join(dir.path, 'manifest.json'));
          if (!await manifest.exists()) {
            continue;
          }
          var descriptor = _findKnownDescriptor(modelId, revision);
          descriptor ??= VoiceModelDescriptor(
            modelId: modelId,
            revision: revision,
            label: modelId,
            languages: const ['zh'],
            streaming: true,
            sizeBytes: 1,
            sha256: '',
            recognizerFamily: _guessFamily(dir),
            sources: const [],
            params: const {'sampleRate': kVoiceModelSampleRate},
          );
          out.add({
            'descriptor': descriptor.toJson(),
            'installedAt': 'legacy',
          });
        }
      }
    } on Object catch (e) {
      debugPrint('VoiceModelStore: 扫描已安装目录失败 $e');
    }
    return out;
  }

  /// 已安装模型描述符清单（索引 + 磁盘迁移）。
  ///
  /// 包含云端已下架 / 已升级掉的旧版本条目，供设置页展示与显式卸载。
  Future<List<VoiceModelDescriptor>> installedModels() async {
    final override = _debugInstalledModels;
    if (override != null) {
      return override() ?? const [];
    }
    final indexFile = await _indexFile();
    return _withIndexLock(indexFile.path, () async {
      final indexEntries = await _readIndexEntries();
      final diskEntries = await _scanDiskEntries();
      final merged = <String, Map<String, dynamic>>{};
      for (final e in diskEntries) {
        final d = _descriptorFromEntry(e);
        if (d != null) {
          merged[d.key] = e;
        }
      }
      // 索引里的描述符（完整参数 / 上次可用版本）优先于磁盘扫描合成项。
      for (final e in indexEntries) {
        final d = _descriptorFromEntry(e);
        if (d != null) {
          merged[d.key] = e;
        }
      }
      final live = <Map<String, dynamic>>[];
      final result = <VoiceModelDescriptor>[];
      for (final e in merged.values) {
        final d = _descriptorFromEntry(e);
        if (d == null) {
          continue;
        }
        try {
          final dir = await recoverModelDirectory(d.modelId, d.revision);
          final manifest = File(p.join(dir.path, 'manifest.json'));
          if (!await manifest.exists()) {
            continue;
          }
          live.add(e);
          result.add(d);
        } on Object catch (_) {}
      }
      // 把迁移结果写回索引（失败不影响返回）。
      if (live.isNotEmpty) {
        try {
          await _writeIndexEntries(live);
        } on Object catch (e) {
          debugPrint('VoiceModelStore: 回写安装索引失败 $e');
        }
      }
      return result;
    });
  }

  /// 某 modelId 的已安装修订描述符，当前清单里的修订优先，其余按安装时间新→旧。
  Future<List<VoiceModelDescriptor>> installedModelsFor(String modelId) async {
    final all = await installedModels();
    final matches = all.where((d) => d.modelId == modelId).toList();
    final active = VoiceModelCatalog.find(modelId);
    matches.sort((a, b) {
      final aActive = active != null && a.revision == active.revision;
      final bActive = active != null && b.revision == active.revision;
      if (aActive != bActive) {
        return aActive ? -1 : 1;
      }
      return 0;
    });
    return matches;
  }

  /// 记录一个已成功安装的模型描述符（下载器安装成功后调用）。
  Future<void> recordInstalled(VoiceModelDescriptor d) async {
    final indexFile = await _indexFile();
    await _withIndexLock(indexFile.path, () async {
      final entries = await _readIndexEntries();
      entries.removeWhere((e) {
        final desc = e['descriptor'];
        return desc is Map &&
            desc['modelId'] == d.modelId &&
            desc['revision'] == d.revision;
      });
      entries.add({
        'descriptor': d.toJson(),
        'installedAt': DateTime.now().toIso8601String(),
      });
      await _writeIndexEntries(entries);
    });
  }

  /// 从索引/磁盘移除某个条目（卸载时调用）；调用方必须已持有索引锁。
  Future<void> _removeIndexEntryLocked(String modelId, String revision) async {
    final entries = await _readIndexEntries();
    final before = entries.length;
    entries.removeWhere((e) {
      final desc = e['descriptor'];
      return desc is Map &&
          desc['modelId'] == modelId &&
          desc['revision'] == revision;
    });
    if (entries.length != before) {
      try {
        await _writeIndexEntries(entries);
      } on Object catch (e) {
        debugPrint('VoiceModelStore: 更新安装索引失败 $e');
      }
    }
  }

  /// 快速校验（运行期启动用）：只检查 manifest.json 与各文件是否存在且字节数一致。
  /// 完整 SHA-256 已在下载/导入落盘时校验过，运行期避免每次点麦都重算 80~160MB 哈希。
  Future<bool> verifyQuick(VoiceModelDescriptor d) async {
    try {
      final dir = await recoverModelDirectory(d.modelId, d.revision);
      final manifestFile = File(p.join(dir.path, 'manifest.json'));
      if (!await manifestFile.exists()) {
        return false;
      }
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
        if (!isSafeVoicePathSegment(name) || p.basename(name) != name) {
          return false;
        }
        final bytes = f['bytes'] as int;
        final file = File(p.normalize(p.join(dir.path, name)));
        if (!p.isWithin(p.normalize(dir.path), file.path)) {
          return false;
        }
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
    try {
      final dir = await recoverModelDirectory(d.modelId, d.revision);
      return await verifyDirectory(dir.path);
    } on Object {
      return false;
    }
  }

  /// 校验指定目录里 manifest.json 列出的每个文件（同时防止 manifest 内路径穿越）。
  Future<bool> verifyDirectory(String dirPath) async {
    try {
      final manifestFile = File(p.join(dirPath, 'manifest.json'));
      if (!await manifestFile.exists()) {
        return false;
      }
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
        if (!isSafeVoicePathSegment(name) || p.basename(name) != name) {
          return false;
        }
        final bytes = f['bytes'] as int;
        final sha = (f['sha256'] as String).toLowerCase();
        final file = File(p.normalize(p.join(dirPath, name)));
        if (!p.isWithin(p.normalize(dirPath), file.path)) {
          return false;
        }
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
    try {
      final dir = await modelDir(d.modelId, d.revision);
      return dir.path;
    } on FormatException {
      return null;
    }
  }

  /// 卸载：只删该 modelId/revision 的目录，并移除本索引条目。
  Future<void> uninstall(VoiceModelDescriptor d) async {
    final Directory dir;
    try {
      dir = await modelDir(d.modelId, d.revision);
    } on FormatException catch (e) {
      debugPrint('VoiceModelStore: 拒绝卸载非法路径 $e');
      return;
    }
    final indexFile = await _indexFile();
    await _withIndexLock(indexFile.path, () async {
      var deleteFailed = false;
      try {
        final backup = Directory('${dir.path}.old');
        if (await backup.exists()) {
          await backup.delete(recursive: true);
        }
        if (await dir.exists()) {
          await dir.delete(recursive: true);
        }
      } on Object catch (e) {
        deleteFailed = true;
        debugPrint('VoiceModelStore: 删除模型目录失败 $e');
      }
      if (deleteFailed && await dir.exists()) {
        return;
      }
      await _removeIndexEntryLocked(d.modelId, d.revision);
    });
  }

  /// 已安装模型总占用（字节）。
  Future<int> usedBytes() async {
    final base = await _modelsRoot();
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
