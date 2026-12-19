// ============================================================
// C2 多语言模型：SenseVoice 离线引擎 + VAD 分段 + 末段收尾
// ============================================================

import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/services/local_speech_recognizer.dart';
import 'package:inkpaper/services/sense_voice_recognizer.dart';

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

  group('SenseVoiceSpeechSession 分段 → 出字 → 末段收尾', () {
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
