import 'package:flutter/material.dart';
import 'package:inkpaper/models/webdav_config.dart';
import 'package:inkpaper/models/webdav_transfer_result.dart';
import 'package:inkpaper/providers/app_provider.dart';
import 'package:inkpaper/screens/desktop/desktop_nav_panel.dart';
import 'package:inkpaper/screens/desktop/state/desktop_tag_index_controller.dart';
import 'package:inkpaper/screens/desktop/state/desktop_workspace_controller.dart';
import 'package:provider/provider.dart';

/// 导航栏订阅的 Provider 切片：只取同步卡片与笔记总数，避免无关状态通知
/// 导致整棵三栏树重建。
class _NavSlice {
  const _NavSlice({
    required this.totalNotes,
    required this.config,
    required this.lastResult,
  });

  final int totalNotes;
  final WebDavConfig config;
  final WebDavTransferResult? lastResult;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is _NavSlice &&
          other.totalNotes == totalNotes &&
          other.config == config &&
          other.lastResult == lastResult;

  @override
  int get hashCode => Object.hash(totalNotes, config, lastResult);
}

/// 把 [DesktopNavPanel] 接到状态层：分区 / 选中标签来自工作区 Controller，
/// 标签树来自标签索引 Controller，总数与 WebDAV 状态由 Selector 切片订阅。
class DesktopNavConnector extends StatelessWidget {
  const DesktopNavConnector({
    required this.collapsed,
    required this.webDavSyncing,
    required this.onNewNote,
    required this.onSelectSection,
    required this.onSelectTag,
    required this.onTagContextMenu,
    required this.onOpenRoute,
    required this.onOpenSettings,
    required this.onSyncNow,
    required this.onOpenWebDav,
    super.key,
  });

  final bool collapsed;
  final bool webDavSyncing;
  final VoidCallback onNewNote;
  final ValueChanged<DesktopSection> onSelectSection;
  final ValueChanged<String> onSelectTag;
  final void Function(String tag, Offset globalPosition) onTagContextMenu;
  final void Function(String routeName) onOpenRoute;
  final VoidCallback onOpenSettings;
  final VoidCallback onSyncNow;
  final VoidCallback onOpenWebDav;

  @override
  Widget build(BuildContext context) {
    return Consumer2<DesktopWorkspaceController, DesktopTagIndexController>(
      builder: (context, workspace, tagIndex, _) {
        return Selector<AppProvider, _NavSlice>(
          selector: (_, provider) => _NavSlice(
            totalNotes: provider.totalNotesCount,
            config: provider.webDavConfig,
            lastResult: provider.lastWebDavResult,
          ),
          builder: (context, slice, _) => DesktopNavPanel(
            section: workspace.section,
            activeTag: workspace.activeTag,
            collapsed: collapsed,
            totalNotes: slice.totalNotes,
            tagTree: tagIndex.tagTree,
            expandedTags: tagIndex.expandedTags,
            webDavConfig: slice.config,
            lastWebDavResult: slice.lastResult,
            webDavSyncing: webDavSyncing,
            onNewNote: onNewNote,
            onSelectSection: onSelectSection,
            onSelectTag: onSelectTag,
            onToggleTagExpanded: tagIndex.toggleExpanded,
            onTagContextMenu: onTagContextMenu,
            onOpenRoute: onOpenRoute,
            onOpenSettings: onOpenSettings,
            onSyncNow: onSyncNow,
            onOpenWebDav: onOpenWebDav,
          ),
        );
      },
    );
  }
}
