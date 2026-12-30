import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:inkpaper/models/note_model.dart';
import 'package:inkpaper/models/sort_order.dart';
import 'package:inkpaper/screens/desktop/desktop_liquid_glass.dart';
import 'package:inkpaper/screens/desktop/desktop_note_text.dart';
import 'package:inkpaper/screens/desktop/desktop_paper.dart';
import 'package:inkpaper/screens/desktop/desktop_style.dart';
import 'package:inkpaper/screens/desktop/list/desktop_batch_action_bar.dart';
import 'package:inkpaper/screens/desktop/list/desktop_filter_bar.dart';
import 'package:inkpaper/utils/todo_parser.dart';
import 'package:inkpaper/widgets/settings_icons.dart';
import 'package:inkpaper/widgets/settings_kit.dart';

/// 中间列：搜索框 + 轻圆角笔记卡片列表。
///
/// 视觉遵循素白工作台规范 v2.0：`listSurface` 底面、10px 圆角纯白卡片、
/// `1px` `noteCardBorder` 细描边、卡片间距 `8px`；选中态使用 `selectedWash`
/// 铺底 + `selectedBorder` 描边。
class DesktopNoteList extends StatefulWidget {
  const DesktopNoteList({
    required this.title,
    required this.notes,
    required this.selectedNoteId,
    required this.searchController,
    required this.searchFocusNode,
    required this.onSearchChanged,
    required this.onClearSearch,
    required this.onSelect,
    required this.onContextMenu,
    required this.onNewNote,
    required this.onLoadMore,
    required this.onRefresh,
    required this.sortOrder,
    required this.onSortChanged,
    super.key,
    this.totalCount,
    this.loading = false,
    this.hasMore = false,
    this.searching = false,
    this.isSearchMode = false,
    this.emptyTitle = '还没有笔记',
    this.emptyHint = '点击「新建笔记」或按 Ctrl+N 开始记录',
    this.searchQuery = '',
    this.multiSelectIds = const <String>{},
    this.filter = const DesktopNoteFilter(),
    this.onFilterChanged,
    this.onCtrlSelect,
    this.onShiftSelect,
    this.onBatchAddTags,
    this.onBatchPin,
    this.onBatchExportMarkdown,
    this.onBatchDelete,
    this.onClearMultiSelect,
    this.onOpenInNewTab,
    this.statusMessage,
  });

  final String title;
  final int? totalCount;
  final List<Note> notes;
  final String? selectedNoteId;
  final TextEditingController searchController;
  final FocusNode searchFocusNode;
  final ValueChanged<String> onSearchChanged;
  final VoidCallback onClearSearch;
  final ValueChanged<Note> onSelect;
  final void Function(Note note, Offset globalPosition) onContextMenu;
  final VoidCallback onNewNote;
  final VoidCallback onLoadMore;
  final VoidCallback onRefresh;
  final SortOrder sortOrder;
  final ValueChanged<SortOrder> onSortChanged;
  final bool loading;
  final bool hasMore;
  final bool searching;
  final bool isSearchMode;
  final String emptyTitle;
  final String emptyHint;

  /// 当前搜索关键词（用于列表标题 / 摘要的命中高亮）。
  final String searchQuery;

  /// 多选集合（`DesktopWorkspaceController.multiSelectIds`）。
  final Set<String> multiSelectIds;

  /// 当前高级筛选条件；[onFilterChanged] 为空时不显示筛选条（独立使用场景）。
  final DesktopNoteFilter filter;
  final ValueChanged<DesktopNoteFilter>? onFilterChanged;

  /// `Ctrl+Click` / `Shift+Click` 多选回调；为空时退化为普通单击。
  final ValueChanged<Note>? onCtrlSelect;
  final ValueChanged<Note>? onShiftSelect;

  /// 批量操作回调（底部批量操作条）。
  final ValueChanged<Set<String>>? onBatchAddTags;
  final ValueChanged<Set<String>>? onBatchPin;
  final ValueChanged<Set<String>>? onBatchExportMarkdown;
  final ValueChanged<Set<String>>? onBatchDelete;
  final VoidCallback? onClearMultiSelect;

  /// 中键点击笔记项：在新标签页打开。
  final ValueChanged<Note>? onOpenInNewTab;

  /// 一次性内联状态提示（批量操作结果等），为空不显示。
  final String? statusMessage;

  @override
  State<DesktopNoteList> createState() => _DesktopNoteListState();
}

