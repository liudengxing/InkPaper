// ============================================================================
// WP-13 · 桌面端离线语音速记服务（DesktopSpeechService）
//
// 对外接口：
//   - 枚举：[DesktopSpeechAvailability]（可用 / 平台不支持 / 无麦克风 /
//     权限被拒 / 模型未下载）、[DesktopSpeechState]（idle / preparing /
//     recording / transcribing / completed / error）、[DesktopRecorderIssue]。
//   - 适配器：[DesktopSpeechRecorderAdapter]（采集抽象）、
//     [DesktopSpeechEngineAdapter]（ASR 引擎抽象）、
//     [DesktopSpeechModelResolverAdapter]（模型就绪检查抽象）。
//   - 服务：[DesktopSpeechService]（单例 `instance`，回调 / 适配器注入，
//     纯 Dart 可测；非 Windows 短路，适配器异常一律降级为 error 状态不外抛）。
//
// 边界约定：
//   - 只有本文件直接 import `record`；`sherpa_onnx` 的原生调用收口在既有
//     `lib/services/local_speech_recognizer.dart` / `sense_voice_recognizer.dart`，
//     本文件经既有引擎抽象复用，不直接引用 sherpa 绑定。
//   - 模型目录沿用既有 [VoiceModelStore] / [VoiceModelCatalogService] /
//     [VoiceVadStore] 的落点（`<support>/voice_models/<modelId>/<revision>/`）。
// ============================================================================

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:inkpaper/platform/platform_capabilities.dart';
import 'package:inkpaper/services/local_speech_recognizer.dart';
import 'package:inkpaper/services/local_voice_input_service.dart';
import 'package:inkpaper/services/recording_service.dart';
import 'package:inkpaper/services/voice_engine_worker.dart';
import 'package:inkpaper/services/voice_model_store.dart';
import 'package:inkpaper/services/voice_vad_store.dart';
import 'package:record/record.dart';

/// 录音器侧问题归类。
enum DesktopRecorderIssue {
  /// 麦克风权限被拒绝（系统弹窗 / 系统设置里禁用了麦克风）。
  permissionDenied,

  /// 没有可用的麦克风设备，或采集通道打开失败。
  unavailable,
}

/// 桌面语音输入可用性（由 [DesktopSpeechService.checkAvailability] 解析）。
enum DesktopSpeechAvailability {
  /// 麦克风、权限、模型均就绪，可开始录音。
  available,

  /// 当前平台不是 Windows（桌面端只在 Windows x64 适配 sherpa_onnx）。
  unsupportedPlatform,

  /// 没有可用麦克风设备。
  microphoneUnavailable,

  /// 麦克风权限被拒绝。
  permissionDenied,

  /// 本地离线模型尚未下载或校验未通过。
  modelMissing,
}

/// 语音会话状态机。
enum DesktopSpeechState {
  /// 空闲（未开始 / 已取消 / 已释放）。
  idle,

  /// 正在解析模型、加载引擎权重（未开麦）。
  preparing,

  /// 麦克风已开启，正在采集并实时转写。
  recording,

  /// 已停止采集，正在刷出最后一段识别结果。
  transcribing,

  /// 本次会话已完成，保留最终文本等待插入。
  completed,

  /// 不可用或会话出错（原因见 [DesktopSpeechService.lastError]）。
  error,
}

/// 录音器检查结果（与平台通道解耦的不可变值对象）。
@immutable
class DesktopRecorderCheck {
  const DesktopRecorderCheck({
    required this.available,
    this.issue,
  });

  /// 麦克风是否可用（含权限）。
  final bool available;

  /// 不可用时的归类；可用时为 null。
  final DesktopRecorderIssue? issue;
}

