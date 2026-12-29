import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:inkpaper/services/local_speech_recognizer.dart';
import 'package:inkpaper/services/local_voice_input_service.dart';
import 'package:inkpaper/services/recording_transcriber.dart';
import 'package:inkpaper/services/sense_voice_recognizer.dart';

/// 后台 Isolate 中的离线语音识别引擎包装。
///
/// 将 80–160MB ONNX 权重加载、流式 PCM16 解码与离线 WAV 文件重新转写全部移出
/// UI 主 Isolate，消除 Android ANR / 掉帧与 Windows 桌面主线程冻结。
class VoiceIsolateSpeechEngine implements LocalSpeechEngine {
  VoiceIsolateSpeechEngine._(
    this._isolate,
    this._commandPort,
    this._responsePort,
  ) {
    _responseSub = _responsePort.listen(_onWorkerMessage);
  }

  final Isolate _isolate;
  final SendPort _commandPort;
  final ReceivePort _responsePort;
  late final StreamSubscription<Object?> _responseSub;

  int _nextToken = 1;
  bool _disposed = false;

  final Map<int, _IsolateSessionCallbacks> _sessions =
      <int, _IsolateSessionCallbacks>{};
  final Map<int, Completer<String>> _finishWaiters = <int, Completer<String>>{};
  final Map<int, Completer<String?>> _transcribeWaiters =
      <int, Completer<String?>>{};

  /// 在独立后台 Isolate 中加载离线语音引擎，加载完成后返回句柄；失败抛异常。
  static Future<VoiceIsolateSpeechEngine> spawn(
    VoiceEngineConfig config, {
    LocalSpeechEngine Function(VoiceEngineConfig config)? workerLoader,
  }) async {
    final readyPort = ReceivePort();
    final responsePort = ReceivePort();
    Isolate? isolate;
    try {
      isolate = await Isolate.spawn<_WorkerBootstrap>(
        _voiceWorkerMain,
        _WorkerBootstrap(
          config: config,
          readyPort: readyPort.sendPort,
          responsePort: responsePort.sendPort,
          workerLoader: workerLoader,
        ),
        debugName: 'InkPaperVoiceWorker',
      );

      final first = await readyPort.first;
      readyPort.close();

      if (first is SendPort) {
        return VoiceIsolateSpeechEngine._(isolate, first, responsePort);
      }
      responsePort.close();
      isolate.kill(priority: Isolate.immediate);
      final errorMessage = first is String ? first : '语音引擎后台初始化失败';
      throw StateError(errorMessage);
    } on Object {
      readyPort.close();
      responsePort.close();
      isolate?.kill(priority: Isolate.immediate);
      rethrow;
    }
  }

  /// 开启一条异步识别会话：所有 PCM16 解码在后台 Isolate 中执行，通过回调回传结果。
  VoiceIsolateSession beginAsyncSession({
    required void Function(String text, bool isFinal) onResult,
    void Function(Object error)? onError,
  }) {
    if (_disposed) {
      throw StateError('VoiceIsolateSpeechEngine 已释放');
    }
    final token = _nextToken++;
    _sessions[token] = _IsolateSessionCallbacks(
      onResult: onResult,
      onError: onError,
    );
    _commandPort.send(<Object?>['begin', token]);
    return VoiceIsolateSession._(this, token);
  }

  void _feed(int token, Uint8List pcm16) {
    if (_disposed || !_sessions.containsKey(token)) {
      return;
    }
    final transferable = TransferableTypedData.fromList(<Uint8List>[pcm16]);
    _commandPort.send(<Object?>['feed', token, transferable]);
  }

  Future<String> _finish(int token) {
    final existing = _finishWaiters[token];
    if (existing != null) {
      return existing.future;
    }
    if (_disposed || !_sessions.containsKey(token)) {
      return Future<String>.value('');
    }
    final completer = Completer<String>();
    _finishWaiters[token] = completer;
    _commandPort.send(<Object?>['finish', token]);
    return completer.future;
  }

  void _cancel(int token) {
    _sessions.remove(token);
    final waiter = _finishWaiters.remove(token);
    if (waiter != null && !waiter.isCompleted) {
      waiter.complete('');
    }
    if (!_disposed) {
      _commandPort.send(<Object?>['cancel', token]);
    }
  }

