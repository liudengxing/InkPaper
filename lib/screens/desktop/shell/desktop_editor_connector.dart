import 'package:flutter/foundation.dart' show mapEquals;
import 'package:flutter/material.dart';
import 'package:inkpaper/models/note_model.dart';
import 'package:inkpaper/platform/platform_capabilities.dart';
import 'package:inkpaper/providers/app_provider.dart';
import 'package:inkpaper/screens/desktop/desktop_editor_pane.dart';
import 'package:inkpaper/screens/desktop/desktop_note_text.dart';
import 'package:inkpaper/screens/desktop/desktop_paper.dart';
import 'package:inkpaper/screens/desktop/editor/desktop_editor_tabs.dart';
import 'package:inkpaper/screens/desktop/editor/editor_split_view.dart';
import 'package:inkpaper/screens/desktop/state/desktop_search_controller.dart';
import 'package:inkpaper/screens/desktop/state/desktop_tag_index_controller.dart';
import 'package:inkpaper/screens/desktop/state/desktop_workspace_controller.dart';
import 'package:inkpaper/widgets/settings_icons.dart';
import 'package:provider/provider.dart';

/// 把 [DesktopEditorPane] 接到状态层：选中笔记由 Provider 切片 + 搜索结果 /
/// 缓存兜底解析，解析不到时在下一帧清空选中态（与原壳行为一致）；多标签页
/// 超过一个时在编辑区顶部显示 [DesktopEditorTabs]。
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
    this.dirtyNotifier,
    this.onSelectTab,
    this.onCloseTab,
    this.onCloseOthers,
    this.onCloseAll,
    this.onOpenVoiceModelSettings,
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
  final ValueNotifier<bool>? dirtyNotifier;
  final ValueChanged<String>? onSelectTab;
  final ValueChanged<String>? onCloseTab;
  final ValueChanged<String>? onCloseOthers;
  final VoidCallback? onCloseAll;
  final VoidCallback? onOpenVoiceModelSettings;

  @override
  Widget build(BuildContext context) {
    return Consumer2<DesktopWorkspaceController, DesktopSearchController>(
      builder: (context, workspace, search, _) {
        final selectedId = workspace.selectedNoteId;
        final editor = Selector<AppProvider, Note?>(
          selector: (_, provider) =>
              selectedId == null ? null : provider.getNoteById(selectedId),
          shouldRebuild: (a, b) =>
              a?.id != b?.id ||
              a?.content != b?.content ||
              a?.isPinned != b?.isPinned ||
              a?.updatedAt != b?.updatedAt ||
              a?.reminderTime != b?.reminderTime ||
              (a == null) != (b == null),
          builder: (context, byId, _) {
            var selected = byId;
            if (selected == null && selectedId != null) {
              selected = _firstWhere(search.results, selectedId) ??
                  _firstWhere(context.read<AppProvider>().notes, selectedId) ??
                  (workspace.cachedSelectedNote?.id == selectedId
                      ? workspace.cachedSelectedNote
                      : null) ??
                  workspace.cachedNoteFor(selectedId);
              if (selected == null) {
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  if (workspace.selectedNoteId == selectedId) {
                    workspace.clearSelection();
                  }
                });
              }
            }
            final showDraft = workspace.creatingDraft;
            return showDraft || selected != null
                ? DesktopEditorPane(
                    key: editorKey,
                    note: showDraft ? null : selected,
                    draftContent: workspace.draftSeed,
                    draftRevision: workspace.draftRevision,
                    autoFocus: showDraft || selectedId == null,
                    onCreated: onCreated,
                    onDeleted: onDeleted,
                    onCancelDraft: onCancelDraft,
                    onTagTap: onTagTap,
                    viewMode: viewMode,
                    onViewModeChanged: onViewModeChanged,
                    zenMode: zenMode,
                    onToggleZenMode: onToggleZenMode,
                    onOpenVoiceModelSettings: onOpenVoiceModelSettings,
                    onDirtyChanged: dirtyNotifier == null
                        ? null
                        : (dirty) => dirtyNotifier!.value = dirty,
                  )
                : const _DesktopEmptyEditor();
          },
        );

        final tagIndex = Provider.of<DesktopTagIndexController?>(context);
        final openIds = workspace.openTabs;
        final showTabs = !zenMode && openIds.length > 1;
        if (!showTabs) {
          return editor;
        }

        return Selector<AppProvider, Map<String, String>>(
          selector: (_, provider) {
            final titles = <String, String>{};
            for (final id in openIds) {
              final note = provider.getNoteById(id) ??
                  workspace.cachedNoteFor(id) ??
                  (tagIndex == null
                      ? null
                      : _firstWhere(tagIndex.allVisibleNotes, id));
              if (note != null) {
                titles[id] = DesktopNoteText.titleOf(note.content);
              }
            }
            return titles;
          },
          shouldRebuild: (a, b) => !mapEquals(a, b),
          builder: (context, tabTitles, _) {
            Widget buildTabs(bool activeDirty) {
              final tabs = <DesktopEditorTab>[];
              for (final id in openIds) {
                final title = tabTitles[id] ??
                    _titleFromSearch(search.results, id) ??
                    '笔记';
                tabs.add(
                  DesktopEditorTab(
                    id: id,
                    title: title,
                    isDirty: id == selectedId && activeDirty,
                  ),
                );
              }
              return DesktopEditorTabs(
                tabs: tabs,
                activeId: selectedId,
                onSelect: onSelectTab ?? (_) {},
                onClose: onCloseTab ?? (_) {},
                onCloseOthers: onCloseOthers,
                onCloseAll: onCloseAll,
              );
            }

            final notifier = dirtyNotifier;
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                if (notifier != null)
                  ValueListenableBuilder<bool>(
                    valueListenable: notifier,
                    builder: (context, dirty, _) => buildTabs(dirty),
                  )
                else
                  buildTabs(editorKey.currentState?.isDirty ?? false),
                Expanded(child: editor),
              ],
            );
          },
        );
      },
    );
  }

  String? _titleFromSearch(List<Note> notes, String id) {
    for (final note in notes) {
      if (note.id == id) {
        return DesktopNoteText.titleOf(note.content);
      }
    }
    return null;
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
        hint: isDesktop ? 'Ctrl+N 新建笔记 · Ctrl+P 命令面板 · Ctrl+/ 快捷键' : '',
      ),
    );
  }
}
