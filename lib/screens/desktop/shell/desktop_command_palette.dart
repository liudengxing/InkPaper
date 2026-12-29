// ============================================================================
// WP-08 · 全局命令面板（Ctrl+K / Ctrl+P）
//
// 对外接口：
//   - 数据模型：[DesktopPaletteNote] / [DesktopPaletteTag] /
//     [DesktopPaletteCommand] / [DesktopCommandPaletteData]
//   - 纯函数：[fuzzyMatchScore]、[flattenDesktopPaletteData]、
//     [filterDesktopPaletteEntries]
//   - 内置命令工厂：[buildDesktopDefaultCommands]（禅模式条目仅占位，不接 shell）
//   - 组件：[DesktopCommandPalette]；打开函数：[showDesktopCommandPalette]
//
// 纯组件 + 回调注入：不依赖 AppProvider / shell 私有状态，笔记 / 标签 / 命令
// 全部由装配层通过 [DesktopCommandPaletteData] 传入。
// ============================================================================

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:inkpaper/screens/desktop/desktop_liquid_glass.dart';
import 'package:inkpaper/screens/desktop/desktop_style.dart';
import 'package:inkpaper/widgets/settings_icons.dart';
import 'package:inkpaper/widgets/settings_kit.dart';

// ───────────────────────────────────────────────────────────────────────────
// 数据模型
// ───────────────────────────────────────────────────────────────────────────

/// 面板条目种类（用于分组与键盘导航）。
enum DesktopPaletteKind { note, tag, command }

/// 笔记条目（跳转任意笔记）。
class DesktopPaletteNote {
  const DesktopPaletteNote({
    required this.id,
    required this.title,
    this.firstTag,
    this.tags = const <String>[],
  });

  final String id;
  final String title;
  final String? firstTag;
  final List<String> tags;
}

/// 标签条目（切换标签筛选）。
class DesktopPaletteTag {
  const DesktopPaletteTag({required this.tag, this.count});

  final String tag;
  final int? count;
}

/// 内置命令条目。[onInvoke] 可空：占位命令（如禅模式在未接 shell 前）展示但
/// 不动作；动作由装配层注入。
class DesktopPaletteCommand {
  const DesktopPaletteCommand({
    required this.id,
    required this.label,
    this.shortcut,
    this.glyph,
    this.group,
    this.onInvoke,
  });

  final String id;
  final String label;

  /// 键帽提示原文，空格分段渲染为多枚键帽，如 `Ctrl N` / `Ctrl Shift Z`。
  final String? shortcut;
  final SettingsGlyph? glyph;
  final String? group;
  final Future<void> Function()? onInvoke;
}

/// 面板整体数据（笔记 / 标签 / 命令三路注入）。
class DesktopCommandPaletteData {
  const DesktopCommandPaletteData({
    this.notes = const <DesktopPaletteNote>[],
    this.tags = const <DesktopPaletteTag>[],
    this.commands = const <DesktopPaletteCommand>[],
  });

  final List<DesktopPaletteNote> notes;
  final List<DesktopPaletteTag> tags;
  final List<DesktopPaletteCommand> commands;
}

/// 扁平后的统一条目（跨组连续键盘导航用）。
class DesktopPaletteEntry {
  const DesktopPaletteEntry._({
    required this.kind,
    this.note,
    this.tag,
    this.command,
  });

  factory DesktopPaletteEntry.note(DesktopPaletteNote note) =>
      DesktopPaletteEntry._(kind: DesktopPaletteKind.note, note: note);

  factory DesktopPaletteEntry.tag(DesktopPaletteTag tag) =>
      DesktopPaletteEntry._(kind: DesktopPaletteKind.tag, tag: tag);

  factory DesktopPaletteEntry.command(DesktopPaletteCommand command) =>
      DesktopPaletteEntry._(
        kind: DesktopPaletteKind.command,
        command: command,
      );

  final DesktopPaletteKind kind;
  final DesktopPaletteNote? note;
  final DesktopPaletteTag? tag;
  final DesktopPaletteCommand? command;

  /// 行主标题。
  String get title => switch (kind) {
        DesktopPaletteKind.note => note!.title,
        DesktopPaletteKind.tag => tag!.tag,
        DesktopPaletteKind.command => command!.label,
      };

