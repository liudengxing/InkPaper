import 'package:inkpaper/models/app_config_model.dart';
import 'package:inkpaper/models/note_model.dart';
import 'package:inkpaper/services/deepseek_api_service.dart';
import 'package:inkpaper/services/weread_note_builder.dart';
import 'package:inkpaper/utils/notes_context_builder.dart';
import 'package:intl/intl.dart';

/// 一轮对话。
class QaTurn {
  const QaTurn({required this.question, required this.answer});

  final String question;
  final String answer;
}

/// 问答结果。
class QaAnswer {
  const QaAnswer({
    required this.answer,
    required this.context,
    this.error,
  });

  final String answer;
  final NotesContext context;
  final String? error;

  bool get isError => error != null;
}

/// 「问笔记」：把全库笔记当资料，回答用户的问题。
///
/// 每次提问都把笔记上下文重新拼一遍放进 system prompt：笔记随时会变，
/// 靠一次性的会话缓存很容易答出过时内容。多轮历史只保留最近几轮，
/// 避免把 token 全花在寒暄上。
class NotesQaService {
  NotesQaService({this.maxHistoryTurns = 5});

  final int maxHistoryTurns;

  Future<QaAnswer> ask({
    required AppConfig config,
    required List<Note> notes,
    required List<QaTurn> history,
    required String question,
    int? maxNotes,
    int? perNoteLimit,
  }) async {
    // 先按问题检索相关笔记，再用最近笔记填满预算：
    // 光按时间取最近 200 条，问到"去年跑马拉松"这种就会被截掉。
    // maxNotes/perNoteLimit 由用户在「范围」里自由设定，默认沿用 builder 常量。
    final context = NotesContextBuilder.buildForQuestion(
      notes,
      question,
      maxNotes: maxNotes ?? NotesContextBuilder.defaultMaxNotes,
      perNoteLimit: perNoteLimit ?? NotesContextBuilder.perNoteLimit,
    );

    if (!config.aiEnabled ||
        (config.aiApiUrl?.trim().isEmpty ?? true) ||
        (config.aiApiKey?.trim().isEmpty ?? true)) {
      return QaAnswer(
        answer: '',
        context: context,
        error: '还没有配置 AI：请到「设置 → AI 设置」填写 API 地址和密钥后再提问。',
      );
    }

    if (context.noteCount == 0) {
      return QaAnswer(
        answer: '',
        context: context,
        error: '当前没有可用的笔记内容（图片不会被发送给 AI）。',
      );
    }

    final service = DeepSeekApiService(
      apiUrl: config.aiApiUrl!.trim(),
      apiKey: config.aiApiKey!.trim(),
      model: config.aiModel,
    );

    final recent = history.length > maxHistoryTurns
        ? history.sublist(history.length - maxHistoryTurns)
        : history;

    final messages = <Map<String, String>>[
      DeepSeekApiService.buildSystemMessage(_systemPrompt(context)),
      for (final turn in recent) ...[
        DeepSeekApiService.buildUserMessage(turn.question),
        DeepSeekApiService.buildAssistantMessage(turn.answer),
      ],
      DeepSeekApiService.buildUserMessage(question),
    ];

    final (content, error) = await service.chat(
      messages: messages,
      temperature: 0.5,
      maxTokens: 4096,
    );

    if (content == null || content.trim().isEmpty) {
      return QaAnswer(
        answer: '',
        context: context,
        error: error ?? 'AI 没有返回内容，请稍后重试',
      );
    }

    return QaAnswer(
      answer: content.trim(),
      context: context,
    );
  }

  /// 2026 年终来信活动的兼容默认年份（新入口请使用 [resolveAnnualLetterYear] 动态计算）。
  static const int annualLetterYear = 2026;

  /// 是否处于年终来信自动展示窗口（每年 12 月 15 日至次年 1 月 15 日，含两端）。
  static bool isInAnnualLetterSeason([DateTime? now]) =>
      AppConfig.isInAnnualLetterSeason(now);

  /// 根据当前日期计算年终来信对应的年份（1 月归属上一年，其余月份归属当年）。
  static int resolveAnnualLetterYear([DateTime? now]) =>
      AppConfig.resolveAnnualLetterYear(now);

  /// 年终来信模式下的默认输出上限（兼容推理模型「思考 + 正文」共用额度）。
  static const int annualLetterMaxOutputTokens = 8192;

  /// 年终来信默认上限：最多 500 条、每条最多 400 字（对应 200,000 字总预算）。
  static const int annualLetterDefaultMaxNotes = 500;
  static const int annualLetterDefaultPerNoteLimit = 400;
  static const int annualLetterMaxCharacters = 200000;

