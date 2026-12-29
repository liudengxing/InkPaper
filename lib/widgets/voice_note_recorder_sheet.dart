import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:inkpaper/providers/app_provider.dart';
import 'package:inkpaper/services/local_speech_recognizer.dart';
import 'package:inkpaper/services/local_voice_input_service.dart';
import 'package:inkpaper/services/recording_service.dart';
import 'package:inkpaper/services/recording_storage_service.dart';
import 'package:inkpaper/services/recording_writer.dart';
import 'package:inkpaper/widgets/settings_kit.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:provider/provider.dart';

/// 独立语音笔记录制结果：返回已落盘的 WAV 附件元信息 +（若录音期已完成实时流式转写）最终文字。
@immutable
class VoiceNoteRecorderResult {
  const VoiceNoteRecorderResult({
    required this.recordingId,
    required this.relativePath,
    required this.wavPath,
    required this.durationMs,
    required this.byteLength,
    required this.sha256,
    this.preTranscribedText,
  });

  final String recordingId;
  final String relativePath;
  final String wavPath;
  final int durationMs;
  final int byteLength;
  final String sha256;

  /// 非 null 表示录音期间流式引擎已实时完成转写，点 ✓ 时无需再二次离线转写。
  final String? preTranscribedText;
}

enum _RecorderPhase {
  starting,
  recording,
  paused,
  confirming,
  saving,
}

/// 浮墨风格独立语音笔记录制浮层：
/// - 打开即开始录音（零模型加载等待）
/// - 支持暂停 / 继续、终止进入确认态（✕ 放弃 / ✓ 生成语音笔记）
/// - 点击 ✓ 后若已安装本地语音模型则自动离线转写文字，未安装则直接存纯录音笔记
class VoiceNoteRecorderSheet extends StatefulWidget {
  const VoiceNoteRecorderSheet({
    super.key,
    this.recordingService,
    this.storage,
  });

  final RecordingService? recordingService;
  final RecordingStorageService? storage;

  static Future<VoiceNoteRecorderResult?> show(BuildContext context) =>
      showGeneralDialog<VoiceNoteRecorderResult>(
        context: context,
        barrierLabel: 'VoiceNoteRecorder',
        barrierColor: Colors.transparent,
        transitionDuration: const Duration(milliseconds: 220),
        pageBuilder: (context, animation, secondaryAnimation) =>
            const VoiceNoteRecorderSheet(),
        transitionBuilder: (context, animation, secondaryAnimation, child) {
          final curved = CurvedAnimation(
            parent: animation,
            curve: Curves.easeOutCubic,
          );
          return FadeTransition(
            opacity: curved,
            child: child,
          );
        },
      );

  @override
  State<VoiceNoteRecorderSheet> createState() => _VoiceNoteRecorderSheetState();
}

