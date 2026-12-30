// ============================================================================
// WP-14 · 桌面端快捷键速查表弹窗
//
// 纸本风格的快捷键分组速查：键帽徽章分组展示壳层 / 编辑区 / 列表导航 /
// 浮层 / 系统级真实绑定。组件参数化注入分组，便于测试与后续新增；
// 默认常量表 [defaultDesktopShortcutGroups] 逐条对照现有源码绑定整理，
// 不收录未在源码中接线的按键。
//
// 主控接线（WP-14 装配期）：
//   1. 在 `desktop_shell_shortcuts.dart` 的 `buildDesktopShellShortcuts` 里
//      追加 `Ctrl+/` 绑定，回调内调用 `showDesktopShortcutsDialog(context)`；
//   2. 本文件只提供弹窗组件与 `showDesktopShortcutsDialog` 入口，不自行注册
//      全局快捷键。
// ============================================================================

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:inkpaper/screens/desktop/desktop_liquid_glass.dart';
import 'package:inkpaper/screens/desktop/desktop_style.dart';
import 'package:inkpaper/widgets/settings_icons.dart';
import 'package:inkpaper/widgets/settings_kit.dart';

/// 单条快捷键说明。
///
/// [label] 为动作名；[shortcut] 为键帽显示文本，token 以空格分隔
/// （如 `Ctrl K`、`Ctrl Shift Z`、`Esc`、`Enter`）；[description] 为可选
/// 补充说明（作用域 / 备注）；[keywords] 为可选过滤关键词。
class DesktopShortcutItem {
  const DesktopShortcutItem({
    required this.label,
    required this.shortcut,
    this.description,
    this.keywords = const <String>[],
  });

  final String label;
  final String shortcut;
  final String? description;
  final List<String> keywords;
}

/// 快捷键分组（如「全局 / 编辑区 / 列表与导航 / 命令面板 / 系统」）。
class DesktopShortcutGroup {
  const DesktopShortcutGroup({
    required this.title,
    required this.items,
  });

  final String title;
  final List<DesktopShortcutItem> items;
}

