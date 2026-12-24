import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:inkpaper/services/local_speech_recognizer.dart';
import 'package:inkpaper/services/recording_service.dart';
import 'package:inkpaper/services/recording_storage_service.dart';
import 'package:inkpaper/services/recording_transcriber.dart';
import 'package:inkpaper/services/recording_writer.dart';
import 'package:inkpaper/services/sense_voice_recognizer.dart';
import 'package:inkpaper/services/voice_input_controller.dart';
import 'package:inkpaper/services/voice_model_catalog_service.dart';
import 'package:inkpaper/services/voice_model_store.dart';
import 'package:inkpaper/services/voice_vad_store.dart';

/// 加载识别引擎所需的运行参数（全部来自云端模型配置 `descriptor.params`）。
@immutable
class VoiceEngineConfig {
  const VoiceEngineConfig({
    required this.modelDir,
    required this.files,
    required this.recognizerFamily,
    required this.numThreads,
    required this.language,
    required this.sampleRate,
    this.vadModelPath,
    this.vadThreshold = 0.5,
    this.vadMinSilenceDuration = 0.5,
    this.vadMinSpeechDuration = 0.25,
    this.vadMaxSpeechDuration = 30.0,
  });

  final String modelDir;
  final List<String> files;
  final String recognizerFamily;
  final int numThreads;
  final String language;
  final int sampleRate;
  final String? vadModelPath;
  final double vadThreshold;
  final double vadMinSilenceDuration;
  final double vadMinSpeechDuration;
  final double vadMaxSpeechDuration;

  bool get isSenseVoice => recognizerFamily == 'sense-voice';
}

/// 没有可用的本地语音模型（未下载 / 被卸载 / 校验失败）。
class VoiceModelUnavailableException implements Exception {
  const VoiceModelUnavailableException([this.message = '没有可用的本地语音模型']);

  final String message;

  @override
  String toString() => 'VoiceModelUnavailableException: $message';
}

/// 本地语音输入的装配层：把模型 → 引擎 → 识别控制器 → VoiceInputController 串好。
///
/// 只在用户第一次点本地录音时才加载模型 / 初始化引擎（方案 1.2 资源边界：
/// 未使用语音时不初始化引擎）。
///
/// 模型选择：`voiceModelId` 为 null = 默认模型（[VoiceModelCatalog.defaultModelId]，
/// 即轻量模型）；否则查 [VoiceModelCatalog]（云端清单激活后的动态列表）。
/// 选了但没装 / 校验失败 → 回退到已安装的默认模型；默认模型也没装 → 返回 null，
/// 由 UI 引导用户去设置页下载（[needsModelDownload]）。
class LocalVoiceInputService {
  LocalVoiceInputService({
    VoiceModelStore? modelStore,
    VoiceModelCatalogService? catalogService,
    RecordingStorageService? storage,
    RecordingService? recordingService,
    String? voiceModelId,
    LocalSpeechEngine Function(VoiceEngineConfig config)? engineLoader,
    VoiceVadStore? vadStore,
  })  : _modelStore = modelStore ?? VoiceModelStore(),
        _catalogService = catalogService,
        _ownsCatalogService = false,
        _storage = storage ?? RecordingStorageService(),
        _recordingService = recordingService ?? RecordingService.instance,
        _voiceModelId = voiceModelId,
        _engineLoader = engineLoader,
        _vadStore = vadStore ?? VoiceVadStore();

  final VoiceModelStore _modelStore;

  /// 模型清单服务：配置的 id 不在当前清单里时懒加载它再查一次。
  VoiceModelCatalogService? _catalogService;
  bool _ownsCatalogService;

  final RecordingStorageService _storage;
  final RecordingService _recordingService;
  final String? _voiceModelId;

  /// C2：多语言模型的共享 Silero VAD 权重。
  final VoiceVadStore _vadStore;

  /// 测试用：注入的引擎加载器（默认走 sherpa 原生加载）。
  final LocalSpeechEngine Function(VoiceEngineConfig config)? _engineLoader;

  static LocalVoiceInputService? _sharedInstance;
  static String? _sharedModelId;

