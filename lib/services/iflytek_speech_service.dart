import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:inkpaper/models/app_config_model.dart';
import 'package:inkpaper/services/recording_service.dart';
import 'package:web_socket_channel/io.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

/// 讯飞在线语音识别（WebSocket 实时听写）适配器。
///
/// 麦克风采集不再由本类持有：统一走 [RecordingService]（唯一的麦克风持有者，
/// PCM16 / 16 kHz / 单声道）。本类只负责讯飞协议（签名 URL、帧格式、结果解析）。
class IflytekSpeechService {
  IflytekSpeechService(this.config, {RecordingService? recordingService})
      : _recording = recordingService ?? RecordingService.instance;

  static const String _host = 'iat-api.xfyun.cn';
  static const String _path = '/v2/iat';
  static const String _baseUrl = 'wss://$_host$_path';

  final AppConfig config;
  final RecordingService _recording;
  WebSocketChannel? _channel;
  StreamSubscription<RecordingChunk>? _audioSubscription;
  StreamSubscription<dynamic>? _socketSubscription;
  StreamSubscription<double>? _levelSubscription;
  bool _isListening = false;
  String _lastText = '';

  /// VAD 判停 / 连接结束时回调一次「这一段说完了」，调用方据此把文本落库并复位 UI。
  ValueChanged<String>? _onDone;
  bool _doneEmitted = false;

  bool get isListening => _isListening;
  String get lastText => _lastText;

  /// 语音开关 + 三件套齐全即可用。
  ///
  /// 不再校验 `speechRecognitionMode`：系统识别已移除，老配置里残留的
  /// `'system'` 只用于兼容读取，不该把已经填好密钥的用户挡在门外。
  bool get isConfigured =>
      config.iflytekSpeechEnabled &&
      (config.iflytekAppId?.trim().isNotEmpty ?? false) &&
      (config.iflytekApiKey?.trim().isNotEmpty ?? false) &&
      (config.iflytekApiSecret?.trim().isNotEmpty ?? false);

  Future<bool> startListening({
    required ValueChanged<String> onResult,
    ValueChanged<String>? onError,
    ValueChanged<double>? onSoundLevel,
    ValueChanged<String>? onDone,
  }) async {
    if (_isListening) {
      return false;
    }
    if (!isConfigured) {
      onError?.call('讯飞语音识别未配置完整');
      return false;
    }

    try {
      _lastText = '';
      _onDone = onDone;
      _doneEmitted = false;
      _channel = IOWebSocketChannel.connect(_authenticatedUrl());
      _socketSubscription = _channel!.stream.listen(
        (message) => _handleMessage(message, onResult, onError),
        onError: (Object error) {
          onError?.call(error.toString());
          unawaited(stopListening());
        },
        onDone: () {
          _isListening = false;
          _emitDone();
        },
      );

      // 统一录音服务：只从它取 PCM16 / 16 kHz / 单声道 的音频块。
      final session = await _recording.start();
      if (session == null) {
        onError?.call(_recording.lastError ?? '没有麦克风权限');
        await stopListening();
        return false;
      }

      var isFirstFrame = true;
      _isListening = true;
      _audioSubscription = _recording.chunks.listen(
        (chunk) {
          if (!_isListening || _channel == null) {
            return;
          }
          final audioData = chunk.data;
          final frame = <String, dynamic>{
            'data': {
              'status': isFirstFrame ? 0 : 1,
              'format': 'audio/L16;rate=16000',
              'encoding': 'raw',
              'audio': base64Encode(audioData),
            },
          };
          if (isFirstFrame) {
            frame['common'] = {'app_id': config.iflytekAppId};
            frame['business'] = {
              'language': 'zh_cn',
              'domain': 'iat',
              'accent': 'mandarin',
              'vad_eos': 3000,
              'dwa': 'wpgs',
            };
          }
          _channel!.sink.add(jsonEncode(frame));
          isFirstFrame = false;
        },
        onError: (Object error) {
          onError?.call(error.toString());
        },
      );
      _levelSubscription = _recording.levels.listen(onSoundLevel ?? (_) {});
      return true;
    } on Object catch (e) {
      onError?.call(e.toString());
      await stopListening();
      return false;
    }
  }