class _VoiceNoteRecorderSheetState extends State<VoiceNoteRecorderSheet>
    with SingleTickerProviderStateMixin {
  late final RecordingService _recordingService =
      widget.recordingService ?? RecordingService.instance;
  late final RecordingStorageService _storage =
      widget.storage ?? RecordingStorageService();

  static const double _samplePeriodMs = 60.0;

  _RecorderPhase _phase = _RecorderPhase.starting;
  final List<double> _waveSamples = <double>[];
  final ValueNotifier<int> _waveRepaint = ValueNotifier<int>(0);
  late final Ticker _waveTicker;
  Duration? _lastTick;
  double _scrollAccumMs = 0.0;
  double _targetLevel = 0.0;
  double _smoothedLevel = 0.0;

  /// 自适应音量包络（AGC）：较高基准峰值 + 软拐点压缩，保持沉稳有层次、不易顶满。
  double _noiseFloor = 0.006;
  double _adaptivePeak = 0.12;

  String? _recordingId;
  File? _wavFile;
  RecordingWriter? _writer;
  StreamSubscription<RecordingChunk>? _chunkSub;
  StreamSubscription<double>? _levelSub;
  Timer? _clockTimer;
  int _elapsedMs = 0;
  final ValueNotifier<int> _elapsedSeconds = ValueNotifier<int>(0);
  Object? _startCancelToken;
  bool _stopping = false;
  bool _saved = false;
  bool _writeQueueClosed = false;
  Future<void> _writeChain = Future<void>.value();
  String? _errorMessage;

  /// 边录边后台流式转写：不阻塞开录，引擎就绪后实时吃 PCM16，点 ■ 时文字已基本就绪。
  LocalSpeechEngineSession? _speechSession;
  final List<Uint8List> _pendingPcmForSpeech = <Uint8List>[];
  final StringBuffer _committedSpeechText = StringBuffer();
  bool _speechFeedClosed = false;
  String? _preTranscribedText;

  @override
  void initState() {
    super.initState();
    _waveTicker = createTicker(_onWaveTick);
    unawaited(_startRecording());
  }

  @override
  void dispose() {
    final token = _startCancelToken;
    _startCancelToken = null;
    if (token != null) {
      _recordingService.cancelStart(token);
    }
    if (!_saved) {
      unawaited(_cleanupTempRecording());
    } else {
      _freeSpeechSession();
      _clockTimer?.cancel();
      _chunkSub?.cancel();
      _levelSub?.cancel();
    }
    _waveTicker.dispose();
    _waveRepaint.dispose();
    _elapsedSeconds.dispose();
    super.dispose();
  }

  void _freeSpeechSession() {
    _speechFeedClosed = true;
    _pendingPcmForSpeech.clear();
    final session = _speechSession;
    _speechSession = null;
    if (session != null) {
      try {
        session.free();
      } on Object catch (_) {}
    }
  }

  void _feedSpeechChunk(LocalSpeechEngineSession session, Uint8List pcm) {
    session.acceptPcm16(pcm);
    if (session.isEndpoint) {
      final seg = session.takeFinalAndReset().trim();
      if (seg.isNotEmpty) {
        _committedSpeechText.write(seg);
      }
    }
  }

  /// 仅当本地语音引擎已预热在内存中时，才在录音期间同步流式转写；
  /// 首次冷加载改由点 ✓ 关窗后的后台转写顺便完成，避免首次打开录音弹窗时主线程卡顿。
  Future<void> _prepareStreamingSpeech(
    bool localSpeechEnabled,
    String? voiceModelId,
  ) async {
    if (!localSpeechEnabled) {
      _speechFeedClosed = true;
      _pendingPcmForSpeech.clear();
      return;
    }
    try {
      final service = LocalVoiceInputService.sharedFor(voiceModelId);
      if (!service.isEngineLoaded) {
        _speechFeedClosed = true;
        _pendingPcmForSpeech.clear();
        return;
      }
      final engine = await service.ensureEngine();
      if (engine == null || _speechFeedClosed || !mounted) {
        _speechFeedClosed = true;
        _pendingPcmForSpeech.clear();
        return;
      }
      final session = engine.beginSession();
      if (_speechFeedClosed || !mounted) {
        session.free();
        _speechFeedClosed = true;
        _pendingPcmForSpeech.clear();
        return;
      }
      _speechSession = session;
      for (final pcm in _pendingPcmForSpeech) {
        if (_speechFeedClosed) {
          break;
        }
        _feedSpeechChunk(session, pcm);
      }
      _pendingPcmForSpeech.clear();
    } on Object catch (e) {
      debugPrint('VoiceNoteRecorderSheet: 同步流式识别预热跳过 $e');
      _speechFeedClosed = true;
      _pendingPcmForSpeech.clear();
    }
  }

  void _onWaveTick(Duration elapsed) {
    final prev = _lastTick;
    _lastTick = elapsed;
    if (prev == null || _phase != _RecorderPhase.recording) {
      return;
    }
    final dtMs = (elapsed - prev).inMicroseconds / 1000.0;
    if (dtMs <= 0) {
      return;
    }
    final clampedDt = dtMs.clamp(0.0, 50.0);
    // 随时间缓慢回落自适应峰值（保留较高下限 0.08，避免轻声也直接顶满）。
    _adaptivePeak = math.max(0.08, _adaptivePeak * math.pow(0.9996, clampedDt));
    // 平滑插值当前显示电平（上冲适中、回落柔和，避免剧烈抖动）。
    final lerpFactor = _targetLevel > _smoothedLevel ? 0.28 : 0.14;
    _smoothedLevel += (_targetLevel - _smoothedLevel) * lerpFactor;

    _scrollAccumMs += clampedDt;
    while (_scrollAccumMs >= _samplePeriodMs) {
      _scrollAccumMs -= _samplePeriodMs;
      _waveSamples.add(_smoothedLevel.clamp(0.0, 1.0));
      if (_waveSamples.length > 180) {
        _waveSamples.removeAt(0);
      }
    }
    // 仅通知 CustomPainter 重绘，不触发整棵 widget 树 setState。
    _waveRepaint.value++;
  }

  /// 将均方能量（RMS²）经自适应 AGC + 软拐点压缩映射到 0..1：
  /// 正常说话落在 25%~70% 区间，大声强调平滑逼近 ~88%，不平顶、不乱顶满。
  double _normalizeAudioLevel(double power) {
    final rms = math.sqrt(power.clamp(0.0, 1.0));
    if (rms < _noiseFloor) {
      _noiseFloor = _noiseFloor * 0.85 + rms * 0.15;
    } else if (rms < _noiseFloor * 2.0) {
      _noiseFloor = _noiseFloor * 0.992 + rms * 0.008;
    }
    if (rms > _adaptivePeak) {
      _adaptivePeak = _adaptivePeak * 0.55 + rms * 0.45;
    }
    final span = math.max(0.06, _adaptivePeak - _noiseFloor);
    final raw = math.max(0.0, (rms - _noiseFloor * 1.3) / span);
    // 软拐点压缩：raw=0.5 → 0.43，raw=1.0 → 0.61，raw=2.0 → 0.75，自然留余量不顶满。
    return (raw / (raw + 0.65)).clamp(0.0, 0.92);
  }

  Future<void> _startRecording() async {
    final config = Provider.of<AppProvider>(context, listen: false).appConfig;
    try {
      var perm = await Permission.microphone.status;
      if (!mounted) {
        return;
      }
      if (!perm.isGranted) {
        perm = await Permission.microphone.request();
      }
      if (!mounted) {
        return;
      }
      if (!perm.isGranted) {
        setState(() {
          _errorMessage = '需要麦克风权限才能录制语音笔记';
        });
        return;
      }

      final id = 'rec-${DateTime.now().microsecondsSinceEpoch}';
      final file = await _storage.newRecordingFile(id);
      if (!mounted) {
        return;
      }
      final writer = RecordingWriter(
        file: file,
        sampleRate: RecordingService.sampleRate,
      );
      if (!await writer.open()) {
        if (!mounted) {
          return;
        }
        setState(() {
          _errorMessage = '无法创建录音文件';
        });
        return;
      }
      if (!mounted) {
        await writer.abort();
        try {
          if (await file.exists()) {
            await file.delete();
          }
        } on Object catch (_) {}
        return;
      }

      _recordingId = id;
      _wavFile = file;
      _writer = writer;
      _writeQueueClosed = false;
      _writeChain = Future<void>.value();
      _speechFeedClosed = false;
      _preTranscribedText = null;
      _committedSpeechText.clear();
      _pendingPcmForSpeech.clear();

      _chunkSub = _recordingService.chunks.listen((chunk) {
        if (_writeQueueClosed) {
          return;
        }
        final copy = chunk.data;
        _writeChain = _writeChain.then((_) async {
          if (!_writeQueueClosed) {
            await writer.add(copy);
          }
        });
        if (!_speechFeedClosed && config.localSpeechEnabled) {
          final session = _speechSession;
          if (session != null) {
            try {
              _feedSpeechChunk(session, copy);
            } on Object catch (e) {
              debugPrint('VoiceNoteRecorderSheet: 实时喂流失败 $e');
            }
          } else if (_pendingPcmForSpeech.length < 300) {
            _pendingPcmForSpeech.add(copy);
          }
        }
      });

      _levelSub = _recordingService.levels.listen((level) {
        if (!mounted || _phase != _RecorderPhase.recording) {
          return;
        }
        _targetLevel = _normalizeAudioLevel(level);
      });

      final startToken = Object();
      _startCancelToken = startToken;
      final session = await _recordingService.startWithToken(startToken);
      if (identical(_startCancelToken, startToken)) {
        _startCancelToken = null;
      }
      if (!mounted) {
        await _cleanupTempRecording();
        return;
      }
      if (session == null) {
        await _cleanupTempRecording();
        if (!mounted) {
          return;
        }
        setState(() {
          _errorMessage = _recordingService.lastError ?? '无法启动录音';
        });
        return;
      }

      _clockTimer = Timer.periodic(const Duration(milliseconds: 200), (_) {
        if (!mounted || _phase != _RecorderPhase.recording) {
          return;
        }
        _elapsedMs = _recordingService.elapsed.inMilliseconds;
        final nextSec = _elapsedMs ~/ 1000;
        if (_elapsedSeconds.value != nextSec) {
          _elapsedSeconds.value = nextSec;
        }
      });

      if (!mounted) {
        await _cleanupTempRecording();
        return;
      }
      _lastTick = null;
      if (!_waveTicker.isActive) {
        _waveTicker.start();
      }
      // 录音已开始：后台异步拉起流式识别会话，边录边转写（不阻塞开录）。
      unawaited(
        _prepareStreamingSpeech(config.localSpeechEnabled, config.voiceModelId),
      );
      setState(() {
        _phase = _RecorderPhase.recording;
      });
    } on Object catch (e) {
      await _cleanupTempRecording();
      if (mounted) {
        setState(() {
          _errorMessage = '录音启动失败：$e';
        });
      }
    }
  }

  void _togglePause() {
    if (_phase == _RecorderPhase.recording) {
      _recordingService.pause();
      if (_waveTicker.isActive) {
        _waveTicker.stop();
      }
      _lastTick = null;
      _elapsedMs = _recordingService.elapsed.inMilliseconds;
      _elapsedSeconds.value = _elapsedMs ~/ 1000;
      setState(() {
        _phase = _RecorderPhase.paused;
      });
    } else if (_phase == _RecorderPhase.paused) {
      _recordingService.resume();
      _lastTick = null;
      if (!_waveTicker.isActive) {
        _waveTicker.start();
      }
      setState(() {
        _phase = _RecorderPhase.recording;
      });
    }
  }

  Future<void> _stopToConfirm() async {
    if (_stopping ||
        (_phase != _RecorderPhase.recording &&
            _phase != _RecorderPhase.paused)) {
      return;
    }
    _stopping = true;
    try {
      if (_waveTicker.isActive) {
        _waveTicker.stop();
      }
      _lastTick = null;
      _clockTimer?.cancel();
      _elapsedMs = _recordingService.elapsed.inMilliseconds;
      await _recordingService.stop();
      await _chunkSub?.cancel();
      _chunkSub = null;
      await _levelSub?.cancel();
      _levelSub = null;
      await _writeChain;
      _writeQueueClosed = true;
      await _writer?.finish();
      final actualDurationMs = _writer?.duration.inMilliseconds ?? _elapsedMs;
      if (actualDurationMs > 0) {
        _elapsedMs = actualDurationMs;
      }
      _elapsedSeconds.value = _elapsedMs ~/ 1000;
      // 若流式会话已就绪，在这里完成最后几十毫秒收尾，点 ✓ 时即可直接秒出字。
      _speechFeedClosed = true;
      _pendingPcmForSpeech.clear();
      final session = _speechSession;
      _speechSession = null;
      if (session != null) {
        try {
          session.inputFinished();
          final tail = session.takeFinalAndReset().trim();
          if (tail.isNotEmpty) {
            _committedSpeechText.write(tail);
          } else {
            final remaining = session.text.trim();
            if (remaining.isNotEmpty) {
              _committedSpeechText.write(remaining);
            }
          }
          _preTranscribedText = _committedSpeechText.toString().trim();
        } on Object catch (e) {
          debugPrint('VoiceNoteRecorderSheet: 流式收尾失败 $e');
          _preTranscribedText = null;
        } finally {
          try {
            session.free();
          } on Object catch (_) {}
        }
      }
      if (!mounted) {
        return;
      }
      setState(() {
        _phase = _RecorderPhase.confirming;
      });
    } finally {
      _stopping = false;
    }
  }

  Future<void> _discardAndClose() async {
    if (_phase == _RecorderPhase.saving) {
      return;
    }
    await _cleanupTempRecording();
    if (mounted) {
      Navigator.of(context).pop();
    }
  }

  Future<void> _cleanupTempRecording() async {
    _freeSpeechSession();
    _clockTimer?.cancel();
    _clockTimer = null;
    if (_recordingService.isRecording) {
      await _recordingService.cancel();
    }
    await _chunkSub?.cancel();
    _chunkSub = null;
    await _levelSub?.cancel();
    _levelSub = null;
    _writeQueueClosed = true;
    try {
      await _writeChain;
    } on Object catch (_) {}
    await _writer?.abort();
    _writer = null;
    final file = _wavFile;
    _wavFile = null;
    if (file != null) {
      try {
        if (await file.exists()) {
          await file.delete();
        }
      } on Object catch (_) {}
    }
  }

  Future<void> _confirmAndSave() async {
    if (_phase != _RecorderPhase.confirming) {
      return;
    }
    final id = _recordingId;
    final file = _wavFile;
    if (id == null || file == null) {
      await _discardAndClose();
      return;
    }
    // 同步进入 saving，防止连点 ✓ 并发两次 pop。
    setState(() {
      _phase = _RecorderPhase.saving;
    });

    try {
      if (!await file.exists()) {
        if (mounted) {
          setState(() => _phase = _RecorderPhase.confirming);
          await _discardAndClose();
        }
        return;
      }
      final byteLength = await file.length();
      final sha256 = await _storage.sha256Of(file);
      final result = VoiceNoteRecorderResult(
        recordingId: id,
        relativePath: RecordingStorageService.relativePathFor(id),
        wavPath: file.path,
        durationMs: _elapsedMs > 0 ? _elapsedMs : 1000,
        byteLength: byteLength,
        sha256: sha256,
        preTranscribedText: _preTranscribedText,
      );
      _saved = true;
      if (mounted) {
        Navigator.of(context).pop(result);
      }
    } on Object catch (e) {
      debugPrint('VoiceNoteRecorderSheet: 保存录音失败 $e');
      if (mounted) {
        setState(() {
          _phase = _RecorderPhase.confirming;
          _errorMessage = '保存录音失败：$e';
        });
      }
    }
  }

  String _formatDate(DateTime dt) {
    final y = dt.year.toString();
    final m = dt.month.toString().padLeft(2, '0');
    final d = dt.day.toString().padLeft(2, '0');
    return '$y-$m-$d';
  }

  String _formatClockSeconds(int sec) {
    final m = (sec ~/ 60).toString().padLeft(2, '0');
    final s = (sec % 60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final cardColor = isDark ? const Color(0xFF1E2124) : Colors.white;
    final textColor =
        isDark ? const Color(0xFFF0F2F4) : const Color(0xFF22252A);
    final subTextColor =
        isDark ? const Color(0xFF8C939A) : const Color(0xFF8E959E);
    final accentGreen = SettingsPalette.accent(context);

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _phase != _RecorderPhase.saving) {
          unawaited(_discardAndClose());
        }
      },
      child: Material(
        type: MaterialType.transparency,
        child: Stack(
          children: [
            // 毛玻璃全屏遮罩（独立成层，避免波形/计时更新连带重建全屏模糊）
            Positioned.fill(
              child: RepaintBoundary(
                child: BackdropFilter(
                  filter: ImageFilter.blur(sigmaX: 14, sigmaY: 14),
                  child: Container(
                    color: isDark
                        ? Colors.black.withValues(alpha: 0.45)
                        : Colors.white.withValues(alpha: 0.55),
                  ),
                ),
              ),
            ),
            // 底部白色圆角卡片
            Align(
              alignment: Alignment.bottomCenter,
              child: SafeArea(
                top: false,
                child: Container(
                  margin: const EdgeInsets.fromLTRB(14, 0, 14, 14),
                  padding: const EdgeInsets.fromLTRB(22, 20, 22, 24),
                  decoration: BoxDecoration(
                    color: cardColor,
                    borderRadius: BorderRadius.circular(24),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(
                          alpha: isDark ? 0.35 : 0.08,
                        ),
                        blurRadius: 28,
                        offset: const Offset(0, 8),
                      ),
                    ],
                  ),
                  child: _errorMessage != null
                      ? _buildErrorBody(textColor, subTextColor)
                      : _buildRecorderBody(
                          isDark: isDark,
                          textColor: textColor,
                          subTextColor: subTextColor,
                          accentGreen: accentGreen,
                        ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildErrorBody(Color textColor, Color subTextColor) => Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            _errorMessage!,
            style: TextStyle(color: textColor, fontSize: 15),
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 16),
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('关闭'),
          ),
        ],
      );

  Widget _buildRecorderBody({
    required bool isDark,
    required Color textColor,
    required Color subTextColor,
    required Color accentGreen,
  }) {
    final isRecording = _phase == _RecorderPhase.recording;
    final isPaused = _phase == _RecorderPhase.paused;
    final isConfirming = _phase == _RecorderPhase.confirming;
    final isSaving = _phase == _RecorderPhase.saving;

    final statusHint = isSaving
        ? '正在生成语音笔记…'
        : isConfirming
            ? '点击 ✓ 保存语音笔记'
            : isPaused
                ? '已暂停'
                : '录音中';

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // 顶部 REC • 与日期
        Row(
          children: [
            Text(
              'REC',
              style: TextStyle(
                color: textColor,
                fontSize: 15,
                fontWeight: FontWeight.w700,
                letterSpacing: 0.6,
              ),
            ),
            const SizedBox(width: 5),
            Container(
              width: 6,
              height: 6,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: isRecording
                    ? SettingsPalette.danger(context)
                    : subTextColor.withValues(alpha: 0.45),
              ),
            ),
          ],
        ),
        const SizedBox(height: 4),
        Text(
          _formatDate(DateTime.now()),
          style: TextStyle(
            color: subTextColor,
            fontSize: 13,
            fontFeatures: const [FontFeature.tabularFigures()],
          ),
        ),
        const SizedBox(height: 24),

        // 中部 120Hz 丝滑连续滚动波形图
        SizedBox(
          height: 132,
          child: RepaintBoundary(
            child: CustomPaint(
              painter: _ScrollingWavePainter(
                repaint: _waveRepaint,
                samples: _waveSamples,
                scrollFraction: () =>
                    (_scrollAccumMs / _samplePeriodMs).clamp(0.0, 1.0),
                liveLevel: () => _smoothedLevel.clamp(0.0, 1.0),
                isRecording: () => _phase == _RecorderPhase.recording,
                barColor:
                    isDark ? const Color(0xFFD5D9DE) : const Color(0xFF3A3F45),
                placeholderColor:
                    isDark ? const Color(0xFF3E444B) : const Color(0xFFBDC3C9),
                cursorColor: accentGreen,
              ),
            ),
          ),
        ),
        const SizedBox(height: 28),

        // 底部计时 + 双圆形操作按钮
        Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  ValueListenableBuilder<int>(
                    valueListenable: _elapsedSeconds,
                    builder: (_, sec, __) => Text(
                      _formatClockSeconds(sec),
                      style: TextStyle(
                        color: textColor,
                        fontSize: 38,
                        fontWeight: FontWeight.w700,
                        height: 1.05,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    statusHint,
                    style: TextStyle(
                      color: subTextColor,
                      fontSize: 13,
                    ),
                  ),
                ],
              ),
            ),
            if (isConfirming || isSaving) ...[
              _CircleActionButton(
                backgroundColor:
                    isDark ? const Color(0xFF3E2626) : const Color(0xFF3D2424),
                iconColor: const Color(0xFFE66B6B),
                icon: Icons.close_rounded,
                onTap: isSaving ? null : _discardAndClose,
              ),
              const SizedBox(width: 14),
              _CircleActionButton(
                backgroundColor: accentGreen,
                iconColor: Colors.white,
                icon: Icons.check_rounded,
                loading: isSaving,
                onTap: isSaving ? null : _confirmAndSave,
              ),
            ] else ...[
              _CircleActionButton(
                backgroundColor:
                    isDark ? const Color(0xFF31363C) : const Color(0xFF22252A),
                iconColor: Colors.white,
                icon: isPaused ? Icons.play_arrow_rounded : Icons.pause_rounded,
                onTap: _phase == _RecorderPhase.starting ? null : _togglePause,
              ),
              const SizedBox(width: 14),
              _CircleActionButton(
                backgroundColor: accentGreen,
                iconColor: Colors.white,
                icon: Icons.stop_rounded,
                onTap:
                    _phase == _RecorderPhase.starting ? null : _stopToConfirm,
              ),
            ],
          ],
        ),
      ],
    );
  }
}

