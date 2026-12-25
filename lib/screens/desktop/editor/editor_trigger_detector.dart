/// WP-07 编辑器内联触发检测（纯 Dart 核心，可单测）。
///
/// 对外接口：
/// - [EditorTriggerKind]：触发类型 —— `#` 标签补全 / `/` 斜杠命令。
/// - [EditorTrigger]：一段被触发的输入区间（编辑器字符区间 `[start, end)` 与查询文本）。
/// - [EditorTriggerDetector]：纯逻辑类，输入正文 + 选区，输出 [EditorTrigger] 或 `null`。
///
/// 触发规则（与主控装配解耦，不依赖 Provider / Shell 状态）：
///
/// `#` 标签：
/// * 位于行首，或前面是空白（空格 / 制表符 / 换行）；
/// * 支持多级标签 `父/子`，`/` 视作标签名的一部分；
/// * `#` 后首个字符为空白、中文 / 英文标点或另一个 `#` 时不触发；
/// * 查询区间内一旦出现空白或标点即视为已闭合，不再触发。
///
/// `/` 斜杠命令：
/// * 位于行首（允许前导空格 / 制表符）；
/// * 查询区间内出现空白即闭合。
library;

import 'package:flutter/material.dart';

/// 内联触发类型。
enum EditorTriggerKind {
  /// `#` 标签补全。
  tag,

  /// `/` 斜杠命令菜单。
  slash,
}

/// 一段被触发的输入区间。
///
/// [start] 为触发符（`#` 或 `/`）在正文中的下标，[end] 为光标下标，
/// [query] 为触发符之后、光标之前的查询文本（去掉首尾空白后）。
@immutable
class EditorTrigger {
  const EditorTrigger({
    required this.kind,
    required this.start,
    required this.end,
    required this.query,
  });

  final EditorTriggerKind kind;
  final int start;
  final int end;
  final String query;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is EditorTrigger &&
          other.kind == kind &&
          other.start == start &&
          other.end == end &&
          other.query == query;

  @override
  int get hashCode => Object.hash(kind, start, end, query);
}

/// 标签名允许出现的字符：ASCII 字母数字、下划线、连字符、斜杠（多级）、间隔号、CJK 表意文字。
final RegExp _tagWordChar = RegExp(r'[A-Za-z0-9_\-/\·\u4e00-\u9fff]');

/// 会终止标签 / 命令查询的标点字符（中英文）。
final Set<int> _terminatingPunctuation = <int>{
  _code('，'),
  _code('。'),
  _code('！'),
  _code('？'),
  _code('；'),
  _code('：'),
  _code('、'),
  _code(','),
  _code('.'),
  _code('!'),
  _code('?'),
  _code(';'),
  _code(':'),
  _code('#'),
};

int _code(String char) => char.codeUnitAt(0);

/// 判断某字符是否为标签 / 命令名允许的字符。
bool _isTagWordChar(int codeUnit) =>
    _tagWordChar.hasMatch(String.fromCharCode(codeUnit));

/// 斜杠命令查询字符：允许字母数字、下划线、连字符、间隔号与 CJK，不含 `/`。
bool _isSlashQueryChar(int codeUnit) =>
    codeUnit != _code('/') && _isTagWordChar(codeUnit);

bool _isWhitespace(int codeUnit) =>
    codeUnit == 0x20 ||
    codeUnit == 0x09 ||
    codeUnit == 0x0A ||
    codeUnit == 0x0D;

bool _isTerminatingPunctuation(int codeUnit) =>
    _terminatingPunctuation.contains(codeUnit);

/// 内联触发检测纯逻辑核心。
class EditorTriggerDetector {
  const EditorTriggerDetector();

  /// 检测光标前是否处于 `#` 标签触发区间；不满足时返回 `null`。
  EditorTrigger? detectTagTrigger(String text, TextSelection selection) {
    if (!_isValidSelection(text, selection)) {
      return null;
    }
    final cursor = selection.start;
    if (cursor == 0) {
      return null;
    }
    // 光标回退跳过标签名字符（含多级 `/`），定位到 `#`。
    var pos = cursor - 1;
    while (pos > 0 && _isTagWordChar(text.codeUnitAt(pos))) {
      pos--;
    }
    final hashPos = text.codeUnitAt(pos) == _code('#') ? pos : -1;
    if (hashPos < 0) {
      return null;
    }
    // `#` 前面必须是行首或空白。
    if (hashPos > 0 && !_isWhitespace(text.codeUnitAt(hashPos - 1))) {
      return null;
    }
    final query = text.substring(hashPos + 1, cursor);
    if (!_isOpenQuery(query, allowEmpty: true)) {
      return null;
    }
    return EditorTrigger(
      kind: EditorTriggerKind.tag,
      start: hashPos,
      end: cursor,
      query: query.trim(),
    );
  }

  /// 检测光标前是否处于行首 `/` 斜杠命令触发区间；不满足时返回 `null`。
  EditorTrigger? detectSlashTrigger(String text, TextSelection selection) {
    if (!_isValidSelection(text, selection)) {
      return null;
    }
    final cursor = selection.start;
    if (cursor == 0) {
      return null;
    }
    // 光标回退跳过命令名查询字符（不含 `/`），定位到 `/`。
    var pos = cursor - 1;
    while (pos > 0 && _isSlashQueryChar(text.codeUnitAt(pos))) {
      pos--;
    }
    final slashPos = text.codeUnitAt(pos) == _code('/') ? pos : -1;
    if (slashPos < 0) {
      return null;
    }
    // 回退到行首：行首到 `/` 之间只允许空白。
    var lineStart = slashPos;
    while (lineStart > 0) {
      final prev = text.codeUnitAt(lineStart - 1);
      if (prev == _code('\n')) {
        break;
      }
      if (!_isWhitespace(prev)) {
        return null;
      }
      lineStart--;
    }
    final query = text.substring(slashPos + 1, cursor);
    if (!_isOpenQuery(query, allowEmpty: true)) {
      return null;
    }
    return EditorTrigger(
      kind: EditorTriggerKind.slash,
      start: slashPos,
      end: cursor,
      query: query.trim(),
    );
  }

  /// 综合检测：优先 `/` 命令，其次 `#` 标签；都不命中返回 `null`。
  EditorTrigger? detect(String text, TextSelection selection) {
    return detectSlashTrigger(text, selection) ??
        detectTagTrigger(text, selection);
  }

  bool _isValidSelection(String text, TextSelection selection) {
    if (!selection.isValid || !selection.isCollapsed) {
      return false;
    }
    return selection.start >= 0 && selection.start <= text.length;
  }

  /// 查询区间是否仍处于「未闭合」状态：
  /// * 区间内不允许出现空白；
  /// * 区间内不允许出现终止标点；
  /// * [allowEmpty] 为 false 时不允许空查询。
  bool _isOpenQuery(String query, {required bool allowEmpty}) {
    if (query.isEmpty) {
      return allowEmpty;
    }
    for (final codeUnit in query.codeUnits) {
      if (_isWhitespace(codeUnit) || _isTerminatingPunctuation(codeUnit)) {
        return false;
      }
    }
    return true;
  }
}
