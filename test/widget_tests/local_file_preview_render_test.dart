import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/utils/local_file_uri.dart';
import 'package:inkpaper/widgets/note_thumbnail.dart';
import 'package:inkpaper/widgets/simple_memo_content.dart';
import 'package:path/path.dart' as p;

void main() {
  Future<void> pumpPreview(WidgetTester tester, String markdown) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: SimpleMemoContent(
              content: markdown,
              referenceNotes: const [],
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 250));
    });
    await tester.pump();
  }

  Future<void> expectRenderedLocalImage(
    WidgetTester tester, {
    required File sourceFile,
  }) async {
    expect(tester.takeException(), isNull);
    expect(find.byIcon(Icons.broken_image), findsNothing);
    expect(find.byType(Image), findsWidgets);
    final imageWidget = tester.widgetList<Image>(find.byType(Image)).first;
    expect(imageWidget.image, anyOf(isA<FileImage>(), isA<ResizeImage>()));

    // NoteThumbnail 缩略图入口同样能把 URI 还原成真实本地文件路径。
    final decoded = localPathFromFileUri(toLocalFileUri(sourceFile.path));
    expect(File(decoded).existsSync(), isTrue);
    expect(
      NoteThumbnail.localSource(toLocalFileUri(sourceFile.path))?.path,
      isNotEmpty,
    );
  }

  Future<void> unmountAndRelease(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    imageCache.clear();
    imageCache.clearLiveImages();
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    });
    await tester.pump();
  }

  group('SimpleMemoContent 跨平台本地图片 Markdown 渲染', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('main-preview-img-');
    });

    tearDown(() async {
      for (var attempt = 0; attempt < 5; attempt++) {
        if (!await tempDir.exists()) {
          break;
        }
        try {
          await tempDir.delete(recursive: true);
        } on FileSystemException {
          await Future<void>.delayed(const Duration(milliseconds: 200));
        }
      }
    });

    Future<File> createPng(String folder, String name) async {
      final pngBytes = base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
      );
      final dir = Directory(p.join(tempDir.path, folder))
        ..createSync(recursive: true);
      return File(p.join(dir.path, name))
        ..writeAsBytesSync(pngBytes, flush: true);
    }

    testWidgets('(a) 标准 file:///... 真实 PNG 图片笔记预览无破图', (tester) async {
      final file = await createPng('同步 图片', '标准 图片.png');
      await pumpPreview(tester, '![图](${toLocalFileUri(file.path)})');
      await expectRenderedLocalImage(tester, sourceFile: file);
      await unmountAndRelease(tester);
    });

    testWidgets('(b) 历史落库 file:// + 原生路径（含空格）不抛 FormatException',
        (tester) async {
      final file = await createPng('历史 图片', '老图.png');
      await pumpPreview(tester, '![图](file://${file.path})');
      await expectRenderedLocalImage(tester, sourceFile: file);
      await unmountAndRelease(tester);
    });

    if (Platform.isWindows) {
      testWidgets('(c) 历史 file://C:%5C... 编码形式同样可渲染', (tester) async {
        final file = await createPng('encoded', 'pic.png');
        final standard = toLocalFileUri(file.path);
        final afterAuthority = standard.substring('file:///'.length);
        final legacy = 'file://${afterAuthority.replaceAll('/', '%5C')}';
        await pumpPreview(tester, '![图]($legacy)');
        await expectRenderedLocalImage(tester, sourceFile: file);
        await unmountAndRelease(tester);
      });
    }
  });
}
