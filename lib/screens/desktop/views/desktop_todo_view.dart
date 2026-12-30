// ============================================================================
// WP-10 · 桌面「待办中心」视图
//
// 纯展示 + 构造注入：待办条目快照 [DesktopTodoEntry] 由主控从真实 `Note` 与
// `TodoParser.parseTodos` 聚合后注入；勾选写回与定位原笔记均走注入回调，
// 组件不碰 AppProvider / DatabaseService 单例与平台通道。
//
// 能力：按笔记分组展示（标题 / 标签 / 完成进度）；状态筛选（全部 / 未完成 /
// 已完成）+ 标签筛选；勾选直接写回；点击条目定位原笔记；两类空态区分；
// 窄宽（360px）不溢出。
// ============================================================================

import 'package:flutter/material.dart';
import 'package:inkpaper/screens/desktop/desktop_paper.dart';
import 'package:inkpaper/screens/desktop/desktop_style.dart';
import 'package:inkpaper/widgets/settings_icons.dart';

/// 待办状态筛选口径。
enum DesktopTodoStatusFilter {
  all,
  pending,
  completed,
}

/// 待办条目快照（与 `TodoParser.parseTodos` 产出的 `TodoItem` 对齐）。
class DesktopTodoEntry {
  const DesktopTodoEntry({
    required this.noteId,
    required this.noteTitle,
    required this.todoText,
    required this.lineIndex,
    required this.checked,
    this.tagLabels = const <String>[],
  });

  /// 所属笔记 id（与 `Note.id` 对齐）。
  final String noteId;

  /// 所属笔记标题（空标题由主控兜底为「无标题笔记」）。
  final String noteTitle;

  /// 待办正文（去掉 `- [ ] ` 前缀后的文本）。
  final String todoText;

  /// 在原文中的行号（与 `TodoItem.lineNumber` 对齐，写回时透传）。
  final int lineIndex;

  /// 是否已完成。
  final bool checked;

  /// 所属笔记的标签文案（不带 `#` 前缀）。
  final List<String> tagLabels;
}

/// 单个笔记分组下的待办条目。
class DesktopTodoGroup {
  const DesktopTodoGroup({
    required this.noteId,
    required this.noteTitle,
    required this.tagLabels,
    required this.entries,
  });

  final String noteId;
  final String noteTitle;
  final List<String> tagLabels;
  final List<DesktopTodoEntry> entries;

  int get completedCount => entries.where((e) => e.checked).length;

  int get pendingCount => entries.length - completedCount;
}

/// 按笔记分组，保留条目在注入列表中的首次出现顺序。
List<DesktopTodoGroup> groupTodosByNote(List<DesktopTodoEntry> entries) {
  final order = <String>[];
  final byNote = <String, List<DesktopTodoEntry>>{};
  for (final entry in entries) {
    if (!byNote.containsKey(entry.noteId)) {
      order.add(entry.noteId);
      byNote[entry.noteId] = <DesktopTodoEntry>[];
    }
    byNote[entry.noteId]!.add(entry);
  }
  return <DesktopTodoGroup>[
    for (final noteId in order)
      DesktopTodoGroup(
        noteId: noteId,
        entries: byNote[noteId]!,
        noteTitle: byNote[noteId]!.first.noteTitle,
        tagLabels: byNote[noteId]!.first.tagLabels,
      ),
  ];
}

/// 纯函数：按状态与标签筛选待办条目；[tag] 为 null 或空串时不按标签过滤。
List<DesktopTodoEntry> applyTodoFilters(
  List<DesktopTodoEntry> entries,
  DesktopTodoStatusFilter status,
  String? tag,
) {
  final selectedTag = tag?.trim();
  return entries.where((entry) {
    switch (status) {
      case DesktopTodoStatusFilter.all:
        break;
      case DesktopTodoStatusFilter.pending:
        if (entry.checked) {
          return false;
        }
      case DesktopTodoStatusFilter.completed:
        if (!entry.checked) {
          return false;
        }
    }
    if (selectedTag == null || selectedTag.isEmpty) {
      return true;
    }
    return entry.tagLabels.contains(selectedTag);
  }).toList();
}

/// 桌面待办中心视图。
class DesktopTodoView extends StatefulWidget {
  const DesktopTodoView({
    required this.entries,
    required this.onToggleTodo,
    required this.onOpenNote,
    super.key,
  });

  /// 全库待办条目快照（主控聚合，顺序不限）。
  final List<DesktopTodoEntry> entries;

