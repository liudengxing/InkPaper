// ============================================================================
// WP-13 · DesktopSpeechService 单元测试
// 覆盖：非 Windows 短路 / 麦克风不可用 / 权限拒绝 / 模型缺失 / 正常状态机流转
// （partial → 端点定稿 → stop）/ cancel 丢弃 / 引擎缺失与异常降级 / 采集异常
// 降级 / 监听通知 / 电平流 / 资源释放。
// 全程注入 fake 适配器，不触碰 record / sherpa 平台通道与真实文件 I/O。
// ============================================================================

import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/platform/desktop_speech_service.dart';

class FakeRecorderAdapter implements DesktopSpeechRecorderAdapter {
  FakeRecorderAdapter({
    this.checkResult = const DesktopRecorderCheck(available: true),
  });

  DesktopRecorderCheck checkResult;
  bool startThrows = false;
  bool startReturnsNull = false;
  int stopCalls = 0;
  int disposeCalls = 0;
  StreamController<Uint8List>? controller;

  @override
  Future<DesktopRecorderCheck> check() async => checkResult;

  @override
  Future<Stream<Uint8List>?> start() async {
    if (startThrows) {
      throw StateError('recorder start failed');
    }
    if (startReturnsNull) {
      return null;
    }
    controller = StreamController<Uint8List>();
    return controller!.stream;
  }

  void addChunk(Uint8List data) => controller?.add(data);

  @override
  Future<void> stop() async {
    stopCalls += 1;
  }

  @override
  Future<void> dispose() async {
    disposeCalls += 1;
  }
}

class FakeAsrSession implements DesktopAsrSession {
  String partial = '';
  bool endpoint = false;
  String takeFinalResult = '';
  final List<Uint8List> accepted = <Uint8List>[];
  bool finishInputCalled = false;
  bool disposed = false;

  @override
  void acceptPcm16(Uint8List data) {
    accepted.add(data);
  }

  @override
  String get partialText => partial;

  @override
  bool get isEndpoint => endpoint;

  @override
  void finishInput() {
    finishInputCalled = true;
  }

  @override
  String takeFinal() {
    final result = takeFinalResult;
    takeFinalResult = '';
    return result;
  }

  @override
  void dispose() {
    disposed = true;
  }
}

class FakeEngineAdapter implements DesktopSpeechEngineAdapter {
  FakeEngineAdapter({
    this.session,
    this.prepareThrows = false,
    this.prepareReturnsNull = false,
  });

  DesktopAsrSession? session;
  bool prepareThrows = false;
  bool prepareReturnsNull = false;
  int disposeCalls = 0;

  @override
  Future<DesktopAsrSession?> prepare() async {
    if (prepareThrows) {
      throw StateError('engine prepare failed');
    }
    if (prepareReturnsNull) {
      return null;
    }
    return session;
  }

  @override
  Future<void> dispose() async {
    disposeCalls += 1;
  }
}

class FakeModelResolverAdapter implements DesktopSpeechModelResolverAdapter {
  FakeModelResolverAdapter({
    this.ready = true,
  });

  bool ready;
  bool throws = false;
  int disposeCalls = 0;

  @override
  Future<bool> hasReadyModel() async {
    if (throws) {
      throw StateError('resolver failed');
    }
    return ready;
  }

  @override
  Future<void> dispose() async {
    disposeCalls += 1;
  }
}

/// 喂入音频块即抛错的会话，用于识别异常降级分支。
class BrokenAsrSession implements DesktopAsrSession {
  bool disposed = false;

  @override
  void acceptPcm16(Uint8List data) => throw StateError('asr broken');

  @override
  String get partialText => '';

  @override
  bool get isEndpoint => false;

  @override
  void finishInput() {}

  @override
  String takeFinal() => '';

  @override
  void dispose() {
    disposed = true;
  }
}

DesktopSpeechService _buildService({
  FakeRecorderAdapter? recorder,
  FakeEngineAdapter? engine,
  FakeModelResolverAdapter? resolver,
  bool isWindows = true,
}) {
  return DesktopSpeechService(
    recorder: recorder ?? FakeRecorderAdapter(),
    engine: engine ?? FakeEngineAdapter(session: FakeAsrSession()),
    modelResolver: resolver ?? FakeModelResolverAdapter(),
    isWindows: isWindows,
  );
}

/// 一段非零 PCM16（16 kHz 单声道），保证 RMS 电平 > 0。
Uint8List _pcm16(double amplitude) {
  final samples = List<int>.filled(64, 0);
  for (var i = 0; i < 32; i++) {
    final v = (amplitude * 12000).round();
    samples[i * 2] = v & 0xFF;
    samples[i * 2 + 1] = (v >> 8) & 0xFF;
  }
  return Uint8List.fromList(samples);
}