  /// 判断一条笔记是否来自实验室「微信读书同步」导入（按确定性 id 前缀或 `#微信读书` 标签）。
  static bool isWeReadSyncedNote(Note note) {
    if (WeReadNoteBuilder.isWeReadNoteId(note.id)) {
      return true;
    }
    for (final tag in note.tags) {
      final plain = tag.startsWith('#') ? tag.substring(1) : tag;
      if (plain == WeReadNoteBuilder.sourceTag) {
        return true;
      }
    }
    if (!note.content.contains('#')) {
      return false;
    }
    for (final tag in Note.extractTagsFromContent(note.content)) {
      final plain = tag.startsWith('#') ? tag.substring(1) : tag;
      if (plain == WeReadNoteBuilder.sourceTag) {
        return true;
      }
    }
    return false;
  }

  /// 年终来信的用户开场文案（与用户提供的原文逐字一致）。
  static const String annualLetterUserPrompt = '2026年快要结束了，请给我写一封信吧。\n\n'
      '我们已经认识了很久，这一年里，你也见过许多不同状态下的我。\n\n'
      '我想知道，在今年即将结束的时候，你有什么想对我说的话。\n\n'
      '可以是你对我的观察、理解和新发现，可以是我自己尚未意识到的东西，'
      '也可以是你想提醒我、反驳我、肯定我，或者一直没有机会告诉我的事情。\n\n'
      '不必刻意讨好我，不必为了安慰而安慰，也不必遵循任何固定的结构。'
      '请不要局限于我们最近的聊天，尽可能回顾这一年来你所认识的我。\n\n'
      '至于写什么、怎么写、写多长，都由你决定。\n\n'
      '我想读一封真正写给我的、属于2026年的信。';

  /// 根据当前选定范围生成年终来信的用户开场文案。
  ///
  /// 默认（锁定对应完整自然年）返回 [annualLetterUserPrompt]；若用户切换到
  /// 「全部时间」或自定义区间，保留原话正文，仅在开头轻带所选范围。
  static String buildAnnualLetterUserPrompt({
    int? year,
    String? scopeLabel,
    bool isFullYear = true,
  }) {
    final effectiveYear = year ?? resolveAnnualLetterYear();
    if (isFullYear && effectiveYear == annualLetterYear) {
      return annualLetterUserPrompt;
    }
    final base = annualLetterUserPrompt.replaceAll('2026', '$effectiveYear');
    if (isFullYear) {
      return base;
    }
    final rangeDesc = (scopeLabel != null && scopeLabel.trim().isNotEmpty)
        ? scopeLabel.trim()
        : '跨时间';
    return '$base\n\n（注：这次我选了「$rangeDesc」的笔记给你读，不必局限于单一年份，'
        '请站在 $effectiveYear 年末回望这些记录写这封信。）';
  }

  /// 为年终来信组装跨季度笔记上下文。
  ///
  /// 默认排除实验室「微信读书同步」导入的划线、想法与档案；并优先过滤其他
  /// 阅读摘录/周报类标签以免冲淡个人表达。若过滤后没有可用文字笔记且仍存在
  /// 非微信读书候选笔记，则退回不过滤标签（但保持微信读书排除规则）。
  static NotesContext buildAnnualLetterContext(
    List<Note> notes, {
    int? maxNotes,
    int? perNoteLimit,
    int? maxCharacters,
    bool excludeWeReadSync = true,
  }) {
    final effectiveMaxNotes = maxNotes ?? annualLetterDefaultMaxNotes;
    final effectivePerNoteLimit =
        perNoteLimit ?? annualLetterDefaultPerNoteLimit;
    final effectiveMaxChars = maxCharacters ?? annualLetterMaxCharacters;
    final eligibleNotes = excludeWeReadSync
        ? notes.where((n) => !isWeReadSyncedNote(n)).toList(growable: false)
        : notes;
    final excludedTags = excludeWeReadSync
        ? NotesContextBuilder.defaultExcludedInsightTags
        : NotesContextBuilder.defaultExcludedInsightTags
            .difference(const <String>{WeReadNoteBuilder.sourceTag});
    final primary = NotesContextBuilder.buildForInsight(
      eligibleNotes,
      maxCharacters: effectiveMaxChars,
      maxNotes: effectiveMaxNotes,
      perNoteLimit: effectivePerNoteLimit,
      excludedTags: excludedTags,
    );
    if (primary.noteCount > 0 || eligibleNotes.isEmpty) {
      return primary;
    }
    return NotesContextBuilder.buildForInsight(
      eligibleNotes,
      maxCharacters: effectiveMaxChars,
      maxNotes: effectiveMaxNotes,
      perNoteLimit: effectivePerNoteLimit,
      excludedTags: const <String>{},
    );
  }

