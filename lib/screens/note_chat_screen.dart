import 'dart:async';
import 'dart:io';

import 'package:audioplayers/audioplayers.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:inkpaper/l10n/app_localizations_simple.dart';
import 'package:inkpaper/models/app_config_model.dart';
import 'package:inkpaper/models/note_model.dart';
import 'package:inkpaper/providers/app_provider.dart';
import 'package:inkpaper/screens/desktop/desktop_liquid_glass.dart';
import 'package:inkpaper/screens/desktop/desktop_paper.dart';
import 'package:inkpaper/screens/desktop/desktop_style.dart';
import 'package:inkpaper/services/notes_qa_service.dart';
import 'package:inkpaper/themes/app_theme.dart';
import 'package:inkpaper/utils/notes_context_builder.dart';
import 'package:inkpaper/utils/snackbar_utils.dart';
import 'package:inkpaper/widgets/deepseek_whale.dart';
import 'package:inkpaper/widgets/settings_date_range_dialog.dart';
import 'package:inkpaper/widgets/settings_icons.dart';
import 'package:inkpaper/widgets/settings_kit.dart';
import 'package:inkpaper/widgets/sidebar.dart';
import 'package:path_provider/path_provider.dart';
import 'package:provider/provider.dart';
import 'package:share_plus/share_plus.dart';

/// 「问笔记」：以全库笔记为资料跟 AI 对话。
class NoteChatScreen extends StatefulWidget {
  const NoteChatScreen({
    super.key,
    this.service,
    this.embedded = false,
    this.annualLetterMode = false,
    this.annualLetterYear,
    this.onExportAnnualLetterFile,
  });

  final NotesQaService? service;

  /// 桌面内嵌工作区模式：不挂载移动端抽屉与 AppBar，功能收进顶部轻量工具行。
  final bool embedded;

  /// 年终来信活动模式：默认锁定对应自然年，并用书信专属提示词与跨季度抽样。
  final bool annualLetterMode;

  /// 年终来信对应的年份；未显式传入时按当前日期自动推算（1 月归属上一年）。
  final int? annualLetterYear;

  /// 测试用导出回调：替换默认的系统分享 / 保存文件弹窗。
  final Future<bool> Function(String fileName, String content)?
      onExportAnnualLetterFile;

  @override
  State<NoteChatScreen> createState() => _NoteChatScreenState();
}

class _NoteChatScreenState extends State<NoteChatScreen> {
  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();
  final TextEditingController _inputController = TextEditingController();
  final ScrollController _scrollController = ScrollController();
  late final NotesQaService _service = widget.service ?? NotesQaService();
  final FocusNode _inputFocusNode = FocusNode();

  final List<_ChatMessage> _messages = <_ChatMessage>[];
  final List<QaTurn> _history = <QaTurn>[];

  bool _isSending = false;
  NotesContext? _lastContext;

  /// 年终来信「存为笔记」状态：按消息下标记录已保存与保存中，避免重复写入。
  final Set<int> _savedMessageIndices = <int>{};
  final Set<int> _savingMessageIndices = <int>{};

  int get _effectiveAnnualLetterYear =>
      widget.annualLetterYear ?? NotesQaService.resolveAnnualLetterYear();

  /// 笔记时间范围筛选。null = 全部笔记（默认不限制）；年终来信模式默认锁定对应自然年。
  late _NoteRange _range = widget.annualLetterMode
      ? _NoteRange.year(_effectiveAnnualLetterYear)
      : _NoteRange.all();

  /// 只发送带这些标签的笔记；空集 = 不限标签。
  Set<String> _selectedTags = <String>{};

  /// 一次最多发多少条、每条最多保留多少字；年终来信默认 500 条 / 每条 400 字。
  late int _maxNotes = widget.annualLetterMode
      ? NotesQaService.annualLetterDefaultMaxNotes
      : NotesContextBuilder.defaultMaxNotes;
  late int _perNoteLimit = widget.annualLetterMode
      ? NotesQaService.annualLetterDefaultPerNoteLimit
      : NotesContextBuilder.perNoteLimit;

  /// 是否排除从实验室「微信读书同步」导入的数据（年终来信模式默认开启）。
  late bool _excludeWeReadSync = widget.annualLetterMode;

  /// 小鲸鱼挂件：按压 Q 弹动画 + 音效播放器（惰性创建，首次点击鲸鱼时才建立原生音频通道）
  /// 按压音 Ya1(264ms) 与松开音 Ya2(144ms) 用两个独立播放器，模拟 DSH 的「先播 Ya1、
  /// 结束前 40ms 叠上 Ya2」的连贯手感，不会被互相打断。
  AudioPlayer? _pressPlayer;
  AudioPlayer? _releasePlayer;
  bool _whalePressed = false;

  /// 连点计数：连点两次后冒气泡
  int _whaleTapCount = 0;
  Timer? _whaleTapResetTimer;

  /// 是否显示鲸鱼气泡
  bool _showWhaleBubble = false;
  Timer? _whaleBubbleTimer;

  /// DeepSeek 品牌蓝，AI 气泡底色
  static const Color _whaleBlue = DeepSeekWhale.brandBlue;

  /// 全量笔记快照：第一次提问时读一次，之后复用，避免每次发送都查一遍数据库
  List<Note>? _allNotesSnapshot;
  List<Note>? _cachedScopedNotes;
  int _totalNoteCount = 0;

  void _invalidateScopedCache() {
    _cachedScopedNotes = null;
  }

  /// 缓存筛选后的笔记列表，避免键盘弹出动画/build 期反复遍历全量笔记并跑正则。
  List<Note>? _getScopedNotes() {
    final snapshot = _allNotesSnapshot;
    if (snapshot == null) {
      return null;
    }
    return _cachedScopedNotes ??= _filterByRange(snapshot);
  }

