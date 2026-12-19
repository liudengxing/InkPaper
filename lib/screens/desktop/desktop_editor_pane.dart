import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:inkpaper/models/note_model.dart';
import 'package:inkpaper/platform/app_storage.dart';
import 'package:inkpaper/providers/app_provider.dart';
import 'package:inkpaper/screens/desktop/desktop_note_text.dart';
import 'package:inkpaper/screens/desktop/desktop_style.dart';
import 'package:inkpaper/utils/logger.dart';
import 'package:inkpaper/utils/snackbar_utils.dart';
import 'package:inkpaper/utils/thumb_cache.dart';
import 'package:inkpaper/utils/todo_parser.dart';
import 'package:inkpaper/widgets/memos_markdown_renderer.dart';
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
  });

  final Note? note;
  final String? draftContent;
  final bool autoFocus;
  final ValueChanged<Note> onCreated;
  final ValueChanged<Note> onDeleted;
  final VoidCallback onCancelDraft;
  final ValueChanged<String> onTagTap;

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
  bool _preview = false;

  bool get isDraft => widget.note == null;

  @override
  void initState() {
    super.initState();
    final initial = widget.note?.content ?? widget.draftContent ?? '';
    _controller = TextEditingController(text: initial);
    _savedContent = (widget.note?.content ?? '').trimRight();
    _dirty = widget.note == null && _controller.text.trim().isNotEmpty;
    _controller.addListener(_handleTextChanged);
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
      _preview = false;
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
        return AlertDialog(
          title: const Text('添加标签'),
          content: SizedBox(
            width: 320,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextField(
                  controller: controller,
                  autofocus: true,
                  decoration: const InputDecoration(
                    hintText: '标签名，多级用 / 分隔，如 工作/项目',
                    isDense: true,
                  ),
                  onSubmitted: (value) =>
                      Navigator.of(dialogContext).pop(value),
                ),
                if (existing.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  Text(
                    '已有标签',
                    style: DesktopText.meta(dialogContext),
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final name in existing.take(18))
                        ActionChip(
                          label: Text('#$name',
                              style: const TextStyle(fontSize: 12)),
                          visualDensity: VisualDensity.compact,
                          onPressed: () =>
                              Navigator.of(dialogContext).pop(name),
                        ),
                    ],
                  ),
                ],
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop(controller.text),
              child: const Text('添加'),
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
      builder: (dialogContext) => AlertDialog(
        title: const Text('删除这篇笔记？'),
        content: Text(
          '「${DesktopNoteText.titleOf(note.content)}」会被移到最近删除，可在设置中的数据管理里恢复。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(dialogContext).colorScheme.error,
            ),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('删除'),
          ),
        ],
      ),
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
    final text = _controller.text;
    final tags = note?.tags ?? const <String>[];

    return ColoredBox(
      color: scheme.surface,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _buildHeader(context, note),
          if (tags.isNotEmpty || !isDraft) _buildTagRow(context, tags),
          const Divider(height: 1),
          if (!_preview) _buildToolbar(context) else _buildPreviewHint(context),
          if (!_preview) const Divider(height: 1),
          Expanded(
            child: _preview
                ? _buildPreview(context, note, text)
                : _buildEditor(context),
          ),
        ],
      ),
    );
  }

  Widget _buildHeader(BuildContext context, Note? note) {
    final scheme = Theme.of(context).colorScheme;
    final title = isDraft
        ? (_controller.text.trim().isEmpty
            ? '新建笔记'
            : DesktopNoteText.titleOf(_controller.text))
        : DesktopNoteText.titleOf(note!.content);
    final statusColor = _saving
        ? scheme.onSurfaceVariant
        : _dirty
            ? scheme.tertiary
            : scheme.onSurfaceVariant;
    final statusText = _saving
        ? '保存中…'
        : _dirty
            ? (isDraft ? '尚未保存' : '有未保存的修改')
            : (_savedAt != null
                ? '已保存 ${DesktopNoteText.formatTime(_savedAt!)}'
                : '已保存');

    return Padding(
      padding: const EdgeInsets.fromLTRB(22, 14, 14, 8),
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
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
            decoration: BoxDecoration(
              color: scheme.surfaceContainerHighest.withValues(alpha: 0.55),
              borderRadius: BorderRadius.circular(20),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  _saving
                      ? Icons.sync_rounded
                      : _dirty
                          ? Icons.edit_outlined
                          : Icons.cloud_done_outlined,
                  size: 13,
                  color: statusColor,
                ),
                const SizedBox(width: 4),
                Text(
                  statusText,
                  style: DesktopText.meta(context).copyWith(
                    fontSize: 11.5,
                    color: statusColor,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          if (isDraft) ...[
            TextButton(
              onPressed: widget.onCancelDraft,
              child: const Text('取消'),
            ),
            FilledButton.icon(
              onPressed: _saving ? null : () => unawaited(_save()),
              icon: const Icon(Icons.check_rounded, size: 16),
              label: const Text('保存'),
            ),
          ] else ...[
            Tooltip(
              message: _preview ? '切换到编辑' : '预览渲染效果',
              child: IconButton(
                isSelected: _preview,
                visualDensity: VisualDensity.compact,
                onPressed: () => setState(() => _preview = !_preview),
                icon: Icon(
                  _preview ? Icons.edit_outlined : Icons.visibility_outlined,
                  size: 19,
                  color: _preview ? scheme.primary : scheme.onSurfaceVariant,
                ),
              ),
            ),
            Tooltip(
              message: note!.isPinned ? '取消置顶' : '置顶笔记',
              child: IconButton(
                visualDensity: VisualDensity.compact,
                onPressed: () async {
                  final provider = context.read<AppProvider>();
                  await flushSave();
                  if (mounted) {
                    await provider.togglePinStatus(note);
                  }
                },
                icon: Icon(
                  note.isPinned
                      ? Icons.push_pin_rounded
                      : Icons.push_pin_outlined,
                  size: 19,
                  color:
                      note.isPinned ? scheme.primary : scheme.onSurfaceVariant,
                ),
              ),
            ),
            PopupMenuButton<String>(
              tooltip: '更多操作',
              icon: Icon(Icons.more_horiz_rounded,
                  color: scheme.onSurfaceVariant),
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
              itemBuilder: (context) => const [
                PopupMenuItem(
                  value: 'open',
                  child: ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(Icons.open_in_new_rounded, size: 18),
                    title: Text('在独立页面打开'),
                  ),
                ),
                PopupMenuItem(
                  value: 'copy',
                  child: ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(Icons.copy_rounded, size: 18),
                    title: Text('复制 Markdown'),
                  ),
                ),
                PopupMenuItem(
                  value: 'history',
                  child: ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(Icons.history_rounded, size: 18),
                    title: Text('历史版本'),
                  ),
                ),
                PopupMenuDivider(),
                PopupMenuItem(
                  value: 'delete',
                  child: ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(Icons.delete_outline_rounded, size: 18),
                    title: Text('删除笔记'),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildTagRow(BuildContext context, List<String> tags) {
    final scheme = Theme.of(context).colorScheme;
    final chars = DesktopNoteText.characterCount(_controller.text);
    final note = widget.note;
    return Padding(
      padding: const EdgeInsets.fromLTRB(22, 0, 22, 8),
      child: Wrap(
        spacing: 6,
        runSpacing: 6,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          for (final tag in tags)
            InputChip(
              label: Text('#$tag', style: const TextStyle(fontSize: 12)),
              visualDensity: VisualDensity.compact,
              materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
              labelPadding: const EdgeInsets.symmetric(horizontal: 2),
              padding: const EdgeInsets.symmetric(horizontal: 4),
              onPressed: () => widget.onTagTap(tag),
              onDeleted: () => _removeTag(tag),
              deleteIcon: const Icon(Icons.close_rounded, size: 13),
              deleteButtonTooltipMessage: '从笔记中移除该标签',
            ),
          ActionChip(
            avatar: const Icon(Icons.add_rounded, size: 14),
            label: const Text('标签', style: TextStyle(fontSize: 12)),
            visualDensity: VisualDensity.compact,
            materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
            onPressed: _addTag,
          ),
          const SizedBox(width: 4),
          Text(
            note == null
                ? '$chars 字'
                : '$chars 字 · 创建 ${DesktopNoteText.formatTime(note.createdAt)} · 更新 ${DesktopNoteText.formatTime(note.updatedAt)}',
            style: DesktopText.meta(context).copyWith(
              fontSize: 11.5,
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildToolbar(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    Widget bar = SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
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
            icon: Icons.format_bold_rounded,
            tooltip: '加粗',
            onTap: () => _wrapSelection('**', '**', placeholder: '加粗文字'),
          ),
          _ToolButton(
            icon: Icons.format_italic_rounded,
            tooltip: '斜体',
            onTap: () => _wrapSelection('*', '*', placeholder: '斜体文字'),
          ),
          _ToolDivider(),
          _ToolButton(
            icon: Icons.format_quote_rounded,
            tooltip: '引用',
            onTap: () => _toggleLinePrefix('> '),
          ),
          _ToolButton(
            icon: Icons.format_list_bulleted_rounded,
            tooltip: '无序列表',
            onTap: () => _toggleLinePrefix('- '),
          ),
          _ToolButton(
            icon: Icons.checklist_rounded,
            tooltip: '待办',
            onTap: () => _toggleLinePrefix('- [ ] '),
          ),
          _ToolDivider(),
          _ToolButton(
            icon: Icons.code_rounded,
            tooltip: '行内代码',
            onTap: () => _wrapSelection('`', '`', placeholder: 'code'),
          ),
          _ToolButton(
            icon: Icons.data_object_rounded,
            tooltip: '代码块',
            onTap: () => _insertBlockOnNewLine('```\n\n```'),
          ),
          _ToolButton(
            icon: Icons.link_rounded,
            tooltip: '链接',
            onTap: _insertLink,
          ),
          _ToolButton(
            icon: Icons.horizontal_rule_rounded,
            tooltip: '分割线',
            onTap: () => _insertBlockOnNewLine('---'),
          ),
          _ToolDivider(),
          _ToolButton(
            icon: Icons.image_outlined,
            tooltip: '插入图片',
            onTap: () => unawaited(_pickImages()),
          ),
          _ToolButton(
            icon: Icons.attach_file_rounded,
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
    if (scheme.brightness == Brightness.dark) {
      bar = ColoredBox(color: scheme.surfaceContainerLow, child: bar);
    }
    return bar;
  }

  Widget _buildPreviewHint(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(22, 8, 22, 6),
      child: Row(
        children: [
          Icon(
            Icons.visibility_outlined,
            size: 14,
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
          const SizedBox(width: 6),
          Text(
            '预览模式 · 点击待办可勾选状态，点击右上角铅笔回到编辑',
            style: DesktopText.meta(context).copyWith(fontSize: 12),
          ),
        ],
      ),
    );
  }

  Widget _buildEditor(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 22),
      child: TextField(
        key: const Key('desktop-editor-field'),
        controller: _controller,
        focusNode: _focusNode,
        maxLines: null,
        expands: true,
        textAlignVertical: TextAlignVertical.top,
        keyboardType: TextInputType.multiline,
        style: TextStyle(
          fontSize: 15,
          height: 1.75,
          color: scheme.onSurface.withValues(alpha: 0.92),
        ),
        cursorColor: scheme.primary,
        decoration: InputDecoration(
          border: InputBorder.none,
          isCollapsed: false,
          contentPadding: const EdgeInsets.only(top: 16, bottom: 32),
          hintText: '开始记录…\n\n支持 Markdown，输入 #标签 归类，拖不进来的图片可点工具栏插入',
          hintStyle: TextStyle(
            fontSize: 15,
            height: 1.75,
            color: scheme.onSurfaceVariant.withValues(alpha: 0.55),
          ),
        ),
      ),
    );
  }

  Widget _buildPreview(BuildContext context, Note? note, String text) {
    if (text.trim().isEmpty) {
      return Center(
        child: Text(
          '这篇笔记还没有内容',
          style: DesktopText.meta(context),
        ),
      );
    }
    return Scrollbar(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(22, 16, 22, 40),
        child: MemosMarkdownRenderer(
          content: text,
          note: note,
          onTagTap: widget.onTagTap,
          onLinkTap: (url) => unawaited(_openLink(url)),
          onCheckboxTap: (index) => unawaited(_toggleTodoAt(index)),
        ),
      ),
    );
  }
}

class _ToolButton extends StatelessWidget {
  const _ToolButton({
    required this.tooltip,
    required this.onTap,
    this.icon,
    this.label,
  });

  final String tooltip;
  final VoidCallback onTap;
  final IconData? icon;
  final String? label;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Tooltip(
      message: tooltip,
      waitDuration: const Duration(milliseconds: 450),
      child: InkWell(
        borderRadius: BorderRadius.circular(6),
        onTap: onTap,
        child: SizedBox(
          width: 32,
          height: 30,
          child: Center(
            child: icon != null
                ? Icon(icon, size: 18, color: scheme.onSurfaceVariant)
                : Text(
                    label ?? '',
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w700,
                      color: scheme.onSurfaceVariant,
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
      color: Theme.of(context).dividerColor,
    );
  }
}
