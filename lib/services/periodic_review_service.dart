import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:inkpaper/models/app_config_model.dart';
import 'package:inkpaper/models/note_model.dart';
import 'package:inkpaper/services/deepseek_api_service.dart';
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 回顾周期。
///
/// 用"最近 7 天 / 最近 30 天"的滚动窗口，而不是自然周 / 自然月：
/// 站内「本周 / 本月」的既有语义就是滚动窗口（见通知分组），自然周会让
/// 周一凌晨的笔记突然"掉出本周"，用户很难理解。
enum ReviewPeriod { week, month }

/// 一个自然周或自然月的区间（左闭右开）。
class ReviewRange {
  const ReviewRange({required this.start, required this.end});

  /// [offset] 为周期偏移：0 是本期，-1 是紧邻的上一期（用于环比）。
  ///
  /// 本期窗口是「含今天的最近 7 / 30 天」，上一期紧贴在它前面，互不重叠。
  factory ReviewRange.of(
    ReviewPeriod period, {
    DateTime? now,
    int offset = 0,
  }) {
    final today = now ?? DateTime.now();
    final days = period == ReviewPeriod.week ? 7 : 30;
    // 明天 0 点作为右边界，保证"今天"整天都算进来
    final todayEnd = DateTime(today.year, today.month, today.day + 1);
    final end = DateTime(
      todayEnd.year,
      todayEnd.month,
      todayEnd.day + offset * days,
    );
    final start = DateTime(end.year, end.month, end.day - days);
    return ReviewRange(start: start, end: end);
  }

  final DateTime start;

  /// 不含当天（周回顾到今天 24:00，月回顾到次月 1 日 0 点）。
  final DateTime end;

  bool contains(DateTime time) => !time.isBefore(start) && time.isBefore(end);

  int get days => end.difference(start).inDays;

  /// 形如 `10.20 - 10.26` 的展示文案。
  String get shortLabel {
    final formatter = DateFormat('MM.dd');
    final lastDay = end.subtract(const Duration(days: 1));
    return '${formatter.format(start)} - ${formatter.format(lastDay)}';
  }
}

/// 某个周期内的笔记统计。
class ReviewStats {
  const ReviewStats({
    required this.noteCount,
    required this.activeDays,
    required this.charCount,
    required this.tagCounts,
    required this.previousNoteCount,
    required this.previousActiveDays,
  });

  final int noteCount;
  final int activeDays;
  final int charCount;

  /// 展开后的标签计数（按次数降序，已裁剪到前若干个）。
  final List<MapEntry<String, int>> tagCounts;

  final int previousNoteCount;
  final int previousActiveDays;

  bool get isEmpty => noteCount == 0;

  int get noteDelta => noteCount - previousNoteCount;

  int get activeDayDelta => activeDays - previousActiveDays;
}

/// 生成结果。
class PeriodicReviewResult {
  const PeriodicReviewResult({
    required this.range,
    required this.stats,
    required this.content,
    required this.usedRemote,
    this.remoteError,
    this.fromCache = false,
  });

  final ReviewRange range;
  final ReviewStats stats;
  final String content;

  /// 内容是否来自远程 AI（false 表示只有本地统计）。
  final bool usedRemote;

  /// 远程调用失败原因（此时 content 是本地降级统计）。
  final String? remoteError;

  final bool fromCache;
}

/// 周回顾 / 月回顾：统计 + AI 总结。
///
/// 设计要点：
/// - 只用「本期笔记片段 + 标签统计」喂给模型，不塞全库，控制 token；
/// - 没配 AI 时降级成本地统计摘要，功能不至于完全不可用；
/// - 结果按周期缓存，当前周期的笔记条数变了才失效。
class PeriodicReviewService {
  static const String _cachePrefix = 'periodic_review_v1_';

  /// 送给模型的笔记条数上限与单条截断长度。
  static const int _maxPromptNotes = 40;
  static const int _maxNoteChars = 180;

  /// 统计时展示的标签数量上限。
  static const int _maxTags = 12;

