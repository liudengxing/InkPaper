// ============================================================================
// WP-10 · 桌面「最近删除」（回收站）视图
//
// 纯展示 + 构造注入：条目快照 [DesktopTrashItem] 与所有操作回调由主控装配层
// 从 AppProvider / DatabaseService 适配注入，组件本身不碰单例、不读平台通道。
//
// 能力：单篇恢复 / 批量恢复 / 单篇彻底删除 / 批量彻底删除 / 清空回收站
// （二次确认，纸本确认弹层，不走 SnackBar）；列表项展示标题、摘要、删除时间、
// 剩余保留天数与标签；多选支持全选 / 单选；窄宽（360px）不溢出。
// ============================================================================

import 'package:flutter/material.dart';
import 'package:inkpaper/screens/desktop/desktop_liquid_glass.dart';
import 'package:inkpaper/screens/desktop/desktop_paper.dart';
import 'package:inkpaper/screens/desktop/desktop_style.dart';
import 'package:inkpaper/utils/time_utils.dart';
import 'package:inkpaper/widgets/settings_icons.dart';
import 'package:inkpaper/widgets/settings_kit.dart';

/// 回收站条目快照。主控把真实 `Note` 投影成这个结构后注入。
class DesktopTrashItem {
  const DesktopTrashItem({
    required this.id,
    required this.title,
    required this.snippet,
    this.deletedAt,
    this.remainingDays,
    this.tagLabels = const <String>[],
  });

  /// 笔记 id（与 `Note.id` 对齐）。
  final String id;

  /// 列表标题（笔记首行标题，空标题由主控兜底为「无标题笔记」）。
  final String title;

  /// 两行以内的摘要预览。
  final String snippet;

  /// 软删时间；为 null 时展示「删除时间未知」。
  final DateTime? deletedAt;

  /// 距离自动清理剩余天数；为 null 时不展示剩余天数。
  final int? remainingDays;

  /// 标签文案（不带 `#` 前缀）。
  final List<String> tagLabels;
}

/// 计算回收站条目距离自动清理的剩余天数。
///
/// [retentionDays] 为回收站保留期（与 `RecentlyDeletedScreen.retention` 对齐，
/// 30 天）；[now] 注入便于纯函数测试。返回 0 表示已到期；[deletedAt] 为 null
/// 时返回 null（不展示剩余天数）。
int? trashRemainingDays(DateTime? deletedAt, DateTime now, int retentionDays) {
  if (deletedAt == null) {
    return null;
  }
  final elapsed = now.difference(deletedAt).inDays;
  final left = retentionDays - elapsed;
  return left < 0 ? 0 : left;
}

/// 桌面回收站视图。
class DesktopTrashView extends StatefulWidget {
  const DesktopTrashView({
    required this.items,
    required this.onRestore,
    required this.onRestoreMany,
    required this.onPurge,
    required this.onPurgeMany,
    required this.onEmptyTrash,
    super.key,
    this.retentionDays = 30,
  });

  /// 回收站条目快照，按删除时间倒序（主控侧排序）。
  final List<DesktopTrashItem> items;

  /// 单篇恢复回调，透传笔记 id。
  final ValueChanged<String> onRestore;

  /// 批量恢复回调，透传被选中的 id 集合。
  final ValueChanged<Set<String>> onRestoreMany;

  /// 单篇彻底删除回调，透传笔记 id。
  final ValueChanged<String> onPurge;

  /// 批量彻底删除回调，透传被选中的 id 集合。
  final ValueChanged<Set<String>> onPurgeMany;

  /// 清空回收站回调（组件内先弹二次确认，确认后再回调）。
  final VoidCallback onEmptyTrash;

  /// 回收站保留期（天），仅用于空态文案与剩余天数兜底。
  final int retentionDays;

  @override
  State<DesktopTrashView> createState() => _DesktopTrashViewState();
}

class _DesktopTrashViewState extends State<DesktopTrashView> {
  final Set<String> _selected = <String>{};

  bool get _allSelected =>
      widget.items.isNotEmpty && _selected.length == widget.items.length;

