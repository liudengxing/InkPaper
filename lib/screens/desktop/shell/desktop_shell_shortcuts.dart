import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:inkpaper/screens/desktop/desktop_nav_panel.dart';

/// 桌面壳全局快捷键映射。
///
/// 约定（DESK-08 已同步更新）：
/// - `Ctrl/⌘+N` 新建笔记；`Ctrl/⌘+S` 立即保存；`Ctrl/⌘+1~4` 切换分区；
///   `F5` 刷新；`Esc` 交给 [onEscape]（退出文内查找 / 退出禅模式 / 清空搜索）。
/// - `Ctrl/⌘+F`：作用域相关 —— 焦点在编辑区时打开文内查找，焦点在编辑区外时
///   聚焦全局搜索（由壳层在 [onFocusSearch] 里按焦点判定）。
/// - `Ctrl/⌘+Shift+F`：任意位置聚焦全局搜索（[onFocusGlobalSearch]）。
/// - `Ctrl/⌘+K` 或 `Ctrl/⌘+P`：打开命令面板（[onOpenCommandPalette]）。
/// - `Ctrl/⌘+Shift+Z`：切换禅模式（[onToggleZenMode]）。
/// - `Ctrl/⌘+/`：打开纸本快捷键速查表（[onShowShortcuts]）。
/// - `Ctrl/⌘+H`：打开文内替换（由编辑区 FocusNode 自己拦截，不在此映射）。
Map<ShortcutActivator, VoidCallback> buildDesktopShellShortcuts({
  required VoidCallback onNewNote,
  required VoidCallback onFocusSearch,
  required VoidCallback onSave,
  required ValueChanged<DesktopSection> onSelectSection,
  required VoidCallback onRefresh,
  required VoidCallback onClearSearch,
  VoidCallback? onEscape,
  VoidCallback? onFocusGlobalSearch,
  VoidCallback? onOpenCommandPalette,
  VoidCallback? onToggleZenMode,
  VoidCallback? onShowShortcuts,
}) {
  final escapeAction = onEscape ?? onClearSearch;
  return <ShortcutActivator, VoidCallback>{
    const SingleActivator(LogicalKeyboardKey.keyN, control: true): onNewNote,
    const SingleActivator(LogicalKeyboardKey.keyN, meta: true): onNewNote,
    const SingleActivator(LogicalKeyboardKey.keyF, control: true):
        onFocusSearch,
    const SingleActivator(LogicalKeyboardKey.keyF, meta: true): onFocusSearch,
    if (onFocusGlobalSearch != null) ...{
      const SingleActivator(
        LogicalKeyboardKey.keyF,
        control: true,
        shift: true,
      ): onFocusGlobalSearch,
      const SingleActivator(
        LogicalKeyboardKey.keyF,
        meta: true,
        shift: true,
      ): onFocusGlobalSearch,
    },
    if (onOpenCommandPalette != null) ...{
      const SingleActivator(LogicalKeyboardKey.keyK, control: true):
          onOpenCommandPalette,
      const SingleActivator(LogicalKeyboardKey.keyK, meta: true):
          onOpenCommandPalette,
      const SingleActivator(LogicalKeyboardKey.keyP, control: true):
          onOpenCommandPalette,
      const SingleActivator(LogicalKeyboardKey.keyP, meta: true):
          onOpenCommandPalette,
    },
    if (onToggleZenMode != null) ...{
      const SingleActivator(
        LogicalKeyboardKey.keyZ,
        control: true,
        shift: true,
      ): onToggleZenMode,
      const SingleActivator(
        LogicalKeyboardKey.keyZ,
        meta: true,
        shift: true,
      ): onToggleZenMode,
    },
    const SingleActivator(LogicalKeyboardKey.keyS, control: true): onSave,
    const SingleActivator(LogicalKeyboardKey.keyS, meta: true): onSave,
    const SingleActivator(LogicalKeyboardKey.digit1, control: true): () =>
        onSelectSection(DesktopSection.all),
    const SingleActivator(LogicalKeyboardKey.digit2, control: true): () =>
        onSelectSection(DesktopSection.recent),
    const SingleActivator(LogicalKeyboardKey.digit3, control: true): () =>
        onSelectSection(DesktopSection.pinned),
    const SingleActivator(LogicalKeyboardKey.digit4, control: true): () =>
        onSelectSection(DesktopSection.todo),
    const SingleActivator(LogicalKeyboardKey.f5): onRefresh,
    if (onShowShortcuts != null) ...{
      const SingleActivator(LogicalKeyboardKey.slash, control: true):
          onShowShortcuts,
      const SingleActivator(LogicalKeyboardKey.slash, meta: true):
          onShowShortcuts,
    },
    const SingleActivator(LogicalKeyboardKey.escape): escapeAction,
  };
}
