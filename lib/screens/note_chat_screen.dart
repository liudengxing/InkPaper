import 'dart:async';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:inkpaper/l10n/app_localizations_simple.dart';
import 'package:inkpaper/models/app_config_model.dart';
import 'package:inkpaper/models/note_model.dart';
import 'package:inkpaper/providers/app_provider.dart';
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
import 'package:provider/provider.dart';

/// 「问笔记」：以全库笔记为资料跟 AI 对话。
class NoteChatScreen extends StatefulWidget {
  const NoteChatScreen({
    super.key,
    this.service,
    this.embedded = false,
  });

  final NotesQaService? service;

  /// 桌面内嵌工作区模式：不挂载移动端抽屉与 AppBar，功能收进顶部轻量工具行。
  final bool embedded;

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
    final notes = _allNotesSnapshot ??
        await Provider.of<AppProvider>(context, listen: false)
            .loadAllNotesSnapshot();
    _allNotesSnapshot = notes;
    if (!mounted || _isSending) {
      return;
    }
    final availableTags = _collectTags(notes);
    final result = await showDialog<_RangeResult>(
      context: context,
      builder: (ctx) => _RangeDialog(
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
    final backgroundColor = widget.embedded
        ? DesktopTokens.paperSurface(context)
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
      drawerEdgeDragWidth:
          widget.embedded ? null : MediaQuery.of(context).size.width * 0.2,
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

  void _clearChat() {
    setState(() {
      _messages.clear();
      _history.clear();
      _lastContext = null;
    });
  }

  /// 内嵌模式下的单行纸本工具行：上下文范围标签、范围筛选与清空对话。
  Widget _buildEmbeddedToolbar() {
    final accent = DesktopTokens.accent(context);
    final hasActiveRange = _range.isActive || _selectedTags.isNotEmpty;
    return Container(
      height: 44,
      padding: const EdgeInsets.symmetric(horizontal: 16),
      decoration: BoxDecoration(
        color: DesktopTokens.paperSurface(context),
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
          InkWell(
            borderRadius: BorderRadius.circular(6),
            hoverColor: DesktopTokens.hover(context),
            onTap: _isSending ? null : _pickRange,
            child: SizedBox(
              height: 32,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8),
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
          ),
          if (_messages.isNotEmpty) ...[
            const SizedBox(width: 6),
            DesktopPaperIconButton(
              tooltip: '清空对话',
              glyph: SettingsGlyph.trash,
              size: 30,
              iconSize: 16,
              color: accent,
              onTap: _isSending ? null : _clearChat,
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildEmptyState(bool isDarkMode) {
    final textColor = widget.embedded
        ? DesktopTokens.inkPrimary(context)
        : (isDarkMode ? AppTheme.darkTextPrimaryColor : Colors.black87);
    final secondaryColor = widget.embedded
        ? DesktopTokens.inkSecondary(context)
        : (isDarkMode ? Colors.grey[400] : Colors.grey[600]);
    final accent = widget.embedded
        ? DesktopTokens.accent(context)
        : (isDarkMode ? AppTheme.primaryLightColor : AppTheme.primaryColor);
    final noteCountText = _range.isActive
        ? '本机${_range.label}的笔记'
        : (_totalNoteCount > 0 ? '本机 $_totalNoteCount 条笔记' : '本机全部笔记');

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
        '会把$noteCountText（不含图片）作为资料交给 AI，'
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
                  color: DesktopTokens.noteCardSurface(context),
                  borderRadius: BorderRadius.circular(10),
                  clipBehavior: Clip.antiAlias,
                  child: InkWell(
                    onTap: () => _send(suggestion),
                    hoverColor: DesktopTokens.hover(context),
                    borderRadius: BorderRadius.circular(10),
                    child: Container(
                      width: double.infinity,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 12,
                      ),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(
                          color: DesktopTokens.noteCardBorder(context),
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

  Widget _buildBubble(_ChatMessage message, bool isDarkMode) {
    final accent = widget.embedded
        ? DesktopTokens.accent(context)
        : (isDarkMode ? AppTheme.primaryLightColor : AppTheme.primaryColor);
    final cardColor = widget.embedded
        ? DesktopTokens.noteCardSurface(context)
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
                    child: TextButton.icon(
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
    final cardColor = widget.embedded
        ? DesktopTokens.noteCardSurface(context)
        : (isDarkMode ? AppTheme.darkCardColor : Colors.white);
    final textColor = widget.embedded
        ? DesktopTokens.inkPrimary(context)
        : (isDarkMode ? AppTheme.darkTextPrimaryColor : Colors.black87);
    final accent = widget.embedded
        ? DesktopTokens.accent(context)
        : (isDarkMode ? AppTheme.primaryLightColor : AppTheme.primaryColor);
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
            child: TextField(
              controller: _inputController,
              focusNode: _inputFocusNode,
              minLines: 1,
              maxLines: 4,
              textInputAction: TextInputAction.send,
              onSubmitted: (_) => _send(),
              style: TextStyle(fontSize: 14, color: textColor),
              decoration: InputDecoration(
                hintText: AppLocalizationsSimple.of(context)?.askNotesHint ??
                    '问问你的笔记…',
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
            child: widget.embedded
                ? Center(
                    child: SettingsIcon(
                      _isSending ? SettingsGlyph.clock : SettingsGlyph.arrowUp,
                      size: 18,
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
        ),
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

/// 范围选择弹窗：时间范围 + 标签多选 + 条数/单条字数。
/// 关闭或取消即放弃草稿，点「确定」才把整份范围交给发送页。
class _RangeDialog extends StatefulWidget {
  const _RangeDialog({
    required this.currentRange,
    required this.currentTags,
    required this.currentMaxNotes,
    required this.currentPerNoteLimit,
    required this.availableTags,
  });

  final _NoteRange currentRange;
  final Set<String> currentTags;
  final int currentMaxNotes;
  final int currentPerNoteLimit;
  final List<MapEntry<String, int>> availableTags;

  @override
  State<_RangeDialog> createState() => _RangeDialogState();
}

class _RangeDialogState extends State<_RangeDialog> {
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
            '时间 + 标签 + 条数 组合生效，只发送符合的笔记',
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
          ],
        ),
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
