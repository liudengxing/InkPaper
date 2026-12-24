import 'package:flutter/material.dart';
import 'package:inkpaper/models/note_model.dart';
import 'package:inkpaper/platform/platform_capabilities.dart';
import 'package:inkpaper/providers/app_provider.dart';
import 'package:inkpaper/screens/desktop/desktop_editor_pane.dart';
import 'package:inkpaper/screens/desktop/desktop_paper.dart';
import 'package:inkpaper/screens/desktop/editor/editor_split_view.dart';
import 'package:inkpaper/screens/desktop/state/desktop_search_controller.dart';
import 'package:inkpaper/screens/desktop/state/desktop_workspace_controller.dart';
import 'package:inkpaper/widgets/settings_icons.dart';
import 'package:provider/provider.dart';

/// 把 [DesktopEditorPane] 接到状态层：选中笔记由 Provider 切片 + 搜索结果 /
/// 缓存兜底解析，解析不到时在下一帧清空选中态（与原壳行为一致）。
class DesktopEditorConnector extends StatelessWidget {
  const DesktopEditorConnector({
    required this.editorKey,
    required this.onCreated,
    required this.onDeleted,
    required this.onCancelDraft,
    required this.onTagTap,
    this.viewMode = EditorViewMode.edit,
    this.onViewModeChanged,
    this.zenMode = false,
    this.onToggleZenMode,
    super.key,
  });

  final GlobalKey<DesktopEditorPaneState> editorKey;
  final ValueChanged<Note> onCreated;
  final ValueChanged<Note> onDeleted;
  final VoidCallback onCancelDraft;
  final ValueChanged<String> onTagTap;
  final EditorViewMode viewMode;
  final ValueChanged<EditorViewMode>? onViewModeChanged;
  final bool zenMode;
  final VoidCallback? onToggleZenMode;

  @override
  Widget build(BuildContext context) {
    return Consumer2<DesktopWorkspaceController, DesktopSearchController>(
      builder: (context, workspace, search, _) {
        final selectedId = workspace.selectedNoteId;
        return Selector<AppProvider, Note?>(
          selector: (_, provider) =>
              selectedId == null ? null : provider.getNoteById(selectedId),
          shouldRebuild: (a, b) =>
              a?.id != b?.id ||
              a?.content != b?.content ||
              (a == null) != (b == null),
          builder: (context, byId, _) {
            var selected = byId;
            if (selected == null && selectedId != null) {
              selected = _firstWhere(search.results, selectedId) ??
                  _firstWhere(context.read<AppProvider>().notes, selectedId) ??
                  (workspace.cachedSelectedNote?.id == selectedId
                      ? workspace.cachedSelectedNote
                      : null);
              if (selected == null) {
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  if (workspace.selectedNoteId == selectedId) {
                    workspace.clearSelection();
                  }
                });
              }
            }
            final showDraft = workspace.creatingDraft;
            final editor = showDraft || selected != null
                ? DesktopEditorPane(
                    key: editorKey,
                    note: showDraft ? null : selected,
                    draftContent: workspace.draftSeed,
                    autoFocus: showDraft || selectedId == null,
                    onCreated: onCreated,
                    onDeleted: onDeleted,
                    onCancelDraft: onCancelDraft,
                    onTagTap: onTagTap,
                    viewMode: viewMode,
                    onViewModeChanged: onViewModeChanged,
                    zenMode: zenMode,
                    onToggleZenMode: onToggleZenMode,
                  )
                : const _DesktopEmptyEditor();
            return editor;
          },
        );
      },
    );
  }

  Note? _firstWhere(List<Note> notes, String id) {
    for (final note in notes) {
      if (note.id == id) {
        return note;
      }
    }
    return null;
  }
}

/// 没有选中笔记时的右侧空态：保持安静，只给一个线框图标和一行快捷键提示。
class _DesktopEmptyEditor extends StatelessWidget {
  const _DesktopEmptyEditor();

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final isDesktop = PlatformCapabilities.isDesktop;
    return ColoredBox(
      color: colors.surface,
      child: DesktopEmptyState(
        glyph: SettingsGlyph.editNote,
        iconSize: 40,
        title: '选择一篇笔记开始阅读或编辑',
        hint: isDesktop ? 'Ctrl+N 新建笔记 · Ctrl+F 搜索 · F5 刷新' : '',
      ),
    );
  }
}
