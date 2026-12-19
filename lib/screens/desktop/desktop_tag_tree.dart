import 'package:inkpaper/models/note_model.dart';

/// 桌面左侧导航用的标签树节点（按 `/` 分层，如 `工作/项目A`）。
class DesktopTagNode {
  DesktopTagNode({required this.name, required this.path});

  final String name;

  /// 完整标签路径，如 `工作/项目A`。
  final String path;

  /// 直接打在该完整路径上的笔记数。
  int directCount = 0;

  final Map<String, DesktopTagNode> children = <String, DesktopTagNode>{};

  /// 自身 + 所有子孙标签的笔记数（父标签聚合展示）。
  int get totalCount {
    var sum = directCount;
    for (final child in children.values) {
      sum += child.totalCount;
    }
    return sum;
  }

  List<DesktopTagNode> get sortedChildren {
    final list = children.values.toList();
    list.sort((a, b) {
      final byCount = b.totalCount.compareTo(a.totalCount);
      return byCount != 0 ? byCount : a.name.compareTo(b.name);
    });
    return list;
  }
}

/// 由「标签 → 笔记数」计数表构建多级标签树。
///
/// 例：`{'工作': 1, '工作/项目A': 2}` → 根节点「工作」(totalCount=3)，
/// 其子节点「项目A」(directCount=2)。
List<DesktopTagNode> buildDesktopTagTree(Map<String, int> tagCounts) {
  final roots = <String, DesktopTagNode>{};
  final entries = tagCounts.entries
      .where((e) => e.key.trim().isNotEmpty)
      .toList()
    ..sort((a, b) => a.key.compareTo(b.key));

  for (final entry in entries) {
    final segments = entry.key
        .split('/')
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList(growable: false);
    if (segments.isEmpty) {
      continue;
    }
    var container = roots;
    var path = '';
    DesktopTagNode? node;
    for (var i = 0; i < segments.length; i++) {
      final segment = segments[i];
      path = path.isEmpty ? segment : '$path/$segment';
      node = container.putIfAbsent(
        segment,
        () => DesktopTagNode(name: segment, path: path),
      );
      container = node.children;
    }
    node!.directCount += entry.value;
  }

  final result = roots.values.toList();
  result.sort((a, b) {
    final byCount = b.totalCount.compareTo(a.totalCount);
    return byCount != 0 ? byCount : a.name.compareTo(b.name);
  });
  return result;
}

/// 统计所有笔记的标签计数（使用笔记上已解析好的 `tags` 字段）。
Map<String, int> countNoteTags(Iterable<Note> notes) {
  final counts = <String, int>{};
  for (final note in notes) {
    for (final tag in note.tags) {
      final normalized = tag.trim();
      if (normalized.isEmpty) {
        continue;
      }
      counts[normalized] = (counts[normalized] ?? 0) + 1;
    }
  }
  return counts;
}
