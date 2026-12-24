import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:inkpaper/models/note_model.dart';
import 'package:inkpaper/platform/app_storage.dart';
import 'package:inkpaper/platform/desktop_clipboard_service.dart';
import 'package:inkpaper/platform/platform_capabilities.dart';
import 'package:inkpaper/providers/app_provider.dart';
import 'package:inkpaper/screens/desktop/desktop_note_text.dart';
import 'package:inkpaper/screens/desktop/desktop_paper.dart';
import 'package:inkpaper/screens/desktop/desktop_style.dart';
import 'package:inkpaper/screens/desktop/editor/desktop_drop_zone.dart';
import 'package:inkpaper/screens/desktop/editor/desktop_image_lightbox.dart';
import 'package:inkpaper/screens/desktop/editor/desktop_media_import.dart';
import 'package:inkpaper/screens/desktop/editor/editor_find_replace_bar.dart';
import 'package:inkpaper/screens/desktop/editor/editor_split_view.dart';
import 'package:inkpaper/screens/desktop/editor/editor_status_bar.dart';
import 'package:inkpaper/screens/desktop/editor/markdown_smart_editing.dart';
import 'package:inkpaper/utils/logger.dart';
import 'package:inkpaper/utils/snackbar_utils.dart';
import 'package:inkpaper/utils/thumb_cache.dart';
import 'package:inkpaper/utils/todo_parser.dart';
import 'package:inkpaper/widgets/memos_markdown_renderer.dart';
import 'package:inkpaper/widgets/settings_icons.dart';
import 'package:inkpaper/widgets/settings_kit.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

/// 右侧编辑区：Markdown 编辑 / 预览、工具栏、图片与附件插入、自动保存与保存状态。
///
/// [note] 为空时是「新建草稿」模式：第一次保存才真正落库（Ctrl+S 或点保存）。
class DesktopEditorPane extends StatefulWidget {
  const DesktopEditorPane({
    required this.note,
    required this.onCreated,
    required this.onDeleted,
    required this.onCancelDraft,
    required this.onTagTap,
    super.key,
    this.draftContent,
    this.autoFocus = false,
    this.viewMode = EditorViewMode.edit,
    this.onViewModeChanged,
    this.zenMode = false,
    this.onToggleZenMode,
  });

  final Note? note;
  final String? draftContent;
  final bool autoFocus;
  final ValueChanged<Note> onCreated;
  final ValueChanged<Note> onDeleted;
  final VoidCallback onCancelDraft;
  final ValueChanged<String> onTagTap;

  /// 编辑器三态视图（纯编辑 / 分栏 / 纯阅读）；由壳层布局控制器注入。
  final EditorViewMode viewMode;

  /// 视图模式切换回调；为空时面板内部维护本地三态（独立使用 / 测试）。
  final ValueChanged<EditorViewMode>? onViewModeChanged;

  /// 是否处于禅模式（隐藏导航 / 列表，编辑区居中限宽）。
  final bool zenMode;

  /// 切换禅模式（编辑区头部线框按钮回调）；为空时不显示该按钮。
  final VoidCallback? onToggleZenMode;

  @override
  State<DesktopEditorPane> createState() => DesktopEditorPaneState();
}

class DesktopEditorPaneState extends State<DesktopEditorPane> {
  static const Duration _autoSaveDelay = Duration(milliseconds: 900);

  late final TextEditingController _controller;
  final FocusNode _focusNode = FocusNode();
  Timer? _debounce;

  /// 最近一次确认已落库的正文（trimRight 后）。
  String _savedContent = '';

  bool _dirty = false;
  bool _saving = false;
  DateTime? _savedAt;

  /// 未注入 [DesktopEditorPane.onViewModeChanged] 时使用的本地三态视图。
  late EditorViewMode _localViewMode;

  /// 正文缩放（0.9–1.4，状态栏 +/- 调整）。
  double _zoom = 1.0;

  /// 文内查找 / 替换浮条状态。
  bool _findOpen = false;
  bool _findShowReplace = false;
  int _findSession = 0;

  /// Markdown 智能编辑纯逻辑（Enter 续行 / Tab 缩进 / 格式化 / 成对闭合）。
  static const MarkdownSmartEditing _smartEditing = MarkdownSmartEditing();

  /// 剪贴板贴图服务（Ctrl+V 先查图片，无图回退纯文本粘贴）。
  final DesktopClipboardService _clipboardService = DesktopClipboardService();

  bool get isDraft => widget.note == null;

  EditorViewMode get _viewMode =>
      widget.onViewModeChanged != null ? widget.viewMode : _localViewMode;

