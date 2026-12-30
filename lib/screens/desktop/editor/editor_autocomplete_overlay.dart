/// WP-07 编辑器内联浮层：`#` 标签补全浮层 与 `/` 斜杠命令菜单。
///
/// 对外接口：
/// - [EditorAutocompleteOverlay]：标签补全浮层，候选项来自 [TagSuggestion]。
/// - [SlashCommandMenu]：斜杠命令菜单，条目来自 [SlashCommand]。
/// - [resolveAutocompleteOffset]：按锚点矩形与屏幕尺寸计算浮层位置，
///   靠近右 / 下边缘时自动向左 / 向上翻转防溢出。
/// - [attachEditorOverlay]：把浮层挂到应用 [Overlay] 上（返回的 [OverlayEntry]
///   由主控在关闭时调用 `remove()`）；主控也可以直接把浮层放进编辑器 `Stack`。
///
/// 交互：↑/↓ 移动高亮，Enter/Tab 接受，Esc 关闭；鼠标悬停切换高亮，点击接受。
/// 浮层自身持有 FocusNode 处理键盘；接受 / 关闭后由主控把焦点还给正文输入框。
library;

import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:inkpaper/screens/desktop/desktop_liquid_glass.dart';
import 'package:inkpaper/screens/desktop/desktop_style.dart';
import 'package:inkpaper/screens/desktop/editor/editor_slash_commands.dart';
import 'package:inkpaper/screens/desktop/editor/editor_tag_suggestions.dart';
import 'package:inkpaper/widgets/settings_icons.dart';

/// 标签补全浮层。
class EditorAutocompleteOverlay extends StatelessWidget {
  const EditorAutocompleteOverlay({
    required this.items,
    required this.selectedIndex,
    required this.onSelect,
    required this.onDismiss,
    this.onHighlightChanged,
    this.width,
    this.takeFocus = true,
    super.key,
  });

  final List<TagSuggestion> items;

  /// 初始高亮下标；面板内部维护高亮状态（[takeFocus] 为 false 时完全受控于本值）。
  final int selectedIndex;

  /// 点击 / Enter/Tab 接受某一项。
  final ValueChanged<TagSuggestion> onSelect;

  /// Esc 关闭浮层。
  final VoidCallback onDismiss;

  /// 高亮下标变化时回传（主控保持状态一致）。
  final ValueChanged<int>? onHighlightChanged;

  /// 浮层宽度；缺省 320。
  final double? width;

  /// 是否由浮层自己持有焦点并处理方向键 / Enter / Esc。
  ///
  /// 主控把它内嵌进编辑区时置 `false`：焦点始终留在正文 `TextField`，由编辑区
  /// 的 `onKeyEvent` 驱动高亮移动与提交，高亮下标完全由 [selectedIndex] 控制。
  final bool takeFocus;

  @override
  Widget build(BuildContext context) {
    return _AutocompletePanel(
      itemCount: items.length,
      selectedIndex: selectedIndex,
      width: width,
      autofocus: takeFocus,
      emptyMessage: '无匹配标签',
      onHighlightChanged: onHighlightChanged,
      onAcceptIndex: (index) => onSelect(items[index]),
      onDismiss: onDismiss,
      rowBuilder: (context, index, selected, onTap, onHover) => _TagRow(
        suggestion: items[index],
        selected: selected,
        onTap: onTap,
        onHover: onHover,
      ),
    );
  }
}

/// 斜杠命令菜单。
class SlashCommandMenu extends StatelessWidget {
  const SlashCommandMenu({
    required this.items,
    required this.selectedIndex,
    required this.onSelect,
    required this.onDismiss,
    this.onHighlightChanged,
    this.width,
    this.takeFocus = true,
    super.key,
  });

  final List<SlashCommand> items;
  final int selectedIndex;
  final ValueChanged<SlashCommand> onSelect;
  final VoidCallback onDismiss;
  final ValueChanged<int>? onHighlightChanged;
  final double? width;

  /// 同 [EditorAutocompleteOverlay.takeFocus]：主控内嵌时置 `false` 不抢正文焦点。
  final bool takeFocus;