  /// 获取全局复用的本地语音装配实例：同一模型只加载一次 ONNX 权重，
  /// 避免每次开关编辑器都重新加载 80~160MB 模型导致点麦卡顿。
  static LocalVoiceInputService sharedFor(String? voiceModelId) {
    final existing = _sharedInstance;
    if (existing != null && _sharedModelId == voiceModelId) {
      return existing;
    }
    existing?.dispose();
    _sharedModelId = voiceModelId;
    final created = LocalVoiceInputService(voiceModelId: voiceModelId);
    _sharedInstance = created;
    return created;
  }

  /// 模型切换或卸载后清掉全局缓存，下次按新配置重新加载。
  static void invalidateShared() {
    _sharedInstance?.dispose();
    _sharedInstance = null;
    _sharedModelId = null;
  }

  LocalSpeechEngine? _engine;
  Future<LocalSpeechEngine?>? _loadingFuture;

  /// 引擎是否已加载（调试/测试用）。
  bool get isEngineLoaded => _engine != null;

  /// 实际选中的模型 id；null 表示还没有解析成功。
  String? _resolvedModelId;

  /// 实际选中的模型 id（读图用）。
  String? get resolvedModelId => _resolvedModelId;

  /// 实际选中的模型描述符（解析成功后非空）。
  VoiceModelDescriptor? _resolvedDescriptor;

  /// 实际选中的模型描述符（解析成功后非空，测试/调试用）。
  VoiceModelDescriptor? get resolvedDescriptor => _resolvedDescriptor;

  bool _needsModelDownload = false;

  /// 最近一次加载失败是否因为「没有可用的已安装模型」。
  /// true = UI 应引导用户去「设置 → 语音输入 → 语音模型」下载。
  bool get needsModelDownload => _needsModelDownload;

  /// 最近一次失败的具体原因（给 UI 提示 / 排查用）；成功加载后清空。
  String? _lastError;

  String? get lastError => _lastError;

  /// 查描述符：当前清单查不到时刷新一次清单（缓存优先）再查。
  Future<VoiceModelDescriptor?> _lookupDescriptor(String modelId) async {
    final found = VoiceModelCatalog.find(modelId);
    if (found != null) {
      return found;
    }
    if (_catalogService == null) {
      _catalogService = VoiceModelCatalogService();
      _ownsCatalogService = true;
    }
    try {
      await _catalogService!.resolve(preferRemote: false);
    } on Object catch (e) {
      debugPrint('LocalVoiceInputService: 刷新模型清单失败 $e');
    }
    return VoiceModelCatalog.find(modelId);
  }

  ({VoiceModelDescriptor descriptor, String path}) _useResolved(
    VoiceModelDescriptor d,
    String path,
  ) {
    _resolvedDescriptor = d;
    _resolvedModelId = d.modelId;
    return (descriptor: d, path: path);
  }

  /// 解析模型目录：选中的模型（已安装且校验通过）→ 否则回退默认模型（已安装）。
  /// 都没有 → null 并置 [needsModelDownload]。
  Future<({VoiceModelDescriptor descriptor, String path})?>
      _resolveModel() async {
    _needsModelDownload = false;
    _resolvedDescriptor = null;
    _resolvedModelId = null;

    final wantedId = _voiceModelId ?? VoiceModelCatalog.defaultModel?.modelId;
    if (wantedId != null) {
      final wanted = await _lookupDescriptor(wantedId);
      if (wanted != null) {
        final path = await _modelStore.installedPath(wanted);
        if (path != null && await _modelStore.verifyQuick(wanted)) {
          return _useResolved(wanted, path);
        }
        debugPrint('LocalVoiceInputService: 模型 $wantedId 未安装或校验失败');
      } else {
        debugPrint('LocalVoiceInputService: 模型 $wantedId 不在当前清单里');
      }
    }

    // 回退：默认模型（以前由随包内置模型承担的角色），同样要求已安装。
    final fallback = VoiceModelCatalog.defaultModel;
    if (fallback != null && fallback.modelId != wantedId) {
      final path = await _modelStore.installedPath(fallback);
      if (path != null && await _modelStore.verifyQuick(fallback)) {
        debugPrint('LocalVoiceInputService: 回退到默认模型 ${fallback.modelId}');
        return _useResolved(fallback, path);
      }
    }

    _needsModelDownload = true;
    return null;
  }

