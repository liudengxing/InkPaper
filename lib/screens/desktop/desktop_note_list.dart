import 'package:flutter/material.dart';
import 'package:inkpaper/models/note_model.dart';
import 'package:inkpaper/models/sort_order.dart';
import 'package:inkpaper/screens/desktop/desktop_note_text.dart';
import 'package:inkpaper/screens/desktop/desktop_style.dart';
import 'package:inkpaper/utils/todo_parser.dart';

/// 中间列：搜索框 + 笔记列表。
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

  @override
  State<DesktopNoteList> createState() => _DesktopNoteListState();
}

class _DesktopNoteListState extends State<DesktopNoteList> {
  final ScrollController _scrollController = ScrollController();

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
  }

  @override
  void dispose() {
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (!_scrollController.hasClients) {
      return;
    }
    final position = _scrollController.position;
    if (position.extentAfter < 360 && !widget.loading && widget.hasMore) {
      widget.onLoadMore();
    }
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return DecoratedBox(
      decoration: DesktopTokens.paneDivider(context),
      child: ColoredBox(
        color: scheme.surface,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _buildHeader(context),
            _buildSearchField(context),
            const Divider(height: 1),
            Expanded(child: _buildList(context)),
          ],
        ),
      ),
    );
  }

  Widget _buildHeader(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final count = widget.totalCount;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 6, 6),
      child: Row(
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
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w700,
                          fontSize: 16,
                        ),
                  ),
                ),
                if (count != null) ...[
                  const SizedBox(width: 8),
                  Text(
                    '$count 篇',
                    style: DesktopText.meta(context).copyWith(fontSize: 12),
                  ),
                ],
              ],
            ),
          ),
          if (!widget.isSearchMode)
            PopupMenuButton<SortOrder>(
              tooltip: '排序方式',
              padding: EdgeInsets.zero,
              iconSize: 18,
              icon:
                  Icon(Icons.swap_vert_rounded, color: scheme.onSurfaceVariant),
              initialValue: widget.sortOrder,
              onSelected: widget.onSortChanged,
              itemBuilder: (context) => const [
                PopupMenuItem(value: SortOrder.updated, child: Text('最近编辑')),
                PopupMenuItem(value: SortOrder.newest, child: Text('最新创建')),
                PopupMenuItem(value: SortOrder.oldest, child: Text('最早创建')),
                PopupMenuItem(
                    value: SortOrder.updatedOldest, child: Text('最久未编辑')),
              ],
            ),
          IconButton(
            tooltip: '刷新列表 (F5)',
            iconSize: 18,
            visualDensity: VisualDensity.compact,
            onPressed: widget.loading ? null : widget.onRefresh,
            icon: Icon(Icons.refresh_rounded, color: scheme.onSurfaceVariant),
          ),
          Tooltip(
            message: '新建笔记 (Ctrl+N)',
            child: IconButton(
              iconSize: 20,
              visualDensity: VisualDensity.compact,
              onPressed: widget.onNewNote,
              icon:
                  Icon(Icons.add_circle_outline_rounded, color: scheme.primary),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSearchField(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 2, 12, 10),
      child: SizedBox(
        height: 36,
        child: TextField(
          controller: widget.searchController,
          focusNode: widget.searchFocusNode,
          textInputAction: TextInputAction.search,
          onChanged: widget.onSearchChanged,
          style: const TextStyle(fontSize: 13.5),
          decoration: InputDecoration(
            isDense: true,
            hintText: '搜索笔记（Ctrl+F）',
            hintStyle: DesktopText.meta(context).copyWith(fontSize: 13),
            filled: true,
            fillColor: scheme.surfaceContainerHighest.withValues(alpha: 0.45),
            prefixIcon: Icon(
              Icons.search_rounded,
              size: 18,
              color: scheme.onSurfaceVariant,
            ),
            prefixIconConstraints: const BoxConstraints(minWidth: 34),
            suffixIcon: widget.searchController.text.isEmpty
                ? null
                : IconButton(
                    tooltip: '清除搜索 (Esc)',
                    iconSize: 16,
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints.tightFor(width: 32),
                    onPressed: widget.onClearSearch,
                    icon: Icon(Icons.close_rounded,
                        color: scheme.onSurfaceVariant),
                  ),
            contentPadding: const EdgeInsets.symmetric(vertical: 8),
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(8),
              borderSide: BorderSide.none,
            ),
            enabledBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(8),
              borderSide: BorderSide(color: Theme.of(context).dividerColor),
            ),
            focusedBorder: OutlineInputBorder(
              borderRadius: BorderRadius.circular(8),
              borderSide: BorderSide(color: scheme.primary, width: 1.2),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildList(BuildContext context) {
    if (widget.notes.isEmpty) {
      if (widget.loading || widget.searching) {
        return const Center(
          child: SizedBox(
            width: 22,
            height: 22,
            child: CircularProgressIndicator(strokeWidth: 2.2),
          ),
        );
      }
      return _EmptyList(title: widget.emptyTitle, hint: widget.emptyHint);
    }

    final items = widget.notes;
    final showFooter = widget.hasMore || widget.loading || widget.searching;
    return ListView.builder(
      controller: _scrollController,
      padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 6),
      itemCount: items.length + (showFooter ? 1 : 0),
      itemBuilder: (context, index) {
        if (index >= items.length) {
          return const Padding(
            padding: EdgeInsets.symmetric(vertical: 14),
            child: Center(
              child: SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            ),
          );
        }
        final note = items[index];
        return _NoteListTile(
          key: ValueKey('desktop-note-tile-${note.id}'),
          note: note,
          selected: note.id == widget.selectedNoteId,
          onTap: () => widget.onSelect(note),
          onSecondaryTap: (position) => widget.onContextMenu(note, position),
        );
      },
    );
  }
}

class _EmptyList extends StatelessWidget {
  const _EmptyList({required this.title, required this.hint});

  final String title;
  final String hint;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.inbox_outlined,
              size: 34,
              color: scheme.onSurfaceVariant.withValues(alpha: 0.5),
            ),
            const SizedBox(height: 10),
            Text(
              title,
              textAlign: TextAlign.center,
              style: DesktopText.body(context).copyWith(
                fontWeight: FontWeight.w600,
                color: scheme.onSurface.withValues(alpha: 0.78),
              ),
            ),
            const SizedBox(height: 4),
            Text(
              hint,
              textAlign: TextAlign.center,
              style: DesktopText.meta(context).copyWith(fontSize: 12.5),
            ),
          ],
        ),
      ),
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
  });

  final Note note;
  final bool selected;
  final VoidCallback onTap;
  final ValueChanged<Offset> onSecondaryTap;

  @override
  State<_NoteListTile> createState() => _NoteListTileState();
}

