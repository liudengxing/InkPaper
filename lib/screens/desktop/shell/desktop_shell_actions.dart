import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:inkpaper/models/note_model.dart';
import 'package:inkpaper/providers/app_provider.dart';
import 'package:inkpaper/screens/desktop/desktop_nav_panel.dart';
import 'package:inkpaper/screens/desktop/desktop_note_text.dart';
import 'package:inkpaper/screens/desktop/desktop_paper.dart';
import 'package:inkpaper/screens/desktop/desktop_style.dart';
import 'package:inkpaper/screens/desktop/desktop_tag_actions.dart';
import 'package:inkpaper/screens/desktop/state/desktop_search_controller.dart';
import 'package:inkpaper/screens/desktop/state/desktop_tag_index_controller.dart';
import 'package:inkpaper/screens/desktop/state/desktop_workspace_controller.dart';
import 'package:inkpaper/services/sync/webdav_v2_client.dart';
import 'package:inkpaper/utils/logger.dart';
import 'package:inkpaper/utils/snackbar_utils.dart';
import 'package:inkpaper/utils/tag_path_utils.dart';
import 'package:inkpaper/widgets/settings_icons.dart';
import 'package:inkpaper/widgets/settings_kit.dart';

/// 壳层交互操作：笔记右键菜单、标签右键菜单、标签重命名 / 删除。
///
/// 从 `DesktopShell` 抽出，只持有一次 BuildContext 与状态层引用；弹窗、剪贴板
/// 与正文改写流程与原壳保持一致。
class DesktopShellActions {
  DesktopShellActions({
    required this.context,
    required this.provider,
    required this.workspace,
    required this.tagIndex,
    required this.search,
    required this.flushEditor,
    required this.onSelectNote,
    required this.onNoteDeleted,
    required this.onOpenRoute,
    this.onOpenWebDavSettings,
    this.onOpenInNewTab,
  });

  final BuildContext context;
  final AppProvider provider;
  final DesktopWorkspaceController workspace;
  final DesktopTagIndexController tagIndex;
  final DesktopSearchController search;
  final Future<void> Function() flushEditor;
  final Future<void> Function(Note note) onSelectNote;
  final Future<void> Function(Note note) onNoteDeleted;
  final void Function(String routeName) onOpenRoute;

  /// 在桌面设置工作区内打开 WebDAV 设置（避免 push 路由遮盖自定义标题栏）。
  final VoidCallback? onOpenWebDavSettings;

  /// 右键「在新标签页打开」；为空时不展示该菜单项。
  final Future<void> Function(Note note)? onOpenInNewTab;

  void _openWebDavSettings() {
    final openSettings = onOpenWebDavSettings;
    if (openSettings != null) {
      openSettings();
    } else {
      onOpenRoute('webdavSettings');
    }
  }

  DesktopSearchFetcher get _fetcher => provider.searchNotesPage;

  /// 刷新：落盘编辑器 → 重载本地笔记 → 搜索态重查 → 重建标签索引。
  Future<void> refresh() async {
    try {
      await flushEditor();
      await provider.loadNotesFromLocal(reset: true);
      if (!context.mounted) {
        return;
      }
      if (search.isSearching) {
        await search.runSearch(reset: true, fetcher: _fetcher);
      }
      await tagIndex.reload();
    } on Object catch (error) {
      if (context.mounted) {
        SnackBarUtils.showError(context, '刷新失败：$error');
      }
    }
  }

  /// 滚动到底续页：搜索态走搜索分页，否则走 Provider 笔记分页。
  void loadMore() {
    if (search.isSearching) {
      search.loadMore(fetcher: _fetcher);
      return;
    }
    if (provider.hasMoreData) {
      unawaited(provider.loadMoreNotes());
    }
  }

  /// WebDAV 立即同步；[setSyncing] 回传同步中态给壳层刷新导航按钮。
  Future<void> syncNow({required ValueChanged<bool> setSyncing}) async {
    if (!provider.webDavConfig.enabled || !provider.webDavConfig.isValid) {
      _openWebDavSettings();
      return;
    }
    await flushEditor();
    if (!context.mounted) {
      return;
    }
    setSyncing(true);
    try {
      final stats = await provider.syncWithWebDav();
      if (!context.mounted) {
        return;
      }
      if (stats != null) {
        final message = StringBuffer('WebDAV 同步完成')
          ..write('：上传 ${stats.uploaded}，下载 ${stats.downloaded}');
        if (stats.conflicts > 0) {
          message.write('，冲突 ${stats.conflicts}');
        }
        if (stats.errors > 0) {
          message.write('，错误 ${stats.errors}');
          SnackBarUtils.showWarning(context, message.toString());
        } else {
          SnackBarUtils.showSuccess(context, message.toString());
        }
      }
    } on WebDavV2SetupRequired catch (error) {
      if (context.mounted) {
        SnackBarUtils.showWarning(context, error.message);
        _openWebDavSettings();
      }
    } on Object catch (error) {
      Log.custom('DesktopShell').warning('WebDAV 同步失败: $error');
      if (context.mounted) {
        SnackBarUtils.showError(context, 'WebDAV 同步失败：$error');
      }
    } finally {
      if (context.mounted) {
        setSyncing(false);
      }
    }
  }

