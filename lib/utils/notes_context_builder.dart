import 'dart:math' as math;

import 'package:inkpaper/models/note_model.dart';
import 'package:inkpaper/utils/memos_content_helper.dart';
import 'package:intl/intl.dart';

/// 编号 → 笔记的对照表。
///
/// 洞察正文里的 `[12]` 指的就是这里的第 12 条（[index] 从 1 开始）。要让角标
/// 点得开，必须原样带回「模型这一次实际看到的那批笔记」，而不是调用方传进
/// 来的原始列表——中间隔着排序、跨时间抽样和空内容剔除，拿原列表的下标去
/// 对编号一定会错位。
class InsightSource {
  const InsightSource({
    required this.index,
    required this.noteId,
    required this.createdAt,
    required this.tags,
    required this.text,
    this.imagePaths = const <String>[],
    this.truncated = false,
    this.hasOmittedMedia = false,
  });

  /// 编号，1 = 最近一条。
  final int index;

  final String noteId;
  final DateTime createdAt;
  final List<String> tags;

  /// 与喂给模型的一致：已剔除图片与附件，超长的已截断。
  final String text;

  /// 这条在原笔记里更长，[text] 是当时喂给模型的截断版。
  final bool truncated;

  /// 原笔记里的图片。喂给模型时已经剥掉了，这里只留给角标弹层展示：
  /// 一条只有文字和一条带照片的记录，读起来的分量完全不同。
  final List<String> imagePaths;

  /// 正文之外已有媒体或附件，模型仅收到文字。
  final bool hasOmittedMedia;
}

/// 打包好的笔记上下文。
class NotesContext {
  const NotesContext({
    required this.text,
    required this.noteCount,
    required this.totalCandidates,
    required this.characters,
    required this.truncated,
    this.relevantCount = 0,
    this.queryTerms = const <String>[],
    this.earliest,
    this.latest,
    this.sources = const <InsightSource>[],
    this.sampledByQuarter = false,
  });

  /// 拼给模型的文本。
  final String text;

  /// 实际纳入的条数。
  final int noteCount;

  /// 有内容的笔记总数（用于告诉用户"共多少条，装了前多少条"）。
  final int totalCandidates;

  final int characters;

  /// 是否因为预算被截断。
  final bool truncated;

  /// 只有真正运行季度分桶时才设置，与字数到顶造成的截断区分。
  final bool sampledByQuarter;

  /// 其中按问题检索出来的相关笔记条数。
  final int relevantCount;

  /// 本次识别出的检索词（调试 / 展示用）。
  final List<String> queryTerms;

  /// 纳入笔记的最早 / 最晚时间。
  ///
  /// 洞察报告的开篇要交代「这批笔记跨了多久」，模型自己从 200 行日期里
  /// 数不可靠，直接把跨度算好告诉它。
  final DateTime? earliest;
  final DateTime? latest;

  /// 按编号顺序排列的来源笔记，[sources] 的下标 0 就是编号 1。
  final List<InsightSource> sources;

  bool get hasRetrieval => relevantCount > 0;
}

/// 把全库笔记压成一段可以塞进 prompt 的上下文。
///
/// 两种取法：
/// - [build]：只按时间取最近的笔记（没有问题、或问题没有可用关键词时兜底）；
/// - [buildForQuestion]：先按问题检索相关笔记，再用最近的笔记把预算填满。
///
/// 设计取舍：
/// - 只保留纯文字（图片 / 音频等 markdown 全部剔除），用户明确说不要图片；
/// - 三道闸门：最多 [defaultMaxNotes] 条、单条最多 [perNoteLimit] 字、
///   合计最多 [defaultMaxCharacters] 字，先到先停；
/// - 字数太少（[minNoteLength]）的笔记不进抽样，避免「嗯」「好的」占名额；
/// - 抽样带时间权重：近期多取、早年保底，跨年覆盖靠这一层实现；
/// - 每行带日期和标签，方便模型引用来源。
class NotesContextBuilder {
  NotesContextBuilder._();

  /// 约 2 万 token 的正文预算：三道闸门里最后到的一道。
  static const int defaultMaxCharacters = 28000;

