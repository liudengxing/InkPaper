import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:inkpaper/models/note_model.dart';
import 'package:inkpaper/screens/desktop/desktop_tag_tree.dart';
import 'package:inkpaper/services/database_service.dart';
import 'package:inkpaper/utils/tag_path_utils.dart';

/// 可见笔记取数函数：由视图壳接入 `AppProvider.getAllVisibleNotes`，
/// Controller 不直接持有 Provider，便于单测注入内存列表。
typedef DesktopVisibleNotesFetcher = Future<List<Note>> Function();

/// 桌面标签索引状态：基于全量可见笔记异步维护标签计数与展开集合。
///
/// 监听 `DatabaseService.notesRevision`；删除笔记是「软删除 + 乐观更新」，
/// revision 要等提交删除时才 bump，所以删除后还要显式调 [onOptimisticDelete]
/// 主动重建一次，左侧计数才不会停在删除前的旧值。
class DesktopTagIndexController extends ChangeNotifier {
  DesktopTagIndexController({required this.fetchVisibleNotes});

  /// 拉取当前全量可见笔记（待删除集合已排除）。
  final DesktopVisibleNotesFetcher fetchVisibleNotes;

  Map<String, int> _tagCounts = const {};
  List<DesktopTagNode> _tagTree = const <DesktopTagNode>[];
  List<Note> _allVisibleNotes = const <Note>[];
  int _revision = -1;
  bool _loading = false;
  bool _reloadPending = false;
  bool _disposed = false;
  final Set<String> _expandedTags = {};
  Set<String> _expandedTagsSnapshot = const <String>{};

  void _refreshExpandedSnapshot() {
    _expandedTagsSnapshot = Set<String>.unmodifiable(_expandedTags);
  }

  void _safeNotify() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  /// 标签 → 笔记数 计数表（不可变视图）。
  Map<String, int> get tagCounts => _tagCounts;

  /// 最近一次加载的全量可见笔记（不可变视图，供标签视图突破分页窗口过滤）。
  List<Note> get allVisibleNotes => _allVisibleNotes;

  /// 当前展开的标签路径集合（不可变视图）。
  Set<String> get expandedTags => _expandedTagsSnapshot;

  /// 是否正在重建索引。
  bool get isLoading => _loading;

  /// 由计数表构建并缓存的多级标签树。
  List<DesktopTagNode> get tagTree => _tagTree;

  /// 笔记 revision 变化后排一次重建；未初始化或上一轮尚未收尾时不重复排队。
  void refreshIfRevisionChanged(
    int currentRevision, {
    required bool isInitialized,
  }) {
    if (_disposed ||
        _loading ||
        currentRevision == _revision ||
        !isInitialized) {
      return;
    }
    scheduleMicrotask(() {
      if (!_disposed) {
        unawaited(reload());
      }
    });
  }

  /// 乐观删除后主动重建（revision 还没 bump 的窗口内用）。
  Future<void> onOptimisticDelete() => reload();

  /// 重建标签计数；上一轮仍在等数据库时记下待办，收尾后用最新数据再跑一次。
  Future<void> reload() async {
    if (_disposed) {
      return;
    }
    if (_loading) {
      _reloadPending = true;
      return;
    }
    _loading = true;
    final revision = DatabaseService.notesRevision;
    _safeNotify();
    try {
      final all = await fetchVisibleNotes();
      if (_disposed) {
        return;
      }
      _allVisibleNotes = List<Note>.unmodifiable(all);
      final counts = countNoteTags(all);
      _tagCounts = Map<String, int>.unmodifiable(counts);
      _tagTree = buildDesktopTagTree(counts);
      _revision = revision;
      // 首次加载默认展开顶层标签，便于看到多级结构。
      if (_expandedTags.isEmpty && _tagTree.isNotEmpty) {
        var added = false;
        for (final root in _tagTree) {
          if (root.children.isNotEmpty) {
            _expandedTags.add(root.path);
            added = true;
          }
        }
        if (added) {
          _refreshExpandedSnapshot();
        }
      }
    } on Object {
      // 重建失败：保留旧计数，不清空界面。
    } finally {
      _loading = false;
      if (!_disposed && _reloadPending) {
        _reloadPending = false;
        unawaited(reload());
      }
    }
    _safeNotify();
  }

  /// 展开 / 收起某个标签路径。
  void toggleExpanded(String path) {
    if (!_expandedTags.remove(path)) {
      _expandedTags.add(path);
    }
    _refreshExpandedSnapshot();
    _safeNotify();
  }

  /// 展开某个标签的全部上级路径（选中子标签时调用）。
  void expandParents(List<String> parentPaths) {
    final before = _expandedTags.length;
    _expandedTags.addAll(parentPaths);
    if (_expandedTags.length != before) {
      _refreshExpandedSnapshot();
      _safeNotify();
    }
  }

  /// 标签被重命名 / 删除后：退役旧路径及其子路径的展开态。
  void retireTagPrefix(String path) {
    final before = _expandedTags.length;
    _expandedTags.removeWhere(
      (tag) => tag == path || tag.startsWith('$path/'),
    );
    if (_expandedTags.length != before) {
      _refreshExpandedSnapshot();
      _safeNotify();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _reloadPending = false;
    super.dispose();
  }

  /// 某标签路径是否还存在于当前计数表（按层级前缀匹配）。
  bool tagExists(String tag) => _tagCounts.keys.any(
        (existing) => tagPathMatches(existing, tag),
      );
}