  /// 输出上限。推理型模型把「思考 + 正文」算进同一个额度，2400 时经常
  /// 只够思考、正文空掉，看起来就像「AI 调用失败」。
  static const int maxOutputTokens = 8192;

  Future<PeriodicReviewResult> generate({
    required AppConfig config,
    required List<Note> allNotes,
    required ReviewPeriod period,
    bool forceRefresh = false,
  }) async {
    final range = ReviewRange.of(period);
    final previousRange = ReviewRange.of(period, offset: -1);
    final periodNotes = _notesIn(allNotes, range);
    final previousNotes = _notesIn(allNotes, previousRange);
    final stats = _buildStats(periodNotes, previousNotes);

    if (stats.isEmpty) {
      return PeriodicReviewResult(
        range: range,
        stats: stats,
        content: '',
        usedRemote: false,
      );
    }

    // 提示词变了也要让旧结果失效，否则用户改完 Prompt 仍看到老总结
    final cacheKey =
        _cacheKeyFor(period, range, _promptSignature(period, config));

    if (!forceRefresh) {
      final cached = await _readCache(cacheKey, stats.noteCount);
      if (cached != null) {
        return PeriodicReviewResult(
          range: range,
          stats: stats,
          content: cached.$1,
          usedRemote: cached.$2,
          fromCache: true,
        );
      }
    }

    final fallback = _buildLocalSummary(period, range, stats);
    final canUseAi = config.aiEnabled &&
        (config.aiApiUrl?.trim().isNotEmpty ?? false) &&
        (config.aiApiKey?.trim().isNotEmpty ?? false);

    if (!canUseAi) {
      return PeriodicReviewResult(
        range: range,
        stats: stats,
        content: fallback,
        usedRemote: false,
      );
    }

    try {
      final service = DeepSeekApiService(
        apiUrl: config.aiApiUrl!.trim(),
        apiKey: config.aiApiKey!.trim(),
        model: config.aiModel,
      );
      final messages = <Map<String, String>>[
        DeepSeekApiService.buildSystemMessage(_systemPrompt(period, config)),
        DeepSeekApiService.buildUserMessage(
          _userPrompt(period, range, stats, periodNotes),
        ),
      ];
      var reply = await service.chatDetailed(
        messages: messages,
        temperature: 0.6,
        maxTokens: maxOutputTokens,
      );
      if (!reply.hasContent || reply.finishReason == 'length') {
        // 思考把额度吃光（finish_reason=length）或只回了思考：关掉思考再来
        // 一次，正文才有额度。这一步救回来的比直接降级成本地统计好得多。
        final retry = await service.chatDetailed(
          messages: messages,
          temperature: 0.6,
          maxTokens: maxOutputTokens,
          thinking: false,
        );
        // 重试也失败时别把手上那份（可能只是短一点）丢掉
        if (retry.hasContent) {
          reply = retry;
        }
      }

      if (!reply.hasContent) {
        return PeriodicReviewResult(
          range: range,
          stats: stats,
          content: fallback,
          usedRemote: false,
          remoteError: reply.error ?? '模型没有返回正文，可换模型或减少笔记再试',
        );
      }

      final cleaned = _cleanMarkdown(reply.content!);
      await _writeCache(cacheKey, cleaned, stats.noteCount);
      return PeriodicReviewResult(
        range: range,
        stats: stats,
        content: cleaned,
        usedRemote: true,
      );
    } on Object catch (e) {
      debugPrint('PeriodicReview: AI 生成失败: $e');
      return PeriodicReviewResult(
        range: range,
        stats: stats,
        content: fallback,
        usedRemote: false,
        remoteError: e.toString(),
      );
    }
  }

  /// 清掉本期缓存，强制下次重新生成。
  ///
  /// 缓存键里带了提示词指纹，所以按前缀删，避免漏掉换过提示词的那几份。
  Future<void> invalidate(ReviewPeriod period, {DateTime? now}) async {
    final prefs = await SharedPreferences.getInstance();
    final prefix = '$_cachePrefix${period.name}_';
    final stamp = _stampOf(ReviewRange.of(period, now: now).start);
    final keys =
        prefs.getKeys().where((key) => key.startsWith('$prefix$stamp'));
    for (final key in keys.toList()) {
      await prefs.remove(key);
    }
  }

