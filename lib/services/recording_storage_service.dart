import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// 录音文件的私有存储：
/// `<documents>/recordings/<recordingId>.wav`（方案 6.1）。
///
/// 与 `note_recordings` 表的 `relative_path` 对齐；文件名用稳定 ID，
/// 不把用户正文写进路径。
class RecordingStorageService {
  RecordingStorageService({
    Future<Directory> Function()? documentsDirectory,
  }) : _documentsDirectory =
            documentsDirectory ?? getApplicationDocumentsDirectory;

  final Future<Directory> Function() _documentsDirectory;

  static const String recordingsDirName = 'recordings';
  static const String relativePrefix = '$recordingsDirName/';

  Future<Directory> recordingsDir() async {
    final appDir = await _documentsDirectory();
    final dir = Directory(p.join(appDir.path, recordingsDirName));
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  /// 录音目录的绝对路径（同步取法不适用 path_provider，需先 await）。
  Future<String> recordingsDirPath() async => (await recordingsDir()).path;

  /// 把 recordingId 转成相对路径。
  static String relativePathFor(String recordingId) =>
      '$relativePrefix$recordingId.wav';

  /// 相对路径 → 绝对 File。
  Future<File> fileFor(String relativePath) async {
    final appDir = await _documentsDirectory();
    return File(p.join(appDir.path, relativePath));
  }

  /// 新录音的绝对路径（调用方用 RecordingWriter 写入）。
  Future<File> newRecordingFile(String recordingId) async {
    final dir = await recordingsDir();
    return File(p.join(dir.path, '$recordingId.wav'));
  }

  /// 文件是否可读（存在且大小 > 0）。
  Future<bool> exists(String relativePath) async {
    try {
      final f = await fileFor(relativePath);
      return await f.exists() && await f.length() > 44;
    } on Object catch (_) {
      return false;
    }
  }

  /// 计算 sha256。
  Future<String> sha256Of(File file) async =>
      (await sha256.bind(file.openRead()).first).toString();

  /// 计算大小。
  Future<int> byteLengthOf(File file) async => file.length();

  /// 删除一个录音文件（删不存在不报错）。
  Future<void> delete(String relativePath) async {
    try {
      final f = await fileFor(relativePath);
      if (await f.exists()) {
        await f.delete();
      }
    } on Object catch (_) {}
  }

  /// 列出 recordings 目录下的文件名。
  Future<List<String>> listFileNames() async {
    final dir = await recordingsDir();
    final names = <String>[];
    await for (final e in dir.list()) {
      if (e is File) {
        names.add(p.basename(e.path));
      }
    }
    return names;
  }

  /// 是否像一段有效 WAV（RIFF/WAVE magic）。
  static bool looksLikeWav(Uint8List bytes) =>
      bytes.length >= 12 &&
      bytes[0] == 0x52 && // R
      bytes[1] == 0x49 && // I
      bytes[2] == 0x46 && // F
      bytes[3] == 0x46 && // F
      bytes[8] == 0x57 && // W
      bytes[9] == 0x41 && // A
      bytes[10] == 0x56 && // V
      bytes[11] == 0x45; // E
}

/// 方便使用的静态常量。
const String kRecordingsDirName = RecordingStorageService.recordingsDirName;