  /// 行尾快捷键提示（仅命令条目）。
  String? get shortcut => command?.shortcut;

  /// 行首线框图标；笔记 / 标签回落既有语义图标。
  SettingsGlyph get glyph => switch (kind) {
        DesktopPaletteKind.note => SettingsGlyph.editNote,
        DesktopPaletteKind.tag => SettingsGlyph.tag,
        DesktopPaletteKind.command => command?.glyph ?? SettingsGlyph.list,
      };
}

/// 面板关闭 / 执行结果（可选回传给装配层）。
class DesktopCommandPaletteResult {
  const DesktopCommandPaletteResult({
    this.selectedNoteId,
    this.selectedTag,
    this.invokedCommand,
  });

  final String? selectedNoteId;
  final String? selectedTag;
  final DesktopPaletteCommand? invokedCommand;
}

// ───────────────────────────────────────────────────────────────────────────
// 模糊匹配（纯函数，可单测）
// ───────────────────────────────────────────────────────────────────────────

String _normalize(String input) => input.trim().toLowerCase();

/// 命中打分：>0 命中（分数越高越靠前）；`null` 表示未命中。
///
/// * 中文 / 英文子串包含（忽略英文大小写、首尾空白）；
/// * 英文子序列兜底（query 字符按顺序出现在标题中）；
/// * 空 query 由 [filterDesktopPaletteEntries] 直接放行，不走本函数。
int? fuzzyMatchScore(String label, String query) {
  final q = _normalize(query);
  if (q.isEmpty) {
    return 1;
  }
  final text = _normalize(label);
  if (text.isEmpty) {
    return null;
  }

  final index = text.indexOf(q);
  if (index >= 0) {
    return 200 - index;
  }
  if (_isAsciiSubsequence(q, text)) {
    return 100;
  }
  return null;
}

bool _isAsciiSubsequence(String query, String text) {
  var qi = 0;
  for (final code in text.codeUnits) {
    if (qi < query.length && code == query.codeUnitAt(qi)) {
      qi++;
    }
  }
  return qi == query.length;
}

String _stripLeadingHash(String query) {
  final q = query.trim();
  return q.startsWith('#') ? q.substring(1).trim() : q;
}

int? _entryScore(DesktopPaletteEntry entry, String query) {
  final tagQuery = _stripLeadingHash(query);
  switch (entry.kind) {
    case DesktopPaletteKind.note:
      var best = fuzzyMatchScore(entry.note!.title, query);
      if (tagQuery.isNotEmpty) {
        final candidates = <String>[
          if (entry.note!.firstTag != null) entry.note!.firstTag!,
          ...entry.note!.tags,
        ];
        for (final tag in candidates) {
          final score = fuzzyMatchScore(tag, tagQuery);
          if (score != null && (best == null || score > best)) {
            best = score;
          }
        }
      }
      return best;
    case DesktopPaletteKind.tag:
      if (tagQuery.isEmpty) {
        return null;
      }
      return fuzzyMatchScore(entry.tag!.tag, tagQuery);
    case DesktopPaletteKind.command:
      return fuzzyMatchScore(entry.command!.label, query);
  }
}

/// 把三路数据扁平成统一列表（默认顺序：笔记 → 标签 → 命令）。
List<DesktopPaletteEntry> flattenDesktopPaletteData(
  DesktopCommandPaletteData data,
) {
  return <DesktopPaletteEntry>[
    for (final note in data.notes) DesktopPaletteEntry.note(note),
    for (final tag in data.tags) DesktopPaletteEntry.tag(tag),
    for (final command in data.commands) DesktopPaletteEntry.command(command),
  ];
}

/// 按关键词过滤；空 query 返回默认顺序全量列表。
List<DesktopPaletteEntry> filterDesktopPaletteEntries(
  DesktopCommandPaletteData data,
  String query,
) {
  final entries = flattenDesktopPaletteData(data);
  final q = query.trim();
  if (q.isEmpty) {
    return entries;
  }
  final scored = <_ScoredEntry>[];
  for (final entry in entries) {
    final score = _entryScore(entry, q);
    if (score != null) {
      scored.add(_ScoredEntry(entry, score));
    }
  }
  scored.sort((a, b) => b.score.compareTo(a.score));
  return scored.map((item) => item.entry).toList(growable: false);
}

