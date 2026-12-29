/// Windows 桌面端单画布实时渲染（Live Preview）Markdown 控制器。
///
/// 核心约束：
/// - 严格的 1:1 字符偏移不变式：对于任何输入文本（含空文本、多行、标题、行内语法、
///   未闭合标记、围栏代码块及 CJK 输入法组词），`buildTextSpan` 返回的
///   `toPlainText()` 必须与 `text` 完全一致且长度相等；
/// - 零第三方重型编辑器依赖，直接基于 Flutter [TextEditingController]；
/// - 活跃行（光标或选区所在的逻辑行）温柔显示 Markdown 语法标记，
///   非活跃行将语法标记缩微透明化以呈现所见即所得排版，同时保留原始字符偏移。
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:inkpaper/screens/desktop/desktop_style.dart';
import 'package:inkpaper/screens/desktop/desktop_typography.dart';
import 'package:inkpaper/utils/markdown_fence.dart';

/// 单画布 Live Preview 文本控制器。
class LiveMarkdownEditingController extends TextEditingController {
  LiveMarkdownEditingController({
    super.text,
    bool livePreviewEnabled = true,
    double zoom = 1.0,
  })  : _livePreviewEnabled = livePreviewEnabled,
        _zoom = zoom;

  bool _livePreviewEnabled;
  double _zoom;

  /// 是否启用行内 Markdown 实时渲染；关闭时退回纯源码展示。
  bool get livePreviewEnabled => _livePreviewEnabled;

  set livePreviewEnabled(bool value) {
    if (_livePreviewEnabled == value) {
      return;
    }
    _livePreviewEnabled = value;
    notifyListeners();
  }

  /// 当前字号缩放倍率（由编辑区状态栏 / 菜单夹取在 0.9–1.4）。
  double get zoom => _zoom;

  set zoom(double value) {
    if (_zoom == value) {
      return;
    }
    _zoom = value;
    notifyListeners();
  }

  static final RegExp _headingPattern = RegExp('^(#{1,3}) ');
  static final RegExp _blockquotePattern = RegExp(r'^([ \t]*> )');
  static final RegExp _rulePattern =
      RegExp(r'^[ \t]*(?:---+|\*\*\*+|___+)[ \t]*$');
  static final RegExp _todoPattern =
      RegExp(r'^([ \t]*(?:[-*+]|\d{1,9}[.)])[ \t]+\[([ xX])\][ \t]+)');
  static final RegExp _fenceMarkerPattern = RegExp(r'^[ \t]*(`{3,}|~{3,})');

  /// 行内格式匹配：代码 / 加粗 / 删除线 / 斜体 / 下划线 / 链接 / 标签。
  static final RegExp _inlinePattern = RegExp(
    r'(`[^`\n]+`)'
    r'|(\*\*[^*\n]+?\*\*)'
    r'|(~~[^~\n]+?~~)'
    r'|((?<!\*)\*[^*\n]+?\*(?!\*))'
    r'|(<u>(?:(?!</u>)[^\n])+?</u>)'
    r'|((?<!\!)\[[^\]\n]+\]\((?:<[^>\r\n]+>|[^)\r\n]+)\))'
    r'|((?:^|[ \t])#[^\s#，。,.!?；;]+)',
  );

  @override
  TextSpan buildTextSpan({
    required BuildContext context,
    required bool withComposing,
    TextStyle? style,
  }) {
    final baseStyle = style ?? DefaultTextStyle.of(context).style;
    final source = value.text;
    if (source.isEmpty) {
      return TextSpan(style: baseStyle, text: '');
    }

    final runs = <_SpanRun>[];
    if (!_livePreviewEnabled) {
      runs.add(_SpanRun(0, source.length, baseStyle));
    } else {
      _buildLiveRuns(context, source, baseStyle, runs);
    }

    // CJK IME 组词安全：按 composing 区间精确切分并叠加下划线，绝不改变字符数。
    final composing = value.composing;
    final applyComposing = withComposing &&
        composing.isValid &&
        !composing.isCollapsed &&
        composing.start < source.length;
    final finalRuns = applyComposing
        ? _applyComposingUnderline(
            runs,
            composing.start.clamp(0, source.length),
            composing.end.clamp(0, source.length),
          )
        : runs;

    return TextSpan(
      style: baseStyle,
      children: <InlineSpan>[
        for (final run in finalRuns)
          TextSpan(
            text: source.substring(run.start, run.end),
            style: run.style,
          ),
      ],
    );
  }

