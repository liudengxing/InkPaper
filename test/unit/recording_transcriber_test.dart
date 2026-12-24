import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/services/local_speech_recognizer.dart';
import 'package:inkpaper/services/recording_transcriber.dart';

/// 假引擎：把收到的 PCM16 字节数记下来，inputFinished 后吐一段固定文字。
class _FakeEngine implements LocalSpeechEngine {
  _FakeEngine(this.reply);

  final String reply;
  int sessions = 0;
  int bytesSeen = 0;
  int finished = 0;
  int freed = 0;

  @override
  LocalSpeechEngineSession beginSession() {
    sessions++;
    return _FakeSession(this);
  }

  @override
  void dispose() {}
}

class _FakeSession implements LocalSpeechEngineSession {
  _FakeSession(this._engine);

  final _FakeEngine _engine;
  String _text = '';

  @override
  void acceptPcm16(Uint8List data) {
    _engine.bytesSeen += data.length;
  }

  @override
  String get text => _text;

  @override
  bool get isEndpoint => false;

  @override
  void inputFinished() {
    _engine.finished++;
    _text = _engine.reply;
  }

  @override
  String takeFinalAndReset() {
    final t = _text;
    _text = '';
    return t;
  }

  @override
  void free() {
    _engine.freed++;
  }
}

/// 造一个 44 字节头 + [pcmLen] 字节数据的 PCM16 WAV。
Uint8List _wav(int pcmLen) {
  final total = 44 + pcmLen;
  final b = ByteData(total);
  void ascii(int off, String s) {
    for (var i = 0; i < s.length; i++) {
      b.setUint8(off + i, s.codeUnitAt(i));
    }
  }

  ascii(0, 'RIFF');
  b.setUint32(4, 36 + pcmLen, Endian.little);
  ascii(8, 'WAVE');
  ascii(12, 'fmt ');
  b.setUint32(16, 16, Endian.little);
  b.setUint16(20, 1, Endian.little);
  b.setUint16(22, 1, Endian.little);
  b.setUint32(24, 16000, Endian.little);
  b.setUint32(28, 32000, Endian.little);
  b.setUint16(32, 2, Endian.little);
  b.setUint16(34, 16, Endian.little);
  ascii(36, 'data');
  b.setUint32(40, pcmLen, Endian.little);
  return b.buffer.asUint8List();
}

void main() {
  group('extractPcm16', () {
    test('标准 44 字节头 → 取出数据段', () {
      final wav = _wav(100);
      final pcm = extractPcm16(wav);
      expect(pcm, isNotNull);
      expect(pcm!.length, 100);
    });

    test('太短 / 非 WAV → null', () {
      expect(extractPcm16(Uint8List(10)), isNull);
      final bad = Uint8List(100);
      expect(extractPcm16(bad), isNull);
    });

    test('data 长度大于实际可用 → 截到可用长度', () {
      final wav = _wav(100);
      // 把 data 长度字段改大
      ByteData.sublistView(wav, 40, 44).setUint32(0, 9999, Endian.little);
      final pcm = extractPcm16(wav);
      expect(pcm!.length, 100);
    });

    test('data 长度为 0 → 空数组', () {
      final pcm = extractPcm16(_wav(0));
      expect(pcm, isNotNull);
      expect(pcm!.isEmpty, isTrue);
    });
  });

  group('RecordingTranscriber.transcribePcm16', () {
    test('分块喂完 → inputFinished → 返回文字；会话释放', () {
      final engine = _FakeEngine('你好世界');
      final t = RecordingTranscriber(engine: engine, chunkBytes: 100);
      final out = t.transcribePcm16(Uint8List(350));
      expect(out, '你好世界');
      expect(engine.sessions, 1);
      expect(engine.bytesSeen, 350);
      expect(engine.finished, 1);
      expect(engine.freed, 1);
    });

    test('空数据 → 仍 inputFinished，返回文字', () {
      final engine = _FakeEngine('x');
      final t = RecordingTranscriber(engine: engine);
      final out = t.transcribePcm16(Uint8List(0));
      expect(out, 'x');
      expect(engine.bytesSeen, 0);
      expect(engine.finished, 1);
    });
  });

  group('RecordingTranscriber.transcribeFile', () {
    late Directory tmp;

    setUp(() async {
      tmp = await Directory.systemTemp.createTemp('rec_transcriber_test');
    });

    tearDown(() async {
      if (await tmp.exists()) {
        await tmp.delete(recursive: true);
      }
    });

    test('不存在的文件 → null', () async {
      final engine = _FakeEngine('x');
      final t = RecordingTranscriber(engine: engine);
      final out = await t.transcribeFile('${tmp.path}/nope.wav');
      expect(out, isNull);
      expect(engine.sessions, 0);
    });

    test('有效 WAV → 转写文字', () async {
      final f = File('${tmp.path}/a.wav');
      await f.writeAsBytes(_wav(200));
      final engine = _FakeEngine('识别结果');
      final t = RecordingTranscriber(engine: engine);
      final out = await t.transcribeFile(f.path);
      expect(out, '识别结果');
      expect(engine.bytesSeen, 200);
    });

    test('不是 WAV 的文件 → null（不启动会话）', () async {
      final f = File('${tmp.path}/b.wav');
      await f.writeAsBytes(Uint8List(200));
      final engine = _FakeEngine('x');
      final t = RecordingTranscriber(engine: engine);
      final out = await t.transcribeFile(f.path);
      expect(out, isNull);
      expect(engine.sessions, 0);
    });
  });
}
