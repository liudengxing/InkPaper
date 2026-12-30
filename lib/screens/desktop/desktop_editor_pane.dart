import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderEditable;
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:inkpaper/models/note_model.dart';
import 'package:inkpaper/platform/app_storage.dart';
import 'package:inkpaper/platform/desktop_clipboard_service.dart';
import 'package:inkpaper/platform/desktop_speech_service.dart';
import 'package:inkpaper/platform/platform_capabilities.dart';
import 'package:inkpaper/providers/app_provider.dart';
import 'package:inkpaper/screens/desktop/desktop_liquid_glass.dart';
import 'package:inkpaper/screens/desktop/desktop_note_text.dart';
import 'package:inkpaper/screens/desktop/desktop_paper.dart';
import 'package:inkpaper/screens/desktop/desktop_style.dart';
import 'package:inkpaper/screens/desktop/editor/desktop_drop_zone.dart';
import 'package:inkpaper/screens/desktop/editor/desktop_image_lightbox.dart';
import 'package:inkpaper/screens/desktop/editor/desktop_media_import.dart';
import 'package:inkpaper/screens/desktop/editor/editor_autocomplete_overlay.dart';
import 'package:inkpaper/screens/desktop/editor/editor_find_replace_bar.dart';
import 'package:inkpaper/screens/desktop/editor/editor_floating_toolbar.dart';
import 'package:inkpaper/screens/desktop/editor/editor_inline_ai_bar.dart';
import 'package:inkpaper/screens/desktop/editor/editor_slash_commands.dart';
import 'package:inkpaper/screens/desktop/editor/editor_split_view.dart';
import 'package:inkpaper/screens/desktop/editor/editor_status_bar.dart';
import 'package:inkpaper/screens/desktop/editor/editor_tag_suggestions.dart';
import 'package:inkpaper/screens/desktop/editor/editor_trigger_detector.dart';
import 'package:inkpaper/screens/desktop/editor/editor_voice_bar.dart';
import 'package:inkpaper/screens/desktop/editor/live_markdown_controller.dart';
import 'package:inkpaper/screens/desktop/editor/markdown_smart_editing.dart';
import 'package:inkpaper/screens/desktop/state/desktop_tag_index_controller.dart';
import 'package:inkpaper/services/ai_enhanced_service.dart';
import 'package:inkpaper/services/note_edit_history_service.dart';
import 'package:inkpaper/utils/local_file_uri.dart';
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
    this.draftRevision = 0,
    this.autoFocus = false,
    this.viewMode = EditorViewMode.edit,
    this.onViewModeChanged,
    this.zenMode = false,
    this.onToggleZenMode,
    this.onDirtyChanged,
    this.onOpenVoiceModelSettings,
  });

  final Note? note;
  final String? draftContent;

  /// 草稿会话版本号：连续新建草稿（Ctrl+N）时递增以强制重置输入内容。
  final int draftRevision;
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

  /// 未保存脏状态变化回调（供编辑区多标签显示脏标记）。
  final ValueChanged<bool>? onDirtyChanged;

  /// 打开离线语音模型设置（桌面壳注入设置工作区内跳转，避免 push 路由盖住标题栏）。
  final VoidCallback? onOpenVoiceModelSettings;

  @override
  State<DesktopEditorPane> createState() => DesktopEditorPaneState();
}

class DesktopEditorPaneState extends State<DesktopEditorPane> {
  static const Duration _autoSaveDelay = Duration(milliseconds: 900);

  late final LiveMarkdownEditingController _controller;
  final FocusNode _focusNode = FocusNode();
  Timer? _debounce;
  Timer? _historySnapshotTimer;
  bool _sessionSnapshotRecorded = false;
  String? _lastHistorySnapshotContent;

  /// 是否启用单画布实时渲染（Live Preview）；关闭时为纯源码模式。
  bool _livePreviewEnabled = true;

  /// 最近一次确认已落库的正文（trimRight 后）。
  String _savedContent = '';

  bool _dirty = false;
  bool _saving = false;
  Future<bool>? _inFlightSave;
  int _noteSession = 0;
  bool _externalConflict = false;
  String? _remoteDivergedContent;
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

  // ── Wave 2：`#` 标签补全 / `/` 斜杠命令 / Ctrl+J 行内 AI 写作条 ─────────────
  static const EditorTriggerDetector _triggerDetector = EditorTriggerDetector();
  static final AIEnhancedService _aiService = AIEnhancedService();

  /// 正文 Stack 的 Key：把浮层锚定到光标所在位置并约束在编辑区内。
  final GlobalKey _editorStackKey =
      GlobalKey(debugLabel: 'desktop-editor-stack');

  EditorTrigger? _autocompleteTrigger;
  List<TagSuggestion> _tagSuggestions = const <TagSuggestion>[];
  List<SlashCommand> _slashCommands = const <SlashCommand>[];
  int _autocompleteIndex = 0;
  String _autocompleteQuery = '';
  bool _suppressAutocomplete = false;

  bool _aiBarOpen = false;
  bool _aiContinueWrite = false;
  int _aiSession = 0;
  TextRange _aiRange = TextRange.empty;
  String _aiSelectedText = '';

  // ── Wave 4 / WP-13：Windows 离线语音速记（Sherpa-ONNX） ──────────────────
  final DesktopSpeechService _speech = DesktopSpeechService.instance;
  StreamSubscription<double>? _voiceLevelSub;
  Timer? _voiceTicker;
  bool _voiceBarOpen = false;
  double _voiceLevel = 0;
  DesktopSpeechAvailability? _voiceAvailability;
  String? _voiceError;

  bool get isDraft => widget.note == null;

  /// 当前是否有未保存修改。
  bool get isDirty => _dirty;

  EditorViewMode get _viewMode =>
      widget.onViewModeChanged != null ? widget.viewMode : _localViewMode;