  @override
  void initState() {
    super.initState();
    final initial = widget.note?.content ?? widget.draftContent ?? '';
    _controller = TextEditingController(text: initial);
    _localViewMode = widget.viewMode;
    _savedContent = (widget.note?.content ?? '').trimRight();
    _dirty = widget.note == null && _controller.text.trim().isNotEmpty;
    _controller.addListener(_handleTextChanged);
    _focusNode.onKeyEvent = _handleEditorKeyEvent;
    if (widget.autoFocus) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          _focusNode.requestFocus();
        }
      });
    }
  }

  @override
  void didUpdateWidget(covariant DesktopEditorPane oldWidget) {
    super.didUpdateWidget(oldWidget);
    final oldId = oldWidget.note?.id;
    final newId = widget.note?.id;
    if (oldId != newId) {
      // 切换到另一篇笔记（或草稿）：重置编辑状态，不把上一篇的输入带过来。
      _debounce?.cancel();
      _saving = false;
      _savedAt = null;
      // 切换笔记时收起文内查找浮条，视图模式保持用户当前选择。
      _findOpen = false;
      _findShowReplace = false;
      final incoming = widget.note?.content ?? widget.draftContent ?? '';
      _savedContent = (widget.note?.content ?? '').trimRight();
      _controller.value = TextEditingValue(
        text: incoming,
        selection: TextSelection.collapsed(offset: incoming.length),
      );
      _dirty = widget.note == null && incoming.trim().isNotEmpty;
      if (widget.autoFocus) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) {
            _focusNode.requestFocus();
          }
        });
      }
      return;
    }

    // 同一篇笔记的外部更新（同步拉回、置顶变化等）：本地没有未保存修改时才覆盖正文。
    final incomingNote = widget.note;
    if (incomingNote != null && !_dirty) {
      final incoming = incomingNote.content;
      if (incoming.trimRight() != _controller.text.trimRight()) {
        _savedContent = incoming.trimRight();
        _controller.value = TextEditingValue(
          text: incoming,
          selection: TextSelection.collapsed(offset: incoming.length),
        );
      }
    }
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _controller.removeListener(_handleTextChanged);
    _controller.dispose();
    _focusNode.onKeyEvent = null;
    _focusNode.dispose();
    super.dispose();
  }

  void _handleTextChanged() {
    final dirty = _controller.text.trimRight() != _savedContent;
    if (dirty != _dirty && mounted) {
      setState(() => _dirty = dirty);
    }
    _debounce?.cancel();
    if (_dirty && !isDraft) {
      _debounce = Timer(_autoSaveDelay, () => unawaited(_save()));
    }
  }

  /// 供外壳在切换笔记 / 关闭前调用：立刻落盘尚未保存的修改。
  Future<void> flushSave() async {
    _debounce?.cancel();
    if (!_dirty || _saving) {
      return;
    }
    await _save();
  }

  Future<bool> _save() async {
    if (_saving) {
      return false;
    }
    final normalized = _controller.text.trimRight();
    final provider = context.read<AppProvider>();

    if (isDraft) {
      if (normalized.trim().isEmpty) {
        return false;
      }
      setState(() => _saving = true);
      try {
        final created = await provider.createNote(normalized);
        if (!mounted) {
          return true;
        }
        _savedContent = normalized;
        _savedAt = DateTime.now();
        setState(() {
          _saving = false;
          _dirty = _controller.text.trimRight() != _savedContent;
        });
        widget.onCreated(created);
        return true;
      } on Object catch (error) {
        Log.custom('DesktopEditor').warning('新建笔记失败: $error');
        if (mounted) {
          setState(() => _saving = false);
          SnackBarUtils.showError(context, '保存失败：$error');
        }
        return false;
      }
    }

    final note = widget.note!;
    if (normalized == _savedContent && note.content.trimRight() == normalized) {
      if (_dirty && mounted) {
        setState(() => _dirty = false);
      }
      return true;
    }

    setState(() => _saving = true);
    final ok = await provider.updateNote(note, normalized);
    if (!mounted) {
      return ok;
    }
    if (ok) {
      _savedContent = normalized;
      _savedAt = DateTime.now();
      final stillDirty = _controller.text.trimRight() != _savedContent;
      setState(() {
        _saving = false;
        _dirty = stillDirty;
      });
      if (stillDirty) {
        _debounce?.cancel();
        _debounce = Timer(_autoSaveDelay, () => unawaited(_save()));
      }
      return true;
    }
    setState(() => _saving = false);
    SnackBarUtils.showError(context, '保存失败，请重试');
    return false;
  }

  // ── 文本编辑辅助 ──────────────────────────────────────────────────────────

  void _setTextAndSelection(String text, TextSelection selection) {
    _controller.value = TextEditingValue(text: text, selection: selection);
  }

  void _wrapSelection(String before, String after, {String placeholder = ''}) {
    final text = _controller.text;
    final selection = _controller.selection;
    final start = selection.isValid ? selection.start : text.length;
    final end = selection.isValid ? selection.end : text.length;
    final selected = text.substring(start, end);
    final inner = selected.isEmpty ? placeholder : selected;
    final replacement = '$before$inner$after';
    final newText = text.replaceRange(start, end, replacement);
    _setTextAndSelection(
      newText,
      TextSelection.collapsed(offset: start + before.length + inner.length),
    );
    _focusNode.requestFocus();
  }

  void _toggleLinePrefix(String prefix) {
    final text = _controller.text;
    final selection = _controller.selection;
    final selStart = selection.isValid ? selection.start : text.length;
    final selEnd = selection.isValid ? selection.end : text.length;

    final firstLineStart =
        text.lastIndexOf('\n', selStart == 0 ? 0 : selStart - 1) + 1;
    final lastLineEndIdx = text.indexOf('\n', selEnd);
    final lastLineEnd = lastLineEndIdx == -1 ? text.length : lastLineEndIdx;
    final block = text.substring(firstLineStart, lastLineEnd);
    final lines = block.split('\n');
    final allPrefixed = lines.every(
      (line) => line.startsWith(prefix) || line.trim().isEmpty,
    );
    final updated = lines.map((line) {
      if (line.trim().isEmpty) {
        return line;
      }
      if (allPrefixed) {
        return line.startsWith(prefix) ? line.substring(prefix.length) : line;
      }
      return line.startsWith(prefix) ? line : '$prefix$line';
    }).join('\n');
    final newText = text.replaceRange(firstLineStart, lastLineEnd, updated);
    final delta = updated.length - block.length;
    _setTextAndSelection(
      newText,
      TextSelection(
        baseOffset: (selStart + delta).clamp(firstLineStart, newText.length),
        extentOffset: (selEnd + delta).clamp(firstLineStart, newText.length),
      ),
    );
    _focusNode.requestFocus();
  }

  void _insertBlockOnNewLine(String block) {
    final text = _controller.text;
    final selection = _controller.selection;
    final start = selection.isValid ? selection.start : text.length;
    final end = selection.isValid ? selection.end : text.length;
    final before = text.substring(0, start);
    final after = text.substring(end);
    final needsLeadingBreak = before.isNotEmpty && !before.endsWith('\n');
    final needsTrailingBreak = after.isNotEmpty && !after.startsWith('\n');
    final insertion =
        '${needsLeadingBreak ? '\n' : ''}$block${needsTrailingBreak ? '\n' : ''}';
    final newText = before + insertion + after;
    final cursor = (before + insertion).length - (needsTrailingBreak ? 1 : 0);
    _setTextAndSelection(newText, TextSelection.collapsed(offset: cursor));
    _focusNode.requestFocus();
  }

  void _insertLink() {
    _wrapSelection('[', '](https://)', placeholder: '链接文字');
  }

  // ── 三态视图 / 智能编辑 / 查找替换 / 贴图 / 拖放 / 灯箱（Wave 1） ────────────

  /// 切换编辑器三态视图：注入回调时交给壳层布局控制器持久化，否则仅本地切换。
  void _setViewMode(EditorViewMode mode) {
    if (widget.onViewModeChanged != null) {
      widget.onViewModeChanged!(mode);
    } else {
      setState(() => _localViewMode = mode);
    }
    if (mode != EditorViewMode.preview) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          _focusNode.requestFocus();
        }
      });
    }
  }

  /// `Ctrl+E`：纯编辑 → 分栏 → 纯阅读 循环切换。
  void _cycleViewMode() {
    const order = EditorViewMode.values;
    final next = order[(order.indexOf(_viewMode) + 1) % order.length];
    _setViewMode(next);
  }

  /// 编辑区当前是否持有键盘焦点（壳层用于区分 Ctrl+F 作用域）。
  bool get hasEditorFocus => _focusNode.hasFocus;

  /// 文内查找浮条是否打开。
  bool get isFindOpen => _findOpen;

  /// 打开文内查找（[showReplace] 为 true 时展开替换行，对应 Ctrl+H）。
  void openFind({bool showReplace = false}) {
    if (!mounted) {
      return;
    }
    setState(() {
      _findOpen = true;
      _findShowReplace = showReplace;
      _findSession++;
    });
  }

  /// 关闭文内查找浮条并把焦点还给正文。
  void closeFind() {
    if (!_findOpen || !mounted) {
      return;
    }
    setState(() => _findOpen = false);
    _focusNode.requestFocus();
  }

  KeyEventResult _applySmartEdit(MarkdownEditingResult? result) {
    if (result == null) {
      return KeyEventResult.ignored;
    }
    _controller.value = TextEditingValue(
      text: result.text,
      selection: result.selection,
    );
    return KeyEventResult.handled;
  }

  /// 编辑区键盘拦截：Enter 续行 / Tab 缩进 / 格式化快捷键 / 三态切换 / 文内查找。
  ///
  /// 未命中的按键返回 `ignored`，交回 EditableText 默认行为或冒泡到壳层快捷键。
  KeyEventResult _handleEditorKeyEvent(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    final keyboard = HardwareKeyboard.instance;
    final ctrl = keyboard.isControlPressed || keyboard.isMetaPressed;
    final shift = keyboard.isShiftPressed;
    final alt = keyboard.isAltPressed;
    final text = _controller.text;
    final selection = _controller.selection;

    if (ctrl && !alt) {
      MarkdownFormatAction? action;
      if (key == LogicalKeyboardKey.keyB) {
        action = MarkdownFormatAction.bold;
      } else if (key == LogicalKeyboardKey.keyI) {
        action = MarkdownFormatAction.italic;
      } else if (key == LogicalKeyboardKey.keyK) {
        action = MarkdownFormatAction.link;
      } else if (key == LogicalKeyboardKey.backquote) {
        action = MarkdownFormatAction.code;
      } else if (key == LogicalKeyboardKey.keyX && shift) {
        action = MarkdownFormatAction.strikethrough;
      }
      if (action != null) {
        return _applySmartEdit(
          _smartEditing.handleFormat(text, selection, action),
        );
      }
      if (key == LogicalKeyboardKey.keyE && !shift) {
        _cycleViewMode();
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.keyF && !shift) {
        openFind();
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.keyH && !shift) {
        openFind(showReplace: true);
        return KeyEventResult.handled;
      }
      // 其余 Ctrl 组合（Ctrl+S / Ctrl+N / Ctrl+Shift+F / Ctrl+Shift+Z 等）不拦截。
      return KeyEventResult.ignored;
    }

    if (ctrl || alt) {
      return KeyEventResult.ignored;
    }
    if (key == LogicalKeyboardKey.enter ||
        key == LogicalKeyboardKey.numpadEnter) {
      return _applySmartEdit(_smartEditing.handleEnter(text, selection));
    }
    if (key == LogicalKeyboardKey.tab) {
      return _applySmartEdit(
        _smartEditing.handleTab(text, selection, shift: shift),
      );
    }
    if (key == LogicalKeyboardKey.escape && _findOpen) {
      closeFind();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  /// Ctrl+V 拦截：剪贴板是图片时落盘并插入图片语法；返回 `false` 回退纯文本粘贴。
  Future<bool> _pasteImageFromClipboard() async {
    if (!PlatformCapabilities.isDesktop) {
      return false;
    }
    try {
      if (!await _clipboardService.hasImage()) {
        return false;
      }
      final markdown = await _clipboardService.readAndPersistClipboardImage();
      if (markdown == null) {
        return false;
      }
      if (!mounted) {
        return true;
      }
      _insertBlockOnNewLine(markdown);
      return true;
    } on Object catch (error) {
      Log.custom('DesktopEditor').warning('剪贴板贴图失败: $error');
      return false;
    }
  }

  /// 预览区图片点击：打开桌面纸本灯箱（另存为接系统保存对话框）。
  Future<void> _openImageLightbox(String raw) async {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      return;
    }
    if (trimmed.startsWith('http://') || trimmed.startsWith('https://')) {
      await _openLink(trimmed);
      return;
    }
    final localPath = localPathFromFileRef(trimmed);
    if (localPath.isEmpty || !mounted) {
      return;
    }
    await showDesktopImageLightbox(
      context,
      imagePathOrUri: trimmed.startsWith('file://') ? trimmed : localPath,
      adapters: LightboxPlatformAdapters(saveAs: _saveLightboxImageAs),
    );
  }

  /// 灯箱「另存为」：走系统保存文件对话框写入选中的位置。
  Future<void> _saveLightboxImageAs(String localPath) async {
    final file = File(localPath);
    if (!await file.exists()) {
      return;
    }
    final bytes = await file.readAsBytes();
    await FilePicker.platform.saveFile(
      dialogTitle: '图片另存为',
      fileName: p.basename(localPath),
      bytes: bytes,
    );
  }

  /// 拖入图片 / 附件完成：把生成的 Markdown 插入当前笔记。
  void _handleFilesDropped(
    List<PlacedMediaFile> placed,
    String insertionMarkdown,
  ) {
    if (insertionMarkdown.trim().isEmpty) {
      return;
    }
    _insertBlockOnNewLine(insertionMarkdown);
  }

  /// 拖入 `.md` 文件：弹窗询问「插入当前笔记 / 导入为新笔记」。
  Future<void> _handleMarkdownDropped(List<MediaSourceFile> markdowns) async {
    if (markdowns.isEmpty || !mounted) {
      return;
    }
    final names = markdowns.map((m) => m.name).join('、');
    final choice = await showDialog<String>(
      context: context,
      builder: (dialogContext) {
        return SettingsDialog(
          title: markdowns.length == 1
              ? '导入 Markdown 文件？'
              : '导入 ${markdowns.length} 个 Markdown 文件？',
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 4, 4, 0),
              child: Text(
                '「$names」已拖入编辑区：可以插入当前笔记光标处，也可以各自导入为新笔记。',
                style: TextStyle(
                  fontSize: 14,
                  height: 1.6,
                  color: Theme.of(dialogContext)
                      .colorScheme
                      .onSurface
                      .withValues(alpha: 0.72),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.only(top: 20),
              child: Row(
                children: [
                  Expanded(
                    child: SettingsSecondaryButton(
                      label: '导入为新笔记',
                      onPressed: () =>
                          Navigator.of(dialogContext).pop('import'),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: SettingsPrimaryButton(
                      label: '插入当前笔记',
                      glyph: SettingsGlyph.editNote,
                      onPressed: () =>
                          Navigator.of(dialogContext).pop('insert'),
                    ),
                  ),
                ],
              ),
            ),
          ],
        );
      },
    );
    if (choice == null || !mounted) {
      return;
    }
    final texts = <String>[];
    for (final source in markdowns) {
      try {
        texts.add(await File(source.path).readAsString());
      } on Object catch (error) {
        Log.custom('DesktopEditor').warning('读取拖入的 Markdown 失败: $error');
      }
    }
    if (texts.isEmpty || !mounted) {
      return;
    }
    if (choice == 'insert') {
      _insertBlockOnNewLine(texts.join('\n\n'));
      return;
    }
    final provider = context.read<AppProvider>();
    for (final text in texts) {
      if (text.trim().isEmpty) {
        continue;
      }
      try {
        final created = await provider.createNote(text.trimRight());
        if (!mounted) {
          return;
        }
        widget.onCreated(created);
      } on Object catch (error) {
        Log.custom('DesktopEditor').warning('导入 Markdown 为新笔记失败: $error');
        if (mounted) {
          SnackBarUtils.showError(context, '导入失败：$error');
        }
      }
    }
  }

  // ── 图片与附件 ────────────────────────────────────────────────────────────

  Future<void> _pickImages() async {
    try {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.image,
        allowMultiple: true,
      );
      if (result == null || result.files.isEmpty) {
        return;
      }
      final imagesDir = await getAppImagesDirectory();
      final stamp = DateTime.now().millisecondsSinceEpoch;
      final codes = <String>[];
      var index = 0;
      for (final file in result.files) {
        final sourcePath = file.path;
        if (sourcePath == null || sourcePath.isEmpty) {
          continue;
        }
        var ext = p.extension(file.name).toLowerCase();
        if (ext.isEmpty) {
          ext = '.png';
        }
        final dest = p.join(imagesDir.path, 'image_${stamp}_${index++}$ext');
        await File(sourcePath).copy(dest);
        unawaited(ThumbCache.instance.ensure(dest));
        codes.add('![图片](file://$dest)');
      }
      if (codes.isEmpty || !mounted) {
        return;
      }
      _insertBlockOnNewLine(codes.join('\n'));
    } on Object catch (error) {
      Log.custom('DesktopEditor').warning('插入图片失败: $error');
      if (mounted) {
        SnackBarUtils.showError(context, '插入图片失败：$error');
      }
    }
  }

  Future<void> _pickAttachments() async {
    try {
      final result = await FilePicker.platform.pickFiles(
        allowMultiple: true,
      );
      if (result == null || result.files.isEmpty) {
        return;
      }
      final appDir = await getAppDataDirectory();
      final attachmentsDir = Directory(p.join(appDir.path, 'attachments'));
      if (!await attachmentsDir.exists()) {
        await attachmentsDir.create(recursive: true);
      }
      final stamp = DateTime.now().millisecondsSinceEpoch;
      final codes = <String>[];
      var index = 0;
      for (final file in result.files) {
        final sourcePath = file.path;
        if (sourcePath == null || sourcePath.isEmpty) {
          continue;
        }
        final safeName = file.name.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
        final dest = p.join(
          attachmentsDir.path,
          'att_${stamp}_${index++}_$safeName',
        );
        await File(sourcePath).copy(dest);
        codes.add('[📎 ${file.name}](file://$dest)');
      }
      if (codes.isEmpty || !mounted) {
        return;
      }
      _insertBlockOnNewLine(codes.join('\n'));
    } on Object catch (error) {
      Log.custom('DesktopEditor').warning('插入附件失败: $error');
      if (mounted) {
        SnackBarUtils.showError(context, '插入附件失败：$error');
      }
    }
  }

  Future<void> _openLink(String rawUrl) async {
    final trimmed = rawUrl.trim();
    if (trimmed.isEmpty) {
      return;
    }
    try {
      if (trimmed.startsWith('file://')) {
        final filePath = Uri.parse(trimmed).toFilePath();
        if (!File(filePath).existsSync()) {
          if (mounted) {
            SnackBarUtils.showError(context, '文件不存在：$filePath');
          }
          return;
        }
        if (Platform.isWindows) {
          await Process.run('explorer', [filePath]);
        } else if (Platform.isMacOS) {
          await Process.run('open', [filePath]);
        } else {
          await Process.run('xdg-open', [filePath]);
        }
        return;
      }
      final uri = Uri.tryParse(trimmed);
      if (uri == null) {
        return;
      }
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    } on Object catch (error) {
      Log.custom('DesktopEditor').warning('打开链接失败: $error');
      if (mounted) {
        SnackBarUtils.showError(context, '无法打开链接：$trimmed');
      }
    }
  }

  // ── 标签与待办 ────────────────────────────────────────────────────────────

  Future<void> _addTag() async {
    final existing = context.read<AppProvider>().getAllTags().toList()..sort();
    final controller = TextEditingController();
    final tag = await showDialog<String>(
      context: context,
      builder: (dialogContext) {
        return SettingsDialog(
          title: '添加标签',
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: SettingsField(
                label: '标签名',
                controller: controller,
                autofocus: true,
                hint: '多级用 / 分隔，如 工作/项目',
                prefixGlyph: SettingsGlyph.tag,
                onFieldSubmitted: (value) =>
                    Navigator.of(dialogContext).pop(value),
              ),
            ),
            if (existing.isNotEmpty) ...[
              Padding(
                padding: const EdgeInsets.fromLTRB(4, 4, 4, 8),
                child: Text(
                  '已有标签',
                  style: TextStyle(
                    fontSize: 12,
                    letterSpacing: 0.2,
                    color: SettingsPalette.subtitle(dialogContext),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final name in existing.take(18))
                      SettingsOutlineChip(
                        label: '#$name',
                        selected: false,
                        onTap: () => Navigator.of(dialogContext).pop(name),
                      ),
                  ],
                ),
              ),
            ],
            SettingsDialogActions(
              cancelLabel: '取消',
              confirmLabel: '添加',
              confirmGlyph: SettingsGlyph.check,
              onCancel: () => Navigator.of(dialogContext).pop(),
              onConfirm: () => Navigator.of(dialogContext).pop(controller.text),
            ),
          ],
        );
      },
    );
    controller.dispose();
    if (tag == null) {
      return;
    }
    final normalized = tag.trim().replaceAll('#', '');
    if (normalized.isEmpty) {
      return;
    }
    final text = _controller.text;
    final token = '#$normalized';
    final already =
        RegExp('(^|\\s)${RegExp.escape(token)}(?=\\s|\$|[，。,.!?；;])')
            .hasMatch(text);
    if (already) {
      return;
    }
    final separator = text.isEmpty
        ? ''
        : text.trimRight().endsWith('\n')
            ? ''
            : '\n';
    final newText = '${text.trimRight()}$separator$token ';
    _setTextAndSelection(
      newText,
      TextSelection.collapsed(offset: newText.length),
    );
    await _save();
  }

  Future<void> _removeTag(String tag) async {
    final text = _controller.text;
    final pattern = RegExp(
      '(^|[ \\t])#${RegExp.escape(tag)}(?=\$|[\\s，。,.!?；;])',
      multiLine: true,
    );
    final newText = text.replaceAllMapped(pattern, (m) => m.group(1) ?? '');
    if (newText == text) {
      return;
    }
    _setTextAndSelection(
      newText.trimRight(),
      TextSelection.collapsed(offset: newText.trimRight().length),
    );
    await _save();
  }

  Future<void> _toggleTodoAt(int index) async {
    final todos = TodoParser.parseTodos(_controller.text);
    if (index < 0 || index >= todos.length) {
      return;
    }
    final updated = TodoParser.toggleTodoAtLine(
      _controller.text,
      todos[index].lineNumber,
    );
    _setTextAndSelection(
      updated,
      TextSelection.collapsed(offset: updated.length),
    );
    await _save();
  }

  Future<void> _copyMarkdown() async {
    await Clipboard.setData(ClipboardData(text: _controller.text));
    if (mounted) {
      SnackBarUtils.showSuccess(context, '已复制 Markdown 正文');
    }
  }

  Future<void> _deleteNote() async {
    final note = widget.note;
    if (note == null) {
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        final danger = DesktopTokens.danger(dialogContext);
        return SettingsDialog(
          title: '删除这篇笔记？',
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 4, 4, 0),
              child: Text(
                '「${DesktopNoteText.titleOf(note.content)}」会被移到最近删除，可在设置中的数据管理里恢复。',
                style: TextStyle(
                  fontSize: 14,
                  height: 1.6,
                  color: Theme.of(dialogContext)
                      .colorScheme
                      .onSurface
                      .withValues(alpha: 0.72),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.only(top: 20),
              child: Row(
                children: [
                  Expanded(
                    child: SettingsSecondaryButton(
                      label: '取消',
                      onPressed: () => Navigator.of(dialogContext).pop(false),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: SettingsPrimaryButton(
                      label: '删除',
                      color: danger,
                      glyph: SettingsGlyph.trash,
                      onPressed: () => Navigator.of(dialogContext).pop(true),
                    ),
                  ),
                ],
              ),
            ),
          ],
        );
      },
    );
    if (confirmed != true || !mounted) {
      return;
    }
    _debounce?.cancel();
    final ok = await context.read<AppProvider>().deleteNote(note.id);
    if (!mounted) {
      return;
    }
    if (ok) {
      widget.onDeleted(note);
      SnackBarUtils.showSuccess(context, '已删除，可在「最近删除」恢复');
    } else {
      SnackBarUtils.showError(context, '删除失败，请重试');
    }
  }

  // ── 界面 ──────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final note = widget.note;
    final scheme = Theme.of(context).colorScheme;
    final tags = note?.tags ?? const <String>[];
    final mode = _viewMode;

    final column = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _buildHeader(context, note),
        if (tags.isNotEmpty || !isDraft) _buildTagRow(context, tags),
        DesktopTokens.hairlineDivider(context),
        if (mode != EditorViewMode.preview)
          _buildToolbar(context)
        else
          _buildPreviewHint(context),
        DesktopTokens.hairlineDivider(context),
        Expanded(
          child: Stack(
            children: [
              Positioned.fill(child: _buildEditorArea(context, note, mode)),
              if (_findOpen)
                Positioned(
                  top: 8,
                  left: 12,
                  right: 12,
                  child: Align(
                    alignment: Alignment.topRight,
                    child: EditorFindReplaceBar(
                      key: ValueKey<int>(_findSession),
                      controller: _controller,
                      initiallyShowReplace: _findShowReplace,
                      onCurrentMatch: _handleFindCurrentMatch,
                      onReplaceApplied: _handleFindReplaceApplied,
                      onClose: closeFind,
                    ),
                  ),
                ),
            ],
          ),
        ),
        ValueListenableBuilder<TextEditingValue>(
          valueListenable: _controller,
          builder: (context, value, _) => EditorStatusBar(
            text: value.text,
            saveStatus: _saveStatus,
            mode: mode,
            zoom: _zoom,
            onModeChanged: _setViewMode,
            onZoomChanged: (value) {
              final next = EditorStatusBar.clampZoom(value);
              if (next != _zoom) {
                setState(() => _zoom = next);
              }
            },
          ),
        ),
      ],
    );

    return ColoredBox(
      color: scheme.surface,
      child: DesktopDropZone(
        callbacks: DesktopDropCallbacks(
          onFilesImported: _handleFilesDropped,
          onMarkdownDropped: (markdowns) =>
              unawaited(_handleMarkdownDropped(markdowns)),
        ),
        // 禅模式：编辑区居中限宽（正文内部另有 740 限宽）。
        child: widget.zenMode
            ? Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 1040),
                  child: column,
                ),
              )
            : column,
      ),
    );
  }

  EditorSaveStatus get _saveStatus {
    if (_saving) {
      return EditorSaveStatus.saving;
    }
    if (_dirty) {
      return EditorSaveStatus.dirty;
    }
    return EditorSaveStatus.saved;
  }

  void _handleFindCurrentMatch(TextRange? match) {
    if (match == null) {
      return;
    }
    _controller.selection = TextSelection(
      baseOffset: match.start,
      extentOffset: match.end,
    );
  }

  void _handleFindReplaceApplied(FindReplaceResult result) {
    _controller.value = TextEditingValue(
      text: result.text,
      selection: result.selection,
    );
  }

  Widget _buildHeader(BuildContext context, Note? note) {
    final warning = DesktopTokens.warning(context);
    final viewMode = _viewMode;
    final title = isDraft
        ? (_controller.text.trim().isEmpty
            ? '新建笔记'
            : DesktopNoteText.titleOf(_controller.text))
        : DesktopNoteText.titleOf(note!.content);
    final statusColor = _saving
        ? SettingsPalette.subtitle(context)
        : _dirty
            ? warning
            : SettingsPalette.subtitle(context);
    final statusText = _saving
        ? '保存中…'
        : _dirty
            ? (isDraft ? '尚未保存' : '有未保存的修改')
            : (_savedAt != null
                ? '已保存 ${DesktopNoteText.formatTime(_savedAt!)}'
                : '已保存');
    final statusGlyph = _saving
        ? SettingsGlyph.refresh
        : _dirty
            ? SettingsGlyph.editNote
            : SettingsGlyph.checkCircle;

    return Padding(
      padding: const EdgeInsets.fromLTRB(22, 12, 12, 8),
      child: Row(
        children: [
          Expanded(
            child: Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: DesktopText.title(context).copyWith(fontSize: 18),
            ),
          ),
          const SizedBox(width: 12),
          // 保存状态：线框小图标 + 文字，直接落在纸面上，不再套圆角色块。
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              SettingsIcon(statusGlyph, size: 14, color: statusColor),
              const SizedBox(width: 5),
              Text(
                statusText,
                style: TextStyle(
                  fontSize: 12,
                  height: 1.3,
                  color: statusColor,
                ),
              ),
            ],
          ),
          const SizedBox(width: 8),
          if (isDraft) ...[
            _HeaderTextButton(
              label: '取消',
              onTap: widget.onCancelDraft,
            ),
            const SizedBox(width: 6),
            _HeaderPrimaryButton(
              label: '保存',
              glyph: SettingsGlyph.check,
              onTap: _saving ? null : () => unawaited(_save()),
            ),
          ] else ...[
            DesktopPaperIconButton(
              tooltip: switch (viewMode) {
                EditorViewMode.edit => '切换到分栏预览 (Ctrl+E)',
                EditorViewMode.split => '切换到纯阅读 (Ctrl+E)',
                EditorViewMode.preview => '切换到纯编辑 (Ctrl+E)',
              },
              glyph: switch (viewMode) {
                EditorViewMode.edit => SettingsGlyph.eye,
                EditorViewMode.split => SettingsGlyph.split,
                EditorViewMode.preview => SettingsGlyph.editNote,
              },
              selected: viewMode != EditorViewMode.edit,
              onTap: _cycleViewMode,
            ),
            if (widget.onToggleZenMode != null) ...[
              const SizedBox(width: 2),
              DesktopPaperIconButton(
                tooltip: widget.zenMode ? '退出禅模式 (Esc)' : '禅模式 (Ctrl+Shift+Z)',
                glyph:
                    widget.zenMode ? SettingsGlyph.eye : SettingsGlyph.eyeOff,
                selected: widget.zenMode,
                onTap: widget.onToggleZenMode,
              ),
            ],
            const SizedBox(width: 2),
            DesktopPaperIconButton(
              tooltip: note!.isPinned ? '取消置顶' : '置顶笔记',
              glyph: SettingsGlyph.pin,
              selected: note.isPinned,
              onTap: () async {
                final provider = context.read<AppProvider>();
                await flushSave();
                if (mounted) {
                  await provider.togglePinStatus(note);
                }
              },
            ),
            const SizedBox(width: 2),
            DesktopPaperMenuButton<String>(
              tooltip: '更多操作',
              glyph: SettingsGlyph.more,
              entries: const [
                DesktopPaperMenuHeader<String>('笔记操作'),
                DesktopPaperMenuDivider<String>(),
                DesktopPaperMenuItem(
                  value: 'open',
                  label: '在独立页面打开',
                  glyph: SettingsGlyph.openExternal,
                ),
                DesktopPaperMenuItem(
                  value: 'copy',
                  label: '复制 Markdown',
                  glyph: SettingsGlyph.copy,
                ),
                DesktopPaperMenuItem(
                  value: 'history',
                  label: '历史版本',
                  glyph: SettingsGlyph.history,
                ),
                DesktopPaperMenuDivider<String>(),
                DesktopPaperMenuItem(
                  value: 'delete',
                  label: '删除笔记',
                  glyph: SettingsGlyph.trash,
                  destructive: true,
                ),
              ],
              onSelected: (value) async {
                switch (value) {
                  case 'open':
                    await flushSave();
                    if (mounted && context.mounted) {
                      unawaited(
                        context.pushNamed(
                          'noteDetail',
                          pathParameters: {'id': note.id},
                        ),
                      );
                    }
                  case 'copy':
                    await _copyMarkdown();
                  case 'history':
                    if (mounted && context.mounted) {
                      unawaited(
                        context.pushNamed(
                          'noteHistory',
                          pathParameters: {'noteId': note.id},
                        ),
                      );
                    }
                  case 'delete':
                    await _deleteNote();
                }
              },
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildTagRow(BuildContext context, List<String> tags) {
    final chars = DesktopNoteText.characterCount(_controller.text);
    final note = widget.note;
    return Padding(
      padding: const EdgeInsets.fromLTRB(22, 0, 22, 8),
      child: Wrap(
        spacing: 8,
        runSpacing: 6,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          for (final tag in tags)
            DesktopTagPill(
              label: '#$tag',
              onTap: () => widget.onTagTap(tag),
              onRemove: () => _removeTag(tag),
            ),
          _AddTagChip(onTap: _addTag),
          const SizedBox(width: 2),
          Text(
            note == null
                ? '$chars 字'
                : '$chars 字 · 创建 ${DesktopNoteText.formatTime(note.createdAt)} · 更新 ${DesktopNoteText.formatTime(note.updatedAt)}',
            style: DesktopText.rowMeta(context),
          ),
        ],
      ),
    );
  }

  Widget _buildToolbar(BuildContext context) {
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 5),
      child: Row(
        children: [
          _ToolButton(
            label: 'H1',
            tooltip: '一级标题',
            onTap: () => _toggleLinePrefix('# '),
          ),
          _ToolButton(
            label: 'H2',
            tooltip: '二级标题',
            onTap: () => _toggleLinePrefix('## '),
          ),
          _ToolButton(
            label: 'B',
            labelStyle: const TextStyle(fontWeight: FontWeight.w800),
            tooltip: '加粗',
            onTap: () => _wrapSelection('**', '**', placeholder: '加粗文字'),
          ),
          _ToolButton(
            label: 'I',
            labelStyle: const TextStyle(
              fontStyle: FontStyle.italic,
              fontWeight: FontWeight.w600,
            ),
            tooltip: '斜体',
            onTap: () => _wrapSelection('*', '*', placeholder: '斜体文字'),
          ),
          _ToolDivider(),
          _ToolButton(
            glyph: SettingsGlyph.quote,
            tooltip: '引用',
            onTap: () => _toggleLinePrefix('> '),
          ),
          _ToolButton(
            glyph: SettingsGlyph.list,
            tooltip: '无序列表',
            onTap: () => _toggleLinePrefix('- '),
          ),
          _ToolButton(
            glyph: SettingsGlyph.checklist,
            tooltip: '待办',
            onTap: () => _toggleLinePrefix('- [ ] '),
          ),
          _ToolDivider(),
          _ToolButton(
            glyph: SettingsGlyph.code,
            tooltip: '行内代码',
            onTap: () => _wrapSelection('`', '`', placeholder: 'code'),
          ),
          _ToolButton(
            glyph: SettingsGlyph.codeBlock,
            tooltip: '代码块',
            onTap: () => _insertBlockOnNewLine('```\n\n```'),
          ),
          _ToolButton(
            glyph: SettingsGlyph.link,
            tooltip: '链接',
            onTap: _insertLink,
          ),
          _ToolButton(
            glyph: SettingsGlyph.rule,
            tooltip: '分割线',
            onTap: () => _insertBlockOnNewLine('---'),
          ),
          _ToolDivider(),
          _ToolButton(
            glyph: SettingsGlyph.image,
            tooltip: '插入图片',
            onTap: () => unawaited(_pickImages()),
          ),
          _ToolButton(
            glyph: SettingsGlyph.attachment,
            tooltip: '插入附件',
            onTap: () => unawaited(_pickAttachments()),
          ),
          const SizedBox(width: 6),
          Text(
            'Ctrl+S 保存 · Ctrl+N 新建 · Ctrl+F 搜索',
            style: DesktopText.meta(context).copyWith(fontSize: 11),
          ),
        ],
      ),
    );
  }

  Widget _buildPreviewHint(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(22, 8, 22, 8),
      child: Row(
        children: [
          SettingsIcon(
            SettingsGlyph.eye,
            size: 14,
            color: DesktopTokens.icon(context),
          ),
          const SizedBox(width: 6),
          Text(
            '纯阅读模式 · 点击待办可勾选状态，点击图片查看大图 · Ctrl+E 切换视图',
            style: DesktopText.meta(context).copyWith(fontSize: 12),
          ),
        ],
      ),
    );
  }

  /// 编辑 / 分栏 / 纯阅读三态正文区：统一走 [EditorSplitView]。
  ///
  /// - 正文输入框保留 `Key('desktop-editor-field')` 与宿主 FocusNode；
  /// - `MarkdownPairCloserFormatter` 做成对符号自动闭合；
  /// - `onPasteImage` 让 Ctrl+V 先尝试贴图，无图回退纯文本粘贴；
  /// - 预览构建器挂载真实 [MemosMarkdownRenderer]，图片点击打开纸本灯箱。
  Widget _buildEditorArea(
    BuildContext context,
    Note? note,
    EditorViewMode mode,
  ) {
    return EditorSplitView(
      controller: _controller,
      mode: mode,
      zoom: _zoom,
      focusNode: _focusNode,
      fieldKey: const Key('desktop-editor-field'),
      inputFormatters: const <TextInputFormatter>[
        MarkdownPairCloserFormatter(),
      ],
      onPasteImage: _pasteImageFromClipboard,
      hintText: '开始记录…\n\n支持 Markdown，输入 #标签 归类，拖不进来的图片可点工具栏插入',
      previewBuilder: (previewContext, text) =>
          _buildPreview(previewContext, note, text),
    );
  }

  /// 预览渲染：纯内容（外层滚动 / 居中限宽由 [EditorSplitView] 提供）。
  Widget _buildPreview(BuildContext context, Note? note, String text) {
    if (text.trim().isEmpty) {
      return const DesktopEmptyState(
        glyph: SettingsGlyph.editNote,
        title: '这篇笔记还没有内容',
      );
    }
    return MemosMarkdownRenderer(
      content: text,
      note: note,
      onTagTap: widget.onTagTap,
      onLinkTap: (url) => unawaited(_openLink(url)),
      onCheckboxTap: (index) => unawaited(_toggleTodoAt(index)),
      onImageTap: (path) => unawaited(_openImageLightbox(path)),
    );
  }
}