class _CircleActionButton extends StatelessWidget {
  const _CircleActionButton({
    required this.backgroundColor,
    required this.iconColor,
    required this.icon,
    required this.onTap,
    this.loading = false,
  });

  final Color backgroundColor;
  final Color iconColor;
  final IconData icon;
  final VoidCallback? onTap;
  final bool loading;

  @override
  Widget build(BuildContext context) => GestureDetector(
        onTap: onTap,
        child: Container(
          width: 56,
          height: 56,
          decoration: BoxDecoration(
            color: onTap == null && !loading
                ? backgroundColor.withValues(alpha: 0.45)
                : backgroundColor,
            shape: BoxShape.circle,
          ),
          alignment: Alignment.center,
          child: loading
              ? const SizedBox(
                  width: 22,
                  height: 22,
                  child: CircularProgressIndicator(
                    strokeWidth: 2.4,
                    color: Colors.white,
                  ),
                )
              : Icon(icon, color: iconColor, size: 28),
        ),
      );
}

class _ScrollingWavePainter extends CustomPainter {
  const _ScrollingWavePainter({
    required super.repaint,
    required this.samples,
    required this.scrollFraction,
    required this.liveLevel,
    required this.isRecording,
    required this.barColor,
    required this.placeholderColor,
    required this.cursorColor,
  });

