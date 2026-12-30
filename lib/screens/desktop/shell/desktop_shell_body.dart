import 'package:flutter/material.dart';
import 'package:inkpaper/models/note_model.dart';
import 'package:inkpaper/screens/desktop/desktop_editor_pane.dart';
import 'package:inkpaper/screens/desktop/desktop_liquid_glass.dart';
import 'package:inkpaper/screens/desktop/desktop_nav_panel.dart';
import 'package:inkpaper/screens/desktop/desktop_style.dart';
import 'package:inkpaper/screens/desktop/shell/desktop_editor_connector.dart';
import 'package:inkpaper/screens/desktop/shell/desktop_nav_connector.dart';
import 'package:inkpaper/screens/desktop/shell/desktop_note_list_connector.dart';
import 'package:inkpaper/screens/desktop/shell/desktop_resizable_divider.dart';
import 'package:inkpaper/screens/desktop/state/desktop_layout_controller.dart';
import 'package:inkpaper/screens/desktop/state/desktop_workspace_controller.dart';
import 'package:provider/provider.dart';

/// 三栏壳体的纯展示组装体：按窗口宽度决定紧凑 / 三栏 / 禅模式布局，把回调分发
/// 给导航 / 列表 / 编辑区连接器。自身不持有业务状态。
///
/// Wave 1（WP-08）：
/// - 三栏宽度改读 [DesktopLayoutController.navWidth] / `listWidth`，两处分隔线
///   换成 [DesktopResizableDivider]（拖拽实时改宽 + 双击复位 + 持久化）；
/// - 禅模式（`layout.zenMode == true`）隐藏导航、列表与分隔线，编辑区居中限宽；
/// - 编辑区三态视图由 `layout.viewMode` 注入，切换经 `layout.setViewMode` 持久化。
class DesktopShellBody extends StatelessWidget {
  const DesktopShellBody({
    required this.searchController,
    required this.searchFocusNode,
    required this.editorKey,
    required this.syncing,
    required this.onNewNote,
    required this.onSelectSection,
    required this.onSelectTag,
    required this.onSelectNote,
    required this.onNoteContextMenu,
    required this.onTagContextMenu,
    required this.onLoadMore,
    required this.onRefresh,
    required this.onSyncNow,
    required this.onOpenRoute,
    required this.onOpenSettings,
    required this.onOpenWebDav,
    required this.onSelectView,
    required this.workspacePanel,
    required this.trashCount,
    required this.conflictCount,
    required this.onOpenInNewTab,
    required this.editorDirtyNotifier,
    required this.onSelectTab,
    required this.onCloseTab,
    required this.onCloseOthers,
    required this.onCloseAll,
    required this.onEditorCreated,
    required this.onEditorDeleted,
    required this.onCancelDraft,
    required this.onTagTap,
    this.onToggleZenMode,
    this.onOpenVoiceModelSettings,
    super.key,
  });

  final TextEditingController searchController;
  final FocusNode searchFocusNode;
  final GlobalKey<DesktopEditorPaneState> editorKey;
  final bool syncing;
  final VoidCallback onNewNote;
  final ValueChanged<DesktopSection> onSelectSection;
  final ValueChanged<String> onSelectTag;
  final ValueChanged<Note> onSelectNote;
  final void Function(Note note, Offset globalPosition) onNoteContextMenu;
  final void Function(String tag, Offset globalPosition) onTagContextMenu;
  final VoidCallback onLoadMore;
  final VoidCallback onRefresh;
  final VoidCallback onSyncNow;
  final void Function(String routeName) onOpenRoute;
  final VoidCallback onOpenSettings;
  final VoidCallback onOpenWebDav;
  final ValueChanged<DesktopWorkspaceView> onSelectView;
  final Widget workspacePanel;
  final int trashCount;
  final int conflictCount;
  final ValueChanged<Note> onOpenInNewTab;
  final ValueNotifier<bool> editorDirtyNotifier;
  final ValueChanged<String> onSelectTab;
  final ValueChanged<String> onCloseTab;
  final ValueChanged<String> onCloseOthers;
  final VoidCallback onCloseAll;
  final ValueChanged<Note> onEditorCreated;
  final ValueChanged<Note> onEditorDeleted;
  final VoidCallback onCancelDraft;
  final ValueChanged<String> onTagTap;
  final VoidCallback? onToggleZenMode;
  final VoidCallback? onOpenVoiceModelSettings;

