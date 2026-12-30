// ============================================================================
// WP-09 · 高级筛选（数据模型 + 纯函数 + 筛选条 Widget）+ 搜索词高亮工具
//
// 筛选维度：含图片 / 含待办 / 已置顶 / 时间范围，各条件 AND 组合。
// 时间字段选用 [Note.updatedAt]（与列表排序、列表卡片展示口径一致）；
// 「含图片」复用 [MemosContentHelper.extractNoteImagePaths]，「含待办」复用
// [TodoParser.countTodos]，与卡片九宫格 / 待办角标同一套解析口径。
//
// 高亮工具 [highlightSearchTerms] 把搜索词按空白分词、忽略大小写、过滤正则
// 元字符，返回稳定不抛异常的 [InlineSpan] 列表；空 query / 特殊字符 / 重叠
// 词均已覆盖。
// ============================================================================

import 'package:flutter/material.dart';
import 'package:inkpaper/models/note_model.dart';
import 'package:inkpaper/screens/desktop/desktop_paper.dart';
import 'package:inkpaper/screens/desktop/desktop_style.dart';
import 'package:inkpaper/utils/memos_content_helper.dart';
import 'package:inkpaper/utils/todo_parser.dart';
import 'package:inkpaper/widgets/settings_icons.dart';

// ── 时间范围模型 ────────────────────────────────────────────────────────────

/// 时间范围口径。
enum DesktopDateRangeKind {
  all,
  today,
  last7Days,
  last30Days,
  custom,
}

/// 笔记时间范围筛选；custom 区间由主控注入起止区间，纯展示条只提供预设项。
class DesktopDateRange {
  const DesktopDateRange.all()
      : kind = DesktopDateRangeKind.all,
        start = null,
        end = null;

  const DesktopDateRange.today()
      : kind = DesktopDateRangeKind.today,
        start = null,
        end = null;

  const DesktopDateRange.last7Days()
      : kind = DesktopDateRangeKind.last7Days,
        start = null,
        end = null;

  const DesktopDateRange.last30Days()
      : kind = DesktopDateRangeKind.last30Days,
        start = null,
        end = null;

  const DesktopDateRange.custom(this.start, this.end)
      : kind = DesktopDateRangeKind.custom;

  final DesktopDateRangeKind kind;
  final DateTime? start;
  final DateTime? end;

  /// [time] 是否落在该范围内；[now] 注入便于测试。
  bool matches(DateTime time, DateTime now) {
    switch (kind) {
      case DesktopDateRangeKind.all:
        return true;
      case DesktopDateRangeKind.today:
        return time.year == now.year &&
            time.month == now.month &&
            time.day == now.day;
      case DesktopDateRangeKind.last7Days:
        return !time.isBefore(now.subtract(const Duration(days: 7)));
      case DesktopDateRangeKind.last30Days:
        return !time.isBefore(now.subtract(const Duration(days: 30)));
      case DesktopDateRangeKind.custom:
        final start = this.start;
        final end = this.end;
        if (start == null || end == null) {
          return true;
        }
        final endOfDay = DateTime(end.year, end.month, end.day, 23, 59, 59);
        return !time.isBefore(start) && !time.isAfter(endOfDay);
    }
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is DesktopDateRange &&
          other.kind == kind &&
          other.start == start &&
          other.end == end;

  @override
  int get hashCode => Object.hash(kind, start, end);
}

// ── 筛选模型与纯函数 ────────────────────────────────────────────────────────

/// 笔记列表高级筛选条件；各条件 AND 组合。
class DesktopNoteFilter {
  const DesktopNoteFilter({
    this.hasImage = false,
    this.hasTodo = false,
    this.pinnedOnly = false,
    this.dateRange = const DesktopDateRange.all(),
  });

  /// 含图片（正文 markdown 图片或 resourceList 资源）。
  final bool hasImage;

  /// 含待办（正文含 `- [ ]` / `- [x]` 待办行）。
  final bool hasTodo;

  /// 仅看已置顶。
  final bool pinnedOnly;

