/// 桌面端实时编辑器左侧块级手柄、弹出格式菜单与块间拖拽落点线。
///
/// 严格遵循「素白工作台」纸本审美：
/// - 图标统一使用 [SettingsIcon] 与 [SettingsGlyph]；
/// - 配色、描边与投影统一取自 [DesktopTokens]；
/// - 平时隐藏，仅在聚焦或悬停时柔和渐显，不压缩 740px 正文写作宽度。
library;

import 'package:flutter/material.dart';
import 'package:inkpaper/screens/desktop/desktop_style.dart';
import 'package:inkpaper/screens/desktop/editor/markdown_line_ops.dart';
import 'package:inkpaper/widgets/settings_icons.dart';

/// 编辑器块类型，决定左侧手柄菜单展示的动作集合。
enum EditorBlockKind {
  text,
  todo,
  image,
  code,
  rule,
}

/// 左侧手柄菜单动作。
enum EditorBlockMenuAction {
  formatParagraph,
  formatH1,
  formatH2,
  formatH3,
  formatTodo,
  formatBullet,
  formatOrdered,
  formatQuote,
  moveUp,
  moveDown,
  duplicate,
  delete,
}

/// 将格式切换菜单动作映射到 [MarkdownLineType]；非格式动作返回 `null`。
MarkdownLineType? lineTypeForBlockMenuAction(EditorBlockMenuAction action) {
  return switch (action) {
    EditorBlockMenuAction.formatParagraph => MarkdownLineType.paragraph,
    EditorBlockMenuAction.formatH1 => MarkdownLineType.h1,
    EditorBlockMenuAction.formatH2 => MarkdownLineType.h2,
    EditorBlockMenuAction.formatH3 => MarkdownLineType.h3,
    EditorBlockMenuAction.formatTodo => MarkdownLineType.todo,
    EditorBlockMenuAction.formatBullet => MarkdownLineType.bullet,
    EditorBlockMenuAction.formatOrdered => MarkdownLineType.ordered,
    EditorBlockMenuAction.formatQuote => MarkdownLineType.quote,
    EditorBlockMenuAction.moveUp ||
    EditorBlockMenuAction.moveDown ||
    EditorBlockMenuAction.duplicate ||
    EditorBlockMenuAction.delete =>
      null,
  };
}

/// 块类型对应的中文简短标签（用于拖拽浮卡）。
String editorBlockKindLabel(EditorBlockKind kind) {
  return switch (kind) {
    EditorBlockKind.text => '文本',
    EditorBlockKind.todo => '待办',
    EditorBlockKind.image => '图片',
    EditorBlockKind.code => '代码块',
    EditorBlockKind.rule => '分割线',
  };
}

/// 编辑器左侧 22 × 22 手柄按钮，同时支持单击弹出菜单与拖拽块级重排。
class EditorBlockGutterHandle extends StatefulWidget {
  const EditorBlockGutterHandle({
    required this.visible,
    required this.onTap,
    this.draggableIndex,
    this.dragLabel = '块',
    this.dragPreview = '',
    this.tooltip = '拖动排序或点击调整格式',
    super.key,
  });

  static const double size = 22;
  static const double slotWidth = 28;

  final bool visible;
  final VoidCallback onTap;
  final int? draggableIndex;
  final String dragLabel;
  final String dragPreview;
  final String tooltip;

  @override
  State<EditorBlockGutterHandle> createState() =>
      _EditorBlockGutterHandleState();
}

class _EditorBlockGutterHandleState extends State<EditorBlockGutterHandle> {
  bool _hovered = false;
  bool _dragging = false;

