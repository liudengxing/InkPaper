// ============================================================
// B1 录音回放：RecordingPlaybackService 的「全局只播一段」状态机
// ============================================================

import 'dart:async';
import 'dart:typed_data';

import 'package:audioplayers_platform_interface/audioplayers_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/services/recording_playback_service.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

/// 记录平台调用的假 audioplayers 平台。
class _FakeAP extends AudioplayersPlatformInterface
    with MockPlatformInterfaceMixin {
  final List<String> calls = [];
  final Map<String, StreamController<AudioEvent>> _events = {};

  StreamController<AudioEvent> _eventsFor(String p) =>
      _events.putIfAbsent(p, StreamController<AudioEvent>.broadcast);

  @override
  Future<void> create(String p) async => calls.add('create');
  @override
  Future<void> dispose(String p) async => calls.add('dispose');
  @override
  Future<void> pause(String p) async => calls.add('pause');
  @override
  Future<void> stop(String p) async => calls.add('stop');
  @override
  Future<void> resume(String p) async => calls.add('resume');
  @override
  Future<void> release(String p) async => calls.add('release');
  @override
  Future<void> seek(String p, Duration d) async {
    calls.add('seek:$d');
    _eventsFor(p).add(const AudioEvent(eventType: AudioEventType.seekComplete));
  }

  @override
  Future<void> setBalance(String p, double b) async {}
  @override
  Future<void> setVolume(String p, double v) async {}
  @override
  Future<void> setReleaseMode(String p, ReleaseMode r) async {}
  @override
  Future<void> setPlaybackRate(String p, double r) async {}
  @override
  Future<void> setSourceUrl(
    String p,
    String url, {
    bool? isLocal,
    String? mimeType,
  }) async {
    calls.add('setSourceUrl:$url');
    // 回一个 prepared 事件，让 AudioPlayer 的 setSource 流程能完成。
    _eventsFor(p).add(
      const AudioEvent(eventType: AudioEventType.prepared, isPrepared: true),
    );
  }

  @override
  Future<void> setSourceBytes(
    String p,
    Uint8List b, {
    String? mimeType,
  }) async {
    calls.add('setSourceBytes');
    _eventsFor(p).add(
      const AudioEvent(eventType: AudioEventType.prepared, isPrepared: true),
    );
  }

  @override
  Future<void> setAudioContext(String p, AudioContext c) async {}
  @override
  Future<void> setPlayerMode(String p, PlayerMode m) async {}
  @override
  Future<int?> getDuration(String p) async => 0;
  @override
  Future<int?> getCurrentPosition(String p) async => 0;
  @override
  Future<void> emitLog(String p, String m) async {}
  @override
  Future<void> emitError(String p, String c, String m) async {}
  @override
  Stream<AudioEvent> getEventStream(String p) => _eventsFor(p).stream;
}

class _FakeGlobal extends GlobalAudioplayersPlatformInterface
    with MockPlatformInterfaceMixin {
  @override
  Future<void> init() async {}
  @override
  Future<void> setGlobalAudioContext(AudioContext ctx) async {}
  @override
  Future<void> emitGlobalLog(String message) async {}
  @override
  Future<void> emitGlobalError(String code, String message) async {}
  @override
  Stream<GlobalAudioEvent> getGlobalEventStream() => const Stream.empty();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _FakeAP fake;

  setUp(() {
    fake = _FakeAP();
    AudioplayersPlatformInterface.instance = fake;
    GlobalAudioplayersPlatformInterface.instance = _FakeGlobal();
  });

  test('play 后 currentId/isPlaying 生效，同 id 再 toggle 会暂停', () async {
    final svc = RecordingPlaybackService();
    await svc.play('rec-1', '/tmp/a.wav');
    expect(svc.currentId, 'rec-1');
    expect(svc.isPlaying, isTrue);
    expect(svc.isPlayingId('rec-1'), isTrue);

    await svc.toggle('rec-1', '/tmp/a.wav');
    expect(svc.isPlaying, isFalse);
    expect(svc.isPaused, isTrue);

    await svc.toggle('rec-1', '/tmp/a.wav');
    expect(svc.isPlaying, isTrue);
    expect(svc.isPaused, isFalse);

    await svc.dispose();
  });

  test('播放新的一段前会 stop 旧的一段（全局只播一段）', () async {
    final svc = RecordingPlaybackService();
    await svc.play('rec-1', '/tmp/a.wav');
    fake.calls.clear();

    await svc.play('rec-2', '/tmp/b.wav');
    expect(fake.calls.contains('stop'), isTrue);
    expect(svc.currentId, 'rec-2');
    expect(svc.isPlayingId('rec-1'), isFalse);
    expect(svc.isPlayingId('rec-2'), isTrue);

    await svc.dispose();
  });

  test('stop 清空 currentId 并广播 null', () async {
    final svc = RecordingPlaybackService();
    final events = <String?>[];
    final sub = svc.currentChanges.listen(events.add);

    await svc.play('rec-1', '/tmp/a.wav');
    await svc.stop();
    await Future<void>.delayed(Duration.zero);

    expect(svc.currentId, isNull);
    expect(svc.isPlaying, isFalse);
    expect(events.last, isNull);

    await sub.cancel();
    await svc.dispose();
  });

  test('seek 转发并记录位置', () async {
    final svc = RecordingPlaybackService();
    await svc.play('rec-1', '/tmp/a.wav');
    await svc.seek(const Duration(seconds: 2));
    expect(svc.position, const Duration(seconds: 2));
    expect(fake.calls.any((c) => c.startsWith('seek:')), isTrue);
    await svc.dispose();
  });

  test('pause 与 resume 均通过 currentChanges 通知订阅者刷新播放/暂停图标', () async {
    final svc = RecordingPlaybackService();
    final events = <String?>[];
    final sub = svc.currentChanges.listen(events.add);

    await svc.play('rec-1', '/tmp/a.wav');
    final afterPlayCount = events.length;

    await svc.pause();
    expect(svc.isPlayingId('rec-1'), isFalse);
    expect(svc.isPaused, isTrue);
    expect(events.length, greaterThan(afterPlayCount));

    final afterPauseCount = events.length;
    await svc.resume();
    expect(svc.isPlayingId('rec-1'), isTrue);
    expect(svc.isPaused, isFalse);
    expect(events.length, greaterThan(afterPauseCount));

    await sub.cancel();
    await svc.dispose();
  });
}
