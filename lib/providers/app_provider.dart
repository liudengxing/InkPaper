import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:inkpaper/core/state/notes_store.dart';
import 'package:inkpaper/core/state/notion_store.dart';
import 'package:inkpaper/core/state/reminder_store.dart';
import 'package:inkpaper/core/state/webdav_store.dart';
import 'package:inkpaper/core/state/widget_store.dart';
import 'package:inkpaper/models/app_config_model.dart';
import 'package:inkpaper/models/load_more_state.dart';
import 'package:inkpaper/models/note_media_filter.dart';
import 'package:inkpaper/models/note_model.dart';
import 'package:inkpaper/models/reminder_notification_model.dart';
import 'package:inkpaper/models/sort_order.dart';
import 'package:inkpaper/models/webdav_config.dart';
import 'package:inkpaper/models/webdav_transfer_result.dart';
import 'package:inkpaper/models/widget_stat_note.dart';
import 'package:inkpaper/platform/app_storage.dart';
import 'package:inkpaper/platform/platform_capabilities.dart';
import 'package:inkpaper/services/chinese_word_segmenter.dart';
import 'package:inkpaper/services/database_service.dart';
import 'package:inkpaper/services/feed_snapshot_service.dart';
import 'package:inkpaper/services/note_edit_history_service.dart';
import 'package:inkpaper/services/note_search_pager.dart';
import 'package:inkpaper/services/notification_service.dart';
import 'package:inkpaper/services/preferences_service.dart';
import 'package:inkpaper/services/random_walk_index.dart';
import 'package:inkpaper/services/recording_cleanup_service.dart';
import 'package:inkpaper/services/reminder_notification_service.dart';
import 'package:inkpaper/services/sync/webdav_v2_client.dart';
import 'package:inkpaper/services/unified_reference_manager.dart';
import 'package:inkpaper/services/webdav_folder_sync.dart';
import 'package:inkpaper/services/webdav_service.dart';
import 'package:inkpaper/services/webdav_sync_engine.dart';
import 'package:inkpaper/services/widget_snapshot_service.dart';
import 'package:inkpaper/utils/error_handler.dart';
import 'package:inkpaper/utils/home_tag_filter.dart';
// 🚀 大厂标准：监控工具
import 'package:inkpaper/utils/local_file_uri.dart';
import 'package:inkpaper/utils/logger.dart';
import 'package:inkpaper/utils/note_dedupe.dart';
import 'package:inkpaper/utils/note_reference.dart';
import 'package:inkpaper/utils/note_sorting_helper.dart';
import 'package:inkpaper/utils/note_tags_helper.dart' as note_tags;
import 'package:inkpaper/utils/notes_pagination_helper.dart' as paging;
import 'package:inkpaper/utils/performance_tracker.dart';
import 'package:inkpaper/utils/revisioned_future_cache.dart';
import 'package:inkpaper/widgets/heatmap.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

const bool _screenshotMode = bool.fromEnvironment('INKPAPER_SCREENSHOT_MODE');

RandomWalkIndex _buildNoteDiscoveryIndex((List<Note>, Uint8List) input) =>
    RandomWalkIndex(input.$1, segmenter: ChineseWordSegmenter(input.$2));

class AppProvider with ChangeNotifier implements NotificationAppProviderBridge {
  AppProvider({
    List<Note>? initialFeed,
    AppConfig? initialConfig,
    DatabaseService? databaseService,
  }) : _databaseService = databaseService ?? DatabaseService() {
    // 主题、语言这类外壳配置由 runApp 之前读好再传进来：否则首帧用的是
    // AppConfig() 的默认值（themeSelection = system），系统正好是深色模式时
    // 会先按深色渲染一帧，等 initializeApp 把配置读回来再闪成用户的浅色主题。
    if (initialConfig != null) {
      _appConfig = initialConfig;
      _preloadedConfig = initialConfig;
    }
    // 冷启动首帧先用上次的首屏快照渲染，真实数据加载完会整体替换。
    // 快照只做展示预填，不参与任何业务判断。
    if (initialFeed != null && initialFeed.isNotEmpty) {
      _notesStore.notes = initialFeed;
      _setTotalNotesCount(initialFeed.length);
    }
    if (_screenshotMode) {
      _initializeScreenshotDemoState(notify: false);
    }
  }

  // 笔记域字段已迁入 NotesStore（STATE-CORE-005），此处仅保留转发
  final NotesStore _notesStore = NotesStore();

  /// 首页分页查询的代数号。
  ///
  /// 每次重查首屏（启动、导入后刷新、切换排序）都 +1，异步结果回来时对不上
  /// 就整份丢弃：否则切换排序时，上一版查询的迟到结果会把新排序的列表覆盖
  /// 回去，而且分页偏移也属于旧口径。
  int _notesQueryEpoch = 0;

  /// 正在进行的「重读已浏览窗口」操作。
  ///
  /// 刷新窗口和续页都在改同一份分页状态：续页先发、刷新后提交时，刷新会把
  /// `currentPage` 写回窗口最后一页，而那一页已经追加过了，下一次滚动就会把
  /// 同一段 OFFSET 再读一遍。所以两者必须排队——续页看到这个 Future 就先等
  /// 刷新落地，从新边界开始；刷新则等正在飞的那一页结束再读窗口。
  Future<void>? _feedWindowRefresh;

  /// `pagingState` 被写入的次数。
  ///
  /// 续页和刷新都会在飞行途中改分页状态；结果被新一版查询作废时，需要把状态
  /// 退回自己动手之前的样子。但如果期间已经有新的刷新 / 续页 / 切排序写过
  /// 分页状态，那份状态属于新操作，旧操作不能覆盖它——用这个计数做归属判断。
  int _pagingStateRevision = 0;

  /// 用户主动发起的本地写操作版本号（不包含远端同步回写）。
  int _localMutationRevision = 0;
  int get localMutationRevision => _localMutationRevision;

  /// 写分页状态并记一次归属版本，见 [_pagingStateRevision]。
  void _setPagingState(paging.NotesPaginationState state) {
    _notesStore.pagingState = state;
    _pagingStateRevision++;
  }

  /// 把自己动手前那份分页状态退回去。
  ///
  /// 只在这次操作仍持有分页状态时生效（[revision] 仍是当前版本）：期间如果有
  /// 新的刷新 / 续页 / 切排序写过，那份属于新操作，不能覆盖。
  void _restorePagingStateIfOwned(
    paging.NotesPaginationState state,
    int revision,
  ) {
    if (_pagingStateRevision != revision) {
      return;
    }
    _setPagingState(state);
    notifyUiStateChanged();
  }

  // 🚀 大厂标准：并发控制（防止重复加载）

  // 🚀 大厂标准：性能监控
  /// 更新数据库总笔记数；总数变化说明笔记有增删，统计快照随之失效。
  void _setTotalNotesCount(int value) {
    if (_notesStore.totalNotesCount != value) {
      _heatmapStats = null;
    }
    _notesStore.totalNotesCount = value;
  }

  /// 侧边栏「活动记录」用的全库统计摘要。
  ///
  /// 首页是分页加载的（首屏 50 条），这里通过轻量 SQL 投影汇总成极小的
  /// [HeatmapStatsSummary]（仅占数 KB），不再把全库完整 `Note` 对象常驻内存。
  HeatmapStatsSummary? _heatmapStats;
  bool _statisticsLoading = false;

  /// 兼容旧调用方的统计用笔记列表（已改为优先使用 [heatmapStatistics]）。
  List<Note> get statisticsNotes => _notesStore.notes;

  /// 预汇总的全库热力图统计摘要（未就绪时为 null，UI 会以当前页笔记兜底）。
  HeatmapStatsSummary? get heatmapStatistics => _heatmapStats;

  bool get isStatisticsReady =>
      _heatmapStats != null &&
      _heatmapStats!.todayKey == HeatmapStatsSummary.dayKeyOf(DateTime.now());

  static String _isoDatePrefix(DateTime dt) {
    final m = dt.month.toString().padLeft(2, '0');
    final d = dt.day.toString().padLeft(2, '0');
    return '${dt.year}-$m-$d';
  }

  /// 加载全库统计摘要供侧边栏热力图使用（幂等）。
  Future<void> ensureStatisticsNotesLoaded() async {
    final now = DateTime.now();
    final todayKey = HeatmapStatsSummary.dayKeyOf(now);
    if ((_heatmapStats != null && _heatmapStats!.todayKey == todayKey) ||
        _statisticsLoading) {
      return;
    }
    _statisticsLoading = true;
    try {
      final todayDate = DateTime(now.year, now.month, now.day);
      final datePrefixes = <String>[
        _isoDatePrefix(todayDate.subtract(const Duration(days: 1))),
        _isoDatePrefix(todayDate),
        _isoDatePrefix(todayDate.add(const Duration(days: 1))),
      ];
      final rows = await _databaseService.getHeatmapStatRows(
        todayDatePrefixes: datePrefixes,
      );
      _heatmapStats = HeatmapStatsSummary.fromStatRows(
        rows,
        todayKey: todayKey,
        excludedIds: _notesStore.pendingDeleteIds,
      );
      notifyUiStateChanged();
    } on Object catch (e) {
      debugPrint('AppProvider: 加载统计数据失败: $e');
    } finally {
      _statisticsLoading = false;
    }
  }

  /// 系统内存告警时释放可按需重建的派生缓存（统计快照、探索索引等）。
  void releaseMemoryCaches() {
    _heatmapStats = null;
    _noteDiscoveryIndex.clear();
  }

  /// 笔记内容变化后让统计快照失效（字数/天数/热力图要重算）。
  void _invalidateStatisticsNotes() {
    _heatmapStats = null;
  }

  final DatabaseService _databaseService;
  final PreferencesService _preferencesService = PreferencesService();
  AppConfig _appConfig = AppConfig();

  /// 构造时预载的配置，`initializeApp` 消费一次后清空，免得重复读 secure storage。
  AppConfig? _preloadedConfig;
  bool _mounted = true;

  // 🚀 WebDAV 同步相关（字段已迁入 WebDavStore，此处仅保留转发）
  final WebDavStore _webDavStore = WebDavStore();

  /// 最近一次备份/恢复结果（设置页常驻展示）
  WebDavTransferResult? get lastWebDavResult => _webDavStore.lastResult;

  // 🚀 Notion 同步相关（字段已迁入 NotionStore，此处仅保留转发）
  final NotionStore _notionStore = NotionStore();

  // 小组件域字段已迁入 WidgetStore，此处仅保留转发
  final WidgetStore _widgetStore = WidgetStore();

  /// 写入笔记后延迟多久刷新桌面小组件。
  ///
  /// 快照生成要遍历全部笔记（每条跑一次待办正则）并过一次平台通道，原生侧
  /// 再把 13 个组件整体重绘。放在写入同一帧会和编辑器关闭动画抢主线程，
  /// 表现为「点保存卡一下」。900ms 足够让关闭动画（约 200~300ms）和首页
  /// 插入新卡片都跑完，用户已经回到列表时再静默重绘。
  static const Duration _widgetSnapshotDelayAfterWrite =
      Duration(milliseconds: 900);

  void _scheduleWidgetSnapshotUpdate({
    Duration delay = const Duration(milliseconds: 350),
  }) {
    final updateId = ++_widgetStore.snapshotUpdateId;
    final reviewRefreshIntervalMinutes =
        _appConfig.widgetReviewRefreshIntervalMinutes;
    final reviewRangeDays = _appConfig.widgetReviewRangeDays;

    Future<void> scheduleWithNotes(
      List<WidgetStatNote>? statNotes,
      List<Note> feedNotes,
    ) async {
      if (!mounted || updateId != _widgetStore.snapshotUpdateId) {
        return;
      }
      _maybePersistFeedSnapshot(feedNotes);
      if (statNotes != null) {
        WidgetSnapshotService.scheduleUpdate(
          notes: statNotes,
          reviewRefreshIntervalMinutes: reviewRefreshIntervalMinutes,
          reviewRangeDays: reviewRangeDays,
          delay: delay,
        );
      }
    }

    unawaited(
      Future<void>(() async {
        // delay 以前只延后原生侧写 prefs：读全表（1500+ 条逐行 JSON 解码）、
        // 逐条跑待办正则、jsonEncode 全都发生在点按那一帧，删除/保存后
        // 就会卡一下。现在整段都延后，且期间只要又有新调度（updateId 变了）
        // 这次直接作废——连续删三条只会真的算一次。
        if (delay > Duration.zero) {
          await Future<void>.delayed(delay);
        }
        if (!mounted || updateId != _widgetStore.snapshotUpdateId) {
          return;
        }

        final needNativeWidget = PlatformCapabilities.isMobile;
        if (_screenshotMode) {
          await scheduleWithNotes(
            needNativeWidget ? _asStatNotes(notes) : null,
            notes,
          );
          return;
        }

        try {
          // 桌面端没有原生桌面小组件，跳过全库 stat 扫描，只刷新首屏快照。
          final statNotes = needNativeWidget
              ? _excludePendingDeletedNotes(
                  await _databaseService.getWidgetStatNotes(),
                  idOf: (note) => note.id,
                )
              : null;
          final feedNotes = _excludePendingDeletedNotes(
            await _databaseService.getRecentActiveNotes(
              FeedSnapshotService.maxNotes +
                  _notesStore.pendingDeleteIds.length,
            ),
          );
          await scheduleWithNotes(statNotes, feedNotes);
        } on Object catch (e) {
          if (kDebugMode) {
            debugPrint('AppProvider: 读取小组件笔记失败，使用内存笔记: $e');
          }
          await scheduleWithNotes(
            needNativeWidget ? _asStatNotes(notes) : null,
            notes,
          );
        }
      }),
    );
  }

  void refreshWidgetSnapshotNow() {
    _scheduleWidgetSnapshotUpdate(delay: Duration.zero);
  }

  /// 上次写入首屏快照时的签名，避免同步状态变化也触发文件 IO。
  String? _feedSnapshotSignature;

  /// 把当前首屏笔记落成快照，供下次冷启动首帧渲染。
  void _maybePersistFeedSnapshot(List<Note> notes) {
    // 初始化未完成时 notes 可能还是空的，此时不能覆盖或删除磁盘上的快照
    if (!_notesStore.isInitialized) {
      return;
    }

    if (notes.isEmpty) {
      if (_feedSnapshotSignature == null) {
        return;
      }
      _feedSnapshotSignature = null;
      unawaited(FeedSnapshotService.instance.save(const <Note>[]));
      return;
    }

    final signature = notes
        .take(FeedSnapshotService.maxNotes)
        .map(
          (note) => '${note.id}:${note.updatedAt.millisecondsSinceEpoch}:'
              '${note.isPinned ? 1 : 0}',
        )
        .join('|');
    if (signature == _feedSnapshotSignature) {
      return;
    }
    _feedSnapshotSignature = signature;
    unawaited(FeedSnapshotService.instance.save(notes));
  }

  // 🚀 删除队列相关（大厂级批量处理；字段已迁入 NotesStore）
  static const Duration deleteUndoWindow = Duration(milliseconds: 3200);

  // 🚀 撤销删除相关变量（字段已迁入 NotesStore）

  // 通知相关属性（提醒/通知域字段已迁入 ReminderStore，此处仅保留转发）
  final ReminderStore _reminderStore = ReminderStore();

  // 🔥 暴露notificationService供main.dart使用
  NotificationService get notificationService =>
      _reminderStore.appNotificationService;
  // 🔥 暴露reminderNotificationService供main.dart使用
  ReminderNotificationService get reminderNotificationService =>
      _reminderStore.reminderService;
  // 🎯 大厂标准：暴露preferencesService供登录/注册页使用
  PreferencesService get preferencesService => _preferencesService;

  // 获取排序后的笔记
  List<Note> _getSortedNotes() =>
      sortedNotesCopy(_notesStore.notes, _notesStore.sortOrder);

  void _clearNotesCache() {
    _notesStore.visibleNotesCache = null;
  }

  @override
  void notifyListeners() {
    _clearNotesCache();
    // 探索索引不在这里清。它只依赖库里的语料，由 `DatabaseService.notesRevision`
    // 判定是否过期：切排序、翻页、切筛选、同步进度这些通知都不该让下一次
    // 进入随机漫步重查全库并重跑后台 isolate。
    super.notifyListeners();
  }

  /// 只通知 UI 状态变化（同步进度、加载指示、未读数），不动笔记数据。
  ///
  /// 与 [notifyListeners] 的区别是不清 `notes` 缓存，因此 `notes` getter 继续返回
  /// 同一个 List 实例。用 `Selector<AppProvider, ...>` 订阅列表的页面不会因为
  /// 「同步到第 3/50 条」这类高频文案变化而重新排序、重新构建整个列表。
  ///
  /// 新增调用点前先判断：这次变化会不会让 [notes]、[rawNotes] 的内容或顺序变。
  /// 会变就用 [notifyListeners]，只有 UI 指示类的才用这里。
  void notifyUiStateChanged() => super.notifyListeners();

  // 设置排序方式
  //
  // 排序字段参与 SQL 的 ORDER BY，所以切换后必须从第 0 页重查：只对已加载的
  // 50 条重排，等于把「最近编辑」当成「最近 50 条里按编辑时间排」，更深处的
  // 老笔记永远出不来。
  Future<void> setSortOrder(SortOrder sortOrder) async {
    if (_notesStore.sortOrder == sortOrder) {
      return;
    }
    _notesStore.sortOrder = sortOrder;
    _clearNotesCache();
    try {
      await loadInitialNotes();
    } on Object catch (e) {
      debugPrint('AppProvider: 切换排序后重查首页失败: $e');
      // 重查失败时至少把已加载的部分按新规则排好，界面不会停在旧顺序
      notifyListeners();
    }
    // 筛选态的列表是另一份全量结果，排序规则同源，也要跟着重查
    _refreshMediaFilterIfActive();
  }

