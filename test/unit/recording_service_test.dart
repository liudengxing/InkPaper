// ============================================================
// B1 录音服务：RecordingService 会话状态机 / 音量 / RecordingWriter WAV
// ============================================================

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/services/recording_service.dart';
import 'package:inkpaper/services/recording_writer.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:record/record.dart';

/// 假的 record 平台：可控地产出音频块，不碰真实麦克风。
class _FakeRecordPlatform extends RecordPlatform
    with MockPlatformInterfaceMixin {
  // ignore: close_sinks
  StreamController<Uint8List>? controller;
  bool permission = true;
  bool recording = false;
  RecordConfig? lastConfig;
  int startStreamCalls = 0;
  int stopCalls = 0;

  @override
  Future<void> create(String recorderId) async {}

  @override
  Future<Stream<Uint8List>> startStream(
    String recorderId,
    RecordConfig config,
  ) async {
    startStreamCalls++;
    lastConfig = config;
    recording = true;
    controller = StreamController<Uint8List>.broadcast();
    return controller!.stream;
  }

  @override
  Future<String?> stop(String recorderId) async {
    stopCalls++;
    recording = false;
    return null;
  }

  @override
  Future<bool> isRecording(String recorderId) async => recording;

  @override
  Future<bool> hasPermission(String recorderId, {bool request = true}) async =>
      permission;

  @override
  Future<void> dispose(String recorderId) async {}

  @override
  Future<void> start(
    String recorderId,
    RecordConfig config, {
    required String path,
  }) async {}

  @override
  Future<void> pause(String recorderId) async {}

  @override
  Future<void> resume(String recorderId) async {}

  @override
  Future<bool> isPaused(String recorderId) async => false;

  @override
  Future<Amplitude> getAmplitude(String recorderId) async =>
      Amplitude(current: 0, max: 0);

  @override
  Future<bool> isEncoderSupported(
    String recorderId,
    AudioEncoder encoder,
  ) async =>
      true;

  @override
  Future<List<InputDevice>> listInputDevices(String recorderId) async =>
      const [];

  @override
  Future<void> cancel(String recorderId) async {}

  @override
  Stream<RecordState> onStateChanged(String recorderId) => const Stream.empty();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('RecordingService.computeSoundLevel', () {
    test('静音 → 0', () {
      expect(RecordingService.computeSoundLevel(Uint8List(0)), 0);
      expect(
        RecordingService.computeSoundLevel(
          Uint8List.fromList(List.filled(64, 0)),
        ),
        0,
      );
    });

    test('满幅 ±32767 的平方平均约等于 1', () {
      final data = Uint8List(64);
      for (var i = 0; i < 64; i += 2) {
        data[i] = 0xFF;
        data[i + 1] = 0x7F; // 32767
      }
      final level = RecordingService.computeSoundLevel(data);
      expect(level, greaterThan(0.99));
      expect(level, lessThanOrEqualTo(1));
    });

    test('半幅音量低', () {
      final data = Uint8List(64);
      for (var i = 0; i < 64; i += 2) {
        data[i] = 0x00;
        data[i + 1] = 0x40; // 16384 → (1/2)^2 = 0.25
      }
      final level = RecordingService.computeSoundLevel(data);
      expect(level, closeTo(0.25, 0.01));
    });
  });

  group('RecordingService 会话', () {
    late _FakeRecordPlatform fake;

    setUp(() {
      fake = _FakeRecordPlatform();
      RecordPlatform.instance = fake;
    });

    test('start 生成 sessionId 并用统一格式（PCM16/16k/mono）', () async {
      final recorder = AudioRecorder();
      final service = RecordingService(recorder: recorder);

      final session = await service.start();
      expect(session, isNotNull);
      expect(session!.sampleRate, 16000);
      expect(session.numChannels, 1);
      expect(fake.lastConfig!.sampleRate, 16000);
      expect(fake.lastConfig!.numChannels, 1);
      expect(fake.lastConfig!.encoder, AudioEncoder.pcm16bits);
      expect(service.isRecording, isTrue);
      expect(service.currentSession!.sessionId, session.sessionId);

      await service.stop();
    });

    test('已有会话时再次 start 返回 null（唯一麦克风持有者）', () async {
      final service = RecordingService(recorder: AudioRecorder());
      await service.start();

      final second = await service.start();
      expect(second, isNull);
      expect(service.lastError, '录音已在进行中');
      expect(fake.startStreamCalls, 1);

      await service.stop();
      expect(service.isRecording, isFalse);
    });

    test('没有权限时 start 返回 null 并给出原因', () async {
      fake.permission = false;
      final service = RecordingService(recorder: AudioRecorder());
      final session = await service.start();
      expect(session, isNull);
      expect(service.lastError, '没有麦克风权限');
      expect(fake.startStreamCalls, 0);
    });

    test('音频块带连续序号与 offsetMs，并广播给多个订阅端', () async {
      final service = RecordingService(recorder: AudioRecorder());
      await service.start();

      final receivedA = <RecordingChunk>[];
      final receivedB = <RecordingChunk>[];
      final subA = service.chunks.listen(receivedA.add);
      final subB = service.chunks.listen(receivedB.add);

      final chunk1 = Uint8List.fromList(List.filled(320, 1));
      final chunk2 = Uint8List.fromList(List.filled(320, 2));
      fake.controller!.add(chunk1);
      fake.controller!.add(chunk2);
      await Future<void>.delayed(Duration.zero);

      expect(receivedA.length, 2);
      expect(receivedB.length, 2);
      expect(receivedA[0].sequence, 0);
      expect(receivedA[1].sequence, 1);
      expect(receivedA[0].sessionId, service.currentSession!.sessionId);
      expect(receivedA[0].data.length, 320);

      await subA.cancel();
      await subB.cancel();
      await service.stop();
    });

    test('stop 后旧会话的迟到音频块被丢弃', () async {
      final service = RecordingService(recorder: AudioRecorder());
      await service.start();
      final received = <RecordingChunk>[];
      final sub = service.chunks.listen(received.add);

      await service.stop();
      // 停止后 controller 仍然活着（只是会话作废）
      fake.controller!.add(Uint8List.fromList(List.filled(32, 7)));
      await Future<void>.delayed(Duration.zero);

      expect(received, isEmpty);
      await sub.cancel();
    });
  });

  group('RecordingWriter (PCM16 WAV)', () {
    late Directory dir;

    setUp(() async {
      dir = await Directory.systemTemp.createTemp('inkpaper_rw_test_');
    });

    tearDown(() async {
      if (await dir.exists()) {
        await dir.delete(recursive: true);
      }
    });

    test('写入 44 字节头 + 数据，finish 回填长度', () async {
      final file = File('${dir.path}/rec.wav');
      final writer = RecordingWriter(file: file, sampleRate: 16000);

      expect(await writer.open(), isTrue);
      expect(await writer.add(Uint8List.fromList(List.filled(320, 1))), isTrue);
      expect(await writer.add(Uint8List.fromList(List.filled(160, 2))), isTrue);
      expect(writer.dataBytes, 480);
      expect(await writer.finish(), isTrue);

      final bytes = await file.readAsBytes();
      expect(bytes.length, 44 + 480);
      final bd = ByteData.sublistView(bytes);
      expect(String.fromCharCodes(bytes.sublist(0, 4)), 'RIFF');
      expect(String.fromCharCodes(bytes.sublist(8, 12)), 'WAVE');
      expect(String.fromCharCodes(bytes.sublist(36, 40)), 'data');
      expect(bd.getUint32(4, Endian.little), 36 + 480);
      expect(bd.getUint32(40, Endian.little), 480);
      expect(bd.getUint16(20, Endian.little), 1); // PCM
      expect(bd.getUint16(22, Endian.little), 1); // mono
      expect(bd.getUint32(24, Endian.little), 16000); // sample rate
      expect(bd.getUint16(34, Endian.little), 16); // bits
    });

    test('duration 按 16k 单声道换算', () async {
      final file = File('${dir.path}/rec2.wav');
      final writer = RecordingWriter(file: file, sampleRate: 16000);
      await writer.open();
      // 1 秒 = 16000 samples * 2 bytes = 32000 bytes
      await writer.add(Uint8List(32000));
      expect(writer.duration, const Duration(milliseconds: 1000));
      await writer.finish();
    });

    test('abort 删除文件（取消路径）', () async {
      final file = File('${dir.path}/rec3.wav');
      final writer = RecordingWriter(file: file, sampleRate: 16000);
      await writer.open();
      await writer.add(Uint8List(64));
      await writer.abort();
      expect(await file.exists(), isFalse);
    });
  });
}
