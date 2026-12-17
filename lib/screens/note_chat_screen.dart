import 'dart:async';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:inkpaper/l10n/app_localizations_simple.dart';
import 'package:inkpaper/models/app_config_model.dart';
import 'package:inkpaper/models/note_model.dart';
import 'package:inkpaper/providers/app_provider.dart';
import 'package:inkpaper/services/notes_qa_service.dart';
import 'package:inkpaper/themes/app_theme.dart';
import 'package:inkpaper/utils/notes_context_builder.dart';
import 'package:inkpaper/utils/snackbar_utils.dart';
import 'package:inkpaper/widgets/deepseek_whale.dart';
import 'package:inkpaper/widgets/sidebar.dart';
import 'package:provider/provider.dart';

/// 「问笔记」：以全库笔记为资料跟 AI 对话。
class NoteChatScreen extends StatefulWidget {
  const NoteChatScreen({super.key, this.service});

  final NotesQaService? service;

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

  /// 笔记时间范围筛选。null = 全部笔记（默认不限制）。
  _NoteRange _range = _NoteRange.all();

  /// 只发送带这些标签的笔记；空集 = 不限标签。
  Set<String> _selectedTags = <String>{};

  /// 一次最多发多少条（0 表示沿用默认）、每条最多保留多少字。
  int _maxNotes = NotesContextBuilder.defaultMaxNotes;
  int _perNoteLimit = NotesContextBuilder.perNoteLimit;

