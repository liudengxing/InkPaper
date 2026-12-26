/// 桌面端编辑器行级 Markdown 操作（纯 Dart 核心，可单测）。
///
/// 对外接口：
/// - [MarkdownLineType]：支持检测与互转的行类型枚举。
/// - [detectLineType]：检测单行 Markdown 类型（允许前导缩进）。
/// - [convertLineFormat]：单行/多行格式互转（同类型再次应用则还原正文）。
/// - [moveLines]：单行/多行上下移动，借助 [MarkdownFence] 保护围栏代码块。
/// - [duplicateLines]：在正下方复制当前行或选区行。
/// - [deleteLines]：删除当前行或选区行并清理换行符。
library;

import 'package:flutter/services.dart';
import 'package:inkpaper/screens/desktop/editor/markdown_smart_editing.dart';
import 'package:inkpaper/utils/markdown_fence.dart';

/// 支持检测与切换的 Markdown 行类型。
enum MarkdownLineType {
  paragraph,
  h1,
  h2,
  h3,
  quote,
  bullet,
  ordered,
  todo,
}

final RegExp _todoPattern = RegExp(r'^([ \t]*)[-*+][ \t]+\[[ xX]\][ \t]+');
final RegExp _headingPattern = RegExp(r'^([ \t]*)(#{1,3})[ \t]+');
final RegExp _quotePattern = RegExp(r'^([ \t]*)>[ \t]+');
final RegExp _bulletPattern = RegExp(r'^([ \t]*)[-*+][ \t]+');
final RegExp _orderedPattern = RegExp(r'^([ \t]*)\d+[.)][ \t]+');
final RegExp _leadingIndentPattern = RegExp(r'^[ \t]*');
final RegExp _fenceMarkerPattern = RegExp(r'^[ \t]*(`{3,}|~{3,})(.*)$');

class _ParsedLinePrefix {
  const _ParsedLinePrefix({
    required this.type,
    required this.indent,
    required this.prefixLength,
  });

  final MarkdownLineType type;
  final String indent;
  final int prefixLength;
}

class _LineRange {
  const _LineRange(this.firstLine, this.lastLine);

  final int firstLine;
  final int lastLine;
}

class _FenceRange {
  const _FenceRange({
    required this.openLine,
    required this.closeLine,
    required this.closed,
  });

  final int openLine;
  final int closeLine;
  final bool closed;
}

_ParsedLinePrefix _parseLinePrefix(String line) {
  final todo = _todoPattern.firstMatch(line);
  if (todo != null) {
    return _ParsedLinePrefix(
      type: MarkdownLineType.todo,
      indent: todo.group(1)!,
      prefixLength: todo.group(0)!.length,
    );
  }
  final heading = _headingPattern.firstMatch(line);
  if (heading != null) {
    final hashes = heading.group(2)!.length;
    final type = switch (hashes) {
      1 => MarkdownLineType.h1,
      2 => MarkdownLineType.h2,
      _ => MarkdownLineType.h3,
    };
    return _ParsedLinePrefix(
      type: type,
      indent: heading.group(1)!,
      prefixLength: heading.group(0)!.length,
    );
  }
  final quote = _quotePattern.firstMatch(line);
  if (quote != null) {
    return _ParsedLinePrefix(
      type: MarkdownLineType.quote,
      indent: quote.group(1)!,
      prefixLength: quote.group(0)!.length,
    );
  }
  final bullet = _bulletPattern.firstMatch(line);
  if (bullet != null) {
    return _ParsedLinePrefix(
      type: MarkdownLineType.bullet,
      indent: bullet.group(1)!,
      prefixLength: bullet.group(0)!.length,
    );
  }
  final ordered = _orderedPattern.firstMatch(line);
  if (ordered != null) {
    return _ParsedLinePrefix(
      type: MarkdownLineType.ordered,
      indent: ordered.group(1)!,
      prefixLength: ordered.group(0)!.length,
    );
  }
  final indent = _leadingIndentPattern.firstMatch(line)?.group(0) ?? '';
  return _ParsedLinePrefix(
    type: MarkdownLineType.paragraph,
    indent: indent,
    prefixLength: indent.length,
  );
}