class _ScoredEntry {
  const _ScoredEntry(this.entry, this.score);
  final DesktopPaletteEntry entry;
  final int score;
}

// ───────────────────────────────────────────────────────────────────────────
// 内置命令工厂
// ───────────────────────────────────────────────────────────────────────────

/// 装配层注入的动作；空动作对应「预留占位命令」，条目仍展示但不执行。
///
/// 禅模式条目（[onToggleZenMode]）仅做类型 / 参数占位：本体隐藏左 / 中栏由
/// 壳层控制器接线，本面板不直接访问 shell 状态。
List<DesktopPaletteCommand> buildDesktopDefaultCommands({
  VoidCallback? onNewNote,
  Future<void> Function()? onSyncNow,
  VoidCallback? onToggleTheme,
  VoidCallback? onToggleZenMode,
  VoidCallback? onOpenSettings,
  VoidCallback? onOpenRandomWalk,
  VoidCallback? onOpenAiInsight,
  VoidCallback? onAskNote,
  VoidCallback? onOpenTrash,
  VoidCallback? onOpenTodoCenter,
  VoidCallback? onShowShortcuts,
}) {
  Future<void> Function()? wrapAction(VoidCallback? action) =>
      action == null ? null : () async => action();

  return <DesktopPaletteCommand>[
    DesktopPaletteCommand(
      id: 'new-note',
      label: '新建笔记',
      shortcut: 'Ctrl N',
      glyph: SettingsGlyph.plus,
      onInvoke: wrapAction(onNewNote),
    ),
    DesktopPaletteCommand(
      id: 'sync-now',
      label: '立即同步',
      glyph: SettingsGlyph.refresh,
      onInvoke: onSyncNow,
    ),
    DesktopPaletteCommand(
      id: 'toggle-theme',
      label: '切换深浅色主题',
      glyph: SettingsGlyph.theme,
      onInvoke: wrapAction(onToggleTheme),
    ),
    DesktopPaletteCommand(
      id: 'toggle-zen',
      label: '切换禅模式',
      shortcut: 'Ctrl Shift Z',
      glyph: SettingsGlyph.eyeOff,
      onInvoke: wrapAction(onToggleZenMode),
    ),
    DesktopPaletteCommand(
      id: 'open-settings',
      label: '打开设置',
      glyph: SettingsGlyph.settings,
      onInvoke: wrapAction(onOpenSettings),
    ),
    DesktopPaletteCommand(
      id: 'random-walk',
      label: '随机漫步',
      glyph: SettingsGlyph.shuffle,
      onInvoke: wrapAction(onOpenRandomWalk),
    ),
    DesktopPaletteCommand(
      id: 'ai-insight',
      label: 'AI 洞察',
      glyph: SettingsGlyph.sparkle,
      onInvoke: wrapAction(onOpenAiInsight),
    ),
    DesktopPaletteCommand(
      id: 'ask-note',
      label: '问笔记',
      glyph: SettingsGlyph.chat,
      onInvoke: wrapAction(onAskNote),
    ),
    DesktopPaletteCommand(
      id: 'open-trash',
      label: '最近删除',
      glyph: SettingsGlyph.trash,
      onInvoke: wrapAction(onOpenTrash),
    ),
    DesktopPaletteCommand(
      id: 'open-todo',
      label: '待办中心',
      glyph: SettingsGlyph.checklist,
      onInvoke: wrapAction(onOpenTodoCenter),
    ),
    DesktopPaletteCommand(
      id: 'show-shortcuts',
      label: '快捷键速查表',
      shortcut: 'Ctrl /',
      glyph: SettingsGlyph.help,
      onInvoke: wrapAction(onShowShortcuts),
    ),
  ];
}

// ───────────────────────────────────────────────────────────────────────────
// 面板组件
// ───────────────────────────────────────────────────────────────────────────

const Map<DesktopPaletteKind, String> _groupLabels =
    <DesktopPaletteKind, String>{
  DesktopPaletteKind.note: '笔记',
  DesktopPaletteKind.tag: '标签',
  DesktopPaletteKind.command: '命令',
};

/// 全局命令面板本体：数据 / 回调全部注入，纯键盘 + 鼠标均可操作。
class DesktopCommandPalette extends StatefulWidget {
  const DesktopCommandPalette({
    required this.data,
    this.onSelectNote,
    this.onSelectTag,
    this.onClosed,
    this.initialQuery = '',
    this.focusNode,
    super.key,
  });