  Future<void> stopListening() async {
    if (!_isListening && _channel == null) {
      return;
    }
    _isListening = false;
    try {
      await _audioSubscription?.cancel();
      _audioSubscription = null;
      await _levelSubscription?.cancel();
      _levelSubscription = null;
      await _recording.stop();
      _channel?.sink.add(
        jsonEncode({
          'data': {
            'status': 2,
            'format': 'audio/L16;rate=16000',
            'encoding': 'raw',
            'audio': '',
          },
        }),
      );
      await Future<void>.delayed(const Duration(milliseconds: 120));
      await _socketSubscription?.cancel();
      _socketSubscription = null;
      await _channel?.sink.close();
      _channel = null;
    } on Object catch (e) {
      debugPrint('讯飞语音识别停止失败: $e');
    }
  }

  Future<bool> testConnection() async {
    if (!isConfigured) {
      return false;
    }
    WebSocketChannel? channel;
    try {
      channel = IOWebSocketChannel.connect(_authenticatedUrl());
      await channel.ready.timeout(const Duration(seconds: 8));
      await channel.sink.close();
      return true;
    } on Object catch (e) {
      debugPrint('讯飞语音识别连接测试失败: $e');
      await channel?.sink.close();
      return false;
    }
  }

  Uri _authenticatedUrl() {
    final date = HttpDate.format(DateTime.now().toUtc());
    final signatureOrigin = 'host: $_host\ndate: $date\nGET $_path HTTP/1.1';
    final hmacSha256 = Hmac(
      sha256,
      utf8.encode(config.iflytekApiSecret!.trim()),
    );
    final signature = base64Encode(
      hmacSha256.convert(utf8.encode(signatureOrigin)).bytes,
    );
    final authorizationOrigin =
        'api_key="${config.iflytekApiKey!.trim()}", algorithm="hmac-sha256", headers="host date request-line", signature="$signature"';

    return Uri.parse(_baseUrl).replace(
      queryParameters: {
        'authorization': base64Encode(utf8.encode(authorizationOrigin)),
        'date': date,
        'host': _host,
      },
    );
  }

  void _handleMessage(
    Object? message,
    ValueChanged<String> onResult,
    ValueChanged<String>? onError,
  ) {
    if (message is! String) {
      return;
    }
    try {
      final data = jsonDecode(message) as Map<String, dynamic>;
      final code = data['code'] as int? ?? 0;
      if (code != 0) {
        onError?.call(data['message']?.toString() ?? '讯飞语音识别失败');
        unawaited(stopListening());
        return;
      }

      final text = _parseText(data);
      if (text.isNotEmpty) {
        _lastText = text;
        onResult(_lastText);
      }

      final status = (data['data'] as Map?)?['status'];
      if (status == 2) {
        _emitDone();
        unawaited(stopListening());
      }
    } on Object catch (e) {
      onError?.call('讯飞语音结果解析失败: $e');
    }
  }

  /// 只通知一次「这一段结束」，避免「VAD 判停」和「连接关闭」重复回调。
  void _emitDone() {
    if (_doneEmitted) {
      return;
    }
    _doneEmitted = true;
    _onDone?.call(_lastText);
  }

  String _parseText(Map<String, dynamic> data) {
    final result = data['data'];
    if (result is! Map) {
      return '';
    }
    final inner = result['result'];
    if (inner is! Map) {
      return '';
    }
    final words = inner['ws'];
    if (words is! List) {
      return '';
    }

    final buffer = StringBuffer();
    for (final wordGroup in words) {
      if (wordGroup is! Map) {
        continue;
      }
      final candidates = wordGroup['cw'];
      if (candidates is! List || candidates.isEmpty) {
        continue;
      }
      final first = candidates.first;
      if (first is Map) {
        buffer.write(first['w']?.toString() ?? '');
      }
    }
    return buffer.toString().trim();
  }

  Future<void> dispose() async {
    await stopListening();
  }
}
