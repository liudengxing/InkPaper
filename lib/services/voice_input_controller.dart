import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:inkpaper/services/local_speech_recognizer.dart';
import 'package:inkpaper/services/recording_service.dart';
import 'package:inkpaper/services/recording_writer.dart';

/// 一次语音输入的会话状态（方案 4.2）。
enum VoiceInputPhase {
  /// 空闲。
  idle,

  /// 准备模型与权限 → 启动中。
  starting,

  /// 录音中（采集 + 识别）。
  recording,

  /// 收尾中（等待写入与识别结果）。
  finishing,

  /// 待确认（有可编辑文字 / 可试听的录音）。
  awaitingConfirm,

  /// 已取消 / 已丢弃。
  cancelled,
}

/// 一次语音输入的结果（待确认阶段拿到的）。
@immutable
class VoiceInputDraft {
  const VoiceInputDraft({
    required this.sessionId,
    required this.text,
    required this.recordingPath,
    required this.recordingDurationMs,
    required this.recordingBytes,
    required this.recordingReady,
    this.recordingError,
  });

  final String sessionId;

  /// 已确认（final）文字 + 当前预览文字。
  final String text;

  /// 录音文件的绝对路径（null = 没保留录音 / 写入失败）。
  final String? recordingPath;

  final int recordingDurationMs;
  final int recordingBytes;

  /// 录音文件是否有效（写完、可播放）。
  final bool recordingReady;

  final String? recordingError;
}

/// 写文件的工厂：给定 sessionId 返回一个待写的 [RecordingWriter]。
typedef RecordingWriterFactory = RecordingWriter Function(String sessionId);

/// 语音输入的会话控制器：把「录音 → 写入 → 本地识别 → 待确认」串起来。
///
/// 设计依据方案 4.1 / 4.2：
/// - 一次采集：RecordingService（唯一麦克风持有者）→ RecordingWriter + 识别驱动。
/// - 每次启动生成唯一 sessionId；旧会话 / 过期事件直接丢弃。
/// - 停止顺序：先阻止新录音 → 收尾写入 → inputFinished 收尾识别。
/// - 取消立即作废会话并释放录音器、删临时文件。
class VoiceInputController extends ChangeNotifier {
  VoiceInputController({
    RecordingService? recordingService,
    LocalRecognitionController? recognition,
    RecordingWriterFactory? writerFactory,
    Duration stopTimeout = const Duration(seconds: 5),
  })  : _recording = recordingService ?? RecordingService.instance,
        _recognition = recognition,
        _writerFactory = writerFactory,
        _stopTimeout = stopTimeout;

  final RecordingService _recording;

  /// 本地识别驱动（可为 null = 不转写，仅录音）。
  final LocalRecognitionController? _recognition;

  final RecordingWriterFactory? _writerFactory;

  /// 等平台停止录音/取消的超时（测试可缩短）。
  final Duration _stopTimeout;

  VoiceInputPhase _phase = VoiceInputPhase.idle;
  VoiceInputPhase get phase => _phase;

  String? _sessionId;
  String? get sessionId => _sessionId;

  /// 已确认文字（final，按段累加）。
  String _committedText = '';
  String get committedText => _committedText;

  /// 当前段的实时预览文字（partial）。
  String _partialText = '';
  String get partialText => _partialText;

  /// 完整文字 = 已确认 + 当前预览。
  String get text => (_committedText + _partialText).trim();

  /// 当前音量 0..1（供 UI 音频动画）。
  double _soundLevel = 0;
  double get soundLevel => _soundLevel;

  /// 录音时长（毫秒）。
  int _durationMs = 0;
  int get durationMs => _durationMs;

  String? _error;
  String? get error => _error;

  /// 待确认的草稿（phase == awaitingConfirm 时非 null）。
  VoiceInputDraft? _draft;
  VoiceInputDraft? get draft => _draft;

  RecordingWriter? _writer;
  String? _recordingPath;
  int _recordingBytes = 0;
  String? _recordingError;
  bool _recordingReady = false;

  StreamSubscription<RecordingChunk>? _chunkSub;
  StreamSubscription<double>? _levelSub;
  StreamSubscription<LocalRecognitionEvent>? _recognitionSub;
  Timer? _timer;

  /// 写文件的串行队列（RandomAccessFile 不能并发写）。
  Future<void> _writeQueue = Future<void>.value();

  bool _started = false;

  /// 启动过程中被取消：等启动的异步步骤落地后立即释放麦克风，不进入录音态。
  bool _cancelRequested = false;

  /// 本次 start 的启动取消令牌：用于原生 startStream 尚未返回时同步取消。
  Object? _startCancelToken;