class _NoteListTileState extends State<_NoteListTile> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final note = widget.note;
    final title = DesktopNoteText.titleOf(note.content);
    final snippet = DesktopNoteText.snippetOf(note.content);
    final todos = TodoParser.countTodos(note.content);
    final hasTodo = (todos['total'] ?? 0) > 0;
    final pending = todos['pending'] ?? 0;
    final completed = todos['completed'] ?? 0;
    final tags = note.tags;

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onTap,
        onSecondaryTapDown: (details) =>
            widget.onSecondaryTap(details.globalPosition),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 90),
          margin: const EdgeInsets.only(bottom: 2),
          padding: const EdgeInsets.fromLTRB(11, 9, 10, 9),
          decoration: BoxDecoration(
            color: widget.selected
                ? desktopSelectedColor(context)
                : _hovered
                    ? desktopHoverColor(context)
                    : Colors.transparent,
            borderRadius: BorderRadius.circular(DesktopTokens.tileRadius),
            border: widget.selected
                ? Border.all(color: scheme.primary.withValues(alpha: 0.35))
                : null,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  if (note.isPinned)
                    Padding(
                      padding: const EdgeInsets.only(right: 4),
                      child: Icon(
                        Icons.push_pin_rounded,
                        size: 13,
                        color: scheme.primary,
                      ),
                    ),
                  Expanded(
                    child: Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 14,
                        height: 1.3,
                        fontWeight: FontWeight.w600,
                        color: scheme.onSurface
                            .withValues(alpha: widget.selected ? 1 : 0.92),
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Text(
                    DesktopNoteText.formatTime(note.updatedAt),
                    style: DesktopText.meta(context).copyWith(fontSize: 11),
                  ),
                ],
              ),
              if (snippet.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 3),
                  child: Text(
                    snippet,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: DesktopText.meta(context).copyWith(
                      fontSize: 12.5,
                      height: 1.45,
                      color: scheme.onSurfaceVariant.withValues(alpha: 0.9),
                    ),
                  ),
                ),
              if (tags.isNotEmpty || hasTodo)
                Padding(
                  padding: const EdgeInsets.only(top: 6),
                  child: Row(
                    children: [
                      if (hasTodo)
                        Padding(
                          padding: const EdgeInsets.only(right: 6),
                          child: _MiniBadge(
                            icon: pending == 0
                                ? Icons.task_alt_rounded
                                : Icons.checklist_rounded,
                            text: pending == 0
                                ? '待办完成 $completed/$completed'
                                : '$pending 项待办',
                            color: pending == 0
                                ? scheme.onSurfaceVariant
                                : scheme.primary,
                          ),
                        ),
                      Expanded(
                        child: Wrap(
                          spacing: 4,
                          runSpacing: 2,
                          children: [
                            for (final tag in tags.take(3))
                              Text(
                                '#$tag',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: DesktopText.meta(context).copyWith(
                                  fontSize: 11.5,
                                  color: scheme.primary.withValues(alpha: 0.9),
                                ),
                              ),
                            if (tags.length > 3)
                              Text(
                                '+${tags.length - 3}',
                                style: DesktopText.meta(context)
                                    .copyWith(fontSize: 11.5),
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _MiniBadge extends StatelessWidget {
  const _MiniBadge(
      {required this.icon, required this.text, required this.color});

  final IconData icon;
  final String text;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon, size: 12, color: color),
        const SizedBox(width: 2),
        Text(
          text,
          style:
              DesktopText.meta(context).copyWith(fontSize: 11.5, color: color),
        ),
      ],
    );
  }
}