  @override
  void didUpdateWidget(covariant DesktopTrashView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_selected.isEmpty || identical(oldWidget.items, widget.items)) {
      return;
    }
    // 数据刷新后清掉已不存在的选中项，避免批量操作落到过期快照上。
    final alive = widget.items.map((item) => item.id).toSet();
    _selected.retainWhere(alive.contains);
  }

  void _toggleAll() {
    setState(() {
      if (_allSelected) {
        _selected.clear();
      } else {
        _selected.addAll(widget.items.map((item) => item.id));
      }
    });
  }

  void _clearSelection() {
    setState(_selected.clear);
  }

  void _toggleOne(String id) {
    setState(() {
      if (_selected.contains(id)) {
        _selected.remove(id);
      } else {
        _selected.add(id);
      }
    });
  }

  Future<void> _confirmPurgeSingle(DesktopTrashItem item) async {
    final confirmed = await showSettingsConfirmDialog(
      context,
      title: '彻底删除',
      message: '「${item.title}」将被永久删除，无法恢复。',
      confirmLabel: '彻底删除',
      destructive: true,
    );
    if (confirmed != true || !mounted) {
      return;
    }
    widget.onPurge(item.id);
  }

  Future<void> _confirmPurgeMany() async {
    final count = _selected.length;
    final confirmed = await showSettingsConfirmDialog(
      context,
      title: '彻底删除选中的笔记',
      message: '选中的 $count 条笔记将被永久删除，无法恢复。',
      confirmLabel: '全部删除',
      destructive: true,
    );
    if (confirmed != true || !mounted) {
      return;
    }
    widget.onPurgeMany(Set<String>.of(_selected));
    setState(_selected.clear);
  }

  void _restoreMany() {
    widget.onRestoreMany(Set<String>.of(_selected));
    setState(_selected.clear);
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        _TrashHeader(
          itemCount: widget.items.length,
          retentionDays: widget.retentionDays,
          allSelected: _allSelected,
          selectionCount: _selected.length,
          onToggleAll: widget.items.isEmpty ? null : _toggleAll,
          onClearSelection: _selected.isEmpty ? null : _clearSelection,
          onRestoreMany: widget.items.isEmpty ? null : _restoreMany,
          onPurgeMany: widget.items.isEmpty ? null : _confirmPurgeMany,
          onEmptyTrash: widget.items.isEmpty ? null : _confirmEmptyTrash,
        ),
        Expanded(child: _buildBody(context)),
      ],
    );
  }

  Future<void> _confirmEmptyTrash() async {
    final count = widget.items.length;
    final confirmed = await showSettingsConfirmDialog(
      context,
      title: '清空最近删除',
      message: '最近删除中的 $count 条笔记将被永久删除，无法恢复。',
      confirmLabel: '全部删除',
      destructive: true,
    );
    if (confirmed != true || !mounted) {
      return;
    }
    widget.onEmptyTrash();
    setState(_selected.clear);
  }

  Widget _buildBody(BuildContext context) {
    if (widget.items.isEmpty) {
      return DesktopEmptyState(
        glyph: SettingsGlyph.trash,
        title: '最近删除是空的',
        hint: '删除的笔记会在这里保留 ${widget.retentionDays} 天',
      );
    }

    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 24),
      itemCount: widget.items.length,
      separatorBuilder: (_, __) => const SizedBox(height: 8),
      itemBuilder: (context, index) {
        final item = widget.items[index];
        return _TrashRow(
          item: item,
          selected: _selected.contains(item.id),
          onToggleSelect: () => _toggleOne(item.id),
          onRestore: () => widget.onRestore(item.id),
          onPurge: () => _confirmPurgeSingle(item),
        );
      },
    );
  }
}

// ── 页头 ────────────────────────────────────────────────────────────────────

class _TrashHeader extends StatelessWidget {
  const _TrashHeader({
    required this.itemCount,
    required this.retentionDays,
    required this.allSelected,
    required this.selectionCount,
    required this.onToggleAll,
    required this.onClearSelection,
    required this.onRestoreMany,
    required this.onPurgeMany,
    required this.onEmptyTrash,
  });

  final int itemCount;
  final int retentionDays;
  final bool allSelected;
  final int selectionCount;
  final VoidCallback? onToggleAll;
  final VoidCallback? onClearSelection;
  final VoidCallback? onRestoreMany;
  final VoidCallback? onPurgeMany;
  final VoidCallback? onEmptyTrash;