/// 录音器适配器抽象：封装 `record` 的设备枚举 / 权限 / PCM16 流采集。
///
/// 生产实现 [RecordDesktopSpeechRecorderAdapter]；测试侧注入 fake，
/// 不触发真实平台通道。
abstract class DesktopSpeechRecorderAdapter {
  /// 检查麦克风设备与权限。异常由实现内部兜底为 [DesktopRecorderCheck]。
  Future<DesktopRecorderCheck> check();

  /// 启动 PCM16 / 单声道 / 16 kHz 采集流；失败返回 null（原因记
  /// [DesktopSpeechService.lastError]）。
  Future<Stream<Uint8List>?> start();

  /// 停止采集并释放麦克风。
  Future<void> stop();

  /// 释放录音器本身（服务销毁时调用）。
  Future<void> dispose();
}

/// 一条桌面 ASR 识别会话（与 sherpa 流式 / 离线会话解耦）。
abstract class DesktopAsrSession {
  /// 喂入一块 PCM16 单声道 16 kHz 字节。
  void acceptPcm16(Uint8List data);

  /// 当前未定稿的实时文本。
  String get partialText;

  /// 是否到达端点（说完一段）。
  bool get isEndpoint;

  /// 通知输入结束（把尾部静音 flush 出来）。
  void finishInput();

  /// 取走当前定稿文本并复位会话流。
  String takeFinal();

  /// 释放会话级资源。
  void dispose();
}

/// 后台 Isolate 异步识别会话扩展接口（生产路径走非阻塞解码，单测仍可用同步 [DesktopAsrSession]）。
abstract class AsyncDesktopAsrSession implements DesktopAsrSession {
  void attachCallbacks({
    required void Function(String text, bool isFinal) onResult,
    required void Function(Object error) onError,
  });

  Future<String> finishAndTakeFinal();
}

/// ASR 引擎适配器抽象：加载本地离线模型并按需开出识别会话。
abstract class DesktopSpeechEngineAdapter {
  /// 加载模型并就绪；模型缺失 / 加载失败返回 null，异常向上抛由服务层降级。
  Future<DesktopAsrSession?> prepare();

  /// 释放引擎（模型卸载）。
  Future<void> dispose();
}

/// 模型就绪检查适配器抽象：只查目录与校验，不加载 ONNX 权重。
abstract class DesktopSpeechModelResolverAdapter {
  /// 是否存在已安装且快速校验通过的模型（含多语言模型所需共享 VAD 权重）。
  Future<bool> hasReadyModel();

  /// 释放适配器持有的只读句柄（默认空实现）。
  Future<void> dispose() async {}
}

// ── 生产适配器 ──────────────────────────────────────────────────────────────

/// `record` 6.2.1 录音器适配器。
///
/// 仅本类直接引用 `record`；服务层与测试侧不依赖该插件。
class RecordDesktopSpeechRecorderAdapter
    implements DesktopSpeechRecorderAdapter {
  RecordDesktopSpeechRecorderAdapter({
    AudioRecorder? recorder,
    this.sampleRate = 16000,
  }) : _recorder = recorder ?? AudioRecorder();

  final AudioRecorder _recorder;

  /// 采集采样率（与模型配置 `params.sampleRate` 对齐，默认 16 kHz）。
  final int sampleRate;

  @override
  Future<DesktopRecorderCheck> check() async {
    try {
      final devices = await _recorder.listInputDevices();
      if (devices.isEmpty) {
        return const DesktopRecorderCheck(
          available: false,
          issue: DesktopRecorderIssue.unavailable,
        );
      }
      final granted = await _recorder.hasPermission();
      if (!granted) {
        return const DesktopRecorderCheck(
          available: false,
          issue: DesktopRecorderIssue.permissionDenied,
        );
      }
      return const DesktopRecorderCheck(available: true);
    } on Object {
      return const DesktopRecorderCheck(
        available: false,
        issue: DesktopRecorderIssue.unavailable,
      );
    }
  }

  @override
  Future<Stream<Uint8List>?> start() async {
    try {
      if (!await _recorder.hasPermission()) {
        return null;
      }
      // 上次异常收尾可能留下录音器仍在录制，先清掉避免 "already recording"。
      try {
        if (await _recorder.isRecording()) {
          await _recorder.stop();
        }
      } on Object {
        // 忽略残留状态清理失败。
      }
      return await _recorder.startStream(
        RecordConfig(
          encoder: AudioEncoder.pcm16bits,
          sampleRate: sampleRate,
          numChannels: 1,
        ),
      );
    } on Object {
      return null;
    }
  }

  @override
  Future<void> stop() async {
    try {
      final recording = await _recorder.isRecording().timeout(
            const Duration(seconds: 2),
            onTimeout: () => true,
          );
      if (recording) {
        await _recorder.stop().timeout(const Duration(seconds: 3));
      }
    } on Object {
      // 停止失败不阻塞收尾流程。
    }
  }

  @override
  Future<void> dispose() async {
    try {
      await _recorder.dispose();
    } on Object {
      // 释放失败忽略。
    }
  }
}

