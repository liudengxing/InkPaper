import 'package:flutter/material.dart';
import 'package:inkpaper/l10n/app_localizations_simple.dart';
import 'package:inkpaper/models/note_model.dart';
import 'package:inkpaper/themes/app_theme.dart';
import 'package:inkpaper/utils/text_style_helper.dart';
import 'package:intl/intl.dart' show DateFormat;

class Heatmap extends StatefulWidget {
  const Heatmap({
    required this.notes,
    super.key,
    this.cellColor,
    this.activeColor = AppTheme.primaryColor,
    this.totalNotes,
    this.precomputedStats,
  });
  final List<Note> notes;
  final Color? cellColor;
  final Color activeColor;

  /// 全库笔记数（数据库 COUNT）。首页是分页加载的，`notes` 可能只有首屏
  /// 的几十条，直接用 `notes.length` 会把「笔记数」显示成 50。
  final int? totalNotes;

  /// 预先从轻量 SQL 投影汇总好的全库统计摘要（可选）。
  /// 传入且命中当日日期键时，热力图无需遍历全库 `Note` 也不必在内存常驻全量笔记。
  final HeatmapStatsSummary? precomputedStats;

  @override
  State<Heatmap> createState() => _HeatmapState();
}

// 统计信息卡片 - 简化版
class _StatCardWidget extends StatelessWidget {
  const _StatCardWidget({
    required this.label,
    required this.value,
    required this.isDarkMode,
    required this.primaryColor,
  });
  final String label;
  final String value;
  final bool isDarkMode;
  final Color primaryColor;

  @override
  Widget build(BuildContext context) => Expanded(
        child: Padding(
          // flomo 风格：统计数字直接排在背景上，不再套浅色底块
          padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 4),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                value,
                style: AppTextStyles.bodyMedium(
                  context,
                  fontWeight: FontWeight.w600,
                  color: isDarkMode
                      ? AppTheme.darkTextPrimaryColor
                      : AppTheme.textPrimaryColor,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                label,
                style: AppTextStyles.custom(
                  context,
                  10,
                  color: isDarkMode
                      ? AppTheme.darkTextSecondaryColor.withValues(alpha: 0.8)
                      : AppTheme.textSecondaryColor,
                ),
              ),
            ],
          ),
        ),
      );
}

/// 侧边栏热力图用的轻量统计摘要（全库千条笔记仅占数 KB，替代全量 `List<Note>` 常驻内存）。
class HeatmapStatsSummary {
  const HeatmapStatsSummary({
    required this.totalWords,
    required this.totalDays,
    required this.todayWords,
    required this.todayNotes,
    required this.todayTags,
    required this.allDailyCounts,
    this.todayKey = -1,
  });

  /// 从 `DatabaseService.getHeatmapStatRows` 的轻量结果集汇总热力图统计。
  factory HeatmapStatsSummary.fromStatRows(
    List<Map<String, Object?>> rows, {
    required int todayKey,
    Set<String> excludedIds = const <String>{},
  }) {
    var totalWords = 0;
    var todayWords = 0;
    var todayNotes = 0;
    final todayTagSet = <String>{};
    final allDailyCounts = <int, int>{};

    for (final row in rows) {
      final id = row['id'] as String?;
      if (id != null && excludedIds.contains(id)) {
        continue;
      }
      final createdAt = row['createdAt'] as String?;
      if (createdAt == null || createdAt.isEmpty) {
        continue;
      }
      final dayKey = _parseDayKey(createdAt);
      if (dayKey == null) {
        continue;
      }
      final contentLen = (row['contentLen'] as num?)?.toInt() ?? 0;
      totalWords += contentLen;
      allDailyCounts[dayKey] = (allDailyCounts[dayKey] ?? 0) + 1;
      if (dayKey == todayKey) {
        todayNotes++;
        final todayContent = row['todayContent'] as String? ?? '';
        if (todayContent.isNotEmpty) {
          todayWords += _HeatmapState._getActualWordCount(todayContent);
        }
        final rawTags = row['todayTags'] as String? ?? '';
        if (rawTags.isNotEmpty) {
          todayTagSet.addAll(rawTags.split(','));
        }
      }
    }

    return HeatmapStatsSummary(
      totalWords: totalWords,
      totalDays: allDailyCounts.length,
      todayWords: todayWords,
      todayNotes: todayNotes,
      todayTags: todayTagSet.length,
      allDailyCounts: allDailyCounts,
      todayKey: todayKey,
    );
  }