  // Getters
  // 🔥 过滤掉归档笔记，只返回正常笔记
  List<Note> get notes {
    final cached = _notesStore.visibleNotesCache;
    if (cached != null) {
      return cached;
    }

    final visibleNotes = _getSortedNotes().where(_isVisibleNote).toList();
    return _notesStore.visibleNotesCache =
        List<Note>.unmodifiable(visibleNotes);
  }

  // 🚀 大厂标准：细粒度状态访问
  bool get isLoadingMore => _notesStore.pagingState.loadMoreState.isLoading;
  bool get hasMoreData =>
      !isMediaFilterActive &&
      _notesStore.pagingState.hasMoreData &&
      _notesStore.pagingState.loadMoreState != LoadMoreState.noMore;
  LoadMoreState get loadMoreState => _notesStore.pagingState.loadMoreState;

  // ── 媒体筛选（「有图片」/「有视频」） ───────────────────────────────────
  //
  // 参考 flomo：这两个入口不是独立相册，而是「全部笔记」上的筛选参数，
  // 筛完产出的仍然是笔记列表。筛出来的结果单独存一份完整列表（不走分页），
  // 因为首页的 50 条分页缓存里根本没有没滑到过的笔记。
  NoteMediaFilter _mediaFilter = NoteMediaFilter.all;
  List<Note> _mediaFilteredNotes = const <Note>[];
  bool _isMediaFilterLoading = false;

  NoteMediaFilter get mediaFilter => _mediaFilter;
  bool get isMediaFilterActive => _mediaFilter != NoteMediaFilter.all;
  bool get isMediaFilterLoading => _isMediaFilterLoading;

  /// 首页当前该展示的笔记：未筛选时用分页缓存，筛选时用全量查询结果，
  /// 两种情况都要再走一遍「首页标签屏蔽」。
  List<Note> get feedNotes {
    final base = isMediaFilterActive ? _mediaFilteredNotes : notes;
    return _applyHomeTagFilter(base);
  }

  // ── 首页标签屏蔽 ───────────────────────────────────────────
  //
  // 只作用于首页信息流（[feedNotes]）。搜索、标签页、AI 洞察、随机回顾
  // 都走各自的全量查询，不能因为首页看不顺眼就跟着少一块数据。
  Set<String> _hiddenHomeTags = const <String>{};

  /// 结果缓存。首页每帧都会读 [feedNotes]，而查标签要跑正则，不能每次都算。
  /// `notes` 经 [notifyListeners] 后会换新实例，`identical` 一比对就失效。
  List<Note>? _homeTagFilteredCache;
  List<Note>? _homeTagFilteredSource;
  Set<String>? _homeTagFilteredTags;

  Set<String> get hiddenHomeTags => _hiddenHomeTags;
  bool get hasHiddenHomeTags => _hiddenHomeTags.isNotEmpty;

  List<Note> _applyHomeTagFilter(List<Note> base) {
    if (_hiddenHomeTags.isEmpty) {
      return base;
    }
    final cached = _homeTagFilteredCache;
    if (cached != null &&
        identical(_homeTagFilteredSource, base) &&
        setEquals(_homeTagFilteredTags, _hiddenHomeTags)) {
      return cached;
    }
    final filtered = List<Note>.unmodifiable(
      filterNotesByHiddenTags(base, _hiddenHomeTags),
    );
    _homeTagFilteredSource = base;
    _homeTagFilteredTags = _hiddenHomeTags;
    _homeTagFilteredCache = filtered;
    return filtered;
  }

  /// 改屏蔽名单。立刻生效：首页下次读 [feedNotes] 就是新结果。
  Future<void> setHomeHiddenTags(Iterable<String> tags) async {
    final next = <String>{
      for (final tag in tags)
        if (normalizeHomeTag(tag).isNotEmpty) normalizeHomeTag(tag),
    };
    if (setEquals(next, _hiddenHomeTags)) {
      return;
    }
    _hiddenHomeTags = Set<String>.unmodifiable(next);
    _homeTagFilteredCache = null;
    _homeTagFilteredSource = null;
    _homeTagFilteredTags = null;
    final sorted = next.toList()..sort();
    try {
      await _preferencesService.saveHomeHiddenTags(sorted);
    } on Object catch (e) {
      // 写盘失败不回滚内存：界面已经按新名单渲染了，回滚反而会让勾选
      // 状态自己跳回去。顶多下次启动读到旧名单。
      debugPrint('AppProvider: 保存首页屏蔽标签失败: $e');
    }
    notifyUiStateChanged();
  }

  Future<void> setMediaFilter(NoteMediaFilter filter) async {
    if (_mediaFilter == filter) {
      return;
    }
    _mediaFilter = filter;
    if (!isMediaFilterActive) {
      _mediaFilteredNotes = const <Note>[];
      _isMediaFilterLoading = false;
      notifyListeners();
      return;
    }
    _isMediaFilterLoading = true;
    notifyListeners();
    await _reloadMediaFilteredNotes();
  }

  Future<void> _reloadMediaFilteredNotes() async {
    if (!isMediaFilterActive) {
      return;
    }
    final sortOrder = _notesStore.sortOrder;
    try {
      final matched = await _databaseService.getNotesByMedia(
        _mediaFilter,
        sortOrder: sortOrder,
      );
      if (!isMediaFilterActive ||
          _mediaFilter == NoteMediaFilter.all ||
          sortOrder != _notesStore.sortOrder) {
        // 筛选已关闭，或期间用户又换了排序（新的一次 reload 已经在路上）
        return;
      }
      final visible = matched.where(_isVisibleNote).toList()
        ..sort(noteComparator(sortOrder));
      _mediaFilteredNotes = List<Note>.unmodifiable(visible);
    } on Object catch (e) {
      debugPrint('AppProvider: 媒体筛选查询失败: $e');
      _mediaFilteredNotes = const <Note>[];
    } finally {
      _isMediaFilterLoading = false;
      notifyListeners();
    }
  }

  /// 笔记增删改之后刷新筛选结果（只有筛选态才有成本，平时直接返回）。
  void _refreshMediaFilterIfActive() {
    if (!isMediaFilterActive) {
      return;
    }
    unawaited(_reloadMediaFilteredNotes());
  }

  // 🚀 大厂标准：性能指标访问
  int get totalNotesCount => _notesStore.totalNotesCount;
  int get loadedNotesCount => _notesStore.notes.length;
  DateTime? get lastLoadTime => _notesStore.lastLoadTime;

  // 根据ID获取笔记
  Note? getNoteById(String noteId) {
    try {
      return _notesStore.notes.firstWhere((note) => note.id == noteId);
    } on Object {
      return null;
    }
  }

  Future<Map<String, String>> loadReferenceTitles(Set<String> noteIds) async {
    final missing = <String>{};
    final notes = <Note>[];
    final pendingDeletion = pendingDeletedNoteIds;
    for (final id in noteIds) {
      if (id.isEmpty || pendingDeletion.contains(id)) {
        continue;
      }
      final note = getNoteById(id);
      if (note == null) {
        missing.add(id);
      } else {
        notes.add(note);
      }
    }
    if (missing.isNotEmpty) {
      notes.addAll(await _databaseService.getNotesByIds(missing));
    }
    final titles = <String, String>{};
    final deleted = pendingDeletedNoteIds;
    for (final note in notes) {
      if (!deleted.contains(note.id)) {
        final title = NoteReference.defaultTitle(note.content);
        if (title.isNotEmpty) {
          titles[note.id] = title;
        }
      }
    }
    return titles;
  }

  List<Note> get rawNotes => _notesStore.notes;
  SortOrder get sortOrder => _notesStore.sortOrder;
  bool get isLoading => _notesStore.isLoading;
  bool get isInitialized => _notesStore.isInitialized;
  AppConfig get appConfig => _appConfig;
  DatabaseService get databaseService => _databaseService;
  bool get mounted => _mounted;

  /// 未读通知数量（仅统计笔记提醒）
  int get unreadAnnouncementsCount => _reminderStore.unreadAnnouncementsCount;

  Future<List<Note>> searchNotes(String query) async {
    final results = await _databaseService.searchNotes(query);
    final inMemoryById = _notesStore.notes.isEmpty
        ? const <String, Note>{}
        : <String, Note>{for (final note in _notesStore.notes) note.id: note};
    return _excludePendingDeletedNotes(results)
        .map((note) => inMemoryById[note.id] ?? note)
        .where(_isSearchVisibleNote)
        .toList();
  }

  /// 首页搜索的一页条数。
  static const int searchPageSize = 50;

  /// 分批搜索：只构造这一页需要的 [Note]。
  ///
  /// 与 [searchNotes] 的区别：
  ///
  /// - 取数带游标和 LIMIT，命中几万条时也不再一次性把全部行搬进内存；
  /// - 续页边界是「最后一条已消费数据库行的 `(createdAt, id)`」，不是行号：
  ///   翻页期间有笔记被删、行整体前移时也不会跳过下一条；
  /// - 「已加载进首页内存缓存」的笔记优先用内存里的那份（编辑中的状态不会
  ///   被库里的旧值覆盖），但只建一次 id → Note 索引，不再逐条线性扫描；
  /// - 已读到的匹配行会交给首页，由首页按当前删除状态控制显示。查询途中
  ///   被标为待删的行也需要随页保留，这样撤销时才能在原排序位置恢复。
  Future<NoteSearchPage> searchNotesPage(
    String query, {
    String? afterCreatedAt,
    String? afterId,
    int limit = searchPageSize,
  }) async {
    final notes = _notesStore.notes;
    return collectNoteSearchPage(
      fetchRows: (want, fromCreatedAt, fromId) =>
          _databaseService.searchNoteRowsAfter(
        query,
        limit: want,
        afterCreatedAt: fromCreatedAt,
        afterId: fromId,
      ),
      isVisible: (note) => note.isNormal && _hasSearchableContent(note),
      limit: limit,
      afterCreatedAt: afterCreatedAt,
      afterId: afterId,
      inMemoryById: notes.isEmpty
          ? null
          : <String, Note>{for (final note in notes) note.id: note},
    );
  }

  Future<List<Note>> getAllNotesForStats() async => _databaseService.getNotes();

  /// 全量读取可见笔记（不分页），标签页这类「按条件筛全部」的场景用。
  ///
  /// 首页列表是分页内存缓存（getNotesPaged），没滑到的页不在内存
  /// 笔记列表里——直接过滤内存列表会漏掉未加载的笔记。
  /// SQLite 全量读取很快（<10ms），直接查库。
  Future<List<Note>> getAllVisibleNotes() async =>
      _excludePendingDeletedNotes(await _databaseService.getNotes());

  /// 全量读取可见笔记的标签列表（轻量投影，不加载正文/附件/关系，供标签页建树使用）。
  Future<List<List<String>>> getAllVisibleNoteTagLists() async {
    final rows = await _databaseService.getActiveNoteTagsRows();
    final pending = _notesStore.pendingDeleteIds;
    if (pending.isEmpty) {
      return rows.map((row) => row.tags).toList(growable: false);
    }
    return rows
        .where((row) => !pending.contains(row.id))
        .map((row) => row.tags)
        .toList(growable: false);
  }

  // ── 🕰️ 那年今日（往年同月同日的笔记） ──────────────────────────

  DateTime? _onThisDayCacheDate;
  List<Note> _onThisDayCache = const <Note>[];

  /// 往年同月同日的笔记，按年份从近到远（去年在最前）。
  ///
  /// 走数据库按月-日匹配，不受首页分页影响；同一天只查一次库。
  Future<List<Note>> loadNotesOnThisDay({
    DateTime? today,
    bool forceRefresh = false,
  }) async {
    final now = today ?? DateTime.now();
    final cachedDate = _onThisDayCacheDate;
    final sameDay = cachedDate != null &&
        cachedDate.year == now.year &&
        cachedDate.month == now.month &&
        cachedDate.day == now.day;
    if (sameDay && !forceRefresh) {
      return _onThisDayCache;
    }

    try {
      final notes = await _databaseService.getNotesOnMonthDay(
        month: now.month,
        day: now.day,
        excludeYear: now.year,
      );
      final visible = _excludePendingDeletedNotes(notes)
          .where(_isVisibleNote)
          .toList()
        ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
      _onThisDayCacheDate = DateTime(now.year, now.month, now.day);
      _onThisDayCache = List<Note>.unmodifiable(visible);
      return _onThisDayCache;
    } on Object catch (e) {
      debugPrint('AppProvider: 加载往年今日失败: $e');
      return const <Note>[];
    }
  }

  // 🚀 WebDAV getters
  WebDavConfig get webDavConfig => _webDavStore.config;
  bool get isWebDavEnabled => _webDavStore.config.enabled;

  /// 更新内存中的笔记（用于本地引用服务通知）
  ///
  /// 索引不在这里失效：引用重建本身会写库，语料版本号随之自增；只有内存里
  /// 这一份变了、库里没变时，探索索引也不该为了它重查全库。
  void updateNoteInMemory(Note updatedNote) {
    final index =
        _notesStore.notes.indexWhere((note) => note.id == updatedNote.id);
    if (index != -1) {
      _notesStore.notes[index] = updatedNote;
      _clearNotesCache();
      notifyListeners();
      // 内存中的笔记已更新
    }
  }

  // 初始化应用
  /// 🔥 单独初始化通知服务（在应用启动时立即调用）
  // 🚀 懒加载：只在需要时初始化

  Future<void> initializeNotificationService() async {
    if (_reminderStore.appNotificationInitialized) {
      // 已初始化，跳过
      return;
    }

    try {
      // 🔥 清理过期的提醒通知（首次启动时执行）
      await _cleanupOldReminderNotifications();

      await _reminderStore.appNotificationService.initialize();

      // 设置通知点击回调 - 跳转到笔记详情页并清除提醒
      _reminderStore.appNotificationService
          .setNotificationTapCallback((noteIdInt) async {
        // 🔥 关键修复：使用noteIdMapping找到原始的noteId字符串
        final noteIdString = NotificationService.noteIdMapping[noteIdInt];

        if (noteIdString == null) {
          return;
        }

        // 等待一小段时间确保界面完全准备好
        await Future.delayed(const Duration(milliseconds: 300));

        // 🔥 关键修复：使用全局的appRouter，不依赖context
        // 需要从main.dart传入appRouter引用，或者使用其他方式获取
        // 暂时先尝试取消提醒

        // 🔥 自动清除已触发的提醒（市面上常见做法）
        try {
          await cancelNoteReminder(noteIdString);
        } on Object catch (_) {
          // Reminder cleanup is best-effort during notification callbacks.
        }

        // 后续如需点击通知直达详情页，需要由 main.dart 注入 appRouter。
      });

      _reminderStore.appNotificationInitialized = true;
    } on Object catch (_) {
      // Notifications are optional; app startup must continue without them.
    }
  }

  /// 引用管理器回传「本次改到的那一两条」，按 id 就地替换已加载的那份。
  ///
  /// **不往列表里插新条目**：被引用的目标可能仍在深页没加载，插进来会占据
  /// 首页末尾的位置；而下一次 SQL 续页按 `OFFSET` 取，照样把它再返回一遍，
  /// 列表里就会出现两条同 id 的卡片（OPT-10 复验时的原始现象）。
  /// 深页目标的标题由引用面板按 id 查库（[getNotesByIds]），不靠这个窗口。
  void applyReferenceNoteChanges(List<Note> changedNotes) {
    if (changedNotes.isEmpty) {
      return;
    }
    // 一次建 id → 下标，别对每条改动的笔记各扫一遍列表。
    final indexById = <String, int>{
      for (var i = 0; i < _notesStore.notes.length; i++)
        _notesStore.notes[i].id: i,
    };
    for (final note in changedNotes) {
      final index = indexById[note.id];
      if (index != null) {
        _notesStore.notes[index] = note;
      } else {
        debugPrint(
          'AppProvider: 引用涉及的笔记 ${note.id} 不在当前窗口，等翻页时再取',
        );
      }
    }
    // 🔧 修复：使用双重通知确保UI更新
    notifyListeners();
    _scheduleWidgetSnapshotUpdate();
    // 添加微延迟后再次通知，确保所有监听器都能收到更新
    Future.microtask(() {
      if (mounted) {
        notifyListeners();
        _scheduleWidgetSnapshotUpdate();
      }
    });
  }

  /// 按 id 取笔记：引用面板要显示的目标可能在深页没加载，不能靠 [notes]
  /// 这个分页窗口，按 id 查库（超过 SQLite 变量上限时分批由服务层处理）。
  Future<List<Note>> getNotesByIds(List<String> ids) =>
      _databaseService.getNotesByIds(ids);

  /// 点了删除、还没从页面上消失的笔记 id。
  ///
  /// 搜索结果由页面自己存一份（`HomeScreen._searchResults`）：卡片上删除会顺手
  /// 摘掉，但详情页删除只会退回列表，页面并不知道少了一条。把 provider 手上的
  /// 删除状态暴露出去，搜索结果就能按「确实删了」过滤——命中的笔记可能压根不在
  /// 首页分页窗口里，拿 [notes] 猜会把没加载到首页的有效笔记误删。
  ///
  /// 撤销会把 id 从这里移除，过滤自然失效，条目回到原来的位置。
  /// 判断某条笔记是否刚刚被撤销或恢复（供搜索结果区分「恢复显示」与「撤销窗口过期」）。
  bool wasRecentlyRestored(String noteId) =>
      _notesStore.recentlyRestoredIds.contains(noteId);

  Set<String> get pendingDeletedNoteIds =>
      Set<String>.unmodifiable(_notesStore.pendingDeleteIds);

