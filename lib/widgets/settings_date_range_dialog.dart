import 'package:flutter/material.dart';
import 'package:inkpaper/widgets/settings_icons.dart';
import 'package:inkpaper/widgets/settings_kit.dart';

/// 打开纸本目录风格的日期区间选择器。
///
/// 返回的是按自然日归一化后的闭区间（含首尾两天），取消返回 null。
Future<DateTimeRange?> showSettingsDateRangePicker({
  required BuildContext context,
  required DateTime firstDate,
  required DateTime lastDate,
  DateTimeRange? initialDateRange,
  String title = '选择时间范围',
}) {
  final first = DateTime(firstDate.year, firstDate.month, firstDate.day);
  final last = DateTime(lastDate.year, lastDate.month, lastDate.day);
  return showDialog<DateTimeRange>(
    context: context,
    builder: (dialogContext) => SettingsDateRangeDialog(
      firstDate: first,
      lastDate: last,
      initialDateRange: initialDateRange,
      title: title,
    ),
  );
}

/// 与 [SettingsDialog] 同一套材质、排版和交互语言的日期区间弹窗。
///
/// 不用 Material 的 `showDateRangePicker`：那套大色块头部、实心圆和蓝色
/// Material 语义与本应用的纸本目录格格不入，而且无法只靠主题调到一致。
/// 这里保留了它的核心能力，但把日期、区间和操作收进同一张纸面：
/// 上方用两列对照显示首尾日期与天数，中间是月历，下方是统一的取消 / 确定。
class SettingsDateRangeDialog extends StatefulWidget {
  const SettingsDateRangeDialog({
    required this.firstDate,
    required this.lastDate,
    super.key,
    this.initialDateRange,
    this.title = '选择时间范围',
  });

  final DateTime firstDate;
  final DateTime lastDate;
  final DateTimeRange? initialDateRange;
  final String title;

  @override
  State<SettingsDateRangeDialog> createState() =>
      _SettingsDateRangeDialogState();
}

class _SettingsDateRangeDialogState extends State<SettingsDateRangeDialog> {
  late DateTime _start;
  late DateTime? _end;
  late DateTime _visibleMonth;

  DateTime get _first => _normalize(widget.firstDate);
  DateTime get _last => _normalize(widget.lastDate);

  @override
  void initState() {
    super.initState();
    final defaultStart = widget.lastDate.subtract(const Duration(days: 29));
    final source = widget.initialDateRange ??
        DateTimeRange(start: defaultStart, end: widget.lastDate);
    final first = _normalize(widget.firstDate);
    final last = _normalize(widget.lastDate);
    var start = _normalize(source.start);
    var end = _normalize(source.end);
    if (start.isBefore(first)) {
      start = first;
    } else if (start.isAfter(last)) {
      start = last;
    }
    if (end.isBefore(first)) {
      end = first;
    } else if (end.isAfter(last)) {
      end = last;
    }
    if (end.isBefore(start)) {
      final swap = start;
      start = end;
      end = swap;
    }
    _start = start;
    _end = end;
    _visibleMonth = DateTime(end.year, end.month);
  }

  static DateTime _normalize(DateTime date) =>
      DateTime(date.year, date.month, date.day);

  static String _ddd(DateTime date) =>
      '${date.year}.${date.month.toString().padLeft(2, '0')}.'
      '${date.day.toString().padLeft(2, '0')}';

  static String _dateKey(DateTime date) =>
      '${date.year}-${date.month.toString().padLeft(2, '0')}-'
      '${date.day.toString().padLeft(2, '0')}';

  bool _sameDay(DateTime a, DateTime b) =>
      a.year == b.year && a.month == b.month && a.day == b.day;

  DateTime get _monthFirst => DateTime(_visibleMonth.year, _visibleMonth.month);
  DateTime get _firstMonth => DateTime(_first.year, _first.month);
  DateTime get _lastMonth => DateTime(_last.year, _last.month);

