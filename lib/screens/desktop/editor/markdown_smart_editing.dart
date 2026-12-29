/// WP-06 Markdown 智能编辑拦截器（纯 Dart 核心，可单测）。
///
/// 对外接口：
/// - MarkdownEditingResult：一次拦截后的新文本与新选区；`null` 表示不拦截，保持原样。
/// - MarkdownFormatAction：格式化快捷键动作（加粗 / 斜体 / 链接 / 行内代码 / 删除线）。
/// - MarkdownSmartEditing：纯逻辑类，输入 `(text, selection)` 输出
///   MarkdownEditingResult?，不依赖任何 Provider / Shell 私有状态。
/// - MarkdownPairCloserFormatter：可选的 TextInputFormatter 封装，把成对符号
///   自动闭合接到 `TextField.inputFormatters` 上。
///
/// 接入建议（宿主 `desktop_editor_pane.dart`）：
/// - Enter / Tab / Shift+Tab / 格式化快捷键在 `TextField.onKeyEvent` 或
///   `Shortcuts + Actions` 里调用 handleEnter / handleTab / handleFormat；
/// - 成对符号闭合挂到 MarkdownPairCloserFormatter；
/// - 所有方法在「选区非折叠且语义不适用」时返回 `null`，由宿主保持默认行为。
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// 格式化快捷键动作枚举。
enum MarkdownFormatAction {
  /// 加粗 `**…**`（Ctrl+B）。
  bold,

  /// 斜体 `*…*`（Ctrl+I）。
  italic,

  /// 链接 `[文字](https://)`（Ctrl+K）。
  link,

  /// 行内代码 `` `…` ``（Ctrl+`）。
  code,

  /// 删除线 `~~…~~`（Ctrl+Shift+X）。
  strikethrough,
}

/// 一次智能编辑的结果：新文本 + 新选区。
@immutable
class MarkdownEditingResult {
  const MarkdownEditingResult(this.text, this.selection);

  final String text;
  final TextSelection selection;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is MarkdownEditingResult &&
          other.text == text &&
          other.selection == selection;

  @override
  int get hashCode => Object.hash(text, selection);
}

/// 行首 Markdown 前缀解析结果（无序列表 / 有序列表 / 待办 / 引用）。
class _LinePrefix {
  const _LinePrefix({
    required this.indent,
    required this.marker,
    required this.prefixLength,
    required this.kind,
    this.number = 0,
  });

  /// 前导空格（缩进子项保留）。
  final String indent;

  /// 前缀里的标记本体（`-`、`1.`、`[ ]` 所在整段等）。
  final String marker;

  /// 前缀占整行的字符数（含尾随空格）。
  final int prefixLength;

  final _PrefixKind kind;

  /// 有序列表的当前编号（仅 [_PrefixKind.ordered] 使用）。
  final int number;
}

enum _PrefixKind { bullet, ordered, todo, quote }

/// Markdown 智能编辑纯逻辑核心。
///
/// autoClosePairs 关闭时不做任何成对符号补全；tabSpaces 为 Tab 缩进空格数。
class MarkdownSmartEditing {
  const MarkdownSmartEditing({
    this.autoClosePairs = true,
    this.tabSpaces = 2,
  });

  final bool autoClosePairs;
  final int tabSpaces;

  /// 成对符号表：左半 → 右半。反引号 / 引号在自动闭合时成对补全。
  static const Map<String, String> _pairClose = <String, String>{
    '(': ')',
    '[': ']',
    '"': '"',
    "'": "'",
    '`': '`',
  };

  static final RegExp _todoPrefixRegex = RegExp(r'^(\s*)([-*]) \[([ xX])\] ');
  static final RegExp _bulletPrefixRegex = RegExp(r'^(\s*)([-*+]) ');
  static final RegExp _orderedPrefixRegex = RegExp(r'^(\s*)(\d+)\. ');
  static final RegExp _quotePrefixRegex = RegExp(r'^(\s*)> ');

  // ── 回车续行 ────────────────────────────────────────────────────────────