  List<Note> _notesIn(List<Note> notes, ReviewRange range) {
    final result = notes
        .where(
          (note) =>
              note.content.trim().isNotEmpty &&
              range.contains(note.displayTime),
        )
        .toList()
      ..sort((a, b) => a.displayTime.compareTo(b.displayTime));
    return result;
  }

  ReviewStats _buildStats(List<Note> periodNotes, List<Note> previousNotes) {
    final counts = <String, int>{};
    var charCount = 0;
    final activeDayKeys = <String>{};
    final previousDayKeys = <String>{};

    for (final note in periodNotes) {
      charCount += note.content.trim().length;
      activeDayKeys.add(_dayKey(note.displayTime));
      for (final tag in note.tags) {
        final normalized = tag.trim();
        if (normalized.isEmpty) {
          continue;
        }
        counts[normalized] = (counts[normalized] ?? 0) + 1;
      }
    }

    for (final note in previousNotes) {
      previousDayKeys.add(_dayKey(note.displayTime));
    }

    final sortedTags = counts.entries.toList()
      ..sort((a, b) {
        final byCount = b.value.compareTo(a.value);
        return byCount != 0 ? byCount : a.key.compareTo(b.key);
      });

    return ReviewStats(
      noteCount: periodNotes.length,
      activeDays: activeDayKeys.length,
      charCount: charCount,
      tagCounts: sortedTags.take(_maxTags).toList(growable: false),
      previousNoteCount: previousNotes.length,
      previousActiveDays: previousDayKeys.length,
    );
  }

  String _dayKey(DateTime time) =>
      '${time.year}-${time.month.toString().padLeft(2, '0')}-'
      '${time.day.toString().padLeft(2, '0')}';

  /// 没配 AI（或调用失败）时的降级内容：只做统计，不做创造性总结。
  String _buildLocalSummary(
    ReviewPeriod period,
    ReviewRange range,
    ReviewStats stats,
  ) {
    final unit = period == ReviewPeriod.week ? '最近 7 天' : '最近 30 天';
    final buffer = StringBuffer()
      ..writeln('$unit（${range.shortLabel}）共记录 ${stats.noteCount} 条，'
          '活跃 ${stats.activeDays} 天，约 ${stats.charCount} 字。');

    if (stats.tagCounts.isNotEmpty) {
      final tagText = stats.tagCounts
          .take(6)
          .map((entry) => '#${entry.key} ×${entry.value}')
          .join('、');
      buffer.writeln('关注点：$tagText。');
    }

    final delta = stats.noteDelta;
    if (stats.previousNoteCount > 0) {
      final compare = delta > 0
          ? '比上一周期多 $delta 条'
          : delta < 0
              ? '比上一周期少 ${-delta} 条'
              : '与上一周期条数持平';
      buffer.writeln('$compare，活跃天数 ${stats.activeDays} 天。');
    }

    buffer.writeln('（未启用 AI 总结，以上为本地统计。配置 AI 后可生成文字回顾。）');
    return buffer.toString().trim();
  }

  /// 自定义提示词后面固定追加的硬性要求，设置页展示时一并带上。
  static const String customPromptHardRequirements =
      '额外硬性要求：只用中文，纯文本分段，不要 Markdown 标题、列表符号或代码块；'
      '只基于给出的笔记内容，不要编造笔记里没有的事实；'
      '直接输出回顾正文，不要"好的""以下是"之类的开场白。';