/// 既有 `LocalVoiceInputService` 引擎适配器：复用主干的模型解析 / 回退 /
/// VAD 检查与 sherpa 引擎装配，桌面端只挂一层会话包装。
class LocalVoiceDesktopSpeechEngineAdapter
    implements DesktopSpeechEngineAdapter {
  LocalVoiceDesktopSpeechEngineAdapter({
    LocalVoiceInputService? service,
    VoiceModelStore? modelStore,
    VoiceVadStore? vadStore,
  }) : _service = service ??
            LocalVoiceInputService(
              modelStore: modelStore,
              vadStore: vadStore,
            );

  final LocalVoiceInputService _service;

  @override
  Future<DesktopAsrSession?> prepare() async {
    final engine = await _service.ensureEngine();
    if (engine == null) {
      return null;
    }
    if (engine is VoiceIsolateSpeechEngine) {
      return _IsolateDesktopAsrSession(engine);
    }
    return _LocalAsrSessionAdapter(engine, engine.beginSession());
  }

  @override
  Future<void> dispose() async {
    _service.dispose();
  }
}

/// 把后台 Isolate [VoiceIsolateSpeechEngine] 适配到 [AsyncDesktopAsrSession]。
class _IsolateDesktopAsrSession implements AsyncDesktopAsrSession {
  _IsolateDesktopAsrSession(this._engine) {
    speechEngineSessionStarted(_engine);
  }

  final VoiceIsolateSpeechEngine _engine;
  VoiceIsolateSession? _session;
  void Function(String text, bool isFinal)? _onResult;
  void Function(Object error)? _onError;
  bool _disposed = false;

  VoiceIsolateSession _ensureSession() {
    return _session ??= _engine.beginAsyncSession(
      onResult: (text, isFinal) => _onResult?.call(text, isFinal),
      onError: (error) => _onError?.call(error),
    );
  }

  @override
  void attachCallbacks({
    required void Function(String text, bool isFinal) onResult,
    required void Function(Object error) onError,
  }) {
    _onResult = onResult;
    _onError = onError;
    if (!_disposed) {
      _ensureSession();
    }
  }

  @override
  void acceptPcm16(Uint8List data) {
    if (_disposed) {
      return;
    }
    _ensureSession().feed(data);
  }

  @override
  String get partialText => '';

  @override
  bool get isEndpoint => false;

  @override
  void finishInput() {}

  @override
  String takeFinal() => '';

  @override
  Future<String> finishAndTakeFinal() async {
    final s = _session;
    if (s == null || _disposed) {
      return '';
    }
    return s.finish();
  }

  @override
  void dispose() {
    if (_disposed) {
      return;
    }
    _disposed = true;
    _onResult = null;
    _onError = null;
    try {
      _session?.cancel();
      _session = null;
    } finally {
      speechEngineSessionReleased(_engine);
    }
  }
}

