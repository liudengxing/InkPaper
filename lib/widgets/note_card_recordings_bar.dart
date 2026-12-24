import 'dart:async';

import 'package:flutter/material.dart';
import 'package:inkpaper/models/note_recording.dart';
import 'package:inkpaper/services/note_recording_repository.dart';
import 'package:inkpaper/services/recording_playback_service.dart';
import 'package:inkpaper/services/recording_storage_service.dart';

/// 首页笔记卡片录音列表轻量缓存：避免每帧/每次滚动重复查 SQLite。
class NoteRecordingsCache {
  static final Map<String, List<NoteRecording>> _cache =
      <String, List<NoteRecording>>{};
  static final ValueNotifier<int> version = ValueNotifier<int>(0);

  static List<NoteRecording>? peek(String noteId) => _cache[noteId];

  static Future<List<NoteRecording>> load(
    String noteId, {
    NoteRecordingRepository? repository,
  }) async {
    final hit = _cache[noteId];
    if (hit != null) {
      return hit;
    }
    try {
      final repo = repository ?? NoteRecordingRepository();
      final list = await repo.listForNote(noteId);
      _cache[noteId] = list;
      return list;
    } on Object {
      return const <NoteRecording>[];
    }
  }

  static void invalidate(String noteId) {
    _cache.remove(noteId);
    version.value++;
  }

  static void clear() {
    _cache.clear();
    version.value++;
  }
}

/// 首页笔记卡片内的紧凑录音播放条（浮墨风格：▶ ━━━●━━━ 00:06）。
class NoteCardRecordingsBar extends StatefulWidget {
  const NoteCardRecordingsBar({
    required this.noteId,
    this.hasTextAbove = false,
    super.key,
  });

  final String noteId;
  final bool hasTextAbove;

  @override
  State<NoteCardRecordingsBar> createState() => _NoteCardRecordingsBarState();
}

class _NoteCardRecordingsBarState extends State<NoteCardRecordingsBar> {
  List<NoteRecording> _recordings = const <NoteRecording>[];
  final RecordingPlaybackService _playback = RecordingPlaybackService.instance;
  final RecordingStorageService _storage = RecordingStorageService();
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
    _load();
  }

  @override
  void didUpdateWidget(covariant NoteCardRecordingsBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.noteId != widget.noteId) {
      _load();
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
    _load();
  }

  Future<void> _load() async {
    final cached = NoteRecordingsCache.peek(widget.noteId);
    if (cached != null) {
      if (mounted) {
        setState(() => _recordings = cached);
      }
      return;
    }
    final list = await NoteRecordingsCache.load(widget.noteId);
    if (!mounted) {
      return;
    }
    if (list.isNotEmpty || _recordings.isNotEmpty) {
      setState(() => _recordings = list);
    }
  }

  Future<void> _togglePlay(NoteRecording r) async {
    if (_playback.currentId == r.recordingId) {
      await _playback.stop();
      return;
    }
    final file = await _storage.fileFor(r.relativePath);
    if (!await file.exists()) {
      return;
    }
    await _playback.toggle(r.recordingId, file.path);
  }

  String _formatDuration(int ms) {
    final sec = (ms / 1000).round().clamp(0, 35999);
    final m = (sec ~/ 60).toString().padLeft(2, '0');
    final s = (sec % 60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  @override
  Widget build(BuildContext context) {
    if (_recordings.isEmpty) {
      return const SizedBox.shrink();
    }
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final bgColor = isDark ? const Color(0xFF25292E) : const Color(0xFFF5F6F7);
    final iconColor =
        isDark ? const Color(0xFFE5E8EC) : const Color(0xFF1F2329);
    final trackColor =
        isDark ? const Color(0xFF3E444B) : const Color(0xFFDFE3E8);
    final activeColor = Theme.of(context).colorScheme.primary;
    final timeColor =
        isDark ? const Color(0xFF9AA2AC) : const Color(0xFF8E959E);

    return Padding(
      padding: EdgeInsets.only(top: widget.hasTextAbove ? 10 : 2),
      child: Column(
        children: [
          for (var i = 0; i < _recordings.length; i++) ...[
            if (i > 0) const SizedBox(height: 8),
            _buildRow(
              _recordings[i],
              bgColor: bgColor,
              iconColor: iconColor,
              trackColor: trackColor,
              activeColor: activeColor,
              timeColor: timeColor,
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildRow(
    NoteRecording r, {
    required Color bgColor,
    required Color iconColor,
    required Color trackColor,
    required Color activeColor,
    required Color timeColor,
  }) {
    final isPlaying = _playback.currentId == r.recordingId;
    final totalMs = r.durationMs > 0 ? r.durationMs : 1000;
    final progress = isPlaying
        ? (_playback.position.inMilliseconds / totalMs).clamp(0.0, 1.0)
        : 0.0;
    final displayMs =
        isPlaying ? _playback.position.inMilliseconds : r.durationMs;

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => _togglePlay(r),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: BoxDecoration(
          color: bgColor,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Row(
          children: [
            Icon(
              isPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded,
              color: iconColor,
              size: 22,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: LayoutBuilder(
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
          ],
        ),
      ),
    );
  }
}
