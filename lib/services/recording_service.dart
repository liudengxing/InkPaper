import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:record/record.dart';

/// 一次录音会话的标识与参数。
///
/// `sessionId` 每次启动递增生成，事件携带它，用来丢弃旧会话的迟到回调。
@immutable
class RecordingSession {
  const RecordingSession({
    required this.sessionId,
    required this.sampleRate,
    required this.numChannels,
    required this.startedAt,
  });

  final String sessionId;
  final int sampleRate;
  final int numChannels;
  final DateTime startedAt;
}

/// 录音块：音频数据 + 连续序号 + 相对会话开始的毫秒位置。
@immutable
class RecordingChunk {
  const RecordingChunk({
    required this.sessionId,
    required this.sequence,
    required this.data,
    required this.offsetMs,
  });

  final String sessionId;
  final int sequence;

  /// PCM16 单声道 16 kHz：每个采样 2 字节。
  final Uint8List data;

  final int offsetMs;
}

/// 录音服务：**唯一的麦克风持有者**。
///
/// 设计依据《本地语音识别与模型插件方案》4.1「一次采集，同时写录音和转文字」：
/// 录音服务独立于模型、页面和网络，负责权限后的设备启动、格式协商、音量、
/// 唯一会话、停止和释放。只有一个采集订阅，按顺序分发给写入端与识别端。
/// 禁止同时开启文件录音和第二路麦克风。
///
/// 默认格式：PCM16 / 单声道 / 16 kHz（16 kHz × 单声道 × 2 字节 ≈ 1.92 MB/分钟）。
///
/// 并发约定（修复 02）：
/// - 所有 start / stop / cancel 都经过同一条串行队列，不会交错执行；
/// - 每个会话由唯一的 `sessionId` 标识所有权，按会话停止/取消只影响自己的会话；
/// - 平台 stop 迟到时仍在队列内完成收尾，后来者开始后不会被过期请求关掉。
class RecordingService {
  RecordingService({
    AudioRecorder? recorder,
    AudioRecorder Function()? recorderFactory,
  })  : _recorder = recorder,
        _recorderFactory = recorderFactory ?? AudioRecorder.new;

  /// 全局单例：同一时刻只能有一路采集。
  static final RecordingService instance = RecordingService();

  /// 统一的采集格式。
  static const int sampleRate = 16000;
  static const int numChannels = 1;

  // 延迟创建 AudioRecorder：单例被用来查询 isRecording（例如设置页切换模型）
  // 时不应触碰原生插件通道；只有真正需要权限/采集时才创建。
  AudioRecorder? _recorder;
  final AudioRecorder Function() _recorderFactory;

  AudioRecorder _ensureRecorder() => _recorder ??= _recorderFactory();

  /// 采集订阅。只有一个。
  // ignore: cancel_subscriptions
  StreamSubscription<Uint8List>? _subscription;

  /// 当前会话（null = 空闲）。
  RecordingSession? _session;
  bool _paused = false;

  /// 操作串行队列：保证 start/stop/cancel 不交错。
  Future<void> _operationTail = Future<void>.value();

  /// 音频块广播：写入端与识别端各自订阅。
  final StreamController<RecordingChunk> _chunkController =
      StreamController<RecordingChunk>.broadcast(sync: true);

  /// 语音电平：0~1，每隔 [levelInterval] 计算一次。
  final StreamController<double> _levelController =
      StreamController<double>.broadcast(sync: true);

  int _sequence = 0;
  int _nextSessionNumber = 0;
  int _totalBytes = 0;
  int _lastLevelEmitAt = 0;

  /// 音量事件的最小间隔，避免每个音频块都推一次 UI。
  static const Duration levelInterval = Duration(milliseconds: 100);

  /// 超过这个毫秒数的积压视为推理落后（供调用方做降频/停推判断）。
  final Stopwatch _sessionClock = Stopwatch();

  bool get isRecording => _session != null;

  bool get isPaused => _paused;

  /// 暂停采集：保持麦克风通道不断，只丢弃暂停期间的音频帧并暂停计时。
  void pause() {
    if (_session == null || _paused) {
      return;
    }
    _paused = true;
    _sessionClock.stop();
  }

  /// 恢复采集：继续向同一录音会话推送音频帧与计时。
  void resume() {
    if (_session == null || !_paused) {
      return;
    }
    _paused = false;
    _sessionClock.start();
  }

  RecordingSession? get currentSession => _session;

