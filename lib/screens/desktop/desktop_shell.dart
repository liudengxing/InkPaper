import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:inkpaper/models/note_model.dart';
import 'package:inkpaper/platform/platform_capabilities.dart';
import 'package:inkpaper/providers/app_provider.dart';
import 'package:inkpaper/screens/desktop/desktop_editor_pane.dart';
import 'package:inkpaper/screens/desktop/desktop_nav_panel.dart';
import 'package:inkpaper/screens/desktop/desktop_note_list.dart';
import 'package:inkpaper/screens/desktop/desktop_note_text.dart';
import 'package:inkpaper/screens/desktop/desktop_paper.dart';
import 'package:inkpaper/screens/desktop/desktop_settings_panel.dart';
import 'package:inkpaper/screens/desktop/desktop_style.dart';
import 'package:inkpaper/screens/desktop/desktop_tag_actions.dart';
import 'package:inkpaper/screens/desktop/desktop_tag_tree.dart';
import 'package:inkpaper/services/database_service.dart';
import 'package:inkpaper/utils/logger.dart';
import 'package:inkpaper/utils/snackbar_utils.dart';
import 'package:inkpaper/utils/tag_path_utils.dart';
import 'package:inkpaper/utils/todo_parser.dart';
import 'package:inkpaper/widgets/settings_icons.dart';
import 'package:inkpaper/widgets/settings_kit.dart';
import 'package:provider/provider.dart';

/// Windows / macOS / Linux 桌面端主壳：左侧导航 + 中间笔记列表 + 右侧编辑区。
///
/// 所有业务（笔记读写、标签、搜索、WebDAV）都走与 Android 相同的 [AppProvider]，
/// 桌面壳只负责三栏布局、键盘/鼠标交互与桌面特有的组织方式。
class DesktopShell extends StatefulWidget {
  const DesktopShell({
    super.key,
    this.sharedContent,
    this.openQuickNote = false,
    this.quickNoteTag,
    this.quickNoteActionToken,
    this.quickNoteVoice = false,
  });

  /// 分享 / 快捷方式进来的待创建内容。
  final String? sharedContent;

  /// 快捷方式要求打开「新建笔记」。
  final bool openQuickNote;

  /// 快捷方式预填的标签。
  final String? quickNoteTag;

  /// 快捷动作令牌（变化时重新触发一次快捷动作）。
  final String? quickNoteActionToken;

  /// 是否请求语音输入（Windows 上仅提示不可用，不影响其它功能）。
  final bool quickNoteVoice;

  @override
  State<DesktopShell> createState() => _DesktopShellState();
}

class _DesktopShellState extends State<DesktopShell> {
  final TextEditingController _searchController = TextEditingController();
  final FocusNode _searchFocusNode = FocusNode(debugLabel: 'desktop-search');
  final FocusNode _shellFocusNode = FocusNode(debugLabel: 'desktop-shell');
  final GlobalKey<DesktopEditorPaneState> _editorKey =
      GlobalKey<DesktopEditorPaneState>();

  AppProvider? _provider;
  DesktopSection _section = DesktopSection.all;
  String? _activeTag;
  String? _selectedNoteId;
  Note? _cachedSelectedNote;
  bool _creatingDraft = false;
  String? _draftSeed;

  // 搜索状态
  String _query = '';
  List<Note> _searchResults = const [];
  bool _searchHasMore = false;
  bool _searchLoading = false;
  String? _searchNextCreatedAt;
  String? _searchNextId;
  int _searchSeq = 0;
  Timer? _searchDebounce;

  // 标签索引（基于全量可见笔记，而不是分页内存窗口）
  Map<String, int> _tagCounts = const {};
  int _tagIndexRevision = -1;
  bool _tagIndexLoading = false;
  bool _tagIndexReloadPending = false;
  final Set<String> _expandedTags = {};

  // 同步
  bool _syncing = false;