/// 把既有 [LocalSpeechEngineSession] 适配到 [DesktopAsrSession]。
class _LocalAsrSessionAdapter implements DesktopAsrSession {
  _LocalAsrSessionAdapter(this._engine, this._session) {
    speechEngineSessionStarted(_engine);
  }

  final LocalSpeechEngine _engine;
  final LocalSpeechEngineSession _session;
  bool _disposed = false;

  @override
  void acceptPcm16(Uint8List data) => _session.acceptPcm16(data);

  @override
  String get partialText => _session.text;

  @override
  bool get isEndpoint => _session.isEndpoint;

  @override
  void finishInput() => _session.inputFinished();

  @override
  String takeFinal() => _session.takeFinalAndReset();

  @override
  void dispose() {
    if (_disposed) {
      return;
    }
    _disposed = true;
    try {
      _session.free();
    } finally {
      speechEngineSessionReleased(_engine);
    }
  }
}

/// 既有 `VoiceModelStore` / `VoiceVadStore` 模型就绪检查适配器。
///
/// 只做目录存在性 + manifest 快速校验，不加载权重；与
/// `LocalVoiceInputService._resolveModel` 同口径：首选默认模型，回退清单内
/// 任一已安装模型；SenseVoice 家族还要求共享 VAD 权重就绪。
class VoiceModelStoreDesktopResolverAdapter
    implements DesktopSpeechModelResolverAdapter {
  VoiceModelStoreDesktopResolverAdapter({
    VoiceModelStore? store,
    VoiceVadStore? vadStore,
  })  : _store = store ?? VoiceModelStore(),
        _vadStore = vadStore ?? VoiceVadStore();

  final VoiceModelStore _store;
  final VoiceVadStore _vadStore;

  @override
  Future<bool> hasReadyModel() async {
    final preferred = VoiceModelCatalog.defaultModel;
    if (preferred != null && await _isReady(preferred)) {
      return true;
    }
    for (final descriptor in VoiceModelCatalog.models) {
      if (await _isReady(descriptor)) {
        return true;
      }
    }
    try {
      final installed = await _store.installedModels();
      for (final descriptor in installed) {
        if (await _isReady(descriptor)) {
          return true;
        }
      }
    } on Object {
      return false;
    }
    return false;
  }

  @override
  Future<void> dispose() async {}

  Future<bool> _isReady(VoiceModelDescriptor descriptor) async {
    try {
      final path = await _store.installedPath(descriptor);
      if (path == null || !await _store.verifyQuick(descriptor)) {
        return false;
      }
      if (descriptor.recognizerFamily == 'sense-voice') {
        final vadPath = await _vadStore.readyPath();
        if (vadPath == null) {
          return false;
        }
      }
      return true;
    } on Object {
      return false;
    }
  }
}

// ── 服务主体 ────────────────────────────────────────────────────────────────

/// 桌面端离线语音速记服务：采集 → 本地 ASR → 定稿文本，供编辑区浮条接线。
///
/// - 单例 [instance] 供主控装配；构造也可注入 fake 适配器做纯 Dart 单测。
/// - 非 Windows 环境所有方法短路为 [DesktopSpeechAvailability.unsupportedPlatform]，
///   不触碰适配器与平台通道。
/// - 适配器 / 引擎 / 采集流上的异常一律捕获转 error 状态并记 [lastError]，
///   不向外抛出未捕获异常。
class DesktopSpeechService {
  DesktopSpeechService({
    DesktopSpeechRecorderAdapter? recorder,
    DesktopSpeechEngineAdapter? engine,
    DesktopSpeechModelResolverAdapter? modelResolver,
    bool? isWindows,
    this.sampleRate = 16000,
  })  : _recorder = recorder ?? RecordDesktopSpeechRecorderAdapter(),
        _engineAdapter = engine,
        _modelResolver =
            modelResolver ?? VoiceModelStoreDesktopResolverAdapter(),
        _platformEnabled = isWindows ?? PlatformCapabilities.isWindows;

