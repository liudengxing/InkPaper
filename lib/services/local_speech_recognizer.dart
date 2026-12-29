import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:inkpaper/services/voice_engine_worker.dart';
import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;

/// 本地识别引擎的抽象：把 PCM16 音频喂进来，产出文字。
///
/// 真实实现是 sherpa_onnx 的 [sherpa.OnlineRecognizer]（流式 zipformer）。
/// 抽出来是为了让「会话状态机 / 文本分段」逻辑能在没有原生库的测试里跑。
abstract class LocalSpeechEngine {
  /// 新建一条识别流（每段会话一条）。
  LocalSpeechEngineSession beginSession();

  /// 释放引擎（模型卸载）。
  void dispose();
}

/// 一条流式识别会话。
abstract class LocalSpeechEngineSession {
  /// 喂入 PCM16 单声道 16 kHz 的字节块。
  void acceptPcm16(Uint8List data);

  /// 当前已解码到的文字（未定稿的实时文本）。
  String get text;

  /// 是否到达了端点（说完一句）。
  bool get isEndpoint;

  /// 通知输入结束（流式模型 inputFinished）。
  void inputFinished();

  /// 取当前文字并 reset 流，开始下一段。
  String takeFinalAndReset();

  void free();
}

/// 引擎活跃会话计数：LocalVoiceInputService 轮换旧引擎时据此在最后一个
/// 使用它的会话结束后及时释放（修复 09），无需改动各引擎实现类型。
class SpeechEngineSessionTracker {
  int activeSessions = 0;
  void Function()? onAllSessionsReleased;

  void sessionStarted() {
    activeSessions++;
  }

  void sessionReleased() {
    if (activeSessions > 0) {
      activeSessions--;
    }
    if (activeSessions == 0) {
      final cb = onAllSessionsReleased;
      onAllSessionsReleased = null;
      if (cb != null) {
        try {
          cb();
        } on Object catch (_) {}
      }
    }
  }
}

final Expando<SpeechEngineSessionTracker> _speechEngineSessionTrackers =
    Expando<SpeechEngineSessionTracker>('speechEngineSessionTracker');

SpeechEngineSessionTracker speechEngineSessionTrackerFor(
  LocalSpeechEngine engine,
) =>
    _speechEngineSessionTrackers[engine] ??= SpeechEngineSessionTracker();

void speechEngineSessionStarted(LocalSpeechEngine engine) {
  speechEngineSessionTrackerFor(engine).sessionStarted();
}

void speechEngineSessionReleased(LocalSpeechEngine engine) {
  _speechEngineSessionTrackers[engine]?.sessionReleased();
}

/// sherpa_onnx 的 [sherpa.OnlineRecognizer] 引擎实现。
class SherpaOnlineSpeechEngine implements LocalSpeechEngine {
  SherpaOnlineSpeechEngine._(this._recognizer, this._sampleRate);

  final sherpa.OnlineRecognizer _recognizer;

  /// 输入音频采样率（来自模型配置 `params.sampleRate`，默认 16000）。
  final int _sampleRate;

  /// 用模型目录构造。
  ///
  /// [modelDir] 内需有：
  /// - `encoder-chunk-32-left-128.fp16.onnx`
  /// - `decoder-chunk-32-left-128.onnx`
  /// - `joiner-chunk-32-left-128.fp16.onnx`
  /// - `tokens.txt`
  ///
  /// 文件名为 Xiaomi Zipformer Small 35M 官方包（chunk-32-left-128）原始名字。
  static SherpaOnlineSpeechEngine load({
    required String modelDir,
    int numThreads = 2,
    int sampleRate = 16000,
  }) {
    sherpa.initBindings();
    final recognizer = sherpa.OnlineRecognizer(
      sherpa.OnlineRecognizerConfig(
        model: sherpa.OnlineModelConfig(
          transducer: sherpa.OnlineTransducerModelConfig(
            encoder: '$modelDir/encoder-chunk-32-left-128.fp16.onnx',
            decoder: '$modelDir/decoder-chunk-32-left-128.onnx',
            joiner: '$modelDir/joiner-chunk-32-left-128.fp16.onnx',
          ),
          tokens: '$modelDir/tokens.txt',
          numThreads: numThreads,
          debug: false,
        ),
      ),
    );
    return SherpaOnlineSpeechEngine._(recognizer, sampleRate);
  }

