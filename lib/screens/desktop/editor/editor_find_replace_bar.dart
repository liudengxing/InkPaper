/// WP-06 文内查找与替换条（纸本浮条）。
///
/// 对外接口：
/// - FindReplaceEngine：纯查找 / 替换 / 循环定位逻辑，可独立单测。
///   - 构造参数：`text` 正文、`pattern` 搜索词、`caseSensitive`、`wholeWord`；
///   - `matches` 为非重叠匹配区间（TextRange 列表），`currentIndex` 当前下标（无匹配为 -1）；
///   - `next()` / `previous()` / `goTo(index)` 循环定位；
///   - `replaceCurrent(replacement)` / `replaceAll(replacement)` 返回 FindReplaceResult。
/// - EditorFindReplaceBar：纸本浮条组件，由宿主定位到编辑区右上角。
///   - 接收编辑器 TextEditingController；匹配变化时通过 onCurrentMatch 回传当前区间；
///   - 替换结果通过 onReplaceApplied 回传，由宿主写回编辑器；关闭走 onClose；
///   - `Esc` 关闭浮条，`Ctrl+H` 展开 / 收起替换行；不依赖 AppProvider 或 Shell 私有状态。
library;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:inkpaper/screens/desktop/desktop_liquid_glass.dart';
import 'package:inkpaper/screens/desktop/desktop_style.dart';
import 'package:inkpaper/widgets/settings_icons.dart';
import 'package:inkpaper/widgets/settings_kit.dart';

/// 一次替换操作的结果：新文本、新选区与替换条数。
@immutable
class FindReplaceResult {
  const FindReplaceResult({
    required this.text,
    required this.selection,
    required this.replacedCount,
  });

  final String text;
  final TextSelection selection;
  final int replacedCount;
}

/// 文内查找 / 替换纯逻辑引擎。
///
/// 搜索词按字面量处理（正则特殊字符不参与正则语法）；匹配非重叠；
/// `wholeWord` 仅按 ASCII 单词字符边界过滤。
class FindReplaceEngine {
  FindReplaceEngine({
    required String text,
    required String pattern,
    bool caseSensitive = false,
    bool wholeWord = false,
  })  : _text = text,
        matches = _computeMatches(text, pattern, caseSensitive, wholeWord),
        currentIndex = 0 {
    if (matches.isEmpty) {
      currentIndex = -1;
    }
  }

  final String _text;

  /// 全部匹配区间（非重叠），按出现顺序排列。
  final List<TextRange> matches;

  /// 当前匹配下标；无匹配时为 -1。
  int currentIndex;

  /// 当前匹配区间；无匹配时为 `null`。
  TextRange? get currentMatch =>
      currentIndex < 0 || currentIndex >= matches.length
          ? null
          : matches[currentIndex];

  /// 定位到下一个匹配；末尾循环回到开头。无匹配时保持 -1。
  void next() {
    if (matches.isEmpty) {
      currentIndex = -1;
      return;
    }
    currentIndex = (currentIndex + 1) % matches.length;
  }

  /// 定位到上一个匹配；开头循环回到末尾。无匹配时保持 -1。
  void previous() {
    if (matches.isEmpty) {
      currentIndex = -1;
      return;
    }
    currentIndex = (currentIndex - 1 + matches.length) % matches.length;
  }

  /// 定位到指定下标；越界时回退为 -1。
  void goTo(int index) {
    if (index < 0 || index >= matches.length) {
      currentIndex = -1;
      return;
    }
    currentIndex = index;
  }

  /// 替换当前匹配；无匹配时原样返回，`replacedCount` 为 0。
  FindReplaceResult replaceCurrent(String replacement) {
    final match = currentMatch;
    if (match == null) {
      return FindReplaceResult(
        text: _text,
        selection: TextSelection.collapsed(offset: _text.length),
        replacedCount: 0,
      );
    }
    final newText = _text.replaceRange(match.start, match.end, replacement);
    return FindReplaceResult(
      text: newText,
      selection: TextSelection.collapsed(offset: match.start),
      replacedCount: 1,
    );
  }

