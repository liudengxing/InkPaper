import 'dart:async';

import 'package:flutter/material.dart';
import 'package:inkpaper/models/note_recording.dart';
import 'package:inkpaper/services/local_voice_input_service.dart';
import 'package:inkpaper/services/note_recording_repository.dart';
import 'package:inkpaper/services/recording_playback_service.dart';
import 'package:inkpaper/services/recording_storage_service.dart';
import 'package:inkpaper/services/recording_transcriber.dart';
import 'package:inkpaper/widgets/note_card_recordings_bar.dart';
import 'package:inkpaper/widgets/settings_kit.dart';

/// 笔记详情里的「录音」区块：按录入顺序列出该笔记的每段录音，可试听、可单段删除。
///
/// 设计依据《本地语音识别与模型插件方案》1.1 第二条验收路径：
/// 「打开笔记，选择某段录音的『更多 → 删除这段录音』，确认，该段停止播放并移除，
/// 用户改过的文字逐字保留，其他录音、图片、标签和提醒完整」。
///
/// 方案 5.3「录音有效，识别失败或无字 → 试听、重新转写、手动补字、仅保存录音或放弃」：
/// 对「识别失败 / 无字 / 仅录音」的段提供「重新转写」——复用同一附件再走一遍识别，
/// 结果通过 [onRetranscribed] 交给编辑器插入正文。
class NoteRecordingsSection extends StatefulWidget {
  const NoteRecordingsSection({
    required this.noteId,
    this.showActions = true,
    this.repository,
    this.playback,
    this.storage,
    this.transcriberFactory,
    this.onRetranscribed,
    super.key,
  });

  final String noteId;

  /// 是否显示右侧「⋯」操作菜单（重新转写 / 删除这段录音）。
  /// 详情页只展示播放条（false），编辑页展示操作菜单（true）。
  final bool showActions;
  final NoteRecordingRepository? repository;
  final RecordingPlaybackService? playback;
  final RecordingStorageService? storage;

  /// 构造重新转写器（注入便于测试；默认用真实引擎）。
  /// 返回 null = 当前没有可用模型（按钮禁用 / 提示）。
  final RecordingTranscriber? Function()? transcriberFactory;

  /// 重新转写成功后回调：把识别文字交给编辑器插入正文。
  final void Function(NoteRecording recording, String text)? onRetranscribed;

  @override
  State<NoteRecordingsSection> createState() => _NoteRecordingsSectionState();
}

class _NoteRecordingsSectionState extends State<NoteRecordingsSection> {
  List<NoteRecording> _recordings = const [];
  bool _loading = true;

  /// 录音文件不可用（缺失/损坏）的 recordingId 集合。
  /// 方案 5.2：「录音缺失或损坏时正文仍可打开和修改。展示「录音文件不可用」，
  /// 支持从有效备份恢复或移除失效引用，避免每次打开都重试播放。」
  final Set<String> _missing = <String>{};

  /// 正在重新转写的 recordingId（防重复点击、显示进度）。
  final Set<String> _retranscribing = <String>{};

  late final NoteRecordingRepository _repo =
      widget.repository ?? NoteRecordingRepository();
  late final RecordingPlaybackService _playback =
      widget.playback ?? RecordingPlaybackService.instance;
  late final RecordingStorageService _storage =
      widget.storage ?? RecordingStorageService();

  StreamSubscription<String?>? _currentSub;
  StreamSubscription<Duration>? _positionSub;

  @override
  void initState() {
    super.initState();
    NoteRecordingsCache.version.addListener(_onCacheInvalidated);
    _currentSub = _playback.currentChanges.listen((_) {
      if (mounted && _recordings.isNotEmpty) {
        setState(() {});
      }
    });
    _positionSub = _playback.positionChanges.listen((_) {
      if (mounted &&
          _recordings.any((r) => r.recordingId == _playback.currentId)) {
        setState(() {});
      }
    });
    unawaited(_load());
  }

