/// Windows 桌面端单画布 Live Preview 文档流编辑器（Typora / Obsidian 风格）。
///
/// 将纯 Markdown 正文按块切分为有序的 `Text / Image / Rule / Code / Todo`
/// 文档流，同时保持：
/// - 宿主 `widget.controller` 始终持有完整、无损的纯 Markdown 正文；
/// - 各分段控制器按索引复用，确保 CJK 输入法组词与光标不跳动、不丢字；
/// - 宿主快捷键（Ctrl+B/I/K/`/`/E/F/H/J/`=`/`-`/`0`）通过外层
///   `Focus(focusNode: widget.focusNode)` 自然冒泡工作，不重复触发；
/// - 独立图片块原地以自然比例内联渲染（无黑边、无底栏图库堆叠），支持多图网格、
///   键盘选中删除、悬停「编辑源码」与「删除」、点击打开灯箱；
/// - 水平分割线渲染为 `1px` 细线（可点击选中、悬停删除、Backspace/Delete 删除）；
/// - 围栏代码块渲染为圆角代码卡片（顶部语言标签 + 复制 + 删除 + 等宽可编辑代码体）；
/// - 待办行渲染为可点击线框复选框 + 内联可编辑富文本行（回车续行 / 空待办取消前缀 /
///   offset 0 退格取消前缀）。
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:inkpaper/screens/desktop/desktop_style.dart';
import 'package:inkpaper/screens/desktop/desktop_typography.dart';
import 'package:inkpaper/screens/desktop/editor/editor_block_gutter.dart';
import 'package:inkpaper/screens/desktop/editor/live_markdown_blocks.dart';
import 'package:inkpaper/screens/desktop/editor/live_markdown_controller.dart';
import 'package:inkpaper/screens/desktop/editor/markdown_line_ops.dart';
import 'package:inkpaper/utils/attachment_cache.dart';
import 'package:inkpaper/utils/local_file_uri.dart';
import 'package:inkpaper/utils/markdown_fence.dart';
import 'package:inkpaper/widgets/note_image_grid.dart';
import 'package:inkpaper/widgets/settings_icons.dart';

/// 解析桌面端本地图片文件：先查 [AttachmentCache]（覆盖 `images/...` 相对路径与
/// 已缓存的远程附件 `/file/attachments/...`、`/o/r/...`），再回退 `file://` / 绝对路径。
File? resolveDesktopLocalImageFile(String uri) {
  final trimmed = uri.trim();
  if (trimmed.isEmpty) {
    return null;
  }
  final cached = AttachmentCache.instance.fileFor(trimmed);
  if (cached != null) {
    return cached;
  }
  final localPath = localPathFromFileUri(trimmed);
  if (localPath.isEmpty) {
    return null;
  }
  final file = File(localPath);
  return file.existsSync() ? file : null;
}

/// 从 Markdown 正文中解析出的图片引用（跳过围栏代码块）。
class LiveMarkdownImage {
  const LiveMarkdownImage({
    required this.alt,
    required this.uri,
    required this.start,
    required this.end,
    required this.lineNumber,
  });

  final String alt;
  final String uri;
  final int start;
  final int end;
  final int lineNumber;
}

final RegExp _markdownImagePattern = RegExp(
  r'!\[([^\]]*)\]\((?:<([^>\r\n]+)>|([^)\r\n]+))\)',
);

/// 提取正文中所有非围栏代码块内的 Markdown 图片链接及其精确偏移。
List<LiveMarkdownImage> parseLiveMarkdownImages(String content) {
  if (!content.contains('![')) {
    return const <LiveMarkdownImage>[];
  }
  final results = <LiveMarkdownImage>[];
  final lines = content.split('\n');
  final fence = MarkdownFence();
  var lineOffset = 0;

  for (var i = 0; i < lines.length; i++) {
    final line = lines[i];
    final currentLineStart = lineOffset;
    lineOffset += line.length + 1;
    if (fence.consume(line)) {
      continue;
    }
    for (final match in _markdownImagePattern.allMatches(line)) {
      final alt = match.group(1) ?? '';
      final uri = (match.group(2) ?? match.group(3) ?? '').trim();
      if (uri.isEmpty) {
        continue;
      }
      results.add(
        LiveMarkdownImage(
          alt: alt,
          uri: uri,
          start: currentLineStart + match.start,
          end: currentLineStart + match.end,
          lineNumber: i,
        ),
      );
    }
  }
  return results;
}

class _LiveEditorPasteIntent extends Intent {
  const _LiveEditorPasteIntent();
}

enum _EditableKind { text, code, todo }

class _EditableTarget {
  const _EditableTarget(this.kind, this.index);

  final _EditableKind kind;
  final int index;
}

class _SegmentEntry {
  _SegmentEntry({
    required this.controller,
    required this.focusNode,
    required this.blockIndex,
  });

  final LiveMarkdownEditingController controller;
  final FocusNode focusNode;
  final GlobalKey fieldRenderKey = GlobalKey();
  int blockIndex;
  int lastLogicalLine = -1;
  double caretLineTop = 0;
  double caretLineHeight = 26;
  VoidCallback? controllerListener;
  VoidCallback? focusListener;
}