  @override
  Widget build(BuildContext context) {
    return _AutocompletePanel(
      itemCount: items.length,
      selectedIndex: selectedIndex,
      width: width,
      autofocus: takeFocus,
      emptyMessage: '无匹配命令',
      onHighlightChanged: onHighlightChanged,
      onAcceptIndex: (index) => onSelect(items[index]),
      onDismiss: onDismiss,
      rowBuilder: (context, index, selected, onTap, onHover) => _SlashRow(
        command: items[index],
        selected: selected,
        onTap: onTap,
        onHover: onHover,
      ),
    );
  }
}

/// 按锚点与屏幕尺寸计算浮层左上角偏移；空间不足时向下翻转向上、向右翻转向左。
Offset resolveAutocompleteOffset({
  required Rect anchor,
  required Size panelSize,
  required Size screenSize,
  double margin = 12,
}) {
  var dx = anchor.left;
  var dy = anchor.bottom + 4;
  if (anchor.bottom + panelSize.height > screenSize.height - margin) {
    dy = anchor.top - panelSize.height - 4;
  }
  if (anchor.left + panelSize.width > screenSize.width - margin) {
    dx = anchor.right - panelSize.width;
  }
  final clampedX = dx.clamp(
    margin,
    math.max(screenSize.width - panelSize.width - margin, margin),
  );
  final clampedY = dy.clamp(
    margin,
    math.max(screenSize.height - panelSize.height - margin, margin),
  );
  return Offset(clampedX.toDouble(), clampedY.toDouble());
}

/// 把浮层挂到最近的 [Overlay] 上；无 Overlay 时返回 `null`（主控可改为 Stack 定位）。
OverlayEntry? attachEditorOverlay(
  BuildContext context, {
  required Widget panel,
}) {
  final overlay = Overlay.maybeOf(context);
  if (overlay == null) {
    return null;
  }
  final entry = OverlayEntry(builder: (_) => panel);
  overlay.insert(entry);
  return entry;
}

// ── 共享面板 ────────────────────────────────────────────────────────────────

class _AutocompletePanel extends StatefulWidget {
  const _AutocompletePanel({
    required this.itemCount,
    required this.selectedIndex,
    required this.autofocus,
    required this.rowBuilder,
    required this.onAcceptIndex,
    required this.onDismiss,
    required this.emptyMessage,
    this.onHighlightChanged,
    this.width,
  });

  final int itemCount;
  final int selectedIndex;

  /// true：面板自己持有焦点并处理键盘（独立弹出场景）；
  /// false：完全受控，由宿主编辑区处理键盘，焦点留在正文输入框。
  final bool autofocus;
  final Widget Function(
    BuildContext context,
    int index,
    bool selected,
    VoidCallback onTap,
    ValueChanged<bool> onHover,
  ) rowBuilder;
  final ValueChanged<int> onAcceptIndex;
  final VoidCallback onDismiss;
  final ValueChanged<int>? onHighlightChanged;
  final String emptyMessage;
  final double? width;

  @override
  State<_AutocompletePanel> createState() => _AutocompletePanelState();
}

class _AutocompletePanelState extends State<_AutocompletePanel> {
  static const double _estimatedRowExtent = 34;

  final FocusNode _focusNode = FocusNode();
  final ScrollController _scrollController = ScrollController();
  late int _selected = _clampIndex(widget.selectedIndex, widget.itemCount);

  static int _clampIndex(int index, int count) {
    if (count <= 0) {
      return -1;
    }
    if (index < 0) {
      return 0;
    }
    if (index >= count) {
      return count - 1;
    }
    return index;
  }