  /// 勾选写回回调：`(noteId, lineIndex, checked)`。
  final ValueChanged<DesktopTodoToggle> onToggleTodo;

  /// 点击条目定位原笔记回调。
  final ValueChanged<String> onOpenNote;

  @override
  State<DesktopTodoView> createState() => _DesktopTodoViewState();
}

/// 勾选写回负载：与 `onToggleTodo` 回调签名对齐。
class DesktopTodoToggle {
  const DesktopTodoToggle({
    required this.noteId,
    required this.lineIndex,
    required this.checked,
  });

  final String noteId;
  final int lineIndex;
  final bool checked;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is DesktopTodoToggle &&
          other.noteId == noteId &&
          other.lineIndex == lineIndex &&
          other.checked == checked;

  @override
  int get hashCode => Object.hash(noteId, lineIndex, checked);
}

class _DesktopTodoViewState extends State<DesktopTodoView> {
  DesktopTodoStatusFilter _status = DesktopTodoStatusFilter.all;
  String? _selectedTag;

  List<String> _availableTags = const <String>[];
  int _pendingCount = 0;
  List<DesktopTodoEntry> _filtered = const <DesktopTodoEntry>[];
  List<DesktopTodoGroup> _groups = const <DesktopTodoGroup>[];

  @override
  void initState() {
    super.initState();
    _recomputeFromEntries();
  }

  @override
  void didUpdateWidget(covariant DesktopTodoView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.entries, widget.entries)) {
      _recomputeFromEntries();
    }
  }

  void _recomputeFromEntries() {
    final tags = <String>{};
    var pending = 0;
    for (final entry in widget.entries) {
      tags.addAll(entry.tagLabels);
      if (!entry.checked) {
        pending++;
      }
    }
    _availableTags = tags.toList()..sort();
    _pendingCount = pending;
    if (_selectedTag != null && !tags.contains(_selectedTag)) {
      _selectedTag = null;
    }
    _recomputeFiltered();
  }

  void _recomputeFiltered() {
    _filtered = applyTodoFilters(widget.entries, _status, _selectedTag);
    _groups = groupTodosByNote(_filtered);
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        _TodoHeader(
          totalCount: widget.entries.length,
          pendingCount: _pendingCount,
          status: _status,
          selectedTag: _selectedTag,
          availableTags: _availableTags,
          onStatusChanged: (value) {
            if (_status == value) {
              return;
            }
            setState(() {
              _status = value;
              _recomputeFiltered();
            });
          },
          onTagChanged: (tag) {
            if (_selectedTag == tag) {
              return;
            }
            setState(() {
              _selectedTag = tag;
              _recomputeFiltered();
            });
          },
        ),
        Expanded(child: _buildBody(context, _groups, _filtered.isEmpty)),
      ],
    );
  }

  Widget _buildBody(
    BuildContext context,
    List<DesktopTodoGroup> groups,
    bool filteredEmpty,
  ) {
    if (widget.entries.isEmpty) {
      return const DesktopEmptyState(
        glyph: SettingsGlyph.checklist,
        title: '还没有待办事项',
        hint: '在笔记里用 `- [ ]` 写下待办，会汇总到这里',
      );
    }
    if (filteredEmpty) {
      return const DesktopEmptyState(
        glyph: SettingsGlyph.filter,
        title: '当前筛选下没有待办',
        hint: '切换状态或标签筛选，或清除已选标签',
      );
    }

    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 24),
      itemCount: groups.length,
      separatorBuilder: (_, __) => const SizedBox(height: 12),
      itemBuilder: (context, index) => _TodoGroupCard(
        group: groups[index],
        onToggle: (entry) => widget.onToggleTodo(
          DesktopTodoToggle(
            noteId: entry.noteId,
            lineIndex: entry.lineIndex,
            checked: !entry.checked,
          ),
        ),
        onOpenNote: widget.onOpenNote,
      ),
    );
  }
}

// ── 页头与筛选 ───────────────────────────────────────────────────────────────

class _TodoHeader extends StatelessWidget {
  const _TodoHeader({
    required this.totalCount,
    required this.pendingCount,
    required this.status,
    required this.selectedTag,
    required this.availableTags,
    required this.onStatusChanged,
    required this.onTagChanged,
  });

  final int totalCount;
  final int pendingCount;
  final DesktopTodoStatusFilter status;
  final String? selectedTag;
  final List<String> availableTags;
  final ValueChanged<DesktopTodoStatusFilter> onStatusChanged;
  final ValueChanged<String?> onTagChanged;

