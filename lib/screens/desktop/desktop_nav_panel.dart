import 'package:flutter/material.dart';
import 'package:inkpaper/models/webdav_config.dart';
import 'package:inkpaper/models/webdav_transfer_result.dart';
import 'package:inkpaper/screens/desktop/desktop_note_text.dart';
import 'package:inkpaper/screens/desktop/desktop_style.dart';
import 'package:inkpaper/screens/desktop/desktop_tag_tree.dart';

/// 桌面端左侧导航当前所在的视图。
enum DesktopSection { all, recent, pinned, todo, tag }

/// 左侧导航栏：全部笔记 / 最近 / 置顶 / 待办 / 标签树 / 随机漫步 / 设置 / 同步状态。
class DesktopNavPanel extends StatelessWidget {
  const DesktopNavPanel({
    required this.section,
    required this.activeTag,
    required this.collapsed,
    required this.totalNotes,
    required this.tagTree,
    required this.expandedTags,
    required this.webDavConfig,
    required this.lastWebDavResult,
    required this.webDavSyncing,
    required this.onNewNote,
    required this.onSelectSection,
    required this.onSelectTag,
    required this.onToggleTagExpanded,
    required this.onTagContextMenu,
    required this.onOpenRoute,
    required this.onSyncNow,
    required this.onOpenWebDav,
    super.key,
  });

