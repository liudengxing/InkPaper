import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/screens/desktop/editor/editor_slash_commands.dart';
import 'package:inkpaper/screens/desktop/editor/editor_trigger_detector.dart';

EditorTrigger _trigger({int start = 0, int end = 3, String query = '标题'}) =>
    EditorTrigger(
      kind: EditorTriggerKind.slash,
      start: start,
      end: end,
      query: query,
    );

void main() {
  group('命令表与过滤', () {
    test('内置命令共 8 项，顺序固定', () {
      final commands = buildSlashCommands();
      expect(commands.length, 8);
      expect(commands.map((c) => c.id), <SlashCommandId>[
        SlashCommandId.heading,
        SlashCommandId.todo,
        SlashCommandId.quote,
        SlashCommandId.codeBlock,
        SlashCommandId.divider,
        SlashCommandId.insertImage,
        SlashCommandId.todayDate,
        SlashCommandId.aiContinue,
      ]);
    });

    test('按中文名称过滤', () {
      expect(filterSlashCommands('待办').single.id, SlashCommandId.todo);
      expect(filterSlashCommands('日期').single.id, SlashCommandId.todayDate);
    });

    test('按关键词（英文）过滤', () {
      expect(
        filterSlashCommands('image').single.id,
        SlashCommandId.insertImage,
      );
      expect(filterSlashCommands('ai').single.id, SlashCommandId.aiContinue);
    });

    test('空查询返回全部；未知词返回空', () {
      expect(filterSlashCommands('').length, 8);
      expect(filterSlashCommands('不存在的命令'), isEmpty);
    });
  });

  group('executeSlashCommand 执行结果', () {
    SlashCommand byId(SlashCommandId id) =>
        buildSlashCommands().firstWhere((c) => c.id == id);

    test('标题 → 插入 `## ` 并把光标放其后', () {
      final result = executeSlashCommand(
        command: byId(SlashCommandId.heading),
        text: '/标题',
        trigger: _trigger(),
      );
      expect(result.kind, SlashCommandKind.insertText);
      expect(result.newText, '## ');
      expect(result.newSelection, const TextSelection.collapsed(offset: 3));
    });

    test('待办 → 插入 `- [ ] `', () {
      final result = executeSlashCommand(
        command: byId(SlashCommandId.todo),
        text: '/待办',
        trigger: _trigger(),
      );
      expect(result.newText, '- [ ] ');
      expect(result.newSelection, const TextSelection.collapsed(offset: 6));
    });

    test('引用 → 插入 `> `', () {
      final result = executeSlashCommand(
        command: byId(SlashCommandId.quote),
        text: '/引用',
        trigger: _trigger(),
      );
      expect(result.newText, '> ');
      expect(result.newSelection, const TextSelection.collapsed(offset: 2));
    });

    test('代码块 → 围栏并定位光标到中间空行', () {
      final result = executeSlashCommand(
        command: byId(SlashCommandId.codeBlock),
        text: '/代码',
        trigger: _trigger(),
      );
      expect(result.newText, '```\n\n```');
      expect(result.newSelection, const TextSelection.collapsed(offset: 4));
    });

    test('分割线 → 插入 `---`', () {
      final result = executeSlashCommand(
        command: byId(SlashCommandId.divider),
        text: '/分割',
        trigger: _trigger(),
      );
      expect(result.newText, '---');
      expect(result.newSelection, const TextSelection.collapsed(offset: 3));
    });

    test('今天日期 → 注入 clock 格式化 YYYY-MM-DD', () {
      final result = executeSlashCommand(
        command: byId(SlashCommandId.todayDate),
        text: '/日期',
        trigger: _trigger(),
        clock: () => DateTime(2026, 5, 9),
      );
      expect(result.newText, '2026-05-09');
    });

    test('插图 → 仅请求回调，不产出文本', () {
      final result = executeSlashCommand(
        command: byId(SlashCommandId.insertImage),
        text: '/插图',
        trigger: _trigger(),
      );
      expect(result.kind, SlashCommandKind.requestImage);
      expect(result.newText, isNull);
      expect(result.newSelection, isNull);
    });

    test('AI 续写 → 仅请求回调，不产出文本', () {
      final result = executeSlashCommand(
        command: byId(SlashCommandId.aiContinue),
        text: '/续写',
        trigger: _trigger(),
      );
      expect(result.kind, SlashCommandKind.requestAiContinue);
      expect(result.newText, isNull);
    });

    test('在正文中间替换触发区间，其余文本保留', () {
      final result = executeSlashCommand(
        command: byId(SlashCommandId.heading),
        text: '前置段落\n/标题\n后续段落',
        trigger: _trigger(start: 5, end: 8),
      );
      expect(result.newText, '前置段落\n## \n后续段落');
      expect(result.newSelection, const TextSelection.collapsed(offset: 8));
    });
  });
}