  /// 分享 / 快捷方式带入正文：落盘后创建笔记并切到该笔记。
  Future<void> createFromSharedContent(String content) async {
    try {
      await flushEditor();
      final note = await provider.createNote(content);
      if (!context.mounted) {
        return;
      }
      workspace.onDraftCreated(note);
      workspace.selectSection(DesktopSection.all);
      SnackBarUtils.showSuccess(
        context,
        '已创建笔记「${DesktopNoteText.titleOf(content)}」',
      );
    } on Object catch (error) {
      if (context.mounted) {
        SnackBarUtils.showError(context, '创建笔记失败：$error');
      }
    }
  }

  /// 笔记右键菜单：打开 / 置顶 / 复制 Markdown / 删除。
  Future<void> noteContextMenu(Note note, Offset globalPosition) async {
    final action = await showDesktopPaperMenu<String>(
      context: context,
      position: desktopMenuPositionAt(context, globalPosition),
      entries: [
        const DesktopPaperMenuHeader<String>('笔记'),
        const DesktopPaperMenuDivider<String>(),
        const DesktopPaperMenuItem(
          value: 'open',
          label: '打开',
          glyph: SettingsGlyph.openExternal,
        ),
        if (onOpenInNewTab != null)
          const DesktopPaperMenuItem(
            value: 'openInNewTab',
            label: '在新标签页打开',
            glyph: SettingsGlyph.split,
          ),
        DesktopPaperMenuItem(
          value: 'pin',
          label: note.isPinned ? '取消置顶' : '置顶',
          glyph: SettingsGlyph.pin,
          selected: note.isPinned,
        ),
        const DesktopPaperMenuItem(
          value: 'copy',
          label: '复制 Markdown',
          glyph: SettingsGlyph.copy,
        ),
        const DesktopPaperMenuDivider<String>(),
        const DesktopPaperMenuItem(
          value: 'delete',
          label: '删除',
          glyph: SettingsGlyph.trash,
          destructive: true,
        ),
      ],
    );
    if (!context.mounted || action == null) {
      return;
    }
    switch (action) {
      case 'open':
        await onSelectNote(note);
      case 'openInNewTab':
        await onOpenInNewTab?.call(note);
      case 'pin':
        await provider.togglePinStatus(note);
      case 'copy':
        await Clipboard.setData(ClipboardData(text: note.content));
        if (context.mounted) {
          SnackBarUtils.showSuccess(context, '已复制 Markdown 正文');
        }
      case 'delete':
        final ok = await provider.deleteNote(note.id);
        if (!context.mounted) {
          return;
        }
        if (ok) {
          await onNoteDeleted(note);
          if (context.mounted) {
            SnackBarUtils.showSuccess(context, '已删除，可在「最近删除」恢复');
          }
        } else {
          SnackBarUtils.showError(context, '删除失败，请重试');
        }
    }
  }

  /// 标签右键菜单：重命名 / 删除 / 复制标签名。
  Future<void> tagContextMenu(String tag, Offset globalPosition) async {
    final action = await showDesktopPaperMenu<String>(
      context: context,
      position: desktopMenuPositionAt(context, globalPosition),
      entries: const [
        DesktopPaperMenuHeader<String>('标签'),
        DesktopPaperMenuDivider<String>(),
        DesktopPaperMenuItem(
          value: 'rename',
          label: '重命名标签',
          glyph: SettingsGlyph.editNote,
        ),
        DesktopPaperMenuItem(
          value: 'delete',
          label: '删除标签',
          glyph: SettingsGlyph.trash,
          destructive: true,
        ),
        DesktopPaperMenuItem(
          value: 'copy',
          label: '复制标签名',
          glyph: SettingsGlyph.copy,
        ),
      ],
    );
    if (!context.mounted || action == null) {
      return;
    }
    switch (action) {
      case 'rename':
        await renameTag(tag);
      case 'delete':
        await deleteTag(tag);
      case 'copy':
        await Clipboard.setData(ClipboardData(text: '#$tag'));
        if (context.mounted) {
          SnackBarUtils.showSuccess(context, '已复制 #$tag');
        }
    }
  }