  /// 时间范围（基于 [Note.updatedAt]）。
  final DesktopDateRange dateRange;

  bool get isEmpty =>
      !hasImage &&
      !hasTodo &&
      !pinnedOnly &&
      dateRange.kind == DesktopDateRangeKind.all;

  /// 已激活的条件数（筛选按钮角标 / 清除按钮显隐用）。
  int get activeFilterCount =>
      (hasImage ? 1 : 0) +
      (hasTodo ? 1 : 0) +
      (pinnedOnly ? 1 : 0) +
      (dateRange.kind == DesktopDateRangeKind.all ? 0 : 1);

  DesktopNoteFilter copyWith({
    bool? hasImage,
    bool? hasTodo,
    bool? pinnedOnly,
    DesktopDateRange? dateRange,
  }) {
    return DesktopNoteFilter(
      hasImage: hasImage ?? this.hasImage,
      hasTodo: hasTodo ?? this.hasTodo,
      pinnedOnly: pinnedOnly ?? this.pinnedOnly,
      dateRange: dateRange ?? this.dateRange,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is DesktopNoteFilter &&
          other.hasImage == hasImage &&
          other.hasTodo == hasTodo &&
          other.pinnedOnly == pinnedOnly &&
          other.dateRange == dateRange;

  @override
  int get hashCode => Object.hash(hasImage, hasTodo, pinnedOnly, dateRange);
}

/// 笔记是否命中筛选条件；[now] 注入便于测试。
bool matchesFilter(
  Note note,
  DesktopNoteFilter filter, {
  DateTime? now,
}) {
  if (filter.pinnedOnly && !note.isPinned) {
    return false;
  }
  if (filter.hasImage &&
      (!note.content.contains('![') && note.resourceList.isEmpty ||
          MemosContentHelper.extractNoteImagePaths(note).isEmpty)) {
    return false;
  }
  if (filter.hasTodo && !TodoParser.hasAnyTodo(note.content)) {
    return false;
  }
  if (filter.dateRange.kind != DesktopDateRangeKind.all) {
    final referenceTime = note.updatedAt;
    if (!filter.dateRange.matches(referenceTime, now ?? DateTime.now())) {
      return false;
    }
  }
  return true;
}

/// 按筛选条件过滤笔记列表；返回新列表，不修改入参。
List<Note> applyNoteFilter(
  List<Note> notes,
  DesktopNoteFilter filter, {
  DateTime? now,
}) {
  if (filter.isEmpty) {
    return List<Note>.of(notes);
  }
  final resolvedNow = now ?? DateTime.now();
  return notes
      .where((note) => matchesFilter(note, filter, now: resolvedNow))
      .toList();
}

// ── 搜索词高亮工具 ───────────────────────────────────────────────────────────

final RegExp _searchTermSplitRegex = RegExp(r'\s+');
final Map<String, List<RegExp>> _highlightRegexCache = <String, List<RegExp>>{};

List<RegExp> _compiledHighlightRegexes(String trimmedQuery) {
  final cached = _highlightRegexCache[trimmedQuery];
  if (cached != null) {
    return cached;
  }
  final tokens = trimmedQuery
      .split(_searchTermSplitRegex)
      .map((token) => token.trim().toLowerCase())
      .where((token) => token.isNotEmpty)
      .toSet();
  final compiled = <RegExp>[
    for (final token in tokens)
      RegExp(RegExp.escape(token), caseSensitive: false),
  ];
  if (_highlightRegexCache.length >= 16) {
    _highlightRegexCache.remove(_highlightRegexCache.keys.first);
  }
  _highlightRegexCache[trimmedQuery] = compiled;
  return compiled;
}

/// 把 [text] 按 [query] 分词高亮，返回可直接拼进 [RichText] / [TextSpan] 的
/// span 列表。
///
/// - 分词：按空白切分，忽略空串与大小写；
/// - 正则元字符已转义，特殊字符（`.*+?^$()[]{}|\` 等）按字面匹配；
/// - 重叠 / 相邻命中区间合并；
/// - [query] 为空或没有命中时，返回单条原文 span；
/// - [baseStyle] 作用于原文片段，[highlightStyle] 作用于命中片段（缺省仅加粗，
///   颜色由调用方在 highlightStyle 里注入强调色）。
List<InlineSpan> highlightSearchTerms(
  String text,
  String query, {
  TextStyle? baseStyle,
  TextStyle? highlightStyle,
}) {
  final trimmed = query.trim();
  if (trimmed.isEmpty || text.isEmpty) {
    return <InlineSpan>[TextSpan(text: text, style: baseStyle)];
  }

  final regexes = _compiledHighlightRegexes(trimmed);
  if (regexes.isEmpty) {
    return <InlineSpan>[TextSpan(text: text, style: baseStyle)];
  }

  final intervals = <List<int>>[];
  for (final regex in regexes) {
    for (final match in regex.allMatches(text)) {
      if (match.end > match.start) {
        intervals.add(<int>[match.start, match.end]);
      }
    }
  }
  if (intervals.isEmpty) {
    return <InlineSpan>[TextSpan(text: text, style: baseStyle)];
  }

  if (regexes.length > 1) {
    intervals.sort((a, b) => a[0] - b[0]);
  }
  final merged = <List<int>>[];
  for (final interval in intervals) {
    if (merged.isEmpty || interval[0] > merged.last[1]) {
      merged.add(<int>[interval[0], interval[1]]);
    } else if (interval[1] > merged.last[1]) {
      merged.last[1] = interval[1];
    }
  }

  final highlight =
      highlightStyle ?? const TextStyle(fontWeight: FontWeight.w700);
  final spans = <InlineSpan>[];
  var cursor = 0;
  for (final interval in merged) {
    final start = interval[0];
    final end = interval[1];
    if (start > cursor) {
      spans
          .add(TextSpan(text: text.substring(cursor, start), style: baseStyle));
    }
    spans.add(TextSpan(text: text.substring(start, end), style: highlight));
    cursor = end;
  }
  if (cursor < text.length) {
    spans.add(TextSpan(text: text.substring(cursor), style: baseStyle));
  }
  return spans;
}

// ── 筛选条 Widget ──────────────────────────────────────────────────────────

/// 紧凑一行筛选条：含图片 / 含待办 / 已置顶 / 时间范围 + 清除筛选。
class DesktopFilterBar extends StatelessWidget {
  const DesktopFilterBar({
    required this.filter,
    required this.onChanged,
    super.key,
  });

  final DesktopNoteFilter filter;
  final ValueChanged<DesktopNoteFilter> onChanged;

  @override
  Widget build(BuildContext context) {
    // 用 Wrap 而非 Row：窄栏（240px）下自动折行，避免 RenderFlex 水平溢出。
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 6),
      child: Wrap(
        spacing: 6,
        runSpacing: 4,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: <Widget>[
          _FilterChip(
            glyph: SettingsGlyph.image,
            label: '含图片',
            selected: filter.hasImage,
            tooltip: '只看含图片的笔记',
            onTap: () => onChanged(filter.copyWith(hasImage: !filter.hasImage)),
          ),
          _FilterChip(
            glyph: SettingsGlyph.checklist,
            label: '含待办',
            selected: filter.hasTodo,
            tooltip: '只看含待办事项的笔记',
            onTap: () => onChanged(filter.copyWith(hasTodo: !filter.hasTodo)),
          ),
          _FilterChip(
            glyph: SettingsGlyph.pin,
            label: '已置顶',
            selected: filter.pinnedOnly,
            tooltip: '只看已置顶的笔记',
            onTap: () =>
                onChanged(filter.copyWith(pinnedOnly: !filter.pinnedOnly)),
          ),
          _TimeRangeChip(
            range: filter.dateRange,
            onSelected: (range) => onChanged(filter.copyWith(dateRange: range)),
          ),
          if (filter.activeFilterCount > 0)
            _ClearFilterButton(
              onTap: () => onChanged(const DesktopNoteFilter()),
            ),
        ],
      ),
    );
  }
}

class _FilterChip extends StatelessWidget {
  const _FilterChip({
    required this.glyph,
    required this.label,
    required this.selected,
    required this.tooltip,
    required this.onTap,
  });