String _prefixForType(MarkdownLineType type) {
  return switch (type) {
    MarkdownLineType.paragraph => '',
    MarkdownLineType.h1 => '# ',
    MarkdownLineType.h2 => '## ',
    MarkdownLineType.h3 => '### ',
    MarkdownLineType.quote => '> ',
    MarkdownLineType.bullet => '- ',
    MarkdownLineType.ordered => '1. ',
    MarkdownLineType.todo => '- [ ] ',
  };
}

List<int> _computeLineStarts(List<String> lines) {
  final starts = List<int>.filled(lines.length, 0);
  var offset = 0;
  for (var i = 0; i < lines.length; i++) {
    starts[i] = offset;
    offset += lines[i].length + 1;
  }
  return starts;
}

int _lineIndexForOffset(List<int> lineStarts, int offset) {
  var line = 0;
  for (var i = 0; i < lineStarts.length; i++) {
    if (lineStarts[i] <= offset) {
      line = i;
    } else {
      break;
    }
  }
  return line;
}

_LineRange _selectedLineRange(List<int> lineStarts, TextSelection selection) {
  final start = selection.start;
  final end = selection.end;
  final firstLine = _lineIndexForOffset(lineStarts, start);
  if (selection.isCollapsed || start == end) {
    return _LineRange(firstLine, firstLine);
  }
  var lastLine = _lineIndexForOffset(lineStarts, end);
  if (lastLine > firstLine && end == lineStarts[lastLine]) {
    lastLine--;
  }
  return _LineRange(firstLine, lastLine);
}

List<_FenceRange> _computeFenceRanges(List<String> lines) {
  final fence = MarkdownFence();
  final ranges = <_FenceRange>[];
  var inFence = false;
  var openLine = -1;
  String? openMarker;

  for (var i = 0; i < lines.length; i++) {
    final line = lines[i];
    final consumed = fence.consume(line);
    if (!inFence && consumed) {
      inFence = true;
      openLine = i;
      openMarker = _fenceMarkerPattern.firstMatch(line)?.group(1);
    } else if (inFence) {
      final match = _fenceMarkerPattern.firstMatch(line);
      if (openMarker != null &&
          match != null &&
          match.group(1)!.startsWith(openMarker) &&
          match.group(2)!.trim().isEmpty) {
        ranges.add(
          _FenceRange(openLine: openLine, closeLine: i, closed: true),
        );
        inFence = false;
        openLine = -1;
        openMarker = null;
      }
    }
  }
  if (inFence && openLine != -1) {
    ranges.add(
      _FenceRange(
        openLine: openLine,
        closeLine: lines.length - 1,
        closed: false,
      ),
    );
  }
  return ranges;
}

/// 检测单行文本的 Markdown 行类型（允许前导空格或 Tab）。
MarkdownLineType detectLineType(String line) => _parseLinePrefix(line).type;