  /// 在光标处按 Enter：续行列表 / 待办 / 引用，有序列表自动递增编号；
  /// 空列表项（前缀后无内容）再按 Enter 清除前缀。不适用时返回 `null`。
  MarkdownEditingResult? handleEnter(String text, TextSelection selection) {
    if (!selection.isCollapsed) {
      return null;
    }
    final pos = selection.start;
    if (pos < 0 || pos > text.length) {
      return null;
    }
    final lineStart = pos == 0 ? 0 : text.lastIndexOf('\n', pos - 1) + 1;
    var lineEnd = text.indexOf('\n', pos);
    if (lineEnd == -1) {
      lineEnd = text.length;
    }
    final line = text.substring(lineStart, lineEnd);
    final parsed = _parseLinePrefix(line);
    if (parsed == null) {
      return null;
    }

    // 光标落在前缀内部或行首前：放行给默认换行，把整行列表下移。
    if (pos < lineStart + parsed.prefixLength) {
      return null;
    }

    final content = line.substring(parsed.prefixLength).trim();
    // 空列表项 / 空引用：清除当前行前缀，光标回到行首。
    if (content.isEmpty) {
      final newText =
          text.replaceRange(lineStart, lineStart + parsed.prefixLength, '');
      return MarkdownEditingResult(
        newText,
        TextSelection.collapsed(offset: lineStart),
      );
    }

    final nextPrefix = _nextPrefix(parsed);
    final insertion = '\n$nextPrefix';
    final newText = text.replaceRange(pos, pos, insertion);
    final cursor = pos + 1 + nextPrefix.length;
    return MarkdownEditingResult(
      newText,
      TextSelection.collapsed(offset: cursor),
    );
  }

  _LinePrefix? _parseLinePrefix(String line) {
    final todo = _todoPrefixRegex.firstMatch(line);
    if (todo != null) {
      return _LinePrefix(
        indent: todo.group(1)!,
        marker: '${todo.group(2)} [${todo.group(3)}]',
        prefixLength: todo.group(0)!.length,
        kind: _PrefixKind.todo,
      );
    }
    final bullet = _bulletPrefixRegex.firstMatch(line);
    if (bullet != null) {
      return _LinePrefix(
        indent: bullet.group(1)!,
        marker: bullet.group(2)!,
        prefixLength: bullet.group(0)!.length,
        kind: _PrefixKind.bullet,
      );
    }
    final ordered = _orderedPrefixRegex.firstMatch(line);
    if (ordered != null) {
      return _LinePrefix(
        indent: ordered.group(1)!,
        marker: '${ordered.group(2)}.',
        prefixLength: ordered.group(0)!.length,
        kind: _PrefixKind.ordered,
        number: int.parse(ordered.group(2)!),
      );
    }
    final quote = _quotePrefixRegex.firstMatch(line);
    if (quote != null) {
      return _LinePrefix(
        indent: quote.group(1)!,
        marker: '>',
        prefixLength: quote.group(0)!.length,
        kind: _PrefixKind.quote,
      );
    }
    return null;
  }

  String _nextPrefix(_LinePrefix parsed) {
    switch (parsed.kind) {
      case _PrefixKind.todo:
        // 无论上一条是否已勾选，新起的待办默认未勾选，与 Live Preview 和移动端一致。
        return '${parsed.indent}${parsed.marker[0]} [ ] ';
      case _PrefixKind.bullet:
      case _PrefixKind.quote:
        return '${parsed.indent}${parsed.marker} ';
      case _PrefixKind.ordered:
        return '${parsed.indent}${parsed.number + 1}. ';
    }
  }

  // ── Tab / Shift+Tab 缩进 ────────────────────────────────────────────────

