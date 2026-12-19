import 'dart:math' as math;

/// 方案 §7.1 性能预算的采集器（可选、零依赖、纯 Dart，便于单测）。
///
/// 只做「记录 + 汇总」，不参与识别逻辑；由引擎在关键点调用 [mark]，
/// 结束后 [summary] 给出中位数 / P95 / RTF 等指标，供真机对测报告使用。
///
/// 采集的指标（对应方案 §7.1 表）：
/// - [Metric.firstWord]：开始说话（首个 PCM）→ 首个可见字。
/// - [Metric.stopToConfirm]：点击停止 → 可确认（末段收尾完成）。
/// - [Metric.decode]：单段解码耗时（配合该段音频时长算 RTF）。
/// - [Metric.coldLoad]：冷加载（首次释放后模型加载）。
/// - [Metric.hotStart]：热启动到可录音。
class VoicePerfMetrics {
  VoicePerfMetrics({this.enabled = true});

  /// 关闭时 [mark] 与 [recordDecode] 都是空操作，可零成本常驻。
  final bool enabled;

  final Map<String, List<int>> _samplesMs = <String, List<int>>{};

  /// 每段解码的 (解码耗时ms, 音频时长ms) 对，用于算 RTF。
  final List<_DecodeSample> _decodes = <_DecodeSample>[];

  /// 记录一个耗时样本（毫秒）。
  void mark(String metric, int elapsedMs) {
    if (!enabled || elapsedMs < 0) {
      return;
    }
    (_samplesMs[metric] ??= <int>[]).add(elapsedMs);
  }

  /// 记录一次解码：耗时与音频时长（毫秒）。
  void recordDecode({required int decodeMs, required int audioMs}) {
    if (!enabled || decodeMs < 0 || audioMs <= 0) {
      return;
    }
    _decodes.add(_DecodeSample(decodeMs: decodeMs, audioMs: audioMs));
    mark(Metric.decode, decodeMs);
  }

  /// 某指标的原始样本（毫秒），按记录顺序。
  List<int> samples(String metric) =>
      List<int>.unmodifiable(_samplesMs[metric] ?? const <int>[]);

  /// 中位数（毫秒）；无样本返回 null。
  int? median(String metric) {
    final s = _samplesMs[metric];
    if (s == null || s.isEmpty) {
      return null;
    }
    final sorted = List<int>.from(s)..sort();
    final mid = sorted.length ~/ 2;
    if (sorted.length.isOdd) {
      return sorted[mid];
    }
    return ((sorted[mid - 1] + sorted[mid]) / 2).round();
  }

  /// P95（毫秒）；无样本返回 null。用最近秩法。
  int? p95(String metric) {
    final s = _samplesMs[metric];
    if (s == null || s.isEmpty) {
      return null;
    }
    final sorted = List<int>.from(s)..sort();
    final idx = (sorted.length * 0.95).ceil() - 1;
    return sorted[math.max(0, math.min(idx, sorted.length - 1))];
  }

  /// 推理 RTF（推理耗时 ÷ 音频时长）。返回所有解码样本的「总耗时 / 总音频」，
  /// 即加权平均；无样本返回 null。
  double? rtf() {
    if (_decodes.isEmpty) {
      return null;
    }
    var totalDecode = 0;
    var totalAudio = 0;
    for (final d in _decodes) {
      totalDecode += d.decodeMs;
      totalAudio += d.audioMs;
    }
    if (totalAudio <= 0) {
      return null;
    }
    return totalDecode / totalAudio;
  }

  /// 解码样本数。
  int get decodeCount => _decodes.length;

  /// 汇总成可打印/上报的 map（只含已有样本的指标）。
  Map<String, Object?> summary() {
    final out = <String, Object?>{};
    for (final metric in _samplesMs.keys) {
      out[metric] = <String, Object?>{
        'median': median(metric),
        'p95': p95(metric),
        'n': _samplesMs[metric]!.length,
      };
    }
    final r = rtf();
    if (r != null) {
      out['rtf'] = r;
      out['decodeCount'] = decodeCount;
    }
    return out;
  }

  /// 清空所有样本（开始新的一轮对测时调用）。
  void reset() {
    _samplesMs.clear();
    _decodes.clear();
  }
}

/// 指标名常量（避免拼写漂移）。
class Metric {
  Metric._();
  static const String firstWord = 'firstWord';
  static const String stopToConfirm = 'stopToConfirm';
  static const String decode = 'decode';
  static const String coldLoad = 'coldLoad';
  static const String hotStart = 'hotStart';
}

class _DecodeSample {
  _DecodeSample({required this.decodeMs, required this.audioMs});
  final int decodeMs;
  final int audioMs;
}