  /// 全局单例：主控在壳层 / 编辑器装配时使用。
  static final DesktopSpeechService instance = DesktopSpeechService();

  final DesktopSpeechRecorderAdapter _recorder;
  DesktopSpeechEngineAdapter? _engineAdapter;
  final DesktopSpeechModelResolverAdapter _modelResolver;
  final bool _platformEnabled;

  /// 采集采样率（对齐模型配置，默认 16 kHz）。
  final int sampleRate;

  DesktopSpeechState _state = DesktopSpeechState.idle;
  DesktopSpeechAvailability _availability =
      DesktopSpeechAvailability.unsupportedPlatform;
  String? _lastError;
  String _partialText = '';
  String _finalText = '';
  final Stopwatch _clock = Stopwatch();

  final StreamController<String> _partialController =
      StreamController<String>.broadcast(sync: true);
  final StreamController<String> _finalController =
      StreamController<String>.broadcast(sync: true);
  final StreamController<double> _levelController =
      StreamController<double>.broadcast(sync: true);

  final List<VoidCallback> _listeners = <VoidCallback>[];
  // ignore: cancel_subscriptions
  StreamSubscription<Uint8List>? _audioSub;
  DesktopAsrSession? _asrSession;
  bool _initialized = false;
  int _sessionGeneration = 0;
  Future<void>? _pendingAbort;
  Future<void> _opTail = Future<void>.value();

  Future<T> _runSerialized<T>(Future<T> Function() action) {
    final completer = Completer<T>();
    _opTail = _opTail.then((_) async {
      try {
        completer.complete(await action());
      } on Object catch (e, st) {
        completer.completeError(e, st);
      }
    });
    return completer.future;
  }

  /// 模型不可用时，引导用户去「设置 → 语音输入 → 语音模型」下载的回调。
  /// 由主控装配时注入；空实现表示无跳转入口。
  VoidCallback? onRequestOpenModelSettings;

  // ── 状态 getter ──────────────────────────────────────────────────────────

  /// 当前会话状态。
  DesktopSpeechState get state => _state;

  /// 最近一次解析出的可用性。
  DesktopSpeechAvailability get availability => _availability;

  /// 最近一次失败原因（成功后清空）。
  String? get lastError => _lastError;

  /// 当前未定稿预览文本（实时 partial）。
  String get partialText => _partialText;

  /// 已确认定稿文本（各段拼接）。
  String get finalText => _finalText;

  /// 本次会话已采集时长。
  Duration get elapsed => Duration(milliseconds: _clock.elapsedMilliseconds);

  /// 当前环境是否具备桌面语音能力（非 Windows 恒为 false）。
  bool get isPlatformEnabled => _platformEnabled;

  /// 实时 partial 文本流（替换式预览）。
  Stream<String> get partialStream => _partialController.stream;

  /// 定稿文本流（每次新增一段后推送最新全文）。
  Stream<String> get finalStream => _finalController.stream;

  /// 音频电平流（0~1，由 PCM16 帧 RMS 计算）。
  Stream<double> get levelStream => _levelController.stream;

  /// 宿主是否已有可插入的定稿文本。
  bool get hasFinalText => _finalText.trim().isNotEmpty;

  // ── 监听 ─────────────────────────────────────────────────────────────────

  void addListener(VoidCallback listener) => _listeners.add(listener);

  void removeListener(VoidCallback listener) => _listeners.remove(listener);

  void _notifyListeners() {
    for (final listener in List<VoidCallback>.of(_listeners)) {
      try {
        listener();
      } on Object {
        // 监听回调异常不影响服务状态流转。
      }
    }
  }

  // ── 生命周期 ─────────────────────────────────────────────────────────────

  /// 初始化：非 Windows 短路；重复调用幂等。
  Future<void> ensureInitialized() async {
    if (!_platformEnabled || _initialized) {
      return;
    }
    _initialized = true;
    await checkAvailability();
  }

