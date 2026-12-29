/// Windows 桌面端单画布 Live Preview 文档流块级解析与无损重拼工具。
///
/// 将纯 Markdown 正文按行切分为有序的文本块、图片块、分割线块、围栏代码块与待办块，确保：
/// - 未闭合围栏代码块内的 `![...](...)`、`---`、`- [ ]` 保持在文本块内，不被误解析；
/// - `joinLiveMarkdownBlocks` 可字节级无损还原原文（包括合成尾部空文本块与围栏标记）；
/// - 同时支持标准 `file:///C:/...` 与历史 `file://C:\...` 图片引用。
library;

import 'package:inkpaper/utils/markdown_fence.dart';

/// 独占一行的 Markdown 图片语法（允许前后空白）。
final RegExp standaloneLiveImagePattern = RegExp(
  r'^[ \t]*!\[([^\]]*)\]\((?:<([^>\r\n]+)>|([^)\r\n]+))\)[ \t]*$',
);

/// 独占一行的 Markdown 分割线语法（允许前后空白）。
final RegExp standaloneLiveRulePattern = RegExp(
  r'^[ \t]*(?:---+|\*\*\*+|___+)[ \t]*$',
);

/// 独占一行的 Markdown 待办语法（保留原始缩进、项目符号、勾选字符与间距）。
final RegExp standaloneLiveTodoPattern = RegExp(
  r'^([ \t]*([-*+])[ \t]+\[([ xX])\][ \t]*)(.*)$',
);

/// 围栏代码块起始 / 结束标记。
final RegExp _fenceMarkerPattern = RegExp(r'^[ \t]*(`{3,}|~{3,})(.*)$');

/// 文档流中的单个块级元素。
sealed class LiveMarkdownBlock {
  const LiveMarkdownBlock({
    required this.start,
    required this.end,
  });

  /// 在完整 Markdown 正文中的起始偏移（含）。
  final int start;

  /// 在完整 Markdown 正文中的结束偏移（不含）。
  final int end;
}

/// 连续的非特殊文本行（包含空行与未闭合围栏代码块）。
final class LiveTextBlock extends LiveMarkdownBlock {
  const LiveTextBlock({
    required this.text,
    required super.start,
    required super.end,
    required this.startLine,
    this.isSynthetic = false,
  });

  final String text;
  final int startLine;

  /// 当文档以图片/分割线/代码块结尾时补出的虚拟可编辑空行；未输入内容前重拼时不额外附加 `\n`。
  final bool isSynthetic;

  LiveTextBlock copyWith({
    String? text,
    int? start,
    int? end,
    int? startLine,
    bool? isSynthetic,
  }) {
    return LiveTextBlock(
      text: text ?? this.text,
      start: start ?? this.start,
      end: end ?? this.end,
      startLine: startLine ?? this.startLine,
      isSynthetic: isSynthetic ?? this.isSynthetic,
    );
  }
}

/// 独占一行的 Markdown 图片块。
final class LiveImageBlock extends LiveMarkdownBlock {
  const LiveImageBlock({
    required this.alt,
    required this.uri,
    required this.raw,
    required super.start,
    required super.end,
    required this.lineNumber,
  });

  final String alt;
  final String uri;
  final String raw;
  final int lineNumber;
}

/// 独占一行的 Markdown 水平分割线块（`---` / `***` / `___`）。
final class LiveRuleBlock extends LiveMarkdownBlock {
  const LiveRuleBlock({
    required this.raw,
    required super.start,
    required super.end,
    required this.lineNumber,
  });

  final String raw;
  final int lineNumber;
}

/// 完整的围栏代码块（`` ```lang\n...\n``` `` 或 `~~~`）。
final class LiveCodeBlock extends LiveMarkdownBlock {
  const LiveCodeBlock({
    required this.openingLine,
    required this.closingLine,
    required this.language,
    required this.body,
    required this.hasBodyLine,
    required super.start,
    required super.end,
    required this.startLine,
    required this.endLine,
  });

  /// 原始起始围栏行（如 ```` ```dart ```` 或 `~~~python`）。
  final String openingLine;

  /// 原始结束围栏行（如 ```` ``` ```` 或 `~~~`）。
  final String closingLine;

  /// 归一化后的语言标签（无语言时为空串）。
  final String language;

  /// 代码体原文（不包含开闭围栏行与其相邻换行）。
  final String body;