  /// 多语言模型缺 VAD 时回退到已安装的默认模型（避免再次缺 VAD，跳过 sense-voice）。
  Future<({VoiceModelDescriptor descriptor, String path})?>
      _tryFallbackDefault({
    required String excludeId,
  }) async {
    final fallback = VoiceModelCatalog.defaultModel;
    if (fallback == null || fallback.modelId == excludeId) {
      return null;
    }
    if (fallback.recognizerFamily == 'sense-voice') {
      return null;
    }
    final path = await _modelStore.installedPath(fallback);
    if (path == null || !await _modelStore.verifyQuick(fallback)) {
      return null;
    }
    return _useResolved(fallback, path);
  }

  /// 确保模型就绪、引擎已加载；并发调用自动复用同一次加载，失败返回 null。
  Future<LocalSpeechEngine?> ensureEngine() {
    if (_engine != null) {
      return Future<LocalSpeechEngine?>.value(_engine);
    }
    final inFlight = _loadingFuture;
    if (inFlight != null) {
      return inFlight;
    }
    final future = _loadEngineOnce();
    _loadingFuture = future;
    future.whenComplete(() {
      if (identical(_loadingFuture, future)) {
        _loadingFuture = null;
      }
    });
    return future;
  }

  Future<LocalSpeechEngine?> _loadEngineOnce() async {
    _lastError = null;
    ({VoiceModelDescriptor descriptor, String path})? resolved;
    try {
      resolved = await _resolveModel();
    } on Object catch (e) {
      // 解析模型（读目录/校验文件）也可能抛 I/O 异常：不能让异常穿透到 UI 静默失败。
      debugPrint('LocalVoiceInputService: 解析模型失败 $e');
      _lastError = '模型解析失败：$e';
      return null;
    }
    if (resolved == null) {
      return null;
    }
    try {
      var descriptor = resolved.descriptor;
      var dirPath = resolved.path;

      // C2 多语言模型：要先有共享 Silero VAD 权重才能加载（没装 → 回退默认模型）。
      if (descriptor.recognizerFamily == 'sense-voice') {
        _vadPath = await _vadStore.readyPath();
        if (_vadPath == null) {
          debugPrint('LocalVoiceInputService: 多语言模型缺少 VAD 权重，尝试默认模型');
          final fallback = await _tryFallbackDefault(
            excludeId: descriptor.modelId,
          );
          if (fallback == null) {
            _needsModelDownload = true;
            _lastError = '多语言模型缺少 Silero VAD 权重';
            return null;
          }
          descriptor = fallback.descriptor;
          dirPath = fallback.path;
        }
      }

      final config = _buildConfig(
        descriptor,
        dirPath,
        vadPath: descriptor.recognizerFamily == 'sense-voice' ? _vadPath : null,
      );
      final engine = _loadEngine(config);
      _engine = engine;
      return engine;
    } on Object catch (e) {
      debugPrint('LocalVoiceInputService: 引擎加载失败 $e');
      _lastError = '引擎加载失败：$e';
      return null;
    }
  }

  /// 用模型配置（`descriptor.params`）组装引擎配置。缺省值 = 识别器默认值。
  VoiceEngineConfig _buildConfig(
    VoiceModelDescriptor d,
    String dirPath, {
    String? vadPath,
  }) {
    return VoiceEngineConfig(
      modelDir: dirPath,
      files: _manifestFileNames(dirPath),
      recognizerFamily: d.recognizerFamily,
      numThreads: d.intParam('numThreads', 2),
      language: d.stringParam('language', ''),
      sampleRate: d.intParam('sampleRate', 16000),
      vadModelPath: vadPath,
      vadThreshold: d.doubleParam('vadThreshold', 0.5),
      vadMinSilenceDuration: d.doubleParam('vadMinSilenceDuration', 0.5),
      vadMinSpeechDuration: d.doubleParam('vadMinSpeechDuration', 0.25),
      vadMaxSpeechDuration: d.doubleParam('vadMaxSpeechDuration', 30.0),
    );
  }