  @override
  void initState() {
    super.initState();
    final initial = widget.note?.content ?? widget.draftContent ?? '';
    _localViewMode = widget.viewMode;
    _controller = LiveMarkdownEditingController(
      text: initial,
      livePreviewEnabled:
          _livePreviewEnabled && _localViewMode != EditorViewMode.preview,
      zoom: _zoom,
    );
    _savedContent = (widget.note?.content ?? '').trimRight();
    _dirty = widget.note == null && _controller.text.trim().isNotEmpty;
    _controller.addListener(_handleTextChanged);
    _focusNode.onKeyEvent = _handleEditorKeyEvent;
    _speech.addListener(_handleSpeechChanged);
    _voiceLevelSub = _speech.levelStream.listen(_handleVoiceLevel);
    _restartHistorySnapshotTimer();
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
    final draftReset =
        newId == null && oldWidget.draftRevision != widget.draftRevision;
    if (oldId != newId || draftReset) {
      // 切换到另一篇笔记（或新的草稿会话）：递增 session 使在途保存失效并重置编辑状态。
      _noteSession++;
      _debounce?.cancel();
      _inFlightSave = null;
      _saving = false;
      _externalConflict = false;
      _remoteDivergedContent = null;
      _savedAt = null;
      _sessionSnapshotRecorded = false;
      _lastHistorySnapshotContent = null;
      _restartHistorySnapshotTimer();
      // 切换笔记时收起文内查找浮条，视图模式保持用户当前选择。
      _findOpen = false;
      _findShowReplace = false;
      _closeAutocomplete(silent: true);
      _aiBarOpen = false;
      _aiSession++;
      _resetVoiceState(cancelService: true);
      final incoming = widget.note?.content ?? widget.draftContent ?? '';
      _savedContent = (widget.note?.content ?? '').trimRight();
      _suppressAutocomplete = true;
      try {
        _controller.value = TextEditingValue(
          text: incoming,
          selection: TextSelection.collapsed(offset: incoming.length),
        );
      } finally {
        _suppressAutocomplete = false;
      }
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

    // 同一篇笔记的外部更新（同步拉回、置顶变化等）：
    // - 本地无未保存修改时直接刷新正文；
    // - 本地有未保存修改且远端已偏离基线时，暂停自动保存并提示冲突，避免静默覆盖。
    final incomingNote = widget.note;
    if (incomingNote != null) {
      final incomingTrimmed = incomingNote.content.trimRight();
      if (!_dirty) {
        if (incomingTrimmed != _controller.text.trimRight()) {
          _savedContent = incomingTrimmed;
          _externalConflict = false;
          _remoteDivergedContent = null;
          _closeAutocomplete(silent: true);
          _suppressAutocomplete = true;
          try {
            _controller.value = TextEditingValue(
              text: incomingNote.content,
              selection:
                  TextSelection.collapsed(offset: incomingNote.content.length),
            );
          } finally {
            _suppressAutocomplete = false;
          }
        }
      } else if (incomingTrimmed != _savedContent) {
        _debounce?.cancel();
        _externalConflict = true;
        _remoteDivergedContent = incomingNote.content;
      } else if (_externalConflict) {
        _externalConflict = false;
        _remoteDivergedContent = null;
      }
    }
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _historySnapshotTimer?.cancel();
    _historySnapshotTimer = null;
    _voiceTicker?.cancel();
    _voiceTicker = null;
    unawaited(_voiceLevelSub?.cancel());
    _speech.removeListener(_handleSpeechChanged);
    if (_voiceBarOpen) {
      unawaited(_speech.cancel());
    }
    _voiceBarOpen = false;
    _controller.removeListener(_handleTextChanged);
    _controller.dispose();
    _focusNode.onKeyEvent = null;
    _focusNode.dispose();
    super.dispose();
  }

  // ── Wave 4 / WP-13：语音速记控制 ─────────────────────────────────────────

  /// 供外壳（全局速记 / 快捷入口）启动编辑区语音速记。
  Future<void> startVoiceInput() async {
    if (!mounted) {
      return;
    }
    if (_voiceBarOpen &&
        (_speech.state == DesktopSpeechState.recording ||
            _speech.state == DesktopSpeechState.preparing)) {
      return;
    }
    _closeInlineAi();
    _voiceTicker?.cancel();
    if (_voiceBarOpen) {
      unawaited(_speech.cancel());
    }
    setState(() {
      _voiceBarOpen = true;
      _voiceLevel = 0;
      _voiceAvailability = null;
      _voiceError = null;
    });

    final availability = await _speech.checkAvailability();
    if (!mounted || !_voiceBarOpen) {
      return;
    }
    if (availability != DesktopSpeechAvailability.available) {
      setState(() {
        _voiceAvailability = availability;
        _voiceError = null;
      });
      return;
    }

    final started = await _speech.start();
    if (!mounted || !_voiceBarOpen) {
      return;
    }
    if (started != DesktopSpeechAvailability.available) {
      setState(() {
        _voiceAvailability = started;
        _voiceError = _speech.lastError;
      });
      return;
    }
    setState(() {
      _voiceAvailability = null;
      _voiceError = null;
    });
    _startVoiceTicker();
  }

  void _handleSpeechChanged() {
    if (!mounted || !_voiceBarOpen) {
      return;
    }
    final state = _speech.state;
    if (state == DesktopSpeechState.error) {
      _voiceTicker?.cancel();
      _voiceTicker = null;
      setState(() {
        _voiceAvailability = _speech.availability;
        _voiceError = _speech.lastError;
      });
      return;
    }
    if (state == DesktopSpeechState.completed ||
        state == DesktopSpeechState.idle) {
      _voiceTicker?.cancel();
      _voiceTicker = null;
    }
    setState(() {});
  }

  void _handleVoiceLevel(double level) {
    if (!mounted || !_voiceBarOpen) {
      return;
    }
    // 电平只写字段，不逐帧 setState：由 120ms ticker 聚合刷新波形。
    _voiceLevel = level.clamp(0.0, 1.0);
  }

  void _startVoiceTicker() {
    _voiceTicker?.cancel();
    _voiceTicker = Timer.periodic(const Duration(milliseconds: 120), (_) {
      if (!mounted || !_voiceBarOpen) {
        return;
      }
      if (_speech.state == DesktopSpeechState.recording) {
        setState(() {});
      }
    });
  }

  Future<void> _handleVoiceTap() async {
    if (!_voiceBarOpen) {
      await startVoiceInput();
      return;
    }
    final state = _speech.state;
    if (state == DesktopSpeechState.recording) {
      await _stopVoiceCapture();
      return;
    }
    if (state == DesktopSpeechState.completed && _speech.hasFinalText) {
      _insertVoiceText(_speech.finalText);
      return;
    }
    _closeVoiceBar();
  }

  Future<void> _stopVoiceCapture() async {
    _voiceTicker?.cancel();
    _voiceTicker = null;
    if (_speech.state != DesktopSpeechState.recording &&
        _speech.state != DesktopSpeechState.transcribing) {
      return;
    }
    await _speech.stop();
    if (!mounted) {
      return;
    }
    setState(() {
      _voiceAvailability = _speech.state == DesktopSpeechState.error
          ? _speech.availability
          : null;
      _voiceError = _speech.state == DesktopSpeechState.error
          ? (_speech.lastError ?? '转写失败，请重试')
          : null;
    });
  }

  void _insertVoiceText(String text) {
    final trimmed = text.trim();
    if (trimmed.isEmpty) {
      _closeVoiceBar();
      return;
    }
    final value = _controller.value;
    final length = value.text.length;
    final selection = value.selection;
    final start = selection.isValid ? selection.start.clamp(0, length) : length;
    final end = selection.isValid ? selection.end.clamp(start, length) : length;
    final newText = value.text.replaceRange(start, end, trimmed);
    _closeVoiceBar();
    _setTextAndSelection(
      newText,
      TextSelection.collapsed(offset: start + trimmed.length),
    );
    _focusNode.requestFocus();
  }

  void _openVoiceModelSettings() {
    _closeVoiceBar();
    if (!mounted) {
      return;
    }
    final openSettings = widget.onOpenVoiceModelSettings;
    if (openSettings != null) {
      openSettings();
    } else {
      unawaited(context.pushNamed('voiceModelSettings'));
    }
  }

  void _resetVoiceState({required bool cancelService}) {
    _voiceTicker?.cancel();
    _voiceTicker = null;
    final shouldCancel = cancelService && _voiceBarOpen;
    _voiceBarOpen = false;
    _voiceAvailability = null;
    _voiceError = null;
    _voiceLevel = 0;
    if (shouldCancel) {
      unawaited(_speech.cancel());
    }
  }

  void _closeVoiceBar() {
    if (!mounted) {
      _resetVoiceState(cancelService: true);
      return;
    }
    setState(() => _resetVoiceState(cancelService: true));
  }

  void _handleTextChanged() {
    final dirty = _controller.text.trimRight() != _savedContent;
    if (dirty != _dirty && mounted) {
      setState(() => _dirty = dirty);
      widget.onDirtyChanged?.call(dirty);
    }
    _debounce?.cancel();
    if (_dirty && !isDraft && !_externalConflict) {
      _debounce = Timer(_autoSaveDelay, () => unawaited(_save()));
    }
    // 光标 / 文本变化后重新检测 `#`、`/` 触发区间（输入过滤词时实时刷新候选）。
    _refreshAutocomplete();
  }

  /// 载入外部同步的云端版本，放弃当前未保存修改。
  void _reloadCloudVersion() {
    final remote = _remoteDivergedContent ?? widget.note?.content;
    if (remote == null || !mounted) {
      return;
    }
    _debounce?.cancel();
    _noteSession++;
    _savedContent = remote.trimRight();
    _sessionSnapshotRecorded = false;
    _lastHistorySnapshotContent = null;
    setState(() {
      _externalConflict = false;
      _remoteDivergedContent = null;
      _dirty = false;
    });
    _closeAutocomplete(silent: true);
    _suppressAutocomplete = true;
    try {
      _controller.value = TextEditingValue(
        text: remote,
        selection: TextSelection.collapsed(offset: remote.length),
      );
    } finally {
      _suppressAutocomplete = false;
    }
    widget.onDirtyChanged?.call(false);
  }

  /// 确认以本地内容覆盖外部已更新的云端版本。
  void _overwriteWithLocal() {
    if (!mounted) {
      return;
    }
    setState(() {
      _externalConflict = false;
      _remoteDivergedContent = null;
    });
    unawaited(_save());
  }

  /// 供外壳在切换笔记 / 关闭前调用：等待在途保存并循环落盘直至非脏。
  Future<void> flushSave() async {
    _debounce?.cancel();
    while (_inFlightSave != null || _dirty) {
      final inFlight = _inFlightSave;
      if (inFlight != null) {
        await inFlight;
        if (!mounted || !_dirty) {
          return;
        }
        continue;
      }
      if (!_dirty || _externalConflict) {
        return;
      }
      final saved = await _save();
      if (!saved || !mounted) {
        return;
      }
    }
  }

  void _restartHistorySnapshotTimer() {
    _historySnapshotTimer?.cancel();
    _historySnapshotTimer = null;
    if (isDraft || widget.note == null) {
      return;
    }
    _historySnapshotTimer = Timer.periodic(
      NoteEditHistoryService.midEditInterval,
      (_) => _snapshotMidEdit(),
    );
  }

  void _snapshotMidEdit() {
    if (isDraft || widget.note == null || !_dirty || _externalConflict) {
      return;
    }
    final content = _controller.text.trimRight();
    if (content.isEmpty || content == _lastHistorySnapshotContent) {
      return;
    }
    _lastHistorySnapshotContent = content;
    unawaited(
      NoteEditHistoryService.instance.addSnapshot(
        noteId: widget.note!.id,
        content: content,
      ),
    );
  }

  Future<bool> _save() {
    final existing = _inFlightSave;
    if (existing != null) {
      return existing;
    }
    final session = _noteSession;
    final future = _performSave(session);
    _inFlightSave = future;
    future.whenComplete(() {
      if (identical(_inFlightSave, future)) {
        _inFlightSave = null;
      }
    });
    return future;
  }

  Future<bool> _performSave(int session) async {
    final normalized = _controller.text.trimRight();
    final provider = context.read<AppProvider>();

    if (isDraft) {
      if (normalized.trim().isEmpty) {
        return false;
      }
      setState(() => _saving = true);
      try {
        final created = await provider.createNote(normalized);
        if (!mounted || session != _noteSession) {
          return true;
        }
        _savedContent = normalized;
        _savedAt = DateTime.now();
        final stillDirty = _controller.text.trimRight() != _savedContent;
        setState(() {
          _saving = false;
          _dirty = stillDirty;
        });
        widget.onDirtyChanged?.call(stillDirty);
        widget.onCreated(created);
        return true;
      } on Object catch (error) {
        Log.custom('DesktopEditor').warning('新建笔记失败: $error');
        if (mounted && session == _noteSession) {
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
        widget.onDirtyChanged?.call(false);
      }
      return true;
    }

    setState(() => _saving = true);
    if (!_sessionSnapshotRecorded &&
        note.content.isNotEmpty &&
        note.content.trimRight() != normalized) {
      final preEditContent = note.content;
      _sessionSnapshotRecorded = true;
      _lastHistorySnapshotContent = preEditContent;
      unawaited(
        NoteEditHistoryService.instance.addSnapshot(
          noteId: note.id,
          content: preEditContent,
        ),
      );
    }
    final ok = await provider.updateNote(note, normalized);
    if (!mounted || session != _noteSession) {
      return ok;
    }
    if (ok) {
      _savedContent = normalized;
      _savedAt = DateTime.now();
      _externalConflict = false;
      _remoteDivergedContent = null;
      final stillDirty = _controller.text.trimRight() != _savedContent;
      setState(() {
        _saving = false;
        _dirty = stillDirty;
      });
      widget.onDirtyChanged?.call(stillDirty);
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
        selStart == 0 ? 0 : text.lastIndexOf('\n', selStart - 1) + 1;
    final lastLineEndIdx = text.indexOf('\n', selEnd);
    final lastLineEnd = lastLineEndIdx == -1 ? text.length : lastLineEndIdx;
    final block = text.substring(firstLineStart, lastLineEnd);
    final lines = block.split('\n');
    if (lines.length == 1 && lines.first.trim().isEmpty) {
      final updated = '$prefix${lines.first}';
      final newText = text.replaceRange(firstLineStart, lastLineEnd, updated);
      _setTextAndSelection(
        newText,
        TextSelection.collapsed(offset: firstLineStart + prefix.length),
      );
      _focusNode.requestFocus();
      return;
    }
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

  void _insertBlockOnNewLine(String block, {int? cursorOffsetInBlock}) {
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
    final cursor = cursorOffsetInBlock != null
        ? (before.length + (needsLeadingBreak ? 1 : 0) + cursorOffsetInBlock)
            .clamp(0, newText.length)
        : (before + insertion).length - (needsTrailingBreak ? 1 : 0);
    _setTextAndSelection(newText, TextSelection.collapsed(offset: cursor));
    _focusNode.requestFocus();
  }

  void _insertLink() {
    _wrapSelection('[', '](https://)', placeholder: '链接文字');
  }

  // ── 三态视图 / 智能编辑 / 查找替换 / 贴图 / 拖放 / 灯箱（Wave 1） ────────────

  /// 切换编辑器三态视图：注入回调时交给壳层布局控制器持久化，否则仅本地切换。
  void _setViewMode(EditorViewMode mode) {
    if (mode != _viewMode || mode == EditorViewMode.preview) {
      _closeAutocomplete();
    }
    _controller.livePreviewEnabled =
        _livePreviewEnabled && mode != EditorViewMode.preview;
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

  /// `Ctrl+/`：在单画布实时渲染与纯源码模式之间切换（非编辑态先切回编辑态）。
  void _toggleLivePreview() {
    final next = !_livePreviewEnabled;
    setState(() {
      _livePreviewEnabled = next;
      _controller.livePreviewEnabled = next;
    });
    if (_viewMode != EditorViewMode.edit) {
      _setViewMode(EditorViewMode.edit);
    } else {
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

  /// 供壳层在托盘 / 全局热键唤起后把焦点落回正文（纯阅读态先切回纯编辑）。
  void focusEditor() {
    if (!mounted) {
      return;
    }
    if (_viewMode == EditorViewMode.preview) {
      _setViewMode(EditorViewMode.edit);
    }
    _focusNode.requestFocus();
  }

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

    // 补全浮层打开期间优先截获导航 / 提交 / 关闭键；焦点始终留在正文
    // `TextField` 内，用户可继续输入过滤词与中文输入法组词。
    if (_autocompleteTrigger != null) {
      final count = _autocompleteItemCount;
      if (key == LogicalKeyboardKey.arrowDown ||
          key == LogicalKeyboardKey.arrowUp) {
        if (count > 0) {
          final delta = key == LogicalKeyboardKey.arrowDown ? 1 : -1;
          setState(() {
            _autocompleteIndex = (_autocompleteIndex + delta + count) % count;
          });
        }
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.escape) {
        _closeAutocomplete();
        return KeyEventResult.handled;
      }
      final isCommitKey = key == LogicalKeyboardKey.enter ||
          key == LogicalKeyboardKey.numpadEnter ||
          key == LogicalKeyboardKey.tab;
      if (isCommitKey && !ctrl && !alt && !shift && count > 0) {
        _acceptAutocomplete(_autocompleteIndex);
        return KeyEventResult.handled;
      }
    }

    final inCodeBlock = FocusManager.instance.primaryFocus?.debugLabel
            ?.startsWith('desktop-live-code-') ??
        false;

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
        // 围栏代码块内不套用 Markdown 行内格式，也不让 Ctrl+K 冒泡到壳层。
        if (inCodeBlock) {
          return KeyEventResult.handled;
        }
        return _applySmartEdit(
          _smartEditing.handleFormat(text, selection, action),
        );
      }
      if (key == LogicalKeyboardKey.keyE && !shift) {
        _cycleViewMode();
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.slash && !shift) {
        _toggleLivePreview();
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
      if (key == LogicalKeyboardKey.keyJ && !shift) {
        _openInlineAi(continueWrite: false);
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.equal ||
          key == LogicalKeyboardKey.numpadAdd) {
        _setZoom(_zoom + EditorStatusBar.zoomStep);
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.minus ||
          key == LogicalKeyboardKey.numpadSubtract) {
        _setZoom(_zoom - EditorStatusBar.zoomStep);
        return KeyEventResult.handled;
      }
      if ((key == LogicalKeyboardKey.digit0 ||
              key == LogicalKeyboardKey.numpad0) &&
          !shift) {
        _setZoom(1.0);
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
      // 围栏代码块内交由代码 TextField 原生换行，不触发 Markdown 列表/引用续行。
      if (inCodeBlock) {
        return KeyEventResult.ignored;
      }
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

  // ── `#` 标签补全 / `/` 斜杠命令浮层 ─────────────────────────────────────────

  int get _autocompleteItemCount =>
      _autocompleteTrigger?.kind == EditorTriggerKind.tag
          ? _tagSuggestions.length
          : _slashCommands.length;

  /// 读取标签候选：优先取 `DesktopTagIndexController.tagCounts` 的完整路径集合
  /// （包含未展开的父级路径）；面板脱离壳层独立使用时回退当前笔记已有标签。
  List<String> _tagCandidates() {
    DesktopTagIndexController? tagIndex;
    try {
      tagIndex =
          Provider.of<DesktopTagIndexController?>(context, listen: false);
    } on Object {
      tagIndex = null;
    }
    final keys = tagIndex?.tagCounts.keys;
    if (keys != null && keys.isNotEmpty) {
      return keys.toList(growable: false);
    }
    return const <String>[];
  }

  void _clearAutocompleteState() {
    _autocompleteTrigger = null;
    _tagSuggestions = const <TagSuggestion>[];
    _slashCommands = const <SlashCommand>[];
    _autocompleteIndex = 0;
    _autocompleteQuery = '';
  }

  void _closeAutocomplete({bool silent = false}) {
    if (_autocompleteTrigger == null) {
      return;
    }
    if (silent || !mounted) {
      _clearAutocompleteState();
      return;
    }
    setState(_clearAutocompleteState);
  }

  /// 根据当前正文与光标位置刷新补全浮层；无触发时自动收起。
  void _refreshAutocomplete() {
    if (!mounted) {
      return;
    }
    if (_suppressAutocomplete || !_focusNode.hasFocus) {
      _closeAutocomplete();
      return;
    }
    final value = _controller.value;
    // 输入法组词中（composing 非空）不切换候选，避免打断中文输入。
    if (value.composing.isValid && !value.composing.isCollapsed) {
      return;
    }
    final trigger = _viewMode == EditorViewMode.preview
        ? null
        : _triggerDetector.detect(value.text, value.selection);
    if (trigger == null) {
      _closeAutocomplete();
      return;
    }
    var tagItems = const <TagSuggestion>[];
    var slashItems = const <SlashCommand>[];
    if (trigger.kind == EditorTriggerKind.tag) {
      tagItems = suggestTags(_tagCandidates(), trigger.query);
      if (tagItems.isEmpty) {
        _closeAutocomplete();
        return;
      }
    } else {
      slashItems = filterSlashCommands(trigger.query);
    }
    final count = trigger.kind == EditorTriggerKind.tag
        ? tagItems.length
        : slashItems.length;
    final sameTrigger = _autocompleteTrigger != null &&
        _autocompleteTrigger!.kind == trigger.kind &&
        _autocompleteTrigger!.start == trigger.start;
    final queryUnchanged = trigger.query == _autocompleteQuery;
    setState(() {
      _autocompleteTrigger = trigger;
      _tagSuggestions = tagItems;
      _slashCommands = slashItems;
      _autocompleteQuery = trigger.query;
      _autocompleteIndex = sameTrigger && queryUnchanged && count > 0
          ? _autocompleteIndex.clamp(0, count - 1)
          : 0;
    });
  }

  /// 提交当前高亮的候选项（Enter / Tab / 鼠标点击）。
  void _acceptAutocomplete(int index) {
    final trigger = _autocompleteTrigger;
    if (trigger == null) {
      return;
    }
    final text = _controller.text;
    if (trigger.start < 0 || trigger.end > text.length) {
      _closeAutocomplete();
      return;
    }
    if (trigger.kind == EditorTriggerKind.tag) {
      if (index < 0 || index >= _tagSuggestions.length) {
        return;
      }
      final replacement = '#${_tagSuggestions[index].fullPath} ';
      final newText =
          text.replaceRange(trigger.start, trigger.end, replacement);
      setState(_clearAutocompleteState);
      _setTextAndSelection(
        newText,
        TextSelection.collapsed(offset: trigger.start + replacement.length),
      );
      _focusNode.requestFocus();
      return;
    }
    if (index < 0 || index >= _slashCommands.length) {
      return;
    }
    final result = executeSlashCommand(
      command: _slashCommands[index],
      text: text,
      trigger: trigger,
    );
    switch (result.kind) {
      case SlashCommandKind.insertText:
        final newText = result.newText;
        final newSelection = result.newSelection;
        if (newText == null || newSelection == null) {
          return;
        }
        setState(_clearAutocompleteState);
        _setTextAndSelection(newText, newSelection);
        _focusNode.requestFocus();
      case SlashCommandKind.requestImage:
        _removeAutocompleteTriggerText(trigger);
        unawaited(_pickImages());
      case SlashCommandKind.requestAiContinue:
        _removeAutocompleteTriggerText(trigger);
        _openInlineAi(continueWrite: true);
    }
  }

  void _removeAutocompleteTriggerText(EditorTrigger trigger) {
    final text = _controller.text;
    if (trigger.start < 0 || trigger.end > text.length) {
      setState(_clearAutocompleteState);
      return;
    }
    final newText = text.replaceRange(trigger.start, trigger.end, '');
    setState(_clearAutocompleteState);
    _setTextAndSelection(
      newText,
      TextSelection.collapsed(offset: trigger.start),
    );
  }

  /// 找到正文 `RenderEditable`（用于把浮层锚定到光标位置）。
  static RenderEditable? _findRenderEditable(RenderObject? node) {
    if (node == null) {
      return null;
    }
    if (node is RenderEditable) {
      return node;
    }
    RenderEditable? found;
    node.visitChildren((child) {
      found ??= _findRenderEditable(child);
    });
    return found;
  }

  Offset? _caretGlobalPosition() {
    final primaryFocus = FocusManager.instance.primaryFocus;
    final usePrimaryChild = primaryFocus != null &&
        primaryFocus != _focusNode &&
        _focusNode.descendants.contains(primaryFocus);
    final focusContext =
        usePrimaryChild ? primaryFocus.context : _focusNode.context;
    if (focusContext == null || !focusContext.mounted) {
      return null;
    }
    final editable = _findRenderEditable(focusContext.findRenderObject());
    if (editable == null || !editable.hasSize) {
      return null;
    }
    final int offset;
    if (usePrimaryChild) {
      final localLength = editable.plainText.length;
      final localSel = editable.selection;
      offset = localSel != null && localSel.isValid
          ? localSel.extentOffset.clamp(0, localLength)
          : localLength;
    } else {
      final textLength = _controller.text.length;
      final selection = _controller.selection;
      offset = selection.isValid
          ? selection.extentOffset.clamp(0, textLength)
          : textLength;
    }
    try {
      final caret = editable.getLocalRectForCaret(TextPosition(offset: offset));
      return editable.localToGlobal(caret.bottomLeft);
    } on Object {
      return null;
    }
  }

  /// 补全浮层：以光标位置为锚点，限制在编辑区 Stack 内并自动防溢出翻转。
  Widget _buildAutocompleteLayer(BuildContext context) {
    final trigger = _autocompleteTrigger!;
    final stackContext = _editorStackKey.currentContext;
    final stackBox = stackContext != null && stackContext.mounted
        ? stackContext.findRenderObject() as RenderBox?
        : null;
    final viewport = stackBox != null && stackBox.hasSize
        ? stackBox.size
        : MediaQuery.sizeOf(context);
    const panelWidth = 320.0;
    const estimatedHeight = 280.0;
    var anchor = const Rect.fromLTWH(24, 24, 1, 1);
    final caretGlobal = _caretGlobalPosition();
    if (caretGlobal != null && stackBox != null && stackBox.hasSize) {
      final local = stackBox.globalToLocal(caretGlobal);
      anchor = Rect.fromLTWH(local.dx, local.dy, 1, 1);
    }
    final offset = resolveAutocompleteOffset(
      anchor: anchor,
      panelSize: const Size(panelWidth, estimatedHeight),
      screenSize: viewport,
      margin: 8,
    );
    final isTag = trigger.kind == EditorTriggerKind.tag;
    final Widget panel;
    if (isTag) {
      panel = EditorAutocompleteOverlay(
        items: _tagSuggestions,
        selectedIndex: _autocompleteIndex,
        width: panelWidth,
        takeFocus: false,
        onSelect: (suggestion) =>
            _acceptAutocomplete(_tagSuggestions.indexOf(suggestion)),
        onDismiss: _closeAutocomplete,
        onHighlightChanged: (index) {
          if (index != _autocompleteIndex) {
            setState(() => _autocompleteIndex = index);
          }
        },
      );
    } else {
      panel = SlashCommandMenu(
        items: _slashCommands,
        selectedIndex: _autocompleteIndex,
        width: panelWidth,
        takeFocus: false,
        onSelect: (command) =>
            _acceptAutocomplete(_slashCommands.indexOf(command)),
        onDismiss: _closeAutocomplete,
        onHighlightChanged: (index) {
          if (index != _autocompleteIndex) {
            setState(() => _autocompleteIndex = index);
          }
        },
      );
    }
    return Positioned(left: offset.dx, top: offset.dy, child: panel);
  }

  // ── Ctrl+J 行内 AI 写作条 / 斜杠「AI 续写」 ──────────────────────────────────

  /// 打开行内 AI 条：[continueWrite] 为 false 时取当前选中文本（未选中不弹出）；
  /// 为 true 时（斜杠「AI 续写」）以整篇正文为上下文在文末续写。
  void _openInlineAi({required bool continueWrite}) {
    final text = _controller.text;
    final selection = _controller.selection;
    final TextRange range;
    final String selected;
    if (continueWrite) {
      if (text.trim().isEmpty) {
        return;
      }
      final cursor = selection.isValid
          ? selection.extentOffset.clamp(0, text.length)
          : text.length;
      range = TextRange.collapsed(cursor);
      selected = text;
    } else {
      final valid = selection.isValid &&
          !selection.isCollapsed &&
          selection.end <= text.length;
      if (!valid) {
        return;
      }
      range = TextRange(start: selection.start, end: selection.end);
      selected = text.substring(range.start, range.end);
      if (selected.trim().isEmpty) {
        return;
      }
    }
    _closeAutocomplete(silent: true);
    if (_voiceBarOpen) {
      _closeVoiceBar();
    }
    setState(() {
      _aiBarOpen = true;
      _aiContinueWrite = continueWrite;
      _aiRange = range;
      _aiSelectedText = selected;
      _aiSession++;
    });
  }

  void _closeInlineAi() {
    if (!_aiBarOpen || !mounted) {
      return;
    }
    setState(() {
      _aiBarOpen = false;
      _aiSession++;
    });
    _focusNode.requestFocus();
  }

  /// AI 结果「替换」：用结果替换打开 AI 条时记录的选区。
  void _applyInlineAiReplace(String result) {
    final text = _controller.text;
    final start = _aiRange.start.clamp(0, text.length);
    final end = _aiRange.end.clamp(start, text.length);
    final newText = text.replaceRange(start, end, result);
    _closeInlineAi();
    _setTextAndSelection(
      newText,
      TextSelection.collapsed(offset: start + result.length),
    );
  }

  /// AI 结果「插入下方」：选区（或续写时的文末）所在行下方空一行插入结果。
  void _applyInlineAiInsertBelow(String result) {
    final text = _controller.text;
    final String newText;
    final int cursor;
    if (_aiContinueWrite || text.isEmpty) {
      final sep = text.isEmpty
          ? ''
          : (text.endsWith('\n\n')
              ? ''
              : (text.endsWith('\n') ? '\n' : '\n\n'));
      newText = '$text$sep$result';
      cursor = newText.length;
    } else {
      final anchor = _aiRange.end.clamp(0, text.length);
      final after = text.substring(anchor);
      final lineBreak = after.indexOf('\n');
      final insertAt = lineBreak == -1 ? text.length : anchor + lineBreak + 1;
      final before = text.substring(0, insertAt);
      final rest = text.substring(insertAt);
      if (rest.isEmpty) {
        final sep = before.endsWith('\n\n')
            ? ''
            : (before.endsWith('\n') ? '\n' : '\n\n');
        newText = '$before$sep$result';
        cursor = newText.length;
      } else {
        newText = '$before$result\n\n$rest';
        cursor = insertAt + result.length;
      }
    }
    _closeInlineAi();
    _setTextAndSelection(newText, TextSelection.collapsed(offset: cursor));
  }

  /// 行内 AI 请求：复用 `AIEnhancedService`（配置取 `AppProvider.appConfig`）。
  ///
  /// - 润色 / 扩写 / 提取待办 / 续写走 `continueWriting(customPrompt: ...)`；
  /// - 总结走 `generateSummary`；`generateSummary` 为全文摘要设计，选区不足
  ///   200 字会被直接拒绝，此时回退到续写引擎的「要点总结」提示词。
  Future<String> _requestInlineAi(
    InlineAiAction action,
    String selectedText, {
    BuildContext? context,
  }) async {
    final provider =
        Provider.of<AppProvider>(context ?? this.context, listen: false);
    final config = provider.appConfig;
    final apiKey = config.aiApiKey;
    final apiUrl = config.aiApiUrl;
    final model = config.aiModel;
    if (apiKey == null || apiKey.isEmpty || apiUrl == null || apiUrl.isEmpty) {
      throw StateError('请先在设置中配置 AI 服务（API Key 与接口地址）');
    }
    final content = selectedText.trim();
    if (content.isEmpty) {
      throw StateError('所选内容为空，无法处理');
    }
    Future<String> continueWith(String prompt, {int maxLength = 400}) async {
      final (text, error) = await _aiService.continueWriting(
        content: content,
        apiKey: apiKey,
        apiUrl: apiUrl,
        model: model,
        maxLength: maxLength,
        allNotes: provider.notes,
        customPrompt: prompt,
      );
      if (error != null) {
        throw StateError(error);
      }
      final trimmed = text?.trim() ?? '';
      if (trimmed.isEmpty) {
        throw StateError('AI 未返回内容');
      }
      return trimmed;
    }

    switch (action) {
      case InlineAiAction.summarize:
        final (summary, error) = await _aiService.generateSummary(
          content: content,
          apiKey: apiKey,
          apiUrl: apiUrl,
          model: model,
          allNotes: provider.notes,
        );
        if (error == null && summary != null && summary.trim().isNotEmpty) {
          return summary.trim();
        }
        if (content.length < 200) {
          return continueWith(
            '请用简洁的中文要点总结下面这段文字，保留原意，直接输出总结结果，不要解释。',
            maxLength: 160,
          );
        }
        throw StateError(error ?? 'AI 未返回内容');
      case InlineAiAction.polish:
        return continueWith(
          '请润色下面这段文字：使表达更通顺、准确、精炼，保留原意与原语言，直接输出润色后的正文，不要输出解释或引号。',
        );
      case InlineAiAction.expand:
        return continueWith(
          '请扩写下面这段文字：保持原意与语气，补充细节与过渡，直接输出扩写后的正文，不要解释。',
        );
      case InlineAiAction.extractTodos:
        return continueWith(
          '请从下面这段文字中提取可执行的待办事项：每行一条，统一用「- [ ] 」开头，只输出待办列表，不要解释。',
          maxLength: 300,
        );
      case InlineAiAction.continueWrite:
        final (text, error) = await _aiService.continueWriting(
          content: content,
          apiKey: apiKey,
          apiUrl: apiUrl,
          model: model,
          allNotes: provider.notes,
          customPrompt:
              config.useCustomPrompt ? config.customContinuationPrompt : null,
        );
        if (error != null) {
          throw StateError(error);
        }
        final trimmed = text?.trim() ?? '';
        if (trimmed.isEmpty) {
          throw StateError('AI 未返回内容');
        }
        return trimmed;
    }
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
    final localPath = localPathFromFileUri(trimmed);
    if (localPath.isEmpty || !mounted) {
      return;
    }
    await showDesktopImageLightbox(
      context,
      imagePathOrUri: localPath,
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
    final savedPath = await FilePicker.platform.saveFile(
      dialogTitle: '图片另存为',
      fileName: p.basename(localPath),
      bytes: bytes,
    );
    if (savedPath != null &&
        savedPath.isNotEmpty &&
        PlatformCapabilities.isDesktop) {
      await File(savedPath).writeAsBytes(bytes, flush: true);
    }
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
        codes.add('![图片](${toLocalFileUri(dest)})');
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
        codes.add('[📎 ${file.name}](${toLocalFileUri(dest)})');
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
      if (trimmed.toLowerCase().startsWith('file:')) {
        final filePath = localPathFromFileUri(trimmed);
        if (!await File(filePath).exists()) {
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
    if (!mounted) {
      return;
    }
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
    _closeAutocomplete(silent: true);
    _suppressAutocomplete = true;
    try {
      _setTextAndSelection(
        newText,
        TextSelection.collapsed(offset: newText.length),
      );
    } finally {
      _suppressAutocomplete = false;
    }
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
    final mode = _viewMode;
    final isGlass = DesktopTokens.isLiquidGlass(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;

    final editorStack = Stack(
      key: _editorStackKey,
      clipBehavior: Clip.none,
      children: [
        Positioned.fill(
          child: _buildEditorArea(
            context,
            note,
            mode,
            topPadding: isGlass ? 54 : 16,
          ),
        ),
        if (isGlass)
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: LiquidGlassFrostedStrip(
              tintColor:
                  isDark ? const Color(0xC213151A) : const Color(0xC2FFFFFF),
              child: _buildHeader(context, note),
            ),
          ),
        if (_findOpen)
          Positioned(
            top: isGlass ? 50 : 8,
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
        // Wave 2：`#` 标签补全 / `/` 斜杠命令浮层（不抢焦点，锚定光标）。
        if (_autocompleteTrigger != null) _buildAutocompleteLayer(context),
        // v2.0：底部居中悬浮格式条（纯编辑 / 分栏且无 AI/语音浮条时显示）。
        if (mode != EditorViewMode.preview && !_aiBarOpen && !_voiceBarOpen)
          Positioned(
            left: 12,
            right: 12,
            bottom: 18,
            child: Center(
              child: EditorFloatingToolbar(
                voiceActive: _voiceBarOpen,
                onH1: () => _toggleLinePrefix('# '),
                onH2: () => _toggleLinePrefix('## '),
                onBold: () => _wrapSelection('**', '**', placeholder: '加粗文字'),
                onItalic: () => _wrapSelection('*', '*', placeholder: '斜体文字'),
                onUnderline: () =>
                    _wrapSelection('<u>', '</u>', placeholder: '下划线文字'),
                onStrikethrough: () =>
                    _wrapSelection('~~', '~~', placeholder: '删除线文字'),
                onInlineCode: () =>
                    _wrapSelection('`', '`', placeholder: 'code'),
                onLink: _insertLink,
                onImage: () => unawaited(_pickImages()),
                onVoice: () => unawaited(_handleVoiceTap()),
                onAi: _handleFloatingAiTap,
                onMoreAction: _handleFloatingMoreAction,
              ),
            ),
          ),
        // Wave 2：Ctrl+J 行内 AI 写作条（浮在编辑区底部居中）。
        if (_aiBarOpen)
          Positioned(
            left: 0,
            right: 0,
            bottom: 12,
            child: Center(
              child: EditorInlineAiBar(
                key: ValueKey<int>(_aiSession),
                selectedText: _aiSelectedText,
                continueWrite: _aiContinueWrite,
                onReplace: _applyInlineAiReplace,
                onInsertBelow: _applyInlineAiInsertBelow,
                onDiscard: _closeInlineAi,
                onClose: _closeInlineAi,
                aiRequest: _requestInlineAi,
              ),
            ),
          ),
        // Wave 4 / WP-13：离线语音速记浮条（浮在编辑区底部居中）。
        if (_voiceBarOpen)
          Positioned(
            left: 0,
            right: 0,
            bottom: 12,
            child: Center(
              child: EditorVoiceBar(
                state: _speech.state,
                elapsed: _speech.elapsed,
                partialText: _speech.partialText,
                finalText: _speech.finalText,
                amplitude: _voiceLevel,
                availability: _voiceAvailability,
                errorMessage: _voiceError,
                onStop: () => unawaited(_stopVoiceCapture()),
                onInsert: _insertVoiceText,
                onCancel: _closeVoiceBar,
                onClose: _closeVoiceBar,
                onRequestOpenModelSettings: _openVoiceModelSettings,
              ),
            ),
          ),
      ],
    );

    final column = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (!isGlass) ...[
          _buildHeader(context, note),
          DesktopTokens.hairlineDivider(context),
        ],
        if (_externalConflict) _buildExternalConflictBanner(context),
        if (mode == EditorViewMode.preview) ...[
          _buildPreviewHint(context),
          DesktopTokens.hairlineDivider(context),
        ],
        Expanded(child: editorStack),
      ],
    );

    return ColoredBox(
      color: DesktopTokens.isLiquidGlass(context)
          ? Colors.transparent
          : DesktopTokens.paperSurface(context),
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

  void _handleFloatingAiTap() {
    final selection = _controller.selection;
    final hasSelection = selection.isValid &&
        !selection.isCollapsed &&
        _controller.text
            .substring(
              selection.start.clamp(0, _controller.text.length),
              selection.end.clamp(0, _controller.text.length),
            )
            .trim()
            .isNotEmpty;
    _openInlineAi(continueWrite: !hasSelection);
  }

  void _handleFloatingMoreAction(EditorFloatingMoreAction action) {
    switch (action) {
      case EditorFloatingMoreAction.quote:
        _toggleLinePrefix('> ');
      case EditorFloatingMoreAction.list:
        _toggleLinePrefix('- ');
      case EditorFloatingMoreAction.checklist:
        _toggleLinePrefix('- [ ] ');
      case EditorFloatingMoreAction.codeBlock:
        _insertBlockOnNewLine('```\n\n```', cursorOffsetInBlock: 4);
      case EditorFloatingMoreAction.rule:
        _insertBlockOnNewLine('---');
      case EditorFloatingMoreAction.attachment:
        unawaited(_pickAttachments());
    }
  }

  void _setZoom(double value) {
    final next = EditorStatusBar.clampZoom(value);
    if (next != _zoom && mounted) {
      setState(() => _zoom = next);
      _controller.zoom = next;
    }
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
    final statusColor = _saving
        ? SettingsPalette.subtitle(context)
        : _dirty
            ? warning
            : SettingsPalette.subtitle(context);
    final statusText = _saving
        ? '保存中…'
        : _dirty
            ? (isDraft ? '尚未保存' : '未保存')
            : (_savedAt != null
                ? '已保存 ${DesktopNoteText.formatTime(_savedAt!)}'
                : '已保存');
    final statusGlyph = _saving
        ? SettingsGlyph.refresh
        : _dirty
            ? SettingsGlyph.editNote
            : SettingsGlyph.checkCircle;

    String? lastBreadcrumbText;
    var cachedBreadcrumbTitle = '新建笔记';
    final breadcrumb = isDraft
        ? ValueListenableBuilder<TextEditingValue>(
            valueListenable: _controller,
            builder: (context, value, _) {
              if (value.text != lastBreadcrumbText) {
                lastBreadcrumbText = value.text;
                cachedBreadcrumbTitle = value.text.trim().isEmpty
                    ? '新建笔记'
                    : DesktopNoteText.titleOf(value.text);
              }
              return Text(
                cachedBreadcrumbTitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: DesktopText.title(context).copyWith(fontSize: 15),
              );
            },
          )
        : Text(
            '全部笔记',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: DesktopText.meta(context).copyWith(
              fontSize: 12.5,
              color: DesktopTokens.faint(context),
            ),
          );

    String? lastWordCountText;
    var cachedWordCount = 0;
    final wordCount = ValueListenableBuilder<TextEditingValue>(
      valueListenable: _controller,
      builder: (context, value, _) {
        if (value.text != lastWordCountText) {
          lastWordCountText = value.text;
          cachedWordCount = EditorStatusBar.countWords(value.text);
        }
        return Text(
          '$cachedWordCount 字',
          style: DesktopText.rowMeta(context).copyWith(
            color: DesktopTokens.muted(context),
          ),
        );
      },
    );

    return LayoutBuilder(
      builder: (context, constraints) {
        final showTimestamps = note != null && constraints.maxWidth >= 560;
        return ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 40),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(22, 6, 12, 6),
            child: Row(
              children: [
                Expanded(child: breadcrumb),
                const SizedBox(width: 10),
                // 字数统计（等宽数字防抖动）
                wordCount,
                if (showTimestamps) ...[
                  const SizedBox(width: 8),
                  Text(
                    '创建 ${DesktopNoteText.formatTime(note.createdAt)} · 更新 ${DesktopNoteText.formatTime(note.updatedAt)}',
                    maxLines: 1,
                    softWrap: false,
                    style: DesktopText.rowMeta(context).copyWith(
                      color: DesktopTokens.faint(context),
                    ),
                  ),
                ],
                const SizedBox(width: 10),
                // 保存状态：线框小图标 + 文字
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SettingsIcon(statusGlyph, size: 13, color: statusColor),
                    const SizedBox(width: 4),
                    Text(
                      statusText,
                      style: DesktopText.rowMeta(context).copyWith(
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
                  Builder(
                    builder: (context) {
                      final actionItems = <Widget>[
                        if (widget.zenMode &&
                            widget.onToggleZenMode != null) ...[
                          DesktopPaperIconButton(
                            tooltip: '退出禅模式 (Esc)',
                            glyph: SettingsGlyph.zen,
                            size: 28,
                            iconSize: 16,
                            selected: true,
                            onTap: widget.onToggleZenMode,
                          ),
                          const SizedBox(width: 2),
                        ],
                        DesktopPaperIconButton(
                          tooltip: '复制 Markdown',
                          glyph: SettingsGlyph.share,
                          size: 28,
                          iconSize: 16,
                          onTap: () => unawaited(_copyMarkdown()),
                        ),
                        const SizedBox(width: 2),
                        DesktopPaperIconButton(
                          tooltip: note!.isPinned ? '取消置顶' : '置顶笔记',
                          glyph: SettingsGlyph.pin,
                          size: 28,
                          iconSize: 16,
                          selected: note.isPinned,
                          onTap: () async {
                            final provider = context.read<AppProvider>();
                            await flushSave();
                            if (mounted) {
                              final latest =
                                  provider.getNoteById(note.id) ?? note;
                              await provider.togglePinStatus(latest);
                            }
                          },
                        ),
                        const SizedBox(width: 2),
                        DesktopPaperMenuButton<String>(
                          tooltip: '更多操作',
                          glyph: SettingsGlyph.more,
                          size: 28,
                          iconSize: 16,
                          entries: [
                            const DesktopPaperMenuHeader<String>('视图模式'),
                            const DesktopPaperMenuDivider<String>(),
                            DesktopPaperMenuItem(
                              value: 'mode_live',
                              label: '实时渲染',
                              glyph: SettingsGlyph.editNote,
                              selected: viewMode == EditorViewMode.edit &&
                                  _livePreviewEnabled,
                            ),
                            DesktopPaperMenuItem(
                              value: 'mode_source',
                              label: '纯源码模式',
                              glyph: SettingsGlyph.code,
                              selected: viewMode == EditorViewMode.edit &&
                                  !_livePreviewEnabled,
                            ),
                            DesktopPaperMenuItem(
                              value: 'mode_split',
                              label: '分栏预览',
                              glyph: SettingsGlyph.split,
                              selected: viewMode == EditorViewMode.split,
                            ),
                            DesktopPaperMenuItem(
                              value: 'mode_preview',
                              label: '纯阅读预览',
                              glyph: SettingsGlyph.eye,
                              selected: viewMode == EditorViewMode.preview,
                            ),
                            if (widget.onToggleZenMode != null)
                              DesktopPaperMenuItem(
                                value: 'zen',
                                label: widget.zenMode ? '退出禅模式' : '切换禅模式',
                                glyph: SettingsGlyph.zen,
                                selected: widget.zenMode,
                              ),
                            const DesktopPaperMenuDivider<String>(),
                            DesktopPaperMenuHeader<String>(
                              '字号缩放 (${(_zoom * 100).round()}%)',
                            ),
                            const DesktopPaperMenuDivider<String>(),
                            const DesktopPaperMenuItem(
                              value: 'zoom_in',
                              label: '放大字号',
                              glyph: SettingsGlyph.zoomIn,
                            ),
                            const DesktopPaperMenuItem(
                              value: 'zoom_out',
                              label: '缩小字号',
                              glyph: SettingsGlyph.zoomOut,
                            ),
                            const DesktopPaperMenuItem(
                              value: 'zoom_reset',
                              label: '重置字号 (100%)',
                              glyph: SettingsGlyph.refresh,
                            ),
                            const DesktopPaperMenuDivider<String>(),
                            const DesktopPaperMenuHeader<String>('笔记操作'),
                            const DesktopPaperMenuDivider<String>(),
                            const DesktopPaperMenuItem(
                              value: 'add_tag',
                              label: '添加标签',
                              glyph: SettingsGlyph.tag,
                            ),
                            const DesktopPaperMenuItem(
                              value: 'open',
                              label: '在独立页面打开',
                              glyph: SettingsGlyph.openExternal,
                            ),
                            const DesktopPaperMenuItem(
                              value: 'copy',
                              label: '复制 Markdown',
                              glyph: SettingsGlyph.copy,
                            ),
                            const DesktopPaperMenuItem(
                              value: 'history',
                              label: '历史版本',
                              glyph: SettingsGlyph.history,
                            ),
                            const DesktopPaperMenuDivider<String>(),
                            const DesktopPaperMenuItem(
                              value: 'delete',
                              label: '删除笔记',
                              glyph: SettingsGlyph.trash,
                              destructive: true,
                            ),
                          ],
                          onSelected: (value) async {
                            switch (value) {
                              case 'mode_live':
                                setState(() => _livePreviewEnabled = true);
                                _setViewMode(EditorViewMode.edit);
                              case 'mode_source':
                                setState(() => _livePreviewEnabled = false);
                                _setViewMode(EditorViewMode.edit);
                              case 'mode_split':
                                _setViewMode(EditorViewMode.split);
                              case 'mode_preview':
                                _setViewMode(EditorViewMode.preview);
                              case 'zen':
                                widget.onToggleZenMode?.call();
                              case 'zoom_in':
                                _setZoom(_zoom + EditorStatusBar.zoomStep);
                              case 'zoom_out':
                                _setZoom(_zoom - EditorStatusBar.zoomStep);
                              case 'zoom_reset':
                                _setZoom(1.0);
                              case 'add_tag':
                                await _addTag();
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
                                await flushSave();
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
                      ];
                      final row = Row(
                        mainAxisSize: MainAxisSize.min,
                        children: actionItems,
                      );
                      if (!DesktopTokens.isLiquidGlass(context)) {
                        return row;
                      }
                      return LiquidGlassRefractionPill(
                        borderRadius: DesktopLiquidGlassTokens.pillRadius,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 4),
                          child: row,
                        ),
                      );
                    },
                  ),
                ],
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildExternalConflictBanner(BuildContext context) {
    final warning = DesktopTokens.warning(context);
    return Container(
      key: const Key('editor-external-conflict-banner'),
      margin: const EdgeInsets.fromLTRB(22, 0, 22, 8),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: warning.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: warning.withValues(alpha: 0.35)),
      ),
      child: Row(
        children: [
          SettingsIcon(SettingsGlyph.warning, size: 15, color: warning),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              '远端同步已更新此笔记，已暂停自动保存以防覆盖。',
              style: DesktopText.meta(context).copyWith(
                color: warning,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
          TextButton(
            onPressed: _reloadCloudVersion,
            style: TextButton.styleFrom(
              foregroundColor: warning,
              padding: const EdgeInsets.symmetric(horizontal: 8),
              minimumSize: const Size(0, 28),
            ),
            child: const Text('载入云端版本'),
          ),
          const SizedBox(width: 4),
          TextButton(
            onPressed: _overwriteWithLocal,
            style: TextButton.styleFrom(
              foregroundColor: DesktopTokens.accent(context),
              padding: const EdgeInsets.symmetric(horizontal: 8),
              minimumSize: const Size(0, 28),
            ),
            child: const Text('保留本地并覆盖'),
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
          Expanded(
            child: Text(
              '纯阅读模式 · 点击待办可勾选状态，点击图片查看大图 · Ctrl+E 或 Ctrl+/ 切换视图',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: DesktopText.meta(context).copyWith(fontSize: 12),
            ),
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
    EditorViewMode mode, {
    double topPadding = 16,
  }) {
    final noteFontFamily = context.select<AppProvider?, String?>(
      (p) => p?.appConfig.noteBodyFontFamily,
    );
    return EditorSplitView(
      key: ValueKey<int>(_noteSession),
      controller: _controller,
      mode: mode,
      livePreviewEnabled: _livePreviewEnabled,
      zoom: _zoom,
      noteFontFamily: noteFontFamily,
      focusNode: _focusNode,
      fieldKey: const Key('desktop-editor-field'),
      topPadding: topPadding,
      inputFormatters: const <TextInputFormatter>[
        MarkdownPairCloserFormatter(),
      ],
      onPasteImage: _pasteImageFromClipboard,
      onImageTap: (path) => unawaited(_openImageLightbox(path)),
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
