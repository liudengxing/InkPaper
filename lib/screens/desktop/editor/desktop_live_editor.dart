/// Windows 桌面端单画布 Live Preview 编辑器。
///
/// 保持唯一一个 [TextField]（确保 IME 组词、选区、Ctrl+A、Ctrl+F、`/` 斜杠命令、
/// `#` 标签补全与 Undo 栈 100% 可靠），并在同一个 740px 居中可滚动文档列内实时同步
/// 可交互块级元素：
/// - 待办清单交互勾选（直接写回对应行的 `[ ]` ↔ `[x]`）；
/// - 图片圆角预览卡片（点击打开灯箱，悬停支持「定位」与「删除」）。
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:inkpaper/screens/desktop/desktop_style.dart';
import 'package:inkpaper/utils/local_file_uri.dart';
import 'package:inkpaper/utils/markdown_fence.dart';
import 'package:inkpaper/utils/todo_parser.dart';
import 'package:inkpaper/widgets/settings_icons.dart';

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

/// 单画布 Live Preview 编辑器组件。
class DesktopLiveEditor extends StatelessWidget {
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

  TextStyle _editorStyle(BuildContext context) {
    return TextStyle(
      fontSize: 15 * zoom,
      height: 1.75,
      color: DesktopTokens.inkPrimary(context),
    );
  }

  Future<void> _handlePasteIntent(BuildContext context) async {
    final onImage = onPasteImage;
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
    if (!context.mounted || text == null || text.isEmpty) {
      return;
    }
    final value = controller.value;
    final selection = value.selection;
    final start = selection.isValid ? selection.start : value.text.length;
    final end = selection.isValid ? selection.end : value.text.length;
    final newText = value.text.replaceRange(start, end, text);
    controller.value = TextEditingValue(
      text: newText,
      selection: TextSelection.collapsed(offset: start + text.length),
    );
  }

  void _toggleTodo(TodoItem todo) {
    final current = controller.text;
    final updated = TodoParser.toggleTodoAtLine(current, todo.lineNumber);
    if (updated == current) {
      return;
    }
    final sel = controller.selection;
    final nextOffset = sel.isValid
        ? sel.extentOffset.clamp(0, updated.length)
        : updated.length;
    controller.value = TextEditingValue(
      text: updated,
      selection: TextSelection.collapsed(offset: nextOffset),
    );
  }

  void _locateImage(LiveMarkdownImage image) {
    final length = controller.text.length;
    final start = image.start.clamp(0, length);
    final end = image.end.clamp(start, length);
    controller.selection = TextSelection(baseOffset: start, extentOffset: end);
    focusNode?.requestFocus();
  }

