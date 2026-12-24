import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:inkpaper/services/local_speech_recognizer.dart';
import 'package:inkpaper/services/voice_perf_metrics.dart';
import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;

/// C2 多语言模型的离线引擎：SenseVoiceSmall INT8（按语音段转写）。
///
/// 和流式 Zipformer 的区别（方案 4.3）：
/// - SenseVoice 不是流式模型，没有自己的端点判定；按「稳定语音段」识别：
///   Silero VAD 检测语音段（带前后缓冲），段结束才解码出字（分段出字）。
/// - 连续长句超过上限（[maxSenseVoiceSegmentSeconds]）强制分段，避免一段无限长。
/// - 说完停录时（`inputFinished`）VAD flush 出最后不足一段的尾巴也要解码。
/// - 识别结果滤去非正文标记（SenseVoice 的 <|zh|><|NEUTRAL|><|Speech|> 等）。
///
/// 测试时可注入 [SenseVoiceDecoder] + [SpeechSegmentDetector] 两个抽象，
/// 不依赖原生库即可跑「分段 → 出字 → 末段收尾」的状态机。
abstract class SenseVoiceDecoder {
  /// 解码一段 Float32 单声道 16 kHz 采样 → 文字（可能空串）。
  String decode(Float32List samples);

  void dispose();
}

/// 语音段检测器：把 PCM 采样喂进来，用 [drain] 取走已完成/可用的语音段。
///
/// 返回值：可解码的语音段（含前后缓冲）。空列表 = 还没有完整的一段。
abstract class SpeechSegmentDetector {
  /// 喂入一小块 Float32 采样（16 kHz 单声道）。
  void accept(Float32List samples);

  /// 取走目前已经「说完」的语音段（VAD 已完成的一段）。
  List<Float32List> drain();

  /// 输入结束：把最后不足一段的尾巴也交出来。
  List<Float32List> flush();

  /// 是否处在「正在说话」的状态（调试 / 测试用）。
  bool get isSpeaking;

  void dispose();
}

/// sherpa_onnx 的 SenseVoice 离线解码器。
///
/// 模型目录内需有：`model.int8.onnx`、`tokens.txt`。
class SherpaSenseVoiceDecoder implements SenseVoiceDecoder {
  SherpaSenseVoiceDecoder._(this._recognizer, this._sampleRate);

  final sherpa.OfflineRecognizer _recognizer;
  final int _sampleRate;

  /// 按目录加载 SenseVoice 的 [sherpa.OfflineRecognizer]。
  ///
  /// [language] 留空 = 自动（auto，SenseVoice 自己判语言）。
  /// [useInverseTextNormalization] = true 时做数字规范化（ITN: 二零二六 → 2026）。
  static SherpaSenseVoiceDecoder load({
    required String modelDir,
    String language = '',
    bool useInverseTextNormalization = true,
    int numThreads = 2,
    int sampleRate = 16000,
  }) {
    sherpa.initBindings();
    final recognizer = sherpa.OfflineRecognizer(
      sherpa.OfflineRecognizerConfig(
        model: sherpa.OfflineModelConfig(
          senseVoice: sherpa.OfflineSenseVoiceModelConfig(
            model: '$modelDir/model.int8.onnx',
            language: language,
            useInverseTextNormalization: useInverseTextNormalization,
          ),
          tokens: '$modelDir/tokens.txt',
          numThreads: numThreads,
          debug: false,
        ),
      ),
    );
    return SherpaSenseVoiceDecoder._(recognizer, sampleRate);
  }

  @override
  String decode(Float32List samples) {
    if (samples.isEmpty) {
      return '';
    }
    final stream = _recognizer.createStream();
    try {
      stream.acceptWaveform(samples: samples, sampleRate: _sampleRate);
      _recognizer.decode(stream);
      return _recognizer.getResult(stream).text;
    } finally {
      stream.free();
    }
  }

  @override
  void dispose() {
    _recognizer.free();
  }
}