  Widget _buildHandleVisual(
    BuildContext context, {
    bool forceHighlight = false,
  }) {
    final active = _hovered || forceHighlight;
    final fg = active
        ? DesktopTokens.inkSecondary(context)
        : DesktopTokens.faint(context);
    return AnimatedContainer(
      duration: const Duration(milliseconds: 120),
      width: EditorBlockGutterHandle.size,
      height: EditorBlockGutterHandle.size,
      decoration: BoxDecoration(
        color: active ? DesktopTokens.hover(context) : Colors.transparent,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Center(
        child: SettingsIcon(
          SettingsGlyph.grip,
          size: 14,
          color: fg,
        ),
      ),
    );
  }

  Widget _buildDragFeedback(BuildContext context) {
    final preview = widget.dragPreview.replaceAll('\n', ' ').trim();
    final truncated =
        preview.length > 36 ? '${preview.substring(0, 36)}…' : preview;
    return Material(
      color: Colors.transparent,
      child: Container(
        constraints: const BoxConstraints(maxWidth: 280),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
        decoration: BoxDecoration(
          color: DesktopTokens.elevatedSurface(context),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: DesktopTokens.hairline(context)),
          boxShadow: DesktopTokens.elevatedShadow(context),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            SettingsIcon(
              SettingsGlyph.grip,
              size: 13,
              color: DesktopTokens.faint(context),
            ),
            const SizedBox(width: 6),
            Text(
              widget.dragLabel,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: DesktopTokens.accent(context),
              ),
            ),
            if (truncated.isNotEmpty) ...<Widget>[
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  truncated,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    color: DesktopTokens.inkSecondary(context),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final canDrag = widget.draggableIndex != null;
    final cursor = _dragging
        ? SystemMouseCursors.grabbing
        : (canDrag ? SystemMouseCursors.grab : SystemMouseCursors.click);

    final interactive = Tooltip(
      message: widget.tooltip,
      waitDuration: const Duration(milliseconds: 500),
      child: Semantics(
        button: true,
        label: widget.tooltip,
        child: MouseRegion(
          cursor: cursor,
          onEnter: (_) => setState(() => _hovered = true),
          onExit: (_) => setState(() => _hovered = false),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: widget.onTap,
            child: _buildHandleVisual(context),
          ),
        ),
      ),
    );

    final content = canDrag
        ? Draggable<int>(
            data: widget.draggableIndex,
            maxSimultaneousDrags: 1,
            feedback: _buildDragFeedback(context),
            dragAnchorStrategy: pointerDragAnchorStrategy,
            onDragStarted: () {
              if (mounted) {
                setState(() => _dragging = true);
              }
            },
            onDragEnd: (_) {
              if (mounted) {
                setState(() => _dragging = false);
              }
            },
            onDraggableCanceled: (_, __) {
              if (mounted) {
                setState(() => _dragging = false);
              }
            },
            childWhenDragging:
                _buildHandleVisual(context, forceHighlight: true),
            child: interactive,
          )
        : interactive;

    return AnimatedOpacity(
      duration: const Duration(milliseconds: 120),
      opacity: (widget.visible || _dragging) ? 1.0 : 0.0,
      child: IgnorePointer(
        ignoring: !widget.visible && !_dragging,
        child: content,
      ),
    );
  }
}

/// 块间拖拽落点线：平时不占用额外垂直高度，拖拽物悬停时显示 2px 强调色横线。
class EditorBlockDropSlot extends StatelessWidget {
  const EditorBlockDropSlot({
    required this.targetIndex,
    required this.onAcceptBlock,
    this.alignBottom = false,
    this.canAcceptBlock,
    super.key,
  });

  final int targetIndex;
  final void Function(int fromIndex, int toIndex) onAcceptBlock;
  final bool alignBottom;
  final bool Function(int fromIndex)? canAcceptBlock;

  @override
  Widget build(BuildContext context) {
    return DragTarget<int>(
      onWillAcceptWithDetails: (details) {
        final from = details.data;
        if (canAcceptBlock != null) {
          return canAcceptBlock!(from);
        }
        return from != targetIndex && from + 1 != targetIndex;
      },
      onAcceptWithDetails: (details) {
        onAcceptBlock(details.data, targetIndex);
      },
      builder: (context, candidateData, _) {
        final active = candidateData.isNotEmpty;
        return Align(
          alignment: alignBottom ? Alignment.bottomCenter : Alignment.topCenter,
          child: active
              ? Container(
                  height: 2,
                  width: double.infinity,
                  decoration: BoxDecoration(
                    color: DesktopTokens.accent(context),
                    borderRadius: BorderRadius.circular(1),
                  ),
                )
              : const SizedBox.expand(),
        );
      },
    );
  }
}

class _BlockMenuItemSpec {
  const _BlockMenuItemSpec({
    required this.action,
    required this.label,
    this.glyph,
    this.badge,
    this.shortcut,
    this.selected = false,
    this.enabled = true,
    this.destructive = false,
  });

  final EditorBlockMenuAction action;
  final String label;
  final SettingsGlyph? glyph;
  final String? badge;
  final String? shortcut;
  final bool selected;
  final bool enabled;
  final bool destructive;
}

/// 弹出贴近左侧手柄的纸本格式/动作菜单。
Future<EditorBlockMenuAction?> showEditorBlockMenu({
  required BuildContext context,
  required BuildContext anchorContext,
  required EditorBlockKind kind,
  MarkdownLineType? activeLineType,
  bool canMoveUp = true,
  bool canMoveDown = true,
}) {
  final anchorRender = anchorContext.findRenderObject();
  final overlay = Overlay.of(context).context.findRenderObject();
  if (anchorRender is! RenderBox || overlay is! RenderBox) {
    return Future<EditorBlockMenuAction?>.value();
  }
  final anchorOrigin = anchorRender.localToGlobal(
    Offset.zero,
    ancestor: overlay,
  );
  final anchorRect = anchorOrigin & anchorRender.size;
  final overlaySize = overlay.size;

  final isTextLike =
      kind == EditorBlockKind.text || kind == EditorBlockKind.todo;
  final formatItems = <_BlockMenuItemSpec>[
    if (isTextLike) ...<_BlockMenuItemSpec>[
      _BlockMenuItemSpec(
        action: EditorBlockMenuAction.formatParagraph,
        label: '正文',
        glyph: SettingsGlyph.paragraph,
        selected: activeLineType == MarkdownLineType.paragraph,
      ),
      _BlockMenuItemSpec(
        action: EditorBlockMenuAction.formatH1,
        label: '一级标题',
        badge: 'H1',
        selected: activeLineType == MarkdownLineType.h1,
      ),
      _BlockMenuItemSpec(
        action: EditorBlockMenuAction.formatH2,
        label: '二级标题',
        badge: 'H2',
        selected: activeLineType == MarkdownLineType.h2,
      ),
      _BlockMenuItemSpec(
        action: EditorBlockMenuAction.formatH3,
        label: '三级标题',
        badge: 'H3',
        selected: activeLineType == MarkdownLineType.h3,
      ),
      _BlockMenuItemSpec(
        action: EditorBlockMenuAction.formatTodo,
        label: '待办',
        glyph: SettingsGlyph.checklist,
        selected: activeLineType == MarkdownLineType.todo,
      ),
      _BlockMenuItemSpec(
        action: EditorBlockMenuAction.formatBullet,
        label: '无序列表',
        glyph: SettingsGlyph.list,
        selected: activeLineType == MarkdownLineType.bullet,
      ),
      _BlockMenuItemSpec(
        action: EditorBlockMenuAction.formatOrdered,
        label: '有序列表',
        badge: '1.',
        selected: activeLineType == MarkdownLineType.ordered,
      ),
      _BlockMenuItemSpec(
        action: EditorBlockMenuAction.formatQuote,
        label: '引用',
        glyph: SettingsGlyph.quote,
        selected: activeLineType == MarkdownLineType.quote,
      ),
    ],
  ];

  final actionItems = <_BlockMenuItemSpec>[
    _BlockMenuItemSpec(
      action: EditorBlockMenuAction.moveUp,
      label: '上移',
      glyph: SettingsGlyph.arrowUp,
      shortcut: isTextLike ? 'Alt+↑' : null,
      enabled: canMoveUp,
    ),
    _BlockMenuItemSpec(
      action: EditorBlockMenuAction.moveDown,
      label: '下移',
      glyph: SettingsGlyph.arrowDown,
      shortcut: isTextLike ? 'Alt+↓' : null,
      enabled: canMoveDown,
    ),
    if (isTextLike)
      const _BlockMenuItemSpec(
        action: EditorBlockMenuAction.duplicate,
        label: '复制行',
        glyph: SettingsGlyph.copy,
      ),
    _BlockMenuItemSpec(
      action: EditorBlockMenuAction.delete,
      label: isTextLike ? '删除行' : '删除块',
      glyph: SettingsGlyph.trash,
      destructive: true,
    ),
  ];

  const menuWidth = 212.0;
  const edgePadding = 12.0;
  final left = (anchorRect.right + 6).clamp(
    edgePadding,
    (overlaySize.width - menuWidth - edgePadding).clamp(
      edgePadding,
      overlaySize.width,
    ),
  );
  final maxMenuHeight = (overlaySize.height - edgePadding * 2).clamp(
    120.0,
    520.0,
  );
  final estimatedHeight = (isTextLike ? 12 : 3) * 32.0 + 36.0;
  final openUpwards =
      anchorRect.top + estimatedHeight > overlaySize.height - edgePadding &&
          anchorRect.bottom > overlaySize.height / 2;
  final top = openUpwards
      ? (anchorRect.bottom - estimatedHeight).clamp(
          edgePadding,
          (overlaySize.height - 120 - edgePadding).clamp(
            edgePadding,
            overlaySize.height,
          ),
        )
      : anchorRect.top.clamp(
          edgePadding,
          (overlaySize.height - 120 - edgePadding).clamp(
            edgePadding,
            overlaySize.height,
          ),
        );

  return showGeneralDialog<EditorBlockMenuAction>(
    context: context,
    barrierDismissible: true,
    barrierLabel: '关闭块菜单',
    barrierColor: Colors.transparent,
    transitionDuration: const Duration(milliseconds: 110),
    pageBuilder: (dialogContext, _, __) {
      return Stack(
        children: <Widget>[
          Positioned(
            left: left,
            top: top,
            child: Material(
              color: Colors.transparent,
              child: Container(
                key: const Key('editor-block-menu'),
                width: menuWidth,
                constraints: BoxConstraints(maxHeight: maxMenuHeight),
                decoration: BoxDecoration(
                  color: DesktopTokens.elevatedSurface(dialogContext),
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: DesktopTokens.hairline(dialogContext),
                  ),
                  boxShadow: DesktopTokens.elevatedShadow(dialogContext),
                ),
                clipBehavior: Clip.antiAlias,
                child: SingleChildScrollView(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      if (formatItems.isNotEmpty) ...<Widget>[
                        Padding(
                          padding: const EdgeInsets.fromLTRB(12, 4, 12, 4),
                          child: Text(
                            '转换为',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w600,
                              letterSpacing: 0.6,
                              color: DesktopTokens.inkTertiary(dialogContext),
                            ),
                          ),
                        ),
                        for (final item in formatItems)
                          _EditorBlockMenuRow(
                            item: item,
                            onTap: () =>
                                Navigator.of(dialogContext).pop(item.action),
                          ),
                        Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 5,
                          ),
                          child: DesktopTokens.hairlineDivider(dialogContext),
                        ),
                      ],
                      for (final item in actionItems)
                        _EditorBlockMenuRow(
                          item: item,
                          onTap: item.enabled
                              ? () =>
                                  Navigator.of(dialogContext).pop(item.action)
                              : null,
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      );
    },
    transitionBuilder: (context, animation, _, child) {
      return FadeTransition(opacity: animation, child: child);
    },
  );
}

class _EditorBlockMenuRow extends StatelessWidget {
  const _EditorBlockMenuRow({
    required this.item,
    required this.onTap,
  });

  final _BlockMenuItemSpec item;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final accent = DesktopTokens.accent(context);
    final danger = DesktopTokens.danger(context);
    final muted = DesktopTokens.inkTertiary(context);
    final fg = !item.enabled
        ? muted.withValues(alpha: 0.5)
        : item.destructive
            ? danger
            : item.selected
                ? accent
                : DesktopTokens.inkPrimary(context);
    final iconColor = !item.enabled
        ? muted.withValues(alpha: 0.45)
        : item.destructive
            ? danger
            : item.selected
                ? accent
                : DesktopTokens.icon(context);

    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 5),
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(6),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          key: ValueKey<String>('editor-block-menu-item-${item.label}'),
          onTap: onTap,
          hoverColor: DesktopTokens.hover(context),
          borderRadius: BorderRadius.circular(6),
          child: SizedBox(
            height: 30,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Row(
                children: <Widget>[
                  SizedBox(
                    width: 18,
                    child: Center(
                      child: item.glyph != null
                          ? SettingsIcon(
                              item.glyph!,
                              size: 14,
                              color: iconColor,
                            )
                          : Text(
                              item.badge ?? '',
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                                color: iconColor,
                              ),
                            ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      item.label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight:
                            item.selected ? FontWeight.w600 : FontWeight.w400,
                        color: fg,
                      ),
                    ),
                  ),
                  if (item.selected)
                    SettingsIcon(
                      SettingsGlyph.check,
                      size: 13,
                      color: accent,
                    )
                  else if (item.shortcut != null)
                    Text(
                      item.shortcut!,
                      style: TextStyle(
                        fontSize: 11,
                        color: muted,
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
