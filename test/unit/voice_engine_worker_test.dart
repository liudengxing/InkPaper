import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/services/local_speech_recognizer.dart';
import 'package:inkpaper/services/local_voice_input_service.dart';
import 'package:inkpaper/services/recording_transcriber.dart';
import 'package:inkpaper/services/voice_engine_worker.dart';

class _WorkerFakeEngine implements LocalSpeechEngine {
  bool disposed = false;

  @override
  LocalSpeechEngineSession beginSession() => _WorkerFakeSession();

  @override
  void dispose() {
    disposed = true;
  }
}

class _WorkerFakeSession implements LocalSpeechEngineSession {
  int _feedCount = 0;
  String _current = '';
  bool _endpoint = false;

  @override
  void acceptPcm16(Uint8List data) {
    _feedCount++;
    if (_feedCount == 1) {
      _current = '第一';
      _endpoint = false;
    } else if (_feedCount == 2) {
      _current = '第一句';
      _endpoint = true;
    } else {
      _current = '第二句尾';
      _endpoint = false;
    }
  }

  @override
  String get text => _current;

  @override
  bool get isEndpoint => _endpoint;

  @override
  void inputFinished() {
    if (_current.isNotEmpty) {
      _current = '$_current完成';
    }
  }

  @override
  String takeFinalAndReset() {
    final out = _current;
    _current = '';
    _endpoint = false;
    return out;
  }

  @override
  void free() {}
}

LocalSpeechEngine _fakeWorkerLoader(VoiceEngineConfig config) =>
    _WorkerFakeEngine();

LocalSpeechEngine _failingWorkerLoader(VoiceEngineConfig config) {
  throw StateError('mock worker init failure');
}

const VoiceEngineConfig _testConfig = VoiceEngineConfig(
  modelDir: '/tmp/mock_model',
  files: <String>['encoder.onnx', 'decoder.onnx', 'joiner.onnx', 'tokens.txt'],
  recognizerFamily: 'zipformer',
  numThreads: 2,
  language: 'zh',
  sampleRate: 16000,
);

Uint8List _buildPcm16Wav(int pcmLength) {
  final total = 44 + pcmLength;
  final out = Uint8List(total);
  final bd = ByteData.sublistView(out);
  void writeAscii(int offset, String s) {
    for (var i = 0; i < s.length; i++) {
      out[offset + i] = s.codeUnitAt(i);
    }
  }

  writeAscii(0, 'RIFF');
  bd.setUint32(4, total - 8, Endian.little);
  writeAscii(8, 'WAVE');
  writeAscii(12, 'fmt ');
  bd.setUint32(16, 16, Endian.little);
  bd.setUint16(20, 1, Endian.little);
  bd.setUint16(22, 1, Endian.little);
  bd.setUint32(24, 16000, Endian.little);
  bd.setUint32(28, 32000, Endian.little);
  bd.setUint16(32, 2, Endian.little);
  bd.setUint16(34, 16, Endian.little);
  writeAscii(36, 'data');
  bd.setUint32(40, pcmLength, Endian.little);
  return out;
}

void main() {
  test('VoiceIsolateSpeechEngine streams partial/final and flushes on finish',
      () async {
    final engine = await VoiceIsolateSpeechEngine.spawn(
      _testConfig,
      workerLoader: _fakeWorkerLoader,
    );
    addTearDown(engine.dispose);

    final seen = <(String, bool)>[];
    final gotFinal = Completer<void>();
    final session = engine.beginAsyncSession(
      onResult: (text, isFinal) {
        seen.add((text, isFinal));
        if (isFinal && !gotFinal.isCompleted) {
          gotFinal.complete();
        }
      },
    );

    session.feed(Uint8List(320));
    session.feed(Uint8List(320));
    await gotFinal.future.timeout(const Duration(seconds: 5));

    session.feed(Uint8List(320));
    final tail = await session.finish().timeout(const Duration(seconds: 5));

    expect(seen, contains(('第一', false)));
    expect(seen, contains(('第一句', true)));
    expect(tail, '第二句尾完成');
  });

  test('RecordingTranscriber delegates WAV transcription to worker isolate',
      () async {
    final engine = await VoiceIsolateSpeechEngine.spawn(
      _testConfig,
      workerLoader: _fakeWorkerLoader,
    );
    addTearDown(engine.dispose);

    final tmpDir = await Directory.systemTemp.createTemp('inkpaper_voice_');
    addTearDown(() async {
      if (await tmpDir.exists()) {
        await tmpDir.delete(recursive: true);
      }
    });

    final wavFile = File('${tmpDir.path}/sample.wav');
    await wavFile.writeAsBytes(_buildPcm16Wav(960));

    final transcriber = RecordingTranscriber(engine: engine, chunkBytes: 320);
    final result = await transcriber
        .transcribeFile(wavFile.path)
        .timeout(const Duration(seconds: 5));
    expect(result, '第一句第二句尾完成');

    final missing = await transcriber
        .transcribeFile('${tmpDir.path}/missing.wav')
        .timeout(const Duration(seconds: 5));
    expect(missing, isNull);
  });

  test(
      'LocalRecognitionController with ownsEngine:false keeps worker engine '
      'alive across controller lifecycles', () async {
    final engine = await VoiceIsolateSpeechEngine.spawn(
      _testConfig,
      workerLoader: _fakeWorkerLoader,
    );
    addTearDown(engine.dispose);

    final c1 = LocalRecognitionController(engine: engine, ownsEngine: false);
    final events1 = <LocalRecognitionEvent>[];
    final sub1 = c1.events.listen(events1.add);

    c1.begin('s1');
    c1.feed(Uint8List(320));
    c1.feed(Uint8List(320));
    c1.feed(Uint8List(320));
    await c1.endAsync().timeout(const Duration(seconds: 5));
    await sub1.cancel();
    await c1.dispose();

    expect(
      events1.where((e) => e.isFinal).map((e) => e.text).toList(),
      <String>['第一句', '第二句尾完成'],
    );

    // 共享引擎未被 c1.dispose() 销毁，第二次会话应仍可正常识别。
    final c2 = LocalRecognitionController(engine: engine, ownsEngine: false);
    final events2 = <LocalRecognitionEvent>[];
    final sub2 = c2.events.listen(events2.add);

    c2.begin('s2');
    c2.feed(Uint8List(320));
    await c2.endAsync().timeout(const Duration(seconds: 5));
    await sub2.cancel();
    await c2.dispose();

    expect(
      events2.where((e) => e.isFinal).map((e) => e.text).toList(),
      <String>['第一完成'],
    );
  });

  test('LocalRecognitionController respects ownsEngine flag on dispose',
      () async {
    final shared = _WorkerFakeEngine();
    final borrowed =
        LocalRecognitionController(engine: shared, ownsEngine: false);
    await borrowed.dispose();
    expect(shared.disposed, isFalse);

    final owned = LocalRecognitionController(engine: shared);
    await owned.dispose();
    expect(shared.disposed, isTrue);
  });

  test('VoiceIsolateSpeechEngine.spawn propagates worker init errors',
      () async {
    await expectLater(
      VoiceIsolateSpeechEngine.spawn(
        _testConfig,
        workerLoader: _failingWorkerLoader,
      ),
      throwsA(isA<StateError>()),
    );
  });
}