  final int totalWords;
  final int totalDays;
  final int todayWords;
  final int todayNotes;
  final int todayTags;
  final int todayKey;

  /// 全量笔记按整型日期键 `y * 10000 + m * 100 + d` 统计的每日条数。
  final Map<int, int> allDailyCounts;

  static int dayKeyOf(DateTime dt) => dt.year * 10000 + dt.month * 100 + dt.day;

  /// 从 SQLite `createdAt` 字符串提取本地日期键。
  /// 本地无时区后缀的标准 ISO 字符串直接切年月日，零 `DateTime.parse` 时区查询开销；
  /// 仅含 `Z` 或显式时区偏移的导入记录走 `DateTime.tryParse(...).toLocal()`。
  static int? _parseDayKey(String raw) {
    if (raw.length >= 10) {
      final hasTz = raw.endsWith('Z') ||
          raw.endsWith('z') ||
          (raw.length > 10 &&
              (raw.indexOf('+', 10) >= 0 || raw.indexOf('-', 10) >= 0));
      if (!hasTz) {
        final y = int.tryParse(raw.substring(0, 4));
        final m = int.tryParse(raw.substring(5, 7));
        final d = int.tryParse(raw.substring(8, 10));
        if (y != null && m != null && d != null) {
          return y * 10000 + m * 100 + d;
        }
      }
    }
    final parsed = DateTime.tryParse(raw);
    return parsed == null ? null : dayKeyOf(parsed.toLocal());
  }
}

class _HeatmapState extends State<Heatmap> {
  // 每页展示的自然月数：三个月窗口
  static const int _monthsPerPage = 3;
  static const double _cellGap = 2.0;

  static final RegExp _mdImageRegex = RegExp(r'!\[([^\]]*)\]\([^\)]+\)');
  static final RegExp _mdLinkRegex = RegExp(r'\[([^\]]+)\]\([^\)]+\)');
  static final RegExp _mdCodeBlockRegex = RegExp(r'`{3}[\s\S]*?`{3}');
  static final RegExp _mdInlineCodeRegex = RegExp('`[^`]+`');
  static final RegExp _mdSymbolRegex = RegExp(r'[*_~#>\-\[\]\(\)]');
  static final RegExp _punctAndSpaceRegex =
      RegExp(r'''[，。！？；：、""''《》【】（）,.!?;:"'\s]''');

  static int _dayKeyOf(DateTime dt) =>
      dt.year * 10000 + dt.month * 100 + dt.day;

  // 0 = 最近一页，1 = 再往前翻一页
  int _pageOffset = 0;

  List<Note>? _cachedNotesRef;
  int _cachedNotesLength = -1;
  int _cachedTodayKey = -1;
  HeatmapStatsSummary? _cachedStats;

  // 获取本地化的日期格式
  DateFormat _getDateFormat(bool isZh) =>
      isZh ? DateFormat('yyyy年M月') : DateFormat('MMMM yyyy', 'en_US');

  DateFormat _getFullDateFormat(bool isZh) =>
      isZh ? DateFormat('yyyy年MM月dd日') : DateFormat('MMM dd, yyyy', 'en_US');

  DateFormat _getMonthShortFormat() => DateFormat('MMM', 'en_US');

  // 热力图颜色定义 - 从浅到深
  static const List<Color> lightModeColors = [
    Color(0xFFEBEDF0), // 灰色 - 无活动
    Color(0xFFE3F5E8), // 非常浅的绿色 - 级别1
    Color(0xFFCCECD4), // 浅绿色 - 级别2
    Color(0xFFA8DFBA), // 中浅绿色 - 级别3
    Color(0xFF7ECDA0), // 中绿色 - 级别4
  ];