  /// 按模型类型加载引擎。
  ///
  /// - 标准中文 / 轻量（zipformer transducer，流式）：文件清单读 manifest.json。
  /// - 多语言（recognizerFamily == 'sense-voice'）：SenseVoice 离线 + Silero VAD
  ///   （共享权重，[VoiceVadStore.readyPath]）→ SherpaSenseVoiceSpeechEngine。
  LocalSpeechEngine _loadEngine(VoiceEngineConfig config) {
    final loader = _engineLoader;
    if (loader != null) {
      return loader(config);
    }
    if (config.isSenseVoice) {
      final vadPath = config.vadModelPath;
      if (vadPath == null || vadPath.isEmpty) {
        throw StateError('多语言模型缺少 Silero VAD 权重');
      }
      return SherpaSenseVoiceSpeechEngine.load(
        modelDir: config.modelDir,
        vadModelPath: vadPath,
        language: config.language,
        numThreads: config.numThreads,
        sampleRate: config.sampleRate,
        vadThreshold: config.vadThreshold,
        vadMinSilenceDuration: config.vadMinSilenceDuration,
        vadMinSpeechDuration: config.vadMinSpeechDuration,
        vadMaxSpeechDuration: config.vadMaxSpeechDuration,
      );
    }
    return SherpaOnlineSpeechEngine.loadWithFiles(
      modelDir: config.modelDir,
      files: config.files,
      numThreads: config.numThreads,
      sampleRate: config.sampleRate,
    );
  }

  /// 共享 VAD 权重的路径（ensureEngine 前由 [resolveVadPath] 解析）。
  String? _vadPath;

  /// 解析共享 VAD 权重（多语言模型需要）：没装 / 校验不过 → null。
  Future<String?> resolveVadPath() async {
    return _vadStore.readyPath();
  }

  /// 读模型目录里 manifest.json 的文件名清单。
  List<String> _manifestFileNames(String dirPath) {
    final manifest = File('$dirPath/manifest.json');
    if (!manifest.existsSync()) {
      return const [];
    }
    try {
      final json =
          jsonDecode(manifest.readAsStringSync()) as Map<String, dynamic>;
      return (json['files'] as List)
          .map((e) => (e as Map<String, dynamic>)['name'] as String)
          .toList(growable: false);
    } on Object {
      return const [];
    }
  }

  /// 构造一个 VoiceInputController（每次会话新建 / 可复用）。
  Future<VoiceInputController?> createController() async {
    final engine = await ensureEngine();
    if (engine == null) {
      return null;
    }
    try {
      final dirPath = await _storage.recordingsDirPath();
      return VoiceInputController(
        recordingService: _recordingService,
        recognition: LocalRecognitionController(engine: engine),
        writerFactory: (sessionId) => RecordingWriter(
          file: File('$dirPath/$sessionId.wav'),
          sampleRate: RecordingService.sampleRate,
        ),
      );
    } on Object catch (e) {
      debugPrint('LocalVoiceInputService: 录音目录不可用 $e');
      _lastError = '录音目录不可用：$e';
      return null;
    }
  }

  /// 构造一个「重新转写」器（方案 5.3）：复用已加载的引擎，把已保存的录音再走一遍。
  ///
  /// 返回 null = 当前没有可用模型（引擎加载失败）。
  Future<RecordingTranscriber?> createTranscriber() async {
    final engine = await ensureEngine();
    if (engine == null) {
      return null;
    }
    return RecordingTranscriber(engine: engine);
  }

  void dispose() {
    _engine?.dispose();
    _engine = null;
    if (_ownsCatalogService) {
      _catalogService?.dispose();
      _catalogService = null;
      _ownsCatalogService = false;
    }
  }