  static const List<String> _suggestions = <String>[
    '我这周主要在关注什么？',
    '关于运动，我的记录里有哪些进展？',
    '我最早关于运动的笔记是什么时候？',
  ];

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _preloadNotes();
    });
  }

  @override
  void dispose() {
    _inputController.dispose();
    _scrollController.dispose();
    _inputFocusNode.dispose();
    unawaited(_pressPlayer?.dispose());
    unawaited(_releasePlayer?.dispose());
    _whaleTapResetTimer?.cancel();
    _whaleBubbleTimer?.cancel();
    super.dispose();
  }

  /// 预取全量笔记：首页列表是分页的，直接用 provider.notes 只能拿到几十条
  Future<void> _preloadNotes() async {
    if (!mounted) {
      return;
    }
    final provider = Provider.of<AppProvider>(context, listen: false);
    final notes = await provider.loadAllNotesSnapshot();
    if (!mounted) {
      return;
    }
    setState(() {
      _allNotesSnapshot = notes;
      _totalNoteCount = notes.length;
      _invalidateScopedCache();
    });
  }

  void _openDrawer() => _scaffoldKey.currentState?.openDrawer();

  /// AppBar 上范围按钮的文字：把时间/标签/条数概括进去。
  String get _rangeButtonLabel {
    final parts = <String>[];
    if (_range.isActive) {
      parts.add(_range.isCustom ? _range.shortLabel : _range.label);
    }
    if (_selectedTags.isNotEmpty) {
      parts.add(
        _selectedTags.length <= 2
            ? _selectedTags.join('、')
            : '${_selectedTags.length}个标签',
      );
    }
    if (parts.isEmpty) {
      return '全部时间';
    }
    return parts.join(' · ');
  }

  /// 按当前范围筛选笔记（按 displayTime 判断，缺失时回退 createdAt）。
  /// 时间范围 ∩ 标签 同时生效：标签空集表示不限标签；年终来信默认排除微信读书同步笔记。
  List<Note> _filterByRange(List<Note> notes) {
    final range = _range;
    final tags = _selectedTags;
    final excludeWeRead = _excludeWeReadSync;
    if (!range.isActive && tags.isEmpty && !excludeWeRead) {
      return notes;
    }
    return notes.where((n) {
      if (excludeWeRead && NotesQaService.isWeReadSyncedNote(n)) {
        return false;
      }
      if (range.isActive) {
        final t = n.displayTime;
        if (t.isBefore(range.start) || t.isAfter(range.end)) {
          return false;
        }
      }
      if (tags.isNotEmpty) {
        final noteTags = <String>{
          ...n.tags,
          ...Note.extractTagsFromContent(n.content),
        };
        final hit = noteTags.any((tag) {
          final plain = tag.startsWith('#') ? tag.substring(1) : tag;
          return tags.contains(plain);
        });
        if (!hit) {
          return false;
        }
      }
      return true;
    }).toList(growable: false);
  }

  /// 聚合全部笔记的标签（含正文 #tag），带出现次数，按次数倒序。
  List<MapEntry<String, int>> _collectTags(List<Note> notes) {
    final counts = <String, int>{};
    for (final n in notes) {
      final tags = <String>{
        ...n.tags,
        ...Note.extractTagsFromContent(n.content),
      };
      for (final tag in tags) {
        final plain = tag.startsWith('#') ? tag.substring(1) : tag;
        if (plain.isEmpty) {
          continue;
        }
        counts[plain] = (counts[plain] ?? 0) + 1;
      }
    }
    final list = counts.entries.toList()
      ..sort(
        (a, b) => b.value != a.value
            ? b.value.compareTo(a.value)
            : a.key.compareTo(b.key),
      );
    return list;
  }

  /// 打开范围选择：时间范围 + 标签 + 条数
  Future<void> _pickRange() async {
    if (_isSending) {
      return;
    }
    final notes = _allNotesSnapshot ??
        await Provider.of<AppProvider>(context, listen: false)
            .loadAllNotesSnapshot();
    _allNotesSnapshot = notes;
    if (!mounted || _isSending) {
      return;
    }
    final availableTags = widget.annualLetterMode
        ? const <MapEntry<String, int>>[]
        : _collectTags(notes);
    final result = await showDialog<_RangeResult>(
      context: context,
      builder: (ctx) => _RangeDialog(
        currentRange: _range,
        currentTags: _selectedTags,
        currentMaxNotes: _maxNotes,
        currentPerNoteLimit: _perNoteLimit,
        currentExcludeWeReadSync: _excludeWeReadSync,
        availableTags: availableTags,
        annualLetterYear:
            widget.annualLetterMode ? _effectiveAnnualLetterYear : null,
      ),
    );
    if (result == null || !mounted || _isSending) {
      return;
    }
    final scopeChanged = _range.isActive != result.range.isActive ||
        _range.start != result.range.start ||
        _range.end != result.range.end ||
        !setEquals(_selectedTags, result.tags) ||
        _maxNotes != result.maxNotes ||
        _perNoteLimit != result.perNoteLimit ||
        _excludeWeReadSync != result.excludeWeReadSync;
    if (!scopeChanged) {
      return;
    }
    setState(() {
      _range = result.range;
      _selectedTags = result.tags;
      _maxNotes = result.maxNotes;
      _perNoteLimit = result.perNoteLimit;
      _excludeWeReadSync = result.excludeWeReadSync;
      _invalidateScopedCache();
      // Existing answers can quote notes outside the newly selected scope.
      _messages.clear();
      _history.clear();
      _savedMessageIndices.clear();
      _savingMessageIndices.clear();
      _lastContext = null;
    });
  }

  /// 小鲸鱼按压：按压音 Ya1 完整播放，结束前 40ms 叠上松开音 Ya2（同 DSH 手感）
  Future<void> _onWhaleTap() async {
    // 按压音 Ya1：从头播放且不打断
    final pressPlayer = _pressPlayer ??= AudioPlayer();
    try {
      await pressPlayer.stop();
      await pressPlayer.play(AssetSource('audio/duck_press.mp3'));
    } on Exception {
      // 音效失败不影响交互
    }
    if (!mounted) {
      return;
    }
    // 松手后立刻回弹（_whalePressed 复位），AnimatedContainer 用 easeOutBack 弹性回弹
    setState(() => _whalePressed = false);
    // 松开音 Ya2：Ya1 时长 264ms，结束前 40ms（约 224ms 处）叠进来
    await Future<void>.delayed(const Duration(milliseconds: 224));
    if (!mounted) {
      return;
    }
    final releasePlayer = _releasePlayer ??= AudioPlayer();
    try {
      await releasePlayer.stop();
      await releasePlayer.play(AssetSource('audio/duck_release.mp3'));
    } on Exception {
      // 音效失败不影响交互
    }

    // 连点计数：两次之内连点 → 冒气泡
    _whaleTapCount += 1;
    _whaleTapResetTimer?.cancel();
    if (_whaleTapCount >= 2) {
      _whaleTapCount = 0;
      _showWhaleBubbleForAWhile();
    } else {
      // 800ms 内没再点就重置计数
      _whaleTapResetTimer = Timer(const Duration(milliseconds: 800), () {
        _whaleTapCount = 0;
      });
    }
  }

  /// 弹出鲸鱼气泡，停留几秒后自动收起
  void _showWhaleBubbleForAWhile() {
    if (!mounted) {
      return;
    }
    setState(() => _showWhaleBubble = true);
    _whaleBubbleTimer?.cancel();
    _whaleBubbleTimer = Timer(const Duration(seconds: 4), () {
      if (mounted) {
        setState(() => _showWhaleBubble = false);
      }
    });
  }

  String _contextLabel(NotesContext context) {
    final base = context.truncated
        ? '已读入 ${context.noteCount} / ${context.totalCandidates} 条'
        : '已读入 ${context.noteCount} 条笔记';
    if (!context.hasRetrieval) {
      return base;
    }
    return '$base · 相关 ${context.relevantCount} 条';
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_scrollController.hasClients) {
        return;
      }
      _scrollController.animateTo(
        _scrollController.position.maxScrollExtent,
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOut,
      );
    });
  }

  Future<void> _send([String? preset]) async {
    final question = (preset ?? _inputController.text).trim();
    if (question.isEmpty || _isSending) {
      return;
    }

    final provider = Provider.of<AppProvider>(context, listen: false);
    setState(() {
      _isSending = true;
      _messages.add(_ChatMessage.user(question));
      _messages.add(_ChatMessage.pending());
      _inputController.clear();
    });
    _scrollToBottom();

    final notes = _allNotesSnapshot ?? await provider.loadAllNotesSnapshot();
    if (!mounted) {
      return;
    }
    if (_allNotesSnapshot != notes) {
      _allNotesSnapshot = notes;
      _invalidateScopedCache();
    }

    // 按选定的时间范围 + 标签筛选后再交给服务
    final scopedNotes = _getScopedNotes() ?? _filterByRange(notes);

    final isFullYear = _range.presetYear == _effectiveAnnualLetterYear;
    final result = widget.annualLetterMode
        ? await _service.writeAnnualLetter(
            config: provider.appConfig,
            notes: scopedNotes,
            history: List<QaTurn>.from(_history),
            question: question,
            year: _effectiveAnnualLetterYear,
            scopeLabel: _range.label,
            isFullYear: isFullYear,
            excludeWeReadSync: _excludeWeReadSync,
            maxNotes: _maxNotes,
            perNoteLimit: _perNoteLimit,
          )
        : await _service.ask(
            config: provider.appConfig,
            notes: scopedNotes,
            history: List<QaTurn>.from(_history),
            question: question,
            maxNotes: _maxNotes,
            perNoteLimit: _perNoteLimit,
          );

    if (!mounted) {
      return;
    }
    setState(() {
      _messages.removeLast(); // 去掉 pending
      _lastContext = result.context;
      if (result.isError) {
        _messages.add(_ChatMessage.error(result.error!));
      } else {
        _messages.add(_ChatMessage.ai(result.answer));
        _history.add(QaTurn(question: question, answer: result.answer));
      }
      _isSending = false;
    });
    _scrollToBottom();
  }

  Future<void> _copy(String text) async {
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) {
      return;
    }
    SnackBarUtils.showSuccess(
      context,
      AppLocalizationsSimple.of(context)?.reviewCopiedShort ?? '已复制',
    );
  }

  /// 将年终来信一键存为一条新笔记，自动附带 `#2026年终来信` 标签。
  Future<void> _saveLetterAsNote(int index, String text) async {
    if (_savedMessageIndices.contains(index) ||
        _savingMessageIndices.contains(index)) {
      return;
    }
    final l10n = AppLocalizationsSimple.of(context);
    final tag = '#$_effectiveAnnualLetterYear年终来信';
    final trimmed = text.trim();
    final content = trimmed.contains(tag) ? trimmed : '$trimmed\n\n$tag';
    setState(() => _savingMessageIndices.add(index));
    try {
      final provider = Provider.of<AppProvider>(context, listen: false);
      final created = await provider.createNote(content);
      if (!mounted) {
        return;
      }
      setState(() {
        _savingMessageIndices.remove(index);
        _savedMessageIndices.add(index);
        if (_allNotesSnapshot != null) {
          _allNotesSnapshot = <Note>[created, ..._allNotesSnapshot!];
          _totalNoteCount = _allNotesSnapshot!.length;
          _invalidateScopedCache();
        }
      });
      SnackBarUtils.showSuccess(
        context,
        l10n?.annualLetterSaveSuccess(_effectiveAnnualLetterYear) ??
            '已存为笔记，并打上 $tag',
      );
    } on Object {
      if (!mounted) {
        return;
      }
      setState(() => _savingMessageIndices.remove(index));
      SnackBarUtils.showError(
        context,
        l10n?.annualLetterSaveFailed ?? '保存笔记失败，请稍后重试',
      );
    }
  }

  /// 未配置 API Key（或想用外部 AI）时，将完整写信提示词 + 跨季度抽样笔记导出为 `.txt` 文件。
  Future<void> _exportAnnualLetterForExternalAi() async {
    final l10n = AppLocalizationsSimple.of(context);
    final provider = Provider.of<AppProvider>(context, listen: false);
    final notes = _allNotesSnapshot ?? await provider.loadAllNotesSnapshot();
    if (!mounted) {
      return;
    }
    if (_allNotesSnapshot != notes) {
      _allNotesSnapshot = notes;
      _invalidateScopedCache();
    }
    if (!mounted) {
      return;
    }
    final scopedNotes = _getScopedNotes() ?? _filterByRange(notes);
    final notesContext = NotesQaService.buildAnnualLetterContext(
      scopedNotes,
      maxNotes: _maxNotes,
      perNoteLimit: _perNoteLimit,
      excludeWeReadSync: _excludeWeReadSync,
    );
    if (notesContext.noteCount == 0) {
      SnackBarUtils.showWarning(
        context,
        l10n?.annualLetterCopyEmptyWarning ?? '当前范围内还没有可用的文字笔记，可先在右上角切换时间范围。',
      );
      return;
    }
    final prompt = NotesQaService.buildExternalAnnualLetterPrompt(
      notesContext,
      year: _effectiveAnnualLetterYear,
      scopeLabel: _range.label,
      isFullYear: _range.presetYear == _effectiveAnnualLetterYear,
    );
    final fileName = 'InkPaper-$_effectiveAnnualLetterYear年终来信.txt';
    var exported = false;
    try {
      final exporter = widget.onExportAnnualLetterFile;
      if (exporter != null) {
        exported = await exporter(fileName, prompt);
      } else if (Platform.isAndroid || Platform.isIOS) {
        final tempDir = await getTemporaryDirectory();
        final file = File('${tempDir.path}/$fileName');
        await file.writeAsString(prompt);
        await Share.shareXFiles(
          [XFile(file.path, mimeType: 'text/plain')],
          subject: '$_effectiveAnnualLetterYear 年终来信 · 提示词与笔记',
        );
        exported = true;
      } else {
        final savePath = await FilePicker.platform.saveFile(
          dialogTitle: '导出提示词与笔记',
          fileName: fileName,
          type: FileType.custom,
          allowedExtensions: const <String>['txt'],
        );
        if (savePath != null && savePath.isNotEmpty) {
          await File(savePath).writeAsString(prompt);
          exported = true;
        }
      }
    } on Object {
      if (!mounted) {
        return;
      }
      SnackBarUtils.showError(
        context,
        l10n?.annualLetterExportFailed ?? '导出文件失败，请稍后重试',
      );
      return;
    }
    if (!exported || !mounted) {
      return;
    }
    SnackBarUtils.showSuccess(
      context,
      l10n?.annualLetterExportSuccess(notesContext.noteCount) ??
          '已导出提示词与 ${notesContext.noteCount} 条笔记，可发给常用 AI',
    );
  }

  @override
  Widget build(BuildContext context) {
    final isDarkMode = Theme.of(context).brightness == Brightness.dark;
    final backgroundColor = widget.embedded
        ? (DesktopTokens.isLiquidGlass(context)
            ? Colors.transparent
            : DesktopTokens.paperSurface(context))
        : (isDarkMode
            ? AppTheme.darkBackgroundColor
            : AppTheme.backgroundColor);
    final textColor = widget.embedded
        ? DesktopTokens.inkPrimary(context)
        : (isDarkMode ? AppTheme.darkTextPrimaryColor : Colors.black87);
    final iconColor = widget.embedded
        ? DesktopTokens.accent(context)
        : (isDarkMode ? AppTheme.primaryLightColor : AppTheme.primaryColor);

    return Scaffold(
      key: _scaffoldKey,
      backgroundColor: backgroundColor,
      resizeToAvoidBottomInset: true,
      drawer: widget.embedded ? null : const Sidebar(),
      // 使用 MediaQuery.sizeOf 避免键盘 viewInsets 动画每帧重建整个页面导致卡顿。
      drawerEdgeDragWidth:
          widget.embedded ? null : MediaQuery.sizeOf(context).width * 0.2,
      appBar: widget.embedded
          ? null
          : AppBar(
              backgroundColor: backgroundColor,
              elevation: 0,
              scrolledUnderElevation: 0,
              surfaceTintColor: Colors.transparent,
              automaticallyImplyLeading: false,
              leading: AppBarNavButton.menu(context, onPressed: _openDrawer),
              centerTitle: true,
              title: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    widget.annualLetterMode
                        ? (AppLocalizationsSimple.of(context)
                                ?.annualLetterTitle(
                              _effectiveAnnualLetterYear,
                            ) ??
                            '$_effectiveAnnualLetterYear 的一封信')
                        : (AppLocalizationsSimple.of(context)?.askNotes ??
                            '问笔记'),
                    style: TextStyle(
                      color: textColor,
                      fontWeight: FontWeight.w600,
                      fontSize: 18,
                    ),
                  ),
                  if (_lastContext != null)
                    Text(
                      // 有截断时把"装了多少 / 总共多少"说清楚，别让人以为全读了；
                      // 检索命中时再补一句"其中多少条和这次问题相关"
                      _contextLabel(_lastContext!),
                      style: TextStyle(
                        fontSize: 11,
                        color: isDarkMode ? Colors.grey[500] : Colors.grey[600],
                      ),
                    ),
                ],
              ),
              actions: [
                // 笔记范围选择入口
                TextButton.icon(
                  onPressed: _isSending ? null : _pickRange,
                  icon: Icon(
                    Icons.date_range_outlined,
                    size: 18,
                    color: iconColor,
                  ),
                  label: Text(
                    _rangeButtonLabel,
                    style: TextStyle(
                      fontSize: 13,
                      color: iconColor,
                      fontWeight: (_range.isActive || _selectedTags.isNotEmpty)
                          ? FontWeight.w600
                          : FontWeight.w400,
                    ),
                  ),
                ),
                if (_messages.isNotEmpty)
                  IconButton(
                    tooltip: '清空对话',
                    icon: Icon(
                      Icons.delete_outline_rounded,
                      color: iconColor,
                      size: 22,
                    ),
                    onPressed: _isSending ? null : _clearChat,
                  ),
                const SizedBox(width: 4),
              ],
            ),
      body: Column(
        children: [
          if (widget.embedded) _buildEmbeddedToolbar(),
          Expanded(
            child: Stack(
              fit: StackFit.expand,
              clipBehavior: Clip.none,
              children: [
                if (_messages.isEmpty)
                  _buildEmptyState(isDarkMode)
                else
                  ListView.builder(
                    controller: _scrollController,
                    // 角色浮在列表上，消息仍可滑到它身下。
                    padding: widget.embedded
                        ? const EdgeInsets.fromLTRB(32, 20, 32, 20)
                        : const EdgeInsets.fromLTRB(16, 12, 16, 12),
                    itemCount: _messages.length,
                    itemBuilder: (context, index) {
                      final bubble = _buildBubble(
                        _messages[index],
                        index,
                        isDarkMode,
                      );
                      if (!widget.embedded) {
                        return bubble;
                      }
                      return Center(
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 780),
                          child: bubble,
                        ),
                      );
                    },
                  ),
                // 消息区下边就是输入面板上边，自动跟随安全区、键盘和输入高度。
                // 年终来信模式隐藏右下角悬浮鲸鱼娘，避免遮挡阅读或破坏书信氛围。
                if (!widget.annualLetterMode &&
                    context.select<AppProvider, bool>(
                      (p) =>
                          p.appConfig.aiApiPreset ==
                          AppConfig.AI_PRESET_DEEPSEEK,
                    ))
                  _buildWhaleOverlay(isDarkMode),
              ],
            ),
          ),
          _buildInputBar(isDarkMode),
        ],
      ),
    );
  }

  void _clearChat() {
    setState(() {
      _messages.clear();
      _history.clear();
      _savedMessageIndices.clear();
      _savingMessageIndices.clear();
      _lastContext = null;
    });
  }

  /// 内嵌模式下的单行纸本工具行：上下文范围标签、范围筛选与清空对话。
  Widget _buildEmbeddedToolbar() {
    final accent = DesktopTokens.accent(context);
    final isGlass = DesktopTokens.isLiquidGlass(context);
    final hasActiveRange = _range.isActive || _selectedTags.isNotEmpty;
    final rangeButton = InkWell(
      borderRadius: BorderRadius.circular(isGlass ? 999 : 6),
      hoverColor: DesktopTokens.hover(context),
      onTap: _isSending ? null : _pickRange,
      child: SizedBox(
        height: 30,
        child: Padding(
          padding: EdgeInsets.symmetric(horizontal: isGlass ? 10 : 8),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              SettingsIcon(
                SettingsGlyph.filter,
                size: 15,
                color: accent,
              ),
              const SizedBox(width: 4),
              Text(
                _rangeButtonLabel,
                style: TextStyle(
                  fontSize: 12.5,
                  color: accent,
                  fontWeight:
                      hasActiveRange ? FontWeight.w600 : FontWeight.w400,
                ),
              ),
            ],
          ),
        ),
      ),
    );
    final clearButton = _messages.isEmpty
        ? null
        : DesktopPaperIconButton(
            tooltip: '清空对话',
            glyph: SettingsGlyph.trash,
            size: 30,
            iconSize: 16,
            color: accent,
            onTap: _isSending ? null : _clearChat,
          );
    return Container(
      height: 44,
      padding: const EdgeInsets.symmetric(horizontal: 16),
      decoration: BoxDecoration(
        color:
            isGlass ? Colors.transparent : DesktopTokens.paperSurface(context),
        border: Border(
          bottom: BorderSide(color: DesktopTokens.hairline(context)),
        ),
      ),
      child: Row(
        children: [
          Expanded(
            child: _lastContext == null
                ? const SizedBox.shrink()
                : Text(
                    _contextLabel(_lastContext!),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: DesktopText.meta(context).copyWith(
                      fontSize: 11.5,
                      color: DesktopTokens.inkTertiary(context),
                    ),
                  ),
          ),
          const SizedBox(width: 8),
          if (isGlass)
            LiquidGlassRefractionPill(
              borderRadius: 999,
              enableStretch: false,
              child: rangeButton,
            )
          else
            rangeButton,
          if (clearButton != null) ...[
            const SizedBox(width: 6),
            if (isGlass)
              LiquidGlassRefractionPill(
                borderRadius: 999,
                enableStretch: false,
                child: clearButton,
              )
            else
              clearButton,
          ],
        ],
      ),
    );
  }

  Widget _buildEmptyState(bool isDarkMode) {
    if (widget.annualLetterMode) {
      return _buildAnnualLetterEmptyState(isDarkMode);
    }
    final textColor = widget.embedded
        ? DesktopTokens.inkPrimary(context)
        : (isDarkMode ? AppTheme.darkTextPrimaryColor : Colors.black87);
    final secondaryColor = widget.embedded
        ? DesktopTokens.inkSecondary(context)
        : (isDarkMode ? Colors.grey[400] : Colors.grey[600]);
    final accent = widget.embedded
        ? DesktopTokens.accent(context)
        : (isDarkMode ? AppTheme.primaryLightColor : AppTheme.primaryColor);
    final scopeLabel = _range.isActive ? '本机 ${_range.label} 的' : '本机';
    final scopedCount = _getScopedNotes()?.length;
    final effectiveTotal = scopedCount ??
        (_range.isActive
            ? null
            : (_totalNoteCount > 0 ? _totalNoteCount : null));
    final String noteCountText;
    if (effectiveTotal == null) {
      noteCountText =
          _range.isActive ? '本机 ${_range.label} 的笔记（不含图片）' : '本机全部笔记（不含图片）';
    } else if (effectiveTotal > _maxNotes) {
      noteCountText =
          '$scopeLabel $_maxNotes 条笔记（共 $effectiveTotal 条，上限 $_maxNotes 条，不含图片）';
    } else if (effectiveTotal > 0) {
      noteCountText = '$scopeLabel $effectiveTotal 条笔记（不含图片）';
    } else {
      noteCountText =
          _range.isActive ? '本机 ${_range.label} 的 0 条笔记（不含图片）' : '本机全部笔记（不含图片）';
    }

    final children = <Widget>[
      // 与首页右上角「问笔记」入口同一枚官方 DeepSeek logo 资产
      Image.asset(
        'assets/images/deepseek_logo.png',
        width: 56,
        height: 56,
        fit: BoxFit.contain,
      ),
      const SizedBox(height: 18),
      Text(
        '就你的笔记问点什么',
        textAlign: TextAlign.center,
        style: TextStyle(
          fontSize: 18,
          fontWeight: FontWeight.w600,
          color: textColor,
        ),
      ),
      const SizedBox(height: 8),
      Text(
        '会把$noteCountText作为资料交给 AI，'
        '回答只依据这些内容。',
        textAlign: TextAlign.center,
        style: TextStyle(fontSize: 13, color: secondaryColor, height: 1.5),
      ),
      const SizedBox(height: 24),
      Text(
        '试试这些',
        style: TextStyle(
          fontSize: 12,
          color: widget.embedded
              ? DesktopTokens.inkTertiary(context)
              : secondaryColor,
        ),
      ),
      const SizedBox(height: 10),
      for (final suggestion in _suggestions)
        Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: widget.embedded
              ? Material(
                  color: DesktopTokens.contentCardSurface(context),
                  borderRadius: BorderRadius.circular(
                    DesktopTokens.isLiquidGlass(context) ? 14 : 10,
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: InkWell(
                    onTap: () => _send(suggestion),
                    hoverColor: DesktopTokens.hover(context),
                    borderRadius: BorderRadius.circular(
                      DesktopTokens.isLiquidGlass(context) ? 14 : 10,
                    ),
                    child: Container(
                      width: double.infinity,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 12,
                      ),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(
                          DesktopTokens.isLiquidGlass(context) ? 14 : 10,
                        ),
                        border: Border.all(
                          color: DesktopTokens.contentCardBorder(context),
                        ),
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              suggestion,
                              style: TextStyle(fontSize: 14, color: textColor),
                            ),
                          ),
                          SettingsIcon(
                            SettingsGlyph.chevronRight,
                            size: 16,
                            color: accent,
                          ),
                        ],
                      ),
                    ),
                  ),
                )
              : GestureDetector(
                  onTap: () => _send(suggestion),
                  behavior: HitTestBehavior.opaque,
                  child: Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 12,
                    ),
                    decoration: BoxDecoration(
                      color: isDarkMode ? AppTheme.darkCardColor : Colors.white,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: isDarkMode
                            ? Colors.white.withValues(alpha: 0.06)
                            : Colors.black.withValues(alpha: 0.05),
                      ),
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            suggestion,
                            style: TextStyle(fontSize: 14, color: textColor),
                          ),
                        ),
                        Icon(Icons.north_east_rounded, size: 16, color: accent),
                      ],
                    ),
                  ),
                ),
        ),
    ];

    if (widget.embedded) {
      return SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(32, 48, 32, 24),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 680),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: children,
            ),
          ),
        ),
      );
    }

    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 40, 20, 20),
      children: children,
    );
  }

  Widget _buildAnnualLetterEmptyState(bool isDarkMode) {
    final l10n = AppLocalizationsSimple.of(context);
    final textColor = widget.embedded
        ? DesktopTokens.inkPrimary(context)
        : (isDarkMode ? AppTheme.darkTextPrimaryColor : Colors.black87);
    final secondaryColor = widget.embedded
        ? DesktopTokens.inkSecondary(context)
        : (isDarkMode ? Colors.grey[400] : Colors.grey[600]);
    final cardColor = widget.embedded
        ? DesktopTokens.contentCardSurface(context)
        : (isDarkMode ? AppTheme.darkCardColor : Colors.white);
    final giftAccent =
        isDarkMode ? const Color(0xFFFF7B66) : const Color(0xFFE0533C);
    final canUseAi = context.select<AppProvider, bool>(
      (p) =>
          p.appConfig.aiEnabled &&
          (p.appConfig.aiApiUrl?.trim().isNotEmpty ?? false) &&
          (p.appConfig.aiApiKey?.trim().isNotEmpty ?? false),
    );
    final scopedCount = _getScopedNotes()?.length;
    final isScopedEmpty = scopedCount != null && scopedCount == 0;
    final hasAnyNotes = _allNotesSnapshot?.isNotEmpty ?? true;
    final year = _effectiveAnnualLetterYear;
    final subtitle = scopedCount == null
        ? (l10n?.annualLetterSubtitleLoading(
              _range.label,
              year,
            ) ??
            '准备重读你 ${_range.label} 的笔记（不含图片），为你写一封真正属于 $year 年的信。')
        : (scopedCount > _maxNotes
            ? (l10n?.annualLetterSubtitleReadyCapped(
                  _range.label,
                  _maxNotes,
                  scopedCount,
                  year,
                ) ??
                '已准备好本机 ${_range.label} 的 $_maxNotes 条笔记（共 $scopedCount 条，上限 $_maxNotes 条，不含图片），跨时段回顾后，为你写一封真正属于 $year 年的信。')
            : (scopedCount > 0
                ? (l10n?.annualLetterSubtitleReady(
                      _range.label,
                      scopedCount,
                      year,
                    ) ??
                    '已准备好本机 ${_range.label} 的 $scopedCount 条笔记（不含图片），跨时段回顾后，为你写一封真正属于 $year 年的信。')
                : (hasAnyNotes && _range.isActive
                    ? (l10n?.annualLetterSubtitleEmpty(_range.label) ??
                        '本机 ${_range.label} 还没有笔记，可以先切换为「全部时间」再拆开这封信。')
                    : (l10n?.annualLetterSubtitleEmptyAll ??
                        '本机还没有可用笔记，先随手写下几条记录，再来拆开这封信吧。'))));
    final userPrompt = NotesQaService.buildAnnualLetterUserPrompt(
      year: year,
      scopeLabel: _range.label,
      isFullYear: _range.presetYear == year,
    );

    final children = <Widget>[
      Center(
        child: Container(
          width: 60,
          height: 60,
          decoration: BoxDecoration(
            color: giftAccent.withValues(alpha: isDarkMode ? 0.18 : 0.12),
            borderRadius: BorderRadius.circular(18),
          ),
          child: Icon(
            Icons.card_giftcard_rounded,
            size: 30,
            color: giftAccent,
          ),
        ),
      ),
      const SizedBox(height: 18),
      Text(
        l10n?.annualLetterHeadline ?? '这一年，你的笔记能告诉你什么？',
        textAlign: TextAlign.center,
        style: TextStyle(
          fontSize: 19,
          fontWeight: FontWeight.w600,
          color: textColor,
        ),
      ),
      const SizedBox(height: 8),
      Text(
        subtitle,
        textAlign: TextAlign.center,
        style: TextStyle(fontSize: 13, color: secondaryColor, height: 1.55),
      ),
      const SizedBox(height: 20),
      Container(
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: cardColor,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: isDarkMode
                ? Colors.white.withValues(alpha: 0.08)
                : Colors.black.withValues(alpha: 0.06),
          ),
        ),
        child: Text(
          l10n?.annualLetterQuotePreview(_effectiveAnnualLetterYear) ??
              '「$_effectiveAnnualLetterYear年快要结束了，请给我写一封信吧。我们已经认识了很久，'
                  '这一年里，你也见过许多不同状态下的我……请不要局限于我们最近的聊天，'
                  '尽可能回顾这一年来你所认识的我。至于写什么、怎么写、写多长，都由你决定。」',
          style: TextStyle(
            fontSize: 13.5,
            height: 1.65,
            color: textColor.withValues(alpha: 0.86),
          ),
        ),
      ),
      const SizedBox(height: 20),
      if (isScopedEmpty && _range.isActive && hasAnyNotes) ...[
        FilledButton.icon(
          key: const ValueKey('annual_letter_switch_all_time'),
          style: FilledButton.styleFrom(
            backgroundColor: giftAccent,
            foregroundColor: Colors.white,
            padding: const EdgeInsets.symmetric(vertical: 14),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
            ),
          ),
          onPressed: () => setState(() {
            _range = _NoteRange.all();
            _invalidateScopedCache();
            _messages.clear();
            _history.clear();
            _savedMessageIndices.clear();
            _savingMessageIndices.clear();
            _lastContext = null;
          }),
          icon: const Icon(Icons.date_range_rounded, size: 18),
          label: Text(
            l10n?.annualLetterSwitchAllTime ?? '切换为「全部时间」',
            style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
          ),
        ),
      ] else if (canUseAi) ...[
        FilledButton.icon(
          key: const ValueKey('annual_letter_start'),
          style: FilledButton.styleFrom(
            backgroundColor: giftAccent,
            foregroundColor: Colors.white,
            padding: const EdgeInsets.symmetric(vertical: 14),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
            ),
          ),
          onPressed:
              (_isSending || isScopedEmpty) ? null : () => _send(userPrompt),
          icon: const Icon(Icons.mail_outline_rounded, size: 18),
          label: Text(
            l10n?.annualLetterOpenButton(_effectiveAnnualLetterYear) ??
                '拆开 $_effectiveAnnualLetterYear 年的一封信',
            style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
          ),
        ),
        const SizedBox(height: 10),
        OutlinedButton.icon(
          key: const ValueKey('annual_letter_export_external'),
          style: OutlinedButton.styleFrom(
            foregroundColor: textColor,
            padding: const EdgeInsets.symmetric(vertical: 12),
            side: BorderSide(
              color: isDarkMode
                  ? Colors.white.withValues(alpha: 0.14)
                  : Colors.black.withValues(alpha: 0.12),
            ),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
            ),
          ),
          onPressed: isScopedEmpty ? null : _exportAnnualLetterForExternalAi,
          icon: const Icon(Icons.file_upload_outlined, size: 16),
          label: Text(
            l10n?.annualLetterExportExternal ?? '导出提示词 + 笔记文件，发给外部 AI',
          ),
        ),
      ] else ...[
        FilledButton.icon(
          key: const ValueKey('annual_letter_export_external'),
          style: FilledButton.styleFrom(
            backgroundColor: giftAccent,
            foregroundColor: Colors.white,
            padding: const EdgeInsets.symmetric(vertical: 14),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
            ),
          ),
          onPressed: isScopedEmpty ? null : _exportAnnualLetterForExternalAi,
          icon: const Icon(Icons.ios_share_rounded, size: 18),
          label: Text(
            l10n?.annualLetterExportExternalPrimary ?? '导出提示词 + 笔记文件，发给常用 AI',
            style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
          ),
        ),
        const SizedBox(height: 10),
        OutlinedButton.icon(
          key: const ValueKey('annual_letter_open_ai_settings'),
          style: OutlinedButton.styleFrom(
            foregroundColor: textColor,
            padding: const EdgeInsets.symmetric(vertical: 12),
            side: BorderSide(
              color: isDarkMode
                  ? Colors.white.withValues(alpha: 0.14)
                  : Colors.black.withValues(alpha: 0.12),
            ),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
            ),
          ),
          onPressed: () => context.pushNamed('aiSettings'),
          icon: const Icon(Icons.tune_rounded, size: 16),
          label:
              Text(l10n?.annualLetterOpenAiSettings ?? '或配置内置 AI 直接在 App 内生成'),
        ),
      ],
    ];

    if (widget.embedded) {
      return SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(32, 48, 32, 24),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 680),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: children,
            ),
          ),
        ),
      );
    }

    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 32, 20, 24),
      children: children,
    );
  }

  Widget _buildBubble(_ChatMessage message, int index, bool isDarkMode) {
    final accent = widget.embedded
        ? DesktopTokens.accent(context)
        : (isDarkMode ? AppTheme.primaryLightColor : AppTheme.primaryColor);
    final cardColor = widget.embedded
        ? DesktopTokens.contentCardSurface(context)
        : (isDarkMode ? AppTheme.darkCardColor : Colors.white);

    if (message.isUser) {
      return Align(
        alignment: Alignment.centerRight,
        child: Container(
          margin: const EdgeInsets.only(bottom: 14, left: 48),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: BoxDecoration(
            color: accent,
            borderRadius: const BorderRadius.only(
              topLeft: Radius.circular(14),
              topRight: Radius.circular(14),
              bottomLeft: Radius.circular(14),
              bottomRight: Radius.circular(4),
            ),
          ),
          child: Text(
            message.text,
            style: const TextStyle(
              fontSize: 14,
              height: 1.5,
              color: Colors.white,
            ),
          ),
        ),
      );
    }

    if (message.isPending) {
      return Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _buildWhaleAvatar(),
          const SizedBox(width: 8),
          Flexible(
            child: Container(
              margin: const EdgeInsets.only(bottom: 14, right: 32),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              decoration: const BoxDecoration(
                color: _whaleBlue,
                borderRadius: BorderRadius.only(
                  topLeft: Radius.circular(6),
                  topRight: Radius.circular(16),
                  bottomLeft: Radius.circular(16),
                  bottomRight: Radius.circular(16),
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(
                      strokeWidth: 1.8,
                      color: Colors.white,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Text(
                    widget.annualLetterMode && _history.isEmpty
                        ? (AppLocalizationsSimple.of(context)
                                ?.annualLetterWriting(
                              _effectiveAnnualLetterYear,
                            ) ??
                            '正在重读你 $_effectiveAnnualLetterYear 年的笔记，为你写信…')
                        : '正在翻你的笔记…',
                    style: TextStyle(
                      fontSize: 13,
                      color: Colors.white.withValues(alpha: 0.85),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      );
    }

    final isError = message.isError;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _buildWhaleAvatar(dimmed: isError),
        const SizedBox(width: 8),
        Flexible(
          child: Container(
            margin: const EdgeInsets.only(bottom: 14, right: 32),
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 8),
            decoration: BoxDecoration(
              // 正常回答用 DeepSeek 的深蓝，错误仍留在浅色卡片里保证可读
              color: isError ? cardColor : _whaleBlue,
              borderRadius: const BorderRadius.only(
                topLeft: Radius.circular(6),
                topRight: Radius.circular(16),
                bottomLeft: Radius.circular(16),
                bottomRight: Radius.circular(16),
              ),
              border: isError
                  ? Border.all(
                      color: SettingsPalette.danger(context)
                          .withValues(alpha: 0.4),
                    )
                  : null,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  message.text,
                  style: TextStyle(
                    fontSize: 14,
                    height: 1.65,
                    color: isError
                        ? SettingsPalette.danger(context)
                        : Colors.white,
                  ),
                ),
                if (!isError)
                  Align(
                    alignment: Alignment.centerRight,
                    child: Wrap(
                      spacing: 4,
                      children: [
                        if (widget.annualLetterMode)
                          TextButton.icon(
                            key: ValueKey('annual_letter_save_note_$index'),
                            style: TextButton.styleFrom(
                              padding:
                                  const EdgeInsets.symmetric(horizontal: 6),
                              minimumSize: const Size(0, 32),
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                            ),
                            onPressed: _savedMessageIndices.contains(index) ||
                                    _savingMessageIndices.contains(index)
                                ? null
                                : () => _saveLetterAsNote(index, message.text),
                            icon: Icon(
                              _savedMessageIndices.contains(index)
                                  ? Icons.check_rounded
                                  : Icons.bookmark_add_outlined,
                              size: 14,
                              color: Colors.white.withValues(alpha: 0.8),
                            ),
                            label: Text(
                              _savedMessageIndices.contains(index)
                                  ? (AppLocalizationsSimple.of(context)
                                          ?.annualLetterSavedAsNote ??
                                      '已存为笔记')
                                  : (AppLocalizationsSimple.of(context)
                                          ?.annualLetterSaveAsNote ??
                                      '存为笔记'),
                              style: TextStyle(
                                fontSize: 12,
                                color: Colors.white.withValues(alpha: 0.8),
                              ),
                            ),
                          ),
                        TextButton.icon(
                          style: TextButton.styleFrom(
                            padding: const EdgeInsets.symmetric(horizontal: 6),
                            minimumSize: const Size(0, 32),
                            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                          ),
                          onPressed: () => _copy(message.text),
                          icon: widget.embedded
                              ? SettingsIcon(
                                  SettingsGlyph.copy,
                                  size: 14,
                                  color: Colors.white.withValues(alpha: 0.75),
                                )
                              : Icon(
                                  Icons.copy_rounded,
                                  size: 14,
                                  color: Colors.white.withValues(alpha: 0.75),
                                ),
                          label: Text(
                            '复制',
                            style: TextStyle(
                              fontSize: 12,
                              color: Colors.white.withValues(alpha: 0.75),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  /// AI 侧的头像：与首页右上角、空态一致的新版鲸鱼图标
  Widget _buildWhaleAvatar({bool dimmed = false}) {
    final icon = Image.asset(
      'assets/images/deepseek_logo.png',
      width: 26,
      height: 26,
      fit: BoxFit.contain,
      excludeFromSemantics: true,
    );
    return SizedBox(
      width: 34,
      height: 34,
      child: Center(
        child: dimmed ? Opacity(opacity: 0.45, child: icon) : icon,
      ),
    );
  }

  Widget _buildInputBar(bool isDarkMode) {
    final isGlass = widget.embedded && DesktopTokens.isLiquidGlass(context);
    final cardColor = widget.embedded
        ? DesktopTokens.contentCardSurface(context)
        : (isDarkMode ? AppTheme.darkCardColor : Colors.white);
    final textColor = widget.embedded
        ? DesktopTokens.inkPrimary(context)
        : (isDarkMode ? AppTheme.darkTextPrimaryColor : Colors.black87);
    final accent = widget.embedded
        ? DesktopTokens.accent(context)
        : (isDarkMode ? AppTheme.primaryLightColor : AppTheme.primaryColor);
    final sendButton = GestureDetector(
      onTap: _isSending ? null : _send,
      child: Container(
        width: isGlass ? 34 : 40,
        height: isGlass ? 34 : 40,
        decoration: BoxDecoration(
          color: _isSending ? accent.withValues(alpha: 0.4) : accent,
          shape: BoxShape.circle,
        ),
        child: widget.embedded
            ? Center(
                child: SettingsIcon(
                  _isSending ? SettingsGlyph.clock : SettingsGlyph.arrowUp,
                  size: isGlass ? 16 : 18,
                  color: Colors.white,
                ),
              )
            : Icon(
                _isSending
                    ? Icons.hourglass_top_rounded
                    : Icons.arrow_upward_rounded,
                color: Colors.white,
                size: 20,
              ),
      ),
    );
    final textField = TextField(
      controller: _inputController,
      focusNode: _inputFocusNode,
      minLines: 1,
      maxLines: 4,
      textInputAction: TextInputAction.send,
      onSubmitted: (_) => _send(),
      style: TextStyle(fontSize: 14, color: textColor),
      decoration: InputDecoration(
        hintText: widget.annualLetterMode
            ? (AppLocalizationsSimple.of(context)?.annualLetterFollowUpHint ??
                '读完信后，想接着聊点什么…')
            : (AppLocalizationsSimple.of(context)?.askNotesHint ?? '问问你的笔记…'),
        hintStyle: TextStyle(
          fontSize: 14,
          color: widget.embedded
              ? DesktopTokens.inkTertiary(context)
              : Colors.grey[500],
        ),
        border: InputBorder.none,
        isDense: true,
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 16,
          vertical: 12,
        ),
      ),
    );

    if (isGlass) {
      return SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(32, 8, 32, 16),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 780),
              child: LiquidGlassSurface(
                borderRadius: 24,
                tintColor: isDarkMode
                    ? const Color(0xC81C1F28)
                    : const Color(0xD2FFFFFF),
                shadows: isDarkMode
                    ? DesktopDarkLiquidGlassTokens.floatingPillShadow
                    : DesktopLiquidGlassTokens.floatingPillShadow,
                enableCursorSpecular: false,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(4, 4, 6, 4),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Expanded(
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxHeight: 120),
                          child: textField,
                        ),
                      ),
                      const SizedBox(width: 6),
                      Padding(
                        padding: const EdgeInsets.only(bottom: 3),
                        child: sendButton,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    }

    final row = Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Expanded(
          child: Container(
            constraints: const BoxConstraints(maxHeight: 120),
            decoration: BoxDecoration(
              color: cardColor,
              borderRadius: BorderRadius.circular(widget.embedded ? 12 : 20),
              border: Border.all(
                color: widget.embedded
                    ? DesktopTokens.noteCardBorder(context)
                    : (isDarkMode
                        ? Colors.white.withValues(alpha: 0.08)
                        : Colors.black.withValues(alpha: 0.06)),
              ),
            ),
            child: textField,
          ),
        ),
        const SizedBox(width: 8),
        sendButton,
      ],
    );

    return SafeArea(
      top: false,
      child: Container(
        padding: widget.embedded
            ? const EdgeInsets.fromLTRB(32, 10, 32, 12)
            : const EdgeInsets.fromLTRB(12, 8, 12, 8),
        decoration: BoxDecoration(
          color: widget.embedded
              ? DesktopTokens.paperSurface(context)
              : (isDarkMode
                  ? AppTheme.darkBackgroundColor
                  : AppTheme.backgroundColor),
          border: Border(
            top: BorderSide(
              color: widget.embedded
                  ? DesktopTokens.hairline(context)
                  : (isDarkMode
                      ? Colors.white.withValues(alpha: 0.06)
                      : Colors.black.withValues(alpha: 0.05)),
            ),
          ),
        ),
        child: widget.embedded
            ? Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 780),
                  child: row,
                ),
              )
            : row,
      ),
    );
  }

  /// 悬浮小鲸鱼：贴在输入栏上方的右下角，不占对话行；整层半透明，
  /// 对话内容可以滑到它身下透出来。只有鲸鱼本体接收点击。
  Widget _buildWhaleOverlay(bool isDarkMode) {
    // 只在小鲸鱼/气泡自身的矩形区域接收点击，其余透明区域不拦截，
    // 列表可以一直滑到屏幕最底部（鲸鱼叠在上面，非鲸鱼区域照常透出内容）。
    return Positioned(
      right: 0,
      bottom: 0,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          // 气泡：连点两次后浮现在鲸鱼上方，右对齐
          Positioned(
            right: 8,
            bottom: 92,
            child: IgnorePointer(
              ignoring: !_showWhaleBubble,
              child: AnimatedOpacity(
                opacity: _showWhaleBubble ? 1 : 0,
                duration: const Duration(milliseconds: 180),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 10,
                  ),
                  constraints: const BoxConstraints(maxWidth: 240),
                  decoration: BoxDecoration(
                    color: (isDarkMode ? const Color(0xFF2A2F3A) : Colors.white)
                        .withValues(alpha: 0.92),
                    borderRadius: const BorderRadius.only(
                      topLeft: Radius.circular(16),
                      topRight: Radius.circular(16),
                      bottomLeft: Radius.circular(16),
                      bottomRight: Radius.circular(4),
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: 0.12),
                        blurRadius: 14,
                        offset: const Offset(0, 4),
                      ),
                    ],
                  ),
                  child: Text(
                    '求你不要再嘲笑这些回复了，这是我花好多 token 想的...',
                    style: TextStyle(
                      fontSize: 13,
                      height: 1.45,
                      color: isDarkMode
                          ? AppTheme.darkTextPrimaryColor
                          : Colors.black87,
                    ),
                  ),
                ),
              ),
            ),
          ),
          // 鲸鱼本体：半透明，贴右下角，底部对齐
          GestureDetector(
            behavior: HitTestBehavior.translucent,
            onTapDown: (_) {
              setState(() {
                _whalePressed = true;
              });
            },
            onTapUp: (_) => _onWhaleTap(),
            onTapCancel: () {
              setState(() {
                _whalePressed = false;
              });
            },
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 220),
              curve: Curves.easeOutBack,
              transformAlignment: Alignment.bottomCenter,
              transform: Matrix4.identity()
                ..scaleByDouble(
                  _whalePressed ? 1.05 : 1.0,
                  _whalePressed ? 0.88 : 1.0,
                  1.0,
                  1.0,
                ),
              child: Image.asset(
                'assets/images/inkpaper_whale.webp',
                width: 96,
                height: 96,
                fit: BoxFit.contain,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ChatMessage {
  _ChatMessage._({
    required this.text,
    required this.isUser,
    required this.isPending,
    required this.isError,
  });

  factory _ChatMessage.user(String text) => _ChatMessage._(
        text: text,
        isUser: true,
        isPending: false,
        isError: false,
      );

  factory _ChatMessage.ai(String text) => _ChatMessage._(
        text: text,
        isUser: false,
        isPending: false,
        isError: false,
      );

  factory _ChatMessage.error(String text) => _ChatMessage._(
        text: text,
        isUser: false,
        isPending: false,
        isError: true,
      );

  factory _ChatMessage.pending() => _ChatMessage._(
        text: '',
        isUser: false,
        isPending: true,
        isError: false,
      );

  final String text;
  final bool isUser;
  final bool isPending;
  final bool isError;
}

/// 笔记时间范围。start/end 为闭区间；all 表示不限制。
class _NoteRange {
  const _NoteRange({
    required this.label,
    required this.start,
    required this.end,
    required this.isActive,
    this.isCustom = false,
    this.presetDays,
    this.presetYear,
  });

  /// 不限制（全部笔记）
  factory _NoteRange.all() => _NoteRange(
        label: '全部时间',
        start: DateTime.fromMillisecondsSinceEpoch(0),
        end: DateTime(2100),
        isActive: false,
      );

  /// 某个完整自然年（用于年终来信）
  factory _NoteRange.year(int year) => _NoteRange(
        label: '$year 全年',
        start: DateTime(year),
        end: DateTime(year, 12, 31, 23, 59, 59, 999),
        isActive: true,
        presetYear: year,
      );

  /// 最近 N 天
  factory _NoteRange.lastDays(int days) {
    final now = DateTime.now();
    return _NoteRange(
      label: '近 $days 天',
      start: now.subtract(Duration(days: days)),
      end: now,
      isActive: true,
      presetDays: days,
    );
  }

  /// 自选时间
  factory _NoteRange.custom(DateTime start, DateTime end) {
    final s = DateTime(start.year, start.month, start.day);
    final e = DateTime(end.year, end.month, end.day, 23, 59, 59);
    String fmt(DateTime d) =>
        '${d.year}.${d.month.toString().padLeft(2, '0')}.${d.day.toString().padLeft(2, '0')}';
    return _NoteRange(
      label: '${fmt(s)} – ${fmt(e)}',
      start: s,
      end: e,
      isActive: true,
      isCustom: true,
    );
  }

  final String label;
  final DateTime start;
  final DateTime end;
  final bool isActive;
  final bool isCustom;
  final int? presetDays;
  final int? presetYear;

  /// 自选时间在 AppBar 这类窄位置上的紧凑写法。
  String get shortLabel {
    String fmt(DateTime d) =>
        '${d.year}.${d.month.toString().padLeft(2, '0')}.${d.day.toString().padLeft(2, '0')}';
    if (start.year == end.year) {
      final tail =
          '${end.month.toString().padLeft(2, '0')}.${end.day.toString().padLeft(2, '0')}';
      return '${fmt(start)} – $tail';
    }
    return '${fmt(start)} – ${fmt(end)}';
  }
}

/// 范围选择结果：时间范围 + 标签 + 条数/单条字数 + 微信读书排除开关。
class _RangeResult {
  const _RangeResult({
    required this.range,
    required this.tags,
    required this.maxNotes,
    required this.perNoteLimit,
    required this.excludeWeReadSync,
  });

  final _NoteRange range;
  final Set<String> tags;
  final int maxNotes;
  final int perNoteLimit;
  final bool excludeWeReadSync;
}

/// 范围选择弹窗：时间范围 + 标签多选 + 条数/单条字数。
/// 关闭或取消即放弃草稿，点「确定」才把整份范围交给发送页。
class _RangeDialog extends StatefulWidget {
  const _RangeDialog({
    required this.currentRange,
    required this.currentTags,
    required this.currentMaxNotes,
    required this.currentPerNoteLimit,
    required this.currentExcludeWeReadSync,
    required this.availableTags,
    this.annualLetterYear,
  });

  final _NoteRange currentRange;
  final Set<String> currentTags;
  final int currentMaxNotes;
  final int currentPerNoteLimit;
  final bool currentExcludeWeReadSync;
  final List<MapEntry<String, int>> availableTags;
  final int? annualLetterYear;

  @override
  State<_RangeDialog> createState() => _RangeDialogState();
}

class _RangeDialogState extends State<_RangeDialog> {
  late _NoteRange _range;
  late Set<String> _tags;
  late TextEditingController _countController;
  late TextEditingController _perNoteController;
  late bool _excludeWeReadSync;
  String _tagQuery = '';

  @override
  void initState() {
    super.initState();
    _range = widget.currentRange;
    _tags = Set<String>.from(widget.currentTags);
    _countController = TextEditingController(text: '${widget.currentMaxNotes}');
    _perNoteController =
        TextEditingController(text: '${widget.currentPerNoteLimit}');
    _excludeWeReadSync = widget.currentExcludeWeReadSync;
  }

  @override
  void dispose() {
    _countController.dispose();
    _perNoteController.dispose();
    super.dispose();
  }

  void _submit() {
    var maxNotes = int.tryParse(_countController.text.trim()) ??
        (widget.annualLetterYear != null
            ? NotesQaService.annualLetterDefaultMaxNotes
            : NotesContextBuilder.defaultMaxNotes);
    if (maxNotes < 1) {
      maxNotes = 1;
    }
    var perNote = int.tryParse(_perNoteController.text.trim()) ??
        (widget.annualLetterYear != null
            ? NotesQaService.annualLetterDefaultPerNoteLimit
            : NotesContextBuilder.perNoteLimit);
    if (perNote < 50) {
      perNote = 50;
    }
    Navigator.of(context).pop(
      _RangeResult(
        range: _range,
        tags: _tags,
        maxNotes: maxNotes,
        perNoteLimit: perNote,
        excludeWeReadSync: _excludeWeReadSync,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final presets = <(int, String)>[
      (7, '7 天'),
      (30, '30 天'),
      (180, '180 天'),
      (365, '1 年'),
    ];

    final filteredTags = _tagQuery.isEmpty
        ? widget.availableTags
        : widget.availableTags
            .where((e) => e.key.toLowerCase().contains(_tagQuery.toLowerCase()))
            .toList();

    final isCustomRange = _range.isCustom;
    final customDays = isCustomRange ? _dayCount(_range) : 0;

    return SettingsDialog(
      title: '选择发送范围',
      leading: IconButton(
        tooltip: MaterialLocalizations.of(context).closeButtonTooltip,
        onPressed: () => Navigator.of(context).pop(),
        icon: const SettingsIcon(SettingsGlyph.close, size: 18),
      ),
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 0, 4, 4),
          child: Text(
            widget.annualLetterYear != null
                ? '时间 + 条数 组合生效，只发送符合的笔记'
                : '时间 + 标签 + 条数 组合生效，只发送符合的笔记',
            style: TextStyle(
              fontSize: 12.5,
              height: 1.4,
              color: SettingsPalette.subtitle(context),
            ),
          ),
        ),
        SettingsSection(
          title: '时间范围',
          divided: false,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 0, 4, 2),
              child: Wrap(
                spacing: 6,
                runSpacing: 4,
                children: [
                  if (widget.annualLetterYear != null)
                    SettingsFilterChip(
                      label: AppLocalizationsSimple.of(context)
                              ?.annualLetterFullYear(
                            widget.annualLetterYear!,
                          ) ??
                          '${widget.annualLetterYear!} 全年',
                      selected: _range.presetYear == widget.annualLetterYear,
                      onTap: () => setState(
                        () => _range = _NoteRange.year(
                          widget.annualLetterYear!,
                        ),
                      ),
                    ),
                  for (final preset in presets)
                    SettingsFilterChip(
                      label: preset.$2,
                      selected: _range.presetDays == preset.$1,
                      onTap: () => setState(
                        () => _range = _NoteRange.lastDays(preset.$1),
                      ),
                    ),
                  SettingsFilterChip(
                    label: '全部',
                    selected: !_range.isActive,
                    onTap: () => setState(() => _range = _NoteRange.all()),
                  ),
                ],
              ),
            ),
            // 自选区间需要承载完整日期，不再挤进一枚索引标签里：
            // 单独一行目录项，选中时把起止日期与天数展开成副标题。
            SettingsRow(
              key: const ValueKey('note_chat_custom_range'),
              title: '自选时间',
              glyph: SettingsGlyph.clock,
              subtitle: isCustomRange
                  ? '${_dayText(_range.start)} – ${_dayText(_range.end)}'
                  : null,
              value: isCustomRange ? '共 $customDays 天' : '选择日期',
              onTap: () async {
                final picked = await _pickCustomRange();
                if (picked != null && mounted) {
                  setState(() => _range = picked);
                }
              },
            ),
            if (widget.annualLetterYear != null)
              SettingsSwitchRow(
                key: const ValueKey('annual_letter_exclude_weread_switch'),
                glyph: SettingsGlyph.book,
                title: AppLocalizationsSimple.of(context)
                        ?.annualLetterExcludeWeReadTitle ??
                    '排除微信读书同步笔记',
                subtitle: AppLocalizationsSimple.of(context)
                        ?.annualLetterExcludeWeReadSubtitle ??
                    '默认不纳入从实验室「微信读书同步」导入的划线、想法与档案',
                value: _excludeWeReadSync,
                onChanged: (value) =>
                    setState(() => _excludeWeReadSync = value),
              ),
          ],
        ),
        if (widget.annualLetterYear == null)
          SettingsSection(
            title: '标签（可多选，不选=不限）',
            trailing: _tags.isEmpty
                ? const Text('不限')
                : Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text('已选 ${_tags.length} 个'),
                      const SizedBox(width: 8),
                      SettingsTextAction(
                        label: '清空',
                        onPressed: () => setState(_tags.clear),
                      ),
                    ],
                  ),
            divided: false,
            children: [
              // 标签栏始终保留：即便当前还没有标签，搜索入口和空态也会占位，
              // 用户不会误以为按标签发送的能力被拿掉了。
              SettingsField(
                label: '搜索标签',
                hint: '输入标签名筛选',
                prefixGlyph: SettingsGlyph.search,
                onChanged: (value) => setState(() => _tagQuery = value),
              ),
              if (widget.availableTags.isEmpty)
                _buildTagHint(context, '还没有标签，给笔记加上 #标签 后就能按标签筛选')
              else if (filteredTags.isEmpty)
                _buildTagHint(context, '没有匹配的标签')
              else
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 176),
                  child: SingleChildScrollView(
                    primary: false,
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(4, 2, 4, 4),
                      child: Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          for (final entry in filteredTags)
                            SettingsOutlineChip(
                              label: '#${entry.key}  ${entry.value}',
                              selected: _tags.contains(entry.key),
                              onTap: () => setState(() {
                                if (!_tags.remove(entry.key)) {
                                  _tags.add(entry.key);
                                }
                              }),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
            ],
          ),
        SettingsSection(
          title: '发送条数与单条长度',
          divided: false,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: SettingsField(
                    label: '最多条数',
                    hint: '${NotesContextBuilder.defaultMaxNotes}',
                    controller: _countController,
                    keyboardType: TextInputType.number,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: SettingsField(
                    label: '每条最多字数',
                    hint: '${NotesContextBuilder.perNoteLimit}',
                    controller: _perNoteController,
                    keyboardType: TextInputType.number,
                  ),
                ),
              ],
            ),
            const SettingsInfo(
              '条数越多、单条越长，发送给 AI 的内容越多（也越慢、越费 token）。'
              '总正文另有约 2.8 万字预算兜底，不会无限增长。',
            ),
            ValueListenableBuilder<TextEditingValue>(
              valueListenable: _countController,
              builder: (context, value, _) {
                final count = int.tryParse(value.text.trim()) ?? 0;
                if (count <= 500) {
                  return const SizedBox.shrink();
                }
                return SettingsInfo(
                  '已选 $count 条，数量较大：数据分析可能明显变慢，'
                  '也会产生更高的 token 消耗（更长发送、更久等待）。'
                  '如非必要建议减少条数。',
                );
              },
            ),
          ],
        ),
        SettingsDialogActions(
          cancelLabel: '取消',
          confirmLabel: '确定',
          onCancel: () => Navigator.of(context).pop(),
          onConfirm: _submit,
        ),
      ],
    );
  }

  Widget _buildTagHint(BuildContext context, String text) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 2, 4, 4),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 12.5,
          height: 1.5,
          color: SettingsPalette.subtitle(context),
        ),
      ),
    );
  }

  static String _dayText(DateTime date) =>
      '${date.year}.${date.month.toString().padLeft(2, '0')}.'
      '${date.day.toString().padLeft(2, '0')}';

  static int _dayCount(_NoteRange range) {
    final start =
        DateTime(range.start.year, range.start.month, range.start.day);
    final end = DateTime(range.end.year, range.end.month, range.end.day);
    return end.difference(start).inDays + 1;
  }

  Future<_NoteRange?> _pickCustomRange() async {
    final now = DateTime.now();
    final initialStart =
        _range.isActive ? _range.start : now.subtract(const Duration(days: 30));
    final initialEnd = _range.isActive ? _range.end : now;
    final range = await showSettingsDateRangePicker(
      context: context,
      firstDate: DateTime(2000),
      lastDate: now,
      initialDateRange: DateTimeRange(
        start: initialStart.isAfter(now) ? now : initialStart,
        end: initialEnd.isAfter(now) ? now : initialEnd,
      ),
      title: '选择笔记日期范围',
    );
    if (range == null) {
      return null;
    }
    return _NoteRange.custom(range.start, range.end);
  }
}