  @override
  void didUpdateWidget(covariant NoteRecordingsSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.noteId != widget.noteId) {
      _loading = true;
      unawaited(_load());
    }
  }

  @override
  void dispose() {
    NoteRecordingsCache.version.removeListener(_onCacheInvalidated);
    _currentSub?.cancel();
    _positionSub?.cancel();
    super.dispose();
  }

  void _onCacheInvalidated() {
    final target = NoteRecordingsCache.lastInvalidatedNoteId;
    if (target != null && target != widget.noteId) {
      return;
    }
    unawaited(_load());
  }

  Future<void> _load() async {
    final requestedNoteId = widget.noteId;
    List<NoteRecording> list;
    try {
      list = await _repo.listForNote(requestedNoteId);
    } on Object catch (e) {
      // 测试环境 / 数据库未初始化：静默当没有录音，别让整个详情页挂掉。
      debugPrint('NoteRecordingsSection: 读取录音失败 $e');
      list = const [];
    }
    // 逐段确认录音文件还在：缺失的段显示「录音文件不可用」而不是每次点播放才报错。
    final missing = <String>{};
    for (final r in list) {
      try {
        if (!await _storage.exists(r.relativePath)) {
          missing.add(r.recordingId);
        }
      } on Object catch (_) {
        missing.add(r.recordingId);
      }
    }
    if (!mounted || widget.noteId != requestedNoteId) {
      return;
    }
    setState(() {
      _recordings = list;
      _missing
        ..clear()
        ..addAll(missing);
      _loading = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    if (_loading || _recordings.isEmpty) {
      return const SizedBox.shrink();
    }
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final bgColor = isDark ? const Color(0xFF25292E) : const Color(0xFFF5F6F7);
    final iconColor =
        isDark ? const Color(0xFFE5E8EC) : const Color(0xFF1F2329);
    final trackColor =
        isDark ? const Color(0xFF3E444B) : const Color(0xFFDFE3E8);
    final activeColor = SettingsPalette.accent(context);
    final timeColor =
        isDark ? const Color(0xFF9AA2AC) : const Color(0xFF8E959E);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < _recordings.length; i++) ...[
          if (i > 0) const SizedBox(height: 8),
          _RecordingTile(
            key: ValueKey(_recordings[i].recordingId),
            recording: _recordings[i],
            bgColor: bgColor,
            iconColor: iconColor,
            trackColor: trackColor,
            activeColor: activeColor,
            timeColor: timeColor,
            showActions: widget.showActions,
            isPlaying: _playback.isPlayingId(_recordings[i].recordingId),
            position: _playback.currentId == _recordings[i].recordingId
                ? _playback.position
                : Duration.zero,
            isMissing: _missing.contains(_recordings[i].recordingId),
            isRetranscribing:
                _retranscribing.contains(_recordings[i].recordingId),
            onPlayTap: () => _togglePlay(_recordings[i]),
            onDelete: () => _confirmDelete(_recordings[i]),
            onRetranscribe: () => _retranscribe(_recordings[i]),
          ),
        ],
      ],
    );
  }

  Future<void> _togglePlay(NoteRecording r) async {
    // 已知缺失的段：不重试播放（方案 5.2「避免每次打开都重试播放」）。
    if (_missing.contains(r.recordingId)) {
      return;
    }
    final file = await _storage.fileFor(r.relativePath);
    if (!await file.exists()) {
      if (mounted) {
        setState(() => _missing.add(r.recordingId));
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
          const SnackBar(content: Text('录音文件不可用')),
        );
      }
      return;
    }
    await _playback.toggle(r.recordingId, file.path);
  }

  Future<void> _confirmDelete(NoteRecording r) async {
    final ok = await showSettingsConfirmDialog(
      context,
      title: '删除这段录音？',
      message: '只删除这一段的录音，文字内容和其他录音不受影响。',
      cancelLabel: '取消',
      confirmLabel: '删除',
      destructive: true,
    );
    if (ok != true || !mounted) {
      return;
    }
    await _doDelete(r);
  }

  Future<void> _doDelete(NoteRecording r) async {
    // 正在播这段 → 先停掉
    if (_playback.currentId == r.recordingId) {
      await _playback.stop();
    }
    await _repo.delete(r.recordingId);
    await _storage.delete(r.relativePath);
    NoteRecordingsCache.invalidate(widget.noteId);
    if (!mounted) {
      return;
    }
    setState(() {
      _recordings =
          _recordings.where((x) => x.recordingId != r.recordingId).toList();
    });
  }

  /// 方案 5.3「重新转写」：复用同一附件，把已落盘的录音再走一遍识别。
  Future<void> _retranscribe(NoteRecording r) async {
    if (_retranscribing.contains(r.recordingId)) {
      return;
    }
    final messenger = ScaffoldMessenger.maybeOf(context);
    final transcriber = widget.transcriberFactory?.call();
    if (transcriber == null) {
      messenger?.showSnackBar(
        const SnackBar(content: Text('当前没有可用的语音模型，无法重新转写')),
      );
      return;
    }
    if (_missing.contains(r.recordingId)) {
      messenger?.showSnackBar(
        const SnackBar(content: Text('录音文件不可用，无法重新转写')),
      );
      return;
    }
    final file = await _storage.fileFor(r.relativePath);
    if (!await file.exists()) {
      if (mounted) {
        setState(() => _missing.add(r.recordingId));
      }
      messenger?.showSnackBar(
        const SnackBar(content: Text('录音文件不可用，无法重新转写')),
      );
      return;
    }

    setState(() => _retranscribing.add(r.recordingId));
    String? text;
    try {
      text = await transcriber.transcribeFile(file.path);
    } on VoiceModelUnavailableException {
      if (mounted) {
        setState(() => _retranscribing.remove(r.recordingId));
      }
      messenger?.showSnackBar(
        const SnackBar(content: Text('当前没有可用的语音模型，请先在「语音模型」中下载')),
      );
      return;
    } on Object catch (e) {
      debugPrint('NoteRecordingsSection: 重新转写失败 $e');
      text = null;
    }
    if (!mounted) {
      return;
    }
    setState(() => _retranscribing.remove(r.recordingId));

    if (text == null) {
      messenger?.showSnackBar(
        const SnackBar(content: Text('重新转写失败，请稍后重试')),
      );
      return;
    }
    final trimmed = text.trim();
    if (trimmed.isEmpty) {
      messenger?.showSnackBar(
        const SnackBar(content: Text('这段录音没有识别出文字')),
      );
      return;
    }

    // 更新转写状态（复用同一附件，不新增录音）。
    final updated =
        r.copyWith(transcriptionStatus: NoteRecording.transcriptionStatusDone);
    try {
      await _repo.save(updated);
      if (mounted) {
        setState(() {
          _recordings = [
            for (final x in _recordings)
              if (x.recordingId == r.recordingId) updated else x,
          ];
        });
      }
    } on Object catch (e) {
      debugPrint('NoteRecordingsSection: 更新转写状态失败 $e');
    }
    if (!mounted) {
      return;
    }
    widget.onRetranscribed?.call(updated, trimmed);
  }
}