  /// 启动一次语音输入。成功返回 true。
  Future<bool> start() async {
    if (_started) {
      _error = '语音输入已在进行中';
      return false;
    }
    _started = true;
    _cancelRequested = false;

    _error = null;
    _sessionId = null;
    _recordingPath = null;
    _committedText = '';
    _partialText = '';
    _soundLevel = 0;
    _durationMs = 0;
    _draft = null;
    _recordingReady = false;
    _recordingError = null;
    _recordingBytes = 0;
    _phase = VoiceInputPhase.starting;
    notifyListeners();

    final startToken = Object();
    _startCancelToken = startToken;
    final session = await _recording.startWithToken(startToken);
    if (identical(_startCancelToken, startToken)) {
      _startCancelToken = null;
    }
    if (_cancelRequested) {
      // 启动期间用户已取消：只关掉本次 start 拿到的会话，不能误伤后续会话。
      if (session != null) {
        try {
          await _recording.stop(sessionId: session.sessionId);
        } on Object catch (e) {
          debugPrint('VoiceInputController: 取消启动时停止录音失败 $e');
        }
      }
      try {
        _recognition?.cancel();
      } on Object catch (_) {}
      _error = '已取消';
      _phase = VoiceInputPhase.cancelled;
      _started = false;
      notifyListeners();
      return false;
    }
    if (session == null) {
      _error = _recording.lastError ?? '无法开始录音';
      _phase = VoiceInputPhase.idle;
      _started = false;
      notifyListeners();
      return false;
    }

    _sessionId = session.sessionId;
    _phase = VoiceInputPhase.recording;

    // 本地识别：新建识别流。
    final rec = _recognition;
    if (rec != null) {
      rec.begin(session.sessionId);
      _recognitionSub = rec.events.listen(_onRecognitionEvent);
    }

    // 写入端：建写入器并开文件。
    final writer = _writerFactory?.call(session.sessionId);
    if (writer != null) {
      _writer = writer;
      _recordingPath = writer.file.path;
      final opened = await writer.open();
      if (_cancelRequested) {
        try {
          await _recording.stop(sessionId: session.sessionId);
        } on Object catch (_) {}
        try {
          rec?.cancel();
        } on Object catch (_) {}
        await writer.abort();
        _writer = null;
        _error = '已取消';
        _phase = VoiceInputPhase.cancelled;
        _started = false;
        notifyListeners();
        return false;
      }
      if (!opened) {
        _recordingError = '录音文件无法创建';
      }
    } else {
      _recordingPath = null;
    }

    _chunkSub = _recording.chunks.listen((chunk) {
      if (chunk.sessionId != _sessionId) {
        return;
      }
      final w = _writer;
      if (w != null) {
        // 写入必须串行：RandomAccessFile 不允许并发写。
        _writeQueue = _writeQueue.then((_) async {
          final ok = await w.add(chunk.data);
          if (!ok) {
            _recordingError = '录音写入失败';
          }
        });
      }
      _recordingBytes += chunk.data.length;
      if (rec != null) {
        try {
          rec.feed(chunk.data);
        } on Object catch (e) {
          debugPrint('VoiceInputController: 当前音频块本地识别失败 $e');
        }
      }
    });
    _levelSub = _recording.levels.listen((level) {
      _soundLevel = level;
      notifyListeners();
    });

    _timer?.cancel();
    _timer = Timer.periodic(const Duration(milliseconds: 200), (_) {
      if (_phase == VoiceInputPhase.recording) {
        _durationMs = _recording.elapsed.inMilliseconds;
        notifyListeners();
      }
    });

    notifyListeners();
    return true;
  }

  void _onRecognitionEvent(LocalRecognitionEvent event) {
    if (_sessionId == null || event.sessionId != _sessionId) {
      return;
    }
    if (event.isFinal) {
      _committedText += event.text;
      _partialText = '';
    } else {
      _partialText = event.text;
    }
    notifyListeners();
  }