  /// 开闭围栏之间是否存在代码行（含单空行 ```` ```\n\n``` ````）；
  /// 仅 2 行 ```` ```\n``` ```` 时为 `false`，以保证字节级无损还原。
  final bool hasBodyLine;

  final int startLine;
  final int endLine;

  /// 代码体在完整 Markdown 正文中的起始偏移。
  int get bodyStart => start + openingLine.length + 1;

  /// 代码体在完整 Markdown 正文中的结束偏移。
  int get bodyEnd => bodyStart + body.length;

  /// 无损序列化后的完整围栏块文本。
  String get raw => hasBodyLine
      ? '$openingLine\n$body\n$closingLine'
      : '$openingLine\n$closingLine';

  LiveCodeBlock copyWith({
    String? openingLine,
    String? closingLine,
    String? language,
    String? body,
    bool? hasBodyLine,
    int? start,
    int? end,
    int? startLine,
    int? endLine,
  }) {
    return LiveCodeBlock(
      openingLine: openingLine ?? this.openingLine,
      closingLine: closingLine ?? this.closingLine,
      language: language ?? this.language,
      body: body ?? this.body,
      hasBodyLine: hasBodyLine ?? this.hasBodyLine,
      start: start ?? this.start,
      end: end ?? this.end,
      startLine: startLine ?? this.startLine,
      endLine: endLine ?? this.endLine,
    );
  }
}

/// 独占一行的 Markdown 待办块（`- [ ] ...` / `- [x] ...` / `* [ ] ...` / `+ [ ] ...`）。
final class LiveTodoBlock extends LiveMarkdownBlock {
  const LiveTodoBlock({
    required this.prefix,
    required this.marker,
    required this.checked,
    required this.text,
    required super.start,
    required super.end,
    required this.lineNumber,
  });

  /// 原始前缀（如 `- [ ] `、`  * [x] `）。
  final String prefix;

  /// 列表标记字符（`-`、`*` 或 `+`）。
  final String marker;

  final bool checked;

  /// 待办正文（不含前缀）。
  final String text;

  final int lineNumber;

  /// 待办正文在完整 Markdown 正文中的起始偏移。
  int get textStart => start + prefix.length;

  /// 无损序列化后的完整行文本。
  String get raw => '$prefix$text';

  /// 返回切换勾选状态后的新块（保留原始缩进、标记与空格）。
  LiveTodoBlock toggled() {
    final bracketIdx = prefix.indexOf('[');
    if (bracketIdx == -1 || bracketIdx + 2 >= prefix.length) {
      return this;
    }
    final nextCheck = checked ? ' ' : 'x';
    final nextPrefix =
        '${prefix.substring(0, bracketIdx + 1)}$nextCheck${prefix.substring(bracketIdx + 2)}';
    return LiveTodoBlock(
      prefix: nextPrefix,
      marker: marker,
      checked: !checked,
      text: text,
      start: start,
      end: end,
      lineNumber: lineNumber,
    );
  }

  /// 提取行首缩进（供回车新建待办时继承）。
  String get indent {
    final trimmedLeft = prefix.trimLeft();
    return prefix.substring(0, prefix.length - trimmedLeft.length);
  }

  LiveTodoBlock copyWith({
    String? prefix,
    String? marker,
    bool? checked,
    String? text,
    int? start,
    int? end,
    int? lineNumber,
  }) {
    return LiveTodoBlock(
      prefix: prefix ?? this.prefix,
      marker: marker ?? this.marker,
      checked: checked ?? this.checked,
      text: text ?? this.text,
      start: start ?? this.start,
      end: end ?? this.end,
      lineNumber: lineNumber ?? this.lineNumber,
    );
  }
}

