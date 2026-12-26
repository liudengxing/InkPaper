import 'package:inkpaper/models/note_model.dart';
import 'package:inkpaper/screens/desktop/desktop_nav_panel.dart';
import 'package:inkpaper/utils/home_tag_filter.dart';
import 'package:inkpaper/utils/tag_path_utils.dart';
import 'package:inkpaper/utils/todo_parser.dart';

/// 按当前分区 / 标签 / 搜索态计算中间栏可见笔记列表（纯函数，便于单测）。
List<Note> desktopVisibleNotes({
  required List<Note> notes,
  required DesktopSection section,
  required String trimmedQuery,
  required List<Note> searchResults,
  String? activeTag,
  Set<String> hiddenTags = const <String>{},
}) {
  if (trimmedQuery.isNotEmpty) {
    return searchResults;
  }
  switch (section) {
    case DesktopSection.all:
      return filterNotesByHiddenTags(notes, hiddenTags);
    case DesktopSection.recent:
      final sorted = [...notes]
        ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
      return filterNotesByHiddenTags(sorted, hiddenTags)
          .take(60)
          .toList(growable: false);
    case DesktopSection.pinned:
      return notes.where((note) => note.isPinned).toList(growable: false);
    case DesktopSection.todo:
      return notes
          .where(
            (note) => (TodoParser.countTodos(note.content)['pending'] ?? 0) > 0,
          )
          .toList(growable: false);
    case DesktopSection.tag:
      final tag = activeTag;
      if (tag == null) {
        return notes;
      }
      return notes.where((note) {
        final tags = note.tags.isNotEmpty
            ? note.tags
            : Note.extractTagsFromContent(note.content);
        return tags.any((t) => tagPathMatches(t, tag));
      }).toList(growable: false);
  }
}

/// 中间栏标题（搜索态由列表连接器覆盖为「搜索」）。
String desktopSectionTitle(DesktopSection section, String? activeTag) {
  switch (section) {
    case DesktopSection.all:
      return '全部笔记';
    case DesktopSection.recent:
      return '最近笔记';
    case DesktopSection.pinned:
      return '置顶笔记';
    case DesktopSection.todo:
      return '待办';
    case DesktopSection.tag:
      return activeTag == null ? '标签' : '#$activeTag';
  }
}

/// 各分区空态主文案。
String desktopEmptyTitle(DesktopSection section) {
  switch (section) {
    case DesktopSection.all:
      return '还没有笔记';
    case DesktopSection.recent:
      return '还没有最近笔记';
    case DesktopSection.pinned:
      return '还没有置顶笔记';
    case DesktopSection.todo:
      return '没有未完成的待办';
    case DesktopSection.tag:
      return '这个标签下还没有笔记';
  }
}
