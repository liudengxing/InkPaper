import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// C2 多语言模型的共享 VAD 权重：Silero VAD（silero_vad.onnx）。
///
/// 方案 4.3：「Silero VAD 如需独立权重，随多语言模型按需获取并校验，共享资源按引用清理」。
///
/// 它不属于任何一个模型目录（多语言模型 / 以后的模型都能共用），落点：
/// `<support>/voice_models/_shared/silero_vad.onnx`。
///
/// 只有选用 SenseVoice（按语音段转写）才需要；下载多语言模型时一并取，
/// 校验不过 / 没有文件 = 引擎加载失败（回落到内置模型）。
class VoiceVadAsset {
  const VoiceVadAsset._();

  /// 固定制品：GitHub asr-models release 的 silero_vad.onnx。
  static const String fileName = 'silero_vad.onnx';
  static const int sizeBytes = 643854;
  static const String sha256Hex =
      '9e2449e1087496d8d4caba907f23e0bd3f78d91fa552479bb9c23ac09cbb1fd6';

  /// 主源：Gitee 镜像（国内直连），并保留 ModelScope / GitHub 原生 / Releases 兜底。
  static const String url = 'https://gitee.com/liudengxing233/ink-paper/raw/'
      'main/tool/voice_catalog/silero_vad.onnx';
  static const List<String> urls = [
    url,
    'https://modelscope.cn/models/starstorm/inkpaper-asr-models/resolve/master/silero_vad.onnx',
    'https://raw.githubusercontent.com/liudengxing/InkPaper/main/tool/voice_catalog/silero_vad.onnx',
    'https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/silero_vad.onnx',
  ];
  static const String license = 'MIT (snakers4/silero-vad)';
}

/// 共享 VAD 权重的文件位置与校验。
class VoiceVadStore {
  VoiceVadStore({Future<Directory> Function()? supportDirectory})
      : _supportDirectory = supportDirectory ?? getApplicationSupportDirectory;

  final Future<Directory> Function() _supportDirectory;
  static int _tempCounter = 0;

  /// 共享 VAD 目录：`<support>/voice_models/_shared/`。
  Future<Directory> sharedDir() async {
    final root = await _supportDirectory();
    return Directory(p.join(root.path, 'voice_models', '_shared'));
  }

  Future<File> file() async =>
      File(p.join((await sharedDir()).path, VoiceVadAsset.fileName));

  /// 文件存在且大小 + sha256 通过。
  Future<bool> isReady() async {
    final f = await file();
    return verifyFile(f);
  }

  /// 单文件校验（大小 + sha256）。
  static Future<bool> verifyFile(File f) async {
    try {
      if (!await f.exists()) {
        return false;
      }
      if (await f.length() != VoiceVadAsset.sizeBytes) {
        return false;
      }
      final digest = await sha256.bind(f.openRead()).first;
      return digest.toString() == VoiceVadAsset.sha256Hex;
    } on Object {
      return false;
    }
  }

  /// 已就绪的 VAD 文件路径；没有 / 校验不过 → null。
  Future<String?> readyPath() async {
    final f = await file();
    return await verifyFile(f) ? f.path : null;
  }

  /// 写入刚下载好的字节（先写 .tmp 再原子换名），校验通过返回路径。
  Future<String?> installBytes(List<int> bytes) async {
    return installBytesCancellable(bytes, null);
  }

  /// 可取消安装：写临时文件与切换目标前都检查取消，取消则清理临时文件，
  /// 返回 null 且不发布（修复 06：安装阶段也能完整取消）。
  Future<String?> installBytesCancellable(
    List<int> bytes,
    Future<bool> Function()? shouldCancel,
  ) async {
    Future<bool> cancelled() async {
      if (shouldCancel == null) {
        return false;
      }
      try {
        return await shouldCancel();
      } on Object {
        return true;
      }
    }

    if (bytes.length != VoiceVadAsset.sizeBytes) {
      return null;
    }
    if (sha256.convert(bytes).toString() != VoiceVadAsset.sha256Hex) {
      return null;
    }
    if (await cancelled()) {
      return null;
    }
    final dir = await sharedDir();
    await dir.create(recursive: true);
    final target = await file();
    final token =
        '$pid.${DateTime.now().microsecondsSinceEpoch}.${_tempCounter++}';
    final tmp = File('${target.path}.$token.tmp');
    try {
      await tmp.writeAsBytes(bytes, flush: true);
      if (await cancelled()) {
        return null;
      }
      final alreadyReady = await verifyFile(target);
      if (await cancelled()) {
        return null;
      }
      if (!alreadyReady) {
        // 不先删除旧文件。检查取消后同步发布，其他任务即使同时完成也只能
        // 发布相同 SHA 的权重，且各自仅清理自己的临时文件。
        _renameSyncWithRetry(tmp, target.path);
      }
      return target.path;
    } finally {
      try {
        if (await tmp.exists()) {
          await tmp.delete();
        }
      } on Object catch (_) {}
    }
  }

  static void _renameSyncWithRetry(
    File entity,
    String newPath, {
    int maxAttempts = 6,
  }) {
    for (var attempt = 1;; attempt++) {
      try {
        entity.renameSync(newPath);
        return;
      } on FileSystemException {
        if (attempt >= maxAttempts) {
          rethrow;
        }
        sleep(Duration(milliseconds: 15 * attempt));
      }
    }
  }

  /// 清理（引用数为 0 时调用）：删共享 VAD 文件。
  Future<void> uninstall() async {
    final dir = await sharedDir();
    if (await dir.exists()) {
      await dir.delete(recursive: true);
    }
  }
}