/// 将完整 Markdown 正文解析为有序的块级列表。
///
/// 保证：
/// - 至少返回一个 [LiveTextBlock]（空文本时返回 `[LiveTextBlock("", 0, 0, 0)]`）；
/// - 最后一个块若是图片、分割线或代码块，则自动追加一个 `isSynthetic: true` 的空 [LiveTextBlock]，
///   以便用户随时点击其下方继续输入或用方向键下移。
List<LiveMarkdownBlock> parseLiveMarkdownBlocks(String content) {
  if (content.isEmpty) {
    return const <LiveMarkdownBlock>[
      LiveTextBlock(text: '', start: 0, end: 0, startLine: 0),
    ];
  }

  final blocks = <LiveMarkdownBlock>[];
  final lines = content.split('\n');
  final lineStarts = List<int>.filled(lines.length, 0);
  var runningOffset = 0;
  for (var i = 0; i < lines.length; i++) {
    lineStarts[i] = runningOffset;
    runningOffset += lines[i].length + 1;
  }

  final fence = MarkdownFence();

  var textStart = -1;
  var textStartLine = 0;
  var textEnd = 0;

  void flushTextBlock() {
    if (textStart == -1) {
      return;
    }
    blocks.add(
      LiveTextBlock(
        text: content.substring(textStart, textEnd),
        start: textStart,
        end: textEnd,
        startLine: textStartLine,
      ),
    );
    textStart = -1;
  }

  for (var i = 0; i < lines.length; i++) {
    final line = lines[i];
    final currentLineStart = lineStarts[i];
    final currentLineEnd = currentLineStart + line.length;

    // 尝试匹配完整的围栏代码块（仅在非未闭合围栏上下文中，避免嵌套围栏误判及 O(n²) 扫描）。
    if (!fence.isOpen) {
      final fenceMatch = _fenceMarkerPattern.firstMatch(line);
      if (fenceMatch != null) {
        final openingMarker = fenceMatch.group(1)!;
        var closeIdx = -1;
        for (var j = i + 1; j < lines.length; j++) {
          final closeMatch = _fenceMarkerPattern.firstMatch(lines[j]);
          if (closeMatch != null &&
              closeMatch.group(1)!.startsWith(openingMarker) &&
              closeMatch.group(2)!.trim().isEmpty) {
            closeIdx = j;
            break;
          }
        }
        if (closeIdx != -1) {
          flushTextBlock();
          final hasBodyLine = closeIdx > i + 1;
          final body =
              hasBodyLine ? lines.sublist(i + 1, closeIdx).join('\n') : '';
          final blockEnd = lineStarts[closeIdx] + lines[closeIdx].length;
          blocks.add(
            LiveCodeBlock(
              openingLine: line,
              closingLine: lines[closeIdx],
              language: fenceMatch.group(2)!.trim(),
              body: body,
              hasBodyLine: hasBodyLine,
              start: currentLineStart,
              end: blockEnd,
              startLine: i,
              endLine: closeIdx,
            ),
          );
          i = closeIdx;
          continue;
        }
      }
    }

    final inFence = fence.consume(line);
    if (!inFence) {
      final imageMatch = standaloneLiveImagePattern.firstMatch(line);
      if (imageMatch != null) {
        final uri = (imageMatch.group(2) ?? imageMatch.group(3) ?? '').trim();
        if (uri.isNotEmpty) {
          flushTextBlock();
          blocks.add(
            LiveImageBlock(
              alt: imageMatch.group(1) ?? '',
              uri: uri,
              raw: line,
              start: currentLineStart,
              end: currentLineEnd,
              lineNumber: i,
            ),
          );
          continue;
        }
      }

      if (standaloneLiveRulePattern.hasMatch(line)) {
        flushTextBlock();
        blocks.add(
          LiveRuleBlock(
            raw: line,
            start: currentLineStart,
            end: currentLineEnd,
            lineNumber: i,
          ),
        );
        continue;
      }

      final todoMatch = standaloneLiveTodoPattern.firstMatch(line);
      if (todoMatch != null) {
        flushTextBlock();
        blocks.add(
          LiveTodoBlock(
            prefix: todoMatch.group(1)!,
            marker: todoMatch.group(2)!,
            checked: todoMatch.group(3)!.toLowerCase() == 'x',
            text: todoMatch.group(4)!,
            start: currentLineStart,
            end: currentLineEnd,
            lineNumber: i,
          ),
        );
        continue;
      }
    }

    if (textStart == -1) {
      textStart = currentLineStart;
      textStartLine = i;
    }
    textEnd = currentLineEnd;
  }

  flushTextBlock();

  if (blocks.isEmpty) {
    return const <LiveMarkdownBlock>[
      LiveTextBlock(text: '', start: 0, end: 0, startLine: 0),
    ];
  }

  final last = blocks.last;
  if (last is LiveImageBlock ||
      last is LiveRuleBlock ||
      last is LiveCodeBlock) {
    blocks.add(
      LiveTextBlock(
        text: '',
        start: content.length,
        end: content.length,
        startLine: lines.length,
        isSynthetic: true,
      ),
    );
  }

  return blocks;
}

