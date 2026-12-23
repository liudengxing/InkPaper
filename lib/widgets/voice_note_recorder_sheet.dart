import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/material.dart';
import 'package:inkpaper/providers/app_provider.dart';
import 'package:inkpaper/services/local_voice_input_service.dart';
import 'package:inkpaper/services/recording_service.dart';
import 'package:inkpaper/services/recording_storage_service.dart';
import 'package:inkpaper/services/recording_transcriber.dart';
import 'package:inkpaper/services/recording_writer.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:provider/provider.dart';

/// 独立语音笔记录制结果：返回已落盘的 WAV 附件元信息 +（可选）离线转写文字。
@immutable
class VoiceNoteRecorderResult {
  const VoiceNoteRecorderResult({
    required this.recordingId,
    required this.relativePath,
    required this.durationMs,
    required this.byteLength,
    required this.sha256,
    required this.transcribedText,
  });

  final String recordingId;
  final String relativePath;
  final int durationMs;
  final int byteLength;
  final String sha256;
  final String transcribedText;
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

class _VoiceNoteRecorderSheetState extends State<VoiceNoteRecorderSheet> {
  late final RecordingService _recordingService =
      widget.recordingService ?? RecordingService.instance;
  late final RecordingStorageService _storage =
      widget.storage ?? RecordingStorageService();

  _RecorderPhase _phase = _RecorderPhase.starting;
  final List<double> _waveSamples = <double>[];
  String? _recordingId;
  File? _wavFile;
  RecordingWriter? _writer;
  StreamSubscription<RecordingChunk>? _chunkSub;
  StreamSubscription<double>? _levelSub;
  Timer? _clockTimer;
  int _elapsedMs = 0;
  bool _writeQueueClosed = false;
  Future<void> _writeChain = Future<void>.value();
  String? _errorMessage;

  @override
  void initState() {
    super.initState();
    unawaited(_startRecording());
  }

  @override
  void dispose() {
    _clockTimer?.cancel();
    _chunkSub?.cancel();
    _levelSub?.cancel();
    super.dispose();
  }

  Future<void> _startRecording() async {
    try {
      var perm = await Permission.microphone.status;
      if (!perm.isGranted) {
        perm = await Permission.microphone.request();
      }
      if (!perm.isGranted) {
        if (!mounted) {
          return;
        }
        setState(() {
          _errorMessage = '需要麦克风权限才能录制语音笔记';
        });
        return;
      }

      final id = 'rec-${DateTime.now().microsecondsSinceEpoch}';
      final file = await _storage.newRecordingFile(id);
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

      _recordingId = id;
      _wavFile = file;
      _writer = writer;
      _writeQueueClosed = false;
      _writeChain = Future<void>.value();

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
      });

      _levelSub = _recordingService.levels.listen((level) {
        if (!mounted || _phase != _RecorderPhase.recording) {
          return;
        }
        setState(() {
          _waveSamples.add(level.clamp(0.0, 1.0));
          if (_waveSamples.length > 160) {
            _waveSamples.removeAt(0);
          }
        });
      });