  /// 小鲸鱼挂件：按压 Q 弹动画 + 音效播放器
  /// 按压音 Ya1(264ms) 与松开音 Ya2(144ms) 用两个独立播放器，模拟 DSH 的「先播 Ya1、
  /// 结束前 40ms 叠上 Ya2」的连贯手感，不会被互相打断。
  final AudioPlayer _pressPlayer = AudioPlayer();
  final AudioPlayer _releasePlayer = AudioPlayer();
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
  int _totalNoteCount = 0;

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
    _pressPlayer.dispose();
    _releasePlayer.dispose();
    _whaleTapResetTimer?.cancel();
    _whaleBubbleTimer?.cancel();
    super.dispose();
  }

  /// 预取全量笔记：首页列表是分页的，直接用 provider.notes 只能拿到几十条
  Future<void> _preloadNotes() async {
    final provider = Provider.of<AppProvider>(context, listen: false);
    final notes = await provider.loadAllNotesSnapshot();
    if (!mounted) {
      return;
    }
    setState(() {
      _allNotesSnapshot = notes;
      _totalNoteCount = notes.length;
    });
  }

  void _openDrawer() => _scaffoldKey.currentState?.openDrawer();

  /// AppBar 上范围按钮的文字：把时间/标签/条数概括进去。
  String get _rangeButtonLabel {
    final parts = <String>[];
    if (_range.isActive) {
      parts.add(_range.label);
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
  /// 时间范围 ∩ 标签 同时生效：标签空集表示不限标签。
  List<Note> _filterByRange(List<Note> notes) {
    final range = _range;
    final tags = _selectedTags;
    if (!range.isActive && tags.isEmpty) {
      return notes;
    }
    return notes.where((n) {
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
    final isDarkMode = Theme.of(context).brightness == Brightness.dark;
    final notes = _allNotesSnapshot ??
        await Provider.of<AppProvider>(context, listen: false)
            .loadAllNotesSnapshot();
    _allNotesSnapshot = notes;
    if (!mounted || _isSending) {
      return;
    }
    final availableTags = _collectTags(notes);
    final result = await showModalBottomSheet<_RangeResult>(
      context: context,
      isScrollControlled: true,
      backgroundColor: isDarkMode ? AppTheme.darkCardColor : Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => _RangeSheet(
        isDarkMode: isDarkMode,
        currentRange: _range,
        currentTags: _selectedTags,
        currentMaxNotes: _maxNotes,
        currentPerNoteLimit: _perNoteLimit,
        availableTags: availableTags,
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
        _perNoteLimit != result.perNoteLimit;
    if (!scopeChanged) {
      return;
    }
    setState(() {
      _range = result.range;
      _selectedTags = result.tags;
      _maxNotes = result.maxNotes;
      _perNoteLimit = result.perNoteLimit;
      // Existing answers can quote notes outside the newly selected scope.
      _messages.clear();
      _history.clear();
      _lastContext = null;
    });
  }

  /// 小鲸鱼按压：按压音 Ya1 完整播放，结束前 40ms 叠上松开音 Ya2（同 DSH 手感）
  Future<void> _onWhaleTap() async {
    // 按压音 Ya1：从头播放且不打断
    try {
      await _pressPlayer.stop();
      await _pressPlayer.play(AssetSource('audio/duck_press.mp3'));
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
    try {
      await _releasePlayer.stop();
      await _releasePlayer.play(AssetSource('audio/duck_release.mp3'));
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
    _allNotesSnapshot = notes;

    // 按选定的时间范围 + 标签筛选后再交给服务
    final scopedNotes = _filterByRange(notes);

    final result = await _service.ask(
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

  @override
  Widget build(BuildContext context) {
    final isDarkMode = Theme.of(context).brightness == Brightness.dark;
    final backgroundColor =
        isDarkMode ? AppTheme.darkBackgroundColor : AppTheme.backgroundColor;
    final textColor =
        isDarkMode ? AppTheme.darkTextPrimaryColor : Colors.black87;
    final iconColor =
        isDarkMode ? AppTheme.primaryLightColor : AppTheme.primaryColor;

    return Scaffold(
      key: _scaffoldKey,
      backgroundColor: backgroundColor,
      resizeToAvoidBottomInset: true,
      drawer: const Sidebar(),
      drawerEdgeDragWidth: MediaQuery.of(context).size.width * 0.2,
      appBar: AppBar(
        backgroundColor: backgroundColor,
        elevation: 0,
        scrolledUnderElevation: 0,
        surfaceTintColor: Colors.transparent,
        automaticallyImplyLeading: false,
        leading: IconButton(
          tooltip: '菜单',
          icon: Icon(Icons.menu_rounded, color: iconColor),
          onPressed: _openDrawer,
        ),
        centerTitle: true,
        title: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              AppLocalizationsSimple.of(context)?.askNotes ?? '问笔记',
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
              onPressed: _isSending
                  ? null
                  : () {
                      setState(() {
                        _messages.clear();
                        _history.clear();
                        _lastContext = null;
                      });
                    },
            ),
          const SizedBox(width: 4),
        ],
      ),
      body: Column(
        children: [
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
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
                    itemCount: _messages.length,
                    itemBuilder: (context, index) => _buildBubble(
                      _messages[index],
                      isDarkMode,
                    ),
                  ),
                // 消息区下边就是输入面板上边，自动跟随安全区、键盘和输入高度。
                if (Provider.of<AppProvider>(context).appConfig.aiApiPreset ==
                    AppConfig.AI_PRESET_DEEPSEEK)
                  _buildWhaleOverlay(isDarkMode),
              ],
            ),
          ),
          _buildInputBar(isDarkMode),
        ],
      ),
    );
  }

  Widget _buildEmptyState(bool isDarkMode) {
    final textColor =
        isDarkMode ? AppTheme.darkTextPrimaryColor : Colors.black87;
    final secondaryColor = isDarkMode ? Colors.grey[400] : Colors.grey[600];
    final accent =
        isDarkMode ? AppTheme.primaryLightColor : AppTheme.primaryColor;
    final noteCountText = _range.isActive
        ? '本机${_range.label}的笔记'
        : (_totalNoteCount > 0 ? '本机 $_totalNoteCount 条笔记' : '本机全部笔记');

    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 40, 20, 20),
      children: [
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
          '会把$noteCountText（不含图片）作为资料交给 AI，'
          '回答只依据这些内容。',
          textAlign: TextAlign.center,
          style: TextStyle(fontSize: 13, color: secondaryColor, height: 1.5),
        ),
        const SizedBox(height: 24),
        Text(
          '试试这些',
          style: TextStyle(fontSize: 12, color: secondaryColor),
        ),
        const SizedBox(height: 10),
        for (final suggestion in _suggestions)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: GestureDetector(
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
      ],
    );
  }

  Widget _buildBubble(_ChatMessage message, bool isDarkMode) {
    final accent =
        isDarkMode ? AppTheme.primaryLightColor : AppTheme.primaryColor;
    final cardColor = isDarkMode ? AppTheme.darkCardColor : Colors.white;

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
                    '正在翻你的笔记…',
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
                  ? Border.all(color: Colors.orange.withValues(alpha: 0.4))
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
                    color: isError ? Colors.orange[800] : Colors.white,
                  ),
                ),
                if (!isError)
                  Align(
                    alignment: Alignment.centerRight,
                    child: TextButton.icon(
                      style: TextButton.styleFrom(
                        padding: const EdgeInsets.symmetric(horizontal: 6),
                        minimumSize: const Size(0, 32),
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      onPressed: () => _copy(message.text),
                      icon: Icon(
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
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  /// AI 侧的头像：透明底的蓝色胖鲸鱼
  Widget _buildWhaleAvatar({bool dimmed = false}) {
    return SizedBox(
      width: 34,
      height: 34,
      child: Center(
        child: DeepSeekWhale(
          size: 26,
          color: dimmed ? Colors.grey[400]! : DeepSeekWhale.brandBlue,
        ),
      ),
    );
  }

  Widget _buildInputBar(bool isDarkMode) {
    final cardColor = isDarkMode ? AppTheme.darkCardColor : Colors.white;
    final textColor =
        isDarkMode ? AppTheme.darkTextPrimaryColor : Colors.black87;
    final accent =
        isDarkMode ? AppTheme.primaryLightColor : AppTheme.primaryColor;

    return SafeArea(
      top: false,
      child: Container(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
        decoration: BoxDecoration(
          color: isDarkMode
              ? AppTheme.darkBackgroundColor
              : AppTheme.backgroundColor,
          border: Border(
            top: BorderSide(
              color: isDarkMode
                  ? Colors.white.withValues(alpha: 0.06)
                  : Colors.black.withValues(alpha: 0.05),
            ),
          ),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Expanded(
              child: Container(
                constraints: const BoxConstraints(maxHeight: 120),
                decoration: BoxDecoration(
                  color: cardColor,
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(
                    color: isDarkMode
                        ? Colors.white.withValues(alpha: 0.08)
                        : Colors.black.withValues(alpha: 0.06),
                  ),
                ),
                child: TextField(
                  controller: _inputController,
                  focusNode: _inputFocusNode,
                  minLines: 1,
                  maxLines: 4,
                  textInputAction: TextInputAction.send,
                  onSubmitted: (_) => _send(),
                  style: TextStyle(fontSize: 14, color: textColor),
                  decoration: InputDecoration(
                    hintText:
                        AppLocalizationsSimple.of(context)?.askNotesHint ??
                            '问问你的笔记…',
                    hintStyle: TextStyle(
                      fontSize: 14,
                      color: isDarkMode ? Colors.grey[500] : Colors.grey[500],
                    ),
                    border: InputBorder.none,
                    isDense: true,
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 12,
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 8),
            GestureDetector(
              onTap: _isSending ? null : _send,
              child: Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: _isSending ? accent.withValues(alpha: 0.4) : accent,
                  shape: BoxShape.circle,
                ),
                child: Icon(
                  _isSending
                      ? Icons.hourglass_top_rounded
                      : Icons.arrow_upward_rounded,
                  color: Colors.white,
                  size: 20,
                ),
              ),
            ),
          ],
        ),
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
  });

  /// 不限制（全部笔记）
  factory _NoteRange.all() => _NoteRange(
        label: '全部时间',
        start: DateTime.fromMillisecondsSinceEpoch(0),
        end: DateTime(2100),
        isActive: false,
      );

  /// 最近 N 天
  factory _NoteRange.lastDays(int days) {
    final now = DateTime.now();
    return _NoteRange(
      label: '$days天内',
      start: now.subtract(Duration(days: days)),
      end: now,
      isActive: true,
    );
  }

  /// 自选时间
  factory _NoteRange.custom(DateTime start, DateTime end) {
    final s = DateTime(start.year, start.month, start.day);
    final e = DateTime(end.year, end.month, end.day, 23, 59, 59);
    String fmt(DateTime d) =>
        '${d.year}.${d.month.toString().padLeft(2, '0')}.${d.day.toString().padLeft(2, '0')}';
    return _NoteRange(
      label: '${fmt(s)}-${fmt(e)}',
      start: s,
      end: e,
      isActive: true,
    );
  }

  final String label;
  final DateTime start;
  final DateTime end;
  final bool isActive;
}

/// 范围选择结果：时间范围 + 标签 + 条数/单条字数。
class _RangeResult {
  const _RangeResult({
    required this.range,
    required this.tags,
    required this.maxNotes,
    required this.perNoteLimit,
  });

  final _NoteRange range;
  final Set<String> tags;
  final int maxNotes;
  final int perNoteLimit;
}

/// 范围选择底部弹窗：时间范围 + 标签多选 + 条数/单条字数。
class _RangeSheet extends StatefulWidget {
  const _RangeSheet({
    required this.isDarkMode,
    required this.currentRange,
    required this.currentTags,
    required this.currentMaxNotes,
    required this.currentPerNoteLimit,
    required this.availableTags,
  });

  final bool isDarkMode;
  final _NoteRange currentRange;
  final Set<String> currentTags;
  final int currentMaxNotes;
  final int currentPerNoteLimit;
  final List<MapEntry<String, int>> availableTags;

  @override
  State<_RangeSheet> createState() => _RangeSheetState();
}

class _RangeSheetState extends State<_RangeSheet> {
  late _NoteRange _range;
  late Set<String> _tags;
  late TextEditingController _countController;
  late TextEditingController _perNoteController;
  String _tagQuery = '';

  @override
  void initState() {
    super.initState();
    _range = widget.currentRange;
    _tags = Set<String>.from(widget.currentTags);
    _countController = TextEditingController(text: '${widget.currentMaxNotes}');
    _perNoteController =
        TextEditingController(text: '${widget.currentPerNoteLimit}');
  }

  @override
  void dispose() {
    _countController.dispose();
    _perNoteController.dispose();
    super.dispose();
  }

  void _submit() {
    var maxNotes = int.tryParse(_countController.text.trim()) ??
        NotesContextBuilder.defaultMaxNotes;
    if (maxNotes < 1) {
      maxNotes = 1;
    }
    var perNote = int.tryParse(_perNoteController.text.trim()) ??
        NotesContextBuilder.perNoteLimit;
    if (perNote < 50) {
      perNote = 50;
    }
    Navigator.of(context).pop(
      _RangeResult(
        range: _range,
        tags: _tags,
        maxNotes: maxNotes,
        perNoteLimit: perNote,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final textColor =
        widget.isDarkMode ? AppTheme.darkTextPrimaryColor : Colors.black87;
    final secondaryColor =
        widget.isDarkMode ? Colors.grey[400] : Colors.grey[600];
    final accent =
        widget.isDarkMode ? AppTheme.primaryLightColor : AppTheme.primaryColor;
    final cardColor = widget.isDarkMode ? AppTheme.darkCardColor : Colors.white;
    final fieldBg = widget.isDarkMode
        ? Colors.white.withValues(alpha: 0.06)
        : Colors.black.withValues(alpha: 0.04);

    final presets = <(_NoteRange Function(), String)>[
      (() => _NoteRange.lastDays(7), '7天内'),
      (() => _NoteRange.lastDays(30), '30天内'),
      (() => _NoteRange.lastDays(180), '180天内'),
      (() => _NoteRange.lastDays(365), '1年内'),
    ];

    final filteredTags = _tagQuery.isEmpty
        ? widget.availableTags
        : widget.availableTags
            .where((e) => e.key.toLowerCase().contains(_tagQuery.toLowerCase()))
            .toList();

    final mediaQuery = MediaQuery.of(context);

    return SafeArea(
      top: false,
      child: Container(
        constraints: BoxConstraints(maxHeight: mediaQuery.size.height * 0.85),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(height: 8),
            Container(
              width: 36,
              height: 4,
              decoration: BoxDecoration(
                color: secondaryColor?.withValues(alpha: 0.4),
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            const SizedBox(height: 12),
            Text(
              '选择发送范围',
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w600,
                color: textColor,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              '时间 + 标签 + 条数 组合生效，只发送符合的笔记',
              style: TextStyle(fontSize: 12, color: secondaryColor),
            ),
            const SizedBox(height: 8),
            Flexible(
              child: ListView(
                shrinkWrap: true,
                padding: const EdgeInsets.symmetric(horizontal: 12),
                children: [
                  // ---------- 时间范围 ----------
                  _sectionTitle('时间范围', secondaryColor),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final p in presets)
                        _chip(
                          label: p.$2,
                          selected: _range.isActive && _range.label == p.$2,
                          accent: accent,
                          fieldBg: fieldBg,
                          textColor: textColor,
                          onTap: () => setState(() => _range = p.$1()),
                        ),
                      _chip(
                        label: '自选时间',
                        selected: _range.isActive &&
                            _range.label.contains('-') &&
                            !_range.label.endsWith('内'),
                        accent: accent,
                        fieldBg: fieldBg,
                        textColor: textColor,
                        onTap: () async {
                          final picked = await _pickCustomRange();
                          if (picked != null && mounted) {
                            setState(() => _range = picked);
                          }
                        },
                      ),
                      _chip(
                        label: '全部时间',
                        selected: !_range.isActive,
                        accent: accent,
                        fieldBg: fieldBg,
                        textColor: textColor,
                        onTap: () => setState(() => _range = _NoteRange.all()),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),

                  // ---------- 标签 ----------
                  Row(
                    children: [
                      _sectionTitle(
                        '标签（可多选，不选=不限）',
                        secondaryColor,
                        expanded: false,
                      ),
                      const SizedBox(width: 8),
                      if (_tags.isNotEmpty)
                        GestureDetector(
                          onTap: () => setState(_tags.clear),
                          child: Text(
                            '清空',
                            style: TextStyle(fontSize: 12, color: accent),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  if (widget.availableTags.isEmpty)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 8),
                      child: Text(
                        '还没有标签',
                        style: TextStyle(fontSize: 13, color: secondaryColor),
                      ),
                    )
                  else ...[
                    TextField(
                      onChanged: (v) => setState(() => _tagQuery = v),
                      style: TextStyle(fontSize: 14, color: textColor),
                      decoration: InputDecoration(
                        isDense: true,
                        hintText: '搜索标签',
                        hintStyle:
                            TextStyle(fontSize: 13, color: secondaryColor),
                        prefixIcon:
                            Icon(Icons.search, size: 18, color: secondaryColor),
                        filled: true,
                        fillColor: fieldBg,
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(10),
                          borderSide: BorderSide.none,
                        ),
                        contentPadding:
                            const EdgeInsets.symmetric(vertical: 10),
                      ),
                    ),
                    const SizedBox(height: 8),
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxHeight: 160),
                      child: SingleChildScrollView(
                        child: Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            for (final e in filteredTags)
                              _chip(
                                label: '#${e.key}  ${e.value}',
                                selected: _tags.contains(e.key),
                                accent: accent,
                                fieldBg: fieldBg,
                                textColor: textColor,
                                onTap: () => setState(() {
                                  if (!_tags.remove(e.key)) {
                                    _tags.add(e.key);
                                  }
                                }),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ],
                  const SizedBox(height: 16),

                  // ---------- 条数与单条字数 ----------
                  _sectionTitle('发送条数与单条长度', secondaryColor),
                  Row(
                    children: [
                      Expanded(
                        child: _numField(
                          label: '最多条数',
                          hint: '${NotesContextBuilder.defaultMaxNotes}',
                          controller: _countController,
                          textColor: textColor,
                          secondaryColor: secondaryColor,
                          fieldBg: fieldBg,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: _numField(
                          label: '每条最多字数',
                          hint: '${NotesContextBuilder.perNoteLimit}',
                          controller: _perNoteController,
                          textColor: textColor,
                          secondaryColor: secondaryColor,
                          fieldBg: fieldBg,
                        ),
                      ),
                    ],
                  ),
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text(
                      '条数越多、单条越长，发送给 AI 的内容越多（也越慢、越费 token）。'
                      '总正文另有约 2.8 万字预算兜底，不会无限增长。',
                      style: TextStyle(fontSize: 11, color: secondaryColor),
                    ),
                  ),
                  // 条数超过 500 时的醒目提醒
                  ValueListenableBuilder<TextEditingValue>(
                    valueListenable: _countController,
                    builder: (context, value, _) {
                      final n = int.tryParse(value.text.trim()) ?? 0;
                      if (n <= 500) {
                        return const SizedBox.shrink();
                      }
                      final warn = widget.isDarkMode
                          ? Colors.orange[300]!
                          : Colors.orange[800]!;
                      return Padding(
                        padding: const EdgeInsets.only(top: 8),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Icon(
                              Icons.warning_amber_rounded,
                              size: 16,
                              color: warn,
                            ),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(
                                '已选 $n 条，数量较大：数据分析可能明显变慢，'
                                '也会产生更高的 token 消耗（更长发送、更久等待）。'
                                '如非必要建议减少条数。',
                                style: TextStyle(
                                  fontSize: 11,
                                  height: 1.4,
                                  color: warn,
                                ),
                              ),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
                  const SizedBox(height: 16),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
              child: Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      onPressed: () => Navigator.of(context).pop(),
                      child: const Text('取消'),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    flex: 2,
                    child: FilledButton(
                      style: FilledButton.styleFrom(backgroundColor: accent),
                      onPressed: _submit,
                      child: Text(
                        '确定',
                        style: TextStyle(color: cardColor),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _sectionTitle(String text, Color? color, {bool expanded = true}) {
    final label = Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 13,
          fontWeight: FontWeight.w600,
          color: color,
        ),
      ),
    );
    return expanded ? label : label;
  }

  Widget _chip({
    required String label,
    required bool selected,
    required Color accent,
    required Color fieldBg,
    required Color textColor,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: selected ? accent.withValues(alpha: 0.14) : fieldBg,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
            color: selected ? accent : Colors.transparent,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 13,
            color: selected ? accent : textColor,
            fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
          ),
        ),
      ),
    );
  }

  Widget _numField({
    required String label,
    required String hint,
    required TextEditingController controller,
    required Color textColor,
    required Color? secondaryColor,
    required Color fieldBg,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: TextStyle(fontSize: 12, color: secondaryColor),
        ),
        const SizedBox(height: 4),
        TextField(
          controller: controller,
          keyboardType: TextInputType.number,
          style: TextStyle(fontSize: 15, color: textColor),
          decoration: InputDecoration(
            isDense: true,
            hintText: hint,
            filled: true,
            fillColor: fieldBg,
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(10),
              borderSide: BorderSide.none,
            ),
            contentPadding:
                const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          ),
        ),
      ],
    );
  }

  Future<_NoteRange?> _pickCustomRange() async {
    final now = DateTime.now();
    final range = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2000),
      lastDate: now,
      initialDateRange: DateTimeRange(
        start: now.subtract(const Duration(days: 30)),
        end: now,
      ),
      helpText: '选择笔记时间范围',
      saveText: '确定',
    );
    if (range == null) {
      return null;
    }
    return _NoteRange.custom(range.start, range.end);
  }
}