  /// 用模型目录 + manifest 的文件名清单构造（可选模型：文件名与内置不同）。
  ///
  /// [files] 里按内容约定：含 `encoder` 的 → encoder、含 `decoder` 的 →
  /// decoder、含 `joiner` 的 → joiner、`tokens.txt` → tokens。
  static SherpaOnlineSpeechEngine loadWithFiles({
    required String modelDir,
    required List<String> files,
    int numThreads = 2,
    int sampleRate = 16000,
  }) {
    String pick(String keyword) {
      for (final f in files) {
        if (f.toLowerCase().contains(keyword)) {
          return '$modelDir/$f';
        }
      }
      throw StateError('模型 manifest 缺文件: $keyword');
    }

    final tokens = files.firstWhere(
      (f) =>
          f.toLowerCase() == 'tokens.txt' ||
          f.toLowerCase().endsWith('tokens.txt'),
      orElse: () => throw StateError('模型 manifest 缺 tokens.txt'),
    );
    sherpa.initBindings();
    final recognizer = sherpa.OnlineRecognizer(
      sherpa.OnlineRecognizerConfig(
        model: sherpa.OnlineModelConfig(
          transducer: sherpa.OnlineTransducerModelConfig(
            encoder: pick('encoder'),
            decoder: pick('decoder'),
            joiner: pick('joiner'),
          ),
          tokens: '$modelDir/$tokens',
          numThreads: numThreads,
          debug: false,
        ),
      ),
    );
    return SherpaOnlineSpeechEngine._(recognizer, sampleRate);
  }

  @override
  LocalSpeechEngineSession beginSession() =>
      _SherpaOnlineSpeechEngineSession(_recognizer, _sampleRate);

  @override
  void dispose() {
    _recognizer.free();
  }
}

class _SherpaOnlineSpeechEngineSession implements LocalSpeechEngineSession {
  _SherpaOnlineSpeechEngineSession(this._recognizer, this._sampleRate)
      : _stream = _recognizer.createStream();

  final sherpa.OnlineRecognizer _recognizer;
  final sherpa.OnlineStream _stream;
  final int _sampleRate;

  @override
  String get text => _recognizer.getResult(_stream).text;

  @override
  bool get isEndpoint => _recognizer.isEndpoint(_stream);

  @override
  void acceptPcm16(Uint8List data) {
    _stream.acceptWaveform(
      samples: pcm16ToFloat32(data),
      sampleRate: _sampleRate,
    );
    _drain();
  }

  @override
  void inputFinished() {
    // §7.1 对测发现：流式 transducer 在「音频戛然而止」时会丢最后一个词
    // （例如「三点半」→「三点」、「办公室」→「办公」）。补 0.5 秒尾部静音
    // 把最后一段 flush 出来，可把中文 CER 从 9.2% 降到 4.3%（见 tool/asr_bench）。
    // 真实录音里用户停口通常有自然静音，但停止瞬间仍可能截断，这里统一补齐。
    final padSamples = (_sampleRate * 0.5).round(); // 0.5s
    _stream.acceptWaveform(
      samples: Float32List(padSamples),
      sampleRate: _sampleRate,
    );
    _drain();
    _stream.inputFinished();
    _drain();
  }

  void _drain() {
    while (_recognizer.isReady(_stream)) {
      _recognizer.decode(_stream);
    }
  }

  @override
  String takeFinalAndReset() {
    final t = text;
    _recognizer.reset(_stream);
    return t;
  }

  @override
  void free() {
    _stream.free();
  }
}

/// PCM16 小端字节 → Float32（归一化到 -1..1，与 sherpa-onnx 要求一致）。
Float32List pcm16ToFloat32(Uint8List data) {
  final n = data.length ~/ 2;
  final out = Float32List(n);
  for (var i = 0; i < n; i++) {
    final lo = data[i * 2];
    final hi = data[i * 2 + 1];
    var s = lo | (hi << 8);
    if (s >= 0x8000) {
      s -= 0x10000;
    }
    out[i] = s / 32768.0;
  }
  return out;
}

/// 本地识别事件（方案 4.2）。
///
/// - `partial` 替换本段预览
/// - `final` 确认本段
/// - 端点只结束一段，不触发保存
@immutable
class LocalRecognitionEvent {
  const LocalRecognitionEvent({
    required this.sessionId,
    required this.segmentId,
    required this.revision,
    required this.text,
    required this.isFinal,
  });

  final String sessionId;
  final int segmentId;
  final int revision;
  final String text;

  /// true = 本段已确认（final）；false = 本段实时预览（partial）。
  final bool isFinal;
}

/// 本地识别驱动：绑定一个 PCM16 音频块流，逐段产出识别事件。
class LocalRecognitionController {
  LocalRecognitionController({
    required LocalSpeechEngine engine,
    bool ownsEngine = true,
  })  : _engine = engine,
        _ownsEngine = ownsEngine;

  final LocalSpeechEngine _engine;
  final bool _ownsEngine;
  LocalSpeechEngineSession? _session;
  VoiceIsolateSession? _asyncSession;
  bool _sessionTracked = false;

  String? _sessionId;
  int _segmentId = 0;
  int _revision = 0;

  final StreamController<LocalRecognitionEvent> _events =
      StreamController<LocalRecognitionEvent>.broadcast(sync: true);

  /// 识别事件流。
  Stream<LocalRecognitionEvent> get events => _events.stream;

  bool get isActive => _session != null || _asyncSession != null;