  Future<void> initializeApp() async {
    if (_notesStore.isInitialized) {
      return;
    }

    // 开始初始化应用

    try {
      if (_screenshotMode) {
        _initializeScreenshotDemoState();
        return;
      }

      // 初始化统一引用管理器
      UnifiedReferenceManager().initialize(
        databaseService: _databaseService,
        onNotesChanged: applyReferenceNoteChanges,
        onError: (error) {},
      );

      // 🚀 延迟清理过期提醒（不阻塞启动）
      Future.delayed(const Duration(seconds: 3), () {
        if (mounted) {
          clearExpiredReminders().catchError((e) {
            if (kDebugMode) {
              debugPrint('AppProvider: 清理过期提醒失败: $e');
            }
          });
        }
      });

      // 加载应用配置
      // 首帧用的那份已经由 main 预载进构造函数，这里直接用，不再读一遍。
      _appConfig =
          _preloadedConfig ?? await _preferencesService.loadAppConfig();
      _preloadedConfig = null;

      // 首页标签屏蔽名单。读不出来不影响启动，退化成「不屏蔽」。
      try {
        final hiddenTags = await _preferencesService.getHomeHiddenTags();
        _hiddenHomeTags = Set<String>.unmodifiable(
          hiddenTags.map(normalizeHomeTag).where((tag) => tag.isNotEmpty),
        );
      } on Object catch (e) {
        debugPrint('AppProvider: 加载首页屏蔽标签失败: $e');
      }

      // 字体缩放将通过MediaQuery.textScaleFactor全局应用

      // 应用配置加载完成

      // 🔧 加载 WebDAV 配置（仅读本地配置与定时器，不发远端网络请求）
      await loadWebDavConfig();

      // 🔄 本地数据优先加载 - 使用分页加载优化性能
      try {
        // 🚀 使用分页加载，只加载首页数据
        await loadInitialNotes();
        // 本地数据首页加载完成
      } on Object {
        // 加载本地数据失败
        _notesStore.notes = []; // 确保有默认空列表
        _clearNotesCache();
      }

      // 设置初始化标志为true，让UI可以立即显示本地数据
      _notesStore.isInitialized = true;
      notifyUiStateChanged();
      // 给首屏留出渲染时间，再读取小组件需要的全量笔记，并一次性修正历史异常时间戳。
      _scheduleWidgetSnapshotUpdate(delay: const Duration(milliseconds: 750));
      unawaited(_runOneTimeTimestampFix());
    } on Object {
      // 初始化应用异常
      // 即使出错也确保初始化标志为true，避免卡在启动页
      _notesStore.isInitialized = true;
      _notesStore.notes = []; // 确保有默认空列表
      notifyListeners();
    }
  }

  void _initializeScreenshotDemoState({bool notify = true}) {
    _appConfig = AppConfig(
      aiEnabled: true,
      aiApiUrl: AppConfig.DEEPSEEK_API_URL,
      useCustomPrompt: true,
    );
    _webDavStore.config = WebDavConfig(
      serverUrl: WebDavPresets.jianguoyun,
      username: 'demo@inkpaper.cn',
      enabled: true,
      autoSync: true,
      lastSyncTime: DateTime(2026, 6, 17, 9, 41),
    );
    _notesStore.notes = _screenshotDemoNotes();
    _setTotalNotesCount(_notesStore.notes.length);
    _setPagingState(
      _notesStore.pagingState.copyWith(
        currentPage: 0,
        hasMoreData: false,
        loadMoreState: LoadMoreState.noMore,
      ),
    );
    _notesStore.isInitialized = true;
    if (notify) {
      notifyListeners();
    }
  }

  List<Note> _screenshotDemoNotes() => [
        Note(
          id: 'demo-001',
          content: '# 今天的产品观察\n\n'
              '用户并不需要复杂流程，真正重要的是：打开、记录、回看。\n\n'
              '- [x] 记录一个想法\n'
              '- [x] 补充上下文\n'
              '- [ ] 明天复盘\n\n'
              '#产品/洞察 #工作/复盘',
          createdAt: DateTime(2026, 6, 17, 8, 30),
          updatedAt: DateTime(2026, 6, 17, 8, 30),
          tags: const ['产品/洞察', '工作/复盘'],
          isPinned: true,
        ),
        Note(
          id: 'demo-002',
          content: '把临时灵感先放进 InkPaper，等晚上统一整理。\n\n'
              '**重点：** 不打断当下工作流。\n\n'
              '#灵感 #效率',
          createdAt: DateTime(2026, 6, 16, 21, 15),
          updatedAt: DateTime(2026, 6, 16, 21, 15),
          tags: const ['灵感', '效率'],
        ),
        Note(
          id: 'demo-003',
          content: '阅读《长期主义》时的摘录：\n\n'
              '> 好的系统会让正确行为更容易发生。\n\n'
              '联想到笔记产品：输入要轻，回看要自然，整理要克制。\n\n'
              '#阅读/摘录 #方法论',
          createdAt: DateTime(2026, 6, 15, 19, 40),
          updatedAt: DateTime(2026, 6, 15, 19, 40),
          tags: const ['阅读/摘录', '方法论'],
        ),
        Note(
          id: 'demo-004',
          content: '本周计划\n\n'
              '- [ ] 完成官网素材\n'
              '- [ ] 整理 Google Play 截图\n'
              '- [x] 修复待办和 Markdown 渲染\n\n'
              '#计划 #发布',
          createdAt: DateTime(2026, 6, 14, 9, 5),
          updatedAt: DateTime(2026, 6, 14, 9, 5),
          tags: const ['计划', '发布'],
        ),
        Note(
          id: 'demo-005',
          content: 'AI 点评要给出具体反馈，而不是模板话。\n\n'
              '好的点评应该指出：这条笔记真正有价值的部分、可以继续追问的问题，以及和历史笔记的连接。\n\n'
              '#AI #产品/体验',
          createdAt: DateTime(2026, 6, 8, 16, 45),
          updatedAt: DateTime(2026, 6, 8, 16, 45),
          tags: const ['AI', '产品/体验'],
        ),
      ];

  // 启动后不再有任何后台网络请求。
  //
  // MI-01 之前这里要初始化 Memos API 服务、延迟 3 秒拉一次远端笔记、失败再补
  // 一次本地→远端同步；之后又挂着云验证（公告/云端开关）。两者都已退役：
  // 本地库是唯一数据源，公告/配置接口的返回值本来也没有任何 UI 消费。
  //
  // 在后台加载剩余数据
  // 已废弃的 _loadRemainingData 方法，功能已合并到 initializeApp 中

  // 设置加载状态
  void _setLoading(bool loading) {
    _notesStore.isLoading = loading;
    notifyUiStateChanged();
  }

  // 从本地数据库加载笔记
  Future<void> loadNotesFromLocal({bool reset = false}) async {
    // 🚀 大厂标准：性能监控
    await PerformanceTracker().startTrace(
      'load_notes_from_local',
      attributes: {
        'reset': reset.toString(),
      },
    );
    Log.database.debug('Loading notes from local', data: {'reset': reset});

    try {
      // 🔥 修复：完整加载所有笔记（用于刷新场景，如导入后）
      // 这是刷新操作，需要显示最新的完整数据
      _notesStore.notes =
          _excludePendingDeletedNotes(await _databaseService.getNotes());
      // 整库已经全部读进 `notes`，分页就此收尾：如果仍按初始值留下
      // `hasMoreData=true`，桌面端列表底部会一直挂着「加载更多」转圈，
      // 手机端下一次滚动也会从 OFFSET 50 再续一页重复数据。
      _setPagingState(
        paging.applyInitialPageResult(
          state: paging.initialNotesPaginationState(),
          loadedCount: _notesStore.notes.length,
          totalCount: _notesStore.notes.length,
        ),
      );

      // 更新总数统计
      _setTotalNotesCount(_notesStore.notes.length);

      // 修复失效的图片路径
      await _fixBrokenImagePaths();

      // 重新提取所有笔记的标签
      _refreshAllNoteTags();

      notifyListeners();
      _refreshMediaFilterIfActive();
      _scheduleWidgetSnapshotUpdate();

      // 🚀 大厂标准：成功监控
      await PerformanceTracker().stopTrace(
        'load_notes_from_local',
        metrics: {'note_count': _notesStore.notes.length},
      );
      Log.database.info(
        'Notes loaded successfully',
        data: {'count': _notesStore.notes.length},
      );
    } on Object catch (e, stackTrace) {
      // 🚀 大厂标准：错误监控
      await PerformanceTracker()
          .stopTrace('load_notes_from_local', success: false);
      Log.database.error(
        'Failed to load notes from local',
        error: e,
        stackTrace: stackTrace,
      );
      await ErrorHandler.captureException(
        e,
        stackTrace: stackTrace,
        context: {
          'operation': 'load_notes_from_local',
          'reset': reset,
        },
      );
      rethrow;
    }
  }

  /// 首页一页的条数。
  ///
  /// [DatabaseService.getNotesPaged] 的默认值也是 50，两处必须一起看：刷新
  /// 窗口时要按它把窗口对齐到整页边界，否则续页会跳过或重复一段。
  static const int notesPageSize = 50;

  /// 导入 / 恢复 / 同步之后刷新首页：只重读用户已经浏览到的那一段。
  ///
  /// 这些路径以前调 [loadNotesFromLocal]：它把整库塞进 `notes`，同时把分页状态
  /// 归零（currentPage=0、hasMoreData=true）。列表长度变成全库，可下一次滚动
  /// 仍从 OFFSET 50 追加一次——重复条目靠 id 去重兜住，页边界却和「已经加载到
  /// 第几条」对不上，深页会被跳过。
  ///
  /// 这里改成按**当前排序**重读一个整页对齐的窗口：条数与用户滚到的位置基本
  /// 不变，续页页号严格接在窗口末端之后；数据库真读完了才置 noMore。
  /// 媒体筛选态的结果是另一份全量列表，交给 [_refreshMediaFilterIfActive]。
  Future<void> refreshLoadedNotesWindow() async {
    final epoch = ++_notesQueryEpoch;
    final loadedPages =
        (_notesStore.notes.length + notesPageSize - 1) ~/ notesPageSize;
    final windowSize = (loadedPages < 1 ? 1 : loadedPages) * notesPageSize;

    // 让刷新期间发起的续页先等这次刷新落地（见 [_feedWindowRefresh]）
    // 这一轮刷新动手前的分页状态：查询抛错时只在自己仍然持有它的情况下退回。
    final pagingBeforeRefresh = _notesStore.pagingState;
    final refreshRevision = _pagingStateRevision;

    final done = Completer<void>();
    final previousRefresh = _feedWindowRefresh;
    _feedWindowRefresh = done.future;

    try {
      // 续页先发时：等它在飞的那一页结束。这一页的 epoch 已被上面 +1 作废，
      // 结果会被丢弃；等它落定再读窗口，`notes` 与窗口才对得上。
      final inFlightPage = _notesStore.loadMoreCompleter;
      if (inFlightPage != null && !inFlightPage.isCompleted) {
        await inFlightPage.future.catchError((Object _) {});
      }
      if (previousRefresh != null) {
        // 上一次刷新还在跑：串行化，避免两次窗口互相覆盖
        await previousRefresh.catchError((Object _) {});
      }

      // 注意：总数与窗口是两条独立语句，期间写入的笔记会让总数偏小，
      // 所以「还有没有下一页」只看窗口这次实际读到的行数，不看总数。
      final totalCount = await fetchFeedTotalCount();
      // 多取一条：读满 windowSize + 1 行说明窗口之后还有下一页
      final rows = await fetchFeedWindow(windowSize + 1);
      final extraRow = rows.length > windowSize;
      final boundaryRows = extraRow ? windowSize : rows.length;
      final window = _excludePendingDeletedNotes(
        rows.take(windowSize).toList(),
      );

      if (epoch != _notesQueryEpoch) {
        // 期间又发起了一次重查（切排序、再次刷新），这份窗口已过期
        if (kDebugMode) {
          debugPrint('AppProvider: 丢弃过期的刷新窗口结果');
        }
        return;
      }

      _notesStore.notes = window;
      _setTotalNotesCount(
        extraRow
            ? (totalCount > boundaryRows ? totalCount : boundaryRows + 1)
            : boundaryRows,
      );
      _setPagingState(
        paging.applyRefreshedWindow(
          loadedRowCount: boundaryRows,
          hasMore: extraRow,
          pageSize: notesPageSize,
        ),
      );

      await _fixBrokenImagePaths();
      _refreshAllNoteTags();

      notifyListeners();
      _refreshMediaFilterIfActive();
      _scheduleWidgetSnapshotUpdate();

      if (kDebugMode) {
        debugPrint(
          'AppProvider: ♻️ 刷新已浏览窗口 ${window.length}/$totalCount 条'
          '（窗口 $windowSize 条，下一页从第 ${_notesStore.pagingState.currentPage + 1} 页开始）',
        );
      }
    } on Object catch (e) {
      if (kDebugMode) {
        debugPrint('AppProvider: 刷新已浏览窗口失败: $e');
      }
      // 刷新作废了正在飞的那一页，它自己的 beginLoadMore 可能把分页状态留在
      // 「加载中」上（那一页的结果会被丢弃）。查询失败后要把状态退回动手前的
      // 样子，否则 `hasMoreData` / `loadMoreState` 会停在加载中，列表再也翻不动。
      //
      // 只在两件事都成立时退回：这一轮仍是当前版本（期间有更新的刷新或切排序
      // 接手就保留新操作的状态），且分页状态还是这一轮动手前那份（还没被别的
      // 操作写过）。
      if (epoch == _notesQueryEpoch &&
          _pagingStateRevision == refreshRevision) {
        _setPagingState(pagingBeforeRefresh);
        notifyUiStateChanged();
      }
      rethrow;
    } finally {
      // 先放行等着的续页，再清掉句柄：顺序反了会让续页拿到已完成的 Future 却
      // 看不到新的分页状态
      done.complete();
      if (identical(_feedWindowRefresh, done.future)) {
        _feedWindowRefresh = null;
      }
    }
  }

  /// 首页总数：导入 / 恢复之后刷新窗口时用来更新「共 N 条」。
  ///
  /// 单独抽成可覆写的方法，测试才能把「总数偏小」这种竞态造出来。
  @protected
  Future<int> fetchFeedTotalCount() => _databaseService.getNotesCount();

  /// 按窗口长度取首页行；`pageSize` 由调用方决定（刷新时会多取一条探底）。
  ///
  /// 覆写点同 [fetchFeedTotalCount]，测试用它给窗口查询加闸门。
  @protected
  Future<List<Note>> fetchFeedWindow(int pageSize) =>
      _databaseService.getNotesPaged(
        pageSize: pageSize,
        sortOrder: _notesStore.sortOrder,
      );

  /// 按页号取首页续页；覆写点同上。
  @protected
  Future<List<Note>> fetchFeedPage(int page) => _databaseService.getNotesPaged(
        page: page,
        sortOrder: _notesStore.sortOrder,
      );

  /// 🚀 分页加载初始笔记（性能优化 - 大厂最佳实践）
  /// 三阶段加载：极速首屏 → 预加载 → 后台任务
  Future<void> loadInitialNotes() async {
    final epoch = ++_notesQueryEpoch;
    try {
      _setPagingState(paging.initialNotesPaginationState());

      // 用 COUNT 获取总数，避免全量加载仅用于计数
      _setTotalNotesCount(await _databaseService.getNotesCount());

      // SQLite 本地读取极快（< 10ms），直接加载完整第一页，无需分步延迟
      final firstPage = _excludePendingDeletedNotes(
        await _databaseService.getNotesPaged(
          sortOrder: _notesStore.sortOrder,
        ),
      );

      if (epoch != _notesQueryEpoch) {
        // 期间又发起了一次重查（切换排序 / 导入后刷新），这份结果已过期
        if (kDebugMode) {
          debugPrint('AppProvider: 丢弃过期的首屏查询结果');
        }
        return;
      }

      _notesStore.notes = firstPage;
      _setPagingState(
        paging.applyInitialPageResult(
          state: _notesStore.pagingState,
          loadedCount: _notesStore.notes.length,
          totalCount: _notesStore.totalNotesCount,
        ),
      );

      notifyListeners();
      if (kDebugMode) {
        debugPrint(
          'AppProvider: ✅ 本地数据加载完成，已加载 ${_notesStore.notes.length}/$_notesStore.totalNotesCount 条笔记',
        );
      }
    } on Object catch (e) {
      if (kDebugMode) {
        debugPrint('AppProvider: 加载初始笔记失败: $e');
      }
      rethrow;
    }
  }

