import 'package:flutter/foundation.dart' show setEquals;
import 'package:flutter/material.dart';
import 'package:inkpaper/l10n/app_localizations_simple.dart';
import 'package:inkpaper/models/webdav_config.dart';
import 'package:inkpaper/models/webdav_transfer_result.dart';
import 'package:inkpaper/screens/desktop/desktop_note_text.dart';
import 'package:inkpaper/screens/desktop/desktop_paper.dart';
import 'package:inkpaper/screens/desktop/desktop_style.dart';
import 'package:inkpaper/screens/desktop/desktop_tag_tree.dart';
import 'package:inkpaper/screens/desktop/state/desktop_workspace_controller.dart';
import 'package:inkpaper/services/notes_qa_service.dart';
import 'package:inkpaper/widgets/settings_icons.dart';
import 'package:inkpaper/widgets/settings_kit.dart';

/// 桌面端左侧导航当前所在的视图。
enum DesktopSection { all, recent, pinned, todo, tag }

/// 左侧导航栏：全部笔记 / 最近 / 置顶 / 待办 / 标签树 / 随机漫步 / 设置 / 同步状态。
///
/// 视觉遵循素白工作台规范 v2.0：`navSurface` 底面、发丝分隔线、线框图标；
/// 选中项使用 8px 圆角 `selectedWash` 铺底 + 左侧 2.5px 圆角强调色竖线。
class DesktopNavPanel extends StatefulWidget {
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
    this.showAnnualLetter = true,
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

  /// 是否显示年度来信入口（跟随有效期窗口与实验室开关）。
  final bool showAnnualLetter;

  @override
  State<DesktopNavPanel> createState() => _DesktopNavPanelState();
}

class _FlatTagRow {
  const _FlatTagRow({
    required this.node,
    required this.depth,
    required this.expanded,
  });

  final DesktopTagNode node;
  final int depth;
  final bool expanded;
}

class _DesktopNavPanelState extends State<DesktopNavPanel> {
  bool _tagsExpanded = true;
  List<DesktopTagNode>? _cachedTagTree;
  Set<String> _cachedExpandedTags = const <String>{};
  List<_FlatTagRow> _flatTagRows = const <_FlatTagRow>[];

  List<_FlatTagRow> _resolveFlatTagRows() {
    if (identical(_cachedTagTree, widget.tagTree) &&
        setEquals(_cachedExpandedTags, widget.expandedTags)) {
      return _flatTagRows;
    }
    _cachedTagTree = widget.tagTree;
    _cachedExpandedTags = Set<String>.of(widget.expandedTags);
    final rows = <_FlatTagRow>[];
    void visit(DesktopTagNode node, int depth) {
      final hasChildren = node.children.isNotEmpty;
      final expanded = hasChildren && widget.expandedTags.contains(node.path);
      rows.add(_FlatTagRow(node: node, depth: depth, expanded: expanded));
      if (expanded) {
        for (final child in node.sortedChildren) {
          visit(child, depth + 1);
        }
      }
    }

    for (final root in widget.tagTree) {
      visit(root, 0);
    }
    _flatTagRows = rows;
    return rows;
  }