  /// 在后台 Isolate 中复用已加载权重转写整个 WAV 文件（零重新加载、零阻塞 UI）。
  Future<String?> transcribeFile(String path, {int chunkBytes = 3200}) {
    if (_disposed) {
      return Future<String?>.value();
    }
    final reqId = _nextToken++;
    final completer = Completer<String?>();
    _transcribeWaiters[reqId] = completer;
    _commandPort.send(<Object?>['transcribe', reqId, path, chunkBytes]);
    return completer.future;
  }

  void _onWorkerMessage(Object? raw) {
    if (raw is! List<Object?> || raw.length < 2) {
      return;
    }
    final kind = raw[0] as String?;
    final token = raw[1] as int?;
    if (kind == null || token == null) {
      return;
    }
    switch (kind) {
      case 'partial':
        final text = raw[2] as String? ?? '';
        _sessions[token]?.onResult(text, false);
        break;
      case 'final':
        final text = raw[2] as String? ?? '';
        _sessions[token]?.onResult(text, true);
        break;
      case 'finished':
        final text = raw[2] as String? ?? '';
        _sessions.remove(token);
        final waiter = _finishWaiters.remove(token);
        if (waiter != null && !waiter.isCompleted) {
          waiter.complete(text);
        }
        break;
      case 'session_error':
        final msg = raw[2] as String? ?? '语音识别失败';
        final callbacks = _sessions.remove(token);
        final waiter = _finishWaiters.remove(token);
        if (waiter != null && !waiter.isCompleted) {
          waiter.completeError(StateError(msg));
        }
        callbacks?.onError?.call(StateError(msg));
        break;
      case 'transcribed':
        final text = raw[2] as String?;
        final waiter = _transcribeWaiters.remove(token);
        if (waiter != null && !waiter.isCompleted) {
          waiter.complete(text);
        }
        break;
      case 'transcribe_error':
        final msg = raw[2] as String? ?? '离线转写失败';
        final waiter = _transcribeWaiters.remove(token);
        if (waiter != null && !waiter.isCompleted) {
          waiter.completeError(StateError(msg));
        }
        break;
    }
  }

  @override
  LocalSpeechEngineSession beginSession() {
    throw UnsupportedError(
      'VoiceIsolateSpeechEngine 仅支持异步会话（beginAsyncSession）',
    );
  }

  @override
  void dispose() {
    if (_disposed) {
      return;
    }
    _disposed = true;
    for (final waiter in _finishWaiters.values) {
      if (!waiter.isCompleted) {
        waiter.complete('');
      }
    }
    _finishWaiters.clear();
    for (final waiter in _transcribeWaiters.values) {
      if (!waiter.isCompleted) {
        waiter.complete(null);
      }
    }
    _transcribeWaiters.clear();
    _sessions.clear();
    try {
      _commandPort.send(const <Object?>['dispose']);
    } on Object {
      // 忽略已退出的工作线程发送失败。
    }
    unawaited(_responseSub.cancel());
    _responsePort.close();
    // 给后台 Isolate 一点时间优雅释放 sherpa 原生指针，再兜底回收。
    Future<void>.delayed(const Duration(seconds: 2), () {
      try {
        _isolate.kill();
      } on Object {
        // 已退出。
      }
    });
  }
}

/// 指向后台 Isolate 内单条识别流的轻量句柄。
class VoiceIsolateSession {
  VoiceIsolateSession._(this._owner, this._token);

  final VoiceIsolateSpeechEngine _owner;
  final int _token;
  bool _closed = false;

  void feed(Uint8List pcm16) {
    if (_closed || pcm16.isEmpty) {
      return;
    }
    _owner._feed(_token, pcm16);
  }

  Future<String> finish() {
    if (_closed) {
      return Future<String>.value('');
    }
    _closed = true;
    return _owner._finish(_token);
  }

  void cancel() {
    if (_closed) {
      return;
    }
    _closed = true;
    _owner._cancel(_token);
  }
}

class _IsolateSessionCallbacks {
  const _IsolateSessionCallbacks({
    required this.onResult,
    this.onError,
  });

  final void Function(String text, bool isFinal) onResult;
  final void Function(Object error)? onError;
}

class _WorkerBootstrap {
  const _WorkerBootstrap({
    required this.config,
    required this.readyPort,
    required this.responsePort,
    this.workerLoader,
  });

  final VoiceEngineConfig config;
  final SendPort readyPort;
  final SendPort responsePort;
  final LocalSpeechEngine Function(VoiceEngineConfig config)? workerLoader;
}

