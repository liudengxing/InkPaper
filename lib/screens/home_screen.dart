import 'dart:async'; // 🚀 用于搜索防抖
import 'dart:math' as math;
import 'dart:ui' show ImageFilter;

import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_slidable/flutter_slidable.dart';
import 'package:go_router/go_router.dart';
import 'package:inkpaper/config/app_config.dart';
import 'package:inkpaper/l10n/app_localizations_simple.dart';
import 'package:inkpaper/models/app_config_model.dart' show NoteBodyFont;
import 'package:inkpaper/models/note_media_filter.dart';
import 'package:inkpaper/models/note_model.dart';
import 'package:inkpaper/models/note_recording.dart';
import 'package:inkpaper/models/sort_order.dart';
import 'package:inkpaper/providers/app_provider.dart';
import 'package:inkpaper/screens/font_download_screen.dart';
import 'package:inkpaper/services/font_pack_service.dart';
import 'package:inkpaper/services/local_voice_input_service.dart';
import 'package:inkpaper/services/note_recording_repository.dart';
import 'package:inkpaper/services/notes_qa_service.dart';
import 'package:inkpaper/services/preferences_service.dart';
import 'package:inkpaper/services/recording_transcriber.dart';
import 'package:inkpaper/services/voice_model_store.dart';
import 'package:inkpaper/themes/app_theme.dart';
import 'package:inkpaper/utils/notes_pagination_helper.dart' as paging;
import 'package:inkpaper/utils/responsive_utils.dart';
import 'package:inkpaper/utils/snackbar_utils.dart';
import 'package:inkpaper/widgets/note_actions_ui.dart';
import 'package:inkpaper/widgets/note_card.dart';
import 'package:inkpaper/widgets/note_card_recordings_bar.dart';
import 'package:inkpaper/widgets/note_editor.dart';
import 'package:inkpaper/widgets/note_editor_page.dart';
import 'package:inkpaper/widgets/on_this_day_card.dart';
import 'package:inkpaper/widgets/search_notebook_illustration.dart';
import 'package:inkpaper/widgets/settings_icons.dart';
import 'package:inkpaper/widgets/settings_kit.dart';
import 'package:inkpaper/widgets/sidebar.dart';
import 'package:inkpaper/widgets/slide_out_row.dart';
import 'package:inkpaper/widgets/voice_note_recorder_sheet.dart';
import 'package:liquid_glass_renderer/liquid_glass_renderer.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

const bool _screenshotMode = bool.fromEnvironment('INKPAPER_SCREENSHOT_MODE');

/// 主页 feed 需要订阅的最小状态集。
///
/// 记录类型有结构相等：`notes` 未被清缓存时是同一个 List 实例，配合
/// `AppProvider.notifyUiStateChanged()`，同步进度、登录态这类高频变化
/// 不会再把整个列表重建一遍。
typedef _FeedSnapshot = ({
  List<Note> notes,
  bool hasMoreData,
  bool isLoadingMore,
  int loadedCount,
  int totalCount,
  String loadMoreStage,
  bool isInitialized,
  String mediaFilter,
  bool isMediaFilterLoading,
});

/// 首页排序与筛选弹层的一次选择：排序或媒体筛选，二选一。
class _FeedMenuChoice {
  const _FeedMenuChoice.sort(this.sortOrder) : filter = null;
  const _FeedMenuChoice.filter(this.filter) : sortOrder = null;

  final SortOrder? sortOrder;
  final NoteMediaFilter? filter;
}

/// 快捷入口是否已经露出来过。
///
/// 首页不再默认摆出「AI 洞察 / 随机漫步 / 随机回顾」三颗胶囊：
/// 一进来就是笔记本身。第一次下拉把它们露出来，之后下拉才是刷新笔记。放在
/// 模块级是为了在同一次运行里记住——切页回来又藏起来，用户会以为是 bug。
bool _shortcutPillsRevealed = false;

/// 测试用：把「快捷入口已露出」的会话记忆复位。
///
/// 这是模块级状态，同一个测试进程里第一条用例把它拉出来之后，后面所有用例
/// 都会一进来就看到胶囊。用例之间要能各自复现「第一次下拉」，必须能复位。
@visibleForTesting
void debugResetShortcutPillsRevealed() {
  _shortcutPillsRevealed = false;
}

class HomeScreen extends StatefulWidget {
  // 🔥 接收分享的内容

  const HomeScreen({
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

  /// 桌面组件「快速记录 · 语音」拉起来的：直接进编辑态并开始录音。
  final bool quickNoteVoice;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> with TickerProviderStateMixin {
  // 🏢 大厂方案：会话标记 - 标记本次应用会话是否已自动弹出编辑框
  // 参考微信、Notion等应用，只在应用冷启动时弹出一次，而不是每次进入页面
  static bool _hasShownEditorInThisSession = false;

  // 🔧 恢复 _scaffoldKey 以修复侧边栏按钮
  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();
  // 排序与筛选小菜单的定位锚点（首页标题）
  final GlobalKey _titleAnchorKey = GlobalKey();
  bool _isSearchActive = false;
  final TextEditingController _searchController = TextEditingController();
  final FocusNode _searchFocusNode = FocusNode();
  List<Note> _searchResults = [];
  Timer? _searchDebounceTimer;
  int _searchRequestSeq = 0;
  bool _isSearchLoading = false;
  // 搜索结果分页状态：首批 50 条，滑到尾部时续页。
  bool _searchHasMore = false;
  // 续页边界：最后一条已消费数据库行的 (createdAt, id)，不是行号——翻页期间
  // 有笔记被删、行整体前移时，按行号取会跳过下一条，按这个组合取不会。
  String? _searchCursorCreatedAt;
  String? _searchCursorId;
  bool _isSearchLoadingMore = false;
  // 续页失败：已加载的结果原样保留，等用户点重试，不跟着滚动反复请求。
  bool _searchLoadMoreFailed = false;
  // 同一个游标只自动补一次，避免「整页被过滤成空」时原地反复触发。
  String? _searchFillAttemptedCursor;
  // 详情页删除只会退回列表，搜索页收不到任何回调：自己盯 provider 的删除状态，
  // 把确实删掉的条目从结果里摘掉。只记「上一轮看到的那批 id」，撤销把它移除后
  // 重新比对就知道该重画了。
  Set<String> _seenPendingDeletedIds = <String>{};
  // initState 里用 listen:false 取一次，dispose 时按同一个实例移除监听。
  AppProvider? _notesProvider;
  final ValueNotifier<bool> _isRefreshingNotifier = ValueNotifier<bool>(false);
  bool get _isRefreshing => _isRefreshingNotifier.value;

  /// 下拉手势累计位移（dp）。只驱动快捷入口滑入与刷新提示，不参与列表布局。
  /// 用 ValueNotifier 局部订阅，避免 60/120fps 拖动与回弹触发整个首页重建。
  final ValueNotifier<double> _pullDistanceNotifier = ValueNotifier<double>(0);
  double get _pullDistance => _pullDistanceNotifier.value;
  late final Listenable _pullIndicatorListenable = Listenable.merge(
    [_pullDistanceNotifier, _isRefreshingNotifier],
  );

  /// 松手后的回弹补间：把 [_pullDistance] 从当前值平滑送到目标值。
  ///
  /// 直接赋值会让提示条瞬间消失、快捷入口瞬间缩回，看着像被切掉；
  /// 补间一段 220ms 的 easeOut，才像「松手之后自己退回去」。
  late final AnimationController _pullSettleController = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 220),
  )..addListener(_onPullSettleTick);
  double _pullSettleFrom = 0;
  double _pullSettleTo = 0;

  /// 单行胶囊的高度（不含上下内边距）。
  static const double _shortcutPillRowHeight = 40;

  /// 两行之间的间隔。
  static const double _shortcutPillRowGap = 8;

  /// 快捷入口条当前使用的行数。
  ///
  /// 宽度与字体缩放都算进去，在 [didChangeDependencies] 里更新——那里正好是
  /// MediaQuery 变化的入口，滚动通知里读到的永远是上一次算好的值。
  int _shortcutPillRows = 1;

  /// 快捷入口条的实际高度：上 12 + 每行 40 + 行间隔 8 + 下 8。
  ///
  /// 第一段下拉阈值（露出快捷入口）与第二段刷新提示的落点都引用这个值，
  /// 所以折成两行之后两段的分界跟着一起下移，不会出现「提示压在第二行上」。
  double get _shortcutPillsHeight =>
      _shortcutPillRowHeight * _shortcutPillRows +
      _shortcutPillRowGap * (_shortcutPillRows - 1) +
      20;

  /// 第一层拉满（快捷入口完全露出）之后，再往下拉这么远才触发刷新。
  static const double _refreshPullSpan = 110;

  /// 搜索态三处位移（抽屉收起、标题↔搜索框、右侧图标↔取消）共用同一组
  /// 时长与曲线，整体才像一次动作；分开配曲线会各走各的，看着发飘。
  static const Duration _searchTransition = Duration(milliseconds: 220);

  /// 抽屉按钮的固有尺寸。AnimatedContainer 只做横向收放，高度必须给死——
  /// AppBar 的 title 槽位高约束是无限的，宽度动画带上无限高度会让里面的
  /// OverflowBox 撑到 Infinity。
  static const double _drawerButtonExtent = 48;

  /// 信息流「换源」时的一点淡起。
  ///
  /// 这里不能把 ListView 塞进 AnimatedSwitcher：切换期间新旧两个 ListView
  /// 会同时挂到同一个 _scrollController 上，直接触发 assert。所以只在外面
  /// 挂一层 FadeTransition，靠重播 value 表达「这一块内容换过了」。
  late final AnimationController _feedFadeController;
  late final Animation<double> _feedFade;
  SortOrder _currentSortOrder = SortOrder.newest;

  /// 正在播放「从右往左退出」的行。
  ///
  /// 删除确认后先把 id 放进来，卡片自己滑出去、收起高度；动效播完才真正
  /// 从 provider 里摘掉这一条，否则整列会在点确认的那一帧往上硬跳一格。
  final Set<String> _leavingNoteIds = <String>{};
  final Map<String, Completer<void>> _noteExitCompleters =
      <String, Completer<void>>{};

  /// 📝 欢迎笔记文案。
  ///
  /// 只在「本地一条笔记都没有」时作为列表唯一的一条展示，
  /// 不写入数据库：用户创建第一条真实笔记后它自然消失，
  /// 也不会被写进备份，避免污染真实数据。
  static const String _welcomeNoteContent = '小纸是一款本地优先的 Android 笔记应用。'
      '笔记、标签和附件都存在这台手机上，不需要账号，也不会自己联网。'
      '应用提供 Markdown 编辑、图片与视频、层级标签、提醒、搜索、WebDAV 备份、'
      '导入导出、系统分享、小组件和可选 AI 辅助等能力。'
      '（本条笔记在您正式使用后会自动删除）';

  /// 欢迎笔记的首次构建时刻（文案随语言变化，时间保持不变）
  late final DateTime _welcomeNoteTime;

  /// 欢迎笔记的展示用对象（id 不会落库），文案随系统语言变化。
  Note get _welcomeNote {
    final content = AppLocalizationsSimple.of(context)?.welcomeNoteContent ??
        _welcomeNoteContent;
    return Note(
      id: 'welcome_note_guide',
      content: content,
      createdAt: _welcomeNoteTime,
      updatedAt: _welcomeNoteTime,
      isSynced: true,
    );
  }

  // 🚀 分页加载相关
  final ScrollController _scrollController = ScrollController();
  bool _isLoadingMore = false;
  (Set<String>, int)? _lastFilteredPageAttempt;
  bool _hasHandledWidgetQuickAction = false;

  // 🕰️ 那年今日：往年同月同日的笔记（去年在最前），首页顶部展示
  List<Note> _onThisDayNotes = const <Note>[];
  bool _onThisDayDismissed = false;

  // 🎁 年终来信首次提醒：红点（打开一次即消）与顶部轻提示气泡（可单独关闭），按年份独立记录
  String get _annualLetterSeenPrefKey =>
      'annual_letter_${NotesQaService.resolveAnnualLetterYear()}_seen';
  String get _annualLetterTipDismissedPrefKey =>
      'annual_letter_${NotesQaService.resolveAnnualLetterYear()}_tip_dismissed';
  bool _showAnnualLetterDot = false;
  bool _showAnnualLetterTip = false;

  // ListView.builder 本身是懒构建，不需要再手写「分帧递增可见数量」。

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _updateShortcutPillRows();
  }

  double? _lastShortcutMeasureWidth;
  TextScaler? _lastShortcutMeasureScaler;
  Locale? _lastShortcutMeasureLocale;

  /// 按可用宽度与字体缩放算快捷入口要摆几行。
  ///
  /// 一行按各项内容、间隔和左右内边距估算；放不下时改为两行。
  /// 缓存上次测量参数，避免键盘动画等无关 InheritedWidget 变更重复跑 TextPainter。
  void _updateShortcutPillRows() {
    final availableWidth =
        MediaQuery.sizeOf(context).width - _shortcutPillsHorizontalPadding * 2;
    final textScaler = MediaQuery.textScalerOf(context);
    final locale = Localizations.maybeLocaleOf(context);
    if (_lastShortcutMeasureWidth == availableWidth &&
        _lastShortcutMeasureScaler == textScaler &&
        _lastShortcutMeasureLocale == locale) {
      return;
    }
    _lastShortcutMeasureWidth = availableWidth;
    _lastShortcutMeasureScaler = textScaler;
    _lastShortcutMeasureLocale = locale;

    final rows = _measureShortcutPillRows(
      availableWidth: availableWidth,
      textScaler: textScaler,
    );
    if (rows == _shortcutPillRows) {
      return;
    }
    // 布局期不能同步 setState：didChangeDependencies 本身在 build 之前，
    // 直接改字段即可，本轮 build 就会用上新值。
    _shortcutPillRows = rows;
  }

  int _measureShortcutPillRows({
    required double availableWidth,
    required TextScaler textScaler,
  }) {
    if (availableWidth <= 0) {
      return 1;
    }
    final entries = _shortcutPillEntries(context);
    var requiredWidth = _shortcutPillsGap * (entries.length - 1);
    for (final entry in entries) {
      requiredWidth += _shortcutPillIntrinsicWidth(
        entry,
        textScaler: textScaler,
      );
    }
    return requiredWidth <= availableWidth ? 1 : 2;
  }

