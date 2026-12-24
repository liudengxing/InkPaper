/// WP-07 行首 `/` 斜杠命令表、过滤与纯执行器（纯 Dart 核心，可单测）。
///
/// 对外接口：
/// - [SlashCommandId]：8 个内置命令的标识。
/// - [SlashCommand]：命令定义（图标 / 中文名 / 提示 / 关键词）。
/// - [buildSlashCommands]：内置命令表；[filterSlashCommands]：按查询词过滤。
/// - [SlashCommandKind]：命令执行结果类型 —— 直接插入文本 / 请求插图 / 请求 AI 续写。
/// - [SlashCommandResult]：执行后的新文本、新选区与结果类型。
/// - [executeSlashCommand]：纯函数，输入正文、触发区间与命令，返回结果；
///   插图与 AI 续写只标注类型，不直接产出文本，由主控装配对应回调。
library;

import 'package:flutter/material.dart';
import 'package:inkpaper/screens/desktop/editor/editor_trigger_detector.dart';
import 'package:inkpaper/widgets/settings_icons.dart';

/// 内置斜杠命令标识。
enum SlashCommandId {
  /// 二级标题 `## `。
  heading,

  /// 待办 `- [ ] `。
  todo,

  /// 引用块 `> `。
  quote,

  /// 代码块围栏。
  codeBlock,

  /// 分割线 `---`。
  divider,

  /// 插图（由主控打开图片选择）。
  insertImage,

  /// 插入今天日期 `YYYY-MM-DD`。
  todayDate,

  /// AI 续写（由主控调用注入的 AI 回调）。
  aiContinue,
}

/// 一条斜杠命令的定义。
@immutable
class SlashCommand {
  const SlashCommand({
    required this.id,
    required this.glyph,
    required this.label,
    required this.hint,
    required this.keywords,
  });

  final SlashCommandId id;
  final SettingsGlyph glyph;
  final String label;
  final String hint;
  final List<String> keywords;
}

/// 内置斜杠命令表（顺序即菜单展示顺序）。
List<SlashCommand> buildSlashCommands() => const <SlashCommand>[
      SlashCommand(
        id: SlashCommandId.heading,
        glyph: SettingsGlyph.paragraph,
        label: '标题',
        hint: '## 二级标题',
        keywords: <String>['标题', 'heading', 'h2', '#'],
      ),
      SlashCommand(
        id: SlashCommandId.todo,
        glyph: SettingsGlyph.checklist,
        label: '待办',
        hint: '- [ ] 待办项',
        keywords: <String>['待办', 'todo', 'checkbox', '任务'],
      ),
      SlashCommand(
        id: SlashCommandId.quote,
        glyph: SettingsGlyph.quote,
        label: '引用',
        hint: '> 引用块',
        keywords: <String>['引用', 'quote', 'blockquote'],
      ),
      SlashCommand(
        id: SlashCommandId.codeBlock,
        glyph: SettingsGlyph.codeBlock,
        label: '代码块',
        hint: '``` 代码围栏',
        keywords: <String>['代码块', 'code', 'fence', '代码'],
      ),
      SlashCommand(
        id: SlashCommandId.divider,
        glyph: SettingsGlyph.rule,
        label: '分割线',
        hint: '--- 水平分割线',
        keywords: <String>['分割线', 'divider', 'hr', '---'],
      ),
      SlashCommand(
        id: SlashCommandId.insertImage,
        glyph: SettingsGlyph.image,
        label: '插图',
        hint: '选择本地图片插入',
        keywords: <String>['插图', '图片', 'image', 'photo'],
      ),
      SlashCommand(
        id: SlashCommandId.todayDate,
        glyph: SettingsGlyph.clock,
        label: '插入今天日期',
        hint: 'YYYY-MM-DD',
        keywords: <String>['日期', '今天', 'date', 'today'],
      ),
      SlashCommand(
        id: SlashCommandId.aiContinue,
        glyph: SettingsGlyph.sparkle,
        label: 'AI 续写',
        hint: '基于当前正文继续生成',
        keywords: <String>['续写', 'ai', 'continue', '补全'],
      ),
    ];

