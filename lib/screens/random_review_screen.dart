import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:inkpaper/l10n/app_localizations_simple.dart';
import 'package:inkpaper/models/note_model.dart';
import 'package:inkpaper/providers/app_provider.dart';
import 'package:inkpaper/services/database_service.dart';
import 'package:inkpaper/services/preferences_service.dart';
import 'package:inkpaper/services/random_review_selector_service.dart';
import 'package:inkpaper/themes/app_theme.dart';
import 'package:inkpaper/utils/pull_refresh_physics.dart';
import 'package:inkpaper/utils/snackbar_utils.dart';
import 'package:inkpaper/utils/tag_input_helper.dart';
import 'package:inkpaper/utils/tag_utils.dart' as tag_utils;
import 'package:inkpaper/widgets/note_actions_ui.dart';
import 'package:inkpaper/widgets/note_card.dart';
import 'package:inkpaper/widgets/note_editor_page.dart';
import 'package:inkpaper/widgets/on_this_day_card.dart';
import 'package:inkpaper/widgets/settings_date_range_dialog.dart';
import 'package:inkpaper/widgets/settings_icons.dart';
import 'package:inkpaper/widgets/settings_kit.dart';
import 'package:inkpaper/widgets/sidebar.dart';
import 'package:inkpaper/widgets/slide_out_row.dart';
import 'package:intl/intl.dart';
import 'package:provider/provider.dart';

class RandomReviewScreen extends StatefulWidget {
  const RandomReviewScreen({super.key});

  @override
  State<RandomReviewScreen> createState() => _RandomReviewScreenState();
}

class _RandomReviewScreenState extends State<RandomReviewScreen> {
  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();
  final Random _random = Random();

  List<Note> _reviewNotes = [];
  List<Note>? _cachedNormalNotes;
  int _cachedNotesRevision = -1;
  bool _onThisDayLoaded = false;

  /// 正在播放退场动效的行：确认删除后先滑出去，播完再真删。
  final Set<String> _leavingNoteIds = <String>{};
  final Map<String, Completer<void>> _noteExitCompleters =
      <String, Completer<void>>{};

  /// 往年同月同日的笔记，作为信息流顶部的「那年今日」卡片（与首页同款）。
  List<Note> _onThisDayNotes = const <Note>[];
  bool _onThisDayDismissed = false;

  // 回顾设置
  //
  // 时间范围只有 7 / 30 / 180 / 365 四档加自定义（自定义走日期区间选择器）。
  // 默认 365 天：早先默认 30 天，一个月里能抽的就那么几十条，翻两批之后
  // 用户看到的全是最近写的，会觉得「随机根本没随机」。选过的值会持久化，
  // 下次进来不再退回默认。
  int _reviewDays = 365;

  /// 自定义区间（含首尾两天）；非空时优先于 [_reviewDays]。
  DateTimeRange? _customRange;

  /// 每批条数。随机回顾现在是信息流：一屏一批 N 条，下拉换下一批。
  int _reviewCount = 5;

  final Set<String> _selectedTags = <String>{}; // 选中的标签集合

