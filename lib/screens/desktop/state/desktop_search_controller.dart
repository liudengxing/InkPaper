import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:inkpaper/models/note_model.dart';
import 'package:inkpaper/services/note_search_pager.dart';

/// 搜索取数函数：由视图壳接入 `AppProvider.searchNotesPage`，Controller 本身
/// 不直接依赖 Provider，方便用 fake 函数做竞态 / 防抖单测。
typedef DesktopSearchFetcher = Future<NoteSearchPage> Function(
  String query, {
  String? afterCreatedAt,
  String? afterId,
});

/// 桌面笔记全文搜索状态：关键词、防抖窗口、序号竞态保护、分页游标与清空逻辑。
///
/// 竞态语义与原 `DesktopShell._searchSeq` 一致：关键词一变就自增序号，
/// 旧查询迟到返回时序号对不上，结果直接丢弃，不会写进新关键词的列表。
class DesktopSearchController extends ChangeNotifier {
  DesktopSearchController({
    this.debounceDuration = const Duration(milliseconds: 220),
  });

  /// 输入防抖窗口（原实现固定 220ms）。
  final Duration debounceDuration;

  Timer? _debounce;
  int _searchSeq = 0;
  bool _disposed = false;

  void _safeNotify() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  String _query = '';
  List<Note> _results = const [];
  List<Note> _resultsSnapshot = const [];
  bool _hasMore = false;
  bool _loading = false;
  String? _nextCreatedAt;
  String? _nextId;

  /// 原始关键词（未 trim）。
  String get query => _query;

  /// trim 后的有效关键词；为空表示不在搜索态。
  String get trimmedQuery => _query.trim();

  /// 是否处于搜索态（关键词非空）。
  bool get isSearching => _query.trim().isNotEmpty;

  /// 当前搜索结果（不可变视图；仅在结果变更时重建快照以保持引用稳定）。
  List<Note> get results => _resultsSnapshot;

  /// 是否还有下一页。
  bool get hasMore => _hasMore;

  /// 是否正在拉取（首页或续页）。
  bool get loading => _loading;

  /// 当前有效查询序号（仅供测试 / 诊断读取）。
  int get searchSeq => _searchSeq;

  /// 输入框变更回调：防抖 220ms 后触发 [runSearch]。
  void onChanged(String value, {required DesktopSearchFetcher fetcher}) {
    final query = value.trim();
    if (query.isEmpty) {
      _debounce?.cancel();
      _searchSeq++;
      if (_query.isNotEmpty || _results.isNotEmpty || _loading || _hasMore) {
        _clearResults();
        _safeNotify();
      }
      return;
    }
    if (query == _query) {
      // 仅增删尾随空白时有效关键词未变，不取消正在进行的防抖也不重复查询。
      return;
    }
    _debounce?.cancel();
    // 旧关键词还在飞的查询结果必须作废；只靠 runSearch 自增序号的话，
    // 防抖窗口里返回的旧结果会被当成新关键词的结果写进列表。
    _query = query;
    _searchSeq++;
    _loading = true;
    _hasMore = false;
    _nextCreatedAt = null;
    _nextId = null;
    // 关键词一变立即通知：防抖窗口内 UI 先反映新关键词与 loading 态，
    // 结果仍保留旧值，直到 Timer 触发 runSearch 后再更新。
    _safeNotify();
    _debounce = Timer(
      debounceDuration,
      () => unawaited(runSearch(reset: true, fetcher: fetcher)),
    );
  }

  /// 清空搜索态（关键词 / 结果 / 分页游标 / 序号一并重置）。
  void clear() {
    _debounce?.cancel();
    _searchSeq++;
    _clearResults();
    _safeNotify();
  }

  /// 执行一次查询；[reset] 为 true 时替换结果，否则追加续页。
  Future<void> runSearch({
    required bool reset,
    required DesktopSearchFetcher fetcher,
  }) async {
    final query = _query.trim();
    if (query.isEmpty || _disposed) {
      return;
    }
    final seq = ++_searchSeq;
    _loading = true;
    _safeNotify();
    try {
      final page = await fetcher(
        query,
        afterCreatedAt: reset ? null : _nextCreatedAt,
        afterId: reset ? null : _nextId,
      );
      if (_disposed || seq != _searchSeq) {
        // 迟到的旧查询结果或已销毁：已被更新的关键词取代，丢弃。
        return;
      }
      _results = reset ? page.notes : [..._results, ...page.notes];
      _resultsSnapshot = List<Note>.unmodifiable(_results);
      _hasMore = page.hasMore;
      _nextCreatedAt = page.nextCreatedAt;
      _nextId = page.nextId;
      _loading = false;
    } on Object {
      if (!_disposed && seq == _searchSeq) {
        _loading = false;
      }
    }
    if (!_disposed && seq == _searchSeq) {
      _safeNotify();
    }
  }

  /// 滚动到底加载下一页（搜索态且仍有更多、不在加载中才触发）。
  void loadMore({required DesktopSearchFetcher fetcher}) {
    if (_hasMore && !_loading) {
      unawaited(runSearch(reset: false, fetcher: fetcher));
    }
  }

  void _clearResults() {
    _query = '';
    _results = const [];
    _resultsSnapshot = const [];
    _hasMore = false;
    _loading = false;
    _nextCreatedAt = null;
    _nextId = null;
  }

  /// 取消挂起的防抖定时器；由视图壳在 dispose 时调用。
  @override
  void dispose() {
    _disposed = true;
    _searchSeq++;
    _debounce?.cancel();
    super.dispose();
  }
}