  /// 替换全部匹配；O(n) 单次线性拼装，返回替换后的文本，选区落在首个替换处。
  FindReplaceResult replaceAll(String replacement) {
    if (matches.isEmpty) {
      return FindReplaceResult(
        text: _text,
        selection: const TextSelection.collapsed(offset: 0),
        replacedCount: 0,
      );
    }
    final buffer = StringBuffer();
    var cursor = 0;
    for (final match in matches) {
      buffer
        ..write(_text.substring(cursor, match.start))
        ..write(replacement);
      cursor = match.end;
    }
    buffer.write(_text.substring(cursor));
    return FindReplaceResult(
      text: buffer.toString(),
      selection: TextSelection.collapsed(offset: matches.first.start),
      replacedCount: matches.length,
    );
  }

  static List<TextRange> _computeMatches(
    String text,
    String pattern,
    bool caseSensitive,
    bool wholeWord,
  ) {
    if (pattern.isEmpty) {
      return const <TextRange>[];
    }
    final regex = RegExp(
      RegExp.escape(pattern),
      caseSensitive: caseSensitive,
      multiLine: true,
    );
    final result = <TextRange>[];
    for (final match in regex.allMatches(text)) {
      if (wholeWord && !_isWholeWord(text, match.start, match.end)) {
        continue;
      }
      result.add(TextRange(start: match.start, end: match.end));
    }
    return result;
  }

  static bool _isAsciiWordCodeUnit(int code) =>
      (code >= 0x41 && code <= 0x5A) ||
      (code >= 0x61 && code <= 0x7A) ||
      (code >= 0x30 && code <= 0x39) ||
      code == 0x5F;

  static bool _isWholeWord(String text, int start, int end) {
    final prevIsWord =
        start > 0 && _isAsciiWordCodeUnit(text.codeUnitAt(start - 1));
    final nextIsWord =
        end < text.length && _isAsciiWordCodeUnit(text.codeUnitAt(end));
    return !prevIsWord && !nextIsWord;
  }
}

/// 查找 / 替换纸本浮条。
class EditorFindReplaceBar extends StatefulWidget {
  const EditorFindReplaceBar({
    required this.controller,
    this.onCurrentMatch,
    this.onReplaceApplied,
    this.onClose,
    this.initiallyShowReplace = false,
    this.caseSensitive = false,
    super.key,
  });

  /// 编辑器正文控制器；浮条监听其文本变化重建匹配。
  final TextEditingController controller;

  /// 当前匹配区间变化时回调（无匹配回传 `null`）。
  final ValueChanged<TextRange?>? onCurrentMatch;

  /// 替换 / 全部替换完成后回调新文本与选区，由宿主写回编辑器。
  final ValueChanged<FindReplaceResult>? onReplaceApplied;

  /// 关闭浮条回调（`Esc` 或点关闭按钮）。
  final VoidCallback? onClose;

  /// 初始是否展开替换行（`Ctrl+H` 可在浮条内切换）。
  final bool initiallyShowReplace;

  /// 是否区分大小写。
  final bool caseSensitive;

  @override
  State<EditorFindReplaceBar> createState() => _EditorFindReplaceBarState();
}

class _EditorFindReplaceBarState extends State<EditorFindReplaceBar> {
  late final TextEditingController _searchController;
  late final TextEditingController _replaceController;
  late final FocusNode _barFocus;
  late final FocusNode _searchFocus;
  late FindReplaceEngine _engine;
  late bool _showReplace;
  late String _lastText;

  @override
  void initState() {
    super.initState();
    _searchController = TextEditingController();
    _replaceController = TextEditingController();
    _barFocus = FocusNode();
    _searchFocus = FocusNode();
    _showReplace = widget.initiallyShowReplace;
    _lastText = widget.controller.text;
    _engine = FindReplaceEngine(text: _lastText, pattern: '');
    widget.controller.addListener(_onTextChanged);
    _searchController.addListener(_onSearchChanged);
  }