/// 基于 sherpa_onnx [sherpa.VoiceActivityDetector]（Silero VAD）的分段器。
///
/// 2.0.4 的 VoiceActivityDetector 是「一次性喂、isEmpty/front/pop 取段」的 API，
/// 且 **acceptWaveform 必须正好喂 windowSize（512 = 32ms）个采样**（官方
/// sense-voice.dart 示例：`numIter = numSamples ~/ windowSize`，每次 sublistView
/// 正好 windowSize）。所以这里内部缓冲：accept() 可以收任意长度，攒满 windowSize
/// 才喂一次。
/// - 喂完看 isEmpty() → 非空 → front() 取出 SpeechSegment（samples 为 Float32，
///   start 为采样下标）→ pop()。
///
/// Silero VAD 自带 minSpeechDuration 等参数（见 sherpa 的 VadModelConfig）。
class SileroVadSegmentDetector implements SpeechSegmentDetector {
  SileroVadSegmentDetector._(this._vad, this._windowSize);

  final sherpa.VoiceActivityDetector _vad;
  final int _windowSize;
  bool _flushed = false;
  Float32List _pending = Float32List(0);

  /// 用 silero_vad.onnx 的路径构造（方案 4.3：随多语言模型按需获取并校验）。
  static SileroVadSegmentDetector load({
    required String modelPath,
    double threshold = 0.5,
    double minSilenceDuration = 0.5,
    double minSpeechDuration = 0.25,
    double maxSpeechDuration = 30.0,
    int windowSize = 512,
  }) {
    sherpa.initBindings();
    final vad = sherpa.VoiceActivityDetector(
      config: sherpa.VadModelConfig(
        sileroVad: sherpa.SileroVadModelConfig(
          model: modelPath,
          threshold: threshold,
          minSilenceDuration: minSilenceDuration,
          minSpeechDuration: minSpeechDuration,
          windowSize: windowSize,
          maxSpeechDuration: maxSpeechDuration,
        ),
        debug: false,
      ),
      // 缓冲 60 秒，够长段识别用；回调用不到。
      bufferSizeInSeconds: 60,
    );
    return SileroVadSegmentDetector._(vad, windowSize);
  }

  @override
  bool get isSpeaking => _vad.isDetected();

  @override
  void accept(Float32List samples) {
    if (samples.isEmpty) {
      return;
    }
    // 攒够一个 windowSize 才喂 VAD（旧 API 要求正好一个窗）。
    final r = chunkIntoWindows(_pending, samples, _windowSize);
    for (final w in r.$1) {
      _vad.acceptWaveform(w);
    }
    _pending = r.$2;
  }

  @override
  List<Float32List> drain() {
    if (_flushed) {
      return const [];
    }
    return _collect();
  }

  List<Float32List> _collect() {
    final out = <Float32List>[];
    while (!_vad.isEmpty()) {
      final seg = _vad.front();
      _vad.pop();
      if (seg.samples.isNotEmpty) {
        out.add(seg.samples);
      }
    }
    return out;
  }

  @override
  List<Float32List> flush() {
    if (_flushed) {
      return const [];
    }
    _flushed = true;
    _vad.flush();
    // 不能走 drain()：它见 _flushed 就返回空 → 末段永远出不来。
    return _collect();
  }

  @override
  void dispose() {
    _vad.free();
  }
}

/// SenseVoice 的一次识别会话：累积采样 → VAD 分段 → 逐段解码。
///
/// 对应 [LocalSpeechEngineSession] 的接口：
/// - `acceptPcm16`：喂 PCM16 字节块，转 Float32 后进 VAD；
/// - `text`：最近一次解码出的段文字（SenseVoice 是分段出字，没有词级 partial）；
/// - `isEndpoint`：VAD 刚吐出一个完整语音段并已解码 → true（控制器会产出 final）；
/// - `takeFinalAndReset`：返回并清空这一段的文字（控制器接续下一段）；
/// - `inputFinished`：VAD flush，把末段（不足一段的尾巴）也解码出来。
class SenseVoiceSpeechSession implements LocalSpeechEngineSession {
  SenseVoiceSpeechSession({
    required SenseVoiceDecoder decoder,
    required SpeechSegmentDetector detector,
    VoicePerfMetrics? metrics,
    void Function()? onRelease,
  })  : _decoder = decoder,
        _detector = detector,
        _metrics = metrics,
        _onRelease = onRelease;

  final SenseVoiceDecoder _decoder;
  final SpeechSegmentDetector _detector;

  /// 会话释放回调（由引擎传入，用于把检测器从活跃集合中移除并释放）。
  final void Function()? _onRelease;

