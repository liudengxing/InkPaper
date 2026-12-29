import 'dart:math' as math;
import 'dart:typed_data';

import 'package:dart_jieba/dart_jieba.dart' show FlatTrie, buildDag, hmmCut;

const chineseDictionaryAsset = 'assets/cognitive_map/jieba.dgz';

/// Finds dictionary word boundaries without cutting up the original text.
class ChineseWordSegmenter {
  ChineseWordSegmenter(Uint8List dictionary)
      : _trie = FlatTrie.fromBytes(dictionary);

  static final _hanRuns = RegExp(r'[\u4e00-\u9fff]+');
  static final _wordRuns = RegExp(
    r'[\u4e00-\u9fff]+|(?:(?![\u4e00-\u9fff])[\p{L}\p{M}\p{N}])+',
    unicode: true,
  );
  final FlatTrie _trie;
  late final double _logTotal = math.log(_trie.total);

  Uint8List boundaries(String text) {
    final found = Uint8List(text.length + 1);
    for (final (start, end) in _words(text, _hanRuns)) {
      found[start] = 1;
      found[end] = 1;
    }
    return found;
  }

  /// Lexical spans in the original string, in UTF-16 offsets.
  Iterable<(int, int)> words(String text) =>
      _words(text, _wordRuns, inferUnknown: true);

  Iterable<(int, int)> _words(
    String text,
    RegExp pattern, {
    bool inferUnknown = false,
  }) sync* {
    for (final match in pattern.allMatches(text)) {
      final run = match[0]!;
      final first = run.codeUnitAt(0);
      if (run.length == 1 || first < 0x4E00 || first > 0x9FFF) {
        yield (match.start, match.end);
        continue;
      }
      final graph = buildDag(run, _trie);
      final scores = Float64List(run.length + 1);
      final ends = Int32List(run.length);
      for (var start = run.length - 1; start >= 0; start--) {
        final next = graph.edgesAt(start);
        final frequencies = graph.freqsAt(start);
        var bestScore = double.negativeInfinity;
        for (var i = 0; i < next.length; i++) {
          final end = next[i];
          final score =
              math.log(math.max(1, frequencies[i])) - _logTotal + scores[end];
          if (score > bestScore || (score == bestScore && end > ends[start])) {
            bestScore = score;
            ends[start] = end;
          }
        }
        scores[start] = bestScore;
      }
      for (var start = 0; start < run.length;) {
        var end = ends[start];
        if (inferUnknown && end == start + 1) {
          while (end < run.length && ends[end] == end + 1) {
            end++;
          }
          // A separately typed two-character expression can be a technical
          // term outside the dictionary, such as 丢帧.
          final standalonePair = start == 0 && end == 2 && end == run.length;
          if (end - start > 1 && !standalonePair) {
            var offset = match.start + start;
            for (final word in hmmCut(run.substring(start, end))) {
              yield (offset, offset + word.length);
              offset += word.length;
            }
            start = end;
            continue;
          }
        }
        yield (match.start + start, match.start + end);
        start = end;
      }
    }
  }
}