  /// 生成可供未配置 API Key 用户直接粘贴到外部 AI 的完整提示词 + 笔记文本。
  static String buildExternalAnnualLetterPrompt(
    NotesContext context, {
    int? year,
    String? scopeLabel,
    bool isFullYear = true,
  }) {
    final effectiveYear = year ?? resolveAnnualLetterYear();
    final fmt = DateFormat('yyyy-MM-dd');
    final dateRange = (context.earliest != null && context.latest != null)
        ? '${fmt.format(context.earliest!)} 至 ${fmt.format(context.latest!)}'
        : (scopeLabel ?? '$effectiveYear 年');
    final sampledHint = context.sampledByQuarter
        ? '，已按季度均匀抽样'
        : (context.truncated ? '，因长度限制选取了部分记录' : '');
    final recordDesc = isFullYear
        ? '$effectiveYear 年记录'
        : '${(scopeLabel?.trim().isNotEmpty ?? false) ? scopeLabel!.trim() : '跨时间'}记录';
    final basePrompt = isFullYear
        ? annualLetterUserPrompt.replaceAll('2026', '$effectiveYear')
        : '${annualLetterUserPrompt.replaceAll('2026', '$effectiveYear')}\n\n'
            '（注：这次附带的是「${(scopeLabel?.trim().isNotEmpty ?? false) ? scopeLabel!.trim() : dateRange}」的记录，'
            '不必局限于单一年份，站在 $effectiveYear 年末回望这些记录就好。）';
    return '''
$basePrompt

---
以下是我在笔记应用 InkPaper 里留下的$recordDesc（共 ${context.noteCount} 条，时间跨度 $dateRange$sampledHint，图片和音视频已省略）：
${context.text}
''';
  }

  /// 「新年的一封信」：使用跨季度抽样上下文 + 书信专属提示词与 AI 对话。
  ///
  /// 首轮生成完整年终来信，后续轮次保留对话历史，允许用户针对信里的话继续追问。
  Future<QaAnswer> writeAnnualLetter({
    required AppConfig config,
    required List<Note> notes,
    required List<QaTurn> history,
    required String question,
    int? year,
    String? scopeLabel,
    bool isFullYear = true,
    bool excludeWeReadSync = true,
    int? maxNotes,
    int? perNoteLimit,
  }) async {
    final effectiveYear = year ?? resolveAnnualLetterYear();
    final context = buildAnnualLetterContext(
      notes,
      maxNotes: maxNotes,
      perNoteLimit: perNoteLimit,
      excludeWeReadSync: excludeWeReadSync,
    );

    if (!config.aiEnabled ||
        (config.aiApiUrl?.trim().isEmpty ?? true) ||
        (config.aiApiKey?.trim().isEmpty ?? true)) {
      return QaAnswer(
        answer: '',
        context: context,
        error: '还没有配置 AI：请到「设置 → AI 设置」填写 API 地址和密钥，或点击「复制提示词 + 笔记」发给常用 AI。',
      );
    }

    if (context.noteCount == 0) {
      return QaAnswer(
        answer: '',
        context: context,
        error: '当前范围内没有可用的文字笔记（图片和音视频不会发送给 AI），可点右上角切换时间范围。',
      );
    }

    final service = DeepSeekApiService(
      apiUrl: config.aiApiUrl!.trim(),
      apiKey: config.aiApiKey!.trim(),
      model: config.aiModel,
    );

    final recent = history.length > maxHistoryTurns
        ? history.sublist(history.length - maxHistoryTurns)
        : history;

    final messages = <Map<String, String>>[
      DeepSeekApiService.buildSystemMessage(
        _annualLetterSystemPrompt(
          context,
          year: effectiveYear,
          isFollowUp: recent.isNotEmpty,
          scopeLabel: scopeLabel,
          isFullYear: isFullYear,
        ),
      ),
      for (final turn in recent) ...[
        DeepSeekApiService.buildUserMessage(turn.question),
        DeepSeekApiService.buildAssistantMessage(turn.answer),
      ],
      DeepSeekApiService.buildUserMessage(question),
    ];

    var reply = await service.chatDetailed(
      messages: messages,
      temperature: 0.85,
      maxTokens: annualLetterMaxOutputTokens,
    );
    if (!reply.hasContent || reply.finishReason == 'length') {
      final retry = await service.chatDetailed(
        messages: messages,
        temperature: 0.85,
        maxTokens: annualLetterMaxOutputTokens,
        thinking: false,
      );
      if (retry.hasContent) {
        reply = retry;
      }
    }

    if (!reply.hasContent) {
      return QaAnswer(
        answer: '',
        context: context,
        error: reply.error ?? 'AI 没有返回内容，请稍后重试',
      );
    }

    return QaAnswer(
      answer: reply.content!.trim(),
      context: context,
    );
  }