  @override
  void didUpdateWidget(covariant EditorFindReplaceBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_onTextChanged);
      widget.controller.addListener(_onTextChanged);
      _lastText = widget.controller.text;
      _rebuild();
    } else if (oldWidget.caseSensitive != widget.caseSensitive) {
      _rebuild();
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onTextChanged);
    _searchController.removeListener(_onSearchChanged);
    _searchController.dispose();
    _replaceController.dispose();
    _searchFocus.dispose();
    _barFocus.dispose();
    super.dispose();
  }

  void _onTextChanged() {
    final text = widget.controller.text;
    if (text == _lastText) {
      return;
    }
    _lastText = text;
    _rebuild();
  }

  void _onSearchChanged() => _rebuild();

  void _rebuild() {
    if (!mounted) {
      return;
    }
    _lastText = widget.controller.text;
    setState(() {
      _engine = FindReplaceEngine(
        text: _lastText,
        pattern: _searchController.text,
        caseSensitive: widget.caseSensitive,
      );
    });
    widget.onCurrentMatch?.call(_engine.currentMatch);
  }

  void _next() {
    _engine.next();
    setState(() {});
    widget.onCurrentMatch?.call(_engine.currentMatch);
  }

  void _previous() {
    _engine.previous();
    setState(() {});
    widget.onCurrentMatch?.call(_engine.currentMatch);
  }

  void _replaceCurrent() {
    final result = _engine.replaceCurrent(_replaceController.text);
    final before = _lastText;
    widget.onReplaceApplied?.call(result);
    if (_lastText == before) {
      _rebuild();
    }
  }

  void _replaceAll() {
    final result = _engine.replaceAll(_replaceController.text);
    final before = _lastText;
    widget.onReplaceApplied?.call(result);
    if (_lastText == before) {
      _rebuild();
    }
  }

  KeyEventResult _onKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    final keyboard = HardwareKeyboard.instance;
    final ctrl = keyboard.isControlPressed || keyboard.isMetaPressed;
    final shift = keyboard.isShiftPressed;

    if (key == LogicalKeyboardKey.escape) {
      widget.onClose?.call();
      return KeyEventResult.handled;
    }
    if (ctrl && key == LogicalKeyboardKey.keyH) {
      setState(() => _showReplace = !_showReplace);
      return KeyEventResult.handled;
    }
    if (ctrl && key == LogicalKeyboardKey.keyG) {
      if (shift) {
        _previous();
      } else {
        _next();
      }
      return KeyEventResult.handled;
    }
    if (!ctrl &&
        !keyboard.isAltPressed &&
        _searchFocus.hasFocus &&
        (key == LogicalKeyboardKey.enter ||
            key == LogicalKeyboardKey.numpadEnter)) {
      if (shift) {
        _previous();
      } else {
        _next();
      }
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isGlass = DesktopTokens.isLiquidGlass(context);
    final inner = Padding(
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          _buildSearchRow(context),
          if (_showReplace) _buildReplaceRow(context),
        ],
      ),
    );
    return Focus(
      focusNode: _barFocus,
      onKeyEvent: _onKeyEvent,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: isGlass
            ? LiquidGlassSurface(
                borderRadius: DesktopLiquidGlassTokens.menuRadius,
                enableBevelLensing: true,
                tintColor: DesktopTokens.elevatedSurface(context),
                shadows: DesktopTokens.elevatedShadow(context),
                child: inner,
              )
            : DecoratedBox(
                decoration: BoxDecoration(
                  color: scheme.surface,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: SettingsPalette.divider(context)),
                  boxShadow: <BoxShadow>[
                    BoxShadow(
                      color: scheme.onSurface.withValues(alpha: 0.10),
                      blurRadius: 20,
                      offset: const Offset(0, 4),
                    ),
                  ],
                ),
                child: inner,
              ),
      ),
    );
  }

  Widget _buildSearchRow(BuildContext context) {
    final total = _engine.matches.length;
    final current = _engine.currentIndex < 0 ? 0 : _engine.currentIndex + 1;
    return Row(
      children: <Widget>[
        Expanded(
          child: _BarField(
            key: const Key('editor-find-field'),
            controller: _searchController,
            focusNode: _searchFocus,
            hint: '查找',
            autofocus: true,
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: Text(
            total == 0 ? '0/0' : '$current/$total',
            style: DesktopText.rowMeta(context).copyWith(
              fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
            ),
          ),
        ),
        _BarIconButton(
          tooltip: '上一个 (Ctrl+Shift+G)',
          glyph: SettingsGlyph.arrowUp,
          onTap: _previous,
        ),
        _BarIconButton(
          tooltip: '下一个 (Ctrl+G)',
          glyph: SettingsGlyph.arrowDown,
          onTap: _next,
        ),
        _BarIconButton(
          tooltip: '关闭 (Esc)',
          glyph: SettingsGlyph.close,
          onTap: () => widget.onClose?.call(),
        ),
      ],
    );
  }

  Widget _buildReplaceRow(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Row(
        children: <Widget>[
          Expanded(
            child: _BarField(
              key: const Key('editor-replace-field'),
              controller: _replaceController,
              hint: '替换为',
            ),
          ),
          const SizedBox(width: 8),
          _BarTextButton(
            label: '替换',
            tooltip: '替换当前匹配',
            onTap: _replaceCurrent,
          ),
          const SizedBox(width: 4),
          _BarTextButton(
            label: '全部替换',
            tooltip: '替换全部匹配',
            onTap: _replaceAll,
          ),
        ],
      ),
    );
  }
}