  /// 解析当前环境可用性：平台 → 麦克风 / 权限 → 模型。
  ///
  /// 任一环节异常都被捕获，落到明确的可用性枚举并记 [lastError]，不外抛。
  Future<DesktopSpeechAvailability> checkAvailability() async {
    if (!_platformEnabled) {
      _availability = DesktopSpeechAvailability.unsupportedPlatform;
      _notifyListeners();
      return _availability;
    }

    DesktopRecorderCheck recorderCheck;
    try {
      recorderCheck = await _recorder.check();
    } on Object catch (e) {
      _lastError = '麦克风检查失败：$e';
      _availability = DesktopSpeechAvailability.microphoneUnavailable;
      _notifyListeners();
      return _availability;
    }
    if (!recorderCheck.available) {
      _availability =
          recorderCheck.issue == DesktopRecorderIssue.permissionDenied
              ? DesktopSpeechAvailability.permissionDenied
              : DesktopSpeechAvailability.microphoneUnavailable;
      _notifyListeners();
      return _availability;
    }

    try {
      final ready = await _modelResolver.hasReadyModel();
      if (!ready) {
        _availability = DesktopSpeechAvailability.modelMissing;
        _notifyListeners();
        return _availability;
      }
    } on Object catch (e) {
      _lastError = '模型检查失败：$e';
      _availability = DesktopSpeechAvailability.modelMissing;
      _notifyListeners();
      return _availability;
    }

    _lastError = null;
    _availability = DesktopSpeechAvailability.available;
    _notifyListeners();
    return _availability;
  }

  /// 开始录音转写。返回实际可用性；非 available 时不进入录音态。
  Future<DesktopSpeechAvailability> start() async {
    if (!_platformEnabled) {
      _availability = DesktopSpeechAvailability.unsupportedPlatform;
      _setState(DesktopSpeechState.idle);
      return _availability;
    }
    if (_state == DesktopSpeechState.recording ||
        _state == DesktopSpeechState.preparing) {
      return _availability;
    }

    final gen = ++_sessionGeneration;
    _setState(DesktopSpeechState.preparing);

    return _runSerialized<DesktopSpeechAvailability>(() async {
      if (gen != _sessionGeneration) {
        return _availability;
      }
      final pendingAbort = _pendingAbort;
      if (pendingAbort != null) {
        await pendingAbort;
        if (gen != _sessionGeneration) {
          return _availability;
        }
      }

      final availability = await checkAvailability();
      if (gen != _sessionGeneration) {
        return _availability;
      }
      if (availability != DesktopSpeechAvailability.available) {
        return _fail(
          '当前环境不可用：${availability.name}',
          availability,
          expectedGeneration: gen,
        );
      }

      _partialText = '';
      _finalText = '';

      DesktopAsrSession? session;
      try {
        _engineAdapter ??= LocalVoiceDesktopSpeechEngineAdapter();
        session = await _engineAdapter!.prepare();
      } on Object catch (e) {
        if (gen != _sessionGeneration) {
          return _availability;
        }
        return _fail(
          'ASR 引擎加载失败：$e',
          DesktopSpeechAvailability.modelMissing,
          expectedGeneration: gen,
        );
      }
      if (gen != _sessionGeneration) {
        session?.dispose();
        return _availability;
      }
      if (session == null) {
        return _fail(
          '未检测到已安装的语音模型',
          DesktopSpeechAvailability.modelMissing,
          expectedGeneration: gen,
        );
      }

      Stream<Uint8List>? stream;
      try {
        stream = await _recorder.start();
      } on Object catch (e) {
        session.dispose();
        if (gen != _sessionGeneration) {
          return _availability;
        }
        return _fail(
          '麦克风启动失败：$e',
          DesktopSpeechAvailability.microphoneUnavailable,
          expectedGeneration: gen,
        );
      }
      if (gen != _sessionGeneration) {
        session.dispose();
        if (stream != null) {
          try {
            await stream
                .listen(null)
                .cancel()
                .timeout(const Duration(seconds: 2));
          } on Object {
            // 忽略过期采集流释放异常。
          }
          await _recorder.stop();
        }
        return _availability;
      }
      if (stream == null) {
        session.dispose();
        return _fail(
          '麦克风不可用或权限被拒绝',
          DesktopSpeechAvailability.microphoneUnavailable,
          expectedGeneration: gen,
        );
      }

      _asrSession = session;
      if (session is AsyncDesktopAsrSession) {
        session.attachCallbacks(
          onResult: (text, isFinal) {
            if (gen != _sessionGeneration ||
                (_state != DesktopSpeechState.recording &&
                    _state != DesktopSpeechState.transcribing)) {
              return;
            }
            if (isFinal) {
              if (text.trim().isNotEmpty) {
                _finalText = _appendSegment(_finalText, text);
                if (!_finalController.isClosed) {
                  _finalController.add(_finalText);
                }
              }
              _partialText = '';
              _notifyListeners();
            } else if (text != _partialText) {
              _partialText = text;
              if (!_partialController.isClosed) {
                _partialController.add(_partialText);
              }
              _notifyListeners();
            }
          },
          onError: (error) {
            if (gen != _sessionGeneration) {
              return;
            }
            _fail(
              '识别失败：$error',
              DesktopSpeechAvailability.modelMissing,
              expectedGeneration: gen,
            );
          },
        );
      }
      _clock
        ..reset()
        ..start();
      _setState(DesktopSpeechState.recording);

      _audioSub = stream.listen(
        (chunk) => _onAudioChunk(chunk, gen),
        onError: (Object e) {
          if (gen != _sessionGeneration) {
            return;
          }
          _fail(
            '音频采集失败：$e',
            DesktopSpeechAvailability.microphoneUnavailable,
            expectedGeneration: gen,
          );
        },
        onDone: () {
          if (gen != _sessionGeneration ||
              _state != DesktopSpeechState.recording) {
            return;
          }
          _fail(
            '音频采集流意外结束',
            DesktopSpeechAvailability.microphoneUnavailable,
            expectedGeneration: gen,
          );
        },
      );
      return DesktopSpeechAvailability.available;
    });
  }