  final DesktopSection section;
  final String? activeTag;
  final bool collapsed;
  final int totalNotes;
  final List<DesktopTagNode> tagTree;
  final Set<String> expandedTags;
  final WebDavConfig webDavConfig;
  final WebDavTransferResult? lastWebDavResult;
  final bool webDavSyncing;
  final VoidCallback onNewNote;
  final ValueChanged<DesktopSection> onSelectSection;
  final ValueChanged<String> onSelectTag;
  final ValueChanged<String> onToggleTagExpanded;
  final void Function(String tag, Offset globalPosition) onTagContextMenu;
  final void Function(String routeName) onOpenRoute;
  final VoidCallback onSyncNow;
  final VoidCallback onOpenWebDav;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Material(
      color: scheme.surfaceContainerLow,
      child: SizedBox(
        width: collapsed
            ? DesktopTokens.navCollapsedWidth
            : DesktopTokens.navExpandedWidth,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _buildBrand(context),
            if (!collapsed)
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 4, 12, 10),
                child: _NewNoteButton(onTap: onNewNote, collapsed: false),
              )
            else
              Padding(
                padding: const EdgeInsets.fromLTRB(10, 4, 10, 10),
                child: _NewNoteButton(onTap: onNewNote, collapsed: true),
              ),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
                children: [
                  _NavItem(
                    icon: Icons.notes_rounded,
                    label: '全部笔记',
                    collapsed: collapsed,
                    selected: section == DesktopSection.all,
                    trailing: totalNotes > 0 ? '$totalNotes' : null,
                    tooltip: '全部笔记',
                    onTap: () => onSelectSection(DesktopSection.all),
                  ),
                  _NavItem(
                    icon: Icons.schedule_rounded,
                    label: '最近笔记',
                    collapsed: collapsed,
                    selected: section == DesktopSection.recent,
                    tooltip: '最近笔记',
                    onTap: () => onSelectSection(DesktopSection.recent),
                  ),
                  _NavItem(
                    icon: Icons.push_pin_outlined,
                    label: '置顶笔记',
                    collapsed: collapsed,
                    selected: section == DesktopSection.pinned,
                    tooltip: '置顶笔记',
                    onTap: () => onSelectSection(DesktopSection.pinned),
                  ),
                  _NavItem(
                    icon: Icons.checklist_rounded,
                    label: '待办事项',
                    collapsed: collapsed,
                    selected: section == DesktopSection.todo,
                    tooltip: '待办事项',
                    onTap: () => onSelectSection(DesktopSection.todo),
                  ),
                  if (!collapsed) ...[
                    const SizedBox(height: 14),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(10, 0, 4, 6),
                      child: Row(
                        children: [
                          Text('标签', style: DesktopText.sectionLabel(context)),
                          const Spacer(),
                          if (tagTree.isNotEmpty)
                            Tooltip(
                              message: '在「全部笔记」中管理标签',
                              child: Icon(
                                Icons.sell_outlined,
                                size: 14,
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                        ],
                      ),
                    ),
                  ] else
                    const SizedBox(height: 10),
                  if (tagTree.isEmpty)
                    Padding(
                      padding: EdgeInsets.symmetric(
                        horizontal: collapsed ? 6 : 10,
                        vertical: 4,
                      ),
                      child: collapsed
                          ? Icon(
                              Icons.sell_outlined,
                              size: 18,
                              color: scheme.onSurfaceVariant.withValues(
                                alpha: 0.6,
                              ),
                            )
                          : Text(
                              '还没有标签，在笔记里输入 #标签',
                              style: DesktopText.meta(context),
                            ),
                    )
                  else
                    for (final node in tagTree)
                      ..._buildTagRows(context, node, 0),
                ],
              ),
            ),
            const Divider(height: 1),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
              child: Column(
                children: [
                  _NavItem(
                    icon: Icons.shuffle_rounded,
                    label: '随机漫步',
                    collapsed: collapsed,
                    tooltip: '随机漫步',
                    onTap: () => onOpenRoute('randomWalk'),
                  ),
                  _NavItem(
                    icon: Icons.auto_awesome_outlined,
                    label: 'AI 洞察',
                    collapsed: collapsed,
                    tooltip: 'AI 洞察',
                    onTap: () => onOpenRoute('aiInsight'),
                  ),
                  _NavItem(
                    icon: Icons.forum_outlined,
                    label: '问笔记',
                    collapsed: collapsed,
                    tooltip: '问笔记',
                    onTap: () => onOpenRoute('noteChat'),
                  ),
                  _NavItem(
                    icon: Icons.settings_outlined,
                    label: '设置',
                    collapsed: collapsed,
                    tooltip: '设置',
                    onTap: () => onOpenRoute('settings'),
                  ),
                ],
              ),
            ),
            const Divider(height: 1),
            _buildSyncCard(context),
          ],
        ),
      ),
    );
  }

  Widget _buildBrand(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding:
          EdgeInsets.fromLTRB(collapsed ? 0 : 16, 14, collapsed ? 0 : 12, 10),
      child: Row(
        mainAxisAlignment:
            collapsed ? MainAxisAlignment.center : MainAxisAlignment.start,
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(7),
            child: Image.asset(
              'assets/images/logo.png',
              width: 26,
              height: 26,
              errorBuilder: (_, __, ___) => Icon(
                Icons.menu_book_rounded,
                size: 24,
                color: scheme.primary,
              ),
            ),
          ),
          if (!collapsed) ...[
            const SizedBox(width: 10),
            Text(
              'InkPaper',
              style: Theme.of(context).textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                    letterSpacing: 0.2,
                  ),
            ),
          ],
        ],
      ),
    );
  }

  List<Widget> _buildTagRows(
    BuildContext context,
    DesktopTagNode node,
    int depth,
  ) {
    final rows = <Widget>[];
    final hasChildren = node.children.isNotEmpty;
    final expanded = expandedTags.contains(node.path);
    final selected = section == DesktopSection.tag && activeTag == node.path;
    final scheme = Theme.of(context).colorScheme;

    final row = _HoverRegion(
      builder: (context, hovered) {
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => onSelectTag(node.path),
          onSecondaryTapDown: (details) {
            onTagContextMenu(node.path, details.globalPosition);
          },
          child: Container(
            height: 30,
            margin: EdgeInsets.only(left: 10.0 * depth, bottom: 1),
            padding: const EdgeInsets.only(right: 6),
            decoration: BoxDecoration(
              color: selected
                  ? desktopSelectedColor(context)
                  : hovered
                      ? desktopHoverColor(context)
                      : Colors.transparent,
              borderRadius: BorderRadius.circular(6),
            ),
            child: Row(
              children: [
                SizedBox(
                  width: 20,
                  child: hasChildren
                      ? InkWell(
                          customBorder: const CircleBorder(),
                          onTap: () => onToggleTagExpanded(node.path),
                          child: Icon(
                            expanded
                                ? Icons.keyboard_arrow_down_rounded
                                : Icons.keyboard_arrow_right_rounded,
                            size: 16,
                            color: scheme.onSurfaceVariant,
                          ),
                        )
                      : const SizedBox.shrink(),
                ),
                Icon(
                  depth == 0
                      ? Icons.sell_outlined
                      : Icons.label_outline_rounded,
                  size: 15,
                  color: selected ? scheme.primary : scheme.onSurfaceVariant,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    node.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: DesktopText.body(context).copyWith(
                      fontSize: 13.5,
                      fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                      color: selected
                          ? scheme.primary
                          : scheme.onSurface.withValues(alpha: 0.86),
                    ),
                  ),
                ),
                Text(
                  '${node.totalCount}',
                  style: DesktopText.meta(context).copyWith(fontSize: 11.5),
                ),
              ],
            ),
          ),
        );
      },
    );
    rows.add(row);
    if (hasChildren && expanded) {
      for (final child in node.sortedChildren) {
        rows.addAll(_buildTagRows(context, child, depth + 1));
      }
    }
    return rows;
  }

  Widget _buildSyncCard(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final enabled = webDavConfig.enabled && webDavConfig.isValid;
    final lastTime = webDavConfig.lastSyncTime;

    if (collapsed) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Center(
          child: IconButton(
            tooltip: enabled
                ? (webDavSyncing ? '正在同步…' : '立即同步（WebDAV）')
                : '配置 WebDAV 同步',
            onPressed: enabled && !webDavSyncing ? onSyncNow : onOpenWebDav,
            icon: webDavSyncing
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : Icon(
                    enabled
                        ? Icons.cloud_done_outlined
                        : Icons.cloud_off_outlined,
                    size: 20,
                    color: enabled ? scheme.primary : scheme.onSurfaceVariant,
                  ),
          ),
        ),
      );
    }

    final result = lastWebDavResult;
    final failed = result != null && !result.success;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                enabled ? Icons.cloud_done_outlined : Icons.cloud_off_outlined,
                size: 16,
                color: failed
                    ? scheme.error
                    : enabled
                        ? scheme.primary
                        : scheme.onSurfaceVariant,
              ),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  enabled ? 'WebDAV 同步' : 'WebDAV 未启用',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: DesktopText.body(context).copyWith(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              if (enabled)
                Tooltip(
                  message: '立即同步',
                  child: IconButton(
                    visualDensity: VisualDensity.compact,
                    padding: EdgeInsets.zero,
                    constraints:
                        const BoxConstraints.tightFor(width: 28, height: 28),
                    onPressed: webDavSyncing ? null : onSyncNow,
                    icon: webDavSyncing
                        ? const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Icon(Icons.sync_rounded, size: 18),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 2),
          Text(
            enabled
                ? (lastTime != null
                    ? '上次同步 ${DesktopNoteText.formatTime(lastTime)}'
                    : '尚未同步')
                : '点击配置自己的 WebDAV 空间',
            style: DesktopText.meta(context).copyWith(fontSize: 11.5),
          ),
          if (failed)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(
                '上次同步失败',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: DesktopText.meta(context)
                    .copyWith(fontSize: 11.5, color: scheme.error),
              ),
            ),
          const SizedBox(height: 6),
          InkWell(
            onTap: onOpenWebDav,
            borderRadius: BorderRadius.circular(4),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: Text(
                enabled ? '同步设置' : '配置同步',
                style: DesktopText.meta(context).copyWith(
                  fontSize: 12,
                  color: scheme.primary,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _NewNoteButton extends StatelessWidget {
  const _NewNoteButton({required this.onTap, required this.collapsed});

  final VoidCallback onTap;
  final bool collapsed;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    if (collapsed) {
      return Tooltip(
        message: '新建笔记 (Ctrl+N)',
        child: IconButton(
          onPressed: onTap,
          style: IconButton.styleFrom(
            backgroundColor: scheme.primary,
            foregroundColor: scheme.onPrimary,
            minimumSize: const Size(40, 40),
          ),
          icon: const Icon(Icons.add_rounded, size: 20),
        ),
      );
    }
    return SizedBox(
      height: 36,
      child: FilledButton.icon(
        onPressed: onTap,
        style: FilledButton.styleFrom(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(8),
          ),
          textStyle: const TextStyle(
            fontSize: 13.5,
            fontWeight: FontWeight.w600,
          ),
        ),
        icon: const Icon(Icons.add_rounded, size: 18),
        label: const Row(
          children: [
            Text('新建笔记'),
            Spacer(),
            Text(
              'Ctrl+N',
              style: TextStyle(fontSize: 11, fontWeight: FontWeight.w400),
            ),
          ],
        ),
      ),
    );
  }
}

class _NavItem extends StatelessWidget {
  const _NavItem({
    required this.icon,
    required this.label,
    required this.collapsed,
    required this.tooltip,
    required this.onTap,
    this.selected = false,
    this.trailing,
  });

  final IconData icon;
  final String label;
  final bool collapsed;
  final String tooltip;
  final VoidCallback onTap;
  final bool selected;
  final String? trailing;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isSelected = selected;

    final content = _HoverRegion(
      builder: (context, hovered) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: onTap,
        child: Container(
          height: 34,
          margin: const EdgeInsets.only(bottom: 2),
          padding: EdgeInsets.symmetric(horizontal: collapsed ? 0 : 10),
          decoration: BoxDecoration(
            color: isSelected
                ? desktopSelectedColor(context)
                : hovered
                    ? desktopHoverColor(context)
                    : Colors.transparent,
            borderRadius: BorderRadius.circular(7),
          ),
          child: Row(
            mainAxisAlignment:
                collapsed ? MainAxisAlignment.center : MainAxisAlignment.start,
            children: [
              Icon(
                icon,
                size: 18,
                color: isSelected ? scheme.primary : scheme.onSurfaceVariant,
              ),
              if (!collapsed) ...[
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: DesktopText.body(context).copyWith(
                      fontSize: 13.5,
                      fontWeight:
                          isSelected ? FontWeight.w600 : FontWeight.w400,
                      color: isSelected
                          ? scheme.primary
                          : scheme.onSurface.withValues(alpha: 0.88),
                    ),
                  ),
                ),
                if (trailing != null)
                  Text(
                    trailing!,
                    style: DesktopText.meta(context).copyWith(fontSize: 11.5),
                  ),
              ],
            ],
          ),
        ),
      ),
    );

    return collapsed ? Tooltip(message: tooltip, child: content) : content;
  }
}

/// 追踪鼠标悬停状态的轻量包装（桌面交互的基础反馈）。
class _HoverRegion extends StatefulWidget {
  const _HoverRegion({required this.builder});

  final Widget Function(BuildContext context, bool hovered) builder;

  @override
  State<_HoverRegion> createState() => _HoverRegionState();
}

class _HoverRegionState extends State<_HoverRegion> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: widget.builder(context, _hovered),
    );
  }
}
