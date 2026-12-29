import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:inkpaper/services/local_speech_recognizer.dart';
import 'package:inkpaper/services/local_voice_input_service.dart';
import 'package:inkpaper/services/voice_engine_worker.dart';

/// 把一段已保存的 PCM16 WAV 录音重新喂给本地引擎转写（方案 5.3「重新转写」）。
///
/// 用途：录音有效但识别失败 / 无字 / 只保留了录音时，用户可「重新转写」——
/// **复用同一附件**（不重复录音），把已落盘的 WAV 再走一遍识别，得到文字。
///
/// 与实时会话的区别：这里是一次性离线转写，读完整个文件再返回最终文字。
/// 引擎抽象（[LocalSpeechEngine]）保持不变，所以能在没有原生库的测试里用假引擎跑。
class RecordingTranscriber {
  RecordingTranscriber({
    required this.engine,
    this.chunkBytes = 3200,
  });

  final LocalSpeechEngine engine;

  /// 每次喂给引擎的 PCM16 字节数（默认 3200 = 0.1 秒 @16k 单声道）。
  final int chunkBytes;

  /// 转写一个 PCM16 WAV 文件，返回最终文字（可能为空串）。
  ///
  /// - 文件不存在 / 不是 WAV / 读失败 → 返回 null（调用方据此提示「录音文件不可用」）。
  /// - 空数据 → 返回空串。
  Future<String?> transcribeFile(String path) async {
    final currentEngine = engine;
    if (currentEngine is VoiceIsolateSpeechEngine) {
      try {
        return await currentEngine.transcribeFile(
          path,
          chunkBytes: chunkBytes,
        );
      } on Object catch (e) {
        debugPrint('RecordingTranscriber: 后台转写失败 $e');
        return null;
      }
    }
    final file = File(path);
    if (!await file.exists()) {
      return null;
    }
    Uint8List bytes;
    try {
      bytes = await file.readAsBytes();
    } on Object catch (e) {
      debugPrint('RecordingTranscriber: 读文件失败 $e');
      return null;
    }
    final pcm = extractPcm16(bytes);
    if (pcm == null) {
      return null;
    }
    return transcribePcm16(pcm);
  }

  /// 直接转写一段 PCM16 数据（不含 WAV 头）。纯逻辑，便于测试。
  String transcribePcm16(Uint8List pcm) {
    final session = engine.beginSession();
    final committed = StringBuffer();
    try {
      if (pcm.isNotEmpty) {
        for (var i = 0; i < pcm.length; i += chunkBytes) {
          final end =
              (i + chunkBytes < pcm.length) ? i + chunkBytes : pcm.length;
          session.acceptPcm16(Uint8List.sublistView(pcm, i, end));
          // 多段语音（SenseVoice VAD 分段或流式端点）必须及时取走，避免后续段覆盖前文。
          if (session.isEndpoint) {
            final seg = session.takeFinalAndReset().trim();
            if (seg.isNotEmpty) {
              committed.write(seg);
            }
          }
        }
      }
      session.inputFinished();
      // 两种引擎都把最终文字放在 text / takeFinalAndReset 里（后者取走并清空）。
      // 优先用 takeFinalAndReset 的返回；它为空时再退回 text（防某些实现清空后 text 仍可读）。
      final finalText = session.takeFinalAndReset().trim();
      if (finalText.isNotEmpty) {
        committed.write(finalText);
      } else {
        final remaining = session.text.trim();
        if (remaining.isNotEmpty) {
          committed.write(remaining);
        }
      }
      return committed.toString().trim();
    } finally {
      session.free();
    }
  }
}

/// 从 PCM16 WAV 字节里剥掉 44 字节头，取出音频数据。
///
/// 只认标准 44 字节头（RIFF/WAVE/fmt 16/data）。不是 WAV → null。
Uint8List? extractPcm16(Uint8List bytes) {
  if (bytes.length < 44) {
    return null;
  }
  bool ascii(int off, String s) {
    for (var i = 0; i < s.length; i++) {
      if (bytes[off + i] != s.codeUnitAt(i)) {
        return false;
      }
    }
    return true;
  }

  if (!ascii(0, 'RIFF') || !ascii(8, 'WAVE') || !ascii(36, 'data')) {
    return null;
  }
  final dataLen =
      ByteData.sublistView(bytes, 40, 44).getUint32(0, Endian.little);
  final available = bytes.length - 44;
  final n = dataLen <= available ? dataLen : available;
  if (n <= 0) {
    return Uint8List(0);
  }
  return Uint8List.sublistView(bytes, 44, 44 + n);
}

/// 「重新转写」的懒实现：真正转写时才异步加载引擎，避免构造时阻塞 UI。
class LazyRecordingTranscriber implements RecordingTranscriber {
  LazyRecordingTranscriber(this._service);

  final LocalVoiceInputService _service;

  @override
  int get chunkBytes => 3200;

  @override
  LocalSpeechEngine get engine => throw UnsupportedError('懒转写器不暴露 engine');

  @override
  Future<String?> transcribeFile(String path) async {
    final real = await _service.createTranscriber();
    if (real == null) {
      if (_service.needsModelDownload) {
        throw const VoiceModelUnavailableException();
      }
      return null;
    }
    return real.transcribeFile(path);
  }

  @override
  String transcribePcm16(Uint8List pcm) {
    throw UnsupportedError('懒转写器请用 transcribeFile');
  }
}
