// ============================================================
// C2 多语言模型：SenseVoice 离线引擎 + VAD 分段 + 末段收尾
// ============================================================

import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/services/local_speech_recognizer.dart';
import 'package:inkpaper/services/sense_voice_recognizer.dart';
import 'package:inkpaper/services/voice_perf_metrics.dart';

/// 假解码器：按段内容返回固定文字（记录每次被解码的采样数）。
class _FakeDecoder implements SenseVoiceDecoder {
  _FakeDecoder([this.next = '你好']);

  String next;
  int calls = 0;
  final List<int> segmentLengths = [];
  bool disposed = false;

  @override
  String decode(Float32List samples) {
    calls++;
    segmentLengths.add(samples.length);
    return next;
  }

  @override
  void dispose() => disposed = true;
}

/// 假分段器：手动控制「吃掉多少采样后产出一段」。
class _FakeDetector implements SpeechSegmentDetector {
  final List<List<Float32List>> readyQueue = [];
  int accepted = 0;

  @override
  bool get isSpeaking => false;

  @override
  void accept(Float32List samples) {
    accepted += samples.length;
  }

  /// 测试直接往队列塞段。
  void push(Float32List seg) => readyQueue.add([seg]);

  @override
  List<Float32List> drain() {
    if (readyQueue.isEmpty) {
      return const [];
    }
    return readyQueue.removeAt(0);
  }

  @override
  List<Float32List> flush() {
    final out = readyQueue.expand((e) => e).toList();
    readyQueue.clear();
    return out;
  }

  @override
  void dispose() {}
}

class _TrackingDetector extends _FakeDetector {
  int disposeCalls = 0;

  @override
  void dispose() {
    disposeCalls++;
  }
}

Float32List _f32(int n, [double v = 0.5]) =>
    Float32List.fromList(List.filled(n, v));