  void _buildLiveRuns(
    BuildContext context,
    String source,
    TextStyle baseStyle,
    List<_SpanRun> runs,
  ) {
    final scheme = Theme.of(context).colorScheme;
    final inkPrimary = DesktopTokens.inkPrimary(context);
    final inkSecondary = DesktopTokens.inkSecondary(context);
    final inkTertiary = DesktopTokens.inkTertiary(context);
    final accent = DesktopTokens.accent(context);
    final tagPillBg = DesktopTokens.tagPillBg(context);
    final codeBg = scheme.onSurface.withValues(alpha: 0.06);
    final fenceBg = scheme.onSurface.withValues(alpha: 0.04);

    final selection = value.selection;
    final hasSelection = selection.isValid;
    final selStart = hasSelection
        ? math.min(selection.start, selection.end).clamp(0, source.length)
        : -1;
    final selEnd = hasSelection
        ? math.max(selection.start, selection.end).clamp(0, source.length)
        : -1;

    final fence = MarkdownFence();
    var lineStart = 0;

    while (lineStart <= source.length) {
      final newlineIdx = source.indexOf('\n', lineStart);
      final lineEnd = newlineIdx == -1 ? source.length : newlineIdx;
      final line = source.substring(lineStart, lineEnd);
      final isActive =
          hasSelection && selStart <= lineEnd && selEnd >= lineStart;

      final isInFence = fence.consume(line);
      if (lineEnd > lineStart) {
        if (isInFence) {
          final isFenceMarker = _fenceMarkerPattern.hasMatch(line);
          runs.add(
            _SpanRun(
              lineStart,
              lineEnd,
              baseStyle.copyWith(
                fontFamilyFallback: kDesktopMonoFontFallback,
                fontSize: 13.5 * _zoom,
                color: isFenceMarker ? inkTertiary : inkPrimary,
                backgroundColor: fenceBg,
              ),
            ),
          );
        } else {
          _buildLineRuns(
            line: line,
            lineStart: lineStart,
            lineEnd: lineEnd,
            isActive: isActive,
            baseStyle: baseStyle,
            inkPrimary: inkPrimary,
            inkSecondary: inkSecondary,
            inkTertiary: inkTertiary,
            accent: accent,
            tagPillBg: tagPillBg,
            codeBg: codeBg,
            runs: runs,
          );
        }
      }

      if (newlineIdx == -1) {
        break;
      }
      runs.add(_SpanRun(newlineIdx, newlineIdx + 1, baseStyle));
      lineStart = newlineIdx + 1;
    }
  }

  TextStyle _syntaxPrefixStyle(
    TextStyle base,
    bool isActive,
    Color inkTertiary,
  ) {
    if (isActive) {
      return base.copyWith(color: inkTertiary);
    }
    return base.copyWith(
      fontSize: 1.0,
      color: Colors.transparent,
      letterSpacing: 0,
    );
  }

