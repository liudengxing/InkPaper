import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

/// 把 PCM16 音频块流式写入一个 PCM16 WAV 文件。
///
/// 设计依据《本地语音识别与模型插件方案》4.1：
/// 「建议首版先用 PCM16 WAV 验证同源录音、回放和恢复，持续分块写入，
/// 停止后修正文件头并校验。16 kHz × 单声道 × 2 字节约为 1.92 MB/分钟」。
///
/// 写入时先写 44 字节占位头，数据边到边追加；[finish] 时回填 RIFF/data 长度。
/// 中途被终止时文件头不完整——调用方应把未 finish 的暂存文件视为「录音不完整」。
class RecordingWriter {
  RecordingWriter({
    required this.file,
    required this.sampleRate,
    this.numChannels = 1,
  });

  /// 目标文件（通常是应用私有暂存文件）。
  final File file;
  final int sampleRate;
  final int numChannels;

  RandomAccessFile? _raf;
  int _dataBytes = 0;
  bool _finished = false;
  bool _failed = false;

  /// 已写入的 PCM 数据字节数。
  int get dataBytes => _dataBytes;

  /// 已写入的音频时长。
  Duration get duration => Duration(
        milliseconds: sampleRate == 0
            ? 0
            : (_dataBytes ~/ (numChannels * 2)) * 1000 ~/ sampleRate,
      );

  bool get isFailed => _failed;

  /// 打开文件并写 44 字节占位头。
  Future<bool> open() async {
    try {
      await file.parent.create(recursive: true);
      _raf = await file.open(mode: FileMode.write);
      await _raf!.writeFrom(_header(0));
      return true;
    } on Object catch (e) {
      _failed = true;
      debugPrint('RecordingWriter: 打开文件失败 $e');
      return false;
    }
  }

  /// 追加一块 PCM16 数据。返回是否写入成功。
  Future<bool> add(Uint8List data) async {
    final raf = _raf;
    if (raf == null || _finished || _failed || data.isEmpty) {
      return false;
    }
    try {
      await raf.writeFrom(data);
      _dataBytes += data.length;
      return true;
    } on Object catch (e) {
      _failed = true;
      debugPrint('RecordingWriter: 写入失败 $e');
      return false;
    }
  }

  /// 结束写入：回填 RIFF/data 长度并关闭文件。
  Future<bool> finish() async {
    final raf = _raf;
    if (raf == null || _finished) {
      return false;
    }
    if (_failed) {
      await raf.close();
      _raf = null;
      return false;
    }
    try {
      await raf.setPosition(0);
      await raf.writeFrom(_header(_dataBytes));
      await raf.flush();
      await raf.close();
      _raf = null;
      _finished = true;
      return true;
    } on Object catch (e) {
      _failed = true;
      debugPrint('RecordingWriter: 收尾失败 $e');
      try {
        await raf.close();
      } on Object catch (_) {}
      _raf = null;
      return false;
    }
  }

  /// 放弃本次写入并删除文件（取消路径）。
  Future<void> abort() async {
    try {
      await _raf?.close();
    } on Object catch (_) {}
    _raf = null;
    try {
      if (await file.exists()) {
        await file.delete();
      }
    } on Object catch (_) {}
  }

  /// 构造 44 字节 PCM16 WAV 头。
  Uint8List _header(int dataBytes) {
    final byteRate = sampleRate * numChannels * 2;
    final b = ByteData(44);
    void writeAscii(int offset, String s) {
      for (var i = 0; i < s.length; i++) {
        b.setUint8(offset + i, s.codeUnitAt(i));
      }
    }

    writeAscii(0, 'RIFF');
    b.setUint32(4, 36 + dataBytes, Endian.little);
    writeAscii(8, 'WAVE');
    writeAscii(12, 'fmt ');
    b.setUint32(16, 16, Endian.little); // fmt chunk size
    b.setUint16(20, 1, Endian.little); // PCM
    b.setUint16(22, numChannels, Endian.little);
    b.setUint32(24, sampleRate, Endian.little);
    b.setUint32(28, byteRate, Endian.little);
    b.setUint16(32, numChannels * 2, Endian.little); // block align
    b.setUint16(34, 16, Endian.little); // bits per sample
    writeAscii(36, 'data');
    b.setUint32(40, dataBytes, Endian.little);
    return b.buffer.asUint8List();
  }
}