  /// Tab 缩进 / Shift+Tab 反缩进：作用于当前行或选区覆盖的全部行，
  /// 每行加 / 去最多 tabSpaces 个空格。不适用时返回 `null`。
  MarkdownEditingResult? handleTab(
    String text,
    TextSelection selection, {
    required bool shift,
  }) {
    if (selection.start < 0 || selection.end > text.length) {
      return null;
    }
    final firstLineStart = selection.start == 0
        ? 0
        : text.lastIndexOf('\n', selection.start - 1) + 1;
    var lastLineEnd = text.indexOf('\n', selection.end);
    if (lastLineEnd == -1) {
      lastLineEnd = text.length;
    }
    final block = text.substring(firstLineStart, lastLineEnd);
    final lines = block.split('\n');
    final transformed = lines
        .map((line) => shift ? _outdent(line) : _indent(line))
        .toList(growable: false);
    final newBlock = transformed.join('\n');
    final newText = text.replaceRange(firstLineStart, lastLineEnd, newBlock);
    final firstLineDelta = transformed.first.length - lines.first.length;
    final totalDelta = newBlock.length - block.length;
    final nextStart = (selection.start + firstLineDelta)
        .clamp(firstLineStart, newText.length);
    final nextEnd =
        (selection.end + totalDelta).clamp(firstLineStart, newText.length);
    final reversed = selection.baseOffset > selection.extentOffset;
    return MarkdownEditingResult(
      newText,
      TextSelection(
        baseOffset: reversed ? nextEnd : nextStart,
        extentOffset: reversed ? nextStart : nextEnd,
      ),
    );
  }

  String _indent(String line) => ' ' * tabSpaces + line;

  String _outdent(String line) {
    var remove = 0;
    while (remove < tabSpaces && remove < line.length && line[remove] == ' ') {
      remove++;
    }
    return line.substring(remove);
  }

  // ── 格式化快捷键包裹 ────────────────────────────────────────────────────────

  /// 格式化包裹：有选区时包裹选区（已有相同标记则取消包裹）；无选区时插入
  /// 成对标记并把光标放在中间。不适用时返回 `null`。
  MarkdownEditingResult? handleFormat(
    String text,
    TextSelection selection,
    MarkdownFormatAction action,
  ) {
    final start = selection.isValid ? selection.start : text.length;
    final end = selection.isValid ? selection.end : text.length;
    if (start < 0 || end > text.length || start > end) {
      return null;
    }
    final selected = text.substring(start, end);

    switch (action) {
      case MarkdownFormatAction.link:
        return _wrapLink(text, start, end, selected);
      case MarkdownFormatAction.bold:
        return _wrapPair(text, start, end, selected, '**', '**');
      case MarkdownFormatAction.italic:
        return _wrapPair(text, start, end, selected, '*', '*');
      case MarkdownFormatAction.code:
        return _wrapPair(text, start, end, selected, '`', '`');
      case MarkdownFormatAction.strikethrough:
        return _wrapPair(text, start, end, selected, '~~', '~~');
    }
  }

  MarkdownEditingResult _wrapPair(
    String text,
    int start,
    int end,
    String selected,
    String beforeMark,
    String afterMark,
  ) {
    if (selected.isNotEmpty) {
      final before = text.substring(
        start - beforeMark.length < 0 ? 0 : start - beforeMark.length,
        start,
      );
      final after = text.substring(
        end,
        end + afterMark.length > text.length
            ? text.length
            : end + afterMark.length,
      );
      // 已被相同标记包裹：取消包裹（toggle）。
      if (before == beforeMark && after == afterMark) {
        final newText = text.replaceRange(
          start - beforeMark.length,
          end + afterMark.length,
          selected,
        );
        return MarkdownEditingResult(
          newText,
          TextSelection(
            baseOffset: start - beforeMark.length,
            extentOffset: end - beforeMark.length,
          ),
        );
      }
      final replacement = '$beforeMark$selected$afterMark';
      final newText = text.replaceRange(start, end, replacement);
      return MarkdownEditingResult(
        newText,
        TextSelection(
          baseOffset: start + beforeMark.length,
          extentOffset: start + beforeMark.length + selected.length,
        ),
      );
    }
    // 无选区：插入成对标记，光标留在中间。
    final replacement = beforeMark + afterMark;
    final newText = text.replaceRange(start, end, replacement);
    return MarkdownEditingResult(
      newText,
      TextSelection.collapsed(offset: start + beforeMark.length),
    );
  }

