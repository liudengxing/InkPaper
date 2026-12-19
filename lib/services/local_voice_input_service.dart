import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:inkpaper/services/local_speech_recognizer.dart';
import 'package:inkpaper/services/recording_service.dart';
import 'package:inkpaper/services/recording_storage_service.dart';
import 'package:inkpaper/services/recording_transcriber.dart';
import 'package:inkpaper/services/recording_writer.dart';
import 'package:inkpaper/services/sense_voice_recognizer.dart';
import 'package:inkpaper/services/voice_input_controller.dart';
import 'package:inkpaper/services/voice_model_asset_service.dart';
import 'package:inkpaper/services/voice_model_store.dart';
import 'package:inkpaper/services/voice_vad_store.dart';

/// 本地语音输入的装配层：把模型 → 引擎 → 识别控制器 → VoiceInputController 串好。
///
/// 只在用户第一次点本地录音时才释放模型资产 / 初始化引擎（方案 1.2 资源边界：
/// 未使用语音时不初始化引擎）。
///
/// 模型选择（C1）：`voiceModelId` 为 null = 内置轻量模型（随包资产）；
/// 否则查 [VoiceModelCatalog]，装好（[VoiceModelStore.installedPath] 非空）才用，
/// 没装 / 校验失败回落到内置模型（方案 2.2：失败保留上次可用选择）。
class LocalVoiceInputService {
  LocalVoiceInputService({
    VoiceModelAssetService? modelAssets,
    VoiceModelStore? modelStore,
    RecordingStorageService? storage,
    RecordingService? recordingService,
    String? voiceModelId,
    LocalSpeechEngine Function(String modelDir, List<String> files)?
        engineLoader,
    VoiceVadStore? vadStore,
  })  : _modelAssets = modelAssets ?? VoiceModelAssetService(),
        _modelStore = modelStore ?? VoiceModelStore(),
        _storage = storage ?? RecordingStorageService(),
        _recordingService = recordingService ?? RecordingService.instance,
        _voiceModelId = voiceModelId,
        _engineLoader = engineLoader,
        _vadStore = vadStore ?? VoiceVadStore();

  final VoiceModelAssetService _modelAssets;
  final VoiceModelStore _modelStore;
  final RecordingStorageService _storage;
  final RecordingService _recordingService;
  final String? _voiceModelId;

  /// C2：多语言模型的共享 Silero VAD 权重。
  final VoiceVadStore _vadStore;

  /// 测试用：注入的引擎加载器（默认走 sherpa 原生加载）。
  final LocalSpeechEngine Function(String modelDir, List<String> files)?
      _engineLoader;

  LocalSpeechEngine? _engine;

  /// 引擎是否已加载（调试/测试用）。
  bool get isEngineLoaded => _engine != null;

  /// 实际选中的可选模型 id；null 表示走了内置模型。
  String? _resolvedModelId;

  /// 可选模型 id（读图用）。
  String? get resolvedModelId => _resolvedModelId;

  /// 找到模型目录：可选模型（已安装）→ 否则内置资产释放。
  Future<String?> _resolveModelDir() async {
    final id = _voiceModelId;
    if (id != null) {
      final d = VoiceModelCatalog.find(id);
      if (d != null) {
        final path = await _modelStore.installedPath(d);
        if (path != null && await _modelStore.verify(d)) {
          _resolvedModelId = d.modelId;
          return path;
        }
        // 选了但没装好 / 校验没过 → 回落到内置模型（不报错卡死）
        debugPrint('LocalVoiceInputService: 模型 $id 不可用，回落到内置模型');
      }
    }
    final dir = await _modelAssets.prepare();
    if (dir == null) {
      return null;
    }
    _resolvedModelId = null;
    return dir.path;
  }

  /// 确保模型释放好、引擎已加载；失败返回 null。
  Future<LocalSpeechEngine?> ensureEngine() async {
    if (_engine != null) {
      return _engine;
    }
    final dirPath = await _resolveModelDir();
    if (dirPath == null) {
      return null;
    }
    try {
      // C2 多语言模型：要先有共享 Silero VAD 权重才能加载（没装 → 回落内置）。
      final resolved = _resolvedModelId;
      if (resolved != null &&
          VoiceModelCatalog.find(resolved)?.recognizerFamily == 'sense-voice') {
        _vadPath = await _vadStore.readyPath();
        if (_vadPath == null) {
          debugPrint('LocalVoiceInputService: 多语言模型缺少 VAD 权重，回落内置模型');
          _resolvedModelId = null;
          final builtin = await _modelAssets.prepare();
          if (builtin == null) {
            return null;
          }
          final engine = _loadEngine(builtin.path, null);
          _engine = engine;
          return engine;
        }
      }
      final engine = _loadEngine(dirPath, _resolvedModelId);
      _engine = engine;
      return engine;
    } on Object catch (e) {
      debugPrint('LocalVoiceInputService: 引擎加载失败 $e');
      return null;
    }
  }