  /// 一次最多抽多少条。比 flomo 实际喂给模型的 60 条略宽，本地跑不差这点成本。
  static const int defaultMaxNotes = 100;

  /// 单条最多保留的字符数，超过截断，避免一篇长日记吃掉整份预算。
  static const int perNoteLimit = 400;

  /// 正文短于这个字数的笔记不抽——纯表情、两三个字没有分析价值。
  static const int minNoteLength = 10;

  /// 检索最多塞多少条相关笔记，剩下的预算留给最近笔记。
  static const int defaultMaxRelevant = 80;

  /// 每条的编号 / 日期 / 标签 / 换行的固定开销，估算预算是否够用。
  static const int _lineOverhead = 24;

  /// 洞察默认跳过的标签：阅读同步与周报是「摘录/统计过往」，不是这个人
  /// 自己的表达，混进样本会把报告写成读书摘要。只作用于洞察取样，
  /// 「问笔记」等其他上下文照常能查到这些笔记。
  static const Set<String> defaultExcludedInsightTags = <String>{
    '微信读书',
    '阅读记录',
    '读完',
    '周报',
  };

  /// 时间权重：一个季度桶每轮轮转能拿几个名额。
  ///
  /// flomo 的洞察也是以最近几年的记录为主，所以近桶权重高（每轮 3 个）；
  /// 但每个桶每轮至少 1 个，早年不会因为「最近的多」就被挤到一条不剩——
  /// 报告开篇要点明时间跨度，靠的就是这些早年条目还在场。
  static int _timeQuota(DateTime bucketTime, DateTime now) {
    final months =
        (now.year - bucketTime.year) * 12 + now.month - bucketTime.month;
    if (months <= 12) {
      return 3;
    }
    if (months <= 36) {
      return 2;
    }
    return 1;
  }

  /// 虚字：切词前先剔掉，避免"我这周主要在关注什么"切出"注什""么样"这类噪声。
  static const Set<String> _stopChars = <String>{
    '的',
    '了',
    '是',
    '我',
    '你',
    '他',
    '她',
    '它',
    '们',
    '在',
    '有',
    '和',
    '与',
    '吗',
    '呢',
    '啊',
    '呀',
    '吧',
    '这',
    '那',
    '就',
    '都',
    '要',
    '会',
    '能',
    '去',
    '来',
    '个',
    '些',
    '把',
    '被',
    '给',
    '对',
    '也',
    '还',
    '又',
    '很',
    '太',
    '最',
    '不',
    '没',
    '怎',
    '么',
    '样',
    '什',
    '如',
    '何',
    '哪',
    '为',
    '请',
    '帮',
    '下',
    '过',
    '着',
    '地',
    '得',
    '之',
    '其',
    '或',
    '但',
    '让',
  };

  /// 问题里这些 2-gram 没有区分度，参与检索只会把噪声带进来。
  static const Set<String> _stopWords = <String>{
    '什么',
    '哪些',
    '哪个',
    '怎么',
    '怎样',
    '如何',
    '最近',
    '这周',
    '本周',
    '上周',
    '本月',
    '上个',
    '今天',
    '记录',
    '笔记',
    '请问',
    '帮我',
    '一下',
    '关于',
    '主要',
    '总结',
    '看看',
    '可以',
    '是否',
    '一共',
    '多少',
    '几条',
    '几次',
    '相关',
    '内容',
    '情况',
    '然后',
    '还有',
    '以及',
    '或者',
    '但是',
    '因为',
    '所以',
    '如果',
  };

  static NotesContext build(
    List<Note> notes, {
    int maxCharacters = defaultMaxCharacters,
    int maxNotes = defaultMaxNotes,
    int perNoteLimit = NotesContextBuilder.perNoteLimit,
  }) {
    final entries = _prepare(notes);
    return _render(
      relevant: const <_Entry>[],
      fill: entries,
      totalCandidates: entries.length,
      maxCharacters: maxCharacters,
      maxNotes: maxNotes,
      perNoteLimit: perNoteLimit,
    );
  }

