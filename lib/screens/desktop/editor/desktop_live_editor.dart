/// Windows 桌面端单画布 Live Preview 文档流编辑器（Typora / Obsidian 风格）。
///
/// 将纯 Markdown 正文按块切分为有序的 `TextSegment → ImageSegment → TextSegment`
/// 文档流，同时保持：
/// - 宿主 `widget.controller` 始终持有完整、无损的纯 Markdown 正文；
/// - 文本分段控制器按索引复用，确保 CJK 输入法组词与光标不跳动、不丢字；
/// - 宿主快捷键（Ctrl+B/I/K/`/`/E/F/H/J/`=`/`-`/`0`、Enter 智能续行、Tab 缩进）
///   通过外层 `Focus(focusNode: widget.focusNode)` 自然冒泡工作，不重复触发；
/// - 独立图片块原地以自然比例内联渲染（无黑边、无底栏图库堆叠），支持键盘选中删除、
///   悬停「编辑源码」与「删除」、点击打开灯箱；
/// - 待办复选框就近渲染在其所属文本块下方，点击直接写回 `[ ]` ↔ `[x]`。
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:inkpaper/screens/desktop/desktop_style.dart';
import 'package:inkpaper/screens/desktop/editor/live_markdown_blocks.dart';
import 'package:inkpaper/screens/desktop/editor/live_markdown_controller.dart';
import 'package:inkpaper/utils/attachment_cache.dart';
import 'package:inkpaper/utils/local_file_uri.dart';
import 'package:inkpaper/utils/markdown_fence.dart';
import 'package:inkpaper/utils/todo_parser.dart';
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

class _SegmentEntry {
  _SegmentEntry({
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
    this.focusNode,
    this.hintText,
    this.fieldKey,
    this.inputFormatters,
    this.onPasteImage,
    this.onImageTap,
    this.headerWidget,
    super.key,
  });

  static const double _maxContentWidth = 740;

  final TextEditingController controller;
  final ScrollController scrollController;
  final double zoom;
  final FocusNode? focusNode;
  final String? hintText;
  final Key? fieldKey;
  final List<TextInputFormatter>? inputFormatters;
  final Future<bool> Function()? onPasteImage;
  final ValueChanged<String>? onImageTap;
  final Widget? headerWidget;

  @override
  State<DesktopLiveEditor> createState() => _DesktopLiveEditorState();
}

class _DesktopLiveEditorState extends State<DesktopLiveEditor> {
  final List<_SegmentEntry> _segments = <_SegmentEntry>[];
  late final FocusNode _imageSelectionFocusNode;
  FocusNode? _ownedHostFocusNode;

  List<LiveMarkdownBlock> _blocks = const <LiveMarkdownBlock>[];
  int _activeTextIndex = 0;
  int? _selectedImageBlockIndex;
  int? _editingImageBlockIndex;

  bool _syncingFromSegment = false;
  bool _syncingFromHost = false;
  bool _forwardingHostFocus = false;

  FocusNode get _hostFocusNode =>
      widget.focusNode ?? (_ownedHostFocusNode ??= FocusNode());

