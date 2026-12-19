import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:inkpaper/services/local_speech_recognizer.dart';
import 'package:inkpaper/services/recording_service.dart';
import 'package:inkpaper/services/recording_storage_service.dart';
import 'package:inkpaper/services/recording_writer.dart';
import 'package:inkpaper/services/voice_input_controller.dart';
import 'package:inkpaper/services/voice_model_asset_service.dart';
import 'package:inkpaper/services/voice_model_store.dart';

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
  })  : _modelAssets = modelAssets ?? VoiceModelAssetService(),
        _modelStore = modelStore ?? VoiceModelStore(),
        _storage = storage ?? RecordingStorageService(),
        _recordingService = recordingService ?? RecordingService.instance,
        _voiceModelId = voiceModelId,
        _engineLoader = engineLoader;

  final VoiceModelAssetService _modelAssets;
  final VoiceModelStore _modelStore;
  final RecordingStorageService _storage;
  final RecordingService _recordingService;
  final String? _voiceModelId;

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
      final engine = _loadEngine(dirPath, _resolvedModelId);
      _engine = engine;
      return engine;
    } on Object catch (e) {
      debugPrint('LocalVoiceInputService: 引擎加载失败 $e');
      return null;
    }
  }

  /// 按模型类型加载引擎。可选模型与内置模型同为 zipformer transducer，
  /// 只是文件清单（文件名/大小）不同 → 读目录里的 manifest.json 取文件名。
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
    return SherpaOnlineSpeechEngine.loadWithFiles(
      modelDir: dirPath,
      files: files,
    );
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
      final engine = loader != null
          ? loader(path, files)
          : SherpaOnlineSpeechEngine.loadWithFiles(
              modelDir: path,
              files: files,
            );
      engine.dispose();
      return null;
    } on Object catch (e) {
      debugPrint('LocalVoiceInputService: 试加载失败 $e');
      return '模型加载失败：$e';
    }
  }
}