  // 深色模式下的热力图颜色
  static const List<Color> darkModeColors = [
    Color(0xFF2C2C2C), // 深灰色 - 无活动
    Color(0xFF1A3B2D), // 非常深的绿色 - 级别1
    Color(0xFF204836), // 深绿色 - 级别2
    Color(0xFF275C42), // 中深绿色 - 级别3
    Color(0xFF306E4F), // 中绿色 - 级别4
  ];

  // 区间末尾（含）：最近一页是今天，往前翻按整页（3 个自然月）回退
  DateTime get _rangeEnd {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    if (_pageOffset == 0) {
      return today;
    }
    // 上一页的最后一天 = 当前月往前 (offset*3 - 1) 个月的月末
    return DateTime(
      today.year,
      today.month - _pageOffset * _monthsPerPage + 1,
      0,
    );
  }

  // 区间起始：末尾往前推 3 个自然月，再对齐到周一（列 = 周，行 = 周一…周日）
  DateTime get _rangeStart {
    final end = _rangeEnd;
    final firstOfMonth = DateTime(end.year, end.month - (_monthsPerPage - 1));
    return firstOfMonth.subtract(Duration(days: firstOfMonth.weekday - 1));
  }

  int get _weekCount {
    final days = _rangeEnd.difference(_rangeStart).inDays + 1;
    return (days / 7).ceil();
  }

  // 不能再往未来翻
  bool get _canGoNext => _pageOffset > 0;

  void _previousPage() {
    setState(() {
      _pageOffset++;
    });
  }

  void _nextPage() {
    if (_canGoNext) {
      setState(() {
        _pageOffset--;
      });
    }
  }

  // 单遍扫描汇总所有统计与按日计数，并按 `(notes 引用, 长度, 当日日期键)` 缓存。
  // 若外部已传入命中当日的轻量预计算摘要（侧边栏路径），直接 O(1) 复用。
  HeatmapStatsSummary _ensureStats(int todayKey) {
    final precomputed = widget.precomputedStats;
    if (precomputed != null && precomputed.todayKey == todayKey) {
      return precomputed;
    }

    final notes = widget.notes;
    final cached = _cachedStats;
    if (cached != null &&
        identical(_cachedNotesRef, notes) &&
        _cachedNotesLength == notes.length &&
        _cachedTodayKey == todayKey) {
      return cached;
    }

    var totalWords = 0;
    var todayWords = 0;
    var todayNotes = 0;
    final todayTagSet = <String>{};
    final allDailyCounts = <int, int>{};

    for (final note in notes) {
      totalWords += note.content.length;
      final dayKey = _dayKeyOf(note.createdAt);
      allDailyCounts[dayKey] = (allDailyCounts[dayKey] ?? 0) + 1;
      if (dayKey == todayKey) {
        todayNotes++;
        todayWords += _getActualWordCount(note.content);
        todayTagSet.addAll(note.tags);
      }
    }

    final stats = HeatmapStatsSummary(
      totalWords: totalWords,
      totalDays: allDailyCounts.length,
      todayWords: todayWords,
      todayNotes: todayNotes,
      todayTags: todayTagSet.length,
      allDailyCounts: allDailyCounts,
      todayKey: todayKey,
    );
    _cachedNotesRef = notes;
    _cachedNotesLength = notes.length;
    _cachedTodayKey = todayKey;
    _cachedStats = stats;
    return stats;
  }

  // 🎯 大厂标准：只统计实际文字（去除Markdown语法、标点、空格）
  static int _getActualWordCount(String content) {
    if (content.isEmpty) {
      return 0;
    }

    var cleaned = content;

    // 移除Markdown语法
    cleaned = cleaned.replaceAll(_mdImageRegex, ''); // 图片
    cleaned = cleaned.replaceAll(_mdLinkRegex, r'$1'); // 链接，保留文字
    cleaned = cleaned.replaceAll(_mdCodeBlockRegex, ''); // 代码块
    cleaned = cleaned.replaceAll(_mdInlineCodeRegex, ''); // 行内代码
    cleaned = cleaned.replaceAll(_mdSymbolRegex, ''); // 符号

    // 移除标点符号和空白字符
    cleaned = cleaned.replaceAll(_punctAndSpaceRegex, '');

    // 返回纯文字字符数
    return cleaned.length;
  }