  bool get _canGoPrevious => _monthFirst.isAfter(_firstMonth);
  bool get _canGoNext => _monthFirst.isBefore(_lastMonth);

  void _shiftMonth(int delta) {
    setState(() {
      _visibleMonth = DateTime(_visibleMonth.year, _visibleMonth.month + delta);
    });
  }

  void _tapDay(DateTime day) {
    final normalized = _normalize(day);
    if (normalized.isBefore(_first) || normalized.isAfter(_last)) {
      return;
    }
    setState(() {
      if (_end != null) {
        // 已有完整区间时，下一次点选视为重新选择开始日期。
        _start = normalized;
        _end = null;
      } else if (normalized.isBefore(_start)) {
        _end = _start;
        _start = normalized;
      } else {
        _end = normalized;
      }
      _visibleMonth = DateTime(normalized.year, normalized.month);
    });
  }

  void _confirm() {
    Navigator.of(context).pop(
      DateTimeRange(start: _start, end: _end ?? _start),
    );
  }

  @override
  Widget build(BuildContext context) {
    return SettingsDialog(
      title: widget.title,
      leading: IconButton(
        key: const ValueKey('settings-date-range-close'),
        tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
        onPressed: () => Navigator.of(context).pop(),
        icon: const SettingsIcon(SettingsGlyph.close, size: 18),
      ),
      children: [
        _buildSummary(context),
        _buildMonthBar(context),
        _buildWeekdayHeader(context),
        const SizedBox(height: 2),
        _buildCalendar(context),
        SettingsDialogActions(
          cancelLabel: '取消',
          confirmLabel: '确定',
          onCancel: () => Navigator.of(context).pop(),
          onConfirm: _confirm,
        ),
      ],
    );
  }