  @override
  void didUpdateWidget(covariant _AutocompletePanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.itemCount != oldWidget.itemCount ||
        widget.selectedIndex != oldWidget.selectedIndex) {
      _selected = _clampIndex(
        widget.autofocus ? _selected : widget.selectedIndex,
        widget.itemCount,
      );
      _scrollActiveIntoView();
    }
  }

  @override
  void dispose() {
    _focusNode.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  void _scrollActiveIntoView() {
    final index = widget.autofocus ? _selected : widget.selectedIndex;
    if (index < 0 ||
        index >= widget.itemCount ||
        !_scrollController.hasClients) {
      return;
    }
    final position = _scrollController.position;
    final itemTop = index * _estimatedRowExtent;
    final itemBottom = itemTop + _estimatedRowExtent;
    if (itemTop < position.pixels) {
      _scrollController.jumpTo(
        itemTop.clamp(position.minScrollExtent, position.maxScrollExtent),
      );
    } else if (itemBottom > position.pixels + position.viewportDimension) {
      final target = itemBottom - position.viewportDimension;
      _scrollController.jumpTo(
        target.clamp(position.minScrollExtent, position.maxScrollExtent),
      );
    }
  }

  void _move(int delta) {
    if (widget.itemCount == 0) {
      return;
    }
    final base = _selected < 0 ? 0 : _selected;
    final next = (base + delta) % widget.itemCount;
    setState(() => _selected = next);
    widget.onHighlightChanged?.call(next);
    _scrollActiveIntoView();
  }

  KeyEventResult _handleKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    switch (event.logicalKey) {
      case LogicalKeyboardKey.arrowDown:
        _move(1);
        return KeyEventResult.handled;
      case LogicalKeyboardKey.arrowUp:
        _move(-1);
        return KeyEventResult.handled;
      case LogicalKeyboardKey.enter:
      case LogicalKeyboardKey.numpadEnter:
      case LogicalKeyboardKey.tab:
        if (_selected >= 0 && _selected < widget.itemCount) {
          widget.onAcceptIndex(_selected);
        }
        return KeyEventResult.handled;
      case LogicalKeyboardKey.escape:
        widget.onDismiss();
        return KeyEventResult.handled;
      default:
        return KeyEventResult.ignored;
    }
  }

  @override
  Widget build(BuildContext context) {
    final surface = DesktopTokens.elevatedSurface(context);
    final hairline = DesktopTokens.hairline(context);
    final isGlass = DesktopTokens.isLiquidGlass(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final shadow =
        Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.12);
    // 非受控（自己持有焦点）用内部下标；受控模式完全跟随宿主的 selectedIndex。
    final activeIndex = widget.autofocus
        ? _selected
        : (widget.selectedIndex >= 0 && widget.selectedIndex < widget.itemCount
            ? widget.selectedIndex
            : -1);
    final listContent = widget.itemCount == 0
        ? _EmptyBody(message: widget.emptyMessage)
        : ListView.separated(
            controller: _scrollController,
            padding: const EdgeInsets.symmetric(vertical: 6),
            shrinkWrap: true,
            physics: const ClampingScrollPhysics(),
            itemCount: widget.itemCount,
            separatorBuilder: (_, __) => const SizedBox(height: 2),
            itemBuilder: (context, index) => widget.rowBuilder(
              context,
              index,
              index == activeIndex,
              () => widget.onAcceptIndex(index),
              (hovered) {
                if (hovered) {
                  widget.onHighlightChanged?.call(index);
                }
              },
            ),
          );
    final body = isGlass
        ? ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: widget.width ?? 320,
              maxHeight: 280,
            ),
            child: LiquidGlassSurface(
              borderRadius: 14,
              tintColor:
                  isDark ? const Color(0xC8181E27) : const Color(0xD2FFFFFF),
              shadows: isDark
                  ? DesktopDarkLiquidGlassTokens.floatingPillShadow
                  : DesktopLiquidGlassTokens.floatingPillShadow,
              child: Material(
                type: MaterialType.transparency,
                child: listContent,
              ),
            ),
          )
        : Material(
            color: Colors.transparent,
            child: Container(
              constraints: BoxConstraints(
                maxWidth: widget.width ?? 320,
                maxHeight: 280,
              ),
              decoration: BoxDecoration(
                color: surface,
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: hairline),
                boxShadow: <BoxShadow>[
                  BoxShadow(
                    color: shadow,
                    blurRadius: 18,
                    offset: const Offset(0, 6),
                  ),
                ],
              ),
              child: listContent,
            ),
          );
    if (!widget.autofocus) {
      // 受控模式：不挂 Focus / 不抢焦点，键盘交互由正文编辑区转发。
      return body;
    }
    return Focus(
      autofocus: true,
      focusNode: _focusNode,
      onKeyEvent: _handleKey,
      child: body,
    );
  }
}

class _EmptyBody extends StatelessWidget {
  const _EmptyBody({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      child: Text(
        message,
        style: DesktopText.meta(context),
      ),
    );
  }
}

// ── 标签行 ──────────────────────────────────────────────────────────────────

class _TagRow extends StatelessWidget {
  const _TagRow({
    required this.suggestion,
    required this.selected,
    required this.onTap,
    required this.onHover,
  });