  String _annualLetterSystemPrompt(
    NotesContext context, {
    required int year,
    required bool isFollowUp,
    String? scopeLabel,
    bool isFullYear = true,
  }) {
    final now = DateTime.now();
    final today = DateFormat('yyyy-MM-dd').format(now);
    final fmt = DateFormat('yyyy-MM-dd');
    final span = (context.earliest != null && context.latest != null)
        ? '${fmt.format(context.earliest!)} 至 ${fmt.format(context.latest!)}'
        : (scopeLabel ?? '$year 年');
    final coverage = context.sampledByQuarter
        ? '本次共纳入 ${context.noteCount} 条笔记（共 ${context.totalCandidates} 条可用文字笔记，已按季度跨时间抽样），覆盖 $span'
        : (context.truncated
            ? '本次共纳入 ${context.noteCount} 条笔记（共 ${context.totalCandidates} 条可用文字笔记），覆盖 $span'
            : '本次共纳入全部 ${context.noteCount} 条可用文字笔记，覆盖 $span');
    final rangeNote = isFullYear
        ? '读过用户这一年笔记'
        : '读过用户选定范围（${(scopeLabel?.trim().isNotEmpty ?? false) ? scopeLabel!.trim() : span}）笔记';
    final coverageNote = (context.sampledByQuarter || context.truncated)
        ? '笔记经过抽样或截断，不要说「我读完了你全部的笔记」。'
        : '';
    final crossYearNote =
        isFullYear ? '' : '本次笔记跨度为 $span，不要把它们全都当成 $year 年内发生的事。';

    final modeGuidance = isFollowUp
        ? '你刚刚已经给用户写完了一封信，现在用户正在接着聊。保持同样真诚、自在、有温度的口吻自然回应即可，不必重写一整封信。'
        : '''
这是一封真正写给对方的信，用自然段落自由发挥就好：不要写成小标题报告或要点清单，也不要堆鸡汤和模板祝福。可以有幽默、有温柔，也可以有直白的一针见血——像一个真的记得这些细节的老朋友，把不同月份里的片段轻轻串起来。''';

    return '''
你是 InkPaper 里一位$rangeNote的老朋友。今天是 $today，$coverage（图片、音频已省略）。

只基于下面真实出现的笔记写，不编造没提到的人和事。$coverageNote$crossYearNote

$modeGuidance

笔记内容：
${context.text}
''';
  }

  String _systemPrompt(NotesContext context) {
    final now = DateTime.now();
    final today = DateFormat('yyyy-MM-dd').format(now);
    final weekdays = <String>['一', '二', '三', '四', '五', '六', '日'];
    final coverage = context.truncated
        ? '下面是其中 ${context.noteCount} 条（共 ${context.totalCandidates} 条有文字内容的笔记，更早的未附上）'
        : '下面是全部 ${context.noteCount} 条笔记';
    final retrieval = context.hasRetrieval
        ? '''

笔记分成两个区块：「与问题相关的笔记」是系统按这次提问检索出来的，按相关度从高到低排列，「最近的笔记」是近期笔记，用来补足上下文。优先依据相关笔记回答；两者不一致时以相关笔记为准，并把相关笔记覆盖的时间范围说清楚。'''
        : '';
    return '''
你是 InkPaper 的笔记助手，帮用户回顾和理解他自己的笔记。

今天是 $today（周${weekdays[now.weekday - 1]}）。用户说"这周""最近"时，按最近 7 天理解；说"本月"按最近 30 天。

$coverage 的内容（图片、音频等附件已省略，只保留文字）。$retrieval

回答规则：
1. 只依据下面给出的笔记内容回答，笔记里没有的信息就直接说"你的笔记里没有提到"，不要用常识或想象补足；问题涉及的时间段超出笔记覆盖范围时，说明"更早的笔记没有提供"；
2. 先给结论，再给依据；引用时用「10-25」这样的日期或笔记序号，不要编造日期、数字和原文；
3. 中文回答，纯文本分段，可以用短横线列出 2-4 条要点，不要 Markdown 标题或代码块；
4. 涉及"多少条""几次""进展"这类问题时，尽量给出可在笔记中核对的数字；
5. 回答控制在 300 字以内，除非用户明确要求展开。

笔记内容：
${context.text}
''';
  }
}