  MarkdownEditingResult _wrapLink(
    String text,
    int start,
    int end,
    String selected,
  ) {
    if (selected.isNotEmpty) {
      final replacement = '[$selected](https://)';
      final newText = text.replaceRange(start, end, replacement);
      return MarkdownEditingResult(
        newText,
        TextSelection(
          baseOffset: start + 1,
          extentOffset: start + 1 + selected.length,
        ),
      );
    }
    // 空光标：插入 `[]()`，光标定位到方括号内。
    const replacement = '[]()';
    final newText = text.replaceRange(start, end, replacement);
    return MarkdownEditingResult(
      newText,
      TextSelection.collapsed(offset: start + 1),
    );
  }

  // ── 成对符号自动闭合 ──────────────────────────────────────────────────────

  /// 输入单个字符时的成对闭合处理：已有右半部分则跳过；有选区则包裹选区；
  /// 无选区则补全右半并把光标放在中间。开关关闭 / 非成对符号返回 `null`。
  MarkdownEditingResult? handleCharacter(
    String text,
    TextSelection selection,
    String char,
  ) {
    if (!autoClosePairs) {
      return null;
    }
    if (char.length != 1) {
      return null;
    }
    final close = _pairClose[char];
    final start = selection.isValid ? selection.start : text.length;
    final end = selection.isValid ? selection.end : text.length;
    if (start < 0 || end > text.length || start > end) {
      return null;
    }

    if (selection.isCollapsed) {
      final next = start < text.length ? text[start] : '';
      // 输入的是右半符号且右侧已是同一符号：跳过，不重复插入。
      if (close == null && _pairClose.values.contains(char) && next == char) {
        return MarkdownEditingResult(
          text,
          TextSelection.collapsed(offset: start + 1),
        );
      }
      // 仅对称引号/反引号在右侧已是同一符号时跳过；非对称括号 `((|))` / `[[|]]` 正常嵌套闭合。
      if (close != null && char == close && next == close) {
        return MarkdownEditingResult(
          text,
          TextSelection.collapsed(offset: start + 1),
        );
      }
      // 输入第三个反引号开启代码块围栏（`` + ` -> ```）时不自动补第四个反引号。
      if (char == '`' &&
          start >= 2 &&
          text.codeUnitAt(start - 1) == 0x60 &&
          text.codeUnitAt(start - 2) == 0x60) {
        return null;
      }
      if (close == null) {
        return null;
      }
      final replacement = char + close;
      final newText = text.replaceRange(start, end, replacement);
      return MarkdownEditingResult(
        newText,
        TextSelection.collapsed(offset: start + 1),
      );
    }

    if (close == null) {
      return null;
    }
    final selected = text.substring(start, end);
    final replacement = '$char$selected$close';
    final newText = text.replaceRange(start, end, replacement);
    return MarkdownEditingResult(
      newText,
      TextSelection(
        baseOffset: start + 1,
        extentOffset: start + 1 + selected.length,
      ),
    );
  }
}

/// 成对符号自动闭合的 `TextInputFormatter` 封装。
///
/// 只处理「单次插入一个字符」的场景；删除、选区替换等操作直接放行，
/// 由宿主的 `onKeyEvent` / 快捷键逻辑处理。
class MarkdownPairCloserFormatter extends TextInputFormatter {
  const MarkdownPairCloserFormatter({this.autoClosePairs = true});

  final bool autoClosePairs;

  @override
  TextEditingValue formatEditUpdate(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) {
    if (!autoClosePairs || newValue.composing.isValid) {
      return newValue;
    }
    final oldSelection = oldValue.selection;
    if (!oldSelection.isValid || !newValue.selection.isCollapsed) {
      return newValue;
    }
    final replacedLength = oldSelection.end - oldSelection.start;
    final expectedLength = oldValue.text.length - replacedLength + 1;
    if (newValue.text.length != expectedLength) {
      return newValue;
    }
    final insertAt = newValue.selection.start - 1;
    if (insertAt != oldSelection.start ||
        insertAt < 0 ||
        insertAt >= newValue.text.length) {
      return newValue;
    }
    final inserted = newValue.text[insertAt];
    final logic = MarkdownSmartEditing(autoClosePairs: autoClosePairs);
    final result = logic.handleCharacter(oldValue.text, oldSelection, inserted);
    if (result == null) {
      return newValue;
    }
    return TextEditingValue(text: result.text, selection: result.selection);
  }
}
