import 'dart:math';
import 'dart:typed_data';

import 'package:inkpaper/models/cognitive_map_models.dart';
import 'package:inkpaper/utils/tag_utils.dart';
import 'package:inkpaper/utils/text_analysis_utils.dart';

typedef CognitiveMapWordBoundaries = Uint8List Function(String text);

/// 正文相似度的算法。默认 TF-IDF 余弦；[bm25] 只保留给对照测量用。
enum CognitiveMapScoring { tfidf, bm25 }

/// 建图参数。默认值由合成中文样本与匿名样本校准，见
/// `docs/架构/测量记录/认知地图算法测量.md`。
class CognitiveMapTuning {
  const CognitiveMapTuning({
    this.scoring = CognitiveMapScoring.tfidf,
    this.neighborCount = 10,
    this.minSimilarity = 0.30,
    this.recallTerms = 32,
    this.minThemeSize = 3,
    this.maxThemes = 24,
    this.louvainResolution = 1,
  });

  final CognitiveMapScoring scoring;

  /// 每篇笔记保留的近邻数（设计文档的 8–12 区间取中值）。
  final int neighborCount;

  /// 双向入选时的最低相似度门槛。低于它的关系不进图，笔记留在未归组。
  ///
  /// 0.30 由合成样本校准：同一主题的两两余弦落在 0.31–0.62，跨主题最高
  /// 0.28，取两者之间留出余量。
  final double minSimilarity;

  /// 倒排召回时用每篇笔记 idf 最高的多少个词项。用来限制候选规模。
  final int recallTerms;

  /// 少于这么多成员的社区不成主题，成员回到未归组。
  final int minThemeSize;

  /// 主题数上限。超出的最小社区并入未归组，避免地图上碎块过多。
  final int maxThemes;

  /// Louvain 的分辨率。1 是标准模块度；调大社区更碎。
  final double louvainResolution;

  CognitiveMapTuning copyWith({
    CognitiveMapScoring? scoring,
    int? neighborCount,
    double? minSimilarity,
    int? recallTerms,
    int? minThemeSize,
    int? maxThemes,
    double? louvainResolution,
  }) {
    return CognitiveMapTuning(
      scoring: scoring ?? this.scoring,
      neighborCount: neighborCount ?? this.neighborCount,
      minSimilarity: minSimilarity ?? this.minSimilarity,
      recallTerms: recallTerms ?? this.recallTerms,
      minThemeSize: minThemeSize ?? this.minThemeSize,
      maxThemes: maxThemes ?? this.maxThemes,
      louvainResolution: louvainResolution ?? this.louvainResolution,
    );
  }
}

/// 建图入口。
///
/// 纯函数：同样的输入（含 [previous]）必然得到同样的输出。不读库、不碰文件、
/// 不依赖时钟与随机数，可以直接跑在后台 isolate 里。
CognitiveMapData buildCognitiveMap(
  List<CognitiveMapNote> notes, {
  CognitiveMapData? previous,
  CognitiveMapWordBoundaries? wordBoundaries,
}) =>
    buildCognitiveMapWith(
      notes,
      previous: previous,
      wordBoundaries: wordBoundaries,
    );

/// 带参数的建图入口。默认参数等价于 [buildCognitiveMap]。
CognitiveMapData buildCognitiveMapWith(
  List<CognitiveMapNote> notes, {
  CognitiveMapData? previous,
  CognitiveMapTuning tuning = const CognitiveMapTuning(),
  CognitiveMapWordBoundaries? wordBoundaries,
}) {
  final docs = _prepareDocs(notes);
  if (docs.isEmpty) {
    return CognitiveMapData(points: const [], themes: const []);
  }

  final postings = _buildPostings(docs);
  final documentFrequency = <String, int>{
    for (final entry in postings.entries) entry.key: entry.value.length,
  };
  final total = docs.length;
  final idf = <String, double>{
    for (final entry in documentFrequency.entries)
      entry.key: log(1 + (total - entry.value + 0.5) / (entry.value + 0.5)),
  };
  final averageLength =
      docs.fold<int>(0, (sum, doc) => sum + doc.length) / max(1, total);

  final neighbors = _rankNeighbors(
    docs: docs,
    postings: postings,
    idf: idf,
    averageLength: averageLength,
    tuning: tuning,
  );
  final edges = _mutualEdges(docs, neighbors, tuning.minSimilarity);
  final communities = _louvain(docs, edges, tuning.louvainResolution);

  final themes = _selectThemes(
    docs: docs,
    communities: communities,
    edges: edges,
    neighbors: neighbors,
    documentFrequency: documentFrequency,
    tuning: tuning,
    wordBoundaries: wordBoundaries,
  );

  return _layout(
    docs: docs,
    themes: themes,
    previous: previous,
  );
}

// ===== 语料准备 =====

class _Doc {
  _Doc({
    required this.id,
    required this.text,
    required this.clauses,
    required this.monthKey,
    required this.tags,
    required this.termCounts,
    required this.vector,
    required this.length,
  });

  final String id;

  /// 清洗后的正文（保留大小写，用于切短语）。
  final String text;

  /// 按标点切好的句段，主题名从里面取完整片段。
  final List<String> clauses;

  final String? monthKey;
  final List<String> tags;
  final Map<String, int> termCounts;