  @override
  void initState() {
    super.initState();
    _imageSelectionFocusNode = FocusNode(
      debugLabel: 'desktop-live-image-selection',
      onKeyEvent: _handleSelectedImageKeyEvent,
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
      });
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_handleHostControllerChanged);
    (widget.focusNode ?? _ownedHostFocusNode)
        ?.removeListener(_handleHostFocusChanged);
    _imageSelectionFocusNode.dispose();
    for (final entry in _segments) {
      _disposeSegment(entry);
    }
    _segments.clear();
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

  void _handleHostFocusChanged() {
    if (_forwardingHostFocus || !mounted) {
      return;
    }
    // 当宿主直接对 widget.focusNode 调用 requestFocus() 时，将主焦点转发到
    // 当前活跃（或首个）文本分段，确保键盘输入与光标立即可用。
    if (_hostFocusNode.hasPrimaryFocus && _segments.isNotEmpty) {
      if (_editingImageBlockIndex != null) {
        return;
      }
      _forwardingHostFocus = true;
      final targetIndex = _activeTextIndex.clamp(0, _segments.length - 1);
      _segments[targetIndex].focusNode.requestFocus();
      _forwardingHostFocus = false;
    }
  }

  void _handleHostControllerChanged() {
    if (_syncingFromSegment || !mounted) {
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
    return 0;
  }

  void _rebuildBlocksFromHost({required bool requestSelectionFocus}) {
    _syncingFromHost = true;
    try {
      final fullText = widget.controller.text;
      final hostSel = widget.controller.selection;
      final nextBlocks = parseLiveMarkdownBlocks(fullText);
      _blocks = nextBlocks;

      final textBlockIndices = <int>[];
      for (var i = 0; i < nextBlocks.length; i++) {
        if (nextBlocks[i] is LiveTextBlock) {
          textBlockIndices.add(i);
        }
      }

      // 复用已有控制器与 FocusNode，仅在增多时创建、减少时销毁。
      while (_segments.length < textBlockIndices.length) {
        final segIdx = _segments.length;
        final controller = LiveMarkdownEditingController(
          zoom: widget.zoom,
        );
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

      int? targetSegIndex;
      TextSelection? targetLocalSelection;
      if (hostSel.isValid) {
        final extent = hostSel.extentOffset.clamp(0, fullText.length);
        for (var segIdx = 0; segIdx < textBlockIndices.length; segIdx++) {
          final blockIdx = textBlockIndices[segIdx];
          final block = nextBlocks[blockIdx] as LiveTextBlock;
          final isMatch = (extent >= block.start && extent <= block.end) ||
              (segIdx == textBlockIndices.length - 1 && extent > block.end);
          if (isMatch) {
            targetSegIndex = segIdx;
            final localBase =
                (hostSel.baseOffset - block.start).clamp(0, block.text.length);
            final localExtent = (hostSel.extentOffset - block.start)
                .clamp(0, block.text.length);
            targetLocalSelection = TextSelection(
              baseOffset: localBase,
              extentOffset: localExtent,
            );
            break;
          }
        }
      }

      for (var segIdx = 0; segIdx < textBlockIndices.length; segIdx++) {
        final blockIdx = textBlockIndices[segIdx];
        final block = nextBlocks[blockIdx] as LiveTextBlock;
        final entry = _segments[segIdx];
        entry.blockIndex = blockIdx;

        final textChanged = entry.controller.text != block.text;
        final isTarget =
            targetSegIndex == segIdx && targetLocalSelection != null;
        if (textChanged) {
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
      if (_editingImageBlockIndex != null &&
          (_editingImageBlockIndex! >= nextBlocks.length ||
              nextBlocks[_editingImageBlockIndex!] is! LiveImageBlock)) {
        _editingImageBlockIndex = null;
      }

      if (targetSegIndex != null) {
        _activeTextIndex = targetSegIndex;
        if (requestSelectionFocus && _segments.isNotEmpty) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted ||
                _editingImageBlockIndex != null ||
                _selectedImageBlockIndex != null) {
              return;
            }
            if (targetSegIndex! < _segments.length &&
                !_segments[targetSegIndex].focusNode.hasFocus) {
              _segments[targetSegIndex].focusNode.requestFocus();
            }
          });
        }
      } else if (_activeTextIndex >= _segments.length) {
        _activeTextIndex = _segments.isEmpty ? 0 : _segments.length - 1;
      }
    } finally {
      _syncingFromHost = false;
    }
  }

  void _handleSegmentFocusChanged(int segIdx) {
    if (!mounted || segIdx < 0 || segIdx >= _segments.length) {
      return;
    }
    final entry = _segments[segIdx];
    if (entry.focusNode.hasFocus) {
      _activeTextIndex = segIdx;
      if (_selectedImageBlockIndex != null) {
        setState(() => _selectedImageBlockIndex = null);
      }
      _mirrorSegmentSelectionToHost(segIdx);
    }
  }

  void _mirrorSegmentSelectionToHost(int segIdx) {
    if (_syncingFromHost || segIdx < 0 || segIdx >= _segments.length) {
      return;
    }
    final entry = _segments[segIdx];
    if (entry.blockIndex < 0 || entry.blockIndex >= _blocks.length) {
      return;
    }
    final block = _blocks[entry.blockIndex];
    if (block is! LiveTextBlock) {
      return;
    }
    final localSel = entry.controller.selection;
    if (!localSel.isValid) {
      return;
    }
    final hostLen = widget.controller.text.length;
    final globalBase = (block.start + localSel.baseOffset).clamp(0, hostLen);
    final globalExtent =
        (block.start + localSel.extentOffset).clamp(0, hostLen);
    final globalSel =
        TextSelection(baseOffset: globalBase, extentOffset: globalExtent);
    if (widget.controller.selection != globalSel) {
      _syncingFromSegment = true;
      try {
        widget.controller.selection = globalSel;
      } finally {
        _syncingFromSegment = false;
      }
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
      return;
    }

    final updatedBlocks = List<LiveMarkdownBlock>.from(_blocks);
    updatedBlocks[entry.blockIndex] = currentBlock.copyWith(
      text: newText,
      isSynthetic: currentBlock.isSynthetic && newText.isEmpty,
    );
    final reindexed = reindexLiveMarkdownBlocks(updatedBlocks);
    final fullText = joinLiveMarkdownBlocks(reindexed);
    final updatedBlock = reindexed[entry.blockIndex] as LiveTextBlock;

    final globalSel = localSel.isValid
        ? TextSelection(
            baseOffset: (updatedBlock.start + localSel.baseOffset)
                .clamp(0, fullText.length),
            extentOffset: (updatedBlock.start + localSel.extentOffset)
                .clamp(0, fullText.length),
          )
        : TextSelection.collapsed(offset: updatedBlock.end);

    _blocks = reindexed;
    _syncingFromSegment = true;
    try {
      widget.controller.value = TextEditingValue(
        text: fullText,
        selection: globalSel,
      );
    } finally {
      _syncingFromSegment = false;
    }

    // 同步刷新就近待办行（如用户输入或删除 `- [ ] `）。
    setState(() {});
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
      if (prevBlockIndex >= 0 && _blocks[prevBlockIndex] is LiveImageBlock) {
        setState(() => _selectedImageBlockIndex = prevBlockIndex);
        _imageSelectionFocusNode.requestFocus();
        return KeyEventResult.handled;
      }
    }

    if (key == LogicalKeyboardKey.arrowDown && sel.isValid) {
      final extent = sel.extentOffset.clamp(0, text.length);
      final hasNewlineAfter = text.indexOf('\n', extent) != -1;
      if (!hasNewlineAfter && segIdx + 1 < _segments.length) {
        _focusSegmentAt(segIdx + 1, 0);
        return KeyEventResult.handled;
      }
    }

    if (key == LogicalKeyboardKey.arrowUp && sel.isValid) {
      final base = sel.baseOffset.clamp(0, text.length);
      final hasNewlineBefore =
          base > 0 && text.lastIndexOf('\n', base - 1) != -1;
      if (!hasNewlineBefore && segIdx - 1 >= 0) {
        _focusSegmentAt(
          segIdx - 1,
          _segments[segIdx - 1].controller.text.length,
        );
        return KeyEventResult.handled;
      }
    }

    return KeyEventResult.ignored;
  }

  KeyEventResult _handleSelectedImageKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final imageIdx = _selectedImageBlockIndex;
    if (imageIdx == null ||
        imageIdx < 0 ||
        imageIdx >= _blocks.length ||
        _blocks[imageIdx] is! LiveImageBlock) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.backspace ||
        key == LogicalKeyboardKey.delete) {
      _removeImageAtBlock(imageIdx);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowDown ||
        key == LogicalKeyboardKey.arrowRight) {
      final next = _nextTextSegmentAfter(imageIdx);
      if (next != null) {
        setState(() => _selectedImageBlockIndex = null);
        _focusSegmentAt(next, 0);
        return KeyEventResult.handled;
      }
    }
    if (key == LogicalKeyboardKey.arrowUp ||
        key == LogicalKeyboardKey.arrowLeft) {
      final prev = _prevTextSegmentBefore(imageIdx);
      if (prev != null) {
        setState(() => _selectedImageBlockIndex = null);
        _focusSegmentAt(prev, _segments[prev].controller.text.length);
        return KeyEventResult.handled;
      }
    }
    if (key == LogicalKeyboardKey.escape) {
      final target =
          _nextTextSegmentAfter(imageIdx) ?? _prevTextSegmentBefore(imageIdx);
      setState(() => _selectedImageBlockIndex = null);
      if (target != null) {
        _focusSegmentAt(target, 0);
      }
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  int? _nextTextSegmentAfter(int blockIndex) {
    for (var i = blockIndex + 1; i < _blocks.length; i++) {
      if (_blocks[i] is LiveTextBlock) {
        return _textSegmentIndexForBlock(i);
      }
    }
    return null;
  }

  int? _prevTextSegmentBefore(int blockIndex) {
    for (var i = blockIndex - 1; i >= 0; i--) {
      if (_blocks[i] is LiveTextBlock) {
        return _textSegmentIndexForBlock(i);
      }
    }
    return null;
  }

  void _focusSegmentAt(int segIdx, int offset) {
    if (segIdx < 0 || segIdx >= _segments.length) {
      return;
    }
    final entry = _segments[segIdx];
    final clamped = offset.clamp(0, entry.controller.text.length);
    _activeTextIndex = segIdx;
    entry.controller.selection = TextSelection.collapsed(offset: clamped);
    entry.focusNode.requestFocus();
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

  void _toggleTodoInBlock(int blockIndex, int localLineNumber) {
    if (blockIndex < 0 || blockIndex >= _blocks.length) {
      return;
    }
    final block = _blocks[blockIndex];
    if (block is! LiveTextBlock) {
      return;
    }
    final updated = TodoParser.toggleTodoAtLine(block.text, localLineNumber);
    if (updated == block.text) {
      return;
    }
    final segIdx = _textSegmentIndexForBlock(blockIndex);
    if (segIdx >= _segments.length) {
      return;
    }
    final entry = _segments[segIdx];
    final sel = entry.controller.selection;
    final nextOffset = sel.isValid
        ? sel.extentOffset.clamp(0, updated.length)
        : updated.length;
    entry.controller.value = TextEditingValue(
      text: updated,
      selection: TextSelection.collapsed(offset: nextOffset),
    );
  }

  void _removeImageAtBlock(int blockIndex) {
    if (blockIndex < 0 || blockIndex >= _blocks.length) {
      return;
    }
    final block = _blocks[blockIndex];
    if (block is! LiveImageBlock) {
      return;
    }
    final fullText = widget.controller.text;
    final nextText = removeLiveImageFromMarkdown(fullText, block);
    final cursor = block.start.clamp(0, nextText.length);
    setState(() {
      _selectedImageBlockIndex = null;
      _editingImageBlockIndex = null;
    });
    widget.controller.value = TextEditingValue(
      text: nextText,
      selection: TextSelection.collapsed(offset: cursor),
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _segments.isNotEmpty) {
        final target = _activeTextIndex.clamp(0, _segments.length - 1);
        _segments[target].focusNode.requestFocus();
      }
    });
  }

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

  TextStyle _editorStyle(BuildContext context) {
    return TextStyle(
      fontSize: 15 * widget.zoom,
      height: 1.75,
      color: DesktopTokens.inkPrimary(context),
    );
  }

  Widget _buildTextSegment(
    BuildContext context,
    int blockIndex,
    int segIdx,
    LiveTextBlock block,
  ) {
    final scheme = Theme.of(context).colorScheme;
    final entry = _segments[segIdx];
    final isPrimaryField = segIdx == 0;
    final showHint = _blocks.length == 1 && block.text.isEmpty;

    final field = TextField(
      key: isPrimaryField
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
          fontSize: 15 * widget.zoom,
          height: 1.75,
          color: scheme.onSurface.withValues(alpha: 0.35),
        ),
        contentPadding: const EdgeInsets.symmetric(vertical: 2),
      ),
    );

    final editorField = widget.onPasteImage == null
        ? field
        : Shortcuts(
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

    final todos = TodoParser.parseTodos(block.text);
    if (todos.isEmpty) {
      return editorField;
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        editorField,
        Padding(
          padding: const EdgeInsets.only(top: 4, bottom: 8),
          child: Column(
            key: segIdx == 0
                ? const Key('desktop-live-todo-list')
                : ValueKey<String>('desktop-live-todo-list-$segIdx'),
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              for (final todo in todos)
                _LiveTodoRow(
                  key: ValueKey<String>(
                    'desktop-live-todo-${block.startLine + todo.lineNumber}',
                  ),
                  todo: todo,
                  onToggle: () =>
                      _toggleTodoInBlock(blockIndex, todo.lineNumber),
                ),
            ],
          ),
        ),
      ],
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

  void _focusTrailingSegment() {
    if (_segments.isEmpty) {
      return;
    }
    final lastIdx = _segments.length - 1;
    setState(() => _selectedImageBlockIndex = null);
    _focusSegmentAt(lastIdx, _segments[lastIdx].controller.text.length);
  }

  @override
  Widget build(BuildContext context) {
    final children = <Widget>[];
    if (widget.headerWidget != null) {
      children.add(widget.headerWidget!);
    }

    final renderItems = groupLiveMarkdownBlocks(_blocks);
    for (final item in renderItems) {
      switch (item) {
        case LiveRenderTextItem():
          if (item.segmentIndex < _segments.length) {
            children.add(
              _buildTextSegment(
                context,
                item.blockIndex,
                item.segmentIndex,
                item.block,
              ),
            );
          }
        case LiveRenderSingleImageItem():
          children.add(_buildImageSegment(item.blockIndex, item.block));
        case LiveRenderImageGridItem():
          children.add(_buildImageGrid(context, item.images));
      }
    }

    // 隐藏的键盘选中焦点节点，用于在 Backspace 选中图片块时接收删除 / 方向键。
    children.add(
      Focus(
        focusNode: _imageSelectionFocusNode,
        skipTraversal: true,
        child: const SizedBox.shrink(),
      ),
    );

    // 点击文档流下方空白区域聚焦到末尾文本分段。
    children.add(
      GestureDetector(
        behavior: HitTestBehavior.translucent,
        onTap: _focusTrailingSegment,
        child: const SizedBox(height: 120),
      ),
    );

    return Focus(
      focusNode: _hostFocusNode,
      skipTraversal: true,
      child: Scrollbar(
        controller: widget.scrollController,
        child: SingleChildScrollView(
          controller: widget.scrollController,
          padding: const EdgeInsets.fromLTRB(22, 16, 22, 76),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(
                maxWidth: DesktopLiveEditor._maxContentWidth,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: children,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _LiveTodoRow extends StatelessWidget {
  const _LiveTodoRow({
    required this.todo,
    required this.onToggle,
    super.key,
  });

  final TodoItem todo;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context) {
    final accent = DesktopTokens.accent(context);
    final checked = todo.checked;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      child: InkWell(
        onTap: onToggle,
        hoverColor: DesktopTokens.hover(context),
        borderRadius: BorderRadius.circular(6),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
          child: Row(
            children: <Widget>[
              Container(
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
              const SizedBox(width: 9),
              Expanded(
                child: Text(
                  todo.text,
                  style: TextStyle(
                    fontSize: 13.5,
                    height: 1.4,
                    color: checked
                        ? DesktopTokens.inkTertiary(context)
                        : DesktopTokens.inkPrimary(context),
                    decoration: checked ? TextDecoration.lineThrough : null,
                    decorationColor: DesktopTokens.inkTertiary(context),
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
    final file = resolveDesktopLocalImageFile(uri);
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
    final file = resolveDesktopLocalImageFile(uri);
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
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(6),
          hoverColor: DesktopTokens.hover(context),
          child: Padding(
            padding: const EdgeInsets.all(4),
            child: SettingsIcon(glyph, size: 14, color: color),
          ),
        ),
      ),
    );
  }
}
