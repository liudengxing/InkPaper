import 'dart:async';

import 'package:audioplayers/audioplayers.dart';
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
  const NoteChatScreen({super.key});

  @override
  State<NoteChatScreen> createState() => _NoteChatScreenState();
}

class _NoteChatScreenState extends State<NoteChatScreen> {
  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();
  final TextEditingController _inputController = TextEditingController();
  final ScrollController _scrollController = ScrollController();
  final NotesQaService _service = NotesQaService();
  final FocusNode _inputFocusNode = FocusNode();

  final List<_ChatMessage> _messages = <_ChatMessage>[];
  final List<QaTurn> _history = <QaTurn>[];

  bool _isSending = false;
  NotesContext? _lastContext;

  /// 笔记时间范围筛选。null = 全部笔记（默认不限制）。
  _NoteRange _range = _NoteRange.all();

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

  /// 按当前范围筛选笔记（按 displayTime 判断，缺失时回退 createdAt）。
  List<Note> _filterByRange(List<Note> notes) {
    final range = _range;
    if (!range.isActive) {
      return notes;
    }
    return notes.where((n) {
      final t = n.displayTime;
      return !t.isBefore(range.start) && !t.isAfter(range.end);
    }).toList(growable: false);
  }

  /// 打开范围选择：7天内 / 30天内 / 180天内 / 1年内 / 自选时间
  Future<void> _pickRange() async {
    final isDarkMode = Theme.of(context).brightness == Brightness.dark;
    final selected = await showModalBottomSheet<_NoteRange>(
      context: context,
      backgroundColor:
          isDarkMode ? AppTheme.darkCardColor : Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => _RangeSheet(isDarkMode: isDarkMode, current: _range),
    );
    if (selected == null || !mounted) {
      return;
    }
    setState(() => _range = selected);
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

    // 按选定的时间范围筛选后再交给服务
    final scopedNotes = _filterByRange(notes);

    final result = await _service.ask(
      config: provider.appConfig,
      notes: scopedNotes,
      history: List<QaTurn>.from(_history),
      question: question,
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
              _range.label,
              style: TextStyle(
                fontSize: 13,
                color: iconColor,
                fontWeight: _range.isActive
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
            child: _messages.isEmpty
                ? _buildEmptyState(isDarkMode)
                : ListView.builder(
                    controller: _scrollController,
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
                    itemCount: _messages.length,
                    itemBuilder: (context, index) => _buildBubble(
                      _messages[index],
                      isDarkMode,
                    ),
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

    // 只有选择「DeepSeek 官方」API 时才显示小鲸鱼挂件
    final config = Provider.of<AppProvider>(context, listen: false).appConfig;
    final showWhale = config.aiApiPreset == AppConfig.AI_PRESET_DEEPSEEK;

    return SafeArea(
      top: false,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // 小鲸鱼挂件：像 DSH 一样贴右下角悬浮（透明底鲸鱼图），
          // 点按有按压扁动效 + 鸭子叫；连点两次冒出气泡
          // 只在选择「DeepSeek 官方」API 时出现
          if (showWhale)
          Stack(
            clipBehavior: Clip.none,
            children: [
              // 占位保证整行高度（气泡 + 鲸鱼）
              const IgnorePointer(
                child: SizedBox(width: double.infinity, height: 96),
              ),
              // 气泡：连点两次后浮现在鲸鱼上方，右对齐
              Positioned(
                right: 8,
                bottom: 92,
                child: AnimatedOpacity(
                  opacity: _showWhaleBubble ? 1 : 0,
                  duration: const Duration(milliseconds: 180),
                  child: IgnorePointer(
                    ignoring: !_showWhaleBubble,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 10,
                      ),
                      constraints: const BoxConstraints(maxWidth: 240),
                      decoration: BoxDecoration(
                        color: isDarkMode
                            ? const Color(0xFF2A2F3A)
                            : Colors.white,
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
              // 鲸鱼：贴右下角，底部对齐
              Positioned(
                right: 0,
                bottom: 0,
                child: GestureDetector(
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
                  // 按压：按下压扁、松开回弹，同 DSH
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
                      'assets/images/inkpaper_whale.png',
                      width: 96,
                      height: 96,
                      fit: BoxFit.contain,
                    ),
                  ),
                ),
              ),
            ],
          ),
          Container(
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

/// 范围选择底部弹窗：7天内 / 30天内 / 180天内 / 1年内 / 自选时间 / 全部时间
class _RangeSheet extends StatelessWidget {
  const _RangeSheet({required this.isDarkMode, required this.current});

  final bool isDarkMode;
  final _NoteRange current;

  @override
  Widget build(BuildContext context) {
    final textColor =
        isDarkMode ? AppTheme.darkTextPrimaryColor : Colors.black87;
    final secondaryColor = isDarkMode ? Colors.grey[400] : Colors.grey[600];
    final accent =
        isDarkMode ? AppTheme.primaryLightColor : AppTheme.primaryColor;

    final presets = <(_NoteRange Function(), String)>[
      (() => _NoteRange.lastDays(7), '7天内'),
      (() => _NoteRange.lastDays(30), '30天内'),
      (() => _NoteRange.lastDays(180), '180天内'),
      (() => _NoteRange.lastDays(365), '1年内'),
    ];

    Widget tile(IconData icon, String text, VoidCallback onTap, {bool active = false}) {
      return ListTile(
        leading: Icon(icon, size: 22, color: active ? accent : secondaryColor),
        title: Text(
          text,
          style: TextStyle(
            fontSize: 15,
            color: active ? accent : textColor,
            fontWeight: active ? FontWeight.w600 : FontWeight.w400,
          ),
        ),
        onTap: onTap,
      );
    }

    return SafeArea(
      top: false,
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
            '选择笔记范围',
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w600,
              color: textColor,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            '只把所选时间范围内的笔记交给 AI',
            style: TextStyle(fontSize: 12, color: secondaryColor),
          ),
          const SizedBox(height: 8),
          for (final p in presets)
            tile(
              Icons.calendar_today_outlined,
              p.$2,
              () => Navigator.of(context).pop(p.$1()),
              active: current.isActive && current.label == p.$2,
            ),
          tile(
            Icons.edit_calendar_outlined,
            '自选时间',
            () async {
              final picked = await _pickCustomRange(context);
              if (picked != null && context.mounted) {
                Navigator.of(context).pop(picked);
              }
            },
            active: current.isActive &&
                current.label.contains('-') &&
                !current.label.endsWith('内'),
          ),
          tile(
            Icons.all_inclusive,
            '全部时间',
            () => Navigator.of(context).pop(_NoteRange.all()),
            active: !current.isActive,
          ),
          const SizedBox(height: 8),
        ],
      ),
    );
  }

  Future<_NoteRange?> _pickCustomRange(BuildContext context) async {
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