/// 将当前行或选区覆盖的连续多行转换为 [target] 格式。
///
/// 保留各行原有前导缩进并剥离旧 Markdown 前缀；当选区全部行均已是 [target]
/// （且 [target] 非 [MarkdownLineType.paragraph]）时，切换还原为普通正文。
MarkdownEditingResult? convertLineFormat(
  String text,
  TextSelection selection,
  MarkdownLineType target,
) {
  if (!selection.isValid ||
      selection.start < 0 ||
      selection.end > text.length) {
    return null;
  }

  final lines = text.split('\n');
  final lineStarts = _computeLineStarts(lines);
  final range = _selectedLineRange(lineStarts, selection);

  final parsedList = <_ParsedLinePrefix>[];
  var allMatchTarget = true;
  for (var i = range.firstLine; i <= range.lastLine; i++) {
    final parsed = _parseLinePrefix(lines[i]);
    parsedList.add(parsed);
    if (parsed.type != target) {
      allMatchTarget = false;
    }
  }

  final effectiveTarget = target != MarkdownLineType.paragraph && allMatchTarget
      ? MarkdownLineType.paragraph
      : target;
  final targetPrefix = _prefixForType(effectiveTarget);

  final newLines = List<String>.from(lines);
  final oldPrefixLengths = <int>[];
  final newPrefixLengths = <int>[];
  final newLineStarts = List<int>.filled(lines.length, 0);

  for (var i = range.firstLine; i <= range.lastLine; i++) {
    final parsed = parsedList[i - range.firstLine];
    final newPrefix = '${parsed.indent}$targetPrefix';
    final body = lines[i].substring(parsed.prefixLength);
    newLines[i] = '$newPrefix$body';
    oldPrefixLengths.add(parsed.prefixLength);
    newPrefixLengths.add(newPrefix.length);
  }

  var running = 0;
  for (var i = 0; i < newLines.length; i++) {
    newLineStarts[i] = running;
    running += newLines[i].length + 1;
  }

  final newText = newLines.join('\n');

  int mapOffset(int offset) {
    final lineIdx = _lineIndexForOffset(lineStarts, offset);
    if (lineIdx < range.firstLine) {
      return offset.clamp(0, newText.length);
    }
    if (lineIdx > range.lastLine) {
      final delta = newText.length - text.length;
      return (offset + delta).clamp(0, newText.length);
    }
    final localIdx = lineIdx - range.firstLine;
    final oldPrefixLen = oldPrefixLengths[localIdx];
    final newPrefixLen = newPrefixLengths[localIdx];
    final col = offset - lineStarts[lineIdx];
    final newCol =
        col < oldPrefixLen ? newPrefixLen : newPrefixLen + (col - oldPrefixLen);
    return (newLineStarts[lineIdx] + newCol).clamp(0, newText.length);
  }

  final newBase = mapOffset(selection.baseOffset);
  final newExtent = mapOffset(selection.extentOffset);

  return MarkdownEditingResult(
    newText,
    TextSelection(baseOffset: newBase, extentOffset: newExtent),
  );
}

/// 将当前行或选区覆盖的连续多行上移（[up] 为 `true`）或下移（[up] 为 `false`）。
///
/// 边界保护：
/// - 处于首行上移或末行下移时返回 `null`；
/// - 处于围栏代码块内部（不含开闭围栏行）时，仅允许在内容行之间移动，到达边界返回 `null`；
/// - 处于围栏代码块外部且相邻行是完整围栏代码块的开/闭围栏行时，整体跳过该围栏代码块。
MarkdownEditingResult? moveLines(
  String text,
  TextSelection selection, {
  required bool up,
}) {
  if (!selection.isValid ||
      selection.start < 0 ||
      selection.end > text.length) {
    return null;
  }

  final lines = text.split('\n');
  final lineStarts = _computeLineStarts(lines);
  final range = _selectedLineRange(lineStarts, selection);
  final fenceRanges = _computeFenceRanges(lines);

  final firstLine = range.firstLine;
  final lastLine = range.lastLine;

  // 检查是否位于或部分跨越围栏代码块。
  for (final fence in fenceRanges) {
    final overlaps = firstLine <= fence.closeLine && lastLine >= fence.openLine;
    if (!overlaps) {
      continue;
    }
    final strictlyInside =
        firstLine > fence.openLine && lastLine < fence.closeLine;
    if (!strictlyInside) {
      // 触及开/闭围栏行或部分跨界：禁止破坏围栏结构。
      return null;
    }
    if (up && firstLine <= fence.openLine + 1) {
      return null;
    }
    if (!up && fence.closed && lastLine >= fence.closeLine - 1) {
      return null;
    }
    if (!up && !fence.closed && lastLine >= lines.length - 1) {
      return null;
    }
    break;
  }

  if (up) {
    if (firstLine == 0) {
      return null;
    }
    var swapStart = firstLine - 1;
    final swapEnd = firstLine - 1;
    for (final fence in fenceRanges) {
      if (fence.closed && swapEnd == fence.closeLine) {
        swapStart = fence.openLine;
        break;
      }
    }
    final before = lines.sublist(0, swapStart);
    final swapped = lines.sublist(swapStart, swapEnd + 1);
    final selected = lines.sublist(firstLine, lastLine + 1);
    final after = lines.sublist(lastLine + 1);
    final newText = <String>[
      ...before,
      ...selected,
      ...swapped,
      ...after,
    ].join('\n');
    final shift = -(swapped.join('\n').length + 1);
    final newBase = (selection.baseOffset + shift).clamp(0, newText.length);
    final newExtent = (selection.extentOffset + shift).clamp(0, newText.length);
    return MarkdownEditingResult(
      newText,
      TextSelection(baseOffset: newBase, extentOffset: newExtent),
    );
  }

  if (lastLine >= lines.length - 1) {
    return null;
  }
  final swapStart = lastLine + 1;
  var swapEnd = lastLine + 1;
  for (final fence in fenceRanges) {
    if (fence.closed && swapStart == fence.openLine) {
      swapEnd = fence.closeLine;
      break;
    }
  }
  final before = lines.sublist(0, firstLine);
  final selected = lines.sublist(firstLine, lastLine + 1);
  final swapped = lines.sublist(swapStart, swapEnd + 1);
  final after = lines.sublist(swapEnd + 1);
  final newText = <String>[
    ...before,
    ...swapped,
    ...selected,
    ...after,
  ].join('\n');
  final shift = swapped.join('\n').length + 1;
  final newBase = (selection.baseOffset + shift).clamp(0, newText.length);
  final newExtent = (selection.extentOffset + shift).clamp(0, newText.length);
  return MarkdownEditingResult(
    newText,
    TextSelection(baseOffset: newBase, extentOffset: newExtent),
  );
}

