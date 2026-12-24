import 'package:flutter/material.dart';
import 'package:inkpaper/models/webdav_config.dart';
import 'package:inkpaper/models/webdav_transfer_result.dart';
import 'package:inkpaper/screens/desktop/desktop_note_text.dart';
import 'package:inkpaper/screens/desktop/desktop_paper.dart';
import 'package:inkpaper/screens/desktop/desktop_style.dart';
import 'package:inkpaper/screens/desktop/desktop_tag_tree.dart';
import 'package:inkpaper/screens/desktop/state/desktop_workspace_controller.dart';
import 'package:inkpaper/widgets/settings_icons.dart';
import 'package:inkpaper/widgets/settings_kit.dart';

/// 桌面端左侧导航当前所在的视图。
enum DesktopSection { all, recent, pinned, todo, tag }

/// 左侧导航栏：全部笔记 / 最近 / 置顶 / 待办 / 标签树 / 随机漫步 / 设置 / 同步状态。
///
/// 视觉遵循纸本目录规范：纯色纸面、发丝分隔线、线框图标；选中项只把图标与
/// 文字换成强调色并在行首亮一条 2px 主色竖线，不铺整行圆角底色。
class DesktopNavPanel extends StatelessWidget {
  const DesktopNavPanel({
    required this.section,
    required this.view,
    required this.activeTag,
    required this.collapsed,
    required this.totalNotes,
    required this.trashCount,
    required this.conflictCount,
    required this.tagTree,
    required this.expandedTags,
    required this.webDavConfig,
    required this.lastWebDavResult,
    required this.webDavSyncing,
    required this.onNewNote,
    required this.onSelectSection,
    required this.onSelectView,
    required this.onSelectTag,
    required this.onToggleTagExpanded,
    required this.onTagContextMenu,
    required this.onOpenSettings,
    required this.onSyncNow,
    required this.onOpenWebDav,
    this.showBrand = false,
    super.key,
  });

  final DesktopSection section;
  final DesktopWorkspaceView view;
  final String? activeTag;
  final bool collapsed;
  final int totalNotes;
  final int trashCount;
  final int conflictCount;
  final List<DesktopTagNode> tagTree;
  final Set<String> expandedTags;
  final WebDavConfig webDavConfig;
  final WebDavTransferResult? lastWebDavResult;
  final bool webDavSyncing;
  final VoidCallback onNewNote;
  final ValueChanged<DesktopSection> onSelectSection;
  final ValueChanged<DesktopWorkspaceView> onSelectView;
  final ValueChanged<String> onSelectTag;
  final ValueChanged<String> onToggleTagExpanded;
  final void Function(String tag, Offset globalPosition) onTagContextMenu;

  /// 打开左侧设置抽屉（桌面端设置入口不再是整页路由）。
  final VoidCallback onOpenSettings;
  final VoidCallback onSyncNow;
  final VoidCallback onOpenWebDav;

