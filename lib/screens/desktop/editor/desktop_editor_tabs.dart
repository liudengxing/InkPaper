// ============================================================================
// WP-10 · 桌面编辑区多标签页
//
// 数据模型可注入：[DesktopEditorTab] 由主控装配；激活态由 [activeId] 控制。
// 交互：点击切换、关闭按钮关闭、鼠标中键关闭、右键 / 更多菜单「关闭其他 /
// 关闭全部」。脏标记（未保存）用小圆点提示；标签过多时横向滚动，窄宽不溢出。
//
// 组件只回调，不做脏标关闭确认：dirty 标签是否需要二次确认由主控处理。
// 纯逻辑（关闭其他 / 关闭全部）拆为同文件导出的纯函数，配独立单元测试。
// ============================================================================

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:inkpaper/screens/desktop/desktop_paper.dart';
import 'package:inkpaper/screens/desktop/desktop_style.dart';
import 'package:inkpaper/widgets/settings_icons.dart';

/// 编辑区标签页数据模型。
class DesktopEditorTab {
  const DesktopEditorTab({
    required this.id,
    required this.title,
    this.isDirty = false,
    this.subtitle,
  });

  /// 标签唯一标识（通常是笔记 id）。
  final String id;

  /// 标签标题（笔记标题）。
  final String title;

  /// 是否有未保存改动（脏标记）。
  final bool isDirty;

  /// 可选副标题（次要墨色，置于标题旁）。
  final String? subtitle;

  /// 关闭其他：返回除 [keepId] 外需要关闭的标签 id（保留原顺序）。
  ///
  /// [keepId] 不在列表中时返回空（状态过期时不误关全部）。
  static List<String> closeOthers(
    List<DesktopEditorTab> tabs,
    String keepId,
  ) {
    if (!tabs.any((tab) => tab.id == keepId)) {
      return const <String>[];
    }
    return tabs.where((tab) => tab.id != keepId).map((tab) => tab.id).toList();
  }

  /// 关闭全部：返回需要关闭的全部标签 id（保留原顺序）。
  static List<String> closeAll(List<DesktopEditorTab> tabs) =>
      tabs.map((tab) => tab.id).toList();
}

/// 标签页操作菜单（内部使用，枚举值不外泄）。
enum _EditorTabMenuAction { closeOthers, closeAll }

/// 编辑区多标签栏。
class DesktopEditorTabs extends StatefulWidget {
  const DesktopEditorTabs({
    required this.tabs,
    required this.activeId,
    required this.onSelect,
    required this.onClose,
    super.key,
    this.onCloseOthers,
    this.onCloseAll,
  });

  /// 当前打开的标签（顺序即展示顺序）。
  final List<DesktopEditorTab> tabs;

  /// 激活标签 id；为 null 时没有激活项。
  final String? activeId;

  /// 点击切换标签回调。
  final ValueChanged<String> onSelect;

  /// 关闭单个标签回调（dirty 确认由主控处理）。
  final ValueChanged<String> onClose;

  /// 「关闭其他」回调，参数为需要保留的标签 id（通常即 [activeId]）。
  final ValueChanged<String>? onCloseOthers;

  /// 「关闭全部」回调。
  final VoidCallback? onCloseAll;

  @override
  State<DesktopEditorTabs> createState() => _DesktopEditorTabsState();
}

class _DesktopEditorTabsState extends State<DesktopEditorTabs> {
  final ScrollController _scrollController = ScrollController();

  bool get _hasOverflowMenu =>
      widget.onCloseOthers != null || widget.onCloseAll != null;