  /// 归一化的 TF-IDF 稀疏向量。
  final Map<String, double> vector;

  /// 词项总数，BM25 的长度归一化用。
  final int length;
}

List<_Doc> _prepareDocs(List<CognitiveMapNote> notes) {
  final seen = <String>{};
  final docs = <_Doc>[];

  for (final note in notes) {
    if (!seen.add(note.id)) {
      continue;
    }
    final text = _cleanContent(note.content);
    if (text.isEmpty) {
      // 只有图片、视频、链接的笔记不参与建图，也不占地图上的点。
      continue;
    }
    // 共享分词器只带一份很小的停用词表，短文本里剩下的多半是「这件事」
    // 「有点」这类虚义 n-gram，会把两篇无关笔记的余弦抬到 0.3 以上。
    // 这里再滤一层，不动共享分词器以免影响别的功能。
    final terms = TextAnalysisUtils.extractTerms(
      text,
    ).where((term) => !_genericTerms.contains(term)).toList(growable: false);
    if (terms.isEmpty) {
      continue;
    }
    final counts = <String, int>{};
    for (final term in terms) {
      counts.update(term, (count) => count + 1, ifAbsent: () => 1);
    }
    docs.add(
      _Doc(
        id: note.id,
        text: text,
        clauses: _splitClauses(text),
        monthKey: note.monthKey,
        tags: List<String>.unmodifiable(note.tags),
        termCounts: counts,
        vector: const <String, double>{},
        length: terms.length,
      ),
    );
  }

  if (docs.isEmpty) {
    return const [];
  }

  // TF-IDF 需要先知道 df，所以向量在文档收集完之后补算。
  final df = <String, int>{};
  for (final doc in docs) {
    for (final term in doc.termCounts.keys) {
      df.update(term, (count) => count + 1, ifAbsent: () => 1);
    }
  }
  final total = docs.length;
  final idf = <String, double>{
    for (final entry in df.entries)
      entry.key: log(1 + (total - entry.value + 0.5) / (entry.value + 0.5)),
  };

  // 只出现一次的词项（hapax）在短文本里占比极高，全部留下会把余弦压到
  // 0.01–0.03 量级，同一主题与跨主题几乎分不开。语料够大时直接丢掉它们。
  final dropHapax = total >= _minCorpusForHapaxFilter;
  final filtered = <_Doc>[];
  for (final doc in docs) {
    final vector = _normalizeVector(
      doc.termCounts,
      idf,
      documentFrequency: df,
      minDocumentFrequency: dropHapax ? _hapaxDocumentFrequency : 1,
    );
    filtered.add(
      _Doc(
        id: doc.id,
        text: doc.text,
        clauses: doc.clauses,
        monthKey: doc.monthKey,
        tags: doc.tags,
        termCounts: doc.termCounts,
        // 过滤后一个词都不剩的笔记退回未过滤向量，否则它和谁都不相似，
        // 会凭空变成孤立点。
        vector: vector.isEmpty ? _normalizeVector(doc.termCounts, idf) : vector,
        length: doc.length,
      ),
    );
  }
  return filtered;
}

/// 把正文里不参与比较的部分去掉，只留可读文字。
///
/// 图片、视频、链接目标、裸 URL、HTML 标签、内部引用 ID 全部剔除；
/// Markdown 链接保留标题文字。
String _cleanContent(String content) {
  var text = content;
  text = text.replaceAllMapped(_markdownImage, (_) => ' ');
  text = text.replaceAllMapped(_markdownLink, (match) => match.group(1) ?? ' ');
  text = text.replaceAll(_internalLink, ' ');
  text = text.replaceAll(_bareUrl, ' ');
  text = text.replaceAll(_htmlTag, ' ');
  // 标签要在标题标记之前剥：`#工作/项目方案` 独占一行时，标题正则只吃掉了
  // 开头的 `#`，剩下的 `工作/项目方案` 会被当成正文。
  text = _stripTags(text);
  text = text.replaceAll(_headingMarker, ' ');
  // Newlines are phrase boundaries for names. The tokenizer already treats
  // them as whitespace, so they do not change the similarity calculation.
  text = text.replaceAll(_inlineWhitespace, ' ').trim();
  return text;
}

/// 按项目统一的标签语法整段剥掉标签，包括 `#工作/项目方案` 这种多级路径。
///
/// 正则与编辑器、标签筛选共用 [tagMatchesOutsideUrls]，不在这里另立一份规则；
/// 否则 `#工作/项目方案` 只会被去掉前半段，剩下的路径会被当成正文参与建图。
String _stripTags(String text) {
  if (!text.contains('#')) {
    return text;
  }
  final matches = tagMatchesOutsideUrls(text).toList(growable: false);
  if (matches.isEmpty) {
    return text;
  }
  final buffer = StringBuffer();
  var cursor = 0;
  for (final match in matches) {
    buffer
      ..write(text.substring(cursor, match.start))
      ..write(' ');
    cursor = match.end;
  }
  buffer.write(text.substring(cursor));
  return buffer.toString();
}

List<String> _splitClauses(String text) {
  final clauses = <String>[];
  for (final raw in text.split(_clauseBoundary)) {
    final clause = raw.replaceAll(_displayMarkdown, '').trim();
    if (clause.length >= 2 && clause.length <= _maxTitleLength) {
      clauses.add(clause);
    }
  }
  return clauses;
}

