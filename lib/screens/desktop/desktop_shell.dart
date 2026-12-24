import 'dart:async';

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:inkpaper/models/note_model.dart';
import 'package:inkpaper/providers/app_provider.dart';
import 'package:inkpaper/screens/desktop/desktop_editor_pane.dart';
import 'package:inkpaper/screens/desktop/desktop_nav_panel.dart';
import 'package:inkpaper/screens/desktop/desktop_settings_page.dart';
import 'package:inkpaper/screens/desktop/desktop_tag_actions.dart';
import 'package:inkpaper/screens/desktop/shell/desktop_shell_actions.dart';
import 'package:inkpaper/screens/desktop/shell/desktop_shell_body.dart';
import 'package:inkpaper/screens/desktop/shell/desktop_shell_shortcuts.dart';
import 'package:inkpaper/screens/desktop/state/desktop_layout_controller.dart';
import 'package:inkpaper/screens/desktop/state/desktop_search_controller.dart';
import 'package:inkpaper/screens/desktop/state/desktop_tag_index_controller.dart';
import 'package:inkpaper/screens/desktop/state/desktop_workspace_controller.dart';
import 'package:inkpaper/services/database_service.dart';
import 'package:inkpaper/utils/logger.dart';
import 'package:inkpaper/utils/snackbar_utils.dart';
import 'package:provider/provider.dart';

/// 桌面端主壳：组装三栏布局、全局快捷键与生命周期；状态落在 `state/` 下
/// 四个 Controller，各栏经 `shell/` 连接器 Selector 精准订阅。
class DesktopShell extends StatefulWidget {
  const DesktopShell({
    super.key,
    this.sharedContent,
    this.openQuickNote = false,
    this.quickNoteTag,
    this.quickNoteActionToken,
    this.quickNoteVoice = false,
  });

  final String? sharedContent;
  final bool openQuickNote;
  final String? quickNoteTag;
  final String? quickNoteActionToken;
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

  late final DesktopWorkspaceController _workspace;
  late final DesktopLayoutController _layout;
  late final DesktopSearchController _search;
  late final DesktopTagIndexController _tagIndex;

  AppProvider? _provider;
  bool _syncing = false;
  String? _handledActionToken;

  @override
  void initState() {
    super.initState();
    _workspace = DesktopWorkspaceController();
    _layout = DesktopLayoutController();
    _search = DesktopSearchController();
    _tagIndex =
        DesktopTagIndexController(fetchVisibleNotes: _fetchVisibleNotes);
    _workspace.addListener(_onWorkspaceChanged);
    unawaited(_layout.load());
    WidgetsBinding.instance
        .addPostFrameCallback((_) => unawaited(_bootstrap()));
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final provider = context.read<AppProvider>();
    if (_provider != provider) {
      _provider?.removeListener(_onProviderChanged);
      _provider = provider;
      provider.addListener(_onProviderChanged);
      _tagIndex.refreshIfRevisionChanged(
        DatabaseService.notesRevision,
        isInitialized: provider.isInitialized,
      );
    }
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
    _workspace.removeListener(_onWorkspaceChanged);
    _search.dispose();
    _workspace.dispose();
    _layout.dispose();
    _tagIndex.dispose();
    _searchController.dispose();
    _searchFocusNode.dispose();
    _shellFocusNode.dispose();
    super.dispose();
  }

  Future<List<Note>> _fetchVisibleNotes() =>
      context.read<AppProvider>().getAllVisibleNotes();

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
    await _tagIndex.reload();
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
      await _actions().createFromSharedContent(shared);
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

  void _onWorkspaceChanged() {
    if (mounted) {
      setState(() {});
    }
  }

  void _onProviderChanged() {
    final provider = _provider;
    if (provider == null || !mounted) {
      return;
    }
    _tagIndex.refreshIfRevisionChanged(
      DatabaseService.notesRevision,
      isInitialized: provider.isInitialized,
    );
    final selectedId = _workspace.selectedNoteId;
    if (selectedId != null &&
        provider.pendingDeletedNoteIds.contains(selectedId)) {
      _workspace.clearSelection();
      // 删除是乐观更新：revision 还没 bump，主动排一次标签重建。
      unawaited(_tagIndex.onOptimisticDelete());
    }
  }

  Future<void> _flushEditor() async {
    try {
      await _editorKey.currentState?.flushSave();
    } on Object catch (error) {
      Log.custom('DesktopShell').warning('flushSave 失败: $error');
    }
  }

  Future<void> _selectNote(Note note) async {
    if (_workspace.selectedNoteId == note.id && !_workspace.creatingDraft) {
      return;
    }
    await _flushEditor();
    if (!mounted) {
      return;
    }
    _workspace.selectNote(note);
  }

  Future<void> _startNewNote({String? seed}) async {
    await _flushEditor();
    if (!mounted) {
      return;
    }
    _workspace.startNewNote(seed: seed);
  }

  void _cancelDraft() => _workspace.cancelDraft();

  void _onDraftCreated(Note note) => _workspace.onDraftCreated(note);

