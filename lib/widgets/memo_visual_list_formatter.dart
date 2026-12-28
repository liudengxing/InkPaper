import 'package:flutter/services.dart';

/// 移动端/可视化编辑器待办前缀（`☐ ` / `☑ `）的输入格式化器。
///
/// 交互对齐 flomo：
/// - 在非空待办行按回车，自动续起一条未完成待办（保留缩进）；
/// - 在空待办行按回车，清除该行待办前缀并退出待办状态；
/// - 退格或删除待办前缀里的复选框/尾随空格时，整段清理 `☐ ` / `☑ `，
///   避免残留多余空格或孤立复选框。
class MemoVisualListInputFormatter extends TextInputFormatter {
  const MemoVisualListInputFormatter();

  static final RegExp _todoLinePrefix = RegExp(r'^(\s*)(☐|☑) ');

  @override
  TextEditingValue formatEditUpdate(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) {
    if (!oldValue.selection.isValid || !newValue.selection.isValid) {
      return newValue;
    }

    final isSingleNewlineInsert = oldValue.selection.isCollapsed &&
        newValue.selection.isCollapsed &&
        newValue.text.length == oldValue.text.length + 1 &&
        oldValue.selection.start < newValue.text.length &&
        newValue.selection.start == oldValue.selection.start + 1 &&
        newValue.text[oldValue.selection.start] == '\n' &&
        newValue.text.substring(0, oldValue.selection.start) ==
            oldValue.text.substring(0, oldValue.selection.start) &&
        newValue.text.substring(oldValue.selection.start + 1) ==
            oldValue.text.substring(oldValue.selection.start);

    if (newValue.composing.isValid &&
        !newValue.composing.isCollapsed &&
        !isSingleNewlineInsert) {
      return newValue;
    }

    if (isSingleNewlineInsert) {
      return _handleEnter(oldValue, newValue);
    }

    if (newValue.text.length < oldValue.text.length &&
        newValue.selection.isCollapsed) {
      return _handleDeletion(oldValue, newValue);
    }

    return newValue;
  }

  TextEditingValue _handleEnter(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) {
    final oldText = oldValue.text;
    final insertPos = oldValue.selection.start;
    final lineStart =
        insertPos == 0 ? 0 : oldText.lastIndexOf('\n', insertPos - 1) + 1;
    final rawLineEnd = oldText.indexOf('\n', insertPos);
    final lineEnd = rawLineEnd == -1 ? oldText.length : rawLineEnd;
    final line = oldText.substring(lineStart, lineEnd);

    final match = _todoLinePrefix.firstMatch(line);
    if (match == null) {
      return newValue;
    }

    final indent = match.group(1) ?? '';
    final prefixLen = match.group(0)!.length;
    if (insertPos < lineStart + prefixLen) {
      return newValue;
    }

    final body = line.substring(prefixLen);
    if (body.trim().isEmpty) {
      final nextText = oldText.replaceRange(lineStart, lineEnd, '');
      return TextEditingValue(
        text: nextText,
        selection: TextSelection.collapsed(offset: lineStart),
      );
    }

    final nextPrefix = '$indent☐ ';
    final nextText = newValue.text.replaceRange(
      insertPos + 1,
      insertPos + 1,
      nextPrefix,
    );
    return TextEditingValue(
      text: nextText,
      selection: TextSelection.collapsed(
        offset: insertPos + 1 + nextPrefix.length,
      ),
    );
  }

  TextEditingValue _handleDeletion(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) {
    final oldText = oldValue.text;
    final newText = newValue.text;

    var delStart = 0;
    while (delStart < oldText.length &&
        delStart < newText.length &&
        oldText[delStart] == newText[delStart]) {
      delStart++;
    }

    var suffixLen = 0;
    while (suffixLen < oldText.length - delStart &&
        suffixLen < newText.length - delStart &&
        oldText[oldText.length - 1 - suffixLen] ==
            newText[newText.length - 1 - suffixLen]) {
      suffixLen++;
    }

    final delEnd = oldText.length - suffixLen;
    if (delStart >= delEnd ||
        newText != oldText.replaceRange(delStart, delEnd, '')) {
      return newValue;
    }

    final lineStart =
        delStart == 0 ? 0 : oldText.lastIndexOf('\n', delStart - 1) + 1;
    final rawLineEnd = oldText.indexOf('\n', delStart);
    final lineEnd = rawLineEnd == -1 ? oldText.length : rawLineEnd;
    final line = oldText.substring(lineStart, lineEnd);

    final match = _todoLinePrefix.firstMatch(line);
    if (match == null) {
      return newValue;
    }

    final indent = match.group(1) ?? '';
    final boxPos = lineStart + indent.length;
    final spacePos = boxPos + 1;

    // 1) 在复选框后的空格处退格（`☐ |买牛奶` → `|买牛奶`，`☐ |` → `|`）。
    if (delStart == spacePos && delEnd == spacePos + 1) {
      final cleaned = oldText.replaceRange(boxPos, boxPos + 2, '');
      return TextEditingValue(
        text: cleaned,
        selection: TextSelection.collapsed(offset: boxPos),
      );
    }

    // 2) 删除了复选框但留下紧随其后的孤立空格（`☐| 买牛奶` → `|买牛奶`）。
    if (delStart <= boxPos && delEnd == spacePos) {
      final cleaned = oldText.replaceRange(delStart, spacePos + 1, '');
      return TextEditingValue(
        text: cleaned,
        selection: TextSelection.collapsed(offset: delStart),
      );
    }

    // 3) 多字符删除从尾随空格开始并带走后续文本，避免留下裸复选框。
    if (delStart == spacePos && delEnd > spacePos) {
      final cleaned = oldText.replaceRange(boxPos, delEnd, '');
      return TextEditingValue(
        text: cleaned,
        selection: TextSelection.collapsed(offset: boxPos),
      );
    }

    return newValue;
  }
}
