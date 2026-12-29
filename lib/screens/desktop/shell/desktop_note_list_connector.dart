import 'dart:async';
import 'dart:convert' show utf8;
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show setEquals;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:inkpaper/models/note_model.dart';
import 'package:inkpaper/models/sort_order.dart';
import 'package:inkpaper/providers/app_provider.dart';
import 'package:inkpaper/screens/desktop/desktop_nav_panel.dart';
import 'package:inkpaper/screens/desktop/desktop_note_list.dart';
import 'package:inkpaper/screens/desktop/desktop_note_text.dart';
import 'package:inkpaper/screens/desktop/list/desktop_filter_bar.dart';
import 'package:inkpaper/screens/desktop/list/desktop_list_keyboard.dart';
import 'package:inkpaper/screens/desktop/shell/desktop_note_visibility.dart';
import 'package:inkpaper/screens/desktop/state/desktop_search_controller.dart';
import 'package:inkpaper/screens/desktop/state/desktop_tag_index_controller.dart';
import 'package:inkpaper/screens/desktop/state/desktop_workspace_controller.dart';
import 'package:inkpaper/services/note_search_pager.dart';
import 'package:inkpaper/utils/home_tag_filter.dart';
import 'package:inkpaper/utils/note_sorting_helper.dart';
import 'package:inkpaper/widgets/settings_icons.dart';
import 'package:inkpaper/widgets/settings_kit.dart';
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
/// 计算，再叠加 WP-09 的高级筛选（图片 / 待办 / 置顶 / 时间范围），并接上
/// 列表键盘导航（↑/↓/Enter/Delete/Ctrl+A）、Ctrl/Shift 多选与底部批量操作条。
class DesktopNoteListConnector extends StatefulWidget {
  const DesktopNoteListConnector({
    required this.searchController,
    required this.searchFocusNode,
    required this.onSelect,
    required this.onContextMenu,
    required this.onNewNote,
    required this.onLoadMore,
    required this.onRefresh,
    this.onOpenInNewTab,
    this.flushEditor,
    super.key,
  });

  final TextEditingController searchController;
  final FocusNode searchFocusNode;
  final ValueChanged<Note> onSelect;
  final void Function(Note note, Offset globalPosition) onContextMenu;
  final VoidCallback onNewNote;
  final VoidCallback onLoadMore;
  final VoidCallback onRefresh;

  /// 中键点击 / 右键「在新标签页打开」。
  final ValueChanged<Note>? onOpenInNewTab;

  /// 批量写库操作前刷新编辑器未保存正文。
  final Future<void> Function()? flushEditor;

  @override
  State<DesktopNoteListConnector> createState() =>
      _DesktopNoteListConnectorState();
}

class _DesktopNoteListConnectorState extends State<DesktopNoteListConnector> {
  final FocusNode _listFocusNode = FocusNode(debugLabel: 'desktop-note-list');

  DesktopNoteFilter _filter = const DesktopNoteFilter();

  /// Shift+Click 连续区间选的锚点 id（`DesktopWorkspaceController` 未持久化锚点）。
  String? _anchorId;

  /// 批量操作的一次性内联提示（2.5 秒自动消失，不用底部横条）。
  String? _statusMessage;
  Timer? _statusTimer;

  /// 最近一次渲染的可见（经筛选）笔记，供键盘回调读取顺序与查找对象。
  List<Note> _renderedNotes = const <Note>[];

  // 列表排序/筛选结果缓存：仅在数据源、分区、标签、排序、搜索结果、屏蔽标签或筛选条件变化时重算，
  // 选中/切换笔记或多选变更时直接复用，避免 5,000 篇大库点击切笔记反复全量排序与过滤。
  List<Note>? _cacheSliceNotes;
  List<Note>? _cacheAllVisible;
  SortOrder? _cacheSortOrder;
  DesktopSection? _cacheSection;
  String? _cacheActiveTag;
  String? _cacheTrimmedQuery;
  List<Note>? _cacheSearchResults;
  Set<String>? _cacheHiddenTags;
  DesktopNoteFilter? _cacheFilter;
  List<Note> _cachedVisible = const <Note>[];
  List<Note> _cachedFiltered = const <Note>[];
  Set<String> _cachedVisibleIds = const <String>{};
  int? _cachedHiddenAllCount;