LocalSpeechEngine _loadNativeEngineInWorker(VoiceEngineConfig config) {
  if (config.isSenseVoice) {
    final vadPath = config.vadModelPath;
    if (vadPath == null || vadPath.isEmpty) {
      throw StateError('多语言模型缺少 Silero VAD 权重');
    }
    return SherpaSenseVoiceSpeechEngine.load(
      modelDir: config.modelDir,
      vadModelPath: vadPath,
      language: config.language,
      numThreads: config.numThreads,
      sampleRate: config.sampleRate,
      vadThreshold: config.vadThreshold,
      vadMinSilenceDuration: config.vadMinSilenceDuration,
      vadMinSpeechDuration: config.vadMinSpeechDuration,
      vadMaxSpeechDuration: config.vadMaxSpeechDuration,
    );
  }
  return SherpaOnlineSpeechEngine.loadWithFiles(
    modelDir: config.modelDir,
    files: config.files,
    numThreads: config.numThreads,
    sampleRate: config.sampleRate,
  );
}

void _voiceWorkerMain(_WorkerBootstrap bootstrap) {
  final LocalSpeechEngine engine;
  try {
    final loader = bootstrap.workerLoader;
    engine = loader != null
        ? loader(bootstrap.config)
        : _loadNativeEngineInWorker(bootstrap.config);
  } on Object catch (e) {
    bootstrap.readyPort.send(e.toString());
    return;
  }

  final commandPort = ReceivePort();
  final responsePort = bootstrap.responsePort;
  final sessions = <int, LocalSpeechEngineSession>{};

  void freeSession(int token) {
    final session = sessions.remove(token);
    if (session != null) {
      try {
        session.free();
      } on Object {
        // 忽略释放异常。
      }
    }
  }

  bootstrap.readyPort.send(commandPort.sendPort);

  commandPort.listen((Object? raw) {
    if (raw is! List<Object?> || raw.isEmpty) {
      return;
    }
    final cmd = raw[0] as String?;
    switch (cmd) {
      case 'begin':
        final token = raw[1]! as int;
        try {
          freeSession(token);
          sessions[token] = engine.beginSession();
        } on Object catch (e) {
          responsePort.send(<Object?>['session_error', token, e.toString()]);
        }
        break;
      case 'feed':
        final token = raw[1]! as int;
        final transferable = raw[2]! as TransferableTypedData;
        final session = sessions[token];
        if (session == null) {
          break;
        }
        try {
          final pcm = transferable.materialize().asUint8List();
          session.acceptPcm16(pcm);
          if (session.isEndpoint) {
            final finalText = session.takeFinalAndReset();
            if (finalText.isNotEmpty) {
              responsePort.send(<Object?>['final', token, finalText]);
            }
          } else {
            final partial = session.text;
            if (partial.isNotEmpty) {
              responsePort.send(<Object?>['partial', token, partial]);
            }
          }
        } on Object catch (e) {
          freeSession(token);
          responsePort.send(<Object?>['session_error', token, e.toString()]);
        }
        break;
      case 'finish':
        final token = raw[1]! as int;
        final session = sessions.remove(token);
        if (session == null) {
          responsePort.send(<Object?>['finished', token, '']);
          break;
        }
        try {
          session.inputFinished();
          var text = session.takeFinalAndReset();
          if (text.isEmpty) {
            text = session.text;
          }
          responsePort.send(<Object?>['finished', token, text]);
        } on Object catch (e) {
          responsePort.send(<Object?>['session_error', token, e.toString()]);
        } finally {
          try {
            session.free();
          } on Object {
            // 忽略释放异常。
          }
        }
        break;
      case 'cancel':
        final token = raw[1]! as int;
        freeSession(token);
        break;
      case 'transcribe':
        final reqId = raw[1]! as int;
        final path = raw[2]! as String;
        final chunkBytes = raw[3]! as int;
        try {
          final file = File(path);
          if (!file.existsSync()) {
            responsePort.send(<Object?>['transcribed', reqId, null]);
            break;
          }
          final pcm = extractPcm16(file.readAsBytesSync());
          if (pcm == null) {
            responsePort.send(<Object?>['transcribed', reqId, null]);
            break;
          }
          final text = RecordingTranscriber(
            engine: engine,
            chunkBytes: chunkBytes,
          ).transcribePcm16(pcm);
          responsePort.send(<Object?>['transcribed', reqId, text]);
        } on Object catch (e) {
          responsePort.send(<Object?>['transcribe_error', reqId, e.toString()]);
        }
        break;
      case 'dispose':
        for (final token in sessions.keys.toList()) {
          freeSession(token);
        }
        try {
          engine.dispose();
        } on Object {
          // 忽略释放异常。
        }
        commandPort.close();
        break;
    }
  });
}
