import 'dart:async';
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
import 'package:inkpaper/services/voice_engine_worker.dart';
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
    String? voiceModelRevision,
    LocalSpeechEngine Function(VoiceEngineConfig config)? engineLoader,
    VoiceVadStore? vadStore,
    Duration? idleUnloadDelay,
  })  : _modelStore = modelStore ?? VoiceModelStore(),
        _catalogService = catalogService,
        _ownsCatalogService = false,
        _storage = storage ?? RecordingStorageService(),
        _recordingService = recordingService ?? RecordingService.instance,
        _voiceModelId = voiceModelId,
        _voiceModelRevision = voiceModelRevision,
        _engineLoader = engineLoader,
        _vadStore = vadStore ?? VoiceVadStore(),
        _idleUnloadDelay = idleUnloadDelay;

  /// 全局复用实例空闲多久后自动卸载 80–160MB ONNX 权重，释放原生 RSS。
  static const Duration defaultIdleUnloadDelay = Duration(minutes: 3);

  final Duration? _idleUnloadDelay;
  Timer? _idleUnloadTimer;

  final VoiceModelStore _modelStore;

  /// 模型清单服务：配置的 id 不在当前清单里时懒加载它再查一次。
  VoiceModelCatalogService? _catalogService;
  bool _ownsCatalogService;

  final RecordingStorageService _storage;
  final RecordingService _recordingService;
  final String? _voiceModelId;
  final String? _voiceModelRevision;

  /// C2：多语言模型的共享 Silero VAD 权重。
  final VoiceVadStore _vadStore;

  /// 测试用：注入的引擎加载器（默认走 sherpa 原生加载）。
  final LocalSpeechEngine Function(VoiceEngineConfig config)? _engineLoader;

  static LocalVoiceInputService? _sharedInstance;
  static String? _sharedModelId;

  /// 获取全局复用的本地语音装配实例：同一模型只加载一次 ONNX 权重，
  /// 避免每次开关编辑器都重新加载 80~160MB 模型导致点麦卡顿；空闲超
  /// [defaultIdleUnloadDelay] 或退后台 / 内存告警时会自动卸载释放内存。
  static LocalVoiceInputService sharedFor(String? voiceModelId) {
    final existing = _sharedInstance;
    if (existing != null && _sharedModelId == voiceModelId) {
      return existing;
    }
    existing?.dispose();
    _sharedModelId = voiceModelId;
    final created = LocalVoiceInputService(
      voiceModelId: voiceModelId,
      idleUnloadDelay: defaultIdleUnloadDelay,
    );
    _sharedInstance = created;
    return created;
  }

  /// 退后台或系统内存紧张时释放全局共享实例上处于空闲状态的语音引擎，
  /// 若当前正在录音或后台转写则跳过，不打断进行中的会话。
  static void releaseIdleShared() {
    _sharedInstance?.unloadIdleEngine();
  }

  /// 模型切换或卸载后清掉全局缓存，下次按新配置重新加载。
  static void invalidateShared() {
    _sharedInstance?.dispose();
    _sharedInstance = null;
    _sharedModelId = null;
  }

  LocalSpeechEngine? _engine;
  Future<LocalSpeechEngine?>? _loadingFuture;
  bool _disposed = false;

  /// 当前引擎身份指纹（ID + 修订 + 完整参数），同 ID 调参时才换引擎（修复 07）。
  String? _engineKey;

  /// 被新引擎替换、但可能仍被当前录音会话引用的旧引擎。
  ///
  /// 不在替换瞬间强制释放（当前会话仍需旧引擎），而是在最后一个使用它的
  /// 会话结束后立即释放（修复 09），避免长期占着模型内存到服务销毁。
  final Set<LocalSpeechEngine> _retiredEngines =
      Set<LocalSpeechEngine>.identity();
  final Expando<bool> _disposedEngines = Expando<bool>('disposedVoiceEngines');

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

  /// 回退提示（修复 06）：选中的模型加载失败并回退到其它可用模型时非空，
  /// 明确告诉用户实际使用的是哪个模型。成功加载主模型后清空。
  String? _fallbackNotice;

  String? get fallbackNotice => _fallbackNotice;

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

  Future<List<VoiceModelDescriptor>> _installedModelsSafe() async {
    try {
      return await _modelStore.installedModels();
    } on Object catch (e) {
      debugPrint('LocalVoiceInputService: 读取已安装模型索引失败 $e');
      return const [];
    }
  }

  Future<List<VoiceModelDescriptor>> _installedModelsForSafe(String id) async {
    try {
      return await _modelStore.installedModelsFor(id);
    } on Object catch (e) {
      debugPrint('LocalVoiceInputService: 读取模型 $id 的本地修订失败 $e');
      return const [];
    }
  }

  /// 解析候选模型（按优先级）：选中模型（当前清单 + 本地索引旧修订）→
  /// 默认模型 → 其它已安装模型。这里只排序与去重（按完整引擎指纹），
  /// 不在预解析阶段校验全部已安装模型；校验延迟到真正尝试某个候选时执行。
  ///
  /// 修复 03：云端清单升级 r2 或下架模型后，本地索引里的 r1 仍是候选，离线可用。
  /// 修复 03（二轮）：同 modelId+revision 的云端参数更新失败时，本地索引里
  /// 上一次可用的完整参数是独立候选，不能按 `id@revision` 被去重掉。
  /// 修复 08：校验只对实际尝试到的候选执行，避免每次开始录音都哈希所有模型。
  Future<List<VoiceModelDescriptor>> _resolveCandidates() async {
    final ordered = <VoiceModelDescriptor>[];
    final seen = <String>{};
    void add(VoiceModelDescriptor? d) {
      if (d == null) {
        return;
      }
      if (seen.add(_engineFingerprint(d))) {
        ordered.add(d);
      }
    }

    final wantedId = _voiceModelId ??
        VoiceModelCatalog.defaultModel?.modelId ??
        VoiceModelCatalog.defaultModelId;
    final wanted = await _lookupDescriptor(wantedId);
    final installedWanted = await _installedModelsForSafe(wantedId);
    if (_voiceModelRevision != null &&
        _voiceModelRevision!.isNotEmpty &&
        wanted?.revision != _voiceModelRevision) {
      // 配置里明确选了旧修订（云端当前已是 r2）：优先本地的选中修订。
      for (final d in installedWanted) {
        if (d.revision == _voiceModelRevision) {
          add(d);
        }
      }
    }
    add(wanted);
    for (final d in installedWanted) {
      add(d);
    }

    final defaultId = VoiceModelCatalog.defaultModel?.modelId ??
        VoiceModelCatalog.defaultModelId;
    if (defaultId != wantedId) {
      add(VoiceModelCatalog.find(defaultId) ?? VoiceModelCatalog.defaultModel);
      for (final d in await _installedModelsForSafe(defaultId)) {
        add(d);
      }
    }

    // 最后兜底：其它任何已安装模型（避免模型下架后完全不可用）。
    for (final d in await _installedModelsSafe()) {
      add(d);
    }
    return ordered;
  }

  /// 引擎指纹：ID + 修订 + SHA + 模型族 + 完整参数（修复 07）。
  String _engineFingerprint(VoiceModelDescriptor d) {
    final keys = d.params.keys.toList()..sort();
    final buf = StringBuffer(
      '${d.modelId}|${d.revision}|${d.sha256}|${d.recognizerFamily}|',
    );
    for (final k in keys) {
      buf.write('$k=${d.params[k]};');
    }
    return buf.toString();
  }

  /// 确保模型就绪、引擎已加载；并发调用自动复用同一次加载，失败返回 null
  /// （原因见 [needsModelDownload]）。
  Future<LocalSpeechEngine?> ensureEngine() {
    if (_disposed) {
      return Future<LocalSpeechEngine?>.value();
    }
    final inFlight = _loadingFuture;
    if (inFlight != null) {
      return inFlight;
    }
    final future = _ensureEngineImpl();
    _loadingFuture = future;
    future.whenComplete(() {
      if (identical(_loadingFuture, future)) {
        _loadingFuture = null;
      }
      if (!_disposed && _engine != null) {
        _scheduleIdleUnload();
      }
    });
    return future;
  }

  /// 若当前引擎无活跃会话且未处于加载中，主动卸载并释放 ONNX 权重。
  /// 返回 true 表示本次确实卸载了引擎；实例本身保持可用，下次点麦按需重装。
  bool unloadIdleEngine() {
    _idleUnloadTimer?.cancel();
    _idleUnloadTimer = null;
    final current = _engine;
    if (_disposed || current == null || _loadingFuture != null) {
      return false;
    }
    final tracker = speechEngineSessionTrackerFor(current);
    if (tracker.activeSessions > 0) {
      // 有会话正在跑，等结束后若仍配置了空闲回收再顺延调度。
      _scheduleIdleUnload();
      return false;
    }
    _engine = null;
    _engineKey = null;
    _disposeEngineOnce(current);
    debugPrint('LocalVoiceInputService: 空闲卸载语音引擎以释放内存');
    return true;
  }

  void _scheduleIdleUnload() {
    final delay = _idleUnloadDelay;
    if (delay == null || _disposed || _engine == null) {
      return;
    }
    _idleUnloadTimer?.cancel();
    _idleUnloadTimer = Timer(delay, () {
      _idleUnloadTimer = null;
      unloadIdleEngine();
    });
  }

  Future<LocalSpeechEngine?> _ensureEngineImpl() async {
    if (_disposed) {
      return null;
    }
    final previousDescriptor = _resolvedDescriptor;
    _lastError = null;
    _fallbackNotice = null;
    _needsModelDownload = false;
    _resolvedDescriptor = null;
    _resolvedModelId = null;

    List<VoiceModelDescriptor> candidates;
    try {
      candidates = await _resolveCandidates();
    } on Object catch (e) {
      // 解析模型（读目录/校验文件）也可能抛 I/O 异常：不能让异常穿透到 UI 静默失败。
      debugPrint('LocalVoiceInputService: 解析模型失败 $e');
      _lastError = '模型解析失败：$e';
      return null;
    }
    if (_disposed) {
      return null;
    }
    if (candidates.isEmpty) {
      _needsModelDownload = true;
      return null;
    }

    // 快速路径（修复 08）：当前已加载引擎与首候选完整指纹一致且模型目录仍在，
    // 直接复用，不再对已安装模型逐个做摘要校验。
    if (_engine != null && _engineKey != null && previousDescriptor != null) {
      final leading = candidates.first;
      if (_engineFingerprint(leading) == _engineKey &&
          await _modelStore.isInstalled(leading)) {
        final path = await _modelStore.installedPath(leading);
        if (_disposed) {
          return null;
        }
        if (path != null) {
          _useResolved(leading, path);
          return _engine;
        }
      }
    }

    final verifiedPaths = <String, bool>{};
    Object? lastFailure;
    for (var i = 0; i < candidates.length; i++) {
      if (_disposed) {
        return null;
      }
      final descriptor = candidates[i];
      final isFallback = i > 0;

      // 修复 05：只支持 16000 Hz，其它采样率的候选直接拒绝并尝试下一个。
      final rate = descriptor.intParam('sampleRate', kVoiceModelSampleRate);
      if (rate != kVoiceModelSampleRate) {
        lastFailure = '不支持的采样率：$rate（仅支持 $kVoiceModelSampleRate）';
        debugPrint(
          'LocalVoiceInputService: 跳过模型 ${descriptor.modelId}：$lastFailure',
        );
        continue;
      }

      String? vadPath;
      if (descriptor.recognizerFamily == 'sense-voice') {
        vadPath = await _vadStore.readyPath();
        if (_disposed) {
          return null;
        }
        if (vadPath == null) {
          lastFailure = '多语言模型缺少 Silero VAD 权重';
          debugPrint('LocalVoiceInputService: 多语言模型缺少 VAD 权重，尝试下一个模型');
          continue;
        }
      }

      final String? dirPath;
      try {
        dirPath = await _modelStore.installedPath(descriptor);
      } on Object catch (e) {
        debugPrint('LocalVoiceInputService: 解析模型失败 $e');
        _lastError = '模型解析失败：$e';
        return null;
      }
      if (_disposed) {
        return null;
      }
      if (dirPath == null) {
        debugPrint(
          'LocalVoiceInputService: 模型 ${descriptor.modelId}/${descriptor.revision} 未安装',
        );
        continue;
      }

      // 同一目录在同一次解析里只校验一次（云端参数更新与本地旧参数共用模型文件）。
      // 首次拉起走 verifyQuick（仅校验文件存在性与精确字节数），避免每次点麦对
      // 80–160MB 权重重复做全量 SHA-256 拖慢开麦（完整 SHA-256 校验在下载安装与试加载阶段完成）。
      final verifyKey = '${descriptor.modelId}/${descriptor.revision}/$dirPath';
      var verified = verifiedPaths[verifyKey];
      if (verified == null) {
        try {
          verified = await _modelStore.verifyQuick(descriptor);
        } on Object catch (e) {
          debugPrint('LocalVoiceInputService: 解析模型失败 $e');
          _lastError = '模型解析失败：$e';
          return null;
        }
        if (_disposed) {
          return null;
        }
        verifiedPaths[verifyKey] = verified;
      }
      if (!verified) {
        lastFailure = '模型文件校验失败：${descriptor.modelId}/${descriptor.revision}';
        debugPrint(
          'LocalVoiceInputService: 模型 ${descriptor.modelId}/${descriptor.revision} 校验失败',
        );
        continue;
      }

      final key = _engineFingerprint(descriptor);
      if (_engine != null && _engineKey == key) {
        _useResolved(descriptor, dirPath);
        if (isFallback) {
          _fallbackNotice =
              '已回退到「${descriptor.label}」${lastFailure == null ? '' : '：$lastFailure'}';
        }
        return _engine;
      }

      try {
        final config =
            await _buildConfig(descriptor, dirPath, vadPath: vadPath);
        final engine = await _loadEngine(config);
        if (_disposed) {
          _disposeEngineOnce(engine);
          return null;
        }
        final old = _engine;
        _engine = engine;
        _engineKey = key;
        _useResolved(descriptor, dirPath);
        if (old != null && !identical(old, engine)) {
          _retireEngine(old);
        }
        if (isFallback) {
          _fallbackNotice =
              '已回退到「${descriptor.label}」${lastFailure == null ? '' : '：$lastFailure'}';
        }
        return engine;
      } on Object catch (e) {
        lastFailure = '引擎加载失败：$e';
        debugPrint('LocalVoiceInputService: 引擎加载失败（${descriptor.modelId}）$e');
        continue;
      }
    }

    _lastError = lastFailure?.toString() ?? '没有可用的本地语音模型';
    if (lastFailure == null || !_lastError!.startsWith('引擎加载失败')) {
      // 没有安装候选、缺少 VAD 权重、采样率不受支持等情况：用户需要下载/切换可用模型。
      _needsModelDownload = true;
    }
    return null;
  }

  void _disposeEngineOnce(LocalSpeechEngine engine) {
    if (_disposedEngines[engine] ?? false) {
      return;
    }
    _disposedEngines[engine] = true;
    try {
      engine.dispose();
    } on Object catch (_) {}
  }

  void _disposeRetiredEngine(LocalSpeechEngine engine) {
    if (!_retiredEngines.remove(engine)) {
      return;
    }
    _disposeEngineOnce(engine);
  }

  void _retireEngine(LocalSpeechEngine old) {
    _retiredEngines.add(old);
    final tracker = speechEngineSessionTrackerFor(old);
    if (tracker.activeSessions <= 0) {
      _disposeRetiredEngine(old);
      return;
    }
    // 等最后一个使用旧引擎的识别会话结束（free / cancel / feed 异常）再释放。
    tracker.onAllSessionsReleased = () => _disposeRetiredEngine(old);
  }

  /// 用模型配置（`descriptor.params`）组装引擎配置。缺省值 = 识别器默认值。
  Future<VoiceEngineConfig> _buildConfig(
    VoiceModelDescriptor d,
    String dirPath, {
    String? vadPath,
  }) async {
    final rate = d.intParam('sampleRate', kVoiceModelSampleRate);
    if (rate != kVoiceModelSampleRate) {
      throw UnsupportedError(
        '不支持的采样率：$rate（仅支持 $kVoiceModelSampleRate）',
      );
    }
    return VoiceEngineConfig(
      modelDir: dirPath,
      files: await _manifestFileNames(dirPath),
      recognizerFamily: d.recognizerFamily,
      numThreads: d.intParam('numThreads', 2),
      language: d.stringParam('language', ''),
      sampleRate: rate,
      vadModelPath: vadPath,
      vadThreshold: d.doubleParam('vadThreshold', 0.5),
      vadMinSilenceDuration: d.doubleParam('vadMinSilenceDuration', 0.5),
      vadMinSpeechDuration: d.doubleParam('vadMinSpeechDuration', 0.25),
      vadMaxSpeechDuration: d.doubleParam('vadMaxSpeechDuration', 30.0),
    );
  }

  /// 按模型类型加载引擎。
  ///
  /// 生产路径统一通过 [VoiceIsolateSpeechEngine.spawn] 在后台 Isolate 加载权重并
  /// 执行解码，不阻塞 UI 主线程；单测注入 `_engineLoader` 时继续同步走假引擎。
  Future<LocalSpeechEngine> _loadEngine(VoiceEngineConfig config) async {
    final loader = _engineLoader;
    if (loader != null) {
      return loader(config);
    }
    if (config.isSenseVoice) {
      final vadPath = config.vadModelPath;
      if (vadPath == null || vadPath.isEmpty) {
        throw StateError('多语言模型缺少 Silero VAD 权重');
      }
    }
    return VoiceIsolateSpeechEngine.spawn(config);
  }

  /// 解析共享 VAD 权重（多语言模型需要）：没装 / 校验不过 → null。
  Future<String?> resolveVadPath() async {
    return _vadStore.readyPath();
  }

  /// 读模型目录里 manifest.json 的文件名清单（异步 IO，避免阻塞主线程）。
  Future<List<String>> _manifestFileNames(String dirPath) async {
    final manifest = File('$dirPath/manifest.json');
    if (!await manifest.exists()) {
      return const [];
    }
    try {
      final json =
          jsonDecode(await manifest.readAsString()) as Map<String, dynamic>;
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
        recognition: LocalRecognitionController(
          engine: engine,
          ownsEngine: false,
        ),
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
    _disposed = true;
    _idleUnloadTimer?.cancel();
    _idleUnloadTimer = null;
    final current = _engine;
    _engine = null;
    _engineKey = null;
    if (current != null) {
      _retireEngine(current);
    }
    for (final e in _retiredEngines.toList()) {
      final tracker = speechEngineSessionTrackerFor(e);
      if (tracker.activeSessions <= 0) {
        _disposeRetiredEngine(e);
      } else {
        tracker.onAllSessionsReleased = () => _disposeRetiredEngine(e);
      }
    }
    if (_ownsCatalogService) {
      _catalogService?.dispose();
      _catalogService = null;
      _ownsCatalogService = false;
    }
  }

  /// 试加载一个已安装模型（方案 2.2-4：用户选用时先检查兼容性，再试加载）。
  ///
  /// 返回 null = 试加载通过；否则返回失败原因的文案。只读目录，不改任何状态。
  Future<String?> probeModel(
    VoiceModelDescriptor d, {
    LocalSpeechEngine Function(VoiceEngineConfig config)? engineLoader,
  }) async {
    String? path;
    try {
      path = await _modelStore.installedPath(d);
    } on Object catch (e) {
      return '模型路径非法：$e';
    }
    if (path == null) {
      return '未安装';
    }
    return probeModelDirectory(d, path, engineLoader: engineLoader);
  }

  /// 试加载指定目录里的候选模型（下载安装前的可用性验证，修复 06）。
  ///
  /// 返回 null = 通过；否则返回失败原因。只读目录，不改任何安装状态。
  Future<String?> probeModelDirectory(
    VoiceModelDescriptor d,
    String dirPath, {
    LocalSpeechEngine Function(VoiceEngineConfig config)? engineLoader,
  }) async {
    if (!await Directory(dirPath).exists()) {
      return '未安装';
    }
    final rate = d.intParam('sampleRate', kVoiceModelSampleRate);
    if (rate != kVoiceModelSampleRate) {
      return '不支持的采样率：$rate（仅支持 $kVoiceModelSampleRate）';
    }
    if (!await _modelStore.verifyDirectory(dirPath)) {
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
      final config = await _buildConfig(d, dirPath, vadPath: vadPath);
      final loader = engineLoader ?? _engineLoader;
      if (loader != null) {
        final engine = loader(config);
        try {
          // 方案 2.2-4：加载通过后再跑一次短样本自检（合成 0.3s 静音 PCM16），
          // 确认能真正跑一轮解码而不崩。能挡住「文件校验过、但权重/词表坏到推理才炸」的模型。
          return _runShortSelfTest(engine);
        } finally {
          engine.dispose();
        }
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