  final DesktopCommandPaletteData data;
  final ValueChanged<String>? onSelectNote;
  final ValueChanged<String>? onSelectTag;
  final VoidCallback? onClosed;
  final String initialQuery;
  final FocusNode? focusNode;

  @override
  State<DesktopCommandPalette> createState() => _DesktopCommandPaletteState();
}

sealed class _PaletteDisplayItem {
  const _PaletteDisplayItem();
}

final class _PaletteHeaderItem extends _PaletteDisplayItem {
  const _PaletteHeaderItem(this.label);

  final String label;
}

final class _PaletteEntryItem extends _PaletteDisplayItem {
  const _PaletteEntryItem(this.entry, this.entryIndex);

  final DesktopPaletteEntry entry;
  final int entryIndex;
}

class _DesktopCommandPaletteState extends State<DesktopCommandPalette> {
  static const double _headerHeight = 28;
  static const double _rowHeight = 38;

  late final TextEditingController _controller;
  late final ScrollController _scrollController;
  late FocusNode _focusNode;
  bool _ownsFocusNode = false;

  String _query = '';
  int _selected = 0;
  bool _opening = false;
  bool _closed = false;

  List<DesktopPaletteEntry> _orderedEntries = const <DesktopPaletteEntry>[];
  List<_PaletteDisplayItem> _displayItems = const <_PaletteDisplayItem>[];
  List<double> _entryTopOffsets = const <double>[];

  void _rebuildDisplayModel() {
    final filtered = filterDesktopPaletteEntries(widget.data, _query);
    final ordered = <DesktopPaletteEntry>[];
    final items = <_PaletteDisplayItem>[];
    final offsets = <double>[];
    var y = 0.0;

    for (final kind in DesktopPaletteKind.values) {
      final groupEntries = <DesktopPaletteEntry>[
        for (final entry in filtered)
          if (entry.kind == kind) entry,
      ];
      if (groupEntries.isEmpty) {
        continue;
      }
      items.add(_PaletteHeaderItem(_groupLabels[kind]!));
      y += _headerHeight;
      for (final entry in groupEntries) {
        final idx = ordered.length;
        ordered.add(entry);
        items.add(_PaletteEntryItem(entry, idx));
        offsets.add(y);
        y += _rowHeight;
      }
    }

    _orderedEntries = ordered;
    _displayItems = items;
    _entryTopOffsets = offsets;
    if (_selected >= ordered.length) {
      _selected = ordered.isEmpty ? 0 : ordered.length - 1;
    }
  }