  final SettingsGlyph glyph;
  final String label;
  final bool selected;
  final String tooltip;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final accent = DesktopTokens.accent(context);
    final borderColor = selected
        ? DesktopTokens.selectedBorder(context)
        : DesktopTokens.noteCardBorder(context);
    final textColor = selected
        ? accent
        : Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.82);
    final isGlass = DesktopTokens.isLiquidGlass(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final radius = BorderRadius.circular(isGlass ? 999 : 6);
    final resolvedFill = isGlass
        ? (selected
            ? accent.withValues(alpha: isDark ? 0.24 : 0.14)
            : DesktopTokens.contentCardSurface(context))
        : (selected
            ? DesktopTokens.selectedWash(context)
            : DesktopTokens.noteCardSurface(context));
    final resolvedBorder = isGlass
        ? (selected ? accent : DesktopTokens.contentCardBorder(context))
        : borderColor;
    return Tooltip(
      message: tooltip,
      waitDuration: const Duration(milliseconds: 450),
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: Semantics(
          button: true,
          label: tooltip,
          selected: selected,
          child: Material(
            color: resolvedFill,
            borderRadius: radius,
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: onTap,
              hoverColor: DesktopTokens.hover(context),
              borderRadius: radius,
              child: Container(
                constraints: const BoxConstraints(minHeight: 28),
                padding: EdgeInsets.symmetric(
                  horizontal: isGlass ? 12 : 10,
                  vertical: 4,
                ),
                decoration: BoxDecoration(
                  borderRadius: radius,
                  border: Border.all(color: resolvedBorder),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    SettingsIcon(glyph, size: 15, color: textColor),
                    const SizedBox(width: 6),
                    Text(
                      label,
                      style: DesktopText.navItem(context, selected: selected)
                          .copyWith(fontSize: 12.5, color: textColor),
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
}

/// 时间范围 chip：点击展开纸本内联弹出层选择预设区间。
class _TimeRangeChip extends StatefulWidget {
  const _TimeRangeChip({
    required this.range,
    required this.onSelected,
  });

  final DesktopDateRange range;
  final ValueChanged<DesktopDateRange> onSelected;

  @override
  State<_TimeRangeChip> createState() => _TimeRangeChipState();
}

class _TimeRangeChipState extends State<_TimeRangeChip> {
  final GlobalKey _anchorKey = GlobalKey();

  static const Map<DesktopDateRangeKind, String> _labels =
      <DesktopDateRangeKind, String>{
    DesktopDateRangeKind.all: '全部时间',
    DesktopDateRangeKind.today: '今天',
    DesktopDateRangeKind.last7Days: '近 7 天',
    DesktopDateRangeKind.last30Days: '近 30 天',
  };

  Future<void> _openMenu() async {
    final anchorContext = _anchorKey.currentContext;
    if (anchorContext == null) {
      return;
    }
    final anchorBox = anchorContext.findRenderObject();
    if (anchorBox is! RenderBox) {
      return;
    }
    final overlay = Overlay.of(context);
    final overlayBox = overlay.context.findRenderObject();
    if (overlayBox is! RenderBox) {
      return;
    }
    final topLeft = anchorBox.localToGlobal(Offset.zero, ancestor: overlayBox);
    final bottomRight = anchorBox.localToGlobal(
      anchorBox.size.bottomRight(Offset.zero),
      ancestor: overlayBox,
    );
    final rect = Rect.fromPoints(topLeft, bottomRight);
    final position = RelativeRect.fromRect(
      rect.translate(0, rect.height + 6),
      Offset.zero & overlayBox.size,
    );

    final entries = <DesktopPaperMenuEntry<DesktopDateRangeKind>>[
      for (final kind in <DesktopDateRangeKind>[
        DesktopDateRangeKind.all,
        DesktopDateRangeKind.today,
        DesktopDateRangeKind.last7Days,
        DesktopDateRangeKind.last30Days,
      ])
        DesktopPaperMenuItem<DesktopDateRangeKind>(
          value: kind,
          label: _labels[kind]!,
          glyph: SettingsGlyph.clock,
          selected: widget.range.kind == kind,
        ),
    ];

    final selected = await showDesktopPaperMenu<DesktopDateRangeKind>(
      context: context,
      position: position,
      entries: entries,
    );
    if (selected == null || !mounted) {
      return;
    }
    switch (selected) {
      case DesktopDateRangeKind.all:
        widget.onSelected(const DesktopDateRange.all());
      case DesktopDateRangeKind.today:
        widget.onSelected(const DesktopDateRange.today());
      case DesktopDateRangeKind.last7Days:
        widget.onSelected(const DesktopDateRange.last7Days());
      case DesktopDateRangeKind.last30Days:
        widget.onSelected(const DesktopDateRange.last30Days());
      case DesktopDateRangeKind.custom:
        // 自定义区间由主控另行接入日期选择器；这里保持现状不切换。
        break;
    }
  }

  @override
  Widget build(BuildContext context) {
    final active = widget.range.kind != DesktopDateRangeKind.all;
    final label = _labels[widget.range.kind] ?? '时间范围';
    final accent = DesktopTokens.accent(context);
    final isGlass = DesktopTokens.isLiquidGlass(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final radius = BorderRadius.circular(isGlass ? 999 : 6);
    final textColor = active
        ? accent
        : Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.82);
    return KeyedSubtree(
      key: _anchorKey,
      child: Tooltip(
        message: '按时间范围筛选',
        waitDuration: const Duration(milliseconds: 450),
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          child: Semantics(
            button: true,
            label: '按时间范围筛选：$label',
            selected: active,
            child: Material(
              color: isGlass
                  ? (active
                      ? accent.withValues(alpha: isDark ? 0.24 : 0.14)
                      : DesktopTokens.contentCardSurface(context))
                  : (active
                      ? DesktopTokens.selectedWash(context)
                      : DesktopTokens.noteCardSurface(context)),
              borderRadius: radius,
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                onTap: _openMenu,
                hoverColor: DesktopTokens.hover(context),
                borderRadius: radius,
                child: Container(
                  constraints: const BoxConstraints(minHeight: 28),
                  padding: EdgeInsets.symmetric(
                    horizontal: isGlass ? 12 : 10,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    borderRadius: radius,
                    border: Border.all(
                      color: isGlass
                          ? (active
                              ? accent
                              : DesktopTokens.contentCardBorder(context))
                          : (active
                              ? DesktopTokens.selectedBorder(context)
                              : DesktopTokens.noteCardBorder(context)),
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      SettingsIcon(
                        SettingsGlyph.clock,
                        size: 15,
                        color: textColor,
                      ),
                      const SizedBox(width: 6),
                      Text(
                        label,
                        style: DesktopText.navItem(context, selected: active)
                            .copyWith(fontSize: 12.5, color: textColor),
                      ),
                      const SizedBox(width: 2),
                      SettingsIcon(
                        SettingsGlyph.chevronDown,
                        size: 13,
                        color: textColor,
                      ),
                    ],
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

/// 清除筛选按钮：有激活条件时才由 [DesktopFilterBar] 渲染。
class _ClearFilterButton extends StatelessWidget {
  const _ClearFilterButton({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: '清除全部筛选条件',
      waitDuration: const Duration(milliseconds: 450),
      child: Semantics(
        button: true,
        label: '清除全部筛选条件',
        child: Material(
          color: Colors.transparent,
          borderRadius: BorderRadius.circular(6),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onTap,
            hoverColor: DesktopTokens.hover(context),
            borderRadius: BorderRadius.circular(6),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  SettingsIcon(
                    SettingsGlyph.eraser,
                    size: 15,
                    color: DesktopTokens.muted(context),
                  ),
                  const SizedBox(width: 6),
                  Text(
                    '清除筛选',
                    style: DesktopText.meta(context),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
