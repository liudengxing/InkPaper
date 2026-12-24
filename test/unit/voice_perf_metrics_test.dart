// 方案 §7.1 性能采集器 VoicePerfMetrics 的单元测试。
//
// 覆盖：中位数（奇/偶）、P95、RTF（总耗时/总音频）、关闭时零记录、reset。
import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/services/voice_perf_metrics.dart';

void main() {
  test('中位数：奇数个取中间', () {
    final m = VoicePerfMetrics();
    for (final v in [30, 10, 20]) {
      m.mark(Metric.firstWord, v);
    }
    expect(m.median(Metric.firstWord), 20);
  });

  test('中位数：偶数个取中间两数平均', () {
    final m = VoicePerfMetrics();
    for (final v in [10, 20, 30, 40]) {
      m.mark(Metric.firstWord, v);
    }
    expect(m.median(Metric.firstWord), 25);
  });

  test('P95：最近秩法', () {
    final m = VoicePerfMetrics();
    for (var i = 1; i <= 100; i++) {
      m.mark(Metric.decode, i);
    }
    // 100 个样本，P95 索引 = ceil(100*0.95)-1 = 94 → 第 95 个值 = 95。
    expect(m.p95(Metric.decode), 95);
  });

  test('RTF = 总解码耗时 / 总音频时长', () {
    final m = VoicePerfMetrics();
    m.recordDecode(decodeMs: 500, audioMs: 2000); // 0.25
    m.recordDecode(decodeMs: 300, audioMs: 1000); // 0.30
    // (500+300)/(2000+1000) = 800/3000 ≈ 0.2667
    expect(m.rtf(), closeTo(0.2667, 0.001));
    expect(m.decodeCount, 2);
  });

  test('无样本时 median/p95/rtf 均为 null', () {
    final m = VoicePerfMetrics();
    expect(m.median(Metric.coldLoad), isNull);
    expect(m.p95(Metric.coldLoad), isNull);
    expect(m.rtf(), isNull);
  });

  test('关闭时 mark/recordDecode 不记录', () {
    final m = VoicePerfMetrics(enabled: false);
    m.mark(Metric.firstWord, 100);
    m.recordDecode(decodeMs: 100, audioMs: 1000);
    expect(m.samples(Metric.firstWord), isEmpty);
    expect(m.rtf(), isNull);
  });

  test('summary 只含已有指标的 median/p95/n，含 rtf', () {
    final m = VoicePerfMetrics();
    m.mark(Metric.firstWord, 100);
    m.recordDecode(decodeMs: 200, audioMs: 1000);
    final s = m.summary();
    expect(s.containsKey(Metric.firstWord), isTrue);
    expect(s.containsKey('rtf'), isTrue);
    final fw = s[Metric.firstWord]! as Map<String, Object?>;
    expect(fw['median'], 100);
    expect(fw['n'], 1);
  });

  test('reset 清空所有样本', () {
    final m = VoicePerfMetrics();
    m.mark(Metric.firstWord, 100);
    m.recordDecode(decodeMs: 200, audioMs: 1000);
    m.reset();
    expect(m.samples(Metric.firstWord), isEmpty);
    expect(m.rtf(), isNull);
  });

  test('负耗时被忽略', () {
    final m = VoicePerfMetrics();
    m.mark(Metric.firstWord, -5);
    expect(m.samples(Metric.firstWord), isEmpty);
  });
}
