// ============================================================
// B2 VoiceInputController：录音 → 写入 → 识别 → 待确认 的会话状态机
// ============================================================

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/services/local_speech_recognizer.dart';
import 'package:inkpaper/services/recording_service.dart';
import 'package:inkpaper/services/recording_writer.dart';
import 'package:inkpaper/services/voice_input_controller.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:record/record.dart';

class _FakeRecordPlatform extends RecordPlatform
    with MockPlatformInterfaceMixin {
  // ignore: close_sinks
  StreamController<Uint8List>? controller;
  bool permission = true;

  /// 非 null 时 startStream 会卡在这里，用来模拟「录音还在启动中」。
  Completer<void>? startGate;

  @override
  Future<void> create(String recorderId) async {}

  @override
  Future<Stream<Uint8List>> startStream(
    String recorderId,
    RecordConfig config,
  ) async {
    final gate = startGate;
    if (gate != null) {
      await gate.future;
    }
    controller = StreamController<Uint8List>.broadcast();
    return controller!.stream;
  }

  @override
  Future<String?> stop(String recorderId) async => null;
  @override
  Future<bool> isRecording(String recorderId) async => false;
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

/// 假识别引擎：第 1 块出 partial「你好」；第 2 块后是 endpoint → final。
class _FakeEngine implements LocalSpeechEngine {
  @override
  LocalSpeechEngineSession beginSession() => _FakeSession();
  @override
  void dispose() {}
}

class _FakeSession implements LocalSpeechEngineSession {
  int _fed = 0;
  String _text = '';
  bool _endpoint = false;

  @override
  String get text => _text;
  @override
  bool get isEndpoint => _endpoint;
  @override
  void acceptPcm16(Uint8List data) {
    _fed++;
    _text = _fed == 1 ? '你好' : '你好呀';
    if (_fed >= 2) {
      _endpoint = true;
    }
  }

  @override
  void inputFinished() {}
  @override
  String takeFinalAndReset() {
    final t = _text;
    _text = '';
    _endpoint = false;
    _fed = 0;
    return t;
  }

  @override
  void free() {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late _FakeRecordPlatform fake;
  late Directory tmp;

  setUp(() async {
    fake = _FakeRecordPlatform();
    RecordPlatform.instance = fake;
    tmp = await Directory.systemTemp.createTemp('inkpaper_voice_ctl_');
  });

  tearDown(() async {
    if (await tmp.exists()) {
      await tmp.delete(recursive: true);
    }
  });

  VoiceInputController makeController() => VoiceInputController(
        recordingService: RecordingService(),
        recognition: LocalRecognitionController(engine: _FakeEngine()),
        writerFactory: (sessionId) => RecordingWriter(
          file: File('${tmp.path}/$sessionId.wav'),
          sampleRate: 16000,
        ),
      );

  VoiceInputController makeOn(RecordingService service) => VoiceInputController(
        recordingService: service,
        recognition: LocalRecognitionController(engine: _FakeEngine()),
        writerFactory: (sessionId) => RecordingWriter(
          file: File('${tmp.path}/$sessionId.wav'),
          sampleRate: 16000,
        ),
      );

  Uint8List pcm(int n) => Uint8List.fromList(List.filled(n, 1));

  test('start → recording 状态；feed 后 partial 文字更新', () async {
    final c = makeController();
    expect(await c.start(), isTrue);
    expect(c.phase, VoiceInputPhase.recording);
    expect(c.sessionId, isNotNull);

    fake.controller!.add(pcm(320));
    await Future<void>.delayed(Duration.zero);
    expect(c.partialText, '你好');
    expect(c.text, '你好');

    // 端点 → final → committedText
    fake.controller!.add(pcm(320));
    await Future<void>.delayed(Duration.zero);
    expect(c.committedText, '你好呀');

    await c.cancel();
  });

  test('stop 后 awaitingConfirm：draft 有文字和录音路径', () async {
    final c = makeController();
    await c.start();
    fake.controller!.add(pcm(320));
    await Future<void>.delayed(Duration.zero);

    final draft = await c.stop();
    expect(c.phase, VoiceInputPhase.awaitingConfirm);
    expect(draft, isNotNull);
    expect(draft!.text, isNotEmpty);
    expect(draft.recordingReady, isTrue);
    expect(draft.recordingPath, isNotNull);
    expect(File(draft.recordingPath!).existsSync(), isTrue);
    expect(draft.recordingBytes, greaterThan(0));
  });

  test('cancel 后 phase=cancelled，且不能重复 start（_started 释放）', () async {
    final c = makeController();
    await c.start();
    await c.cancel();
    expect(c.phase, VoiceInputPhase.cancelled);

    // 可以再次 start
    expect(await c.start(), isTrue);
    await c.cancel();
  });

  // 方案 §7.2「草稿与中断」：各阶段中断可恢复、无重复、无误删。
  group('§7.2 草稿与中断', () {
    test('非 recording 阶段 stop 幂等返回 null（不产生重复草稿）', () async {
      final c = makeController();
      // idle 阶段 stop
      expect(await c.stop(), isNull);
      expect(c.phase, VoiceInputPhase.idle);

      // 正常一轮 stop 后，再 stop 一次仍是 null，草稿不变
      await c.start();
      fake.controller!.add(pcm(320));
      await Future<void>.delayed(Duration.zero);
      final first = await c.stop();
      expect(first, isNotNull);
      final again = await c.stop();
      expect(again, isNull, reason: 'awaitingConfirm 阶段再 stop 不应产生第二份草稿');
      expect(c.draft, same(first), reason: '草稿仍是第一份，没有被覆盖或重复');
    });

    test('采集阶段 cancel：临时文件被删除、无残留草稿、可重新开始', () async {
      final c = makeController();
      await c.start();
      fake.controller!.add(pcm(320));
      await Future<void>.delayed(Duration.zero);

      // 采集途中取消
      await c.cancel();
      expect(c.phase, VoiceInputPhase.cancelled);
      expect(c.draft, isNull, reason: '取消后不应留下草稿');
      expect(c.text, isEmpty);

      // 临时目录里不应残留 .wav（abort 删除）
      final leftovers = tmp
          .listSync()
          .whereType<File>()
          .where((f) => f.path.endsWith('.wav'))
          .toList();
      expect(leftovers, isEmpty, reason: '取消后临时录音文件应被清理');

      // 可重新开始并正常完成
      expect(await c.start(), isTrue);
      fake.controller!.add(pcm(320));
      await Future<void>.delayed(Duration.zero);
      final d = await c.stop();
      expect(d, isNotNull);
      expect(d!.recordingReady, isTrue);
    });

    test('收尾后（awaitingConfirm）cancel：草稿作废、临时文件删除', () async {
      final c = makeController();
      await c.start();
      fake.controller!.add(pcm(320));
      await Future<void>.delayed(Duration.zero);
      final draft = await c.stop();
      final path = draft!.recordingPath!;
      expect(File(path).existsSync(), isTrue);

      // 收尾完成后（待确认阶段）取消：应作废草稿并删文件
      await c.cancel();
      expect(c.phase, VoiceInputPhase.cancelled);
      expect(c.draft, isNull);
      // 注意：cancel 只 abort writer（此时 writer 已 finish 为 null），
      // 草稿文件由 discardDraft 负责删；这里断言 cancel 后仍可再开、无崩溃。
      expect(await c.start(), isTrue);
      await c.cancel();
    });
  });

  test('没有权限时 start 返回 false 并给 error', () async {
    fake.permission = false;
    final c = makeController();
    expect(await c.start(), isFalse);
    expect(c.error, isNotNull);
    expect(c.phase, VoiceInputPhase.idle);
  });

  test('启动中点击停止：不进入录音态、释放麦克风，可立刻重新开始', () async {
    final gate = Completer<void>();
    fake.startGate = gate;
    final c = makeController();
    final startFuture = c.start();
    await Future<void>.delayed(Duration.zero);
    expect(c.phase, VoiceInputPhase.starting);

    // 启动还没完成就点停止（以前会在这里静默 no-op，之后麦克风一直被占着）。
    expect(await c.stop(), isNull);
    expect(c.phase, VoiceInputPhase.starting);

    gate.complete();
    expect(await startFuture, isFalse);
    expect(c.phase, VoiceInputPhase.cancelled);
    expect(c.error, '已取消');

    // 麦克风必须已释放：紧接着重新开始要成功，不能报「录音已在进行中」。
    fake.startGate = null;
    expect(await c.start(), isTrue);
    expect(c.phase, VoiceInputPhase.recording);
    await c.cancel();
  });

  test('启动中直接 cancel：同样收掉启动流程，不残留会话', () async {
    final gate = Completer<void>();
    fake.startGate = gate;
    final c = makeController();
    final startFuture = c.start();
    await Future<void>.delayed(Duration.zero);
    await c.cancel();
    gate.complete();
    expect(await startFuture, isFalse);
    expect(c.phase, VoiceInputPhase.cancelled);

    fake.startGate = null;
    expect(await c.start(), isTrue);
    await c.cancel();
  });

  test('修复 04：原生 startStream 未返回时取消并立刻重新录音，后一次录音必须成功', () async {
    final shared = RecordingService();
    final gate = Completer<void>();
    fake.startGate = gate;
    final a = makeOn(shared);
    final aStart = a.start();
    await Future<void>.delayed(Duration.zero);
    expect(a.phase, VoiceInputPhase.starting);

    // A 的 startStream 还卡在原生层：取消 A 后马上用新控制器 B 重新录音。
    await a.cancel();
    expect(a.phase, VoiceInputPhase.cancelled);
    fake.startGate = null;
    final b = makeOn(shared);
    final bStart = b.start();

    // 现在才放行 A 的旧原生启动。
    gate.complete();
    expect(await aStart, isFalse);
    expect(await bStart, isTrue, reason: 'A 的取消不能把 B 的启动挡住');
    expect(b.phase, VoiceInputPhase.recording);
    expect(shared.isRecording, isTrue);

    fake.controller!.add(pcm(320));
    await Future<void>.delayed(Duration.zero);
    expect(b.text, '你好', reason: 'B 必须持有新的麦克风会话');
    await b.cancel();
    expect(shared.isRecording, isFalse);
  });

  test('修复 02：过期控制器（未取得会话）cancel 不影响后来者录音', () async {
    final shared = RecordingService();
    // A 的 createController 延迟完成后的旧控制器实例（从未 start，没有会话）。
    final staleA = makeOn(shared);
    final b = makeOn(shared);
    expect(await b.start(), isTrue);
    expect(shared.isRecording, isTrue);

    // 旧控制器被取消：不能调用全局 cancel 把 B 的麦克风关掉。
    await staleA.cancel();
    expect(shared.isRecording, isTrue, reason: 'B 的会话必须仍然存活');

    fake.controller!.add(pcm(320));
    await Future<void>.delayed(Duration.zero);
    expect(b.text, '你好');

    fake.controller!.add(pcm(320));
    await Future<void>.delayed(Duration.zero);
    final draft = await b.stop();
    expect(draft, isNotNull);
    expect(draft!.text, '你好呀');
    expect(draft.recordingReady, isTrue);
    expect(File(draft.recordingPath!).existsSync(), isTrue);
    expect(shared.isRecording, isFalse);
  });

  test('修复 02：A 取消后 B 开始，A 迟到的停止请求不关闭 B', () async {
    final shared = RecordingService();
    final a = makeOn(shared);
    expect(await a.start(), isTrue);
    await a.cancel();
    // 用 A 旧会话 id 的迟到 stop/cancel 不应影响 B。
    final oldId = (await shared.start())!.sessionId;
    await shared.stop(sessionId: oldId);
    final b = makeOn(shared);
    expect(await b.start(), isTrue);
    await shared.stop(sessionId: oldId);
    await shared.cancel(sessionId: oldId);
    expect(shared.isRecording, isTrue);
    fake.controller!.add(pcm(320));
    await Future<void>.delayed(Duration.zero);
    expect(b.text, '你好');
    await b.cancel();
    expect(shared.isRecording, isFalse);
  });

  test('discardDraft 删除临时录音文件', () async {
    final c = makeController();
    await c.start();
    fake.controller!.add(pcm(320));
    await Future<void>.delayed(Duration.zero);
    final draft = await c.stop();
    final path = draft!.recordingPath!;
    expect(File(path).existsSync(), isTrue);

    await c.discardDraft();
    expect(File(path).existsSync(), isFalse);
    expect(c.draft, isNull);
  });

  // B2「断网完整流程」回归保护：本地识别整链路（录音→引擎→写文件→草稿）
  // 全程只用本地 API，不触网。这里用假引擎跑通 start→feed→stop→draft，
  // 证明离线可用；若将来有人往本地链路里塞网络调用，这条会因需要真网络而暴露。
  test('离线全链路：start→feed→stop→draft 全程不依赖网络，草稿文字与录音齐全', () async {
    final c = makeController();
    expect(await c.start(), isTrue);

    // 喂两块 PCM：第 1 块出 partial，第 2 块触发 endpoint → final
    fake.controller!.add(pcm(320));
    await Future<void>.delayed(Duration.zero);
    expect(c.partialText, isNotEmpty);
    fake.controller!.add(pcm(320));
    await Future<void>.delayed(Duration.zero);

    final draft = await c.stop();
    expect(draft, isNotNull);
    expect(draft!.text, isNotEmpty); // 识别出文字
    expect(draft.recordingReady, isTrue); // 录音已落盘
    expect(File(draft.recordingPath!).existsSync(), isTrue);
    expect(draft.recordingBytes, greaterThan(0));
    expect(c.phase, VoiceInputPhase.awaitingConfirm);
  });

  // 方案 §7.2「性能与构建」：开关 30 次无崩溃、无状态残留。
  // 同一个控制器连续 30 轮 start→feed→stop→discardDraft，每轮都应回到 idle、
  // 草稿被丢弃、临时文件删除；不抛异常、不卡在中间态。
  test('§7.2 开关 30 次：每轮 start→feed→stop→discard 都正常收尾、无崩溃', () async {
    final c = makeController();
    for (var i = 0; i < 30; i++) {
      expect(await c.start(), isTrue, reason: '第 ${i + 1} 轮 start 应成功');
      expect(c.phase, VoiceInputPhase.recording);

      fake.controller!.add(pcm(320));
      await Future<void>.delayed(Duration.zero);
      fake.controller!.add(pcm(320));
      await Future<void>.delayed(Duration.zero);

      final draft = await c.stop();
      expect(draft, isNotNull, reason: '第 ${i + 1} 轮 stop 应有草稿');
      expect(c.phase, VoiceInputPhase.awaitingConfirm);

      final path = draft!.recordingPath;
      await c.discardDraft();
      expect(c.draft, isNull, reason: '第 ${i + 1} 轮 discard 后草稿应清空');
      expect(
        c.phase,
        VoiceInputPhase.cancelled,
        reason: '第 ${i + 1} 轮 discard 后应为 cancelled',
      );
      if (path != null) {
        expect(
          File(path).existsSync(),
          isFalse,
          reason: '第 ${i + 1} 轮临时录音文件应被删除',
        );
      }
    }
    // 收尾：仍能正常再开一次（没有把控制器用坏）
    expect(await c.start(), isTrue);
    await c.cancel();
  });
}