Map<String, double> _normalizeVector(
  Map<String, int> counts,
  Map<String, double> idf, {
  Map<String, int> documentFrequency = const <String, int>{},
  int minDocumentFrequency = 1,
}) {
  final raw = <String, double>{};
  var squared = 0.0;
  for (final entry in counts.entries) {
    if (minDocumentFrequency > 1 &&
        (documentFrequency[entry.key] ?? 1) < minDocumentFrequency) {
      continue;
    }
    final weight = (1 + log(entry.value)) * (idf[entry.key] ?? 1);
    if (weight <= 0) {
      continue;
    }
    raw[entry.key] = weight;
    squared += weight * weight;
  }
  if (raw.isEmpty || squared <= 0) {
    return const <String, double>{};
  }
  final norm = sqrt(squared);
  return <String, double>{
    for (final entry in raw.entries) entry.key: entry.value / norm,
  };
}

// ===== 候选召回与打分 =====

Map<String, List<int>> _buildPostings(List<_Doc> docs) {
  final postings = <String, List<int>>{};
  for (var i = 0; i < docs.length; i++) {
    for (final term in docs[i].vector.keys) {
      (postings[term] ??= <int>[]).add(i);
    }
  }
  return postings;
}

/// 每篇笔记的近邻表：文档下标 → (近邻下标 → 相似度)。
List<Map<int, double>> _rankNeighbors({
  required List<_Doc> docs,
  required Map<String, List<int>> postings,
  required Map<String, double> idf,
  required double averageLength,
  required CognitiveMapTuning tuning,
}) {
  final result = <Map<int, double>>[];
  final wanted = tuning.neighborCount;
  final recall = max(4, tuning.recallTerms);

  for (var i = 0; i < docs.length; i++) {
    final doc = docs[i];
    final candidates = <int, double>{};

    // 用 idf 最高的词项走倒排表召回，避免逐对比较全库。
    final anchors = doc.vector.keys.toList()
      ..sort((left, right) {
        final byIdf = (idf[right] ?? 0).compareTo(idf[left] ?? 0);
        return byIdf != 0 ? byIdf : left.compareTo(right);
      });
    for (final term in anchors.take(recall)) {
      final posting = postings[term];
      if (posting == null || posting.length > docs.length * 0.8) {
        // 出现在八成以上笔记里的词项几乎不区分，跳过。
        continue;
      }
      final weight = doc.vector[term] ?? 0;
      for (final other in posting) {
        if (other == i) {
          continue;
        }
        candidates.update(
          other,
          (score) => score + weight,
          ifAbsent: () => weight,
        );
      }
    }

    final shortlist = candidates.entries.toList()
      ..sort((left, right) {
        final byScore = right.value.compareTo(left.value);
        return byScore != 0 ? byScore : left.key.compareTo(right.key);
      });

    final scored = <int, double>{};
    for (final entry in shortlist.take(max(wanted * 4, wanted + 8))) {
      final similarity = tuning.scoring == CognitiveMapScoring.bm25
          ? _bm25Similarity(docs[i], docs[entry.key], idf, averageLength)
          : _cosine(doc.vector, docs[entry.key].vector);
      if (similarity > 0) {
        scored[entry.key] = similarity;
      }
    }

    final ranked = scored.entries.toList()
      ..sort((left, right) {
        final byScore = right.value.compareTo(left.value);
        return byScore != 0 ? byScore : left.key.compareTo(right.key);
      });
    result.add(<int, double>{
      for (final entry in ranked.take(wanted)) entry.key: entry.value,
    });
  }
  return result;
}

double _cosine(Map<String, double> left, Map<String, double> right) {
  if (left.isEmpty || right.isEmpty) {
    return 0;
  }
  final small = left.length <= right.length ? left : right;
  final large = identical(small, left) ? right : left;
  var dot = 0.0;
  for (final entry in small.entries) {
    final other = large[entry.key];
    if (other != null) {
      dot += entry.value * other;
    }
  }
  return dot;
}

double _bm25Similarity(
  _Doc left,
  _Doc right,
  Map<String, double> idf,
  double averageLength,
) {
  final forward = _bm25Score(left, right, idf, averageLength);
  final backward = _bm25Score(right, left, idf, averageLength);
  final selfLeft = _bm25Score(left, left, idf, averageLength);
  final selfRight = _bm25Score(right, right, idf, averageLength);
  final ceiling = selfLeft + selfRight;
  if (ceiling <= 0) {
    return 0;
  }
  // BM25 分数没有上界，用「与自身匹配分数之和」的比值拉回 0–1，
  // 才能和余弦相似度放在同一套门槛上比较。
  return ((forward + backward) / ceiling).clamp(0.0, 1.0);
}

double _bm25Score(
  _Doc query,
  _Doc doc,
  Map<String, double> idf,
  double averageLength,
) {
  const k1 = 1.5;
  const b = 0.75;
  final norm = 1 - b + b * (doc.length / max(1.0, averageLength));
  var score = 0.0;
  for (final term in query.termCounts.keys) {
    final frequency = doc.termCounts[term];
    if (frequency == null) {
      continue;
    }
    score +=
        (idf[term] ?? 0) * (frequency * (k1 + 1)) / (frequency + k1 * norm);
  }
  return score;
}