  final List<double> samples;
  final double Function() scrollFraction;
  final double Function() liveLevel;
  final bool Function() isRecording;
  final Color barColor;
  final Color placeholderColor;
  final Color cursorColor;

  @override
  void paint(Canvas canvas, Size size) {
    final midX = size.width * 0.5;
    final midY = size.height * 0.5;
    const barStep = 5.5;
    const barWidth = 2.0;
    final frac = isRecording() ? scrollFraction() : 0.0;

    final recordedPaint = Paint()
      ..color = barColor
      ..strokeWidth = barWidth
      ..strokeCap = StrokeCap.round;

    final placeholderPaint = Paint()
      ..color = placeholderColor
      ..strokeWidth = barWidth
      ..strokeCap = StrokeCap.round;

    // 紧贴游标左侧的新生波形条（随 frac 0→1 顺滑长出）
    if (isRecording() && frac > 0.05) {
      final x = midX - 8 - frac * barStep;
      final level = liveLevel();
      final targetHalfH =
          (5.0 + level * (size.height * 0.36)).clamp(5.0, size.height * 0.40);
      final halfH = 5.0 + (targetHalfH - 5.0) * frac;
      canvas.drawLine(
        Offset(x, midY - halfH),
        Offset(x, midY + halfH),
        recordedPaint,
      );
    }

    // 左侧：已录制波形（亚像素级连续向左滑动 + 左边缘渐隐）
    final leftSlots = ((midX - 6) / barStep).ceil() + 1;
    for (var i = 0; i < leftSlots; i++) {
      final sampleIndex = samples.length - 1 - i;
      if (sampleIndex < 0) {
        break;
      }
      final x = midX - 8 - (i + 1 + frac) * barStep;
      if (x < 2) {
        break;
      }
      final level = samples[sampleIndex];
      final halfH =
          (5.0 + level * (size.height * 0.36)).clamp(5.0, size.height * 0.40);
      final fade = ((x - 2) / 20.0).clamp(0.0, 1.0);
      recordedPaint.color = barColor.withValues(alpha: fade);
      canvas.drawLine(
        Offset(x, midY - halfH),
        Offset(x, midY + halfH),
        recordedPaint,
      );
    }

    // 右侧：待录占位短竖线
    final rightSlots = ((size.width - midX - 10) / barStep).floor();
    for (var i = 0; i < rightSlots; i++) {
      final x = midX + 8 + i * barStep;
      canvas.drawLine(
        Offset(x, midY - 6),
        Offset(x, midY + 6),
        placeholderPaint,
      );
    }

    // 中间绿色竖线 + 顶部小圆点
    final cursorPaint = Paint()
      ..color = cursorColor
      ..strokeWidth = 2.0
      ..strokeCap = StrokeCap.round;
    canvas.drawLine(
      Offset(midX, 8),
      Offset(midX, size.height - 8),
      cursorPaint,
    );
    canvas.drawCircle(
      Offset(midX, 8),
      3.8,
      Paint()..color = cursorColor,
    );
  }

  @override
  bool shouldRepaint(covariant _ScrollingWavePainter oldDelegate) =>
      oldDelegate.barColor != barColor ||
      oldDelegate.placeholderColor != placeholderColor ||
      oldDelegate.cursorColor != cursorColor ||
      !identical(oldDelegate.samples, samples);
}