  void _buildLineRuns({
    required String line,
    required int lineStart,
    required int lineEnd,
    required bool isActive,
    required TextStyle baseStyle,
    required Color inkPrimary,
    required Color inkSecondary,
    required Color inkTertiary,
    required Color accent,
    required Color tagPillBg,
    required Color codeBg,
    required List<_SpanRun> runs,
  }) {
    // 1. 标题：# / ## / ###
    final headingMatch = _headingPattern.firstMatch(line);
    if (headingMatch != null) {
      final level = headingMatch.group(1)!.length;
      final prefixLen = headingMatch.end;
      final headingStyle = switch (level) {
        1 => baseStyle.copyWith(
            fontSize: 24 * _zoom,
            fontWeight: FontWeight.w700,
            height: 1.35,
            color: inkPrimary,
          ),
        2 => baseStyle.copyWith(
            fontSize: 19 * _zoom,
            fontWeight: FontWeight.w700,
            height: 1.4,
            color: inkPrimary,
          ),
        _ => baseStyle.copyWith(
            fontSize: 16.5 * _zoom,
            fontWeight: FontWeight.w600,
            height: 1.45,
            color: inkPrimary,
          ),
      };
      runs.add(
        _SpanRun(
          lineStart,
          lineStart + prefixLen,
          _syntaxPrefixStyle(headingStyle, isActive, inkTertiary),
        ),
      );
      _appendInlineRuns(
        text: line.substring(prefixLen),
        offset: lineStart + prefixLen,
        baseStyle: headingStyle,
        isActive: isActive,
        inkTertiary: inkTertiary,
        accent: accent,
        tagPillBg: tagPillBg,
        codeBg: codeBg,
        runs: runs,
      );
      return;
    }

    // 2. 分割线：--- / *** / ___
    if (_rulePattern.hasMatch(line)) {
      runs.add(
        _SpanRun(
          lineStart,
          lineEnd,
          baseStyle.copyWith(
            color: inkTertiary,
            letterSpacing: isActive ? 0 : 1.2,
          ),
        ),
      );
      return;
    }

    // 3. 引用：>
    final quoteMatch = _blockquotePattern.firstMatch(line);
    if (quoteMatch != null) {
      final prefixLen = quoteMatch.end;
      final quoteStyle = baseStyle.copyWith(
        color: inkSecondary,
        fontStyle: FontStyle.italic,
      );
      runs.add(
        _SpanRun(
          lineStart,
          lineStart + prefixLen,
          _syntaxPrefixStyle(baseStyle, isActive, inkTertiary),
        ),
      );
      _appendInlineRuns(
        text: line.substring(prefixLen),
        offset: lineStart + prefixLen,
        baseStyle: quoteStyle,
        isActive: isActive,
        inkTertiary: inkTertiary,
        accent: accent,
        tagPillBg: tagPillBg,
        codeBg: codeBg,
        runs: runs,
      );
      return;
    }

    // 4. 待办行：- [ ] / - [x] / - [X]
    final todoMatch = _todoPattern.firstMatch(line);
    if (todoMatch != null) {
      final prefixLen = todoMatch.end;
      final isChecked = todoMatch.group(2)!.toLowerCase() == 'x';
      runs.add(
        _SpanRun(
          lineStart,
          lineStart + prefixLen,
          baseStyle.copyWith(
            color: isActive ? inkTertiary : inkTertiary.withValues(alpha: 0.65),
          ),
        ),
      );
      final bodyStyle = isChecked
          ? baseStyle.copyWith(
              color: inkTertiary,
              decoration: _combineDecoration(
                baseStyle.decoration,
                TextDecoration.lineThrough,
              ),
            )
          : baseStyle;
      _appendInlineRuns(
        text: line.substring(prefixLen),
        offset: lineStart + prefixLen,
        baseStyle: bodyStyle,
        isActive: isActive,
        inkTertiary: inkTertiary,
        accent: accent,
        tagPillBg: tagPillBg,
        codeBg: codeBg,
        runs: runs,
      );
      return;
    }

    // 5. 普通正文行
    _appendInlineRuns(
      text: line,
      offset: lineStart,
      baseStyle: baseStyle,
      isActive: isActive,
      inkTertiary: inkTertiary,
      accent: accent,
      tagPillBg: tagPillBg,
      codeBg: codeBg,
      runs: runs,
    );
  }

