import 'package:flutter/material.dart';
import 'package:inkpaper/models/webdav_config.dart';
import 'package:inkpaper/models/webdav_transfer_result.dart';
import 'package:inkpaper/providers/app_provider.dart';
import 'package:inkpaper/screens/desktop/desktop_nav_panel.dart';
import 'package:inkpaper/screens/desktop/desktop_tag_tree.dart';
import 'package:inkpaper/screens/desktop/state/desktop_tag_index_controller.dart';
import 'package:inkpaper/screens/desktop/state/desktop_workspace_controller.dart';
import 'package:provider/provider.dart';

/// 导航栏订阅的 Provider 切片：只取同步卡片、笔记总数与年终来信入口开关，
/// 避免无关状态通知导致整棵三栏树重建。
class _NavSlice {
  const _NavSlice({
    required this.totalNotes,
    required this.config,
    required this.lastResult,
    required this.showAnnualLetter,
  });

  final int totalNotes;
  final WebDavConfig config;
  final WebDavTransferResult? lastResult;
  final bool showAnnualLetter;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is _NavSlice &&
          other.totalNotes == totalNotes &&
          other.config == config &&
          other.lastResult == lastResult &&
          other.showAnnualLetter == showAnnualLetter;

  @override
  int get hashCode =>
      Object.hash(totalNotes, config, lastResult, showAnnualLetter);
}

/// 把 [DesktopNavPanel] 接到状态层：分区 / 选中标签来自工作区 Controller，
/// 标签树来自标签索引 Controller，总数与 WebDAV 状态由 Selector 切片订阅。
class DesktopNavConnector extends StatelessWidget {
  const DesktopNavConnector({
    required this.collapsed,
    required this.webDavSyncing,
    required this.trashCount,
    required this.conflictCount,
    required this.onNewNote,
    required this.onSelectSection,
    required this.onSelectView,
    required this.onSelectTag,
    required this.onTagContextMenu,
    required this.onOpenSettings,
    required this.onSyncNow,
    required this.onOpenWebDav,
    super.key,
  });

  final bool collapsed;
  final bool webDavSyncing;
  final int trashCount;
  final int conflictCount;
  final VoidCallback onNewNote;
  final ValueChanged<DesktopSection> onSelectSection;
  final ValueChanged<DesktopWorkspaceView> onSelectView;
  final ValueChanged<String> onSelectTag;
  final void Function(String tag, Offset globalPosition) onTagContextMenu;
  final VoidCallback onOpenSettings;
  final VoidCallback onSyncNow;
  final VoidCallback onOpenWebDav;

  @override
  Widget build(BuildContext context) {
    final navWorkspace = context.select<
        DesktopWorkspaceController,
        ({
          DesktopSection section,
          DesktopWorkspaceView view,
          String? activeTag,
        })>(
      (w) => (section: w.section, view: w.view, activeTag: w.activeTag),
    );
    final tagState = context.select<
        DesktopTagIndexController,
        ({
          List<DesktopTagNode> tagTree,
          Set<String> expandedTags,
        })>(
      (t) => (tagTree: t.tagTree, expandedTags: t.expandedTags),
    );
    final onToggleExpanded =
        context.read<DesktopTagIndexController>().toggleExpanded;

    return Selector<AppProvider, _NavSlice>(
      selector: (_, provider) => _NavSlice(
        totalNotes: provider.totalNotesCount,
        config: provider.webDavConfig,
        lastResult: provider.lastWebDavResult,
        showAnnualLetter: provider.appConfig.isAnnualLetterEntryVisible(),
      ),
      builder: (context, slice, _) => DesktopNavPanel(
        section: navWorkspace.section,
        view: navWorkspace.view,
        activeTag: navWorkspace.activeTag,
        collapsed: collapsed,
        totalNotes: slice.totalNotes,
        trashCount: trashCount,
        conflictCount: conflictCount,
        tagTree: tagState.tagTree,
        expandedTags: tagState.expandedTags,
        webDavConfig: slice.config,
        lastWebDavResult: slice.lastResult,
        webDavSyncing: webDavSyncing,
        showAnnualLetter: slice.showAnnualLetter,
        onNewNote: onNewNote,
        onSelectSection: onSelectSection,
        onSelectView: onSelectView,
        onSelectTag: onSelectTag,
        onToggleTagExpanded: onToggleExpanded,
        onTagContextMenu: onTagContextMenu,
        onOpenSettings: onOpenSettings,
        onSyncNow: onSyncNow,
        onOpenWebDav: onOpenWebDav,
      ),
    );
  }
}