  /// 默认的周/月回顾提示词。
  ///
  /// 设置页「查看系统默认提示词」直接读这里，展示的就是真正发出去的那一份。
  static String defaultSystemPrompt(ReviewPeriod period) {
    final span = period == ReviewPeriod.week ? '7 天' : '30 天';
    final angle = period == ReviewPeriod.week
        ? '这一周只有几条也没关系，那就写少一点、写具体一点。重点抓「这几天注意力落在哪」和「节奏、情绪上的变化」。'
        : '一个月足够看出走向。重点抓「反复出现的主题」和「跟上一个 30 天比，悄悄变掉的某件事」。';

    return '''
你不是在写工作总结。你是一个很会读人的人，正坐在对面把这段时间的笔记重新看一遍，然后把看到的东西讲给写它的人听。

用户会给你他在最近$span里的一部分笔记片段、标签统计和环比数据。$angle

写法：
1. 第一句就直接说事：一个具体的画面、一个反复出现的动作，或者他自己写过的一句话。不要「这段时间」「总的来说」「在过去的$span里」这种起手式。
2. 中间不要按「主题 / 关注点 / 建议」分块，顺着说：先说你看到的，再说它意味着什么。举例就点出是哪天写的、写了什么，不要用标签词代替内容。
3. 至少有一句要说出他自己没明说、但从记录里能看出来的东西（比如嘴上在写计划，落笔全是疲惫）。
4. 结尾用一句具体的话收住：一个提醒、一个明天就能做的小动作，或者一个真问题。不要「继续加油」「相信自己」「期待你」。
5. 禁用这些词和句式：「成长」「复盘」「输入输出」「闭环」「底层逻辑」「情绪价值」「你是一个……的人」「首先 / 其次 / 最后」「总的来说」。
6. 只用中文，纯文本分段（3-5 段），不要 Markdown 标题、列表符号、表格、代码块、emoji。
7. 全文 280-380 字。写不够就写短，不要凑字数，不要编笔记里没有的事。
''';
  }

  String _systemPrompt(ReviewPeriod period, AppConfig config) {
    final custom = _customPrompt(config);
    if (custom != null) {
      // 自定义提示词只负责"写成什么样"，输出格式的硬性要求仍由这里兜住，
      // 否则用户随手写的 Prompt 很容易让模型输出 Markdown 或寒暄。
      return '$custom\n\n$customPromptHardRequirements';
    }

    return defaultSystemPrompt(period);
  }

  String _userPrompt(
    ReviewPeriod period,
    ReviewRange range,
    ReviewStats stats,
    List<Note> periodNotes,
  ) {
    final unit = period == ReviewPeriod.week ? '最近 7 天' : '最近 30 天';
    final buffer = StringBuffer()
      ..writeln(
        '周期：${range.start.year}年${range.shortLabel}（$unit，共 ${range.days} 天）',
      )
      ..writeln('笔记 ${stats.noteCount} 条，活跃 ${stats.activeDays} 天，'
          '约 ${stats.charCount} 字。')
      ..writeln('环比：上一周期 ${stats.previousNoteCount} 条 / '
          '活跃 ${stats.previousActiveDays} 天，本期 ${stats.noteDelta >= 0 ? '+' : ''}${stats.noteDelta} 条。');

    if (stats.tagCounts.isNotEmpty) {
      final tagText = stats.tagCounts
          .map((entry) => '#${entry.key}(${entry.value})')
          .join('、');
      buffer.writeln('标签统计：$tagText');
    }

    buffer.writeln('\n笔记片段：');
    final shown = periodNotes.length > _maxPromptNotes
        ? periodNotes.sublist(periodNotes.length - _maxPromptNotes)
        : periodNotes;
    for (var i = 0; i < shown.length; i++) {
      final note = shown[i];
      final text = note.content.trim().replaceAll(RegExp(r'\s+'), ' ');
      final truncated = text.length > _maxNoteChars
          ? '${text.substring(0, _maxNoteChars)}…'
          : text;
      final date = DateFormat('MM-dd').format(note.displayTime);
      buffer.writeln('${i + 1}. [$date] $truncated');
    }

    return buffer.toString().trim();
  }