/// 按查询词过滤命令：中文名或关键词包含匹配（大小写不敏感）；空查询返回全部。
List<SlashCommand> filterSlashCommands(String query) {
  final commands = buildSlashCommands();
  final q = query.trim().toLowerCase();
  if (q.isEmpty) {
    return commands;
  }
  return commands.where((command) {
    if (command.label.toLowerCase().contains(q)) {
      return true;
    }
    return command.keywords.any((keyword) => keyword.toLowerCase().contains(q));
  }).toList();
}

/// 命令执行结果类型。
enum SlashCommandKind {
  /// 直接把 [SlashCommandResult.insertedText] 写入正文区间。
  insertText,

  /// 请求主控打开图片选择；不直接产出文本。
  requestImage,

  /// 请求主控触发 AI 续写；不直接产出文本。
  requestAiContinue,
}

/// 斜杠命令执行结果。
@immutable
class SlashCommandResult {
  const SlashCommandResult({
    required this.kind,
    this.newText,
    this.newSelection,
    this.insertedText,
  });

  final SlashCommandKind kind;

  /// 写入后的完整正文；插图 / AI 续写命令为 `null`。
  final String? newText;

  /// 写入后的光标选区；插图 / AI 续写命令为 `null`。
  final TextSelection? newSelection;

  /// 实际写入的文本片段（供主控核对 / 复用）。
  final String? insertedText;
}

/// 纯执行器：把触发区间 `[trigger.start, trigger.end)` 替换为命令产出的文本。
///
/// [clock] 仅「插入今天日期」使用，可注入固定时间便于单测；不传时取当前时间。
SlashCommandResult executeSlashCommand({
  required SlashCommand command,
  required String text,
  required EditorTrigger trigger,
  DateTime Function()? clock,
}) {
  switch (command.id) {
    case SlashCommandId.heading:
      return _insert(
        text,
        trigger,
        replacement: '## ',
        cursorAfter: '## '.length,
      );
    case SlashCommandId.todo:
      return _insert(
        text,
        trigger,
        replacement: '- [ ] ',
        cursorAfter: '- [ ] '.length,
      );
    case SlashCommandId.quote:
      return _insert(
        text,
        trigger,
        replacement: '> ',
        cursorAfter: '> '.length,
      );
    case SlashCommandId.codeBlock:
      const replacement = '```\n\n```';
      return _insert(
        text,
        trigger,
        replacement: replacement,
        // 光标落在围栏中间空行。
        cursorAfter: '```\n'.length,
      );
    case SlashCommandId.divider:
      return _insert(
        text,
        trigger,
        replacement: '---',
        cursorAfter: '---'.length,
      );
    case SlashCommandId.insertImage:
      return const SlashCommandResult(kind: SlashCommandKind.requestImage);
    case SlashCommandId.todayDate:
      final now = clock?.call() ?? DateTime.now();
      final date = '${now.year.toString().padLeft(4, '0')}-'
          '${now.month.toString().padLeft(2, '0')}-'
          '${now.day.toString().padLeft(2, '0')}';
      return _insert(
        text,
        trigger,
        replacement: date,
        cursorAfter: date.length,
      );
    case SlashCommandId.aiContinue:
      return const SlashCommandResult(kind: SlashCommandKind.requestAiContinue);
  }
}

SlashCommandResult _insert(
  String text,
  EditorTrigger trigger, {
  required String replacement,
  required int cursorAfter,
}) {
  final start = trigger.start;
  final end = trigger.end;
  final newText = text.replaceRange(start, end, replacement);
  final selection = TextSelection.collapsed(offset: start + cursorAfter);
  return SlashCommandResult(
    kind: SlashCommandKind.insertText,
    newText: newText,
    newSelection: selection,
    insertedText: replacement,
  );
}