/// 默认速查表分组，逐条对照现有桌面端源码绑定整理：
///
/// * 壳层全局：`desktop_shell_shortcuts.dart`（经 `desktop_shell.dart` 接线）；
/// * 编辑区：`desktop_editor_pane.dart` `_handleEditorKeyEvent`；
/// * 列表导航：`desktop_note_list_connector.dart` `_handleListKey`；
/// * 命令面板 / 浮层：`desktop_command_palette.dart`、查找替换浮条；
/// * 系统热键：`desktop_hotkey_service.dart`。
///
/// 未在源码中接线的动作（如「切换主题 / 打开设置 / 随机漫步」等命令面板条目）
/// 不在此表中编造按键。
const List<DesktopShortcutGroup> defaultDesktopShortcutGroups =
    <DesktopShortcutGroup>[
  DesktopShortcutGroup(
    title: '全局',
    items: <DesktopShortcutItem>[
      DesktopShortcutItem(
        label: '新建笔记',
        shortcut: 'Ctrl N',
        description: '焦点在编辑区外时生效；编辑区内输入不拦截。',
        keywords: <String>['new', 'note', '创建'],
      ),
      DesktopShortcutItem(
        label: '保存当前笔记',
        shortcut: 'Ctrl S',
        description: '落盘编辑器未保存的修改。',
        keywords: <String>['save', '保存'],
      ),
      DesktopShortcutItem(
        label: '聚焦全局搜索',
        shortcut: 'Ctrl F',
        description: '焦点在编辑区时改为打开文内查找。',
        keywords: <String>['search', 'find', '搜索'],
      ),
      DesktopShortcutItem(
        label: '聚焦全局搜索',
        shortcut: 'Ctrl Shift F',
        description: '任意位置聚焦全局搜索框。',
        keywords: <String>['search', 'global', '搜索'],
      ),
      DesktopShortcutItem(
        label: '打开命令面板',
        shortcut: 'Ctrl K',
        description: '焦点在编辑区外时生效；编辑区内为插入链接。',
        keywords: <String>['palette', 'command', '命令'],
      ),
      DesktopShortcutItem(
        label: '打开命令面板',
        shortcut: 'Ctrl P',
        keywords: <String>['palette', 'command', '命令'],
      ),
      DesktopShortcutItem(
        label: '切换禅模式',
        shortcut: 'Ctrl Shift Z',
        description: '隐藏左 / 中栏，专注写作；再次按下退出。',
        keywords: <String>['zen', 'focus', '禅'],
      ),
      DesktopShortcutItem(
        label: '全部笔记分区',
        shortcut: 'Ctrl 1',
        keywords: <String>['section', '分区'],
      ),
      DesktopShortcutItem(
        label: '最近分区',
        shortcut: 'Ctrl 2',
      ),
      DesktopShortcutItem(
        label: '已置顶分区',
        shortcut: 'Ctrl 3',
      ),
      DesktopShortcutItem(
        label: '待办中心分区',
        shortcut: 'Ctrl 4',
      ),
      DesktopShortcutItem(
        label: '刷新列表',
        shortcut: 'F5',
        keywords: <String>['refresh', '刷新'],
      ),
      DesktopShortcutItem(
        label: '快捷键速查表',
        shortcut: 'Ctrl /',
        description: '焦点在编辑区外时生效；编辑区内切换实时渲染 / 纯源码。',
        keywords: <String>['shortcuts', 'help', '快捷键', '帮助'],
      ),
      DesktopShortcutItem(
        label: '关闭当前浮层',
        shortcut: 'Esc',
        description: '依次关闭文内查找、退出禅模式、清空搜索。',
        keywords: <String>['close', 'escape'],
      ),
    ],
  ),
  DesktopShortcutGroup(
    title: '编辑区',
    items: <DesktopShortcutItem>[
      DesktopShortcutItem(
        label: '加粗',
        shortcut: 'Ctrl B',
        keywords: <String>['bold', '加粗'],
      ),
      DesktopShortcutItem(
        label: '斜体',
        shortcut: 'Ctrl I',
        keywords: <String>['italic', '斜体'],
      ),
      DesktopShortcutItem(
        label: '插入链接',
        shortcut: 'Ctrl K',
        keywords: <String>['link', '链接'],
      ),
      DesktopShortcutItem(
        label: '粘贴图片',
        shortcut: 'Ctrl V',
        description: '宿主提供贴图拦截时接管粘贴图片，否则走编辑器默认粘贴。',
        keywords: <String>['paste', 'image', '贴图'],
      ),
      DesktopShortcutItem(
        label: '行内代码',
        shortcut: 'Ctrl `',
        keywords: <String>['code', '代码'],
      ),
      DesktopShortcutItem(
        label: '删除线',
        shortcut: 'Ctrl Shift X',
        keywords: <String>['strike', '删除线'],
      ),
      DesktopShortcutItem(
        label: '切换编辑 / 分栏 / 阅读视图',
        shortcut: 'Ctrl E',
        keywords: <String>['view', 'split', '视图'],
      ),
      DesktopShortcutItem(
        label: '切换实时渲染 / 纯源码',
        shortcut: 'Ctrl /',
        keywords: <String>['live', 'source', 'markdown', '实时', '源码'],
      ),
      DesktopShortcutItem(
        label: '上移 / 下移当前块',
        shortcut: 'Alt ↑ ↓',
        keywords: <String>['move', 'block', 'reorder', '移动', '块'],
      ),
      DesktopShortcutItem(
        label: '放大 / 缩小 / 重置字号',
        shortcut: 'Ctrl + - 0',
        keywords: <String>['zoom', 'font', '缩放', '字号'],
      ),
      DesktopShortcutItem(
        label: '文内查找',
        shortcut: 'Ctrl F',
        keywords: <String>['find', '查找'],
      ),
      DesktopShortcutItem(
        label: '文内替换',
        shortcut: 'Ctrl H',
        keywords: <String>['replace', '替换'],
      ),
      DesktopShortcutItem(
        label: '行内 AI 写作条',
        shortcut: 'Ctrl J',
        keywords: <String>['ai', 'assistant', '写作'],
      ),
      DesktopShortcutItem(
        label: '补全候选：移动 / 提交',
        shortcut: '↑ ↓ Enter Tab',
        description: '编辑器补全浮层内导航；Esc 关闭浮层。',
        keywords: <String>['autocomplete', 'completion', '补全'],
      ),
    ],
  ),
  DesktopShortcutGroup(
    title: '列表与导航',
    items: <DesktopShortcutItem>[
      DesktopShortcutItem(
        label: '上一条 / 下一条',
        shortcut: '↑ ↓',
        keywords: <String>['navigate', '移动'],
      ),
      DesktopShortcutItem(
        label: '打开笔记',
        shortcut: 'Enter',
        keywords: <String>['open', '打开'],
      ),
      DesktopShortcutItem(
        label: '删除选中笔记',
        shortcut: 'Delete',
        description: '多选时删除多选集合，否则删除当前条目。',
        keywords: <String>['delete', '删除'],
      ),
      DesktopShortcutItem(
        label: '全选',
        shortcut: 'Ctrl A',
        keywords: <String>['select', '全选'],
      ),
      DesktopShortcutItem(
        label: '清除多选 / 退出',
        shortcut: 'Esc',
        keywords: <String>['clear', '取消'],
      ),
    ],
  ),
  DesktopShortcutGroup(
    title: '命令面板与浮层',
    items: <DesktopShortcutItem>[
      DesktopShortcutItem(
        label: '上移 / 下移选择',
        shortcut: '↑ ↓',
      ),
      DesktopShortcutItem(
        label: '执行选中项',
        shortcut: 'Enter',
        keywords: <String>['invoke', '执行'],
      ),
      DesktopShortcutItem(
        label: '关闭面板 / 浮层',
        shortcut: 'Esc',
      ),
    ],
  ),
  DesktopShortcutGroup(
    title: '系统',
    items: <DesktopShortcutItem>[
      DesktopShortcutItem(
        label: '全局速记（应用未聚焦时唤起）',
        shortcut: 'Ctrl Shift N',
        description: '系统级全局热键，注册失败时静默降级。',
        keywords: <String>['quick', 'capture', '速记'],
      ),
    ],
  ),
];