/// 将块列表无损重拼回纯 Markdown 正文。
String joinLiveMarkdownBlocks(List<LiveMarkdownBlock> blocks) {
  final parts = <String>[];
  for (final block in blocks) {
    switch (block) {
      case LiveTextBlock():
        if (block.isSynthetic && block.text.isEmpty) {
          continue;
        }
        parts.add(block.text);
      case LiveImageBlock():
        parts.add(block.raw);
      case LiveRuleBlock():
        parts.add(block.raw);
      case LiveCodeBlock():
        parts.add(block.raw);
      case LiveTodoBlock():
        parts.add(block.raw);
    }
  }
  return parts.join('\n');
}

/// 将块列表中 [oldIndex] 处的块移动到 [newIndex] 并无损还原为 Markdown。
///
/// 约定：
/// - 末尾 `LiveTextBlock.isSynthetic == true` 的虚拟空块不参与重排；
/// - 下标越界或重排后顺序不变时，直接返回原 `joinLiveMarkdownBlocks(blocks)`；
/// - 采用 `removeAt(oldIndex)` + `insert(targetIndex)`，当 `oldIndex < newIndex` 时
///   插入下标自动修正为 `newIndex - 1`。
String reorderLiveMarkdownBlocks(
  List<LiveMarkdownBlock> blocks,
  int oldIndex,
  int newIndex,
) {
  final realBlocks = <LiveMarkdownBlock>[
    for (final block in blocks)
      if (!(block is LiveTextBlock && block.isSynthetic)) block,
  ];
  if (oldIndex < 0 ||
      oldIndex >= realBlocks.length ||
      newIndex < 0 ||
      newIndex > realBlocks.length) {
    return joinLiveMarkdownBlocks(blocks);
  }
  final targetIndex = oldIndex < newIndex ? newIndex - 1 : newIndex;
  if (targetIndex < 0 ||
      targetIndex >= realBlocks.length ||
      targetIndex == oldIndex) {
    return joinLiveMarkdownBlocks(blocks);
  }
  final reordered = List<LiveMarkdownBlock>.from(realBlocks);
  final moved = reordered.removeAt(oldIndex);
  reordered.insert(targetIndex, moved);
  return joinLiveMarkdownBlocks(reordered);
}

String _liveBlockRaw(LiveMarkdownBlock block) {
  return switch (block) {
    LiveTextBlock() => block.text,
    LiveImageBlock() => block.raw,
    LiveRuleBlock() => block.raw,
    LiveCodeBlock() => block.raw,
    LiveTodoBlock() => block.raw,
  };
}