  /// 洞察专用：条数超上限时按「年-季度」分桶、带时间权重轮转，不是只取最近 N 条。
  ///
  /// 只按时间倒序取 100 条，在写了两三年的人身上等于「只取最近几个月」，
  /// 模型自然写不出跨年的变化（flomo 的洞察报告正是靠时间跨度撑起开篇）。
  /// 所以一旦条数超限，就按季度分桶、每轮每桶按权重取若干条：近桶每轮 3 条、
  /// 中桶 2 条、早桶 1 条，早年一定在场，但名额向近期倾斜。
  static NotesContext buildForInsight(
    List<Note> notes, {
    int maxCharacters = defaultMaxCharacters,
    int maxNotes = defaultMaxNotes,
    int perNoteLimit = NotesContextBuilder.perNoteLimit,
    Set<String> excludedTags = defaultExcludedInsightTags,
  }) {
    final candidates = excludedTags.isEmpty
        ? notes
        : notes
            .where((note) => !_hasAnyTag(note, excludedTags))
            .toList(growable: false);
    final entries = _prepare(candidates, includeNonImageAttachments: true);
    // 条数没超限就按原样给，不必为了分层打乱时间顺序
    if (entries.length <= maxNotes) {
      return _render(
        relevant: const <_Entry>[],
        fill: entries,
        totalCandidates: entries.length,
        maxCharacters: maxCharacters,
        maxNotes: maxNotes,
        perNoteLimit: perNoteLimit,
      );
    }

    // entries 已按时间倒序，桶的插入顺序就是由近到远。
    final buckets = <String, List<_Entry>>{};
    for (final entry in entries) {
      final key = '${entry.time.year}-Q${((entry.time.month - 1) ~/ 3) + 1}';
      (buckets[key] ??= <_Entry>[]).add(entry);
    }

    final now = DateTime.now();
    // 预计算每个季度桶的单轮配额，避免在 while 轮转内反复 split + DateTime 解析。
    final bucketQuotas = <String, int>{
      for (final key in buckets.keys)
        key: () {
          final parts = key.split('-Q');
          final bucketTime = DateTime(
            int.parse(parts[0]),
            (int.parse(parts[1]) - 1) * 3 + 1,
          );
          return _timeQuota(bucketTime, now);
        }(),
    };
    final ordered = <_Entry>[];
    final cursors = <String, int>{
      for (final key in buckets.keys) key: 0,
    };
    var gathered = 0;
    round:
    while (true) {
      var progressed = false;
      for (final key in buckets.keys) {
        final bucket = buckets[key]!;
        var index = cursors[key]!;
        if (index >= bucket.length) {
          continue;
        }
        final quota = bucketQuotas[key]!;
        for (var taken = 0; taken < quota && index < bucket.length; taken++) {
          final entry = bucket[index];
          ordered.add(entry);
          index++;
          progressed = true;
          // 单条会截到 perNoteLimit，估算也按截断后的长度算，别高估
          gathered += math.min(entry.text.length, perNoteLimit) + _lineOverhead;
          if (ordered.length >= maxNotes || gathered >= maxCharacters) {
            break round;
          }
        }
        cursors[key] = index;
      }
      if (!progressed) {
        break;
      }
    }

    // 编号必须仍然是「1 = 最近」，否则 [序号] 和「编号 1 权重最高」全乱。
    ordered.sort((a, b) => b.time.compareTo(a.time));

    return _render(
      relevant: const <_Entry>[],
      fill: ordered,
      totalCandidates: entries.length,
      maxCharacters: maxCharacters,
      maxNotes: maxNotes,
      perNoteLimit: perNoteLimit,
      sampledByQuarter: true,
    );
  }

