// OBS-02 · 附件落盘单测（内容寻址 / 共享去重 / 缺图 / 回滚）
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/services/obsidian_attachment_persister.dart';
import 'package:path/path.dart' as p;

import '_obs_samples/obsidian_vault_samples.dart';

void main() {
  late SyntheticVault vault;
  late Directory imagesDir;

  setUp(() async {
    vault = await SyntheticVault.create(prefix: 'obs_attach_');
    imagesDir = Directory('${vault.path}/__images__');
  });

  tearDown(() async {
    await vault.dispose();
  });

  group('persistObsidianAttachments', () {
    test('正常复制：内容寻址命名、写进 images 目录、记为新建', () async {
      await vault.writeBinary('assets/pic.png', bytes: const [1, 2, 3, 4]);
      final result = await persistObsidianAttachments(
        sourceRoot: vault.root,
        imagesDir: imagesDir,
        sourceRelativePaths: const ['assets/pic.png'],
      );

      expect(result.isComplete, isTrue);
      expect(result.copies, hasLength(1));
      final copy = result.copies.single;
      expect(copy.created, isTrue);
      expect(copy.localRelativePath, startsWith('images/'));
      expect(
        File(p.join(imagesDir.path, p.basename(copy.localRelativePath)))
            .existsSync(),
        isTrue,
      );
      expect(result.createdFiles, hasLength(1));
    });

    test('共享图片（同源同字节经两条路径）只写一份', () async {
      // 两个不同目录下、字节完全相同的图片。
      await vault.writeBinary('a/pic.png', bytes: const [7, 7, 7, 7]);
      await vault.writeBinary('b/pic_copy.png', bytes: const [7, 7, 7, 7]);

      final result = await persistObsidianAttachments(
        sourceRoot: vault.root,
        imagesDir: imagesDir,
        sourceRelativePaths: const ['a/pic.png', 'b/pic_copy.png'],
      );

      expect(result.isComplete, isTrue);
      // 两条引用都指向同一本地文件
      expect(
        result.copies.map((c) => c.localRelativePath).toSet(),
        hasLength(1),
      );
      // 只真正新建了一份
      expect(result.createdFiles, hasLength(1));
    });

    test('不同目录同名但字节不同：各存一份，不互相覆盖', () async {
      await vault.writeBinary('x/pic.png', bytes: const [1, 1, 1]);
      await vault.writeBinary('y/pic.png', bytes: const [2, 2, 2]);

      final result = await persistObsidianAttachments(
        sourceRoot: vault.root,
        imagesDir: imagesDir,
        sourceRelativePaths: const ['x/pic.png', 'y/pic.png'],
      );

      expect(result.isComplete, isTrue);
      final paths = result.copies.map((c) => c.localRelativePath).toSet();
      expect(paths, hasLength(2));
      for (final rel in paths) {
        expect(
          File(p.join(imagesDir.path, p.basename(rel))).existsSync(),
          isTrue,
        );
      }
      // 内容分别保留
      final first = File(
        p.join(
          imagesDir.path,
          p.basename(result.copies.first.localRelativePath),
        ),
      );
      expect(await first.readAsBytes(), const [1, 1, 1]);
    });

    test('目标已存在同字节文件：复用、不记为新建', () async {
      await vault.writeBinary('assets/dup.png', bytes: const [9, 9]);
      final first = await persistObsidianAttachments(
        sourceRoot: vault.root,
        imagesDir: imagesDir,
        sourceRelativePaths: const ['assets/dup.png'],
      );
      final second = await persistObsidianAttachments(
        sourceRoot: vault.root,
        imagesDir: imagesDir,
        sourceRelativePaths: const ['assets/dup.png'],
      );

      expect(first.createdFiles, hasLength(1));
      expect(second.createdFiles, isEmpty);
      expect(second.copies.single.created, isFalse);
    });

    test('缺图：源文件不存在 -> 记 failure，不抛异常，其他照常', () async {
      await vault.writeBinary('assets/ok.png', bytes: const [5]);
      final result = await persistObsidianAttachments(
        sourceRoot: vault.root,
        imagesDir: imagesDir,
        sourceRelativePaths: const ['assets/missing.png', 'assets/ok.png'],
      );

      expect(result.isComplete, isFalse);
      expect(result.failures, hasLength(1));
      expect(result.failures.single.sourceRelativePath, 'assets/missing.png');
      expect(result.copies, hasLength(1));
    });
  });

  group('rollbackCreatedAttachments', () {
    test('回滚删掉未被引用的新建文件，保留被引用的', () async {
      await vault.writeBinary('a.png', bytes: const [1]);
      await vault.writeBinary('b.png', bytes: const [2]);
      final result = await persistObsidianAttachments(
        sourceRoot: vault.root,
        imagesDir: imagesDir,
        sourceRelativePaths: const ['a.png', 'b.png'],
      );
      expect(result.createdFiles, hasLength(2));

      final keptRel = result.copies.first.localRelativePath;
      await rollbackCreatedAttachments(
        createdFiles: result.createdFiles,
        referencedLocalRelativePaths: {keptRel},
        imagesDir: imagesDir,
      );

      // 被引用的还在
      expect(
        File(p.join(imagesDir.path, p.basename(keptRel))).existsSync(),
        isTrue,
      );
      // 未被引用的删了（两张里应只剩一张）
      final remaining = imagesDir
          .listSync()
          .whereType<File>()
          .map((f) => p.basename(f.path))
          .toSet();
      expect(remaining, hasLength(1));
      expect(remaining.single, p.basename(keptRel));
    });

    test('不碰 createdFiles 之外的旧文件', () async {
      // 一张「旧文件」，不在 createdFiles 里
      final oldFile = File(p.join(imagesDir.path, 'old.png'));
      await imagesDir.create(recursive: true);
      await oldFile.writeAsBytes(const [42]);

      await rollbackCreatedAttachments(
        createdFiles: const [],
        referencedLocalRelativePaths: const {},
        imagesDir: imagesDir,
      );

      expect(await oldFile.exists(), isTrue);
    });
  });
}