/// 将 [blockIndex] 处的独立块单步上移或下移一行/一段（跨 [LiveTextBlock] 时
/// 仅跨越相邻的一个非空行，并保留原有的空行分隔）。
///
/// 约定：
/// - 末尾 `LiveTextBlock.isSynthetic == true` 的虚拟空块不参与移动；
/// - 下标越界或位于边界时返回原 `joinLiveMarkdownBlocks(blocks)`；
/// - 相邻块为其他独立块或纯空白文本块时，回退至 [reorderLiveMarkdownBlocks]。
String moveLiveMarkdownBlockOneStep(
  List<LiveMarkdownBlock> blocks,
  int blockIndex, {
  required bool up,
}) {
  final realBlocks = <LiveMarkdownBlock>[
    for (final block in blocks)
      if (!(block is LiveTextBlock && block.isSynthetic)) block,
  ];
  if (blockIndex < 0 || blockIndex >= realBlocks.length) {
    return joinLiveMarkdownBlocks(blocks);
  }
  final lastRealIdx = realBlocks.length - 1;
  if (up && blockIndex == 0) {
    return joinLiveMarkdownBlocks(blocks);
  }
  if (!up && blockIndex >= lastRealIdx) {
    return joinLiveMarkdownBlocks(blocks);
  }

  final movedRaw = _liveBlockRaw(realBlocks[blockIndex]);
  if (up) {
    final prev = realBlocks[blockIndex - 1];
    if (prev is LiveTextBlock) {
      final prevLines = prev.text.split('\n');
      final targetIdx = prevLines.lastIndexWhere((l) => l.trim().isNotEmpty);
      if (targetIdx >= 0) {
        final prevNonEmptyEnd = prevLines
            .sublist(0, targetIdx)
            .lastIndexWhere((l) => l.trim().isNotEmpty);
        final headLines = prevNonEmptyEnd >= 0
            ? prevLines.sublist(0, prevNonEmptyEnd + 1)
            : const <String>[];
        final sepLines = prevNonEmptyEnd >= 0
            ? prevLines.sublist(prevNonEmptyEnd + 1, targetIdx)
            : prevLines.sublist(0, targetIdx);
        final targetLine = prevLines[targetIdx];
        final trailingEmpty = prevLines.sublist(targetIdx + 1);
        final merged = <String>[
          ...headLines,
          ...sepLines,
          movedRaw,
          ...trailingEmpty,
          targetLine,
        ].join('\n');
        final parts = <String>[
          for (var i = 0; i < blockIndex - 1; i++) _liveBlockRaw(realBlocks[i]),
          merged,
          for (var i = blockIndex + 1; i < realBlocks.length; i++)
            _liveBlockRaw(realBlocks[i]),
        ];
        return parts.join('\n');
      }
    }
    return reorderLiveMarkdownBlocks(blocks, blockIndex, blockIndex - 1);
  } else {
    final next = realBlocks[blockIndex + 1];
    if (next is LiveTextBlock) {
      final nextLines = next.text.split('\n');
      final firstIdx = nextLines.indexWhere((l) => l.trim().isNotEmpty);
      if (firstIdx >= 0) {
        final leadingEmpty = nextLines.sublist(0, firstIdx);
        final firstLine = nextLines[firstIdx];
        final afterFirst = nextLines.sublist(firstIdx + 1);
        final secondRelIdx = afterFirst.indexWhere((l) => l.trim().isNotEmpty);
        final List<String> mergedLines;
        if (secondRelIdx >= 0) {
          final sepLines = afterFirst.sublist(0, secondRelIdx);
          final tailLines = afterFirst.sublist(secondRelIdx);
          mergedLines = <String>[
            firstLine,
            ...leadingEmpty,
            movedRaw,
            ...sepLines,
            ...tailLines,
          ];
        } else {
          mergedLines = <String>[
            firstLine,
            ...leadingEmpty,
            movedRaw,
            ...afterFirst,
          ];
        }
        final parts = <String>[
          for (var i = 0; i < blockIndex; i++) _liveBlockRaw(realBlocks[i]),
          mergedLines.join('\n'),
          for (var i = blockIndex + 2; i < realBlocks.length; i++)
            _liveBlockRaw(realBlocks[i]),
        ];
        return parts.join('\n');
      }
    }
    return reorderLiveMarkdownBlocks(blocks, blockIndex, blockIndex + 2);
  }
}

/// 基于当前块列表重新计算每个块的精确 `[start, end]` 与行号。
List<LiveMarkdownBlock> reindexLiveMarkdownBlocks(
  List<LiveMarkdownBlock> blocks,
) {
  final result = <LiveMarkdownBlock>[];
  var offset = 0;
  var line = 0;
  var emittedAny = false;

  for (final block in blocks) {
    switch (block) {
      case LiveTextBlock():
        if (block.isSynthetic && block.text.isEmpty) {
          result.add(
            LiveTextBlock(
              text: '',
              start: offset,
              end: offset,
              startLine: line,
              isSynthetic: true,
            ),
          );
          continue;
        }
        if (emittedAny) {
          offset += 1;
          line += 1;
        }
        final start = offset;
        final end = start + block.text.length;
        result.add(
          LiveTextBlock(
            text: block.text,
            start: start,
            end: end,
            startLine: line,
          ),
        );
        offset = end;
        line += '\n'.allMatches(block.text).length;
        emittedAny = true;
      case LiveImageBlock():
        if (emittedAny) {
          offset += 1;
          line += 1;
        }
        final start = offset;
        final end = start + block.raw.length;
        result.add(
          LiveImageBlock(
            alt: block.alt,
            uri: block.uri,
            raw: block.raw,
            start: start,
            end: end,
            lineNumber: line,
          ),
        );
        offset = end;
        line += '\n'.allMatches(block.raw).length;
        emittedAny = true;
      case LiveRuleBlock():
        if (emittedAny) {
          offset += 1;
          line += 1;
        }
        final start = offset;
        final end = start + block.raw.length;
        result.add(
          LiveRuleBlock(
            raw: block.raw,
            start: start,
            end: end,
            lineNumber: line,
          ),
        );
        offset = end;
        line += '\n'.allMatches(block.raw).length;
        emittedAny = true;
      case LiveCodeBlock():
        if (emittedAny) {
          offset += 1;
          line += 1;
        }
        final raw = block.raw;
        final start = offset;
        final end = start + raw.length;
        final spanLines = '\n'.allMatches(raw).length;
        result.add(
          block.copyWith(
            start: start,
            end: end,
            startLine: line,
            endLine: line + spanLines,
          ),
        );
        offset = end;
        line += spanLines;
        emittedAny = true;
      case LiveTodoBlock():
        if (emittedAny) {
          offset += 1;
          line += 1;
        }
        final raw = block.raw;
        final start = offset;
        final end = start + raw.length;
        result.add(
          block.copyWith(
            start: start,
            end: end,
            lineNumber: line,
          ),
        );
        offset = end;
        line += '\n'.allMatches(raw).length;
        emittedAny = true;
    }
  }

  return result;
}