      final session = await _recordingService.start();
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
        setState(() {
          _elapsedMs = _recordingService.elapsed.inMilliseconds;
        });
      });

      if (!mounted) {
        await _cleanupTempRecording();
        return;
      }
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
      setState(() {
        _elapsedMs = _recordingService.elapsed.inMilliseconds;
        _phase = _RecorderPhase.paused;
      });
    } else if (_phase == _RecorderPhase.paused) {
      _recordingService.resume();
      setState(() {
        _phase = _RecorderPhase.recording;
      });
    }
  }

  Future<void> _stopToConfirm() async {
    if (_phase != _RecorderPhase.recording && _phase != _RecorderPhase.paused) {
      return;
    }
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
    if (!mounted) {
      return;
    }
    setState(() {
      _phase = _RecorderPhase.confirming;
    });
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
    final config = Provider.of<AppProvider>(context, listen: false).appConfig;
    final id = _recordingId;
    final file = _wavFile;
    if (id == null || file == null || !await file.exists()) {
      await _discardAndClose();
      return;
    }
    setState(() {
      _phase = _RecorderPhase.saving;
    });

    var transcribedText = '';
    try {
      if (config.localSpeechEnabled) {
        final service = LocalVoiceInputService.sharedFor(config.voiceModelId);
        final engine = await service.ensureEngine();
        if (engine != null) {
          final text = await RecordingTranscriber(engine: engine)
              .transcribeFile(file.path)
              .timeout(const Duration(seconds: 20), onTimeout: () => '');
          transcribedText = (text ?? '').trim();
        }
      }
    } on Object catch (e) {
      debugPrint('VoiceNoteRecorderSheet: 离线转写跳过 $e');
    }

    final byteLength = await file.length();
    final sha256 = await _storage.sha256Of(file);
    final result = VoiceNoteRecorderResult(
      recordingId: id,
      relativePath: RecordingStorageService.relativePathFor(id),
      durationMs: _elapsedMs > 0 ? _elapsedMs : 1000,
      byteLength: byteLength,
      sha256: sha256,
      transcribedText: transcribedText,
    );
    if (mounted) {
      Navigator.of(context).pop(result);
    }
  }

  String _formatDate(DateTime dt) {
    final y = dt.year.toString();
    final m = dt.month.toString().padLeft(2, '0');
    final d = dt.day.toString().padLeft(2, '0');
    return '$y-$m-$d';
  }

  String _formatClock(int ms) {
    final sec = (ms / 1000).floor();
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
    const accentGreen = Color(0xFF2DC071);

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
            // 毛玻璃全屏遮罩
            Positioned.fill(
              child: BackdropFilter(
                filter: ImageFilter.blur(sigmaX: 14, sigmaY: 14),
                child: Container(
                  color: isDark
                      ? Colors.black.withValues(alpha: 0.45)
                      : Colors.white.withValues(alpha: 0.55),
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
                    ? const Color(0xFFE5484D)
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

        // 中部滚动波形图
        SizedBox(
          height: 132,
          child: CustomPaint(
            painter: _ScrollingWavePainter(
              samples: _waveSamples,
              barColor:
                  isDark ? const Color(0xFFD5D9DE) : const Color(0xFF3A3F45),
              placeholderColor:
                  isDark ? const Color(0xFF3E444B) : const Color(0xFFBDC3C9),
              cursorColor: accentGreen,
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
                  Text(
                    _formatClock(_elapsedMs),
                    style: TextStyle(
                      color: textColor,
                      fontSize: 38,
                      fontWeight: FontWeight.w700,
                      height: 1.05,
                      fontFeatures: const [FontFeature.tabularFigures()],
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
    required this.samples,
    required this.barColor,
    required this.placeholderColor,
    required this.cursorColor,
  });

  final List<double> samples;
  final Color barColor;
  final Color placeholderColor;
  final Color cursorColor;

  @override
  void paint(Canvas canvas, Size size) {
    final midX = size.width * 0.5;
    final midY = size.height * 0.5;
    const barStep = 5.5;
    const barWidth = 2.0;

    final recordedPaint = Paint()
      ..color = barColor
      ..strokeWidth = barWidth
      ..strokeCap = StrokeCap.round;

    final placeholderPaint = Paint()
      ..color = placeholderColor
      ..strokeWidth = barWidth
      ..strokeCap = StrokeCap.round;

    // 左侧：已录制波形（从中间游标向左铺开）
    final leftSlots = ((midX - 10) / barStep).floor();
    for (var i = 0; i < leftSlots; i++) {
      final sampleIndex = samples.length - 1 - i;
      if (sampleIndex < 0) {
        break;
      }
      final x = midX - 8 - i * barStep;
      final level = samples[sampleIndex];
      final halfH = (6.0 + math.sqrt(level) * (size.height * 0.40))
          .clamp(6.0, size.height * 0.44);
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
  bool shouldRepaint(covariant _ScrollingWavePainter oldDelegate) => true;
}