  ({
    List<Note> visible,
    List<Note> filtered,
    Set<String> visibleIds,
    int? hiddenAllCount,
  }) _resolveFilteredNotes({
    required List<Note> sliceNotes,
    required List<Note> allVisible,
    required SortOrder sortOrder,
    required DesktopSection section,
    required String? activeTag,
    required String trimmedQuery,
    required List<Note> searchResults,
    required Set<String> hiddenTags,
    required DesktopNoteFilter filter,
  }) {
    final hit = identical(_cacheSliceNotes, sliceNotes) &&
        identical(_cacheAllVisible, allVisible) &&
        _cacheSortOrder == sortOrder &&
        _cacheSection == section &&
        _cacheActiveTag == activeTag &&
        _cacheTrimmedQuery == trimmedQuery &&
        identical(_cacheSearchResults, searchResults) &&
        setEquals(_cacheHiddenTags, hiddenTags) &&
        _cacheFilter == filter;
    if (hit) {
      return (
        visible: _cachedVisible,
        filtered: _cachedFiltered,
        visibleIds: _cachedVisibleIds,
        hiddenAllCount: _cachedHiddenAllCount,
      );
    }

    final useAllVisible = section == DesktopSection.tag ||
        section == DesktopSection.pinned ||
        section == DesktopSection.todo ||
        section == DesktopSection.recent;
    // DesktopSection.recent 内部会按 updatedAt 重新排序，省掉前序按 sortOrder 的多余整表排序。
    final sourceNotes = useAllVisible && allVisible.isNotEmpty
        ? (section == DesktopSection.recent
            ? allVisible
            : sortedNotesCopy(allVisible, sortOrder))
        : sliceNotes;
    final visible = desktopVisibleNotes(
      notes: sourceNotes,
      section: section,
      activeTag: activeTag,
      trimmedQuery: trimmedQuery,
      searchResults: searchResults,
      hiddenTags: hiddenTags,
    );
    final filtered = filter.isEmpty
        ? visible
        : applyNoteFilter(visible, filter, now: DateTime.now());
    final visibleIds = <String>{for (final note in filtered) note.id};
    final hiddenAllCount = section == DesktopSection.all &&
            trimmedQuery.isEmpty &&
            filter.isEmpty &&
            hiddenTags.isNotEmpty &&
            allVisible.isNotEmpty
        ? filterNotesByHiddenTags(allVisible, hiddenTags).length
        : null;

    _cacheSliceNotes = sliceNotes;
    _cacheAllVisible = allVisible;
    _cacheSortOrder = sortOrder;
    _cacheSection = section;
    _cacheActiveTag = activeTag;
    _cacheTrimmedQuery = trimmedQuery;
    _cacheSearchResults = searchResults;
    _cacheHiddenTags = Set<String>.of(hiddenTags);
    _cacheFilter = filter;
    _cachedVisible = visible;
    _cachedFiltered = filtered;
    _cachedVisibleIds = visibleIds;
    _cachedHiddenAllCount = hiddenAllCount;

    return (
      visible: visible,
      filtered: filtered,
      visibleIds: visibleIds,
      hiddenAllCount: hiddenAllCount,
    );
  }

  @override
  void dispose() {
    _statusTimer?.cancel();
    _listFocusNode.dispose();
    super.dispose();
  }

  void _showStatus(String message) {
    _statusTimer?.cancel();
    if (!mounted) {
      return;
    }
    setState(() => _statusMessage = message);
    _statusTimer = Timer(const Duration(milliseconds: 2500), () {
      if (mounted) {
        setState(() => _statusMessage = null);
      }
    });
  }

  DesktopListKeyboardState _keyboardState(
    DesktopWorkspaceController workspace,
    List<Note> notes,
  ) {
    return DesktopListKeyboardState(
      orderedIds: notes.map((n) => n.id).toList(growable: false),
      selectedId: workspace.selectedNoteId,
      multiSelectIds: workspace.multiSelectIds,
      anchorId: _anchorId,
    );
  }

  Note? _noteById(List<Note> notes, String? id) {
    if (id == null) {
      return null;
    }
    for (final note in notes) {
      if (note.id == id) {
        return note;
      }
    }
    final provider = context.read<AppProvider>();
    return provider.getNoteById(id);
  }

