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
        _ownsPlayer = player == null {
    if (player != null) {
      _listen(player);
    }
  }

  static final RecordingPlaybackService instance = RecordingPlaybackService();

  AudioPlayer? _player;
  final bool _ownsPlayer;
  Future<void> _opChain = Future<void>.value();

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

  /// 当前播放状态变化（包含播放/暂停/恢复/停止/切段，供 UI 刷新图标与进度）。
  Stream<String?> get currentChanges => _currentController.stream;

  final StreamController<Duration> _positionController =
      StreamController<Duration>.broadcast(sync: true);

  /// 进度变化。
  Stream<Duration> get positionChanges => _positionController.stream;

  bool _listened = false;
  StreamSubscription<PlayerState>? _stateSub;
  StreamSubscription<Duration>? _positionSub;
  StreamSubscription<Duration>? _durationSub;
  StreamSubscription<void>? _completeSub;

  void _emitCurrent() {
    if (!_currentController.isClosed) {
      _currentController.add(_currentId);
    }
  }

  Future<T> _serialize<T>(Future<T> Function() action) {
    final next = _opChain.then((_) => action());
    _opChain = next.then<void>((_) {}, onError: (Object _) {});
    return next;
  }

  void _listen(AudioPlayer p) {
    if (_listened) {
      return;
    }
    _listened = true;
    _stateSub = p.onPlayerStateChanged.listen((s) {
      final wasPlaying = _isPlaying;
      final wasPaused = _isPaused;
      _isPlaying = s == PlayerState.playing;
      if (s == PlayerState.paused) {
        _isPaused = true;
      } else if (s == PlayerState.playing ||
          s == PlayerState.completed ||
          s == PlayerState.stopped) {
        _isPaused = false;
      }
      if (wasPlaying != _isPlaying || wasPaused != _isPaused) {
        _emitCurrent();
      }
    });
    _positionSub = p.onPositionChanged.listen((pos) {
      _position = pos;
      if (!_positionController.isClosed) {
        _positionController.add(pos);
      }
    });
    _durationSub = p.onDurationChanged.listen((d) => _duration = d);
    _completeSub = p.onPlayerComplete.listen((_) {
      _isPlaying = false;
      _isPaused = false;
      _currentId = null;
      _position = Duration.zero;
      _emitCurrent();
    });
  }

  /// 播放一段录音的本地文件路径。播放另一段前会先停掉当前段。
  Future<void> play(String id, String path) =>
      _serialize(() => _playImpl(id, path));

  Future<void> _playImpl(String id, String path) async {
    final p = _ensurePlayer;
    try {
      await p.stop();
      _error = null;
      _currentId = id;
      _position = Duration.zero;
      _isPaused = false;
      await p.play(DeviceFileSource(path));
      _isPlaying = true;
      _emitCurrent();
    } on Object catch (e) {
      _error = e.toString();
      _isPlaying = false;
      _isPaused = false;
      _currentId = null;
      _position = Duration.zero;
      _emitCurrent();
    }
  }

  /// 点同一段时：在播 → 暂停；暂停中 → 继续。
  Future<void> toggle(String id, String path) => _serialize(() async {
        if (_currentId == id) {
          if (_isPlaying) {
            await _pauseImpl();
            return;
          }
          if (_isPaused) {
            await _resumeImpl();
            return;
          }
        }
        await _playImpl(id, path);
      });

  Future<void> pause() => _serialize(_pauseImpl);

  Future<void> _pauseImpl() async {
    await _player?.pause();
    _isPlaying = false;
    _isPaused = true;
    _emitCurrent();
  }

  Future<void> resume() => _serialize(_resumeImpl);

  Future<void> _resumeImpl() async {
    if (_isPaused) {
      await _player?.resume();
      _isPlaying = true;
      _isPaused = false;
      _emitCurrent();
    }
  }

  Future<void> stop() => _serialize(_stopImpl);

  Future<void> _stopImpl() async {
    await _player?.stop();
    _isPlaying = false;
    _isPaused = false;
    _currentId = null;
    _position = Duration.zero;
    _emitCurrent();
  }

  Future<void> seek(Duration position) => _serialize(() async {
        await _player?.seek(position);
        _position = position;
      });

  /// 离开页面或清空录音区时释放。
  Future<void> dispose() async {
    await stop();
    await _stateSub?.cancel();
    await _positionSub?.cancel();
    await _durationSub?.cancel();
    await _completeSub?.cancel();
    _stateSub = null;
    _positionSub = null;
    _durationSub = null;
    _completeSub = null;
    _listened = false;
    if (_ownsPlayer) {
      await _player?.dispose();
      _player = null;
    }
    await _currentController.close();
    await _positionController.close();
  }
}