/// 双向近邻才算一条边，并且要过相似度门槛。
Map<int, Map<int, double>> _mutualEdges(
  List<_Doc> docs,
  List<Map<int, double>> neighbors,
  double minSimilarity,
) {
  final edges = <int, Map<int, double>>{};
  for (var i = 0; i < docs.length; i++) {
    for (final entry in neighbors[i].entries) {
      final j = entry.key;
      final back = neighbors[j][i];
      if (back == null) {
        continue;
      }
      if (entry.value < minSimilarity || back < minSimilarity) {
        continue;
      }
      final weight = (entry.value + back) / 2;
      (edges[i] ??= <int, double>{})[j] = weight;
      (edges[j] ??= <int, double>{})[i] = weight;
    }
  }
  return edges;
}

// ===== 社群发现 =====

/// Louvain：先做节点移动，再把社区聚合成超级节点重复移动，直到模块度不再提升。
///
/// 遍历顺序固定为下标升序、平局取社区编号小的，因此同样的输入必然得到同样的
/// 划分 —— 这是「重复运行结果一致」的前提。
List<int> _louvain(
  List<_Doc> docs,
  Map<int, Map<int, double>> edges,
  double resolution,
) {
  final count = docs.length;
  var membership = List<int>.generate(count, (index) => index);
  if (edges.isEmpty || count < 2) {
    return membership;
  }

  // 逐层聚合：每层把当前社区的成员并成超级节点，边权相加。
  var graph = edges;
  var nodeCount = count;
  var level = 0;

  while (level < _maxLouvainLevels) {
    final moved = _localMoving(graph, nodeCount, resolution);

    // 社区编号先压实，压实的编号同时是下一层超级节点的编号。
    final mapping = <int, int>{};
    final compacted = <int>[];
    for (final community in moved) {
      compacted.add(mapping.putIfAbsent(community, () => mapping.length));
    }
    if (mapping.length == nodeCount) {
      // 没有节点挪窝，再聚合也不会有变化。
      break;
    }

    // 把这一层的划分映射回原始笔记：membership[i] 是笔记 i 当前所在的
    // 超级节点，压实后的编号就是它在下一层图里的节点号。
    membership = <int>[for (final node in membership) compacted[node]];

    graph = _aggregate(graph, compacted);
    nodeCount = mapping.length;
    level++;
  }

  return _remap(membership);
}

/// 单层节点移动。返回「节点 → 社区」的划分（社区编号不压实）。
List<int> _localMoving(
  Map<int, Map<int, double>> edges,
  int nodeCount,
  double resolution,
) {
  final membership = List<int>.generate(nodeCount, (index) => index);
  if (nodeCount == 0) {
    return membership;
  }

  // 每个节点的加权度与总边权（每条边算两次）。
  final degree = List<double>.filled(nodeCount, 0);
  var totalWeight = 0.0;
  for (var node = 0; node < nodeCount; node++) {
    var sum = 0.0;
    for (final weight in (edges[node] ?? const <int, double>{}).values) {
      sum += weight;
    }
    degree[node] = sum;
    totalWeight += sum;
  }
  if (totalWeight <= 0) {
    return membership;
  }

  // 社区 → 总度。
  final communityDegree = <int, double>{
    for (var node = 0; node < nodeCount; node++) node: degree[node],
  };

  var improved = true;
  var rounds = 0;
  while (improved && rounds < _maxMovingRounds) {
    improved = false;
    rounds++;

    for (var node = 0; node < nodeCount; node++) {
      final current = membership[node];
      final nodeEdges = edges[node] ?? const <int, double>{};
      if (nodeEdges.isEmpty) {
        continue;
      }

      // 节点连到每个邻居社区的权重和。
      final weights = <int, double>{};
      for (final entry in nodeEdges.entries) {
        final community = membership[entry.key];
        weights.update(
          community,
          (weight) => weight + entry.value,
          ifAbsent: () => entry.value,
        );
      }

      final ownWeight = weights[current] ?? 0;
      communityDegree[current] = (communityDegree[current] ?? 0) - degree[node];

      var bestCommunity = current;
      var bestGain = ownWeight -
          resolution *
              degree[node] *
              (communityDegree[current] ?? 0) /
              totalWeight;

      // 社区按编号升序遍历，平局时保留先遇到的（编号小的），保证确定性。
      final candidates = weights.keys.toList()..sort();
      for (final community in candidates) {
        if (community == current) {
          continue;
        }
        final gain = weights[community]! -
            resolution *
                degree[node] *
                (communityDegree[community] ?? 0) /
                totalWeight;
        if (gain > bestGain + _modularityEpsilon) {
          bestGain = gain;
          bestCommunity = community;
        }
      }

      communityDegree[bestCommunity] =
          (communityDegree[bestCommunity] ?? 0) + degree[node];
      if (bestCommunity != current) {
        membership[node] = bestCommunity;
        improved = true;
      }
    }
  }

  return membership;
}

