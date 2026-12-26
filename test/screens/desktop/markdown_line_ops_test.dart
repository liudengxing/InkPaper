import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/screens/desktop/editor/live_markdown_blocks.dart';
import 'package:inkpaper/screens/desktop/editor/markdown_line_ops.dart';

void main() {
  group('detectLineType', () {
    test('detects all 8 line types including leading indentation', () {
      expect(detectLineType('plain text'), MarkdownLineType.paragraph);
      expect(detectLineType('  indented plain'), MarkdownLineType.paragraph);
      expect(detectLineType('#### too deep'), MarkdownLineType.paragraph);

      expect(detectLineType('# Title'), MarkdownLineType.h1);
      expect(detectLineType('  # Indented H1'), MarkdownLineType.h1);
      expect(detectLineType('## Subtitle'), MarkdownLineType.h2);
      expect(detectLineType('\t### Section'), MarkdownLineType.h3);

      expect(detectLineType('> Quote'), MarkdownLineType.quote);
      expect(detectLineType('  > Nested quote'), MarkdownLineType.quote);

      expect(detectLineType('- Item'), MarkdownLineType.bullet);
      expect(detectLineType('* Item'), MarkdownLineType.bullet);
      expect(detectLineType('  + Item'), MarkdownLineType.bullet);

      expect(detectLineType('1. First'), MarkdownLineType.ordered);
      expect(detectLineType('12) Twelfth'), MarkdownLineType.ordered);
      expect(detectLineType('\t3. Indented'), MarkdownLineType.ordered);

      expect(detectLineType('- [ ] Task'), MarkdownLineType.todo);
      expect(detectLineType('- [x] Done'), MarkdownLineType.todo);
      expect(detectLineType('  * [X] Done upper'), MarkdownLineType.todo);
      expect(detectLineType('\t+ [ ] Plus todo'), MarkdownLineType.todo);
    });

    test('prioritizes todo over bullet and heading levels cleanly', () {
      expect(detectLineType('- [ ] Check'), MarkdownLineType.todo);
      expect(detectLineType('### H3'), MarkdownLineType.h3);
      expect(detectLineType('## H2'), MarkdownLineType.h2);
      expect(detectLineType('# H1'), MarkdownLineType.h1);
    });
  });

  group('convertLineFormat', () {
    test('converts paragraph to every target format and toggles back', () {
      const cases = <(MarkdownLineType, String)>[
        (MarkdownLineType.h1, '# hello'),
        (MarkdownLineType.h2, '## hello'),
        (MarkdownLineType.h3, '### hello'),
        (MarkdownLineType.quote, '> hello'),
        (MarkdownLineType.bullet, '- hello'),
        (MarkdownLineType.ordered, '1. hello'),
        (MarkdownLineType.todo, '- [ ] hello'),
      ];

      for (final (type, expected) in cases) {
        final applied = convertLineFormat(
          'hello',
          const TextSelection.collapsed(offset: 2),
          type,
        );
        expect(applied, isNotNull);
        expect(applied!.text, expected);
        final prefixLen = expected.length - 'hello'.length;
        expect(
          applied.selection,
          TextSelection.collapsed(offset: prefixLen + 2),
        );

        final toggled = convertLineFormat(
          applied.text,
          applied.selection,
          type,
        );
        expect(toggled, isNotNull);
        expect(toggled!.text, 'hello');
        expect(toggled.selection, const TextSelection.collapsed(offset: 2));
      }
    });

    test('preserves leading indent and calibrates caret out of prefix', () {
      final result = convertLineFormat(
        '  - [ ] 任务正文',
        const TextSelection.collapsed(offset: 4),
        MarkdownLineType.h1,
      );
      expect(result, isNotNull);
      expect(result!.text, '  # 任务正文');
      expect(result.selection, const TextSelection.collapsed(offset: 4));

      final cjk = convertLineFormat(
        '你好世界',
        const TextSelection.collapsed(offset: 2),
        MarkdownLineType.quote,
      );
      expect(cjk, isNotNull);
      expect(cjk!.text, '> 你好世界');
      expect(cjk.selection, const TextSelection.collapsed(offset: 4));
    });

    test('batch converts multi-line selection and ignores trailing col 0', () {
      const text = 'first\nsecond\nthird';
      final res = convertLineFormat(
        text,
        const TextSelection(baseOffset: 0, extentOffset: 13),
        MarkdownLineType.bullet,
      );
      expect(res, isNotNull);
      expect(res!.text, '- first\n- second\nthird');

      final toggleAll = convertLineFormat(
        '- one\n- two',
        const TextSelection(baseOffset: 2, extentOffset: 11),
        MarkdownLineType.bullet,
      );
      expect(toggleAll, isNotNull);
      expect(toggleAll!.text, 'one\ntwo');
      expect(
        toggleAll.selection,
        const TextSelection(baseOffset: 0, extentOffset: 7),
      );
    });
  });

  group('moveLines', () {
    test('moves single line up and down while preserving caret offset', () {
      const text = 'alpha\nbeta\ngamma';
      final up = moveLines(
        text,
        const TextSelection.collapsed(offset: 8),
        up: true,
      );
      expect(up, isNotNull);
      expect(up!.text, 'beta\nalpha\ngamma');
      expect(up.selection, const TextSelection.collapsed(offset: 2));

      final down = moveLines(
        text,
        const TextSelection.collapsed(offset: 8),
        up: false,
      );
      expect(down, isNotNull);
      expect(down!.text, 'alpha\ngamma\nbeta');
      expect(down.selection, const TextSelection.collapsed(offset: 14));
    });

    test('returns null at top and bottom boundaries', () {
      const text = 'first\nsecond';
      expect(
        moveLines(text, const TextSelection.collapsed(offset: 0), up: true),
        isNull,
      );
      expect(
        moveLines(text, const TextSelection.collapsed(offset: 8), up: false),
        isNull,
      );
    });

    test('moves multi-line selection across image and todo lines', () {
      const text = '![a](file:///a.png)\n- [ ] task1\n- [ ] task2\nend';
      final moved = moveLines(
        text,
        const TextSelection(baseOffset: 20, extentOffset: 43),
        up: true,
      );
      expect(moved, isNotNull);
      expect(moved!.text, '- [ ] task1\n- [ ] task2\n![a](file:///a.png)\nend');
      expect(
        moved.selection,
        const TextSelection(baseOffset: 0, extentOffset: 23),
      );
    });

    test('jumps atomically over complete fenced code block up and down', () {
      const text = 'before\n```dart\nfinal a = 1;\n```\nafter';
      final down = moveLines(
        text,
        const TextSelection.collapsed(offset: 2),
        up: false,
      );
      expect(down, isNotNull);
      expect(down!.text, '```dart\nfinal a = 1;\n```\nbefore\nafter');
      expect(down.selection, const TextSelection.collapsed(offset: 27));

      final afterOffset = text.indexOf('after') + 2;
      final up = moveLines(
        text,
        TextSelection.collapsed(offset: afterOffset),
        up: true,
      );
      expect(up, isNotNull);
      expect(up!.text, 'before\nafter\n```dart\nfinal a = 1;\n```');
      expect(up.selection, const TextSelection.collapsed(offset: 9));
    });

    test('keeps lines inside fenced code block bounded by fence lines', () {
      const text = 'top\n```dart\nline1\nline2\n```\nbottom';
      final line1Offset = text.indexOf('line1') + 1;
      final line2Offset = text.indexOf('line2') + 2;

      expect(
        moveLines(text, TextSelection.collapsed(offset: line1Offset), up: true),
        isNull,
      );
      expect(
        moveLines(
          text,
          TextSelection.collapsed(offset: line2Offset),
          up: false,
        ),
        isNull,
      );

      final swapped = moveLines(
        text,
        TextSelection.collapsed(offset: line1Offset),
        up: false,
      );
      expect(swapped, isNotNull);
      expect(swapped!.text, 'top\n```dart\nline2\nline1\n```\nbottom');
      expect(
        swapped.selection,
        TextSelection.collapsed(offset: swapped.text.indexOf('line1') + 1),
      );
    });
  });

  group('duplicateLines and deleteLines', () {
    test('duplicates single and multi-line selections below', () {
      final single = duplicateLines(
        'hello\nworld',
        const TextSelection.collapsed(offset: 2),
      );
      expect(single, isNotNull);
      expect(single!.text, 'hello\nhello\nworld');
      expect(single.selection, const TextSelection.collapsed(offset: 8));

      final multi = duplicateLines(
        'a\nb\nc',
        const TextSelection(baseOffset: 0, extentOffset: 3),
      );
      expect(multi, isNotNull);
      expect(multi!.text, 'a\nb\na\nb\nc');
      expect(
        multi.selection,
        const TextSelection(baseOffset: 4, extentOffset: 7),
      );
    });

    test('deletes first, middle, last, and sole lines cleanly', () {
      final first = deleteLines(
        'a\nb\nc',
        const TextSelection.collapsed(offset: 0),
      );
      expect(first!.text, 'b\nc');
      expect(first.selection, const TextSelection.collapsed(offset: 0));

      final last = deleteLines(
        'a\nb\nc',
        const TextSelection.collapsed(offset: 4),
      );
      expect(last!.text, 'a\nb');
      expect(last.selection, const TextSelection.collapsed(offset: 2));

      final sole = deleteLines(
        'only',
        const TextSelection.collapsed(offset: 2),
      );
      expect(sole!.text, '');
      expect(sole.selection, const TextSelection.collapsed(offset: 0));
    });
  });

  group('reorderLiveMarkdownBlocks', () {
    test('ignores trailing synthetic block and reorders forward/backward', () {
      const md = 'intro\n---\n```dart\nprint(1);\n```';
      final blocks = parseLiveMarkdownBlocks(md);
      expect(blocks.last, isA<LiveTextBlock>());
      expect((blocks.last as LiveTextBlock).isSynthetic, isTrue);

      final forward = reorderLiveMarkdownBlocks(blocks, 0, 3);
      expect(forward, '---\n```dart\nprint(1);\n```\nintro');
      expect(
        joinLiveMarkdownBlocks(parseLiveMarkdownBlocks(forward)),
        forward,
      );

      final backward = reorderLiveMarkdownBlocks(blocks, 2, 0);
      expect(backward, '```dart\nprint(1);\n```\nintro\n---');
      expect(
        joinLiveMarkdownBlocks(parseLiveMarkdownBlocks(backward)),
        backward,
      );
    });

    test('returns unchanged markdown on out-of-bounds or no-op indices', () {
      const md = 'a\n---\nb';
      final blocks = parseLiveMarkdownBlocks(md);
      expect(reorderLiveMarkdownBlocks(blocks, -1, 1), md);
      expect(reorderLiveMarkdownBlocks(blocks, 0, 99), md);
      expect(reorderLiveMarkdownBlocks(blocks, 0, 0), md);
      expect(reorderLiveMarkdownBlocks(blocks, 0, 1), md);
    });
  });

  group('moveLiveMarkdownBlockOneStep', () {
    test('steps image up and down one blank-separated paragraph at a time', () {
      const start = '段落1\n\n段落2\n\n![图](file:///a.png)';
      final up1 = moveLiveMarkdownBlockOneStep(
        parseLiveMarkdownBlocks(start),
        1,
        up: true,
      );
      expect(up1, '段落1\n\n![图](file:///a.png)\n\n段落2');

      final up2 = moveLiveMarkdownBlockOneStep(
        parseLiveMarkdownBlocks(up1),
        1,
        up: true,
      );
      expect(up2, '![图](file:///a.png)\n\n段落1\n\n段落2');

      final down1 = moveLiveMarkdownBlockOneStep(
        parseLiveMarkdownBlocks(up2),
        0,
        up: false,
      );
      expect(down1, '段落1\n\n![图](file:///a.png)\n\n段落2');

      final down2 = moveLiveMarkdownBlockOneStep(
        parseLiveMarkdownBlocks(down1),
        1,
        up: false,
      );
      expect(down2, start);
    });

    test('steps image up and down one adjacent line at a time', () {
      const start = '行1\n行2\n![图](file:///a.png)';
      final up1 = moveLiveMarkdownBlockOneStep(
        parseLiveMarkdownBlocks(start),
        1,
        up: true,
      );
      expect(up1, '行1\n![图](file:///a.png)\n行2');

      final up2 = moveLiveMarkdownBlockOneStep(
        parseLiveMarkdownBlocks(up1),
        1,
        up: true,
      );
      expect(up2, '![图](file:///a.png)\n行1\n行2');

      final down1 = moveLiveMarkdownBlockOneStep(
        parseLiveMarkdownBlocks(up2),
        0,
        up: false,
      );
      expect(down1, '行1\n![图](file:///a.png)\n行2');

      final down2 = moveLiveMarkdownBlockOneStep(
        parseLiveMarkdownBlocks(down1),
        1,
        up: false,
      );
      expect(down2, start);
    });

    test('swaps cleanly across adjacent standalone blocks', () {
      const ruleAndImage = '---\n![图](file:///a.png)';
      expect(
        moveLiveMarkdownBlockOneStep(
          parseLiveMarkdownBlocks(ruleAndImage),
          1,
          up: true,
        ),
        '![图](file:///a.png)\n---',
      );
      expect(
        moveLiveMarkdownBlockOneStep(
          parseLiveMarkdownBlocks(ruleAndImage),
          0,
          up: false,
        ),
        '![图](file:///a.png)\n---',
      );

      const codeAndTodo = '```dart\nfinal x = 1;\n```\n- [ ] task';
      expect(
        moveLiveMarkdownBlockOneStep(
          parseLiveMarkdownBlocks(codeAndTodo),
          0,
          up: false,
        ),
        '- [ ] task\n```dart\nfinal x = 1;\n```',
      );
    });

    test('returns unchanged markdown at boundaries or invalid index', () {
      const md = 'a\n---\nb';
      final blocks = parseLiveMarkdownBlocks(md);
      expect(moveLiveMarkdownBlockOneStep(blocks, -1, up: true), md);
      expect(moveLiveMarkdownBlockOneStep(blocks, 0, up: true), md);
      expect(moveLiveMarkdownBlockOneStep(blocks, 2, up: false), md);
      expect(moveLiveMarkdownBlockOneStep(blocks, 99, up: false), md);
    });
  });
}