class _CodeBlockEntry {
  _CodeBlockEntry({
    required this.controller,
    required this.focusNode,
    required this.blockIndex,
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  int blockIndex;
  VoidCallback? controllerListener;
  VoidCallback? focusListener;
}

class _TodoBlockEntry {
  _TodoBlockEntry({
    required this.controller,
    required this.focusNode,
    required this.blockIndex,
  });

  final LiveMarkdownEditingController controller;
  final FocusNode focusNode;
  int blockIndex;
  VoidCallback? controllerListener;
  VoidCallback? focusListener;
}

/// 单画布 Live Preview 文档流编辑器组件。
class DesktopLiveEditor extends StatefulWidget {
  const DesktopLiveEditor({
    required this.controller,
    required this.scrollController,
    this.zoom = 1.0,
    this.noteFontFamily,
    this.focusNode,
    this.hintText,
    this.fieldKey,
    this.inputFormatters,
    this.onPasteImage,
    this.onImageTap,
    this.headerWidget,
    this.topPadding = 16,
    super.key,
  });

  static const double _maxContentWidth = 740;

  final TextEditingController controller;
  final ScrollController scrollController;
  final double zoom;
  final String? noteFontFamily;
  final FocusNode? focusNode;
  final String? hintText;
  final Key? fieldKey;
  final List<TextInputFormatter>? inputFormatters;
  final Future<bool> Function()? onPasteImage;
  final ValueChanged<String>? onImageTap;
  final Widget? headerWidget;
  final double topPadding;

  @override
  State<DesktopLiveEditor> createState() => _DesktopLiveEditorState();
}

class _DesktopLiveEditorState extends State<DesktopLiveEditor> {
  final List<_SegmentEntry> _segments = <_SegmentEntry>[];
  final List<_CodeBlockEntry> _codeEntries = <_CodeBlockEntry>[];
  final List<_TodoBlockEntry> _todoEntries = <_TodoBlockEntry>[];
  late final FocusNode _blockSelectionFocusNode;
  FocusNode? _ownedHostFocusNode;

  List<LiveMarkdownBlock> _blocks = const <LiveMarkdownBlock>[];
  List<LiveMarkdownBlock>? _groupedBlocksSource;
  List<LiveRenderItem> _cachedRenderItems = const <LiveRenderItem>[];
  _EditableTarget _activeTarget = const _EditableTarget(_EditableKind.text, 0);
  int? _selectedImageBlockIndex;
  int? _selectedRuleBlockIndex;
  int? _editingImageBlockIndex;
  final ValueNotifier<int?> _hoveredBlockIndexNotifier =
      ValueNotifier<int?>(null);
  bool _menuOpen = false;

  List<LiveRenderItem> _currentRenderItems() {
    if (identical(_groupedBlocksSource, _blocks)) {
      return _cachedRenderItems;
    }
    _groupedBlocksSource = _blocks;
    _cachedRenderItems = groupLiveMarkdownBlocks(_blocks);
    return _cachedRenderItems;
  }

  bool _syncingFromChild = false;
  bool _syncingFromHost = false;
  bool _forwardingHostFocus = false;

  FocusNode get _hostFocusNode =>
      widget.focusNode ?? (_ownedHostFocusNode ??= FocusNode());

  @override
  void initState() {
    super.initState();
    _blockSelectionFocusNode = FocusNode(
      debugLabel: 'desktop-live-block-selection',
      onKeyEvent: _handleSelectedBlockKeyEvent,
    );
    widget.controller.addListener(_handleHostControllerChanged);
    _hostFocusNode.addListener(_handleHostFocusChanged);
    _rebuildBlocksFromHost(requestSelectionFocus: false);
    unawaited(
      AttachmentCache.instance.prepare().then((_) {
        if (mounted) {
          setState(() {});
        }
      }),
    );
  }

  @override
  void didUpdateWidget(covariant DesktopLiveEditor oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_handleHostControllerChanged);
      widget.controller.addListener(_handleHostControllerChanged);
      _editingImageBlockIndex = null;
      _selectedImageBlockIndex = null;
      _selectedRuleBlockIndex = null;
      _rebuildBlocksFromHost(requestSelectionFocus: false);
    }
    if (oldWidget.focusNode != widget.focusNode) {
      (oldWidget.focusNode ?? _ownedHostFocusNode)
          ?.removeListener(_handleHostFocusChanged);
      _hostFocusNode.addListener(_handleHostFocusChanged);
    }
    if (oldWidget.zoom != widget.zoom) {
      final nextZoom = widget.zoom;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) {
          return;
        }
        for (final entry in _segments) {
          entry.controller.zoom = nextZoom;
        }
        for (final entry in _todoEntries) {
          entry.controller.zoom = nextZoom;
        }
      });
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_handleHostControllerChanged);
    (widget.focusNode ?? _ownedHostFocusNode)
        ?.removeListener(_handleHostFocusChanged);
    _blockSelectionFocusNode.dispose();
    for (final entry in _segments) {
      _disposeSegment(entry);
    }
    _segments.clear();
    for (final entry in _codeEntries) {
      _disposeCodeEntry(entry);
    }
    _codeEntries.clear();
    for (final entry in _todoEntries) {
      _disposeTodoEntry(entry);
    }
    _todoEntries.clear();
    _hoveredBlockIndexNotifier.dispose();
    _ownedHostFocusNode?.dispose();
    super.dispose();
  }

  void _disposeSegment(_SegmentEntry entry) {
    if (entry.controllerListener != null) {
      entry.controller.removeListener(entry.controllerListener!);
      entry.controllerListener = null;
    }
    if (entry.focusListener != null) {
      entry.focusNode.removeListener(entry.focusListener!);
      entry.focusListener = null;
    }
    entry.controller.dispose();
    entry.focusNode.dispose();
  }

  void _disposeCodeEntry(_CodeBlockEntry entry) {
    if (entry.controllerListener != null) {
      entry.controller.removeListener(entry.controllerListener!);
      entry.controllerListener = null;
    }
    if (entry.focusListener != null) {
      entry.focusNode.removeListener(entry.focusListener!);
      entry.focusListener = null;
    }
    entry.controller.dispose();
    entry.focusNode.dispose();
  }

  void _disposeTodoEntry(_TodoBlockEntry entry) {
    if (entry.controllerListener != null) {
      entry.controller.removeListener(entry.controllerListener!);
      entry.controllerListener = null;
    }
    if (entry.focusListener != null) {
      entry.focusNode.removeListener(entry.focusListener!);
      entry.focusListener = null;
    }
    entry.controller.dispose();
    entry.focusNode.dispose();
  }

  FocusNode? _focusNodeForTarget(_EditableTarget target) {
    switch (target.kind) {
      case _EditableKind.text:
        if (target.index >= 0 && target.index < _segments.length) {
          return _segments[target.index].focusNode;
        }
      case _EditableKind.code:
        if (target.index >= 0 && target.index < _codeEntries.length) {
          return _codeEntries[target.index].focusNode;
        }
      case _EditableKind.todo:
        if (target.index >= 0 && target.index < _todoEntries.length) {
          return _todoEntries[target.index].focusNode;
        }
    }
    if (_segments.isNotEmpty) {
      return _segments.first.focusNode;
    }
    if (_todoEntries.isNotEmpty) {
      return _todoEntries.first.focusNode;
    }
    if (_codeEntries.isNotEmpty) {
      return _codeEntries.first.focusNode;
    }
    return null;
  }

  void _handleHostFocusChanged() {
    if (_forwardingHostFocus || !mounted) {
      return;
    }
    // 当宿主直接对 widget.focusNode 调用 requestFocus() 时，将主焦点转发到
    // 当前活跃的可编辑块，确保键盘输入与光标立即可用。
    if (_hostFocusNode.hasPrimaryFocus) {
      if (_editingImageBlockIndex != null) {
        return;
      }
      final node = _focusNodeForTarget(_activeTarget);
      if (node != null) {
        _forwardingHostFocus = true;
        node.requestFocus();
        _forwardingHostFocus = false;
      }
    }
  }

  void _handleHostControllerChanged() {
    if (_syncingFromChild || !mounted) {
      return;
    }
    final hadFocus = _hostFocusNode.hasFocus;
    _rebuildBlocksFromHost(
      requestSelectionFocus: hadFocus && _editingImageBlockIndex == null,
    );
    if (mounted) {
      setState(() {});
    }
  }

  int _textSegmentIndexForBlock(int blockIndex) {
    var textIdx = 0;
    for (var i = 0; i < _blocks.length; i++) {
      if (_blocks[i] is LiveTextBlock) {
        if (i == blockIndex) {
          return textIdx;
        }
        textIdx++;
      }
    }
    return -1;
  }

  int _codeIndexForBlock(int blockIndex) {
    var codeIdx = 0;
    for (var i = 0; i < _blocks.length; i++) {
      if (_blocks[i] is LiveCodeBlock) {
        if (i == blockIndex) {
          return codeIdx;
        }
        codeIdx++;
      }
    }
    return -1;
  }

  int _todoIndexForBlock(int blockIndex) {
    var todoIdx = 0;
    for (var i = 0; i < _blocks.length; i++) {
      if (_blocks[i] is LiveTodoBlock) {
        if (i == blockIndex) {
          return todoIdx;
        }
        todoIdx++;
      }
    }
    return -1;
  }

  _EditableTarget? _editableTargetForBlock(int blockIndex) {
    if (blockIndex < 0 || blockIndex >= _blocks.length) {
      return null;
    }
    switch (_blocks[blockIndex]) {
      case LiveTextBlock():
        final idx = _textSegmentIndexForBlock(blockIndex);
        return idx >= 0 ? _EditableTarget(_EditableKind.text, idx) : null;
      case LiveCodeBlock():
        final idx = _codeIndexForBlock(blockIndex);
        return idx >= 0 ? _EditableTarget(_EditableKind.code, idx) : null;
      case LiveTodoBlock():
        final idx = _todoIndexForBlock(blockIndex);
        return idx >= 0 ? _EditableTarget(_EditableKind.todo, idx) : null;
      case LiveImageBlock():
      case LiveRuleBlock():
        return null;
    }
  }

  void _rebuildBlocksFromHost({required bool requestSelectionFocus}) {
    _syncingFromHost = true;
    try {
      final fullText = widget.controller.text;
      final hostSel = widget.controller.selection;
      final nextBlocks = parseLiveMarkdownBlocks(fullText);
      _blocks = nextBlocks;

      final textBlockIndices = <int>[];
      final codeBlockIndices = <int>[];
      final todoBlockIndices = <int>[];
      for (var i = 0; i < nextBlocks.length; i++) {
        switch (nextBlocks[i]) {
          case LiveTextBlock():
            textBlockIndices.add(i);
          case LiveCodeBlock():
            codeBlockIndices.add(i);
          case LiveTodoBlock():
            todoBlockIndices.add(i);
          case LiveImageBlock():
          case LiveRuleBlock():
            break;
        }
      }

      // 复用已有控制器与 FocusNode，仅在增多时创建、减少时销毁。
      while (_segments.length < textBlockIndices.length) {
        final segIdx = _segments.length;
        final controller = LiveMarkdownEditingController(zoom: widget.zoom);
        final focusNode = FocusNode(
          debugLabel: 'desktop-live-segment-$segIdx',
          onKeyEvent: (node, event) =>
              _handleSegmentKeyEvent(segIdx, node, event),
        );
        final entry = _SegmentEntry(
          controller: controller,
          focusNode: focusNode,
          blockIndex: textBlockIndices[segIdx],
        );
        entry.controllerListener = () => _handleSegmentChanged(segIdx);
        entry.focusListener = () => _handleSegmentFocusChanged(segIdx);
        controller.addListener(entry.controllerListener!);
        focusNode.addListener(entry.focusListener!);
        _segments.add(entry);
      }
      while (_segments.length > textBlockIndices.length) {
        _disposeSegment(_segments.removeLast());
      }

      while (_codeEntries.length < codeBlockIndices.length) {
        final codeIdx = _codeEntries.length;
        final controller = TextEditingController();
        final focusNode = FocusNode(
          debugLabel: 'desktop-live-code-$codeIdx',
          onKeyEvent: (node, event) =>
              _handleCodeKeyEvent(codeIdx, node, event),
        );
        final entry = _CodeBlockEntry(
          controller: controller,
          focusNode: focusNode,
          blockIndex: codeBlockIndices[codeIdx],
        );
        entry.controllerListener = () => _handleCodeChanged(codeIdx);
        entry.focusListener = () => _handleCodeFocusChanged(codeIdx);
        controller.addListener(entry.controllerListener!);
        focusNode.addListener(entry.focusListener!);
        _codeEntries.add(entry);
      }
      while (_codeEntries.length > codeBlockIndices.length) {
        _disposeCodeEntry(_codeEntries.removeLast());
      }

      while (_todoEntries.length < todoBlockIndices.length) {
        final todoIdx = _todoEntries.length;
        final controller = LiveMarkdownEditingController(zoom: widget.zoom);
        final focusNode = FocusNode(
          debugLabel: 'desktop-live-todo-$todoIdx',
          onKeyEvent: (node, event) =>
              _handleTodoKeyEvent(todoIdx, node, event),
        );
        final entry = _TodoBlockEntry(
          controller: controller,
          focusNode: focusNode,
          blockIndex: todoBlockIndices[todoIdx],
        );
        entry.controllerListener = () => _handleTodoChanged(todoIdx);
        entry.focusListener = () => _handleTodoFocusChanged(todoIdx);
        controller.addListener(entry.controllerListener!);
        focusNode.addListener(entry.focusListener!);
        _todoEntries.add(entry);
      }
      while (_todoEntries.length > todoBlockIndices.length) {
        _disposeTodoEntry(_todoEntries.removeLast());
      }

      // 计算宿主光标落在哪个可编辑块内。
      _EditableTarget? target;
      TextSelection? targetLocalSelection;
      if (hostSel.isValid) {
        final extent = hostSel.extentOffset.clamp(0, fullText.length);
        for (var i = 0; i < nextBlocks.length; i++) {
          final block = nextBlocks[i];
          if (extent >= block.start && extent <= block.end) {
            switch (block) {
              case LiveTextBlock():
                final segIdx = textBlockIndices.indexOf(i);
                target = _EditableTarget(_EditableKind.text, segIdx);
                targetLocalSelection = TextSelection(
                  baseOffset: (hostSel.baseOffset - block.start)
                      .clamp(0, block.text.length),
                  extentOffset: (hostSel.extentOffset - block.start)
                      .clamp(0, block.text.length),
                );
              case LiveCodeBlock():
                final codeIdx = codeBlockIndices.indexOf(i);
                target = _EditableTarget(_EditableKind.code, codeIdx);
                final bodyStart = block.bodyStart;
                targetLocalSelection = TextSelection(
                  baseOffset: (hostSel.baseOffset - bodyStart)
                      .clamp(0, block.body.length),
                  extentOffset: (hostSel.extentOffset - bodyStart)
                      .clamp(0, block.body.length),
                );
              case LiveTodoBlock():
                final todoIdx = todoBlockIndices.indexOf(i);
                target = _EditableTarget(_EditableKind.todo, todoIdx);
                final textStart = block.textStart;
                targetLocalSelection = TextSelection(
                  baseOffset: (hostSel.baseOffset - textStart)
                      .clamp(0, block.text.length),
                  extentOffset: (hostSel.extentOffset - textStart)
                      .clamp(0, block.text.length),
                );
              case LiveImageBlock():
              case LiveRuleBlock():
                break;
            }
            if (target != null) {
              break;
            }
          }
        }
        // 兜底：若光标越过最后一个块（如末尾非文本块），落到最后一个文本段。
        if (target == null && textBlockIndices.isNotEmpty) {
          final lastSegIdx = textBlockIndices.length - 1;
          final lastBlock =
              nextBlocks[textBlockIndices[lastSegIdx]] as LiveTextBlock;
          target = _EditableTarget(_EditableKind.text, lastSegIdx);
          targetLocalSelection =
              TextSelection.collapsed(offset: lastBlock.text.length);
        }
      }

      for (var segIdx = 0; segIdx < textBlockIndices.length; segIdx++) {
        final blockIdx = textBlockIndices[segIdx];
        final block = nextBlocks[blockIdx] as LiveTextBlock;
        final entry = _segments[segIdx];
        entry.blockIndex = blockIdx;
        final isTarget = target != null &&
            target.kind == _EditableKind.text &&
            target.index == segIdx &&
            targetLocalSelection != null;
        if (entry.controller.text != block.text) {
          entry.controller.value = TextEditingValue(
            text: block.text,
            selection: isTarget
                ? targetLocalSelection
                : TextSelection.collapsed(
                    offset: entry.controller.selection.isValid
                        ? entry.controller.selection.extentOffset
                            .clamp(0, block.text.length)
                        : block.text.length,
                  ),
          );
        } else if (isTarget &&
            entry.controller.selection != targetLocalSelection) {
          entry.controller.selection = targetLocalSelection;
        }
      }

      for (var codeIdx = 0; codeIdx < codeBlockIndices.length; codeIdx++) {
        final blockIdx = codeBlockIndices[codeIdx];
        final block = nextBlocks[blockIdx] as LiveCodeBlock;
        final entry = _codeEntries[codeIdx];
        entry.blockIndex = blockIdx;
        final isTarget = target != null &&
            target.kind == _EditableKind.code &&
            target.index == codeIdx &&
            targetLocalSelection != null;
        if (entry.controller.text != block.body) {
          entry.controller.value = TextEditingValue(
            text: block.body,
            selection: isTarget
                ? targetLocalSelection
                : TextSelection.collapsed(
                    offset: entry.controller.selection.isValid
                        ? entry.controller.selection.extentOffset
                            .clamp(0, block.body.length)
                        : block.body.length,
                  ),
          );
        } else if (isTarget &&
            entry.controller.selection != targetLocalSelection) {
          entry.controller.selection = targetLocalSelection;
        }
      }

      for (var todoIdx = 0; todoIdx < todoBlockIndices.length; todoIdx++) {
        final blockIdx = todoBlockIndices[todoIdx];
        final block = nextBlocks[blockIdx] as LiveTodoBlock;
        final entry = _todoEntries[todoIdx];
        entry.blockIndex = blockIdx;
        final isTarget = target != null &&
            target.kind == _EditableKind.todo &&
            target.index == todoIdx &&
            targetLocalSelection != null;
        if (entry.controller.text != block.text) {
          entry.controller.value = TextEditingValue(
            text: block.text,
            selection: isTarget
                ? targetLocalSelection
                : TextSelection.collapsed(
                    offset: entry.controller.selection.isValid
                        ? entry.controller.selection.extentOffset
                            .clamp(0, block.text.length)
                        : block.text.length,
                  ),
          );
        } else if (isTarget &&
            entry.controller.selection != targetLocalSelection) {
          entry.controller.selection = targetLocalSelection;
        }
      }

      if (_selectedImageBlockIndex != null &&
          (_selectedImageBlockIndex! >= nextBlocks.length ||
              nextBlocks[_selectedImageBlockIndex!] is! LiveImageBlock)) {
        _selectedImageBlockIndex = null;
      }
      if (_selectedRuleBlockIndex != null &&
          (_selectedRuleBlockIndex! >= nextBlocks.length ||
              nextBlocks[_selectedRuleBlockIndex!] is! LiveRuleBlock)) {
        _selectedRuleBlockIndex = null;
      }
      if (_editingImageBlockIndex != null &&
          (_editingImageBlockIndex! >= nextBlocks.length ||
              nextBlocks[_editingImageBlockIndex!] is! LiveImageBlock)) {
        _editingImageBlockIndex = null;
      }

      if (target != null) {
        _activeTarget = target;
        if (requestSelectionFocus) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted ||
                _editingImageBlockIndex != null ||
                _selectedImageBlockIndex != null ||
                _selectedRuleBlockIndex != null) {
              return;
            }
            final node = _focusNodeForTarget(target!);
            if (node != null && !node.hasFocus) {
              node.requestFocus();
            }
          });
        }
      } else {
        _activeTarget = _fallbackActiveTarget();
      }
    } finally {
      _syncingFromHost = false;
    }
  }

  _EditableTarget _fallbackActiveTarget() {
    if (_segments.isNotEmpty) {
      return _EditableTarget(_EditableKind.text, _segments.length - 1);
    }
    if (_todoEntries.isNotEmpty) {
      return _EditableTarget(_EditableKind.todo, _todoEntries.length - 1);
    }
    if (_codeEntries.isNotEmpty) {
      return _EditableTarget(_EditableKind.code, _codeEntries.length - 1);
    }
    return const _EditableTarget(_EditableKind.text, 0);
  }

  // ── 子块焦点与选区镜像 ───────────────────────────────────────────────────

  void _clearBlockSelection() {
    if (_selectedImageBlockIndex != null || _selectedRuleBlockIndex != null) {
      setState(() {
        _selectedImageBlockIndex = null;
        _selectedRuleBlockIndex = null;
      });
    }
  }

  void _handleSegmentFocusChanged(int segIdx) {
    if (!mounted || segIdx < 0 || segIdx >= _segments.length) {
      return;
    }
    if (_segments[segIdx].focusNode.hasFocus) {
      _activeTarget = _EditableTarget(_EditableKind.text, segIdx);
      _clearBlockSelection();
      _mirrorSegmentSelectionToHost(segIdx);
      _scheduleSegmentCaretLineUpdate(segIdx, force: true);
      setState(() {});
    } else if (!_menuOpen) {
      setState(() {});
    }
  }

  void _handleCodeFocusChanged(int codeIdx) {
    if (!mounted || codeIdx < 0 || codeIdx >= _codeEntries.length) {
      return;
    }
    if (_codeEntries[codeIdx].focusNode.hasFocus) {
      _activeTarget = _EditableTarget(_EditableKind.code, codeIdx);
      _clearBlockSelection();
      _mirrorCodeSelectionToHost(codeIdx);
      setState(() {});
    } else if (!_menuOpen) {
      setState(() {});
    }
  }

  void _handleTodoFocusChanged(int todoIdx) {
    if (!mounted || todoIdx < 0 || todoIdx >= _todoEntries.length) {
      return;
    }
    if (_todoEntries[todoIdx].focusNode.hasFocus) {
      _activeTarget = _EditableTarget(_EditableKind.todo, todoIdx);
      _clearBlockSelection();
      _mirrorTodoSelectionToHost(todoIdx);
      setState(() {});
    } else if (!_menuOpen) {
      setState(() {});
    }
  }

  void _mirrorSelectionToHost(int offsetBase, TextSelection localSel) {
    if (_syncingFromHost || !localSel.isValid) {
      return;
    }
    final hostLen = widget.controller.text.length;
    final globalSel = TextSelection(
      baseOffset: (offsetBase + localSel.baseOffset).clamp(0, hostLen),
      extentOffset: (offsetBase + localSel.extentOffset).clamp(0, hostLen),
    );
    if (widget.controller.selection != globalSel) {
      _syncingFromChild = true;
      try {
        widget.controller.selection = globalSel;
      } finally {
        _syncingFromChild = false;
      }
    }
  }

  void _mirrorSegmentSelectionToHost(int segIdx) {
    final entry = _segments[segIdx];
    if (entry.blockIndex < 0 || entry.blockIndex >= _blocks.length) {
      return;
    }
    final block = _blocks[entry.blockIndex];
    if (block is! LiveTextBlock) {
      return;
    }
    _mirrorSelectionToHost(block.start, entry.controller.selection);
  }

  void _mirrorCodeSelectionToHost(int codeIdx) {
    final entry = _codeEntries[codeIdx];
    if (entry.blockIndex < 0 || entry.blockIndex >= _blocks.length) {
      return;
    }
    final block = _blocks[entry.blockIndex];
    if (block is! LiveCodeBlock) {
      return;
    }
    _mirrorSelectionToHost(block.bodyStart, entry.controller.selection);
  }

  void _mirrorTodoSelectionToHost(int todoIdx) {
    final entry = _todoEntries[todoIdx];
    if (entry.blockIndex < 0 || entry.blockIndex >= _blocks.length) {
      return;
    }
    final block = _blocks[entry.blockIndex];
    if (block is! LiveTodoBlock) {
      return;
    }
    _mirrorSelectionToHost(block.textStart, entry.controller.selection);
  }

  // ── 子块内容同步回宿主 Markdown ──────────────────────────────────────────

  static TextRange _translateComposingRange(
    TextRange localComposing,
    int offsetBase,
    int fullLength,
  ) {
    if (!localComposing.isValid || localComposing.isCollapsed) {
      return TextRange.empty;
    }
    final start = (offsetBase + localComposing.start).clamp(0, fullLength);
    final end = (offsetBase + localComposing.end).clamp(start, fullLength);
    return end > start ? TextRange(start: start, end: end) : TextRange.empty;
  }

  void _commitBlockMutation(
    List<LiveMarkdownBlock> updatedBlocks,
    TextSelection globalSel, {
    bool alreadyReindexed = false,
    bool rebuildUi = true,
    TextRange composing = TextRange.empty,
  }) {
    final reindexed = alreadyReindexed
        ? updatedBlocks
        : reindexLiveMarkdownBlocks(updatedBlocks);
    final fullText = joinLiveMarkdownBlocks(reindexed);
    final clampedSel = TextSelection(
      baseOffset: globalSel.baseOffset.clamp(0, fullText.length),
      extentOffset: globalSel.extentOffset.clamp(0, fullText.length),
    );
    _blocks = reindexed;
    _syncingFromChild = true;
    try {
      widget.controller.value = TextEditingValue(
        text: fullText,
        selection: clampedSel,
        composing: composing,
      );
    } finally {
      _syncingFromChild = false;
    }
    if (rebuildUi) {
      setState(() {});
    }
  }

  void _handleSegmentChanged(int segIdx) {
    if (_syncingFromHost ||
        !mounted ||
        segIdx < 0 ||
        segIdx >= _segments.length) {
      return;
    }
    final entry = _segments[segIdx];
    if (entry.blockIndex < 0 || entry.blockIndex >= _blocks.length) {
      return;
    }
    final currentBlock = _blocks[entry.blockIndex];
    if (currentBlock is! LiveTextBlock) {
      return;
    }
    final newText = entry.controller.text;
    final localSel = entry.controller.selection;

    if (newText == currentBlock.text) {
      _mirrorSegmentSelectionToHost(segIdx);
      _scheduleSegmentCaretLineUpdate(segIdx);
      return;
    }

    final nextSynthetic = currentBlock.isSynthetic && newText.isEmpty;
    final needsUiRebuild = nextSynthetic != currentBlock.isSynthetic ||
        (_blocks.length == 1 && currentBlock.text.isEmpty != newText.isEmpty);

    final updatedBlocks = List<LiveMarkdownBlock>.from(_blocks);
    updatedBlocks[entry.blockIndex] = currentBlock.copyWith(
      text: newText,
      isSynthetic: nextSynthetic,
    );
    final reindexed = reindexLiveMarkdownBlocks(updatedBlocks);
    final updatedBlock = reindexed[entry.blockIndex] as LiveTextBlock;
    final globalSel = localSel.isValid
        ? TextSelection(
            baseOffset: updatedBlock.start + localSel.baseOffset,
            extentOffset: updatedBlock.start + localSel.extentOffset,
          )
        : TextSelection.collapsed(offset: updatedBlock.end);
    final composing = entry.controller.value.composing;
    final fullLen = reindexed.isEmpty ? 0 : reindexed.last.end;
    _commitBlockMutation(
      reindexed,
      globalSel,
      alreadyReindexed: true,
      rebuildUi: needsUiRebuild,
      composing: _translateComposingRange(
        composing,
        updatedBlock.start,
        fullLen,
      ),
    );
    _scheduleSegmentCaretLineUpdate(segIdx);

    final isComposing = composing.isValid && !composing.isCollapsed;
    if (!isComposing && _shouldPromoteSegment(newText, localSel)) {
      scheduleMicrotask(() {
        if (!mounted) {
          return;
        }
        final hadFocus = _hostFocusNode.hasFocus;
        _rebuildBlocksFromHost(
          requestSelectionFocus: hadFocus && _editingImageBlockIndex == null,
        );
        if (mounted) {
          setState(() {});
        }
      });
    }
  }

  /// 判断当前文本段是否刚输入成型的块级语法（如 `- [ ] `、`---` 换行、闭合围栏代码块或图片），
  /// 在不打断输入法组词或半成品语法的前提下即时升级为可交互块。
  bool _shouldPromoteSegment(String text, TextSelection localSel) {
    // 廉价字符哨兵：普通正文打字几乎不含任何块级语法标记，直接 O(n) 扫子串短路。
    final mightContainBlock = text.contains('![') ||
        text.contains('```') ||
        text.contains('~~~') ||
        text.contains('---') ||
        text.contains('***') ||
        text.contains('___') ||
        text.contains('[ ]') ||
        text.contains('[x]') ||
        text.contains('[X]');
    if (!mightContainBlock) {
      return false;
    }
    final subBlocks = parseLiveMarkdownBlocks(text);
    if (subBlocks.every((block) => block is LiveTextBlock)) {
      return false;
    }
    final cursor = localSel.isValid
        ? localSel.extentOffset.clamp(0, text.length)
        : text.length;
    for (final block in subBlocks) {
      if (block is LiveTodoBlock &&
          cursor >= block.start &&
          cursor <= block.end &&
          !(block.prefix.endsWith(' ') || block.prefix.endsWith('\t'))) {
        return false;
      }
      if (block is LiveRuleBlock &&
          cursor >= block.start &&
          cursor <= block.end) {
        return false;
      }
    }
    return true;
  }

  void _handleCodeChanged(int codeIdx) {
    if (_syncingFromHost ||
        !mounted ||
        codeIdx < 0 ||
        codeIdx >= _codeEntries.length) {
      return;
    }
    final entry = _codeEntries[codeIdx];
    if (entry.blockIndex < 0 || entry.blockIndex >= _blocks.length) {
      return;
    }
    final currentBlock = _blocks[entry.blockIndex];
    if (currentBlock is! LiveCodeBlock) {
      return;
    }
    final newBody = entry.controller.text;
    final localSel = entry.controller.selection;
    if (newBody == currentBlock.body) {
      _mirrorCodeSelectionToHost(codeIdx);
      return;
    }

    final updatedBlocks = List<LiveMarkdownBlock>.from(_blocks);
    updatedBlocks[entry.blockIndex] = currentBlock.copyWith(
      body: newBody,
      hasBodyLine: true,
    );
    final reindexed = reindexLiveMarkdownBlocks(updatedBlocks);
    final updatedBlock = reindexed[entry.blockIndex] as LiveCodeBlock;
    final globalSel = localSel.isValid
        ? TextSelection(
            baseOffset: updatedBlock.bodyStart + localSel.baseOffset,
            extentOffset: updatedBlock.bodyStart + localSel.extentOffset,
          )
        : TextSelection.collapsed(offset: updatedBlock.bodyEnd);
    final fullLen = reindexed.isEmpty ? 0 : reindexed.last.end;
    _commitBlockMutation(
      reindexed,
      globalSel,
      alreadyReindexed: true,
      rebuildUi: false,
      composing: _translateComposingRange(
        entry.controller.value.composing,
        updatedBlock.bodyStart,
        fullLen,
      ),
    );
  }

  void _handleTodoChanged(int todoIdx) {
    if (_syncingFromHost ||
        !mounted ||
        todoIdx < 0 ||
        todoIdx >= _todoEntries.length) {
      return;
    }
    final entry = _todoEntries[todoIdx];
    if (entry.blockIndex < 0 || entry.blockIndex >= _blocks.length) {
      return;
    }
    final currentBlock = _blocks[entry.blockIndex];
    if (currentBlock is! LiveTodoBlock) {
      return;
    }
    final newText = entry.controller.text;
    final localSel = entry.controller.selection;
    if (newText == currentBlock.text) {
      _mirrorTodoSelectionToHost(todoIdx);
      return;
    }

    final updatedBlocks = List<LiveMarkdownBlock>.from(_blocks);
    updatedBlocks[entry.blockIndex] = currentBlock.copyWith(text: newText);
    final reindexed = reindexLiveMarkdownBlocks(updatedBlocks);
    final updatedBlock = reindexed[entry.blockIndex] as LiveTodoBlock;
    final globalSel = localSel.isValid
        ? TextSelection(
            baseOffset: updatedBlock.textStart + localSel.baseOffset,
            extentOffset: updatedBlock.textStart + localSel.extentOffset,
          )
        : TextSelection.collapsed(offset: updatedBlock.end);
    final fullLen = reindexed.isEmpty ? 0 : reindexed.last.end;
    _commitBlockMutation(
      reindexed,
      globalSel,
      alreadyReindexed: true,
      rebuildUi: false,
      composing: _translateComposingRange(
        entry.controller.value.composing,
        updatedBlock.textStart,
        fullLen,
      ),
    );
  }

  // ── 块级操作：待办勾选 / 回车 / 退格、分割线 / 代码块 / 图片删除 ────────

  void _toggleTodoBlock(int blockIndex) {
    if (blockIndex < 0 || blockIndex >= _blocks.length) {
      return;
    }
    final block = _blocks[blockIndex];
    if (block is! LiveTodoBlock) {
      return;
    }
    final updatedBlocks = List<LiveMarkdownBlock>.from(_blocks);
    updatedBlocks[blockIndex] = block.toggled();
    final hostSel = widget.controller.selection;
    final preserved =
        hostSel.isValid ? hostSel : TextSelection.collapsed(offset: block.end);
    _commitBlockMutation(updatedBlocks, preserved);
  }

  void _splitOrExitTodoAt(int todoIdx) {
    final entry = _todoEntries[todoIdx];
    final blockIndex = entry.blockIndex;
    if (blockIndex < 0 || blockIndex >= _blocks.length) {
      return;
    }
    final block = _blocks[blockIndex];
    if (block is! LiveTodoBlock) {
      return;
    }
    final text = entry.controller.text;
    final sel = entry.controller.selection;
    final start = sel.isValid ? sel.start.clamp(0, text.length) : text.length;
    final end = sel.isValid ? sel.end.clamp(start, text.length) : text.length;

    // 空待办按回车：移除 `- [ ] ` 前缀，还原为普通空行并聚焦。
    if (text.trim().isEmpty) {
      _unwrapTodoPrefix(blockIndex, block, '');
      return;
    }

    final before = text.substring(0, start);
    final after = text.substring(end);
    final newPrefix = '${block.indent}${block.marker} [ ] ';
    final updatedBlocks = List<LiveMarkdownBlock>.from(_blocks);
    updatedBlocks[blockIndex] = block.copyWith(text: before);
    updatedBlocks.insert(
      blockIndex + 1,
      LiveTodoBlock(
        prefix: newPrefix,
        marker: block.marker,
        checked: false,
        text: after,
        start: 0,
        end: 0,
        lineNumber: block.lineNumber + 1,
      ),
    );
    final reindexed = reindexLiveMarkdownBlocks(updatedBlocks);
    final newTodo = reindexed[blockIndex + 1] as LiveTodoBlock;
    final fullText = joinLiveMarkdownBlocks(reindexed);
    widget.controller.value = TextEditingValue(
      text: fullText,
      selection: TextSelection.collapsed(offset: newTodo.textStart),
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        final nextIdx = _todoIndexForBlock(blockIndex + 1);
        if (nextIdx >= 0 && nextIdx < _todoEntries.length) {
          _todoEntries[nextIdx].focusNode.requestFocus();
        }
      }
    });
  }

  void _unwrapTodoPrefix(int blockIndex, LiveTodoBlock block, String text) {
    final fullText = widget.controller.text;
    final safeStart = block.start.clamp(0, fullText.length);
    final safeEnd = block.end.clamp(safeStart, fullText.length);
    final nextText = fullText.replaceRange(safeStart, safeEnd, text);
    widget.controller.value = TextEditingValue(
      text: nextText,
      selection: TextSelection.collapsed(offset: safeStart),
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        final node = _focusNodeForTarget(_activeTarget);
        node?.requestFocus();
      }
    });
  }

  void _removeBlockAt(int blockIndex) {
    if (blockIndex < 0 || blockIndex >= _blocks.length) {
      return;
    }
    final block = _blocks[blockIndex];
    final fullText = widget.controller.text;
    final nextText = removeLiveBlockFromMarkdown(fullText, block);
    final cursor = block.start.clamp(0, nextText.length);
    setState(() {
      _selectedImageBlockIndex = null;
      _selectedRuleBlockIndex = null;
      _editingImageBlockIndex = null;
    });
    widget.controller.value = TextEditingValue(
      text: nextText,
      selection: TextSelection.collapsed(offset: cursor),
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _focusNodeForTarget(_activeTarget)?.requestFocus();
      }
    });
  }

  void _removeImageAtBlock(int blockIndex) => _removeBlockAt(blockIndex);

  void _commitImageSourceEdit(int blockIndex, String rawValue) {
    if (blockIndex < 0 || blockIndex >= _blocks.length) {
      setState(() => _editingImageBlockIndex = null);
      return;
    }
    final block = _blocks[blockIndex];
    if (block is! LiveImageBlock) {
      setState(() => _editingImageBlockIndex = null);
      return;
    }
    final fullText = widget.controller.text;
    final trimmed = rawValue.trimRight();
    final safeStart = block.start.clamp(0, fullText.length);
    final safeEnd = block.end.clamp(safeStart, fullText.length);
    final nextText = fullText.replaceRange(safeStart, safeEnd, trimmed);
    final cursor = (safeStart + trimmed.length).clamp(0, nextText.length);
    setState(() {
      _editingImageBlockIndex = null;
      _selectedImageBlockIndex = null;
    });
    if (nextText != fullText) {
      widget.controller.value = TextEditingValue(
        text: nextText,
        selection: TextSelection.collapsed(offset: cursor),
      );
    }
  }

  // ── 键盘导航（跨块 ArrowUp / ArrowDown、Backspace / Delete 选中删除） ───

  _EditableTarget? _nextEditableAfter(int blockIndex) {
    for (var i = blockIndex + 1; i < _blocks.length; i++) {
      final target = _editableTargetForBlock(i);
      if (target != null) {
        return target;
      }
    }
    return null;
  }

  _EditableTarget? _prevEditableBefore(int blockIndex) {
    for (var i = blockIndex - 1; i >= 0; i--) {
      final target = _editableTargetForBlock(i);
      if (target != null) {
        return target;
      }
    }
    return null;
  }

  void _focusTarget(_EditableTarget target, {required bool atEnd}) {
    _activeTarget = target;
    switch (target.kind) {
      case _EditableKind.text:
        if (target.index >= 0 && target.index < _segments.length) {
          final entry = _segments[target.index];
          final offset = atEnd ? entry.controller.text.length : 0;
          entry.controller.selection = TextSelection.collapsed(offset: offset);
          entry.focusNode.requestFocus();
        }
      case _EditableKind.code:
        if (target.index >= 0 && target.index < _codeEntries.length) {
          final entry = _codeEntries[target.index];
          final offset = atEnd ? entry.controller.text.length : 0;
          entry.controller.selection = TextSelection.collapsed(offset: offset);
          entry.focusNode.requestFocus();
        }
      case _EditableKind.todo:
        if (target.index >= 0 && target.index < _todoEntries.length) {
          final entry = _todoEntries[target.index];
          final offset = atEnd ? entry.controller.text.length : 0;
          entry.controller.selection = TextSelection.collapsed(offset: offset);
          entry.focusNode.requestFocus();
        }
    }
  }

  KeyEventResult _handleSegmentKeyEvent(
    int segIdx,
    FocusNode node,
    KeyEvent event,
  ) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final keyboard = HardwareKeyboard.instance;
    if (keyboard.isControlPressed ||
        keyboard.isMetaPressed ||
        keyboard.isAltPressed) {
      return KeyEventResult.ignored;
    }
    if (segIdx < 0 || segIdx >= _segments.length) {
      return KeyEventResult.ignored;
    }
    final entry = _segments[segIdx];
    final text = entry.controller.text;
    final sel = entry.controller.selection;
    final key = event.logicalKey;

    if (key == LogicalKeyboardKey.backspace &&
        sel.isValid &&
        sel.isCollapsed &&
        sel.baseOffset == 0) {
      final prevBlockIndex = entry.blockIndex - 1;
      if (prevBlockIndex >= 0) {
        final prevBlock = _blocks[prevBlockIndex];
        if (prevBlock is LiveImageBlock) {
          setState(() {
            _selectedImageBlockIndex = prevBlockIndex;
            _selectedRuleBlockIndex = null;
          });
          _blockSelectionFocusNode.requestFocus();
          return KeyEventResult.handled;
        }
        if (prevBlock is LiveRuleBlock) {
          setState(() {
            _selectedRuleBlockIndex = prevBlockIndex;
            _selectedImageBlockIndex = null;
          });
          _blockSelectionFocusNode.requestFocus();
          return KeyEventResult.handled;
        }
      }
    }

    if (key == LogicalKeyboardKey.arrowDown && sel.isValid) {
      final extent = sel.extentOffset.clamp(0, text.length);
      final hasNewlineAfter = text.indexOf('\n', extent) != -1;
      if (!hasNewlineAfter) {
        final next = _nextEditableAfter(entry.blockIndex);
        if (next != null) {
          _focusTarget(next, atEnd: false);
          return KeyEventResult.handled;
        }
      }
    }

    if (key == LogicalKeyboardKey.arrowUp && sel.isValid) {
      final base = sel.baseOffset.clamp(0, text.length);
      final hasNewlineBefore =
          base > 0 && text.lastIndexOf('\n', base - 1) != -1;
      if (!hasNewlineBefore) {
        final prev = _prevEditableBefore(entry.blockIndex);
        if (prev != null) {
          _focusTarget(prev, atEnd: true);
          return KeyEventResult.handled;
        }
      }
    }

    return KeyEventResult.ignored;
  }

  KeyEventResult _handleCodeKeyEvent(
    int codeIdx,
    FocusNode node,
    KeyEvent event,
  ) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final keyboard = HardwareKeyboard.instance;
    if (keyboard.isControlPressed ||
        keyboard.isMetaPressed ||
        keyboard.isAltPressed) {
      return KeyEventResult.ignored;
    }
    if (codeIdx < 0 || codeIdx >= _codeEntries.length) {
      return KeyEventResult.ignored;
    }
    final entry = _codeEntries[codeIdx];
    final text = entry.controller.text;
    final sel = entry.controller.selection;
    final key = event.logicalKey;

    if (key == LogicalKeyboardKey.arrowDown && sel.isValid) {
      final extent = sel.extentOffset.clamp(0, text.length);
      if (text.indexOf('\n', extent) == -1) {
        final next = _nextEditableAfter(entry.blockIndex);
        if (next != null) {
          _focusTarget(next, atEnd: false);
          return KeyEventResult.handled;
        }
      }
    }

    if (key == LogicalKeyboardKey.arrowUp && sel.isValid) {
      final base = sel.baseOffset.clamp(0, text.length);
      if (!(base > 0 && text.lastIndexOf('\n', base - 1) != -1)) {
        final prev = _prevEditableBefore(entry.blockIndex);
        if (prev != null) {
          _focusTarget(prev, atEnd: true);
          return KeyEventResult.handled;
        }
      }
    }

    return KeyEventResult.ignored;
  }

  KeyEventResult _handleTodoKeyEvent(
    int todoIdx,
    FocusNode node,
    KeyEvent event,
  ) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final keyboard = HardwareKeyboard.instance;
    if (keyboard.isControlPressed ||
        keyboard.isMetaPressed ||
        keyboard.isAltPressed) {
      return KeyEventResult.ignored;
    }
    if (todoIdx < 0 || todoIdx >= _todoEntries.length) {
      return KeyEventResult.ignored;
    }
    final entry = _todoEntries[todoIdx];
    final blockIndex = entry.blockIndex;
    final sel = entry.controller.selection;
    final key = event.logicalKey;

    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter) {
      _splitOrExitTodoAt(todoIdx);
      return KeyEventResult.handled;
    }

    if (key == LogicalKeyboardKey.backspace &&
        sel.isValid &&
        sel.isCollapsed &&
        sel.baseOffset == 0 &&
        blockIndex >= 0 &&
        blockIndex < _blocks.length) {
      final block = _blocks[blockIndex];
      if (block is LiveTodoBlock) {
        _unwrapTodoPrefix(blockIndex, block, entry.controller.text);
        return KeyEventResult.handled;
      }
    }

    if (key == LogicalKeyboardKey.arrowDown) {
      final next = _nextEditableAfter(blockIndex);
      if (next != null) {
        _focusTarget(next, atEnd: false);
        return KeyEventResult.handled;
      }
    }

    if (key == LogicalKeyboardKey.arrowUp) {
      final prev = _prevEditableBefore(blockIndex);
      if (prev != null) {
        _focusTarget(prev, atEnd: true);
        return KeyEventResult.handled;
      }
    }

    return KeyEventResult.ignored;
  }

  KeyEventResult _handleSelectedBlockKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final selectedIdx = _selectedImageBlockIndex ?? _selectedRuleBlockIndex;
    if (selectedIdx == null ||
        selectedIdx < 0 ||
        selectedIdx >= _blocks.length) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.backspace ||
        key == LogicalKeyboardKey.delete) {
      _removeBlockAt(selectedIdx);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowDown ||
        key == LogicalKeyboardKey.arrowRight) {
      final next = _nextEditableAfter(selectedIdx);
      if (next != null) {
        _clearBlockSelection();
        _focusTarget(next, atEnd: false);
        return KeyEventResult.handled;
      }
    }
    if (key == LogicalKeyboardKey.arrowUp ||
        key == LogicalKeyboardKey.arrowLeft) {
      final prev = _prevEditableBefore(selectedIdx);
      if (prev != null) {
        _clearBlockSelection();
        _focusTarget(prev, atEnd: true);
        return KeyEventResult.handled;
      }
    }
    if (key == LogicalKeyboardKey.escape) {
      final target =
          _nextEditableAfter(selectedIdx) ?? _prevEditableBefore(selectedIdx);
      _clearBlockSelection();
      if (target != null) {
        _focusTarget(target, atEnd: false);
      }
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  Future<void> _handlePasteIntent(BuildContext context, int segIdx) async {
    final onImage = widget.onPasteImage;
    if (onImage != null) {
      try {
        if (await onImage()) {
          return;
        }
      } on Object {
        // 读取剪贴板图片失败时回退纯文本粘贴。
      }
    }
    String? text;
    try {
      final data = await Clipboard.getData(Clipboard.kTextPlain);
      text = data?.text;
    } on Object {
      text = null;
    }
    if (!mounted ||
        text == null ||
        text.isEmpty ||
        segIdx >= _segments.length) {
      return;
    }
    final segController = _segments[segIdx].controller;
    final value = segController.value;
    final selection = value.selection;
    final start = selection.isValid ? selection.start : value.text.length;
    final end = selection.isValid ? selection.end : value.text.length;
    final newText = value.text.replaceRange(start, end, text);
    segController.value = TextEditingValue(
      text: newText,
      selection: TextSelection.collapsed(offset: start + text.length),
    );
  }

  TextStyle _editorStyle(BuildContext context) {
    return TextStyle(
      fontFamily: widget.noteFontFamily,
      fontSize: 15 * widget.zoom,
      height: 1.75,
      color: DesktopTokens.inkPrimary(context),
    );
  }

  int get _lastRealBlockIndex {
    for (var i = _blocks.length - 1; i >= 0; i--) {
      final block = _blocks[i];
      if (!(block is LiveTextBlock && block.isSynthetic)) {
        return i;
      }
    }
    return -1;
  }

  static int _logicalLineForOffset(String text, int offset) {
    final safeOffset = offset.clamp(0, text.length);
    var line = 0;
    for (var i = 0; i < safeOffset; i++) {
      if (text.codeUnitAt(i) == 0x0A) {
        line++;
      }
    }
    return line;
  }

  static RenderEditable? _findRenderEditable(RenderObject? root) {
    if (root == null) {
      return null;
    }
    if (root is RenderEditable) {
      return root;
    }
    RenderEditable? found;
    root.visitChildren((child) {
      found ??= _findRenderEditable(child);
    });
    return found;
  }

  void _scheduleSegmentCaretLineUpdate(int segIdx, {bool force = false}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || segIdx < 0 || segIdx >= _segments.length) {
        return;
      }
      final entry = _segments[segIdx];
      final value = entry.controller.value;
      // 中文输入法组词期间锁定手柄 Y 坐标，避免抖动。
      if (value.composing.isValid && !value.composing.isCollapsed) {
        return;
      }
      final offset = value.selection.isValid
          ? value.selection.extentOffset.clamp(0, value.text.length)
          : 0;
      final logicalLine = _logicalLineForOffset(value.text, offset);
      if (!force && logicalLine == entry.lastLogicalLine) {
        return;
      }
      final renderObject =
          entry.fieldRenderKey.currentContext?.findRenderObject();
      final editable = _findRenderEditable(renderObject);
      if (editable == null || !editable.hasSize) {
        return;
      }
      final lineStartOffset =
          offset > 0 ? value.text.lastIndexOf('\n', offset - 1) + 1 : 0;
      final caretRect = editable.getLocalRectForCaret(
        TextPosition(offset: lineStartOffset),
      );
      var caretTop = caretRect.top;
      if (renderObject is RenderBox &&
          renderObject.attached &&
          renderObject.hasSize &&
          editable.attached) {
        caretTop = renderObject
            .globalToLocal(editable.localToGlobal(Offset(0, caretRect.top)))
            .dy;
      }
      final nextTop = caretTop.clamp(0.0, double.infinity);
      final nextHeight =
          caretRect.height > 0 ? caretRect.height : 22.0 * widget.zoom;
      final lineChanged = logicalLine != entry.lastLogicalLine;
      entry.lastLogicalLine = logicalLine;
      final geometryChanged = (nextTop - entry.caretLineTop).abs() > 0.5 ||
          (nextHeight - entry.caretLineHeight).abs() > 0.5;
      if (geometryChanged || (force && lineChanged)) {
        entry.caretLineTop = nextTop;
        entry.caretLineHeight = nextHeight;
        setState(() {});
      }
    });
  }

  void _setHoveredBlock(int? blockIndex) {
    if (_menuOpen || _hoveredBlockIndexNotifier.value == blockIndex) {
      return;
    }
    _hoveredBlockIndexNotifier.value = blockIndex;
  }

  void _restoreFocusAfterAction(_EditableTarget fallbackTarget) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          _editingImageBlockIndex != null ||
          _selectedImageBlockIndex != null ||
          _selectedRuleBlockIndex != null) {
        return;
      }
      final node = _focusNodeForTarget(_activeTarget) ??
          _focusNodeForTarget(fallbackTarget);
      node?.requestFocus();
    });
  }

  void _handleReorderBlock(int fromIndex, int toIndex) {
    final fullText = widget.controller.text;
    final nextText = reorderLiveMarkdownBlocks(_blocks, fromIndex, toIndex);
    if (nextText == fullText) {
      return;
    }
    final savedTarget = _activeTarget;
    final savedOffset = widget.controller.selection.isValid
        ? widget.controller.selection.extentOffset
        : 0;
    widget.controller.value = TextEditingValue(
      text: nextText,
      selection: TextSelection.collapsed(
        offset: savedOffset.clamp(0, nextText.length),
      ),
    );
    _restoreFocusAfterAction(savedTarget);
  }

  String _dragPreviewForBlock(LiveMarkdownBlock block) {
    return switch (block) {
      LiveTextBlock() => block.text.split('\n').first.trim(),
      LiveTodoBlock() => block.text.trim(),
      LiveImageBlock() => block.alt.isNotEmpty ? block.alt : block.uri,
      LiveCodeBlock() => block.body.split('\n').first.trim().isNotEmpty
          ? block.body.split('\n').first.trim()
          : block.language,
      LiveRuleBlock() => '分割线',
    };
  }

  Future<void> _openBlockMenu(
    BuildContext anchorContext,
    int blockIndex,
    EditorBlockKind kind,
  ) async {
    if (blockIndex < 0 || blockIndex >= _blocks.length) {
      return;
    }
    final block = _blocks[blockIndex];
    final fullText = widget.controller.text;
    final savedSel = _currentGlobalSelection();
    final savedTarget = _activeTarget;

    final TextSelection targetSel;
    if (block is LiveTextBlock) {
      final inBlock = savedSel.isValid &&
          savedSel.start >= block.start &&
          savedSel.end <= block.end;
      targetSel = inBlock
          ? savedSel
          : TextSelection.collapsed(
              offset: block.start.clamp(0, fullText.length),
            );
    } else if (block is LiveTodoBlock) {
      final inBlock = savedSel.isValid &&
          savedSel.start >= block.start &&
          savedSel.end <= block.end;
      targetSel = inBlock
          ? savedSel
          : TextSelection.collapsed(
              offset: block.textStart.clamp(0, fullText.length),
            );
    } else {
      targetSel = TextSelection.collapsed(
        offset: block.start.clamp(0, fullText.length),
      );
    }

    MarkdownLineType? activeLineType;
    if (block is LiveTodoBlock) {
      activeLineType = MarkdownLineType.todo;
    } else if (block is LiveTextBlock) {
      final lineOffset = targetSel.extentOffset.clamp(0, fullText.length);
      final lineStart =
          lineOffset > 0 ? fullText.lastIndexOf('\n', lineOffset - 1) + 1 : 0;
      final nextNewline = fullText.indexOf('\n', lineOffset);
      final lineEnd = nextNewline == -1 ? fullText.length : nextNewline;
      activeLineType = detectLineType(fullText.substring(lineStart, lineEnd));
    }

    final isTextLike =
        kind == EditorBlockKind.text || kind == EditorBlockKind.todo;
    final lastRealIdx = _lastRealBlockIndex;
    final canMoveUp = isTextLike
        ? moveLines(fullText, targetSel, up: true) != null
        : blockIndex > 0;
    final canMoveDown = isTextLike
        ? moveLines(fullText, targetSel, up: false) != null
        : (lastRealIdx != -1 && blockIndex < lastRealIdx);

    setState(() => _menuOpen = true);
    EditorBlockMenuAction? action;
    try {
      action = await showEditorBlockMenu(
        context: context,
        anchorContext: anchorContext,
        kind: kind,
        activeLineType: activeLineType,
        canMoveUp: canMoveUp,
        canMoveDown: canMoveDown,
      );
    } finally {
      if (mounted) {
        setState(() => _menuOpen = false);
      }
    }
    if (!mounted || action == null) {
      _restoreFocusAfterAction(savedTarget);
      return;
    }

    final targetLineType = lineTypeForBlockMenuAction(action);
    if (targetLineType != null) {
      final converted = convertLineFormat(fullText, targetSel, targetLineType);
      if (converted != null) {
        widget.controller.value = TextEditingValue(
          text: converted.text,
          selection: converted.selection,
        );
      }
      _restoreFocusAfterAction(savedTarget);
      return;
    }

    switch (action) {
      case EditorBlockMenuAction.moveUp:
        if (isTextLike) {
          final moved = moveLines(fullText, targetSel, up: true);
          if (moved != null) {
            widget.controller.value = TextEditingValue(
              text: moved.text,
              selection: moved.selection,
            );
          }
        } else if (blockIndex > 0) {
          final nextText =
              moveLiveMarkdownBlockOneStep(_blocks, blockIndex, up: true);
          if (nextText != fullText) {
            final savedOffset = widget.controller.selection.isValid
                ? widget.controller.selection.extentOffset
                : 0;
            widget.controller.value = TextEditingValue(
              text: nextText,
              selection: TextSelection.collapsed(
                offset: savedOffset.clamp(0, nextText.length),
              ),
            );
          }
          _restoreFocusAfterAction(savedTarget);
          return;
        }
      case EditorBlockMenuAction.moveDown:
        if (isTextLike) {
          final moved = moveLines(fullText, targetSel, up: false);
          if (moved != null) {
            widget.controller.value = TextEditingValue(
              text: moved.text,
              selection: moved.selection,
            );
          }
        } else if (lastRealIdx != -1 && blockIndex < lastRealIdx) {
          final nextText =
              moveLiveMarkdownBlockOneStep(_blocks, blockIndex, up: false);
          if (nextText != fullText) {
            final savedOffset = widget.controller.selection.isValid
                ? widget.controller.selection.extentOffset
                : 0;
            widget.controller.value = TextEditingValue(
              text: nextText,
              selection: TextSelection.collapsed(
                offset: savedOffset.clamp(0, nextText.length),
              ),
            );
          }
          _restoreFocusAfterAction(savedTarget);
          return;
        }
      case EditorBlockMenuAction.duplicate:
        final duplicated = duplicateLines(fullText, targetSel);
        if (duplicated != null) {
          widget.controller.value = TextEditingValue(
            text: duplicated.text,
            selection: duplicated.selection,
          );
        }
      case EditorBlockMenuAction.delete:
        if (isTextLike) {
          final deleted = deleteLines(fullText, targetSel);
          if (deleted != null) {
            widget.controller.value = TextEditingValue(
              text: deleted.text,
              selection: deleted.selection,
            );
          }
        } else {
          _removeBlockAt(blockIndex);
          return;
        }
      case EditorBlockMenuAction.formatParagraph:
      case EditorBlockMenuAction.formatH1:
      case EditorBlockMenuAction.formatH2:
      case EditorBlockMenuAction.formatH3:
      case EditorBlockMenuAction.formatTodo:
      case EditorBlockMenuAction.formatBullet:
      case EditorBlockMenuAction.formatOrdered:
      case EditorBlockMenuAction.formatQuote:
        break;
    }
    _restoreFocusAfterAction(savedTarget);
  }

  Widget _wrapWithGutter({
    required double gutterWidth,
    required int blockIndex,
    required EditorBlockKind kind,
    required bool baseVisible,
    required bool draggable,
    required double handleTop,
    required bool showTopDropSlot,
    required bool showBottomDropSlot,
    required Widget child,
  }) {
    final block = blockIndex >= 0 && blockIndex < _blocks.length
        ? _blocks[blockIndex]
        : null;
    final canShowHandle = gutterWidth > 0 && block != null;
    return MouseRegion(
      onEnter: (_) => _setHoveredBlock(blockIndex),
      onExit: (_) {
        if (_hoveredBlockIndexNotifier.value == blockIndex) {
          _setHoveredBlock(null);
        }
      },
      child: Stack(
        clipBehavior: Clip.none,
        children: <Widget>[
          Padding(
            padding: EdgeInsets.only(left: gutterWidth),
            child: child,
          ),
          if (canShowHandle)
            Positioned(
              left: 0,
              top: handleTop,
              width: EditorBlockGutterHandle.size,
              height: EditorBlockGutterHandle.size,
              child: ValueListenableBuilder<int?>(
                valueListenable: _hoveredBlockIndexNotifier,
                builder: (anchorContext, hoveredIndex, _) =>
                    EditorBlockGutterHandle(
                  key: Key('editor-gutter-handle-$blockIndex'),
                  visible: baseVisible || hoveredIndex == blockIndex,
                  draggableIndex: draggable ? blockIndex : null,
                  dragLabel: editorBlockKindLabel(kind),
                  dragPreview: _dragPreviewForBlock(block),
                  onTap: () => unawaited(
                    _openBlockMenu(anchorContext, blockIndex, kind),
                  ),
                ),
              ),
            ),
          if (showTopDropSlot)
            Positioned(
              top: 0,
              left: gutterWidth,
              right: 0,
              height: 10,
              child: EditorBlockDropSlot(
                targetIndex: blockIndex,
                onAcceptBlock: _handleReorderBlock,
              ),
            ),
          if (showBottomDropSlot)
            Positioned(
              bottom: 0,
              left: gutterWidth,
              right: 0,
              height: 10,
              child: EditorBlockDropSlot(
                targetIndex: blockIndex + 1,
                alignBottom: true,
                onAcceptBlock: _handleReorderBlock,
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildTextSegment(
    BuildContext context,
    int blockIndex,
    int segIdx,
    LiveTextBlock block,
    bool assignFieldKey,
  ) {
    final scheme = Theme.of(context).colorScheme;
    final entry = _segments[segIdx];
    final showHint = _blocks.length == 1 && block.text.isEmpty;

    final field = KeyedSubtree(
      key: entry.fieldRenderKey,
      child: TextField(
        key: assignFieldKey
            ? widget.fieldKey
            : ValueKey<String>('desktop-live-segment-$segIdx'),
        controller: entry.controller,
        focusNode: entry.focusNode,
        maxLines: null,
        keyboardType: TextInputType.multiline,
        textAlignVertical: TextAlignVertical.top,
        style: _editorStyle(context),
        cursorColor: DesktopTokens.accent(context),
        inputFormatters: widget.inputFormatters,
        decoration: InputDecoration(
          isDense: true,
          filled: false,
          hoverColor: Colors.transparent,
          border: InputBorder.none,
          enabledBorder: InputBorder.none,
          focusedBorder: InputBorder.none,
          disabledBorder: InputBorder.none,
          errorBorder: InputBorder.none,
          focusedErrorBorder: InputBorder.none,
          hintText: showHint ? (widget.hintText ?? '开始记录…') : null,
          hintStyle: TextStyle(
            fontFamily: widget.noteFontFamily,
            fontSize: 15 * widget.zoom,
            height: 1.75,
            color: scheme.onSurface.withValues(alpha: 0.35),
          ),
          contentPadding: const EdgeInsets.symmetric(vertical: 2),
        ),
      ),
    );

    if (widget.onPasteImage == null) {
      return field;
    }
    return Shortcuts(
      shortcuts: const <ShortcutActivator, Intent>{
        SingleActivator(LogicalKeyboardKey.keyV, control: true):
            _LiveEditorPasteIntent(),
        SingleActivator(LogicalKeyboardKey.keyV, meta: true):
            _LiveEditorPasteIntent(),
      },
      child: Actions(
        actions: <Type, Action<Intent>>{
          _LiveEditorPasteIntent: CallbackAction<_LiveEditorPasteIntent>(
            onInvoke: (_) {
              unawaited(_handlePasteIntent(context, segIdx));
              return null;
            },
          ),
        },
        child: field,
      ),
    );
  }

  Widget _buildImageSegment(int blockIndex, LiveImageBlock image) {
    final isSelected = _selectedImageBlockIndex == blockIndex;
    final isEditingSource = _editingImageBlockIndex == blockIndex;
    return _LiveImageBlockCard(
      key: ValueKey<String>(
        'desktop-live-image-$blockIndex-${image.uri}',
      ),
      image: image,
      selected: isSelected,
      editingSource: isEditingSource,
      zoom: widget.zoom,
      onTap: widget.onImageTap == null
          ? null
          : () => widget.onImageTap!(image.uri),
      onEnterEditSource: () => setState(() {
        _editingImageBlockIndex = blockIndex;
        _selectedImageBlockIndex = null;
        _selectedRuleBlockIndex = null;
      }),
      onCommitEditSource: (newRaw) =>
          _commitImageSourceEdit(blockIndex, newRaw),
      onDelete: () => _removeImageAtBlock(blockIndex),
    );
  }

  Widget _buildImageGrid(BuildContext context, List<LiveIndexedImage> images) {
    final columns = NoteImageGrid.columnsForCount(images.length);
    final maxGridWidth =
        images.length == 4 ? 440.0 : DesktopLiveEditor._maxContentWidth;
    const spacing = 8.0;

    final rows = <List<LiveIndexedImage>>[];
    for (var i = 0; i < images.length; i += columns) {
      final end = (i + columns).clamp(0, images.length);
      rows.add(images.sublist(i, end));
    }

    LiveIndexedImage? editingImage;
    for (final item in images) {
      if (_editingImageBlockIndex == item.blockIndex) {
        editingImage = item;
        break;
      }
    }

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Align(
        alignment: Alignment.centerLeft,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: maxGridWidth),
          child: Column(
            key: ValueKey<String>(
              'desktop-live-image-grid-${images.first.blockIndex}-${images.length}',
            ),
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              for (var r = 0; r < rows.length; r++) ...<Widget>[
                if (r > 0) const SizedBox(height: spacing),
                Row(
                  children: <Widget>[
                    for (var c = 0; c < columns; c++) ...<Widget>[
                      if (c > 0) const SizedBox(width: spacing),
                      Expanded(
                        child: c < rows[r].length
                            ? _LiveImageGridTile(
                                key: ValueKey<String>(
                                  'desktop-live-image-${rows[r][c].blockIndex}-${rows[r][c].block.uri}',
                                ),
                                image: rows[r][c].block,
                                selected: _selectedImageBlockIndex ==
                                    rows[r][c].blockIndex,
                                onTap: widget.onImageTap == null
                                    ? null
                                    : () => widget
                                        .onImageTap!(rows[r][c].block.uri),
                                onEnterEditSource: () => setState(() {
                                  _editingImageBlockIndex =
                                      rows[r][c].blockIndex;
                                  _selectedImageBlockIndex = null;
                                  _selectedRuleBlockIndex = null;
                                }),
                                onDelete: () =>
                                    _removeImageAtBlock(rows[r][c].blockIndex),
                              )
                            : const SizedBox.shrink(),
                      ),
                    ],
                  ],
                ),
              ],
              if (editingImage != null)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: _LiveImageBlockCard(
                    key: ValueKey<String>(
                      'desktop-live-image-source-inline-${editingImage.blockIndex}',
                    ),
                    image: editingImage.block,
                    selected: false,
                    editingSource: true,
                    zoom: widget.zoom,
                    onTap: null,
                    onEnterEditSource: () {},
                    onCommitEditSource: (newRaw) => _commitImageSourceEdit(
                      editingImage!.blockIndex,
                      newRaw,
                    ),
                    onDelete: () =>
                        _removeImageAtBlock(editingImage!.blockIndex),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildRuleSegment(int blockIndex, LiveRuleBlock rule) {
    final isSelected = _selectedRuleBlockIndex == blockIndex;
    return _LiveRuleBlockCard(
      key: ValueKey<String>('desktop-live-rule-$blockIndex'),
      selected: isSelected,
      onSelect: () {
        setState(() {
          _selectedRuleBlockIndex = blockIndex;
          _selectedImageBlockIndex = null;
        });
        _blockSelectionFocusNode.requestFocus();
      },
      onDelete: () => _removeBlockAt(blockIndex),
    );
  }

  Widget _buildCodeSegment(
    int blockIndex,
    LiveCodeBlock code,
    int codeIdx,
    bool assignFieldKey,
  ) {
    final entry = _codeEntries[codeIdx];
    return _LiveCodeBlockCard(
      key: ValueKey<String>('desktop-live-code-$blockIndex'),
      fieldKey: assignFieldKey
          ? widget.fieldKey
          : ValueKey<String>('desktop-live-code-field-$codeIdx'),
      language: code.language,
      controller: entry.controller,
      focusNode: entry.focusNode,
      zoom: widget.zoom,
      onCopy: () => unawaited(
        Clipboard.setData(ClipboardData(text: entry.controller.text)),
      ),
      onDelete: () => _removeBlockAt(blockIndex),
    );
  }

  Widget _buildTodoGroup(
    double gutterWidth,
    int groupIndex,
    List<LiveIndexedTodo> todos,
    int? fieldKeyTodoIndex,
  ) {
    final lastRealIdx = _lastRealBlockIndex;
    return Column(
      key: groupIndex == 0
          ? const Key('desktop-live-todo-list')
          : ValueKey<String>('desktop-live-todo-list-$groupIndex'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        for (final item in todos)
          if (item.todoIndex < _todoEntries.length)
            _wrapWithGutter(
              gutterWidth: gutterWidth,
              blockIndex: item.blockIndex,
              kind: EditorBlockKind.todo,
              baseVisible: _todoEntries[item.todoIndex].focusNode.hasFocus,
              draggable: true,
              handleTop: 3,
              showTopDropSlot: true,
              showBottomDropSlot: item.blockIndex == lastRealIdx,
              child: _LiveTodoBlockRow(
                key: ValueKey<String>(
                  'desktop-live-todo-row-${item.block.lineNumber}',
                ),
                checkboxKey: ValueKey<String>(
                  'desktop-live-todo-${item.block.lineNumber}',
                ),
                fieldKey: fieldKeyTodoIndex == item.todoIndex
                    ? widget.fieldKey
                    : ValueKey<String>(
                        'desktop-live-todo-field-${item.todoIndex}',
                      ),
                checked: item.block.checked,
                controller: _todoEntries[item.todoIndex].controller,
                focusNode: _todoEntries[item.todoIndex].focusNode,
                zoom: widget.zoom,
                fontFamily: widget.noteFontFamily,
                onToggle: () => _toggleTodoBlock(item.blockIndex),
              ),
            ),
      ],
    );
  }

  TextSelection _currentGlobalSelection() {
    final hostLen = widget.controller.text.length;
    final target = _activeTarget;
    switch (target.kind) {
      case _EditableKind.text:
        if (target.index >= 0 && target.index < _segments.length) {
          final entry = _segments[target.index];
          if (entry.focusNode.hasFocus &&
              entry.blockIndex >= 0 &&
              entry.blockIndex < _blocks.length) {
            final block = _blocks[entry.blockIndex];
            final localSel = entry.controller.selection;
            if (block is LiveTextBlock && localSel.isValid) {
              return TextSelection(
                baseOffset:
                    (block.start + localSel.baseOffset).clamp(0, hostLen),
                extentOffset:
                    (block.start + localSel.extentOffset).clamp(0, hostLen),
              );
            }
          }
        }
      case _EditableKind.code:
        if (target.index >= 0 && target.index < _codeEntries.length) {
          final entry = _codeEntries[target.index];
          if (entry.focusNode.hasFocus &&
              entry.blockIndex >= 0 &&
              entry.blockIndex < _blocks.length) {
            final block = _blocks[entry.blockIndex];
            final localSel = entry.controller.selection;
            if (block is LiveCodeBlock && localSel.isValid) {
              return TextSelection(
                baseOffset:
                    (block.bodyStart + localSel.baseOffset).clamp(0, hostLen),
                extentOffset:
                    (block.bodyStart + localSel.extentOffset).clamp(0, hostLen),
              );
            }
          }
        }
      case _EditableKind.todo:
        if (target.index >= 0 && target.index < _todoEntries.length) {
          final entry = _todoEntries[target.index];
          if (entry.focusNode.hasFocus &&
              entry.blockIndex >= 0 &&
              entry.blockIndex < _blocks.length) {
            final block = _blocks[entry.blockIndex];
            final localSel = entry.controller.selection;
            if (block is LiveTodoBlock && localSel.isValid) {
              return TextSelection(
                baseOffset:
                    (block.textStart + localSel.baseOffset).clamp(0, hostLen),
                extentOffset:
                    (block.textStart + localSel.extentOffset).clamp(0, hostLen),
              );
            }
          }
        }
    }
    return widget.controller.selection;
  }

  KeyEventResult _handleOuterKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final keyboard = HardwareKeyboard.instance;
    if (!keyboard.isAltPressed ||
        keyboard.isControlPressed ||
        keyboard.isMetaPressed) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    if (key != LogicalKeyboardKey.arrowUp &&
        key != LogicalKeyboardKey.arrowDown) {
      return KeyEventResult.ignored;
    }
    final up = key == LogicalKeyboardKey.arrowUp;
    final fullText = widget.controller.text;
    final selection = _currentGlobalSelection();
    final result = moveLines(fullText, selection, up: up);
    if (result == null) {
      return KeyEventResult.handled;
    }
    widget.controller.value = TextEditingValue(
      text: result.text,
      selection: result.selection,
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          _editingImageBlockIndex != null ||
          _selectedImageBlockIndex != null ||
          _selectedRuleBlockIndex != null) {
        return;
      }
      _focusNodeForTarget(_activeTarget)?.requestFocus();
    });
    return KeyEventResult.handled;
  }

  void _focusTrailingSegment() {
    _clearBlockSelection();
    final target = _fallbackActiveTarget();
    _focusTarget(target, atEnd: true);
  }

  @override
  Widget build(BuildContext context) {
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: _handleOuterKeyEvent,
      child: Focus(
        focusNode: _hostFocusNode,
        skipTraversal: true,
        child: Scrollbar(
          controller: widget.scrollController,
          child: LayoutBuilder(
            builder: (context, constraints) {
              final gutterWidth = constraints.maxWidth < 260
                  ? 0.0
                  : EditorBlockGutterHandle.slotWidth;
              final lastRealIdx = _lastRealBlockIndex;
              final children = <Widget>[];
              if (widget.headerWidget != null) {
                children.add(
                  Padding(
                    padding: EdgeInsets.only(left: gutterWidth),
                    child: widget.headerWidget,
                  ),
                );
              }

              final hasTextSegment = _segments.isNotEmpty;
              final hasTodoSegment = _todoEntries.isNotEmpty;
              final assignFieldKeyToFirstTodo =
                  !hasTextSegment && hasTodoSegment;
              final assignFieldKeyToFirstCode =
                  !hasTextSegment && !hasTodoSegment;

              final renderItems = _currentRenderItems();
              for (final item in renderItems) {
                switch (item) {
                  case LiveRenderTextItem():
                    if (item.segmentIndex < _segments.length) {
                      final entry = _segments[item.segmentIndex];
                      final isSynthetic = item.block.isSynthetic;
                      final handleTop = (entry.caretLineTop +
                              (entry.caretLineHeight -
                                      EditorBlockGutterHandle.size) /
                                  2)
                          .clamp(0.0, double.infinity);
                      children.add(
                        _wrapWithGutter(
                          gutterWidth: gutterWidth,
                          blockIndex: item.blockIndex,
                          kind: EditorBlockKind.text,
                          baseVisible: entry.focusNode.hasFocus,
                          draggable: !isSynthetic,
                          handleTop: handleTop,
                          showTopDropSlot: !isSynthetic,
                          showBottomDropSlot:
                              !isSynthetic && item.blockIndex == lastRealIdx,
                          child: _buildTextSegment(
                            context,
                            item.blockIndex,
                            item.segmentIndex,
                            item.block,
                            item.segmentIndex == 0,
                          ),
                        ),
                      );
                    }
                  case LiveRenderSingleImageItem():
                    children.add(
                      _wrapWithGutter(
                        gutterWidth: gutterWidth,
                        blockIndex: item.blockIndex,
                        kind: EditorBlockKind.image,
                        baseVisible:
                            _selectedImageBlockIndex == item.blockIndex,
                        draggable: true,
                        handleTop: 14,
                        showTopDropSlot: true,
                        showBottomDropSlot: item.blockIndex == lastRealIdx,
                        child: _buildImageSegment(item.blockIndex, item.block),
                      ),
                    );
                  case LiveRenderImageGridItem():
                    final groupFirst = item.images.first.blockIndex;
                    final groupLast = item.images.last.blockIndex;
                    children.add(
                      _wrapWithGutter(
                        gutterWidth: gutterWidth,
                        blockIndex: groupFirst,
                        kind: EditorBlockKind.image,
                        baseVisible: item.images.any(
                          (img) => img.blockIndex == _selectedImageBlockIndex,
                        ),
                        draggable: false,
                        handleTop: 14,
                        showTopDropSlot: true,
                        showBottomDropSlot: groupLast == lastRealIdx,
                        child: _buildImageGrid(context, item.images),
                      ),
                    );
                  case LiveRenderRuleItem():
                    children.add(
                      _wrapWithGutter(
                        gutterWidth: gutterWidth,
                        blockIndex: item.blockIndex,
                        kind: EditorBlockKind.rule,
                        baseVisible: _selectedRuleBlockIndex == item.blockIndex,
                        draggable: true,
                        handleTop: 2,
                        showTopDropSlot: true,
                        showBottomDropSlot: item.blockIndex == lastRealIdx,
                        child: _buildRuleSegment(item.blockIndex, item.block),
                      ),
                    );
                  case LiveRenderCodeItem():
                    if (item.codeIndex < _codeEntries.length) {
                      children.add(
                        _wrapWithGutter(
                          gutterWidth: gutterWidth,
                          blockIndex: item.blockIndex,
                          kind: EditorBlockKind.code,
                          baseVisible:
                              _codeEntries[item.codeIndex].focusNode.hasFocus,
                          draggable: true,
                          handleTop: 12,
                          showTopDropSlot: true,
                          showBottomDropSlot: item.blockIndex == lastRealIdx,
                          child: _buildCodeSegment(
                            item.blockIndex,
                            item.block,
                            item.codeIndex,
                            assignFieldKeyToFirstCode && item.codeIndex == 0,
                          ),
                        ),
                      );
                    }
                  case LiveRenderTodoGroupItem():
                    children.add(
                      _buildTodoGroup(
                        gutterWidth,
                        item.groupIndex,
                        item.todos,
                        assignFieldKeyToFirstTodo ? 0 : null,
                      ),
                    );
                }
              }

              // 隐藏的键盘选中焦点节点，用于在 Backspace 选中图片/分割线块时接收删除 / 方向键。
              children.add(
                Focus(
                  focusNode: _blockSelectionFocusNode,
                  skipTraversal: true,
                  child: const SizedBox.shrink(),
                ),
              );

              // 点击文档流下方空白区域聚焦到末尾可编辑分段。
              children.add(
                GestureDetector(
                  behavior: HitTestBehavior.translucent,
                  onTap: _focusTrailingSegment,
                  child: const SizedBox(height: 120),
                ),
              );

              return SingleChildScrollView(
                controller: widget.scrollController,
                padding: EdgeInsets.fromLTRB(22, widget.topPadding, 22, 92),
                child: Center(
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      maxWidth:
                          DesktopLiveEditor._maxContentWidth + gutterWidth,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      mainAxisSize: MainAxisSize.min,
                      children: children,
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
  }
}

class _LiveRuleBlockCard extends StatefulWidget {
  const _LiveRuleBlockCard({
    required this.selected,
    required this.onSelect,
    required this.onDelete,
    super.key,
  });

  final bool selected;
  final VoidCallback onSelect;
  final VoidCallback onDelete;

  @override
  State<_LiveRuleBlockCard> createState() => _LiveRuleBlockCardState();
}

class _LiveRuleBlockCardState extends State<_LiveRuleBlockCard> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final accent = DesktopTokens.accent(context);
    final hairline = DesktopTokens.hairline(context);
    final showDelete = _hovered || widget.selected;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onSelect,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 12),
          child: Stack(
            alignment: Alignment.center,
            children: <Widget>[
              Container(
                width: double.infinity,
                height: widget.selected ? 2 : 1,
                color: widget.selected ? accent : hairline,
              ),
              if (showDelete)
                Align(
                  alignment: Alignment.centerRight,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: DesktopTokens.elevatedSurface(context),
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(
                        color: DesktopTokens.noteCardBorder(context),
                      ),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.all(2),
                      child: _OverlayActionButton(
                        tooltip: '删除分割线',
                        glyph: SettingsGlyph.trash,
                        color: DesktopTokens.danger(context),
                        onTap: widget.onDelete,
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _LiveCodeBlockCard extends StatefulWidget {
  const _LiveCodeBlockCard({
    required this.language,
    required this.controller,
    required this.focusNode,
    required this.zoom,
    required this.onCopy,
    required this.onDelete,
    this.fieldKey,
    super.key,
  });

  final Key? fieldKey;
  final String language;
  final TextEditingController controller;
  final FocusNode focusNode;
  final double zoom;
  final VoidCallback onCopy;
  final VoidCallback onDelete;

  @override
  State<_LiveCodeBlockCard> createState() => _LiveCodeBlockCardState();
}

class _LiveCodeBlockCardState extends State<_LiveCodeBlockCard> {
  bool _copied = false;
  Timer? _copiedTimer;

  @override
  void dispose() {
    _copiedTimer?.cancel();
    super.dispose();
  }

  void _handleCopy() {
    widget.onCopy();
    _copiedTimer?.cancel();
    setState(() => _copied = true);
    _copiedTimer = Timer(const Duration(milliseconds: 1400), () {
      if (mounted) {
        setState(() => _copied = false);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final label = widget.language.isEmpty ? 'code' : widget.language;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: DesktopTokens.listSurface(context),
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: DesktopTokens.noteCardBorder(context)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 6, 8, 4),
              child: Row(
                children: <Widget>[
                  Text(
                    label,
                    style: DesktopText.rowMeta(context).copyWith(
                      fontFamilyFallback: kDesktopMonoFontFallback,
                      color: DesktopTokens.inkTertiary(context),
                    ),
                  ),
                  const Spacer(),
                  _OverlayActionButton(
                    tooltip: _copied ? '已复制' : '复制代码',
                    glyph: _copied ? SettingsGlyph.check : SettingsGlyph.copy,
                    color: _copied
                        ? DesktopTokens.accent(context)
                        : DesktopTokens.inkSecondary(context),
                    onTap: _handleCopy,
                  ),
                  const SizedBox(width: 4),
                  _OverlayActionButton(
                    tooltip: '删除代码块',
                    glyph: SettingsGlyph.trash,
                    color: DesktopTokens.danger(context),
                    onTap: widget.onDelete,
                  ),
                ],
              ),
            ),
            Divider(
              height: 1,
              thickness: 1,
              color: DesktopTokens.hairline(context),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
              child: TextField(
                key: widget.fieldKey,
                controller: widget.controller,
                focusNode: widget.focusNode,
                maxLines: null,
                keyboardType: TextInputType.multiline,
                cursorColor: DesktopTokens.accent(context),
                style: TextStyle(
                  fontFamilyFallback: kDesktopMonoFontFallback,
                  fontSize: 13.5 * widget.zoom,
                  height: 1.55,
                  color: DesktopTokens.inkPrimary(context),
                ),
                decoration: InputDecoration(
                  isDense: true,
                  filled: false,
                  hoverColor: Colors.transparent,
                  border: InputBorder.none,
                  enabledBorder: InputBorder.none,
                  focusedBorder: InputBorder.none,
                  disabledBorder: InputBorder.none,
                  errorBorder: InputBorder.none,
                  focusedErrorBorder: InputBorder.none,
                  hintText: '输入代码…',
                  hintStyle: TextStyle(
                    fontFamilyFallback: kDesktopMonoFontFallback,
                    fontSize: 13.5 * widget.zoom,
                    height: 1.55,
                    color: DesktopTokens.inkTertiary(context)
                        .withValues(alpha: 0.6),
                  ),
                  contentPadding: EdgeInsets.zero,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _LiveTodoBlockRow extends StatelessWidget {
  const _LiveTodoBlockRow({
    required this.checkboxKey,
    required this.checked,
    required this.controller,
    required this.focusNode,
    required this.zoom,
    required this.onToggle,
    this.fontFamily,
    this.fieldKey,
    super.key,
  });

  final Key checkboxKey;
  final Key? fieldKey;
  final bool checked;
  final LiveMarkdownEditingController controller;
  final FocusNode focusNode;
  final double zoom;
  final String? fontFamily;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context) {
    final accent = DesktopTokens.accent(context);
    final muted = DesktopTokens.inkTertiary(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.only(top: 5, right: 10),
            child: MouseRegion(
              cursor: SystemMouseCursors.click,
              child: GestureDetector(
                key: checkboxKey,
                behavior: HitTestBehavior.opaque,
                onTap: onToggle,
                child: Container(
                  width: 16,
                  height: 16,
                  decoration: BoxDecoration(
                    color: checked ? accent : Colors.transparent,
                    borderRadius: BorderRadius.circular(4),
                    border: Border.all(
                      color: checked
                          ? accent
                          : DesktopTokens.noteCardBorder(context),
                      width: 1.4,
                    ),
                  ),
                  child: checked
                      ? Center(
                          child: SettingsIcon(
                            SettingsGlyph.check,
                            size: 11,
                            color: DesktopTokens.onAccent(context),
                          ),
                        )
                      : null,
                ),
              ),
            ),
          ),
          Expanded(
            child: TextField(
              key: fieldKey,
              controller: controller,
              focusNode: focusNode,
              maxLines: null,
              keyboardType: TextInputType.multiline,
              textAlignVertical: TextAlignVertical.top,
              cursorColor: accent,
              style: TextStyle(
                fontFamily: fontFamily,
                fontSize: 15 * zoom,
                height: 1.6,
                color: checked ? muted : DesktopTokens.inkPrimary(context),
                decoration: checked ? TextDecoration.lineThrough : null,
                decorationColor: muted,
              ),
              decoration: const InputDecoration(
                isDense: true,
                filled: false,
                hoverColor: Colors.transparent,
                border: InputBorder.none,
                enabledBorder: InputBorder.none,
                focusedBorder: InputBorder.none,
                disabledBorder: InputBorder.none,
                errorBorder: InputBorder.none,
                focusedErrorBorder: InputBorder.none,
                contentPadding: EdgeInsets.symmetric(vertical: 1),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _LiveImageBlockCard extends StatefulWidget {
  const _LiveImageBlockCard({
    required this.image,
    required this.selected,
    required this.editingSource,
    required this.zoom,
    required this.onTap,
    required this.onEnterEditSource,
    required this.onCommitEditSource,
    required this.onDelete,
    super.key,
  });

  final LiveImageBlock image;
  final bool selected;
  final bool editingSource;
  final double zoom;
  final VoidCallback? onTap;
  final VoidCallback onEnterEditSource;
  final ValueChanged<String> onCommitEditSource;
  final VoidCallback onDelete;

  @override
  State<_LiveImageBlockCard> createState() => _LiveImageBlockCardState();
}

class _LiveImageBlockCardState extends State<_LiveImageBlockCard> {
  bool _hovered = false;
  TextEditingController? _sourceController;
  FocusNode? _sourceFocusNode;
  bool _committed = false;
  String? _resolvedUri;
  File? _resolvedFile;

  File? _resolveCachedLocalFile(String uri) {
    if (_resolvedUri == uri && _resolvedFile != null) {
      return _resolvedFile;
    }
    _resolvedUri = uri;
    _resolvedFile = resolveDesktopLocalImageFile(uri);
    return _resolvedFile;
  }

  @override
  void initState() {
    super.initState();
    if (widget.editingSource) {
      _initSourceEditor();
    }
  }

  @override
  void didUpdateWidget(covariant _LiveImageBlockCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!oldWidget.editingSource && widget.editingSource) {
      _initSourceEditor();
    } else if (oldWidget.editingSource && !widget.editingSource) {
      _disposeSourceEditor();
    }
  }

  @override
  void dispose() {
    _disposeSourceEditor();
    super.dispose();
  }

  void _initSourceEditor() {
    _committed = false;
    _sourceController?.dispose();
    _sourceFocusNode?.dispose();
    _sourceController = TextEditingController(text: widget.image.raw);
    _sourceFocusNode = FocusNode(
      debugLabel: 'desktop-live-image-source',
      onKeyEvent: (node, event) {
        if (event is KeyDownEvent &&
            event.logicalKey == LogicalKeyboardKey.escape) {
          _commitSource();
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
    )..addListener(() {
        if (_sourceFocusNode != null && !_sourceFocusNode!.hasFocus) {
          _commitSource();
        }
      });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _sourceFocusNode?.requestFocus();
      }
    });
  }

  void _disposeSourceEditor() {
    _sourceController?.dispose();
    _sourceFocusNode?.dispose();
    _sourceController = null;
    _sourceFocusNode = null;
  }

  void _commitSource() {
    if (_committed || !widget.editingSource) {
      return;
    }
    _committed = true;
    final text = _sourceController?.text ?? widget.image.raw;
    widget.onCommitEditSource(text);
  }

  Widget _buildImageContent(BuildContext context) {
    final uri = widget.image.uri.trim();
    final isNetwork = uri.startsWith('http://') || uri.startsWith('https://');
    if (isNetwork) {
      return Image.network(
        uri,
        fit: BoxFit.contain,
        errorBuilder: (context, _, __) => _buildFallback(context),
      );
    }
    final file = _resolveCachedLocalFile(uri);
    if (file == null) {
      return _buildFallback(context);
    }
    return Image.file(
      file,
      fit: BoxFit.contain,
      errorBuilder: (context, _, __) => _buildFallback(context),
    );
  }

  Widget _buildFallback(BuildContext context) {
    return Container(
      constraints: const BoxConstraints(minWidth: 220, maxWidth: 420),
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 20),
      color: DesktopTokens.listSurface(context),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        mainAxisAlignment: MainAxisAlignment.center,
        children: <Widget>[
          SettingsIcon(
            SettingsGlyph.image,
            color: DesktopTokens.inkTertiary(context),
          ),
          const SizedBox(height: 6),
          Text(
            widget.image.alt.isNotEmpty ? widget.image.alt : widget.image.uri,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: DesktopText.rowMeta(context).copyWith(
              color: DesktopTokens.inkSecondary(context),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (widget.editingSource) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: BoxDecoration(
            color: DesktopTokens.listSurface(context),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: DesktopTokens.accent(context),
              width: 1.5,
            ),
          ),
          child: Row(
            children: <Widget>[
              Expanded(
                child: TextField(
                  controller: _sourceController,
                  focusNode: _sourceFocusNode,
                  style: TextStyle(
                    fontSize: 13.5 * widget.zoom,
                    color: DesktopTokens.inkPrimary(context),
                  ),
                  decoration: const InputDecoration(
                    isDense: true,
                    border: InputBorder.none,
                    enabledBorder: InputBorder.none,
                    focusedBorder: InputBorder.none,
                    contentPadding: EdgeInsets.symmetric(vertical: 4),
                  ),
                  onSubmitted: (_) => _commitSource(),
                ),
              ),
              const SizedBox(width: 8),
              TextButton(
                onPressed: _commitSource,
                style: TextButton.styleFrom(
                  foregroundColor: DesktopTokens.accent(context),
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  minimumSize: const Size(0, 28),
                ),
                child: const Text('完成'),
              ),
            ],
          ),
        ),
      );
    }

    final borderColor = widget.selected
        ? DesktopTokens.accent(context)
        : DesktopTokens.noteCardBorder(context);
    final borderWidth = widget.selected ? 1.5 : 1.0;

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Align(
        alignment: Alignment.centerLeft,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560, maxHeight: 380),
          child: MouseRegion(
            cursor: SystemMouseCursors.click,
            onEnter: (_) => setState(() => _hovered = true),
            onExit: (_) => setState(() => _hovered = false),
            child: Stack(
              children: <Widget>[
                GestureDetector(
                  onTap: widget.onTap,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: Colors.transparent,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(
                        color: borderColor,
                        width: borderWidth,
                      ),
                    ),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(10),
                      child: _buildImageContent(context),
                    ),
                  ),
                ),
                Positioned(
                  top: 8,
                  right: 8,
                  child: AnimatedOpacity(
                    duration: const Duration(milliseconds: 120),
                    opacity: _hovered ? 1.0 : 0.0,
                    child: IgnorePointer(
                      ignoring: !_hovered,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 4,
                        ),
                        decoration: BoxDecoration(
                          color: DesktopTokens.elevatedSurface(context)
                              .withValues(alpha: 0.92),
                          borderRadius: BorderRadius.circular(8),
                          border: Border.all(
                            color: DesktopTokens.noteCardBorder(context),
                          ),
                          boxShadow: DesktopTokens.elevatedShadow(context),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: <Widget>[
                            _OverlayActionButton(
                              tooltip: '编辑源码',
                              glyph: SettingsGlyph.code,
                              color: DesktopTokens.inkSecondary(context),
                              onTap: widget.onEnterEditSource,
                            ),
                            const SizedBox(width: 4),
                            _OverlayActionButton(
                              tooltip: '删除',
                              glyph: SettingsGlyph.trash,
                              color: DesktopTokens.danger(context),
                              onTap: widget.onDelete,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _LiveImageGridTile extends StatefulWidget {
  const _LiveImageGridTile({
    required this.image,
    required this.selected,
    required this.onTap,
    required this.onEnterEditSource,
    required this.onDelete,
    super.key,
  });

  final LiveImageBlock image;
  final bool selected;
  final VoidCallback? onTap;
  final VoidCallback onEnterEditSource;
  final VoidCallback onDelete;

  @override
  State<_LiveImageGridTile> createState() => _LiveImageGridTileState();
}

class _LiveImageGridTileState extends State<_LiveImageGridTile> {
  bool _hovered = false;
  String? _resolvedUri;
  File? _resolvedFile;

  File? _resolveCachedLocalFile(String uri) {
    if (_resolvedUri == uri && _resolvedFile != null) {
      return _resolvedFile;
    }
    _resolvedUri = uri;
    _resolvedFile = resolveDesktopLocalImageFile(uri);
    return _resolvedFile;
  }

  Widget _buildImageContent(BuildContext context) {
    final uri = widget.image.uri.trim();
    final isNetwork = uri.startsWith('http://') || uri.startsWith('https://');
    if (isNetwork) {
      return Image.network(
        uri,
        fit: BoxFit.cover,
        errorBuilder: (context, _, __) => _buildFallback(context),
      );
    }
    final file = _resolveCachedLocalFile(uri);
    if (file == null) {
      return _buildFallback(context);
    }
    return Image.file(
      file,
      fit: BoxFit.cover,
      errorBuilder: (context, _, __) => _buildFallback(context),
    );
  }

  Widget _buildFallback(BuildContext context) {
    return ColoredBox(
      color: DesktopTokens.listSurface(context),
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(10),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              SettingsIcon(
                SettingsGlyph.image,
                color: DesktopTokens.inkTertiary(context),
              ),
              const SizedBox(height: 4),
              Text(
                widget.image.alt.isNotEmpty
                    ? widget.image.alt
                    : widget.image.uri,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: DesktopText.rowMeta(context).copyWith(
                  color: DesktopTokens.inkSecondary(context),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final borderColor = widget.selected
        ? DesktopTokens.accent(context)
        : DesktopTokens.noteCardBorder(context);
    final borderWidth = widget.selected ? 1.5 : 1.0;

    return AspectRatio(
      aspectRatio: 1,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: Stack(
          fit: StackFit.expand,
          children: <Widget>[
            GestureDetector(
              onTap: widget.onTap,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: Colors.transparent,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(
                    color: borderColor,
                    width: borderWidth,
                  ),
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: _buildImageContent(context),
                ),
              ),
            ),
            Positioned(
              top: 6,
              right: 6,
              child: AnimatedOpacity(
                duration: const Duration(milliseconds: 120),
                opacity: _hovered ? 1.0 : 0.0,
                child: IgnorePointer(
                  ignoring: !_hovered,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 4,
                    ),
                    decoration: BoxDecoration(
                      color: DesktopTokens.elevatedSurface(context)
                          .withValues(alpha: 0.92),
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(
                        color: DesktopTokens.noteCardBorder(context),
                      ),
                      boxShadow: DesktopTokens.elevatedShadow(context),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        _OverlayActionButton(
                          tooltip: '编辑源码',
                          glyph: SettingsGlyph.code,
                          color: DesktopTokens.inkSecondary(context),
                          onTap: widget.onEnterEditSource,
                        ),
                        const SizedBox(width: 4),
                        _OverlayActionButton(
                          tooltip: '删除',
                          glyph: SettingsGlyph.trash,
                          color: DesktopTokens.danger(context),
                          onTap: widget.onDelete,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _OverlayActionButton extends StatelessWidget {
  const _OverlayActionButton({
    required this.tooltip,
    required this.glyph,
    required this.color,
    required this.onTap,
  });

  final String tooltip;
  final SettingsGlyph glyph;
  final Color color;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: Material(
          color: Colors.transparent,
          borderRadius: BorderRadius.circular(6),
          child: InkWell(
            onTap: onTap,
            hoverColor: DesktopTokens.hover(context),
            borderRadius: BorderRadius.circular(6),
            child: Padding(
              padding: const EdgeInsets.all(4),
              child: SettingsIcon(glyph, size: 15, color: color),
            ),
          ),
        ),
      ),
    );
  }
}