  /// 可选性能采集（方案 §7.1）：记录每段解码耗时与音频时长，用于算 RTF。
  final VoicePerfMetrics? _metrics;

  /// 最近一次解码出的段文字。
  String _text = '';

  /// 这一轮是否刚产出了一段（→ isEndpoint）。
  bool _endpoint = false;

  /// 会话是否已释放（保证 free 幂等，避免重复释放原生对象）。
  bool _freed = false;

  @override
  String get text => _text;

  @override
  bool get isEndpoint => _endpoint;

  @override
  void acceptPcm16(Uint8List data) {
    if (_freed) {
      return;
    }
    _endpoint = false;
    _detector.accept(pcm16ToFloat32(data));
    _decodeNewSegments();
  }

  @override
  void inputFinished() {
    if (_freed) {
      return;
    }
    _endpoint = false;
    _decodeNewSegments();
    final tail = _detector.flush();
    _decode(tail);
  }

  /// 从检测器取走已完成的段并逐段解码；有产出则标记 endpoint。
  void _decodeNewSegments() {
    _decode(_detector.drain());
  }

  void _decode(List<Float32List> segments) {
    if (segments.isEmpty) {
      return;
    }
    final buf = StringBuffer();
    for (final s in segments) {
      // 连续长句强制分段（方案 4.3）：VAD 给的一段太长就按 30 秒上限切开再逐一解码。
      for (final part in splitLongSegment(s, _maxSegmentSamples)) {
        final sw = _metrics != null ? (Stopwatch()..start()) : null;
        final t = sanitizeSenseVoiceText(_decoder.decode(part));
        if (sw != null) {
          sw.stop();
          // 16 kHz 单声道：音频时长 = 采样数 / 16。
          final audioMs = (part.length / 16000 * 1000).round();
          _metrics!
              .recordDecode(decodeMs: sw.elapsedMilliseconds, audioMs: audioMs);
        }
        if (t.isNotEmpty) {
          buf.write(t);
        }
      }
    }
    if (buf.isNotEmpty) {
      _text = buf.toString();
      _endpoint = true;
    }
  }

  /// 一段最多 30 秒（16 kHz 采样 = 480000 个 Float32）。
  static const int _maxSegmentSamples = 480000;

  @override
  String takeFinalAndReset() {
    if (_freed) {
      return '';
    }
    final t = _text;
    _text = '';
    _endpoint = false;
    return t;
  }

  @override
  void free() {
    if (_freed) {
      return;
    }
    _freed = true;
    _text = '';
    _endpoint = false;
    final onRelease = _onRelease;
    if (onRelease != null) {
      onRelease();
      return;
    }
    try {
      _detector.dispose();
    } on Object catch (_) {}
  }
}

/// 离线引擎（SenseVoice）：每个会话用同一个解码器 + 一个新的 VAD 段检测器。
///
/// 每次 beginSession() 用 detectorFactory 新建一个检测器（VAD 有会话状态）。
class SherpaSenseVoiceSpeechEngine implements LocalSpeechEngine {
  SherpaSenseVoiceSpeechEngine({
    required SenseVoiceDecoder decoder,
    required SpeechSegmentDetector Function() detectorFactory,
    VoicePerfMetrics? metrics,
  })  : _decoder = decoder,
        _detectorFactory = detectorFactory,
        _metrics = metrics;

  final SenseVoiceDecoder _decoder;
  final SpeechSegmentDetector Function() _detectorFactory;
  final VoicePerfMetrics? _metrics;
  final Set<SpeechSegmentDetector> _live = {};
  bool _disposed = false;

  /// 当前仍存活的会话级检测器数量（测试/诊断用）。
  @visibleForTesting
  int get liveDetectorCount => _live.length;