  final TagSuggestion suggestion;
  final bool selected;
  final VoidCallback onTap;
  final ValueChanged<bool> onHover;

  @override
  Widget build(BuildContext context) {
    final accent = DesktopTokens.accent(context);
    final hover = DesktopTokens.hover(context);
    final wash = DesktopTokens.selectedWash(context);
    final muted = DesktopTokens.muted(context);
    return Semantics(
      button: true,
      label: '#${suggestion.fullPath}',
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          onHover: onHover,
          hoverColor: hover,
          borderRadius: BorderRadius.circular(6),
          child: Container(
            decoration: BoxDecoration(
              color: selected ? wash : Colors.transparent,
              borderRadius: BorderRadius.circular(6),
            ),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
            child: Row(
              children: [
                Container(
                  width: 2,
                  height: 16,
                  color: selected ? accent : Colors.transparent,
                ),
                const SizedBox(width: 8),
                SettingsIcon(
                  SettingsGlyph.tag,
                  size: 15,
                  color: DesktopTokens.icon(context),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: _HighlightedLabel(
                    text: suggestion.label,
                    fullPath: suggestion.fullPath,
                    matchedIndexes: suggestion.matchedIndexes,
                  ),
                ),
                if (suggestion.depth > 0) ...[
                  const SizedBox(width: 8),
                  Flexible(
                    child: Text(
                      suggestion.fullPath,
                      style: DesktopText.meta(context).copyWith(color: muted),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 标签名：命中片段以强调色高亮。
class _HighlightedLabel extends StatelessWidget {
  const _HighlightedLabel({
    required this.text,
    required this.fullPath,
    required this.matchedIndexes,
  });

  final String text;
  final String fullPath;
  final List<int> matchedIndexes;

  @override
  Widget build(BuildContext context) {
    final accent = DesktopTokens.accent(context);
    final base =
        Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.86);
    if (text.isEmpty || matchedIndexes.isEmpty) {
      return Text(
        text,
        style: TextStyle(color: base, fontWeight: FontWeight.w400),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      );
    }
    final highlight = matchedIndexes.toSet();
    final baseStyle = TextStyle(color: base, fontWeight: FontWeight.w400);
    final hitStyle = TextStyle(color: accent, fontWeight: FontWeight.w600);
    // 命中下标指向 fullPath；仅当下标落在末级标签段内时才高亮对应字符，连续同态合并为单段。
    final prefixLength = fullPath.length - text.length;
    final spans = <TextSpan>[];
    var runStart = 0;
    var runHit = highlight.contains(prefixLength);
    for (var i = 1; i <= text.length; i++) {
      final isHit = i < text.length && highlight.contains(prefixLength + i);
      if (i == text.length || isHit != runHit) {
        spans.add(
          TextSpan(
            text: text.substring(runStart, i),
            style: runHit ? hitStyle : baseStyle,
          ),
        );
        runStart = i;
        runHit = isHit;
      }
    }
    return Text.rich(
      TextSpan(children: spans),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );
  }
}

// ── 命令行 ──────────────────────────────────────────────────────────────────

class _SlashRow extends StatelessWidget {
  const _SlashRow({
    required this.command,
    required this.selected,
    required this.onTap,
    required this.onHover,
  });

  final SlashCommand command;
  final bool selected;
  final VoidCallback onTap;
  final ValueChanged<bool> onHover;

  @override
  Widget build(BuildContext context) {
    final accent = DesktopTokens.accent(context);
    final hover = DesktopTokens.hover(context);
    final wash = DesktopTokens.selectedWash(context);
    final muted = DesktopTokens.muted(context);
    return Semantics(
      button: true,
      label: command.label,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          onHover: onHover,
          hoverColor: hover,
          borderRadius: BorderRadius.circular(6),
          child: Container(
            decoration: BoxDecoration(
              color: selected ? wash : Colors.transparent,
              borderRadius: BorderRadius.circular(6),
            ),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
            child: Row(
              children: [
                Container(
                  width: 2,
                  height: 16,
                  color: selected ? accent : Colors.transparent,
                ),
                const SizedBox(width: 8),
                SettingsIcon(
                  command.glyph,
                  size: 16,
                  color: DesktopTokens.icon(context),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    command.label,
                    style: DesktopText.navItem(context, selected: selected),
                  ),
                ),
                Text(
                  command.hint,
                  style: DesktopText.meta(context).copyWith(color: muted),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