  /// 已采集的字节数（PCM16 原始字节）。
  int get totalBytes => _totalBytes;

  /// 已采集的音频时长。
  Duration get elapsed => Duration(
        milliseconds: _sessionClock.elapsedMilliseconds,
      );

  /// 所有录音块的广播流（写入端、识别端分别订阅）。
  Stream<RecordingChunk> get chunks => _chunkController.stream;

  /// 音量广播流（0~1）。
  Stream<double> get levels => _levelController.stream;

  /// 把一次操作排进串行队列。前一个操作即使抛错也不阻断后续操作。
  Future<T> _enqueue<T>(Future<T> Function() action) {
    final completer = Completer<T>();
    _operationTail = _operationTail.then((_) async {
      try {
        completer.complete(await action());
      } on Object catch (e, st) {
        completer.completeError(e, st);
      }
    });
    return completer.future;
  }

  /// 是否已授权麦克风。
  Future<bool> hasPermission() => _ensureRecorder().hasPermission();

  /// 请求/检查麦克风权限（与旧 `SpeechService.checkPermission` 语义一致）。
  Future<bool> ensurePermission() async {
    final recorder = _ensureRecorder();
    if (await recorder.hasPermission()) {
      return true;
    }
    return recorder.hasPermission();
  }

  /// 启动采集。已有会话时返回 null（唯一麦克风持有者）。
  ///
  /// 成功返回本次 [RecordingSession]；失败返回 null 并在 [lastError] 给出原因。
  Future<RecordingSession?> start() => startWithToken(null);

  /// 启动采集并持有可同步取消的启动令牌。
  ///
  /// 原生 `startStream` 尚未返回时调用方取消：令牌会被立即标记，队列轮到此
  /// 启动完成时直接释放录音器并返回 null，避免残留会话占住后续重新录音。
  Future<RecordingSession?> startWithToken(Object? cancelToken) =>
      _enqueue(() => _startLocked(cancelToken));

  /// 同步标记某次尚在队列/原生启动中的 start 已取消（不等待串行队列）。
  void cancelStart(Object cancelToken) {
    _cancelledStartTokens.add(cancelToken);
  }

  final Set<Object> _cancelledStartTokens = <Object>{};

  Future<RecordingSession?> _startLocked(Object? cancelToken) async {
    bool cancelledStart() =>
        cancelToken != null && _cancelledStartTokens.contains(cancelToken);

    try {
      if (cancelledStart()) {
        lastError = '已取消';
        return null;
      }
      if (_session != null) {
        lastError = '录音已在进行中';
        return null;
      }
      lastError = null;

      final recorder = _ensureRecorder();
      if (!await recorder.hasPermission()) {
        lastError = '没有麦克风权限';
        return null;
      }
      if (cancelledStart()) {
        lastError = '已取消';
        return null;
      }
      // 上次异常收尾可能留下录音器仍在录制：先清掉，避免 "already recording"。
      // 这里不加超时：record 插件内部有全局信号量，提前放弃只会让后续
      // start/stop 全部排队卡死；串行队列会保证上一步完整收尾。
      if (await recorder.isRecording()) {
        await recorder.stop();
      }
      if (cancelledStart()) {
        lastError = '已取消';
        return null;
      }

      final stream = await recorder.startStream(
        const RecordConfig(
          encoder: AudioEncoder.pcm16bits,
          sampleRate: sampleRate,
          numChannels: numChannels,
        ),
      );

      if (cancelledStart()) {
        // 等待原生 startStream 期间已取消：不能留下会话，先关闭新流并释放录制器。
        lastError = '已取消';
        try {
          final sub = stream.listen(null);
          await sub.cancel().timeout(const Duration(seconds: 2));
        } on Object catch (_) {}
        await _stopRecorder(recorder);
        return null;
      }

      final now = DateTime.now();
      _paused = false;
      _sequence = 0;
      _totalBytes = 0;
      _lastLevelEmitAt = 0;
      _sessionClock
        ..reset()
        ..start();
      final session = RecordingSession(
        sessionId:
            'voice-${now.microsecondsSinceEpoch}-${_nextSessionNumber++}',
        sampleRate: sampleRate,
        numChannels: numChannels,
        startedAt: now,
      );
      _session = session;

      _subscription = stream.listen(
        (data) => _onAudio(data, session),
        onError: (Object error) {
          lastError = error.toString();
          debugPrint('RecordingService: 采集失败 $error');
        },
        onDone: () {
          debugPrint('RecordingService: 采集流结束');
          if (!identical(_session, session)) {
            return;
          }
          lastError ??= '采集流意外结束';
          unawaited(stop(sessionId: session.sessionId));
        },
      );
      return session;
    } on Object catch (e) {
      lastError = e.toString();
      debugPrint('RecordingService: 启动失败 $e');
      await _disposeStream();
      return null;
    } finally {
      if (cancelToken != null) {
        _cancelledStartTokens.remove(cancelToken);
      }
    }
  }

