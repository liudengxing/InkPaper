import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:inkpaper/models/app_config_model.dart';
import 'package:inkpaper/models/note_model.dart';
import 'package:inkpaper/platform/desktop_autostart_service.dart';
import 'package:inkpaper/platform/desktop_backdrop_service.dart';
import 'package:inkpaper/platform/desktop_hotkey_service.dart';
import 'package:inkpaper/platform/desktop_notification_service.dart';
import 'package:inkpaper/platform/desktop_speech_service.dart';
import 'package:inkpaper/platform/desktop_tray_service.dart';
import 'package:inkpaper/platform/desktop_window_service.dart';
import 'package:inkpaper/providers/app_provider.dart';
import 'package:inkpaper/screens/desktop/desktop_editor_pane.dart';
import 'package:inkpaper/screens/desktop/desktop_liquid_glass.dart';
import 'package:inkpaper/screens/desktop/desktop_nav_panel.dart';
import 'package:inkpaper/screens/desktop/desktop_note_text.dart';
import 'package:inkpaper/screens/desktop/desktop_settings_page.dart';
import 'package:inkpaper/screens/desktop/desktop_tag_actions.dart';
import 'package:inkpaper/screens/desktop/shell/desktop_command_palette.dart';
import 'package:inkpaper/screens/desktop/shell/desktop_shell_actions.dart';
import 'package:inkpaper/screens/desktop/shell/desktop_shell_body.dart';
import 'package:inkpaper/screens/desktop/shell/desktop_shell_shortcuts.dart';
import 'package:inkpaper/screens/desktop/shell/desktop_shortcuts_dialog.dart';
import 'package:inkpaper/screens/desktop/shell/desktop_title_bar.dart';
import 'package:inkpaper/screens/desktop/shell/desktop_workspace_panel.dart';
import 'package:inkpaper/screens/desktop/state/desktop_layout_controller.dart';
import 'package:inkpaper/screens/desktop/state/desktop_search_controller.dart';
import 'package:inkpaper/screens/desktop/state/desktop_tag_index_controller.dart';
import 'package:inkpaper/screens/desktop/state/desktop_workspace_controller.dart';
import 'package:inkpaper/services/database_service.dart';
import 'package:inkpaper/services/mcp/mcp_controller.dart';
import 'package:inkpaper/services/mcp/mcp_note_handlers.dart';
import 'package:inkpaper/services/sync/webdav_v2_client.dart';
import 'package:inkpaper/services/webdav_auto_sync_scheduler.dart';
import 'package:inkpaper/services/webdav_folder_sync.dart';
import 'package:inkpaper/services/webdav_service.dart';
import 'package:inkpaper/state/app_lock_controller.dart';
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
    this.reminderLoader,
    this.reminderNotifier,
  });

  final String? sharedContent;
  final bool openQuickNote;
  final String? quickNoteTag;
  final String? quickNoteActionToken;
  final bool quickNoteVoice;

  /// 自定义提醒数据源（默认走 [DatabaseService.getNotesWithReminders] 窄查询）。
  final Future<List<Note>> Function()? reminderLoader;

  /// 自定义提醒派发器（默认走系统通知服务）；测试注入可精确计数派发次数。
  final Future<void> Function(Note note)? reminderNotifier;

  @override
  State<DesktopShell> createState() => _DesktopShellState();
}

/// 桌面提醒去重键：包含提醒时间戳，笔记改期后新提醒时间可再次触发。
String desktopReminderDedupKey(Note note, DateTime reminderTime) =>
    '${note.id}|${reminderTime.toIso8601String()}';

/// 从候选笔记中筛出本轮应触发的到点提醒：
/// - `reminderTime != null` 且已到点（`<= now`）；
/// - 跳过已在 [triggeredKeys] 中的 `'id|iso8601'` 去重键（改期后键变化可再触发）。
List<Note> selectDueDesktopReminders(
  Iterable<Note> candidates,
  DateTime now,
  Set<String> triggeredKeys,
) {
  final due = <Note>[];
  for (final note in candidates) {
    final reminder = note.reminderTime;
    if (reminder == null || reminder.isAfter(now)) {
      continue;
    }
    if (triggeredKeys.contains(desktopReminderDedupKey(note, reminder))) {
      continue;
    }
    due.add(note);
  }
  return due;
}

