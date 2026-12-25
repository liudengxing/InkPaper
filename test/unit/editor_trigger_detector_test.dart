import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/screens/desktop/editor/editor_trigger_detector.dart';

void main() {
  const detector = EditorTriggerDetector();

  group('`#` 标签触发检测', () {
    test('行首 `#` 触发，区间与查询正确', () {
      const text = '#工作';
      final trigger = detector.detectTagTrigger(
        text,
        const TextSelection.collapsed(offset: text.length),
      );
      expect(trigger, isNotNull);
      expect(trigger!.start, 0);
      expect(trigger.end, text.length);
      expect(trigger.query, '工作');
      expect(trigger.kind, EditorTriggerKind.tag);
    });

    test('空白后的 `#` 触发', () {
      const text = '记录 #项目A';
      final trigger = detector.detectTagTrigger(
        text,
        const TextSelection.collapsed(offset: text.length),
      );
      expect(trigger, isNotNull);
      expect(trigger!.start, 3);
      expect(trigger.query, '项目A');
    });

    test('支持多级标签 `父/子`', () {
      const text = '#工作/项目A';
      final trigger = detector.detectTagTrigger(
        text,
        const TextSelection.collapsed(offset: text.length),
      );
      expect(trigger, isNotNull);
      expect(trigger!.query, '工作/项目A');
    });

    test('`#` 后首个字符为空白时不触发', () {
      const text = '# ';
      final trigger = detector.detectTagTrigger(
        text,
        const TextSelection.collapsed(offset: text.length),
      );
      expect(trigger, isNull);
    });

    test('`#` 后直接跟另一个 `#` 时不触发', () {
      const text = '##tag';
      final trigger = detector.detectTagTrigger(
        text,
        const TextSelection.collapsed(offset: text.length),
      );
      expect(trigger, isNull);
    });

    test('标签区间内出现空白视为已闭合，不触发', () {
      const text = '#工作 笔记';
      final trigger = detector.detectTagTrigger(
        text,
        const TextSelection.collapsed(offset: text.length),
      );
      expect(trigger, isNull);
    });

    test('标签区间内出现中文标点视为已闭合', () {
      const text = '#工作，';
      final trigger = detector.detectTagTrigger(
        text,
        const TextSelection.collapsed(offset: text.length),
      );
      expect(trigger, isNull);
    });

    test('`#` 前是非空白字符（行内片段）不触发', () {
      const text = '你好#工作';
      final trigger = detector.detectTagTrigger(
        text,
        const TextSelection.collapsed(offset: text.length),
      );
      expect(trigger, isNull);
    });

    test('非折叠选区不触发', () {
      const text = '#工作';
      final trigger = detector.detectTagTrigger(
        text,
        const TextSelection(baseOffset: 0, extentOffset: 2),
      );
      expect(trigger, isNull);
    });
  });

  group('`/` 斜杠命令触发检测', () {
    test('行首 `/` 触发', () {
      const text = '/标题';
      final trigger = detector.detectSlashTrigger(
        text,
        const TextSelection.collapsed(offset: text.length),
      );
      expect(trigger, isNotNull);
      expect(trigger!.start, 0);
      expect(trigger.query, '标题');
      expect(trigger.kind, EditorTriggerKind.slash);
    });

    test('允许前导空格 / 制表符', () {
      const text = '  /todo';
      final trigger = detector.detectSlashTrigger(
        text,
        const TextSelection.collapsed(offset: text.length),
      );
      expect(trigger, isNotNull);
      expect(trigger!.start, 2);
      expect(trigger.query, 'todo');
    });

    test('行内非开头的 `/` 不触发', () {
      const text = '正文 /todo';
      final trigger = detector.detectSlashTrigger(
        text,
        const TextSelection.collapsed(offset: text.length),
      );
      expect(trigger, isNull);
    });

    test('查询区间内出现空白视为已闭合', () {
      const text = '/标题 续';
      final trigger = detector.detectSlashTrigger(
        text,
        const TextSelection.collapsed(offset: text.length),
      );
      expect(trigger, isNull);
    });

    test('裸 `/` 以空查询触发', () {
      const text = '/';
      final trigger = detector.detectSlashTrigger(
        text,
        const TextSelection.collapsed(offset: text.length),
      );
      expect(trigger, isNotNull);
      expect(trigger!.query, '');
    });
  });

  group('综合 detect', () {
    test('同一位置优先识别斜杠命令', () {
      const text = '/标题';
      final trigger = detector.detect(
        text,
        const TextSelection.collapsed(offset: text.length),
      );
      expect(trigger!.kind, EditorTriggerKind.slash);
    });

    test('无触发返回 null', () {
      expect(
        detector.detect('普通正文', const TextSelection.collapsed(offset: 4)),
        isNull,
      );
    });
  });
}