  /// 按问题检索相关笔记，再用最近的笔记填充预算。
  ///
  /// 检索是纯本地的轻量 BM25 思路：把问题切成中文 2-gram / 英文词，
  /// 用 IDF 压掉"记录""最近"这类高频词，再叠加标签命中和时间新鲜度。
  /// 好处是不用额外依赖、几百毫秒内出结果，也方便单测。
  static NotesContext buildForQuestion(
    List<Note> notes,
    String question, {
    int maxCharacters = defaultMaxCharacters,
    int maxNotes = defaultMaxNotes,
    int maxRelevant = defaultMaxRelevant,
    int perNoteLimit = NotesContextBuilder.perNoteLimit,
  }) {
    final entries = _prepare(notes);
    final terms = extractQueryTerms(question);

    if (terms.isEmpty || entries.isEmpty) {
      return _render(
        relevant: const <_Entry>[],
        fill: entries,
        totalCandidates: entries.length,
        maxCharacters: maxCharacters,
        maxNotes: maxNotes,
        perNoteLimit: perNoteLimit,
      );
    }

    final total = entries.length;
    final now = DateTime.now();
    final docFreq = <String, int>{};
    for (final term in terms) {
      var freq = 0;
      for (final entry in entries) {
        if (entry.lower.contains(term)) {
          freq++;
        }
      }
      docFreq[term] = freq;
    }

    final scored = <_ScoredEntry>[];
    for (final entry in entries) {
      var score = 0.0;
      for (final term in terms) {
        final hits = _countOccurrences(entry.lower, term);
        if (hits == 0) {
          continue;
        }
        final df = docFreq[term] ?? 0;
        final idf = math.log(1 + total / (1 + df));
        // 命中次数收益递减，避免长日记靠"重复同一个词"霸榜
        score += idf * (1 + (math.min(hits, 3) - 1) * 0.4);
      }
      // 标签命中是很强的信号（#运动记录 vs 正文里偶尔提到"运动"）：
      // 必须放在"正文零命中就跳过"之前，否则短笔记只有标签、正文没提关键词时
      // 会被直接丢掉。
      for (final tag in entry.tags) {
        final lowerTag = tag.toLowerCase();
        final hit = terms.any(
          (term) => lowerTag.contains(term) || term.contains(lowerTag),
        );
        if (hit) {
          score += 5.0;
          break;
        }
      }

      if (score <= 0) {
        continue;
      }

      score *= _recencyBoost(entry.time, now);
      scored.add(_ScoredEntry(entry, score));
    }

    if (scored.isEmpty) {
      return _render(
        relevant: const <_Entry>[],
        fill: entries,
        totalCandidates: entries.length,
        maxCharacters: maxCharacters,
        maxNotes: maxNotes,
        perNoteLimit: perNoteLimit,
      );
    }

    scored.sort((a, b) => b.score.compareTo(a.score));
    final bestScore = scored.first.score;
    final relevant = <_Entry>[];
    for (final item in scored) {
      if (relevant.length >= maxRelevant) {
        break;
      }
      // 相对阈值：与最佳命中差太远的条目多半是巧合匹配
      if (item.score < bestScore * 0.18) {
        break;
      }
      relevant.add(item.entry);
    }

    return _render(
      relevant: relevant,
      fill: entries,
      totalCandidates: entries.length,
      maxCharacters: maxCharacters,
      maxNotes: maxNotes,
      perNoteLimit: perNoteLimit,
      queryTerms: terms,
    );
  }

  static final RegExp _cjkRunRegex = RegExp(r'[\u4e00-\u9fa5]+');
  static final RegExp _latinTokenRegex =
      RegExp(r'[a-z][a-z0-9\-_]{1,}|[0-9]+(?:\.[0-9]+)*');
  static final RegExp _horizontalRuleRegex =
      RegExp(r'^\s*[-*_]{3,}\s*$', multiLine: true);
  static final RegExp _inlineSpacesRegex = RegExp(r'[ \t]+');
  static final RegExp _excessiveNewlinesRegex = RegExp(r'\n{3,}');
  static final DateFormat _dateFormat = DateFormat('yyyy-MM-dd');

  /// 把问题拆成可检索的词：中文 2-gram + 英文/数字词，去掉无区分度的。
  static List<String> extractQueryTerms(String question) {
    final terms = <String>{};
    final text = question.toLowerCase();

    for (final match in _cjkRunRegex.allMatches(text)) {
      final segment = match.group(0) ?? '';
      if (segment.length < 2) {
        continue;
      }
      // 先剔掉虚字，剩下的才是"实词片段"
      final cleaned =
          segment.split('').where((char) => !_stopChars.contains(char)).join();
      if (cleaned.length < 2) {
        continue;
      }
      for (var i = 0; i + 2 <= cleaned.length; i++) {
        final gram = cleaned.substring(i, i + 2);
        if (!_stopWords.contains(gram)) {
          terms.add(gram);
        }
      }
    }

    // flutter / 3.0 / marathon 这类整词，保留小数点和连字符
    for (final match in _latinTokenRegex.allMatches(text)) {
      terms.add(match.group(0)!);
    }

    terms.removeWhere(_stopWords.contains);
    return terms.toList(growable: false);
  }