  @override
  void initState() {
    super.initState();

    // 先把上次的回顾设置读回来，再抽第一批——顺序反了会先按默认 30 天
    // 抽一批，紧接着又换掉，用户会看到内容闪一下。
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      await _loadReviewSettings();
      if (!mounted) {
        return;
      }
      await _loadReviewNotes();
    });
  }

  /// 读回上次保存的回顾设置（时间范围 / 条数 / 标签 / 自定义区间）。
  Future<void> _loadReviewSettings() async {
    final settings = await PreferencesService().getRandomReviewSettings();
    if (!mounted) {
      return;
    }
    final start = settings.customStart;
    final end = settings.customEnd;
    setState(() {
      _reviewDays = settings.days;
      _reviewCount = settings.count;
      _selectedTags
        ..clear()
        ..addAll(settings.tags);
      _customRange = (start != null && end != null)
          ? DateTimeRange(start: start, end: end)
          : null;
    });
  }

  /// 选择即保存。
  ///
  /// 写盘只是副作用，失败不该拦住面板交互，所以不 await；下一批抽取用的
  /// 是内存里的当前值，不受写盘快慢影响。
  void _persistReviewSettings() {
    unawaited(
      PreferencesService().saveRandomReviewSettings(
        days: _reviewDays,
        count: _reviewCount,
        tags: _selectedTags.toList(),
        customStart: _customRange?.start,
        customEnd: _customRange?.end,
      ),
    );
  }

  // 加载回顾笔记
  //
  // [excludeIds] 非空时是「换一批」：这批刚看过的先排掉再抽。
  Future<void> _loadReviewNotes({
    Set<String> excludeIds = const <String>{},
  }) async {
    final appProvider = Provider.of<AppProvider>(context, listen: false);

    // 必须查库拿全量，并按数据库 revision 缓存，换一批时不再反复全表扫库。
    // active_notes 视图已排除软删，这里再按 isNormal 去掉归档。
    final currentRevision = DatabaseService.notesRevision;
    List<Note> allNotes;
    if (_cachedNormalNotes != null && _cachedNotesRevision == currentRevision) {
      allNotes = _cachedNormalNotes!;
    } else {
      try {
        allNotes = (await appProvider.databaseService.getNotes())
            .where((note) => note.isNormal)
            .toList(growable: false);
        _cachedNormalNotes = allNotes;
        _cachedNotesRevision = DatabaseService.notesRevision;
      } on Object catch (e) {
        debugPrint('RandomReview: 全量查询失败，退回已加载的缓存: $e');
        allNotes = appProvider.notes;
      }
    }

    // 🕰️ 往年同月同日的笔记：独立成顶部的「那年今日」卡片，不占用本批名额
    var onThisDayNotes = _onThisDayNotes;
    if (!_onThisDayLoaded || _cachedNotesRevision != currentRevision) {
      try {
        onThisDayNotes = await appProvider.loadNotesOnThisDay();
        _onThisDayLoaded = true;
      } on Object catch (e) {
        debugPrint('RandomReview: 加载那年今日失败: $e');
      }
    }
    if (!mounted) {
      return;
    }

    final customRange = _customRange;
    final selectedNotes = RandomReviewSelectorService.select(
      notes: allNotes,
      reviewDays: _reviewDays,
      // 区间选择器给的是自然日，右边界要挪到次日 0 点，否则最后一天整天被排除
      customStart: customRange == null
          ? null
          : DateTime(
              customRange.start.year,
              customRange.start.month,
              customRange.start.day,
            ),
      customEnd: customRange == null
          ? null
          : DateTime(
              customRange.end.year,
              customRange.end.month,
              customRange.end.day + 1,
            ),
      reviewCount: _reviewCount,
      selectedTags: _selectedTags,
      excludeIds: excludeIds,
      random: _random,
    );

    setState(() {
      _reviewNotes = selectedNotes;
      _onThisDayNotes = onThisDayNotes;
    });
  }

  /// 换一批：整批换掉（下拉刷新与 AppBar 的「换一批」共用同一条路径）
  Future<void> _shuffleBatch() {
    return _loadReviewNotes(
      excludeIds: _reviewNotes.map((note) => note.id).toSet(),
    );
  }

  void _dismissOnThisDay() {
    setState(() {
      _onThisDayDismissed = true;
    });
  }

  /// 播放一行的退场动效，等播完（或 400ms 兜底）再返回。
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

  /// 把某条笔记的最新对象换回本批（兼容首页分页窗口之外的老笔记）。
  Future<void> _syncNoteFromProvider(String id) async {
    if (!mounted) {
      return;
    }
    final batchIndex = _reviewNotes.indexWhere((note) => note.id == id);
    if (batchIndex == -1) {
      return;
    }
    final provider = Provider.of<AppProvider>(context, listen: false);
    final fresh = provider.getNoteById(id) ??
        await provider.databaseService.getNoteById(id);
    if (fresh == null || !mounted) {
      return;
    }
    final updatedIndex = _reviewNotes.indexWhere((note) => note.id == id);
    if (updatedIndex == -1) {
      return;
    }
    _cachedNormalNotes = null;
    setState(() {
      _reviewNotes[updatedIndex] = fresh;
    });
  }

  /// 批次提示条：这一批有几条、怎么换下一批（下拉或右上角换一批）
  Widget _buildBatchHeader(BuildContext context) {
    final isDarkMode = Theme.of(context).brightness == Brightness.dark;
    final subtleColor =
        isDarkMode ? AppTheme.darkTimestampColor : AppTheme.timestampColor;
    final l10n = AppLocalizationsSimple.of(context);
    final style = TextStyle(fontSize: 13, color: subtleColor);

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
      child: Row(
        children: [
          Text('${_reviewNotes.length} ${l10n?.noteUnit ?? '条'}', style: style),
          const Spacer(),
          // 原来是「↓ 换一批」：箭头容易被读成「可以点」，但它本来就是
          // 下拉手势的提示。直接写中文，不用猜。
          Text('下拉换一批', style: style),
        ],
      ),
    );
  }

  /// 设置页的标签清单。
  ///
  /// 两个来源取并集：库里的 `tags` 字段（Memos 同步过来的标签常常只存在
  /// 这里）和正文里的 `#标签`。只看正文会少一大截，用户会以为标签丢了。
  ///
  /// 排序直接用编辑器那套「最近 + 最常用」加权分（utils/tag_input_helper），
  /// 不另立一套字典序。
  List<String> _getRankedTags() {
    final notes = _cachedNormalNotes ??
        Provider.of<AppProvider>(context, listen: false).notes;
    final entries = <TagUsageEntry>[];
    for (final note in notes) {
      final tags = <String>{
        ...note.tags,
        ...tag_utils.extractTagsFromContent(note.content),
      };
      if (tags.isEmpty) {
        continue;
      }
      entries.add((tags: tags.toList(), updatedAt: note.updatedAt));
    }
    return rankTagsByUsage(notes: entries);
  }

  // 编辑已有笔记：走全屏编辑器，卡片只留给新建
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
          if (!mounted || !context.mounted) {
            return;
          }
          // 改完原地换掉这一条，不重新抽签：整批换掉会让用户刚写的
          // 那一段从眼前消失
          await _syncNoteFromProvider(note.id);
        } on Object catch (e) {
          if (mounted && context.mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                content: Text(
                  '${AppLocalizationsSimple.of(context)?.updatingFailed ?? '更新失败'}: $e',
                ),
                backgroundColor: SettingsPalette.danger(context),
              ),
            );
          }
        }
      },
    );
  }

  // ── 回顾设置 ─────────────────────────────────────────────
  //
  // 选择即保存：没有「完成」按钮，改哪一项立刻生效，关掉面板时统一重算
  // 一批。这样用户不必猜「我改了到底存没存」。
  Future<void> _showSettingsDialog() async {
    final rankedTags = _getRankedTags();

    await showDialog<void>(
      context: context,
      builder: (dialogContext) => _ReviewSettingsDialog(
        rankedTags: rankedTags,
        initialDays: _reviewDays,
        initialCount: _reviewCount,
        initialCustomRange: _customRange,
        initialTags: _selectedTags,
        onPickTimeRange: _showTimeRangePicker,
        onPickCount: _showCountPicker,
        onChanged: (days, count, tags, customRange) {
          if (!mounted) {
            return;
          }
          setState(() {
            _reviewDays = days;
            _reviewCount = count;
            _selectedTags
              ..clear()
              ..addAll(tags);
            _customRange = customRange;
          });
          _persistReviewSettings();
        },
      ),
    );

    if (mounted) {
      await _loadReviewNotes();
    }
  }

  /// 当前时间范围的展示文案：档位写「30 天」，自定义写「10.1 – 10.20」。
  String _timeRangeLabel() {
    final range = _customRange;
    if (range == null) {
      return '$_reviewDays 天';
    }
    final format = DateFormat('M.d');
    return '${format.format(range.start)} – ${format.format(range.end)}';
  }

  /// 时间范围选择：7 / 30 / 180 / 365 天 + 自定义（日期区间选择器）。
  Future<void> _showTimeRangePicker(
    BuildContext anchor,
    void Function(int days, DateTimeRange? customRange) onSelect,
  ) async {
    const presets = <int>[7, 30, 180, 365];
    final currentIsCustom = _customRange != null;

    final choice = await showDialog<String>(
      context: anchor,
      builder: (dialogContext) => SettingsDialog(
        title: '时间范围',
        leading: IconButton(
          key: const ValueKey('review_time_range_close'),
          tooltip: MaterialLocalizations.of(dialogContext).closeButtonTooltip,
          onPressed: () => Navigator.of(dialogContext).pop(),
          icon: const SettingsIcon(SettingsGlyph.close, size: 18),
        ),
        children: [
          SettingsSection(
            children: [
              for (final days in presets)
                SettingsChoiceRow(
                  label: '$days 天',
                  leading: const SettingsIcon(SettingsGlyph.clock),
                  selected: !currentIsCustom && days == _reviewDays,
                  onTap: () => Navigator.of(dialogContext).pop('$days'),
                ),
              SettingsChoiceRow(
                label: '自定义',
                leading: const SettingsIcon(SettingsGlyph.clock),
                selected: currentIsCustom,
                preview: currentIsCustom
                    ? Text(
                        _timeRangeLabel(),
                        style: TextStyle(
                          fontSize: 12.5,
                          height: 1.35,
                          color: SettingsPalette.value(dialogContext),
                        ),
                      )
                    : null,
                onTap: () => Navigator.of(dialogContext).pop('custom'),
              ),
            ],
          ),
        ],
      ),
    );

    if (!mounted || !anchor.mounted || choice == null) {
      return;
    }

    if (choice == 'custom') {
      final now = DateTime.now();
      final picked = await showSettingsDateRangePicker(
        context: anchor,
        firstDate: DateTime(now.year - 5),
        lastDate: now,
        initialDateRange: _customRange ??
            DateTimeRange(
              start: now.subtract(const Duration(days: 30)),
              end: now,
            ),
        title: '选择回顾日期范围',
      );
      if (picked == null || !mounted || !anchor.mounted) {
        return;
      }
      onSelect(_reviewDays, picked);
      return;
    }

    onSelect(int.parse(choice), null);
  }

  /// 每批笔记数量：点选即保存。
  Future<void> _showCountPicker(
    BuildContext anchor,
    int currentValue,
    void Function(int) onSelect,
  ) async {
    final options = [1, 5, 10, 20, 30, 50, 100];
    final l10n = AppLocalizationsSimple.of(anchor);

    await showDialog<void>(
      context: anchor,
      builder: (dialogContext) => SettingsDialog(
        title: '选择笔记数量',
        leading: IconButton(
          key: const ValueKey('review_count_close'),
          tooltip: MaterialLocalizations.of(dialogContext).closeButtonTooltip,
          onPressed: () => Navigator.of(dialogContext).pop(),
          icon: const SettingsIcon(SettingsGlyph.close, size: 18),
        ),
        children: [
          SettingsSection(
            children: [
              for (final count in options)
                SettingsChoiceRow(
                  label: '$count ${l10n?.noteUnit ?? '条'}',
                  leading: const SettingsIcon(SettingsGlyph.draft),
                  selected: count == currentValue,
                  onTap: () {
                    onSelect(count);
                    Navigator.of(dialogContext).pop();
                  },
                ),
            ],
          ),
        ],
      ),
    );
  }

  // 打开侧边栏
  void _openDrawer() {
    _scaffoldKey.currentState?.openDrawer();
  }

  @override
  Widget build(BuildContext context) {
    final isDarkMode = Theme.of(context).brightness == Brightness.dark;
    final backgroundColor =
        isDarkMode ? AppTheme.darkBackgroundColor : AppTheme.backgroundColor;
    final textColor =
        isDarkMode ? AppTheme.darkTextPrimaryColor : Colors.black87;
    final secondaryTextColor = isDarkMode ? Colors.grey[400] : Colors.grey[600];

    // 侧边栏由DesktopLayout处理

    return Scaffold(
      key: _scaffoldKey,
      backgroundColor: backgroundColor,
      drawer: const Sidebar(),
      drawerEdgeDragWidth: MediaQuery.sizeOf(context).width * 0.2,
      appBar: AppBar(
        backgroundColor: backgroundColor,
        elevation: 0,
        scrolledUnderElevation: 0,
        surfaceTintColor: Colors.transparent,
        automaticallyImplyLeading: false,
        leading: AppBarNavButton.menu(
          context,
          tooltip: '菜单',
          onPressed: _openDrawer,
        ),
        centerTitle: true,
        title: Text(
          AppLocalizationsSimple.of(context)?.randomReviewTitle ?? '随机回顾',
          style: TextStyle(
            color: textColor,
            fontWeight: FontWeight.w600,
            fontSize: 18,
          ),
        ),
        actions: [
          // 换一批只走下拉手势（列表顶部的提示条已经写明「下拉换一批」），
          // 右上角再放一个 shuffle 按钮是重复的第二入口，删掉。
          SettingsActionButton(
            glyph: SettingsGlyph.settings,
            tooltip:
                AppLocalizationsSimple.of(context)?.reviewSettings ?? '回顾设置',
            onPressed: _showSettingsDialog,
          ),
          const SizedBox(width: 12),
        ],
      ),
      body: Selector<AppProvider, bool>(
        selector: (_, provider) => provider.isLoading,
        builder: (context, isLoading, _) {
          if (isLoading) {
            return const Center(
              child: CircularProgressIndicator(),
            );
          }

          final hasOnThisDay =
              !_onThisDayDismissed && _onThisDayNotes.isNotEmpty;

          if (_reviewNotes.isEmpty && !hasOnThisDay) {
            // 空态也要能下拉重试，所以不能直接给一个 Center
            return RefreshIndicator(
              onRefresh: _loadReviewNotes,
              color: AppTheme.primaryColor,
              child: LayoutBuilder(
                builder: (context, constraints) => SingleChildScrollView(
                  physics: const PullRefreshPhysics(
                    parent: AlwaysScrollableScrollPhysics(),
                  ),
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      minHeight: constraints.maxHeight,
                    ),
                    child: Center(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(
                            Icons.event_note,
                            size: 80,
                            color: isDarkMode
                                ? Colors.grey.shade700
                                : Colors.grey.shade300,
                          ),
                          const SizedBox(height: 16),
                          Text(
                            AppLocalizationsSimple.of(context)
                                    ?.noNotesToReview ??
                                '没有可回顾的笔记',
                            style: TextStyle(
                              fontSize: 16,
                              color: secondaryTextColor,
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

          // 信息流：和首页同一套卡片（NoteCard，12dp 圆角、左右 12、间距 8），
          // 使用 ListView.builder 按需构建，避免大批量抽签首帧全量实例化。
          final hasBatchHeader = _reviewNotes.isNotEmpty;
          final headerOffset =
              (hasBatchHeader ? 1 : 0) + (hasOnThisDay ? 1 : 0);
          return RefreshIndicator(
            onRefresh: _shuffleBatch,
            color: AppTheme.primaryColor,
            child: ListView.builder(
              physics: const PullRefreshPhysics(
                parent: AlwaysScrollableScrollPhysics(),
              ),
              padding: const EdgeInsets.only(top: 4, bottom: 96),
              itemCount: headerOffset + _reviewNotes.length,
              itemBuilder: (context, index) {
                var cursor = 0;
                if (hasBatchHeader) {
                  if (index == cursor) {
                    return _buildBatchHeader(context);
                  }
                  cursor++;
                }
                if (hasOnThisDay) {
                  if (index == cursor) {
                    return OnThisDayCard(
                      notes: _onThisDayNotes,
                      onClose: _dismissOnThisDay,
                      onOpenNote: (note) => context.push('/note/${note.id}'),
                    );
                  }
                  cursor++;
                }
                final note = _reviewNotes[index - cursor];
                return SlideOutRow(
                  key: ValueKey('review_exit_${note.id}'),
                  leaving: _leavingNoteIds.contains(note.id),
                  onExited: () => _handleNoteExitFinished(note.id),
                  child: NoteCard(
                    key: ValueKey('review_${note.id}'),
                    note: note,
                    playDeleteExit: () => _playNoteExit(note.id),
                    onEdit: () => _showEditNoteForm(note),
                    // 卡片内的编辑/置顶不重新抽签，只把这一个对象换成新的，
                    // 否则刚改完的内容会被下一批顶掉
                    onNoteUpdated: () =>
                        unawaited(_syncNoteFromProvider(note.id)),
                    onDelete: () {
                      // 与首页、详情页同一条删除路径：二次确认 + 行退出
                      NoteActionsUi.deleteNote(
                        context: context,
                        note: note,
                        playExit: () => _playNoteExit(note.id),
                        onDeleted: () {
                          _cachedNormalNotes = null;
                          setState(() {
                            _reviewNotes.removeWhere((n) => n.id == note.id);
                            _leavingNoteIds.remove(note.id);
                            _noteExitCompleters.remove(note.id)?.complete();
                          });
                        },
                      );
                    },
                    onPin: () async {
                      final appProvider = context.read<AppProvider>();
                      final willPin = !note.isPinned;
                      await appProvider.togglePinStatus(note);
                      await _syncNoteFromProvider(note.id);
                      if (!context.mounted) {
                        return;
                      }
                      SnackBarUtils.showSuccess(
                        context,
                        willPin
                            ? (AppLocalizationsSimple.of(context)?.pinned ??
                                '已置顶')
                            : (AppLocalizationsSimple.of(context)?.unpinned ??
                                '已取消置顶'),
                      );
                    },
                  ),
                );
              },
            ),
          );
        },
      ),
    );
  }
}

// ── 回顾设置弹层 ─────────────────────────────────────────
//
// 搜索控制器与草稿都由这个 StatefulWidget 持有：弹窗退场动画期间文本框
// 仍在树上，控制器不能跟着 showDialog 的 Future 提前释放。
class _ReviewSettingsDialog extends StatefulWidget {
  const _ReviewSettingsDialog({
    required this.rankedTags,
    required this.initialDays,
    required this.initialCount,
    required this.initialCustomRange,
    required this.initialTags,
    required this.onPickTimeRange,
    required this.onPickCount,
    required this.onChanged,
  });

  final List<String> rankedTags;
  final int initialDays;
  final int initialCount;
  final DateTimeRange? initialCustomRange;
  final Set<String> initialTags;
  final Future<void> Function(
    BuildContext anchor,
    void Function(int days, DateTimeRange? customRange) onSelect,
  ) onPickTimeRange;
  final Future<void> Function(
    BuildContext anchor,
    int currentValue,
    void Function(int) onSelect,
  ) onPickCount;
  final void Function(
    int days,
    int count,
    Set<String> tags,
    DateTimeRange? customRange,
  ) onChanged;

  @override
  State<_ReviewSettingsDialog> createState() => _ReviewSettingsDialogState();
}

class _ReviewSettingsDialogState extends State<_ReviewSettingsDialog> {
  late int _days;
  late int _count;
  late final Set<String> _tags;
  DateTimeRange? _customRange;
  late final TextEditingController _searchController;
  String _searchText = '';

  @override
  void initState() {
    super.initState();
    _days = widget.initialDays;
    _count = widget.initialCount;
    _tags = Set<String>.from(widget.initialTags);
    _customRange = widget.initialCustomRange;
    _searchController = TextEditingController();
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  void _commit(VoidCallback change) {
    setState(change);
    widget.onChanged(_days, _count, _tags, _customRange);
  }

  String get _timeRangeLabel {
    final range = _customRange;
    if (range == null) {
      return '$_days 天';
    }
    final format = DateFormat('M.d');
    return '${format.format(range.start)} – ${format.format(range.end)}';
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizationsSimple.of(context);
    final query = _searchText.trim().toLowerCase();
    final visibleTags = query.isEmpty
        ? widget.rankedTags
        : widget.rankedTags
            .where((tag) => tag.toLowerCase().contains(query))
            .toList();

    return SettingsDialog(
      title: l10n?.reviewSettings ?? '回顾设置',
      leading: IconButton(
        key: const ValueKey('review_settings_close'),
        tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
        onPressed: () => Navigator.of(context).pop(),
        icon: const SettingsIcon(SettingsGlyph.close, size: 18),
      ),
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 0, 4, 0),
          child: Text(
            '选择即保存，关闭后按新范围抽一批',
            style: TextStyle(
              fontSize: 12.5,
              height: 1.4,
              color: SettingsPalette.subtitle(context),
            ),
          ),
        ),
        SettingsSection(
          children: [
            SettingsRow(
              title: '时间范围',
              glyph: SettingsGlyph.clock,
              value: _timeRangeLabel,
              onTap: () => widget.onPickTimeRange(
                context,
                (days, customRange) {
                  _commit(() {
                    _days = days;
                    _customRange = customRange;
                  });
                },
              ),
            ),
            SettingsRow(
              title: '笔记数量',
              glyph: SettingsGlyph.draft,
              value: '$_count ${l10n?.noteUnit ?? '条'}',
              onTap: () => widget.onPickCount(
                context,
                _count,
                (value) => _commit(() => _count = value),
              ),
            ),
          ],
        ),
        if (widget.rankedTags.isNotEmpty)
          SettingsSection(
            title: '标签筛选',
            trailing: Text(
              _tags.isEmpty ? '全部' : '已选 ${_tags.length} 个',
            ),
            divided: false,
            children: [
              SettingsField(
                label: '搜索标签',
                hint: '输入标签名',
                prefixGlyph: SettingsGlyph.search,
                controller: _searchController,
                onChanged: (value) {
                  setState(() => _searchText = value);
                },
              ),
              if (visibleTags.isEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(4, 6, 4, 4),
                  child: Text(
                    '没有匹配的标签',
                    style: TextStyle(
                      fontSize: 13,
                      color: SettingsPalette.subtitle(context),
                    ),
                  ),
                )
              else
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 240),
                  child: SingleChildScrollView(
                    primary: false,
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(4, 0, 4, 4),
                      child: Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        children: [
                          for (final tag in visibleTags)
                            SettingsFilterChip(
                              label: '#$tag',
                              selected: _tags.contains(tag),
                              onTap: () => _commit(() {
                                if (!_tags.remove(tag)) {
                                  _tags.add(tag);
                                }
                              }),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
            ],
          ),
      ],
    );
  }
}