  static const Map<DesktopTodoStatusFilter, String> _statusLabels =
      <DesktopTodoStatusFilter, String>{
    DesktopTodoStatusFilter.all: '全部',
    DesktopTodoStatusFilter.pending: '未完成',
    DesktopTodoStatusFilter.completed: '已完成',
  };

  @override
  Widget build(BuildContext context) {
    final isGlass = DesktopTokens.isLiquidGlass(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Padding(
          padding: isGlass
              ? const EdgeInsets.fromLTRB(18, 14, 16, 12)
              : const EdgeInsets.fromLTRB(12, 10, 12, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text('待办中心', style: DesktopText.title(context)),
              const SizedBox(height: 3),
              Text(
                '共 $totalCount 项 · 未完成 $pendingCount 项',
                style: DesktopText.meta(context),
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: <Widget>[
                  for (final value in DesktopTodoStatusFilter.values)
                    _FilterChip(
                      label: _statusLabels[value]!,
                      selected: status == value,
                      onTap: () => onStatusChanged(value),
                    ),
                ],
              ),
              if (availableTags.isNotEmpty) ...<Widget>[
                const SizedBox(height: 8),
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: <Widget>[
                      for (var i = 0;
                          i < availableTags.length;
                          i++) ...<Widget>[
                        if (i > 0) const SizedBox(width: 6),
                        _TagChip(
                          label: availableTags[i],
                          selected: selectedTag == availableTags[i],
                          onTap: () => onTagChanged(
                            selectedTag == availableTags[i]
                                ? null
                                : availableTags[i],
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ],
          ),
        ),
        if (isGlass) DesktopTokens.hairlineDivider(context),
      ],
    );
  }
}

class _FilterChip extends StatelessWidget {
  const _FilterChip({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final accent = DesktopTokens.accent(context);
    final isGlass = DesktopTokens.isLiquidGlass(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final radius = BorderRadius.circular(isGlass ? 999 : 6);
    final borderColor = selected
        ? accent
        : (isGlass
            ? DesktopTokens.contentCardBorder(context)
            : DesktopTokens.hairline(context));
    final fillColor = isGlass
        ? (selected
            ? accent.withValues(alpha: isDark ? 0.24 : 0.14)
            : DesktopTokens.contentCardSurface(context))
        : (selected ? DesktopTokens.selectedWash(context) : Colors.transparent);
    final textColor = selected
        ? accent
        : Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.82);
    return Tooltip(
      message: '筛选：$label',
      waitDuration: const Duration(milliseconds: 450),
      child: Semantics(
        button: true,
        label: '状态筛选：$label',
        selected: selected,
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          child: Material(
            color: fillColor,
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
                  border: Border.all(color: borderColor),
                ),
                child: Text(
                  label,
                  style: DesktopText.navItem(context, selected: selected)
                      .copyWith(fontSize: 12.5, color: textColor),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _TagChip extends StatelessWidget {
  const _TagChip({
    required this.label,
    required this.selected,
    required this.onTap,
  });

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final accent = DesktopTokens.accent(context);
    final isGlass = DesktopTokens.isLiquidGlass(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final radius = BorderRadius.circular(isGlass ? 999 : 6);
    final borderColor = selected
        ? accent
        : (isGlass
            ? DesktopTokens.contentCardBorder(context)
            : DesktopTokens.hairline(context));
    final fillColor = isGlass
        ? (selected
            ? accent.withValues(alpha: isDark ? 0.24 : 0.14)
            : DesktopTokens.contentCardSurface(context))
        : (selected ? DesktopTokens.selectedWash(context) : Colors.transparent);
    final textColor = selected
        ? accent
        : Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.82);
    return Tooltip(
      message: selected ? '清除标签筛选：$label' : '按标签筛选：$label',
      waitDuration: const Duration(milliseconds: 450),
      child: Semantics(
        button: true,
        label: '标签筛选：$label',
        selected: selected,
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          child: Material(
            color: fillColor,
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
                  border: Border.all(color: borderColor),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    SettingsIcon(
                      SettingsGlyph.tag,
                      size: 13,
                      color: textColor,
                    ),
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

// ── 分组卡片 ─────────────────────────────────────────────────────────────────

class _TodoGroupCard extends StatelessWidget {
  const _TodoGroupCard({
    required this.group,
    required this.onToggle,
    required this.onOpenNote,
  });

  final DesktopTodoGroup group;
  final ValueChanged<DesktopTodoEntry> onToggle;
  final ValueChanged<String> onOpenNote;

  @override
  Widget build(BuildContext context) {
    final isGlass = DesktopTokens.isLiquidGlass(context);
    final radius = BorderRadius.circular(isGlass ? 14 : 8);
    return Material(
      color: isGlass
          ? DesktopTokens.contentCardSurface(context)
          : DesktopTokens.elevatedSurface(context),
      borderRadius: radius,
      clipBehavior: Clip.antiAlias,
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: radius,
          border: Border.all(
            color: isGlass
                ? DesktopTokens.contentCardBorder(context)
                : DesktopTokens.hairline(context),
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 10, 6),
              child: Row(
                children: <Widget>[
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text(
                          group.noteTitle,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: DesktopText.rowTitle(context),
                        ),
                        if (group.tagLabels.isNotEmpty) ...[
                          const SizedBox(height: 4),
                          Wrap(
                            spacing: 6,
                            runSpacing: 4,
                            children: <Widget>[
                              for (final tag in group.tagLabels)
                                DesktopTagPill(label: tag),
                            ],
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    '${group.completedCount}/${group.entries.length}',
                    style: DesktopText.rowMeta(context),
                  ),
                ],
              ),
            ),
            DesktopTokens.hairlineDivider(context),
            for (final entry in group.entries)
              _TodoEntryRow(
                entry: entry,
                onToggle: () => onToggle(entry),
                onOpenNote: () => onOpenNote(entry.noteId),
              ),
          ],
        ),
      ),
    );
  }
}

class _TodoEntryRow extends StatelessWidget {
  const _TodoEntryRow({
    required this.entry,
    required this.onToggle,
    required this.onOpenNote,
  });

  final DesktopTodoEntry entry;
  final VoidCallback onToggle;
  final VoidCallback onOpenNote;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final textStyle = DesktopText.body(context).copyWith(
      color: entry.checked
          ? colors.onSurface.withValues(alpha: 0.42)
          : colors.onSurface.withValues(alpha: 0.86),
      decoration: entry.checked ? TextDecoration.lineThrough : null,
    );
    return InkWell(
      onTap: onOpenNote,
      hoverColor: DesktopTokens.hover(context),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 10, 8),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            _TodoCheckbox(checked: entry.checked, onTap: onToggle),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                entry.todoText,
                maxLines: 3,
                overflow: TextOverflow.ellipsis,
                style: textStyle,
              ),
            ),
            const SizedBox(width: 8),
            Tooltip(
              message: '打开原笔记',
              waitDuration: const Duration(milliseconds: 450),
              child: Semantics(
                button: true,
                label: '打开原笔记：${entry.noteTitle}',
                child: MouseRegion(
                  cursor: SystemMouseCursors.click,
                  child: InkWell(
                    onTap: onOpenNote,
                    borderRadius: BorderRadius.circular(8),
                    hoverColor: DesktopTokens.hover(context),
                    child: SizedBox(
                      width: 30,
                      height: 30,
                      child: Center(
                        child: SettingsIcon(
                          SettingsGlyph.openExternal,
                          size: 15,
                          color: DesktopTokens.icon(context),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _TodoCheckbox extends StatelessWidget {
  const _TodoCheckbox({required this.checked, required this.onTap});

  final bool checked;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final accent = DesktopTokens.accent(context);
    final isGlass = DesktopTokens.isLiquidGlass(context);
    final radius = BorderRadius.circular(isGlass ? 999 : 6);
    return Tooltip(
      message: checked ? '标记为未完成' : '标记为完成',
      waitDuration: const Duration(milliseconds: 450),
      child: Semantics(
        button: true,
        label: checked ? '标记为未完成' : '标记为完成',
        selected: checked,
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          child: InkWell(
            onTap: onTap,
            borderRadius: radius,
            child: Container(
              width: 18,
              height: 18,
              margin: const EdgeInsets.only(top: 2),
              decoration: BoxDecoration(
                borderRadius: radius,
                border: Border.all(
                  color: checked ? accent : DesktopTokens.hairline(context),
                  width: isGlass ? 1.4 : 1.0,
                ),
                color: checked
                    ? (isGlass ? accent : DesktopTokens.selectedWash(context))
                    : Colors.transparent,
              ),
              child: checked
                  ? Center(
                      child: SettingsIcon(
                        SettingsGlyph.check,
                        size: 12,
                        color: isGlass ? Colors.white : accent,
                      ),
                    )
                  : null,
            ),
          ),
        ),
      ),
    );
  }
}