  /// 模型偶尔还是会带 Markdown 标记，这里做一次轻量清理。
  String _cleanMarkdown(String text) {
    var result = text.trim();
    result =
        result.replaceAll(RegExp(r'^```[a-zA-Z]*\n?', multiLine: true), '');
    result = result.replaceAll(RegExp(r'\n?```$'), '');
    result = result.replaceAll(RegExp(r'^#{1,6}\s*', multiLine: true), '');
    result = result.replaceAll(RegExp(r'\*\*(.+?)\*\*'), r'$1');
    result = result.replaceAll(RegExp(r'^\s*[-*]\s+', multiLine: true), '');
    return result.trim();
  }

  /// 用户在设置里配置的回顾提示词（未启用自定义或留空时为 null）。
  String? _customPrompt(AppConfig config) {
    if (!config.useCustomPrompt) {
      return null;
    }
    final prompt = config.customPeriodicReviewPrompt?.trim();
    if (prompt == null || prompt.isEmpty) {
      return null;
    }
    return prompt;
  }

  /// 提示词指纹：进缓存键，保证改完 Prompt 立刻重新生成。
  /// 使用确定性 SHA-256 截断替代进程随机化的 `String.hashCode`，避免重启后缓存全失效。
  String _promptSignature(ReviewPeriod period, AppConfig config) {
    final source = _customPrompt(config) ?? 'default_${period.name}';
    return sha256.convert(utf8.encode(source)).toString().substring(0, 12);
  }

  String _stampOf(DateTime start) => '${start.year}'
      '${start.month.toString().padLeft(2, '0')}'
      '${start.day.toString().padLeft(2, '0')}';

  String _cacheKeyFor(
    ReviewPeriod period,
    ReviewRange range,
    String signature,
  ) =>
      '$_cachePrefix${period.name}_${_stampOf(range.start)}_$signature';

  Future<(String, bool)?> _readCache(String key, int noteCount) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(key);
      if (raw == null) {
        return null;
      }
      final data = jsonDecode(raw) as Map<String, dynamic>;
      // 当前周期可能还在继续写，笔记条数变了就重算
      if ((data['noteCount'] as num?)?.toInt() != noteCount) {
        return null;
      }
      final content = data['content'] as String?;
      if (content == null || content.trim().isEmpty) {
        return null;
      }
      return (content, data['usedRemote'] == true);
    } on Object {
      return null;
    }
  }

  static const int _maxCachedReviews = 12;
  static const int _cacheMaxAgeMs = 45 * 24 * 60 * 60 * 1000;

  Future<void> _writeCache(String key, String content, int noteCount) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final nowMs = DateTime.now().millisecondsSinceEpoch;
      await prefs.setString(
        key,
        jsonEncode({
          'content': content,
          'usedRemote': true,
          'noteCount': noteCount,
          'savedAt': nowMs,
        }),
      );
      await _pruneStaleCaches(prefs, keepKey: key, nowMs: nowMs);
    } on Object catch (e) {
      debugPrint('PeriodicReview: 缓存写入失败: $e');
    }
  }

  Future<void> _pruneStaleCaches(
    SharedPreferences prefs, {
    required String keepKey,
    required int nowMs,
  }) async {
    final entries = <({String key, int savedAt})>[];
    for (final k in prefs.getKeys()) {
      if (!k.startsWith(_cachePrefix) || k == keepKey) {
        continue;
      }
      var savedAt = 0;
      try {
        final raw = prefs.getString(k);
        if (raw != null) {
          final decoded = jsonDecode(raw);
          if (decoded is Map) {
            savedAt = (decoded['savedAt'] as num?)?.toInt() ?? 0;
          }
        }
      } on Object {
        savedAt = 0;
      }
      if (savedAt <= 0 || nowMs - savedAt > _cacheMaxAgeMs) {
        await prefs.remove(k);
      } else {
        entries.add((key: k, savedAt: savedAt));
      }
    }
    if (entries.length >= _maxCachedReviews) {
      entries.sort((a, b) => b.savedAt.compareTo(a.savedAt));
      for (final stale in entries.skip(_maxCachedReviews - 1)) {
        await prefs.remove(stale.key);
      }
    }
  }
}
