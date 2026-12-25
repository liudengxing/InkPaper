// WP-05 拖拽分发纯逻辑单测。
//
// 覆盖：扩展名分类、文件名清洗、重名去重、planImport 落盘与 Markdown 生成。
// IO 走 dart:io 临时目录，不触碰真实拖拽事件。

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/screens/desktop/editor/desktop_media_import.dart';
import 'package:inkpaper/utils/local_file_uri.dart';
import 'package:path/path.dart' as p;

Future<Directory> _tmpDir() async {
  final dir = await Directory.systemTemp.createTemp('wp05-import');
  addTearDown(() => dir.delete(recursive: true));
  return dir;
}

Future<File> _writeFile(Directory dir, String name, List<int> bytes) async {
  final file = File(p.join(dir.path, name));
  await file.writeAsBytes(Uint8List.fromList(bytes));
  return file;
}

void main() {
  group('分类 classifyFileName', () {
    test('图片扩展名（含大写）识别为 image', () {
      for (final name in <String>[
        'a.png',
        'b.jpg',
        'c.jpeg',
        'd.gif',
        'e.webp',
        'f.bmp',
        'g.PNG',
        'h.JPEG',
      ]) {
        expect(classifyFileName(name), MediaImportKind.image, reason: name);
      }
    });

    test('Markdown 识别为 markdown', () {
      expect(classifyFileName('note.md'), MediaImportKind.markdown);
      expect(classifyFileName('NOTE.MARKDOWN'), MediaImportKind.markdown);
    });

    test('其他类型一律按附件处理', () {
      for (final name in <String>[
        'doc.pdf',
        'archive.zip',
        'text.txt',
        'movie.mp4',
      ]) {
        expect(
          classifyFileName(name),
          MediaImportKind.attachment,
          reason: name,
        );
      }
    });
  });

  group('sanitizeStorageName', () {
    test('非法字符与空白替换为下划线，中文保留', () {
      expect(sanitizeStorageName('a b?.png'), 'a_b_.png');
      expect(sanitizeStorageName('报告 v2.最终.pdf'), '报告_v2.最终.pdf');
    });

    test('连续下划线折叠', () {
      expect(sanitizeStorageName('a//b?.png'), 'a_b_.png');
    });
  });

  group('resolveDuplicateDestPath', () {
    test('不重名时直接使用原名', () {
      final dest = resolveDuplicateDestPath(
        directory: '/tmp/dir',
        fileName: 'a.png',
        exists: (_) => false,
      );
      expect(p.basename(dest), 'a.png');
    });

    test('重名依次追加 _1、_2', () {
      final existing = <String>{
        p.join('/tmp/dir', 'a.png'),
        p.join('/tmp/dir', 'a_1.png'),
      };
      final dest = resolveDuplicateDestPath(
        directory: '/tmp/dir',
        fileName: 'a.png',
        exists: existing.contains,
      );
      expect(p.basename(dest), 'a_2.png');
    });

    test('无扩展名文件也能去重', () {
      final existing = <String>{p.join('/tmp/dir', 'README')};
      final dest = resolveDuplicateDestPath(
        directory: '/tmp/dir',
        fileName: 'README',
        exists: existing.contains,
      );
      expect(p.basename(dest), 'README_1');
    });
  });

  group('planImport（真实 IO + 临时目录）', () {
    test('混合文件：图片入 images、附件入 attachments、md 回调宿主', () async {
      final sourcesDir = await _tmpDir();
      final imagesDir = await _tmpDir();
      final attachmentsDir = await _tmpDir();

      await _writeFile(sourcesDir, 'photo.png', [1, 1]);
      await _writeFile(sourcesDir, '截图.JPG', [2, 2]);
      await _writeFile(sourcesDir, 'doc.pdf', [3, 3]);
      await _writeFile(sourcesDir, 'note.md', [4, 4]);
      await _writeFile(sourcesDir, 'report.txt', [5, 5]);

      final sources = <MediaSourceFile>[
        MediaSourceFile(
          path: p.join(sourcesDir.path, 'doc.pdf'),
          name: 'doc.pdf',
        ),
        MediaSourceFile(
          path: p.join(sourcesDir.path, 'photo.png'),
          name: 'photo.png',
        ),
        MediaSourceFile(
          path: p.join(sourcesDir.path, 'note.md'),
          name: 'note.md',
        ),
        MediaSourceFile(
          path: p.join(sourcesDir.path, '截图.JPG'),
          name: '截图.JPG',
        ),
        MediaSourceFile(
          path: p.join(sourcesDir.path, 'report.txt'),
          name: 'report.txt',
        ),
      ];

      final plan = await planImport(
        sources: sources,
        imagesDir: imagesDir,
        attachmentsDir: attachmentsDir,
      );

      expect(plan.markdowns.length, 1);
      expect(plan.markdowns.single.name, 'note.md');

      expect(plan.placed.length, 4);
      final placedImages =
          plan.placed.where((f) => f.kind == MediaImportKind.image).toList();
      final placedAttachments = plan.placed
          .where((f) => f.kind == MediaImportKind.attachment)
          .toList();
      expect(placedImages.length, 2);
      expect(placedAttachments.length, 2);

      // 图片落点在 images 目录，Markdown 为图片语法
      for (final image in placedImages) {
        expect(image.destPath, startsWith(imagesDir.path));
        expect(image.markdown, startsWith('![图片](file:///'));
        expect(image.markdown, '![图片](${toLocalFileUri(image.destPath)})');
      }
      // 附件落点在 attachments 目录，Markdown 为回形针语法
      for (final attachment in placedAttachments) {
        expect(attachment.destPath, startsWith(attachmentsDir.path));
        expect(attachment.markdown, startsWith('[📎 '));
      }

      final attachment =
          placedAttachments.firstWhere((f) => f.displayName == 'doc.pdf');
      expect(
        attachment.markdown,
        '[📎 doc.pdf](${toLocalFileUri(attachment.destPath)})',
      );

      // 插入文本不含 md 文件，且按 placed 顺序逐行拼接
      expect(plan.insertionMarkdown, isNot(contains('note.md')));
      expect(plan.insertionMarkdown.split('\n').length, 4);
    });

    test('同名图片落盘自动追加序号', () async {
      final sourceA = await _tmpDir();
      final sourceB = await _tmpDir();
      final imagesDir = await _tmpDir();
      final attachmentsDir = await _tmpDir();

      await _writeFile(sourceA, 'dup.png', [9, 9]);
      await _writeFile(sourceB, 'dup.png', [8, 8]);

      final plan = await planImport(
        sources: [
          MediaSourceFile(
            path: p.join(sourceA.path, 'dup.png'),
            name: 'dup.png',
          ),
          MediaSourceFile(
            path: p.join(sourceB.path, 'dup.png'),
            name: 'dup.png',
          ),
        ],
        imagesDir: imagesDir,
        attachmentsDir: attachmentsDir,
      );

      expect(plan.placed.length, 2);
      expect(p.basename(plan.placed[0].destPath), 'dup.png');
      expect(p.basename(plan.placed[1].destPath), 'dup_1.png');
      expect(File(plan.placed[0].destPath).readAsBytesSync(), [9, 9]);
      expect(File(plan.placed[1].destPath).readAsBytesSync(), [8, 8]);
    });

    test('无文件时返回空计划，不产生插入文本', () async {
      final imagesDir = await _tmpDir();
      final attachmentsDir = await _tmpDir();
      final plan = await planImport(
        sources: const [],
        imagesDir: imagesDir,
        attachmentsDir: attachmentsDir,
      );
      expect(plan.placed, isEmpty);
      expect(plan.markdowns, isEmpty);
      expect(plan.insertionMarkdown, '');
    });
  });
}
