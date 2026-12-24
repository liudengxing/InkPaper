import 'package:flutter/material.dart';
import 'package:inkpaper/models/note_model.dart';
import 'package:inkpaper/models/sort_order.dart';
import 'package:inkpaper/providers/app_provider.dart';
import 'package:inkpaper/screens/desktop/desktop_nav_panel.dart';
import 'package:inkpaper/screens/desktop/desktop_note_list.dart';
import 'package:inkpaper/screens/desktop/shell/desktop_note_visibility.dart';
import 'package:inkpaper/screens/desktop/state/desktop_search_controller.dart';
import 'package:inkpaper/screens/desktop/state/desktop_workspace_controller.dart';
import 'package:inkpaper/services/note_search_pager.dart';
import 'package:provider/provider.dart';

/// 列表订阅的 Provider 切片：笔记集合、排序、加载态与是否还有更多。
class _ListSlice {
  const _ListSlice({
    required this.notes,
    required this.totalNotes,
    required this.sortOrder,
    required this.isLoading,
    required this.hasMore,
  });

  final List<Note> notes;
  final int totalNotes;
  final SortOrder sortOrder;
  final bool isLoading;
  final bool hasMore;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is _ListSlice &&
          identical(other.notes, notes) &&
          other.totalNotes == totalNotes &&
          other.sortOrder == sortOrder &&
          other.isLoading == isLoading &&
          other.hasMore == hasMore;

  @override
  int get hashCode =>
      Object.hash(notes, totalNotes, sortOrder, isLoading, hasMore);
}

/// 把 [DesktopNoteList] 接到状态层：可见列表由纯函数按分区 / 标签 / 搜索态
/// 计算，Provider 侧只通过 Selector 订阅切片。
class DesktopNoteListConnector extends StatelessWidget {
  const DesktopNoteListConnector({
    required this.searchController,
    required this.searchFocusNode,
    required this.onSelect,
    required this.onContextMenu,
    required this.onNewNote,
    required this.onLoadMore,
    required this.onRefresh,
    super.key,
  });

  final TextEditingController searchController;
  final FocusNode searchFocusNode;
  final ValueChanged<Note> onSelect;
  final void Function(Note note, Offset globalPosition) onContextMenu;
  final VoidCallback onNewNote;
  final VoidCallback onLoadMore;
  final VoidCallback onRefresh;

  @override
  Widget build(BuildContext context) {
    return Consumer2<DesktopWorkspaceController, DesktopSearchController>(
      builder: (context, workspace, search, _) {
        return Selector<AppProvider, _ListSlice>(
          selector: (_, provider) => _ListSlice(
            notes: provider.notes,
            totalNotes: provider.totalNotesCount,
            sortOrder: provider.sortOrder,
            isLoading: provider.isLoading,
            hasMore: provider.hasMoreData,
          ),
          builder: (context, slice, _) {
            final visible = desktopVisibleNotes(
              notes: slice.notes,
              section: workspace.section,
              activeTag: workspace.activeTag,
              trimmedQuery: search.trimmedQuery,
              searchResults: search.results,
            );
            final isSearch = search.isSearching;
            Future<NoteSearchPage> fetcher(
              String query, {
              String? afterCreatedAt,
              String? afterId,
            }) =>
                context.read<AppProvider>().searchNotesPage(
                      query,
                      afterCreatedAt: afterCreatedAt,
                      afterId: afterId,
                    );

            return DesktopNoteList(
              title: isSearch
                  ? '搜索'
                  : desktopSectionTitle(workspace.section, workspace.activeTag),
              totalCount: isSearch
                  ? search.results.length
                  : workspace.section == DesktopSection.all
                      ? slice.totalNotes
                      : visible.length,
              notes: visible,
              selectedNoteId:
                  workspace.creatingDraft ? null : workspace.selectedNoteId,
              searchController: searchController,
              searchFocusNode: searchFocusNode,
              onSearchChanged: (value) =>
                  search.onChanged(value, fetcher: fetcher),
              onClearSearch: () {
                search.clear();
                if (searchController.text.isNotEmpty) {
                  searchController.clear();
                }
                searchFocusNode.requestFocus();
              },
              onSelect: onSelect,
              onContextMenu: onContextMenu,
              onNewNote: onNewNote,
              onLoadMore: onLoadMore,
              onRefresh: onRefresh,
              sortOrder: slice.sortOrder,
              onSortChanged: (order) =>
                  context.read<AppProvider>().setSortOrder(order),
              loading: isSearch ? search.loading : slice.isLoading,
              hasMore: isSearch ? search.hasMore : slice.hasMore,
              searching: search.loading,
              isSearchMode: isSearch,
              emptyTitle: isSearch
                  ? '没有找到匹配「${search.trimmedQuery}」的笔记'
                  : desktopEmptyTitle(workspace.section),
              emptyHint: isSearch
                  ? '换个关键词试试，支持标题、正文与 #标签 的全文搜索'
                  : '点击「新建笔记」或按 Ctrl+N 开始记录',
            );
          },
        );
      },
    );
  }
}