  // ── 键盘导航：↑ / ↓ / Enter / Delete / Ctrl+A / Esc ──────────────────────

  KeyEventResult _handleListKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final workspace = context.read<DesktopWorkspaceController>();
    final notes = _renderedNotes;
    final state = _keyboardState(workspace, notes);
    final key = event.logicalKey;
    final keyboard = HardwareKeyboard.instance;
    final ctrl = keyboard.isControlPressed || keyboard.isMetaPressed;
    final shift = keyboard.isShiftPressed;

    if (key == LogicalKeyboardKey.keyA && ctrl) {
      if (notes.isEmpty) {
        return KeyEventResult.handled;
      }
      final result = selectAll(state);
      workspace.setMultiSelect(result.state.multiSelectIds);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.escape) {
      if (workspace.multiSelectIds.isNotEmpty) {
        workspace.clearMultiSelect();
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }
    if (ctrl || shift || keyboard.isAltPressed) {
      return KeyEventResult.ignored;
    }

    if (key == LogicalKeyboardKey.arrowDown ||
        key == LogicalKeyboardKey.arrowUp) {
      final result =
          key == LogicalKeyboardKey.arrowDown ? moveDown(state) : moveUp(state);
      final nextId = result.state.selectedId;
      if (nextId == null) {
        return KeyEventResult.handled;
      }
      if (nextId == workspace.selectedNoteId) {
        return KeyEventResult.handled;
      }
      _anchorId = result.state.anchorId ?? nextId;
      if (workspace.multiSelectIds.isNotEmpty) {
        workspace.clearMultiSelect();
      }
      final note = _noteById(notes, nextId);
      if (note != null) {
        widget.onSelect(note);
      }
      return KeyEventResult.handled;
    }

    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter) {
      final result = enter(state);
      if (result.action != DesktopListKeyboardAction.open) {
        return KeyEventResult.ignored;
      }
      final note = _noteById(notes, result.state.selectedId);
      if (note != null) {
        widget.onSelect(note);
      }
      return KeyEventResult.handled;
    }

