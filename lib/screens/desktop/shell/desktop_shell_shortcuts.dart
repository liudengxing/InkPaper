import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:inkpaper/screens/desktop/desktop_nav_panel.dart';

/// 桌面壳全局快捷键映射（Ctrl/⌘+N、Ctrl/⌘+F、Ctrl/⌘+S、Ctrl+1~4、F5、Esc）。
///
/// 行为与原 `DesktopShell` 保持一致；具体动作由壳层回调注入，便于单测与后续
/// WP-08 命令面板扩展。
Map<ShortcutActivator, VoidCallback> buildDesktopShellShortcuts({
  required VoidCallback onNewNote,
  required VoidCallback onFocusSearch,
  required VoidCallback onSave,
  required ValueChanged<DesktopSection> onSelectSection,
  required VoidCallback onRefresh,
  required VoidCallback onClearSearch,
}) {
  return <ShortcutActivator, VoidCallback>{
    const SingleActivator(LogicalKeyboardKey.keyN, control: true): onNewNote,
    const SingleActivator(LogicalKeyboardKey.keyN, meta: true): onNewNote,
    const SingleActivator(LogicalKeyboardKey.keyF, control: true):
        onFocusSearch,
    const SingleActivator(LogicalKeyboardKey.keyF, meta: true): onFocusSearch,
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
    const SingleActivator(LogicalKeyboardKey.escape): onClearSearch,
  };
}