  @override
  Widget build(BuildContext context) {
    final meta = DesktopText.meta(context);
    final isGlass = DesktopTokens.isLiquidGlass(context);
    final emptyButton = onEmptyTrash == null
        ? null
        : DesktopPaperIconButton(
            tooltip: '清空回收站',
            glyph: SettingsGlyph.trash,
            color: DesktopTokens.danger(context),
            onTap: onEmptyTrash,
          );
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
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: <Widget>[
                        Text('最近删除', style: DesktopText.title(context)),
                        const SizedBox(height: 3),
                        Text(
                          '共 $itemCount 条 · 保留 $retentionDays 天',
                          style: meta,
                        ),
                      ],
                    ),
                  ),
                  if (emptyButton != null)
                    if (isGlass)
                      LiquidGlassRefractionPill(
                        borderRadius: 999,
                        enableStretch: false,
                        child: emptyButton,
                      )
                    else
                      emptyButton,
                ],
              ),
              if (onToggleAll != null)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: <Widget>[
                      _SelectAllCheckbox(
                        checked: allSelected,
                        onTap: onToggleAll,
                        label: '全选',
                      ),
                      if (selectionCount > 0) ...<Widget>[
                        Text(
                          '已选 $selectionCount 条',
                          style: DesktopText.rowMeta(context),
                        ),
                        _HeaderActionButton(
                          tooltip: '恢复选中的笔记',
                          glyph: SettingsGlyph.history,
                          label: '批量恢复',
                          onTap: onRestoreMany,
                        ),
                        _HeaderActionButton(
                          tooltip: '彻底删除选中的笔记',
                          glyph: SettingsGlyph.trash,
                          label: '批量删除',
                          destructive: true,
                          onTap: onPurgeMany,
                        ),
                        TextButton(
                          onPressed: onClearSelection,
                          style: TextButton.styleFrom(
                            foregroundColor: DesktopTokens.muted(context),
                            padding: const EdgeInsets.symmetric(horizontal: 8),
                          ),
                          child: const Text('取消选择'),
                        ),
                      ],
                    ],
                  ),
                ),
            ],
          ),
        ),
        if (isGlass) DesktopTokens.hairlineDivider(context),
      ],
    );
  }
}

/// 页头批量操作按钮：线框图标 + 文案，悬停反馈，禁用态由回调 null 表达。
class _HeaderActionButton extends StatelessWidget {
  const _HeaderActionButton({
    required this.tooltip,
    required this.glyph,
    required this.label,
    required this.onTap,
    this.destructive = false,
  });

  final String tooltip;
  final SettingsGlyph glyph;
  final String label;
  final VoidCallback? onTap;
  final bool destructive;

  @override
  Widget build(BuildContext context) {
    final color = destructive
        ? DesktopTokens.danger(context)
        : DesktopTokens.muted(context);
    return Tooltip(
      message: tooltip,
      waitDuration: const Duration(milliseconds: 450),
      child: Semantics(
        button: true,
        label: tooltip,
        enabled: onTap != null,
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          child: TextButton.icon(
            onPressed: onTap,
            style: TextButton.styleFrom(
              foregroundColor: color,
              padding: const EdgeInsets.symmetric(horizontal: 8),
            ),
            icon: SettingsIcon(glyph, size: 15, color: color),
            label: Text(label),
          ),
        ),
      ),
    );
  }
}

// ── 列表行 ───────────────────────────────────────────────────────────────────

class _TrashRow extends StatelessWidget {
  const _TrashRow({
    required this.item,
    required this.selected,
    required this.onToggleSelect,
    required this.onRestore,
    required this.onPurge,
  });

  final DesktopTrashItem item;
  final bool selected;
  final VoidCallback onToggleSelect;
  final VoidCallback onRestore;
  final VoidCallback onPurge;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final isGlass = DesktopTokens.isLiquidGlass(context);
    final radius = BorderRadius.circular(isGlass ? 14 : 8);
    final borderColor = selected
        ? DesktopTokens.accent(context)
        : (isGlass
            ? DesktopTokens.contentCardBorder(context)
            : DesktopTokens.hairline(context));
    final remaining = item.remainingDays;