void main() {
  group('平台与可用性短路', () {
    test('非 Windows 环境短路：不触碰适配器，返回 unsupportedPlatform', () async {
      final recorder = FakeRecorderAdapter();
      final resolver = FakeModelResolverAdapter();
      final service = _buildService(
        recorder: recorder,
        resolver: resolver,
        isWindows: false,
      );

      final availability = await service.checkAvailability();
      expect(availability, DesktopSpeechAvailability.unsupportedPlatform);

      final started = await service.start();
      expect(started, DesktopSpeechAvailability.unsupportedPlatform);
      expect(service.state, DesktopSpeechState.idle);
      expect(recorder.stopCalls, 0);
    });

    test('麦克风设备不可用 → microphoneUnavailable，不开麦', () async {
      final recorder = FakeRecorderAdapter(
        checkResult: const DesktopRecorderCheck(
          available: false,
          issue: DesktopRecorderIssue.unavailable,
        ),
      );
      final service = _buildService(recorder: recorder);

      final availability = await service.checkAvailability();
      expect(availability, DesktopSpeechAvailability.microphoneUnavailable);

      final started = await service.start();
      expect(started, DesktopSpeechAvailability.microphoneUnavailable);
      expect(service.state, DesktopSpeechState.error);
      expect(service.lastError, isNotNull);
      expect(recorder.controller, isNull);
    });

    test('麦克风权限被拒绝 → permissionDenied', () async {
      final recorder = FakeRecorderAdapter(
        checkResult: const DesktopRecorderCheck(
          available: false,
          issue: DesktopRecorderIssue.permissionDenied,
        ),
      );
      final service = _buildService(recorder: recorder);

      final availability = await service.checkAvailability();
      expect(availability, DesktopSpeechAvailability.permissionDenied);

      final started = await service.start();
      expect(started, DesktopSpeechAvailability.permissionDenied);
    });

    test('模型未下载 → modelMissing，不开麦', () async {
      final resolver = FakeModelResolverAdapter(ready: false);
      final recorder = FakeRecorderAdapter();
      final service = _buildService(recorder: recorder, resolver: resolver);

      final availability = await service.checkAvailability();
      expect(availability, DesktopSpeechAvailability.modelMissing);

      final started = await service.start();
      expect(started, DesktopSpeechAvailability.modelMissing);
      expect(service.state, DesktopSpeechState.error);
      expect(recorder.controller, isNull);
    });

    test('模型检查抛异常降级为 modelMissing，不外抛', () async {
      final resolver = FakeModelResolverAdapter()..throws = true;
      final service = _buildService(resolver: resolver);

      final availability = await service.checkAvailability();
      expect(availability, DesktopSpeechAvailability.modelMissing);
      expect(service.lastError, contains('resolver failed'));
    });
  });

  group('状态机流转', () {
    test('可用：start → recording，partial 实时预览，端点定稿，stop 出全文', () async {
      final recorder = FakeRecorderAdapter();
      final session = FakeAsrSession();
      final engine = FakeEngineAdapter(session: session);
      final service = _buildService(recorder: recorder, engine: engine);

      final availability = await service.start();
      expect(availability, DesktopSpeechAvailability.available);
      expect(service.state, DesktopSpeechState.recording);

      session.partial = '你好';
      recorder.addChunk(_pcm16(0.6));
      await Future<void>.delayed(Duration.zero);
      expect(service.partialText, '你好');

      session.endpoint = true;
      session.takeFinalResult = '你好世界';
      recorder.addChunk(_pcm16(0.6));
      await Future<void>.delayed(Duration.zero);
      expect(service.finalText, '你好世界');
      expect(service.partialText, '');

      final finalText = await service.stop();
      expect(finalText, '你好世界');
      expect(service.state, DesktopSpeechState.completed);
      expect(session.finishInputCalled, isTrue);
      expect(recorder.stopCalls, greaterThanOrEqualTo(1));
    });

    test('partial / final 文本流与电平流都有推送', () async {
      final recorder = FakeRecorderAdapter();
      final session = FakeAsrSession();
      final engine = FakeEngineAdapter(session: session);
      final service = _buildService(recorder: recorder, engine: engine);

      final partials = <String>[];
      final finals = <String>[];
      final levels = <double>[];
      service.partialStream.listen(partials.add);
      service.finalStream.listen(finals.add);
      service.levelStream.listen(levels.add);

      await service.start();

      session.partial = '预览文本';
      recorder.addChunk(_pcm16(0.8));
      await Future<void>.delayed(Duration.zero);

      session.endpoint = true;
      session.takeFinalResult = '定稿文本';
      recorder.addChunk(_pcm16(0.8));
      await Future<void>.delayed(Duration.zero);

      expect(partials, contains('预览文本'));
      expect(finals, contains('定稿文本'));
      expect(levels.every((l) => l >= 0), isTrue);
      expect(levels.any((l) => l > 0), isTrue);

      await service.stop();
    });

    test('cancel 丢弃全部文本并回到 idle，释放麦克风与会话', () async {
      final recorder = FakeRecorderAdapter();
      final session = FakeAsrSession();
      final engine = FakeEngineAdapter(session: session);
      final service = _buildService(recorder: recorder, engine: engine);

      await service.start();
      session.partial = '未完成';
      recorder.addChunk(_pcm16(0.5));
      await Future<void>.delayed(Duration.zero);

      await service.cancel();

      expect(service.state, DesktopSpeechState.idle);
      expect(service.finalText, '');
      expect(service.partialText, '');
      expect(recorder.stopCalls, greaterThanOrEqualTo(1));
      expect(session.disposed, isTrue);
    });

    test('监听者在状态变化时被通知', () async {
      final recorder = FakeRecorderAdapter();
      final service = _buildService(recorder: recorder);
      var notifications = 0;
      service.addListener(() => notifications += 1);

      await service.start();
      await service.stop();

      expect(notifications, greaterThanOrEqualTo(2));
    });
  });

  group('异常降级', () {
    test('引擎 prepare 返回 null → modelMissing，error 状态', () async {
      final engine = FakeEngineAdapter(prepareReturnsNull: true);
      final service = _buildService(engine: engine);

      final availability = await service.start();
      expect(availability, DesktopSpeechAvailability.modelMissing);
      expect(service.state, DesktopSpeechState.error);
      expect(service.lastError, contains('模型'));
    });

    test('引擎 prepare 抛异常 → modelMissing，不外抛', () async {
      final engine = FakeEngineAdapter(prepareThrows: true);
      final service = _buildService(engine: engine);

      final availability = await service.start();
      expect(availability, DesktopSpeechAvailability.modelMissing);
      expect(service.lastError, contains('engine prepare failed'));
    });

    test('录音器 start 抛异常 → microphoneUnavailable，释放会话', () async {
      final recorder = FakeRecorderAdapter()..startThrows = true;
      final session = FakeAsrSession();
      final engine = FakeEngineAdapter(session: session);
      final service = _buildService(recorder: recorder, engine: engine);

      final availability = await service.start();
      expect(availability, DesktopSpeechAvailability.microphoneUnavailable);
      expect(service.state, DesktopSpeechState.error);
      expect(session.disposed, isTrue);
      expect(service.lastError, contains('recorder start failed'));
    });

    test('录音器 start 返回 null → microphoneUnavailable', () async {
      final recorder = FakeRecorderAdapter()..startReturnsNull = true;
      final service = _buildService(recorder: recorder);

      final availability = await service.start();
      expect(availability, DesktopSpeechAvailability.microphoneUnavailable);
      expect(service.lastError, contains('麦克风'));
    });

    test('会话识别异常 → error 状态并停止采集，不外抛', () async {
      final recorder = FakeRecorderAdapter();
      final broken = BrokenAsrSession();
      final brokenEngine = FakeEngineAdapter(session: broken);
      final service = _buildService(recorder: recorder, engine: brokenEngine);

      await service.start();
      recorder.addChunk(_pcm16(0.5));
      await Future<void>.delayed(Duration.zero);

      expect(service.state, DesktopSpeechState.error);
      expect(service.availability, DesktopSpeechAvailability.modelMissing);
      expect(service.lastError, contains('asr broken'));
      expect(recorder.stopCalls, greaterThanOrEqualTo(1));
    });

    test('采集流意外 onDone → error 状态并释放会话与录音器', () async {
      final recorder = FakeRecorderAdapter();
      final session = FakeAsrSession();
      final engine = FakeEngineAdapter(session: session);
      final service = _buildService(recorder: recorder, engine: engine);

      await service.start();
      await recorder.controller!.close();
      await Future<void>.delayed(Duration.zero);

      expect(service.state, DesktopSpeechState.error);
      expect(
        service.availability,
        DesktopSpeechAvailability.microphoneUnavailable,
      );
      expect(service.lastError, contains('意外结束'));
      expect(session.disposed, isTrue);
      expect(recorder.stopCalls, greaterThanOrEqualTo(1));
    });

    test('prepare 期间 cancel → 晚返回的会话立即释放且不开麦', () async {
      final gate = Completer<DesktopAsrSession?>();
      final session = FakeAsrSession();
      final recorder = FakeRecorderAdapter();
      final engine = _DelayedEngineAdapter(gate.future);
      final service = _buildService(recorder: recorder, engine: engine);

      final startFuture = service.start();
      await Future<void>.delayed(Duration.zero);
      expect(service.state, DesktopSpeechState.preparing);

      final cancelFuture = service.cancel();
      gate.complete(session);
      await Future.wait(<Future<Object?>>[startFuture, cancelFuture]);

      expect(service.state, DesktopSpeechState.idle);
      expect(session.disposed, isTrue);
      expect(recorder.controller, isNull);
    });
  });

  group('资源释放', () {
    test('dispose 释放引擎、录音器与解析器', () async {
      final recorder = FakeRecorderAdapter();
      final engine = FakeEngineAdapter();
      final resolver = FakeModelResolverAdapter();
      final service = _buildService(
        recorder: recorder,
        engine: engine,
        resolver: resolver,
      );

      await service.dispose();

      expect(recorder.disposeCalls, 1);
      expect(engine.disposeCalls, 1);
      expect(resolver.disposeCalls, 1);
    });
  });
}

class _DelayedEngineAdapter extends FakeEngineAdapter {
  _DelayedEngineAdapter(this._future);

  final Future<DesktopAsrSession?> _future;

  @override
  Future<DesktopAsrSession?> prepare() => _future;
}
