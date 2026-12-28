import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/utils/local_file_uri.dart';

void main() {
  group('toLocalFileUri', () {
    test('Windows 盘符路径（含中文与空格）产出标准 file:/// URI', () {
      const path = r'C:\Users\张三\我的 图片\a b.png';
      final uri = toLocalFileUri(path);

      expect(
        uri,
        'file:///C:/Users/%E5%BC%A0%E4%B8%89/'
        '%E6%88%91%E7%9A%84%20%E5%9B%BE%E7%89%87/a%20b.png',
      );
      expect(uri, isNot(contains(r'\')));
      expect(uri.toLowerCase(), isNot(startsWith('file://c:')));
      final parsed = Uri.parse(uri);
      expect(parsed.scheme, 'file');
      expect(parsed.host, isEmpty);
      expect(parsed.port, 0); // file scheme 默认端口，不触发 Invalid port
      expect(parsed.toFilePath(windows: true), path);
    });

    test('POSIX / Android 路径产出 file:///data/...', () {
      const path =
          '/data/user/0/com.didichou.inkpaper/app_flutter/images/a b.png';
      final uri = toLocalFileUri(path);

      expect(
        uri,
        'file:///data/user/0/com.didichou.inkpaper/app_flutter/images/a%20b.png',
      );
      expect(localPathFromFileUri(uri), path);
    });

    test(r'历史 file://C:\... 与 /C:/ 根相对盘符都能归一为标准 URI', () {
      expect(
        toLocalFileUri(r'file://C:\Users\a b.png'),
        'file:///C:/Users/a%20b.png',
      );
      expect(toLocalFileUri('/C:/Users/a.png'), 'file:///C:/Users/a.png');
    });
  });

  group('localPathFromFileUri', () {
    test('(a) 标准 file:///C:/... 与百分号编码中文/空格', () {
      expect(
        localPathFromFileUri('file:///C:/Users/a%20b.png'),
        r'C:\Users\a b.png',
      );
      expect(
        localPathFromFileUri(
          'file:///C:/Users/%E5%BC%A0%E4%B8%89/a%20b.png',
        ),
        r'C:\Users\张三\a b.png',
      );
      expect(
        localPathFromFileUri('file:///data/user/0/app_flutter/images/x.png'),
        '/data/user/0/app_flutter/images/x.png',
      );
    });

    test(r'(b) 历史 file://C:\...、file://C:/...、file://C:%5C... 全部兼容且不抛异常', () {
      final inputs = <String, String>{
        r'file://C:\Users\a b.png': r'C:\Users\a b.png',
        'file://C:/Users/a%20b.png': r'C:\Users\a b.png',
        'file://C:%5CUsers%5Ca.png': r'C:\Users\a.png',
        'file://D:%5C%E5%9B%BE%20%E7%89%87%5Ca%20b.png': r'D:\图 片\a b.png',
        // 非标准小写盘符同样规整
        r'file://c:\data\x.png': r'c:\data\x.png',
      };
      for (final entry in inputs.entries) {
        expect(
          () => localPathFromFileUri(entry.key),
          returnsNormally,
          reason: entry.key,
        );
        expect(localPathFromFileUri(entry.key), entry.value, reason: entry.key);
      }
    });

    test('(c) 普通绝对路径原样返回，不误解码文件名里的百分号', () {
      expect(
        localPathFromFileUri(r'C:\Users\100%20真实.png'),
        r'C:\Users\100%20真实.png',
      );
      expect(
        localPathFromFileUri('/data/user/0/a b.png'),
        '/data/user/0/a b.png',
      );
    });

    test('畸形输入绝不抛出 FormatException', () {
      const nasty = <String>[
        '',
        'file:',
        'file://',
        'file://C:',
        'file://C:%ZZ',
        'file://C:999999999999999999',
        'file://[broken',
        r'file://C:\Users\%E4%B8',
        'FILE:///C:/Users/A.png',
      ];
      for (final raw in nasty) {
        expect(() => localPathFromFileUri(raw), returnsNormally, reason: raw);
        final out = toLocalFileUri(raw);
        if (out.startsWith('file:///')) {
          expect(
            () => Uri.parse(out).toFilePath(windows: true),
            returnsNormally,
          );
        }
      }
    });
  });

  group('normalizeMarkdownLocalFileUris', () {
    test('正文遗留的 Windows 非标准 file:// 全部改写为可安全 Uri.parse 的形式', () {
      const markdown = '旧图 ![a](file://C:\\Users\\张三\\a.png)\n'
          '编码图 ![b](file://C:%5CUsers%5Cpic.png)'
          '\n'
          r'尖括号 ![c](<file://D:\我的 图\b.png>)'
          '\n'
          r'<img src="file://C:\Users\html.png">';

      final normalized = normalizeMarkdownLocalFileUris(markdown);

      expect(normalized, contains('![a](file:///C:/Users/'));
      expect(normalized, contains('![b](file:///C:/Users/pic.png)'));
      expect(normalized, contains('![c](<file:///D:/'));
      expect(normalized, contains('src="file:///C:/Users/html.png"'));
      expect(normalized, isNot(contains('file://C:')));
      expect(normalized, isNot(contains('%5C')));
      expect(normalizeMarkdownLocalFileUris(normalized), normalized);

      // 验证送入 flutter_markdown 前的每个目标 URI 都能被 Uri.parse 正常解析。
      final uriPattern = RegExp(r'file:\/\/[^)\s>"]+');
      for (final m in uriPattern.allMatches(normalized)) {
        final raw = m.group(0)!;
        final uri = Uri.tryParse(raw);
        expect(uri, isNotNull, reason: raw);
        expect(uri!.host, isEmpty, reason: raw);
        expect(
          () => uri.toFilePath(windows: true),
          returnsNormally,
          reason: raw,
        );
      }
    });

    test('已是标准 URI 与 POSIX 路径的正文保持逐字节不变', () {
      const clean = '标准 ![a](file:///C:/Users/a%20b.png)\n'
          '安卓 ![b](file:///data/user/0/app_flutter/images/x.png)\n'
          '外链 ![c](https://example.com/a.png?x=file://foo)';
      expect(normalizeMarkdownLocalFileUris(clean), clean);
    });
    test('带空格与可选标题的历史 Markdown file:// 链接同样规范化', () {
      const md = r'![旧图](file://C:\我的 图片\a b.png "旧标题") 与 '
          r'![](<file://C:\dir name\pic.png>)';
      final normalized = normalizeMarkdownLocalFileUris(md);
      expect(
        normalized,
        contains(
          'file:///C:/%E6%88%91%E7%9A%84%20%E5%9B%BE%E7%89%87/a%20b.png "旧标题"',
        ),
      );
      expect(normalized, contains('](<file:///C:/dir%20name/pic.png>)'));
      const posixWithSpace = '![图](file:///tmp/历史 图片/老图.png)';
      final normalizedPosix = normalizeMarkdownLocalFileUris(posixWithSpace);
      expect(
        normalizedPosix,
        '![图](file:///tmp/%E5%8E%86%E5%8F%B2%20%E5%9B%BE%E7%89%87/%E8%80%81%E5%9B%BE.png)',
      );
      expect(normalizeMarkdownLocalFileUris(normalizedPosix), normalizedPosix);
      expect(
        () => Uri.parse(
          normalized
              .split('](')
              .last
              .split(')')
              .first
              .replaceAll('<', '')
              .replaceAll('>', '')
              .split(' ')
              .first,
        ),
        returnsNormally,
      );
    });

    test('保留 non-BMP emoji 代理对、平衡括号与 UNC 路径往返', () {
      const emojiPath = r'file://C:\Users\📸\a%20b.png';
      expect(localPathFromFileUri(emojiPath), r'C:\Users\📸\a b.png');

      const uncPath = r'\\server\share\dir\a b.png';
      final uncUri = toLocalFileUri(uncPath);
      expect(uncUri, 'file://server/share/dir/a%20b.png');
      expect(localPathFromFileUri(uncUri), uncPath);

      const mdParens = r'![图](file://C:\Users\photo (1).png)';
      final normalized = normalizeMarkdownLocalFileUris(mdParens);
      expect(normalized, '![图](file:///C:/Users/photo%20(1).png)');
    });
  });
}