  @override
  Widget build(BuildContext context) {
    final layout = context.watch<DesktopLayoutController>();
    final isGlass = DesktopTokens.isLiquidGlass(context);
    // 壳层主体只关心是否切出 notes 视图（决定右栏放编辑器还是功能面板）；
    // 选笔记、草稿态等变化由下方 Consumer 与各 Connector 自行订阅刷新。
    final workspaceView =
        context.select<DesktopWorkspaceController, DesktopWorkspaceView>(
      (w) => w.view,
    );

    Widget navGlassWrap(Widget child) => isGlass
        ? Padding(
            padding: const EdgeInsets.fromLTRB(10, 4, 4, 10),
            child: LiquidGlassSurface(
              tintColor: DesktopTokens.navSurface(context),
              child: child,
            ),
          )
        : child;

    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final compact = width < DesktopTokens.compactBreakpoint;
        final collapsed =
            layout.navCollapsed || width < DesktopTokens.navCollapseBreakpoint;
        final zen = layout.zenMode;

        final navWidth =
            collapsed ? DesktopTokens.navCollapsedWidth : layout.navWidth;
        final listWidth =
            compact ? 260.0 : (collapsed ? 270.0 : layout.listWidth);

        // macOS Tahoe HIG：正文编辑区与笔记列表保持无框平铺的高净度画布，
        // 绝不再套一层圆角重框，杜绝「玻璃叠玻璃」厚重感。
        final editor = ColoredBox(
          color: DesktopTokens.paperSurface(context),
          child: DesktopEditorConnector(
            editorKey: editorKey,
            onCreated: onEditorCreated,
            onDeleted: onEditorDeleted,
            onCancelDraft: onCancelDraft,
            onTagTap: onTagTap,
            viewMode: layout.viewMode,
            onViewModeChanged: layout.setViewMode,
            zenMode: zen,
            onToggleZenMode: onToggleZenMode,
            onOpenVoiceModelSettings: onOpenVoiceModelSettings,
            dirtyNotifier: editorDirtyNotifier,
            onSelectTab: onSelectTab,
            onCloseTab: onCloseTab,
            onCloseOthers: onCloseOthers,
            onCloseAll: onCloseAll,
          ),
        );

        // 禅模式：只留无界编辑区；导航 / 列表 / 分隔线全部收起。
        if (zen) {
          return editor;
        }

        final nav = SizedBox(
          width: isGlass ? navWidth + 14 : navWidth,
          child: navGlassWrap(
            DesktopNavConnector(
              collapsed: collapsed,
              webDavSyncing: syncing,
              trashCount: trashCount,
              conflictCount: conflictCount,
              onNewNote: onNewNote,
              onSelectSection: onSelectSection,
              onSelectView: onSelectView,
              onSelectTag: onSelectTag,
              onTagContextMenu: onTagContextMenu,
              onOpenSettings: onOpenSettings,
              onSyncNow: onSyncNow,
              onOpenWebDav: onOpenWebDav,
            ),
          ),
        );

        // 待办中心 / 最近删除 / 随机漫步 / AI 洞察 / 问笔记 / 冲突 / 远端回收站：
        // 左侧悬浮玻璃侧栏常驻，右侧工作区无框铺满。
        if (workspaceView != DesktopWorkspaceView.notes) {
          return Row(
            children: [
              nav,
              if (!isGlass) _paneHairline(context),
              Expanded(
                child: ColoredBox(
                  color: DesktopTokens.paperSurface(context),
                  child: workspacePanel,
                ),
              ),
            ],
          );
        }

        final list = SizedBox(
          width: listWidth,
          child: ColoredBox(
            color: DesktopTokens.listSurface(context),
            child: DesktopNoteListConnector(
              searchController: searchController,
              searchFocusNode: searchFocusNode,
              onSelect: onSelectNote,
              onContextMenu: onNoteContextMenu,
              onOpenInNewTab: onOpenInNewTab,
              onNewNote: onNewNote,
              onLoadMore: onLoadMore,
              onRefresh: onRefresh,
            ),
          ),
        );

        if (compact) {
          return Consumer<DesktopWorkspaceController>(
            builder: (context, workspace, _) {
              final editing =
                  workspace.creatingDraft || workspace.selectedNoteId != null;
              return Row(
                children: [
                  nav,
                  if (!isGlass) _paneHairline(context),
                  Expanded(child: editing ? editor : list),
                ],
              );
            },
          );
        }

        // 导航展开时才允许拖拽改宽；折叠成图标栏时保持极细发丝线。
        final navDivider = collapsed
            ? (isGlass ? const SizedBox(width: 4) : _paneHairline(context))
            : DesktopResizableDivider(
                currentWidth: layout.navWidth,
                minWidth: kDesktopNavWidthMin,
                maxWidth: kDesktopNavWidthMax,
                defaultWidth: kDesktopNavWidthDefault,
                onChanged: (w) => layout.setNavWidth(w, persist: false),
                onDragEnd: layout.flushWidthPersistence,
                onReset: () => layout.setNavWidth(kDesktopNavWidthDefault),
              );
        final listDivider = collapsed
            ? _paneHairline(context)
            : DesktopResizableDivider(
                currentWidth: layout.listWidth,
                minWidth: kDesktopListWidthMin,
                maxWidth: kDesktopListWidthMax,
                defaultWidth: kDesktopListWidthDefault,
                onChanged: (w) => layout.setListWidth(w, persist: false),
                onDragEnd: layout.flushWidthPersistence,
                onReset: () => layout.setListWidth(kDesktopListWidthDefault),
              );

        return Row(
          children: [
            nav,
            navDivider,
            list,
            listDivider,
            Expanded(child: editor),
          ],
        );
      },
    );
  }
}

/// 三栏之间的发丝竖线（折叠 / 紧凑布局下的静态分隔）。
Widget _paneHairline(BuildContext context) =>
    Container(width: 1, color: DesktopTokens.hairline(context));