  /// 按模型类型加载引擎。
  ///
  /// - 内置 / 标准中文：zipformer transducer（流式），文件清单读 manifest.json。
  /// - 多语言（recognizerFamily == 'sense-voice'）：SenseVoice 离线 + Silero VAD
  ///   （共享权重，[VoiceVadStore.readyPath]）→ SherpaSenseVoiceSpeechEngine。
  LocalSpeechEngine _loadEngine(String dirPath, String? modelId) {
    final files =
        modelId == null ? const <String>[] : _manifestFileNames(dirPath);
    final loader = _engineLoader;
    if (loader != null) {
      return loader(dirPath, files);
    }
    if (modelId == null) {
      // 内置模型的资产清单是固定的 chunk-32-left-128 文件名。
      return SherpaOnlineSpeechEngine.load(modelDir: dirPath);
    }
    final d = VoiceModelCatalog.find(modelId);
    if (d != null && d.recognizerFamily == 'sense-voice') {
      final vadPath = _vadPath;
      if (vadPath == null || vadPath.isEmpty) {
        throw StateError('多语言模型缺少 Silero VAD 权重');
      }
      return SherpaSenseVoiceSpeechEngine.load(
        modelDir: dirPath,
        vadModelPath: vadPath,
      );
    }
    return SherpaOnlineSpeechEngine.loadWithFiles(
      modelDir: dirPath,
      files: files,
    );
  }

  /// 共享 VAD 权重的路径（ensureEngine 前由 [resolveVadPath] 解析）。
  String? _vadPath;

  /// 解析共享 VAD 权重（多语言模型需要）：没装 / 校验不过 → null。
  Future<String?> resolveVadPath() async {
    return _vadStore.readyPath();
  }

  /// 读可选模型目录里 manifest.json 的文件名清单。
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
    final dirPath = await _storage.recordingsDirPath();
    return VoiceInputController(
      recordingService: _recordingService,
      recognition: LocalRecognitionController(engine: engine),
      writerFactory: (sessionId) => RecordingWriter(
        file: File('$dirPath/$sessionId.wav'),
        sampleRate: RecordingService.sampleRate,
      ),
    );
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
  }

  /// 试加载一个可选模型（方案 2.2-4：用户选用时先检查兼容性，再试加载）。
  ///
  /// 返回 null = 试加载通过；否则返回失败原因的文案。只读目录，不改任何状态。
  /// 现在只做「能否用 loadWithFiles 载入」这一项；短样本自检尚未接。
  Future<String?> probeModel(
    VoiceModelDescriptor d, {
    LocalSpeechEngine Function(String modelDir, List<String> files)?
        engineLoader,
  }) async {
    final path = await _modelStore.installedPath(d);
    if (path == null) {
      return '未安装';
    }
    if (!await _modelStore.verify(d)) {
      return '模型文件损坏';
    }
    final files = _manifestFileNames(path);
    try {
      final loader = engineLoader ?? _engineLoader;
      LocalSpeechEngine engine;
      if (loader != null) {
        engine = loader(path, files);
      } else if (d.recognizerFamily == 'sense-voice') {
        final vadPath = await _vadStore.readyPath();
        if (vadPath == null) {
          return '缺少 Silero VAD 权重';
        }
        engine = SherpaSenseVoiceSpeechEngine.load(
          modelDir: path,
          vadModelPath: vadPath,
        );
      } else {
        engine = SherpaOnlineSpeechEngine.loadWithFiles(
          modelDir: path,
          files: files,
        );
      }
      // 方案 2.2-4：加载通过后再跑一次短样本自检（合成 0.3s 静音 PCM16），
      // 确认能真正跑一轮解码而不崩。能挡住「文件校验过、但权重/词表坏到推理才炸」的模型。
      final selfTestError = _runShortSelfTest(engine);
      engine.dispose();
      if (selfTestError != null) {
        return selfTestError;
      }
      return null;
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
