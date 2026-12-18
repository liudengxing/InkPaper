import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:inkpaper/services/local_speech_recognizer.dart';
import 'package:inkpaper/services/recording_service.dart';
import 'package:inkpaper/services/recording_storage_service.dart';
import 'package:inkpaper/services/recording_writer.dart';
import 'package:inkpaper/services/voice_input_controller.dart';
import 'package:inkpaper/services/voice_model_asset_service.dart';

/// 本地语音输入的装配层：把内置模型 → 引擎 → 识别控制器 → VoiceInputController 串好。
///
/// 只在用户第一次点本地录音时才释放模型资产 / 初始化引擎（方案 1.2 资源边界：
/// 未使用语音时不初始化引擎）。
class LocalVoiceInputService {
  LocalVoiceInputService({
    VoiceModelAssetService? modelAssets,
    RecordingStorageService? storage,
    RecordingService? recordingService,
  })  : _modelAssets = modelAssets ?? VoiceModelAssetService(),
        _storage = storage ?? RecordingStorageService(),
        _recordingService = recordingService ?? RecordingService.instance;

  final VoiceModelAssetService _modelAssets;
  final RecordingStorageService _storage;
  final RecordingService _recordingService;

  LocalSpeechEngine? _engine;

  /// 引擎是否已加载（调试/测试用）。
  bool get isEngineLoaded => _engine != null;

  /// 确保模型释放好、引擎已加载；失败返回 null。
  Future<LocalSpeechEngine?> ensureEngine() async {
    if (_engine != null) {
      return _engine;
    }
    final dir = await _modelAssets.prepare();
    if (dir == null) {
      return null;
    }
    try {
      final engine = SherpaOnlineSpeechEngine.load(modelDir: dir.path);
      _engine = engine;
      return engine;
    } on Object catch (e) {
      debugPrint('LocalVoiceInputService: 引擎加载失败 $e');
      return null;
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
}
