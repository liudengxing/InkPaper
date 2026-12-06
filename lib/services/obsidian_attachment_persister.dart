// OBS-02 · 附件落盘（内容寻址）与共享/同名去重
//
// 复用了 `attachment_maintenance.dart` 的内容寻址命名：同名即同字节，
// 因此「禁止覆盖已有不同字节文件」「共享图片按字节去重」是自然结果，
// 而不是另写一套覆盖判断。
//
// 只做磁盘这一侧：把一个源 vault 里的图片复制进笔记的 `images/` 目录，
// 产出正文里应写的相对路径，并记录本次「新建」的文件（供事务失败回滚）。
// 事务、笔记与关系写入在持久化服务里（等 A 契约）。
import 'dart:io';

import 'package:inkpaper/utils/attachment_maintenance.dart';
import 'package:path/path.dart' as p;

/// 一条附件复制的结果。
class ObsidianAttachmentCopy {
  const ObsidianAttachmentCopy({
    required this.sourceRelativePath,
    required this.localRelativePath,
    required this.created,
  });

  /// 源 vault 内的相对路径（供调试与去重 key 使用）。
  final String sourceRelativePath;

  /// 正文里应写的相对路径（`images/<内容寻址名>`）。
  final String localRelativePath;

  /// 本次是否真的新写了文件（false 表示同内容已存在、复用了）。
  final bool created;
}

/// 单条附件复制的失败。
class ObsidianAttachmentFailure {
  const ObsidianAttachmentFailure(this.sourceRelativePath, this.message);

  final String sourceRelativePath;
  final String message;
}

/// 附件落到 `images/` 目录的结果集合。
class ObsidianAttachmentPersistResult {
  ObsidianAttachmentPersistResult({
    required this.copies,
    required this.failures,
    required this.createdFiles,
  });

  /// 成功处理的附件（含复用）。
  final List<ObsidianAttachmentCopy> copies;

  /// 失败的附件（源文件缺失 / 读取错误 / 写入错误）。
  final List<ObsidianAttachmentFailure> failures;

  /// 本次新建的绝对路径——**只有这些可以回滚**；复用来的旧文件绝不能删。
  final List<String> createdFiles;

  bool get isComplete => failures.isEmpty;
}

/// 把一组源图片复制进 [imagesDir]，返回可写进正文的相对路径。
///
/// * 内容寻址：本地文件名由字节内容的 sha1 决定，同名即同字节；
/// * 复用：目标已存在且大小一致就视为已备份，不再写（`created=false`）；
/// * 不覆盖不同字节：不同内容 → 不同名字 → 各存一份；
/// * 源文件缺失 / 读写异常 → 记入 [ObsidianAttachmentPersistResult.failures]，
///   不整批抛异常，交由上层决定「缺图笔记默认不提交」。
///
/// [sourceRoot] 是源 vault 根目录，[sourceRelativePaths] 是其中的相对图片路径。
Future<ObsidianAttachmentPersistResult> persistObsidianAttachments({
  required Directory sourceRoot,
  required Directory imagesDir,
  required Iterable<String> sourceRelativePaths,
}) async {
  final copies = <ObsidianAttachmentCopy>[];
  final failures = <ObsidianAttachmentFailure>[];
  final createdFiles = <String>[];
  final seenContentNames = <String>{};

  await imagesDir.create(recursive: true);

  for (final raw in sourceRelativePaths) {
    final sourceRel = raw.replaceAll(r'\', '/');
    final sourceFile = File(p.join(sourceRoot.path, sourceRel));
    try {
      if (!await sourceFile.exists()) {
        failures.add(ObsidianAttachmentFailure(sourceRel, '源文件不存在'));
        continue;
      }
      final bytes = await sourceFile.readAsBytes();
      // 传不带点的扩展名：内容寻址函数会自己剔除非法字符，传 `.png`
      // 会被清成 `png`…但传 `image.png` 的 `.png` 部分若含点也会被剔，
      // 所以统一去点，避免生成 `xxx..png` 之外的意外形态。
      final extension = p.extension(sourceRel).replaceFirst('.', '');
      final name = contentAddressedAttachmentName(bytes, extension);
      final localRelativePath = '$localImagePrefix$name';

      // 同内容已复制过（同一批里的共享图片）——直接复用，不重复写。
      if (seenContentNames.add(name)) {
        final target = File(p.join(imagesDir.path, name));
        if (await target.exists()) {
          // 复用前比对实际字节：只比长度会把「等长但内容不同」的坏文件
          // 当成已复制，导入后读到错误图片。
          final existing = await target.readAsBytes();
          if (!_sameBytes(existing, bytes)) {
            failures.add(
              ObsidianAttachmentFailure(
                sourceRel,
                '目标已存在同名文件但内容不同，未覆盖',
              ),
            );
            continue;
          }
          copies.add(
            ObsidianAttachmentCopy(
              sourceRelativePath: sourceRel,
              localRelativePath: localRelativePath,
              created: false,
            ),
          );
          continue;
        }
        await target.writeAsBytes(bytes, flush: true);
        createdFiles.add(target.path);
        copies.add(
          ObsidianAttachmentCopy(
            sourceRelativePath: sourceRel,
            localRelativePath: localRelativePath,
            created: true,
          ),
        );
        continue;
      }
      copies.add(
        ObsidianAttachmentCopy(
          sourceRelativePath: sourceRel,
          localRelativePath: localRelativePath,
          created: false,
        ),
      );
    } on Object catch (error) {
      failures.add(ObsidianAttachmentFailure(sourceRel, '$error'));
    }
  }

  return ObsidianAttachmentPersistResult(
    copies: copies,
    failures: failures,
    createdFiles: createdFiles,
  );
}

/// 回滚本次新建、且**未被已提交数据引用**的附件文件。
///
/// [referencedLocalRelativePaths] 是已提交笔记正文里实际写到的路径
/// （`images/xxx`）；命中者说明有笔记在用，保留。其余删除。
/// 只删本次新建的（`createdFiles`），绝不碰旧文件。
Future<void> rollbackCreatedAttachments({
  required List<String> createdFiles,
  required Set<String> referencedLocalRelativePaths,
  required Directory imagesDir,
}) async {
  final keepNames = <String>{
    for (final rel in referencedLocalRelativePaths)
      if (rel.startsWith(localImagePrefix))
        rel.substring(localImagePrefix.length),
  };
  for (final path in createdFiles) {
    final name = p.basename(path);
    if (keepNames.contains(name)) {
      continue;
    }
    final file = File(path);
    try {
      if (await file.exists()) {
        await file.delete();
      }
    } on Object catch (_) {
      // 删不掉也不该让整批回滚再失败；孤儿文件交给后续清理任务兜底。
    }
  }
}

bool _sameBytes(List<int> left, List<int> right) {
  if (left.length != right.length) {
    return false;
  }
  for (var index = 0; index < left.length; index++) {
    if (left[index] != right[index]) {
      return false;
    }
  }
  return true;
}