  static const List<DesktopPaperMenuEntry<_EditorTabMenuAction>> _menuEntries =
      <DesktopPaperMenuEntry<_EditorTabMenuAction>>[
    DesktopPaperMenuItem<_EditorTabMenuAction>(
      value: _EditorTabMenuAction.closeOthers,
      label: '关闭其他',
      glyph: SettingsGlyph.split,
    ),
    DesktopPaperMenuItem<_EditorTabMenuAction>(
      value: _EditorTabMenuAction.closeAll,
      label: '关闭全部',
      glyph: SettingsGlyph.close,
      destructive: true,
    ),
  ];

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  void _handleWheelScroll(PointerSignalEvent event) {
    if (event is! PointerScrollEvent || !_scrollController.hasClients) {
      return;
    }
    final delta =
        event.scrollDelta.dy != 0 ? event.scrollDelta.dy : event.scrollDelta.dx;
    if (delta == 0) {
      return;
    }
    final position = _scrollController.position;
    final target = (position.pixels + delta)
        .clamp(position.minScrollExtent, position.maxScrollExtent);
    if (target != position.pixels) {
      _scrollController.jumpTo(target);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (widget.tabs.length < 2) {
      return const SizedBox.shrink();
    }
    final isGlass = DesktopTokens.isLiquidGlass(context);
    return SizedBox(
      height: isGlass ? 42 : 34,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color:
              isGlass ? Colors.transparent : DesktopTokens.listSurface(context),
          border: Border(
            bottom: BorderSide(color: DesktopTokens.hairline(context)),
          ),
        ),
        child: Padding(
          padding: isGlass
              ? const EdgeInsets.fromLTRB(10, 5, 6, 5)
              : EdgeInsets.zero,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              Expanded(
                child: Listener(
                  onPointerSignal: _handleWheelScroll,
                  child: SingleChildScrollView(
                    controller: _scrollController,
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: <Widget>[
                        for (var i = 0; i < widget.tabs.length; i++) ...[
                          if (isGlass && i > 0) const SizedBox(width: 4),
                          _EditorTabTile(
                            tab: widget.tabs[i],
                            active: widget.tabs[i].id == widget.activeId,
                            onSelect: () => widget.onSelect(widget.tabs[i].id),
                            onClose: () => widget.onClose(widget.tabs[i].id),
                            onOpenMenu: (anchorContext, globalPosition) =>
                                _openOverflowMenu(
                              anchorContext,
                              globalPosition,
                              widget.tabs[i].id,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
              if (_hasOverflowMenu) ...<Widget>[
                if (!isGlass)
                  Container(
                    width: 1,
                    color: DesktopTokens.hairline(context),
                  )
                else
                  const SizedBox(width: 4),
                Center(
                  child: DesktopPaperMenuButton<_EditorTabMenuAction>(
                    tooltip: '标签页操作',
                    glyph: SettingsGlyph.chevronDown,
                    entries: _menuEntries,
                    onSelected: _handleMenuAction,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  void _handleMenuAction(_EditorTabMenuAction action, {String? targetId}) {
    switch (action) {
      case _EditorTabMenuAction.closeOthers:
        final keepId = targetId ?? widget.activeId;
        if (keepId != null) {
          widget.onCloseOthers?.call(keepId);
        }
      case _EditorTabMenuAction.closeAll:
        widget.onCloseAll?.call();
    }
  }

  void _openOverflowMenu(
    BuildContext anchorContext,
    Offset globalPosition,
    String tabId,
  ) {
    final position = desktopMenuPositionAt(anchorContext, globalPosition);
    showDesktopPaperMenu<_EditorTabMenuAction>(
      context: anchorContext,
      position: position,
      entries: _menuEntries,
    ).then((selected) {
      if (selected != null) {
        _handleMenuAction(selected, targetId: tabId);
      }
    });
  }
}

// ── 单个标签 ─────────────────────────────────────────────────────────────────

class _EditorTabTile extends StatelessWidget {
  const _EditorTabTile({
    required this.tab,
    required this.active,
    required this.onSelect,
    required this.onClose,
    required this.onOpenMenu,
  });

  final DesktopEditorTab tab;
  final bool active;
  final VoidCallback onSelect;
  final VoidCallback onClose;
  final void Function(BuildContext context, Offset position) onOpenMenu;

  @override
  Widget build(BuildContext context) {
    final accent = DesktopTokens.accent(context);
    final isGlass = DesktopTokens.isLiquidGlass(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final borderSide = BorderSide(color: DesktopTokens.hairline(context));
    final textColor = active
        ? DesktopTokens.inkPrimary(context)
        : DesktopTokens.inkSecondary(context);

    final decoration = isGlass
        ? BoxDecoration(
            borderRadius: BorderRadius.circular(10),
            color: active
                ? (isDark
                    ? Colors.white.withValues(alpha: 0.14)
                    : Colors.white.withValues(alpha: 0.88))
                : Colors.transparent,
            gradient: active
                ? LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: isDark
                        ? <Color>[
                            Colors.white.withValues(alpha: 0.18),
                            Colors.white.withValues(alpha: 0.10),
                          ]
                        : <Color>[
                            Colors.white.withValues(alpha: 0.96),
                            Colors.white.withValues(alpha: 0.78),
                          ],
                  )
                : null,
            border: active
                ? Border.all(
                    color: Colors.white.withValues(alpha: isDark ? 0.28 : 0.96),
                  )
                : null,
            boxShadow: active
                ? <BoxShadow>[
                    BoxShadow(
                      color: (isDark ? Colors.black : const Color(0xFF102030))
                          .withValues(alpha: isDark ? 0.30 : 0.08),
                      blurRadius: 10,
                      offset: const Offset(0, 2),
                    ),
                  ]
                : null,
          )
        : BoxDecoration(
            color: active
                ? DesktopTokens.paperSurface(context)
                : DesktopTokens.listSurface(context),
            border: Border(
              right: borderSide,
              bottom: active
                  ? BorderSide(color: accent, width: 2)
                  : BorderSide.none,
            ),
          );

    final tileRadius = BorderRadius.circular(isGlass ? 10 : 0);

    return Listener(
      onPointerDown: (event) {
        if (event.kind != PointerDeviceKind.mouse) {
          return;
        }
        if (event.buttons & kMiddleMouseButton != 0) {
          onClose();
        } else if (event.buttons & kSecondaryButton != 0) {
          onOpenMenu(context, event.position);
        }
      },
      child: Container(
        constraints: BoxConstraints(
          minWidth: 96,
          maxWidth: 180,
          minHeight: isGlass ? 30 : 34,
          maxHeight: isGlass ? 30 : 34,
        ),
        decoration: decoration,
        child: Material(
          type: MaterialType.transparency,
          borderRadius: tileRadius,
          clipBehavior: isGlass ? Clip.antiAlias : Clip.none,
          child: InkWell(
            onTap: onSelect,
            hoverColor: isGlass
                ? Colors.white.withValues(alpha: isDark ? 0.09 : 0.50)
                : DesktopTokens.hover(context),
            borderRadius: tileRadius,
            child: Padding(
              padding: const EdgeInsets.only(left: 10, right: 4),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  if (tab.isDirty)
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: _DirtyDot(active: active),
                    ),
                  Flexible(
                    child: Text(
                      tab.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: DesktopText.navItem(context, selected: active)
                          .copyWith(
                        fontSize: 13,
                        fontWeight: active ? FontWeight.w600 : FontWeight.w400,
                        color: textColor,
                      ),
                    ),
                  ),
                  const SizedBox(width: 2),
                  _TabCloseButton(onClose: onClose),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 未保存脏标记小圆点：激活态用强调色，未激活用警示色。
class _DirtyDot extends StatelessWidget {
  const _DirtyDot({required this.active});

  final bool active;

  @override
  Widget build(BuildContext context) {
    final color =
        active ? DesktopTokens.accent(context) : DesktopTokens.warning(context);
    return Semantics(
      label: '有未保存改动',
      child: Container(
        width: 7,
        height: 7,
        decoration: BoxDecoration(
          color: color,
          borderRadius: BorderRadius.circular(3.5),
        ),
      ),
    );
  }
}

class _TabCloseButton extends StatelessWidget {
  const _TabCloseButton({required this.onClose});

  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: '关闭标签',
      waitDuration: const Duration(milliseconds: 450),
      child: Semantics(
        button: true,
        label: '关闭标签',
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          child: Material(
            color: Colors.transparent,
            borderRadius: BorderRadius.circular(6),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: onClose,
              hoverColor: DesktopTokens.hover(context),
              borderRadius: BorderRadius.circular(6),
              child: SizedBox(
                width: 26,
                height: 26,
                child: Center(
                  child: SettingsIcon(
                    SettingsGlyph.close,
                    size: 13,
                    color: DesktopTokens.icon(context),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