  void _appendInlineRuns({
    required String text,
    required int offset,
    required TextStyle baseStyle,
    required bool isActive,
    required Color inkTertiary,
    required Color accent,
    required Color tagPillBg,
    required Color codeBg,
    required List<_SpanRun> runs,
  }) {
    if (text.isEmpty) {
      return;
    }
    var cursor = 0;
    for (final match in _inlinePattern.allMatches(text)) {
      if (match.start > cursor) {
        runs.add(_SpanRun(offset + cursor, offset + match.start, baseStyle));
      }

      final codeToken = match.group(1);
      final boldToken = match.group(2);
      final strikeToken = match.group(3);
      final italicToken = match.group(4);
      final underlineToken = match.group(5);
      final linkToken = match.group(6);
      final tagToken = match.group(7);

      if (codeToken != null) {
        final delimStyle = _syntaxPrefixStyle(baseStyle, isActive, inkTertiary);
        final innerStyle = baseStyle.copyWith(
          fontFamilyFallback: kDesktopMonoFontFallback,
          fontSize: 13.5 * _zoom,
          backgroundColor: codeBg,
        );
        runs
          ..add(
            _SpanRun(
              offset + match.start,
              offset + match.start + 1,
              delimStyle,
            ),
          )
          ..add(
            _SpanRun(
              offset + match.start + 1,
              offset + match.end - 1,
              innerStyle,
            ),
          )
          ..add(
            _SpanRun(
              offset + match.end - 1,
              offset + match.end,
              delimStyle,
            ),
          );
      } else if (boldToken != null) {
        final delimStyle = _syntaxPrefixStyle(baseStyle, isActive, inkTertiary);
        final innerStyle = baseStyle.copyWith(fontWeight: FontWeight.w700);
        runs
          ..add(
            _SpanRun(
              offset + match.start,
              offset + match.start + 2,
              delimStyle,
            ),
          )
          ..add(
            _SpanRun(
              offset + match.start + 2,
              offset + match.end - 2,
              innerStyle,
            ),
          )
          ..add(
            _SpanRun(
              offset + match.end - 2,
              offset + match.end,
              delimStyle,
            ),
          );
      } else if (strikeToken != null) {
        final delimStyle = _syntaxPrefixStyle(baseStyle, isActive, inkTertiary);
        final innerStyle = baseStyle.copyWith(
          decoration: _combineDecoration(
            baseStyle.decoration,
            TextDecoration.lineThrough,
          ),
        );
        runs
          ..add(
            _SpanRun(
              offset + match.start,
              offset + match.start + 2,
              delimStyle,
            ),
          )
          ..add(
            _SpanRun(
              offset + match.start + 2,
              offset + match.end - 2,
              innerStyle,
            ),
          )
          ..add(
            _SpanRun(
              offset + match.end - 2,
              offset + match.end,
              delimStyle,
            ),
          );
      } else if (italicToken != null) {
        final delimStyle = _syntaxPrefixStyle(baseStyle, isActive, inkTertiary);
        final innerStyle = baseStyle.copyWith(fontStyle: FontStyle.italic);
        runs
          ..add(
            _SpanRun(
              offset + match.start,
              offset + match.start + 1,
              delimStyle,
            ),
          )
          ..add(
            _SpanRun(
              offset + match.start + 1,
              offset + match.end - 1,
              innerStyle,
            ),
          )
          ..add(
            _SpanRun(
              offset + match.end - 1,
              offset + match.end,
              delimStyle,
            ),
          );
      } else if (underlineToken != null) {
        final delimStyle = _syntaxPrefixStyle(baseStyle, isActive, inkTertiary);
        final innerStyle = baseStyle.copyWith(
          decoration: _combineDecoration(
            baseStyle.decoration,
            TextDecoration.underline,
          ),
        );
        runs
          ..add(
            _SpanRun(
              offset + match.start,
              offset + match.start + 3,
              delimStyle,
            ),
          )
          ..add(
            _SpanRun(
              offset + match.start + 3,
              offset + match.end - 4,
              innerStyle,
            ),
          )
          ..add(
            _SpanRun(
              offset + match.end - 4,
              offset + match.end,
              delimStyle,
            ),
          );
      } else if (linkToken != null) {
        final closeBracket = linkToken.indexOf('](');
        final delimStyle = _syntaxPrefixStyle(baseStyle, isActive, inkTertiary);
        final labelStyle = baseStyle.copyWith(
          color: accent,
          decoration: _combineDecoration(
            baseStyle.decoration,
            TextDecoration.underline,
          ),
          decorationColor: accent,
        );
        runs
          ..add(
            _SpanRun(
              offset + match.start,
              offset + match.start + 1,
              delimStyle,
            ),
          )
          ..add(
            _SpanRun(
              offset + match.start + 1,
              offset + match.start + closeBracket,
              labelStyle,
            ),
          )
          ..add(
            _SpanRun(
              offset + match.start + closeBracket,
              offset + match.end,
              delimStyle,
            ),
          );
      } else if (tagToken != null) {
        final hashOffset = tagToken.indexOf('#');
        if (hashOffset > 0) {
          runs.add(
            _SpanRun(
              offset + match.start,
              offset + match.start + hashOffset,
              baseStyle,
            ),
          );
        }
        runs.add(
          _SpanRun(
            offset + match.start + hashOffset,
            offset + match.end,
            baseStyle.copyWith(
              fontSize: 13 * _zoom,
              color: accent,
              fontWeight: FontWeight.w500,
              backgroundColor: tagPillBg,
            ),
          ),
        );
      }

      cursor = match.end;
    }

    if (cursor < text.length) {
      runs.add(_SpanRun(offset + cursor, offset + text.length, baseStyle));
    }
  }

  static List<_SpanRun> _applyComposingUnderline(
    List<_SpanRun> runs,
    int compStart,
    int compEnd,
  ) {
    if (compStart >= compEnd) {
      return runs;
    }
    final result = <_SpanRun>[];
    for (final run in runs) {
      if (run.end <= compStart || run.start >= compEnd) {
        result.add(run);
        continue;
      }
      if (run.start < compStart) {
        result.add(_SpanRun(run.start, compStart, run.style));
      }
      final overlapStart = math.max(run.start, compStart);
      final overlapEnd = math.min(run.end, compEnd);
      result.add(
        _SpanRun(
          overlapStart,
          overlapEnd,
          run.style.copyWith(
            decoration: _combineDecoration(
              run.style.decoration,
              TextDecoration.underline,
            ),
          ),
        ),
      );
      if (run.end > compEnd) {
        result.add(_SpanRun(compEnd, run.end, run.style));
      }
    }
    return result;
  }

  static TextDecoration _combineDecoration(
    TextDecoration? existing,
    TextDecoration added,
  ) {
    if (existing == null || existing == TextDecoration.none) {
      return added;
    }
    return TextDecoration.combine(<TextDecoration>[existing, added]);
  }
}

class _SpanRun {
  const _SpanRun(this.start, this.end, this.style);

  final int start;
  final int end;
  final TextStyle style;
}