/// 浮条内的紧凑输入框：`filled:false`、无蓝焦点框、悬停不变灰。
class _BarField extends StatelessWidget {
  const _BarField({
    required this.controller,
    required this.hint,
    this.focusNode,
    this.autofocus = false,
    super.key,
  });

  final TextEditingController controller;
  final FocusNode? focusNode;
  final String hint;
  final bool autofocus;

  @override
  Widget build(BuildContext context) {
    return TextField(
      controller: controller,
      focusNode: focusNode,
      autofocus: autofocus,
      style: DesktopText.meta(context),
      cursorColor: DesktopTokens.accent(context),
      decoration: InputDecoration(
        isDense: true,
        filled: false,
        hoverColor: Colors.transparent,
        border: InputBorder.none,
        focusedBorder: InputBorder.none,
        hintText: hint,
        hintStyle: TextStyle(
          fontSize: 12.5,
          color: SettingsPalette.chevron(context),
        ),
        contentPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
      ),
    );
  }
}

/// 浮条内的线框图标按钮：点击光标 + 悬停反馈 + tooltip。
class _BarIconButton extends StatelessWidget {
  const _BarIconButton({
    required this.tooltip,
    required this.glyph,
    required this.onTap,
  });

  final String tooltip;
  final SettingsGlyph glyph;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      waitDuration: const Duration(milliseconds: 450),
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: Semantics(
          button: true,
          label: tooltip,
          child: Material(
            color: Colors.transparent,
            borderRadius: BorderRadius.circular(6),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: onTap,
              hoverColor: DesktopTokens.hover(context),
              borderRadius: BorderRadius.circular(6),
              child: SizedBox(
                width: 30,
                height: 28,
                child: Center(
                  child: SettingsIcon(
                    glyph,
                    size: 16,
                    color: SettingsPalette.icon(context),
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

/// 浮条内的文字动作按钮（替换 / 全部替换）。
class _BarTextButton extends StatelessWidget {
  const _BarTextButton({
    required this.label,
    required this.tooltip,
    required this.onTap,
  });

  final String label;
  final String tooltip;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      waitDuration: const Duration(milliseconds: 450),
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: Semantics(
          button: true,
          label: tooltip,
          child: Material(
            color: Colors.transparent,
            borderRadius: BorderRadius.circular(6),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: onTap,
              hoverColor: DesktopTokens.hover(context),
              borderRadius: BorderRadius.circular(6),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                child: Text(
                  label,
                  style: DesktopText.meta(context).copyWith(
                    fontWeight: FontWeight.w500,
                    color: SettingsPalette.accent(context),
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