/// 把图按划分聚合成超级节点图。
Map<int, Map<int, double>> _aggregate(
  Map<int, Map<int, double>> edges,
  List<int> membership,
) {
  final aggregated = <int, Map<int, double>>{};
  for (final entry in edges.entries) {
    final from = membership[entry.key];
    for (final inner in entry.value.entries) {
      final to = membership[inner.key];
      if (from == to) {
        // 社区内部的边在聚合层不再参与模块度，但度数已经在 _localMoving
        // 里算过了，这里丢掉即可。
        continue;
      }
      final row = aggregated[from] ??= <int, double>{};
      row.update(
        to,
        (weight) => weight + inner.value,
        ifAbsent: () => inner.value,
      );
    }
  }
  return aggregated;
}

List<int> _remap(List<int> membership) {
  final mapping = <int, int>{};
  final result = <int>[];
  for (final community in membership) {
    final mapped = mapping.putIfAbsent(community, () => mapping.length);
    result.add(mapped);
  }
  return result;
}

// ===== 主题选择与命名 =====

class _Theme {
  _Theme({
    required this.members,
    required this.title,
    required this.keywords,
    required this.representatives,
  });

  final List<int> members;
  final String title;
  final List<String> keywords;
  final List<int> representatives;
}

List<_Theme> _selectThemes({
  required List<_Doc> docs,
  required List<int> communities,
  required Map<int, Map<int, double>> edges,
  required List<Map<int, double>> neighbors,
  required Map<String, int> documentFrequency,
  required CognitiveMapTuning tuning,
  required CognitiveMapWordBoundaries? wordBoundaries,
}) {
  final grouped = <int, List<int>>{};
  for (var i = 0; i < communities.length; i++) {
    (grouped[communities[i]] ??= <int>[]).add(i);
  }

  final candidates = grouped.values
      .where((members) => members.length >= tuning.minThemeSize)
      .toList(growable: false);

  final kept = candidates.toList()
    ..sort((left, right) {
      final bySize = right.length.compareTo(left.length);
      if (bySize != 0) {
        return bySize;
      }
      return left.first.compareTo(right.first);
    });

  final limited = kept.take(tuning.maxThemes).toList(growable: false);

  return [
    for (final members in limited)
      _buildTheme(
        docs: docs,
        members: members,
        edges: edges,
        neighbors: neighbors,
        documentFrequency: documentFrequency,
        wordBoundaries: wordBoundaries,
      ),
  ];
}

_Theme _buildTheme({
  required List<_Doc> docs,
  required List<int> members,
  required Map<int, Map<int, double>> edges,
  required List<Map<int, double>> neighbors,
  required Map<String, int> documentFrequency,
  required CognitiveMapWordBoundaries? wordBoundaries,
}) {
  final memberSet = members.toSet();
  final inTheme = <String, int>{};
  for (final index in members) {
    for (final term in docs[index].termCounts.keys) {
      inTheme.update(term, (count) => count + 1, ifAbsent: () => 1);
    }
  }

  final keywords = inTheme.entries.toList()
    ..sort((left, right) {
      final leftScore = _keywordScore(left, documentFrequency);
      final rightScore = _keywordScore(right, documentFrequency);
      final byScore = rightScore.compareTo(leftScore);
      if (byScore != 0) {
        return byScore;
      }
      return left.key.compareTo(right.key);
    });

  final memberDocs = [for (final index in members) docs[index]];
  final displayPhrases = _themeDisplayPhrases(
    memberDocs,
    [for (final entry in keywords.take(_titleAnchorLimit)) entry.key],
    wordBoundaries,
  );

  final representatives = _representatives(
    members: members,
    memberSet: memberSet,
    edges: edges,
    neighbors: neighbors,
    docs: docs,
  );

  return _Theme(
    members: members,
    title: displayPhrases.firstOrNull ?? _unnamedTheme,
    keywords: List<String>.unmodifiable(displayPhrases),
    representatives: representatives,
  );
}

double _keywordScore(
  MapEntry<String, int> entry,
  Map<String, int> documentFrequency,
) {
  final inTheme = entry.value;
  final global = max(1, documentFrequency[entry.key] ?? 1);
  // 组内常见、全库不常见才算有区分度；长度给一点加权，偏好更具体的词。
  return inTheme *
      (1 + log(1 + inTheme / global)) *
      (1 + entry.key.length * 0.15);
}