  /// 🚀 大厂标准：加载更多笔记（滚动到底部时调用）
  /// 特性：并发控制 + 细粒度状态 + 性能监控
  Future<void> loadMoreNotes() async {
    // 筛选态的结果是一次性查全的（见 getNotesByMedia），没有下一页可翻。
    if (isMediaFilterActive) {
      return;
    }

    // 刷新窗口还没落地：等它结束再按新边界取下一页。否则这里读到的是刷新前
    // 的 `currentPage`，刷新又把页号写回窗口最后一页，那一页会被重复读一遍。
    //
    // 要等的是「当前最新」那一次：先刷新 A、再请求续页、随后又起刷新 B 时，
    // 只 await A 会让续页在 B 还在查的时候就发出去。循环到没有进行中的刷新为止。
    while (true) {
      final pendingRefresh = _feedWindowRefresh;
      if (pendingRefresh == null) {
        break;
      }
      // 刷新失败不该把续页一起带崩，它自己的调用方会收到那个错误
      await pendingRefresh.catchError((Object _) {});
    }

    // 1️⃣ 并发控制：如果正在加载，返回现有的 Future
    if (_notesStore.loadMoreCompleter != null &&
        !_notesStore.loadMoreCompleter!.isCompleted) {
      debugPrint('AppProvider: ⚠️ 检测到并发加载请求，返回现有Future');
      return _notesStore.loadMoreCompleter!.future;
    }

    // 2️⃣ 状态检查：使用细粒度状态判断
    if (!paging.canStartLoadMore(_notesStore.pagingState)) {
      debugPrint(
        'AppProvider: ⏸️ 无法加载更多 - 状态: ${_notesStore.pagingState.loadMoreState.description}, 有更多数据: ${_notesStore.pagingState.hasMoreData}',
      );
      return;
    }

    // 3️⃣ 创建新的 Completer
    _notesStore.loadMoreCompleter = Completer<void>();

    // 记下本次查询属于哪一版：期间若切换了排序（首屏已从第 0 页重查），
    // 这一页的偏移属于旧口径，结果必须丢掉
    final epoch = _notesQueryEpoch;

    // 这一次续页动手前的分页状态：结果被作废时要原样退回去（见下面的 epoch 分支）
    final pagingBeforeAttempt = _notesStore.pagingState;
    // 续页自己那次 beginLoadMore 之后的归属版本，退出时用来判断状态是不是自己的
    var attemptRevision = _pagingStateRevision;

    // 4️⃣ 开始性能监控
    _notesStore.loadStopwatch.reset();
    _notesStore.loadStopwatch.start();
    try {
      // 5️⃣ 更新状态为加载中
      _setPagingState(paging.beginLoadMore(pagingBeforeAttempt));
      attemptRevision = _pagingStateRevision;
      notifyUiStateChanged();
      debugPrint(
        'AppProvider: 📄 开始加载第 ${_notesStore.pagingState.currentPage} 页笔记... (状态: ${_notesStore.pagingState.loadMoreState.description})',
      );

      // 6️⃣ 执行数据加载
      // 原始行数要留着：是否到底只看数据库这次返回了几行（短批/空批才是读完），
      // 过滤待删除、去重都会让可见条数变少，拿它判定会把还有几页的库提前收尾
      final fetchedRows = await fetchFeedPage(
        _notesStore.pagingState.currentPage,
      );
      final moreNotes = _excludePendingDeletedNotes(fetchedRows);

      if (epoch != _notesQueryEpoch) {
        debugPrint('AppProvider: 丢弃过期的续页结果（排序或筛选已变化）');
        // 这一页属于旧口径，它的 beginLoadMore 不能留在分页状态里：退回动手前
        // 的边界，下一次续页才会从原页号重新发一次（而不是停在「加载中」）。
        _restorePagingStateIfOwned(pagingBeforeAttempt, attemptRevision);
        _notesStore.loadMoreCompleter!.complete();
        return;
      }

      // 7️⃣ 处理加载结果
      if (moreNotes.isNotEmpty) {
        // 窗口里已有的 id 不能再追加一次：同一个 id 出现两条卡片，点哪条都对不上
        // 状态。引用回调已经不再往列表里插深页目标，这里是最后一道闸门。
        final freshNotes = paging.filterUnloadedNotes(
          _notesStore.notes,
          moreNotes,
          (note) => note.id,
        );
        if (freshNotes.length != moreNotes.length) {
          debugPrint(
            'AppProvider: 续页丢弃 ${moreNotes.length - freshNotes.length} 条'
            '已在窗口中的笔记，避免重复条目',
          );
        }
        _notesStore.notes.addAll(freshNotes);
        debugPrint(
          'AppProvider: ✅ 第 ${_notesStore.pagingState.currentPage} 页加载完成，新增 ${freshNotes.length} 条，总计 ${_notesStore.notes.length}/$_notesStore.totalNotesCount 条',
        );
      }
      _setPagingState(
        paging.applyLoadMoreResult(
          state: _notesStore.pagingState,
          itemCount: moreNotes.length,
          fetchedRowCount: fetchedRows.length,
          pageSize: notesPageSize,
        ),
      );
      if (_notesStore.totalNotesCount < _notesStore.notes.length) {
        // 总数快照偏小（导入 / 恢复后是另一条语句查的），别让界面显示 180/51
        _setTotalNotesCount(_notesStore.notes.length);
      }
      if (moreNotes.isEmpty) {
        debugPrint(
          'AppProvider: ✅ 所有笔记已加载完成，共 ${_notesStore.notes.length}/$_notesStore.totalNotesCount 条',
        );
      }

      // 8️⃣ 停止性能监控
      _notesStore.loadStopwatch.stop();
      _notesStore.lastLoadTime = DateTime.now();

      // 9️⃣ 性能埋点上报
      _reportLoadPerformance(
        page: _notesStore.pagingState.currentPage,
        itemCount: moreNotes.length,
        duration: _notesStore.loadStopwatch.elapsedMilliseconds,
        success: true,
      );

      if (moreNotes.isNotEmpty) {
        _clearNotesCache();
      }
      notifyUiStateChanged();

      // 🔟 完成 Completer
      _notesStore.loadMoreCompleter!.complete();
    } on Object catch (e, stackTrace) {
      // ❌ 错误处理
      _notesStore.loadStopwatch.stop();

      if (epoch != _notesQueryEpoch) {
        // 属于旧口径的失败，不该把新查询的分页状态改成 failed；退回动手前的边界
        _restorePagingStateIfOwned(pagingBeforeAttempt, attemptRevision);
        _notesStore.loadMoreCompleter!.complete();
        return;
      }

      _setPagingState(paging.applyLoadMoreFailure(_notesStore.pagingState));

      debugPrint(
        'AppProvider: ❌ 加载第 ${_notesStore.pagingState.currentPage + 1} 页失败: $e',
      );
      if (kDebugMode) {
        debugPrint('AppProvider: 错误堆栈: $stackTrace');
      }

      // 性能埋点上报（失败）
      _reportLoadPerformance(
        page: _notesStore.pagingState.currentPage + 1,
        itemCount: 0,
        duration: _notesStore.loadStopwatch.elapsedMilliseconds,
        success: false,
        error: e.toString(),
      );

      notifyUiStateChanged();

      // 完成 Completer（带错误）
      _notesStore.loadMoreCompleter!.completeError(e, stackTrace);

      rethrow;
    } finally {
      // 重置状态（如果不是 noMore）；过期查询不碰新查询的分页状态
      if (epoch == _notesQueryEpoch) {
        _setPagingState(paging.endLoadAttempt(_notesStore.pagingState));
      }
    }
  }

  /// 🚀 性能监控：记录列表加载耗时（只走 Dart 侧日志，不做第三方统计）
  void _reportLoadPerformance({
    required int page,
    required int itemCount,
    required int duration,
    required bool success,
    String? error,
  }) {
    if (duration > 1000) {
      debugPrint(
        '⚠️ [性能告警] 列表加载耗时过长: ${duration}ms'
        '（page=$page, 本页$itemCount条, success=$success'
        '${error == null ? '' : ', error=$error'}）',
      );
    }

    if (kDebugMode) {
      debugPrint('📊 [性能监控] 加载第$page页: ${success ? '成功' : '失败'} | '
          '耗时${duration}ms | 本页$itemCount条 | 总计${_notesStore.notes.length}条');
    }
  }

  // 重新提取所有笔记的标签
  void _refreshAllNoteTags() {
    // 开始重新提取所有笔记的标签
    for (var i = 0; i < _notesStore.notes.length; i++) {
      final note = _notesStore.notes[i];
      final tags = extractTags(note.content);
      if (note_tags.tagsChanged(oldTags: note.tags, newTags: tags)) {
        debugPrint(
          'AppProvider: 更新笔记 ${note.id} 的标签: ${note.tags.join(',')} -> ${tags.join(',')}',
        );
        _notesStore.notes[i] = note.copyWith(tags: tags);
        // 不需要await，批量更新标签只更新内存中的标签，不更新数据库
      }
    }
  }

  // 扫描所有笔记并更新标签（包括数据库更新）
  Future<void> refreshAllNoteTagsWithDatabase() async {
    // 开始扫描所有笔记并更新标签
    _setLoading(true);
    try {
      for (var i = 0; i < _notesStore.notes.length; i++) {
        final note = _notesStore.notes[i];
        final tags = extractTags(note.content);
        if (note_tags.tagsChanged(oldTags: note.tags, newTags: tags)) {
          debugPrint(
            'AppProvider: 更新笔记 ${note.id} 的标签: ${note.tags.join(',')} -> ${tags.join(',')}',
          );
          final updatedNote = note.copyWith(tags: tags);
          _notesStore.notes[i] = updatedNote;
          await _databaseService.updateNote(updatedNote);
        }
      }
      notifyListeners();
    } on Object catch (e) {
      debugPrint('AppProvider: 更新所有笔记标签失败: $e');
    } finally {
      _setLoading(false);
    }
  }

  static const String _prefKeyTimestampsFixedV1 = 'notes_timestamps_fixed_v1';