class _RecordingTile extends StatelessWidget {
  const _RecordingTile({
    required this.recording,
    required this.bgColor,
    required this.iconColor,
    required this.trackColor,
    required this.activeColor,
    required this.timeColor,
    required this.showActions,
    required this.isPlaying,
    required this.position,
    required this.isMissing,
    required this.isRetranscribing,
    required this.onPlayTap,
    required this.onDelete,
    required this.onRetranscribe,
    super.key,
  });

  final NoteRecording recording;
  final Color bgColor;
  final Color iconColor;
  final Color trackColor;
  final Color activeColor;
  final Color timeColor;
  final bool showActions;
  final bool isPlaying;
  final Duration position;
  final bool isMissing;
  final bool isRetranscribing;
  final VoidCallback onPlayTap;
  final VoidCallback onDelete;
  final VoidCallback onRetranscribe;

  String _formatDuration(int ms) {
    final sec = (ms / 1000).round().clamp(0, 35999);
    final m = (sec ~/ 60).toString().padLeft(2, '0');
    final s = (sec % 60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  @override
  Widget build(BuildContext context) {
    if (isMissing) {
      // 方案 5.2：录音缺失或损坏时正文仍可打开和修改，展示「录音文件不可用」，
      // 编辑态支持移除失效引用（已无可播放文件，不给播放按钮）。
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: bgColor,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Row(
          children: [
            Icon(
              Icons.report_problem_outlined,
              size: 20,
              color: SettingsPalette.danger(context),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                '录音文件不可用',
                style: TextStyle(fontSize: 13, color: timeColor),
              ),
            ),
            if (showActions)
              PopupMenuButton<String>(
                tooltip: '更多',
                padding: EdgeInsets.zero,
                onSelected: (v) {
                  if (v == 'delete') {
                    onDelete();
                  }
                },
                itemBuilder: (_) => const [
                  PopupMenuItem<String>(
                    value: 'delete',
                    child: Text('移除失效引用'),
                  ),
                ],
                child: SizedBox(
                  width: 24,
                  height: 22,
                  child: Center(
                    child: Icon(
                      Icons.more_horiz_rounded,
                      size: 18,
                      color: timeColor,
                    ),
                  ),
                ),
              ),
          ],
        ),
      );
    }

    final totalMs = recording.durationMs > 0 ? recording.durationMs : 1000;
    final progress =
        isPlaying ? (position.inMilliseconds / totalMs).clamp(0.0, 1.0) : 0.0;
    final displayMs =
        isPlaying ? position.inMilliseconds : recording.durationMs;

    final content = Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          Tooltip(
            message: isPlaying ? '停止' : '播放',
            child: Icon(
              isPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded,
              color: iconColor,
              size: 22,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: isRetranscribing
                ? Row(
                    children: [
                      const SizedBox(
                        width: 12,
                        height: 12,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        '转写中',
                        style: TextStyle(fontSize: 12.5, color: timeColor),
                      ),
                    ],
                  )
                : LayoutBuilder(
                    builder: (context, constraints) {
                      final width = constraints.maxWidth;
                      final dotX = (width * progress).clamp(0.0, width - 8);
                      return SizedBox(
                        height: 12,
                        child: Stack(
                          alignment: Alignment.centerLeft,
                          children: [
                            Container(
                              height: 2.5,
                              decoration: BoxDecoration(
                                color: trackColor,
                                borderRadius: BorderRadius.circular(2),
                              ),
                            ),
                            if (progress > 0)
                              Container(
                                width: width * progress,
                                height: 2.5,
                                decoration: BoxDecoration(
                                  color: activeColor,
                                  borderRadius: BorderRadius.circular(2),
                                ),
                              ),
                            Positioned(
                              left: dotX,
                              child: Container(
                                width: 8,
                                height: 8,
                                decoration: BoxDecoration(
                                  color: isPlaying ? activeColor : timeColor,
                                  shape: BoxShape.circle,
                                ),
                              ),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
          ),
          const SizedBox(width: 12),
          Text(
            _formatDuration(displayMs),
            style: TextStyle(
              color: timeColor,
              fontSize: 12.5,
              fontFeatures: const [FontFeature.tabularFigures()],
            ),
          ),
          if (showActions) ...[
            const SizedBox(width: 6),
            PopupMenuButton<String>(
              tooltip: '更多',
              enabled: !isRetranscribing,
              padding: EdgeInsets.zero,
              onSelected: (v) {
                if (v == 'delete') {
                  onDelete();
                } else if (v == 'retranscribe') {
                  onRetranscribe();
                }
              },
              itemBuilder: (_) => const [
                PopupMenuItem<String>(
                  value: 'retranscribe',
                  child: Text('重新转写'),
                ),
                PopupMenuItem<String>(
                  value: 'delete',
                  child: Text('删除这段录音'),
                ),
              ],
              child: SizedBox(
                width: 24,
                height: 22,
                child: Center(
                  child: Icon(
                    Icons.more_horiz_rounded,
                    size: 18,
                    color: timeColor,
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onPlayTap,
      child: content,
    );
  }
}