/// Similarity terms are anchors. Display names come from source text with
/// evidence across distinct notes, never directly from Chinese n-grams.
List<String> _themeDisplayPhrases(
  List<_Doc> docs,
  List<String> anchors,
  CognitiveMapWordBoundaries? wordBoundaries,
) {
  final exact = <String, int>{};
  for (final doc in docs) {
    final matching = {
      for (final clause in doc.clauses)
        if (anchors.any(clause.toLowerCase().contains)) clause,
    };
    for (final clause in matching) {
      exact.update(clause, (count) => count + 1, ifAbsent: () => 1);
    }
  }
  final complete = exact.entries.where((entry) => entry.value >= 2).toList()
    ..sort((a, b) {
      final byCover = b.value.compareTo(a.value);
      return byCover == 0 ? a.key.length.compareTo(b.key.length) : byCover;
    });

  final results = <String>[];
  final boundariesByDoc = <int, Uint8List>{};
  void add(String candidate) {
    final key = candidate.toLowerCase();
    if (!results.any((text) {
      final other = text.toLowerCase();
      return other.contains(key) || key.contains(other);
    })) {
      results.add(candidate);
    }
  }

  for (final entry in complete.take(_keywordLimit)) {
    add(entry.key);
  }
  for (final anchor in anchors) {
    if (results.length >= _keywordLimit) {
      break;
    }
    if (results.any((phrase) => phrase.toLowerCase().contains(anchor))) {
      continue;
    }
    if (_hanOnly.hasMatch(anchor)) {
      final shared = wordBoundaries == null
          ? null
          : _expandChineseAnchor(
              docs,
              anchor,
              (index) => boundariesByDoc.putIfAbsent(
                index,
                () => wordBoundaries(docs[index].text),
              ),
            );
      if (shared != null) {
        add(shared);
      }
    } else if (_latinKeyword.hasMatch(anchor)) {
      final token = RegExp(
        '(?<![A-Za-z0-9._+#-])${RegExp.escape(anchor)}(?![A-Za-z0-9_+#-]|\\.[A-Za-z0-9])',
        caseSensitive: false,
      );
      var count = 0;
      String? spelling;
      for (final doc in docs) {
        if (token.firstMatch(doc.text)?.group(0) case final String match) {
          spelling ??= match;
          if (++count >= 2 && spelling.length <= _maxTitleLength) {
            add(spelling);
            break;
          }
        }
      }
    }
  }
  return results;
}

String? _expandChineseAnchor(
  List<_Doc> docs,
  String anchor,
  Uint8List Function(int doc) boundariesFor,
) {
  final occurrences = <({int doc, int start, int end})>[];
  final covered = <int>{};
  for (var i = 0; i < docs.length; i++) {
    final source = docs[i].text;
    for (var start = source.indexOf(anchor);
        start >= 0;
        start = source.indexOf(anchor, start + 1)) {
      occurrences.add((doc: i, start: start, end: start + anchor.length));
      covered.add(i);
    }
  }
  if (covered.length < 2) {
    return null;
  }

  String? hanAt(int doc, int index) {
    final text = docs[doc].text;
    if (index < 0 || index >= text.length) {
      return null;
    }
    final unit = text.codeUnitAt(index);
    return unit >= 0x4e00 && unit <= 0x9fff ? text[index] : null;
  }

  var matches = occurrences;
  var phrase = anchor;
  for (final prepend in [true, false]) {
    while (true) {
      final extensions = <String, Set<int>>{};
      for (final match in matches) {
        final index = prepend ? match.start - 1 : match.end;
        final next = hanAt(match.doc, index);
        if (next != null) {
          (extensions[next] ??= {}).add(match.doc);
        }
      }
      final char = extensions.entries
          .where((entry) => entry.value.length == covered.length)
          .map((entry) => entry.key)
          .firstOrNull;
      if (char == null) {
        break;
      }
      if (phrase.length == _maxTitleLength) {
        return null;
      }
      phrase = prepend ? '$char$phrase' : '$phrase$char';
      matches = [
        for (final match in matches)
          if (hanAt(match.doc, prepend ? match.start - 1 : match.end) == char)
            (
              doc: match.doc,
              start: prepend ? match.start - 1 : match.start,
              end: prepend ? match.end : match.end + 1,
            ),
      ];
    }
  }
  // Keep the longest shared span whose endpoints align with dictionary
  // boundaries in the matching source text.
  final aligned = <int>[
    for (var offset = 0; offset <= phrase.length; offset++)
      if (matches.every(
        (match) => boundariesFor(match.doc)[match.start + offset] == 1,
      ))
        offset,
  ];
  if (aligned.length < 2 || aligned.last - aligned.first < 2) {
    return null;
  }
  return phrase.substring(aligned.first, aligned.last);
}

/// 代表笔记：组内联系强，并且尽量覆盖不同内容。
List<int> _representatives({
  required List<int> members,
  required Set<int> memberSet,
  required Map<int, Map<int, double>> edges,
  required List<Map<int, double>> neighbors,
  required List<_Doc> docs,
}) {
  double strength(int index) {
    var total = 0.0;
    for (final entry in (edges[index] ?? const <int, double>{}).entries) {
      if (memberSet.contains(entry.key)) {
        total += entry.value;
      }
    }
    return total;
  }

  final ranked = members.toList()
    ..sort((left, right) {
      final byStrength = strength(right).compareTo(strength(left));
      if (byStrength != 0) {
        return byStrength;
      }
      return docs[left].id.compareTo(docs[right].id);
    });

  final picked = <int>[];
  for (final index in ranked) {
    if (picked.length >= _representativeLimit) {
      break;
    }
    // 和已选代表太像就跳过，让代表覆盖不同内容。
    final tooSimilar = picked.any(
      (other) => (neighbors[index][other] ?? 0) >= _representativeOverlap,
    );
    if (tooSimilar) {
      continue;
    }
    picked.add(index);
  }
  if (picked.isEmpty && ranked.isNotEmpty) {
    picked.add(ranked.first);
  }
  return picked;
}

// ===== 布局 =====

