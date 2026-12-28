import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/widgets/memo_visual_list_formatter.dart';

void main() {
  const formatter = MemoVisualListInputFormatter();

  TextEditingValue valueAt(String text, int cursor) => TextEditingValue(
        text: text,
        selection: TextSelection.collapsed(offset: cursor),
      );

  group('MemoVisualListInputFormatter 回车续写与退出', () {
    test('非空未完成待办末尾回车自动续写未完成待办', () {
      final result = formatter.formatEditUpdate(
        valueAt('☐ 买牛奶', 5),
        valueAt('☐ 买牛奶\n', 6),
      );
      expect(result.text, '☐ 买牛奶\n☐ ');
      expect(result.selection, const TextSelection.collapsed(offset: 8));
    });

    test('已完成待办末尾回车续写仍为未完成待办', () {
      final result = formatter.formatEditUpdate(
        valueAt('☑ 交房租', 5),
        valueAt('☑ 交房租\n', 6),
      );
      expect(result.text, '☑ 交房租\n☐ ');
      expect(result.selection, const TextSelection.collapsed(offset: 8));
    });

    test('缩进待办回车保留原有缩进', () {
      final result = formatter.formatEditUpdate(
        valueAt('  ☐ 子任务', 7),
        valueAt('  ☐ 子任务\n', 8),
      );
      expect(result.text, '  ☐ 子任务\n  ☐ ');
      expect(result.selection, const TextSelection.collapsed(offset: 12));
    });

    test('待办中间回车将后半段拆成新的待办项', () {
      final result = formatter.formatEditUpdate(
        valueAt('☐ 买牛奶', 3),
        valueAt('☐ 买\n牛奶', 4),
      );
      expect(result.text, '☐ 买\n☐ 牛奶');
      expect(result.selection, const TextSelection.collapsed(offset: 6));
    });

    test('空待办回车干净退出待办且不留空格', () {
      final result = formatter.formatEditUpdate(
        valueAt('☐ ', 2),
        valueAt('☐ \n', 3),
      );
      expect(result.text, '');
      expect(result.selection, const TextSelection.collapsed(offset: 0));
    });

    test('多行中空待办回车仅清除当前行待办前缀', () {
      final result = formatter.formatEditUpdate(
        valueAt('☐ 第一条\n☐ ', 8),
        valueAt('☐ 第一条\n☐ \n', 9),
      );
      expect(result.text, '☐ 第一条\n');
      expect(result.selection, const TextSelection.collapsed(offset: 6));
    });

    test('复选框前按回车不插入待办前缀', () {
      final next = valueAt('\n☐ 买牛奶', 1);
      final result = formatter.formatEditUpdate(valueAt('☐ 买牛奶', 0), next);
      expect(result.text, next.text);
      expect(result.selection, next.selection);
    });

    test('普通文本回车不受影响', () {
      final next = valueAt('普通笔记\n', 5);
      final result = formatter.formatEditUpdate(valueAt('普通笔记', 4), next);
      expect(result.text, next.text);
      expect(result.selection, next.selection);
    });
  });

  group('MemoVisualListInputFormatter 退格清理', () {
    test('在待办正文行首退格（删除尾随空格）时一并删掉复选框', () {
      final result = formatter.formatEditUpdate(
        valueAt('☐ 买牛奶', 2),
        valueAt('☐买牛奶', 1),
      );
      expect(result.text, '买牛奶');
      expect(result.selection, const TextSelection.collapsed(offset: 0));
    });

    test('在空待办末尾退格时整段清空不留空格', () {
      final result = formatter.formatEditUpdate(
        valueAt('☐ ', 2),
        valueAt('☐', 1),
      );
      expect(result.text, '');
      expect(result.selection, const TextSelection.collapsed(offset: 0));
    });

    test('删除复选框字符时一并清理紧随的空格', () {
      final result = formatter.formatEditUpdate(
        valueAt('☐ 买牛奶', 1),
        valueAt(' 买牛奶', 0),
      );
      expect(result.text, '买牛奶');
      expect(result.selection, const TextSelection.collapsed(offset: 0));
    });

    test('选中复选框并删除时一并清理尾随空格', () {
      final result = formatter.formatEditUpdate(
        const TextEditingValue(
          text: '☑ 完成项',
          selection: TextSelection(baseOffset: 0, extentOffset: 1),
        ),
        valueAt(' 完成项', 0),
      );
      expect(result.text, '完成项');
      expect(result.selection, const TextSelection.collapsed(offset: 0));
    });

    test('多字符删除从尾随空格起带走正文时不留孤立复选框', () {
      final result = formatter.formatEditUpdate(
        const TextEditingValue(
          text: '☐ 买牛奶',
          selection: TextSelection(baseOffset: 1, extentOffset: 3),
        ),
        valueAt('☐牛奶', 1),
      );
      expect(result.text, '牛奶');
      expect(result.selection, const TextSelection.collapsed(offset: 0));
    });

    test('缩进待办退格保留前导缩进并清理复选框和空格', () {
      final result = formatter.formatEditUpdate(
        valueAt('  ☐ 子项', 4),
        valueAt('  ☐子项', 3),
      );
      expect(result.text, '  子项');
      expect(result.selection, const TextSelection.collapsed(offset: 2));
    });
  });
}