  Widget _buildSummary(BuildContext context) {
    final end = _end ?? _start;
    final days = _end == null ? null : _end!.difference(_start).inDays + 1;
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 4, 4, 2),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Expanded(child: _buildEndpoint(context, '开始日期', _start)),
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 0, 8, 9),
            child: SettingsIcon(
              SettingsGlyph.chevronRight,
              size: 14,
              color: SettingsPalette.chevron(context),
            ),
          ),
          Expanded(child: _buildEndpoint(context, '结束日期', end)),
          if (days != null)
            Padding(
              padding: const EdgeInsets.only(left: 8, bottom: 1),
              child: Text(
                '$days 天',
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: SettingsPalette.accent(context),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildEndpoint(BuildContext context, String label, DateTime? date) {
    final colors = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          label,
          style: TextStyle(
            fontSize: 11.5,
            height: 1.3,
            letterSpacing: 0.2,
            color: SettingsPalette.subtitle(context),
          ),
        ),
        const SizedBox(height: 2),
        Text(
          date == null ? '待选择' : _ddd(date),
          style: TextStyle(
            fontSize: 15,
            fontWeight: FontWeight.w600,
            height: 1.3,
            color: date == null
                ? SettingsPalette.value(context)
                : colors.onSurface,
          ),
        ),
      ],
    );
  }

  Widget _buildMonthBar(BuildContext context) {
    return Row(
      children: [
        IconButton(
          key: const ValueKey('settings-date-range-prev-month'),
          tooltip: '上个月',
          onPressed: _canGoPrevious ? () => _shiftMonth(-1) : null,
          icon: SettingsIcon(
            SettingsGlyph.chevronLeft,
            size: 18,
            color: _canGoPrevious
                ? SettingsPalette.icon(context)
                : SettingsPalette.chevron(context).withValues(alpha: 0.42),
          ),
        ),
        Expanded(
          child: Text(
            '${_visibleMonth.year}年${_visibleMonth.month}月',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 15.5,
              fontWeight: FontWeight.w600,
              letterSpacing: 0.2,
              color: Theme.of(context).colorScheme.onSurface,
            ),
          ),
        ),
        IconButton(
          key: const ValueKey('settings-date-range-next-month'),
          tooltip: '下个月',
          onPressed: _canGoNext ? () => _shiftMonth(1) : null,
          icon: SettingsIcon(
            SettingsGlyph.chevronRight,
            size: 18,
            color: _canGoNext
                ? SettingsPalette.icon(context)
                : SettingsPalette.chevron(context).withValues(alpha: 0.42),
          ),
        ),
      ],
    );
  }

  Widget _buildWeekdayHeader(BuildContext context) {
    const labels = <String>['一', '二', '三', '四', '五', '六', '日'];
    return Row(
      children: [
        for (final label in labels)
          Expanded(
            child: SizedBox(
              height: 28,
              child: Center(
                child: Text(
                  label,
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w500,
                    color: SettingsPalette.subtitle(context),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildCalendar(BuildContext context) {
    final firstWeekday =
        DateTime(_visibleMonth.year, _visibleMonth.month).weekday;
    final leadingBlanks = firstWeekday - DateTime.monday;
    final daysInMonth =
        DateTime(_visibleMonth.year, _visibleMonth.month + 1, 0).day;
    final cellCount = ((leadingBlanks + daysInMonth + 6) ~/ 7) * 7;
    final cells = <Widget>[];
    for (var index = 0; index < cellCount; index++) {
      final dayNumber = index - leadingBlanks + 1;
      if (dayNumber < 1 || dayNumber > daysInMonth) {
        cells.add(const Expanded(child: SizedBox(height: 44)));
      } else {
        final day =
            DateTime(_visibleMonth.year, _visibleMonth.month, dayNumber);
        cells.add(Expanded(child: _buildDay(context, day)));
      }
    }
    return Column(
      children: [
        for (var row = 0; row < cells.length; row += 7)
          Row(children: cells.sublist(row, row + 7)),
      ],
    );
  }

  Widget _buildDay(BuildContext context, DateTime day) {
    final colors = Theme.of(context).colorScheme;
    final accent = SettingsPalette.accent(context);
    final enabled = !day.isBefore(_first) && !day.isAfter(_last);
    final isStart = _sameDay(day, _start);
    final isEnd = _end != null && _sameDay(day, _end!);
    final isSelected = isStart || isEnd;
    final isInRange =
        _end != null && day.isAfter(_start) && day.isBefore(_end!);
    final today = _sameDay(day, DateTime.now());

    final Color foreground;
    if (!enabled) {
      foreground = colors.onSurface.withValues(alpha: 0.25);
    } else if (isSelected) {
      foreground = SettingsPalette.onAccent(context);
    } else if (isInRange) {
      foreground = colors.onSurface.withValues(alpha: 0.9);
    } else {
      foreground = colors.onSurface.withValues(alpha: 0.86);
    }

    return Semantics(
      key: ValueKey('settings-date-day-${_dateKey(day)}'),
      button: enabled,
      enabled: enabled,
      selected: isSelected || isInRange,
      label: '${day.year}年${day.month}月${day.day}日'
          '${isStart ? '，开始日期' : ''}${isEnd ? '，结束日期' : ''}',
      excludeSemantics: true,
      child: Material(
        color: isInRange ? accent.withValues(alpha: 0.075) : Colors.transparent,
        child: InkWell(
          onTap: enabled ? () => _tapDay(day) : null,
          customBorder: const StadiumBorder(),
          child: SizedBox(
            height: 44,
            child: Center(
              child: Container(
                width: 36,
                height: 36,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: isSelected ? accent : Colors.transparent,
                  border: today && !isSelected
                      ? Border.all(
                          color: accent.withValues(alpha: enabled ? 0.55 : 0.2),
                        )
                      : null,
                ),
                child: Text(
                  '${day.day}',
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight:
                        isSelected || today ? FontWeight.w600 : FontWeight.w400,
                    height: 1.2,
                    color: foreground,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
