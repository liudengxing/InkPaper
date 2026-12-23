import 'dart:async';

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:inkpaper/l10n/app_localizations_simple.dart';
import 'package:inkpaper/models/note_model.dart';
import 'package:inkpaper/providers/app_provider.dart';
import 'package:inkpaper/services/database_service.dart';
import 'package:inkpaper/services/note_search_pager.dart';
import 'package:inkpaper/themes/app_theme.dart';
import 'package:inkpaper/utils/notes_context_builder.dart';
import 'package:inkpaper/utils/time_utils.dart';
import 'package:inkpaper/widgets/note_preview_text.dart';
import 'package:inkpaper/widgets/settings_kit.dart';
import 'package:provider/provider.dart';

/// 「拆成卡片」的源笔记选择页（CARD-01）。
///
/// 只负责「选一条笔记」，不做任何 AI 调用、草稿与保存：确认后把选中的
/// [Note] 通过 `context.pop<Note>(note)` 交回调用方，取消返回 null。
///
/// 列表走游标分页而不是首页的内存窗口 —— 首页只缓存最近 50 条，而拆卡很
/// 可能是想拆一条很早以前的长笔记，所以这里直接查库、按 `(createdAt, id)`
/// 游标往前翻，并复用首页那套搜索。
class NoteCardSplitSourceScreen extends StatefulWidget {
  const NoteCardSplitSourceScreen({super.key});

  /// 每页条数。选源不像搜索结果那样需要一次看到很多，50 条一屏已经够翻。
  static const int pageSize = 50;

  /// 搜索防抖：与首页搜索保持同一手感。
  static const Duration searchDebounce = Duration(milliseconds: 240);

  @override
  State<NoteCardSplitSourceScreen> createState() =>
      _NoteCardSplitSourceScreenState();
}

class _NoteCardSplitSourceScreenState extends State<NoteCardSplitSourceScreen> {
  final TextEditingController _searchController = TextEditingController();
  final ScrollController _scrollController = ScrollController();

  Timer? _searchDebounce;

  /// 当前结果（含「仅附件」这类不可选的条目，它们以禁用态呈现）。
  List<Note> _notes = <Note>[];

  /// 当前选中、并且正在展开查看正文的那条笔记。
  Note? _selected;

  String _query = '';
  bool _isLoadingFirst = true;
  bool _isLoadingMore = false;
  bool _firstLoadFailed = false;
  bool _loadMoreFailed = false;
  bool _hasMore = false;
  String? _cursorCreatedAt;
  String? _cursorId;

  /// 换词/重试会递增：迟到的旧请求回来时直接丢弃，不能覆盖新结果。
  int _requestSeq = 0;