void main() {
  group('sanitizeSenseVoiceText 非正文标记过滤', () {
    test('去掉 <|zh|><|NEUTRAL|><|Speech|> 之类标签', () {
      expect(sanitizeSenseVoiceText('<|zh|><|NEUTRAL|><|Speech|>你好'), '你好');
      expect(
        sanitizeSenseVoiceText('<|en|><|HAPPY|><|Speech|>hello world'),
        'hello world',
      );
    });

    test('纯标签 → 空串', () {
      expect(sanitizeSenseVoiceText('<|zh|><|Speech|>'), '');
    });

    test('正文标点与文字不动', () {
      expect(sanitizeSenseVoiceText('今天天气不错，去散步吧。'), '今天天气不错，去散步吧。');
      expect(sanitizeSenseVoiceText('  前后有空白  '), '前后有空白');
      expect(sanitizeSenseVoiceText(''), '');
    });
  });

  group('splitLongSegment 连续长句强制分段', () {
    test('不超过上限 → 原样一段', () {
      final s = _f32(100);
      final out = splitLongSegment(s, 1000);
      expect(out.length, 1);
      expect(identical(out.first, s), isTrue);
    });

    test('超上限 → 按上限切', () {
      final out = splitLongSegment(_f32(250), 100);
      expect(out.map((e) => e.length).toList(), [100, 100, 50]);
    });
  });

  group('chunkIntoWindows 攒窗缓冲（VAD acceptWaveform 必须正好 512 采样）', () {
    test('一次来 3200（0.2s）→ 切成 6 个 512 窗 + 余 128', () {
      final (windows, rest) = chunkIntoWindows(Float32List(0), _f32(3200), 512);
      expect(windows.length, 6);
      expect(windows.every((w) => w.length == 512), isTrue);
      expect(rest.length, 128);
    });

    test('剩余 + 新来 → 拼起来继续凑满窗', () {
      final (w1, r1) = chunkIntoWindows(Float32List(0), _f32(300), 512);
      expect(w1, isEmpty);
      expect(r1.length, 300);
      final (w2, r2) = chunkIntoWindows(r1, _f32(300), 512);
      expect(w2.length, 1);
      expect(w2.first.length, 512);
      expect(r2.length, 88);
    });

    test('正好满窗 → 余为空；不足一窗 → 不出窗', () {
      final (w, r) = chunkIntoWindows(Float32List(0), _f32(512), 512);
      expect(w.length, 1);
      expect(r, isEmpty);
      final (w2, r2) = chunkIntoWindows(Float32List(0), _f32(511), 512);
      expect(w2, isEmpty);
      expect(r2.length, 511);
    });

    test('拼起来的值对（先 pending 后 samples）', () {
      final p = Float32List.fromList([1, 2]);
      final s = Float32List.fromList([3, 4, 5, 6]);
      final (w, r) = chunkIntoWindows(p, s, 4);
      expect(w.first.toList(), [1, 2, 3, 4]);
      expect(r.toList(), [5, 6]);
    });
  });

  group('SenseVoiceSpeechSession 分段 → 出字 → 末段收尾', () {
    test('注入 VoicePerfMetrics → 每段解码记录耗时与音频时长（算 RTF）', () {
      final decoder = _FakeDecoder('段');
      final detector = _FakeDetector();
      final metrics = VoicePerfMetrics();
      final session = SenseVoiceSpeechSession(
        decoder: decoder,
        detector: detector,
        metrics: metrics,
      );

      // 一段 16000 采样 = 1 秒音频 → 解码一次，应记录 1 个 decode 样本。
      detector.push(_f32(16000));
      session.acceptPcm16(Uint8List(64));
      expect(metrics.decodeCount, 1);
      // RTF = 解码耗时 / 1000ms，必然 >= 0。
      expect(metrics.rtf(), isNotNull);
      expect(metrics.rtf(), greaterThanOrEqualTo(0));
      session.free();
    });

    test('VAD 吐出一段 → 解码 → isEndpoint = true，takeFinalAndReset 返回文字', () {
      final decoder = _FakeDecoder('第一段');
      final detector = _FakeDetector();
      final session = SenseVoiceSpeechSession(
        decoder: decoder,
        detector: detector,
      );

      session.acceptPcm16(Uint8List(64)); // 还没有段
      expect(session.isEndpoint, isFalse);
      expect(session.text, '');

      detector.push(_f32(16000));
      session.acceptPcm16(Uint8List(64)); // 这次 drain 出段
      expect(session.isEndpoint, isTrue);
      expect(session.text, '第一段');
      expect(decoder.calls, 1);

      expect(session.takeFinalAndReset(), '第一段');
      expect(session.text, '');
      expect(session.isEndpoint, isFalse);
      session.free();
    });

    test('inputFinished → flush 把最后不足一段的尾巴也解码出来', () {
      final decoder = _FakeDecoder('尾巴');
      final detector = _FakeDetector();
      final session = SenseVoiceSpeechSession(
        decoder: decoder,
        detector: detector,
      );

      session.acceptPcm16(Uint8List(64));
      expect(session.text, '');

      detector.push(_f32(8000));
      session.inputFinished();
      expect(session.text, '尾巴');
      expect(session.isEndpoint, isTrue);
    });

    test('解码出空串 → 不产出文字（不置 endpoint）', () {
      final decoder = _FakeDecoder('');
      final detector = _FakeDetector();
      final session = SenseVoiceSpeechSession(
        decoder: decoder,
        detector: detector,
      );

      detector.push(_f32(16000));
      session.acceptPcm16(Uint8List(64));
      expect(session.isEndpoint, isFalse);
      expect(session.text, '');
    });

    test('长段被强制切开后逐一解码（30 秒上限）', () {
      final decoder = _FakeDecoder('段');
      final detector = _FakeDetector();
      final session = SenseVoiceSpeechSession(
        decoder: decoder,
        detector: detector,
      );

      detector.push(_f32(480000 * 2 + 100)); // 60 秒多
      session.acceptPcm16(Uint8List(64));

      expect(decoder.calls, 3);
      expect(decoder.segmentLengths, [480000, 480000, 100]);
    });
  });

  group('SherpaSenseVoiceSpeechEngine', () {
    test('beginSession → 每会话一个新检测器；dispose → 解码器释放', () {
      final decoder = _FakeDecoder('好');
      var created = 0;
      final engine = SherpaSenseVoiceSpeechEngine(
        decoder: decoder,
        detectorFactory: () {
          created++;
          return _FakeDetector();
        },
      );

      final s1 = engine.beginSession();
      final s2 = engine.beginSession();
      expect(created, 2);
      expect(s1, isNot(same(s2)));

      engine.dispose();
      expect(decoder.disposed, isTrue);
    });

    test('修复 10：正常结束/取消/异常都释放会话检测器，free 幂等', () {
      final decoder = _FakeDecoder('段');
      final detectors = <_TrackingDetector>[];
      final engine = SherpaSenseVoiceSpeechEngine(
        decoder: decoder,
        detectorFactory: () {
          final d = _TrackingDetector();
          detectors.add(d);
          return d;
        },
      );
      // 正常路径
      final s1 = engine.beginSession();
      expect(engine.liveDetectorCount, 1);
      s1.free();
      s1.free(); // 幂等
      expect(detectors[0].disposeCalls, 1);
      expect(engine.liveDetectorCount, 0);

      // cancel 路径（直接释放）
      final s2 = engine.beginSession();
      s2.free();
      expect(detectors[1].disposeCalls, 1);
      expect(engine.liveDetectorCount, 0);

      // 引擎带活跃会话销毁：检测器只释放一次
      final s3 = engine.beginSession();
      expect(engine.liveDetectorCount, 1);
      engine.dispose();
      expect(detectors[2].disposeCalls, 1);
      s3.free();
      expect(detectors[2].disposeCalls, 1);
    });

    test('修复 10：同一引擎连续 30 轮开始/停止/取消，活跃检测器回到基线且不串字', () {
      final decoder = _FakeDecoder('');
      final detectors = <_TrackingDetector>[];
      final engine = SherpaSenseVoiceSpeechEngine(
        decoder: decoder,
        detectorFactory: () {
          final d = _TrackingDetector();
          detectors.add(d);
          return d;
        },
      );
      final controller = LocalRecognitionController(engine: engine);
      final events = <LocalRecognitionEvent>[];
      final sub = controller.events.listen(events.add);

      for (var i = 0; i < 30; i++) {
        final marker = '第$i轮';
        decoder.next = marker;
        controller.begin('s$i');
        expect(engine.liveDetectorCount, 1, reason: '第 ${i + 1} 轮应有 1 个活跃检测器');
        final d = detectors.last;
        d.push(_f32(8000));
        controller.feed(Uint8List(64));
        if (i % 3 == 0) {
          // 取消轮次：不要求出 final，但必须释放会话，下一轮不能带出旧文字。
          controller.cancel();
        } else {
          controller.end();
          final lastFinal = events.lastWhere(
            (e) => e.isFinal && e.sessionId == 's$i',
            orElse: () => throw StateError('第 ${i + 1} 轮缺少 final'),
          );
          expect(lastFinal.text, marker);
        }
        expect(
          engine.liveDetectorCount,
          0,
          reason: '第 ${i + 1} 轮结束后活跃检测器必须回到基线 0',
        );
        expect(d.disposeCalls, 1, reason: '第 ${i + 1} 轮检测器应恰好释放一次');
      }
      expect(detectors.length, 30);
      expect(detectors.every((d) => d.disposeCalls == 1), isTrue);
      // 下一轮不会混入上一轮文字：新会话从空文本开始。
      decoder.next = '新一轮';
      controller.begin('fresh');
      detectors.last.push(_f32(8000));
      controller.feed(Uint8List(64));
      controller.end();
      final fresh = events.where((e) => e.sessionId == 'fresh');
      expect(fresh.isNotEmpty, isTrue);
      expect(fresh.every((e) => !e.text.contains('第')), isTrue);
      sub.cancel();
      controller.dispose();
    });
  });

  group('LocalSpeechEngine 接口兼容（接到 LocalRecognitionController）', () {
    test('分段出的字经 LocalRecognitionController 走 final + segmentId 递增', () {
      final decoder = _FakeDecoder('甲');
      final detector = _FakeDetector();
      final engine = SherpaSenseVoiceSpeechEngine(
        decoder: decoder,
        detectorFactory: () => detector,
      );
      final c = LocalRecognitionController(engine: engine);
      final events = <LocalRecognitionEvent>[];
      c.events.listen(events.add);

      c.begin('s1');
      c.feed(Uint8List(64));
      detector.push(_f32(8000));
      c.feed(Uint8List(64));
      c.end();

      final finals = events.where((e) => e.isFinal).toList();
      expect(finals.isNotEmpty, isTrue);
      expect(finals.first.text, '甲');
      expect(finals.first.segmentId, 0);
      expect(finals.first.sessionId, 's1');

      // 第二段 → segmentId 1
      c.begin('s2');
      c.feed(Uint8List(64));
      detector.push(_f32(8000));
      c.feed(Uint8List(64));
      expect(
        events.where((e) => e.isFinal).toList().last.segmentId,
        0,
      ); // 第二会话从 0 开始
      c.end();
    });
  });
}