  /// 开始收听指定 sessionId 的音频块（调用方负责订阅并转发）。
  void begin(String sessionId) {
    _releaseSession();
    _sessionId = sessionId;
    _segmentId = 0;
    _revision = 0;
    final engine = _engine;
    if (engine is VoiceIsolateSpeechEngine) {
      _asyncSession = engine.beginAsyncSession(
        onResult: (text, isFinal) {
          if (_sessionId != sessionId || _events.isClosed || text.isEmpty) {
            return;
          }
          _events.add(
            LocalRecognitionEvent(
              sessionId: sessionId,
              segmentId: _segmentId,
              revision: ++_revision,
              text: text,
              isFinal: isFinal,
            ),
          );
          if (isFinal) {
            _segmentId++;
          }
        },
        onError: (error) {
          debugPrint('LocalRecognitionController: 后台识别失败 $error');
          if (_sessionId == sessionId) {
            _releaseSession();
            _sessionId = null;
          }
        },
      );
      _sessionTracked = true;
      speechEngineSessionStarted(_engine);
      return;
    }
    _session = engine.beginSession();
    _sessionTracked = true;
    speechEngineSessionStarted(_engine);
  }

  /// 释放当前识别会话（不产出事件，幂等）。
  void cancel() {
    _releaseSession();
    _sessionId = null;
    _segmentId = 0;
    _revision = 0;
  }

  void _releaseSession() {
    final s = _session;
    final asyncSession = _asyncSession;
    _session = null;
    _asyncSession = null;
    if (s == null && asyncSession == null) {
      return;
    }
    try {
      s?.free();
      asyncSession?.cancel();
    } on Object catch (e) {
      debugPrint('LocalRecognitionController: 释放识别会话失败 $e');
    } finally {
      if (_sessionTracked) {
        _sessionTracked = false;
        speechEngineSessionReleased(_engine);
      }
    }
  }

  /// 喂一块 PCM16。
  void feed(Uint8List pcm16) {
    final asyncSession = _asyncSession;
    if (asyncSession != null) {
      asyncSession.feed(pcm16);
      return;
    }
    final session = _session;
    if (session == null) {
      return;
    }
    try {
      session.acceptPcm16(pcm16);
      _emitPartial();

      if (session.isEndpoint) {
        _finalizeSegment();
      }
    } on Object {
      // 推理/事件回调异常：立即释放原生识别流，不能把会话留到下次 begin。
      _releaseSession();
      _sessionId = null;
      rethrow;
    }
  }

  /// 异步停止并收尾：兼容后台 Isolate 引擎（等待尾部静音 flush 产出末段文字）与同步假引擎。
  Future<void> endAsync() async {
    final asyncSession = _asyncSession;
    if (asyncSession != null) {
      final sessionId = _sessionId ?? '';
      try {
        final text = await asyncSession.finish();
        if (text.isNotEmpty && !_events.isClosed) {
          _events.add(
            LocalRecognitionEvent(
              sessionId: sessionId,
              segmentId: _segmentId,
              revision: ++_revision,
              text: text,
              isFinal: true,
            ),
          );
        }
      } finally {
        _releaseSession();
      }
      return;
    }
    end();
  }

  /// 停止并收尾：inputFinished → 取最终文字 → 产出 final。
  ///
  /// 无论 inputFinished/takeFinal 是否抛异常，都必须在 finally 释放会话
  /// （修复 10：正常结束路径也不能把原生 VAD 留在引擎里）。
  void end() {
    if (_asyncSession != null) {
      unawaited(endAsync());
      return;
    }
    final session = _session;
    if (session == null) {
      return;
    }
    final sessionId = _sessionId ?? '';
    try {
      session.inputFinished();
      _emitPartial();
      final text = session.takeFinalAndReset();
      if (text.isNotEmpty && !_events.isClosed) {
        _events.add(
          LocalRecognitionEvent(
            sessionId: sessionId,
            segmentId: _segmentId,
            revision: ++_revision,
            text: text,
            isFinal: true,
          ),
        );
      }
    } finally {
      _releaseSession();
    }
  }

  void _emitPartial() {
    final session = _session;
    if (session == null || _events.isClosed) {
      return;
    }
    final text = session.text;
    if (text.isEmpty) {
      return;
    }
    _events.add(
      LocalRecognitionEvent(
        sessionId: _sessionId ?? '',
        segmentId: _segmentId,
        revision: ++_revision,
        text: text,
        isFinal: false,
      ),
    );
  }

  void _finalizeSegment() {
    final session = _session!;
    final text = session.takeFinalAndReset();
    if (text.isNotEmpty && !_events.isClosed) {
      _events.add(
        LocalRecognitionEvent(
          sessionId: _sessionId ?? '',
          segmentId: _segmentId,
          revision: ++_revision,
          text: text,
          isFinal: true,
        ),
      );
    }
    _segmentId++;
  }

  /// 释放（不产出事件）；仅在构造参数 `ownsEngine` 为 true 时销毁底层引擎。
  Future<void> dispose() async {
    cancel();
    if (_ownsEngine) {
      _engine.dispose();
    }
    await _events.close();
  }
}