CognitiveMapData _layout({
  required List<_Doc> docs,
  required List<_Theme> themes,
  required CognitiveMapData? previous,
}) {
  final ordered = themes.toList()
    ..sort((left, right) {
      final bySize = right.members.length.compareTo(left.members.length);
      if (bySize != 0) {
        return bySize;
      }
      return docs[left.members.first]
          .id
          .compareTo(docs[right.members.first].id);
    });

  // 重建时按成员重叠匹配旧主题，复用旧中心；新主题再重新选位置。
  //
  // 旧主题的完整成员只能从点坐标还原：`CognitiveMapTheme.representativeNoteIds`
  // 只存两三篇代表笔记，拿它和完整成员算 Jaccard，成员一个没变的主题也会被
  // 判成新主题，中心跟着重算、所有点重排。
  final previousMembers = <String, Set<String>>{};
  for (final point in previous?.points ?? const <CognitiveMapPoint>[]) {
    final themeId = point.themeId;
    if (themeId == null) {
      continue;
    }
    previousMembers.putIfAbsent(themeId, () => <String>{}).add(point.noteId);
  }
  final previousThemes = previous?.themes ?? const <CognitiveMapTheme>[];
  final matched = <int, CognitiveMapTheme>{};
  final used = <String>{};
  for (var i = 0; i < ordered.length; i++) {
    final current = ordered[i].members.map((index) => docs[index].id).toSet();
    CognitiveMapTheme? best;
    var bestOverlap = 0.0;
    for (final theme in previousThemes) {
      if (used.contains(theme.id)) {
        continue;
      }
      final old =
          previousMembers[theme.id] ?? theme.representativeNoteIds.toSet();
      final union = current.union(old).length;
      if (union == 0) {
        continue;
      }
      final overlap = current.intersection(old).length / union;
      if (overlap > bestOverlap) {
        bestOverlap = overlap;
        best = theme;
      }
    }
    if (best != null && bestOverlap >= _themeMatchOverlap) {
      matched[i] = best;
      used.add(best.id);
    }
  }

  final themePoints = <String, ({double x, double y})>{};
  final themeIds = <int, String>{};
  final themeCount = ordered.length;

  // ID 分两轮发：先让匹配上旧主题的格子占住旧 ID，再给新主题发新 ID。
  //
  // 新 ID 用「首成员 id + 序号」拼，和上一张地图是同一套规则。珊瑚主题当年
  // 就叫 `theme_a_0`；重建时 a 被改成烘焙内容、烘焙又恰好以 a 为首成员，照旧
  // 写法会再拼出一个 `theme_a_0`，与沿用下来的珊瑚 ID 撞上——两个主题共用一个
  // ID，中心互相覆盖，两组笔记也被并进同一组。所以新 ID 必须避开上一张地图的
  // 全部主题 ID 和本轮已经发出去的 ID。
  final takenIds = <String>{
    for (final theme in previousThemes) theme.id,
    ...previousMembers.keys,
  };
  for (var i = 0; i < themeCount; i++) {
    final reuse = matched[i];
    if (reuse == null) {
      continue;
    }
    themeIds[i] = reuse.id;
    takenIds.add(reuse.id);
  }
  var fresh = 0;
  for (var i = 0; i < themeCount; i++) {
    if (themeIds.containsKey(i)) {
      continue;
    }
    final seed = 'theme_${docs[ordered[i].members.first].id}_';
    var candidate = '$seed$fresh';
    while (takenIds.contains(candidate)) {
      fresh++;
      candidate = '$seed$fresh';
    }
    fresh++;
    themeIds[i] = candidate;
    takenIds.add(candidate);
  }

  for (var i = 0; i < themeCount; i++) {
    final id = themeIds[i]!;
    final reuse = matched[i];
    if (reuse != null) {
      themePoints[id] = (x: reuse.x, y: reuse.y);
    } else {
      // 向日葵分布：半径随序号开方增长，角度用黄金角，位置确定且分布均匀。
      final radius = 0.12 + 0.30 * sqrt((i + 0.5) / max(1, themeCount));
      final angle = i * _goldenAngle;
      themePoints[id] = (
        x: _clamp01(0.5 + radius * cos(angle)),
        y: _clamp01(0.5 + radius * sin(angle)),
      );
    }
  }

  final previousPointsById = previous == null
      ? const <String, CognitiveMapPoint>{}
      : <String, CognitiveMapPoint>{
          for (final point in previous.points) point.noteId: point,
        };
  final assigned = <String, String?>{};
  final points = <CognitiveMapPoint>[];
  final themeList = <CognitiveMapTheme>[];

  for (var i = 0; i < themeCount; i++) {
    final theme = ordered[i];
    final id = themeIds[i]!;
    final center = themePoints[id]!;
    final radius = 0.03 + 0.05 * sqrt(theme.members.length);
    final memberPoints = <String, ({double x, double y})>{};

    for (var j = 0; j < theme.members.length; j++) {
      final index = theme.members[j];
      final noteId = docs[index].id;
      final reused = previousPointsById[noteId];
      final point = reused != null && reused.themeId == id
          ? (x: reused.x, y: reused.y)
          : _sunflower(center, radius, j, theme.members.length);
      memberPoints[noteId] = point;
      assigned[noteId] = id;
      points.add(
        CognitiveMapPoint(
          noteId: noteId,
          themeId: id,
          monthKey: docs[index].monthKey,
          tags: docs[index].tags,
          x: point.x,
          y: point.y,
        ),
      );
    }

    themeList.add(
      CognitiveMapTheme(
        id: id,
        title: theme.title,
        keywords: theme.keywords,
        representativeNoteIds: List<String>.unmodifiable(
          theme.representatives.map((index) => docs[index].id),
        ),
        x: center.x,
        y: center.y,
      ),
    );
  }

  // 未归组：弱关联、孤立笔记留在外环，不强行并入任何主题。
  final ungrouped = <int>[];
  for (var i = 0; i < docs.length; i++) {
    if (!assigned.containsKey(docs[i].id)) {
      ungrouped.add(i);
    }
  }
  for (var k = 0; k < ungrouped.length; k++) {
    final index = ungrouped[k];
    final noteId = docs[index].id;
    final reused = previousPointsById[noteId];
    final point = reused != null && reused.themeId == null
        ? (x: reused.x, y: reused.y)
        : _outerRing(k, ungrouped.length);
    points.add(
      CognitiveMapPoint(
        noteId: noteId,
        monthKey: docs[index].monthKey,
        tags: docs[index].tags,
        x: point.x,
        y: point.y,
      ),
    );
  }

  // 点的顺序按笔记 id 排，避免 Map 迭代顺序影响输出。
  points.sort((left, right) => left.noteId.compareTo(right.noteId));
  themeList.sort((left, right) => left.id.compareTo(right.id));

  return CognitiveMapData(points: points, themes: themeList);
}

