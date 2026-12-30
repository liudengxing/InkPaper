// ============================================================================
// WP-09 · 多选批量操作浮条
//
// 选中条数 > 0 时贴在列表底部的纸本浮层：加标签 / 置顶 / 导出 Markdown / 删除，
// 右侧显示「已选 N 条」并提供取消选择。selectedCount == 0 时返回
// [SizedBox.shrink]（也可由主控条件渲染，本组件内部已兜底）。
//
// 视觉：elevatedSurface 底 + 1px hairline 描边 + 极轻投影，10px 圆角；
// 图标一律 [SettingsGlyph] 线框，颜色一律走 [DesktopTokens] / 主题色。
// 删除为直出回调：二次确认弹窗由主控（连接器 / AppProvider 流程）统一弹，
// 本组件不内置确认态，避免把平台交互塞在纯展示条里。
// ============================================================================

import 'package:flutter/material.dart';
import 'package:inkpaper/screens/desktop/desktop_liquid_glass.dart';
import 'package:inkpaper/screens/desktop/desktop_style.dart';
import 'package:inkpaper/widgets/settings_icons.dart';

/// 多选批量操作底部浮条。
class DesktopBatchActionBar extends StatelessWidget {
  const DesktopBatchActionBar({
    required this.selectedIds,
    required this.onAddTags,
    required this.onPin,
    required this.onExportMarkdown,
    required this.onDelete,
    required this.onClearSelection,
    this.totalCount,
    super.key,
  });

  /// 当前多选 id 集合；空集合时整条不渲染。
  final Set<String> selectedIds;

  /// 可选：当前列表总条数（预留展示，当前浮条只显示已选条数）。
  final int? totalCount;

  /// 批量加标签（主控接入标签选择弹窗与 `AppProvider.updateNoteTags`）。
  final ValueChanged<Set<String>> onAddTags;

  /// 批量置顶 / 取消置顶（主控接入 `AppProvider.togglePinStatus`）。
  final ValueChanged<Set<String>> onPin;

  /// 批量导出 Markdown（主控接入文件选择 / 落盘流程）。
  final ValueChanged<Set<String>> onExportMarkdown;

  /// 批量删除（主控统一弹确认后接 `AppProvider.deleteNote`）。
  final ValueChanged<Set<String>> onDelete;

  /// 取消多选并清空集合（Esc / × 按钮）。
  final VoidCallback onClearSelection;

  int get selectedCount => selectedIds.length;

  @override
  Widget build(BuildContext context) {
    if (selectedCount == 0) {
      return const SizedBox.shrink();
    }
    final danger = DesktopTokens.danger(context);
    final ink = Theme.of(context).colorScheme.onSurface;
    final isGlass = DesktopTokens.isLiquidGlass(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;

    final barContent = SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          _BatchActionButton(
            glyph: SettingsGlyph.tag,
            label: '加标签',
            tooltip: '为选中的 $selectedCount 条笔记添加标签',
            color: ink,
            onTap: () => onAddTags(selectedIds),
          ),
          _BatchActionButton(
            glyph: SettingsGlyph.pin,
            label: '置顶',
            tooltip: '置顶 / 取消置顶选中的 $selectedCount 条笔记',
            color: ink,
            onTap: () => onPin(selectedIds),
          ),
          _BatchActionButton(
            glyph: SettingsGlyph.download,
            label: '导出 Markdown',
            tooltip: '把选中的 $selectedCount 条笔记导出为 Markdown',
            color: ink,
            onTap: () => onExportMarkdown(selectedIds),
          ),
          _BatchActionButton(
            glyph: SettingsGlyph.trash,
            label: '删除',
            tooltip: '删除选中的 $selectedCount 条笔记',
            color: danger,
            destructive: true,
            onTap: () => onDelete(selectedIds),
          ),
          const SizedBox(width: 8),
          Text(
            '已选 $selectedCount 条',
            style: DesktopText.meta(context).copyWith(
              color: DesktopTokens.muted(context),
            ),
          ),
          const SizedBox(width: 4),
          Tooltip(
            message: '取消选择 (Esc)',
            waitDuration: const Duration(milliseconds: 450),
            child: Semantics(
              button: true,
              label: '取消选择 (Esc)',
              child: Material(
                color: Colors.transparent,
                borderRadius: BorderRadius.circular(8),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  onTap: onClearSelection,
                  hoverColor: DesktopTokens.hover(context),
                  borderRadius: BorderRadius.circular(8),
                  child: Padding(
                    padding: const EdgeInsets.all(6),
                    child: SettingsIcon(
                      SettingsGlyph.close,
                      size: 15,
                      color: DesktopTokens.icon(context),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );

    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 4, 8, 8),
      child: isGlass
          ? LiquidGlassSurface(
              borderRadius: 16,
              tintColor:
                  isDark ? const Color(0xD2181B24) : const Color(0xD6FFFFFF),
              shadows: isDark
                  ? DesktopDarkLiquidGlassTokens.floatingPillShadow
                  : DesktopLiquidGlassTokens.floatingPillShadow,
              enableCursorSpecular: false,
              child: barContent,
            )
          : DecoratedBox(
              decoration: BoxDecoration(
                color: DesktopTokens.elevatedSurface(context),
                borderRadius: BorderRadius.circular(10),
                border:
                    Border.all(color: DesktopTokens.noteCardBorder(context)),
                boxShadow: DesktopTokens.elevatedShadow(context),
              ),
              child: barContent,
            ),
    );
  }
}

/// 批量条上的单个线框图标 + 中文标签按钮。
class _BatchActionButton extends StatelessWidget {
  const _BatchActionButton({
    required this.glyph,
    required this.label,
    required this.tooltip,
    required this.color,
    required this.onTap,
    this.destructive = false,
  });

  final SettingsGlyph glyph;
  final String label;
  final String tooltip;
  final Color color;
  final bool destructive;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      waitDuration: const Duration(milliseconds: 450),
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: Semantics(
          button: true,
          label: tooltip,
          child: Material(
            color: Colors.transparent,
            borderRadius: BorderRadius.circular(8),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: onTap,
              hoverColor: DesktopTokens.hover(context),
              borderRadius: BorderRadius.circular(8),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    SettingsIcon(glyph, size: 16, color: color),
                    const SizedBox(width: 6),
                    Text(
                      label,
                      style: DesktopText.navItem(context, selected: false)
                          .copyWith(
                        fontSize: 13,
                        color:
                            destructive ? DesktopTokens.danger(context) : color,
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
}