  void _removeImage(LiveMarkdownImage image) {
    final text = controller.text;
    if (image.start < 0 ||
        image.end > text.length ||
        image.start >= image.end) {
      return;
    }
    var start = image.start;
    var end = image.end;
    // 若图片独占一行且前后存在空行，温和收掉多余换行避免留下双空行。
    if (start > 0 &&
        text[start - 1] == '\n' &&
        end < text.length &&
        text[end] == '\n') {
      end += 1;
    } else if (start > 0 && text[start - 1] == '\n' && end == text.length) {
      start -= 1;
    }
    final nextText = text.replaceRange(start, end, '');
    final cursor = start.clamp(0, nextText.length);
    controller.value = TextEditingValue(
      text: nextText,
      selection: TextSelection.collapsed(offset: cursor),
    );
    focusNode?.requestFocus();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final field = TextField(
      key: fieldKey,
      controller: controller,
      focusNode: focusNode,
      maxLines: null,
      keyboardType: TextInputType.multiline,
      textAlignVertical: TextAlignVertical.top,
      style: _editorStyle(context),
      cursorColor: DesktopTokens.accent(context),
      inputFormatters: inputFormatters,
      decoration: InputDecoration(
        filled: false,
        hoverColor: Colors.transparent,
        border: InputBorder.none,
        enabledBorder: InputBorder.none,
        focusedBorder: InputBorder.none,
        disabledBorder: InputBorder.none,
        errorBorder: InputBorder.none,
        focusedErrorBorder: InputBorder.none,
        hintText: hintText ?? '开始记录…',
        hintStyle: TextStyle(
          fontSize: 15 * zoom,
          height: 1.75,
          color: scheme.onSurface.withValues(alpha: 0.35),
        ),
        contentPadding: const EdgeInsets.only(bottom: 20),
      ),
    );

    final editorField = onPasteImage == null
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
                    unawaited(_handlePasteIntent(context));
                    return null;
                  },
                ),
              },
              child: field,
            ),
          );

    return Scrollbar(
      controller: scrollController,
      child: SingleChildScrollView(
        controller: scrollController,
        padding: const EdgeInsets.fromLTRB(22, 16, 22, 76),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: _maxContentWidth),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                if (headerWidget != null) headerWidget!,
                editorField,
                ValueListenableBuilder<TextEditingValue>(
                  valueListenable: controller,
                  builder: (context, value, _) {
                    final todos = TodoParser.parseTodos(value.text);
                    final images = parseLiveMarkdownImages(value.text);
                    if (todos.isEmpty && images.isEmpty) {
                      return const SizedBox.shrink();
                    }
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        const SizedBox(height: 8),
                        DesktopTokens.hairlineDivider(context),
                        if (todos.isNotEmpty) ...<Widget>[
                          const SizedBox(height: 12),
                          _LiveTodoStrip(
                            todos: todos,
                            onToggle: _toggleTodo,
                          ),
                        ],
                        if (images.isNotEmpty) ...<Widget>[
                          const SizedBox(height: 14),
                          _LiveImageGallery(
                            images: images,
                            onTap: onImageTap,
                            onLocate: _locateImage,
                            onDelete: _removeImage,
                          ),
                        ],
                      ],
                    );
                  },
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _LiveTodoStrip extends StatelessWidget {
  const _LiveTodoStrip({
    required this.todos,
    required this.onToggle,
  });

  final List<TodoItem> todos;
  final ValueChanged<TodoItem> onToggle;

  @override
  Widget build(BuildContext context) {
    return Column(
      key: const Key('desktop-live-todo-list'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.only(bottom: 6),
          child: Text(
            '待办清单 (${todos.where((t) => t.checked).length}/${todos.length})',
            style: DesktopText.rowMeta(context).copyWith(
              color: DesktopTokens.inkTertiary(context),
              fontWeight: FontWeight.w500,
            ),
          ),
        ),
        for (final todo in todos)
          _LiveTodoRow(
            key: ValueKey<String>('desktop-live-todo-${todo.lineNumber}'),
            todo: todo,
            onToggle: () => onToggle(todo),
          ),
      ],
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
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 5),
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

class _LiveImageGallery extends StatelessWidget {
  const _LiveImageGallery({
    required this.images,
    required this.onTap,
    required this.onLocate,
    required this.onDelete,
  });

  final List<LiveMarkdownImage> images;
  final ValueChanged<String>? onTap;
  final ValueChanged<LiveMarkdownImage> onLocate;
  final ValueChanged<LiveMarkdownImage> onDelete;

  @override
  Widget build(BuildContext context) {
    return Wrap(
      key: const Key('desktop-live-image-gallery'),
      spacing: 12,
      runSpacing: 12,
      children: <Widget>[
        for (final image in images)
          _LiveImageCard(
            key: ValueKey<String>(
              'desktop-live-image-${image.start}-${image.uri}',
            ),
            image: image,
            onTap: onTap == null ? null : () => onTap!(image.uri),
            onLocate: () => onLocate(image),
            onDelete: () => onDelete(image),
          ),
      ],
    );
  }
}

class _LiveImageCard extends StatefulWidget {
  const _LiveImageCard({
    required this.image,
    required this.onTap,
    required this.onLocate,
    required this.onDelete,
    super.key,
  });

  final LiveMarkdownImage image;
  final VoidCallback? onTap;
  final VoidCallback onLocate;
  final VoidCallback onDelete;

  @override
  State<_LiveImageCard> createState() => _LiveImageCardState();
}

class _LiveImageCardState extends State<_LiveImageCard> {
  bool _hovered = false;

  Widget _buildImageContent(BuildContext context) {
    final uri = widget.image.uri.trim();
    final isNetwork = uri.startsWith('http://') || uri.startsWith('https://');
    if (isNetwork) {
      return Image.network(
        uri,
        fit: BoxFit.cover,
        width: 240,
        height: 150,
        errorBuilder: (context, _, __) => _buildFallback(context),
      );
    }
    final localPath = localPathFromFileUri(uri);
    final file = File(localPath);
    if (localPath.isEmpty || !file.existsSync()) {
      return _buildFallback(context);
    }
    return Image.file(
      file,
      fit: BoxFit.cover,
      width: 240,
      height: 150,
      errorBuilder: (context, _, __) => _buildFallback(context),
    );
  }

  Widget _buildFallback(BuildContext context) {
    return Container(
      width: 240,
      height: 112,
      padding: const EdgeInsets.all(12),
      color: DesktopTokens.listSurface(context),
      child: Column(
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
    final radius = BorderRadius.circular(10);
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: Stack(
        children: <Widget>[
          GestureDetector(
            onTap: widget.onTap,
            child: Container(
              decoration: BoxDecoration(
                color: DesktopTokens.noteCardSurface(context),
                borderRadius: radius,
                border: Border.all(
                  color: DesktopTokens.noteCardBorder(context),
                ),
              ),
              clipBehavior: Clip.antiAlias,
              child: _buildImageContent(context),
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
                    color: DesktopTokens.elevatedSurface(context),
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
                        tooltip: '定位图片源码',
                        glyph: SettingsGlyph.search,
                        color: DesktopTokens.inkSecondary(context),
                        onTap: widget.onLocate,
                      ),
                      const SizedBox(width: 4),
                      _OverlayActionButton(
                        tooltip: '删除图片引用',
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