  /// 重命名标签：同步改写正文里的 `#old`（含子标签）为 `#new`。
  Future<void> renameTag(String tag) async {
    final editing = TextEditingController(text: tag);
    final newName = await showDialog<String>(
      context: context,
      builder: (dialogContext) => SettingsDialog(
        title: '重命名标签 #$tag',
        children: [
          SettingsField(
            label: '新的标签名',
            controller: editing,
            autofocus: true,
            hint: '多级用 / 分隔',
            prefixGlyph: SettingsGlyph.tag,
            helper: '会同步改写正文中的 #$tag（含子标签）为新名字。',
            onFieldSubmitted: (value) => Navigator.of(dialogContext).pop(value),
          ),
          SettingsDialogActions(
            cancelLabel: '取消',
            confirmLabel: '重命名',
            confirmGlyph: SettingsGlyph.check,
            onCancel: () => Navigator.of(dialogContext).pop(),
            onConfirm: () => Navigator.of(dialogContext).pop(editing.text),
          ),
        ],
      ),
    );
    editing.dispose();
    if (!context.mounted || newName == null) {
      return;
    }
    final target =
        newName.trim().replaceAll('#', '').replaceAll(RegExp(r'\s+'), '');
    if (target.isEmpty || target == tag) {
      return;
    }
    await flushEditor();
    if (!context.mounted) {
      return;
    }
    var updated = 0;
    try {
      final notes = await provider.getAllVisibleNotes();
      for (final note in notes) {
        final hit = note.tags.any((t) => tagPathMatches(t, tag));
        if (!hit) {
          continue;
        }
        final next = DesktopTagActions.renameTagInContent(
          note.content,
          tag,
          target,
        );
        if (next != note.content && await provider.updateNote(note, next)) {
          updated++;
        }
      }
    } on Object catch (error) {
      if (context.mounted) {
        SnackBarUtils.showError(context, '重命名失败：$error');
      }
      return;
    }
    if (!context.mounted) {
      return;
    }
    workspace.retagActiveTag(tag, target);
    tagIndex.retireTagPrefix(tag);
    tagIndex.expandParents([target]);
    await tagIndex.reload();
    if (context.mounted) {
      SnackBarUtils.showSuccess(
        context,
        '已把 #$tag 重命名为 #$target，更新 $updated 篇笔记',
      );
    }
  }

  /// 删除标签：从正文移除记号（笔记本身保留），确认后执行。
  Future<void> deleteTag(String tag) async {
    var affected = 0;
    try {
      final notes = await provider.getAllVisibleNotes();
      affected =
          notes.where((n) => n.tags.any((t) => tagPathMatches(t, tag))).length;
    } on Object {
      affected = 0;
    }
    if (!context.mounted) {
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        final danger = DesktopTokens.danger(dialogContext);
        return SettingsDialog(
          title: '删除标签 #$tag？',
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 4, 4, 0),
              child: Text(
                '将从 $affected 篇笔记的正文中移除 #$tag（及其子标签）的记号，笔记本身不会被删除。',
                style: TextStyle(
                  fontSize: 14,
                  height: 1.6,
                  color: Theme.of(dialogContext)
                      .colorScheme
                      .onSurface
                      .withValues(alpha: 0.72),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.only(top: 20),
              child: Row(
                children: [
                  Expanded(
                    child: SettingsSecondaryButton(
                      label: '取消',
                      onPressed: () => Navigator.of(dialogContext).pop(false),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: SettingsPrimaryButton(
                      label: '删除标签',
                      color: danger,
                      glyph: SettingsGlyph.trash,
                      onPressed: () => Navigator.of(dialogContext).pop(true),
                    ),
                  ),
                ],
              ),
            ),
          ],
        );
      },
    );
    if (confirmed != true || !context.mounted) {
      return;
    }
    await flushEditor();
    if (!context.mounted) {
      return;
    }
    var updated = 0;
    try {
      final notes = await provider.getAllVisibleNotes();
      for (final note in notes) {
        final hit = note.tags.any((t) => tagPathMatches(t, tag));
        if (!hit) {
          continue;
        }
        final next = DesktopTagActions.removeTagFromContent(note.content, tag);
        if (next != note.content && await provider.updateNote(note, next)) {
          updated++;
        }
      }
    } on Object catch (error) {
      if (context.mounted) {
        SnackBarUtils.showError(context, '删除标签失败：$error');
      }
      return;
    }
    if (!context.mounted) {
      return;
    }
    tagIndex.retireTagPrefix(tag);
    if (workspace.section == DesktopSection.tag &&
        workspace.activeTag != null &&
        tagPathMatches(workspace.activeTag!, tag)) {
      workspace.selectSection(DesktopSection.all);
    }
    await tagIndex.reload();
    if (context.mounted) {
      SnackBarUtils.showSuccess(
        context,
        '已删除标签 #$tag，更新 $updated 篇笔记',
      );
    }
  }
}
