import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/models/note_model.dart';
import 'package:inkpaper/screens/desktop/state/desktop_tag_index_controller.dart';

Note _note(String id, List<String> tags) {
  final time = DateTime(2026);
  return Note(
    id: id,
    content: '#${tags.join(' #')} 正文',
    createdAt: time,
    updatedAt: time,
    tags: tags,
  );
}

void main() {
  group('DesktopTagIndexController 标签计数', () {
    test('reload 按可见笔记汇总标签计数', () async {
      final notes = [
        _note('a', ['工作']),
        _note('b', ['工作', '生活']),
        _note('c', ['生活']),
      ];
      final list = List<Note>.from(notes);
      final controller = DesktopTagIndexController(
        fetchVisibleNotes: () async => List<Note>.from(list),
      );
      addTearDown(controller.dispose);

      await controller.reload();

      expect(controller.tagCounts['工作'], 2);
      expect(controller.tagCounts['生活'], 2);
      expect(controller.tagTree.length, 2);
      expect(controller.allVisibleNotes.length, 3);
    });

    test('删除笔记乐观更新后主动重建，计数刷新到最新值', () async {
      final notes = [
        _note('a', ['工作']),
        _note('b', ['工作', '生活']),
      ];
      final list = List<Note>.from(notes);
      final controller = DesktopTagIndexController(
        fetchVisibleNotes: () async => List<Note>.from(list),
      );
      addTearDown(controller.dispose);

      await controller.reload();
      expect(controller.tagCounts['工作'], 2);
      expect(controller.tagCounts['生活'], 1);

      // 模拟乐观删除：底层可见集合先移除，revision 还没 bump，主动重建一次。
      list.removeWhere((note) => note.id == 'b');
      await controller.onOptimisticDelete();

      expect(controller.tagCounts['工作'], 1);
      expect(controller.tagCounts['生活'], null);
    });

    test('重建抛异常时保留旧计数，不清空界面', () async {
      var shouldFail = false;
      final notes = [
        _note('a', ['工作']),
      ];
      final controller = DesktopTagIndexController(
        fetchVisibleNotes: () async {
          if (shouldFail) {
            throw StateError('db down');
          }
          return List<Note>.from(notes);
        },
      );
      addTearDown(controller.dispose);

      await controller.reload();
      expect(controller.tagCounts['工作'], 1);

      shouldFail = true;
      await controller.reload();
      expect(controller.tagCounts['工作'], 1);
    });
  });

  group('DesktopTagIndexController 展开态', () {
    test('toggleExpanded 在展开 / 收起之间切换', () async {
      final controller = DesktopTagIndexController(
        fetchVisibleNotes: () async => [
          _note('a', ['工作']),
        ],
      );
      addTearDown(controller.dispose);
      await controller.reload();

      controller.toggleExpanded('工作');
      expect(controller.expandedTags, contains('工作'));
      controller.toggleExpanded('工作');
      expect(controller.expandedTags, isNot(contains('工作')));
    });

    test('retireTagPrefix 退役旧标签及其子路径的展开态', () async {
      final controller = DesktopTagIndexController(
        fetchVisibleNotes: () async => [
          _note('a', ['工作/子项']),
        ],
      );
      addTearDown(controller.dispose);
      await controller.reload();

      controller.toggleExpanded('工作');
      controller.toggleExpanded('工作/子项');
      controller.retireTagPrefix('工作');

      expect(controller.expandedTags, isEmpty);
    });
  });
}