/// 从正文中干净地移除指定块（避免留下多余的三连续换行）。
String removeLiveBlockFromMarkdown(String text, LiveMarkdownBlock block) {
  if (block.start < 0 || block.end > text.length || block.start >= block.end) {
    return text;
  }
  var start = block.start;
  var end = block.end;
  if (start > 0 &&
      text[start - 1] == '\n' &&
      end < text.length &&
      text[end] == '\n') {
    end += 1;
  } else if (start > 0 && text[start - 1] == '\n' && end == text.length) {
    start -= 1;
  } else if (start == 0 && end < text.length && text[end] == '\n') {
    end += 1;
  }
  var leadingNewlines = 0;
  var i = start - 1;
  while (i >= 0 && text[i] == '\n') {
    leadingNewlines++;
    i--;
  }
  var trailingNewlines = 0;
  var j = end;
  while (j < text.length && text[j] == '\n') {
    trailingNewlines++;
    j++;
  }
  if (leadingNewlines > 0 &&
      trailingNewlines > 0 &&
      leadingNewlines + trailingNewlines > 2) {
    end += (leadingNewlines + trailingNewlines - 2).clamp(0, trailingNewlines);
  }
  return text.replaceRange(start, end, '');
}

/// 从正文中干净地移除指定图片块（避免留下多余的双空行）。
String removeLiveImageFromMarkdown(String text, LiveImageBlock image) {
  return removeLiveBlockFromMarkdown(text, image);
}

/// 绑定原始块索引的图片条目，供多图网格精确删除 / 编辑源码。
class LiveIndexedImage {
  const LiveIndexedImage({
    required this.blockIndex,
    required this.block,
  });

  final int blockIndex;
  final LiveImageBlock block;
}

/// 文档流渲染项：把连续多图聚合为自适应网格，把连续待办归组。
sealed class LiveRenderItem {
  const LiveRenderItem();
}

final class LiveRenderTextItem extends LiveRenderItem {
  const LiveRenderTextItem({
    required this.blockIndex,
    required this.block,
    required this.segmentIndex,
  });

  final int blockIndex;
  final LiveTextBlock block;
  final int segmentIndex;
}

final class LiveRenderSingleImageItem extends LiveRenderItem {
  const LiveRenderSingleImageItem({
    required this.blockIndex,
    required this.block,
  });

  final int blockIndex;
  final LiveImageBlock block;
}

final class LiveRenderImageGridItem extends LiveRenderItem {
  const LiveRenderImageGridItem({required this.images});

  final List<LiveIndexedImage> images;
}

final class LiveRenderRuleItem extends LiveRenderItem {
  const LiveRenderRuleItem({
    required this.blockIndex,
    required this.block,
  });

  final int blockIndex;
  final LiveRuleBlock block;
}

final class LiveRenderCodeItem extends LiveRenderItem {
  const LiveRenderCodeItem({
    required this.blockIndex,
    required this.block,
    required this.codeIndex,
  });

  final int blockIndex;
  final LiveCodeBlock block;
  final int codeIndex;
}

final class LiveIndexedTodo {
  const LiveIndexedTodo({
    required this.blockIndex,
    required this.block,
    required this.todoIndex,
  });

  final int blockIndex;
  final LiveTodoBlock block;
  final int todoIndex;
}

final class LiveRenderTodoGroupItem extends LiveRenderItem {
  const LiveRenderTodoGroupItem({
    required this.groupIndex,
    required this.todos,
  });