  /// 是否在导航栏内部渲染品牌头；壳层默认 false（品牌由标题栏承载）。
  final bool showBrand;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: DesktopTokens.navSurface(context),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (showBrand) _buildBrand(context) else const SizedBox(height: 10),
          Padding(
            padding: EdgeInsets.fromLTRB(
              collapsed ? 12 : 16,
              showBrand ? 4 : 0,
              collapsed ? 12 : 16,
              10,
            ),
            child: _NewNoteButton(onTap: onNewNote, collapsed: collapsed),
          ),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
              children: [
                _NavItem(
                  glyph: SettingsGlyph.book,
                  label: '全部笔记',
                  collapsed: collapsed,
                  selected: view == DesktopWorkspaceView.notes &&
                      section == DesktopSection.all,
                  trailing: totalNotes > 0 ? '$totalNotes' : null,
                  tooltip: '全部笔记',
                  onTap: () => onSelectSection(DesktopSection.all),
                ),
                _NavItem(
                  glyph: SettingsGlyph.clock,
                  label: '最近笔记',
                  collapsed: collapsed,
                  selected: view == DesktopWorkspaceView.notes &&
                      section == DesktopSection.recent,
                  tooltip: '最近笔记',
                  onTap: () => onSelectSection(DesktopSection.recent),
                ),
                _NavItem(
                  glyph: SettingsGlyph.pin,
                  label: '置顶笔记',
                  collapsed: collapsed,
                  selected: view == DesktopWorkspaceView.notes &&
                      section == DesktopSection.pinned,
                  tooltip: '置顶笔记',
                  onTap: () => onSelectSection(DesktopSection.pinned),
                ),
                _NavItem(
                  glyph: SettingsGlyph.checklist,
                  label: '待办事项',
                  collapsed: collapsed,
                  selected: view == DesktopWorkspaceView.todo,
                  tooltip: '待办事项',
                  onTap: () => onSelectView(DesktopWorkspaceView.todo),
                ),
                _NavItem(
                  glyph: SettingsGlyph.trash,
                  label: '最近删除',
                  collapsed: collapsed,
                  selected: view == DesktopWorkspaceView.trash,
                  trailing: trashCount > 0 ? '$trashCount' : null,
                  tooltip: '最近删除',
                  onTap: () => onSelectView(DesktopWorkspaceView.trash),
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
                            child: SettingsIcon(
                              SettingsGlyph.tag,
                              size: 14,
                              color: DesktopTokens.faint(context),
                            ),
                          ),
                      ],
                    ),
                  ),
                  if (tagTree.isEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 4,
                      ),
                      child: Text(
                        '还没有标签，在笔记里输入 #标签',
                        style: DesktopText.meta(context),
                      ),
                    )
                  else
                    for (final node in tagTree)
                      ..._buildTagRows(context, node, 0),
                ],
              ],
            ),
          ),
          DesktopTokens.hairlineDivider(context),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            child: Column(
              children: [
                _NavItem(
                  glyph: SettingsGlyph.shuffle,
                  label: '随机漫步',
                  collapsed: collapsed,
                  selected: view == DesktopWorkspaceView.randomWalk,
                  tooltip: '随机漫步',
                  onTap: () => onSelectView(DesktopWorkspaceView.randomWalk),
                ),
                _NavItem(
                  glyph: SettingsGlyph.sparkle,
                  label: 'AI 洞察',
                  collapsed: collapsed,
                  selected: view == DesktopWorkspaceView.aiInsight,
                  tooltip: 'AI 洞察',
                  onTap: () => onSelectView(DesktopWorkspaceView.aiInsight),
                ),
                _NavItem(
                  glyph: SettingsGlyph.chat,
                  label: '问笔记',
                  collapsed: collapsed,
                  selected: view == DesktopWorkspaceView.noteChat,
                  tooltip: '问笔记',
                  onTap: () => onSelectView(DesktopWorkspaceView.noteChat),
                ),
                _NavItem(
                  glyph: SettingsGlyph.settings,
                  label: '设置',
                  collapsed: collapsed,
                  tooltip: '设置',
                  onTap: onOpenSettings,
                ),
              ],
            ),
          ),
          DesktopTokens.hairlineDivider(context),
          _buildSyncCard(context),
        ],
      ),
    );
  }

  Widget _buildBrand(BuildContext context) {
    final accent = DesktopTokens.accent(context);
    return Padding(
      padding:
          EdgeInsets.fromLTRB(collapsed ? 0 : 16, 14, collapsed ? 0 : 12, 8),
      child: Row(
        mainAxisAlignment:
            collapsed ? MainAxisAlignment.center : MainAxisAlignment.start,
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(6),
            child: Image.asset(
              'assets/images/logo.png',
              width: 24,
              height: 24,
              errorBuilder: (_, __, ___) =>
                  SettingsIcon(SettingsGlyph.book, size: 22, color: accent),
            ),
          ),
          if (!collapsed) ...[
            const SizedBox(width: 10),
            Text('InkPaper', style: DesktopText.title(context)),
            const Spacer(),
            // 品牌行右侧保持安静：最多留一个极淡的主色短横，不加重装饰。
            Container(
              width: 14,
              height: 1,
              color: accent.withValues(alpha: 0.35),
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
    final selected = view == DesktopWorkspaceView.notes &&
        section == DesktopSection.tag &&
        activeTag == node.path;
    final accent = DesktopTokens.accent(context);
    final iconColor = selected ? accent : DesktopTokens.icon(context);

    final row = Material(
      color: Colors.transparent,
      borderRadius: BorderRadius.circular(6),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => onSelectTag(node.path),
        onSecondaryTapDown: (details) {
          onTagContextMenu(node.path, details.globalPosition);
        },
        hoverColor: DesktopTokens.hover(context),
        focusColor: accent.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(6),
        child: SizedBox(
          height: 30,
          child: Padding(
            padding: EdgeInsets.only(left: 4.0 + 10.0 * depth, right: 8),
            child: Row(
              children: [
                SizedBox(
                  width: 2,
                  height: 14,
                  child: ColoredBox(
                    color: selected ? accent : Colors.transparent,
                  ),
                ),
                const SizedBox(width: 4),
                SizedBox(
                  width: 18,
                  height: 24,
                  child: hasChildren
                      ? InkWell(
                          customBorder: const CircleBorder(),
                          onTap: () => onToggleTagExpanded(node.path),
                          child: Center(
                            child: SettingsIcon(
                              expanded
                                  ? SettingsGlyph.chevronDown
                                  : SettingsGlyph.chevronRight,
                              size: 13,
                              color: DesktopTokens.faint(context),
                            ),
                          ),
                        )
                      : const SizedBox.shrink(),
                ),
                SettingsIcon(SettingsGlyph.tag, size: 14, color: iconColor),
                const SizedBox(width: 7),
                Expanded(
                  child: Text(
                    node.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: DesktopText.body(context).copyWith(
                      fontSize: 13.5,
                      fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                      color: selected
                          ? accent
                          : Theme.of(context)
                              .colorScheme
                              .onSurface
                              .withValues(alpha: 0.86),
                    ),
                  ),
                ),
                Text(
                  '${node.totalCount}',
                  style: DesktopText.rowMeta(context).copyWith(
                    color: selected
                        ? accent.withValues(alpha: 0.85)
                        : SettingsPalette.value(context),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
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
    final colors = Theme.of(context).colorScheme;
    final accent = DesktopTokens.accent(context);
    final enabled = webDavConfig.enabled && webDavConfig.isValid;
    final lastTime = webDavConfig.lastSyncTime;

    if (collapsed) {
      final warning = DesktopTokens.warning(context);
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (webDavSyncing)
              SizedBox(
                width: 28,
                height: 28,
                child: Center(
                  child: SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(
                      strokeWidth: 1.6,
                      color: accent,
                    ),
                  ),
                ),
              )
            else
              DesktopPaperIconButton(
                tooltip: enabled ? '立即同步（WebDAV）' : '配置 WebDAV 同步',
                glyph: SettingsGlyph.cloud,
                size: 28,
                color: enabled ? accent : DesktopTokens.icon(context),
                onTap: enabled && !webDavSyncing ? onSyncNow : onOpenWebDav,
              ),
            if (conflictCount > 0)
              Tooltip(
                message: '同步冲突 $conflictCount 项',
                child: InkWell(
                  onTap: () => onSelectView(DesktopWorkspaceView.syncConflict),
                  child: Padding(
                    padding: const EdgeInsets.all(4),
                    child: SettingsIcon(
                      SettingsGlyph.warning,
                      size: 16,
                      color: warning,
                    ),
                  ),
                ),
              ),
          ],
        ),
      );
    }

    final result = lastWebDavResult;
    final failed = result != null && !result.success;
    final danger = DesktopTokens.danger(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 8, 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              SettingsIcon(
                SettingsGlyph.cloud,
                size: 16,
                color: failed
                    ? danger
                    : enabled
                        ? accent
                        : DesktopTokens.icon(context),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  enabled ? 'WebDAV 同步' : 'WebDAV 未启用',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                    height: 1.3,
                    color: colors.onSurface,
                  ),
                ),
              ),
              if (enabled && webDavSyncing)
                Padding(
                  padding: const EdgeInsets.all(7),
                  child: SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(
                      strokeWidth: 1.6,
                      color: accent,
                    ),
                  ),
                )
              else if (enabled)
                DesktopPaperIconButton(
                  tooltip: '立即同步',
                  glyph: SettingsGlyph.refresh,
                  size: 28,
                  iconSize: 16,
                  onTap: onSyncNow,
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
            style: DesktopText.meta(context).copyWith(fontSize: 12),
          ),
          if (failed)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(
                '上次同步失败',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: DesktopText.meta(context)
                    .copyWith(fontSize: 12, color: danger),
              ),
            ),
          if (conflictCount > 0)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Material(
                color: Colors.transparent,
                borderRadius: BorderRadius.circular(3),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  onTap: () => onSelectView(DesktopWorkspaceView.syncConflict),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 3),
                    child: Row(
                      children: [
                        SettingsIcon(
                          SettingsGlyph.warning,
                          size: 14,
                          color: DesktopTokens.warning(context),
                        ),
                        const SizedBox(width: 5),
                        Expanded(
                          child: Text(
                            '同步冲突 $conflictCount 项',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: DesktopText.meta(context).copyWith(
                              fontSize: 12,
                              fontWeight: FontWeight.w500,
                              color: DesktopTokens.warning(context),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          const SizedBox(height: 4),
          Material(
            color: Colors.transparent,
            borderRadius: BorderRadius.circular(3),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: onOpenWebDav,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Text(
                  enabled ? '同步设置' : '配置同步',
                  style: TextStyle(
                    fontSize: 12.5,
                    height: 1.3,
                    fontWeight: FontWeight.w500,
                    color: accent,
                  ),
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
    final accent = DesktopTokens.accent(context);
    final onAccent = DesktopTokens.onAccent(context);
    final shape =
        RoundedRectangleBorder(borderRadius: BorderRadius.circular(10));

    final button = Material(
      color: accent,
      shape: shape,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        hoverColor: onAccent.withValues(alpha: 0.08),
        focusColor: onAccent.withValues(alpha: 0.12),
        child: SizedBox(
          height: 40,
          child: collapsed
              ? Center(
                  child: SettingsIcon(
                    SettingsGlyph.plus,
                    size: 18,
                    color: onAccent,
                  ),
                )
              : Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: Row(
                    children: [
                      SettingsIcon(
                        SettingsGlyph.plus,
                        size: 17,
                        color: onAccent,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          '新建笔记',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w600,
                            height: 1.3,
                            letterSpacing: 0.2,
                            color: onAccent,
                          ),
                        ),
                      ),
                      const SizedBox(width: 4),
                      Text(
                        'Ctrl+N',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w400,
                          color: onAccent.withValues(alpha: 0.72),
                        ),
                      ),
                    ],
                  ),
                ),
        ),
      ),
    );

    if (collapsed) {
      return Tooltip(message: '新建笔记 (Ctrl+N)', child: button);
    }
    return button;
  }
}

class _NavItem extends StatelessWidget {
  const _NavItem({
    required this.glyph,
    required this.label,
    required this.collapsed,
    required this.tooltip,
    required this.onTap,
    this.selected = false,
    this.trailing,
  });

  final SettingsGlyph glyph;
  final String label;
  final bool collapsed;
  final String tooltip;
  final VoidCallback onTap;
  final bool selected;
  final String? trailing;

  @override
  Widget build(BuildContext context) {
    final accent = DesktopTokens.accent(context);
    final isSelected = selected;
    final iconColor = isSelected ? accent : DesktopTokens.icon(context);

    final content = Semantics(
      button: true,
      selected: isSelected,
      label: label,
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(6),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          hoverColor: DesktopTokens.hover(context),
          focusColor: accent.withValues(alpha: 0.10),
          borderRadius: BorderRadius.circular(6),
          child: SizedBox(
            height: DesktopTokens.navItemHeight,
            child: collapsed
                ? Center(
                    child: SettingsIcon(
                      glyph,
                      size: 19,
                      color: iconColor,
                    ),
                  )
                : Padding(
                    padding: const EdgeInsets.only(left: 4, right: 10),
                    child: Row(
                      children: [
                        SizedBox(
                          width: 2,
                          height: 16,
                          child: ColoredBox(
                            color: isSelected ? accent : Colors.transparent,
                          ),
                        ),
                        const SizedBox(width: 6),
                        SettingsIcon(
                          glyph,
                          size: DesktopTokens.navIconSize,
                          color: iconColor,
                        ),
                        const SizedBox(width: DesktopTokens.navIconGap),
                        Expanded(
                          child: Text(
                            label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: DesktopText.navItem(
                              context,
                              selected: isSelected,
                            ),
                          ),
                        ),
                        if (trailing != null)
                          Text(
                            trailing!,
                            style: DesktopText.rowMeta(context).copyWith(
                              color: isSelected
                                  ? accent.withValues(alpha: 0.85)
                                  : SettingsPalette.value(context),
                            ),
                          ),
                      ],
                    ),
                  ),
          ),
        ),
      ),
    );

    return collapsed ? Tooltip(message: tooltip, child: content) : content;
  }
}
