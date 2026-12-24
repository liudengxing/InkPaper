/// WP-07 标签候选项模糊匹配与排序（纯 Dart 核心，可单测）。
///
/// 对外接口：
/// - [TagSuggestion]：单个候选项 —— 完整多级路径、末级标签名、层级深度、
///   命中字符下标（指向 [TagSuggestion.fullPath]，供浮层高亮）、匹配打分。
/// - [suggestTags]：从主控注入的标签路径列表里按查询词产出排序后的候选项。
///
/// 匹配策略（大小写不敏感）：前缀包含 > 任意位置包含 > 字符子序列；
/// 末级标签名命中再加成分；同分时按层级浅、路径字典序稳定排序。
library;

import 'dart:math' as math;

import 'package:flutter/foundation.dart';

/// 单个标签补全候选项。
@immutable
class TagSuggestion {
  const TagSuggestion({
    required this.fullPath,
    required this.label,
    required this.depth,
    required this.matchedIndexes,
    required this.score,
  });

  /// 完整多级路径（如 `工作/项目A`）。
  final String fullPath;

  /// 末级标签名（路径最后一段）。
  final String label;

  /// 层级深度：顶层为 0，`父/子` 为 1。
  final int depth;

  /// 命中字符在 [fullPath] 中的下标；未命中（空查询）时为空列表。
  final List<int> matchedIndexes;

  /// 匹配打分，越大越靠前。
  final int score;
}

/// 按查询词过滤并排序标签候选项；[limit] 限制返回条数。
List<TagSuggestion> suggestTags(
  List<String> candidates,
  String query, {
  int limit = 8,
}) {
  final normalized = <String>[];
  final seen = <String>{};
  for (final raw in candidates) {
    var path = raw.trim();
    if (path.startsWith('#')) {
      path = path.substring(1).trim();
    }
    if (path.isEmpty || !seen.add(path)) {
      continue;
    }
    normalized.add(path);
  }

  final q = query.trim().toLowerCase();
  if (q.isEmpty) {
    normalized.sort();
    return normalized
        .map(
          (path) => _toSuggestion(
            path,
            matchedIndexes: const <int>[],
            score: 0,
          ),
        )
        .take(limit)
        .toList();
  }

  final scored = <TagSuggestion>[];
  for (final path in normalized) {
    final lower = path.toLowerCase();
    final match = _match(q, lower);
    if (match == null) {
      continue;
    }
    final suggestion = _toSuggestion(
      path,
      matchedIndexes: match.indexes,
      score: match.score + _labelBonus(q, path),
    );
    scored.add(suggestion);
  }

  scored.sort((a, b) {
    final byScore = b.score.compareTo(a.score);
    if (byScore != 0) {
      return byScore;
    }
    final byDepth = a.depth.compareTo(b.depth);
    if (byDepth != 0) {
      return byDepth;
    }
    return a.fullPath.compareTo(b.fullPath);
  });

  return scored.take(limit).toList();
}

class _TagMatch {
  const _TagMatch({required this.score, required this.indexes});

  final int score;
  final List<int> indexes;
}

_TagMatch? _match(String q, String lower) {
  if (lower.startsWith(q)) {
    return _TagMatch(score: 100, indexes: _range(0, q.length));
  }
  final idx = lower.indexOf(q);
  if (idx >= 0) {
    return _TagMatch(score: 80, indexes: _range(idx, idx + q.length));
  }
  final subsequence = _subsequence(q, lower);
  if (subsequence.isNotEmpty) {
    return _TagMatch(score: 50, indexes: subsequence);
  }
  return null;
}

int _labelBonus(String q, String path) {
  final segments = path.split('/');
  final label = segments.last.toLowerCase();
  if (label == q) {
    return 10;
  }
  if (label.startsWith(q)) {
    return 5;
  }
  return 0;
}

List<int> _range(int start, int end) =>
    List<int>.generate(end - start, (i) => start + i);

/// 贪心子序列匹配：返回查询字符在目标串中的下标；不匹配返回空列表。
List<int> _subsequence(String q, String lower) {
  final indexes = <int>[];
  var cursor = 0;
  for (var i = 0; i < q.length; i++) {
    final found = lower.indexOf(q[i], cursor);
    if (found < 0) {
      return const <int>[];
    }
    indexes.add(found);
    cursor = found + 1;
  }
  return indexes;
}

TagSuggestion _toSuggestion(
  String path, {
  required List<int> matchedIndexes,
  required int score,
}) {
  final segments = path.split('/');
  return TagSuggestion(
    fullPath: path,
    label: segments.last,
    depth: math.max(0, segments.length - 1),
    matchedIndexes: List<int>.unmodifiable(matchedIndexes),
    score: score,
  );
}