  static final _markdownMedia = RegExp(r'!\[[^\]]*\]\([^)]*\)');
  static final _attachmentLink =
      RegExp(r'\[[^\]]*\]\((?:file|content|blob):[^)]*\)');
  static final _attachmentAddress = RegExp(r'(?:file|content)://\S+');

  /// 去掉图片、音频、附件这类非文字内容，只留下正文。
  static String stripMedia(String content) {
    var text = content;
    if (text.contains('![')) {
      // ![alt](url)
      text = text.replaceAll(_markdownMedia, ' ');
    }
    if (text.contains(':')) {
      // [文字](file://… / content://… / blob:…) —— 附件链接没有阅读价值
      text = text.replaceAll(_attachmentLink, ' ');
      // 裸附件地址
      text = text.replaceAll(_attachmentAddress, ' ');
    }
    // 分隔线 / 多余空行
    text = text.replaceAll(_horizontalRuleRegex, '');
    text = text.replaceAll(_inlineSpacesRegex, ' ');
    text = text.replaceAll(_excessiveNewlinesRegex, '\n\n');
    return text.trim();
  }

  /// 标签既看结构化字段也看正文：笔记可能由旧版本导入而没回填 tags，
  /// 正文里的 `#标签` 才是最终事实。先查 note.tags 命中即短路。
  static bool _hasAnyTag(Note note, Set<String> tags) {
    for (final tag in note.tags) {
      final plain = tag.startsWith('#') ? tag.substring(1) : tag;
      if (tags.contains(plain)) {
        return true;
      }
    }
    if (!note.content.contains('#')) {
      return false;
    }
    for (final tag in Note.extractTagsFromContent(note.content)) {
      final plain = tag.startsWith('#') ? tag.substring(1) : tag;
      if (tags.contains(plain)) {
        return true;
      }
    }
    return false;
  }

  static List<_Entry> _prepare(
    List<Note> notes, {
    bool includeNonImageAttachments = false,
  }) {
    final entries = <_Entry>[];
    for (final note in notes) {
      final plain = stripMedia(note.content);
      // 两三个字、一个表情的笔记没有分析价值，还白占一个抽样名额
      if (plain.length < minNoteLength) {
        continue;
      }
      entries.add(
        _Entry(
          note: note,
          includeNonImageAttachments: includeNonImageAttachments,
          // 必须按 createdAt，跟首页卡片、详情页、时间格式化的口径完全一致。
          // displayTime 会在同步/编辑后退化成 updatedAt（Note 构造函数里
          // displayTime = displayTime ?? clamp(createdAt, updatedAt)），用它
          // 取样会把老笔记全当成最近的——洞察只覆盖近两个月就是这个原因。
          time: note.createdAt,
          text: plain,
        ),
      );
    }
    entries.sort((a, b) => b.time.compareTo(a.time));
    return entries;
  }