  void _scrollToSelected() {
    if (!_scrollController.hasClients ||
        _selected < 0 ||
        _selected >= _entryTopOffsets.length) {
      return;
    }
    final top = _entryTopOffsets[_selected];
    final bottom = top + _rowHeight;
    final position = _scrollController.position;
    final viewTop = position.pixels;
    final viewBottom = viewTop + position.viewportDimension;
    double? target;
    if (top < viewTop) {
      target = top;
    } else if (bottom > viewBottom) {
      target = bottom - position.viewportDimension;
    }
    if (target != null) {
      final clamped = target.clamp(
        position.minScrollExtent,
        position.maxScrollExtent,
      );
      unawaited(
        _scrollController.animateTo(
          clamped,
          duration: const Duration(milliseconds: 120),
          curve: Curves.easeOutCubic,
        ),
      );
    }
  }

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialQuery);
    _query = widget.initialQuery;
    _scrollController = ScrollController();
    _rebuildDisplayModel();
    if (widget.focusNode != null) {
      _focusNode = widget.focusNode!;
    } else {
      _focusNode = FocusNode();
      _ownsFocusNode = true;
    }
    // 首帧后进入 150ms 淡入 + 98%→100% 微缩放。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        setState(() => _opening = true);
      }
    });
  }

  @override
  void didUpdateWidget(covariant DesktopCommandPalette oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.data, widget.data)) {
      _rebuildDisplayModel();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    _scrollController.dispose();
    if (_ownsFocusNode) {
      _focusNode.dispose();
    }
    super.dispose();
  }

  void _onQueryChanged(String value) {
    setState(() {
      _query = value;
      _selected = 0;
      _rebuildDisplayModel();
    });
    if (_scrollController.hasClients) {
      _scrollController.jumpTo(0);
    }
  }

  void _moveSelection(int delta) {
    final entries = _orderedEntries;
    if (entries.isEmpty) {
      return;
    }
    setState(() {
      _selected = (_selected + delta) % entries.length;
      if (_selected < 0) {
        _selected += entries.length;
      }
    });
    _scrollToSelected();
  }

  Future<void> _invokeCurrent() async {
    final entries = _orderedEntries;
    if (_selected < 0 || _selected >= entries.length) {
      return;
    }
    final entry = entries[_selected];
    switch (entry.kind) {
      case DesktopPaletteKind.note:
        widget.onSelectNote?.call(entry.note!.id);
        break;
      case DesktopPaletteKind.tag:
        widget.onSelectTag?.call(entry.tag!.tag);
        break;
      case DesktopPaletteKind.command:
        await entry.command?.onInvoke?.call();
        break;
    }
    _close();
  }

  void _close() {
    if (_closed) {
      return;
    }
    _closed = true;
    final onClosed = widget.onClosed;
    if (onClosed != null) {
      onClosed();
    } else if (mounted) {
      Navigator.of(context).maybePop();
    }
  }

  KeyEventResult _handleKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) {
      return KeyEventResult.ignored;
    }
    switch (event.logicalKey) {
      case LogicalKeyboardKey.arrowDown:
        _moveSelection(1);
        return KeyEventResult.handled;
      case LogicalKeyboardKey.arrowUp:
        _moveSelection(-1);
        return KeyEventResult.handled;
      case LogicalKeyboardKey.enter:
        unawaited(_invokeCurrent());
        return KeyEventResult.handled;
      case LogicalKeyboardKey.escape:
        _close();
        return KeyEventResult.handled;
      default:
        return KeyEventResult.ignored;
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final accent = DesktopTokens.accent(context);
    final isGlass = DesktopTokens.isLiquidGlass(context);
    final entries = _orderedEntries;
    final topInset = MediaQuery.sizeOf(context).height * 0.14;

    final paletteBody = Focus(
      autofocus: true,
      onKeyEvent: _handleKey,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          _buildSearchField(context),
          if (entries.isEmpty)
            _buildEmptyState(context)
          else
            Flexible(child: _buildList(context, accent)),
        ],
      ),
    );

    return Material(
      type: MaterialType.transparency,
      child: Align(
        alignment: Alignment.topCenter,
        child: Padding(
          padding: EdgeInsets.only(top: topInset, left: 16, right: 16),
          child: TweenAnimationBuilder<double>(
            tween: Tween<double>(begin: 0.98, end: 1),
            duration: const Duration(milliseconds: 150),
            curve: Curves.easeOutCubic,
            builder: (context, scale, child) => Opacity(
              opacity: _opening ? 1 : 0,
              child: Transform.scale(scale: scale, child: child),
            ),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 560, maxHeight: 420),
              child: isGlass
                  ? LiquidGlassSurface(
                      borderRadius: DesktopLiquidGlassTokens.modalRadius,
                      blurSigma: 30,
                      tintColor: DesktopLiquidGlassTokens.elevatedSurface,
                      specularIntensity: 1.15,
                      borderWidth: 1.25,
                      shadows: DesktopLiquidGlassTokens.floatingPillShadow,
                      child: paletteBody,
                    )
                  : DecoratedBox(
                      decoration: BoxDecoration(
                        color: DesktopTokens.elevatedSurface(context),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: SettingsPalette.divider(context),
                        ),
                        boxShadow: <BoxShadow>[
                          BoxShadow(
                            color: colors.onSurface.withValues(alpha: 0.12),
                            blurRadius: 22,
                            offset: const Offset(0, 10),
                          ),
                        ],
                      ),
                      child: paletteBody,
                    ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildSearchField(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
      child: TextField(
        controller: _controller,
        focusNode: _focusNode,
        onChanged: _onQueryChanged,
        textInputAction: TextInputAction.search,
        style: DesktopText.body(context),
        decoration: InputDecoration(
          filled: false,
          border: InputBorder.none,
          enabledBorder: InputBorder.none,
          focusedBorder: InputBorder.none,
          hintText: '搜索或输入命令…',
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

  Widget _buildList(BuildContext context, Color accent) {
    final items = _displayItems;
    return ListView.builder(
      controller: _scrollController,
      shrinkWrap: true,
      padding: const EdgeInsets.only(bottom: 8),
      itemCount: items.length,
      itemBuilder: (context, index) {
        final item = items[index];
        return switch (item) {
          _PaletteHeaderItem() => SizedBox(
              height: _headerHeight,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    item.label,
                    style: DesktopText.sectionLabel(context),
                  ),
                ),
              ),
            ),
          _PaletteEntryItem() =>
            _buildRow(context, item.entry, item.entryIndex, accent),
        };
      },
    );
  }

  Widget _buildRow(
    BuildContext context,
    DesktopPaletteEntry entry,
    int index,
    Color accent,
  ) {
    final selected = index == _selected;
    final iconColor = selected ? accent : DesktopTokens.icon(context);
    return Tooltip(
      message: entry.title,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          mouseCursor: SystemMouseCursors.click,
          onHover: (hovered) {
            if (hovered && _selected != index) {
              setState(() => _selected = index);
            }
          },
          onTap: () {
            _selected = index;
            unawaited(_invokeCurrent());
          },
          child: Container(
            height: _rowHeight,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            decoration: BoxDecoration(
              color: selected
                  ? DesktopTokens.selectedWash(context)
                  : Colors.transparent,
              border: selected
                  ? Border(left: BorderSide(color: accent, width: 2))
                  : null,
            ),
            child: Row(
              children: <Widget>[
                SettingsIcon(entry.glyph, size: 18, color: iconColor),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    entry.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: DesktopText.rowTitle(context, selected: selected),
                  ),
                ),
                if (entry.kind == DesktopPaletteKind.tag &&
                    entry.tag!.count != null)
                  Padding(
                    padding: const EdgeInsets.only(left: 8),
                    child: Text(
                      '${entry.tag!.count}',
                      style: DesktopText.rowMeta(context),
                    ),
                  ),
                if (entry.shortcut != null) ...[
                  const SizedBox(width: 8),
                  _KeycapRow(shortcut: entry.shortcut!),
                ],
              ],
            ),
          ),
        ),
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
          Text('没有匹配的条目', style: DesktopText.body(context)),
          const SizedBox(height: 4),
          Text('按 Esc 关闭面板', style: DesktopText.meta(context)),
        ],
      ),
    );
  }
}