/// 在当前行或选区覆盖的连续多行正下方复制一份相同内容，光标落在复制块的相同相对偏移处。
MarkdownEditingResult? duplicateLines(String text, TextSelection selection) {
  if (!selection.isValid ||
      selection.start < 0 ||
      selection.end > text.length) {
    return null;
  }

  final lines = text.split('\n');
  final lineStarts = _computeLineStarts(lines);
  final range = _selectedLineRange(lineStarts, selection);

  final blockStart = lineStarts[range.firstLine];
  final blockEnd = lineStarts[range.lastLine] + lines[range.lastLine].length;
  final blockText = text.substring(blockStart, blockEnd);
  final insertion = '\n$blockText';
  final newText = text.replaceRange(blockEnd, blockEnd, insertion);
  final shift = blockText.length + 1;
  return MarkdownEditingResult(
    newText,
    TextSelection(
      baseOffset: (selection.baseOffset + shift).clamp(0, newText.length),
      extentOffset: (selection.extentOffset + shift).clamp(0, newText.length),
    ),
  );
}

/// 删除当前行或选区覆盖的连续多行并清理关联换行符；若结果非空，光标落到相邻保留行的行首。
MarkdownEditingResult? deleteLines(String text, TextSelection selection) {
  if (!selection.isValid ||
      selection.start < 0 ||
      selection.end > text.length) {
    return null;
  }

  final lines = text.split('\n');
  final lineStarts = _computeLineStarts(lines);
  final range = _selectedLineRange(lineStarts, selection);

  final blockStart = lineStarts[range.firstLine];
  final blockEnd = lineStarts[range.lastLine] + lines[range.lastLine].length;

  if (blockEnd < text.length) {
    final newText = text.replaceRange(blockStart, blockEnd + 1, '');
    final cursor = blockStart.clamp(0, newText.length);
    return MarkdownEditingResult(
      newText,
      TextSelection.collapsed(offset: cursor),
    );
  }
  if (blockStart > 0) {
    final newText = text.replaceRange(blockStart - 1, blockEnd, '');
    final cursor = lineStarts[range.firstLine - 1].clamp(0, newText.length);
    return MarkdownEditingResult(
      newText,
      TextSelection.collapsed(offset: cursor),
    );
  }
  return const MarkdownEditingResult(
    '',
    TextSelection.collapsed(offset: 0),
  );
}
