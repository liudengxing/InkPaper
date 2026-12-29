// WP-05 剪贴板图片服务单测。
//
// 覆盖：摘要 / 文件名 / 路径规范化 / Markdown 语法等纯函数；
// 可注入适配器下的落盘行为与「无图片返回 null」；不触碰真实系统剪贴板。

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:inkpaper/platform/desktop_clipboard_service.dart';
import 'package:path/path.dart' as p;

class _FakeAdapter implements DesktopClipboardAdapter {
  _FakeAdapter(this.bytes);

  final Uint8List? bytes;
  int readCount = 0;
  int writeCount = 0;

  @override
  Future<Uint8List?> readImageBytes() async {
    readCount++;
    return bytes;
  }

  @override
  Future<void> writeImageBytes(Uint8List? image) async {
    writeCount++;
  }
}

void main() {
  group('纯函数：摘要与文件名', () {
    test('相同字节得到相同摘要，不同字节摘要不同，长度 8 位小写', () {
      final a = stableHashHex(Uint8List.fromList([1, 2, 3, 4]));
      final b = stableHashHex(Uint8List.fromList([1, 2, 3, 4]));
      final c = stableHashHex(Uint8List.fromList([1, 2, 3, 5]));

      expect(a, b);
      expect(a, isNot(c));
      expect(a.length, 8);
      expect(a, matches(RegExp(r'^[0-9a-f]{8}$')));
    });

    test('文件名格式为 img_<时间戳>_<6位hash>.png', () {
      final bytes = Uint8List.fromList([9, 9, 9]);
      final name = buildImageFileName(bytes, 1700000000000);
      expect(name, matches(RegExp(r'^img_1700000000000_[0-9a-f]{6}\.png$')));
    });

    test('空字节得到固定摘要，不抛异常', () {
      expect(stableHashHex(Uint8List(0)), hasLength(8));
    });
  });

  group('纯函数：路径规范化与 Markdown', () {
    test('normalizeFileUri：产出标准 RFC 8089 file:/// URI，兼容旧引用', () {
      expect(
        normalizeFileUri(r'C:\Data\images\a.png'),
        'file:///C:/Data/images/a.png',
      );
      expect(
        normalizeFileUri(r'file://C:\Data\a.png'),
        'file:///C:/Data/a.png',
      );
      expect(normalizeFileUri('file:///x/y.png'), 'file:///x/y.png');
      expect(normalizeFileUri(''), '');
    });

    test('localPathFromFileRef：兼容新旧 file:// 且不误截路径末尾括号', () {
      expect(localPathFromFileRef(r'file://C:\Data\a.png'), r'C:\Data\a.png');
      expect(localPathFromFileRef('file:///x/y(1).png'), '/x/y(1).png');
      expect(localPathFromFileRef('file:///x/y.png)'), '/x/y.png)');
      expect(
        localPathFromFileRef('file:///C:/Data/%E5%9B%BE%20a.png'),
        r'C:\Data\图 a.png',
      );
      expect(localPathFromFileRef('/raw/path.png'), '/raw/path.png');
    });

    test('buildImageMarkdown / buildAttachmentMarkdown 语法与方括号转义', () {
      expect(
        buildImageMarkdown(r'C:\Data\a.png'),
        '![图片](file:///C:/Data/a.png)',
      );
      expect(
        buildImageMarkdown(r'C:\Data\a.png', alt: '截图[1]'),
        r'![截图\[1\]](file:///C:/Data/a.png)',
      );
      expect(
        buildAttachmentMarkdown('报告[最终].pdf', r'D:\Data\报告.pdf'),
        r'[📎 报告\[最终\].pdf](file:///D:/Data/%E6%8A%A5%E5%91%8A.pdf)',
      );
    });
  });

  group('DesktopClipboardService（fake 适配器 + 临时目录）', () {
    test('有图片：落盘 images 目录并返回图片 Markdown', () async {
      final tmp = await Directory.systemTemp.createTemp('wp05-clip-ok');
      addTearDown(() => tmp.delete(recursive: true));

      final bytes = Uint8List.fromList([137, 80, 78, 71, 1, 2, 3]);
      final fake = _FakeAdapter(bytes);
      final service = DesktopClipboardService(
        adapter: fake,
        imagesDirResolver: () async => tmp,
      );

      expect(await service.hasImage(), isTrue);
      final markdown = await service.readAndPersistClipboardImage();

      expect(markdown, isNotNull);
      expect(markdown, startsWith('![图片](file://'));
      final written = tmp.listSync().single;
      expect(written, isA<File>());
      expect(
        p.basename(written.path),
        matches(RegExp(r'^img_\d+_[0-9a-f]{6}\.png$')),
      );
      expect((written as File).readAsBytesSync(), bytes);
      expect(markdown, contains(p.basename(written.path)));
    });

    test('无图片：hasImage 为 false，落盘返回 null', () async {
      final tmp = await Directory.systemTemp.createTemp('wp05-clip-null');
      addTearDown(() => tmp.delete(recursive: true));

      final fake = _FakeAdapter(null);
      final service = DesktopClipboardService(
        adapter: fake,
        imagesDirResolver: () async => tmp,
      );

      expect(await service.hasImage(), isFalse);
      expect(await service.readAndPersistClipboardImage(), isNull);
      expect(tmp.listSync(), isEmpty);
    });

    test('空字节视为无图片', () async {
      final tmp = await Directory.systemTemp.createTemp('wp05-clip-empty');
      addTearDown(() => tmp.delete(recursive: true));

      final fake = _FakeAdapter(Uint8List(0));
      final service = DesktopClipboardService(
        adapter: fake,
        imagesDirResolver: () async => tmp,
      );

      expect(await service.hasImage(), isFalse);
      expect(await service.readAndPersistClipboardImage(), isNull);
    });

    test('首次读取后内存缓存：适配器只读一次', () async {
      final fake = _FakeAdapter(Uint8List.fromList([7, 7, 7]));
      final service = DesktopClipboardService(adapter: fake);

      await service.hasImage();
      await service.readImageBytes();
      await service.hasImage();

      expect(fake.readCount, 1);
    });

    test('落盘后释放缓存：下一次粘贴会重新读取剪贴板', () async {
      final tmp = await Directory.systemTemp.createTemp('wp05-clip-reset');
      addTearDown(() => tmp.delete(recursive: true));
      final fake = _FakeAdapter(Uint8List.fromList([5, 5, 5]));
      final service = DesktopClipboardService(
        adapter: fake,
        imagesDirResolver: () async => tmp,
      );

      expect(await service.hasImage(), isTrue);
      expect(await service.readAndPersistClipboardImage(), isNotNull);
      expect(fake.readCount, 1, reason: '同一次粘贴流程 hasImage + 落盘只读一次');

      expect(await service.hasImage(), isTrue);
      expect(fake.readCount, 2, reason: '落盘后缓存清空，下次粘贴重新读取');
    });

    test('复制图片走适配器 writeImage 并清空读取缓存', () async {
      final fake = _FakeAdapter(Uint8List.fromList([1, 2]));
      final service = DesktopClipboardService(adapter: fake);
      await service.hasImage();
      expect(fake.readCount, 1);

      await service.copyImageToClipboard(Uint8List.fromList([9, 9]));
      expect(fake.writeCount, 1);

      await service.hasImage();
      expect(fake.readCount, 2);
    });

    test('Windows BMP 剪贴板图片落盘前自动转码为真实 PNG（PNG 魔数）', () async {
      final tmp = await Directory.systemTemp.createTemp('wp05-clip-bmp');
      addTearDown(() => tmp.delete(recursive: true));

      final source = img.Image(width: 4, height: 4);
      final bmpBytes = Uint8List.fromList(img.encodeBmp(source));
      expect(isBmpImageBytes(bmpBytes), isTrue);

      final fake = _FakeAdapter(bmpBytes);
      final service = DesktopClipboardService(
        adapter: fake,
        imagesDirResolver: () async => tmp,
      );

      final markdown = await service.readAndPersistClipboardImage();
      expect(markdown, isNotNull);

      final written = tmp.listSync().single as File;
      final savedBytes = written.readAsBytesSync();
      // PNG magic: 89 50 4E 47 0D 0A 1A 0A
      expect(
        savedBytes.take(8).toList(),
        <int>[0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A],
      );
      expect(img.decodePng(savedBytes), isNotNull);
    });
  });
}