  DatabaseService get _db => context.read<AppProvider>().databaseService;

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
    unawaited(_loadFirst());
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    _searchController.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (!_scrollController.hasClients) {
      return;
    }
    if (_scrollController.position.extentAfter < 400) {
      unawaited(_loadMore());
    }
  }

  // ===== 取数 =====

  Future<NoteSearchPage> _fetchPage({
    String? afterCreatedAt,
    String? afterId,
  }) {
    final query = _query.trim();
    final pending = context.read<AppProvider>().pendingDeletedNoteIds;
    return collectNoteSearchPage(
      fetchRows: (limit, fromCreatedAt, fromId) => query.isEmpty
          ? _db.noteRowsAfter(
              limit: limit,
              afterCreatedAt: fromCreatedAt,
              afterId: fromId,
            )
          : _db.searchNoteRowsAfter(
              query,
              limit: limit,
              afterCreatedAt: fromCreatedAt,
              afterId: fromId,
            ),
      // 可见性只判「没被删」。仅含附件的笔记仍然列出来（禁用态），
      // 好让用户看见「这条为什么不给选」，而不是凭空少一条。
      isVisible: (note) => note.isNormal && !pending.contains(note.id),
      limit: NoteCardSplitSourceScreen.pageSize,
      afterCreatedAt: afterCreatedAt,
      afterId: afterId,
    );
  }

  Future<void> _loadFirst() async {
    final seq = ++_requestSeq;
    setState(() {
      _isLoadingFirst = true;
      // 新一轮首批接管：上一轮可能还有一条续页挂在网络上，它回来时既不能
      // 追加结果，也不能把这里的游标/加载/失败状态改回去。分页状态在开局
      // 就重置成本轮的初始值，旧的续页回来只会在 `seq` 上对不上而被丢掉。
      _isLoadingMore = false;
      _firstLoadFailed = false;
      _loadMoreFailed = false;
      _hasMore = false;
      _cursorCreatedAt = null;
      _cursorId = null;
    });
    // 首批若在下一次绘制前返回，列表会沿用旧滚动位置。新旧首批高度相同时，
    // 留在旧列表底部会让下一次上滑没有位移，从而触发不了续页监听。
    if (_scrollController.hasClients && _scrollController.offset != 0) {
      _scrollController.jumpTo(0);
    }

    try {
      final page = await _fetchPage();
      if (!mounted || seq != _requestSeq) {
        return;
      }
      setState(() {
        _notes = page.notes;
        _hasMore = page.hasMore;
        _cursorCreatedAt = page.nextCreatedAt;
        _cursorId = page.nextId;
        _isLoadingFirst = false;
        _selected = _stillSelectable(_selected, page.notes);
      });
    } on Object catch (e) {
      debugPrint('拆成卡片: 加载笔记失败: $e');
      if (!mounted || seq != _requestSeq) {
        return;
      }
      setState(() {
        _isLoadingFirst = false;
        _firstLoadFailed = true;
      });
    }
  }

  Future<void> _loadMore() async {
    if (_isLoadingMore || _isLoadingFirst || !_hasMore || _loadMoreFailed) {
      return;
    }
    // 游标与关键词都在发请求这一刻定死：防抖窗口里 `_query` 已经是新词而
    // 游标还是上一轮的，那种组合查出来的页既不属于旧轮也不属于新轮。
    final afterCreatedAt = _cursorCreatedAt;
    final afterId = _cursorId;
    if (afterCreatedAt == null || afterId == null) {
      return;
    }
    final seq = _requestSeq;
    final queryAtRequest = _query;
    setState(() => _isLoadingMore = true);

    try {
      final page = await _fetchPage(
        afterCreatedAt: afterCreatedAt,
        afterId: afterId,
      );
      if (!_isStillCurrent(seq, queryAtRequest)) {
        return;
      }
      final known = <String>{for (final note in _notes) note.id};
      setState(() {
        _notes = <Note>[
          ..._notes,
          for (final note in page.notes)
            if (known.add(note.id)) note,
        ];
        _hasMore = page.hasMore;
        _cursorCreatedAt = page.nextCreatedAt;
        _cursorId = page.nextId;
        _isLoadingMore = false;
      });
    } on Object catch (e) {
      debugPrint('拆成卡片: 续页失败: $e');
      if (!_isStillCurrent(seq, queryAtRequest)) {
        return;
      }
      setState(() {
        _isLoadingMore = false;
        _loadMoreFailed = true;
      });
    }
  }

  /// 这条响应还属于当前这一轮吗。
  ///
  /// 换词、重试、重新首批都会让 `_requestSeq` 前进；关键词变了但新一轮首批
  /// 还没跑完时，旧续页回来也不能算数——它带的是旧词的结果。
  bool _isStillCurrent(int seq, String queryAtRequest) {
    if (!mounted || seq != _requestSeq) {
      return false;
    }
    return queryAtRequest == _query;
  }

  /// 换词之后，之前选中的那条如果还在结果里就保留展开状态，否则清掉。
  Note? _stillSelectable(Note? selected, List<Note> notes) {
    if (selected == null) {
      return null;
    }
    for (final note in notes) {
      if (note.id == selected.id) {
        return note;
      }
    }
    return null;
  }

  // ===== 交互 =====

  void _handleQueryChanged(String value) {
    final changed = value.trim() != _query.trim();
    setState(() {
      _query = value;
      if (changed) {
        // 关键词一变，上一轮立刻作废：在飞的续页带着旧词的游标，回来只能
        // 污染新一轮。这里当场把本轮分页状态重置掉，防抖窗口里用户就算
        // 滚到底，也不会拿新关键词配旧游标去发续页。
        _requestSeq++;
        _hasMore = false;
        _cursorCreatedAt = null;
        _cursorId = null;
        _isLoadingMore = false;
        _loadMoreFailed = false;
      }
    });
    _searchDebounce?.cancel();
    _searchDebounce = Timer(
      NoteCardSplitSourceScreen.searchDebounce,
      () => unawaited(_loadFirst()),
    );
  }

  void _clearQuery() {
    _searchDebounce?.cancel();
    _searchController.clear();
    setState(() {
      _query = '';
      _selected = null;
    });
    unawaited(_loadFirst());
  }

  void _toggleSelected(Note note) {
    setState(() => _selected = _selected?.id == note.id ? null : note);
  }

  void _confirm() {
    final selected = _selected;
    if (selected == null) {
      return;
    }
    context.pop<Note>(selected);
  }

  void _cancel() => context.pop();

  // ===== 渲染 =====

  /// 这条笔记去掉图片/附件之后还剩不剩正文。
  ///
  /// 只有附件的笔记拆不出卡片：标题、要点全在文字里，媒体没有可拆的语义。
  static bool canSplit(Note note) =>
      NotesContextBuilder.stripMedia(note.content).isNotEmpty;

  @override
  Widget build(BuildContext context) {
    final isDarkMode = Theme.of(context).brightness == Brightness.dark;
    final backgroundColor =
        isDarkMode ? AppTheme.darkBackgroundColor : AppTheme.backgroundColor;
    final textColor =
        isDarkMode ? AppTheme.darkTextPrimaryColor : AppTheme.textPrimaryColor;
    final secondaryColor = isDarkMode
        ? AppTheme.darkTextSecondaryColor
        : AppTheme.textSecondaryColor;
    final cardColor =
        isDarkMode ? AppTheme.darkSurfaceColor : AppTheme.surfaceColor;
    final l10n = AppLocalizationsSimple.of(context);

    return Scaffold(
      backgroundColor: backgroundColor,
      appBar: AppBar(
        title: Text(
          l10n?.noteCardSplitPickTitle ?? '选一条笔记',
          style: TextStyle(color: textColor, fontSize: 17),
        ),
        centerTitle: true,
        backgroundColor: backgroundColor,
        elevation: 0,
        iconTheme: IconThemeData(color: textColor),
        leading: AppBarNavButton.close(
          context,
          key: const ValueKey('noteCardSplitCancel'),
          tooltip: l10n?.cancel ?? '取消',
          onPressed: _cancel,
        ),
      ),
      body: Column(
        children: [
          _buildHeader(textColor, secondaryColor, l10n),
          Expanded(
            child: _buildBody(
              cardColor: cardColor,
              textColor: textColor,
              secondaryColor: secondaryColor,
              l10n: l10n,
            ),
          ),
        ],
      ),
      bottomNavigationBar: _selected == null
          ? null
          : _buildConfirmBar(textColor, secondaryColor, l10n),
    );
  }

  Widget _buildHeader(
    Color textColor,
    Color secondaryColor,
    AppLocalizationsSimple? l10n,
  ) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            l10n?.noteCardSplitPickHint ?? '选中的笔记会被拆成几张卡片，原笔记不会改动',
            style: TextStyle(fontSize: 12, height: 1.5, color: secondaryColor),
          ),
          const SizedBox(height: 10),
          TextField(
            key: const ValueKey('noteCardSplitSearchField'),
            controller: _searchController,
            onChanged: _handleQueryChanged,
            style: TextStyle(fontSize: 14, color: textColor),
            decoration: InputDecoration(
              hintText: l10n?.noteCardSplitSearchHint ?? '搜索笔记，可以找到很早以前的',
              hintStyle: TextStyle(fontSize: 14, color: secondaryColor),
              prefixIcon:
                  Icon(Icons.search_rounded, size: 18, color: secondaryColor),
              suffixIcon: _query.isEmpty
                  ? null
                  : IconButton(
                      key: const ValueKey('noteCardSplitClearQuery'),
                      tooltip: l10n?.cancel ?? '取消',
                      icon: Icon(
                        Icons.close_rounded,
                        size: 18,
                        color: secondaryColor,
                      ),
                      onPressed: _clearQuery,
                    ),
              isDense: true,
              contentPadding:
                  const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide.none,
              ),
              filled: true,
              fillColor: Theme.of(context).brightness == Brightness.dark
                  ? AppTheme.darkCardColor
                  : Colors.white,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildBody({
    required Color cardColor,
    required Color textColor,
    required Color secondaryColor,
    required AppLocalizationsSimple? l10n,
  }) {
    if (_isLoadingFirst) {
      return const Center(child: CircularProgressIndicator(strokeWidth: 2));
    }
    if (_firstLoadFailed) {
      return _buildMessage(
        icon: Icons.cloud_off_rounded,
        title: l10n?.noteCardSplitLoadFailed ?? '加载笔记失败',
        hint: l10n?.retry ?? '重试',
        secondaryColor: secondaryColor,
        action: TextButton(
          key: const ValueKey('noteCardSplitRetry'),
          onPressed: () => unawaited(_loadFirst()),
          child: Text(l10n?.retry ?? '重试'),
        ),
      );
    }
    if (_notes.isEmpty) {
      return _query.trim().isEmpty
          ? _buildMessage(
              icon: Icons.note_alt_outlined,
              title: l10n?.noteCardSplitEmptyLibrary ?? '还没有笔记可拆',
              hint: l10n?.noteCardSplitEmptyLibraryHint ?? '先写一条带正文的笔记，再回来拆成卡片',
              secondaryColor: secondaryColor,
            )
          : _buildMessage(
              icon: Icons.search_off_rounded,
              title: l10n?.noteCardSplitNoMatch ?? '没有找到可拆的笔记',
              hint: l10n?.noteCardSplitNoMatchHint ?? '换个关键词试试；只有附件的笔记不能拆成卡片',
              secondaryColor: secondaryColor,
            );
    }

    return ListView.builder(
      controller: _scrollController,
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
      itemCount: _notes.length + 1,
      itemBuilder: (context, index) {
        if (index == _notes.length) {
          return _buildFooter(secondaryColor, l10n);
        }
        final note = _notes[index];
        return Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: _buildNoteCard(
            note: note,
            cardColor: cardColor,
            textColor: textColor,
            secondaryColor: secondaryColor,
            l10n: l10n,
          ),
        );
      },
    );
  }

  Widget _buildNoteCard({
    required Note note,
    required Color cardColor,
    required Color textColor,
    required Color secondaryColor,
    required AppLocalizationsSimple? l10n,
  }) {
    final selectable = canSplit(note);
    final isSelected = _selected?.id == note.id;

    return Material(
      color: cardColor,
      borderRadius: BorderRadius.circular(14),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        key: ValueKey('noteCardSplitNote_${note.id}'),
        onTap: selectable ? () => _toggleSelected(note) : null,
        child: Container(
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: isSelected
                  ? AppTheme.primaryColor
                  : (Theme.of(context).brightness == Brightness.dark
                      ? AppTheme.darkDividerColor
                      : AppTheme.dividerColor),
              width: isSelected ? 1.4 : 1,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (selectable)
                // 选中时展开全文，让用户先看清要拆的是什么
                NotePreviewText(
                  content: note.content,
                  maxLines: isSelected ? null : 2,
                  parseLimit: isSelected ? note.content.length : 240,
                  compactBlankLines: !isSelected,
                  style: TextStyle(
                    fontSize: 14,
                    height: 1.6,
                    color: selectable ? textColor : secondaryColor,
                  ),
                )
              else
                Text(
                  l10n?.noteCardSplitAttachmentOnlyHint ??
                      '这条笔记只有附件，没有可以拆成卡片的正文',
                  style: TextStyle(
                    fontSize: 14,
                    height: 1.6,
                    color: secondaryColor,
                  ),
                ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Text(
                    TimeUtils.getRelativeTime(note.displayTime),
                    style: TextStyle(fontSize: 11.5, color: secondaryColor),
                  ),
                  if (!selectable) ...[
                    const SizedBox(width: 8),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 2,
                      ),
                      decoration: BoxDecoration(
                        color: secondaryColor.withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        l10n?.noteCardSplitAttachmentOnly ?? '仅附件',
                        style: TextStyle(fontSize: 10.5, color: secondaryColor),
                      ),
                    ),
                  ],
                  const Spacer(),
                  if (isSelected)
                    Text(
                      l10n?.noteCardSplitSelectedContent ?? '所选笔记正文',
                      style: const TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                        color: AppTheme.primaryColor,
                      ),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildFooter(Color secondaryColor, AppLocalizationsSimple? l10n) {
    if (_loadMoreFailed) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 14),
        child: Center(
          child: TextButton(
            key: const ValueKey('noteCardSplitLoadMoreRetry'),
            onPressed: () {
              setState(() => _loadMoreFailed = false);
              unawaited(_loadMore());
            },
            child: Text(l10n?.retry ?? '重试'),
          ),
        ),
      );
    }
    if (_isLoadingMore) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 16),
        child: Center(
          child: SizedBox(
            width: 22,
            height: 22,
            child: CircularProgressIndicator(strokeWidth: 2.2),
          ),
        ),
      );
    }
    if (_hasMore) {
      return const SizedBox(height: 24);
    }
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 14),
      child: Center(
        child: Text(
          l10n?.noteCardSplitLoadedCount(_notes.length) ??
              '已显示 ${_notes.length} 条',
          style: TextStyle(fontSize: 11.5, color: secondaryColor),
        ),
      ),
    );
  }

  Widget _buildConfirmBar(
    Color textColor,
    Color secondaryColor,
    AppLocalizationsSimple? l10n,
  ) {
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
        child: Row(
          children: [
            Expanded(
              child: OutlinedButton(
                key: const ValueKey('noteCardSplitCancelButton'),
                onPressed: _cancel,
                child: Text(l10n?.cancel ?? '取消'),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              flex: 2,
              child: FilledButton(
                key: const ValueKey('noteCardSplitConfirmButton'),
                onPressed: _confirm,
                child: Text(l10n?.noteCardSplitUseNote ?? '用这条笔记拆卡'),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildMessage({
    required IconData icon,
    required String title,
    required String hint,
    required Color secondaryColor,
    Widget? action,
  }) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 56, color: secondaryColor.withValues(alpha: 0.5)),
            const SizedBox(height: 12),
            Text(
              title,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w500,
                color: secondaryColor,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              hint,
              textAlign: TextAlign.center,
              style:
                  TextStyle(fontSize: 12, height: 1.5, color: secondaryColor),
            ),
            if (action != null) ...[const SizedBox(height: 8), action],
          ],
        ),
      ),
    );
  }
}