  /// 停止采集并收尾：刷出最后一段，返回定稿全文。
  Future<String> stop() async {
    if (_state != DesktopSpeechState.recording &&
        _state != DesktopSpeechState.transcribing) {
      return _finalText;
    }
    final gen = ++_sessionGeneration;
    _setState(DesktopSpeechState.transcribing);

    return _runSerialized<String>(() async {
      final session = _asrSession;
      _asrSession = null;
      await _stopRecorder();
      try {
        final String tail;
        if (session is AsyncDesktopAsrSession) {
          tail = await session
              .finishAndTakeFinal()
              .timeout(const Duration(seconds: 10), onTimeout: () => '');
        } else {
          session?.finishInput();
          tail = session?.takeFinal() ?? '';
        }
        if (tail.trim().isNotEmpty) {
          _finalText = _appendSegment(_finalText, tail);
        }
      } on Object catch (e) {
        _lastError = '收尾识别失败：$e';
      }
      session?.dispose();

      _clock.stop();
      _partialText = '';
      if (gen == _sessionGeneration) {
        _setState(DesktopSpeechState.completed);
        if (!_finalController.isClosed) {
          _finalController.add(_finalText);
        }
        _notifyListeners();
      }
      return _finalText;
    });
  }

  /// 取消本次会话：丢弃全部文本，释放麦克风，回到 idle。
  Future<void> cancel() async {
    final gen = ++_sessionGeneration;
    _finalText = '';
    _partialText = '';
    _setState(DesktopSpeechState.idle);

    await _runSerialized<void>(() async {
      final pendingAbort = _pendingAbort;
      if (pendingAbort != null) {
        await pendingAbort;
      }
      await _abort();
      if (gen == _sessionGeneration) {
        _finalText = '';
        _partialText = '';
        _setState(DesktopSpeechState.idle);
        _notifyListeners();
      }
    });
  }