  final int groupIndex;
  final List<LiveIndexedTodo> todos;
}

/// 将 [parseLiveMarkdownBlocks] 的块序列分组为渲染项。
///
/// 规则：
/// - 2 张及以上连续的 [LiveImageBlock]（彼此之间仅隔空或纯空白的 [LiveTextBlock]）
///   合并为单个 [LiveRenderImageGridItem]；
/// - 孤立单张图片保持为 [LiveRenderSingleImageItem]；
/// - 连续的 [LiveTodoBlock] 归入 [LiveRenderTodoGroupItem]；
/// - [LiveRuleBlock] / [LiveCodeBlock] 一一对应为独立渲染项；
/// - 末尾合成 / 空白可编辑 [LiveTextBlock] 始终保留为 [LiveRenderTextItem]。
List<LiveRenderItem> groupLiveMarkdownBlocks(List<LiveMarkdownBlock> blocks) {
  final textSegmentByBlock = <int, int>{};
  final codeIndexByBlock = <int, int>{};
  final todoIndexByBlock = <int, int>{};
  var segIdx = 0;
  var codeIdx = 0;
  var todoIdx = 0;
  for (var i = 0; i < blocks.length; i++) {
    switch (blocks[i]) {
      case LiveTextBlock():
        textSegmentByBlock[i] = segIdx++;
      case LiveCodeBlock():
        codeIndexByBlock[i] = codeIdx++;
      case LiveTodoBlock():
        todoIndexByBlock[i] = todoIdx++;
      case LiveImageBlock():
      case LiveRuleBlock():
        break;
    }
  }

  final items = <LiveRenderItem>[];
  var todoGroupIdx = 0;
  var i = 0;
  while (i < blocks.length) {
    final block = blocks[i];
    if (block is LiveTextBlock) {
      items.add(
        LiveRenderTextItem(
          blockIndex: i,
          block: block,
          segmentIndex: textSegmentByBlock[i]!,
        ),
      );
      i++;
      continue;
    }

    if (block is LiveRuleBlock) {
      items.add(LiveRenderRuleItem(blockIndex: i, block: block));
      i++;
      continue;
    }

    if (block is LiveCodeBlock) {
      items.add(
        LiveRenderCodeItem(
          blockIndex: i,
          block: block,
          codeIndex: codeIndexByBlock[i]!,
        ),
      );
      i++;
      continue;
    }

    if (block is LiveTodoBlock) {
      final todos = <LiveIndexedTodo>[
        LiveIndexedTodo(
          blockIndex: i,
          block: block,
          todoIndex: todoIndexByBlock[i]!,
        ),
      ];
      var cursor = i + 1;
      while (cursor < blocks.length && blocks[cursor] is LiveTodoBlock) {
        todos.add(
          LiveIndexedTodo(
            blockIndex: cursor,
            block: blocks[cursor] as LiveTodoBlock,
            todoIndex: todoIndexByBlock[cursor]!,
          ),
        );
        cursor++;
      }
      items.add(
        LiveRenderTodoGroupItem(
          groupIndex: todoGroupIdx++,
          todos: List<LiveIndexedTodo>.unmodifiable(todos),
        ),
      );
      i = cursor;
      continue;
    }

    // 收集从当前图片开始的连续图片组（允许中间隔着纯空白文本块）。
    final images = <LiveIndexedImage>[
      LiveIndexedImage(blockIndex: i, block: block as LiveImageBlock),
    ];
    var cursor = i + 1;
    while (cursor < blocks.length) {
      final next = blocks[cursor];
      if (next is LiveImageBlock) {
        images.add(LiveIndexedImage(blockIndex: cursor, block: next));
        cursor++;
        continue;
      }
      if (next is LiveTextBlock &&
          next.text.trim().isEmpty &&
          cursor + 1 < blocks.length &&
          blocks[cursor + 1] is LiveImageBlock) {
        // 中间仅纯空白，且后面紧跟另一张图片：并入当前网格。
        cursor++;
        continue;
      }
      break;
    }

    if (images.length == 1) {
      items.add(
        LiveRenderSingleImageItem(
          blockIndex: images.first.blockIndex,
          block: images.first.block,
        ),
      );
    } else {
      items.add(
        LiveRenderImageGridItem(
          images: List<LiveIndexedImage>.unmodifiable(images),
        ),
      );
    }
    i = cursor;
  }

  return items;
}