    return Material(
      color: isGlass
          ? DesktopTokens.contentCardSurface(context)
          : DesktopTokens.elevatedSurface(context),
      borderRadius: radius,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onToggleSelect,
        hoverColor: DesktopTokens.hover(context),
        borderRadius: radius,
        child: Container(
          decoration: BoxDecoration(
            borderRadius: radius,
            border: Border.all(color: borderColor),
          ),
          padding: const EdgeInsets.fromLTRB(10, 8, 8, 8),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: _RowCheckbox(
                  checked: selected,
                  onTap: onToggleSelect,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(
                      item.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: DesktopText.rowTitle(context),
                    ),
                    if (item.snippet.isNotEmpty) ...[
                      const SizedBox(height: 2),
                      Text(
                        item.snippet,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: DesktopText.rowSnippet(context),
                      ),
                    ],
                    const SizedBox(height: 4),
                    Wrap(
                      spacing: 8,
                      runSpacing: 2,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: <Widget>[
                        Text(
                          _deletedAtLabel(item.deletedAt),
                          style: DesktopText.rowMeta(context),
                        ),
                        if (remaining != null)
                          Text(
                            '剩余 $remaining 天',
                            style: DesktopText.rowMeta(context).copyWith(
                              color: remaining <= 3
                                  ? DesktopTokens.warning(context)
                                  : colors.onSurface.withValues(alpha: 0.58),
                            ),
                          ),
                        for (final tag in item.tagLabels)
                          DesktopTagPill(label: tag),
                      ],
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 4),
              _RowActionButton(
                tooltip: '恢复',
                glyph: SettingsGlyph.history,
                onTap: onRestore,
              ),
              _RowActionButton(
                tooltip: '彻底删除',
                glyph: SettingsGlyph.trash,
                color: DesktopTokens.danger(context),
                onTap: onPurge,
              ),
            ],
          ),
        ),
      ),
    );
  }

  String _deletedAtLabel(DateTime? deletedAt) {
    if (deletedAt == null) {
      return '删除时间未知';
    }
    return '删除于 ${TimeUtils.formatDateTime(deletedAt)}';
  }
}

class _RowActionButton extends StatelessWidget {
  const _RowActionButton({
    required this.tooltip,
    required this.glyph,
    required this.onTap,
    this.color,
  });

  final String tooltip;
  final SettingsGlyph glyph;
  final VoidCallback onTap;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      waitDuration: const Duration(milliseconds: 450),
      child: Semantics(
        button: true,
        label: tooltip,
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          child: Material(
            color: Colors.transparent,
            borderRadius: BorderRadius.circular(8),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: onTap,
              hoverColor: DesktopTokens.hover(context),
              borderRadius: BorderRadius.circular(8),
              child: SizedBox(
                width: 32,
                height: 32,
                child: Center(
                  child: SettingsIcon(
                    glyph,
                    size: 17,
                    color: color ?? DesktopTokens.icon(context),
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

// ── 勾选框 ───────────────────────────────────────────────────────────────────

class _SelectAllCheckbox extends StatelessWidget {
  const _SelectAllCheckbox({
    required this.checked,
    required this.onTap,
    required this.label,
  });

  final bool checked;
  final VoidCallback? onTap;
  final String label;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(6),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          _RowCheckbox(checked: checked, onTap: onTap),
          const SizedBox(width: 6),
          Text(label, style: DesktopText.meta(context)),
        ],
      ),
    );
  }
}

class _RowCheckbox extends StatelessWidget {
  const _RowCheckbox({required this.checked, required this.onTap});

  final bool checked;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final accent = DesktopTokens.accent(context);
    final isGlass = DesktopTokens.isLiquidGlass(context);
    final radius = BorderRadius.circular(isGlass ? 999 : 6);
    return Tooltip(
      message: checked ? '取消选择' : '选择',
      waitDuration: const Duration(milliseconds: 450),
      child: Semantics(
        button: true,
        label: checked ? '取消选择' : '选择',
        selected: checked,
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          child: InkWell(
            onTap: onTap,
            borderRadius: radius,
            child: Container(
              width: 18,
              height: 18,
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