  /// 引导用户前往模型设置（仅在模型缺失时有意义；回调由主控注入）。
  void openModelSettings() => onRequestOpenModelSettings?.call();

  /// 释放服务：停止采集、关闭流、释放引擎与录音器。
  Future<void> dispose() async {
    _sessionGeneration++;
    await _runSerialized<void>(() async {
      final pendingAbort = _pendingAbort;
      if (pendingAbort != null) {
        await pendingAbort;
      }
      await _abort();
      await _engineAdapter?.dispose();
      _engineAdapter = null;
      await _modelResolver.dispose();
      await _recorder.dispose();
      await _partialController.close();
      await _finalController.close();
      await _levelController.close();
      _listeners.clear();
    });
  }

  // ── 内部 ────────────────────────────────────────────────────────────────

  void _onAudioChunk(Uint8List data, int generation) {
    if (generation != _sessionGeneration ||
        _state != DesktopSpeechState.recording) {
      return;
    }
    final session = _asrSession;
    if (session == null || data.isEmpty) {
      return;
    }
    try {
      session.acceptPcm16(data);
      final level = RecordingService.computeSoundLevel(data);
      if (!_levelController.isClosed) {
        _levelController.add(level);
      }
      if (session is AsyncDesktopAsrSession) {
        return;
      }

      final partial = session.partialText;
      if (partial != _partialText) {
        _partialText = partial;
        if (!_partialController.isClosed) {
          _partialController.add(_partialText);
        }
        _notifyListeners();
      }

      if (session.isEndpoint) {
        final segment = session.takeFinal();
        if (segment.trim().isNotEmpty) {
          _finalText = _appendSegment(_finalText, segment);
          if (!_finalController.isClosed) {
            _finalController.add(_finalText);
          }
        }
        _partialText = '';
        _notifyListeners();
      }
    } on Object catch (e) {
      _fail(
        '识别失败：$e',
        DesktopSpeechAvailability.modelMissing,
        expectedGeneration: generation,
      );
    }
  }

  Future<void> _stopRecorder() async {
    final sub = _audioSub;
    _audioSub = null;
    if (sub != null) {
      try {
        await sub.cancel().timeout(const Duration(seconds: 2));
      } on Object {
        // 订阅取消超时忽略。
      }
    }
    await _recorder.stop();
  }

  /// 分段文本直接拼接（与 `VoiceInputController` 口径一致：中文不插空格，
  /// 英文单词间空格由模型输出自带）。
  String _appendSegment(String existing, String segment) => existing + segment;

  DesktopSpeechAvailability _fail(
    String message,
    DesktopSpeechAvailability availability, {
    int? expectedGeneration,
  }) {
    if (expectedGeneration != null &&
        expectedGeneration != _sessionGeneration) {
      return _availability;
    }
    _sessionGeneration++;
    _lastError = message;
    _availability = availability;
    _setState(DesktopSpeechState.error);
    _scheduleAbort();
    _notifyListeners();
    return availability;
  }

  void _scheduleAbort() {
    final previous = _pendingAbort;
    late final Future<void> current;
    current = (previous ?? Future<void>.value())
        .then((_) => _abort(), onError: (_) => _abort())
        .whenComplete(() {
      if (identical(_pendingAbort, current)) {
        _pendingAbort = null;
      }
    });
    _pendingAbort = current;
    unawaited(current);
  }

  /// 失败 / 收尾时释放采集通道与会话资源（不改动定稿文本之外的状态）。
  Future<void> _abort() async {
    final session = _asrSession;
    _asrSession = null;
    await _stopRecorder();
    session?.dispose();
    _clock.stop();
  }

  void _setState(DesktopSpeechState state) {
    _state = state;
  }
}
