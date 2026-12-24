// ============================================================================
// WP-10 · 回收站 / 待办中心纯函数测试
// 覆盖：剩余天数计算、按笔记分组顺序、状态与标签筛选。
// ============================================================================

import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/screens/desktop/views/desktop_todo_view.dart';
import 'package:inkpaper/screens/desktop/views/desktop_trash_view.dart';

void main() {
  group('trashRemainingDays', () {
    final now = DateTime(2026, 12, 24, 12);

    test('deletedAt 为 null 时返回 null', () {
      expect(trashRemainingDays(null, now, 30), isNull);
    });

    test('保留期内返回剩余天数', () {
      final deletedAt = now.subtract(const Duration(days: 5));
      expect(trashRemainingDays(deletedAt, now, 30), 25);
    });

    test('已到期时返回 0，不出现负数', () {
      final deletedAt = now.subtract(const Duration(days: 31));
      expect(trashRemainingDays(deletedAt, now, 30), 0);
    });
  });

  group('groupTodosByNote', () {
    final entries = <DesktopTodoEntry>[
      const DesktopTodoEntry(
        noteId: 'n1',
        noteTitle: '笔记一',
        todoText: '买牛奶',
        lineIndex: 2,
        checked: false,
        tagLabels: <String>['生活'],
      ),
      const DesktopTodoEntry(
        noteId: 'n2',
        noteTitle: '笔记二',
        todoText: '写周报',
        lineIndex: 5,
        checked: true,
        tagLabels: <String>['工作'],
      ),
      const DesktopTodoEntry(
        noteId: 'n1',
        noteTitle: '笔记一',
        todoText: '健身',
        lineIndex: 8,
        checked: false,
        tagLabels: <String>['生活'],
      ),
    ];

    test('按笔记聚合，保留首次出现顺序', () {
      final groups = groupTodosByNote(entries);

      expect(groups.map((g) => g.noteId).toList(), <String>['n1', 'n2']);
      expect(groups.first.entries.length, 2);
      expect(groups[1].entries.length, 1);
    });

    test('分组标题与标签取自首条条目', () {
      final groups = groupTodosByNote(entries);

      expect(groups.first.noteTitle, '笔记一');
      expect(groups.first.tagLabels, <String>['生活']);
    });

    test('完成进度计数正确', () {
      final groups = groupTodosByNote(entries);

      expect(groups.first.pendingCount, 2);
      expect(groups.first.completedCount, 0);
      expect(groups[1].completedCount, 1);
    });
  });

  group('applyTodoFilters', () {
    final entries = <DesktopTodoEntry>[
      const DesktopTodoEntry(
        noteId: 'n1',
        noteTitle: '笔记一',
        todoText: '待办一',
        lineIndex: 1,
        checked: false,
        tagLabels: <String>['生活'],
      ),
      const DesktopTodoEntry(
        noteId: 'n1',
        noteTitle: '笔记一',
        todoText: '已办一',
        lineIndex: 3,
        checked: true,
        tagLabels: <String>['工作'],
      ),
      const DesktopTodoEntry(
        noteId: 'n2',
        noteTitle: '笔记二',
        todoText: '待办二',
        lineIndex: 2,
        checked: false,
        tagLabels: <String>['工作'],
      ),
    ];

    test('全部状态返回所有条目', () {
      final result = applyTodoFilters(
        entries,
        DesktopTodoStatusFilter.all,
        null,
      );
      expect(result.length, 3);
    });

    test('未完成只返回未勾选条目', () {
      final result = applyTodoFilters(
        entries,
        DesktopTodoStatusFilter.pending,
        null,
      );
      expect(result.map((e) => e.todoText).toList(), <String>['待办一', '待办二']);
    });

    test('已完成只返回已勾选条目', () {
      final result = applyTodoFilters(
        entries,
        DesktopTodoStatusFilter.completed,
        null,
      );
      expect(result.map((e) => e.todoText).toList(), <String>['已办一']);
    });

    test('按标签过滤，标签为空时不参与过滤', () {
      final byTag = applyTodoFilters(
        entries,
        DesktopTodoStatusFilter.all,
        '工作',
      );
      expect(byTag.map((e) => e.noteId).toList(), <String>['n1', 'n2']);

      final cleared =
          applyTodoFilters(entries, DesktopTodoStatusFilter.all, '');
      expect(cleared.length, 3);
    });

    test('状态与标签组合过滤', () {
      final result = applyTodoFilters(
        entries,
        DesktopTodoStatusFilter.pending,
        '工作',
      );
      expect(result.map((e) => e.todoText).toList(), <String>['待办二']);
    });
  });
}
