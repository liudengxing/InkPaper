import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/screens/desktop/editor/markdown_smart_editing.dart';

MarkdownEditingResult _enter(String text, int cursor) {
  const logic = MarkdownSmartEditing();
  final result = logic.handleEnter(
    text,
    TextSelection.collapsed(offset: cursor),
  );
  expect(result, isNotNull, reason: 'Enter 应拦截当前行前缀');
  return result!;
}

MarkdownEditingResult _tab(
  String text,
  int start,
  int end, {
  bool shift = false,
}) {
  const logic = MarkdownSmartEditing();
  final result = logic.handleTab(
    text,
    TextSelection(baseOffset: start, extentOffset: end),
    shift: shift,
  );
  expect(result, isNotNull);
  return result!;
}

void main() {
  group('回车自动续行', () {
    test('无序列表 - 续行并保留缩进', () {
      final result = _enter('- 项目一', 5);
      expect(result.text, '- 项目一\n- ');
      expect(result.selection, const TextSelection.collapsed(offset: 8));
    });

    test('无序列表 * 续行', () {
      final result = _enter('* 任务', 4);
      expect(result.text, '* 任务\n* ');
    });

    test('有序列表编号 1. 递增为 2.', () {
      final result = _enter('1. 第一节', 6);
      expect(result.text, '1. 第一节\n2. ');
    });

    test('有序列表 9. 递增为 10.', () {
      final result = _enter('9. 第九节', 6);
      expect(result.text, '9. 第九节\n10. ');
    });

    test('待办 - [ ] 续行保持未勾选', () {
      final result = _enter('- [ ] 待办事项', 10);
      expect(result.text, '- [ ] 待办事项\n- [ ] ');
    });

    test('已勾选 - [x] 续行变为未勾选 - [ ]', () {
      final result = _enter('- [x] 已完成', 9);
      expect(result.text, '- [x] 已完成\n- [ ] ');
      expect(result.selection, const TextSelection.collapsed(offset: 16));
    });

    test('列表项中间按 Enter 在光标处拆分到下一条', () {
      final result = _enter('- [ ] 买牛奶', 7);
      expect(result.text, '- [ ] 买\n- [ ] 牛奶');
      expect(result.selection, const TextSelection.collapsed(offset: 14));
    });

    test('光标位于前缀之前按 Enter 不拦截', () {
      const logic = MarkdownSmartEditing();
      final result = logic.handleEnter(
        '- [ ] 买牛奶',
        const TextSelection.collapsed(offset: 0),
      );
      expect(result, isNull);
    });

    test('引用 > 续行', () {
      final result = _enter('> 引用内容', 6);
      expect(result.text, '> 引用内容\n> ');
    });

    test('缩进子项续行保留前导空格', () {
      final result = _enter('  - 子项', 6);
      expect(result.text, '  - 子项\n  - ');
    });

    test('空无序列表项再按 Enter 清除前缀', () {
      final result = _enter('- ', 2);
      expect(result.text, '');
      expect(result.selection, const TextSelection.collapsed(offset: 0));
    });

    test('空待办项再按 Enter 清除前缀', () {
      final result = _enter('- [ ] ', 6);
      expect(result.text, '');
    });

    test('空有序列表项再按 Enter 清除前缀', () {
      final result = _enter('3. ', 3);
      expect(result.text, '');
    });

    test('普通行不拦截', () {
      const logic = MarkdownSmartEditing();
      final result = logic.handleEnter(
        '普通正文',
        const TextSelection.collapsed(offset: 4),
      );
      expect(result, isNull);
    });

    test('选区非折叠时不拦截', () {
      const logic = MarkdownSmartEditing();
      final result = logic.handleEnter(
        '- 项目',
        const TextSelection(baseOffset: 0, extentOffset: 4),
      );
      expect(result, isNull);
    });
  });

  group('Tab / Shift+Tab 缩进', () {
    test('单行 Tab 缩进 2 空格', () {
      final result = _tab('abc', 3, 3);
      expect(result.text, '  abc');
      expect(result.selection.baseOffset, 5);
    });

    test('选中多行 Tab 全部缩进', () {
      final result = _tab('第一行\n第二行', 0, 7);
      expect(result.text, '  第一行\n  第二行');
    });

    test('单行 Shift+Tab 反缩进', () {
      final result = _tab('  abc', 5, 5, shift: true);
      expect(result.text, 'abc');
    });

    test('多行 Shift+Tab 全部反缩进', () {
      final result = _tab('  第一行\n  第二行', 0, 10, shift: true);
      expect(result.text, '第一行\n第二行');
    });

    test('反缩进最多移除 2 个空格', () {
      final result = _tab('    四个空格', 6, 6, shift: true);
      expect(result.text, '  四个空格');
    });

    test('无前置空格的行反缩进保持不变', () {
      final result = _tab('abc', 3, 3, shift: true);
      expect(result.text, 'abc');
    });
  });

  group('格式化快捷键包裹', () {
    test('Ctrl+B 包裹选区并保持选中内层', () {
      const logic = MarkdownSmartEditing();
      final result = logic.handleFormat(
        '加粗文字',
        const TextSelection(baseOffset: 0, extentOffset: 4),
        MarkdownFormatAction.bold,
      );
      expect(result!.text, '**加粗文字**');
      expect(result.selection.baseOffset, 2);
      expect(result.selection.extentOffset, 6);
    });

    test('Ctrl+B 无选区插入成对标记，光标留在中间', () {
      const logic = MarkdownSmartEditing();
      final result = logic.handleFormat(
        '',
        const TextSelection.collapsed(offset: 0),
        MarkdownFormatAction.bold,
      );
      expect(result!.text, '****');
      expect(result.selection, const TextSelection.collapsed(offset: 2));
    });

    test('已有加粗标记再次触发取消包裹', () {
      const logic = MarkdownSmartEditing();
      final result = logic.handleFormat(
        '**加粗文字**',
        const TextSelection(baseOffset: 2, extentOffset: 6),
        MarkdownFormatAction.bold,
      );
      expect(result!.text, '加粗文字');
      expect(result.selection.baseOffset, 0);
      expect(result.selection.extentOffset, 4);
    });

    test('Ctrl+I 斜体包裹选区', () {
      const logic = MarkdownSmartEditing();
      final result = logic.handleFormat(
        '斜体',
        const TextSelection(baseOffset: 0, extentOffset: 2),
        MarkdownFormatAction.italic,
      );
      expect(result!.text, '*斜体*');
    });

    test('Ctrl+` 行内代码包裹选区', () {
      const logic = MarkdownSmartEditing();
      final result = logic.handleFormat(
        'code',
        const TextSelection(baseOffset: 0, extentOffset: 4),
        MarkdownFormatAction.code,
      );
      expect(result!.text, '`code`');
    });

    test('Ctrl+Shift+X 删除线包裹选区', () {
      const logic = MarkdownSmartEditing();
      final result = logic.handleFormat(
        '旧内容',
        const TextSelection(baseOffset: 0, extentOffset: 3),
        MarkdownFormatAction.strikethrough,
      );
      expect(result!.text, '~~旧内容~~');
    });

    test('Ctrl+K 链接包裹选区文字', () {
      const logic = MarkdownSmartEditing();
      final result = logic.handleFormat(
        '官网',
        const TextSelection(baseOffset: 0, extentOffset: 2),
        MarkdownFormatAction.link,
      );
      expect(result!.text, '[官网](https://)');
      expect(result.selection.baseOffset, 1);
      expect(result.selection.extentOffset, 3);
    });

    test('Ctrl+K 空光标插入 []() 并定位到方括号内', () {
      const logic = MarkdownSmartEditing();
      final result = logic.handleFormat(
        '',
        const TextSelection.collapsed(offset: 0),
        MarkdownFormatAction.link,
      );
      expect(result!.text, '[]()');
      expect(result.selection, const TextSelection.collapsed(offset: 1));
    });
  });

  group('成对符号自动闭合', () {
    test('输入 ( 自动补全 ) 并把光标放中间', () {
      const logic = MarkdownSmartEditing();
      final result = logic.handleCharacter(
        '',
        const TextSelection.collapsed(offset: 0),
        '(',
      );
      expect(result!.text, '()');
      expect(result.selection, const TextSelection.collapsed(offset: 1));
    });

    test('右侧已有右半符号时跳过不重复插入', () {
      const logic = MarkdownSmartEditing();
      final result = logic.handleCharacter(
        '()',
        const TextSelection.collapsed(offset: 1),
        ')',
      );
      expect(result!.text, '()');
      expect(result.selection, const TextSelection.collapsed(offset: 2));
    });

    test('选中文字时括号包裹选区', () {
      const logic = MarkdownSmartEditing();
      final result = logic.handleCharacter(
        '文字',
        const TextSelection(baseOffset: 0, extentOffset: 2),
        '(',
      );
      expect(result!.text, '(文字)');
      expect(result.selection.baseOffset, 1);
      expect(result.selection.extentOffset, 3);
    });

    test('反引号自动闭合', () {
      const logic = MarkdownSmartEditing();
      final result = logic.handleCharacter(
        '',
        const TextSelection.collapsed(offset: 0),
        '`',
      );
      expect(result!.text, '``');
    });

    test('开关关闭时不自动闭合', () {
      const logic = MarkdownSmartEditing(autoClosePairs: false);
      final result = logic.handleCharacter(
        '',
        const TextSelection.collapsed(offset: 0),
        '(',
      );
      expect(result, isNull);
    });

    test('非成对符号不拦截', () {
      const logic = MarkdownSmartEditing();
      final result = logic.handleCharacter(
        'abc',
        const TextSelection.collapsed(offset: 3),
        'x',
      );
      expect(result, isNull);
    });

    test('以换行开头的文本在 offset 0 按 Enter/Tab 不抛 RangeError', () {
      const logic = MarkdownSmartEditing();
      expect(
        logic.handleEnter('\n- item', const TextSelection.collapsed(offset: 0)),
        isNull,
      );
      final tabbed = logic.handleTab(
        '\nabc',
        const TextSelection.collapsed(offset: 0),
        shift: false,
      );
      expect(tabbed, isNotNull);
      expect(tabbed!.text, '  \nabc');
    });

    test('非对称成对符号允许嵌套闭合：((|)) 与 [[|]]', () {
      const logic = MarkdownSmartEditing();
      final nestedParen = logic.handleCharacter(
        '()',
        const TextSelection.collapsed(offset: 1),
        '(',
      );
      expect(nestedParen!.text, '(())');
      expect(nestedParen.selection, const TextSelection.collapsed(offset: 2));

      final wikiLink = logic.handleCharacter(
        '[]',
        const TextSelection.collapsed(offset: 1),
        '[',
      );
      expect(wikiLink!.text, '[[]]');
      expect(wikiLink.selection, const TextSelection.collapsed(offset: 2));
    });

    test('连续三个反引号围栏不自动补第四个反引号', () {
      const logic = MarkdownSmartEditing();
      final third = logic.handleCharacter(
        '``',
        const TextSelection.collapsed(offset: 2),
        '`',
      );
      expect(third, isNull);
    });

    test('多行 Tab 缩进时 baseOffset 仅按首行增量偏移', () {
      const logic = MarkdownSmartEditing();
      final res = logic.handleTab(
        '第一行\n第二行',
        const TextSelection(baseOffset: 0, extentOffset: 7),
        shift: false,
      );
      expect(res!.text, '  第一行\n  第二行');
      expect(res.selection.baseOffset, 2);
      expect(res.selection.extentOffset, 11);
    });

    test('MarkdownPairCloserFormatter 支持选区包裹且在 IME 组合态放行', () {
      const formatter = MarkdownPairCloserFormatter();
      final wrapped = formatter.formatEditUpdate(
        const TextEditingValue(
          text: '文字',
          selection: TextSelection(baseOffset: 0, extentOffset: 2),
        ),
        const TextEditingValue(
          text: '(',
          selection: TextSelection.collapsed(offset: 1),
        ),
      );
      expect(wrapped.text, '(文字)');
      expect(
        wrapped.selection,
        const TextSelection(baseOffset: 1, extentOffset: 3),
      );

      const composingValue = TextEditingValue(
        text: '(',
        selection: TextSelection.collapsed(offset: 1),
        composing: TextRange(start: 0, end: 1),
      );
      final imeResult = formatter.formatEditUpdate(
        TextEditingValue.empty,
        composingValue,
      );
      expect(imeResult, composingValue);
    });
  });
}