/// 快捷键键帽徽章：11px 等宽字、2×5 内边距、4px 圆角、发丝描边 + onSurface 3% 底。
class _KeycapRow extends StatelessWidget {
  const _KeycapRow({required this.shortcut});

  static final RegExp _whitespace = RegExp(r'\s+');

  final String shortcut;

  @override
  Widget build(BuildContext context) {
    final parts = shortcut.trim().split(_whitespace);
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
                border: Border.all(
                  color: SettingsPalette.divider(context),
                ),
              ),
              child: Text(
                part,
                style: TextStyle(
                  fontSize: 11,
                  height: 1.3,
                  fontFamily: 'monospace',
                  color: foreground,
                ),
              ),
            ),
          ),
      ],
    );
  }
}

/// 打开全局命令面板（覆盖在壳层之上，点击遮罩 / Esc 关闭）。
///
/// [onSelectNote] / [onSelectTag] 为条目选择回调；命令动作已在
/// [DesktopPaletteCommand.onInvoke] 内注入。返回值可空，供装配层记录最后选择。
Future<DesktopCommandPaletteResult?> showDesktopCommandPalette(
  BuildContext context, {
  required DesktopCommandPaletteData data,
  ValueChanged<String>? onSelectNote,
  ValueChanged<String>? onSelectTag,
  String? initialQuery,
}) {
  final skin = DesktopPaperSkinScope.of(context);
  return showDialog<DesktopCommandPaletteResult>(
    context: context,
    barrierColor:
        Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.08),
    builder: (dialogContext) => DesktopPaperSkinScope(
      skin: skin,
      child: DesktopCommandPalette(
        data: data,
        onSelectNote: onSelectNote,
        onSelectTag: onSelectTag,
        initialQuery: initialQuery ?? '',
        onClosed: () => Navigator.of(dialogContext).maybePop(),
      ),
    ),
  );
}