  @override
  Widget build(BuildContext context) {
    final section = widget.section;
    final view = widget.view;
    final activeTag = widget.activeTag;
    final collapsed = widget.collapsed;
    final totalNotes = widget.totalNotes;
    final trashCount = widget.trashCount;
    final tagTree = widget.tagTree;
    final onSelectSection = widget.onSelectSection;
    final onSelectView = widget.onSelectView;
    final onOpenSettings = widget.onOpenSettings;

    final isGlass = DesktopTokens.isLiquidGlass(context);

    return Material(
      color: isGlass ? Colors.transparent : DesktopTokens.navSurface(context),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (widget.showBrand)
            _buildBrand(context)
          else
            SizedBox(height: isGlass ? 12 : 10),
          Expanded(
            child: Builder(
              builder: (context) {
                final flatTagRows = (!collapsed && _tagsExpanded)
                    ? _resolveFlatTagRows()
                    : const <_FlatTagRow>[];
                return CustomScrollView(
                  slivers: [
                    SliverPadding(
                      padding: const EdgeInsets.fromLTRB(8, 0, 8, 0),
                      sliver: SliverList.list(
                        children: [
                          _NavItem(
                            glyph: SettingsGlyph.book,
                            label: '全部笔记',
                            collapsed: collapsed,
                            selected: view == DesktopWorkspaceView.notes &&
                                section == DesktopSection.all,
                            trailing: totalNotes > 0 ? '$totalNotes' : null,
                            tooltip: '全部笔记 (Ctrl+1)',
                            onTap: () => onSelectSection(DesktopSection.all),
                          ),
                          _NavItem(
                            glyph: SettingsGlyph.clock,
                            label: '最近笔记',
                            collapsed: collapsed,
                            selected: view == DesktopWorkspaceView.notes &&
                                section == DesktopSection.recent,
                            tooltip: '最近笔记 (Ctrl+2)',
                            onTap: () => onSelectSection(DesktopSection.recent),
                          ),
                          _NavItem(
                            glyph: SettingsGlyph.pin,
                            label: '置顶笔记',
                            collapsed: collapsed,
                            selected: view == DesktopWorkspaceView.notes &&
                                section == DesktopSection.pinned,
                            tooltip: '置顶笔记 (Ctrl+3)',
                            onTap: () => onSelectSection(DesktopSection.pinned),
                          ),
                          _NavItem(
                            glyph: SettingsGlyph.checklist,
                            label: '待办事项',
                            collapsed: collapsed,
                            selected: view == DesktopWorkspaceView.todo,
                            tooltip: '待办事项 (Ctrl+4)',
                            onTap: () =>
                                onSelectView(DesktopWorkspaceView.todo),
                          ),
                          _NavItem(
                            glyph: SettingsGlyph.trash,
                            label: '最近删除',
                            collapsed: collapsed,
                            selected: view == DesktopWorkspaceView.trash,
                            trailing: trashCount > 0 ? '$trashCount' : null,
                            tooltip: '最近删除',
                            onTap: () =>
                                onSelectView(DesktopWorkspaceView.trash),
                          ),
                          if (!collapsed) ...[
                            const SizedBox(height: 14),
                            MouseRegion(
                              cursor: SystemMouseCursors.click,
                              child: Material(
                                color: Colors.transparent,
                                borderRadius: BorderRadius.circular(6),
                                clipBehavior: Clip.antiAlias,
                                child: InkWell(
                                  key:
                                      const ValueKey('desktop-nav-tags-header'),
                                  onTap: () => setState(
                                    () => _tagsExpanded = !_tagsExpanded,
                                  ),
                                  hoverColor: DesktopTokens.hover(context),
                                  borderRadius: BorderRadius.circular(6),
                                  child: Padding(
                                    padding:
                                        const EdgeInsets.fromLTRB(6, 4, 6, 4),
                                    child: Row(
                                      children: [
                                        SettingsIcon(
                                          _tagsExpanded
                                              ? SettingsGlyph.chevronDown
                                              : SettingsGlyph.chevronRight,
                                          size: 13,
                                          color: DesktopTokens.faint(context),
                                        ),
                                        const SizedBox(width: 4),
                                        Text(
                                          '标签',
                                          style:
                                              DesktopText.sectionLabel(context),
                                        ),
                                        const Spacer(),
                                        if (tagTree.isNotEmpty)
                                          Tooltip(
                                            message: '在「全部笔记」中管理标签',
                                            child: SettingsIcon(
                                              SettingsGlyph.tag,
                                              size: 14,
                                              color:
                                                  DesktopTokens.faint(context),
                                            ),
                                          ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                            ),
                            if (_tagsExpanded) ...[
                              const SizedBox(height: 2),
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
                                ),
                            ],
                          ],
                        ],
                      ),
                    ),
                    if (flatTagRows.isNotEmpty)
                      SliverPadding(
                        padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
                        sliver: SliverList.builder(
                          itemCount: flatTagRows.length,
                          itemBuilder: (context, index) => _buildTagRow(
                            context,
                            flatTagRows[index],
                            activeTag: activeTag,
                          ),
                        ),
                      )
                    else
                      const SliverToBoxAdapter(child: SizedBox(height: 8)),
                  ],
                );
              },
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
                if (widget.showAnnualLetter)
                  _NavItem(
                    glyph: SettingsGlyph.email,
                    label: AppLocalizationsSimple.of(context)
                            ?.annualLetterEntryLabel(
                          NotesQaService.resolveAnnualLetterYear(),
                        ) ??
                        '${NotesQaService.resolveAnnualLetterYear()} 年终来信',
                    collapsed: collapsed,
                    selected: view == DesktopWorkspaceView.annualLetter,
                    tooltip:
                        '${AppLocalizationsSimple.of(context)?.annualLetterEntryLabel(NotesQaService.resolveAnnualLetterYear()) ?? '${NotesQaService.resolveAnnualLetterYear()} 年终来信'} · ${AppLocalizationsSimple.of(context)?.annualLetterHeadline ?? '这一年，你的笔记能告诉你什么？'}',
                    onTap: () =>
                        onSelectView(DesktopWorkspaceView.annualLetter),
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
    final collapsed = widget.collapsed;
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
              'assets/images/logo.webp',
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

  Widget _buildTagRow(
    BuildContext context,
    _FlatTagRow entry, {
    required String? activeTag,
  }) {
    final node = entry.node;
    final depth = entry.depth;
    final hasChildren = node.children.isNotEmpty;
    final expanded = entry.expanded;
    final selected = widget.view == DesktopWorkspaceView.notes &&
        widget.section == DesktopSection.tag &&
        activeTag == node.path;
    final accent = DesktopTokens.accent(context);
    final isGlass = DesktopTokens.isLiquidGlass(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final radius = BorderRadius.circular(isGlass ? 12 : 8);

    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: DecoratedBox(
        decoration: isGlass && selected
            ? BoxDecoration(
                borderRadius: radius,
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: isDark
                      ? <Color>[
                          Color.alphaBlend(
                            accent.withValues(alpha: 0.24),
                            Colors.white.withValues(alpha: 0.14),
                          ),
                          Color.alphaBlend(
                            accent.withValues(alpha: 0.18),
                            Colors.white.withValues(alpha: 0.08),
                          ),
                        ]
                      : <Color>[
                          Color.alphaBlend(
                            accent.withValues(alpha: 0.13),
                            Colors.white.withValues(alpha: 0.92),
                          ),
                          Color.alphaBlend(
                            accent.withValues(alpha: 0.17),
                            Colors.white.withValues(alpha: 0.72),
                          ),
                        ],
                ),
                border: Border.all(
                  color: Colors.white.withValues(alpha: isDark ? 0.28 : 0.92),
                ),
                boxShadow: <BoxShadow>[
                  BoxShadow(
                    color: accent.withValues(alpha: isDark ? 0.24 : 0.14),
                    blurRadius: 12,
                    offset: const Offset(0, 4),
                  ),
                ],
              )
            : const BoxDecoration(),
        child: Material(
          color: isGlass
              ? Colors.transparent
              : (selected
                  ? DesktopTokens.selectedWash(context)
                  : Colors.transparent),
          borderRadius: radius,
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: () => widget.onSelectTag(node.path),
            onSecondaryTapDown: (details) {
              widget.onTagContextMenu(node.path, details.globalPosition);
            },
            hoverColor: DesktopTokens.hover(context),
            focusColor: accent.withValues(alpha: 0.10),
            borderRadius: radius,
            child: SizedBox(
              height: 32,
              child: Padding(
                padding: EdgeInsets.only(left: 4.0 + 10.0 * depth, right: 10),
                child: Row(
                  children: [
                    Container(
                      width: 2.5,
                      height: 16,
                      decoration: BoxDecoration(
                        color:
                            selected && !isGlass ? accent : Colors.transparent,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                    const SizedBox(width: 4),
                    SizedBox(
                      width: 18,
                      height: 24,
                      child: hasChildren
                          ? InkWell(
                              customBorder: const CircleBorder(),
                              onTap: () =>
                                  widget.onToggleTagExpanded(node.path),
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
                    Text(
                      '#',
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        height: 1.2,
                        color: selected
                            ? accent
                            : DesktopTokens.inkTertiary(context),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        node.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: DesktopText.body(context).copyWith(
                          fontSize: 13.5,
                          fontWeight:
                              selected ? FontWeight.w600 : FontWeight.w400,
                          color: selected
                              ? accent
                              : Theme.of(context)
                                  .colorScheme
                                  .onSurface
                                  .withValues(alpha: 0.86),
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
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
        ),
      ),
    );
  }

  Widget _buildSyncCard(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final accent = DesktopTokens.accent(context);
    final collapsed = widget.collapsed;
    final conflictCount = widget.conflictCount;
    final webDavConfig = widget.webDavConfig;
    final webDavSyncing = widget.webDavSyncing;
    final onSyncNow = widget.onSyncNow;
    final onOpenWebDav = widget.onOpenWebDav;
    final onSelectView = widget.onSelectView;
    final enabled = webDavConfig.enabled && webDavConfig.isValid;
    final lastTime = webDavConfig.lastSyncTime;

    if (collapsed) {
      final warning = DesktopTokens.warning(context);
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SizedBox(
              height: 32,
              child: Center(
                child: webDavSyncing
                    ? SizedBox(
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
                    : DesktopPaperIconButton(
                        tooltip: enabled ? '立即同步（WebDAV）' : '配置 WebDAV 同步',
                        glyph: SettingsGlyph.cloud,
                        size: 28,
                        color: enabled ? accent : DesktopTokens.icon(context),
                        onTap: enabled && !webDavSyncing
                            ? onSyncNow
                            : onOpenWebDav,
                      ),
              ),
            ),
            if (conflictCount > 0)
              SizedBox(
                height: 24,
                child: Center(
                  child: Tooltip(
                    message: '同步冲突 $conflictCount 项',
                    child: InkWell(
                      onTap: () =>
                          onSelectView(DesktopWorkspaceView.syncConflict),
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
                ),
              ),
          ],
        ),
      );
    }

    final result = widget.lastWebDavResult;
    final failed = result != null && !result.success;
    final danger = DesktopTokens.danger(context);
    final warning = DesktopTokens.warning(context);
    final statusLabel = failed
        ? '上次同步失败'
        : enabled
            ? 'WebDAV 已同步'
            : 'WebDAV 未启用';
    final statusTooltip = enabled
        ? (lastTime != null
            ? '上次同步 ${DesktopNoteText.formatTime(lastTime)} · 点击打开同步设置'
            : '点击打开同步设置')
        : '点击配置 WebDAV 同步';
    // 水平 padding 8 + 内部 left 15 = 23.0，与 _NavItem 图标左边缘完全对齐（18px 图标中心 32.0）。
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            height: 32,
            child: Row(
              children: [
                Expanded(
                  child: Tooltip(
                    message: statusTooltip,
                    waitDuration: const Duration(milliseconds: 450),
                    child: MouseRegion(
                      cursor: SystemMouseCursors.click,
                      child: Material(
                        color: Colors.transparent,
                        borderRadius: BorderRadius.circular(6),
                        clipBehavior: Clip.antiAlias,
                        child: InkWell(
                          onTap: onOpenWebDav,
                          hoverColor: DesktopTokens.hover(context),
                          borderRadius: BorderRadius.circular(6),
                          child: SizedBox(
                            height: 32,
                            child: Padding(
                              padding: const EdgeInsets.fromLTRB(15, 0, 4, 0),
                              child: Row(
                                children: [
                                  SettingsIcon(
                                    SettingsGlyph.cloud,
                                    size: DesktopTokens.navIconSize,
                                    color: failed
                                        ? danger
                                        : enabled
                                            ? accent
                                            : DesktopTokens.icon(context),
                                  ),
                                  const SizedBox(
                                    width: DesktopTokens.navIconGap,
                                  ),
                                  Expanded(
                                    child: Text(
                                      statusLabel,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                        fontSize: 12.5,
                                        fontWeight: FontWeight.w500,
                                        height: 1.2,
                                        color:
                                            failed ? danger : colors.onSurface,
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
                  ),
                ),
                if (enabled && webDavSyncing)
                  Padding(
                    padding: const EdgeInsets.all(6),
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
                    size: 26,
                    iconSize: 15,
                    onTap: onSyncNow,
                  ),
              ],
            ),
          ),
          if (conflictCount > 0)
            SizedBox(
              height: 24,
              child: Material(
                color: Colors.transparent,
                borderRadius: BorderRadius.circular(6),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  onTap: () => onSelectView(DesktopWorkspaceView.syncConflict),
                  hoverColor: DesktopTokens.hover(context),
                  borderRadius: BorderRadius.circular(6),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(15, 0, 4, 0),
                    child: Row(
                      children: [
                        SizedBox(
                          width: DesktopTokens.navIconSize,
                          child: Center(
                            child: SettingsIcon(
                              SettingsGlyph.warning,
                              size: 13,
                              color: warning,
                            ),
                          ),
                        ),
                        const SizedBox(width: DesktopTokens.navIconGap),
                        Expanded(
                          child: Text(
                            '同步冲突 $conflictCount 项',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: DesktopText.meta(context).copyWith(
                              fontSize: 12,
                              fontWeight: FontWeight.w500,
                              color: warning,
                            ),
                          ),
                        ),
                      ],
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
    final isGlass = DesktopTokens.isLiquidGlass(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final iconColor = isSelected ? accent : DesktopTokens.icon(context);
    final radius = BorderRadius.circular(isGlass ? 12 : 8);

    final innerRow = SizedBox(
      height: DesktopTokens.navItemHeight,
      // 收起/展开共用同一套左缘几何：8 (容器) + 4 (padding) + 2.5 (竖线) + 8.5 (间距) = 23.0，
      // 18px 图标跨越 x = 23..41，精确居中于 navCollapsedWidth = 64 的 32.0px 处。
      child: Padding(
        padding: EdgeInsets.only(left: 4, right: collapsed ? 4 : 10),
        child: Row(
          children: [
            Container(
              width: 2.5,
              margin: const EdgeInsets.symmetric(vertical: 7),
              decoration: BoxDecoration(
                color: isSelected && !isGlass ? accent : Colors.transparent,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            const SizedBox(width: 8.5),
            SettingsIcon(
              glyph,
              size: DesktopTokens.navIconSize,
              color: iconColor,
            ),
            if (!collapsed) ...[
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
          ],
        ),
      ),
    );

    final content = MouseRegion(
      cursor: SystemMouseCursors.click,
      child: Semantics(
        button: true,
        selected: isSelected,
        label: label,
        child: DecoratedBox(
          decoration: isGlass && isSelected
              ? BoxDecoration(
                  borderRadius: radius,
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: isDark
                        ? <Color>[
                            Color.alphaBlend(
                              accent.withValues(alpha: 0.24),
                              Colors.white.withValues(alpha: 0.14),
                            ),
                            Color.alphaBlend(
                              accent.withValues(alpha: 0.18),
                              Colors.white.withValues(alpha: 0.08),
                            ),
                          ]
                        : <Color>[
                            Color.alphaBlend(
                              accent.withValues(alpha: 0.13),
                              Colors.white.withValues(alpha: 0.92),
                            ),
                            Color.alphaBlend(
                              accent.withValues(alpha: 0.17),
                              Colors.white.withValues(alpha: 0.72),
                            ),
                          ],
                  ),
                  border: Border.all(
                    color: Colors.white.withValues(alpha: isDark ? 0.28 : 0.92),
                  ),
                  boxShadow: <BoxShadow>[
                    BoxShadow(
                      color: accent.withValues(alpha: isDark ? 0.24 : 0.14),
                      blurRadius: 12,
                      offset: const Offset(0, 4),
                    ),
                  ],
                )
              : const BoxDecoration(),
          child: Material(
            color: isGlass
                ? Colors.transparent
                : (isSelected
                    ? DesktopTokens.selectedWash(context)
                    : Colors.transparent),
            borderRadius: radius,
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: onTap,
              hoverColor: DesktopTokens.hover(context),
              focusColor: accent.withValues(alpha: 0.10),
              borderRadius: radius,
              child: innerRow,
            ),
          ),
        ),
      ),
    );

    return collapsed
        ? Tooltip(message: tooltip, child: content)
        : Tooltip(
            message: tooltip,
            waitDuration: const Duration(milliseconds: 550),
            child: content,
          );
  }
}