class _DesktopShellState extends State<DesktopShell>
    with WidgetsBindingObserver {
  final TextEditingController _searchController = TextEditingController();
  final FocusNode _searchFocusNode = FocusNode(debugLabel: 'desktop-search');
  final FocusNode _shellFocusNode = FocusNode(debugLabel: 'desktop-shell');
  final GlobalKey<DesktopEditorPaneState> _editorKey =
      GlobalKey<DesktopEditorPaneState>();
  final ValueNotifier<bool> _editorDirtyNotifier = ValueNotifier<bool>(false);

  late final DesktopWorkspaceController _workspace;
  late final DesktopLayoutController _layout;
  late final DesktopSearchController _search;
  late final DesktopTagIndexController _tagIndex;
  late final WebDavAutoSyncScheduler _autoSyncScheduler;
  final List<Completer<void>> _manualSyncWaiters = <Completer<void>>[];

  AppProvider? _provider;
  bool _syncing = false;
  bool _schedulerError = false;
  bool _lastZenMode = false;
  bool _paletteOpen = false;
  String? _handledActionToken;
  int _trashCount = 0;
  int _conflictCount = 0;
  int _lastNotesRevision = DatabaseService.notesRevision;
  int _lastLocalMutationRevision = 0;
  Timer? _reminderTimer;
  final Set<String> _triggeredReminders = <String>{};

  @override
  void initState() {
    super.initState();
    _workspace = DesktopWorkspaceController()
      ..setFlushEditorCallback(_flushEditor);
    _layout = DesktopLayoutController();
    _search = DesktopSearchController();
    _tagIndex =
        DesktopTagIndexController(fetchVisibleNotes: _fetchVisibleNotes);
    _lastZenMode = _layout.zenMode;
    _layout.addListener(_onLayoutChanged);
    _autoSyncScheduler = WebDavAutoSyncScheduler(
      onSync: _handleAutoSync,
      maxBackoffRetries: 8,
      isPermanentError: _isPermanentWebDavSyncError,
    );
    _autoSyncScheduler.addListener(_onSchedulerChanged);
    WidgetsBinding.instance.addObserver(this);
    HardwareKeyboard.instance.addHandler(_handleGlobalShortcutKey);
    // WP-12：Toast 点击 → 唤起主窗口并定位到对应笔记。
    DesktopNotificationService.instance.configureCallbacks(
      onNotificationTap: (noteId, reminderId) {
        unawaited(_onDesktopNotificationTap(noteId));
      },
    );
    // 轻量定时提醒检查：每 30 秒扫描到点未触发提醒，内存去重。
    _reminderTimer = Timer.periodic(const Duration(seconds: 30), (_) {
      unawaited(_checkDesktopReminders());
    });
    // WP-03 + Wave 2：壳挂载后注入关闭防丢回调与关闭到托盘回调（关闭前 flush
    // 编辑器未保存修改；偏好为「最小化到托盘」时隐藏窗口驻留托盘）。
    DesktopWindowService.instance.configureCloseHandlers(
      flushSave: _flushEditor,
      onMinimizeToTray: _minimizeToTray,
      onExit: _exitApplication,
    );
    McpController.instance.activeContextProvider = _provideMcpActiveContext;
    _initDesktopServices();
    unawaited(_layout.load());
    WidgetsBinding.instance
        .addPostFrameCallback((_) => unawaited(_bootstrap()));
  }

  /// 布局控制器变化：同步全局活动皮肤（供根层弹窗 / 路由 / Toast 继承），
  /// 并仅在禅模式切换时重建壳层（栏宽与视图由各自连接器精准订阅）。
  void _onLayoutChanged() {
    if (!mounted) {
      return;
    }
    if (DesktopPaperSkinScope.activeSkin.value != _layout.paperSkin) {
      DesktopPaperSkinScope.activeSkin.value = _layout.paperSkin;
    }
    if (_layout.zenMode != _lastZenMode) {
      _lastZenMode = _layout.zenMode;
      setState(() {});
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final provider = context.read<AppProvider>();
    if (_provider != provider) {
      _provider?.removeListener(_onProviderChanged);
      _provider = provider;
      _lastLocalMutationRevision = provider.localMutationRevision;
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
    HardwareKeyboard.instance.removeHandler(_handleGlobalShortcutKey);
    WidgetsBinding.instance.removeObserver(this);
    _reminderTimer?.cancel();
    _reminderTimer = null;
    DesktopNotificationService.instance.configureCallbacks();
    DesktopTrayService.instance.configureCallbacks();
    DesktopHotkeyService.instance.configureCallbacks();
    DesktopWindowService.instance.configureCloseHandlers(
      flushSave: () async {},
    );
    if (McpController.instance.activeContextProvider ==
        _provideMcpActiveContext) {
      McpController.instance.activeContextProvider = null;
    }
    _workspace.setFlushEditorCallback(null);
    _provider?.removeListener(_onProviderChanged);
    _layout.removeListener(_onLayoutChanged);
    _autoSyncScheduler.removeListener(_onSchedulerChanged);
    _autoSyncScheduler.dispose();
    for (final waiter in _manualSyncWaiters) {
      if (!waiter.isCompleted) {
        waiter.complete();
      }
    }
    _manualSyncWaiters.clear();
    _editorDirtyNotifier.dispose();
    _search.dispose();
    _workspace.dispose();
    _layout.dispose();
    _tagIndex.dispose();
    _searchController.dispose();
    _searchFocusNode.dispose();
    _shellFocusNode.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _autoSyncScheduler.onAppForeground();
    }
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
    _updateAutoSyncEnabled(provider);
    unawaited(_refreshAuxiliaryCounts());
    unawaited(_checkDesktopReminders());
    await _tagIndex.reload();
    if (!mounted) {
      return;
    }
    await _handleIncomingPayload();
    if (!mounted) {
      return;
    }
    final hasIncomingPayload =
        (widget.sharedContent?.trim().isNotEmpty ?? false) ||
            widget.openQuickNote ||
            widget.quickNoteVoice;
    if (!hasIncomingPayload &&
        !(_readAppLock()?.locked ?? false) &&
        provider.appConfig.autoShowEditorOnLaunch &&
        !_workspace.creatingDraft) {
      await _startNewNote();
      _focusEditorSoon();
    }
  }

  // ── Wave 3 装配：WebDAV 自动同步调度器 / 冲突与回收站计数 ────────────────

  void _updateAutoSyncEnabled(AppProvider provider) {
    final config = provider.webDavConfig;
    final enabled = config.enabled && config.isValid && config.autoSync;
    _autoSyncScheduler.setEnabled(enabled);
  }

  void _onSchedulerChanged() {
    if (!mounted) {
      return;
    }
    final status = _autoSyncScheduler.status;
    final active =
        status == SchedulerStatus.syncing || status == SchedulerStatus.pending;
    final hasError =
        status == SchedulerStatus.error || _autoSyncScheduler.lastError != null;
    if (active != _syncing || hasError != _schedulerError) {
      setState(() {
        _syncing = active;
        _schedulerError = hasError;
      });
    }
  }

  static bool _isPermanentWebDavSyncError(Object error) {
    if (error is WebDavSyncProtocolException) {
      return true;
    }
    if (error is WebDavException) {
      final status = error.statusCode;
      return status == 401 || status == 403;
    }
    return false;
  }

  Future<void> _handleAutoSync(SyncTrigger trigger) async {
    try {
      if (!mounted) {
        return;
      }
      final provider = context.read<AppProvider>();
      if (provider.webDavConfig.enabled && provider.webDavConfig.isValid) {
        try {
          final stats = await provider.syncWithWebDav();
          if (stats != null && stats.rateLimited) {
            final resumeAt = provider.webDavRateLimitResumeAt ??
                DateTime.now().add(AppProvider.webDavRateLimitCooldown);
            _autoSyncScheduler.pauseUntil(resumeAt);
            return;
          }
          if (stats != null && stats.errors > 0) {
            throw StateError('WebDAV 同步完成但包含 ${stats.errors} 个错误');
          }
          _autoSyncScheduler.clearPause();
        } on WebDavV2SetupRequired catch (error) {
          if (trigger == SyncTrigger.manual && mounted) {
            SnackBarUtils.showWarning(context, error.message);
            _openSettings('/webdav-settings');
            return;
          }
          // V2 首次手动绑定未完成：静默跳过本轮自动同步（不外抛），
          // 避免调度器进入指数退避重试循环；待手动绑定后恢复正常自动同步。
          Log.custom('DesktopShell')
              .info('V2 未完成首次绑定，跳过本轮自动同步: ${error.message}');
        }
      }
      if (mounted) {
        await _refreshAuxiliaryCounts();
      }
    } finally {
      final waiters = List<Completer<void>>.from(_manualSyncWaiters);
      _manualSyncWaiters.clear();
      for (final waiter in waiters) {
        if (!waiter.isCompleted) {
          waiter.complete();
        }
      }
    }
  }

  AppLockController? _readAppLock() {
    if (!mounted) {
      return null;
    }
    try {
      return Provider.of<AppLockController>(context, listen: false);
    } on ProviderNotFoundException {
      return null;
    }
  }

  /// 每 30 秒扫描当前笔记窗口中已到点的提醒；同一笔记本次运行只弹一次。
  Future<void> _checkDesktopReminders() async {
    if (!mounted) {
      return;
    }
    final provider = _provider ?? context.read<AppProvider>();
    if (!provider.isInitialized) {
      return;
    }
    final loader = widget.reminderLoader ??
        () => DatabaseService().getNotesWithReminders();
    final List<Note> candidates;
    try {
      candidates = await loader();
    } on Object catch (error) {
      Log.custom('DesktopNotification').warning('提醒窄查询失败: $error');
      return;
    }
    if (!mounted) {
      return;
    }
    final now = DateTime.now();
    final due = selectDueDesktopReminders(candidates, now, _triggeredReminders);
    for (final note in due) {
      final reminderTime = note.reminderTime;
      if (reminderTime == null) {
        continue;
      }
      final key = desktopReminderDedupKey(note, reminderTime);
      final notifier = widget.reminderNotifier;
      if (notifier != null) {
        try {
          await notifier(note);
        } on Object catch (error) {
          Log.custom('DesktopNotification').warning('桌面提醒派发失败: $error');
        }
        _triggeredReminders.add(key);
        continue;
      }
      final isLocked = _readAppLock()?.locked ?? false;
      final title =
          isLocked ? '笔记提醒' : DesktopNoteText.titleOf(note.content).trim();
      final snippet =
          isLocked ? '有一条笔记提醒' : DesktopNoteText.snippetOf(note.content).trim();
      final identifier = await DesktopNotificationService.instance.show(
        title: title.isEmpty ? '笔记提醒' : title,
        body: isLocked ? '有一条笔记提醒' : (snippet.isEmpty ? '提醒时间到了' : snippet),
        noteId: note.id,
        reminderId: reminderTime.toIso8601String(),
      );
      // 平台不支持/未初始化时 show 返回 null，也记入内存去重避免每轮重试。
      if (identifier != null ||
          !DesktopNotificationService.instance.isPlatformEnabled) {
        _triggeredReminders.add(key);
      }
    }
  }

  /// 点击提醒 Toast：唤起主窗口、取消提醒并选中对应笔记。
  Future<void> _onDesktopNotificationTap(String? noteId) async {
    try {
      await DesktopWindowService.instance.showAndFocus();
    } on Object catch (error) {
      Log.custom('DesktopNotification').warning('唤起窗口失败: $error');
    }
    if (!mounted || noteId == null || noteId.isEmpty) {
      return;
    }
    final appProvider = _provider ?? context.read<AppProvider>();
    await appProvider.cancelNoteReminder(noteId);
    if (!mounted) {
      return;
    }
    await _openNoteFromWorkspace(noteId);
  }

  Future<void> _refreshAuxiliaryCounts() async {
    if (!mounted) {
      return;
    }
    final provider = _provider ?? context.read<AppProvider>();
    var trash = _trashCount;
    var conflicts = _conflictCount;
    try {
      trash = await provider.countRecentlyDeletedNotes();
    } on Object {
      // 测试 fake / 平台通道缺失时保持既有计数。
    }
    try {
      final logs = await provider.readDesktopSyncConflictLog();
      conflicts = logs.length;
    } on Object {
      // 状态文件不可读时按无冲突处理。
    }
    if (!mounted) {
      return;
    }
    if (trash != _trashCount || conflicts != _conflictCount) {
      setState(() {
        _trashCount = trash;
        _conflictCount = conflicts;
      });
    }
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
    if (widget.openQuickNote || widget.quickNoteVoice) {
      final tag = widget.quickNoteTag?.trim().replaceAll('#', '');
      final seed = (tag != null && tag.isNotEmpty) ? '#$tag ' : '';
      await _startNewNote(seed: seed);
      if (!mounted) {
        return;
      }
      if (widget.quickNoteVoice) {
        // Wave 4 / WP-13：简洁速记语音入口改为启动编辑区离线语音速记。
        unawaited(_editorKey.currentState?.startVoiceInput());
      }
    }
  }

  void _onProviderChanged() {
    final provider = _provider;
    if (provider == null || !mounted) {
      return;
    }
    _updateAutoSyncEnabled(provider);
    final localMutRev = provider.localMutationRevision;
    if (localMutRev != _lastLocalMutationRevision) {
      _lastLocalMutationRevision = localMutRev;
      _autoSyncScheduler.markLocalChange();
    }
    final revision = DatabaseService.notesRevision;
    if (revision != _lastNotesRevision) {
      _lastNotesRevision = revision;
      unawaited(_refreshAuxiliaryCounts());
    }
    _tagIndex.refreshIfRevisionChanged(
      revision,
      isInitialized: provider.isInitialized,
    );
    final pendingDeleted = provider.pendingDeletedNoteIds;
    if (pendingDeleted.isNotEmpty) {
      final hadSelected = _workspace.selectedNoteId != null &&
          pendingDeleted.contains(_workspace.selectedNoteId);
      _workspace.removeDeletedTabs(pendingDeleted);
      if (hadSelected) {
        // 删除是乐观更新：revision 还没 bump，主动排一次标签重建。
        unawaited(_tagIndex.onOptimisticDelete());
      }
    }
  }

  Future<void> _flushEditor() async {
    try {
      await _editorKey.currentState?.flushSave();
    } on Object catch (error) {
      Log.custom('DesktopShell').warning('flushSave 失败: $error');
    }
  }

  // ── Wave 2 装配：自定义标题栏 / 系统托盘 / 全局速记热键 ────────────────────

  /// 注入托盘与热键回调并确保后端就绪（test 环境平台通道缺失时静默降级）。
  void _initDesktopServices() {
    DesktopTrayService.instance.configureCallbacks(
      onShowWindow: _showMainWindow,
      onNewNote: _trayNewNote,
      onQuickCapture: _quickCapture,
      onToggleMcp: _toggleMcpFromTray,
      onExit: _exitFromTray,
    );
    DesktopHotkeyService.instance.configureCallbacks(
      onQuickCapture: _quickCapture,
    );
    unawaited(_ensureDesktopServices());
  }

  Future<void> _ensureDesktopServices() async {
    try {
      await DesktopTrayService.instance.ensureInitialized();
    } on Object catch (error) {
      Log.custom('DesktopTray').warning('托盘初始化失败: $error');
    }
    try {
      await DesktopHotkeyService.instance.ensureInitialized();
    } on Object catch (error) {
      Log.custom('DesktopHotkey').warning('热键初始化失败: $error');
    }
  }

  /// 从托盘 / 热键唤起主窗口并聚焦。
  Future<void> _showMainWindow() async {
    await DesktopWindowService.instance.showAndFocus();
    unawaited(DesktopWindowService.instance.refreshMaximized());
  }

  /// 关闭到托盘：保留进程与界面状态，仅隐藏窗口（托盘驻留）；
  /// 编辑器落盘已由 `DesktopWindowService` 带超时执行。
  Future<void> _minimizeToTray() async {
    final appLock = _readAppLock();
    if (appLock != null && appLock.enabled) {
      unawaited(appLock.lock());
    }
    await DesktopWindowService.instance.hideWindow();
    try {
      await DesktopTrayService.instance.show();
    } on Object catch (error) {
      Log.custom('DesktopTray').warning('托盘驻留失败: $error');
    }
  }

  Future<McpActiveContext?> _provideMcpActiveContext() async {
    if (!mounted) {
      return null;
    }
    final selectedId = _workspace.selectedNoteId;
    final activeTagFilter = _workspace.activeTag;
    final viewMode = _workspace.view.name;
    Note? activeNote;
    if (selectedId != null && selectedId.isNotEmpty) {
      final provider = context.read<AppProvider>();
      for (final note in provider.notes) {
        if (note.id == selectedId) {
          activeNote = note;
          break;
        }
      }
      activeNote ??= await DatabaseService().getNoteById(selectedId);
    }
    if (activeNote == null &&
        (activeTagFilter == null || activeTagFilter.isEmpty)) {
      return null;
    }
    return McpActiveContext(
      noteId: activeNote?.id,
      content: activeNote?.content,
      tags: activeNote?.tags ?? const <String>[],
      activeTagFilter: activeTagFilter,
      viewMode: viewMode,
    );
  }

  /// 退出收尾：释放托盘图标 / 全局热键 / 语音 / 通知等资源
  /// （编辑器落盘已由 `DesktopWindowService` 带超时执行）。
  Future<void> _exitApplication() async {
    unawaited(DesktopSpeechService.instance.dispose());
    try {
      await McpController.instance.shutdown();
    } on Object catch (error) {
      Log.custom('McpServer').warning('MCP 服务停止失败: $error');
    }
    try {
      await DesktopTrayService.instance.dispose();
    } on Object catch (error) {
      Log.custom('DesktopTray').warning('托盘释放失败: $error');
    }
    try {
      await DesktopHotkeyService.instance.dispose();
    } on Object catch (error) {
      Log.custom('DesktopHotkey').warning('热键释放失败: $error');
    }
    _autoSyncScheduler.dispose();
    _reminderTimer?.cancel();
    _reminderTimer = null;
    try {
      await DesktopNotificationService.instance.dispose();
    } on Object catch (error) {
      Log.custom('DesktopNotification').warning('通知释放失败: $error');
    }
    try {
      await DesktopAutostartService.instance.dispose();
    } on Object catch (error) {
      Log.custom('DesktopAutostart').warning('自启服务释放失败: $error');
    }
  }

  /// 从托盘菜单快速启停本地 MCP 服务。
  Future<void> _toggleMcpFromTray() async {
    final controller = McpController.instance;
    final nextEnabled = !controller.isRunning;
    try {
      await controller.updateConfig(
        controller.config.copyWith(enabled: nextEnabled),
      );
    } on Object catch (error) {
      Log.custom('McpServer').warning('托盘切换 MCP 状态失败: $error');
    }
  }

  /// 托盘菜单「退出」：不经过原生关闭信号，先带超时落盘编辑器，再收尾销毁窗口。
  Future<void> _exitFromTray() async {
    try {
      await _flushEditor().timeout(const Duration(seconds: 2));
    } on Object catch (error) {
      Log.custom('DesktopShell').warning('托盘退出落盘超时或失败: $error');
    }
    await _exitApplication();
    await DesktopWindowService.instance.destroyWindow();
  }

  void _focusEditorSoon() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _editorKey.currentState?.focusEditor();
      }
    });
  }

  /// 托盘「新建速记」：唤起主窗口（退出设置页）并新建草稿；锁定态仅唤起窗口。
  Future<void> _trayNewNote() async {
    await _showMainWindow();
    if (!mounted || (_readAppLock()?.locked ?? false)) {
      return;
    }
    if (_workspace.settingsOpen) {
      _workspace.closeSettings();
    }
    await _startNewNote();
    _focusEditorSoon();
  }

  /// 全局热键 `Ctrl+Shift+N` / 托盘「快速速记」：唤起窗口并新建速记；锁定态仅唤起窗口。
  Future<void> _quickCapture() async {
    await _showMainWindow();
    if (!mounted || (_readAppLock()?.locked ?? false)) {
      return;
    }
    if (_workspace.settingsOpen) {
      _workspace.closeSettings();
    }
    await _startNewNote();
    _focusEditorSoon();
  }

  Future<void> _selectNote(Note note) async {
    if (_workspace.selectedNoteId == note.id &&
        !_workspace.creatingDraft &&
        !_workspace.settingsOpen &&
        _workspace.view == DesktopWorkspaceView.notes) {
      return;
    }
    await _flushEditor();
    if (!mounted) {
      return;
    }
    _workspace.closeSettings();
    _editorDirtyNotifier.value = false;
    _workspace.selectNote(note);
  }

  Future<void> _startNewNote({String? seed}) async {
    await _flushEditor();
    if (!mounted) {
      return;
    }
    _workspace.closeSettings();
    _editorDirtyNotifier.value = false;
    _workspace.startNewNote(seed: seed);
  }

  /// 右键「在新标签页打开」/ 中键点击：保留已有标签并激活新标签。
  Future<void> _openInNewTab(Note note) async {
    await _flushEditor();
    if (!mounted) {
      return;
    }
    _editorDirtyNotifier.value = false;
    _workspace.openTab(note.id, note: note);
  }

  Future<void> _selectTab(String noteId) async {
    if (_workspace.selectedNoteId == noteId) {
      return;
    }
    await _flushEditor();
    if (!mounted) {
      return;
    }
    final provider = context.read<AppProvider>();
    final note = provider.getNoteById(noteId) ??
        await provider.databaseService.getNoteById(noteId);
    if (!mounted) {
      return;
    }
    _editorDirtyNotifier.value = false;
    _workspace.openTab(noteId, note: note);
  }

  Future<void> _closeTab(String noteId) async {
    await _flushEditor();
    if (!mounted) {
      return;
    }
    _workspace.closeTab(noteId);
  }

  Future<void> _closeOtherTabs(String keepId) async {
    await _flushEditor();
    if (!mounted) {
      return;
    }
    _workspace.closeOtherTabs(keepId);
  }

  Future<void> _closeAllTabs() async {
    await _flushEditor();
    if (!mounted) {
      return;
    }
    _workspace.closeAllTabs();
  }

  /// 从待办中心 / 回收站等视图定位到原笔记并切回三栏。
  Future<void> _openNoteFromWorkspace(String noteId) async {
    await _flushEditor();
    if (!mounted) {
      return;
    }
    final provider = context.read<AppProvider>();
    final note = provider.getNoteById(noteId) ??
        await provider.databaseService.getNoteById(noteId);
    if (!mounted || note == null) {
      return;
    }
    _workspace.closeSettings();
    _editorDirtyNotifier.value = false;
    _workspace.selectNote(note);
  }

  /// 本地数据变更后：通知调度器防抖同步并刷新回收站 / 冲突计数。
  void _onLocalMutation() {
    _autoSyncScheduler.markLocalChange();
    unawaited(_refreshAuxiliaryCounts());
  }

  Future<void> _selectView(DesktopWorkspaceView view) async {
    await _flushEditor();
    if (!mounted) {
      return;
    }
    if (_workspace.settingsOpen) {
      _workspace.closeSettings();
    }
    _workspace.setView(view);
    if (view == DesktopWorkspaceView.trash ||
        view == DesktopWorkspaceView.syncConflict ||
        view == DesktopWorkspaceView.remoteTrash) {
      unawaited(_refreshAuxiliaryCounts());
    }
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
        !_workspace.settingsOpen &&
        _workspace.view == DesktopWorkspaceView.notes &&
        !_search.isSearching) {
      return;
    }
    await _flushEditor();
    if (!mounted) {
      return;
    }
    _workspace.closeSettings();
    _search.clear();
    _searchController.clear();
    _workspace.selectSection(section);
  }

  Future<void> _selectTag(String tag) async {
    if (_workspace.section == DesktopSection.tag &&
        _workspace.activeTag == tag &&
        !_workspace.settingsOpen &&
        _workspace.view == DesktopWorkspaceView.notes &&
        !_search.isSearching) {
      return;
    }
    await _flushEditor();
    if (!mounted) {
      return;
    }
    _workspace.closeSettings();
    _search.clear();
    _searchController.clear();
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
    await _flushEditor();
    if (!mounted) {
      return;
    }
    if (_autoSyncScheduler.isEnabled) {
      final waiter = Completer<void>();
      _manualSyncWaiters.add(waiter);
      _autoSyncScheduler.manualSync();
      await waiter.future;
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

  // ── Wave 1 装配：禅模式 / 命令面板 / 快捷键作用域 ───────────────────────────

  /// 切换禅模式；退出时把焦点还给壳层以恢复全局快捷键。
  void _toggleZenMode() {
    _layout.setZenMode(!_layout.zenMode);
    if (!_layout.zenMode) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          _shellFocusNode.requestFocus();
        }
      });
    }
  }

  /// 标题栏左侧折叠按钮：禅模式下先退出禅模式；否则切换导航折叠态。
  void _toggleNavFromTitleBar() {
    if (_layout.zenMode) {
      _toggleZenMode();
      return;
    }
    _layout.setNavCollapsed(!_layout.navCollapsed);
  }

  /// 聚焦全局搜索框并全选已有内容。
  void _focusSearchField() {
    _searchFocusNode.requestFocus();
    _searchController.selection = TextSelection(
      baseOffset: 0,
      extentOffset: _searchController.text.length,
    );
  }

  /// 任意位置聚焦全局搜索（`Ctrl+Shift+F`）：禅模式下先退出禅模式。
  void _focusGlobalSearch() {
    if (_layout.zenMode) {
      _layout.setZenMode(false);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          _focusSearchField();
        }
      });
      return;
    }
    _focusSearchField();
  }

  /// `Ctrl+F` 作用域约定：焦点在编辑区（或文内查找已打开）时打开文内查找，
  /// 焦点在编辑区外时聚焦全局搜索。
  void _handleCtrlF() {
    final editor = _editorKey.currentState;
    if (editor != null && (editor.hasEditorFocus || editor.isFindOpen)) {
      editor.openFind();
      return;
    }
    _focusSearchField();
  }

  /// `Esc` 优先级：关闭文内查找 → 退出禅模式 → 清空全局搜索。
  void _handleEscape() {
    final editor = _editorKey.currentState;
    if (editor != null && editor.isFindOpen) {
      editor.closeFind();
      return;
    }
    if (_layout.zenMode) {
      _toggleZenMode();
      return;
    }
    if (_searchFocusNode.hasFocus && _searchController.text.isNotEmpty) {
      _search.clear();
      _searchController.clear();
      _searchFocusNode.requestFocus();
    }
  }

  void _toggleTheme() {
    final provider = _provider ?? context.read<AppProvider>();
    unawaited(provider.toggleDarkMode());
  }

  void _selectAppearance(DesktopAppearance appearance) {
    final provider = _provider ?? context.read<AppProvider>();
    switch (appearance) {
      case DesktopAppearance.cleanWhite:
        _layout.setPaperSkin(DesktopPaperSkin.cleanWhite);
        unawaited(provider.setThemeSelection(AppConfig.THEME_LIGHT));
      case DesktopAppearance.warmPaper:
        _layout.setPaperSkin(DesktopPaperSkin.warmPaper);
        unawaited(provider.setThemeSelection(AppConfig.THEME_LIGHT));
      case DesktopAppearance.dark:
        if (_layout.paperSkin == DesktopPaperSkin.liquidGlass) {
          _layout.setPaperSkin(DesktopPaperSkin.cleanWhite);
        }
        unawaited(provider.setThemeSelection(AppConfig.THEME_DARK));
      case DesktopAppearance.liquidGlass:
        _layout.setPaperSkin(DesktopPaperSkin.liquidGlass);
        unawaited(provider.setThemeSelection(AppConfig.THEME_LIGHT));
      case DesktopAppearance.darkLiquidGlass:
        _layout.setPaperSkin(DesktopPaperSkin.liquidGlass);
        unawaited(provider.setThemeSelection(AppConfig.THEME_DARK));
    }
  }

  /// Ctrl+/：打开纸本快捷键速查表。
  Future<void> _showShortcutsDialog() async {
    if (!mounted) {
      return;
    }
    await showDesktopShortcutsDialog(context);
    if (mounted) {
      _shellFocusNode.requestFocus();
    }
  }

  /// 打开全局命令面板（Ctrl+K / Ctrl+P）：数据源 = 笔记列表 + 标签树 + 内置命令。
  Future<void> _openCommandPalette() async {
    if (_paletteOpen || !mounted) {
      return;
    }
    _paletteOpen = true;
    try {
      final provider = _provider ?? context.read<AppProvider>();
      final sourceNotes = _tagIndex.allVisibleNotes.isNotEmpty
          ? _tagIndex.allVisibleNotes
          : provider.notes;
      final data = DesktopCommandPaletteData(
        notes: <DesktopPaletteNote>[
          for (final note in sourceNotes)
            DesktopPaletteNote(
              id: note.id,
              title: DesktopNoteText.titleOf(note.content),
              firstTag: note.tags.isEmpty ? null : note.tags.first,
              tags: note.tags,
            ),
        ],
        tags: <DesktopPaletteTag>[
          for (final entry in _tagIndex.tagCounts.entries)
            DesktopPaletteTag(tag: entry.key, count: entry.value),
        ],
        commands: buildDesktopDefaultCommands(
          onNewNote: () => unawaited(_startNewNote()),
          onSyncNow: _syncNow,
          onToggleTheme: _toggleTheme,
          onToggleZenMode: _toggleZenMode,
          onOpenSettings: () => _openSettings('/preferences'),
          onOpenRandomWalk: () =>
              unawaited(_selectView(DesktopWorkspaceView.randomWalk)),
          onOpenAiInsight: () =>
              unawaited(_selectView(DesktopWorkspaceView.aiInsight)),
          onAskNote: () =>
              unawaited(_selectView(DesktopWorkspaceView.noteChat)),
          onOpenTrash: () => unawaited(_selectView(DesktopWorkspaceView.trash)),
          onOpenTodoCenter: () =>
              unawaited(_selectView(DesktopWorkspaceView.todo)),
          onShowShortcuts: () => unawaited(_showShortcutsDialog()),
        ),
      );
      final result = await showDesktopCommandPalette(
        context,
        data: data,
        onSelectNote: (id) {
          var note = provider.getNoteById(id) ?? _workspace.cachedNoteFor(id);
          if (note == null) {
            for (final candidate in _tagIndex.allVisibleNotes) {
              if (candidate.id == id) {
                note = candidate;
                break;
              }
            }
          }
          if (note != null) {
            unawaited(_selectNote(note));
          }
        },
        onSelectTag: (tag) => unawaited(_selectTag(tag)),
      );
      if (!mounted) {
        return;
      }
      // 命令是异步执行的：命令面板关闭后再兜底归还壳层焦点。
      if (result != null &&
          result.invokedCommand == null &&
          result.selectedNoteId == null &&
          result.selectedTag == null) {
        _shellFocusNode.requestFocus();
      }
    } finally {
      _paletteOpen = false;
    }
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
        onOpenWebDavSettings: () => _openSettings('/webdav-settings'),
        onOpenInNewTab: _openInNewTab,
      );

  late final Map<ShortcutActivator, VoidCallback> _cachedShortcuts =
      buildDesktopShellShortcuts(
    onNewNote: () => unawaited(_startNewNote()),
    onFocusSearch: _handleCtrlF,
    onFocusGlobalSearch: _focusGlobalSearch,
    onOpenCommandPalette: () => unawaited(_openCommandPalette()),
    onToggleZenMode: _toggleZenMode,
    onShowShortcuts: () => unawaited(_showShortcutsDialog()),
    onSave: () => unawaited(_editorKey.currentState?.flushSave()),
    onSelectSection: (section) => unawaited(_selectSection(section)),
    onRefresh: () => unawaited(_refresh()),
    onClearSearch: _handleEscape,
    onEscape: _handleEscape,
  );

  bool _handleGlobalShortcutKey(KeyEvent event) {
    if (!mounted ||
        _workspace.settingsOpen ||
        _paletteOpen ||
        event is! KeyDownEvent) {
      return false;
    }
    // 纯打字按键（无修饰键且非 F5）直接短路，避免每次敲击都查 ModalRoute 并遍历快捷键表。
    final keyboard = HardwareKeyboard.instance;
    if (!keyboard.isControlPressed &&
        !keyboard.isMetaPressed &&
        !keyboard.isAltPressed &&
        event.logicalKey != LogicalKeyboardKey.f5) {
      return false;
    }
    if (!(ModalRoute.of(context)?.isCurrent ?? true)) {
      return false;
    }
    // 不吞 Esc：留给弹窗、浮层、查找栏、补全菜单与 CallbackShortcuts 按焦点优先级处理。
    if (event.logicalKey == LogicalKeyboardKey.escape) {
      return false;
    }
    // 光标在编辑区内时，Ctrl+/ 交给编辑区切换实时渲染 / 纯源码，
    // Ctrl+K 交给编辑区插入 Markdown 链接（命令面板仍可用 Ctrl+P 打开）。
    final hasEditorFocus = _editorKey.currentState?.hasEditorFocus ?? false;
    if (hasEditorFocus &&
        !keyboard.isShiftPressed &&
        !keyboard.isAltPressed &&
        (event.logicalKey == LogicalKeyboardKey.slash ||
            event.logicalKey == LogicalKeyboardKey.keyK)) {
      return false;
    }
    for (final entry in _cachedShortcuts.entries) {
      if (entry.key.accepts(event, keyboard)) {
        entry.value();
        return true;
      }
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    return MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: _workspace),
        ChangeNotifierProvider.value(value: _layout),
        ChangeNotifierProvider.value(value: _search),
        ChangeNotifierProvider.value(value: _tagIndex),
      ],
      child: Selector<DesktopWorkspaceController, bool>(
        selector: (_, w) => w.settingsOpen,
        builder: (context, settingsOpen, _) {
          return Selector<DesktopWorkspaceController, String>(
            selector: (_, w) => w.settingsLocation,
            builder: (context, settingsLocation, _) {
              return CallbackShortcuts(
                bindings: settingsOpen
                    ? const <ShortcutActivator, VoidCallback>{}
                    : <ShortcutActivator, VoidCallback>{
                        const SingleActivator(LogicalKeyboardKey.escape):
                            _handleEscape,
                      },
                child: Focus(
                  focusNode: _shellFocusNode,
                  autofocus: true,
                  child: Selector<
                      DesktopLayoutController,
                      ({
                        DesktopPaperSkin paperSkin,
                        DesktopGlassBackdropMode backdropMode,
                      })>(
                    selector: (_, layout) => (
                      paperSkin: layout.paperSkin,
                      backdropMode: layout.glassBackdropMode,
                    ),
                    builder: (context, skinState, _) {
                      final paperSkin = skinState.paperSkin;
                      final backdropMode = skinState.backdropMode;
                      final isDark =
                          Theme.of(context).brightness == Brightness.dark;
                      final isGlass = paperSkin == DesktopPaperSkin.liquidGlass;
                      unawaited(
                        DesktopBackdropService.instance.apply(
                          skin: paperSkin,
                          isDark: isDark,
                          mode: backdropMode,
                        ),
                      );
                      final shellContent = Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          // Wave 2：自绘纸本标题栏（原生标题栏已在 applyRestoredGeometry
                          // 中隐藏）；仅订阅 navCollapsed / zenMode，避免拖拽栏宽每帧重建顶栏。
                          Selector<DesktopLayoutController,
                              ({bool navCollapsed, bool zenMode})>(
                            selector: (_, layout) => (
                              navCollapsed: layout.navCollapsed,
                              zenMode: layout.zenMode,
                            ),
                            builder: (context, layoutState, _) =>
                                ValueListenableBuilder<bool>(
                              valueListenable: DesktopWindowService
                                  .instance.isMaximizedNotifier,
                              builder: (context, isMaximized, _) {
                                final window = DesktopWindowService.instance;
                                final schedulerError = _schedulerError;
                                final appearance = isDark
                                    ? (isGlass
                                        ? DesktopAppearance.darkLiquidGlass
                                        : DesktopAppearance.dark)
                                    : switch (paperSkin) {
                                        DesktopPaperSkin.warmPaper =>
                                          DesktopAppearance.warmPaper,
                                        DesktopPaperSkin.liquidGlass =>
                                          DesktopAppearance.liquidGlass,
                                        DesktopPaperSkin.cleanWhite =>
                                          DesktopAppearance.cleanWhite,
                                      };
                                return Selector<AppProvider, bool>(
                                  selector: (_, p) =>
                                      p.lastWebDavResult?.success == false,
                                  builder: (context, lastSyncFailed, _) =>
                                      DesktopTitleBar(
                                    navCollapsed: layoutState.navCollapsed,
                                    zenMode: layoutState.zenMode,
                                    appearance: appearance,
                                    onSelectAppearance: _selectAppearance,
                                    glassBackdropMode: backdropMode,
                                    onSelectGlassBackdropMode:
                                        _layout.setGlassBackdropMode,
                                    syncState: _syncing
                                        ? DesktopTitleSyncState.syncing
                                        : (lastSyncFailed ||
                                                schedulerError ||
                                                _conflictCount > 0
                                            ? DesktopTitleSyncState.error
                                            : DesktopTitleSyncState.idle),
                                    isMaximized: isMaximized,
                                    onToggleNav: _toggleNavFromTitleBar,
                                    onExitZenMode: _toggleZenMode,
                                    onOpenCommandPalette: () =>
                                        unawaited(_openCommandPalette()),
                                    onSyncTap: () => unawaited(_syncNow()),
                                    onMinimize: () =>
                                        unawaited(window.minimizeWindow()),
                                    onMaximizeToggle: () => unawaited(
                                      window.toggleMaximizeWindow(),
                                    ),
                                    onClose: () =>
                                        unawaited(window.requestClose()),
                                    onBeginDrag: () => unawaited(
                                      window.startDraggingWindow(),
                                    ),
                                    onDoubleTapTitle: () => unawaited(
                                      window.toggleMaximizeWindow(),
                                    ),
                                  ),
                                );
                              },
                            ),
                          ),
                          Expanded(
                            child: settingsOpen
                                ? DesktopSettingsPage(
                                    initialLocation: settingsLocation,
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
                                    onSelectTag: (tag) =>
                                        unawaited(_selectTag(tag)),
                                    onSelectNote: (note) =>
                                        unawaited(_selectNote(note)),
                                    onNoteContextMenu: (note, position) =>
                                        unawaited(
                                      _actions()
                                          .noteContextMenu(note, position),
                                    ),
                                    onTagContextMenu: (tag, position) =>
                                        unawaited(
                                      _actions().tagContextMenu(tag, position),
                                    ),
                                    onLoadMore: _loadMore,
                                    onRefresh: () => unawaited(_refresh()),
                                    onSyncNow: () => unawaited(_syncNow()),
                                    onOpenRoute: _openRoute,
                                    onOpenSettings: () =>
                                        _openSettings('/preferences'),
                                    onOpenWebDav: () =>
                                        _openSettings('/webdav-settings'),
                                    onSelectView: (view) =>
                                        unawaited(_selectView(view)),
                                    workspacePanel: DesktopWorkspacePanel(
                                      onOpenNote: _openNoteFromWorkspace,
                                      onLocalMutation: _onLocalMutation,
                                    ),
                                    trashCount: _trashCount,
                                    conflictCount: _conflictCount,
                                    onOpenInNewTab: (note) =>
                                        unawaited(_openInNewTab(note)),
                                    editorDirtyNotifier: _editorDirtyNotifier,
                                    onSelectTab: (id) =>
                                        unawaited(_selectTab(id)),
                                    onCloseTab: (id) =>
                                        unawaited(_closeTab(id)),
                                    onCloseOthers: (id) =>
                                        unawaited(_closeOtherTabs(id)),
                                    onCloseAll: () =>
                                        unawaited(_closeAllTabs()),
                                    onEditorCreated: _onDraftCreated,
                                    onEditorDeleted: (note) =>
                                        unawaited(_onNoteDeleted(note)),
                                    onCancelDraft: _cancelDraft,
                                    onTagTap: (tag) =>
                                        unawaited(_selectTag(tag)),
                                    onToggleZenMode: _toggleZenMode,
                                    onOpenVoiceModelSettings: () =>
                                        _openSettings(
                                      '/voice-model-settings',
                                    ),
                                  ),
                          ),
                        ],
                      );
                      final baseTheme = Theme.of(context);
                      final effectiveTheme = isGlass
                          ? DesktopLiquidGlassTheme.apply(baseTheme)
                          : baseTheme;
                      return DesktopPaperSkinScope(
                        skin: paperSkin,
                        child: Theme(
                          data: effectiveTheme,
                          child: ValueListenableBuilder<bool>(
                            valueListenable: DesktopBackdropService
                                .instance.systemBackdropActive,
                            builder: (context, systemBackdropActive, _) {
                              final useTransparentBg =
                                  isGlass && systemBackdropActive;
                              return Scaffold(
                                backgroundColor: isGlass
                                    ? (useTransparentBg
                                        ? Colors.transparent
                                        : (isDark
                                            ? DesktopDarkLiquidGlassTokens
                                                .backdropBase
                                            : DesktopLiquidGlassTokens
                                                .backdropBase))
                                    : Theme.of(context).colorScheme.surface,
                                body: isGlass
                                    ? Stack(
                                        fit: StackFit.expand,
                                        children: <Widget>[
                                          DesktopLiquidGlassBackdrop(
                                            systemBackdropActive:
                                                useTransparentBg,
                                          ),
                                          shellContent,
                                        ],
                                      )
                                    : shellContent,
                              );
                            },
                          ),
                        ),
                      );
                    },
                  ),
                ),
              );
            },
          );
        },
      ),
    );
  }
}
