// OBS-03 · 暂存快照读取
//
// 原生只负责把授权树的 `.md` 与图片流式复制进应用私有暂存根；真正的文件清单、
// 大小与字节指纹在这一层算：暂存根是普通目录，不需要再走 SAF，也不能把
// content URI 反解成路径去 `Directory.list`。
//
// 指纹口径与契约一致：字节级、十六进制，只用于「源文变没变」的比较，不参与身份。
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:inkpaper/models/obsidian_import_models.dart';
import 'package:inkpaper/services/obsidian_vault_directory_service.dart'
    show ObsidianVaultException, ObsidianVaultFailure;
import 'package:path/path.dart' as p;

/// 一次目录会话的暂存根 → 契约快照。
///
/// 页面通过注入替换它（widget 测试不碰真实文件系统）。
typedef ObsidianStagingSnapshotReader = Future<ObsidianVaultSnapshot> Function({
  required String sourceId,
  required String rootPath,
});

/// 单次快照的文件数上限。
///
/// 超过就抛 [ObsidianVaultException]，**不截断**：截断会让预览少几条，用户以为
/// 已经全量导入。
const int obsidianStagingMaxFiles = 50000;

/// 递归读取 [rootPath] 下的文件并计算指纹。
///
/// * 跳过以 `.` 开头的目录（配置、回收站、Git 由原生先跳过，这里再兜一层）；
/// * 不跟随符号链接，避免越出暂存根；
/// * 按相对路径排序，重复扫描同一份快照得到同一顺序（计划与重试范围稳定）。
Future<ObsidianVaultSnapshot> readObsidianStagingSnapshot({
  required String sourceId,
  required String rootPath,
  int maxFiles = obsidianStagingMaxFiles,
  DateTime Function()? now,
}) async {
  final root = Directory(rootPath);
  if (!await root.exists()) {
    throw const ObsidianVaultException(
      ObsidianVaultFailure.read,
      '暂存目录不存在，请重新选择文件夹',
    );
  }

  final files = <ObsidianVaultFile>[];
  try {
    await for (final entity in root.list(recursive: true, followLinks: false)) {
      if (entity is! File) {
        continue;
      }
      final relative =
          p.relative(entity.path, from: root.path).replaceAll(r'\', '/');
      if (relative.isEmpty || _isHiddenPath(relative)) {
        continue;
      }
      final bytes = await entity.readAsBytes();
      files.add(
        ObsidianVaultFile.infer(
          relativePath: _parseScanned(relative),
          fingerprint: sha1.convert(bytes).toString(),
          sizeInBytes: bytes.length,
        ),
      );
      if (files.length > maxFiles) {
        throw ObsidianVaultException(
          ObsidianVaultFailure.limit,
          '快照文件数超过上限 $maxFiles，未生成完整清单',
        );
      }
    }
  } on ObsidianVaultException {
    rethrow;
  } on Object catch (error) {
    throw ObsidianVaultException(
      ObsidianVaultFailure.read,
      '读取暂存目录失败：$error',
    );
  }

  files.sort(
    (left, right) =>
        left.relativePath.value.compareTo(right.relativePath.value),
  );
  return ObsidianVaultSnapshot(
    sourceId: sourceId,
    rootPath: root.path,
    files: files,
    capturedAt: (now ?? DateTime.now)(),
  );
}

/// 真实文件名入口：一个字都不解码（`a%20b.md` 与 `a b.md` 是两条记录）。
ObsidianRelativePath _parseScanned(String relative) =>
    ObsidianRelativePath.fromScannedPath(relative);

bool _isHiddenPath(String relative) {
  for (final segment in relative.split('/')) {
    if (segment.startsWith('.')) {
      return true;
    }
  }
  return false;
}

/// 便于日志与错误提示的简短描述。
String describeObsidianSnapshot(ObsidianVaultSnapshot snapshot) =>
    '${snapshot.sourceId}: ${snapshot.files.length} files @ ${snapshot.rootPath}';
