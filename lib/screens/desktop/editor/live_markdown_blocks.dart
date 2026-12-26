/// Windows 桌面端单画布 Live Preview 文档流块级解析与无损重拼工具。
///
/// 将纯 Markdown 正文按行切分为有序的文本块与独立图片块，确保：
/// - 围栏代码块内的 `![...](...)` 保持在文本块内，不被误解析为图片块；
/// - `joinLiveMarkdownBlocks` 可字节级无损还原原文（包括合成尾部空文本块）；
/// - 同时支持标准 `file:///C:/...` 与历史 `file://C:\...` 图片引用。
library;

import 'package:inkpaper/utils/markdown_fence.dart';

/// 独占一行的 Markdown 图片语法（允许前后空白）。
final RegExp standaloneLiveImagePattern = RegExp(
  r'^[ \t]*!\[([^\]]*)\]\((?:<([^>\r\n]+)>|([^)\r\n]+))\)[ \t]*$',
);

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

/// 连续的非图片文本行（包含空行与围栏代码块）。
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

  /// 当文档以图片结尾时补出的虚拟可编辑空行；未输入内容前重拼时不额外附加 `\n`。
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

/// 将完整 Markdown 正文解析为有序的 [LiveTextBlock] / [LiveImageBlock] 列表。
///
/// 保证：
/// - 至少返回一个 [LiveTextBlock]（空文本时返回 `[LiveTextBlock("", 0, 0, 0)]`）；
/// - 最后一个块若是图片，则自动追加一个 `isSynthetic: true` 的空 [LiveTextBlock]，
///   以便用户随时点击图片下方继续输入或用方向键下移。
List<LiveMarkdownBlock> parseLiveMarkdownBlocks(String content) {
  if (content.isEmpty) {
    return const <LiveMarkdownBlock>[
      LiveTextBlock(text: '', start: 0, end: 0, startLine: 0),
    ];
  }

  final blocks = <LiveMarkdownBlock>[];
  final lines = content.split('\n');
  final fence = MarkdownFence();

  var lineOffset = 0;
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
    final currentLineStart = lineOffset;
    final currentLineEnd = currentLineStart + line.length;
    lineOffset = currentLineEnd + 1;

    final inFence = fence.consume(line);
    if (!inFence) {
      final match = standaloneLiveImagePattern.firstMatch(line);
      if (match != null) {
        final uri = (match.group(2) ?? match.group(3) ?? '').trim();
        if (uri.isNotEmpty) {
          flushTextBlock();
          blocks.add(
            LiveImageBlock(
              alt: match.group(1) ?? '',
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

  if (blocks.last is LiveImageBlock) {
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
    }
  }
  return parts.join('\n');
}

/// 基于当前块列表重新计算每个块的精确 `[start, end]` 与 `startLine` / `lineNumber`。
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
    }
  }

  return result;
}

/// 从正文中干净地移除指定图片块（避免留下多余的双空行）。
String removeLiveImageFromMarkdown(String text, LiveImageBlock image) {
  if (image.start < 0 || image.end > text.length || image.start >= image.end) {
    return text;
  }
  var start = image.start;
  var end = image.end;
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
  // 若删除后拼接处留下 3 个及以上连续换行（如前后各有一空行），收敛为 2 个换行。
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