class _DesktopNoteListState extends State<DesktopNoteList> {
  final ScrollController _scrollController = ScrollController();
  final ValueNotifier<bool> _showTopFade = ValueNotifier<bool>(false);
  bool _filtersExpanded = false;
  bool _lastShowFilters = false;
  bool _lastHasActiveIndicator = false;
  bool _lastSearchEmpty = true;

  bool get _shouldShowFilters =>
      _filtersExpanded ||
      widget.searchFocusNode.hasFocus ||
      widget.searchController.text.isNotEmpty ||
      !widget.filter.isEmpty ||
      widget.isSearchMode;

  bool get _hasActiveFilterOrQuery =>
      widget.filter.activeFilterCount > 0 ||
      widget.searchController.text.isNotEmpty;

  void _syncSearchStateSnapshot() {
    _lastShowFilters = _shouldShowFilters;
    _lastHasActiveIndicator = _hasActiveFilterOrQuery;
    _lastSearchEmpty = widget.searchController.text.isEmpty;
  }

  @override
  void initState() {
    super.initState();
    _syncSearchStateSnapshot();
    _scrollController.addListener(_onScroll);
    widget.searchFocusNode.addListener(_onSearchStateChanged);
    widget.searchController.addListener(_onSearchStateChanged);
  }

  @override
  void didUpdateWidget(covariant DesktopNoteList oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.searchFocusNode != widget.searchFocusNode) {
      oldWidget.searchFocusNode.removeListener(_onSearchStateChanged);
      widget.searchFocusNode.addListener(_onSearchStateChanged);
    }
    if (oldWidget.searchController != widget.searchController) {
      oldWidget.searchController.removeListener(_onSearchStateChanged);
      widget.searchController.addListener(_onSearchStateChanged);
    }
    _syncSearchStateSnapshot();
  }

  @override
  void dispose() {
    widget.searchFocusNode.removeListener(_onSearchStateChanged);
    widget.searchController.removeListener(_onSearchStateChanged);
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    _showTopFade.dispose();
    super.dispose();
  }

  void _onSearchStateChanged() {
    if (!mounted) {
      return;
    }
    final nextShowFilters = _shouldShowFilters;
    final nextHasActive = _hasActiveFilterOrQuery;
    final nextEmpty = widget.searchController.text.isEmpty;
    if (nextShowFilters == _lastShowFilters &&
        nextHasActive == _lastHasActiveIndicator &&
        nextEmpty == _lastSearchEmpty) {
      return;
    }
    _lastShowFilters = nextShowFilters;
    _lastHasActiveIndicator = nextHasActive;
    _lastSearchEmpty = nextEmpty;
    setState(() {});
  }

  void _toggleFilters() {
    final currentlyVisible = _shouldShowFilters;
    setState(() {
      _filtersExpanded = !currentlyVisible;
    });
    if (currentlyVisible && widget.searchFocusNode.hasFocus) {
      widget.searchFocusNode.unfocus();
    }
  }

  void _onScroll() {
    if (!_scrollController.hasClients) {
      return;
    }
    final position = _scrollController.position;
    final wantsTopFade = position.pixels > 4;
    if (_showTopFade.value != wantsTopFade) {
      _showTopFade.value = wantsTopFade;
    }
    if (position.extentAfter < 360 && !widget.loading && widget.hasMore) {
      widget.onLoadMore();
    }
  }

  @override
  Widget build(BuildContext context) {
    final isGlass = DesktopTokens.isLiquidGlass(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final hasBatch = widget.multiSelectIds.isNotEmpty &&
        widget.onBatchDelete != null &&
        widget.onClearMultiSelect != null;

    if (isGlass) {
      // macOS Tahoe Apple Notes 风格：中栏直接平铺于干净底色，顶部仅放一条无框超薄毛玻璃吸顶栏，
      // 滚动时列表行顺滑从玻璃底下穿过，杜绝圆角盒套圆角盒的多层厚重感。
      final filterExtra = _shouldShowFilters
          ? (widget.onFilterChanged != null ? 124.0 : 48.0)
          : 0.0;
      final statusExtra = widget.statusMessage != null ? 28.0 : 0.0;
      final topInset = 54.0 + filterExtra + statusExtra;

      return ColoredBox(
        color: Colors.transparent,
        child: Stack(
          fit: StackFit.expand,
          children: <Widget>[
            Positioned.fill(
              child: _buildList(
                context,
                topInset: topInset,
                bottomInset: hasBatch ? 68 : 20,
              ),
            ),
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: LiquidGlassFrostedStrip(
                tintColor:
                    isDark ? const Color(0x7817191F) : const Color(0x78FFFFFF),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: <Widget>[
                    _buildHeader(context),
                    ClipRect(
                      child: AnimatedAlign(
                        duration: const Duration(milliseconds: 180),
                        curve: Curves.easeOutCubic,
                        alignment: Alignment.topCenter,
                        heightFactor: _shouldShowFilters ? 1.0 : 0.0,
                        child: IgnorePointer(
                          ignoring: !_shouldShowFilters,
                          child: ExcludeSemantics(
                            excluding: !_shouldShowFilters,
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: <Widget>[
                                _buildSearchField(context),
                                if (widget.onFilterChanged != null)
                                  Padding(
                                    padding: const EdgeInsets.fromLTRB(
                                      10,
                                      0,
                                      10,
                                      8,
                                    ),
                                    child: DesktopFilterBar(
                                      filter: widget.filter,
                                      onChanged: widget.onFilterChanged!,
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                    if (widget.statusMessage != null) _buildStatusRow(context),
                  ],
                ),
              ),
            ),
            if (hasBatch)
              Positioned(
                left: 8,
                right: 8,
                bottom: 8,
                child: DesktopBatchActionBar(
                  selectedIds: widget.multiSelectIds,
                  totalCount: widget.totalCount,
                  onAddTags: widget.onBatchAddTags ?? (_) {},
                  onPin: widget.onBatchPin ?? (_) {},
                  onExportMarkdown: widget.onBatchExportMarkdown ?? (_) {},
                  onDelete: widget.onBatchDelete!,
                  onClearSelection: widget.onClearMultiSelect!,
                ),
              ),
          ],
        ),
      );
    }

    return ColoredBox(
      color: DesktopTokens.listSurface(context),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _buildHeader(context),
          ClipRect(
            child: AnimatedAlign(
              duration: const Duration(milliseconds: 180),
              curve: Curves.easeOutCubic,
              alignment: Alignment.topCenter,
              heightFactor: _shouldShowFilters ? 1.0 : 0.0,
              child: IgnorePointer(
                ignoring: !_shouldShowFilters,
                child: ExcludeSemantics(
                  excluding: !_shouldShowFilters,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _buildSearchField(context),
                      if (widget.onFilterChanged != null)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(10, 0, 10, 6),
                          child: DesktopFilterBar(
                            filter: widget.filter,
                            onChanged: widget.onFilterChanged!,
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          DesktopTokens.hairlineDivider(context),
          if (widget.statusMessage != null) _buildStatusRow(context),
          Expanded(child: _buildList(context)),
          if (hasBatch)
            DesktopBatchActionBar(
              selectedIds: widget.multiSelectIds,
              totalCount: widget.totalCount,
              onAddTags: widget.onBatchAddTags ?? (_) {},
              onPin: widget.onBatchPin ?? (_) {},
              onExportMarkdown: widget.onBatchExportMarkdown ?? (_) {},
              onDelete: widget.onBatchDelete!,
              onClearSelection: widget.onClearMultiSelect!,
            ),
        ],
      ),
    );
  }

  Widget _buildStatusRow(BuildContext context) {
    final muted = DesktopTokens.muted(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 6, 16, 6),
      child: Text(
        widget.statusMessage!,
        maxLines: 2,
        overflow: TextOverflow.ellipsis,
        style: DesktopText.meta(context).copyWith(color: muted),
      ),
    );
  }

  Widget _buildHeader(BuildContext context) {
    final count = widget.totalCount;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 12, 10, 8),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final isCompactHeader = constraints.maxWidth < 224;
          return Row(
            children: [
              Expanded(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.baseline,
                  textBaseline: TextBaseline.alphabetic,
                  children: [
                    Flexible(
                      child: Text(
                        widget.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: DesktopText.title(context).copyWith(
                          fontSize: 16.5,
                        ),
                      ),
                    ),
                    if (count != null) ...[
                      const SizedBox(width: 6),
                      Text(
                        '$count 篇',
                        style: DesktopText.rowMeta(context).copyWith(
                          fontSize: 12,
                          color: DesktopTokens.muted(context),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              if (DesktopTokens.isLiquidGlass(context))
                LiquidGlassRefractionPill(
                  borderRadius: DesktopLiquidGlassTokens.pillRadius,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 2),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        _FilterToggleButton(
                          expanded: _shouldShowFilters,
                          hasActiveIndicator: _hasActiveFilterOrQuery,
                          onTap: _toggleFilters,
                        ),
                        if (!widget.isSearchMode)
                          DesktopPaperMenuButton<SortOrder>(
                            tooltip: '排序方式',
                            glyph: SettingsGlyph.sort,
                            size: 28,
                            iconSize: 16,
                            entries: [
                              const DesktopPaperMenuHeader<SortOrder>('排序方式'),
                              const DesktopPaperMenuDivider<SortOrder>(),
                              DesktopPaperMenuItem(
                                value: SortOrder.updated,
                                label: '最近编辑',
                                glyph: SettingsGlyph.editNote,
                                selected: widget.sortOrder == SortOrder.updated,
                              ),
                              DesktopPaperMenuItem(
                                value: SortOrder.newest,
                                label: '最新创建',
                                glyph: SettingsGlyph.draft,
                                selected: widget.sortOrder == SortOrder.newest,
                              ),
                              DesktopPaperMenuItem(
                                value: SortOrder.oldest,
                                label: '最早创建',
                                glyph: SettingsGlyph.clock,
                                selected: widget.sortOrder == SortOrder.oldest,
                              ),
                              DesktopPaperMenuItem(
                                value: SortOrder.updatedOldest,
                                label: '最久未编辑',
                                glyph: SettingsGlyph.history,
                                selected:
                                    widget.sortOrder == SortOrder.updatedOldest,
                              ),
                            ],
                            onSelected: widget.onSortChanged,
                          ),
                      ],
                    ),
                  ),
                )
              else ...[
                _FilterToggleButton(
                  expanded: _shouldShowFilters,
                  hasActiveIndicator: _hasActiveFilterOrQuery,
                  onTap: _toggleFilters,
                ),
                if (!widget.isSearchMode)
                  DesktopPaperMenuButton<SortOrder>(
                    tooltip: '排序方式',
                    glyph: SettingsGlyph.sort,
                    size: 28,
                    iconSize: 16,
                    entries: [
                      const DesktopPaperMenuHeader<SortOrder>('排序方式'),
                      const DesktopPaperMenuDivider<SortOrder>(),
                      DesktopPaperMenuItem(
                        value: SortOrder.updated,
                        label: '最近编辑',
                        glyph: SettingsGlyph.editNote,
                        selected: widget.sortOrder == SortOrder.updated,
                      ),
                      DesktopPaperMenuItem(
                        value: SortOrder.newest,
                        label: '最新创建',
                        glyph: SettingsGlyph.draft,
                        selected: widget.sortOrder == SortOrder.newest,
                      ),
                      DesktopPaperMenuItem(
                        value: SortOrder.oldest,
                        label: '最早创建',
                        glyph: SettingsGlyph.clock,
                        selected: widget.sortOrder == SortOrder.oldest,
                      ),
                      DesktopPaperMenuItem(
                        value: SortOrder.updatedOldest,
                        label: '最久未编辑',
                        glyph: SettingsGlyph.history,
                        selected: widget.sortOrder == SortOrder.updatedOldest,
                      ),
                    ],
                    onSelected: widget.onSortChanged,
                  ),
              ],
              const SizedBox(width: 6),
              _NewNoteHeaderButton(
                compact: isCompactHeader,
                onTap: widget.onNewNote,
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildSearchField(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final accent = DesktopTokens.accent(context);
    final isGlass = DesktopTokens.isLiquidGlass(context);
    final borderRadius = BorderRadius.circular(isGlass ? 999 : 8);
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 0, 10, 8),
      child: SizedBox(
        height: 34,
        child: TextField(
          controller: widget.searchController,
          focusNode: widget.searchFocusNode,
          textInputAction: TextInputAction.search,
          onChanged: widget.onSearchChanged,
          style: TextStyle(
            fontSize: 13.5,
            height: 1.3,
            color: colors.onSurface,
          ),
          cursorColor: accent,
          decoration: InputDecoration(
            isDense: true,
            filled: true,
            fillColor: isGlass
                ? DesktopTokens.contentCardSurface(context)
                : DesktopTokens.noteCardSurface(context),
            hoverColor: Colors.transparent,
            hintText: '搜索笔记（Ctrl+F）',
            hintStyle: DesktopText.meta(context).copyWith(fontSize: 12.5),
            prefixIcon: Padding(
              padding: const EdgeInsets.only(left: 10, right: 6),
              child: SettingsIcon(
                SettingsGlyph.search,
                size: 15,
                color: DesktopTokens.faint(context),
              ),
            ),
            prefixIconConstraints: const BoxConstraints(
              minWidth: 30,
              minHeight: 20,
            ),
            suffixIcon: widget.searchController.text.isEmpty
                ? null
                : Padding(
                    padding: const EdgeInsets.only(right: 4),
                    child: DesktopPaperIconButton(
                      tooltip: '清除搜索 (Esc)',
                      glyph: SettingsGlyph.close,
                      size: 24,
                      iconSize: 13,
                      onTap: widget.onClearSearch,
                    ),
                  ),
            suffixIconConstraints: const BoxConstraints(
              minWidth: 28,
              minHeight: 24,
            ),
            contentPadding: const EdgeInsets.symmetric(vertical: 8),
            border: OutlineInputBorder(
              borderRadius: borderRadius,
              borderSide: BorderSide(
                color: DesktopTokens.noteCardBorder(context),
              ),
            ),
            enabledBorder: OutlineInputBorder(
              borderRadius: borderRadius,
              borderSide: BorderSide(
                color: DesktopTokens.noteCardBorder(context),
              ),
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: borderRadius,
              borderSide: BorderSide(color: accent, width: 1.2),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildList(
    BuildContext context, {
    double topInset = 10,
    double bottomInset = 10,
  }) {
    if (widget.notes.isEmpty) {
      if (widget.loading || widget.searching) {
        return Center(
          child: SizedBox(
            width: 20,
            height: 20,
            child: CircularProgressIndicator(
              strokeWidth: 1.8,
              color: DesktopTokens.accent(context),
            ),
          ),
        );
      }
      return _EmptyList(title: widget.emptyTitle, hint: widget.emptyHint);
    }

    final items = widget.notes;
    final isGlass = DesktopTokens.isLiquidGlass(context);
    final showFooter = widget.hasMore || widget.loading || widget.searching;
    final listView = ListView.builder(
      controller: _scrollController,
      padding: EdgeInsets.fromLTRB(
        10,
        topInset,
        10,
        isGlass ? bottomInset : 10,
      ),
      itemCount: items.length + (showFooter ? 1 : 0),
      itemBuilder: (context, index) {
        if (index >= items.length) {
          return const Padding(
            padding: EdgeInsets.symmetric(vertical: 14),
            child: Center(
              child: SizedBox(
                width: 16,
                height: 16,
                child: CircularProgressIndicator(strokeWidth: 1.6),
              ),
            ),
          );
        }
        final note = items[index];
        final isSelected = note.id == widget.selectedNoteId ||
            widget.multiSelectIds.contains(note.id);
        final nextSelected = index + 1 < items.length &&
            (items[index + 1].id == widget.selectedNoteId ||
                widget.multiSelectIds.contains(items[index + 1].id));
        return Padding(
          padding: EdgeInsets.only(
            bottom: index == items.length - 1 ? 0 : (isGlass ? 2 : 8),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              _NoteListTile(
                key: ValueKey('desktop-note-tile-${note.id}'),
                note: note,
                selected: note.id == widget.selectedNoteId,
                multiSelected: widget.multiSelectIds.contains(note.id),
                searchQuery: widget.searchQuery,
                onTap: () => widget.onSelect(note),
                onCtrlTap: widget.onCtrlSelect == null
                    ? null
                    : () => widget.onCtrlSelect!(note),
                onShiftTap: widget.onShiftSelect == null
                    ? null
                    : () => widget.onShiftSelect!(note),
                onSecondaryTap: (position) =>
                    widget.onContextMenu(note, position),
                onMiddleClick: widget.onOpenInNewTab == null
                    ? null
                    : () => widget.onOpenInNewTab!(note),
              ),
              if (isGlass &&
                  index < items.length - 1 &&
                  !isSelected &&
                  !nextSelected)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  child: Container(
                    height: 1,
                    color: DesktopTokens.hairline(context),
                  ),
                ),
            ],
          ),
        );
      },
    );
    if (!isGlass) {
      return listView;
    }
    return ValueListenableBuilder<bool>(
      valueListenable: _showTopFade,
      child: listView,
      builder: (context, showTopFade, child) => ShaderMask(
        shaderCallback: (bounds) => LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: showTopFade
              ? const <Color>[
                  Colors.transparent,
                  Colors.white,
                  Colors.white,
                  Colors.transparent,
                ]
              : const <Color>[
                  Colors.white,
                  Colors.white,
                  Colors.transparent,
                ],
          stops: showTopFade
              ? const <double>[0.0, 0.018, 0.94, 1.0]
              : const <double>[0.0, 0.94, 1.0],
        ).createShader(bounds),
        blendMode: BlendMode.dstIn,
        child: child,
      ),
    );
  }
}

/// 列表头部筛选展开按钮：带 6px 强调色激活指示点。
class _FilterToggleButton extends StatelessWidget {
  const _FilterToggleButton({
    required this.expanded,
    required this.hasActiveIndicator,
    required this.onTap,
  });

  final bool expanded;
  final bool hasActiveIndicator;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Stack(
      clipBehavior: Clip.none,
      children: [
        DesktopPaperIconButton(
          tooltip: '搜索与筛选',
          glyph: SettingsGlyph.filter,
          size: 28,
          iconSize: 16,
          selected: expanded,
          onTap: onTap,
        ),
        if (hasActiveIndicator)
          Positioned(
            right: 4,
            top: 4,
            child: IgnorePointer(
              child: Container(
                width: 6,
                height: 6,
                decoration: BoxDecoration(
                  color: DesktopTokens.accent(context),
                  shape: BoxShape.circle,
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// 列表头部主行动按钮：「+ 新建笔记」实心青墨绿圆角按钮。
class _NewNoteHeaderButton extends StatelessWidget {
  const _NewNoteHeaderButton({
    required this.onTap,
    this.compact = false,
  });

  final VoidCallback onTap;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final accent = DesktopTokens.accent(context);
    final onAccent = DesktopTokens.onAccent(context);
    final isGlass = DesktopTokens.isLiquidGlass(context);
    final borderRadius = BorderRadius.circular(
      isGlass ? DesktopLiquidGlassTokens.pillRadius : 8,
    );
    return Tooltip(
      message: '新建笔记 (Ctrl+N)',
      waitDuration: const Duration(milliseconds: 450),
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: DecoratedBox(
          decoration: isGlass
              ? BoxDecoration(
                  borderRadius: borderRadius,
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: <Color>[
                      Color.alphaBlend(
                        Colors.white.withValues(alpha: 0.22),
                        accent,
                      ),
                      accent,
                    ],
                  ),
                  border: Border.all(
                    color: Colors.white.withValues(alpha: 0.42),
                  ),
                  boxShadow: <BoxShadow>[
                    BoxShadow(
                      color: accent.withValues(alpha: 0.28),
                      blurRadius: 12,
                      offset: const Offset(0, 4),
                    ),
                  ],
                )
              : const BoxDecoration(),
          child: Material(
            color: isGlass ? Colors.transparent : accent,
            borderRadius: borderRadius,
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: onTap,
              hoverColor: onAccent.withValues(alpha: 0.10),
              focusColor: onAccent.withValues(alpha: 0.14),
              borderRadius: borderRadius,
              child: SizedBox(
                height: 28,
                child: Padding(
                  padding: EdgeInsets.symmetric(
                    horizontal: compact ? 7 : (isGlass ? 11 : 9),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      SettingsIcon(
                        SettingsGlyph.plus,
                        size: 14,
                        color: onAccent,
                      ),
                      if (!compact) ...[
                        const SizedBox(width: 4),
                        Text(
                          '新建笔记',
                          maxLines: 1,
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            height: 1.2,
                            color: onAccent,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _EmptyList extends StatelessWidget {
  const _EmptyList({required this.title, required this.hint});

  final String title;
  final String hint;

  @override
  Widget build(BuildContext context) {
    return DesktopEmptyState(
      glyph: SettingsGlyph.draft,
      title: title,
      hint: hint,
    );
  }
}

class _NoteListTile extends StatefulWidget {
  const _NoteListTile({
    required this.note,
    required this.selected,
    required this.onTap,
    required this.onSecondaryTap,
    super.key,
    this.multiSelected = false,
    this.searchQuery = '',
    this.onCtrlTap,
    this.onShiftTap,
    this.onMiddleClick,
  });

  final Note note;
  final bool selected;

  /// 是否位于批量多选集合中（与当前编辑焦点 [selected] 区分）。
  final bool multiSelected;

  /// 搜索关键词：非空时标题与摘要命中片段高亮。
  final String searchQuery;
  final VoidCallback onTap;
  final ValueChanged<Offset> onSecondaryTap;
  final VoidCallback? onCtrlTap;
  final VoidCallback? onShiftTap;
  final VoidCallback? onMiddleClick;

  @override
  State<_NoteListTile> createState() => _NoteListTileState();
}

class _NoteListTileState extends State<_NoteListTile> {
  bool _hovered = false;
  final ValueNotifier<Offset?> _hoverPos = ValueNotifier<Offset?>(null);
  String? _cachedContent;
  String _cachedTitle = '无标题';
  String _cachedSnippet = '';
  int _cachedTodoTotal = 0;
  int _cachedTodoPending = 0;
  int _cachedTodoCompleted = 0;

  @override
  void dispose() {
    _hoverPos.dispose();
    super.dispose();
  }

  void _ensureContentMetrics(String content) {
    if (_cachedContent == content) {
      return;
    }
    _cachedContent = content;
    _cachedTitle = DesktopNoteText.titleOf(content);
    _cachedSnippet = DesktopNoteText.snippetOf(content);
    final todos = TodoParser.countTodos(content);
    _cachedTodoTotal = todos['total'] ?? 0;
    _cachedTodoPending = todos['pending'] ?? 0;
    _cachedTodoCompleted = todos['completed'] ?? 0;
  }

  @override
  Widget build(BuildContext context) {
    final accent = DesktopTokens.accent(context);
    final note = widget.note;
    _ensureContentMetrics(note.content);
    final selected = widget.selected;
    final multiSelected = widget.multiSelected;
    final highlighted = selected || multiSelected;
    final query = widget.searchQuery.trim();
    final title = _cachedTitle;
    final snippet = _cachedSnippet;
    final titleStyle = DesktopText.rowTitle(context, selected: selected);
    final snippetStyle = DesktopText.rowSnippet(context);
    final hasTodo = _cachedTodoTotal > 0;
    final pending = _cachedTodoPending;
    final completed = _cachedTodoCompleted;
    final tags = note.tags;

    final isGlass = DesktopTokens.isLiquidGlass(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final cardColor = highlighted
        ? DesktopTokens.selectedWash(context)
        : _hovered
            ? (isGlass
                ? (isDark
                    ? DesktopDarkLiquidGlassTokens.noteCardHoverSurface
                    : DesktopLiquidGlassTokens.noteCardHoverSurface)
                : Color.alphaBlend(
                    DesktopTokens.hover(context),
                    DesktopTokens.noteCardSurface(context),
                  ))
            : DesktopTokens.noteCardSurface(context);
    final borderColor = highlighted
        ? DesktopTokens.selectedBorder(context)
        : _hovered
            ? (isGlass
                ? (isDark
                    ? Colors.white.withValues(alpha: 0.14)
                    : Colors.black.withValues(alpha: 0.06))
                : Theme.of(context)
                    .colorScheme
                    .onSurface
                    .withValues(alpha: 0.16))
            : (isGlass
                ? Colors.transparent
                : DesktopTokens.noteCardBorder(context));
    final cardRadius = BorderRadius.circular(
      isGlass ? DesktopLiquidGlassTokens.cardRadius : 10,
    );
    final glassGradient = isGlass && highlighted
        ? LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: isDark
                ? <Color>[
                    const Color(0xFF252934),
                    const Color(0xFF21252F),
                  ]
                : <Color>[
                    Colors.white,
                    const Color(0xFFFAFBFC),
                  ],
          )
        : null;
    final cardShadow = isGlass && highlighted
        ? (isDark
            ? DesktopDarkLiquidGlassTokens.selectedCardShadow
            : DesktopLiquidGlassTokens.selectedCardShadow)
        : null;

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (event) {
        if (isGlass) {
          _hoverPos.value = event.localPosition;
        }
        setState(() => _hovered = true);
      },
      onHover:
          isGlass ? (event) => _hoverPos.value = event.localPosition : null,
      onExit: (_) {
        _hoverPos.value = null;
        setState(() => _hovered = false);
      },
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () {
          final keyboard = HardwareKeyboard.instance;
          if (keyboard.isControlPressed || keyboard.isMetaPressed) {
            final ctrl = widget.onCtrlTap;
            if (ctrl != null) {
              ctrl();
              return;
            }
          }
          if (keyboard.isShiftPressed) {
            final shift = widget.onShiftTap;
            if (shift != null) {
              shift();
              return;
            }
          }
          widget.onTap();
        },
        onSecondaryTapDown: (details) =>
            widget.onSecondaryTap(details.globalPosition),
        onTertiaryTapDown: widget.onMiddleClick == null
            ? null
            : (_) => widget.onMiddleClick!(),
        child: CustomPaint(
          foregroundPainter: isGlass && highlighted
              ? _NoteCardCursorRimPainter(
                  cursorNotifier: _hoverPos,
                  radius: DesktopLiquidGlassTokens.cardRadius,
                  isDark: isDark,
                )
              : null,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 120),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            decoration: BoxDecoration(
              color: cardColor,
              gradient: glassGradient,
              borderRadius: cardRadius,
              border: Border.all(color: borderColor),
              boxShadow: cardShadow,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    if (note.isPinned)
                      Padding(
                        padding: const EdgeInsets.only(right: 5),
                        child: SettingsIcon(
                          SettingsGlyph.pin,
                          size: 13,
                          color: accent,
                        ),
                      ),
                    Expanded(
                      child: Text.rich(
                        TextSpan(
                          children: highlightSearchTerms(
                            title,
                            query,
                            baseStyle: titleStyle,
                            highlightStyle: titleStyle.copyWith(
                              color: accent,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
                if (snippet.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text.rich(
                      TextSpan(
                        children: highlightSearchTerms(
                          snippet,
                          query,
                          baseStyle: snippetStyle,
                          highlightStyle: snippetStyle.copyWith(
                            color: accent,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(
                        DesktopNoteText.formatTime(note.updatedAt),
                        style: DesktopText.rowMeta(context),
                      ),
                      if (hasTodo)
                        _MiniBadge(
                          glyph: pending == 0
                              ? SettingsGlyph.checkCircle
                              : SettingsGlyph.checklist,
                          text: pending == 0
                              ? '完成 $completed/$completed'
                              : '$pending 待办',
                          color: pending == 0
                              ? SettingsPalette.subtitle(context)
                              : accent,
                        ),
                      for (final tag in tags.take(2))
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: DesktopTokens.tagPillBg(context),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(
                            '#$tag',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: DesktopText.rowMeta(context).copyWith(
                              color: isGlass
                                  ? DesktopTokens.inkSecondary(context)
                                  : accent,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                      if (tags.length > 2)
                        Text(
                          '+${tags.length - 2}',
                          style: DesktopText.rowMeta(context),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _NoteCardCursorRimPainter extends CustomPainter {
  _NoteCardCursorRimPainter({
    required this.cursorNotifier,
    required this.radius,
    required this.isDark,
  }) : super(repaint: cursorNotifier);

  final ValueNotifier<Offset?> cursorNotifier;
  final double radius;
  final bool isDark;

  @override
  void paint(Canvas canvas, Size size) {
    final cursor = cursorNotifier.value;
    if (cursor == null || size.isEmpty) {
      return;
    }
    final rect = Rect.fromLTWH(0.6, 0.6, size.width - 1.2, size.height - 1.2);
    final superellipse =
        RSuperellipse.fromRectAndRadius(rect, Radius.circular(radius));
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.4
      ..shader = RadialGradient(
        center: Alignment(
          (cursor.dx / size.width) * 2 - 1,
          (cursor.dy / size.height) * 2 - 1,
        ),
        radius: 0.9,
        colors: <Color>[
          Colors.white.withValues(alpha: isDark ? 0.56 : 1.0),
          Colors.white.withValues(alpha: isDark ? 0.16 : 0.36),
          Colors.white.withValues(alpha: 0),
        ],
        stops: const <double>[0.0, 0.48, 1.0],
      ).createShader(rect);
    canvas.drawRSuperellipse(superellipse, paint);
  }

  @override
  bool shouldRepaint(covariant _NoteCardCursorRimPainter oldDelegate) =>
      oldDelegate.radius != radius ||
      oldDelegate.isDark != isDark ||
      oldDelegate.cursorNotifier != cursorNotifier;
}

class _MiniBadge extends StatelessWidget {
  const _MiniBadge({
    required this.glyph,
    required this.text,
    required this.color,
  });

  final SettingsGlyph glyph;
  final String text;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        SettingsIcon(glyph, size: 12, color: color),
        const SizedBox(width: 3),
        Text(
          text,
          style: DesktopText.rowMeta(context).copyWith(color: color),
        ),
      ],
    );
  }
}