/// 键帽徽章：11px 等宽数字、2×5 内边距、4px 圆角、发丝描边 + onSurface 3% 底。
class _ShortcutKeycap extends StatelessWidget {
  const _ShortcutKeycap({required this.shortcut});

  final String shortcut;

  @override
  Widget build(BuildContext context) {
    final parts = shortcut.trim().split(RegExp(r'\s+'));
    final foreground = DesktopTokens.muted(context);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        for (final part in parts)
          Padding(
            padding: const EdgeInsets.only(left: 2),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
              decoration: BoxDecoration(
                color: Theme.of(context)
                    .colorScheme
                    .onSurface
                    .withValues(alpha: 0.03),
                borderRadius: BorderRadius.circular(4),
                border: Border.all(color: SettingsPalette.divider(context)),
              ),
              child: Text(
                part,
                style: TextStyle(
                  fontSize: 11,
                  height: 1.3,
                  fontFamily: 'monospace',
                  fontFeatures: const <FontFeature>[
                    FontFeature.tabularFigures(),
                  ],
                  color: foreground,
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// 纸本快捷键速查表弹窗。
///
/// [groups] 为分组数据；[onClose] 为关闭回调（Esc / 遮罩 / 关闭按钮均会触发）。
class DesktopShortcutsDialog extends StatefulWidget {
  const DesktopShortcutsDialog({
    required this.groups,
    this.onClose,
    super.key,
  });

  final List<DesktopShortcutGroup> groups;
  final VoidCallback? onClose;

  @override
  State<DesktopShortcutsDialog> createState() => _DesktopShortcutsDialogState();
}

class _DesktopShortcutsDialogState extends State<DesktopShortcutsDialog> {
  final TextEditingController _filterController = TextEditingController();
  final FocusNode _filterFocusNode = FocusNode(debugLabel: 'shortcuts-filter');
  String _query = '';
  bool _opening = false;

  @override
  void initState() {
    super.initState();
    _filterController.addListener(_onFilterChanged);
    // 首帧后进入 150ms 淡入 + 98%→100% 微缩放。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        setState(() => _opening = true);
      }
    });
  }

  @override
  void dispose() {
    _filterController.removeListener(_onFilterChanged);
    _filterController.dispose();
    _filterFocusNode.dispose();
    super.dispose();
  }

  void _onFilterChanged() {
    setState(() => _query = _filterController.text.trim().toLowerCase());
  }

  void _close() {
    final onClose = widget.onClose;
    if (onClose != null) {
      onClose();
      return;
    }
    if (mounted) {
      Navigator.of(context).maybePop();
    }
  }

  KeyEventResult _handleKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) {
      return KeyEventResult.ignored;
    }
    if (event.logicalKey == LogicalKeyboardKey.escape) {
      _close();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  bool _matches(DesktopShortcutItem item) {
    if (_query.isEmpty) {
      return true;
    }
    final haystack = <String>[
      item.label,
      if (item.description != null) item.description!,
      ...item.keywords,
    ].join(' ').toLowerCase();
    return haystack.contains(_query);
  }

  List<DesktopShortcutGroup> get _filteredGroups {
    if (_query.isEmpty) {
      return widget.groups;
    }
    final filtered = <DesktopShortcutGroup>[];
    for (final group in widget.groups) {
      final items = group.items.where(_matches).toList(growable: false);
      if (items.isNotEmpty) {
        filtered.add(DesktopShortcutGroup(title: group.title, items: items));
      }
    }
    return filtered;
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final isGlass = DesktopTokens.isLiquidGlass(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final filteredGroups = _filteredGroups;

    final dialogContent = Focus(
      autofocus: true,
      onKeyEvent: _handleKey,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          _buildHeader(context),
          _buildFilterField(context),
          Flexible(
            child: filteredGroups.isEmpty
                ? _buildEmptyState(context)
                : _buildList(context, filteredGroups),
          ),
        ],
      ),
    );

    return Material(
      type: MaterialType.transparency,
      child: Align(
        child: TweenAnimationBuilder<double>(
          tween: Tween<double>(begin: 0.98, end: 1),
          duration: const Duration(milliseconds: 150),
          curve: Curves.easeOutCubic,
          builder: (context, scale, child) => Opacity(
            opacity: _opening ? 1 : 0,
            child: Transform.scale(
              scale: scale,
              child: child,
            ),
          ),
          child: ConstrainedBox(
            constraints: const BoxConstraints(
              maxWidth: 600,
              minWidth: 320,
              maxHeight: 520,
            ),
            child: isGlass
                ? LiquidGlassSurface(
                    tintColor: isDark
                        ? const Color(0xD2181B24)
                        : const Color(0xD6FFFFFF),
                    shadows: isDark
                        ? DesktopDarkLiquidGlassTokens.floatingPillShadow
                        : DesktopLiquidGlassTokens.floatingPillShadow,
                    child: dialogContent,
                  )
                : DecoratedBox(
                    decoration: BoxDecoration(
                      color: DesktopTokens.elevatedSurface(context),
                      borderRadius: BorderRadius.circular(12),
                      border:
                          Border.all(color: SettingsPalette.divider(context)),
                      boxShadow: <BoxShadow>[
                        BoxShadow(
                          color: colors.onSurface.withValues(alpha: 0.12),
                          blurRadius: 22,
                          offset: const Offset(0, 10),
                        ),
                      ],
                    ),
                    child: dialogContent,
                  ),
          ),
        ),
      ),
    );
  }

  Widget _buildHeader(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 16, 12, 8),
      child: Row(
        children: <Widget>[
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text('快捷键速查表', style: DesktopText.title(context)),
                const SizedBox(height: 2),
                Text(
                  '按 Esc 关闭，点击遮罩也可关闭',
                  style: DesktopText.meta(context),
                ),
              ],
            ),
          ),
          Tooltip(
            message: '关闭',
            child: Semantics(
              button: true,
              label: '关闭快捷键速查表',
              child: Material(
                color: Colors.transparent,
                borderRadius: BorderRadius.circular(8),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  mouseCursor: SystemMouseCursors.click,
                  hoverColor: DesktopTokens.hover(context),
                  onTap: _close,
                  child: const SizedBox(
                    width: 32,
                    height: 32,
                    child: Center(
                      child: SettingsIcon(
                        SettingsGlyph.close,
                        size: 18,
                      ),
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

  Widget _buildFilterField(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
      child: TextField(
        controller: _filterController,
        focusNode: _filterFocusNode,
        onSubmitted: (_) {},
        style: DesktopText.body(context),
        decoration: InputDecoration(
          filled: false,
          border: InputBorder.none,
          enabledBorder: InputBorder.none,
          focusedBorder: InputBorder.none,
          hintText: '过滤快捷键…',
          hintStyle: DesktopText.meta(context),
          prefixIcon: SettingsIcon(
            SettingsGlyph.search,
            size: 18,
            color: DesktopTokens.icon(context),
          ),
          prefixIconConstraints: const BoxConstraints(minWidth: 28),
          isDense: true,
          contentPadding: const EdgeInsets.symmetric(vertical: 10),
        ),
      ),
    );
  }

  Widget _buildList(BuildContext context, List<DesktopShortcutGroup> groups) {
    return SingleChildScrollView(
      padding: const EdgeInsets.only(bottom: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          for (final group in groups) ...<Widget>[
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 4),
              child: Text(
                group.title,
                style: DesktopText.sectionLabel(context),
              ),
            ),
            for (final item in group.items) _buildRow(context, item),
          ],
        ],
      ),
    );
  }

  Widget _buildRow(BuildContext context, DesktopShortcutItem item) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 5),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  item.label,
                  style: DesktopText.body(context),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                if (item.description != null && item.description!.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(
                      item.description!,
                      style: DesktopText.meta(context),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          _ShortcutKeycap(shortcut: item.shortcut),
        ],
      ),
    );
  }

  Widget _buildEmptyState(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 32),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          SettingsIcon(
            SettingsGlyph.search,
            size: 34,
            color: DesktopTokens.faint(context),
          ),
          const SizedBox(height: 10),
          Text('没有匹配的快捷键', style: DesktopText.body(context)),
        ],
      ),
    );
  }
}

/// 打开快捷键速查表（覆盖在壳层之上，点击遮罩 / Esc / 关闭按钮关闭）。
///
/// [groups] 为空时使用 [defaultDesktopShortcutGroups]。
Future<void> showDesktopShortcutsDialog(
  BuildContext context, {
  List<DesktopShortcutGroup>? groups,
}) {
  final skin = DesktopPaperSkinScope.of(context);
  final isGlass = skin == DesktopPaperSkin.liquidGlass;
  return showDialog<void>(
    context: context,
    barrierColor:
        Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.08),
    builder: (dialogContext) {
      final dialog = DesktopShortcutsDialog(
        groups: groups ?? defaultDesktopShortcutGroups,
        onClose: () => Navigator.of(dialogContext).maybePop(),
      );
      if (DesktopPaperSkinScope.of(dialogContext) == skin) {
        return dialog;
      }
      final baseTheme = Theme.of(dialogContext);
      return DesktopPaperSkinScope(
        skin: skin,
        child: Theme(
          data: isGlass ? DesktopLiquidGlassTheme.apply(baseTheme) : baseTheme,
          child: dialog,
        ),
      );
    },
  );
}
