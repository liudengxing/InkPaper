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
class RecordingService {
  RecordingService({AudioRecorder? recorder})
      : _recorder = recorder ?? AudioRecorder();

  /// 全局单例：同一时刻只能有一路采集。
  static final RecordingService instance = RecordingService();

  /// 统一的采集格式。
  static const int sampleRate = 16000;
  static const int numChannels = 1;

  final AudioRecorder _recorder;

  /// 采集订阅。只有一个。
  // ignore: cancel_subscriptions
  StreamSubscription<Uint8List>? _subscription;

  /// 当前会话（null = 空闲）。
  RecordingSession? _session;
  bool _paused = false;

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

  /// 是否已授权麦克风。
  Future<bool> hasPermission() => _recorder.hasPermission();

  /// 请求/检查麦克风权限（与旧 `SpeechService.checkPermission` 语义一致）。
  Future<bool> ensurePermission() async {
    if (await _recorder.hasPermission()) {
      return true;
    }
    return _recorder.hasPermission();
  }

  /// 启动采集。已有会话时返回 false（唯一麦克风持有者）。
  ///
  /// 成功返回本次 [RecordingSession]；失败返回 null 并在 [lastError] 给出原因。
  Future<RecordingSession?> start() async {
    if (_session != null) {
      lastError = '录音已在进行中';
      return null;
    }
    lastError = null;

    try {
      if (!await _recorder.hasPermission()) {
        lastError = '没有麦克风权限';
        return null;
      }
      // 上次异常收尾可能留下录音器仍在录制：先清掉，避免 "already recording"。
      try {
        if (await _recorder.isRecording()) {
          await _recorder.stop();
        }
      } on Object catch (_) {}

      final stream = await _recorder.startStream(
        const RecordConfig(
          encoder: AudioEncoder.pcm16bits,
          sampleRate: sampleRate,
          numChannels: numChannels,
        ),
      );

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
        },
      );
      return session;
    } on Object catch (e) {
      lastError = e.toString();
      debugPrint('RecordingService: 启动失败 $e');
      await _disposeStream();
      return null;
    }
  }

  /// 停止采集并释放麦克风。返回本次会话累计的字节数（0 = 没在录）。
  Future<int> stop() async {
    final session = _session;
    if (session == null) {
      return 0;
    }
    _session = null;
    _paused = false;
    _sessionClock.stop();
    await _disposeStream();
    try {
      final recording = await _recorder.isRecording().timeout(
            const Duration(seconds: 2),
            onTimeout: () => true,
          );
      if (recording) {
        await _recorder.stop().timeout(const Duration(seconds: 3));
      }
    } on Object catch (e) {
      debugPrint('RecordingService: 停止失败 $e');
    }
    return _totalBytes;
  }

  /// 取消：立刻作废会话并释放麦克风，不保留任何结果。
  Future<void> cancel() async {
    await stop();
  }

  /// 释放整个服务（页面销毁时）。
  Future<void> dispose() async {
    await stop();
    await _chunkController.close();
    await _levelController.close();
    try {
      await _recorder.dispose();
    } on Object catch (_) {}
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