  // 快捷动作令牌去重
  String? _handledActionToken;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final provider = Provider.of<AppProvider>(context);
    if (_provider != provider) {
      _provider?.removeListener(_onProviderChanged);
      _provider = provider;
      provider.addListener(_onProviderChanged);
      _maybeScheduleTagIndex(provider);
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(_bootstrap());
    });
  }

  @override
  void didUpdateWidget(covariant DesktopShell oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.quickNoteActionToken != oldWidget.quickNoteActionToken ||
        widget.sharedContent != oldWidget.sharedContent) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          unawaited(_handleIncomingPayload());
        }
      });
    }
  }

  @override
  void dispose() {
    _provider?.removeListener(_onProviderChanged);
    _searchDebounce?.cancel();
    _searchController.dispose();
    _searchFocusNode.dispose();
    _shellFocusNode.dispose();
    super.dispose();
  }

  Future<void> _bootstrap() async {
    final provider = context.read<AppProvider>();
    try {
      if (!provider.isInitialized) {
        await provider.initializeApp();
      }
    } on Object catch (error) {
      Log.custom('DesktopShell').error('initializeApp 失败: $error');
    }
    if (!mounted) {
      return;
    }
    await _reloadTagIndex();
    if (!mounted) {
      return;
    }
    await _handleIncomingPayload();
  }

  Future<void> _handleIncomingPayload() async {
    if (!mounted) {
      return;
    }
    final token = widget.quickNoteActionToken;
    final shared = widget.sharedContent?.trim();
    if (shared != null && shared.isNotEmpty) {
      await _createFromSharedContent(shared);
      return;
    }
    if (token != null && token == _handledActionToken) {
      return;
    }
    _handledActionToken = token;
    if (widget.quickNoteVoice) {
      SnackBarUtils.showInfo(context, '桌面端暂不支持语音速记，请输入文字或使用附件');
    }
    if (widget.openQuickNote) {
      final tag = widget.quickNoteTag?.trim().replaceAll('#', '');
      final seed = (tag != null && tag.isNotEmpty) ? '#$tag ' : '';
      await _startNewNote(seed: seed);
    }
  }

  Future<void> _createFromSharedContent(String content) async {
    final provider = context.read<AppProvider>();
    try {
      await _editorKey.currentState?.flushSave();
      final note = await provider.createNote(content);
      if (!mounted) {
        return;
      }
      setState(() {
        _creatingDraft = false;
        _draftSeed = null;
        _selectedNoteId = note.id;
        _cachedSelectedNote = note;
        _section = DesktopSection.all;
        _activeTag = null;
      });
      SnackBarUtils.showSuccess(
        context,
        '已创建笔记「${DesktopNoteText.titleOf(content)}」',
      );
    } on Object catch (error) {
      if (mounted) {
        SnackBarUtils.showError(context, '创建笔记失败：$error');
      }
    }
  }

  // ── Provider 监听与派生状态 ───────────────────────────────────────────────

  void _onProviderChanged() {
    final provider = _provider;
    if (provider == null || !mounted) {
      return;
    }
    if (DatabaseService.notesRevision != _tagIndexRevision) {
      _maybeScheduleTagIndex(provider);
    }
    final selectedId = _selectedNoteId;
    if (selectedId != null &&
        provider.pendingDeletedNoteIds.contains(selectedId)) {
      setState(() {
        _selectedNoteId = null;
        _cachedSelectedNote = null;
      });
      // 删除是乐观更新：这一步 `notifyListeners` 先于落库（`notesRevision`
      // 还没 bump），编辑区已随选中态清空而卸载，它 await 完删除后的
      // `onDeleted` 回调来不及触发（State 已 dispose）。所以在这里主动排
      // 一次标签重建，左侧标签计数才不会停在删除前的旧值。
      unawaited(_reloadTagIndex());
    }
  }

  void _maybeScheduleTagIndex(AppProvider provider) {
    if (_tagIndexLoading ||
        DatabaseService.notesRevision == _tagIndexRevision ||
        !provider.isInitialized) {
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        unawaited(_reloadTagIndex());
      }
    });
  }

  Future<void> _reloadTagIndex() async {
    if (_tagIndexLoading) {
      // 上一轮重建还在等数据库时又来了新请求（例如删除的乐观通知紧跟在
      // 保存之后）：记下来，等这一轮收尾后用最新数据再跑一次。直接
      // return 会把这次请求丢掉，界面就停在旧标签上。
      _tagIndexReloadPending = true;
      return;
    }
    final provider = _provider ?? context.read<AppProvider>();
    _tagIndexLoading = true;
    final revision = DatabaseService.notesRevision;
    try {
      final all = await provider.getAllVisibleNotes();
      final counts = countNoteTags(all);
      if (!mounted) {
        return;
      }
      setState(() {
        _tagCounts = counts;
        _tagIndexRevision = revision;
      });
      // 首次加载默认展开顶层标签，便于看到多级结构。
      if (_expandedTags.isEmpty && counts.isNotEmpty) {
        final roots = buildDesktopTagTree(counts);
        for (final root in roots) {
          if (root.children.isNotEmpty) {
            _expandedTags.add(root.path);
          }
        }
      }
      // 如果当前正停留在一个已被删光的标签上，回到「全部笔记」。
      final active = _activeTag;
      if (_section == DesktopSection.tag && active != null) {
        final stillExists = counts.keys.any((t) => tagPathMatches(t, active));
        if (!stillExists) {
          setState(() {
            _section = DesktopSection.all;
            _activeTag = null;
          });
        }
      }
    } on Object catch (error) {
      Log.custom('DesktopShell').warning('刷新标签索引失败: $error');
    } finally {
      _tagIndexLoading = false;
      if (_tagIndexReloadPending) {
        _tagIndexReloadPending = false;
        if (mounted) {
          unawaited(_reloadTagIndex());
        }
      }
    }
  }

  List<Note> _visibleNotes(AppProvider provider) {
    if (_query.trim().isNotEmpty) {
      return _searchResults;
    }
    final notes = provider.notes;
    switch (_section) {
      case DesktopSection.all:
        return notes;
      case DesktopSection.recent:
        final sorted = [...notes]
          ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
        return sorted.take(60).toList(growable: false);
      case DesktopSection.pinned:
        return notes.where((note) => note.isPinned).toList(growable: false);
      case DesktopSection.todo:
        return notes
            .where(
              (note) =>
                  (TodoParser.countTodos(note.content)['pending'] ?? 0) > 0,
            )
            .toList(growable: false);
      case DesktopSection.tag:
        final tag = _activeTag;
        if (tag == null) {
          return notes;
        }
        return notes
            .where((note) => note.tags.any((t) => tagPathMatches(t, tag)))
            .toList(growable: false);
    }
  }

  Note? _resolveSelectedNote(AppProvider provider, List<Note> visible) {
    final id = _selectedNoteId;
    if (id == null) {
      return null;
    }
    final fromProvider = provider.getNoteById(id);
    if (fromProvider != null) {
      return fromProvider;
    }
    for (final note in _searchResults) {
      if (note.id == id) {
        return note;
      }
    }
    for (final note in visible) {
      if (note.id == id) {
        return note;
      }
    }
    final cached = _cachedSelectedNote;
    if (cached != null && cached.id == id) {
      return cached;
    }
    _clearSelectionIfStale(id);
    return null;
  }

  void _clearSelectionIfStale(String id) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _selectedNoteId == id) {
        setState(() {
          _selectedNoteId = null;
          _cachedSelectedNote = null;
        });
      }
    });
  }

  // ── 导航与选择 ────────────────────────────────────────────────────────────

  Future<void> _flushEditor() async {
    try {
      await _editorKey.currentState?.flushSave();
    } on Object catch (error) {
      Log.custom('DesktopShell').warning('flushSave 失败: $error');
    }
  }

  Future<void> _selectNote(Note note) async {
    if (_selectedNoteId == note.id && !_creatingDraft) {
      return;
    }
    await _flushEditor();
    if (!mounted) {
      return;
    }
    setState(() {
      _creatingDraft = false;
      _draftSeed = null;
      _selectedNoteId = note.id;
      _cachedSelectedNote = note;
    });
  }

  Future<void> _startNewNote({String? seed}) async {
    await _flushEditor();
    if (!mounted) {
      return;
    }
    setState(() {
      _creatingDraft = true;
      _draftSeed = seed ?? '';
      _selectedNoteId = null;
      _cachedSelectedNote = null;
      if (_section == DesktopSection.recent) {
        // 草稿不属于任何筛选结果，留在原地即可。
      }
    });
  }

  void _cancelDraft() {
    setState(() {
      _creatingDraft = false;
      _draftSeed = null;
    });
  }

  void _onDraftCreated(Note note) {
    setState(() {
      _creatingDraft = false;
      _draftSeed = null;
      _selectedNoteId = note.id;
      _cachedSelectedNote = note;
    });
  }

  Future<void> _onNoteDeleted(Note note) async {
    if (!mounted) {
      return;
    }
    setState(() {
      if (_selectedNoteId == note.id) {
        _selectedNoteId = null;
        _cachedSelectedNote = null;
      }
    });
    // 删除是「软删除 + 延迟落库」：`_afterDeleteMaintenance` 只改总数、不
    // notify，`notesRevision` 也要等提交删除时才 bump，`_onProviderChanged`
    // 不会自己再排一次标签重建。这里主动重算一次，左侧标签计数才不会停在
    // 旧值上（待删除的笔记已被 `getAllVisibleNotes` 排除）。
    await _reloadTagIndex();
  }

  Future<void> _selectSection(DesktopSection section) async {
    if (section == DesktopSection.tag) {
      return;
    }
    if (_section == section && _activeTag == null && _query.isEmpty) {
      return;
    }
    await _flushEditor();
    if (!mounted) {
      return;
    }
    _clearSearchState(clearText: true);
    setState(() {
      _section = section;
      _activeTag = null;
    });
  }

  Future<void> _selectTag(String tag) async {
    if (_section == DesktopSection.tag && _activeTag == tag && _query.isEmpty) {
      return;
    }
    await _flushEditor();
    if (!mounted) {
      return;
    }
    _clearSearchState(clearText: true);
    setState(() {
      // 选中的是子标签时，顺便展开它的所有上级。
      var parent = DesktopTagActions.parentTagPath(tag);
      while (parent != null) {
        _expandedTags.add(parent);
        parent = DesktopTagActions.parentTagPath(parent);
      }
      _section = DesktopSection.tag;
      _activeTag = tag;
    });
  }

  void _clearSearchState({bool clearText = false}) {
    _searchDebounce?.cancel();
    _searchSeq++;
    _query = '';
    _searchResults = const [];
    _searchHasMore = false;
    _searchLoading = false;
    _searchNextCreatedAt = null;
    _searchNextId = null;
    if (clearText && _searchController.text.isNotEmpty) {
      _searchController.clear();
    }
  }

  void _onSearchChanged(String value) {
    final query = value.trim();
    _searchDebounce?.cancel();
    if (query.isEmpty) {
      setState(() {
        _searchSeq++;
        _query = '';
        _searchResults = const [];
        _searchHasMore = false;
        _searchLoading = false;
        _searchNextCreatedAt = null;
        _searchNextId = null;
      });
      return;
    }
    if (query != _query) {
      setState(() {
        _query = query;
        // 旧关键词还在飞的查询结果必须作废；只靠 `_runSearch` 自增序号的话，
        // 防抖窗口里返回的旧结果会被当成新关键词的结果写进列表。
        _searchSeq++;
        _searchLoading = true;
      });
    }
    _searchDebounce = Timer(
      const Duration(milliseconds: 220),
      () => unawaited(_runSearch(reset: true)),
    );
  }

  void _onClearSearch() {
    _searchController.clear();
    _onSearchChanged('');
    _searchFocusNode.requestFocus();
  }

  Future<void> _runSearch({required bool reset}) async {
    final query = _query.trim();
    if (query.isEmpty) {
      return;
    }
    final seq = ++_searchSeq;
    if (mounted) {
      setState(() => _searchLoading = true);
    }
    try {
      final provider = context.read<AppProvider>();
      final page = await provider.searchNotesPage(
        query,
        afterCreatedAt: reset ? null : _searchNextCreatedAt,
        afterId: reset ? null : _searchNextId,
      );
      if (!mounted || seq != _searchSeq) {
        return;
      }
      setState(() {
        _searchResults =
            reset ? page.notes : [..._searchResults, ...page.notes];
        _searchHasMore = page.hasMore;
        _searchNextCreatedAt = page.nextCreatedAt;
        _searchNextId = page.nextId;
        _searchLoading = false;
      });
    } on Object catch (error) {
      Log.custom('DesktopShell').warning('搜索失败: $error');
      if (mounted && seq == _searchSeq) {
        setState(() => _searchLoading = false);
      }
    }
  }

  Future<void> _refresh() async {
    final provider = context.read<AppProvider>();
    try {
      await _flushEditor();
      await provider.loadNotesFromLocal(reset: true);
      if (!mounted) {
        return;
      }
      if (_query.trim().isNotEmpty) {
        await _runSearch(reset: true);
      }
      await _reloadTagIndex();
    } on Object catch (error) {
      if (mounted) {
        SnackBarUtils.showError(context, '刷新失败：$error');
      }
    }
  }

  void _loadMore() {
    final provider = context.read<AppProvider>();
    if (_query.trim().isNotEmpty) {
      if (_searchHasMore && !_searchLoading) {
        unawaited(_runSearch(reset: false));
      }
      return;
    }
    if (provider.hasMoreData) {
      unawaited(provider.loadMoreNotes());
    }
  }

  // ── 右键菜单 ──────────────────────────────────────────────────────────────

  Future<void> _onNoteContextMenu(Note note, Offset globalPosition) async {
    final provider = context.read<AppProvider>();
    final action = await showDesktopPaperMenu<String>(
      context: context,
      position: desktopMenuPositionAt(context, globalPosition),
      entries: [
        const DesktopPaperMenuHeader<String>('笔记'),
        const DesktopPaperMenuDivider<String>(),
        const DesktopPaperMenuItem(
          value: 'open',
          label: '打开',
          glyph: SettingsGlyph.openExternal,
        ),
        DesktopPaperMenuItem(
          value: 'pin',
          label: note.isPinned ? '取消置顶' : '置顶',
          glyph: SettingsGlyph.pin,
          selected: note.isPinned,
        ),
        const DesktopPaperMenuItem(
          value: 'copy',
          label: '复制 Markdown',
          glyph: SettingsGlyph.copy,
        ),
        const DesktopPaperMenuDivider<String>(),
        const DesktopPaperMenuItem(
          value: 'delete',
          label: '删除',
          glyph: SettingsGlyph.trash,
          destructive: true,
        ),
      ],
    );
    if (!mounted || action == null) {
      return;
    }
    switch (action) {
      case 'open':
        await _selectNote(note);
      case 'pin':
        await provider.togglePinStatus(note);
      case 'copy':
        await Clipboard.setData(ClipboardData(text: note.content));
        if (mounted) {
          SnackBarUtils.showSuccess(context, '已复制 Markdown 正文');
        }
      case 'delete':
        final ok = await provider.deleteNote(note.id);
        if (!mounted) {
          return;
        }
        if (ok) {
          await _onNoteDeleted(note);
          if (mounted) {
            SnackBarUtils.showSuccess(context, '已删除，可在「最近删除」恢复');
          }
        } else {
          SnackBarUtils.showError(context, '删除失败，请重试');
        }
    }
  }

  Future<void> _onTagContextMenu(String tag, Offset globalPosition) async {
    final action = await showDesktopPaperMenu<String>(
      context: context,
      position: desktopMenuPositionAt(context, globalPosition),
      entries: const [
        DesktopPaperMenuHeader<String>('标签'),
        DesktopPaperMenuDivider<String>(),
        DesktopPaperMenuItem(
          value: 'rename',
          label: '重命名标签',
          glyph: SettingsGlyph.editNote,
        ),
        DesktopPaperMenuItem(
          value: 'delete',
          label: '删除标签',
          glyph: SettingsGlyph.trash,
          destructive: true,
        ),
        DesktopPaperMenuItem(
          value: 'copy',
          label: '复制标签名',
          glyph: SettingsGlyph.copy,
        ),
      ],
    );
    if (!mounted || action == null) {
      return;
    }
    switch (action) {
      case 'rename':
        await _renameTag(tag);
      case 'delete':
        await _deleteTag(tag);
      case 'copy':
        await Clipboard.setData(ClipboardData(text: '#$tag'));
        if (mounted) {
          SnackBarUtils.showSuccess(context, '已复制 #$tag');
        }
    }
  }

  Future<void> _renameTag(String tag) async {
    final controller = TextEditingController(text: tag);
    final newName = await showDialog<String>(
      context: context,
      builder: (dialogContext) => SettingsDialog(
        title: '重命名标签 #$tag',
        children: [
          SettingsField(
            label: '新的标签名',
            controller: controller,
            autofocus: true,
            hint: '多级用 / 分隔',
            prefixGlyph: SettingsGlyph.tag,
            helper: '会同步改写正文中的 #$tag（含子标签）为新名字。',
            onFieldSubmitted: (value) => Navigator.of(dialogContext).pop(value),
          ),
          SettingsDialogActions(
            cancelLabel: '取消',
            confirmLabel: '重命名',
            confirmGlyph: SettingsGlyph.check,
            onCancel: () => Navigator.of(dialogContext).pop(),
            onConfirm: () => Navigator.of(dialogContext).pop(controller.text),
          ),
        ],
      ),
    );
    controller.dispose();
    if (newName == null || !mounted) {
      return;
    }
    final target =
        newName.trim().replaceAll('#', '').replaceAll(RegExp(r'\s+'), '');
    if (target.isEmpty || target == tag) {
      return;
    }
    await _flushEditor();
    if (!mounted) {
      return;
    }
    final provider = context.read<AppProvider>();
    var updated = 0;
    try {
      final notes = await provider.getAllVisibleNotes();
      for (final note in notes) {
        final hit = note.tags.any((t) => tagPathMatches(t, tag));
        if (!hit) {
          continue;
        }
        final next =
            DesktopTagActions.renameTagInContent(note.content, tag, target);
        if (next != note.content && await provider.updateNote(note, next)) {
          updated++;
        }
      }
    } on Object catch (error) {
      if (mounted) {
        SnackBarUtils.showError(context, '重命名失败：$error');
      }
      return;
    }
    if (!mounted) {
      return;
    }
    if (_activeTag == tag || (_activeTag?.startsWith('$tag/') ?? false)) {
      setState(() {
        _activeTag = target + (_activeTag!.substring(tag.length));
      });
    }
    _expandedTags.removeWhere((t) => t == tag || t.startsWith('$tag/'));
    _expandedTags.add(target);
    await _reloadTagIndex();
    if (mounted) {
      SnackBarUtils.showSuccess(
        context,
        '已把 #$tag 重命名为 #$target，更新 $updated 篇笔记',
      );
    }
  }

  Future<void> _deleteTag(String tag) async {
    final provider = context.read<AppProvider>();
    var affected = 0;
    try {
      final notes = await provider.getAllVisibleNotes();
      affected =
          notes.where((n) => n.tags.any((t) => tagPathMatches(t, tag))).length;
    } on Object catch (_) {
      affected = 0;
    }
    if (!mounted) {
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        final danger = DesktopTokens.danger(dialogContext);
        return SettingsDialog(
          title: '删除标签 #$tag？',
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 4, 4, 0),
              child: Text(
                '将从 $affected 篇笔记的正文中移除 #$tag（及其子标签）的记号，笔记本身不会被删除。',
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
            Padding(
              padding: const EdgeInsets.only(top: 20),
              child: Row(
                children: [
                  Expanded(
                    child: SettingsSecondaryButton(
                      label: '取消',
                      onPressed: () => Navigator.of(dialogContext).pop(false),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: SettingsPrimaryButton(
                      label: '删除标签',
                      color: danger,
                      glyph: SettingsGlyph.trash,
                      onPressed: () => Navigator.of(dialogContext).pop(true),
                    ),
                  ),
                ],
              ),
            ),
          ],
        );
      },
    );
    if (confirmed != true || !mounted) {
      return;
    }
    await _flushEditor();
    if (!mounted) {
      return;
    }
    var updated = 0;
    try {
      final notes = await provider.getAllVisibleNotes();
      for (final note in notes) {
        final hit = note.tags.any((t) => tagPathMatches(t, tag));
        if (!hit) {
          continue;
        }
        final next = DesktopTagActions.removeTagFromContent(note.content, tag);
        if (next != note.content && await provider.updateNote(note, next)) {
          updated++;
        }
      }
    } on Object catch (error) {
      if (mounted) {
        SnackBarUtils.showError(context, '删除标签失败：$error');
      }
      return;
    }
    if (!mounted) {
      return;
    }
    _expandedTags.removeWhere((t) => t == tag || t.startsWith('$tag/'));
    if (_section == DesktopSection.tag &&
        _activeTag != null &&
        tagPathMatches(_activeTag!, tag)) {
      setState(() {
        _section = DesktopSection.all;
        _activeTag = null;
      });
    }
    await _reloadTagIndex();
    if (mounted) {
      SnackBarUtils.showSuccess(context, '已删除标签 #$tag，更新 $updated 篇笔记');
    }
  }

  // ── WebDAV ────────────────────────────────────────────────────────────────

  Future<void> _syncNow() async {
    if (_syncing) {
      return;
    }
    final provider = context.read<AppProvider>();
    if (!provider.webDavConfig.enabled || !provider.webDavConfig.isValid) {
      _openRoute('webdavSettings');
      return;
    }
    await _flushEditor();
    if (!mounted) {
      return;
    }
    setState(() => _syncing = true);
    try {
      final stats = await provider.syncWithWebDav();
      if (!mounted) {
        return;
      }
      if (stats != null) {
        final message = StringBuffer('WebDAV 同步完成')
          ..write('：上传 ${stats.uploaded}，下载 ${stats.downloaded}');
        if (stats.conflicts > 0) {
          message.write('，冲突 ${stats.conflicts}');
        }
        if (stats.errors > 0) {
          message.write('，错误 ${stats.errors}');
          SnackBarUtils.showWarning(context, message.toString());
        } else {
          SnackBarUtils.showSuccess(context, message.toString());
        }
      }
    } on Object catch (error) {
      Log.custom('DesktopShell').warning('WebDAV 同步失败: $error');
      if (mounted) {
        SnackBarUtils.showError(context, 'WebDAV 同步失败：$error');
      }
    } finally {
      if (mounted) {
        setState(() => _syncing = false);
      }
    }
  }

  void _openRoute(String routeName) {
    unawaited(_flushEditor());
    context.pushNamed(routeName);
  }

  /// 桌面端设置入口：从窗口左缘抽出纸本目录面板，不离开三栏壳。
  /// 选中条目或按 Esc / 点击遮罩后收起；选中条目再进入对应子页。
  Future<void> _openSettingsDrawer() async {
    await _flushEditor();
    if (!mounted) {
      return;
    }
    final routeName = await showGeneralDialog<String>(
      context: context,
      barrierDismissible: true,
      barrierLabel: '关闭设置',
      barrierColor: Colors.black.withValues(alpha: 0.30),
      pageBuilder: (dialogContext, _, __) {
        return LayoutBuilder(
          builder: (context, constraints) {
            final panelWidth = constraints.maxWidth < 460
                ? constraints.maxWidth * 0.9
                : DesktopSettingsPanel.panelWidth;
            return Align(
              alignment: Alignment.centerLeft,
              child: SizedBox(
                width: panelWidth,
                height: constraints.maxHeight,
                child: DesktopSettingsPanel(
                  onClose: () => Navigator.of(dialogContext).pop(),
                  onSelectRoute: (name) =>
                      Navigator.of(dialogContext).pop(name),
                ),
              ),
            );
          },
        );
      },
      transitionBuilder: (context, animation, secondaryAnimation, child) {
        final curved = CurvedAnimation(
          parent: animation,
          curve: Curves.easeOutCubic,
          reverseCurve: Curves.easeInCubic,
        );
        final width = MediaQuery.sizeOf(context).width;
        final panelWidth =
            width < 460 ? width * 0.9 : DesktopSettingsPanel.panelWidth;
        return Transform.translate(
          offset: Offset(-(1 - curved.value) * panelWidth, 0),
          child: child,
        );
      },
    );
    if (!mounted) {
      return;
    }
    _shellFocusNode.requestFocus();
    if (routeName != null) {
      _openRoute(routeName);
    }
  }

  // ── 键盘快捷键 ────────────────────────────────────────────────────────────

  Map<ShortcutActivator, VoidCallback> _shortcuts() {
    return <ShortcutActivator, VoidCallback>{
      const SingleActivator(LogicalKeyboardKey.keyN, control: true): () {
        unawaited(_startNewNote());
      },
      const SingleActivator(LogicalKeyboardKey.keyN, meta: true): () {
        unawaited(_startNewNote());
      },
      const SingleActivator(LogicalKeyboardKey.keyF, control: true): () {
        _searchFocusNode.requestFocus();
        _searchController.selection = TextSelection(
          baseOffset: 0,
          extentOffset: _searchController.text.length,
        );
      },
      const SingleActivator(LogicalKeyboardKey.keyF, meta: true): () {
        _searchFocusNode.requestFocus();
        _searchController.selection = TextSelection(
          baseOffset: 0,
          extentOffset: _searchController.text.length,
        );
      },
      const SingleActivator(LogicalKeyboardKey.keyS, control: true): () {
        unawaited(_editorKey.currentState?.flushSave());
      },
      const SingleActivator(LogicalKeyboardKey.keyS, meta: true): () {
        unawaited(_editorKey.currentState?.flushSave());
      },
      const SingleActivator(LogicalKeyboardKey.digit1, control: true): () {
        unawaited(_selectSection(DesktopSection.all));
      },
      const SingleActivator(LogicalKeyboardKey.digit2, control: true): () {
        unawaited(_selectSection(DesktopSection.recent));
      },
      const SingleActivator(LogicalKeyboardKey.digit3, control: true): () {
        unawaited(_selectSection(DesktopSection.pinned));
      },
      const SingleActivator(LogicalKeyboardKey.digit4, control: true): () {
        unawaited(_selectSection(DesktopSection.todo));
      },
      const SingleActivator(LogicalKeyboardKey.f5): () {
        unawaited(_refresh());
      },
      const SingleActivator(LogicalKeyboardKey.escape): () {
        if (_searchFocusNode.hasFocus && _searchController.text.isNotEmpty) {
          _onClearSearch();
        }
      },
    };
  }

  // ── 界面 ──────────────────────────────────────────────────────────────────

  String _sectionTitle() {
    switch (_section) {
      case DesktopSection.all:
        return '全部笔记';
      case DesktopSection.recent:
        return '最近笔记';
      case DesktopSection.pinned:
        return '置顶笔记';
      case DesktopSection.todo:
        return '待办';
      case DesktopSection.tag:
        return _activeTag == null ? '标签' : '#${_activeTag!}';
    }
  }

  @override
  Widget build(BuildContext context) {
    final provider = context.watch<AppProvider>();
    final isSearchMode = _query.trim().isNotEmpty;
    final visible = _visibleNotes(provider);
    final selectedNote = _resolveSelectedNote(provider, visible);
    final tagTree = buildDesktopTagTree(_tagCounts);
    final webDavConfig = provider.webDavConfig;
    final lastWebDavResult = provider.lastWebDavResult;

    return CallbackShortcuts(
      bindings: _shortcuts(),
      child: Focus(
        focusNode: _shellFocusNode,
        autofocus: true,
        child: Scaffold(
          backgroundColor: Theme.of(context).colorScheme.surface,
          body: LayoutBuilder(
            builder: (context, constraints) {
              final width = constraints.maxWidth;
              final compact = width < DesktopTokens.compactBreakpoint;
              final collapsed = width < DesktopTokens.navCollapseBreakpoint;
              final listWidth = compact
                  ? 260.0
                  : (collapsed ? 270.0 : DesktopTokens.listWidth);

              final nav = DesktopNavPanel(
                section: _section,
                activeTag: _activeTag,
                collapsed: collapsed,
                totalNotes: provider.totalNotesCount,
                tagTree: tagTree,
                expandedTags: _expandedTags,
                webDavConfig: webDavConfig,
                lastWebDavResult: lastWebDavResult,
                webDavSyncing: _syncing,
                onNewNote: () => unawaited(_startNewNote()),
                onSelectSection: (section) =>
                    unawaited(_selectSection(section)),
                onSelectTag: (tag) => unawaited(_selectTag(tag)),
                onToggleTagExpanded: (path) {
                  setState(() {
                    if (!_expandedTags.remove(path)) {
                      _expandedTags.add(path);
                    }
                  });
                },
                onTagContextMenu: (tag, position) =>
                    unawaited(_onTagContextMenu(tag, position)),
                onOpenRoute: _openRoute,
                onOpenSettings: () => unawaited(_openSettingsDrawer()),
                onSyncNow: () => unawaited(_syncNow()),
                onOpenWebDav: () => _openRoute('webdavSettings'),
              );

              final list = SizedBox(
                width: listWidth,
                child: DesktopNoteList(
                  title: isSearchMode ? '搜索' : _sectionTitle(),
                  totalCount: isSearchMode
                      ? _searchResults.length
                      : (_section == DesktopSection.all
                          ? provider.totalNotesCount
                          : visible.length),
                  notes: visible,
                  selectedNoteId: _creatingDraft ? null : _selectedNoteId,
                  searchController: _searchController,
                  searchFocusNode: _searchFocusNode,
                  onSearchChanged: _onSearchChanged,
                  onClearSearch: _onClearSearch,
                  onSelect: (note) => unawaited(_selectNote(note)),
                  onContextMenu: (note, position) =>
                      unawaited(_onNoteContextMenu(note, position)),
                  onNewNote: () => unawaited(_startNewNote()),
                  onLoadMore: _loadMore,
                  onRefresh: () => unawaited(_refresh()),
                  sortOrder: provider.sortOrder,
                  onSortChanged: (order) {
                    unawaited(provider.setSortOrder(order));
                  },
                  loading: isSearchMode ? _searchLoading : provider.isLoading,
                  hasMore: isSearchMode ? _searchHasMore : provider.hasMoreData,
                  searching: _searchLoading,
                  isSearchMode: isSearchMode,
                  emptyTitle: isSearchMode
                      ? '没有找到匹配「${_query.trim()}」的笔记'
                      : _emptyTitleForSection(),
                  emptyHint: isSearchMode
                      ? '换个关键词试试，支持标题、正文与 #标签 的全文搜索'
                      : '点击「新建笔记」或按 Ctrl+N 开始记录',
                ),
              );

              final showDraft = _creatingDraft;
              final editor = showDraft || selectedNote != null
                  ? DesktopEditorPane(
                      key: _editorKey,
                      note: showDraft ? null : selectedNote,
                      draftContent: _draftSeed,
                      autoFocus: showDraft || _selectedNoteId == null,
                      onCreated: _onDraftCreated,
                      onDeleted: (note) => unawaited(_onNoteDeleted(note)),
                      onCancelDraft: _cancelDraft,
                      onTagTap: (tag) => unawaited(_selectTag(tag)),
                    )
                  : const _DesktopEmptyEditor();

              if (compact) {
                final editing = showDraft || selectedNote != null;
                return Row(
                  children: [
                    nav,
                    _paneHairline(context),
                    Expanded(child: editing ? editor : list),
                  ],
                );
              }

              return Row(
                children: [
                  nav,
                  _paneHairline(context),
                  list,
                  _paneHairline(context),
                  Expanded(child: editor),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  String _emptyTitleForSection() {
    switch (_section) {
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
}

/// 三栏之间的发丝竖线：与纸本目录的分割线同色（onSurface 8.5%）。
Widget _paneHairline(BuildContext context) =>
    Container(width: 1, color: DesktopTokens.hairline(context));

/// 没有选中笔记时的右侧空态：保持安静，只给一个线框图标和一行快捷键提示。
class _DesktopEmptyEditor extends StatelessWidget {
  const _DesktopEmptyEditor();

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final isDesktop = PlatformCapabilities.isDesktop;
    return ColoredBox(
      color: colors.surface,
      child: DesktopEmptyState(
        glyph: SettingsGlyph.editNote,
        iconSize: 40,
        title: '选择一篇笔记开始阅读或编辑',
        hint: isDesktop ? 'Ctrl+N 新建笔记 · Ctrl+F 搜索 · F5 刷新' : '',
      ),
    );
  }
}
