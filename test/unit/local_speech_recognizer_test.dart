// ============================================================
// B2 本地识别驱动：LocalRecognitionController 的事件状态机
// ============================================================

import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/services/local_speech_recognizer.dart';

/// 假引擎：按喂入的块数推进文本，可在第 [endpointAt] 块后报端点。
class _FakeEngine implements LocalSpeechEngine {
  _FakeEngine({this.endpointAt = 999});

  final int endpointAt;
  bool disposed = false;
  final List<_FakeSession> sessions = [];

  @override
  LocalSpeechEngineSession beginSession() {
    final s = _FakeSession(endpointAt: endpointAt);
    sessions.add(s);
    return s;
  }

  @override
  void dispose() => disposed = true;
}

class _FakeSession implements LocalSpeechEngineSession {
  _FakeSession({required this.endpointAt});

  final int endpointAt;
  int _fed = 0;
  String _text = '';
  bool _endpoint = false;
  bool freed = false;
  int resets = 0;
  bool inputFinishedCalled = false;

  @override
  String get text => _text;

  @override
  bool get isEndpoint => _endpoint;

  @override
  void acceptPcm16(Uint8List data) {
    _fed++;
    _text = '块$_fed';
    if (_fed >= endpointAt) {
      _endpoint = true;
    }
  }

  @override
  void inputFinished() {
    inputFinishedCalled = true;
    _text = _text.isEmpty ? '' : '$_text-完';
  }

  @override
  String takeFinalAndReset() {
    final t = _text;
    _text = '';
    _endpoint = false;
    _fed = 0;
    resets++;
    return t;
  }

  @override
  void free() => freed = true;
}

Uint8List _bytes() => Uint8List.fromList([1, 2, 3, 4]);

void main() {
  test('pcm16ToFloat32 归一化', () {
    // 0x8000 = -32768 → -1.0; 0x7FFF = 32767 → ~1.0
    final f = pcm16ToFloat32(Uint8List.fromList([0x00, 0x80, 0xFF, 0x7F]));
    expect(f.length, 2);
    expect(f[0], -1.0);
    expect(f[1], closeTo(1.0, 0.001));
    // 0 → 0
    expect(pcm16ToFloat32(Uint8List.fromList([0, 0]))[0], 0.0);
  });

  test('feed 产出 partial 事件，带 sessionId / segmentId / revision', () {
    final engine = _FakeEngine();
    final c = LocalRecognitionController(engine: engine);
    final events = <LocalRecognitionEvent>[];
    c.events.listen(events.add);

    c.begin('s1');
    c.feed(_bytes());
    c.feed(_bytes());

    expect(events.length, 2);
    expect(events[0].sessionId, 's1');
    expect(events[0].segmentId, 0);
    expect(events[0].isFinal, false);
    expect(events[0].text, '块1');
    expect(events[1].revision, greaterThan(events[0].revision));

    c.end();
  });

  test('端点产生 final，之后 segmentId +1 并继续下一段', () {
    final engine = _FakeEngine(endpointAt: 2);
    final c = LocalRecognitionController(engine: engine);
    final events = <LocalRecognitionEvent>[];
    c.events.listen(events.add);

    c.begin('s1');
    c.feed(_bytes()); // partial 块1
    c.feed(_bytes()); // partial 块2 + endpoint → final 块2
    c.feed(_bytes()); // 下一段 partial 块1

    final finals = events.where((e) => e.isFinal).toList();
    expect(finals.length, 1);
    expect(finals.first.segmentId, 0);
    expect(finals.first.text, '块2');
    // 端点之后 segmentId 变为 1
    final after = events.where((e) => e.segmentId == 1).toList();
    expect(after.length, 1);
    expect(after.first.isFinal, false);

    c.end();
  });

  test('end() 会 inputFinished 并产出 final（收尾）', () {
    final engine = _FakeEngine();
    final c = LocalRecognitionController(engine: engine);
    final events = <LocalRecognitionEvent>[];
    c.events.listen(events.add);

    c.begin('s1');
    c.feed(_bytes());
    c.end();

    final session = engine.sessions.single;
    expect(session.inputFinishedCalled, isTrue);
    expect(session.freed, isTrue);
    expect(events.last.isFinal, isTrue);
    expect(events.last.text, '块1-完');
    expect(c.isActive, isFalse);
  });

  test('dispose 释放引擎并关闭事件流', () async {
    final engine = _FakeEngine();
    final c = LocalRecognitionController(engine: engine);
    c.begin('s1');
    await c.dispose();
    expect(engine.disposed, isTrue);
  });

  test('feed 推理异常时释放识别会话，不泄漏原生资源', () {
    final engine = _ThrowingFeedEngine();
    final c = LocalRecognitionController(engine: engine);
    c.begin('s1');
    expect(() => c.feed(_bytes()), throwsA(isA<StateError>()));
    expect(engine.session.freed, isTrue);
    expect(c.isActive, isFalse);
  });
}

class _ThrowingFeedEngine implements LocalSpeechEngine {
  final session = _ThrowingFeedSession();
  @override
  LocalSpeechEngineSession beginSession() => session;
  @override
  void dispose() {}
}

class _ThrowingFeedSession implements LocalSpeechEngineSession {
  bool freed = false;
  @override
  void acceptPcm16(Uint8List data) => throw StateError('inference failed');
  @override
  String get text => '';
  @override
  bool get isEndpoint => false;
  @override
  void inputFinished() {}
  @override
  String takeFinalAndReset() => '';
  @override
  void free() => freed = true;
}