  // 格式化数字（大于1000时显示为k）
  String _formatNumber(int number) {
    if (number >= 1000) {
      return '${(number / 1000).toStringAsFixed(1)}k';
    }
    return number.toString();
  }

  @override
  Widget build(BuildContext context) {
    // 获取当前主题模式
    final isDarkMode = Theme.of(context).brightness == Brightness.dark;
    final textColor =
        isDarkMode ? AppTheme.darkTextPrimaryColor : AppTheme.textPrimaryColor;
    final secondaryTextColor = isDarkMode
        ? AppTheme.darkTextSecondaryColor
        : AppTheme.textSecondaryColor;
    final primaryColor =
        isDarkMode ? AppTheme.primaryLightColor : AppTheme.primaryColor;
    final l10n = AppLocalizationsSimple.of(context);
    final isZh = l10n?.locale.languageCode == 'zh';
    final rangeDateFormat = _getDateFormat(isZh);
    final fullDateFormat = _getFullDateFormat(isZh);
    final monthShortFormat = isZh ? null : _getMonthShortFormat();

    final now = DateTime.now();
    final todayKey = _dayKeyOf(now);
    final stats = _ensureStats(todayKey);
    final start = _rangeStart;
    final end = _rangeEnd;
    final startKey = _dayKeyOf(start);
    final endKey = _dayKeyOf(end);
    var maxCount = 0;
    for (final entry in stats.allDailyCounts.entries) {
      if (entry.key >= startKey &&
          entry.key <= endKey &&
          entry.value > maxCount) {
        maxCount = entry.value;
      }
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // 总体统计卡片 - 清晰版
        Row(
          children: [
            _StatCardWidget(
              label: l10n?.totalWords ?? '总字数',
              value: _formatNumber(stats.totalWords),
              isDarkMode: isDarkMode,
              primaryColor: primaryColor,
            ),
            const SizedBox(width: 4),
            _StatCardWidget(
              label: l10n?.totalNotes ?? '笔记数',
              value: _formatNumber(widget.totalNotes ?? widget.notes.length),
              isDarkMode: isDarkMode,
              primaryColor: primaryColor,
            ),
            const SizedBox(width: 4),
            _StatCardWidget(
              label: l10n?.totalDays ?? '记录天数',
              value: _formatNumber(stats.totalDays),
              isDarkMode: isDarkMode,
              primaryColor: primaryColor,
            ),
          ],
        ),
        const SizedBox(height: 8),

        // 月份标题和切换按钮
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            // 左箭头按钮
            Material(
              color: Colors.transparent,
              child: InkWell(
                borderRadius: BorderRadius.circular(8),
                onTap: _previousPage,
                child: Container(
                  padding: const EdgeInsets.all(6),
                  decoration: BoxDecoration(
                    color: isDarkMode
                        ? Colors.white.withValues(alpha: 0.05)
                        : Colors.black.withValues(alpha: 0.03),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Icon(
                    Icons.chevron_left,
                    size: 16,
                    color: primaryColor,
                  ),
                ),
              ),
            ),

            // 区间标题（半年窗口，例如「2026年5月 - 2026年10月」）
            Flexible(
              child: Text(
                _rangeLabel(rangeDateFormat, start, end),
                textAlign: TextAlign.center,
                style: AppTextStyles.labelSmall(
                  context,
                  fontWeight: FontWeight.w600,
                  color: textColor,
                ),
              ),
            ),

            // 右箭头按钮
            Material(
              color: Colors.transparent,
              child: InkWell(
                borderRadius: BorderRadius.circular(8),
                onTap: _canGoNext ? _nextPage : null,
                child: Container(
                  padding: const EdgeInsets.all(6),
                  decoration: BoxDecoration(
                    color: _canGoNext
                        ? (isDarkMode
                            ? Colors.white.withValues(alpha: 0.05)
                            : Colors.black.withValues(alpha: 0.03))
                        : (isDarkMode
                            ? Colors.white.withValues(alpha: 0.02)
                            : Colors.black.withValues(alpha: 0.01)),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Icon(
                    Icons.chevron_right,
                    size: 16,
                    color: _canGoNext
                        ? primaryColor
                        : (isDarkMode
                            ? Colors.white.withValues(alpha: 0.2)
                            : Colors.black.withValues(alpha: 0.2)),
                  ),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),

        // 热力图网格：列 = 周，行 = 周一…周日（flomo / GitHub 式连续时间轴）。
        // 26 列铺满抽屉宽度后单格约 11dp，比「一个月 7 列」的小得多。
        LayoutBuilder(
          builder: (context, constraints) {
            const weekdayLabelWidth = 16.0;
            final columns = _weekCount;
            final gridWidth = constraints.maxWidth - weekdayLabelWidth;
            // 13 列时格宽约 22dp；上限给到 26 保证仍然铺满，不回到留白状态
            final cell = ((gridWidth - _cellGap * (columns - 1)) / columns)
                .clamp(7.0, 26.0);

            DateTime dateAt(int week, int weekday) => start.add(
                  Duration(days: week * 7 + weekday),
                );

            // 月份标签：某一列的周一跨入新月份时，在这列上方标一次。
            // 标签比格子宽，必须用 Stack 绝对定位 —— 放进 Row 会把行撑爆。
            final monthLabels = <int, String>{};
            var lastMonthKey = '';
            final startIsMonthStart = start.day == 1;
            for (var week = 0; week < columns; week++) {
              final first = dateAt(week, 0);
              final key = '${first.year}-${first.month}';
              if (key == lastMonthKey) {
                continue;
              }
              lastMonthKey = key;
              // 起始月只占了半周时不标，保证顶部只出现 3 个月份
              if (week == 0 && !startIsMonthStart) {
                continue;
              }
              monthLabels[week] =
                  isZh ? '${first.month}月' : monthShortFormat!.format(first);
            }

            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // 月份标签行
                SizedBox(
                  height: 12,
                  child: Row(
                    children: [
                      const SizedBox(width: weekdayLabelWidth),
                      Expanded(
                        child: Stack(
                          clipBehavior: Clip.none,
                          children: [
                            for (final entry in monthLabels.entries)
                              Positioned(
                                left: entry.key * (cell + _cellGap),
                                top: 0,
                                child: Text(
                                  entry.value,
                                  maxLines: 1,
                                  softWrap: false,
                                  style: AppTextStyles.custom(
                                    context,
                                    8,
                                    color: secondaryTextColor.withValues(
                                      alpha: 0.7,
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 4),

                // 7 行 × N 列
                for (var weekday = 0; weekday < 7; weekday++)
                  Row(
                    children: [
                      SizedBox(
                        width: weekdayLabelWidth,
                        height: cell + _cellGap,
                        child: weekday.isEven
                            ? Text(
                                const [
                                  '一',
                                  '二',
                                  '三',
                                  '四',
                                  '五',
                                  '六',
                                  '日',
                                ][weekday],
                                style: AppTextStyles.custom(
                                  context,
                                  8,
                                  color:
                                      secondaryTextColor.withValues(alpha: 0.6),
                                ),
                              )
                            : null,
                      ),
                      for (var week = 0; week < columns; week++)
                        Padding(
                          padding: EdgeInsets.only(
                            right: week == columns - 1 ? 0 : _cellGap,
                            bottom: weekday == 6 ? 0 : _cellGap,
                          ),
                          child: SizedBox(
                            width: cell,
                            height: cell,
                            child: _buildHeatCell(
                              date: dateAt(week, weekday),
                              dailyCounts: stats.allDailyCounts,
                              maxCount: maxCount,
                              isDarkMode: isDarkMode,
                              inRange: !dateAt(week, weekday).isAfter(end),
                              fullDateFormat: fullDateFormat,
                              l10n: l10n,
                            ),
                          ),
                        ),
                    ],
                  ),
              ],
            );
          },
        ),

        // 添加颜色说明
        const SizedBox(height: 6),
        Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            Text(
              '${AppLocalizationsSimple.of(context)?.activityLevel ?? '活跃度'}: ',
              style: AppTextStyles.custom(
                context,
                8,
                color: secondaryTextColor.withValues(alpha: 0.6),
              ),
            ),
            ...List.generate(4, (index) {
              final colors = isDarkMode ? darkModeColors : lightModeColors;
              return Container(
                width: 7,
                height: 7,
                margin: const EdgeInsets.symmetric(horizontal: 1.2),
                decoration: BoxDecoration(
                  color: colors[index + 1],
                  borderRadius: BorderRadius.circular(2),
                ),
              );
            }),
          ],
        ),

        // 今日统计卡片 - 清晰版
        const SizedBox(height: 8),
        Row(
          children: [
            _StatCardWidget(
              label: l10n?.todayWords ?? '今日字数',
              value: _formatNumber(stats.todayWords),
              isDarkMode: isDarkMode,
              primaryColor: primaryColor,
            ),
            const SizedBox(width: 4),
            _StatCardWidget(
              label: l10n?.todayNewNotes ?? '活跃笔记',
              value: _formatNumber(stats.todayNotes),
              isDarkMode: isDarkMode,
              primaryColor: primaryColor,
            ),
            const SizedBox(width: 4),
            _StatCardWidget(
              label: l10n?.todayNewTags ?? '活跃标签',
              value: _formatNumber(stats.todayTags),
              isDarkMode: isDarkMode,
              primaryColor: primaryColor,
            ),
          ],
        ),
      ],
    );
  }

  /// 区间标题：与顶部月份标签保持一致，起始月残缺时从下一个整月算起。
  String _rangeLabel(DateFormat format, DateTime rangeStart, DateTime end) {
    var start = rangeStart;
    if (start.day != 1) {
      start = DateTime(start.year, start.month + 1);
    }
    if (start.year == end.year && start.month == end.month) {
      return format.format(end);
    }
    return '${format.format(start)} - ${format.format(end)}';
  }

  /// 单个热力格（A-11：从 GridView.builder 的 itemBuilder 抽出，供 Row/Column 复用）
  Widget _buildHeatCell({
    required DateTime date,
    required Map<int, int> dailyCounts,
    required int maxCount,
    required bool isDarkMode,
    required bool inRange,
    required DateFormat fullDateFormat,
    required AppLocalizationsSimple? l10n,
  }) {
    final count = dailyCounts[_dayKeyOf(date)] ?? 0;

    return Tooltip(
      message:
          '${fullDateFormat.format(date)}: ${l10n?.notesCountFormatted(count) ?? '$count 条笔记'}',
      child: Center(
        child: Container(
          decoration: BoxDecoration(
            color: inRange
                ? _getHeatmapColor(count, maxCount, isDarkMode)
                : (widget.cellColor ??
                        (isDarkMode ? darkModeColors[0] : lightModeColors[0]))
                    .withValues(alpha: 0.3),
            borderRadius: BorderRadius.circular(3), // 小方格圆角
          ),
        ),
      ),
    );
  }

  Color _getHeatmapColor(int count, int maxCount, bool isDarkMode) {
    final colors = isDarkMode ? darkModeColors : lightModeColors;

    // 无活动返回灰色
    if (count == 0) {
      return widget.cellColor ?? colors[0];
    }

    // 计算颜色级别
    int level;
    if (maxCount <= 1) {
      // 如果最大值是1，则直接使用第一个颜色
      level = 1;
    } else if (count == maxCount) {
      // 如果是最大值，使用最深的颜色
      level = colors.length - 1;
    } else {
      // 使用线性比例计算颜色级别
      final ratio = count / maxCount;
      level = (ratio * (colors.length - 2)).round() + 1;
    }

    // 确保级别在有效范围内
    level = level.clamp(1, colors.length - 1);
    return colors[level];
  }
}