  Future<void> _onNoteDeleted(Note note) async {
    if (!mounted) {
      return;
    }
    _workspace.onNoteDeleted(note);
    await _tagIndex.onOptimisticDelete();
  }

  Future<void> _selectSection(DesktopSection section) async {
    if (section == DesktopSection.tag) {
      return;
    }
    if (_workspace.section == section &&
        _workspace.activeTag == null &&
        !_search.isSearching) {
      return;
    }
    await _flushEditor();
    if (!mounted) {
      return;
    }
    _search.clear();
    _workspace.selectSection(section);
  }

  Future<void> _selectTag(String tag) async {
    if (_workspace.section == DesktopSection.tag &&
        _workspace.activeTag == tag &&
        !_search.isSearching) {
      return;
    }
    await _flushEditor();
    if (!mounted) {
      return;
    }
    _search.clear();
    final parents = <String>[];
    var parent = DesktopTagActions.parentTagPath(tag);
    while (parent != null) {
      parents.add(parent);
      parent = DesktopTagActions.parentTagPath(parent);
    }
    _tagIndex.expandParents(parents);
    _workspace.selectTag(tag);
  }

  Future<void> _refresh() => _actions().refresh();

  void _loadMore() => _actions().loadMore();

  Future<void> _syncNow() async {
    if (_syncing) {
      return;
    }
    await _actions().syncNow(
      setSyncing: (value) {
        if (mounted) {
          setState(() => _syncing = value);
        }
      },
    );
  }

  void _openRoute(String routeName) {
    unawaited(_flushEditor());
    context.pushNamed(routeName);
  }

  void _openSettings(String location) {
    unawaited(_flushEditor());
    if (!mounted) {
      return;
    }
    _workspace.openSettings(location);
  }

  void _closeSettings() {
    _workspace.closeSettings();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _shellFocusNode.requestFocus();
      }
    });
  }

  DesktopShellActions _actions() => DesktopShellActions(
        context: context,
        provider: context.read<AppProvider>(),
        workspace: _workspace,
        tagIndex: _tagIndex,
        search: _search,
        flushEditor: _flushEditor,
        onSelectNote: _selectNote,
        onNoteDeleted: _onNoteDeleted,
        onOpenRoute: _openRoute,
      );

  Map<ShortcutActivator, VoidCallback> _shortcuts() =>
      buildDesktopShellShortcuts(
        onNewNote: () => unawaited(_startNewNote()),
        onFocusSearch: () {
          _searchFocusNode.requestFocus();
          _searchController.selection = TextSelection(
            baseOffset: 0,
            extentOffset: _searchController.text.length,
          );
        },
        onSave: () => unawaited(_editorKey.currentState?.flushSave()),
        onSelectSection: (section) => unawaited(_selectSection(section)),
        onRefresh: () => unawaited(_refresh()),
        onClearSearch: () {
          if (_searchFocusNode.hasFocus && _searchController.text.isNotEmpty) {
            _search.clear();
            _searchController.clear();
            _searchFocusNode.requestFocus();
          }
        },
      );

  @override
  Widget build(BuildContext context) {
    return MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: _workspace),
        ChangeNotifierProvider.value(value: _layout),
        ChangeNotifierProvider.value(value: _search),
        ChangeNotifierProvider.value(value: _tagIndex),
      ],
      child: CallbackShortcuts(
        bindings: _workspace.settingsOpen
            ? const <ShortcutActivator, VoidCallback>{}
            : _shortcuts(),
        child: Focus(
          focusNode: _shellFocusNode,
          autofocus: true,
          child: Scaffold(
            backgroundColor: Theme.of(context).colorScheme.surface,
            body: _workspace.settingsOpen
                ? DesktopSettingsPage(
                    initialLocation: _workspace.settingsLocation,
                    onExit: _closeSettings,
                  )
                : DesktopShellBody(
                    searchController: _searchController,
                    searchFocusNode: _searchFocusNode,
                    editorKey: _editorKey,
                    syncing: _syncing,
                    onNewNote: () => unawaited(_startNewNote()),
                    onSelectSection: (section) =>
                        unawaited(_selectSection(section)),
                    onSelectTag: (tag) => unawaited(_selectTag(tag)),
                    onSelectNote: (note) => unawaited(_selectNote(note)),
                    onNoteContextMenu: (note, position) =>
                        unawaited(_actions().noteContextMenu(note, position)),
                    onTagContextMenu: (tag, position) =>
                        unawaited(_actions().tagContextMenu(tag, position)),
                    onLoadMore: _loadMore,
                    onRefresh: () => unawaited(_refresh()),
                    onSyncNow: () => unawaited(_syncNow()),
                    onOpenRoute: _openRoute,
                    onOpenSettings: () => _openSettings('/preferences'),
                    onOpenWebDav: () => _openSettings('/webdav-settings'),
                    onEditorCreated: _onDraftCreated,
                    onEditorDeleted: (note) => unawaited(_onNoteDeleted(note)),
                    onCancelDraft: _cancelDraft,
                    onTagTap: (tag) => unawaited(_selectTag(tag)),
                  ),
          ),
        ),
      ),
    );
  }
}