  static NotesContext _render({
    required List<_Entry> relevant,
    required List<_Entry> fill,
    required int totalCandidates,
    required int maxCharacters,
    required int maxNotes,
    required int perNoteLimit,
    List<String> queryTerms = const <String>[],
    bool sampledByQuarter = false,
  }) {
    final buffer = StringBuffer();
    var used = 0;
    var count = 0;
    final taken = <String>{};
    final sources = <InsightSource>[];
    DateTime? earliest;
    DateTime? latest;

    void appendEntry(_Entry entry) {
      if (count >= maxNotes || used >= maxCharacters) {
        return;
      }
      var body = entry.text;
      var truncated = false;
      if (body.length > perNoteLimit) {
        // 明确告诉模型这条只给了前半段，别把截断处当成完整句子来理解。
        body = '${body.substring(0, perNoteLimit)}…[本条内容已截断]';
        truncated = true;
      }
      // 图片和附件不发给模型，但要把「有而未发」这件事说清楚，
      // 否则模型会以为这条记录本来就只有文字。
      if (entry.hasOmittedMedia) {
        body = '$body [图片/附件未发送]';
      }
      final tags = entry.tags.isEmpty
          ? ''
          : ' ${entry.tags.take(4).map((tag) => '#$tag').join(' ')}';
      final line = '${count + 1}. [${_formatDate(entry.time)}]$tags\n$body\n';
      // 预算见底就整条放弃，不做半条截断——半句话比没有更容易误导模型。
      // 第一条破例放进来自保，避免预算极小的时候一条都取不到。
      if (count > 0 && used + line.length > maxCharacters) {
        return;
      }
      buffer.write(line);
      used += line.length;
      sources.add(
        InsightSource(
          index: count + 1,
          noteId: entry.id,
          createdAt: entry.time,
          tags: entry.tags,
          text: body,
          imagePaths: entry.imagePaths,
          hasOmittedMedia: entry.hasOmittedMedia,
          truncated: truncated,
        ),
      );
      count++;
      taken.add(entry.id);
      if (earliest == null || entry.time.isBefore(earliest!)) {
        earliest = entry.time;
      }
      if (latest == null || entry.time.isAfter(latest!)) {
        latest = entry.time;
      }
    }

    if (relevant.isNotEmpty) {
      buffer.writeln('【与问题相关的笔记】（按相关度排序）');
      for (final entry in relevant) {
        appendEntry(entry);
      }
    }

    final remaining = fill.where((entry) => !taken.contains(entry.id));
    if (relevant.isNotEmpty && count < maxNotes && used < maxCharacters) {
      buffer.writeln('【最近的笔记】');
    }
    for (final entry in remaining) {
      if (count >= maxNotes || used >= maxCharacters) {
        break;
      }
      appendEntry(entry);
    }

    return NotesContext(
      text: buffer.toString().trim(),
      noteCount: count,
      totalCandidates: totalCandidates,
      characters: used,
      truncated: count < totalCandidates,
      relevantCount: relevant.length,
      queryTerms: queryTerms,
      earliest: earliest,
      latest: latest,
      sources: sources,
      sampledByQuarter: sampledByQuarter,
    );
  }

  static int _countOccurrences(String haystack, String needle) {
    if (needle.isEmpty) {
      return 0;
    }
    var count = 0;
    var index = haystack.indexOf(needle);
    while (index != -1) {
      count++;
      if (count >= 5) {
        return count;
      }
      index = haystack.indexOf(needle, index + needle.length);
    }
    return count;
  }

  static double _recencyBoost(DateTime time, DateTime now) {
    final days = now.difference(time).inDays;
    if (days <= 7) {
      return 1.25;
    }
    if (days <= 30) {
      return 1.1;
    }
    return 1.0;
  }

  /// 喂给模型的日期一律写全 yyyy-MM-dd：模型要把日期写进报告里引用，
  /// 缺了年份它只能猜，跨年记录尤其容易写错。界面展示另有自己的口径。
  static String _formatDate(DateTime time) => _dateFormat.format(time);
}

class _Entry {
  _Entry({
    required this.note,
    required this.includeNonImageAttachments,
    required this.time,
    required this.text,
  });

  final Note note;
  final bool includeNonImageAttachments;
  final DateTime time;
  final String text;

  String get id => note.id;
  List<String> get tags => note.tags;

  /// 仅在问答检索时按需小写化，洞察/年终来信路径零分配。
  late final String lower = text.toLowerCase();

  /// 仅对最终选入上下文的笔记延迟提取媒体路径，避免全库扫描。
  late final List<String> imagePaths =
      MemosContentHelper.extractNoteImagePaths(note);

  late final bool hasOmittedMedia = imagePaths.isNotEmpty ||
      (includeNonImageAttachments &&
          (note.resourceList.isNotEmpty ||
              NotesContextBuilder._markdownMedia.hasMatch(note.content) ||
              NotesContextBuilder._attachmentLink.hasMatch(note.content) ||
              NotesContextBuilder._attachmentAddress.hasMatch(note.content)));
}

class _ScoredEntry {
  _ScoredEntry(this.entry, this.score);

  final _Entry entry;
  final double score;
}