    if (key == LogicalKeyboardKey.delete ||
        key == LogicalKeyboardKey.backspace) {
      final result = deleteKey(state);
      if (result.action != DesktopListKeyboardAction.delete ||
          result.deleteIds.isEmpty) {
        return KeyEventResult.ignored;
      }
      unawaited(_confirmAndDelete(result.deleteIds));
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  // ── 指针多选：单击 / Ctrl+Click / Shift+Click ────────────────────────────

  void _handlePlainSelect(
    DesktopWorkspaceController workspace,
    Note note,
  ) {
    _anchorId = note.id;
    if (workspace.multiSelectIds.isNotEmpty) {
      workspace.clearMultiSelect();
    }
    _listFocusNode.requestFocus();
    widget.onSelect(note);
  }

  void _handleCtrlSelect(DesktopWorkspaceController workspace, Note note) {
    final result =
        ctrlClick(_keyboardState(workspace, _renderedNotes), note.id);
    _anchorId = result.state.anchorId;
    workspace.setMultiSelect(result.state.multiSelectIds);
    _listFocusNode.requestFocus();
  }

  void _handleShiftSelect(DesktopWorkspaceController workspace, Note note) {
    final result = shiftClick(
      _keyboardState(workspace, _renderedNotes),
      note.id,
    );
    _anchorId = result.state.anchorId;
    workspace.setMultiSelect(result.state.multiSelectIds);
    _listFocusNode.requestFocus();
  }

  // ── 批量操作 ─────────────────────────────────────────────────────────────

  Future<void> _flushEditorBeforeMutation() async {
    if (widget.flushEditor != null) {
      await widget.flushEditor!();
      return;
    }
    await context.read<DesktopWorkspaceController>().flushEditor();
  }

  /// 批量加标签：弹窗输入标签名后，把 `#标签` 追加到每条笔记末尾并落库。
  Future<void> _batchAddTags(Set<String> ids) async {
    final provider = context.read<AppProvider>();
    final existing = provider.getAllTags().toList()..sort();
    final controller = TextEditingController();
    final tag = await showDialog<String>(
      context: context,
      builder: (dialogContext) {
        return SettingsDialog(
          title: '为 ${ids.length} 篇笔记添加标签',
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: SettingsField(
                label: '标签名',
                controller: controller,
                autofocus: true,
                hint: '多级用 / 分隔，如 工作/项目',
                prefixGlyph: SettingsGlyph.tag,
                onFieldSubmitted: (value) =>
                    Navigator.of(dialogContext).pop(value),
              ),
            ),
            if (existing.isNotEmpty) ...[
              Padding(
                padding: const EdgeInsets.fromLTRB(4, 4, 4, 8),
                child: Text(
                  '已有标签',
                  style: TextStyle(
                    fontSize: 12,
                    letterSpacing: 0.2,
                    color: SettingsPalette.subtitle(dialogContext),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final name in existing.take(18))
                      SettingsOutlineChip(
                        label: '#$name',
                        selected: false,
                        onTap: () => Navigator.of(dialogContext).pop(name),
                      ),
                  ],
                ),
              ),
            ],
            SettingsDialogActions(
              cancelLabel: '取消',
              confirmLabel: '添加',
              confirmGlyph: SettingsGlyph.check,
              onCancel: () => Navigator.of(dialogContext).pop(),
              onConfirm: () => Navigator.of(dialogContext).pop(controller.text),
            ),
          ],
        );
      },
    );
    controller.dispose();
    final normalized = tag?.trim().replaceAll('#', '') ?? '';
    if (normalized.isEmpty || !mounted) {
      return;
    }
    await _flushEditorBeforeMutation();
    if (!mounted) {
      return;
    }
    final workspace = context.read<DesktopWorkspaceController>();
    var updated = 0;
    for (final id in ids) {
      final note = provider.getNoteById(id);
      if (note == null) {
        continue;
      }
      final token = '#$normalized';
      final already = RegExp(
        '(^|\\s)${RegExp.escape(token)}(?=\\s|\$|[，。,.!?；;])',
      ).hasMatch(note.content);
      if (already) {
        continue;
      }
      final text = note.content;
      final separator = text.isEmpty
          ? ''
          : text.trimRight().endsWith('\n')
              ? ''
              : '\n';
      final newContent = '${text.trimRight()}$separator$token ';
      final ok = await provider.updateNote(note, newContent);
      if (ok) {
        updated++;
      }
    }
    if (!mounted) {
      return;
    }
    workspace.clearMultiSelect();
    _showStatus(
      updated == 0 ? '所选笔记已包含 #$normalized' : '已为 $updated 篇笔记加上 #$normalized',
    );
  }

  /// 批量置顶：把所选笔记全部置顶（跳过已置顶的）。
  Future<void> _batchPin(Set<String> ids) async {
    await _flushEditorBeforeMutation();
    if (!mounted) {
      return;
    }
    final provider = context.read<AppProvider>();
    final workspace = context.read<DesktopWorkspaceController>();
    var updated = 0;
    for (final id in ids) {
      final note = provider.getNoteById(id);
      if (note == null || note.isPinned) {
        continue;
      }
      final ok = await provider.togglePinStatus(note);
      if (ok) {
        updated++;
      }
    }
    if (!mounted) {
      return;
    }
    workspace.clearMultiSelect();
    _showStatus(updated == 0 ? '所选笔记均已置顶' : '已置顶 $updated 篇笔记');
  }

  /// 批量删除：二次确认后逐条删除并清空多选。
  Future<void> _confirmAndDelete(Set<String> ids) async {
    if (ids.isEmpty || !mounted) {
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        return SettingsDialog(
          title: ids.length == 1 ? '删除这篇笔记？' : '删除选中的 ${ids.length} 篇笔记？',
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 4, 4, 0),
              child: Text(
                '删除后可在「最近删除」中恢复。',
                style: TextStyle(
                  fontSize: 14,
                  height: 1.6,
                  color: Theme.of(dialogContext)
                      .colorScheme
                      .onSurface
                      .withValues(alpha: 0.72),
                ),
              ),
            ),
            SettingsDialogActions(
              cancelLabel: '取消',
              confirmLabel: '删除',
              confirmGlyph: SettingsGlyph.trash,
              onCancel: () => Navigator.of(dialogContext).pop(false),
              onConfirm: () => Navigator.of(dialogContext).pop(true),
            ),
          ],
        );
      },
    );
    if (confirmed != true || !mounted) {
      return;
    }
    final provider = context.read<AppProvider>();
    final workspace = context.read<DesktopWorkspaceController>();
    final deletedIds = <String>{};
    for (final id in ids) {
      final ok = await provider.deleteNote(id);
      if (ok) {
        deletedIds.add(id);
      }
    }
    if (!mounted) {
      return;
    }
    if (deletedIds.isNotEmpty) {
      workspace.removeDeletedTabs(deletedIds);
    }
    workspace.clearMultiSelect();
    _showStatus(
      deletedIds.isEmpty
          ? '删除失败，请重试'
          : '已删除 ${deletedIds.length} 篇笔记，可在「最近删除」恢复',
    );
  }

  /// 批量导出 Markdown：按当前顺序拼成一份 `.md`，走系统保存对话框落盘。
  Future<void> _batchExportMarkdown(Set<String> ids) async {
    final ordered = _renderedNotes.where((n) => ids.contains(n.id)).toList();
    if (ordered.isEmpty) {
      return;
    }
    final buffer = StringBuffer();
    for (final note in ordered) {
      final title = DesktopNoteText.titleOf(note.content);
      buffer
        ..writeln('# $title')
        ..writeln()
        ..writeln(note.content.trim())
        ..writeln();
      buffer.writeln('---');
      buffer.writeln();
    }
    final stamp = DateTime.now();
    final fileName =
        'InkPaper-导出-${stamp.year}${stamp.month.toString().padLeft(2, '0')}${stamp.day.toString().padLeft(2, '0')}.md';
    final csv = buffer.toString().trimRight();
    if (csv.isEmpty) {
      return;
    }
    final bytes = utf8.encode(csv);
    try {
      final savedPath = await FilePicker.platform.saveFile(
        dialogTitle: '导出 ${ordered.length} 篇笔记为 Markdown',
        fileName: fileName,
        type: FileType.custom,
        allowedExtensions: const <String>['md'],
        bytes: bytes,
      );
      if (savedPath == null || savedPath.isEmpty || !mounted) {
        return;
      }
      // 部分平台 saveFile 只返回路径不代写内容：直接覆盖写入最新字节。
      final file = File(savedPath);
      await file.writeAsBytes(bytes, flush: true);
      if (!mounted) {
        return;
      }
      context.read<DesktopWorkspaceController>().clearMultiSelect();
      _showStatus(
        '已导出 ${ordered.length} 篇笔记到 ${savedPath.split(Platform.pathSeparator).last}',
      );
    } on Object {
      if (mounted) {
        _showStatus('导出失败，请检查保存位置后重试');
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    // 窄订阅 allVisibleNotes：展开/收起左侧标签树或索引 loading 切换不再触发中栏重建。
    final allVisible = context.select<DesktopTagIndexController?, List<Note>>(
      (tagIndex) => tagIndex?.allVisibleNotes ?? const <Note>[],
    );
    final hiddenTags = context.select<AppProvider, Set<String>>(
      (provider) => provider.hiddenHomeTags,
    );
    final workspaceState = context.select<
        DesktopWorkspaceController,
        ({
          DesktopSection section,
          String? activeTag,
          String? selectedNoteId,
          bool creatingDraft,
          Set<String> multiSelectIds,
        })>(
      (w) => (
        section: w.section,
        activeTag: w.activeTag,
        selectedNoteId: w.selectedNoteId,
        creatingDraft: w.creatingDraft,
        multiSelectIds: w.multiSelectIds,
      ),
    );
    final workspace = context.read<DesktopWorkspaceController>();

    return Consumer<DesktopSearchController>(
      builder: (context, search, _) {
        return Selector<AppProvider, _ListSlice>(
          selector: (_, provider) => _ListSlice(
            notes: provider.notes,
            totalNotes: provider.totalNotesCount,
            sortOrder: provider.sortOrder,
            isLoading: provider.isLoading,
            hasMore: provider.hasMoreData,
          ),
          builder: (context, slice, _) {
            final resolved = _resolveFilteredNotes(
              sliceNotes: slice.notes,
              allVisible: allVisible,
              sortOrder: slice.sortOrder,
              section: workspaceState.section,
              activeTag: workspaceState.activeTag,
              trimmedQuery: search.trimmedQuery,
              searchResults: search.results,
              hiddenTags: hiddenTags,
              filter: _filter,
            );
            final visible = resolved.visible;
            final filtered = resolved.filtered;
            final visibleIds = resolved.visibleIds;
            _renderedNotes = filtered;
            if (_anchorId != null && !visibleIds.contains(_anchorId)) {
              _anchorId = null;
            }
            // 切分区 / 标签 / 搜索词后多选集里可能残留不可见项：保持与可见列表一致。
            if (workspaceState.multiSelectIds.isNotEmpty &&
                !workspaceState.multiSelectIds.every(visibleIds.contains)) {
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (!mounted) {
                  return;
                }
                final live = context.read<DesktopWorkspaceController>();
                final stillVisible =
                    live.multiSelectIds.where(visibleIds.contains).toSet();
                if (stillVisible.length != live.multiSelectIds.length) {
                  live.setMultiSelect(stillVisible);
                }
              });
            }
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

            return Focus(
              focusNode: _listFocusNode,
              onKeyEvent: _handleListKey,
              child: DesktopNoteList(
                title: isSearch
                    ? '搜索'
                    : desktopSectionTitle(
                        workspaceState.section,
                        workspaceState.activeTag,
                      ),
                totalCount: isSearch
                    ? filtered.length
                    : workspaceState.section == DesktopSection.all &&
                            search.trimmedQuery.isEmpty &&
                            _filter.isEmpty
                        ? (hiddenTags.isNotEmpty
                            ? (resolved.hiddenAllCount ?? visible.length)
                            : slice.totalNotes)
                        : filtered.length,
                notes: filtered,
                selectedNoteId: workspaceState.creatingDraft
                    ? null
                    : workspaceState.selectedNoteId,
                searchController: widget.searchController,
                searchFocusNode: widget.searchFocusNode,
                onSearchChanged: (value) =>
                    search.onChanged(value, fetcher: fetcher),
                onClearSearch: () {
                  search.clear();
                  if (widget.searchController.text.isNotEmpty) {
                    widget.searchController.clear();
                  }
                  widget.searchFocusNode.requestFocus();
                },
                onSelect: (note) => _handlePlainSelect(workspace, note),
                onCtrlSelect: (note) => _handleCtrlSelect(workspace, note),
                onShiftSelect: (note) => _handleShiftSelect(workspace, note),
                onContextMenu: widget.onContextMenu,
                onNewNote: widget.onNewNote,
                onLoadMore: widget.onLoadMore,
                onRefresh: widget.onRefresh,
                sortOrder: slice.sortOrder,
                onSortChanged: (order) =>
                    context.read<AppProvider>().setSortOrder(order),
                loading: isSearch ? search.loading : slice.isLoading,
                hasMore: isSearch ? search.hasMore : slice.hasMore,
                searching: search.loading,
                isSearchMode: isSearch,
                searchQuery: search.trimmedQuery,
                multiSelectIds: workspaceState.multiSelectIds,
                filter: _filter,
                onFilterChanged: (next) {
                  if (next == _filter) {
                    return;
                  }
                  setState(() => _filter = next);
                },
                onBatchAddTags: (ids) => unawaited(_batchAddTags(ids)),
                onBatchPin: (ids) => unawaited(_batchPin(ids)),
                onBatchExportMarkdown: (ids) =>
                    unawaited(_batchExportMarkdown(ids)),
                onBatchDelete: (ids) => unawaited(_confirmAndDelete(ids)),
                onClearMultiSelect: () {
                  workspace.clearMultiSelect();
                  _listFocusNode.requestFocus();
                },
                onOpenInNewTab: widget.onOpenInNewTab,
                statusMessage: _statusMessage,
                emptyTitle: isSearch
                    ? '没有找到匹配「${search.trimmedQuery}」的笔记'
                    : _filter.isEmpty
                        ? desktopEmptyTitle(workspaceState.section)
                        : '没有符合筛选条件的笔记',
                emptyHint: isSearch
                    ? '换个关键词试试，支持标题、正文与 #标签 的全文搜索'
                    : _filter.isEmpty
                        ? '点击「新建笔记」或按 Ctrl+N 开始记录'
                        : '调整或清除上方筛选条件后再试',
              ),
            );
          },
        );
      },
    );
  }
}