/// 编辑区头部的轻量文字动作（取消草稿等），无按钮底。
class _HeaderTextButton extends StatelessWidget {
  const _HeaderTextButton({required this.label, required this.onTap});

  final String label;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Material(
      color: Colors.transparent,
      borderRadius: BorderRadius.circular(8),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        hoverColor: DesktopTokens.hover(context),
        borderRadius: BorderRadius.circular(8),
        child: SizedBox(
          height: 32,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Center(
              child: Text(
                label,
                style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w500,
                  height: 1.3,
                  color: onTap == null
                      ? colors.onSurface.withValues(alpha: 0.38)
                      : colors.onSurface.withValues(alpha: 0.82),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 编辑区头部的主操作（保存草稿）：沿用纸本主按钮的强调色与 10 圆角，
/// 高度收紧到 32 以适配单行头部。
class _HeaderPrimaryButton extends StatelessWidget {
  const _HeaderPrimaryButton({
    required this.label,
    required this.onTap,
    this.glyph,
  });

  final String label;
  final VoidCallback? onTap;
  final SettingsGlyph? glyph;

  @override
  Widget build(BuildContext context) {
    final accent = DesktopTokens.accent(context);
    final onAccent = DesktopTokens.onAccent(context);
    final disabled = onTap == null;
    final shape =
        RoundedRectangleBorder(borderRadius: BorderRadius.circular(10));
    return Material(
      color: accent.withValues(alpha: disabled ? 0.35 : 1),
      shape: shape,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        hoverColor: onAccent.withValues(alpha: 0.08),
        child: SizedBox(
          height: 32,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (glyph != null) ...[
                  SettingsIcon(glyph!, size: 15, color: onAccent),
                  const SizedBox(width: 6),
                ],
                Text(
                  label,
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w600,
                    height: 1.3,
                    color: onAccent,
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

/// 标签行尾的「+ 标签」胶囊，和标签胶囊同一套描边语言。
class _AddTagChip extends StatelessWidget {
  const _AddTagChip({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final shape = StadiumBorder(
      side: BorderSide(color: colors.onSurface.withValues(alpha: 0.14)),
    );
    return Material(
      color: Colors.transparent,
      child: Ink(
        decoration: ShapeDecoration(
          shape: shape,
          color: colors.onSurface.withValues(alpha: 0.02),
        ),
        child: InkWell(
          onTap: onTap,
          customBorder: shape,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 28),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SettingsIcon(
                    SettingsGlyph.plus,
                    size: 12,
                    color: SettingsPalette.icon(context),
                  ),
                  const SizedBox(width: 4),
                  Text(
                    '标签',
                    style: TextStyle(
                      fontSize: 12.5,
                      height: 1.3,
                      color: colors.onSurface.withValues(alpha: 0.86),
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

class _ToolButton extends StatelessWidget {
  const _ToolButton({
    required this.tooltip,
    required this.onTap,
    this.glyph,
    this.label,
    this.labelStyle,
  });

  final String tooltip;
  final VoidCallback onTap;
  final SettingsGlyph? glyph;
  final String? label;
  final TextStyle? labelStyle;

  @override
  Widget build(BuildContext context) {
    final iconColor = SettingsPalette.icon(context);
    return Tooltip(
      message: tooltip,
      waitDuration: const Duration(milliseconds: 450),
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(6),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          hoverColor: DesktopTokens.hover(context),
          borderRadius: BorderRadius.circular(6),
          child: SizedBox(
            width: 32,
            height: 30,
            child: Center(
              child: glyph != null
                  ? SettingsIcon(glyph!, size: 18, color: iconColor)
                  : Text(
                      label ?? '',
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w700,
                        color: iconColor,
                      ).merge(labelStyle),
                    ),
            ),
          ),
        ),
      ),
    );
  }
}

class _ToolDivider extends StatelessWidget {
  @override
  Widget build(BuildContext context) {
    return Container(
      width: 1,
      height: 16,
      margin: const EdgeInsets.symmetric(horizontal: 6),
      color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.12),
    );
  }
}