  /// 用模型目录 + silero_vad.onnx 的路径直接加载（生产路径）。
  static SherpaSenseVoiceSpeechEngine load({
    required String modelDir,
    required String vadModelPath,
    String language = '',
    bool useInverseTextNormalization = true,
    int numThreads = 2,
    int sampleRate = 16000,
    double vadThreshold = 0.5,
    double vadMinSilenceDuration = 0.5,
    double vadMinSpeechDuration = 0.25,
    double vadMaxSpeechDuration = 30.0,
  }) {
    final decoder = SherpaSenseVoiceDecoder.load(
      modelDir: modelDir,
      language: language,
      useInverseTextNormalization: useInverseTextNormalization,
      numThreads: numThreads,
      sampleRate: sampleRate,
    );
    return SherpaSenseVoiceSpeechEngine(
      decoder: decoder,
      detectorFactory: () => SileroVadSegmentDetector.load(
        modelPath: vadModelPath,
        threshold: vadThreshold,
        minSilenceDuration: vadMinSilenceDuration,
        minSpeechDuration: vadMinSpeechDuration,
        maxSpeechDuration: vadMaxSpeechDuration,
      ),
    );
  }

  @override
  LocalSpeechEngineSession beginSession() {
    if (_disposed) {
      throw StateError('识别引擎已释放');
    }
    final d = _detectorFactory();
    _live.add(d);
    return SenseVoiceSpeechSession(
      decoder: _decoder,
      detector: d,
      metrics: _metrics,
      onRelease: () {
        // 会话释放：从活跃集合移除并释放它自己的检测器。引擎已释放时
        // 检测器已由 dispose 统一释放，这里不再重复释放（幂等）。
        if (_disposed) {
          return;
        }
        if (_live.remove(d)) {
          try {
            d.dispose();
          } on Object catch (_) {}
        }
      },
    );
  }

  @override
  void dispose() {
    if (_disposed) {
      return;
    }
    _disposed = true;
    for (final d in _live) {
      try {
        d.dispose();
      } on Object catch (_) {}
    }
    _live.clear();
    _decoder.dispose();
  }
}

/// SenseVoice 输出里夹带的「非正文标记」：`<|zh|>`、`<|NEUTRAL|>`、`<|Speech|>`、
/// `<|withitn|>`、`<|woitn|>` 这类尖括号管道标签。方案 4.3：滤去非正文标记。
///
/// 只删 `<|...|>` 形式，正文里的正常标点/文字不动。
String sanitizeSenseVoiceText(String raw) {
  if (raw.isEmpty) {
    return raw;
  }
  final cleaned = raw.replaceAll(RegExp(r'<\|[^|>]*\|>'), '');
  // 首尾空白去掉；中间正常保留（英文单词间的空格）。
  return cleaned.trim();
}

/// 给「连续长句强制分段」用的最长段（秒）。SenseVoice 单次解码的有效时长有限
/// （官方示例 20~30 秒），超过就强制切（方案 4.3）。
const double maxSenseVoiceSegmentSeconds = 30.0;

/// 把一串采样按上限切段（纯函数方便测试）：每段最多 [maxSamples] 个采样。
List<Float32List> splitLongSegment(Float32List samples, int maxSamples) {
  if (maxSamples <= 0 || samples.length <= maxSamples) {
    return [samples];
  }
  final out = <Float32List>[];
  for (var i = 0; i < samples.length; i += maxSamples) {
    final end = math.min(i + maxSamples, samples.length);
    out.add(Float32List.sublistView(samples, i, end));
  }
  return out;
}

/// 把「上次剩下的 [pending] + 这次来的 [samples]」拼起来，按 [windowSize] 切成
/// 正好一窗的整块，剩下的留待下次。
///
/// sherpa_onnx 2.0.4 的 VoiceActivityDetector.acceptWaveform **必须正好喂
/// windowSize（512 = 32ms）个采样**（官方 sense-voice.dart 示例按 windowSize
/// 逐窗 sublistView）。所以调用方不能把任意长的一块直接喂进去。
/// 返回：(要喂的窗列表, 剩下的尾巴)。
(List<Float32List>, Float32List) chunkIntoWindows(
  Float32List pending,
  Float32List samples,
  int windowSize,
) {
  final buf = pending.isEmpty
      ? Float32List.fromList(samples)
      : (Float32List(pending.length + samples.length)
        ..setAll(0, pending)
        ..setAll(pending.length, samples));
  final windows = <Float32List>[];
  var offset = 0;
  while (buf.length - offset >= windowSize) {
    windows.add(Float32List.sublistView(buf, offset, offset + windowSize));
    offset += windowSize;
  }
  final rest = offset == buf.length
      ? Float32List(0)
      : Float32List.fromList(buf.sublist(offset));
  return (windows, rest);
}