  @override
  void initState() {
    super.initState();

    // 📝 欢迎笔记：时间取首次构建时刻，列表为空时展示
    _welcomeNoteTime = DateTime.now();

    // 静置态是不透明的，只在换源时重播一次
    _feedFadeController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 200),
    )..value = 1;
    _feedFade = Tween<double>(begin: 0.35, end: 1).animate(
      CurvedAnimation(parent: _feedFadeController, curve: Curves.easeOut),
    );

    // 🕰️ 那年今日：首帧之后异步查库，避免阻塞启动
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _loadOnThisDay();
      unawaited(_loadAnnualLetterHintState());
      unawaited(_remindMissingFonts());
    });

    // 🚀 大厂做法：先渲染 UI，再异步初始化（不阻塞 UI）
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _initializeApp(); // 异步执行，不阻塞首帧
    });
    // 🚀 添加滚动监听，实现分页加载
    _scrollController.addListener(_onScroll);

    // 搜索结果的删除要跟着 provider 走：详情页「⋯ → 删除」只退回列表，
    // 不会回头通知这里，只能由删除状态的变化驱动过滤。
    _notesProvider = Provider.of<AppProvider>(context, listen: false)
      ..addListener(_handleNotesChanged);

    // 在页面加载完成后异步刷新通知
    WidgetsBinding.instance.addPostFrameCallback((_) {
      // 启动后延迟 10 秒刷新通知，避开首帧和冷启动最忙的一段。
      Future.delayed(const Duration(seconds: 10), () {
        if (mounted) {
          _refreshNotifications();
        }
      });

      // 🔥 如果有分享的内容，打开编辑器（延迟确保页面完全加载）
      if (widget.sharedContent != null && widget.sharedContent!.isNotEmpty) {
        Future.delayed(const Duration(milliseconds: 300), () {
          if (mounted) {
            _showAddNoteFormWithContent(widget.sharedContent!);
          }
        });
      } else if (widget.openQuickNote) {
        _hasHandledWidgetQuickAction = true;
        _hasShownEditorInThisSession = true;
        Future.delayed(const Duration(milliseconds: 220), () {
          if (mounted) {
            if (widget.quickNoteVoice) {
              unawaited(_openVoiceNoteRecorder());
            } else {
              _showAddNoteFormWithContent(
                _quickNoteInitialContent(),
              );
            }
          }
        });
      } else {
        // 🔥 大厂标准：等待 AppProvider 初始化完成后再检查自动弹出设置
        // 解决部分用户配置未生效的问题
        _checkAndShowEditorOnLaunch();
      }
    });
  }

  @override
  void didUpdateWidget(covariant HomeScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    _handleSharedContentUpdate(oldWidget);

    if (!widget.openQuickNote) {
      _hasHandledWidgetQuickAction = false;
      return;
    }
    if (_hasHandledWidgetQuickAction &&
        oldWidget.quickNoteTag == widget.quickNoteTag &&
        oldWidget.quickNoteActionToken == widget.quickNoteActionToken) {
      return;
    }
    _hasHandledWidgetQuickAction = true;
    _hasShownEditorInThisSession = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        if (widget.quickNoteVoice) {
          unawaited(_openVoiceNoteRecorder());
        } else {
          _showAddNoteFormWithContent(
            _quickNoteInitialContent(),
          );
        }
      }
    });
  }

  /// App 已经在前台时又收到分享：路由 go('/') 只是替换 page 的 child，
  /// HomeScreen 不会重新 initState，光靠 initState 那段永远等不到第二次分享。
  void _handleSharedContentUpdate(HomeScreen oldWidget) {
    final incoming = widget.sharedContent;
    if (incoming == null || incoming.trim().isEmpty) {
      return;
    }
    if (oldWidget.sharedContent == incoming) {
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _showAddNoteFormWithContent(incoming);
      }
    });
  }

  String _quickNoteInitialContent() {
    final tag = widget.quickNoteTag?.trim();
    if (tag == null || tag.isEmpty) {
      return '';
    }
    return '#${tag.replaceAll(RegExp('^#+'), '')} ';
  }

  // 🎯 退出搜索状态
  void _exitSearch() {
    if (!_isSearchActive) {
      return;
    }

    setState(() {
      _isSearchActive = false;
      _searchController.clear();
      // 重新赋一个可增长的空列表，而不是 clear()：结果容器曾经可能是定长副本，
      // clear() 会抛 `Cannot clear a fixed-length list`。
      _searchResults = <Note>[];
      _resetSearchPaging();
    });
    FocusScope.of(context).unfocus(); // 收起键盘
    _replayFeedFade();
  }

  void _enterSearch() {
    if (_isSearchActive) {
      _searchFocusNode.requestFocus();
      return;
    }

    setState(() {
      _isSearchActive = true;
    });
    _replayFeedFade();

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _searchFocusNode.requestFocus();
      }
    });
  }

  void _clearSearchQuery() {
    _searchController.clear();
    _searchDebounceTimer?.cancel();
    _searchRequestSeq++;
    final hadResults = _searchResults.isNotEmpty;
    setState(() {
      _searchResults = <Note>[];
      _isSearchLoading = false;
      _resetSearchPaging();
    });
    _searchFocusNode.requestFocus();
    // 清空输入会把列表从「结果」切回全部笔记，整块内容换了才淡一下
    if (hadResults) {
      _replayFeedFade();
    }
  }

  void _dismissSearchKeyboard() {
    if (_isSearchActive) {
      _searchFocusNode.unfocus();
    }
  }

  /// 换源那一帧把信息流从半透明拉到不透明，替代没法做的整块交叉淡入。
  void _replayFeedFade() {
    if (!mounted) {
      return;
    }
    _feedFadeController.forward(from: 0);
  }

  void _handleSearchChanged(String query) {
    final normalizedQuery = query.trim();
    _searchDebounceTimer?.cancel();
    final requestSeq = ++_searchRequestSeq;

    if (normalizedQuery.isEmpty) {
      final hadResults = _searchResults.isNotEmpty;
      setState(() {
        _searchResults = <Note>[];
        _isSearchLoading = false;
        _resetSearchPaging();
      });
      if (hadResults) {
        _replayFeedFade();
      }
      return;
    }

    setState(() {
      _isSearchLoading = true;
      _resetSearchPaging();
    });

    _searchDebounceTimer = Timer(const Duration(milliseconds: 240), () async {
      try {
        final appProvider = Provider.of<AppProvider>(context, listen: false);
        final page = await appProvider.searchNotesPage(normalizedQuery);
        if (!mounted || requestSeq != _searchRequestSeq) {
          return;
        }
        final hadResults = _searchResults.isNotEmpty;
        // 首批同样原样收下：查询飞行途中被删掉的条目要留着，渲染时由
        // `_visibleSearchResults` 藏起来（撤销之后它还得回来）。`toList` 是
        // 为了拿到可增长的容器 —— 结果列表后续一直做增删。
        final firstPage = List<Note>.of(page.notes);
        setState(() {
          _searchResults = firstPage;
          _seenPendingDeletedIds = appProvider.pendingDeletedNoteIds;
          _isSearchLoading = false;
          _searchHasMore = page.hasMore;
          _searchCursorCreatedAt = page.nextCreatedAt;
          _searchCursorId = page.nextId;
          _isSearchLoadingMore = false;
          _searchLoadMoreFailed = false;
        });
        // 只在「有结果 ↔ 无结果」那一下淡起：逐字输入时结果集是连续的，
        // 每条都播一次会闪。
        if (hadResults != _visibleSearchResults(appProvider).isNotEmpty) {
          _replayFeedFade();
        }
        // 结果没把首屏填满时用户没法下滑，直接在下一帧补一页。
        _scheduleSearchFill(appProvider);
      } on Object catch (e) {
        if (kDebugMode) {
          debugPrint('HomeScreen: 搜索失败: $e');
        }
        if (!mounted || requestSeq != _searchRequestSeq) {
          return;
        }
        setState(() {
          _searchResults = <Note>[];
          _isSearchLoading = false;
          _resetSearchPaging();
        });
      }
    });
  }

  /// 搜索结果里当前还该显示的那些。
  ///
  /// 命中的笔记可能根本不在首页分页窗口里（`appProvider.notes` 看不到），所以
  /// 只认 provider 手上的删除状态：卡片删除与详情页删除都往那里记，撤销会移除，
  /// 于是不用破坏 [_searchResults] 本身也能让条目消失、回来时保持原顺序。
  List<Note> _visibleSearchResults(AppProvider appProvider) {
    final pending = appProvider.pendingDeletedNoteIds;
    if (pending.isEmpty) {
      return _searchResults;
    }
    return _searchResults.where((note) => !pending.contains(note.id)).toList();
  }

  /// 过滤后的结果条数（搜索尾巴与「已加载全部」计数用）。
  int _visibleSearchResultsLength() {
    final provider = _notesProvider;
    if (provider == null) {
      return _searchResults.length;
    }
    return _visibleSearchResults(provider).length;
  }

  /// provider 有任何通知时都可能伴随删除状态变化，只有真的变了才重画。
  void _handleNotesChanged() {
    final provider = _notesProvider;
    final pending = provider?.pendingDeletedNoteIds ?? const <String>{};
    if (pending.length == _seenPendingDeletedIds.length &&
        pending.containsAll(_seenPendingDeletedIds)) {
      return;
    }
    final exited = _seenPendingDeletedIds.difference(pending);
    if (exited.isNotEmpty && provider != null && _searchResults.isNotEmpty) {
      final committed =
          exited.where((id) => !provider.wasRecentlyRestored(id)).toSet();
      if (committed.isNotEmpty) {
        _searchResults.removeWhere((note) => committed.contains(note.id));
      }
    }
    _seenPendingDeletedIds = pending;
    // 不在搜索态时没有要重画的东西，只把基线跟上。
    if (!mounted || !_isSearchActive) {
      return;
    }
    setState(() {});
    // 删掉最后一条可见结果后列表会变空：分页游标还有效就接着往下补，
    // 否则用户会看到「没有找到相关笔记」，其实后面还有。
    if (provider != null &&
        _searchHasMore &&
        !_searchLoadMoreFailed &&
        _visibleSearchResults(provider).isEmpty) {
      _searchFillAttemptedCursor = null;
      _scheduleSearchFill(provider);
    }
  }

  /// 清掉搜索结果的分页游标。换词、清空、退出搜索都要调，防止旧的「还有下一页」
  /// 带着上一轮的关键词继续续页。
  void _resetSearchPaging() {
    _searchHasMore = false;
    _searchCursorCreatedAt = null;
    _searchCursorId = null;
    _isSearchLoadingMore = false;
    _searchLoadMoreFailed = false;
    _searchFillAttemptedCursor = null;
  }

  /// 首批结果太少、撑不满一屏时自动补页。
  ///
  /// 只能等这一帧布局结束再判断：列表此刻还是旧的内容高度，直接读
  /// `maxScrollExtent` 会把「其实还没填满」误判成「还能下滑」。
  void _scheduleSearchFill(AppProvider appProvider) {
    if (!_searchHasMore || _searchLoadMoreFailed) {
      return;
    }
    final cursorToken = '$_searchCursorCreatedAt|$_searchCursorId';
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_isSearchActive || !_searchHasMore) {
        return;
      }
      if (_searchFillAttemptedCursor == cursorToken) {
        return;
      }
      final visible = _visibleSearchResults(
        _notesProvider ?? appProvider,
      );
      final extent = _scrollController.hasClients
          ? _scrollController.position.maxScrollExtent
          : 0.0;
      // 可见结果一条都没有：说明这一页全被删除状态藏起来了，不能停在这里
      // 「没有找到相关笔记」，得继续往后查，直到查出可见项或游标耗尽。
      // 只要还有可见项，并且还能往下滑，就等用户自己滑，别一直自动翻。
      if (visible.isNotEmpty && extent > 0) {
        return;
      }
      _searchFillAttemptedCursor = cursorToken;
      _loadMoreSearchResults();
    });
  }

  /// 续页：把下一段数据库行接在现有结果后面。
  ///
  /// 记录发起时的 `_searchRequestSeq`，回来对不上就整批丢弃——换词/清空/退出
  /// 搜索之后，晚到的这一页绝不能覆盖新状态。
  ///
  /// 失败时保留已加载的结果和游标，只置 [_searchLoadMoreFailed]：滚动不再自动
  /// 重试，等用户点列表末尾的重试按钮（[retryFailed]）再来一次。只有数据库给
  /// 出「没有更多行」时才把 [_searchHasMore] 置 false，所以「已加载全部」不会
  /// 因为一次失败而误显示。
  Future<void> _loadMoreSearchResults({bool retryFailed = false}) async {
    if (!_isSearchActive || _isSearchLoading || _isSearchLoadingMore) {
      return;
    }
    if (!_searchHasMore) {
      return;
    }
    if (_searchLoadMoreFailed && !retryFailed) {
      return;
    }
    final query = _searchController.text.trim();
    if (query.isEmpty) {
      return;
    }

    final requestSeq = _searchRequestSeq;
    final afterCreatedAt = _searchCursorCreatedAt;
    final afterId = _searchCursorId;
    setState(() {
      _isSearchLoadingMore = true;
      _searchLoadMoreFailed = false;
    });

    try {
      final appProvider = Provider.of<AppProvider>(context, listen: false);
      final page = await appProvider.searchNotesPage(
        query,
        afterCreatedAt: afterCreatedAt,
        afterId: afterId,
      );
      if (!mounted || requestSeq != _searchRequestSeq || !_isSearchActive) {
        return;
      }
      // 游标按「最后一条已消费的行」推进后，正常不会重复；这一层按 id 去重
      // 只是兜底（比如两页之间同一篇笔记被改过 createdAt）。
      //
      // 这一页原样收下（只按 id 去重）：里面可能有刚被删掉的条目，渲染时由
      // `_visibleSearchResults` 隐藏，但必须留在 [_searchResults] 里——撤销之后
      // 它还要能回到结果中。游标照旧按服务端返回的推进，不回退。
      final fresh = paging.filterUnloadedNotes(
        _searchResults,
        page.notes,
        (note) => note.id,
      );
      setState(() {
        _searchResults = [..._searchResults, ...fresh];
        _searchHasMore = page.hasMore;
        _searchCursorCreatedAt = page.nextCreatedAt;
        _searchCursorId = page.nextId;
        _isSearchLoadingMore = false;
        _searchLoadMoreFailed = false;
      });
      _scheduleSearchFill(appProvider);
    } on Object catch (e) {
      if (kDebugMode) {
        debugPrint('HomeScreen: 搜索结果续页失败: $e');
      }
      if (!mounted || requestSeq != _searchRequestSeq || !_isSearchActive) {
        return;
      }
      setState(() {
        _isSearchLoadingMore = false;
        // 结果和游标都留着：用户点重试就能从断点继续，不必从头搜。
        _searchLoadMoreFailed = true;
      });
    }
  }

  // 🚀 滚动监听 - 检测底部并加载更多
  void _onScroll() {
    if (!_scrollController.hasClients || _isSearchActive) {
      return;
    }

    final position = _scrollController.position;
    final isActuallyScrollable = position.maxScrollExtent > 0;
    final isUserScrollingDown =
        position.userScrollDirection == ScrollDirection.reverse;
    final nearBottom = position.extentAfter < 300;
    if (isActuallyScrollable && isUserScrollingDown && nearBottom) {
      _loadMoreNotes();
    }
  }

  // 屏蔽后首批可能不足一屏，甚至没有列表可滚动。布局完成后再判断是否补页。
  bool _canFillFilteredFeed(AppProvider provider) =>
      !_isSearchActive &&
      !_isRefreshing &&
      provider.isInitialized &&
      provider.hasHiddenHomeTags &&
      provider.hasMoreData;

  void _scheduleFilteredPage(AppProvider provider) {
    final page = (provider.hiddenHomeTags, provider.loadedNotesCount);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          !_canFillFilteredFeed(provider) ||
          _isLoadingMore ||
          provider.isLoadingMore ||
          page == _lastFilteredPageAttempt ||
          page != (provider.hiddenHomeTags, provider.loadedNotesCount)) {
        return;
      }
      if (provider.feedNotes.isEmpty ||
          (_scrollController.hasClients &&
              _scrollController.position.maxScrollExtent <= 0)) {
        // 失败后条数不变，同一批交由用户重试，避免持续自动重试。
        _lastFilteredPageAttempt = page;
        unawaited(_loadMoreNotes());
      }
    });
  }

  // 🚀 加载更多笔记
  Future<void> _loadMoreNotes() async {
    if (_isLoadingMore) {
      return;
    }

    final appProvider = Provider.of<AppProvider>(context, listen: false);
    if (!appProvider.hasMoreData) {
      return;
    }

    setState(() {
      _isLoadingMore = true;
    });

    try {
      await appProvider.loadMoreNotes();
    } on Object catch (e) {
      if (kDebugMode) {
        debugPrint('HomeScreen: 加载更多失败: $e');
      }
    } finally {
      if (mounted) {
        setState(() {
          _isLoadingMore = false;
        });
      }
    }
  }

  // 刷新通知数据
  Future<void> _refreshNotifications() async {
    if (!mounted) {
      return;
    }

    final appProvider = Provider.of<AppProvider>(context, listen: false);
    // 异步刷新通知数量，不阻塞UI
    unawaited(appProvider.refreshUnreadAnnouncementsCount());
  }

  // 🏢 大厂方案：等待配置加载完成后检查并自动弹出编辑框
  // 参考微信、Notion等应用，只在应用冷启动时弹出一次
  Future<void> _checkAndShowEditorOnLaunch() async {
    if (!mounted) {
      return;
    }

    // 🎯 核心优化：检查本次会话是否已弹出过
    // 避免每次页面切换都弹出（如从设置页返回主页）
    if (_hasShownEditorInThisSession) {
      if (kDebugMode) {
        debugPrint('HomeScreen: 本次会话已弹出过编辑框，跳过自动弹出');
      }
      return;
    }

    if (widget.openQuickNote) {
      return;
    }

    final appProvider = Provider.of<AppProvider>(context, listen: false);

    // 🎯 等待 AppProvider 初始化完成
    // 最多等待5秒，避免无限等待
    var attempts = 0;
    while (!appProvider.isInitialized && attempts < 50 && mounted) {
      await Future.delayed(const Duration(milliseconds: 100));
      attempts++;
    }

    // 检查配置是否启用了自动弹出
    if (mounted && appProvider.appConfig.autoShowEditorOnLaunch) {
      // 再延迟一小段时间，确保UI完全准备好
      await Future.delayed(const Duration(milliseconds: 300));

      if (mounted) {
        // 🏢 标记本次会话已弹出，避免重复弹出
        _hasShownEditorInThisSession = true;

        if (kDebugMode) {
          debugPrint('HomeScreen: 应用启动时自动弹出编辑框');
        }

        _showAddNoteForm();
      }
    }
  }

  @override
  void dispose() {
    _notesProvider?.removeListener(_handleNotesChanged);
    _notesProvider = null;
    _searchDebounceTimer?.cancel();
    _searchController.dispose();
    _searchFocusNode.dispose();
    _scrollController.dispose(); // 🚀 释放滚动控制器
    _feedFadeController.dispose();
    _pullSettleController.dispose();
    _pullDistanceNotifier.dispose();
    _isRefreshingNotifier.dispose();
    super.dispose();
  }

  Future<void> _initializeApp() async {
    if (!mounted) {
      return;
    }

    final appProvider = Provider.of<AppProvider>(context, listen: false);

    // 初始化应用（纯本地：读库、建首页窗口、刷小组件快照）
    if (!appProvider.isInitialized) {
      await appProvider.initializeApp();
    }

    if (!mounted || _screenshotMode) {
      return;
    }
    try {
      final preferencesService = PreferencesService();
      if (await preferencesService.isFirstLaunch()) {
        await preferencesService.setNotFirstLaunch();
      }
    } on Object {
      // 首次启动标记无法保存时，首页仍然可用。
    }
  }

  /// 下拉分两层，这里只负责第一层的跟手与第二层的判定。
  ///
  /// 第一层：手指往下走多少，快捷入口就往下滑多少，拉满后固定在列表顶部；
  /// 第二层：拉满之后继续下拉的那一段才累计刷新进度，到顶松手才刷新。
  /// 早先交给 RefreshIndicator：它一被拖动就转圈，和快捷入口同时出现，
  /// 用户看到的就是「一拉就刷新」，两层动作糊在一起。
  bool _handleFeedScrollNotification(ScrollNotification notification) {
    if (_isSearchActive) {
      // 搜索结果是分页取的：滑到尾部再续一页。判断放在这里而不是 itemBuilder，
      // 因为懒构建的列表在还没滑到底时根本不会构建那个「加载更多」项。
      if (notification is ScrollUpdateNotification &&
          notification.metrics.extentAfter < 400) {
        _loadMoreSearchResults();
      }
      return false;
    }
    if (notification is OverscrollNotification &&
        notification.metrics.extentBefore <= 0 &&
        !_isRefreshing) {
      // overscroll 向下为负、向上为正，两边都收：拉一半又推回去要能缩回，
      // 否则松手时会按「最大那一下」去判刷新。
      final next = (_pullDistance - notification.overscroll).clamp(0.0, 420.0);
      if (next == _pullDistance) {
        return false;
      }
      // 手指又压下来了：先停掉上一次松手的回弹，否则两股力打架
      if (_pullSettleController.isAnimating) {
        _pullSettleController.stop();
      }
      // 第一层拉满就把入口记成常驻：之后它回到列表里正常滚动，
      // 不再跟着手指走，第二层从此刻开始累计。
      if (!_shortcutPillsRevealed && next >= _shortcutPillsHeight) {
        _shortcutPillsRevealed = true;
      }
      _pullDistanceNotifier.value = next;
      return false;
    }
    if (notification is ScrollEndNotification &&
        _pullDistance > 0 &&
        !_isRefreshing) {
      _settlePull();
      return false;
    }
    // 兜底：有些手势回拉一开始就去滚内容（不再发 overscroll），这时下拉
    // 位移会僵在原来的值上，提示条跟着卡住不回退。只要列表已经滚进内容区，
    // 就把它平滑收回。
    if (notification is ScrollUpdateNotification &&
        _pullDistance > 0 &&
        !_isRefreshing &&
        notification.metrics.pixels > 0 &&
        !_pullSettleController.isAnimating) {
      _animatePullTo(0);
    }
    return false;
  }

  void _onPullSettleTick() {
    final t = Curves.easeOutCubic.transform(_pullSettleController.value);
    _pullDistanceNotifier.value =
        _pullSettleFrom + (_pullSettleTo - _pullSettleFrom) * t;
  }

  /// 松手 / 刷新结束后把下拉位移平滑送回 [target]。
  void _animatePullTo(double target) {
    if ((_pullDistance - target).abs() < 0.5) {
      _pullDistanceNotifier.value = target;
      return;
    }
    _pullSettleFrom = _pullDistance;
    _pullSettleTo = target;
    _pullSettleController.forward(from: 0);
  }

  /// 第一层进度：快捷入口从上方滑下来的比例。
  double get _pillPullProgress => _shortcutPillsRevealed
      ? 1
      : (_pullDistance / _shortcutPillsHeight).clamp(0.0, 1.0);

  /// 第二层进度：拉满第一层之后，刷新被拉出来多少。
  double get _refreshPullProgress {
    final base = _shortcutPillsRevealed ? 0.0 : _shortcutPillsHeight;
    return ((_pullDistance - base) / _refreshPullSpan).clamp(0.0, 1.0);
  }

  /// 松手：够阈值就刷新，不够就回弹。
  void _settlePull() {
    if (_refreshPullProgress >= 1) {
      // 先停在拉满位（转圈），刷新结束后再退回去
      _pullDistanceNotifier.value = _shortcutPillsHeight + _refreshPullSpan;
      unawaited(_runPullRefresh());
      return;
    }
    // 没拉满第一层就松手：入口收回，下次重新拉
    _animatePullTo(0);
  }

  Future<void> _runPullRefresh() async {
    await _refreshNotes();
    if (!mounted) {
      return;
    }
    // 刷新结束（成功或失败）都把手指的位置平滑还回去
    _animatePullTo(0);
  }

  // 刷新笔记数据
  Future<void> _refreshNotes() async {
    if (_isRefreshing) {
      return;
    }

    _isRefreshingNotifier.value = true;
    _lastFilteredPageAttempt = null;

    try {
      final appProvider = Provider.of<AppProvider>(context, listen: false);

      // 下拉刷新只重读本地库：账号与远端同步已退役，这里不再有任何
      // Memos 请求。WebDAV 同步仍只在设置页手动触发或定时执行，
      // 不再让「有 WebDAV 就跳过本地刷新」这种分支把刷新变成空操作。
      // 下拉刷新同样只重读已浏览的窗口：整库回填会把分页状态归零，
      // 之后滑到底会按第 1 页重复追加已加载的笔记
      await appProvider.refreshLoadedNotesWindow();

      if (mounted) {
        SnackBarUtils.showSuccess(
          context,
          AppLocalizationsSimple.of(context)?.refreshSuccess ?? '刷新成功',
        );
      }

      // 🚀 下拉刷新时同步到 Notion（异步执行，不阻塞UI）
      try {
        await appProvider.syncToNotion();
        if (kDebugMode) {
          debugPrint('HomeScreen: Notion 同步成功');
        }
      } on Object catch (e) {
        // Notion 同步失败不影响主流程
        if (kDebugMode) {
          debugPrint('HomeScreen: Notion 同步失败: $e');
        }
      }
    } on Object catch (e) {
      if (kDebugMode) {
        debugPrint('HomeScreen: 刷新失败: $e');
      }
      // 显示刷新失败提示
      if (mounted) {
        SnackBarUtils.showError(
          context,
          '${AppLocalizationsSimple.of(context)?.refreshFailed ?? '刷新失败'}: $e',
        );
      }
    } finally {
      if (mounted) {
        _isRefreshingNotifier.value = false;
        if (_notesProvider?.hasHiddenHomeTags ?? false) {
          setState(() {});
        }
      }
    }
  }

  // ── 🕰️ 那年今日 ──────────────────────────────────────────

  Future<void> _loadOnThisDay() async {
    final notes = await Provider.of<AppProvider>(context, listen: false)
        .loadNotesOnThisDay();
    if (!mounted) {
      return;
    }
    setState(() => _onThisDayNotes = notes);
  }

  /// 关闭只收起本次会话的卡片：避免关一次就整天看不到，
  /// 想再看时重启应用即可恢复。
  void _dismissOnThisDay() {
    setState(() {
      _onThisDayDismissed = true;
      _onThisDayNotes = const <Note>[];
    });
  }

  /// 第一层下拉：快捷入口跟着手指从上往下长出来。
  ///
  /// 不用悬浮层——悬浮层到点后要把入口「插进」列表，下方卡片会跳一下。
  /// 直接让头部高度从 0 长到 [_shortcutPillsHeight]，列表内容随高度下移，
  /// 手感就是真的把入口拉下来；拉满后高度固定，之后才轮到第二层的刷新进度。
  Widget _buildRevealingShortcutPills() {
    return ValueListenableBuilder<double>(
      valueListenable: _pullDistanceNotifier,
      builder: (context, _, __) {
        final progress = _pillPullProgress;
        if (progress <= 0) {
          return const SizedBox.shrink();
        }
        if (progress >= 1) {
          return _buildShortcutPills();
        }
        return ClipRect(
          child: Align(
            alignment: Alignment.topCenter,
            heightFactor: progress,
            child: Opacity(
              opacity: progress,
              child: _buildShortcutPills(),
            ),
          ),
        );
      },
    );
  }

  /// 第二层：拉满第一层之后才出现的刷新提示。
  Widget _buildPullRefreshIndicator() {
    return Positioned(
      // 让开已经展开的快捷入口，落在它下面；越没拉满越往上收一点，
      // 往回拉的时候它就是连位置一起退回去，而不是原地等进度归零再消失。
      top: _shortcutPillsHeight + 2,
      left: 0,
      right: 0,
      child: IgnorePointer(
        child: ListenableBuilder(
          listenable: _pullIndicatorListenable,
          builder: (context, _) {
            final progress = _refreshPullProgress;
            final refreshing = _isRefreshing;
            if (!refreshing && progress <= 0) {
              return const SizedBox.shrink();
            }
            final isDarkMode = Theme.of(context).brightness == Brightness.dark;
            final fillColor =
                isDarkMode ? AppTheme.darkCardColor : Colors.white;
            final textColor = isDarkMode
                ? AppTheme.darkTextPrimaryColor
                : AppTheme.textPrimaryColor;
            final accent =
                isDarkMode ? AppTheme.primaryLightColor : AppTheme.primaryColor;
            final armed = progress >= 1;

            return Center(
              // 透明度、位移与缩放都挂在 progress 上：手指退多少，提示就淡多少、
              // 缩多少，松手后由 _animatePullTo 补间送回，整段是有去有回的。
              child: Transform.translate(
                offset: Offset(0, -10 * (1 - progress)),
                child: Opacity(
                  opacity: progress.clamp(0.0, 1.0),
                  child: Transform.scale(
                    scale: 0.92 + 0.08 * progress,
                    child: Container(
                      height: 34,
                      padding: const EdgeInsets.symmetric(horizontal: 14),
                      decoration: BoxDecoration(
                        color: fillColor,
                        borderRadius: BorderRadius.circular(17),
                        boxShadow: [
                          BoxShadow(
                            color: Colors.black.withValues(
                              alpha: isDarkMode ? 0.32 : 0.08,
                            ),
                            blurRadius: 12,
                            offset: const Offset(0, 3),
                          ),
                        ],
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (refreshing)
                            SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                valueColor:
                                    AlwaysStoppedAnimation<Color>(accent),
                              ),
                            )
                          else
                            Transform.rotate(
                              angle: math.pi * progress,
                              child: Icon(
                                Icons.arrow_downward_rounded,
                                size: 15,
                                color: accent,
                              ),
                            ),
                          const SizedBox(width: 8),
                          Text(
                            refreshing ? '正在刷新…' : (armed ? '松开刷新' : '继续下拉'),
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w500,
                              color: textColor.withValues(alpha: 0.85),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  /// 快捷入口条的左右内边距（与卡片外边距对齐）。
  static const double _shortcutPillsHorizontalPadding = 12;

  /// 胶囊之间的横向间隔。
  static const double _shortcutPillsGap = 8;

  /// 胶囊内左右内边距。
  static const double _shortcutPillInnerPadding = 16;

  /// 图标与文字之间的间隔。
  static const double _shortcutPillIconGap = 6;

  /// 胶囊里图标的边长。
  static const double _shortcutPillIconSize = 16;

  /// 胶囊里文字的字号（行高与胶囊高度已按它配好）。
  static const double _shortcutPillFontSize = 14;

  /// 胶囊里文字的行高倍数。
  static const double _shortcutPillLineHeight = 1.15;

  /// 快捷入口的条目数：一行放下就是一行，否则折成两行、每行两项。

  /// 第一层下拉露出的快捷入口，跟随信息流收起。
  ///
  /// 顺序固定为 AI 洞察 → 随机漫步 → 随机回顾 → 拆成卡片：前三项是「读」，
  /// 最后一项是把一条笔记拆成卡片（进入选源页）。宽度够就一行排开，窄屏或
  /// 大字体折成两行、每行两项，行数与高度由 [_updateShortcutPillRows] 算。
  Widget _buildShortcutPills() {
    final isDarkMode = Theme.of(context).brightness == Brightness.dark;
    final textColor =
        isDarkMode ? AppTheme.darkTextPrimaryColor : AppTheme.textPrimaryColor;
    final fillColor = isDarkMode ? AppTheme.darkCardColor : Colors.white;

    final entries = _shortcutPillEntries(context);
    final perRow = (entries.length / _shortcutPillRows).ceil();

    return Padding(
      // 左右 12 与卡片外边距对齐；底部 8 是卡片之间的常规间距
      padding: const EdgeInsets.fromLTRB(
        _shortcutPillsHorizontalPadding,
        12,
        _shortcutPillsHorizontalPadding,
        8,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var row = 0; row < _shortcutPillRows; row++) ...[
            if (row > 0) const SizedBox(height: _shortcutPillRowGap),
            Row(
              children: [
                for (var i = row * perRow;
                    i < entries.length && i < (row + 1) * perRow;
                    i++) ...[
                  if (i > row * perRow)
                    const SizedBox(width: _shortcutPillsGap),
                  // 胶囊本身按内容宽（flomo 是 wrap_content），这里用 Flexible
                  // 让极窄屏/超长文案时能收窄并省略，不至于把整行挤爆
                  Flexible(
                    child: _buildShortcutPill(
                      label: entries[i].label,
                      icon: entries[i].icon,
                      fillColor: fillColor,
                      textColor: textColor,
                      onTap: () => context.push(entries[i].route),
                    ),
                  ),
                ],
              ],
            ),
          ],
        ],
      ),
    );
  }

  /// 快捷入口的显示顺序。
  List<({String label, IconData icon, String route})> _shortcutPillEntries(
    BuildContext context,
  ) {
    final l10n = AppLocalizationsSimple.of(context);
    return <({String label, IconData icon, String route})>[
      (
        label: l10n?.aiInsight ?? 'AI 洞察',
        icon: Icons.auto_awesome_outlined,
        route: '/ai-insight',
      ),
      (
        label: l10n?.randomWalk ?? '随机漫步',
        icon: Icons.hub_outlined,
        route: '/random-walk',
      ),
      (
        label: l10n?.randomReview ?? '随机回顾',
        icon: Icons.shuffle_rounded,
        route: '/random-review',
      ),
    ];
  }

  /// 一个胶囊在「不被压缩」时的宽度：左右内边距 + 图标 + 间隔 + 文字宽。
  ///
  /// 与 [_buildShortcutPill] 里的尺寸逐项对应；改那边必须同步改这里，否则
  /// 行数判断会和实际排版对不上（一行摆不下却判成一行 → 文字被省略）。
  double _shortcutPillIntrinsicWidth(
    ({String label, IconData icon, String route}) entry, {
    required TextScaler textScaler,
  }) {
    final painter = TextPainter(
      text: TextSpan(
        text: entry.label,
        style: const TextStyle(
          fontSize: _shortcutPillFontSize,
          height: _shortcutPillLineHeight,
          fontWeight: FontWeight.w500,
        ),
      ),
      textDirection: Directionality.of(context),
      textScaler: textScaler,
      maxLines: 1,
    )..layout();
    final textWidth = painter.width;
    painter.dispose();
    return _shortcutPillInnerPadding * 2 +
        _shortcutPillIconSize +
        _shortcutPillIconGap +
        textWidth;
  }

  Future<void> _loadAnnualLetterHintState() async {
    if (_screenshotMode) {
      return;
    }
    try {
      final prefs = await SharedPreferences.getInstance();
      final seen = prefs.getBool(_annualLetterSeenPrefKey) ?? false;
      final tipDismissed =
          prefs.getBool(_annualLetterTipDismissedPrefKey) ?? false;
      if (!mounted) {
        return;
      }
      final showDot = !seen;
      final showTip = !seen && !tipDismissed;
      if (showDot != _showAnnualLetterDot || showTip != _showAnnualLetterTip) {
        setState(() {
          _showAnnualLetterDot = showDot;
          _showAnnualLetterTip = showTip;
        });
      }
    } on Object {
      // SharedPreferences 不可用（例如未 mock 插件的最小组件测试）时静默跳过。
    }
  }

  void _openAnnualLetter(BuildContext context) {
    if (_showAnnualLetterDot || _showAnnualLetterTip) {
      setState(() {
        _showAnnualLetterDot = false;
        _showAnnualLetterTip = false;
      });
    }
    unawaited(() async {
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setBool(_annualLetterSeenPrefKey, true);
        await prefs.setBool(_annualLetterTipDismissedPrefKey, true);
      } on Object {
        // 持久化失败不阻断跳转。
      }
    }());
    unawaited(
      context.pushNamed(
        'noteChat',
        queryParameters: const <String, String>{'mode': 'annual_letter'},
      ),
    );
  }

  void _dismissAnnualLetterTip() {
    if (_showAnnualLetterTip) {
      setState(() => _showAnnualLetterTip = false);
    }
    unawaited(() async {
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setBool(_annualLetterTipDismissedPrefKey, true);
      } on Object {
        // 持久化失败不影响本次收起。
      }
    }());
  }

  Future<void> _confirmHideAnnualLetterEntry(BuildContext context) async {
    unawaited(HapticFeedback.mediumImpact());
    final l10n = AppLocalizationsSimple.of(context);
    final year = NotesQaService.resolveAnnualLetterYear();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(
          l10n?.annualLetterHideDialogTitle(year) ?? '隐藏「$year 年终来信」入口？',
        ),
        content: Text(
          l10n?.annualLetterHideDialogMessage ?? '隐藏后，可随时在「设置 → 实验室」中重新开启。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(l10n?.cancel ?? '取消'),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(l10n?.annualLetterHideConfirm ?? '隐藏'),
          ),
        ],
      ),
    );
    if (confirmed != true || !context.mounted) {
      return;
    }
    if (_showAnnualLetterDot || _showAnnualLetterTip) {
      setState(() {
        _showAnnualLetterDot = false;
        _showAnnualLetterTip = false;
      });
    }
    final provider = Provider.of<AppProvider>(context, listen: false);
    await provider.updateConfig(
      provider.appConfig.copyWith(annualLetterEntryOverride: false),
    );
    if (!context.mounted) {
      return;
    }
    SnackBarUtils.showInfo(
      context,
      l10n?.annualLetterHiddenNotice ?? '已隐藏入口，可在「设置 → 实验室」重新打开',
    );
  }

  Widget _buildAnnualLetterAction(BuildContext context) {
    final isDarkMode = Theme.of(context).brightness == Brightness.dark;
    final giftColor =
        isDarkMode ? const Color(0xFFFF7B66) : const Color(0xFFE0533C);
    final year = NotesQaService.resolveAnnualLetterYear();
    final label =
        AppLocalizationsSimple.of(context)?.annualLetterEntryLabel(year) ??
            '$year 年终来信';
    return Semantics(
      button: true,
      label: label,
      excludeSemantics: true,
      child: Material(
        type: MaterialType.transparency,
        child: InkResponse(
          key: const ValueKey('home_annual_letter'),
          radius: 22,
          containedInkWell: true,
          borderRadius: BorderRadius.circular(22),
          onTap: () => _openAnnualLetter(context),
          onLongPress: () => unawaited(_confirmHideAnnualLetterEntry(context)),
          child: SizedBox(
            width: 44,
            height: 44,
            child: Center(
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  Icon(
                    Icons.card_giftcard_rounded,
                    size: 20,
                    color: giftColor,
                  ),
                  if (_showAnnualLetterDot)
                    Positioned(
                      key: const ValueKey('home_annual_letter_dot'),
                      right: -2,
                      top: -2,
                      child: Container(
                        width: 6,
                        height: 6,
                        decoration: BoxDecoration(
                          color: giftColor,
                          shape: BoxShape.circle,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildAnnualLetterTipBubble(BuildContext context) {
    final isDarkMode = Theme.of(context).brightness == Brightness.dark;
    final giftColor =
        isDarkMode ? const Color(0xFFFF7B66) : const Color(0xFFE0533C);
    final cardColor = isDarkMode ? AppTheme.darkCardColor : Colors.white;
    final textColor =
        isDarkMode ? AppTheme.darkTextPrimaryColor : Colors.black87;
    final text = AppLocalizationsSimple.of(context)?.annualLetterHeadline ??
        '这一年，你的笔记能告诉你什么？';
    return Positioned(
      top: 4,
      right: 12,
      child: Material(
        key: const ValueKey('home_annual_letter_tip'),
        color: Colors.transparent,
        child: Container(
          constraints: const BoxConstraints(maxWidth: 290),
          decoration: BoxDecoration(
            color: cardColor,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: giftColor.withValues(alpha: isDarkMode ? 0.45 : 0.3),
            ),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: isDarkMode ? 0.32 : 0.1),
                blurRadius: 14,
                offset: const Offset(0, 6),
              ),
            ],
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(
                child: InkWell(
                  borderRadius: const BorderRadius.horizontal(
                    left: Radius.circular(14),
                  ),
                  onTap: () => _openAnnualLetter(context),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(12, 9, 6, 9),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.card_giftcard_rounded,
                          size: 16,
                          color: giftColor,
                        ),
                        const SizedBox(width: 7),
                        Flexible(
                          child: Text(
                            text,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w500,
                              color: textColor,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              IconButton(
                key: const ValueKey('home_annual_letter_tip_close'),
                tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 30, minHeight: 30),
                visualDensity: VisualDensity.compact,
                iconSize: 15,
                color: textColor.withValues(alpha: 0.55),
                onPressed: _dismissAnnualLetterTip,
                icon: const Icon(Icons.close_rounded),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildAskNotesAction(BuildContext context) {
    final label = AppLocalizationsSimple.of(context)?.askNotes ?? '问笔记';
    return Semantics(
      button: true,
      label: label,
      excludeSemantics: true,
      child: IconButton(
        key: const ValueKey('home_ask_notes'),
        style: IconButton.styleFrom(
          backgroundColor: Colors.transparent,
          side: BorderSide.none,
          disabledBackgroundColor: Colors.transparent,
        ),
        tooltip: label,
        onPressed: () => context.pushNamed('noteChat'),
        icon: Image.asset(
          'assets/images/deepseek_logo.png',
          width: 20,
          height: 20,
          fit: BoxFit.contain,
          excludeFromSemantics: true,
        ),
      ),
    );
  }

  Widget _buildShortcutPill({
    required String label,
    required IconData icon,
    required Color fillColor,
    required Color textColor,
    required VoidCallback onTap,
  }) {
    final radius = BorderRadius.circular(12);
    return SizedBox(
      // 尺寸全部走上面那组常量：_shortcutPillIntrinsicWidth 量的是同一套数字，
      // 两边一旦不一致，行数判断就会和实际排版对不上。
      height: _shortcutPillRowHeight,
      child: Material(
        color: fillColor,
        borderRadius: radius,
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: _shortcutPillInnerPadding,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(icon, size: _shortcutPillIconSize, color: textColor),
                const SizedBox(width: _shortcutPillIconGap),
                Flexible(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: _shortcutPillFontSize,
                      height: _shortcutPillLineHeight,
                      fontWeight: FontWeight.w500,
                      color: textColor,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildOnThisDayCard() {
    if (_onThisDayDismissed || _onThisDayNotes.isEmpty) {
      return const SizedBox.shrink();
    }
    return OnThisDayCard(
      notes: _onThisDayNotes,
      onClose: _dismissOnThisDay,
      onOpenNote: (note) => context.push('/note/${note.id}'),
    );
  }

  // 打开侧边栏
  void _openDrawer() {
    _scaffoldKey.currentState?.openDrawer();
  }

  // 排序与筛选：点标题后在标题下方展开一张紧凑小卡片。
  //
  // 保持原来的锚点菜单形态，而不是整屏 Dialog；只是把卡片、分组、
  // 图标和选中态统一到纸本目录的克制度。选项仍然点一下即生效并收起。
  Future<void> _showFeedOptions() async {
    final anchorBox = _titleAnchorKey.currentContext?.findRenderObject();
    final overlayBox = Overlay.of(context).context.findRenderObject();
    if (anchorBox is! RenderBox || overlayBox is! RenderBox) {
      return;
    }

    final colors = Theme.of(context).colorScheme;
    final accent = SettingsPalette.accent(context);
    final l10n = AppLocalizationsSimple.of(context);
    final currentFilter =
        Provider.of<AppProvider>(context, listen: false).mediaFilter;

    final topLeft = anchorBox.localToGlobal(Offset.zero, ancestor: overlayBox);
    final bottomRight = anchorBox.localToGlobal(
      anchorBox.size.bottomRight(Offset.zero),
      ancestor: overlayBox,
    );
    final anchorRect = Rect.fromPoints(topLeft, bottomRight);
    // showMenu 会把菜单顶部对齐到锚点顶部，那样正好盖住标题文字，
    // 因此把定位矩形整体挪到标题下方，并留一点缝隙。
    final position = RelativeRect.fromRect(
      anchorRect.translate(0, anchorRect.height + 6),
      Offset.zero & overlayBox.size,
    );

    PopupMenuItem<_FeedMenuChoice> header(String title) {
      return PopupMenuItem<_FeedMenuChoice>(
        enabled: false,
        height: 32,
        padding: const EdgeInsets.fromLTRB(14, 8, 14, 2),
        child: Align(
          alignment: Alignment.centerLeft,
          child: Text(
            title,
            style: TextStyle(
              fontSize: 12,
              height: 1.2,
              fontWeight: FontWeight.w600,
              letterSpacing: 0.75,
              color: SettingsPalette.sectionTitle(context),
            ),
          ),
        ),
      );
    }

    PopupMenuItem<_FeedMenuChoice> divider() {
      return PopupMenuItem<_FeedMenuChoice>(
        enabled: false,
        height: 9,
        padding: EdgeInsets.zero,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14),
          child: Container(
            height: 1,
            color: SettingsPalette.divider(context),
          ),
        ),
      );
    }

    PopupMenuItem<_FeedMenuChoice> row({
      required _FeedMenuChoice value,
      required String title,
      required SettingsGlyph glyph,
      required bool selected,
    }) {
      final foreground =
          selected ? accent : colors.onSurface.withValues(alpha: 0.86);
      return PopupMenuItem<_FeedMenuChoice>(
        value: value,
        height: 44,
        padding: const EdgeInsets.symmetric(horizontal: 6),
        child: Container(
          key: ValueKey(
            'home-feed-row-${value.sortOrder?.name ?? value.filter?.name}',
          ),
          height: 36,
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: Row(
            children: [
              SettingsIcon(
                glyph,
                size: 17,
                color: selected ? accent : SettingsPalette.icon(context),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 14,
                    height: 1.25,
                    fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                    color: foreground,
                  ),
                ),
              ),
              if (selected)
                Padding(
                  padding: const EdgeInsets.only(left: 4),
                  child: SettingsIcon(
                    SettingsGlyph.check,
                    size: 14,
                    color: accent,
                  ),
                ),
            ],
          ),
        ),
      );
    }

    final selected = await showMenu<_FeedMenuChoice>(
      context: context,
      position: position,
      color: colors.surface,
      surfaceTintColor: Colors.transparent,
      shadowColor: Colors.black.withValues(alpha: 0.10),
      elevation: 4,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: colors.onSurface.withValues(alpha: 0.10)),
      ),
      // 贴着标题的一张小卡片，不要铺满大半个屏幕
      constraints: const BoxConstraints(minWidth: 212, maxWidth: 252),
      items: [
        header(l10n?.sortBy ?? '排序方式'),
        divider(),
        row(
          value: const _FeedMenuChoice.sort(SortOrder.newest),
          title: l10n?.newestFirst ?? '创建时间：从新到旧',
          glyph: SettingsGlyph.draft,
          selected: _currentSortOrder == SortOrder.newest,
        ),
        row(
          value: const _FeedMenuChoice.sort(SortOrder.oldest),
          title: l10n?.oldestFirst ?? '创建时间：从旧到新',
          glyph: SettingsGlyph.draft,
          selected: _currentSortOrder == SortOrder.oldest,
        ),
        row(
          value: const _FeedMenuChoice.sort(SortOrder.updated),
          title: l10n?.updatedTime ?? '编辑时间：从新到旧',
          glyph: SettingsGlyph.editNote,
          selected: _currentSortOrder == SortOrder.updated,
        ),
        row(
          value: const _FeedMenuChoice.sort(SortOrder.updatedOldest),
          title: l10n?.oldestEdited ?? '编辑时间：从旧到新',
          glyph: SettingsGlyph.editNote,
          selected: _currentSortOrder == SortOrder.updatedOldest,
        ),
        divider(),
        // 「有图片 / 有视频」是按媒体筛笔记，产出仍是笔记列表 ——
        // 和 flomo 一致，不是独立相册。相册入口挪到筛选态右上角的按钮。
        header(l10n?.mediaFilter ?? '筛选'),
        row(
          value: const _FeedMenuChoice.filter(NoteMediaFilter.all),
          title: l10n?.allNotes ?? '全部笔记',
          glyph: SettingsGlyph.book,
          selected: currentFilter == NoteMediaFilter.all,
        ),
        row(
          value: const _FeedMenuChoice.filter(NoteMediaFilter.images),
          title: l10n?.imageGallery ?? '有图片',
          glyph: SettingsGlyph.image,
          selected: currentFilter == NoteMediaFilter.images,
        ),
        row(
          value: const _FeedMenuChoice.filter(NoteMediaFilter.videos),
          title: l10n?.videoGallery ?? '有视频',
          glyph: SettingsGlyph.video,
          selected: currentFilter == NoteMediaFilter.videos,
        ),
      ],
    );

    if (selected == null || !mounted) {
      return;
    }

    if (selected.sortOrder != null) {
      setState(() => _currentSortOrder = selected.sortOrder!);
      await _applySorting();
      return;
    }

    final filter = selected.filter;
    if (filter != null) {
      await _applyMediaFilter(filter);
    }
  }

  /// 切换媒体筛选。结果是一次性全量查询，切完把列表滚回顶部，
  /// 否则用户会停在上一份列表的滚动位置，看起来像「筛完还是那些笔记」。
  Future<void> _applyMediaFilter(NoteMediaFilter filter) async {
    final appProvider = Provider.of<AppProvider>(context, listen: false);
    if (appProvider.mediaFilter == filter) {
      return;
    }
    await appProvider.setMediaFilter(filter);
    if (!mounted || !_scrollController.hasClients) {
      return;
    }
    _scrollController.jumpTo(0);
  }

  /// 标题文本：筛选态用筛选名，否则用品牌名。
  Future<void> _remindMissingFonts() async {
    final service = FontPackService.instance;
    if (!mounted || service.launchPromptShown) {
      return;
    }
    final config = context.read<AppProvider>().appConfig;
    final ids = {
      config.fontFamily,
      if (config.importedNoteBodyFont == null) config.noteBodyFontSelection,
    };
    if (!ids.any(
      (id) => NoteBodyFont.values.any(
        (font) => font.family != null && (font.name == id || font.family == id),
      ),
    )) {
      return;
    }
    final List<FontPack> catalog;
    try {
      catalog = await service.catalog();
    } on Object {
      return;
    }
    final missing = catalog
        .where(
          (pack) =>
              (ids.contains(pack.id) || ids.contains(pack.family)) &&
              !service.isReady(pack),
        )
        .toList();
    if (!mounted ||
        missing.isEmpty ||
        service.launchPromptShown ||
        ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    service.launchPromptShown = true;
    final download = await showSettingsConfirmDialog(
      context,
      title: '下载原来选用的字体',
      message:
          '${missing.map((pack) => pack.label).join('、')}现在需要单独下载。应用暂时使用系统字体。',
      cancelLabel: '稍后',
      confirmLabel: '去下载',
    );
    if (mounted && (download ?? false)) {
      await showFontDownloads(
        context,
        pack: missing.length == 1 ? missing.single : null,
      );
    }
  }

  String _feedTitleText(NoteMediaFilter filter) {
    final l10n = AppLocalizationsSimple.of(context);
    return switch (filter) {
      NoteMediaFilter.images => l10n?.imageGallery ?? '有图片',
      NoteMediaFilter.videos => l10n?.videoGallery ?? '有视频',
      NoteMediaFilter.all => AppConfig.appName,
    };
  }

  // 应用排序
  //
  // 排序字段进 SQL 之后，切换排序是从第 0 页重查，不是对已加载的 50 条重排。
  Future<void> _applySorting() async {
    final appProvider = Provider.of<AppProvider>(context, listen: false);
    await appProvider.setSortOrder(_currentSortOrder);
  }

  // 显示添加笔记表单
  /// 弹出编辑器：全屏模糊遮罩 + 底部编辑卡片（参考 flomo 的毛玻璃浮层）
  ///
  /// 原来用 showModalBottomSheet，遮罩只有 Material 的半透明黑，无法模糊底层内容；
  /// 这里换成 showGeneralDialog 自绘遮罩：BackdropFilter 糊住首页，
  /// 编辑器本身仍是全屏透明的 Scaffold（自带点击空白关闭与键盘避让）。
  Future<void> _showComposerSheet(Widget editor) => showGeneralDialog<void>(
        context: context,
        barrierDismissible: true,
        barrierLabel: 'note-composer',
        barrierColor: Colors.transparent,
        transitionDuration: const Duration(milliseconds: 220),
        pageBuilder: (dialogContext, _, __) {
          final isDark = Theme.of(dialogContext).brightness == Brightness.dark;
          return Stack(
            children: [
              Positioned.fill(
                child: RepaintBoundary(
                  child: BackdropFilter(
                    filter: ImageFilter.blur(sigmaX: 18, sigmaY: 18),
                    child: ColoredBox(
                      color: isDark
                          ? Colors.black.withValues(alpha: 0.28)
                          : Colors.white.withValues(alpha: 0.18),
                    ),
                  ),
                ),
              ),
              editor,
            ],
          );
        },
        transitionBuilder: (context, animation, _, child) => FadeTransition(
          opacity: animation,
          child: child,
        ),
      );

  void _showAddNoteForm({bool startWithSpeech = false}) {
    _showComposerSheet(
      NoteEditor(
        startWithSpeech: startWithSpeech,
        backdropBlur: false,
        onSave: (content) async {
          if (content.trim().isNotEmpty) {
            try {
              final appProvider =
                  Provider.of<AppProvider>(context, listen: false);
              final created = await appProvider.createNote(content);

              if (!mounted || !context.mounted) {
                return created.id;
              }

              _afterNoteCreated(appProvider);
              return created.id;
            } on Object catch (e) {
              if (kDebugMode) {
                debugPrint('HomeScreen: 创建笔记失败: $e');
              }
              if (mounted && context.mounted) {
                SnackBarUtils.showError(
                  context,
                  '${AppLocalizationsSimple.of(context)?.createNoteFailed ?? '创建笔记失败'}: $e',
                );
              }
            }
          }
        },
      ),
    ).then((_) {
      // 🚀 表单关闭（静默）
    });
  }

  void _afterNoteCreated(AppProvider appProvider) {
    if (_isSearchActive) {
      _exitSearch();
    }

    if (!mounted) {
      return;
    }

    if (_scrollController.hasClients) {
      unawaited(
        _scrollController.animateTo(
          0,
          duration: const Duration(milliseconds: 300),
          curve: Curves.easeOut,
        ),
      );
    }
  }

  // 🔥 显示添加笔记表单（带初始内容）- 用于分享接收
  void _showAddNoteFormWithContent(
    String initialContent, {
    bool startWithSpeech = false,
  }) {
    _showComposerSheet(
      NoteEditor(
        initialContent: initialContent, // 🔥 预填充分享的内容
        startWithSpeech: startWithSpeech,
        backdropBlur: false,
        onSave: (content) async {
          if (content.trim().isNotEmpty) {
            try {
              final appProvider =
                  Provider.of<AppProvider>(context, listen: false);
              final created = await appProvider.createNote(content);

              if (!mounted || !context.mounted) {
                return created.id;
              }

              _afterNoteCreated(appProvider);

              // 显示成功提示
              if (mounted && context.mounted) {
                SnackBarUtils.showSuccess(
                  context,
                  AppLocalizationsSimple.of(context)?.addedFromShare ??
                      '已添加来自分享的笔记',
                );
              }
              return created.id;
            } on Object catch (e) {
              if (kDebugMode) {
                debugPrint('HomeScreen: 创建笔记失败: $e');
              }
              if (mounted && context.mounted) {
                SnackBarUtils.showError(
                  context,
                  '${AppLocalizationsSimple.of(context)?.createNoteFailed ?? '创建笔记失败'}: $e',
                );
              }
            }
          }
        },
      ),
    ).then((_) {
      // 🚀 表单关闭（静默）
    });
  }

  // 显示编辑笔记表单
  /// 编辑已有笔记：进全屏编辑器（卡片只留给新建）。
  ///
  /// 入口有三个——卡片双击、卡片三点菜单、长按菜单，全都汇到这里，
  /// 免得改一处漏一处。
  void _showEditNoteForm(Note note) {
    NoteEditorPage.open(
      context,
      noteId: note.id,
      initialContent: note.content,
      onSave: (content) async {
        if (content.trim().isEmpty) {
          return;
        }
        try {
          final appProvider = Provider.of<AppProvider>(context, listen: false);
          await appProvider.updateNote(note, content);
          // 🚀 笔记更新成功（静默）
        } on Object catch (e) {
          if (kDebugMode) {
            debugPrint('HomeScreen: 更新笔记失败: $e');
          }
          if (mounted && context.mounted) {
            SnackBarUtils.showError(
              context,
              '${AppLocalizationsSimple.of(context)?.updateFailed ?? '更新失败'}: $e',
            );
          }
        }
      },
    );
  }

  // 构建通知提示框（仅提醒通知）
  //
  // 用 Selector 只订阅未读数：原先的 Provider.of(context) 会在订阅者列表里
  // 挂上整个 HomeScreen，任何 provider 通知都会让 AppBar 和列表一起重建。
  /// 播放一行的退场动效，等它播完再返回。
  ///
  /// 兜底 400ms：动画被系统掉帧、或这一行恰好被别的刷新摘掉时，
  /// 也不能把删除流程卡在这里。
  Future<void> _playNoteExit(String noteId) {
    if (!mounted) {
      return Future<void>.value();
    }
    final completer = Completer<void>();
    setState(() {
      _leavingNoteIds.add(noteId);
      _noteExitCompleters[noteId] = completer;
    });
    return completer.future.timeout(
      const Duration(milliseconds: 400),
      onTimeout: () {},
    );
  }

  void _handleNoteExitFinished(String noteId) {
    _noteExitCompleters.remove(noteId)?.complete();
  }

  /// 删除结束后收尾：
  /// - 删除成功 → 这一条已不在列表里，把动效标记丢掉，避免集合越积越大；
  /// - 落库失败 → 行还在，标记改回 false，让它滑回原位。
  void _finishNoteDelete(String noteId, AppProvider appProvider) {
    final stillThere = appProvider.notes.any((n) => n.id == noteId);
    if (!stillThere) {
      _leavingNoteIds.remove(noteId);
      _noteExitCompleters.remove(noteId);
      return;
    }
    if (!mounted) {
      return;
    }
    setState(() {
      _leavingNoteIds.remove(noteId);
      _noteExitCompleters.remove(noteId);
    });
  }

  Widget _buildNotificationBanner() => Selector<AppProvider, int>(
        selector: (_, provider) => provider.unreadAnnouncementsCount,
        builder: (context, unreadCount, child) {
          if (unreadCount <= 0) {
            return const SizedBox.shrink();
          }
          return _buildNotificationBannerBody(context, unreadCount);
        },
      );

  Widget _buildNotificationBannerBody(BuildContext context, int unreadCount) {
    final isDarkMode = Theme.of(context).brightness == Brightness.dark;

    // 设置颜色 - 使用卡片背景色和应用主题强调色
    final backgroundColor = isDarkMode ? AppTheme.darkCardColor : Colors.white;
    final textColor =
        isDarkMode ? AppTheme.primaryLightColor : AppTheme.primaryColor;
    final iconColor = textColor;

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 8), // 减少下边距
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: () async {
            // 🎯 点击跳转到通知页面（不自动标记已读）
            if (context.mounted) {
              unawaited(context.pushNamed('notifications'));
            }
          },
          borderRadius: BorderRadius.circular(12),
          child: Ink(
            decoration: BoxDecoration(
              color: backgroundColor,
              borderRadius: BorderRadius.circular(12),
              boxShadow: [
                BoxShadow(
                  color:
                      Colors.black.withValues(alpha: isDarkMode ? 0.3 : 0.05),
                  offset: const Offset(0, 1),
                  blurRadius: 3,
                ),
              ],
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: 12,
                vertical: 8,
              ), // 减少内边距，降低高度
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center, // 居中对齐
                children: [
                  Icon(
                    Icons.notifications_active,
                    color: iconColor,
                    size: 16, // 减小图标尺寸
                  ),
                  const SizedBox(width: 8),
                  Text(
                    AppLocalizationsSimple.of(context)
                            ?.unreadNotificationsCount(unreadCount) ??
                        '$unreadCount条未读信息',
                    style: TextStyle(
                      color: textColor,
                      fontWeight: FontWeight.w400, // 减轻字重
                      fontSize: 12, // 减小字体
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// 筛选态下的空态：这个口径下没有笔记，给一个回到「全部笔记」的口子。
  Widget _buildMediaFilterEmptyState() {
    final isDarkMode = Theme.of(context).brightness == Brightness.dark;
    final secondaryTextColor = isDarkMode
        ? AppTheme.darkTextSecondaryColor
        : AppTheme.textSecondaryColor;
    final appProvider = Provider.of<AppProvider>(context, listen: false);
    final l10n = AppLocalizationsSimple.of(context);
    final isVideo = appProvider.mediaFilter == NoteMediaFilter.videos;

    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            isVideo
                ? Icons.videocam_off_outlined
                : Icons.photo_library_outlined,
            size: 56,
            color: secondaryTextColor.withValues(alpha: 0.5),
          ),
          const SizedBox(height: 12),
          Text(
            isVideo
                ? (l10n?.noVideoNotes ?? '还没有带视频的笔记')
                : (l10n?.noImageNotes ?? '还没有带图片的笔记'),
            style: TextStyle(fontSize: 15, color: secondaryTextColor),
          ),
          const SizedBox(height: 8),
          TextButton(
            onPressed: () => _applyMediaFilter(NoteMediaFilter.all),
            child: Text(l10n?.allNotes ?? '全部笔记'),
          ),
        ],
      ),
    );
  }

  /// 标签屏蔽把首页清空时的空态。
  ///
  /// 不说清楚原因，用户会以为同步把笔记弄丢了；这里直接给出条数和一个
  /// 回到屏蔽设置的入口。
  Widget _buildTagFilterEmptyState({required bool canRetry}) {
    final isDarkMode = Theme.of(context).brightness == Brightness.dark;
    final secondaryTextColor = isDarkMode
        ? AppTheme.darkTextSecondaryColor
        : AppTheme.textSecondaryColor;
    final appProvider = Provider.of<AppProvider>(context, listen: false);
    final hiddenCount = appProvider.hiddenHomeTags.length;

    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Icons.filter_alt_off_outlined,
            size: 56,
            color: secondaryTextColor.withValues(alpha: 0.5),
          ),
          const SizedBox(height: 12),
          Text(
            '已屏蔽 $hiddenCount 个标签',
            style: TextStyle(fontSize: 15, color: secondaryTextColor),
          ),
          const SizedBox(height: 8),
          Text(
            canRetry
                ? AppLocalizationsSimple.of(context)?.loadFailed ?? '加载失败'
                : '首页暂时没有可显示的笔记',
            style: TextStyle(fontSize: 13, color: secondaryTextColor),
          ),
          const SizedBox(height: 8),
          if (canRetry) _buildFilteredPageRetry(),
          TextButton(
            onPressed: () => context.push('/preferences/home-tag-filter'),
            child: const Text('调整屏蔽标签'),
          ),
        ],
      ),
    );
  }

  Widget _buildFilteredPageRetry() => TextButton(
        onPressed: _loadMoreNotes,
        child: Text(
          (AppLocalizationsSimple.of(context) ??
                  AppLocalizationsSimple(Localizations.localeOf(context)))
              .retry,
        ),
      );

  /// 点开搜索框、还没输入任何东西时的引导。
  ///
  /// 这时用户还没有表达要找什么，不能误报「还没有笔记」；给一页轻速写 +
  /// 一句怎么开始，让搜索框自己接住下一步。内容可随键盘压缩滚动，不设固定高。
  Widget _buildSearchIdleState() {
    final l10n = AppLocalizationsSimple.of(context);
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final illustrationWidth =
        math.min(MediaQuery.sizeOf(context).width * 0.48, 184.0);

    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 44, 24, 48),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SearchNotebookIllustration(width: illustrationWidth),
          const SizedBox(height: 22),
          Text(
            l10n?.searchEmptyTitle ?? '搜索你的笔记',
            textAlign: TextAlign.center,
            style: TextStyle(
              color: onSurface,
              fontSize: ResponsiveUtils.responsiveFontSize(context, 17),
              fontWeight: FontWeight.w600,
              height: 1.3,
              letterSpacing: 0.2,
            ),
          ),
          const SizedBox(height: 8),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 300),
            child: Text(
              l10n?.searchEmptyHint ?? '输入关键词或标签，找回写下过的想法',
              textAlign: TextAlign.center,
              style: TextStyle(
                color: SettingsPalette.subtitle(context),
                fontSize: ResponsiveUtils.responsiveFontSize(context, 13),
                height: 1.55,
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// 首屏数据尚未就绪时的占位骨架。
  ///
  /// 有快照时会直接渲染快照里的笔记，只有没有快照（首次安装、快照损坏）
  /// 才会落到这里；这样冷启动不会再先闪一条「欢迎笔记」再被真实数据顶掉。
  Widget _buildFeedSkeleton() {
    final isDarkMode = Theme.of(context).brightness == Brightness.dark;
    final blockColor = isDarkMode
        ? Colors.white.withValues(alpha: 0.06)
        : Colors.black.withValues(alpha: 0.05);

    Widget line(double widthFactor) => FractionallySizedBox(
          widthFactor: widthFactor,
          child: Container(
            height: 13,
            margin: const EdgeInsets.only(bottom: 10),
            decoration: BoxDecoration(
              color: blockColor,
              borderRadius: BorderRadius.circular(6),
            ),
          ),
        );

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (var i = 0; i < 3; i++)
            Container(
              margin: const EdgeInsets.only(bottom: 12),
              padding: const EdgeInsets.fromLTRB(16, 18, 16, 12),
              decoration: BoxDecoration(
                color: blockColor.withValues(alpha: 0.5),
                borderRadius: BorderRadius.circular(16),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  line(0.92),
                  line(0.78),
                  line(0.46),
                  const SizedBox(height: 6),
                  Container(
                    height: 10,
                    width: 64,
                    decoration: BoxDecoration(
                      color: blockColor,
                      borderRadius: BorderRadius.circular(5),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  /// 📝 空列表时展示的欢迎笔记
  ///
  /// 复用 [NoteCard] 让观感与真实笔记完全一致；
  /// 点击进入编辑器并预填内容，保存后它就是一条真实笔记，
  /// 列表不再为空，这条示例也就自然消失了。
  Widget _buildWelcomeNoteCard() {
    final note = _welcomeNote;
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: NoteCard(
        note: note,
        isExample: true,
        onEdit: () => _showAddNoteFormWithContent(note.content),
        onDelete: _showWelcomeNoteHint,
        onPin: _showWelcomeNoteHint,
      ),
    );
  }

  /// 示例笔记不参与删除/置顶，给一句说明即可
  void _showWelcomeNoteHint() {
    SnackBarUtils.showSuccess(
      context,
      AppLocalizationsSimple.of(context)?.welcomeNoteHint ??
          '这是示例笔记，创建第一条笔记后会自动消失',
    );
  }

  @override
  Widget build(BuildContext context) {
    final isDarkMode = Theme.of(context).brightness == Brightness.dark;
    final backgroundColor =
        isDarkMode ? AppTheme.darkBackgroundColor : AppTheme.backgroundColor;
    final cardColor = isDarkMode ? AppTheme.darkCardColor : Colors.white;
    final textColor =
        isDarkMode ? AppTheme.darkTextPrimaryColor : AppTheme.textPrimaryColor;
    final secondaryTextColor = isDarkMode
        ? AppTheme.darkTextSecondaryColor
        : AppTheme.textSecondaryColor;
    final iconColor = isDarkMode
        ? AppTheme.darkTextSecondaryColor
        : AppTheme.textSecondaryColor;
    final hintColor = isDarkMode ? Colors.grey[500] : Colors.grey[400];

    // 🎯 允许直接返回（最小化应用）
    // 桌面端侧边栏由DesktopLayout处理，这里只需要内容区域
    final content = _buildMobileLayout(
      backgroundColor,
      cardColor,
      textColor,
      secondaryTextColor,
      iconColor,
      hintColor ?? Colors.grey,
      isDarkMode,
    );

    return ResponsiveLayout(
      mobile: content,
      tablet: content, // 平板端也使用相同布局
      desktop: content, // 桌面端使用相同布局，侧边栏由DesktopLayout处理
    );
  }

  // 移动端布局
  Widget _buildMobileLayout(
    Color backgroundColor,
    Color cardColor,
    Color textColor,
    Color secondaryTextColor,
    Color iconColor,
    Color hintColor,
    bool isDarkMode,
  ) {
    return Scaffold(
      key: _scaffoldKey,
      backgroundColor: backgroundColor,
      // 🧊 列表延伸到底部，玻璃输入条才能模糊到下方的笔记内容
      extendBody: true,
      drawer: const Sidebar(),
      drawerEdgeDragWidth: MediaQuery.sizeOf(context).width * 0.25,
      appBar: AppBar(
        backgroundColor: backgroundColor,
        elevation: 0,
        scrolledUnderElevation: 0,
        surfaceTintColor: Colors.transparent,
        automaticallyImplyLeading: false,
        // 抽屉入口、标题、右侧动作合成一条 Row 放进 title 里。
        //
        // 原来是 leading + title + actions 三个槽位各管各的：进搜索态时
        // leading 变 null，那 44px 槽位却仍占着，titleSpacing 又从 0 跳到
        // 16，搜索框左边缘和标题左边缘对不上，切换那一下还会横向硬跳——
        // 光调曲线盖不住，只能把三段并到一起同步位移。
        titleSpacing: 0,
        title: Row(
          children: [
            // 抽屉按钮：搜索态横向收起（44 → 12）。里面的按钮用 OverflowBox
            // 保持 44 的自身尺寸，只让外层 ClipRect 裁掉多余部分，否则宽度
            // 收到 12 时 IconButton 会被压变形、点按热区也跟着缩。
            //
            // ⚠️ height 必须显式给：AppBar 的 title 槽位高约束是无限的，
            // AnimatedContainer 只给 width 时会把 maxHeight=∞ 透传给
            // OverflowBox，它按 fit=max 撑到 Infinity → 整个 title 子树
            // 布局失败（release 下不红屏，只是整块画不出来）。
            ClipRect(
              child: IgnorePointer(
                // 收到 12px 后图标已被裁掉，但那条缝仍会吃掉点击，
                // 搜索态下点它等于误开抽屉。
                ignoring: _isSearchActive,
                child: AnimatedContainer(
                  duration: _searchTransition,
                  curve: Curves.easeOutCubic,
                  width: _isSearchActive ? 12 : 44,
                  height: _drawerButtonExtent,
                  alignment: Alignment.centerLeft,
                  child: OverflowBox(
                    minWidth: 44,
                    maxWidth: 44,
                    minHeight: _drawerButtonExtent,
                    maxHeight: _drawerButtonExtent,
                    alignment: Alignment.centerLeft,
                    child: IconButton(
                      icon: Container(
                        padding: const EdgeInsets.all(8),
                        decoration: BoxDecoration(
                          color: backgroundColor,
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Container(
                              width: 16,
                              height: 2,
                              decoration: BoxDecoration(
                                color: iconColor,
                                borderRadius: BorderRadius.circular(1),
                              ),
                            ),
                            const SizedBox(height: 4),
                            Container(
                              width: 10,
                              height: 2,
                              decoration: BoxDecoration(
                                color: iconColor,
                                borderRadius: BorderRadius.circular(1),
                              ),
                            ),
                          ],
                        ),
                      ),
                      tooltip: '菜单',
                      onPressed: _openDrawer,
                    ),
                  ),
                ),
              ),
            ),
            Expanded(
              // 高度必须给死：搜索框 42、标题行约 36，交叉淡入的那 220ms 里
              // 新旧两个 child 同时存在，Stack 按较高者撑开、随后又缩回去。
              // 表现就是输入框先往下「弹一下」再落位——用户说的「不是一次
              // 定位的」就是这个。外层钉死 42，切换期间高度恒定。
              child: SizedBox(
                height: 42,
                child: AnimatedSwitcher(
                  duration: _searchTransition,
                  switchInCurve: Curves.easeOutCubic,
                  switchOutCurve: Curves.easeInCubic,
                  // 只做淡入淡出，不再叠 6px 上浮：位移和上面的高度变化
                  // 叠在一起时，输入框落位要分两段才完成。
                  transitionBuilder: (child, animation) =>
                      FadeTransition(opacity: animation, child: child),
                  // 默认的 Stack 是居中的，标题得靠左
                  layoutBuilder: (currentChild, previousChildren) => Stack(
                    alignment: Alignment.centerLeft,
                    children: <Widget>[
                      ...previousChildren,
                      if (currentChild != null) currentChild,
                    ],
                  ),
                  child: _isSearchActive
                      ? Container(
                          key: const ValueKey('home_search_field'),
                          height: 42,
                          decoration: BoxDecoration(
                            color: cardColor,
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                              color: isDarkMode
                                  ? Colors.white.withValues(alpha: 0.08)
                                  : Colors.black.withValues(alpha: 0.06),
                            ),
                          ),
                          child: TextField(
                            controller: _searchController,
                            focusNode: _searchFocusNode,
                            textInputAction: TextInputAction.search,
                            decoration: InputDecoration(
                              hintText: AppLocalizationsSimple.of(context)
                                      ?.searchNotes ??
                                  '搜索笔记',
                              hintStyle: TextStyle(
                                color: hintColor,
                                fontSize: 15,
                              ),
                              prefixIcon: Icon(
                                Icons.search,
                                color: secondaryTextColor,
                                size: 20,
                              ),
                              suffixIcon: _searchController.text.isEmpty
                                  ? null
                                  : IconButton(
                                      tooltip:
                                          AppLocalizationsSimple.of(context)
                                                  ?.clear ??
                                              '清除',
                                      icon: Icon(
                                        Icons.cancel_rounded,
                                        color: secondaryTextColor.withValues(
                                          alpha: 0.7,
                                        ),
                                        size: 18,
                                      ),
                                      onPressed: _clearSearchQuery,
                                    ),
                              border: InputBorder.none,
                              isDense: true,
                              contentPadding: const EdgeInsets.symmetric(
                                vertical: 10,
                              ),
                            ),
                            style: TextStyle(
                              color: textColor,
                              fontSize: 15,
                              height: 1.25,
                            ),
                            onChanged: _handleSearchChanged,
                          ),
                        )
                      : GestureDetector(
                          key: const ValueKey('home_title'),
                          onTap: _showFeedOptions,
                          child: Container(
                            key: _titleAnchorKey,
                            // 文字与列表内容左边缘对齐，不再额外缩进
                            padding: const EdgeInsets.only(
                              right: 6,
                              top: 6,
                              bottom: 6,
                            ),
                            decoration: BoxDecoration(
                              color: Colors.transparent,
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                // 标题就是当前视图的名字：筛选态显示「有图片 / 有视频」，
                                // 否则保持品牌名。用 Selector 只订阅筛选值，切换排序
                                // 之类的通知不会连带重建标题。
                                Flexible(
                                  child: Selector<AppProvider, NoteMediaFilter>(
                                    selector: (_, provider) =>
                                        provider.mediaFilter,
                                    builder: (context, filter, _) {
                                      final isBrand =
                                          filter == NoteMediaFilter.all;
                                      return Text(
                                        _feedTitleText(filter),
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          color: textColor,
                                          fontFamily:
                                              isBrand ? 'InkPaperBrand' : null,
                                          fontWeight: isBrand
                                              ? FontWeight.w700
                                              : FontWeight.w600,
                                          fontSize: isBrand ? 20 : 18,
                                          height: isBrand ? 1.1 : null,
                                          letterSpacing: isBrand ? -0.3 : null,
                                        ),
                                      );
                                    },
                                  ),
                                ),
                                const SizedBox(width: 4),
                                Icon(
                                  Icons.keyboard_arrow_down_rounded,
                                  color: textColor,
                                  size: 20,
                                ),
                              ],
                            ),
                          ),
                        ),
                ),
              ),
            ),
          ],
        ),
        centerTitle: false,
        actions: [
          // 搜索态与普通态的右侧宽度差很多（三图标 ≈144 /「取消」≈60）。
          // 这里连 AnimatedSize 都不能用：只要宽度在动画里逐渐变化，AppBar
          // 的 title 区（Expanded）就跟着变宽，搜索框看起来会「先出现、再
          // 往右扩一下」。宽度必须一帧到位——淡入交给上面的 AnimatedSwitcher。
          if (_isSearchActive)
            TextButton(
              key: const ValueKey('home_search_cancel'),
              onPressed: _exitSearch,
              child: Text(
                AppLocalizationsSimple.of(context)?.cancel ?? '取消',
                style: TextStyle(
                  color: iconColor,
                  fontSize: 15,
                  fontWeight: FontWeight.w500,
                ),
              ),
            )
          else
            Row(
              key: const ValueKey('home_actions'),
              mainAxisSize: MainAxisSize.min,
              children: [
                // 筛选到「有图片」时给一个画册入口：宫格浏览仍然是看图最快的
                // 方式，只是不再占侧边栏一个独立菜单项。
                Selector<AppProvider, bool>(
                  selector: (_, provider) =>
                      provider.mediaFilter == NoteMediaFilter.images,
                  builder: (context, showGalleryEntry, _) => showGalleryEntry
                      ? IconButton(
                          icon: Container(
                            padding: EdgeInsets.all(
                              ResponsiveUtils.fontScaledSpacing(
                                context,
                                8,
                              ),
                            ),
                            decoration: BoxDecoration(
                              color: backgroundColor,
                              borderRadius: BorderRadius.circular(
                                ResponsiveUtils.fontScaledBorderRadius(
                                  context,
                                  8,
                                ),
                              ),
                            ),
                            child: Icon(
                              Icons.photo_library_outlined,
                              size: ResponsiveUtils.fontScaledIconSize(
                                context,
                                20,
                              ),
                              color: iconColor,
                            ),
                          ),
                          tooltip: '画册',
                          onPressed: () => context.pushNamed('imageGallery'),
                        )
                      : const SizedBox.shrink(),
                ),
                // 2026 年终来信礼盒入口：紧邻「问笔记」小鲸鱼，长按可隐藏并在实验室重新打开。
                Selector<AppProvider, bool>(
                  selector: (_, provider) =>
                      provider.appConfig.isAnnualLetterEntryVisible(),
                  builder: (context, enabled, _) => enabled
                      ? _buildAnnualLetterAction(context)
                      : const SizedBox.shrink(),
                ),
                // 问笔记沿用官方鲸鱼标识；宽屏显示名称，窄屏保留 44 的触达面。
                // 与设置页按钮同源，但不改变首页其它工具图标的原有节奏。
                _buildAskNotesAction(context),
                const SizedBox(width: 4),
                // 搜索按钮
                IconButton(
                  icon: Container(
                    padding: EdgeInsets.all(
                      ResponsiveUtils.fontScaledSpacing(context, 8),
                    ),
                    decoration: BoxDecoration(
                      color: backgroundColor,
                      borderRadius: BorderRadius.circular(
                        ResponsiveUtils.fontScaledBorderRadius(
                          context,
                          8,
                        ),
                      ),
                    ),
                    child: Icon(
                      Icons.search,
                      size: ResponsiveUtils.fontScaledIconSize(
                        context,
                        20,
                      ),
                      color: iconColor,
                    ),
                  ),
                  tooltip: AppLocalizationsSimple.of(context)?.search ?? '搜索',
                  onPressed: _enterSearch,
                ),
              ],
            ),
          SizedBox(width: ResponsiveUtils.fontScaledSpacing(context, 8)),
        ],
      ),
      body: Selector<AppProvider, _FeedSnapshot>(
        selector: (_, provider) => (
          notes: provider.feedNotes,
          hasMoreData: provider.hasMoreData,
          isLoadingMore: provider.isLoadingMore,
          loadedCount: provider.loadedNotesCount,
          totalCount: provider.totalNotesCount,
          loadMoreStage: provider.loadMoreState.name,
          isInitialized: provider.isInitialized,
          mediaFilter: provider.mediaFilter.name,
          isMediaFilterLoading: provider.isMediaFilterLoading,
        ),
        builder: (context, feed, child) {
          // 🚀 极速启动：不等loading，立即显示界面
          // 如果没有数据会显示空白状态，数据加载完立即刷新
          final appProvider = Provider.of<AppProvider>(context, listen: false);

          final canFillFilteredFeed = _canFillFilteredFeed(appProvider);
          final filteredPage = (appProvider.hiddenHomeTags, feed.loadedCount);
          final shouldFill = canFillFilteredFeed &&
              !_isLoadingMore &&
              !feed.isLoadingMore &&
              filteredPage != _lastFilteredPageAttempt;
          if (shouldFill) {
            _scheduleFilteredPage(appProvider);
          }

          final allVisibleNotes = feed.notes;
          // 搜索态的可见性过滤已经在 provider 的分页过程中做过，这里直接用
          // 结果本身，省掉每帧对结果整体的 where().toList() 复制。
          final notes = _isSearchActive && _searchController.text.isNotEmpty
              ? _visibleSearchResults(appProvider)
              : allVisibleNotes;

          final searchQuery = _searchController.text.trim();
          final showSearchSummary = _isSearchActive && searchQuery.isNotEmpty;

          return Column(
            children: [
              Expanded(
                child: Stack(
                  children: [
                    GestureDetector(
                      onTap: _dismissSearchKeyboard,
                      behavior: HitTestBehavior.translucent,
                      // 换源那一下整体淡起（见 _replayFeedFade）：
                      // 只有一个 ListView，不会和 AnimatedSwitcher 抢 controller
                      child: FadeTransition(
                        opacity: _feedFade,
                        // 下拉分两层，判定都收在 _handleFeedScrollNotification：
                        // 第一层跟着手指把快捷入口拉下来，拉满后才开始累计
                        // 刷新进度，松手时看进度决定刷新还是回弹。
                        child: NotificationListener<ScrollNotification>(
                          onNotification: _handleFeedScrollNotification,
                          child: SlidableAutoCloseBehavior(
                            // 🔥 类似微信：同时只能打开一个侧滑项
                            child: notes.isEmpty
                                ? ListView(
                                    physics:
                                        const AlwaysScrollableScrollPhysics(),
                                    children: [
                                      // 空态下也要给快捷入口：虽然这会儿没有
                                      // 笔记可刷，但周期回顾 / 洞察仍能打开
                                      if (!_isSearchActive)
                                        _buildRevealingShortcutPills(),
                                      if (!_isSearchActive)
                                        _buildNotificationBanner(),
                                      // 固定高度只给需要撑满首屏的空态/加载态；
                                      // 欢迎卡片必须按内容自适应，否则小屏/大字号下
                                      // 会被「屏幕高度 - 240」压出 RenderFlex 溢出
                                      if (showSearchSummary && _isSearchLoading)
                                        SizedBox(
                                          height: MediaQuery.sizeOf(context)
                                                  .height -
                                              240,
                                          child: _buildSearchLoadingState(),
                                        )
                                      else if (showSearchSummary)
                                        SizedBox(
                                          height: MediaQuery.sizeOf(context)
                                                  .height -
                                              240,
                                          child: _buildSearchPendingOrEmpty(
                                            searchQuery,
                                          ),
                                        )
                                      else if (_isSearchActive)
                                        _buildSearchIdleState()
                                      // 首屏数据没就绪时给骨架，别先闪一条「欢迎笔记」
                                      else if (!appProvider.isInitialized)
                                        _buildFeedSkeleton()
                                      // 筛选态还没查到结果：继续给骨架，别闪欢迎卡片
                                      else if (feed.isMediaFilterLoading)
                                        _buildFeedSkeleton()
                                      else if (canFillFilteredFeed &&
                                          (shouldFill ||
                                              _isLoadingMore ||
                                              feed.isLoadingMore))
                                        _buildFeedSkeleton()
                                      // 筛出来是空的：明确告诉用户这个口径下没有笔记，
                                      // 而不是落到「欢迎笔记」（那是给全新用户的）
                                      else if (appProvider.isMediaFilterActive)
                                        _buildMediaFilterEmptyState()
                                      // 首页被标签屏蔽清空了：给个回设置的入口，
                                      // 否则用户只会以为笔记丢了
                                      else if (appProvider.hasHiddenHomeTags &&
                                          (appProvider.notes.isNotEmpty ||
                                              canFillFilteredFeed))
                                        _buildTagFilterEmptyState(
                                          canRetry: canFillFilteredFeed,
                                        )
                                      // 确认本地一条笔记都没有时才展示欢迎笔记
                                      else
                                        _buildWelcomeNoteCard(),
                                    ],
                                  )
                                : ListView.builder(
                                    controller: _scrollController, // 🚀 添加滚动控制器
                                    physics:
                                        const AlwaysScrollableScrollPhysics(), // 🎯 确保下拉刷新可用
                                    // itemBuilder 内已为每张卡片显式包了带 key 的 RepaintBoundary，
                                    // 关掉列表默认包裹避免每项生成双层冗余合成层。
                                    addRepaintBoundaries: false,
                                    itemCount:
                                        notes.length + 3, // +1头部 +1加载指示器 +1底部间距
                                    padding: EdgeInsets.zero,
                                    itemBuilder: (context, index) {
                                      // 第一个item是「那年今日」+ 通知栏 / 搜索结果摘要
                                      if (index == 0) {
                                        // 头部整块换：搜索摘要 ↔ 那年今日/通知。
                                        // 竖向 SizeTransition 让高度跟着收放，否则
                                        // 摘要一出现，下面所有卡片会瞬移一段。
                                        return AnimatedSwitcher(
                                          duration: const Duration(
                                            milliseconds: 180,
                                          ),
                                          switchInCurve: Curves.easeOutCubic,
                                          switchOutCurve: Curves.easeInCubic,
                                          transitionBuilder:
                                              (child, animation) =>
                                                  FadeTransition(
                                            opacity: animation,
                                            child: SizeTransition(
                                              sizeFactor: animation,
                                              child: child,
                                            ),
                                          ),
                                          child: showSearchSummary
                                              ? KeyedSubtree(
                                                  key: const ValueKey(
                                                    'feed_search_summary',
                                                  ),
                                                  child: _buildSearchSummary(
                                                    notes.length,
                                                  ),
                                                )
                                              : KeyedSubtree(
                                                  key: const ValueKey(
                                                    'feed_headers',
                                                  ),
                                                  child: Column(
                                                    mainAxisSize:
                                                        MainAxisSize.min,
                                                    children: [
                                                      // 三个快捷入口常驻列表顶部，
                                                      // 搜索态收起来（那时用户在找
                                                      // 具体一条，不需要入口）
                                                      if (!_isSearchActive)
                                                        _buildRevealingShortcutPills(),
                                                      // 有图片 / 有视频是「只看某类
                                                      // 媒体」的视图，那条横幅展示的
                                                      // 是任意旧笔记，混进去等于筛选
                                                      // 失效。
                                                      if (appProvider
                                                              .mediaFilter ==
                                                          NoteMediaFilter.all)
                                                        _buildOnThisDayCard(),
                                                      _buildNotificationBanner(),
                                                    ],
                                                  ),
                                                ),
                                        );
                                      }

                                      // 倒数第二个item是加载更多指示器
                                      if (index == notes.length + 1) {
                                        if (_isSearchActive) {
                                          return _buildSearchLoadMoreIndicator();
                                        }
                                        return _buildLoadMoreIndicator(
                                          appProvider,
                                        );
                                      }

                                      // 最后一个item是底部间距
                                      // 🧊 底部玻璃输入条会盖住一段，留足空间让最后一条
                                      // 笔记能滚到条下方，模糊叠加才看得见
                                      if (index == notes.length + 2) {
                                        return const SizedBox(height: 120);
                                      }

                                      final noteIndex =
                                          index - 1; // 调整索引，因为第一个是通知栏

                                      final note = notes[noteIndex];
                                      return RepaintBoundary(
                                        key: ValueKey(
                                          note.id,
                                        ), // 🚀 添加key避免不必要的重建
                                        child: SlideOutRow(
                                          key: ValueKey('exit_${note.id}'),
                                          leaving: _leavingNoteIds.contains(
                                            note.id,
                                          ),
                                          onExited: () =>
                                              _handleNoteExitFinished(
                                            note.id,
                                          ),
                                          child: NoteCard(
                                            key: ValueKey(
                                              'card_${note.id}',
                                            ), // 🚀 为NoteCard添加key
                                            note: note, // 🚀 直接传递Note对象，避免内部查找
                                            highlightQuery: showSearchSummary
                                                ? searchQuery
                                                : null,
                                            // 卡片里「⋯」菜单的删除先播退出动效
                                            playDeleteExit: () =>
                                                _playNoteExit(note.id),
                                            onEdit: () {
                                              // 🚀 编辑笔记（静默）
                                              _showEditNoteForm(note);
                                            },
                                            onDelete: () {
                                              // 与「⋯」菜单收敛到同一条路径：
                                              // 二次确认 + 行退出 + 原生提示条。
                                              NoteActionsUi.deleteNote(
                                                context: context,
                                                note: note,
                                                playExit: () =>
                                                    _playNoteExit(note.id),
                                                onDeleted: () {
                                                  // 卡片删除与详情页删除收敛到同一条
                                                  // 路径：都只记删除状态，结果由
                                                  // _visibleSearchResults 过滤。
                                                  // 这样撤销把 id 摘掉后，条目还
                                                  // 能回到原来的位置。
                                                  _finishNoteDelete(
                                                    note.id,
                                                    Provider.of<AppProvider>(
                                                      context,
                                                      listen: false,
                                                    ),
                                                  );
                                                },
                                              );
                                            },
                                            onPin: () async {
                                              final appProvider =
                                                  Provider.of<AppProvider>(
                                                context,
                                                listen: false,
                                              );
                                              // 🔥 保存切换前的状态
                                              final willPin = !note.isPinned;
                                              await appProvider
                                                  .togglePinStatus(note);
                                              if (context.mounted) {
                                                SnackBarUtils.showSuccess(
                                                  context,
                                                  // 🔥 显示切换后的状态
                                                  willPin
                                                      ? (AppLocalizationsSimple
                                                              .of(
                                                            context,
                                                          )?.pinned ??
                                                          '已置顶')
                                                      : (AppLocalizationsSimple
                                                              .of(
                                                            context,
                                                          )?.unpinned ??
                                                          '已取消置顶'),
                                                );
                                              }
                                            },
                                          ),
                                        ),
                                      );
                                    },
                                  ), // ListView.builder 结束
                          ), // SlidableAutoCloseBehavior 结束
                        ), // NotificationListener 结束
                      ), // FadeTransition 结束
                    ), // GestureDetector 结束 - 点击空白处退出搜索

                    // 第二层：拉满快捷入口之后才出现的刷新提示。
                    // 它必须浮在列表之上，否则追加高度会让卡片跟着跳。
                    if (!_isSearchActive) _buildPullRefreshIndicator(),

                    // 🎁 首次进入首页的年终来信轻提示气泡（非阻塞，点击进入或关闭后不再弹出）。
                    if (!_isSearchActive &&
                        _showAnnualLetterTip &&
                        appProvider.appConfig.isAnnualLetterEntryVisible())
                      _buildAnnualLetterTipBubble(context),

                    // 🧊 不再铺「背景色 → 透明」的底部渐隐层：                    // 那层铺在列表之上、底栏之下且底部全不透明，会把
                    // BackdropFilter 糊到的内容抹平成纯色，玻璃感被抽空。
                    // iOS / 酷安的做法是让内容直接穿到悬浮胶囊背后，
                    // 由 blur 自己收敛（列表末尾已留 120dp 滚动余量）。

                    // 移除全屏同步覆盖层，改为后台静默同步
                  ],
                ), // Stack 结束
              ), // Expanded 结束
            ],
          ); // Column 结束
        }, // Consumer builder 结束
      ), // Consumer 结束
      // 🧊 底部通栏输入条（flomo 同款）
      bottomNavigationBar: _buildBottomComposerBar(context),
    );
  }

  /// 🧊 底部通栏输入条（flomo 同款）
  ///
  /// 一条横贯底部、悬浮在列表之上的玻璃条，从左到右分三段：
  /// - 左：加号 → 直接进入新建笔记
  /// - 中：点击进入编辑（占位文案提示）
  /// - 右：语音入口（仅在设置里开启语音并配好讯飞密钥后出现）
  static const String _voiceModelHintShownKey = 'voice_note_model_hint_shown';

  /// 首次点击录音笔记且尚未安装任何离线语音模型时，弹一次引导提示。
  /// 返回 true 表示继续打开录音浮层；false 表示已跳转设置或用户关闭了弹窗。
  Future<bool> _maybePromptVoiceModelOnFirstTap() async {
    final prefs = await SharedPreferences.getInstance();
    if (prefs.getBool(_voiceModelHintShownKey) ?? false) {
      return true;
    }
    final store = VoiceModelStore();
    var hasInstalledModel = false;
    for (final descriptor in VoiceModelCatalog.models) {
      if (await store.isInstalled(descriptor)) {
        hasInstalledModel = true;
        break;
      }
    }
    await prefs.setBool(_voiceModelHintShownKey, true);
    if (hasInstalledModel) {
      return true;
    }
    if (!mounted) {
      return false;
    }
    final isZh = Localizations.localeOf(context).languageCode == 'zh';
    final go = await showSettingsConfirmDialog(
      context,
      title: isZh ? '开启离线语音转录？' : 'Enable offline transcription?',
      message: isZh
          ? '前往「设置 → AI 设置 → 语音模型」选择并下载离线语音模型后，'
              '录音即可自动离线转文字（全程本地处理，不上传音频）。你也可以先直接录音。'
          : 'Choose and download an offline voice model in '
              'Settings → AI → Voice models to automatically transcribe '
              'recordings on device. You can also record audio right away.',
      confirmLabel: isZh ? '去选择模型' : 'Choose model',
      cancelLabel: isZh ? '先直接录音' : 'Record now',
    );
    if ((go ?? false) && mounted) {
      unawaited(context.pushNamed('voiceModelSettings'));
      return false;
    }
    return go == false;
  }

  /// 打开浮墨风格独立语音笔记录制卡片，点 ✓ 后秒关并立刻生成语音笔记，
  /// 若已开启本地语音则后台静默完成离线转写并自动回填到该笔记正文。
  Future<void> _openVoiceNoteRecorder() async {
    final shouldRecord = await _maybePromptVoiceModelOnFirstTap();
    if (!shouldRecord || !mounted) {
      return;
    }
    final result = await VoiceNoteRecorderSheet.show(context);
    if (result == null || !mounted) {
      return;
    }
    final appProvider = Provider.of<AppProvider>(context, listen: false);
    final config = appProvider.appConfig;
    final preTranscribed = result.preTranscribedText;
    final needsBgTranscribe =
        preTranscribed == null && config.localSpeechEnabled;

    // 录音期流式转写已完成 → 直接带完整文字秒创建；否则先秒建并后台补转写。
    final note = await appProvider.createNote(
      preTranscribed ?? (needsBgTranscribe ? '正在转写语音…' : ''),
    );
    final repo = NoteRecordingRepository();
    final recording = NoteRecording(
      recordingId: result.recordingId,
      noteId: note.id,
      relativePath: result.relativePath,
      durationMs: result.durationMs,
      byteLength: result.byteLength,
      sha256: result.sha256,
      createdAt: DateTime.now(),
      sortOrder: await repo.nextSortOrder(note.id),
    );
    await repo.save(recording);
    NoteRecordingsCache.invalidate(note.id);
    if (!mounted) {
      return;
    }
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        const SnackBar(
          content: Text('已创建语音笔记'),
          behavior: SnackBarBehavior.floating,
          duration: Duration(seconds: 2),
        ),
      );

    if (needsBgTranscribe) {
      unawaited(
        _transcribeVoiceNoteInBackground(
          appProvider: appProvider,
          note: note,
          wavPath: result.wavPath,
          voiceModelId: config.voiceModelId,
        ),
      );
    }
  }

  /// 弹窗关闭后再后台离线转写，避免点 ✓ 时卡顿；转写完成后自动更新该笔记正文。
  Future<void> _transcribeVoiceNoteInBackground({
    required AppProvider appProvider,
    required Note note,
    required String wavPath,
    required String? voiceModelId,
  }) async {
    // 等关闭动效与首帧卡片完全画稳后再开始推理，避免动画掉帧。
    await Future<void>.delayed(const Duration(milliseconds: 280));
    var text = '';
    try {
      final service = LocalVoiceInputService.sharedFor(voiceModelId);
      final engine = await service.ensureEngine();
      if (engine != null) {
        final raw = await RecordingTranscriber(engine: engine)
            .transcribeFile(wavPath)
            .timeout(const Duration(seconds: 25), onTimeout: () => '');
        text = (raw ?? '').trim();
      }
    } on Object catch (e) {
      debugPrint('HomeScreen: 后台语音转写跳过 $e');
    }
    try {
      final latest =
          appProvider.notes.where((n) => n.id == note.id).firstOrNull ?? note;
      // 仅当用户还没手动改过占位文案时才回填，避免覆盖用户手工编辑。
      if (latest.content == '正在转写语音…') {
        await appProvider.updateNote(latest, text);
      }
    } on Object catch (e) {
      debugPrint('HomeScreen: 回填转写文字失败 $e');
    }
  }

  ///
  /// 玻璃效果交给 `liquid_glass_renderer` 的 iOS 27 regular 预设：
  /// 倒角折射、frost、glint、暗边都由它算，不再是手搓的半透明叠加。
  /// 因为 `Scaffold.extendBody = true`，列表会从条的下方穿过，
  /// 玻璃才采样得到真实内容。
  Widget _buildBottomComposerBar(BuildContext context) {
    final isDarkMode = Theme.of(context).brightness == Brightness.dark;
    final brightness = isDarkMode ? Brightness.dark : Brightness.light;
    // floating_control_icon
    final iconColor = isDarkMode ? Colors.white : const Color(0xFF2E2E2E);
    // 占位文案：玻璃上要能读清，浅色用黑字、深色用白字
    final hintColor = isDarkMode ? Colors.white : Colors.black;
    const barHeight = 58.0;
    const shapeRadius = 26.0;
    final radius = BorderRadius.circular(shapeRadius);

    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
        child: SizedBox(
          height: barHeight,
          child: LiquidGlassLayer(
            // iOS 27 regular 材质：倒角折射 + frost + glint + 暗边都由预设给出。
            // 58dp 高的条用默认 20/60 的倒角太陡，边缘会把正文糊成明显的放大镜，
            // 收窄到 14/40；tintAmount 0.35 兼顾通透与文字可读性。
            settings: LiquidGlassSettings.ios27Regular(
              brightness: brightness,
              tintAmount: 0.35,
            ).copyWith(
              refractionHeight: 14,
              refractionAmount: 40,
            ),
            defaultAppearance:
                LiquidGlassAppearance.ios27Regular(brightness: brightness),
            child: LiquidGlass(
              shape: const LiquidRoundedSuperellipse(
                borderRadius: shapeRadius,
              ),
              shadows: [
                BoxShadow(
                  color: isDarkMode
                      ? const Color(0x80000000)
                      : const Color(0x26000000),
                  blurRadius: 20,
                  offset: const Offset(0, 6),
                ),
              ],
              child: Material(
                color: Colors.transparent,
                child: Row(
                  children: [
                    // 左：加号 → 新建笔记
                    InkWell(
                      onTap: _showAddNoteForm,
                      borderRadius: radius,
                      splashColor: iconColor.withValues(alpha: 0.12),
                      highlightColor: iconColor.withValues(alpha: 0.06),
                      child: SizedBox(
                        width: barHeight,
                        height: barHeight,
                        child: Icon(
                          Icons.add_rounded,
                          color: iconColor,
                          size: 26,
                        ),
                      ),
                    ),
                    // 中：点击进入编辑
                    Expanded(
                      child: InkWell(
                        onTap: _showAddNoteForm,
                        splashColor: iconColor.withValues(alpha: 0.10),
                        highlightColor: iconColor.withValues(alpha: 0.05),
                        child: Container(
                          height: barHeight,
                          alignment: Alignment.centerLeft,
                          child: Text(
                            AppLocalizationsSimple.of(context)
                                    ?.noteComposerHint ??
                                '记点什么…',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 15,
                              color: hintColor,
                            ),
                          ),
                        ),
                      ),
                    ),
                    // 右：独立语音笔记入口（打开浮墨风格录音浮层）
                    InkWell(
                      onTap: _openVoiceNoteRecorder,
                      borderRadius: radius,
                      splashColor: iconColor.withValues(alpha: 0.12),
                      highlightColor: iconColor.withValues(alpha: 0.06),
                      child: SizedBox(
                        width: barHeight,
                        height: barHeight,
                        child: Icon(
                          Icons.mic_none_rounded,
                          color: iconColor.withValues(alpha: 0.75),
                          size: 22,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildSearchSummary(int count) {
    final isDarkMode = Theme.of(context).brightness == Brightness.dark;
    final l10n = AppLocalizationsSimple.of(context);
    final textColor = isDarkMode
        ? AppTheme.darkTextSecondaryColor
        : AppTheme.textSecondaryColor;
    final accentColor =
        isDarkMode ? AppTheme.primaryLightColor : AppTheme.primaryColor;

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 6),
      child: Row(
        children: [
          Icon(
            Icons.search_rounded,
            size: ResponsiveUtils.fontScaledIconSize(context, 16),
            color: accentColor,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              _searchHasMore
                  ? l10n?.searchLoadedCount(count) ?? '已显示 $count 条结果'
                  : l10n?.searchResultsCount(count) ?? '找到 $count 条结果',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: textColor,
                fontSize: ResponsiveUtils.responsiveFontSize(context, 13),
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// 搜索还没出可见结果时该显示什么。
  ///
  /// 只有确认「游标耗尽、没有在加载、没有待重试」才算真的没有结果：否则这一页
  /// 可能只是全被删除状态藏起来了，后面还有；或者续页失败、需要用户点重试。
  Widget _buildSearchPendingOrEmpty(String query) {
    // 顺序要紧：失败时游标还留着（`_searchHasMore` 仍为 true），先判失败，
    // 否则会一直显示「搜索中…」，用户连重试都点不到。
    if (_searchLoadMoreFailed) {
      return _buildSearchRetryState();
    }
    if (_searchHasMore || _isSearchLoadingMore) {
      return _buildSearchLoadingState();
    }
    return _buildSearchEmptyState(query);
  }

  /// 一条可见结果都没有、续页又失败时的重试入口。
  Widget _buildSearchRetryState() {
    final isDarkMode = Theme.of(context).brightness == Brightness.dark;
    final textColor = isDarkMode
        ? AppTheme.darkTextSecondaryColor
        : AppTheme.textSecondaryColor;

    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            AppLocalizationsSimple.of(context)?.searchFailedToLoad ??
                '加载搜索结果失败',
            style: TextStyle(
              color: textColor,
              fontSize: ResponsiveUtils.responsiveFontSize(context, 14),
            ),
          ),
          const SizedBox(height: 12),
          TextButton(
            onPressed: () => _loadMoreSearchResults(retryFailed: true),
            child: Text(
              AppLocalizationsSimple.of(context)?.retry ?? '重试',
              style: TextStyle(
                fontSize: 13,
                color: isDarkMode
                    ? AppTheme.primaryLightColor
                    : AppTheme.primaryColor,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSearchEmptyState(String query) {
    final l10n = AppLocalizationsSimple.of(context);
    final onSurface = Theme.of(context).colorScheme.onSurface;
    final illustrationWidth =
        math.min(MediaQuery.sizeOf(context).width * 0.44, 164.0);

    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SearchNotebookIllustration(width: illustrationWidth),
            const SizedBox(height: 20),
            Text(
              l10n?.noSearchResults ?? '没有找到相关笔记',
              textAlign: TextAlign.center,
              style: TextStyle(
                color: onSurface,
                fontSize: ResponsiveUtils.responsiveFontSize(context, 17),
                fontWeight: FontWeight.w600,
                height: 1.3,
                letterSpacing: 0.2,
              ),
            ),
            if (query.isNotEmpty) ...[
              const SizedBox(height: 8),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 280),
                child: Text(
                  '“$query”',
                  textAlign: TextAlign.center,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: SettingsPalette.subtitle(context),
                    fontSize: ResponsiveUtils.responsiveFontSize(context, 14),
                    height: 1.4,
                  ),
                ),
              ),
            ],
            const SizedBox(height: 8),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 300),
              child: Text(
                l10n?.searchEmptyHint ?? '输入关键词或标签，找回写下过的想法',
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: SettingsPalette.subtitle(context),
                  fontSize: ResponsiveUtils.responsiveFontSize(context, 13),
                  height: 1.55,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSearchLoadingState() {
    final isDarkMode = Theme.of(context).brightness == Brightness.dark;
    final textColor = isDarkMode
        ? AppTheme.darkTextSecondaryColor
        : AppTheme.textSecondaryColor;
    final accentColor =
        isDarkMode ? AppTheme.primaryLightColor : AppTheme.primaryColor;

    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            width: 28,
            height: 28,
            child: CircularProgressIndicator(
              strokeWidth: 2.6,
              valueColor: AlwaysStoppedAnimation<Color>(accentColor),
            ),
          ),
          const SizedBox(height: 14),
          Text(
            '搜索中...',
            style: TextStyle(
              color: textColor,
              fontSize: ResponsiveUtils.responsiveFontSize(context, 14),
              fontWeight: FontWeight.w500,
            ),
          ),
        ],
      ),
    );
  }

  // 🚀 构建加载更多指示器
  Widget _buildLoadMoreIndicator(AppProvider appProvider) {
    final isDarkMode = Theme.of(context).brightness == Brightness.dark;
    final textColor = isDarkMode
        ? AppTheme.darkTextSecondaryColor
        : AppTheme.textSecondaryColor;

    if (_canFillFilteredFeed(appProvider) &&
        !_isLoadingMore &&
        !appProvider.isLoadingMore &&
        _lastFilteredPageAttempt ==
            (appProvider.hiddenHomeTags, appProvider.loadedNotesCount)) {
      return _buildFilteredPageRetry();
    }
    // 如果还有更多数据，显示加载中
    if (appProvider.hasMoreData) {
      return Container(
        padding: const EdgeInsets.symmetric(vertical: 20),
        alignment: Alignment.center,
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            SizedBox(
              width: 16,
              height: 16,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                valueColor: AlwaysStoppedAnimation<Color>(
                  isDarkMode
                      ? AppTheme.primaryLightColor
                      : AppTheme.primaryColor,
                ),
              ),
            ),
            const SizedBox(width: 12),
            Text(
              AppLocalizationsSimple.of(context)?.loading ?? '加载中...',
              style: TextStyle(
                fontSize: 13,
                color: textColor,
              ),
            ),
          ],
        ),
      );
    }

    final loadedCount = appProvider.loadedNotesCount;

    // 没有更多数据，显示已加载全部
    if (loadedCount > 10) {
      // 只有笔记数量大于10才显示
      return Container(
        padding: const EdgeInsets.symmetric(vertical: 16),
        alignment: Alignment.center,
        child: Text(
          (AppLocalizationsSimple.of(context)?.loadedAll ?? '已加载全部 {count} 条笔记')
              .replaceAll('{count}', '$loadedCount'),
          style: TextStyle(
            fontSize: 12,
            color: textColor.withValues(alpha: 0.6),
          ),
        ),
      );
    }

    return const SizedBox.shrink();
  }

  /// 搜索结果的「加载更多 / 已加载全部」尾巴。
  ///
  /// 和信息流不一样，搜索还加载多少只认分页游标（[_searchHasMore]）：命中数
  /// 才算得准，内存里已加载的页数在这里没有意义。少于 10 条不挂这句尾巴，
  /// 免得只有三两条结果也显示「已加载全部」。
  Widget _buildSearchLoadMoreIndicator() {
    final visibleCount = _visibleSearchResultsLength();
    // 一条可见结果都没有时，尾巴不再画「加载中/已加载全部」——那种情况由
    // `_buildSearchPendingOrEmpty` 顶掉整块空态；但续页失败的重试必须留着，
    // 否则用户没有任何能点的东西。
    if (visibleCount == 0 && !_searchLoadMoreFailed) {
      return const SizedBox.shrink();
    }

    final isDarkMode = Theme.of(context).brightness == Brightness.dark;
    final textColor = isDarkMode
        ? AppTheme.darkTextSecondaryColor
        : AppTheme.textSecondaryColor;

    // 续页失败：结果留在原地，只给一个重试入口。滚动不会自动重试，避免一边
    // 翻页一边失败反复打数据库。
    if (_searchLoadMoreFailed) {
      return Container(
        padding: const EdgeInsets.symmetric(vertical: 16),
        alignment: Alignment.center,
        child: TextButton(
          onPressed: () => _loadMoreSearchResults(retryFailed: true),
          child: Text(
            AppLocalizationsSimple.of(context)?.retry ?? '重试',
            style: TextStyle(
              fontSize: 13,
              color: isDarkMode
                  ? AppTheme.primaryLightColor
                  : AppTheme.primaryColor,
            ),
          ),
        ),
      );
    }

    if (_searchHasMore || _isSearchLoadingMore) {
      return Container(
        padding: const EdgeInsets.symmetric(vertical: 20),
        alignment: Alignment.center,
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            SizedBox(
              width: 16,
              height: 16,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                valueColor: AlwaysStoppedAnimation<Color>(
                  isDarkMode
                      ? AppTheme.primaryLightColor
                      : AppTheme.primaryColor,
                ),
              ),
            ),
            const SizedBox(width: 12),
            Text(
              AppLocalizationsSimple.of(context)?.loading ?? '加载中...',
              style: TextStyle(fontSize: 13, color: textColor),
            ),
          ],
        ),
      );
    }

    final loadedCount = visibleCount;
    if (loadedCount <= 10) {
      return const SizedBox.shrink();
    }

    return Container(
      padding: const EdgeInsets.symmetric(vertical: 16),
      alignment: Alignment.center,
      child: Text(
        (AppLocalizationsSimple.of(context)?.loadedAll ?? '已加载全部 {count} 条笔记')
            .replaceAll('{count}', '$loadedCount'),
        style: TextStyle(fontSize: 12, color: textColor.withValues(alpha: 0.6)),
      ),
    );
  }
}