  /// 试加载一个模型（方案 2.2-4：用户选用时先检查兼容性，再试加载）。
  ///
  /// 返回 null = 试加载通过；否则返回失败原因的文案。只读目录，不改任何状态。
  /// 现在只做「能否用配置参数载入」这一项；短样本自检。
  Future<String?> probeModel(
    VoiceModelDescriptor d, {
    LocalSpeechEngine Function(VoiceEngineConfig config)? engineLoader,
  }) async {
    final path = await _modelStore.installedPath(d);
    if (path == null) {
      return '未安装';
    }
    if (!await _modelStore.verifyQuick(d)) {
      return '模型文件损坏';
    }
    try {
      String? vadPath;
      if (d.recognizerFamily == 'sense-voice') {
        vadPath = await _vadStore.readyPath();
        if (vadPath == null) {
          return '缺少 Silero VAD 权重';
        }
      }
      final config = _buildConfig(d, path, vadPath: vadPath);
      final loader = engineLoader ?? _engineLoader;
      if (loader != null) {
        final engine = loader(config);
        final selfTestError = _runShortSelfTest(engine);
        engine.dispose();
        return selfTestError;
      }
      // 方案 2.2-4：把加载 70~160MB ONNX 权重与 0.3s 静音自检放到后台 Isolate，
      // 避免在设置页切换模型时阻塞 UI 主线程。
      return await Isolate.run(() => _probeEngineInIsolate(config));
    } on Object catch (e) {
      debugPrint('LocalVoiceInputService: 试加载失败 $e');
      return '模型加载失败：$e';
    }
  }

  /// 短样本自检：喂 0.3 秒合成 PCM16（16kHz 单声道静音）走一遍
  /// beginSession → acceptPcm16 → inputFinished → takeFinalAndReset。
  /// 返回 null = 通过；否则返回失败文案。静音不要求出字，只要求不抛异常。
  String? _runShortSelfTest(LocalSpeechEngine engine) {
    try {
      // 0.3s @ 16kHz 单声道 = 4800 采样 = 9600 字节，全 0（静音）。
      final pcm = Uint8List(9600);
      final session = engine.beginSession();
      try {
        const chunk = 3200; // 0.1s 一块
        for (var i = 0; i < pcm.length; i += chunk) {
          final end = (i + chunk < pcm.length) ? i + chunk : pcm.length;
          session.acceptPcm16(Uint8List.sublistView(pcm, i, end));
        }
        session.inputFinished();
        session.takeFinalAndReset();
      } finally {
        session.free();
      }
      return null;
    } on Object catch (e) {
      debugPrint('LocalVoiceInputService: 短样本自检失败 $e');
      return '模型自检失败：$e';
    }
  }
}

/// 在后台 Isolate 中加载指定引擎并执行 0.3s 静音自检，完成后立即释放。
/// 返回 null = 通过；否则返回失败原因文案。
String? _probeEngineInIsolate(VoiceEngineConfig config) {
  LocalSpeechEngine? engine;
  try {
    if (config.isSenseVoice) {
      final vadPath = config.vadModelPath;
      if (vadPath == null || vadPath.isEmpty) {
        return '缺少 Silero VAD 权重';
      }
      engine = SherpaSenseVoiceSpeechEngine.load(
        modelDir: config.modelDir,
        vadModelPath: vadPath,
        language: config.language,
        numThreads: config.numThreads,
        sampleRate: config.sampleRate,
        vadThreshold: config.vadThreshold,
        vadMinSilenceDuration: config.vadMinSilenceDuration,
        vadMinSpeechDuration: config.vadMinSpeechDuration,
        vadMaxSpeechDuration: config.vadMaxSpeechDuration,
      );
    } else {
      engine = SherpaOnlineSpeechEngine.loadWithFiles(
        modelDir: config.modelDir,
        files: config.files,
        numThreads: config.numThreads,
        sampleRate: config.sampleRate,
      );
    }
    try {
      final pcm = Uint8List(9600);
      final session = engine.beginSession();
      try {
        const chunk = 3200;
        for (var i = 0; i < pcm.length; i += chunk) {
          final end = (i + chunk < pcm.length) ? i + chunk : pcm.length;
          session.acceptPcm16(Uint8List.sublistView(pcm, i, end));
        }
        session.inputFinished();
        session.takeFinalAndReset();
      } finally {
        session.free();
      }
      return null;
    } on Object catch (e) {
      return '模型自检失败：$e';
    }
  } on Object catch (e) {
    return '模型加载失败：$e';
  } finally {
    engine?.dispose();
  }
}