  /// 停止录音并收尾。返回草稿（待确认）。
  Future<VoiceInputDraft?> stop() async {
    if (_phase == VoiceInputPhase.starting) {
      // 还在启动阶段：让 start() 落地后自行收尾释放麦克风。
      _cancelRequested = true;
      final startToken = _startCancelToken;
      if (startToken != null) {
        _recording.cancelStart(startToken);
      }
      return null;
    }
    if (_phase != VoiceInputPhase.recording) {
      return null;
    }
    _phase = VoiceInputPhase.finishing;
    notifyListeners();

    final sessionId = _sessionId;
    try {
      await _recording.stop(sessionId: sessionId).timeout(
            _stopTimeout,
            onTimeout: () => 0,
          );
    } on Object catch (e) {
      debugPrint('VoiceInputController: 停止录音失败 $e');
    }
    await _cancelSubscription(_chunkSub);
    _chunkSub = null;
    await _cancelSubscription(_levelSub);
    _levelSub = null;
    _timer?.cancel();
    _timer = null;

    // 识别收尾：inputFinished → 取最后文字；异常也必须释放会话。
    final rec = _recognition;
    if (rec != null) {
      try {
        await rec.endAsync().timeout(_stopTimeout);
      } on Object catch (e) {
        debugPrint('VoiceInputController: 识别收尾失败 $e');
        try {
          rec.cancel();
        } on Object catch (_) {}
      }
      await _cancelSubscription(_recognitionSub);
      _recognitionSub = null;
    }

    // 写入收尾：先把队列里的写做完，再 finish 回填 WAV 长度。
    try {
      await _writeQueue.timeout(_stopTimeout);
    } on Object catch (_) {}
    final w = _writer;
    _writer = null;
    if (w != null) {
      final ok = await w.finish();
      _recordingReady = ok && w.dataBytes > 0;
      if (!_recordingReady) {
        _recordingError ??= '录音文件写入失败';
        _recordingReady = false;
      }
      _durationMs = w.duration.inMilliseconds;
    } else {
      _recordingReady = false;
    }

    final draft = VoiceInputDraft(
      sessionId: _sessionId ?? '',
      text: text,
      recordingPath: _recordingReady ? _recordingPath : null,
      recordingDurationMs: _durationMs,
      recordingBytes: _recordingBytes,
      recordingReady: _recordingReady,
      recordingError: _recordingError,
    );
    _draft = draft;
    _phase = VoiceInputPhase.awaitingConfirm;
    _started = false;
    _sessionId = null;
    notifyListeners();
    return draft;
  }

  /// 取消：作废会话、释放麦克风、删临时文件。
  ///
  /// 只取消本控制器自己持有的录音会话；从未拿到会话（比如准备阶段就被取消的
  /// 过期控制器）时绝不碰全局麦克风，避免把后来者的录音一起关掉。
  Future<void> cancel() async {
    _cancelRequested = true;
    final startToken = _startCancelToken;
    if (startToken != null) {
      // 原生 startStream 可能还未返回：同步标记取消，避免本次启动留下会话，
      // 也避免等它落地后才排到下一次录音之后去 stop。
      _recording.cancelStart(startToken);
    }
    _timer?.cancel();
    _timer = null;
    await _cancelSubscription(_chunkSub);
    _chunkSub = null;
    await _cancelSubscription(_levelSub);
    _levelSub = null;
    await _cancelSubscription(_recognitionSub);
    _recognitionSub = null;

    final ownedSessionId = _sessionId;
    if (ownedSessionId != null) {
      try {
        await _recording.cancel(sessionId: ownedSessionId).timeout(
              _stopTimeout,
              onTimeout: () {},
            );
      } on Object catch (e) {
        debugPrint('VoiceInputController: 取消录音失败 $e');
      }
    }
    try {
      _recognition?.cancel();
    } on Object catch (e) {
      debugPrint('VoiceInputController: 取消识别会话失败 $e');
    }
    try {
      await _writeQueue.timeout(_stopTimeout);
    } on Object catch (_) {}
    try {
      await _writer?.abort();
    } on Object catch (_) {}
    _writer = null;

    _phase = VoiceInputPhase.cancelled;
    _started = false;
    _draft = null;
    _sessionId = null;
    _partialText = '';
    _committedText = '';
    notifyListeners();
  }

  Future<void> _cancelSubscription(StreamSubscription<Object?>? sub) async {
    if (sub == null) {
      return;
    }
    try {
      await sub.cancel().timeout(const Duration(seconds: 2));
    } on Object catch (e) {
      debugPrint('VoiceInputController: 取消订阅失败 $e');
    }
  }

  /// 确认后重置到空闲（调用方拿到 draft 后插入正文）。
  void consumeDraft() {
    _draft = null;
    _phase = VoiceInputPhase.idle;
    notifyListeners();
  }

  /// 丢弃待确认的草稿（丢弃 = 删掉临时录音文件，作废）。
  Future<void> discardDraft() async {
    final draft = _draft;
    if (draft != null && draft.recordingPath != null) {
      try {
        final f = File(draft.recordingPath!);
        if (await f.exists()) {
          await f.delete();
        }
      } on Object catch (_) {}
    }
    _draft = null;
    _phase = VoiceInputPhase.cancelled;
    notifyListeners();
  }

  @override
  void dispose() {
    _timer?.cancel();
    _chunkSub?.cancel();
    _levelSub?.cancel();
    _recognitionSub?.cancel();
    final rec = _recognition;
    if (rec != null) {
      unawaited(rec.dispose());
    }
    super.dispose();
  }
}
