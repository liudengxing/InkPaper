import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/screens/desktop/editor/live_markdown_blocks.dart';

void main() {
  group('live_markdown_blocks', () {
    test('splits text -> image -> text and round-trips losslessly', () {
      const source = '开头文字\n![示例](file:///C:/a.png)\n结尾文字';
      final blocks = parseLiveMarkdownBlocks(source);

      expect(blocks.length, 3);
      expect(blocks[0], isA<LiveTextBlock>());
      expect(blocks[1], isA<LiveImageBlock>());
      expect(blocks[2], isA<LiveTextBlock>());

      final first = blocks[0] as LiveTextBlock;
      final image = blocks[1] as LiveImageBlock;
      final second = blocks[2] as LiveTextBlock;

      expect(first.text, '开头文字');
      expect(first.start, 0);
      expect(first.end, '开头文字'.length);
      expect(first.startLine, 0);

      expect(image.alt, '示例');
      expect(image.uri, 'file:///C:/a.png');
      expect(image.raw, '![示例](file:///C:/a.png)');
      expect(image.lineNumber, 1);

      expect(second.text, '结尾文字');
      expect(second.startLine, 2);

      expect(joinLiveMarkdownBlocks(blocks), source);
    });

    test('empty string returns single empty text block', () {
      final blocks = parseLiveMarkdownBlocks('');
      expect(blocks.length, 1);
      final text = blocks.single as LiveTextBlock;
      expect(text.text, '');
      expect(text.start, 0);
      expect(text.end, 0);
      expect(text.isSynthetic, isFalse);
      expect(joinLiveMarkdownBlocks(blocks), '');
    });

    test(
        'image-only note appends synthetic trailing empty block without extra newline',
        () {
      const source = '![only](file:///C:/only.png)';
      final blocks = parseLiveMarkdownBlocks(source);

      expect(blocks.length, 2);
      expect(blocks[0], isA<LiveImageBlock>());
      expect(blocks[1], isA<LiveTextBlock>());
      final trailing = blocks[1] as LiveTextBlock;
      expect(trailing.isSynthetic, isTrue);
      expect(trailing.text, '');
      expect(joinLiveMarkdownBlocks(blocks), source);

      // Typing into the synthetic trailing block joins it with '\n'.
      final updated = reindexLiveMarkdownBlocks(<LiveMarkdownBlock>[
        blocks[0],
        trailing.copyWith(text: '后续文字', isSynthetic: false),
      ]);
      expect(joinLiveMarkdownBlocks(updated), '$source\n后续文字');
    });

    test(
        'consecutive images keep exact round-trip with trailing synthetic block',
        () {
      const source = '![a](file:///C:/a.png)\n![b](file:///C:/b.png)';
      final blocks = parseLiveMarkdownBlocks(source);

      expect(blocks.length, 3);
      expect(blocks[0], isA<LiveImageBlock>());
      expect(blocks[1], isA<LiveImageBlock>());
      expect(blocks[2], isA<LiveTextBlock>());
      expect((blocks[2] as LiveTextBlock).isSynthetic, isTrue);
      expect(joinLiveMarkdownBlocks(blocks), source);
    });

    test('images inside fenced code blocks stay inside LiveCodeBlock', () {
      const source = '前言\n```md\n![code](file:///C:/x.png)\n```\n结语';
      final blocks = parseLiveMarkdownBlocks(source);

      expect(blocks.length, 3);
      expect(blocks[0], isA<LiveTextBlock>());
      expect(blocks[1], isA<LiveCodeBlock>());
      expect(blocks[2], isA<LiveTextBlock>());
      expect(blocks.whereType<LiveImageBlock>(), isEmpty);
      expect(
        (blocks[1] as LiveCodeBlock).body,
        '![code](file:///C:/x.png)',
      );
      expect(joinLiveMarkdownBlocks(blocks), source);
    });

    test(r'parses both standard file:/// and legacy Windows file://C:\ URIs',
        () {
      const source =
          '![std](file:///C:/Users/demo/a.png)\n![legacy](file://C:\\Users\\demo\\b.png)';
      final blocks = parseLiveMarkdownBlocks(source);

      expect(blocks.whereType<LiveImageBlock>().length, 2);
      final images = blocks.whereType<LiveImageBlock>().toList();
      expect(images[0].uri, 'file:///C:/Users/demo/a.png');
      expect(images[1].uri, r'file://C:\Users\demo\b.png');
      expect(joinLiveMarkdownBlocks(blocks), source);
    });

    test('removing an image block avoids stray double blank lines', () {
      const source = '开头文字\n\n![示例](file:///C:/a.png)\n\n结尾文字';
      final blocks = parseLiveMarkdownBlocks(source);
      final image = blocks.whereType<LiveImageBlock>().single;

      expect(removeLiveImageFromMarkdown(source, image), '开头文字\n\n结尾文字');
    });

    test('removing leading, trailing, or sole image produces clean Markdown',
        () {
      const leading = '![a](file:///C:/a.png)\n正文';
      final leadingImg =
          parseLiveMarkdownBlocks(leading).whereType<LiveImageBlock>().single;
      expect(removeLiveImageFromMarkdown(leading, leadingImg), '正文');

      const trailing = '正文\n![a](file:///C:/a.png)';
      final trailingImg =
          parseLiveMarkdownBlocks(trailing).whereType<LiveImageBlock>().single;
      expect(removeLiveImageFromMarkdown(trailing, trailingImg), '正文');

      const sole = '![a](file:///C:/a.png)';
      final soleImg =
          parseLiveMarkdownBlocks(sole).whereType<LiveImageBlock>().single;
      expect(removeLiveImageFromMarkdown(sole, soleImg), '');
    });

    test(
        'groupLiveMarkdownBlocks merges 2/3/4/5 consecutive images and keeps single standalone',
        () {
      for (final count in <int>[2, 3, 4, 5]) {
        final md = List<String>.generate(
          count,
          (i) => '![i$i](file:///C:/$i.png)',
        ).join('\n');
        final blocks = parseLiveMarkdownBlocks(md);
        final items = groupLiveMarkdownBlocks(blocks);
        expect(items.length, 2, reason: 'grid + trailing synthetic text');
        expect(items.first, isA<LiveRenderImageGridItem>());
        expect(
          (items.first as LiveRenderImageGridItem).images.length,
          count,
        );
        expect(items.last, isA<LiveRenderTextItem>());
      }

      const single = '前文\n![only](file:///C:/only.png)\n后文';
      final singleItems =
          groupLiveMarkdownBlocks(parseLiveMarkdownBlocks(single));
      expect(singleItems.length, 3);
      expect(singleItems[1], isA<LiveRenderSingleImageItem>());
    });

    test(
        'groupLiveMarkdownBlocks merges across whitespace-only separator but splits on text',
        () {
      const mergedMd = '![a](file:///C:/a.png)\n\n   \n![b](file:///C:/b.png)';
      final mergedItems =
          groupLiveMarkdownBlocks(parseLiveMarkdownBlocks(mergedMd));
      expect(mergedItems.first, isA<LiveRenderImageGridItem>());
      expect((mergedItems.first as LiveRenderImageGridItem).images.length, 2);

      const splitMd = '![a](file:///C:/a.png)\n中间文字\n![b](file:///C:/b.png)';
      final splitItems =
          groupLiveMarkdownBlocks(parseLiveMarkdownBlocks(splitMd));
      expect(splitItems.whereType<LiveRenderImageGridItem>(), isEmpty);
      expect(splitItems.whereType<LiveRenderSingleImageItem>().length, 2);
    });

    test('deleting one image from a multi-image group leaves siblings intact',
        () {
      const source =
          '![a](file:///C:/a.png)\n![b](file:///C:/b.png)\n![c](file:///C:/c.png)';
      final blocks = parseLiveMarkdownBlocks(source);
      final target = blocks[1] as LiveImageBlock;
      expect(
        removeLiveImageFromMarkdown(source, target),
        '![a](file:///C:/a.png)\n![c](file:///C:/c.png)',
      );
    });

    test(
        'byte-for-byte lossless round-trip across text, image, rule, code, and todo blocks',
        () {
      const mixed = '标题段落\n'
          '\n'
          '---\n'
          '***\n'
          '___\n'
          '\n'
          '- [ ] 未完成任务\n'
          '- [x] 已完成任务\n'
          '  * [ ] 缩进待办\n'
          '+ [X] 大写勾选\n'
          '\n'
          '```dart\n'
          'final a = "---";\n'
          '- [ ] not a todo\n'
          '![not](file:///C:/no.png)\n'
          '```\n'
          '\n'
          '```\n'
          '\n'
          '```\n'
          '\n'
          '~~~\n'
          '~~~\n'
          '\n'
          '![图](file:///C:/a.png)\n'
          '结尾';

      final blocks = parseLiveMarkdownBlocks(mixed);
      expect(joinLiveMarkdownBlocks(blocks), mixed);
      expect(blocks.whereType<LiveRuleBlock>().length, 3);
      expect(blocks.whereType<LiveTodoBlock>().length, 4);
      expect(blocks.whereType<LiveCodeBlock>().length, 3);
      expect(blocks.whereType<LiveImageBlock>().length, 1);

      final codes = blocks.whereType<LiveCodeBlock>().toList();
      expect(codes[0].language, 'dart');
      expect(codes[0].hasBodyLine, isTrue);
      expect(
        codes[0].body,
        'final a = "---";\n- [ ] not a todo\n![not](file:///C:/no.png)',
      );
      expect(codes[1].language, '');
      expect(codes[1].hasBodyLine, isTrue);
      expect(codes[1].body, '');
      expect(codes[2].openingLine, '~~~');
      expect(codes[2].closingLine, '~~~');
      expect(codes[2].hasBodyLine, isFalse);
      expect(codes[2].body, '');

      final todos = blocks.whereType<LiveTodoBlock>().toList();
      expect(todos[0].checked, isFalse);
      expect(todos[1].checked, isTrue);
      expect(todos[2].indent, '  ');
      expect(todos[2].marker, '*');
      expect(todos[3].marker, '+');
      expect(todos[3].checked, isTrue);
    });

    test(
        'trailing rule and code blocks append synthetic empty text block without extra newline',
        () {
      const ruleDoc = '前文\n---';
      final ruleBlocks = parseLiveMarkdownBlocks(ruleDoc);
      expect(ruleBlocks.last, isA<LiveTextBlock>());
      expect((ruleBlocks.last as LiveTextBlock).isSynthetic, isTrue);
      expect(joinLiveMarkdownBlocks(ruleBlocks), ruleDoc);

      const codeDoc = '前文\n```js\nconsole.log(1);\n```';
      final codeBlocks = parseLiveMarkdownBlocks(codeDoc);
      expect(codeBlocks.last, isA<LiveTextBlock>());
      expect((codeBlocks.last as LiveTextBlock).isSynthetic, isTrue);
      expect(joinLiveMarkdownBlocks(codeBlocks), codeDoc);
    });

    test('unclosed fenced code block stays in LiveTextBlock losslessly', () {
      const unclosed = '前言\n```dart\nfinal x = 1;\n---\n- [ ] stay';
      final blocks = parseLiveMarkdownBlocks(unclosed);
      expect(blocks.length, 1);
      expect(blocks.single, isA<LiveTextBlock>());
      expect(joinLiveMarkdownBlocks(blocks), unclosed);
    });

    test('nested fenced block inside unclosed outer fence stays in text block',
        () {
      const doc = '前文\n````md\n```dart\nfinal a = 1;\n```\n未闭合结尾';
      final blocks = parseLiveMarkdownBlocks(doc);
      expect(blocks.length, 1);
      expect(blocks.single, isA<LiveTextBlock>());
      expect(joinLiveMarkdownBlocks(blocks), doc);
    });
  });
}