  /// 停止采集并释放麦克风。返回本次会话累计的字节数（0 = 没在录）。
  ///
  /// 传 [sessionId] 时只停止该会话；当前会话已属于别人则返回 0（无所有权 no-op）。
  Future<int> stop({String? sessionId}) =>
      _enqueue(() => _stopLocked(sessionId));

  Future<int> _stopLocked(String? sessionId) async {
    final session = _session;
    if (session == null) {
      return 0;
    }
    if (sessionId != null && session.sessionId != sessionId) {
      // 过期控制器不能关闭后来者持有的麦克风。
      return 0;
    }
    final bytes = _totalBytes;
    _session = null;
    _paused = false;
    _sessionClock.stop();
    await _disposeStream();
    final recorder = _recorder;
    if (recorder != null) {
      await _stopRecorder(recorder);
    }
    return bytes;
  }

  Future<void> _stopRecorder(AudioRecorder recorder) async {
    try {
      if (!await recorder.isRecording()) {
        return;
      }
      // 串行队列保证这里真正完成后再执行下一次 start；
      // 迟到的平台收尾先于下一次会话，不会关掉新会话的麦克风。
      await recorder.stop();
    } on Object catch (e) {
      debugPrint('RecordingService: 停止失败 $e');
    }
  }

  /// 取消：立刻作废会话并释放麦克风，不保留任何结果。
  ///
  /// 传 [sessionId] 时只取消该会话（修复 02：避免过期会话取消下一次录音）。
  Future<void> cancel({String? sessionId}) async {
    await stop(sessionId: sessionId);
  }

  /// 释放整个服务（页面销毁时）。
  Future<void> dispose() async {
    await _enqueue(() async {
      await _stopLocked(null);
      final recorder = _recorder;
      _recorder = null;
      if (recorder != null) {
        try {
          await recorder.dispose();
        } on Object catch (_) {}
      }
    });
    await _chunkController.close();
    await _levelController.close();
  }

  /// 最近一次错误原因（界面提示用）。
  String? lastError;

  Future<void> _disposeStream() async {
    final sub = _subscription;
    _subscription = null;
    if (sub == null) {
      return;
    }
    try {
      // 某些机型/插件版本上事件通道 cancel 可能迟迟不返回，不能卡死停止流程。
      await sub.cancel().timeout(const Duration(seconds: 2));
    } on Object catch (e) {
      debugPrint('RecordingService: 取消采集订阅失败 $e');
    }
  }

  void _onAudio(Uint8List data, RecordingSession session) {
    // 旧会话（已被取消）或暂停期间的音频块直接丢弃。
    if (!identical(_session, session) || _paused) {
      return;
    }
    if (data.isEmpty) {
      return;
    }
    _totalBytes += data.length;

    final chunk = RecordingChunk(
      sessionId: session.sessionId,
      sequence: _sequence++,
      data: data,
      offsetMs: _sessionClock.elapsedMilliseconds,
    );
    if (!_chunkController.isClosed) {
      _chunkController.add(chunk);
    }

    final now = _sessionClock.elapsedMilliseconds;
    if (now - _lastLevelEmitAt >= levelInterval.inMilliseconds) {
      _lastLevelEmitAt = now;
      if (!_levelController.isClosed) {
        _levelController.add(computeSoundLevel(data));
      }
    }
  }

  /// 计算一段 PCM16 音频的音量电平（0~1），与旧讯飞实现的算法一致。
  static double computeSoundLevel(List<int> audioData) {
    if (audioData.isEmpty) {
      return 0;
    }
    var sum = 0.0;
    var count = 0;
    for (var i = 0; i + 1 < audioData.length; i += 2) {
      final sample = audioData[i] | (audioData[i + 1] << 8);
      final signed = sample > 32767 ? sample - 65536 : sample;
      sum += signed * signed;
      count += 1;
    }
    if (count == 0) {
      return 0;
    }
    return (sum / count / (32768 * 32768)).clamp(0, 1).toDouble();
  }
}