  /// 仅执行一次的历史时间戳修正：放在首屏笔记加载之后异步执行，避免每次冷启动全表扫描。
  Future<void> _runOneTimeTimestampFix() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (prefs.getBool(_prefKeyTimestampsFixedV1) ?? false) {
        return;
      }
      await _databaseService.fixInvalidNoteTimestamps();
      await prefs.setBool(_prefKeyTimestampsFixedV1, true);
    } on Object catch (e) {
      debugPrint('AppProvider: 修正笔记时间戳失败: $e');
    }
  }

  static final RegExp _legacyBrokenImageRegex =
      RegExp(r'!\[图片\]\(file://([^)]+)\)');

  // 修复失效的图片路径
  Future<bool> _fixBrokenImagePaths() async {
    var hasUpdates = false;

    try {
      // 快路径：没有任何笔记包含旧格式本地图片引用时直接跳过目录扫描。
      if (!_notesStore.notes.any((n) => n.content.contains('![图片](file://'))) {
        return false;
      }

      final appDir = await getAppDataDirectory();
      final imagesDir = Directory(p.join(appDir.path, 'images'));

      if (!await imagesDir.exists()) {
        // 图片目录不存在，无需修复
        return false;
      }

      // 获取当前应用目录中的所有图片文件
      final imageFiles = await imagesDir
          .list()
          .where((entity) => entity is File)
          .cast<File>()
          .toList();
      final imageFileNames =
          imageFiles.map((file) => p.basename(file.path)).toSet();

      // 找到图片文件

      for (var i = 0; i < _notesStore.notes.length; i++) {
        final note = _notesStore.notes[i];
        if (!note.content.contains('![图片](file://')) {
          continue;
        }
        final matches = _legacyBrokenImageRegex.allMatches(note.content);

        if (matches.isEmpty) {
          continue;
        }

        var updatedContent = note.content;
        var noteUpdated = false;

        for (final match in matches) {
          final rawPath = match.group(1)!;
          final fullPath = localPathFromFileUri('file://$rawPath');
          final fileName = p.basename(fullPath);

          // 检查文件是否存在
          final file = File(fullPath);
          if (!await file.exists()) {
            // 文件不存在，尝试在当前应用目录中找到同名文件
            if (imageFileNames.contains(fileName)) {
              final newPath = p.join(imagesDir.path, fileName);
              final newImageMarkdown = '![图片](${toLocalFileUri(newPath)})';
              updatedContent =
                  updatedContent.replaceAll(match.group(0)!, newImageMarkdown);
              noteUpdated = true;
              // 修复图片路径
            } else {
              // 图片文件不存在
            }
          }
        }

        if (noteUpdated) {
          final updatedNote = note.copyWith(content: updatedContent);
          _notesStore.notes[i] = updatedNote;
          await _databaseService.updateNote(updatedNote);
          hasUpdates = true;
        }
      }

      if (hasUpdates) {
        notifyListeners();
      }
    } on Object {
      // 修复图片路径失败
    }

    return hasUpdates;
  }

  /// 取一份全量笔记快照（只读数据库，不改动列表 / 分页状态）。
  ///
  /// 首页列表是分页的，`notes` 只包含已加载的那部分；「问笔记」这类需要
  /// 完整语料的功能必须走这里，否则 AI 只能看到最近几十条。
  Future<List<Note>> loadAllNotesSnapshot() async {
    try {
      final all = await _databaseService.getNotes();
      return _excludePendingDeletedNotes(all)
          .where(_isVisibleNote)
          .toList(growable: false);
    } on Object catch (e) {
      debugPrint('加载全量笔记快照失败: $e');
      return notes;
    }
  }

  /// 探索索引依赖的语料版本号。
  ///
  /// 生产环境取数据库的写入版本；测试覆盖它就能模拟「写库了/没写库」，不必
  /// 真的落盘。
  @protected
  int get noteDiscoveryRevision => DatabaseService.notesRevision;

  /// 两个探索入口共用按需创建的全库索引。
  ///
  /// 缓存是否有效由 [noteDiscoveryRevision] 判定：只有写库改变了语料
  /// （正文、标签、关系、可见性、增删）才重建。切排序、首页翻页、切换筛选都
  /// 只改列表视图状态，下一次进入随机漫步应直接命中这份索引。
  late final RevisionedFutureCache<RandomWalkIndex> _noteDiscoveryIndex =
      RevisionedFutureCache<RandomWalkIndex>(
    revision: () => noteDiscoveryRevision,
    build: () async {
      final notes = await loadRandomWalkNotes();
      final dictionary = await rootBundle.load(chineseDictionaryAsset);
      return compute(
        _buildNoteDiscoveryIndex,
        (notes, Uint8List.sublistView(dictionary)),
        debugLabel: 'note-discovery',
      );
    },
  );

  Future<RandomWalkIndex> loadNoteDiscoveryIndex() => _noteDiscoveryIndex.value;

  /// 漫步需要区分空库和读取失败，且起点不受首页分页限制。
  Future<List<Note>> loadRandomWalkNotes() async =>
      (await _databaseService.getNotes()).where(_isSearchVisibleNote).toList();

  Future<Note?> loadRandomWalkNote(String id) async {
    final note = await _databaseService.getNoteById(id);
    return note != null && _isSearchVisibleNote(note) ? note : null;
  }

  /// 过滤掉「点了删除、还在撤销窗口里」的行。
  ///
  /// 小组件统计走的是 `WidgetStatNote`（不构造 `Note`），所以按 id 取值，
  /// 不绑死具体类型。
  List<T> _excludePendingDeletedNotes<T>(
    List<T> notes, {
    String Function(T note)? idOf,
  }) {
    if (_notesStore.pendingDeleteIds.isEmpty) {
      return notes;
    }
    final id = idOf ?? (T note) => (note as Note).id;
    return notes
        .where((note) => !_notesStore.pendingDeleteIds.contains(id(note)))
        .toList();
  }

  /// 内存里已加载的那一页笔记 → 统计行（读库失败时的兜底，截图模式也走这条）。
  List<WidgetStatNote> _asStatNotes(List<Note> notes) =>
      notes.map(WidgetStatNote.fromNote).toList();

  bool _isVisibleNote(Note note) =>
      note.isNormal && !_notesStore.pendingDeleteIds.contains(note.id);

  bool _isSearchVisibleNote(Note note) =>
      _isVisibleNote(note) && _hasSearchableContent(note);

  bool _hasSearchableContent(Note note) =>
      note.content.trim().isNotEmpty || note.resourceList.isNotEmpty;

  /// 预览库内重复笔记：内容完全一致、创建时间相差 ≤5 分钟视为同一条。
  ///
  /// 历史遗留：早期 Memos 同步与 WebDAV 还原并存时，同一条笔记会拿到两个
  /// id 各存一行，仍留在老用户库里。这里给出「保留哪些、删掉哪些」，不写库。
  Future<({DedupeResult result, int groupCount})> previewDuplicateNotes({
    bool matchContentOnly = false,
  }) async {
    final notes =
        _excludePendingDeletedNotes(await _databaseService.getNotes());
    final groupCount = groupNotesByContentHash(notes)
        .values
        .where((group) => group.length > 1)
        .length;
    return (
      result: dedupeDuplicateNotes(notes, matchContentOnly: matchContentOnly),
      groupCount: groupCount,
    );
  }

  /// 合并库内重复笔记：保留创建时间最早的一条，元数据取并集，其余物理删除。
  ///
  /// [matchContentOnly] 为 true 时忽略创建时间差，只按正文逐字相同判定。
  ///
  /// 在线模式下会连服务端的那几条副本一起删掉：只删本地的话，下一轮拉取
  /// 会把副本原样还回来，用户看到的就是「清完又冒出来、时间还是副本的」。
  Future<DuplicateMergeReport> mergeDuplicateNotes({
    bool matchContentOnly = false,
  }) async {
    final notes =
        _excludePendingDeletedNotes(await _databaseService.getNotes());
    final result =
        dedupeDuplicateNotes(notes, matchContentOnly: matchContentOnly);
    if (result.removedIds.isEmpty) {
      return const DuplicateMergeReport(removed: 0);
    }

    // 先把合并后的保留条落库
    for (final note in result.updatedNotes) {
      await _databaseService.saveNote(note);
    }

    for (final id in result.removedIds) {
      await _databaseService.deleteNote(id);
      unawaited(NoteEditHistoryService.instance.clearForNote(id));
    }

    await loadNotesFromLocal();
    notifyListeners();
    _scheduleWidgetSnapshotUpdate(delay: Duration.zero);
    return DuplicateMergeReport(removed: result.removedIds.length);
  }

  // 检测本地是否有数据
  Future<bool> hasLocalData() async {
    final notes = await _databaseService.getNotes();
    return notes.isNotEmpty;
  }

  // 更新应用配置
  Future<void> updateConfig(AppConfig newConfig) async {
    final oldConfig = _appConfig;
    final widgetSettingsChanged =
        oldConfig.widgetReviewRefreshIntervalMinutes !=
                newConfig.widgetReviewRefreshIntervalMinutes ||
            oldConfig.widgetReviewRangeDays != newConfig.widgetReviewRangeDays;

    // 保存新配置
    _appConfig = newConfig;
    await _preferencesService.saveAppConfig(newConfig);

    // 字体缩放通过MediaQuery.textScaleFactor全局应用
    notifyUiStateChanged();
    if (widgetSettingsChanged) {
      _scheduleWidgetSnapshotUpdate(delay: Duration.zero);
    }
  }

  // 获取当前深色模式状态
  bool get isDarkMode {
    // 如果设置了跟随系统，则返回系统深色模式状态
    if (_appConfig.themeSelection == AppConfig.THEME_SYSTEM) {
      final brightness =
          WidgetsBinding.instance.platformDispatcher.platformBrightness;
      return brightness == Brightness.dark;
    }
    // 否则根据主题选择返回
    return _appConfig.themeSelection == AppConfig.THEME_DARK;
  }

  // 切换深色模式（兼容旧版本）
  Future<void> toggleDarkMode() async {
    final newTheme = isDarkMode ? AppConfig.THEME_LIGHT : AppConfig.THEME_DARK;
    await setThemeSelection(newTheme);
  }

  // 设置深色模式（兼容旧版本）
  Future<void> setDarkMode(bool value) async {
    final newTheme = value ? AppConfig.THEME_DARK : AppConfig.THEME_LIGHT;
    await setThemeSelection(newTheme);
  }

  // 设置主题选择
  Future<void> setThemeSelection(String themeSelection) async {
    if (themeSelection == _appConfig.themeSelection) {
      return;
    }

    // 同时更新isDarkMode以保持向后兼容
    var isDarkMode = themeSelection == AppConfig.THEME_DARK;
    // 对于跟随系统，需要获取当前系统设置
    if (themeSelection == AppConfig.THEME_SYSTEM) {
      final brightness =
          WidgetsBinding.instance.platformDispatcher.platformBrightness;
      isDarkMode = brightness == Brightness.dark;
    }

    final updatedConfig = _appConfig.copyWith(
      themeSelection: themeSelection,
      isDarkMode: isDarkMode,
    );
    await updateConfig(updatedConfig);
  }

  // 获取当前主题选择
  String get themeSelection => _appConfig.themeSelection;

  // 设置主题模式
  Future<void> setThemeMode(String mode) async {
    if (mode == _appConfig.themeMode) {
      return;
    }

    final updatedConfig = _appConfig.copyWith(themeMode: mode);
    await updateConfig(updatedConfig);
  }

  // 设置语言
  Future<void> setLocale(String? locale) async {
    if (locale == _appConfig.locale) {
      return;
    }

    debugPrint('🌍 [AppProvider.setLocale] 准备更新locale: $locale');
    final updatedConfig = _appConfig.copyWith(
      locale: locale,
      updateLocale: true, // 明确告知copyWith要更新locale字段
    );
    debugPrint(
      '🌍 [AppProvider.setLocale] 更新后的locale: ${updatedConfig.locale}',
    );
    await updateConfig(updatedConfig);
    debugPrint('🌍 [AppProvider.setLocale] locale已保存到数据库');
  }

  // 获取当前语言
  String? get locale => _appConfig.locale;

  // 获取当前主题模式
  String get themeMode => _appConfig.themeMode;

  // 从文本内容中提取标签（改进版，排除URL中的#）
  List<String> extractTags(String content) {
    // 使用统一的标签提取逻辑（与Note.extractTagsFromContent一致）
    return note_tags.extractTags(content);
  }

  // 获取所有标签
  Set<String> getAllTags() {
    final tags = <String>{};
    for (final note in _notesStore.notes) {
      tags.addAll(note.tags);
    }
    return tags;
  }

  // 排序笔记
  void sortNotes(SortOrder order, {bool notify = true}) {
    _notesStore.notes.sort(noteComparator(order));
    // 筛选态的列表是独立的一份，排序切换时也要跟着排，否则菜单里换了顺序
    // 只有「全部笔记」在变，有图片/有视频那一屏还是老顺序。
    if (isMediaFilterActive && _mediaFilteredNotes.isNotEmpty) {
      final sorted = <Note>[..._mediaFilteredNotes]
        ..sort(noteComparator(order));
      _mediaFilteredNotes = List<Note>.unmodifiable(sorted);
    }
    if (notify) {
      notifyListeners();
    }
  }

  // 切换笔记的置顶状态
  Future<bool> togglePinStatus(Note note) async {
    try {
      // 切换置顶状态
      final updatedNote = note.copyWith(
        isPinned: !note.isPinned,
        updatedAt: DateTime.now(),
      );

      // 更新本地数据库
      await _databaseService.updateNote(updatedNote);
      _localMutationRevision++;

      // 更新内存中的列表并按当前排序重排后统一通知一次 UI
      final index = _notesStore.notes.indexWhere((n) => n.id == note.id);
      if (index != -1) {
        _notesStore.notes[index] = updatedNote;
      }

      final currentOrder = _getCurrentSortOrder();
      sortNotes(currentOrder);

      return true;
    } on Object catch (e) {
      debugPrint('切换置顶状态失败: $e');
      return false;
    }
  }

  // 获取当前的排序方式
  //
  // 直接用用户选中的排序，不再从列表内容反推。反推只在「列表永远按 createdAt
  // DESC 装载」时才成立；现在 DB 会按选中字段排序，content 顺序里已经看不出
  // 是哪种排序，反推会把它认成 newest 并在置顶/编辑后整表重排错。
  SortOrder _getCurrentSortOrder() => _notesStore.sortOrder;

  // 创建笔记（支持自定义时间戳，用于撤销删除）
  Future<Note> createNote(
    String content, {
    DateTime? createdAt,
    DateTime? updatedAt,
  }) async {
    debugPrint('AppProvider: 开始创建笔记');
    try {
      // 正文尾部的空白没有任何语义，入库前统一砍掉。分享图片、草稿恢复、
      // 插图后保存这些入口生成的内容都可能带一长串尾部换行，落到库里之后
      // 在编辑器里就是光标下方一大片空行。内部空行保持不动。
      final normalizedContent = content.trimRight();

      // 提取标签
      final tags = extractTags(normalizedContent);
      debugPrint('AppProvider: 提取标签: $tags');

      // 时间戳（如果未提供则使用当前时间）
      final now = DateTime.now();
      final noteCreatedAt = createdAt ?? now;
      final noteUpdatedAt = updatedAt ?? now;

      // 创建笔记对象
      final note = Note(
        id: const Uuid().v4(),
        content: normalizedContent,
        tags: tags,
        createdAt: noteCreatedAt,
        updatedAt: noteUpdatedAt,
      );

      // 纯本地保存：不再有「后台发布到服务端」这一步。
      debugPrint('AppProvider: 保存到本地库');
      await _databaseService.saveNote(note);
      _localMutationRevision++;

      // 添加到内存列表
      _notesStore.notes.insert(0, note); // 添加到列表顶部而不是末尾

      // 新增后总数要跟着涨，否则「共 N 条」和 hasMoreData 会停在旧值，
      // 侧边栏统计（全量快照）也要因此失效重算。
      _setTotalNotesCount(await _databaseService.getNotesCount());

      // 引用重建、重排、通知 UI 都在这里统一做
      await _commitNoteChange(note);

      // 🚀 自动同步到 Notion（异步执行，不阻塞UI）
      unawaited(_autoSyncToNotion());

      return note;
    } on Object catch (e) {
      debugPrint('AppProvider: 创建笔记失败: $e');
      throw Exception('创建笔记失败: $e');
    }
  }

  /// 批量导入外部来源的笔记（目前只有微信读书同步在用）。
  ///
  /// 与 [createNote] 的区别有三：
  /// 1. **id 由调用方给定**。同步靠确定性 id（`local_wr_bm_<划线 id>`）做幂等，
  ///    随机 uuid 会让每次都产生副本。
  /// 2. **一次事务写完再统一通知**。几百条走 [createNote] 会触发几百次
  ///    `notifyListeners` 与几百次 Notion 自动同步，界面直接卡死。
  /// 3. **不逐条通知**。批量写库后统一刷新一次列表与小组件。
  Future<void> createImportedNotes(List<Note> notes) async {
    final incoming = notes
        .where((note) => note.content.trim().isNotEmpty)
        .toList(growable: false);
    if (incoming.isEmpty) {
      return;
    }

    for (final note in incoming) {
      _notesStore.pendingDeleteIds.remove(note.id);
      _notesStore.pendingDeleteExpiryTimers.remove(note.id)?.cancel();
    }
    await _databaseService.saveNotes(incoming);
    _invalidateStatisticsNotes();
    _localMutationRevision++;

    // 引用重建每次都 `getNotes()` 全表加载，批量导入几百条时会退化成
    // O(n × 全表)。划线正文里几乎不可能出现 `[[引用]]`，所以只对命中的补做。
    for (final note in incoming) {
      if (note.content.contains('[[')) {
        await _processNoteReferences(note);
      }
    }

    if (_notesStore.isInitialized && _notesStore.notes.isNotEmpty) {
      await refreshLoadedNotesWindow();
    } else {
      final byId = <String, Note>{
        for (final note in _notesStore.notes) note.id: note,
      };
      for (final note in incoming) {
        byId[note.id] = note;
      }
      _notesStore.notes = byId.values.toList();
      _setTotalNotesCount(await _databaseService.getNotesCount());
      _applyCurrentSort(notify: false);
      notifyListeners();
    }
    // 筛选态下这一条可能刚好进出集合（刚加了图 / 删光了图），重查一次。
    // 未筛选时是空操作，不会额外查库。
    _refreshMediaFilterIfActive();
    // 为什么要等：小组件快照要 jsonEncode 全部笔记（每条跑一次待办正则）、
    // 过一次平台通道，原生侧还会把 13 个组件整体 updateAppWidget。用
    // Duration.zero 等于把这一坨压在「保存」同一帧，和编辑器的关闭动画抢
    // 主线程，用户看到的就是点完保存要卡一下才关掉。挪到动画结束之后。
    _scheduleWidgetSnapshotUpdate(delay: _widgetSnapshotDelayAfterWrite);
  }

  // 应用当前排序规则
  void _applyCurrentSort({bool notify = true}) {
    final currentOrder = _getCurrentSortOrder();
    sortNotes(currentOrder, notify: notify);
  }

  /// 一条笔记改动后统一的收尾：写回内存 → 重建引用 → 重排 → 通知 UI。
  ///
  /// 新建、改正文、改标签、改可见性、置顶都走这里。原先每个方法各写一遍这
  /// 四步，漏掉任何一步都只表现为「界面没刷新」「引用没重建」「时间排序没跟
  /// 上」这类只能靠肉眼发现的 bug（改标签后不重排就是这么漏出来的）。
  ///
  /// [persist] 为 true 时先落库；调用方已经写过库就传 false，避免重复 IO。
  /// [rebuildReferences] 为 false 时跳过引用重建（可见性这类改动不影响引用）。
  Future<void> _commitNoteChange(
    Note note, {
    bool persist = false,
    bool rebuildReferences = true,
  }) async {
    if (persist) {
      await _databaseService.updateNote(note);
      _invalidateStatisticsNotes();
    }

    final index = _notesStore.notes.indexWhere((n) => n.id == note.id);
    if (index != -1) {
      _notesStore.notes[index] = note;
    }

    if (rebuildReferences) {
      await _processNoteReferences(note);
    }

    _applyCurrentSort(notify: false);
    notifyListeners();
    // 筛选态下这一条可能刚好进出集合（刚加了图 / 删光了图），重查一次。
    // 未筛选时是空操作，不会额外查库。
    _refreshMediaFilterIfActive();
    // 为什么要等：小组件快照要 jsonEncode 全部笔记（每条跑一次待办正则）、
    // 过一次平台通道，原生侧还会把 13 个组件整体 updateAppWidget。用
    // Duration.zero 等于把这一坨压在「保存」同一帧，和编辑器的关闭动画抢
    // 主线程，用户看到的就是点完保存要卡一下才关掉。挪到动画结束之后。
    _scheduleWidgetSnapshotUpdate(delay: _widgetSnapshotDelayAfterWrite);
  }

  // 更新笔记
  Future<bool> updateNote(Note note, String newContent) async {
    debugPrint('AppProvider: 开始更新笔记 ID: ${note.id}');
    try {
      // 更新内容
      debugPrint('AppProvider: 创建更新后的笔记对象');
      final normalizedContent = newContent.trimRight();
      final updatedNote = note.copyWith(
        content: normalizedContent,
        updatedAt: DateTime.now(), // 自动更新为当前时间
      );

      debugPrint(
        'AppProvider: updatedAt - 原始: ${note.updatedAt}, 新: ${updatedNote.updatedAt}',
      );

      // 提取标签
      debugPrint('AppProvider: 提取标签');
      final tags = extractTags(normalizedContent);
      debugPrint('AppProvider: 提取到的标签: ${tags.join(', ')}');
      final noteWithTags = updatedNote.copyWith(tags: tags);

      // 落库、写内存、重建引用（正文变了）、重排、通知 UI 一次做完
      await _commitNoteChange(noteWithTags, persist: true);
      _localMutationRevision++;
      debugPrint('AppProvider: 笔记本地更新完成');

      // 🚀 自动同步到 Notion（异步执行，不阻塞UI）
      unawaited(_autoSyncToNotion());

      return true;
    } on Object catch (e) {
      debugPrint('AppProvider: 更新笔记失败: $e');
      return false;
    }
  }

  // 🕐 仅更新本地笔记（不同步到服务器）
  // 用于修改时间等纯本地操作
  Future<bool> updateNoteLocally(Note note) async {
    try {
      debugPrint('AppProvider: 开始本地更新笔记 ID: ${note.id}');

      // 更新本地数据库
      // 落库、写内存、重排、通知 UI 统一走收尾流程；引用与标签无关，不重建
      await _commitNoteChange(
        note,
        persist: true,
        rebuildReferences: false,
      );
      _localMutationRevision++;
      debugPrint('AppProvider: 本地更新完成');

      return true;
    } on Object catch (e) {
      debugPrint('AppProvider: 本地更新笔记失败: $e');
      return false;
    }
  }

  // 🏷️ 更新笔记标签（用于标签管理操作）
  Future<bool> updateNoteTags(String noteId, List<String> newTags) async {
    try {
      final index = _notesStore.notes.indexWhere((note) => note.id == noteId);
      if (index == -1) {
        debugPrint('AppProvider: 笔记不存在: $noteId');
        return false;
      }

      final note = _notesStore.notes[index];
      final updatedNote = note.copyWith(
        tags: newTags,
        updatedAt: DateTime.now(),
      );

      // 改标签会更新 updatedAt，必须重排，否则按时间排序时卡片位置不动
      await _commitNoteChange(
        updatedNote,
        persist: true,
        rebuildReferences: false,
      );
      _localMutationRevision++;

      return true;
    } on Object catch (e) {
      debugPrint('AppProvider: 更新笔记标签失败: $e');
      return false;
    }
  }

  // 删除笔记（本地和服务器） - 乐观更新：内存先移除并通知，落库在后台
  //
  // 以前是「await 软删 + await 全表 COUNT + 引用清理 → 才 notifyListeners」，
  // 点删除要等 2~N 次数据库往返，列表才动。现在把 notify 提到最前面，
  // 落库失败再回滚（插回原索引），所以本地软删天然可逆。
  Future<bool> deleteNote(String id, {bool showSnackBar = false}) {
    if (_notesStore.pendingDeleteIds.contains(id)) {
      return Future<bool>.value(false);
    }
    try {
      final deletedIndex =
          _notesStore.notes.indexWhere((note) => note.id == id);
      final snapshot =
          deletedIndex == -1 ? null : _notesStore.notes[deletedIndex];

      // 保存删除的笔记和位置，用于撤销
      _notesStore.lastDeletedNote = snapshot;
      _notesStore.lastDeletedIndex = deletedIndex;
      _notesStore.recentlyRestoredIds.remove(id);
      _notesStore.pendingDeleteExpiryTimers.remove(id)?.cancel();
      _notesStore.pendingDeleteIds.add(id);

      // 立即从列表隔离，避免刷新/搜索在撤销窗口内把它带回来。
      if (deletedIndex != -1) {
        _notesStore.notes.removeAt(deletedIndex);
      } else {
        _notesStore.notes.removeWhere((note) => note.id == id);
      }

      // ⚡ 这一帧列表就少一行，不再等数据库
      notifyListeners();
      // 桌面小组件让 _afterDeleteMaintenance 在动效结束后统一刷一次：
      // 这里再读一遍全表只会把点按那一帧撑爆。

      late final Future<bool> future;
      future = _finishDelete(
        id,
        snapshot: snapshot,
        index: deletedIndex,
      ).whenComplete(() {
        if (identical(_notesStore.inFlightDeletes[id], future)) {
          _notesStore.inFlightDeletes.remove(id);
        }
      });
      _notesStore.inFlightDeletes[id] = future;
      return future;
    } on Object catch (e) {
      debugPrint('AppProvider: 删除笔记失败: $e');
      return Future<bool>.value(false);
    }
  }

  /// 删除的落库与收尾。失败时把笔记插回原位并把列表恢复原样。
  Future<bool> _finishDelete(
    String id, {
    required Note? snapshot,
    required int index,
  }) async {
    try {
      var note = snapshot;
      if (note == null) {
        // 搜索结果里的笔记不在当前分页缓存里，只能查库。必须在软删前查，
        // 软删后 active_notes 视图就看不到它了。
        note = await _databaseService.getNoteById(id);
        if (note == null) {
          debugPrint('AppProvider: 笔记不存在: $id');
          _rollbackDelete(id, index: index);
          return false;
        }
        _notesStore.lastDeletedNote = note;
      }

      // 软删：行保留在库里，撤销窗口外仍可从「最近删除」恢复
      await _databaseService.softDeleteNote(id);

      // 落库途中用户点了撤销：pendingDeleteIds 已被 restoreNote 清掉，
      // 把刚写下的软删补回来，别再进入撤销窗口。
      if (!_notesStore.pendingDeleteIds.contains(id)) {
        await _databaseService.restoreDeletedNote(id);
        return true;
      }

      _localMutationRevision++;

      // 总数、引用清理、媒体筛选都不阻塞 UI，放后台收尾。
      unawaited(_afterDeleteMaintenance(id));
      _armUndoWindow(id);
      debugPrint('AppProvider: ⚡ 笔记已删除（列表已先行移除）');
      return true;
    } on Object catch (e) {
      debugPrint('AppProvider: 删除落库失败，回滚: $e');
      _rollbackDelete(
        id,
        note: snapshot ?? _notesStore.lastDeletedNote,
        index: index,
      );
      return false;
    }
  }

  /// 落库失败时把笔记插回删除前的位置，并清掉撤销状态。
  void _rollbackDelete(String id, {required int index, Note? note}) {
    _notesStore.pendingDeleteExpiryTimers.remove(id)?.cancel();
    _notesStore.pendingDeleteIds.remove(id);
    _notesStore.recentlyRestoredIds.add(id);
    _notesStore.inFlightDeletes.remove(id);
    if (_notesStore.lastDeletedNote?.id == id) {
      _notesStore.lastDeletedNote = null;
      _notesStore.lastDeletedIndex = null;
    }
    if (note != null && !_notesStore.notes.any((n) => n.id == id)) {
      final pos = index < 0 ? 0 : index.clamp(0, _notesStore.notes.length);
      _notesStore.notes.insert(pos, note);
    }
    notifyListeners();
  }

  /// 删除后的统计与引用清理，失败只记日志，不再影响删除结果。
  Future<void> _afterDeleteMaintenance(String id) async {
    try {
      _setTotalNotesCount(await _databaseService.getNotesCount());
      // 总数是在乐观删除通知之后才查出来的，这里再通知一次，「全部笔记 N
      // 篇」和侧栏计数才会跟着减，不会停在删除前的值。
      notifyListeners();
    } on Object catch (e) {
      debugPrint('AppProvider: 删除后更新总数失败: $e');
    }
    try {
      await _cleanupReferencesForDeletedNote(id);
    } on Object catch (e) {
      debugPrint('AppProvider: 删除后清理引用失败: $e');
    }
    _refreshMediaFilterIfActive();
    // 与写笔记同一档延迟：删除动效 + 列表重建跑完再算快照
    _scheduleWidgetSnapshotUpdate(delay: _widgetSnapshotDelayAfterWrite);
  }

  /// 撤销窗口结束后收回撤销条并清理该条的 `pendingDeleteIds` 标记，
  /// 避免已提交删除的 ID 长期滞留内存并干扰后续恢复/同步。
  void _armUndoWindow(String id) {
    _notesStore.pendingDeleteExpiryTimers.remove(id)?.cancel();
    late final Timer timer;
    timer = Timer(deleteUndoWindow, () {
      if (identical(_notesStore.pendingDeleteExpiryTimers[id], timer)) {
        _notesStore.pendingDeleteExpiryTimers.remove(id);
      }
      if (identical(_notesStore.pendingDeleteCommitTimer, timer)) {
        _notesStore.pendingDeleteCommitTimer = null;
      }
      if (_notesStore.lastDeletedNote?.id == id) {
        _notesStore.lastDeletedNote = null;
        _notesStore.lastDeletedIndex = null;
      }
      if (!_notesStore.inFlightDeletes.containsKey(id) &&
          _notesStore.pendingDeleteIds.remove(id) &&
          _mounted) {
        notifyUiStateChanged();
      }
    });
    _notesStore.pendingDeleteCommitTimer = timer;
    _notesStore.pendingDeleteExpiryTimers[id] = timer;
  }

  // 🔙 撤销删除笔记
  ///
  /// [id] 传了就只撤销这一条：撤销条和它对应的笔记绑定，避免用户连删两条
  /// 后点前一条的撤销、却把后一条恢复回来。
  Future<bool> restoreNote({String? id}) async {
    // 落库还没结束就点撤销：等它落地，否则 restoreDeletedNote 可能跑在
    // softDeleteNote 之前，撤销完又被删掉。
    final targetId = id ?? _notesStore.lastDeletedNote?.id;
    if (targetId != null) {
      final inFlight = _notesStore.inFlightDeletes[targetId];
      if (inFlight != null) {
        try {
          await inFlight;
        } on Object {
          // 落库失败时它自己已经回滚过，下面按剩余状态处理
        }
      }
    } else if (_notesStore.inFlightDeletes.isNotEmpty) {
      for (final inFlight in List<Future<bool>>.of(
        _notesStore.inFlightDeletes.values,
      )) {
        try {
          await inFlight;
        } on Object {
          // 同上
        }
      }
    }

    if (_notesStore.lastDeletedNote == null ||
        _notesStore.lastDeletedIndex == null) {
      debugPrint('AppProvider: 没有可撤销的删除操作');
      return false;
    }
    if (id != null && _notesStore.lastDeletedNote!.id != id) {
      debugPrint('AppProvider: 撤销目标不是最近删除的那条: $id');
      return false;
    }

    try {
      debugPrint(
        'AppProvider: 🔙 开始撤销删除笔记 ID: ${_notesStore.lastDeletedNote!.id}',
      );
      final restoredId = _notesStore.lastDeletedNote!.id;
      _notesStore.pendingDeleteCommitTimer?.cancel();
      _notesStore.pendingDeleteCommitTimer = null;
      _notesStore.pendingDeleteExpiryTimers.remove(restoredId)?.cancel();
      _notesStore.deleteQueue.remove(restoredId);
      _notesStore.recentlyRestoredIds.add(restoredId);
      _notesStore.pendingDeleteIds.remove(restoredId);

      // 1. 先解除软删标记并校准总数：软删行不计入 viewActiveNotes，
      //    恢复后总数要跟着回来，否则「共 N 条」会少一条。
      await _databaseService
          .restoreDeletedNote(_notesStore.lastDeletedNote!.id);
      _localMutationRevision++;
      _setTotalNotesCount(await _databaseService.getNotesCount());

      // 2. 恢复到内存列表。搜索结果删除的笔记可能不在当前分页内，默认恢复到顶部。
      final restoreIndex = _notesStore.lastDeletedIndex! < 0
          ? 0
          : _notesStore.lastDeletedIndex!.clamp(0, _notesStore.notes.length);
      _notesStore.notes.insert(restoreIndex, _notesStore.lastDeletedNote!);
      notifyListeners(); // ⚡ UI立即刷新
      _refreshMediaFilterIfActive();
      _scheduleWidgetSnapshotUpdate(delay: Duration.zero);

      debugPrint('AppProvider: ⚡ UI已更新（笔记已恢复到列表）');

      // 3. 清理临时变量
      _notesStore.lastDeletedNote = null;
      _notesStore.lastDeletedIndex = null;

      return true;
    } on Object {
      return false;
    }
  }

  // ── 最近删除（回收站） ────────────────────────────────────────────────

  /// 「最近删除」列表，按删除时间倒序。
  Future<List<Note>> loadRecentlyDeletedNotes() async =>
      _databaseService.getDeletedNotes();

  /// 「最近删除」中的笔记数量。
  Future<int> countRecentlyDeletedNotes() async =>
      _databaseService.getDeletedNotesCount();

  /// 从「最近删除」恢复到笔记列表。
  Future<bool> restoreRecentlyDeletedNote(String id) async {
    return (await restoreRecentlyDeletedNotes(<String>[id])) > 0;
  }

  /// 批量从「最近删除」恢复多条笔记，只触发一次本地重加载。
  Future<int> restoreRecentlyDeletedNotes(Iterable<String> ids) async {
    final targetIds = ids.toSet();
    if (targetIds.isEmpty) {
      return 0;
    }
    var restored = 0;
    try {
      for (final id in targetIds) {
        await _databaseService.restoreDeletedNote(id);
        restored++;
        _notesStore.pendingDeleteExpiryTimers.remove(id)?.cancel();
        _notesStore.recentlyRestoredIds.add(id);
        _notesStore.pendingDeleteIds.remove(id);
        if (_notesStore.lastDeletedNote?.id == id) {
          _notesStore.pendingDeleteCommitTimer?.cancel();
          _notesStore.pendingDeleteCommitTimer = null;
          _notesStore.lastDeletedNote = null;
          _notesStore.lastDeletedIndex = null;
        }
      }
      if (restored > 0) {
        _localMutationRevision++;
        await loadNotesFromLocal(reset: true);
      }
      return restored;
    } on Object catch (e) {
      debugPrint('AppProvider: 批量恢复已删除笔记失败: $e');
      if (restored > 0) {
        _localMutationRevision++;
        await loadNotesFromLocal(reset: true);
      }
      return restored;
    }
  }

  /// 彻底删除「最近删除」里的一条笔记。
  Future<bool> purgeRecentlyDeletedNote(String id) async {
    return (await purgeRecentlyDeletedNotes(<String>[id])) > 0;
  }

  /// 批量彻底删除「最近删除」里的多条笔记。
  Future<int> purgeRecentlyDeletedNotes(Iterable<String> ids) async {
    final targetIds = ids.toSet();
    if (targetIds.isEmpty) {
      return 0;
    }
    final purgedIds = <String>[];
    try {
      for (final id in targetIds) {
        await _databaseService.purgeDeletedNote(id);
        purgedIds.add(id);
        unawaited(NoteEditHistoryService.instance.clearForNote(id));
      }
      if (purgedIds.isNotEmpty) {
        _localMutationRevision++;
        unawaited(RecordingCleanupService().purgeForNotes(purgedIds));
      }
      return purgedIds.length;
    } on Object catch (e) {
      debugPrint('AppProvider: 批量彻底删除笔记失败: $e');
      if (purgedIds.isNotEmpty) {
        _localMutationRevision++;
        unawaited(RecordingCleanupService().purgeForNotes(purgedIds));
      }
      return purgedIds.length;
    }
  }

  /// 清空「最近删除」，返回彻底删除的条数。
  Future<int> purgeAllRecentlyDeletedNotes() async {
    try {
      final ids = (await _databaseService.getDeletedNotes())
          .map((note) => note.id)
          .toList();
      final count = await _databaseService.purgeAllDeletedNotes();
      if (count > 0) {
        _localMutationRevision++;
      }
      for (final id in ids) {
        unawaited(NoteEditHistoryService.instance.clearForNote(id));
      }
      unawaited(RecordingCleanupService().purgeForNotes(ids));
      return count;
    } on Object catch (e) {
      debugPrint('AppProvider: 清空最近删除失败: $e');
      return 0;
    }
  }

  // ── Wave 3 桌面装配：同步冲突 / 远端回收站 ─────────────────────────────

  /// 确保 WebDAV 服务已初始化，供桌面同步冲突 / 远端回收站视图复用。
  Future<WebDavService?> ensureDesktopWebDavService() async {
    if (!_webDavStore.config.enabled || !_webDavStore.config.isValid) {
      return null;
    }
    try {
      if (_webDavStore.service == null) {
        await _initializeWebDavService();
      }
      return _webDavStore.service;
    } on Object catch (e) {
      debugPrint('AppProvider: 初始化桌面 WebDAV 服务失败: $e');
      return null;
    }
  }

  /// 读取本地同步状态文件里的冲突日志。
  Future<List<Map<String, dynamic>>> readDesktopSyncConflictLog() =>
      readSyncConflictLog();

  /// 将一条冲突记录从 `sync/state.json` 的 conflicts 列表中移除（标记已解决）。
  Future<bool> markDesktopSyncConflictResolved(
    Map<String, dynamic> record,
  ) async {
    if (_webDavTransferActive) {
      return false;
    }
    try {
      final appData = await getAppDataDirectory();
      final file = File(
        '${appData.path}${Platform.pathSeparator}sync'
        '${Platform.pathSeparator}state.json',
      );
      if (!await file.exists()) {
        return true;
      }
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is! Map<String, dynamic>) {
        return false;
      }
      final rawConflicts = decoded['conflicts'];
      if (rawConflicts is! List) {
        return true;
      }
      final targetNoteId = record['noteId']?.toString();
      final targetAt = record['at']?.toString();
      final targetCopyId = record['conflictCopyId']?.toString();
      var removed = false;
      final remaining = <dynamic>[];
      for (final raw in rawConflicts) {
        if (!removed && raw is Map) {
          final entry = Map<String, dynamic>.from(raw);
          final sameNote = entry['noteId']?.toString() == targetNoteId;
          final sameCopy = (entry['conflictCopyId']?.toString() ?? '') ==
              (targetCopyId ?? '');
          final sameAt =
              targetAt == null || entry['at']?.toString() == targetAt;
          if (sameNote && sameCopy && sameAt) {
            removed = true;
            continue;
          }
        }
        remaining.add(raw);
      }
      if (!removed) {
        return true;
      }
      decoded['conflicts'] = remaining;
      final tmpFile = File('${file.path}.tmp');
      try {
        await tmpFile.writeAsString(jsonEncode(decoded), flush: true);
        if (_webDavTransferActive) {
          if (await tmpFile.exists()) {
            await tmpFile.delete();
          }
          return false;
        }
        await tmpFile.rename(file.path);
      } on Object {
        if (await tmpFile.exists()) {
          await tmpFile.delete();
        }
        rethrow;
      }
      return true;
    } on Object catch (e) {
      debugPrint('AppProvider: 标记同步冲突已解决失败: $e');
      return false;
    }
  }

  /// 彻底移除冲突副本笔记（软删后立即清理，不留回收站）。
  Future<bool> discardSyncConflictCopy(String copyId) async {
    if (copyId.isEmpty) {
      return true;
    }
    try {
      final exists =
          getNoteById(copyId) ?? await _databaseService.getNoteById(copyId);
      if (exists == null) {
        return true;
      }
      await deleteNote(copyId);
      await purgeRecentlyDeletedNote(copyId);
      notifyListeners();
      return true;
    } on Object catch (e) {
      debugPrint('AppProvider: 清理冲突副本失败: $e');
      return false;
    }
  }

  /// 把远端回收站归档恢复为本地正常笔记（同 ID 存在则覆盖，软删行先复活）。
  Future<bool> restoreRemoteArchiveNote(Note note) async {
    try {
      _notesStore.pendingDeleteExpiryTimers.remove(note.id)?.cancel();
      _notesStore.recentlyRestoredIds.add(note.id);
      _notesStore.pendingDeleteIds.remove(note.id);
      await _databaseService.restoreDeletedNote(note.id);
      final existing = await _databaseService.getNoteById(note.id);
      if (existing != null) {
        await _databaseService.updateNote(note);
      } else {
        await _databaseService.saveNote(note);
      }
      _localMutationRevision++;
      await loadNotesFromLocal(reset: true);
      notifyListeners();
      return true;
    } on Object catch (e) {
      debugPrint('AppProvider: 恢复远端归档笔记失败: $e');
      return false;
    }
  }

  // 仅从本地数据库删除笔记
  Future<bool> deleteNoteLocal(String id) async {
    debugPrint('AppProvider: 从本地数据库删除笔记 ID: $id');
    try {
      // 删除本地数据库中的笔记（软删，可从最近删除恢复）
      _notesStore.pendingDeleteIds.remove(id);
      await _databaseService.softDeleteNote(id);

      // 从内存中的列表删除
      _notesStore.notes.removeWhere((note) => note.id == id);

      // 🔧 新增：立即清理所有相关的引用关系
      await _cleanupReferencesForDeletedNote(id);

      notifyListeners();
      _scheduleWidgetSnapshotUpdate(delay: Duration.zero);

      return true;
    } on Object catch (e) {
      debugPrint('AppProvider: 从本地删除笔记失败: $e');
      throw Exception('删除本地笔记失败: $e');
    }
  }

  /// 🔧 新增：清理被删除笔记的所有相关引用关系（覆盖全库，不限于首页第 0 页缓存）
  Future<void> _cleanupReferencesForDeletedNote(String deletedNoteId) async {
    try {
      final referencingNotes =
          await _databaseService.getNotesReferencingNoteId(deletedNoteId);
      if (referencingNotes.isEmpty) {
        return;
      }

      final loadedIndexById = <String, int>{
        for (var i = 0; i < _notesStore.notes.length; i++)
          _notesStore.notes[i].id: i,
      };
      var hasChanges = false;

      for (final note in referencingNotes) {
        final originalRelationsCount = note.relations.length;
        if (originalRelationsCount == 0) {
          continue;
        }
        final cleanedRelations = note.relations.where((relation) {
          final memoId = relation['memoId']?.toString();
          final relatedMemoId = relation['relatedMemoId']?.toString();
          return memoId != deletedNoteId && relatedMemoId != deletedNoteId;
        }).toList();

        if (cleanedRelations.length != originalRelationsCount) {
          final updatedNote = note.copyWith(relations: cleanedRelations);
          await _databaseService.updateNote(updatedNote);
          final loadedIdx = loadedIndexById[note.id];
          if (loadedIdx != null && loadedIdx < _notesStore.notes.length) {
            _notesStore.notes[loadedIdx] =
                _notesStore.notes[loadedIdx].copyWith(
              relations: cleanedRelations,
            );
          }
          hasChanges = true;

          if (kDebugMode) {
            debugPrint(
              'AppProvider: 清理 ${originalRelationsCount - cleanedRelations.length} 条失效引用',
            );
          }
        }
      }

      if (hasChanges) {
        notifyListeners();
      }
    } on Object catch (_) {
      // Invalid relation cleanup is non-critical maintenance.
    }
  }

  // 刷新未读通知数量
  @override
  Future<void> refreshUnreadAnnouncementsCount() async {
    try {
      // 🔄 使用新的状态管理机制更新通知数量
      await _updateUnreadCount();
      notifyUiStateChanged();
    } on Object catch (e) {
      debugPrint('刷新未读通知数量异常: $e');
    }
  }

  // 🆕 新增：统一的未读数量更新方法（提醒通知）
  Future<void> _updateUnreadCount() async {
    try {
      // 🔥 计算提醒通知未读数量
      var reminderUnreadCount = 0;
      try {
        reminderUnreadCount =
            await _reminderStore.reminderService.getUnreadCount();
      } on Object catch (e) {
        if (kDebugMode) {
          debugPrint('AppProvider: 获取提醒通知未读数量失败: $e');
        }
      }

      _reminderStore.unreadAnnouncementsCount = reminderUnreadCount;
    } on Object catch (e) {
      if (kDebugMode) {
        debugPrint('AppProvider: 更新未读数量失败: $e');
      }
      _reminderStore.unreadAnnouncementsCount = 0;
    }
  }

  // 🗑️ 已移除旧的通知ID管理方法，使用新的列表式状态管理

  // 🗑️ 云验证（公告/应用配置）已整体移除：接口返回值没有任何 UI 消费，
  // 见 CHANGELOG 与 docs/BUSINESS_OVERVIEW.md。

  // 在销毁时清理
  @override
  void dispose() {
    _mounted = false;
    _notesStore.pendingDeleteCommitTimer?.cancel();
    _notesStore.pendingDeleteCommitTimer = null;
    for (final timer in _notesStore.pendingDeleteExpiryTimers.values) {
      timer.cancel();
    }
    _notesStore.pendingDeleteExpiryTimers.clear();
    // ✅ dispose 时重置启动备份标志并释放 WebDAV 服务资源
    _disposeWebDavService(resetStartupFlag: true);
    _cancelWebDavRateLimitResume();
    super.dispose();
  }

  // 处理笔记中的引用关系
  Future<void> _processNoteReferences(Note note) async {
    // 绝大多数笔记正文里根本没有 `[[引用]]`，而
    // `UnifiedReferenceManager.updateReferencesFromContent` 一进来就
    // `getNotes()` 全表加载（每条还要反序列化 resourceList / relations），
    // 保存一条纯文字笔记也要把整库过一遍。批量导入那边早就用
    // `content.contains('[[')` 短路了，单条保存这条路径一直漏着。
    //
    // 不能只判 content：把已有的 `[[x]]` 删掉时正文虽然不再包含 `[[`，
    // 但仍需要跑一次把旧关系清掉，所以还要看这条笔记身上有没有存着的引用。
    final hasInlineReference = note.content.contains('[[');
    final hasStoredReference = note.relations.any(
      (relation) => relation['type'] == 'REFERENCE',
    );
    if (!hasInlineReference && !hasStoredReference) {
      return;
    }

    try {
      // 🚀 使用统一引用管理器（静默处理）

      // 使用统一引用管理器的智能更新功能
      await UnifiedReferenceManager()
          .updateReferencesFromContent(note.id, note.content);
    } on Object catch (_) {
      // Reference parsing should not block note persistence.
    }
  }

  // 🔧 数据恢复：重新构建所有引用关系
  //
  // 具体重建在 `UnifiedReferenceManager.rebuildAllFromDatabase()` 里按库跑完
  // （以前这里遍历 `_notesStore.notes`，也就是首页分页缓存，只有已加载的
  // 那几十条会被重建）。重建只改 `relations` 字段，重查首屏即可：
  // 不再调 `loadNotesFromLocal()` —— 那个会把 `hasMoreData` 置回 true 却把
  // `currentPage` 留在 0，滑到底会按第 1 页重复追加已加载的笔记。
  Future<void> rebuildAllReferences() async {
    try {
      final notesWithReferences =
          await UnifiedReferenceManager().rebuildAllFromDatabase();
      await loadInitialNotes();

      if (kDebugMode) {
        debugPrint(
          'AppProvider: 重建引用完成，$notesWithReferences 条笔记带引用，'
          '当前已加载 ${_notesStore.notes.length}/$_notesStore.totalNotesCount 条',
        );
      }
    } on Object catch (_) {
      // Rebuilding references is maintenance and should not interrupt the app.
    }
  }

  // ==================== 提醒管理功能 ====================

  /// 为笔记设置提醒时间
  Future<bool> setNoteReminder(String noteId, DateTime reminderTime) async {
    // 搜索和详情可以打开不在首页分页窗口中的笔记。
    final note =
        getNoteById(noteId) ?? await _databaseService.getNoteById(noteId);
    if (note == null) {
      throw Exception('笔记不存在');
    }

    final notificationId = noteId.hashCode;
    final notifications = _reminderStore.appNotificationService;
    final scheduled = await notifications.scheduleNoteReminder(
      noteId: notificationId,
      noteIdString: noteId,
      title: '📝 笔记提醒',
      body: note.content.length > 50
          ? '${note.content.substring(0, 50)}...'
          : note.content,
      reminderTime: reminderTime,
    );
    if (!scheduled) {
      return false;
    }

    final saved =
        await _databaseService.setNoteReminderTime(noteId, reminderTime);
    if (!saved) {
      await notifications.cancelNoteReminder(notificationId);
      return false;
    }
    _localMutationRevision++;
    final noteIndex = _notesStore.notes.indexWhere((note) => note.id == noteId);
    if (noteIndex != -1) {
      _notesStore.notes[noteIndex] =
          _notesStore.notes[noteIndex].copyWith(reminderTime: reminderTime);
    }
    notifyListeners();
    return true;
  }

  /// 🔥 清理过期的提醒通知（保留最近30天的记录）
  Future<void> _cleanupOldReminderNotifications() async {
    try {
      final allReminders =
          await _reminderStore.reminderService.getAllReminderNotifications();
      final cutoffDate = DateTime.now().subtract(const Duration(days: 30));

      var deletedCount = 0;
      for (final reminder in allReminders) {
        // 删除30天前的已读记录
        if (reminder.isRead && reminder.triggeredAt.isBefore(cutoffDate)) {
          await _reminderStore.reminderService
              .deleteReminderNotification(reminder.id);
          deletedCount++;
        }
      }

      if (kDebugMode && deletedCount > 0) {}
    } on Object catch (_) {
      // Old reminder cleanup is opportunistic.
    }
  }

  /// 把一次已触发的提醒写进提醒记录（通知响的那一刻就写，不等用户点）。
  ///
  /// [notificationId] 传同一个值就代表「同一次触发」：重复投递只会命中同一条
  /// 记录（且用 ignore 保留它的已读状态），不会堆出重复记录。不传则每次新建，
  /// 保持老调用点的行为。
  ///
  /// 返回是否真的写进了库。调用方（`ReminderSaveEntrypoints` 的落库回调）要靠
  /// 这个结果决定要不要释放触发令牌：写库失败却回报成功，那条事件就再也投不
  /// 进来了。
  Future<bool> saveReminderNotificationToDatabase({
    required String noteIdString,
    required String title,
    required String body,
    required DateTime triggerTime,
    String? notificationId,
  }) async {
    try {
      final reminderNotification = ReminderNotification(
        id: notificationId ?? const Uuid().v4(),
        noteId: noteIdString,
        noteTitle: title,
        noteContent: body,
        reminderTime: triggerTime,
        triggeredAt: DateTime.now(),
      );

      await _reminderStore.reminderService.saveReminderNotification(
        reminderNotification,
        // 同一次触发的重投不能把已经点过、读过的记录覆盖回未读。
        keepExisting: notificationId != null,
      );
    } on Object catch (_) {
      // 写库失败要如实回报：吞掉异常会让调用方以为已交付，同一次触发再也
      // 投不进来。
      return false;
    }

    // 记录已经落库，后面只是界面同步；它失败不该把这次交付判成没写成功。
    try {
      await _updateUnreadCount();
      notifyListeners();
    } on Object catch (_) {
      // 未读数刷新失败不影响这条记录已经在库里的事实。
    }
    return true;
  }

  /// 取消笔记提醒
  ///
  /// 通知点击可能落在首页分页窗口之外的笔记上：那种笔记不在 `notes` 里，
  /// 但库里还在。以前只查内存列表，查不到就抛「笔记不存在」，提醒时间留在
  /// 库里、闹钟也没取消。现在内存里没有就按 ID 回库读一次。
  ///
  /// 落库只写 `reminder_time` 一列（[DatabaseService.clearNoteReminderTime]）：
  /// 内存里那份可能是旧版（首页缓存没跟上库里的最新正文），整行覆盖写会把
  /// 库里的新正文、新 `updatedAt` 顶回旧值。内存里已加载的那份仍就地同步
  /// 提醒状态，界面上的提醒标记才会立刻消失。
  ///
  /// 清库这一步**不看内存里的提醒时间**：内存那份可能是旧快照，`reminderTime`
  /// 已经显示为空，而库里这条的提醒其实还在（另一台设备设过、或这次会话还没
  /// 刷新到）。所以每次都按 ID 让数据库自己判断要不要写。
  @override
  Future<void> cancelNoteReminder(String noteId) async {
    final noteIndex = _notesStore.notes.indexWhere((note) => note.id == noteId);

    // 内存里有就用内存那份，没有就回库读——库是这份笔记是否存在的判据。
    final note = noteIndex != -1
        ? _notesStore.notes[noteIndex]
        : await _databaseService.getNoteById(noteId);
    if (note == null) {
      throw Exception('笔记不存在');
    }

    // 内存里那份的提醒标记要立刻消失（界面依赖这个通知刷新）。
    final clearedInMemory = note.reminderTime != null;
    if (clearedInMemory && noteIndex != -1) {
      _notesStore.notes[noteIndex] = note.copyWith(clearReminderTime: true);
    }

    // 库里有没有提醒由 SQL 自己判断：没有提醒的行不进匹配集，不写、不推进
    // 修订号，重复取消就是彻底的空操作。
    final clearedInDatabase = await _databaseService.clearNoteReminderTime(
      noteId,
    );
    if (clearedInDatabase) {
      _localMutationRevision++;
    }

    if (clearedInMemory || clearedInDatabase) {
      notifyListeners();
    }

    // 取消通知（使用hashCode将String ID转为int）。这里不受上面两个条件影响：
    // 它是幂等的，能兜住「库里没提醒、原生闹钟还在」的历史脏数据。
    await _reminderStore.appNotificationService.cancelNoteReminder(
      noteId.hashCode,
    );
  }

  /// 获取笔记的提醒时间（不自动清理，只返回数据）
  /// 参考大厂应用：UI查询不应触发业务逻辑，过期清理应由定时任务处理
  DateTime? getNoteReminderTime(String noteId) {
    try {
      final note = _notesStore.notes.firstWhere((note) => note.id == noteId);
      return note.reminderTime;
    } on Object {
      return null;
    }
  }

  /// 清理所有过期的提醒（应用启动时调用，直接查询全库带提醒笔记）
  /// 参考大厂应用：只清理已经过期超过1分钟的提醒，避免误删刚设置的提醒
  Future<void> clearExpiredReminders() async {
    try {
      final now = DateTime.now();
      // 给1分钟的宽限期，避免时区、时间同步等问题导致的误删
      final threshold = now.subtract(const Duration(minutes: 1));
      var clearedCount = 0;

      final reminderNotes = await _databaseService.getNotesWithReminders();
      for (final note in reminderNotes) {
        // 只清理已经过期超过1分钟的提醒
        if (note.reminderTime != null &&
            note.reminderTime!.isBefore(threshold)) {
          await cancelNoteReminder(note.id);
          clearedCount++;
        }
      }

      if (clearedCount > 0) {
        notifyListeners();
      }
    } on Object catch (e) {
      if (kDebugMode) {
        debugPrint('AppProvider: 清理过期提醒失败: $e');
      }
    }
  }
  // ========================================
  // 🚀 WebDAV 同步功能
  // ========================================

  /// 加载 WebDAV 配置
  Future<void> loadWebDavConfig() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final configJson = prefs.getString('webdav_config');

      if (configJson != null && configJson.isNotEmpty) {
        final storedConfig = WebDavConfig.fromJson(jsonDecode(configJson));
        final securePassword = await _preferencesService.getWebDavPassword();
        final legacyPassword = storedConfig.password;
        final resolvedPassword = securePassword?.isNotEmpty ?? false
            ? securePassword!
            : legacyPassword;

        if (legacyPassword.isNotEmpty) {
          await _preferencesService.saveWebDavPassword(resolvedPassword);
          await prefs.setString(
            'webdav_config',
            jsonEncode(storedConfig.copyWith(password: '').toJson()),
          );
        }

        _webDavStore.config = storedConfig.copyWith(password: resolvedPassword);

        if (_webDavStore.config.enabled && _webDavStore.config.isValid) {
          // 冷启动不做远端 PROPFIND/MKCOL 探活，避免离线或弱网时阻塞首屏加载；
          // 真正触发同步或备份时再懒初始化 WebDavService / WebDavSyncEngine。
          _startWebDavAutoBackup();
        }
      }
    } on Object catch (_) {
      // WebDAV config is optional; keep the app usable if stored config is bad.
    }
  }

  /// 更新 WebDAV 配置
  Future<void> updateWebDavConfig(
    WebDavConfig config, {
    bool skipInitialize = false,
  }) async {
    try {
      final oldConfig = _webDavStore.config;
      _webDavStore.config = config;

      // 保存到本地
      final prefs = await SharedPreferences.getInstance();
      if (config.password.isNotEmpty) {
        await _preferencesService.saveWebDavPassword(config.password);
      } else {
        await _preferencesService.deleteWebDavPassword();
      }
      await prefs.setString(
        'webdav_config',
        jsonEncode(config.copyWith(password: '').toJson()),
      );

      // 🔧 改进：保存配置时不立即连接服务器，避免网络问题导致保存失败
      // 只在明确需要时才初始化（如执行备份/恢复操作）
      if (!skipInitialize && !config.syncV2Enabled) {
        // 重新初始化服务（可能抛出网络异常）
        if (config.enabled && config.isValid) {
          await _initializeWebDavService();
        } else {
          _disposeWebDavService();
        }
      } else {
        final connectionChanged = oldConfig.serverUrl != config.serverUrl ||
            oldConfig.username != config.username ||
            oldConfig.password != config.password ||
            oldConfig.syncPath != config.syncPath ||
            oldConfig.enabled != config.enabled ||
            oldConfig.syncV2Enabled != config.syncV2Enabled ||
            oldConfig.backupImages != config.backupImages;

        if (connectionChanged) {
          _disposeWebDavService();
        }

        if (config.enabled && config.autoSync) {
          _startWebDavAutoBackup();
        } else {
          _stopWebDavAutoBackup();
        }
      }

      if (!config.enabled || !config.isValid) {
        _cancelWebDavRateLimitResume();
      }

      notifyUiStateChanged();
    } on Object {
      rethrow;
    }
  }

  /// 仅更新上次 WebDAV 同步时间戳，避免重写安全存储密码或重启定时任务。
  Future<void> _recordWebDavLastSyncTime(
    DateTime syncedAt, {
    WebDavConfig? baseConfig,
  }) async {
    final updated = (baseConfig ?? _webDavStore.config).copyWith(
      lastSyncTime: syncedAt,
    );
    _webDavStore.config = updated;
    notifyUiStateChanged();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        'webdav_config',
        jsonEncode(updated.copyWith(password: '').toJson()),
      );
    } on Object catch (e) {
      debugPrint('保存 WebDAV 最后同步时间失败: $e');
    }
  }

  /// 只保存 WebDAV 开关与备份策略，不触碰服务器地址和凭据。
  ///
  /// 设置页的开关需要即时生效：用户切完开关常常直接返回，如果一定要等
  /// 右下角「保存」，重启后这里就会回到旧值（表现为开关被重置）。
  Future<void> updateWebDavBackupPolicy({
    required bool autoSync,
    required int autoSyncInterval,
    bool? enabled,
    bool? syncV2Enabled,
    bool? backupImages,
    bool? backupRecordings,
  }) async {
    // 配置还没从磁盘加载出来时不要落盘，否则会把空配置写回去。
    if (_webDavStore.config.serverUrl.isEmpty) {
      return;
    }

    final previous = _webDavStore.config;
    final updated = previous.copyWith(
      enabled: enabled,
      syncV2Enabled: syncV2Enabled,
      backupImages: backupImages,
      backupRecordings: backupRecordings,
      autoSync: autoSync,
      autoSyncInterval: autoSyncInterval,
    );
    _webDavStore.config = updated;

    final servicePolicyChanged = previous.enabled != updated.enabled ||
        previous.syncV2Enabled != updated.syncV2Enabled ||
        previous.backupImages != updated.backupImages ||
        previous.backupRecordings != updated.backupRecordings;
    if (servicePolicyChanged) {
      _disposeWebDavService();
    }

    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      'webdav_config',
      jsonEncode(updated.copyWith(password: '').toJson()),
    );

    if (updated.enabled && updated.autoSync) {
      _startWebDavAutoBackup();
    } else {
      _stopWebDavAutoBackup();
    }

    notifyUiStateChanged();
  }

  /// 初始化 WebDAV 服务
  ///
  /// [createLegacyEngine] 为 false 时仅初始化 [WebDavService]（供文件级双向同步使用，
  /// 避免额外构造并初始化单向备份专用的旧版 [WebDavSyncEngine]）。
  Future<void> _initializeWebDavService({
    bool createLegacyEngine = true,
  }) async {
    try {
      // 🔧 释放旧服务（但不重置启动备份标志）
      // 避免频繁初始化导致重复备份
      _disposeWebDavService();

      // 创建新服务
      _webDavStore.service = WebDavService();
      await _webDavStore.service!.initialize(_webDavStore.config);

      if (createLegacyEngine) {
        // 创建同步引擎
        _webDavStore.syncEngine = WebDavSyncEngine(
          _webDavStore.service!,
          _databaseService,
        );
        await _webDavStore.syncEngine!.initialize();
      }

      // 🚀 如果启用了定时备份，启动定时备份
      if (_webDavStore.config.autoSync) {
        _startWebDavAutoBackup();
      }
    } on Object {
      rethrow;
    }
  }

  /// 测试 WebDAV 连接
  Future<bool> testWebDavConnection(WebDavConfig config) async {
    try {
      final testService = WebDavService();
      await testService.initialize(config);
      final result = await testService.testConnection();
      testService.dispose();

      return result;
    } on Object {
      return false;
    }
  }

  // 恢复使用临时客户端，不能再只靠同一个同步引擎的状态避免并发。
  bool _webDavTransferActive = false;

  /// HTTP 503/429 限流后的后台静默续传冷却时长。
  static const Duration webDavRateLimitCooldown = Duration(minutes: 25);

  /// 预计下次限流自动静默续传的时间（null 表示当前无待续传计划）。
  DateTime? get webDavRateLimitResumeAt => _webDavStore.rateLimitResumeAt;

  void _scheduleWebDavRateLimitResume({Duration? delay}) {
    _webDavStore.rateLimitResumeTimer?.cancel();
    final effectiveDelay = delay ?? webDavRateLimitCooldown;
    _webDavStore.rateLimitResumeAt = DateTime.now().add(effectiveDelay);
    notifyUiStateChanged();
    _webDavStore.rateLimitResumeTimer = Timer(effectiveDelay, () {
      _webDavStore.rateLimitResumeTimer = null;
      _webDavStore.rateLimitResumeAt = null;
      notifyUiStateChanged();
      if (_mounted &&
          _webDavStore.config.enabled &&
          _webDavStore.config.isValid &&
          !_webDavTransferActive) {
        unawaited(syncWithWebDav());
      }
    });
  }

  void _cancelWebDavRateLimitResume() {
    _webDavStore.rateLimitResumeTimer?.cancel();
    _webDavStore.rateLimitResumeTimer = null;
    if (_webDavStore.rateLimitResumeAt != null) {
      _webDavStore.rateLimitResumeAt = null;
      if (_mounted) {
        notifyUiStateChanged();
      }
    }
  }

  bool _hasSameWebDavConfigFields(WebDavConfig a, WebDavConfig b) =>
      a.serverUrl == b.serverUrl &&
      a.username == b.username &&
      a.password == b.password &&
      a.syncPath == b.syncPath &&
      a.enabled == b.enabled &&
      a.syncV2Enabled == b.syncV2Enabled &&
      a.autoSync == b.autoSync &&
      a.backupImages == b.backupImages &&
      a.backupRecordings == b.backupRecordings &&
      a.autoSyncInterval == b.autoSyncInterval;

  void _beginWebDavTransfer() {
    if (_webDavTransferActive) {
      throw StateError('WebDAV 正在传输，请稍后再试');
    }
    _webDavTransferActive = true;
  }

  /// 执行 WebDAV 双向同步。默认保持 Windows 原有文件级同步
  /// （[WebDavFolderSyncEngine]），当 `syncV2Enabled == true` 时走 opt-in 的
  /// [WebDavV2Client]（与 Android 一致）。
  Future<SyncStats?> syncWithWebDav({
    WebDavConfig? candidate,
    Future<bool> Function()? confirmV2Setup,
    void Function(WebDavSyncProgress progress)? onProgress,
  }) async {
    final config = candidate ?? _webDavStore.config;
    if (!config.enabled || !config.isValid) {
      return null;
    }

    _beginWebDavTransfer();
    try {
      if (candidate != null &&
          !_hasSameWebDavConfigFields(_webDavStore.config, config)) {
        await updateWebDavConfig(config, skipInitialize: true);
      }
      final activeConfig = _webDavStore.config;
      SyncStats stats;
      if (config.syncV2Enabled) {
        final client = WebDavV2Client(_databaseService, config);
        try {
          stats = await client.sync();
        } on WebDavV2SetupRequired {
          if (confirmV2Setup == null) {
            rethrow;
          }
          if (!await confirmV2Setup() ||
              !identical(_webDavStore.config, activeConfig)) {
            return null;
          }
          stats = await client.sync(allowSetup: true);
        }
      } else {
        if (_webDavStore.service == null) {
          await _initializeWebDavService(createLegacyEngine: false);
        }
        final engine = WebDavFolderSyncEngine(
          _webDavStore.service!,
          _databaseService,
        );
        stats = await engine.sync(onProgress: onProgress);
      }

      final hasProgress =
          stats.uploaded > 0 || stats.downloaded > 0 || stats.deleted > 0;
      await _persistWebDavResult(
        WebDavTransferResult(
          isBackup: true,
          operation: 'sync',
          success: stats.errors == 0 || hasProgress || stats.rateLimited,
          rateLimited: stats.rateLimited,
          finishedAt: DateTime.now(),
          notes: stats.uploaded,
          downloaded: stats.downloaded,
          deleted: stats.deleted,
          conflicts: stats.conflicts,
          resources: stats.resourceUploaded,
          resourcesSkipped: stats.resourceSkipped,
          resourcesUnavailable: stats.resourcesUnavailable,
          errors: stats.errors,
          errorSamples: stats.errorSamples,
          message: stats.errors > 0 && stats.errorSamples.isNotEmpty
              ? stats.errorSamples.first
              : '',
        ),
      );

      // 仅在真正有本地/远端变更时重读已浏览窗口，零变更同步跳过数据库重载与整页重建。
      if (stats.uploaded > 0 ||
          stats.downloaded > 0 ||
          stats.deleted > 0 ||
          stats.conflicts > 0) {
        await refreshLoadedNotesWindow();
      }

      // 单条失败或限流暂停时保留上次完整成功时间，仍将统计交给界面展示。
      if (stats.rateLimited) {
        _scheduleWebDavRateLimitResume();
        return stats;
      }
      if (stats.errors > 0) {
        return stats;
      }
      _cancelWebDavRateLimitResume();

      // 仅更新最后同步时间（不重写安全存储密码，也不重启自动备份定时器）。
      await _recordWebDavLastSyncTime(DateTime.now());

      return stats;
    } on Object catch (e) {
      await _persistWebDavResult(
        WebDavTransferResult(
          isBackup: true,
          operation: 'sync',
          success: false,
          finishedAt: DateTime.now(),
          errors: 1,
          errorSamples: <String>[e.toString()],
          message: e.toString(),
        ),
      );
      rethrow;
    } finally {
      _webDavTransferActive = false;
    }
  }

  static const String _webDavResultKey = 'webdav_last_transfer_result';

  /// 记录并持久化最近一次 WebDAV 备份/恢复结果。
  ///
  /// 之前只在 SnackBar 里闪一下，用户看不清「图片到底传了多少」；改成本地
  /// 留存后，设置页可以常驻展示上次结果。
  Future<void> _persistWebDavResult(WebDavTransferResult result) async {
    _webDavStore.lastResult = result;
    notifyUiStateChanged();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_webDavResultKey, jsonEncode(result.toJson()));
    } on Object catch (e) {
      debugPrint('保存 WebDAV 结果失败: $e');
    }
  }

  /// 读取上次备份/恢复结果（设置页打开时调用）。
  Future<void> loadLastWebDavResult() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_webDavResultKey);
      if (raw == null || raw.isEmpty) {
        return;
      }
      final decoded = jsonDecode(raw);
      if (decoded is! Map) {
        return;
      }
      _webDavStore.lastResult = WebDavTransferResult.fromJson(
        Map<String, dynamic>.from(decoded),
      );
      notifyUiStateChanged();
    } on Object catch (e) {
      debugPrint('读取 WebDAV 结果失败: $e');
    }
  }

  /// 执行 WebDAV 完整备份（单向上传）
  ///
  /// [onProgress] 进度回调：(progress, message) => void
  Future<SyncStats?> backupWithWebDav({
    void Function(double progress, String message)? onProgress,
  }) async {
    if (!_webDavStore.config.enabled || !_webDavStore.config.isValid) {
      return null;
    }

    _beginWebDavTransfer();
    try {
      if (_webDavStore.syncEngine == null) {
        await _initializeWebDavService();
      }
      final stats = await _webDavStore.syncEngine!.backup(
        onProgress: onProgress,
      );

      // 仅更新最后备份时间（不重写安全存储密码，也不重启定时器）
      await _recordWebDavLastSyncTime(DateTime.now());

      await _persistWebDavResult(
        WebDavTransferResult(
          isBackup: true,
          success: true,
          finishedAt: DateTime.now(),
          notes: stats.uploaded,
          resources: stats.resourceUploaded,
          resourcesSkipped: stats.resourceSkipped,
          resourcesUnavailable: stats.resourcesUnavailable,
          errors: stats.errors,
          errorSamples: stats.errorSamples,
          videos: stats.videoUploaded,
        ),
      );

      return stats;
    } on Object catch (e) {
      await _persistWebDavResult(
        WebDavTransferResult(
          isBackup: true,
          success: false,
          finishedAt: DateTime.now(),
          message: e.toString(),
        ),
      );
      rethrow;
    } finally {
      _webDavTransferActive = false;
    }
  }

  /// 从 WebDAV 恢复数据（单向下载）
  ///
  /// [onProgress] 进度回调：(progress, message) => void
  /// [includeVideos] 是否一并恢复视频附件（体积大，默认恢复）。
  Future<SyncStats?> restoreFromWebDav({
    void Function(double progress, String message)? onProgress,
    bool includeVideos = true,
    WebDavConfig? candidate,
  }) async {
    final config = candidate ?? _webDavStore.config;
    if (!config.enabled ||
        !config.isValid ||
        !config.usesSecureTransport ||
        !config.syncPath.startsWith('/')) {
      return null;
    }

    final temporary = WebDavService();
    _beginWebDavTransfer();
    try {
      await temporary.initialize(config);
      // 只读远端已有备份，避免初始化同步目录时写入错误的服务器。
      final engine = WebDavSyncEngine(temporary, _databaseService);
      final stats = await engine.restore(
        onProgress: onProgress,
        includeVideos: includeVideos,
      );

      // 恢复完成后重读已浏览的窗口（不是整库，也不重置分页边界）
      await refreshLoadedNotesWindow();

      if (stats.errors == 0) {
        if (candidate != null &&
            !_hasSameWebDavConfigFields(_webDavStore.config, config)) {
          await updateWebDavConfig(
            config.copyWith(lastSyncTime: DateTime.now()),
            skipInitialize: true,
          );
        } else {
          await _recordWebDavLastSyncTime(DateTime.now(), baseConfig: config);
        }
      }

      await _persistWebDavResult(
        WebDavTransferResult(
          isBackup: false,
          success: true,
          finishedAt: DateTime.now(),
          notes: stats.downloaded,
          resources: stats.resourceRestored,
          errors: stats.errors,
          videos: stats.videoRestored,
          videosDeferred: stats.videoDeferred,
        ),
      );

      return stats;
    } on Object catch (e) {
      await _persistWebDavResult(
        WebDavTransferResult(
          isBackup: false,
          success: false,
          finishedAt: DateTime.now(),
          message: e.toString(),
        ),
      );
      rethrow;
    } finally {
      _webDavTransferActive = false;
      temporary.dispose();
    }
  }

  /// 释放 WebDAV 服务
  void _disposeWebDavService({bool resetStartupFlag = false}) {
    // 🔧 符合用户体验：默认不重置启动备份标志
    // "启动备份"应该只在应用真正启动时触发一次，而不是每次重新初始化服务时都触发
    // 避免热重载、页面切换、配置修改时重复备份
    _stopWebDavAutoBackup(resetStartupFlag: resetStartupFlag);
    _webDavStore.service?.dispose();
    _webDavStore.service = null;
    _webDavStore.syncEngine = null;
  }

  /// 启动 WebDAV 自动备份（参考坚果云、Dropbox等主流软件逻辑）
  void _startWebDavAutoBackup() {
    // 🔧 先停止旧的定时器（不重置启动备份标志）
    // 这样在配置修改、热重载等场景下不会重复触发"启动备份"
    _stopWebDavAutoBackup();

    // 桌面端由 DesktopShell 的 WebDavAutoSyncScheduler 接管自动同步：
    // 本地改动 6s 防抖 + 前台 2 分钟宽限 + 手动/退避统一调度，避免双定时器。
    if (PlatformCapabilities.isDesktop) {
      return;
    }

    if (!_webDavStore.config.autoSync || !_webDavStore.config.enabled) {
      return;
    }

    final interval = _webDavStore.config.autoSyncInterval;

    if (interval == 0) {
      // 📱 "启动备份"模式：只在应用真正启动时执行一次
      // ✅ 符合用户预期：启动应用 = 备份一次
      // ❌ 不符合预期：热重载、配置修改、页面切换 = 不应该再次备份
      if (!_webDavStore.hasPerformedStartupBackup && !_webDavTransferActive) {
        if (kDebugMode) {
          debugPrint('AppProvider: WebDAV 启动备份 - 应用首次启动，立即执行');
        }
        _performWebDavBackup();
        _webDavStore.hasPerformedStartupBackup = true;
      } else {
        if (kDebugMode) {
          debugPrint('AppProvider: WebDAV 启动备份 - 本次会话已执行过或正在传输，跳过');
        }
      }
    } else {
      // 🚀 大厂标准：定时备份 - 智能判断上次备份时间
      final duration = Duration(minutes: interval);
      final lastBackup = _webDavStore.config.lastSyncTime;
      final now = DateTime.now();

      if (kDebugMode) {
        debugPrint('AppProvider: WebDAV 启动定时备份 - 间隔 $interval 分钟');
      }

      // ✅ 智能判断：只有距离上次备份超过间隔且当前无传输在进行时才立即执行
      if (!_webDavTransferActive && lastBackup == null) {
        // 首次启用，立即执行一次
        if (kDebugMode) {
          debugPrint('AppProvider: WebDAV 首次启用定时备份 - 立即执行');
        }
        _performWebDavBackup();
      } else if (!_webDavTransferActive && lastBackup != null) {
        final elapsed = now.difference(lastBackup);
        if (elapsed >= duration) {
          // 距离上次备份已超过间隔，立即执行
          if (kDebugMode) {
            debugPrint(
              'AppProvider: WebDAV 距上次备份已 ${elapsed.inMinutes} 分钟 - 立即执行',
            );
          }
          _performWebDavBackup();
        } else {
          // 距离上次备份未超过间隔，跳过立即执行
          final remaining = duration - elapsed;
          if (kDebugMode) {
            debugPrint(
              'AppProvider: WebDAV 距上次备份仅 ${elapsed.inMinutes} 分钟 - 跳过立即执行，${remaining.inMinutes} 分钟后执行',
            );
          }
        }
      }

      // 启动定时器
      _webDavStore.backupTimer = Timer.periodic(duration, (_) {
        _performWebDavBackup();
      });
    }
  }

  /// 停止 WebDAV 自动备份
  void _stopWebDavAutoBackup({bool resetStartupFlag = false}) {
    _webDavStore.backupTimer?.cancel();
    _webDavStore.backupTimer = null;

    // ✅ 只有在明确需要重置时才重置启动备份标志
    // 避免每次启动定时器都触发一次备份
    if (resetStartupFlag) {
      _webDavStore.hasPerformedStartupBackup = false;
    }

    if (kDebugMode) {
      debugPrint('AppProvider: WebDAV 自动备份已停止');
    }
  }

  /// 执行 WebDAV 备份（内部方法，静默执行）
  Future<void> _performWebDavBackup() async {
    try {
      if (!_webDavStore.config.enabled || !_webDavStore.config.isValid) {
        return;
      }

      if (kDebugMode) {
        debugPrint('AppProvider: 开始执行 WebDAV 自动同步');
      }

      // 自动定时任务在桌面端与 Android 统一走双向同步；手动「立即备份」仍保持 backupWithWebDav()。
      try {
        final stats = await syncWithWebDav();
        if (kDebugMode) {
          debugPrint(
            'AppProvider: WebDAV 自动同步完成 - 上传 ${stats?.uploaded} 下载 ${stats?.downloaded} '
            '冲突 ${stats?.conflicts} 错误 ${stats?.errors}',
          );
        }
      } on WebDavV2SetupRequired {
        // 尚未经过用户确认初始化 V2 命名空间时，静默跳过自动同步。
      }
      return;
    } on Object catch (e) {
      if (kDebugMode) {
        debugPrint('AppProvider: WebDAV 自动备份失败: $e');
      }
      // 静默失败，不影响用户使用
    }
  }

  // 🚀 Notion 自动同步（内部方法，异步执行，不阻塞UI）
  Future<void> _autoSyncToNotion() async {
    try {
      // 检查是否启用自动同步
      final isEnabled = await _notionStore.syncService.isEnabled();
      final isAutoSync = await _notionStore.syncService.isAutoSyncEnabled();

      if (!isEnabled || !isAutoSync) {
        return; // 未启用或未开启自动同步，直接返回
      }

      // 防止重复同步
      if (_notionStore.isSyncing) {
        debugPrint('Notion: 同步进行中，跳过本次自动同步');
        return;
      }

      debugPrint('Notion: 开始自动同步');
      _notionStore.isSyncing = true;

      // 获取同步方向
      final direction = await _notionStore.syncService.getSyncDirection();

      // 执行同步
      if (direction == 'to_notion' || direction == 'both') {
        await _notionStore.syncService.syncNotesToNotion(_notesStore.notes);
        debugPrint('Notion: 自动同步完成');
      }
    } on Object catch (e) {
      debugPrint('Notion: 自动同步失败: $e');
      // 静默失败，不影响用户使用
    } finally {
      _notionStore.isSyncing = false;
    }
  }

  // 🚀 手动同步到 Notion（供下拉刷新等场景使用）
  Future<void> syncToNotion() async {
    try {
      // 检查是否启用
      final isEnabled = await _notionStore.syncService.isEnabled();
      if (!isEnabled) {
        throw Exception('Notion 同步未启用');
      }

      // 防止重复同步
      if (_notionStore.isSyncing) {
        debugPrint('Notion: 同步进行中，跳过本次请求');
        return;
      }

      debugPrint('Notion: 开始手动同步');
      _notionStore.isSyncing = true;
      notifyListeners(); // 通知UI显示加载状态

      // 获取同步方向
      final direction = await _notionStore.syncService.getSyncDirection();

      // 执行同步
      if (direction == 'to_notion') {
        await _notionStore.syncService.syncNotesToNotion(_notesStore.notes);
      } else if (direction == 'from_notion') {
        final result = await _notionStore.syncService.syncNotesFromNotion();
        debugPrint(
          'Notion: 从 Notion 导入完成 - 成功: ${result['success']}, 失败: ${result['failed']}',
        );
        await refreshLoadedNotesWindow();
      } else if (direction == 'both') {
        // 双向同步
        await _notionStore.syncService.syncNotesToNotion(_notesStore.notes);
        final result = await _notionStore.syncService.syncNotesFromNotion();
        debugPrint(
          'Notion: 从 Notion 导入完成 - 成功: ${result['success']}, 失败: ${result['failed']}',
        );
        await refreshLoadedNotesWindow();
      }

      debugPrint('Notion: 手动同步完成');
    } on Object catch (e) {
      debugPrint('Notion: 手动同步失败: $e');
      rethrow; // 抛出异常供UI处理
    } finally {
      _notionStore.isSyncing = false;
      notifyListeners();
    }
  }

  // 🚀 获取 Notion 同步状态
  bool get isNotionSyncing => _notionStore.isSyncing;
}

// 用于获取全局Context的导航键
class NavigatorKey {
  static final GlobalKey<NavigatorState> _key = GlobalKey<NavigatorState>();

  static GlobalKey<NavigatorState> get key => _key;
  static BuildContext? get currentContext => _key.currentContext;
}