({double x, double y}) _sunflower(
  ({double x, double y}) center,
  double radius,
  int index,
  int total,
) {
  final step = sqrt((index + 0.5) / max(1, total));
  final angle = index * _goldenAngle;
  return (
    x: _clamp01(center.x + radius * step * cos(angle)),
    y: _clamp01(center.y + radius * step * sin(angle)),
  );
}

({double x, double y}) _outerRing(int index, int total) {
  final angle = total <= 1 ? 0.0 : (index / total) * 2 * pi + _goldenAngle;
  final radius = 0.42 + 0.04 * ((index % 3) / 3);
  return (
    x: _clamp01(0.5 + radius * cos(angle)),
    y: _clamp01(0.5 + radius * sin(angle)),
  );
}

double _clamp01(double value) {
  if (value.isNaN) {
    return 0.5;
  }
  return value.clamp(_minCoordinate, _maxCoordinate);
}

// ===== 常量 =====

const double _goldenAngle = 2.399963229728653;
const double _minCoordinate = 0.02;
const double _maxCoordinate = 0.98;

/// 虚义 n-gram：出现在任何话题里都不说明内容相近。
const Set<String> _genericTerms = <String>{
  '这件',
  '件事',
  '这件事',
  '这些',
  '那些',
  '这样',
  '那样',
  '这种',
  '那种',
  '有点',
  '一点',
  '一个',
  '一些',
  '一直',
  '一起',
  '一样',
  '一定',
  '一般',
  '时候',
  '今天',
  '昨天',
  '明天',
  '早上',
  '晚上',
  '最后',
  '之前',
  '之后',
  '起来',
  '出来',
  '下来',
  '上来',
  '过去',
  '现在',
  '开始',
  '已经',
  '还是',
  '就是',
  '不是',
  '没有',
  '什么',
  '怎么',
  '因为',
  '所以',
  '但是',
  '而且',
  '然后',
  '还有',
  '自己',
  '我们',
  '你们',
  '他们',
  '觉得',
  '感觉',
  '知道',
  '重要',
  '比较',
  '特别',
  '非常',
  '可能',
  '应该',
  '需要',
  '发现',
  '记录',
  '研究',
  '事情',
  '问题',
  '东西',
  '地方',
  '时间',
};
const int _maxLouvainLevels = 4;
const int _minCorpusForHapaxFilter = 6;
const int _hapaxDocumentFrequency = 2;
const int _maxMovingRounds = 24;
const double _modularityEpsilon = 1e-9;
const int _maxTitleLength = 16;
const int _keywordLimit = 8;
const int _titleAnchorLimit = 4;
const int _representativeLimit = 3;
const double _representativeOverlap = 0.45;
const double _themeMatchOverlap = 0.4;
const String _unnamedTheme = '未命名主题';

final RegExp _markdownImage = RegExp(r'!\[[^\]]*\]\([^)]*\)');
final RegExp _markdownLink = RegExp(r'\[([^\]]*)\]\([^)]*\)');
final RegExp _internalLink = RegExp(r'\[\[[^\]]*\]\]');
final RegExp _bareUrl = RegExp(r'https?://[^\s]+', caseSensitive: false);
final RegExp _htmlTag = RegExp('<[^>]+>');
final RegExp _headingMarker = RegExp(r'^[ \t]*#{1,6}[ \t]*', multiLine: true);
final RegExp _inlineWhitespace = RegExp(r'[^\S\r\n]+');
final RegExp _clauseBoundary = RegExp(r'[，。！？；、：,!?;\r\n]+|[.:](?=\s|$)');
final RegExp _displayMarkdown = RegExp(r'\*\*|~~|`');
final RegExp _hanOnly = RegExp(r'^[\u4e00-\u9fff]+$');
final RegExp _latinKeyword = RegExp(r'^[a-z0-9][a-z0-9_+#.-]*$');
