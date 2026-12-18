import 'dart:async';

import 'package:audioplayers/audioplayers.dart';

/// 单段录音的试听播放器。
///
/// 设计依据《本地语音识别与模型插件方案》5.2：
/// 「优先复用 audioplayers，全局同时只播放一段，离开页面或删除当前段时释放播放器」。
///
/// 全局单例：同一时刻只有一段录音在播，播放新的一段时间会先停掉正在播的那段。
class RecordingPlaybackService {
  RecordingPlaybackService({AudioPlayer? player})
      : _player = player,
        _ownsPlayer = player == null;

  static final RecordingPlaybackService instance = RecordingPlaybackService();

  AudioPlayer? _player;
  final bool _ownsPlayer;

  AudioPlayer get _ensurePlayer {
    final p = _player;
    if (p != null) {
      return p;
    }
    final created = AudioPlayer();
    _player = created;
    _listen(created);
    return created;
  }

  /// 当前正在播放（或已暂停）的录音 id；null = 空闲。
  String? _currentId;
  String? get currentId => _currentId;

  String? _error;
  String? get error => _error;

  bool _isPlaying = false;
  bool get isPlaying => _isPlaying;

  bool _isPaused = false;
  bool get isPaused => _isPaused;

  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;
  Duration get position => _position;
  Duration get duration => _duration;

  /// 当前录音是否在播（供 UI 按 id 判断按钮状态）。
  bool isPlayingId(String id) => _currentId == id && _isPlaying;

  final StreamController<String?> _currentController =
      StreamController<String?>.broadcast(sync: true);

  /// 当前播放中的录音 id 变化（null = 停止）。
  Stream<String?> get currentChanges => _currentController.stream;

  final StreamController<Duration> _positionController =
      StreamController<Duration>.broadcast(sync: true);

  /// 进度变化。
  Stream<Duration> get positionChanges => _positionController.stream;

  bool _listened = false;

  void _listen(AudioPlayer p) {
    if (_listened) {
      return;
    }
    _listened = true;
    p.onPlayerStateChanged.listen((s) {
      _isPlaying = s == PlayerState.playing;
      if (s == PlayerState.completed || s == PlayerState.stopped) {
        _isPaused = false;
      }
    });
    p.onPositionChanged.listen((pos) {
      _position = pos;
      if (!_positionController.isClosed) {
        _positionController.add(pos);
      }
    });
    p.onDurationChanged.listen((d) => _duration = d);
    p.onPlayerComplete.listen((_) {
      _isPlaying = false;
      _isPaused = false;
      _currentId = null;
      if (!_currentController.isClosed) {
        _currentController.add(null);
      }
    });
  }

  /// 播放一段录音的本地文件路径。播放另一段前会先停掉当前段。
  Future<void> play(String id, String path) async {
    final p = _ensurePlayer;
    try {
      await p.stop();
      _currentId = id;
      _position = Duration.zero;
      _isPaused = false;
      await p.play(DeviceFileSource(path));
      _isPlaying = true;
      if (!_currentController.isClosed) {
        _currentController.add(id);
      }
    } on Object catch (e) {
      _error = e.toString();
      _isPlaying = false;
    }
  }

  /// 点同一段时：在播 → 暂停；暂停中 → 继续。
  Future<void> toggle(String id, String path) async {
    if (_currentId == id) {
      if (_isPlaying) {
        await pause();
        return;
      }
      if (_isPaused) {
        await resume();
        return;
      }
    }
    await play(id, path);
  }

  Future<void> pause() async {
    await _player?.pause();
    _isPlaying = false;
    _isPaused = true;
  }

  Future<void> resume() async {
    if (_isPaused) {
      await _player?.resume();
      _isPlaying = true;
      _isPaused = false;
    }
  }

  Future<void> stop() async {
    await _player?.stop();
    _isPlaying = false;
    _isPaused = false;
    _currentId = null;
    _position = Duration.zero;
    if (!_currentController.isClosed) {
      _currentController.add(null);
    }
  }

  Future<void> seek(Duration position) async {
    await _player?.seek(position);
    _position = position;
  }

  /// 离开页面或清空录音区时释放。
  Future<void> dispose() async {
    await stop();
    if (_ownsPlayer) {
      await _player?.dispose();
      _player = null;
    }
    await _currentController.close();
    await _positionController.close();
  }
}
