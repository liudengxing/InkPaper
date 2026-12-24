import 'package:flutter/material.dart';
import 'package:inkpaper/models/note_model.dart';
import 'package:inkpaper/screens/desktop/desktop_editor_pane.dart';
import 'package:inkpaper/screens/desktop/desktop_nav_panel.dart';
import 'package:inkpaper/screens/desktop/desktop_style.dart';
import 'package:inkpaper/screens/desktop/shell/desktop_editor_connector.dart';
import 'package:inkpaper/screens/desktop/shell/desktop_nav_connector.dart';
import 'package:inkpaper/screens/desktop/shell/desktop_note_list_connector.dart';
import 'package:inkpaper/screens/desktop/state/desktop_workspace_controller.dart';
import 'package:provider/provider.dart';

/// 三栏壳体的纯展示组装体：按窗口宽度决定紧凑 / 三栏布局，把回调分发给
/// 导航 / 列表 / 编辑区连接器。自身不持有业务状态。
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
    required this.onEditorCreated,
    required this.onEditorDeleted,
    required this.onCancelDraft,
    required this.onTagTap,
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
  final ValueChanged<Note> onEditorCreated;
  final ValueChanged<Note> onEditorDeleted;
  final VoidCallback onCancelDraft;
  final ValueChanged<String> onTagTap;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final compact = width < DesktopTokens.compactBreakpoint;
        final collapsed = width < DesktopTokens.navCollapseBreakpoint;
        final listWidth =
            compact ? 260.0 : (collapsed ? 270.0 : DesktopTokens.listWidth);

        final nav = DesktopNavConnector(
          collapsed: collapsed,
          webDavSyncing: syncing,
          onNewNote: onNewNote,
          onSelectSection: onSelectSection,
          onSelectTag: onSelectTag,
          onTagContextMenu: onTagContextMenu,
          onOpenRoute: onOpenRoute,
          onOpenSettings: onOpenSettings,
          onSyncNow: onSyncNow,
          onOpenWebDav: onOpenWebDav,
        );

        final list = SizedBox(
          width: listWidth,
          child: DesktopNoteListConnector(
            searchController: searchController,
            searchFocusNode: searchFocusNode,
            onSelect: onSelectNote,
            onContextMenu: onNoteContextMenu,
            onNewNote: onNewNote,
            onLoadMore: onLoadMore,
            onRefresh: onRefresh,
          ),
        );

        final editor = DesktopEditorConnector(
          editorKey: editorKey,
          onCreated: onEditorCreated,
          onDeleted: onEditorDeleted,
          onCancelDraft: onCancelDraft,
          onTagTap: onTagTap,
        );

        if (compact) {
          return Consumer<DesktopWorkspaceController>(
            builder: (context, workspace, _) {
              final editing =
                  workspace.creatingDraft || workspace.selectedNoteId != null;
              return Row(
                children: [
                  nav,
                  _paneHairline(context),
                  Expanded(child: editing ? editor : list),
                ],
              );
            },
          );
        }

        return Row(
          children: [
            nav,
            _paneHairline(context),
            list,
            _paneHairline(context),
            Expanded(child: editor),
          ],
        );
      },
    );
  }
}

/// 三栏之间的发丝竖线。
Widget _paneHairline(BuildContext context) =>
    Container(width: 1, color: DesktopTokens.hairline(context));
