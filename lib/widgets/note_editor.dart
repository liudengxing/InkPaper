import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' show ImageFilter;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:image_picker/image_picker.dart';
import 'package:inkpaper/l10n/app_localizations_simple.dart';
import 'package:inkpaper/models/note_recording.dart';
import 'package:inkpaper/platform/app_storage.dart';
import 'package:inkpaper/providers/app_provider.dart';
import 'package:inkpaper/screens/image_viewer_screen.dart';
import 'package:inkpaper/services/ai_enhanced_service.dart';
import 'package:inkpaper/services/draft_service.dart';
import 'package:inkpaper/services/local_voice_input_service.dart';
import 'package:inkpaper/services/note_edit_history_service.dart';
import 'package:inkpaper/services/note_recording_repository.dart';
import 'package:inkpaper/services/recording_storage_service.dart';
import 'package:inkpaper/services/recording_transcriber.dart';
import 'package:inkpaper/services/speech_service.dart';
import 'package:inkpaper/services/voice_input_controller.dart';
import 'package:inkpaper/state/app_lock_controller.dart';
import 'package:inkpaper/themes/app_theme.dart';
import 'package:inkpaper/utils/image_decode_width.dart';
import 'package:inkpaper/utils/legacy_remote_media.dart';
import 'package:inkpaper/utils/live_photo_utils.dart';
import 'package:inkpaper/utils/local_file_uri.dart';
import 'package:inkpaper/utils/media_paths.dart';
import 'package:inkpaper/utils/note_image_anchor.dart';
import 'package:inkpaper/utils/note_reference.dart';
import 'package:inkpaper/utils/snackbar_utils.dart';
import 'package:inkpaper/utils/tag_input_helper.dart';
import 'package:inkpaper/utils/text_style_helper.dart';
import 'package:inkpaper/utils/thumb_cache.dart';
import 'package:inkpaper/widgets/capsule_text_selection_toolbar.dart';
import 'package:inkpaper/widgets/memo_editing_controller.dart';
import 'package:inkpaper/widgets/memo_visual_list_formatter.dart';
import 'package:inkpaper/widgets/note_recordings_section.dart';
import 'package:inkpaper/widgets/note_reference_dialog.dart';
import 'package:inkpaper/widgets/note_thumbnail.dart';
import 'package:inkpaper/widgets/note_video_card.dart';
import 'package:path/path.dart' as path;
import 'package:provider/provider.dart';

class NoteEditor extends StatefulWidget {
  // 当前编辑的笔记ID，用于建立引用关系

  const NoteEditor({
    required this.onSave,
    super.key,
    this.initialContent,
    this.currentNoteId,
    this.startWithSpeech = false,
    this.preserveDraftOnClose = false,
    this.fullScreen = false,
    this.backdropBlur = true,
    this.referenceTitles = const {},
  });
  final Function(String content) onSave;
  final String? initialContent;
  final String? currentNoteId;
  final bool startWithSpeech;
  final Map<String, String> referenceTitles;

  /// 从草稿箱进来时置 true：没做修改就关闭也不会把草稿删掉，
  /// 避免用户只是看一眼就把草稿弄丢了。
  final bool preserveDraftOnClose;

  /// 全屏编辑：详情页里点正文进来时用，替代原来「双击卡片弹底部小卡片」。
  ///
  /// 只换容器，不换能力：去掉拖动条、毛玻璃与上圆角，撑满键盘上方，
  /// 顶部变成「取消 / 编辑笔记 / 完成」，底部不再重复一个发送按钮。
  /// 输入、图片、视频、标签、AI、草稿、保存全部共用同一套逻辑——
  /// 复制一份全屏编辑器出来维护，是这套代码里最容易腐烂的做法。
  final bool fullScreen;

  /// 底部卡片是否自绘一层 BackdropFilter。外层弹层（如首页遮罩）已经做了
  /// 全屏毛玻璃时关掉，避免叠加两层 Gaussian Blur 造成键盘动画掉帧。
  final bool backdropBlur;

  @override
  State<NoteEditor> createState() => _NoteEditorState();
}

class _NoteEditorState extends State<NoteEditor> with WidgetsBindingObserver {
  static final RegExp _markdownImageRegex = RegExp(r'!\[(.*?)\]\((.*?)\)');
  static final RegExp _visualPrefixRegex = RegExp(r'^(\s*)(☐ |☑ |• |│ )');
  static final RegExp _leadingWhitespaceRegex = RegExp(r'^\s*');
  static final RegExp _todoLinePrefixRegex = RegExp(r'^(\s*)(?:☐|☑) ');

  late MemoEditingController _textController;
  final ScrollController _scrollController = ScrollController();
  final ImagePicker _imagePicker = ImagePicker();
  final FocusNode _textFocusNode = FocusNode();
  final GlobalKey _textFieldKey = GlobalKey();
  TextSelection? _lastUsableSelection;

  // 单行文本的估计高度
  final double _singleLineHeight = 22; // 字体大小 * 行高

  // 最大显示的行数
  final int _maxLines = 10;

  // 文本内容行数（用 Notifier 驱动，避免输入路径 setState 整页重建）
  final ValueNotifier<int> _lineCountNotifier = ValueNotifier<int>(1);
  String? _lastLineCountText;

  // 添加一个标志来防止多次保存
  bool _isSaving = false;

  // 关闭流程防重入：点空白和点关闭按钮可能同时触发，避免连 pop 两次
  bool _isClosingEditor = false;

  /// 键盘弹出 / 收起时的高度过渡时长，与卡片位移的 AnimatedPadding 保持一致。
  static const Duration _keyboardResizeDuration = Duration(milliseconds: 180);

  /// 当前卡片高度的动画时长。
  ///
  /// 只在键盘弹起 / 收起的窗口期给 180ms：这段时间里卡片底边在平滑移动，高度
  /// 必须跟着一起过渡，否则顶部先瞬跳一下。其余时刻保持 0——打字时行数变化很密，
  /// 每次都重启动画的话高度永远追不上内容，文字会被裁。
  Duration _heightTransitionDuration = Duration.zero;
  Timer? _keyboardResizeReset;

  // 是否显示更多选项
  bool _showingMoreOptions = false;

  /// 全屏编辑：图片区是否已展开。默认只露一行九宫格（正文永远可见），
  /// 上滑展开看全部、下滑收起；卡片新建模式没有这个两态。
  bool _imageSectionExpanded = false;

  // 🚀 标志：是否已成功保存笔记（用于判断是否需要保存草稿）
  bool _hasSuccessfullySaved = false;

  // ✨ AI 功能相关
  final AIEnhancedService _aiService = AIEnhancedService();
  bool _isAIProcessing = false;
  bool _showingAIOptions = false;

  // 🚀 标志：是否是新建笔记（用于判断是否需要保存/加载草稿）
  late bool _isNewNote;
  String _initialSavedContent = '';

  // ── 草稿暂存 ─────────────────────────────────────────────────────────
  // 误触空白、系统返回、切后台都可能让编辑器消失，内容靠草稿兜住。
  final DraftService _draftService = DraftService();
  Timer? _draftDebounce;

  // ── 编辑历史快照 ─────────────────────────────────────────────────────
  // 保存前存「保存前的内容」，编辑中每 5 分钟存一次改动，防崩溃丢版本。
  Timer? _snapshotTimer;

  /// 上一份快照的内容，用来在编辑器侧挡掉重复快照（DB 侧也有一层去重）。
  String? _lastSnapshotContent;

  /// 编辑已有笔记时自动恢复了草稿，这里存恢复前的笔记原文，供「撤销」回退。
  /// 非空也代表草稿槽位里压着一条不该被随手清掉的草稿。
  String? _draftRevertContent;

  /// 「已恢复上次未保存的草稿」提示条是否还挂着。
  bool _showDraftRecovered = false;

  String get _draftId => widget.currentNoteId ?? DraftService.newNoteDraftId;

  // 添加图片列表和Markdown代码
  List<_ImageItem> _imageList = [];
  List<String> _mdCodes = [];
  List<int?> _imageAnchors = [];

  /// 图片与视频互斥：有视频时不再走九宫格，也不再允许加图片。
  bool get _hasVideo => _imageList.any((item) => item.isVideo);

  /// 九宫格自己的滚动控制器：拖动时要把指针的全局坐标换算回网格内容坐标，
  /// 换算里得把已滚动的距离加回去。
  final ScrollController _imageGridScrollController = ScrollController();

  /// 用 [GlobalKey] 取九宫格 viewport 的 RenderBox 做坐标换算。
  final GlobalKey _imageGridKey = GlobalKey();

  /// 九宫格拖动排序的实时状态：正在拖的那张的原始下标、指针当前压住的格子。
  ///
  /// 没用 `DragTarget` 判定：格子让位后位置会变，「指针不动但命中的格子变了」
  /// 会让 DragTarget 反复进出、让位动画来回抽搐。改成直接从指针坐标反算格子。
  int? _dragSourceIndex;
  int? _dragHoverIndex;

  String _lastTextForImageAnchors = '';
  bool _suppressImageAnchorSync = false;

  // 语音识别相关
  final SpeechService _speechService = SpeechService();
  bool _isSpeechListening = false;
  String _partialSpeechText = '';

  // 本地语音输入（1.1.158）：离线可用，引擎通过 LocalVoiceInputService.sharedFor 全局复用。
  VoiceInputController? _voiceInputController;
  bool _isLocalSpeechListening = false;
  int _localSpeechStartToken = 0;

  /// 正在加载模型/申请权限/启动录音（还没真正开始录）。
  bool _isLocalSpeechPreparing = false;

  /// 已点停止，正在等识别收尾与写盘。
  bool _isLocalSpeechFinishing = false;

  /// 最近 5 次采集到的音量电平（0..1），用 ValueNotifier 局部刷新底部声波条，
  /// 避免 ~30Hz 音频回调触发整个编辑器 setState 重建。
  final ValueNotifier<List<double>> _localWaveLevelsNotifier =
      ValueNotifier<List<double>>(const <double>[0, 0, 0, 0, 0]);

  /// 实时转写原地出字的锚点与长度（记录在正文光标处实时更新的片段）。
  int? _liveDictationStart;
  int _liveDictationLength = 0;

  /// 语音录制计时器与已录制秒数（局部刷新，不触发整页重建）。
  Timer? _voiceElapsedTimer;
  final ValueNotifier<int> _voiceElapsedSecondsNotifier = ValueNotifier<int>(0);

  /// 语音相关 UI 是否处于激活态（准备/聆听/收尾任一段都算）。
  bool get _isSpeechUiActive =>
      _isSpeechListening || _isLocalSpeechPreparing || _isLocalSpeechFinishing;

  /// 本次编辑里已确认、待随笔记保存的录音草稿。
  final List<VoiceInputDraft> _pendingRecordings = [];

  /// 是否走本地识别：开了本地开关且没有走讯飞在线模式。
  bool get _useLocalSpeech =>
      Provider.of<AppProvider>(context, listen: false)
          .appConfig
          .localSpeechEnabled &&
      !Provider.of<AppProvider>(context, listen: false)
          .appConfig
          .iflytekSpeechInputEnabled;

  /// 启动锁当前是否上着。没装 AppLockController 的测试/场景下视为没锁。
  bool get _isAppLocked {
    try {
      return Provider.of<AppLockController>(context, listen: false).locked;
    } on ProviderNotFoundException {
      return false;
    }
  }

  // 🚀 标签自动补全相关
  OverlayEntry? _tagSuggestionOverlay;
  List<String> _tagSuggestions = const <String>[];
  Object? _cachedRankedTagsSource;
  List<String>? _cachedRankedTags;
  int _tagStartPosition = 0;
  final LayerLink _textFieldLayerLink = LayerLink(); // 用于跟踪光标位置
  Offset? _bodyPointerDownPos;

  String _loadVisualContent(String markdown) {
    final imageItems = <_ImageItem>[];
    final markdownCodes = <String>[];
    final markdownAnchors = <int>[];
    final imageAnchors = <int?>[];
    final body = StringBuffer();
    var cursor = 0;

    for (final match in _markdownImageRegex.allMatches(markdown)) {
      final alt =
          match.group(1) ?? (AppLocalizationsSimple.of(context)?.image ?? '图片');
      final imagePath = match.group(2) ?? '';
      final fullMatch = match.group(0) ?? '';

      if (imagePath.isEmpty || fullMatch.isEmpty) {
        continue;
      }

      body.write(markdown.substring(cursor, match.start));
      imageItems.add(
        _ImageItem(
          path: imagePath,
          alt: alt,
          isVideo: MediaPaths.isVideoMarkdown(path: imagePath, alt: alt),
        ),
      );
      markdownCodes.add(fullMatch);
      markdownAnchors.add(body.length);
      cursor = match.end;
    }
    body.write(markdown.substring(cursor));
    final bodyText = body.toString();

    // 图片从 markdown 里抠出来后，原本用来分隔「正文/图片/图片」的换行全都留
    // 在了正文尾部 —— N 张尾随图就是 N 个空行，光标下面挂着一大片空白。这里把
    // 正文尾部空白裁掉；裁剪线之后的图片锚点清成 null，让它们走「尾随图」，
    // 保存时统一由一个换行接回图片块，内容往返保持稳定。
    final trimmedBody = bodyText.trimRight();
    final cutIndex = trimmedBody.length;

    for (var i = 0; i < markdownAnchors.length; i++) {
      final rawAnchor = markdownAnchors[i];
      if (rawAnchor > cutIndex) {
        imageAnchors.add(null);
      } else {
        imageAnchors.add(
          MemoMarkdownEditingCodec.decode(bodyText.substring(0, rawAnchor))
              .text
              .length,
        );
      }
    }

    _imageList = imageItems;
    _mdCodes = markdownCodes;
    _imageAnchors = imageAnchors;
    return trimmedBody;
  }

  // 更新内容行数（只更新 Notifier，不触发整页 setState；全屏模式不需要按行数算高度）
  void _updateLineCount() {
    if (widget.fullScreen) {
      return;
    }
    final text = _textController.text;
    if (_lastLineCountText == text) {
      return;
    }
    _lastLineCountText = text;
    var nextCount = 1;
    for (var i = 0; i < text.length; i++) {
      if (text.codeUnitAt(i) == 0x0A) {
        nextCount++;
      }
    }
    if (_lineCountNotifier.value != nextCount) {
      _lineCountNotifier.value = nextCount;
    }
  }

  void _syncImageAnchorsForTextChange() {
    if (_suppressImageAnchorSync) {
      return;
    }

    final nextText = _textController.text;
    if (nextText == _lastTextForImageAnchors) {
      return;
    }

    _imageAnchors = shiftImageOffsets(
      offsets: _imageAnchors,
      previousText: _lastTextForImageAnchors,
      currentText: nextText,
    );
    _lastTextForImageAnchors = nextText;
  }

  // 🚀 检测标签输入
  //
  // 「光标是否在 #标签里」和候选排序都是纯字符串逻辑，见
  // utils/tag_input_helper.dart；这里只负责取数据与挂 Overlay。
  void _detectTagInput() {
    final tagContext = detectTagPrefix(
      text: _textController.text,
      cursorPosition: _textController.selection.baseOffset,
    );
    if (tagContext == null) {
      _hideTagSuggestions();
      return;
    }

    final appProvider = Provider.of<AppProvider>(context, listen: false);
    final notes = appProvider.notes;
    // 候选按「最近 + 最常用」排，按 notes 引用缓存结果，避免输入标签每个字符都全量扫描重排。
    List<String> allTags;
    if (identical(_cachedRankedTagsSource, notes) &&
        _cachedRankedTags != null) {
      allTags = _cachedRankedTags!;
    } else {
      allTags = rankTagsByUsage(
        notes: notes.map(
          (note) => (tags: note.tags, updatedAt: note.updatedAt),
        ),
      );
      _cachedRankedTagsSource = notes;
      _cachedRankedTags = allTags;
    }

    final suggestions = rankTagSuggestions(
      allTags: allTags,
      prefix: tagContext.prefix,
    );

    if (suggestions.isNotEmpty) {
      _tagStartPosition = tagContext.start;
      _showTagSuggestions(suggestions);
    } else {
      _hideTagSuggestions();
    }
  }

  // 🚀 显示标签建议（参考VSCode自动补全、IDE风格）
  void _showTagSuggestions(List<String> suggestions) {
    // 如果没有建议，隐藏并返回
    if (suggestions.isEmpty) {
      _hideTagSuggestions();
      return;
    }

    // 🎯 显示最多8个建议，横向滚动；复用同一条 OverlayEntry 避免每次按键移除再重插
    _tagSuggestions = suggestions.take(8).toList(growable: false);
    if (_tagSuggestionOverlay != null) {
      _tagSuggestionOverlay!.markNeedsBuild();
      return;
    }

    // 🎨 参考小红书/抖音 - 紧凑的标签卡片，在工具栏上方
    _tagSuggestionOverlay = OverlayEntry(
      builder: (overlayContext) {
        final isDarkMode =
            Theme.of(overlayContext).brightness == Brightness.dark;
        final displaySuggestions = _tagSuggestions;
        return Positioned(
          left: 0,
          right: 0,
          bottom:
              MediaQuery.viewInsetsOf(overlayContext).bottom + 50, // 在工具栏正上方
          child: Material(
            color: Colors.transparent,
            child: Container(
              height: 36, // 更小巧
              margin: const EdgeInsets.symmetric(horizontal: 8),
              decoration: BoxDecoration(
                color: isDarkMode
                    ? const Color(0xFF2C2C2E).withValues(alpha: 0.95)
                    : Colors.white.withValues(alpha: 0.95),
                borderRadius: BorderRadius.circular(8),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(
                      alpha: isDarkMode ? 0.3 : 0.06,
                    ),
                    blurRadius: 8,
                    offset: const Offset(0, -1),
                  ),
                ],
              ),
              child: ListView.separated(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                scrollDirection: Axis.horizontal, // 横向滚动
                itemCount: displaySuggestions.length,
                separatorBuilder: (context, index) => const SizedBox(width: 6),
                itemBuilder: (context, index) {
                  final tag = displaySuggestions[index];
                  return InkWell(
                    onTap: () => _insertTag(tag),
                    borderRadius: BorderRadius.circular(6),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 4,
                      ),
                      decoration: BoxDecoration(
                        color: AppTheme.primaryColor.withValues(alpha: 0.08),
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(
                          color: AppTheme.primaryColor.withValues(alpha: 0.15),
                          width: 0.5,
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          // 话题图标
                          const Text(
                            '#',
                            style: TextStyle(
                              fontSize: 13,
                              color: AppTheme.primaryColor,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(width: 4),
                          // 标签文字
                          Text(
                            tag,
                            style: TextStyle(
                              fontSize: 13,
                              color: isDarkMode
                                  ? Colors.white.withValues(alpha: 0.9)
                                  : Colors.black87,
                              fontWeight: FontWeight.w400,
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
        );
      },
    );

    Overlay.of(context).insert(_tagSuggestionOverlay!);
  }

  // 🚀 隐藏标签建议
  void _hideTagSuggestions() {
    _tagSuggestions = const <String>[];
    _tagSuggestionOverlay?.remove();
    _tagSuggestionOverlay = null;
  }

  // 🚀 插入选中的标签
  void _insertTag(String tag) {
    final result = applyTagInsertion(
      text: _textController.text,
      cursorPosition: _textController.selection.baseOffset,
      tagStart: _tagStartPosition,
      tag: tag,
    );

    _textController.value = TextEditingValue(
      text: result.text,
      selection: TextSelection.collapsed(offset: result.cursor),
    );

    _hideTagSuggestions();
  }

  // 🚀 草稿暂存：输入停顿 800ms 后自动落盘。
  // 编辑器被点空白/返回键/切后台/被系统回收时，内容都还能找回来。
  void _scheduleDraftSave() {
    _draftDebounce?.cancel();
    _draftDebounce = Timer(const Duration(milliseconds: 800), () {
      unawaited(_saveDraft());
    });
  }

  Future<void> _saveDraft() async {
    if (_hasSuccessfullySaved) {
      return;
    }
    // 仅编码一次最终内容：同时判断是否有未保存改动，避免重复跑 Markdown 编码。
    final content = _prepareFinalContent();
    if ((content.isEmpty && _initialSavedContent.isEmpty) ||
        content == _initialSavedContent) {
      return;
    }
    if (content.trim().isEmpty) {
      return;
    }
    await _draftService.save(
      draftId: _draftId,
      noteId: widget.currentNoteId,
      content: content,
    );
    if (kDebugMode) {
      debugPrint(
        '📝 草稿已保存($_draftId): '
        '${content.substring(0, math.min(50, content.length))}...',
      );
    }
  }

  Future<NoteDraft?> _loadDraft() => _draftService.load(_draftId);

  // 🚀 清除草稿（成功保存笔记后调用）
  Future<void> _clearDraft() async {
    _draftDebounce?.cancel();
    await _draftService.clear(_draftId);
    if (kDebugMode) {
      debugPrint('🗑️ 草稿已清除');
    }
  }

  /// 把草稿内容写回编辑器（连同图片一起重建）。
  ///
  /// [originalContent] 是恢复前的笔记原文，撤销时要用；新建笔记没有原文，留空。
  void _restoreDraftContent(String content, {String? originalContent}) {
    setState(() {
      final draftBody = _loadVisualContent(content);
      _suppressImageAnchorSync = true;
      try {
        _textController.setMarkdown(draftBody);
      } finally {
        _suppressImageAnchorSync = false;
      }
      _lastTextForImageAnchors = _textController.text;
      _initialSavedContent = originalContent ?? '';
      _updateLineCount();
    });
    _focusEditorAfterOpen();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    // 切后台 / 被系统回收前立刻落盘，不等 debounce
    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      _draftDebounce?.cancel();
      unawaited(_saveDraft());
    }
  }

  @override
  void initState() {
    super.initState();
    final initialMarkdown = widget.initialContent ?? '';
    final initialBody = _loadVisualContent(initialMarkdown);
    _textController = MemoEditingController(
      markdown: initialBody,
      referenceTitles: widget.referenceTitles,
    );
    _lastTextForImageAnchors = _textController.text;
    _initialSavedContent = _prepareFinalContent();

    // 编辑已有笔记时挂一个定时快照（新笔记没有 id，存了也没法挂靠）
    if (widget.currentNoteId != null && widget.currentNoteId!.isNotEmpty) {
      _snapshotTimer = Timer.periodic(
        NoteEditHistoryService.midEditInterval,
        (_) => _snapshotMidEdit(),
      );
    }

    // 🚀 判断是否是新建笔记（initialContent为空）
    _isNewNote =
        widget.initialContent == null || widget.initialContent!.isEmpty;

    // 草稿恢复：
    //   · 新建笔记 → 直接恢复（用户本来就是从空白开始写）
    //   · 编辑已有笔记 → 也直接恢复，但顶部给一条「已恢复」提示 + 撤销
    //
    // 以前编辑已有笔记只弹提示、等用户点「恢复」。可是提示很容易被忽略，
    // 用户直接在原文上接着写，输入停顿 800ms 的自动暂存就会把带图片的草稿
    // 整条盖掉 —— 表现就是「明明说保存了草稿，图却没留下」。
    _loadDraft().then((draft) {
      if (!mounted || draft == null || draft.content.trim().isEmpty) {
        return;
      }
      if (_isNewNote) {
        _restoreDraftContent(draft.content);
        return;
      }
      final original = _initialSavedContent;
      if (draft.content.trim() == original.trim()) {
        return;
      }
      _restoreDraftContent(draft.content, originalContent: original);
      setState(() {
        _draftRevertContent = original;
        _showDraftRecovered = true;
      });
    });

    WidgetsBinding.instance.addObserver(this);

    // 初始化内容行数
    _updateLineCount();

    _focusEditorAfterOpen();
    if (widget.startWithSpeech && _speechEnabled) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        Future<void>.delayed(const Duration(milliseconds: 320), () {
          // 启动锁未解开时不自动开麦：只保留「待录音」的意图，解锁后由用户
          // 自己点麦克风确认（外部入口不得绕过可见页面自行打开麦克风）。
          if (mounted && !_isSpeechListening && !_isAppLocked) {
            _toggleSpeechRecognition();
          }
        });
      });
    }

    // 监听输入变化，更新保存按钮状态和行数
    _textController.addListener(() {
      _preserveCurrentSelection();
      _syncImageAnchorsForTextChange();
      _updateLineCount();

      // 🚀 输入停顿后自动暂存草稿
      _scheduleDraftSave();

      // 🚀 检测标签输入并显示建议
      _detectTagInput();
    });
  }

  /// 键盘高度变化时，让卡片高度与位移同步过渡一程。
  ///
  /// 只在 metrics 变化后的窗口期打开动画：这段时间里卡片底边正被
  /// AnimatedPadding 平滑推着走，高度若还是瞬变，顶部会先跳一下、图片区像被
  /// 扯了一把。窗口过了就恢复瞬变，打字时的行数变化才不会拖后腿。
  @override
  void didChangeMetrics() {
    if (!mounted) {
      return;
    }
    _keyboardResizeReset?.cancel();
    setState(() => _heightTransitionDuration = _keyboardResizeDuration);
    _keyboardResizeReset = Timer(
      _keyboardResizeDuration + const Duration(milliseconds: 80),
      () {
        if (mounted) {
          setState(() => _heightTransitionDuration = Duration.zero);
        }
      },
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _keyboardResizeReset?.cancel();
    _snapshotTimer?.cancel();
    // 编辑器被关掉时兜底再存一次草稿（成功保存过、或本来就没改动的不存）
    _draftDebounce?.cancel();
    if (!_hasSuccessfullySaved && _hasUnsavedChanges) {
      unawaited(_saveDraft());
    }

    // 🚀 清理标签建议overlay
    _tagSuggestionOverlay?.remove();
    _tagSuggestionOverlay = null;

    // 🔥 确保停止语音识别，释放麦克风资源
    _speechWatchdog?.cancel();
    _voiceElapsedTimer?.cancel();
    _voiceElapsedTimer = null;
    if (_isSpeechListening) {
      _speechService.stopListening();
    }
    // 本地语音输入：结束本次会话，保留全局缓存的 ONNX 引擎以便下次秒开。
    if (_voiceInputController != null) {
      _voiceInputController!.removeListener(_onLocalVoiceChanged);
      unawaited(_voiceInputController!.cancel());
      _voiceInputController = null;
    }

    _textController.dispose();
    _lineCountNotifier.dispose();
    _localWaveLevelsNotifier.dispose();
    _voiceElapsedSecondsNotifier.dispose();
    _textFocusNode.dispose();
    _scrollController.dispose();
    _imageGridScrollController.dispose();
    super.dispose();
  }

  // 从设备选择图片并插入（支持多选）
  Future<void> _pickImage() async {
    if (_hasVideo) {
      SnackBarUtils.showError(context, '图片和视频只能选一种，请先删除已选视频');
      return;
    }
    try {
      final pickedFiles = await _imagePicker.pickMultiImage();
      if (!mounted) {
        return;
      }

      if (pickedFiles.isNotEmpty) {
        final newImages = <_ImageItem>[];
        final newMdCodes = <String>[];

        // 1. 立即保存到本地并显示，提供即时响应
        for (final pickedFile in pickedFiles) {
          await _saveImageLocally(pickedFile, newImages, newMdCodes);
          if (!mounted) {
            return;
          }
        }

        // 2. 立即更新UI，让用户看到图片
        setState(() {
          _imageList.addAll(newImages);
          _mdCodes.addAll(newMdCodes);
          _imageAnchors.addAll(List<int?>.filled(newImages.length, null));
        });

        // 移除成功通知，减少干扰用户体验
      }
    } on Object catch (e) {
      if (kDebugMode) {
        debugPrint('选择图片失败: $e');
      }
      SnackBarUtils.showError(
        context,
        AppLocalizationsSimple.of(context)?.selectImageFailed ?? '选择图片失败',
      );
    }
  }

  /// 选择一段视频。
  ///
  /// 与图片互斥，且一条笔记只放一个：视频塞满九宫格没有任何意义，翻页也是
  /// 一张张静图，不如限制成「一条笔记一段视频」。
  Future<void> _pickVideo() async {
    if (_hasVideo) {
      SnackBarUtils.showError(context, '一条笔记只能放一个视频');
      return;
    }
    if (_imageList.isNotEmpty) {
      SnackBarUtils.showError(context, '图片和视频只能选一种，请先删除已选图片');
      return;
    }

    try {
      final picked = await _imagePicker.pickVideo(source: ImageSource.gallery);
      if (picked == null || !mounted) {
        return;
      }

      final newItems = <_ImageItem>[];
      final newMdCodes = <String>[];
      await _saveVideoLocally(picked, newItems, newMdCodes);
      if (!mounted || newItems.isEmpty) {
        return;
      }

      setState(() {
        _imageList.addAll(newItems);
        _mdCodes.addAll(newMdCodes);
        _imageAnchors.addAll(List<int?>.filled(newItems.length, null));
      });
    } on Object catch (e) {
      if (kDebugMode) {
        debugPrint('选择视频失败: $e');
      }
      if (mounted) {
        SnackBarUtils.showError(context, '选择视频失败');
      }
    }
  }

  /// 视频落盘，命名 `video_<毫秒>.<ext>`，与图片同目录，随后生成首帧缩略图。
  Future<void> _saveVideoLocally(
    XFile pickedFile,
    List<_ImageItem> newItems,
    List<String> newMdCodes,
  ) async {
    final appDir = await getAppDataDirectory();
    final imagesDir = Directory('${appDir.path}/images');
    if (!await imagesDir.exists()) {
      await imagesDir.create(recursive: true);
    }

    final timestamp = DateTime.now().millisecondsSinceEpoch;
    final ext = path.extension(pickedFile.path).toLowerCase();
    final fileName = 'video_$timestamp${ext.isEmpty ? '.mp4' : ext}';
    final localPath = '${imagesDir.path}/$fileName';
    final target = File(localPath);
    try {
      // copy 是流式的：几十 MB 的视频不会一次性读进内存
      await File(pickedFile.path).copy(localPath);
    } on Object {
      // 少数机型的相册返回非文件路径（content://），退回按字节写
      await target.writeAsBytes(await pickedFile.readAsBytes(), flush: true);
    }

    final size = await target.length();
    unawaited(ThumbCache.instance.ensure(localPath));

    newItems.add(
      _ImageItem(
        path: toLocalFileUri(localPath),
        alt: MediaPaths.videoAlt,
        isVideo: true,
        sizeBytes: size,
      ),
    );
    newMdCodes.add('![${MediaPaths.videoAlt}](${toLocalFileUri(localPath)})');
  }

  static String _formatBytes(int bytes) {
    if (bytes >= 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)}MB';
    }
    if (bytes >= 1024) {
      return '${(bytes / 1024).round()}KB';
    }
    return '$bytes B';
  }

  // 保存图片到本地的辅助方法
  Future<void> _saveImageLocally(
    XFile pickedFile,
    List<_ImageItem> newImages,
    List<String> newMdCodes,
  ) async {
    // 获取应用文档目录
    final appDir = await getAppDataDirectory();
    final imagesDir = Directory('${appDir.path}/images');

    // 确保图片目录存在
    if (!await imagesDir.exists()) {
      await imagesDir.create(recursive: true);
    }

    final timestamp = DateTime.now().millisecondsSinceEpoch;
    final ext = path.extension(pickedFile.path).isNotEmpty
        ? path.extension(pickedFile.path)
        : '.jpg';
    final fileName = 'image_$timestamp$ext';
    final localImagePath = '${imagesDir.path}/$fileName';

    // 用 readAsBytes() 兼容 Android content URI（部分 OEM 如 vivo/iQOO 返回的不是文件路径）
    var bytes = await pickedFile.readAsBytes();

    // Live 图（Motion Photo）仅可能嵌在 JPEG/HEIC/HEIF 照片尾部，PNG/WebP/GIF 跳过整图扫描。
    final lowerExt = ext.toLowerCase();
    final mayBeMotionPhoto = lowerExt == '.jpg' ||
        lowerExt == '.jpeg' ||
        lowerExt == '.heic' ||
        lowerExt == '.heif';
    final motionPhoto =
        mayBeMotionPhoto ? LivePhotoUtils.extractMotionPhoto(bytes) : null;
    if (motionPhoto != null) {
      try {
        await File(
          LivePhotoUtils.videoPathFor(localImagePath),
        ).writeAsBytes(motionPhoto.videoBytes, flush: true);
        LivePhotoUtils.markLiveVideo(localImagePath, exists: true);
        // 零拷贝切片视图，避免再分配一份完整静态照片字节数组
        bytes = Uint8List.sublistView(bytes, 0, motionPhoto.imageLength);
      } on Object catch (e) {
        debugPrint('保存 Live 图视频片段失败: $e');
      }
    }

    await File(localImagePath).writeAsBytes(bytes);
    // 插入这一刻顺手生成缩略图：之后每次进列表、详情、编辑器都省掉原图解码，
    // 不用等后台补齐，也不会出现「刚插的图在首页还是慢」的落差。
    unawaited(ThumbCache.instance.ensure(localImagePath));
    if (!mounted) {
      return;
    }

    // 添加到列表
    final mdCode = '![图片](${toLocalFileUri(localImagePath)})';
    newImages.add(
      _ImageItem(
        path: toLocalFileUri(localImagePath),
        alt: AppLocalizationsSimple.of(context)?.image ?? '图片',
      ),
    );
    newMdCodes.add(mdCode);
  }

  /// 用于保存笔记前的最终内容准备。
  ///
  /// 出口统一砍掉正文尾部的空白：换行在正文里只有"分段"这一个语义，末尾
  /// 多出来的空行没有任何作用，却会原样落到数据库 —— 再次打开编辑器时光标
  /// 下方挂着一大片空行，复制出去也带着。内部空行保持不动。
  String _prepareFinalContent() {
    final content = _buildFinalContent();
    return content.trim().isEmpty ? '' : content.trimRight();
  }

  String _buildFinalContent() {
    final bodyText = _textController.text;
    if (_imageList.isEmpty) {
      final bodyMarkdown = _textController.toMarkdown();
      return bodyMarkdown.trim().isEmpty ? '' : bodyMarkdown;
    }

    // 尾部空白只属于「正文和图片块之间的分隔」，一个换行就够——之前这里原样
    // 保留正文尾部的空行，图片块一追加，两三个空行就变成内部空行永久落库。
    final trimmedBody = bodyText.trimRight();

    final anchoredImages = <NoteImageAnchor>[];
    final trailingImages = <String>[];
    for (var i = 0; i < _imageList.length; i++) {
      final img = _imageList[i];
      final mdCode =
          i < _mdCodes.length ? _mdCodes[i] : '![${img.alt}](${img.path})';
      final anchor = i < _imageAnchors.length ? _imageAnchors[i] : null;
      if (anchor == null || anchor > trimmedBody.length) {
        trailingImages.add(mdCode);
      } else {
        anchoredImages.add(
          NoteImageAnchor(
            offset: anchor.clamp(0, trimmedBody.length),
            markdown: mdCode,
            order: i,
          ),
        );
      }
    }

    anchoredImages.sort((a, b) {
      final offsetCompare = a.offset.compareTo(b.offset);
      return offsetCompare != 0 ? offsetCompare : a.order.compareTo(b.order);
    });

    final buffer = StringBuffer();
    var cursor = 0;
    for (final image in anchoredImages) {
      buffer
        ..write(trimmedBody.substring(cursor, image.offset))
        ..write(image.markdown);
      cursor = image.offset;
    }
    buffer.write(trimmedBody.substring(cursor));

    if (trailingImages.isNotEmpty) {
      // 已裁剪过的正文不会以换行结尾；只有确实有正文时才补一个分隔换行。
      if (trimmedBody.isNotEmpty) {
        buffer.write('\n');
      }
      for (final imageMarkdown in trailingImages) {
        buffer.writeln(imageMarkdown);
      }
    }

    final finalContent = MemoMarkdownEditingCodec.encode(
      buffer.toString(),
      _rangesWithImages(images: anchoredImages),
    );
    return finalContent.trim().isEmpty ? '' : finalContent;
  }

  /// 把内容写入编辑历史；空内容或与上一份快照相同则跳过。
  Future<void> _snapshotHistory(String content) async {
    final noteId = widget.currentNoteId;
    if (noteId == null || noteId.isEmpty) {
      return;
    }
    if (content.isEmpty || content == _lastSnapshotContent) {
      return;
    }
    _lastSnapshotContent = content;
    await NoteEditHistoryService.instance
        .addSnapshot(noteId: noteId, content: content);
  }

  /// 编辑中的定时快照：只在有未保存改动时落一份（仅编码一次正文）。
  void _snapshotMidEdit() {
    final content = _prepareFinalContent();
    if (content.isEmpty || content == _initialSavedContent) {
      return;
    }
    unawaited(_snapshotHistory(content));
  }

  Future<void> _saveNote() async {
    if (_isSaving) {
      return;
    }

    setState(() {
      _isSaving = true;
    });

    try {
      debugPrint('NoteEditor: 开始保存笔记...');

      final finalContent = _prepareFinalContent();

      if (finalContent.isEmpty && _imageList.isEmpty) {
        return;
      }

      // 版本分界线：这次保存成功后编辑器就关闭，把保存前的内容留档
      await _snapshotHistory(_initialSavedContent);

      // onSave 可能返回新建笔记的 id（home_screen 的 createNote 返回 Note.id）。
      final saved = await widget.onSave(finalContent);
      final savedNoteId =
          saved is String && saved.isNotEmpty ? saved : widget.currentNoteId;
      await _bindPendingRecordings(savedNoteId);
      await _clearDraft();
      _hasSuccessfullySaved = true;

      if (!mounted) {
        return;
      }
      try {
        Navigator.pop(context);
        debugPrint('NoteEditor: 编辑器已关闭');
      } on Object catch (e) {
        debugPrint('NoteEditor: 关闭编辑器失败: $e');
      }
    } on Object catch (e) {
      debugPrint('NoteEditor: 保存笔记时出错: $e');
      if (mounted) {
        SnackBarUtils.showError(
          context,
          '${AppLocalizationsSimple.of(context)?.saveFailed ?? '保存失败'}: $e',
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _isSaving = false;
        });
      }
    }
  }

  /// 样式区间 → 最终 markdown 里的位置。
  ///
  /// 区间若横跨图片会在图片处断开（图片本身不吃样式），切段算法在
  /// `utils/note_image_anchor.dart` 的 `splitRangeByImages`。
  List<MemoStyleRange> _rangesWithImages({
    required List<NoteImageAnchor> images,
  }) {
    final sourceRanges = _textController.ranges;
    if (sourceRanges.isEmpty || images.isEmpty) {
      return sourceRanges;
    }

    final ranges = <MemoStyleRange>[];
    for (final range in sourceRanges) {
      for (final segment in splitRangeByImages(
        rangeStart: range.start,
        rangeEnd: range.end,
        images: images,
      )) {
        ranges.add(range.copyWith(start: segment.start, end: segment.end));
      }
    }
    return ranges;
  }

  bool get _hasUnsavedChanges {
    final current = _prepareFinalContent();
    if (current.isEmpty && _initialSavedContent.isEmpty) {
      return false;
    }
    return current != _initialSavedContent;
  }

  /// 统一的「关闭编辑器」入口：点关闭按钮、点上方空白区域、系统返回键都走这里。
  ///
  /// 只要还有未保存的改动，就先落草稿再关闭 —— 误触退出最多多一条草稿，
  /// 不会出现「写了一半的内容直接没了」。
  Future<void> _requestCloseEditor() async {
    if (_isClosingEditor) {
      return;
    }
    _isClosingEditor = true;

    try {
      if (!_hasUnsavedChanges) {
        // 没有改动就不留草稿；但刚恢复出来的草稿（撤销前）、
        // 以及从草稿箱打开待继续编辑的草稿要保留
        if (_draftRevertContent == null && !widget.preserveDraftOnClose) {
          await _clearDraft();
        }
        if (mounted) {
          Navigator.pop(context);
        }
        return;
      }

      final messenger = ScaffoldMessenger.maybeOf(context);
      await _saveDraft();
      if (!mounted) {
        return;
      }
      Navigator.pop(context);
      messenger
        ?..hideCurrentSnackBar()
        ..showSnackBar(
          const SnackBar(
            content: Text('已保存草稿，下次打开这条笔记可恢复'),
            behavior: SnackBarBehavior.floating,
            duration: Duration(seconds: 3),
          ),
        );
    } on Object catch (error) {
      // 关闭失败时允许再次尝试，避免编辑器彻底关不掉
      _isClosingEditor = false;
      debugPrint('NoteEditor: 关闭编辑器失败 - $error');
    }
  }

  /// 提示条里点「撤销」：丢掉这份草稿，正文退回笔记原文。
  Future<void> _revertDraftRecovery() async {
    final original = _draftRevertContent;
    if (original == null) {
      return;
    }
    setState(() {
      final body = _loadVisualContent(original);
      _suppressImageAnchorSync = true;
      try {
        _textController.setMarkdown(body);
      } finally {
        _suppressImageAnchorSync = false;
      }
      _lastTextForImageAnchors = _textController.text;
      _initialSavedContent = original;
      _draftRevertContent = null;
      _showDraftRecovered = false;
      _updateLineCount();
    });
    await _draftService.clear(_draftId);
  }

  /// 提示条里点「知道了」：只收掉提示，草稿已经恢复进编辑器，不动内容。
  void _dismissDraftRecovered() {
    setState(() => _showDraftRecovered = false);
  }

  /// 「发现未保存草稿」提示条。
  Widget _buildDraftBanner({
    required Color accentColor,
    required Color textColor,
    required Color secondaryTextColor,
  }) =>
      Container(
        margin: const EdgeInsets.fromLTRB(12, 4, 12, 4),
        padding: const EdgeInsets.only(left: 12, right: 4),
        decoration: BoxDecoration(
          color: accentColor.withValues(alpha: 0.08),
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: accentColor.withValues(alpha: 0.25)),
        ),
        child: Row(
          children: [
            Icon(Icons.history, size: 16, color: accentColor),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                '已恢复上次未保存的草稿',
                style: TextStyle(fontSize: 12, color: textColor),
              ),
            ),
            TextButton(
              onPressed: _dismissDraftRecovered,
              style: TextButton.styleFrom(
                minimumSize: const Size(0, 34),
                padding: const EdgeInsets.symmetric(horizontal: 8),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              child: Text(
                '知道了',
                style: TextStyle(fontSize: 12, color: secondaryTextColor),
              ),
            ),
            TextButton(
              onPressed: _revertDraftRecovery,
              style: TextButton.styleFrom(
                minimumSize: const Size(0, 34),
                padding: const EdgeInsets.symmetric(horizontal: 8),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              child: Text(
                '撤销',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: accentColor,
                ),
              ),
            ),
          ],
        ),
      );

  @override
  Widget build(BuildContext context) {
    // 行数变化只重建编辑器子树，不再经 setState 触发整页重建
    // 系统返回键 / 手势返回也走统一的关闭逻辑（先落草稿再关），
    // 否则 showModalBottomSheet 会直接 pop，内容来不及保存。
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, result) {
        if (didPop) {
          return;
        }
        unawaited(_requestCloseEditor());
      },
      child: ValueListenableBuilder<int>(
        valueListenable: _lineCountNotifier,
        builder: (context, lineCount, _) => _buildEditor(context, lineCount),
      ),
    );
  }

  /// 全屏编辑的顶部栏：左「取消」、中标题、右「完成」。
  ///
  /// 「完成」先收键盘再保存：键盘收起有 180ms 的位移动画，保存失败时要弹
  /// 提示，不收键盘两个动画会打架；保存成功后编辑器 pop，正好退回上面那层
  /// 详情页，详情页监听到返回就刷新成编辑后的内容。
  Widget _buildFullScreenHeader(
    BuildContext context, {
    required Color textColor,
    required Color secondaryTextColor,
    required Color accentColor,
    required Color dividerColor,
  }) {
    final l10n = AppLocalizationsSimple.of(context);
    return Container(
      height: _fullScreenHeaderHeight,
      padding: const EdgeInsets.symmetric(horizontal: 4),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: dividerColor, width: 0.5)),
      ),
      child: Row(
        children: [
          Expanded(
            child: Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                onPressed: _isSaving ? null : _requestCloseEditor,
                style: TextButton.styleFrom(
                  foregroundColor: secondaryTextColor,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                ),
                child: Text(l10n?.cancel ?? '取消'),
              ),
            ),
          ),
          Expanded(
            flex: 2,
            child: Text(
              l10n?.editNote ?? '编辑笔记',
              textAlign: TextAlign.center,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w600,
                color: textColor,
              ),
            ),
          ),
          Expanded(
            child: Align(
              alignment: Alignment.centerRight,
              child: TextButton(
                onPressed: _isSaving
                    ? null
                    : () {
                        _textFocusNode.unfocus();
                        unawaited(_saveNote());
                      },
                style: TextButton.styleFrom(
                  foregroundColor: accentColor,
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                ),
                child: Text(
                  l10n?.done ?? '完成',
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildEditor(BuildContext context, int lineCount) {
    // 获取屏幕尺寸
    final mediaQuery = MediaQuery.of(context);
    final screenSize = mediaQuery.size;

    // 基础编辑框高度 - 屏幕高度的35%或300像素，取较大值
    final baseEditorHeight = math.max(screenSize.height * 0.35, 300);

    // 计算编辑区域的自适应高度（根据行数）
    final contentHeight = math.min(
      lineCount * _singleLineHeight, // 根据行数计算高度
      _maxLines * _singleLineHeight, // 最大高度（10行）
    );

    // 底部工具栏高度
    const toolbarHeight = _editorToolbarHeight;
    final keyboardInset = mediaQuery.viewInsets.bottom;

    // 顶部指示器和内边距高度
    const topElementsHeight = 20.0;

    // 图片预览区域的目标高度：九宫格按行数自适应，屏幕放不下时内部滚动。
    // 卡片是全宽的（外层 Container 撑满），所以直接用屏宽换算格子边长。
    final imageTargetHeight = _imageGridContentHeight(screenSize.width);

    // 图片区是文字区的兄弟节点，卡片总高不变时它只能从 Expanded 的文字区里抢
    // 空间（选 1 张图就少 110），表现为「输入框变窄、多行文字被挡住」。所以有图
    // 时让卡片整体长高 imageTargetHeight，文字区维持原来的高度。
    final desiredEditorHeight = math.max(
      // 无图时等于 baseEditorHeight，视觉与改前逐像素一致
      baseEditorHeight + imageTargetHeight,
      contentHeight +
          toolbarHeight +
          topElementsHeight +
          imageTargetHeight +
          32,
    );

    // 上限要按「键盘上方的可用高度」算：卡片底部垫了 keyboardInset，用整屏
    // 高度做上限的话键盘弹出时卡片会顶到屏幕外，底部工具栏被裁掉。
    // 全屏模式要把状态栏与手势条一起让开：容器直接从屏幕顶边开始画，
    // 顶部「取消 / 编辑笔记 / 完成」会整个压在状态栏的时间和信号图标上
    // （真机上三个按钮点不到，也看不见）。卡片模式本来就贴着底部，
    // 只让键盘 inset 就够。
    final safeTop = widget.fullScreen ? mediaQuery.padding.top : 0.0;
    final safeBottom = widget.fullScreen ? mediaQuery.padding.bottom : 0.0;
    // 与拖拽手势回调共用同一口径（_fullscreenAvailableHeight），
    // 保证跟手高度与 build 算出的边界永远一致。
    final availableHeight = _fullscreenAvailableHeight(
      screenSize,
      widget.fullScreen ? mediaQuery.padding : EdgeInsets.zero,
      keyboardInset,
    );
    final editorHeight = widget.fullScreen
        ? availableHeight
        : math.min(desiredEditorHeight, availableHeight * 0.92);

    // 卡片高度被上面一句钳住时（图片多 + 键盘弹出几乎必然发生），图片区不能
    // 还按满格九宫格的高度长：卡片已经不再变高，多出来的空间只能从文字区抢，
    // 文字会被挤扁。这里让图片区主动让步——只显示能放下的**完整行**，其余靠
    // 内部滚动；给到 1.3 行会让第二行被裁掉一截，看起来像图片没加载完。
    // 全屏编辑的图片区：默认只露一行九宫格，正文不被动；上滑展开看全部。
    // 卡片新建模式保持原行为：按预算放下尽量多的整行，卡片随之长高。
    final imageSectionHeight = _hasVideo
        ? _videoSectionHeight
        : (_imageList.isEmpty
            ? 0.0
            : widget.fullScreen
                ? _fullscreenImageSectionHeight(
                    screenSize.width,
                    availableHeight,
                    toolbarHeight,
                  )
                : _imageGridFitHeight(
                    editorHeight - baseEditorHeight,
                    screenSize.width,
                  ));

    // 获取当前主题模式
    final isDarkMode = Theme.of(context).brightness == Brightness.dark;
    final backgroundColor = isDarkMode ? AppTheme.darkCardColor : Colors.white;
    final textColor =
        isDarkMode ? AppTheme.darkTextPrimaryColor : AppTheme.textPrimaryColor;
    final secondaryTextColor = isDarkMode
        ? (Colors.grey[600] ?? Colors.grey)
        : (Colors.grey[800] ?? Colors.grey);
    final iconColor =
        isDarkMode ? AppTheme.primaryLightColor : AppTheme.primaryColor;
    final dividerColor = isDarkMode
        ? Colors.grey[800] ?? Colors.grey.shade800
        : Colors.grey[200] ?? Colors.grey.shade200;
    final hintTextColor = isDarkMode ? Colors.grey[600] : Colors.grey[400];

    // 全屏与底部卡片只差一层「容器」：圆角、投影、玻璃在全屏下都没有意义，
    // 底色也必须是实色——下面没有首页可折射，半透明会透出 Material 的黑
    final cardRadius = widget.fullScreen
        ? BorderRadius.zero
        : const BorderRadius.only(
            topLeft: Radius.circular(20),
            topRight: Radius.circular(20),
          );
    final surfaceColor = widget.fullScreen
        ? backgroundColor
        : (isDarkMode
            ? const Color(0xE01C1C1E)
            : Colors.white.withValues(alpha: 0.9));

    Widget withGlass(Widget child) {
      final tinted = ColoredBox(color: surfaceColor, child: child);
      if (widget.fullScreen || !widget.backdropBlur) {
        return tinted;
      }
      return BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 24, sigmaY: 24),
        child: tinted,
      );
    }

    // 确保即使只有图片也能保存
    // 注意：发送按钮的可用状态不能在这里算。本方法只在行数变化（或 setState）
    // 时重建，而首行输入不改变行数，按钮会一直是灰的、点不动（要按一次回车
    // 才「刷」过来）。所以把这部分交给按钮自己的 ValueListenableBuilder 监听
    // 输入内容，见下方「发送按钮」。

    return Scaffold(
      backgroundColor: widget.fullScreen ? backgroundColor : Colors.transparent,
      resizeToAvoidBottomInset: false,
      // 卡片模式下点上方空白＝关掉；全屏模式只收键盘。全屏下碰一下空白就
      // 退出编辑态，读的时候手滑一下都会莫名其妙被踢出来
      body: GestureDetector(
        onTap: () {
          _textFocusNode.unfocus();
          if (!widget.fullScreen) {
            unawaited(_requestCloseEditor());
          }
        },
        behavior: HitTestBehavior.opaque,
        child: Container(
          width: double.infinity,
          height: double.infinity,
          color: Colors.transparent,
          child: Column(
            mainAxisAlignment: MainAxisAlignment.end, // 确保内容位于底部
            children: [
              // 编辑器主体 - 使用GestureDetector拦截点击事件
              GestureDetector(
                onTap: () {}, // 空的onTap阻止点击事件冒泡
                child: AnimatedPadding(
                  duration: _keyboardResizeDuration,
                  curve: Curves.easeOutCubic,
                  // 全屏时上边让状态栏、下边让手势条：容器高度已经扣掉这两段，
                  // 这里再把同样的距离垫回去，容器就正好落在安全区内。
                  padding: EdgeInsets.only(
                    top: safeTop,
                    bottom: keyboardInset + safeBottom,
                  ),
                  // 高度要和位移用同一条时长：卡片底边是 180ms 平滑上移的，高度
                  // 若瞬变，顶部会在第一帧就跳一下、图片区像被扯了一把。打字引起
                  // 的行数变化仍然瞬变，见 _heightTransitionDuration 的说明。
                  child: AnimatedContainer(
                    duration: _heightTransitionDuration,
                    curve: Curves.easeOutCubic,
                    height: editorHeight,
                    decoration: BoxDecoration(
                      borderRadius: cardRadius,
                      boxShadow: widget.fullScreen
                          ? null
                          : [
                              BoxShadow(
                                color: Colors.black.withValues(alpha: 0.12),
                                blurRadius: 16,
                                spreadRadius: 2,
                              ),
                            ],
                    ),
                    // flomo 式玻璃卡片：半透明底 + 自身 BackdropFilter，
                    // 卡片边缘后面也是模糊背景，而不是一整块实心白
                    child: ClipRRect(
                      borderRadius: cardRadius,
                      child: withGlass(
                        Column(
                          children: [
                            // 顶部：卡片模式是「关闭 + 拖动条」，全屏模式是
                            // 「取消 / 编辑笔记 / 完成」——全屏没有拖拽语义，
                            // 留个拖动条只会让人去拉
                            if (widget.fullScreen)
                              _buildFullScreenHeader(
                                context,
                                textColor: textColor,
                                secondaryTextColor: secondaryTextColor,
                                accentColor: iconColor,
                                dividerColor: dividerColor,
                              )
                            else
                              Padding(
                                padding: const EdgeInsets.fromLTRB(6, 4, 6, 0),
                                child: Row(
                                  children: [
                                    IconButton(
                                      onPressed: _requestCloseEditor,
                                      tooltip:
                                          AppLocalizationsSimple.of(context)
                                                  ?.cancel ??
                                              '关闭',
                                      icon: Icon(
                                        Icons.close,
                                        size: 20,
                                        color: secondaryTextColor,
                                      ),
                                    ),
                                    const Spacer(),
                                    Container(
                                      width: 40,
                                      height: 4,
                                      decoration: BoxDecoration(
                                        color: isDarkMode
                                            ? Colors.grey[700]
                                            : Colors.grey[300],
                                        borderRadius: BorderRadius.circular(2),
                                      ),
                                    ),
                                    const Spacer(),
                                    const SizedBox(width: 40),
                                  ],
                                ),
                              ),

                            // 自动恢复草稿后给一条可撤销的提示
                            if (_showDraftRecovered)
                              _buildDraftBanner(
                                accentColor: iconColor,
                                textColor: textColor,
                                secondaryTextColor: secondaryTextColor,
                              ),

                            // 编辑区域 - 高度自适应，支持滚动
                            Expanded(
                              child: Stack(
                                children: [
                                  // 正文输入框的高度只跟着文字走，文字下面的空白在
                                  // 它自己的矩形之外，双击那儿不会触发 Flutter 的
                                  // 双击选词，系统工具栏也就弹不出来。这里在最底层
                                  // 铺一层兜底手势：文字和浮层先吃事件，剩下的空白
                                  // 由它接住 —— 单击落光标，双击选中该处最近的词并
                                  // 弹出复制/粘贴工具栏。
                                  Positioned.fill(
                                    child: GestureDetector(
                                      behavior: HitTestBehavior.opaque,
                                      onTapDown: _handleBlankAreaTapDown,
                                      onDoubleTapDown:
                                          _handleBlankAreaDoubleTapDown,
                                      child: const SizedBox.expand(),
                                    ),
                                  ),
                                  SingleChildScrollView(
                                    controller: _scrollController,
                                    padding: const EdgeInsets.only(
                                      left: 16,
                                      // 右上角麦克风小图标已移除，左右留白与详情页
                                      // 保持一致（均为 16），确保切换时排版与录音条完全对齐。
                                      right: 16,
                                      top: 8,
                                      bottom: 16,
                                    ),
                                    child: Column(
                                      mainAxisSize: MainAxisSize.min,
                                      crossAxisAlignment:
                                          CrossAxisAlignment.stretch,
                                      children: [
                                        CompositedTransformTarget(
                                          link:
                                              _textFieldLayerLink, // 🎯 用于跟踪光标位置
                                          // 只旁听，不抢手势：TextField 自身的落点、
                                          // 选词、双击判定全部照旧。
                                          child: Listener(
                                            onPointerDown: (event) =>
                                                _bodyPointerDownPos =
                                                    event.position,
                                            onPointerUp: _handleBodyPointerUp,
                                            child: TextField(
                                              key: _textFieldKey,
                                              controller: _textController,
                                              focusNode: _textFocusNode,
                                              inputFormatters: const [
                                                MemoVisualListInputFormatter(),
                                              ],
                                              scrollPhysics:
                                                  const NeverScrollableScrollPhysics(),
                                              keyboardType:
                                                  TextInputType.multiline,
                                              maxLines: null, // 允许无限行
                                              autofocus: true,
                                              decoration: InputDecoration(
                                                hintText:
                                                    AppLocalizationsSimple.of(
                                                          context,
                                                        )?.editorPlaceholder ??
                                                        '现在的想法是...',
                                                // 全局主题给输入框设了 filled:true,
                                                // 玻璃卡片上会糊出一块实心白，这里关掉
                                                filled: false,
                                                border: InputBorder.none,
                                                contentPadding: EdgeInsets.zero,
                                                hintStyle:
                                                    AppTextStyles.bodyLarge(
                                                  context,
                                                  height: 1.6,
                                                  color: hintTextColor,
                                                ),
                                                enabledBorder: InputBorder.none,
                                                focusedBorder: InputBorder.none,
                                                disabledBorder:
                                                    InputBorder.none,
                                                errorBorder: InputBorder.none,
                                                focusedErrorBorder:
                                                    InputBorder.none,
                                              ),
                                              cursorColor: iconColor,
                                              // 选中文字的复制/粘贴菜单换成
                                              // 仿系统的胶囊横条，尺寸参考
                                              // HyperOS 的 ActionMode 悬浮条。
                                              contextMenuBuilder:
                                                  (context, editableTextState) {
                                                final anchors =
                                                    editableTextState
                                                        .contextMenuAnchors;
                                                return CapsuleTextSelectionToolbar(
                                                  anchorAbove:
                                                      anchors.primaryAnchor,
                                                  anchorBelow:
                                                      anchors.secondaryAnchor ??
                                                          anchors.primaryAnchor,
                                                  buttonItems: editableTextState
                                                      .contextMenuButtonItems,
                                                );
                                              },
                                              // 正文样式与详情页 NotePreviewText
                                              // 同一套 bodyLarge：编辑态与浏览态
                                              // 字号、行高、字距完全一致，否则切换
                                              // 时整段文本重排、肉眼看是闪一下。
                                              style: AppTextStyles
                                                  .withNoteBodyFont(
                                                context,
                                                AppTextStyles.bodyLarge(
                                                  context,
                                                  height: 1.6,
                                                  color: textColor,
                                                ),
                                              ),
                                            ),
                                          ),
                                        ),
                                        // 已有笔记的录音条：紧跟正文下方，位置与大小对齐详情页；
                                        // 编辑态右侧带「⋯」菜单（重新转写 / 删除这段录音）
                                        if (widget.currentNoteId != null &&
                                            widget.currentNoteId!.isNotEmpty)
                                          Padding(
                                            padding:
                                                const EdgeInsets.only(top: 12),
                                            child: NoteRecordingsSection(
                                              noteId: widget.currentNoteId!,
                                              transcriberFactory:
                                                  _makeEditorTranscriber,
                                              onRetranscribed:
                                                  _onEditorRecordingRetranscribed,
                                            ),
                                          ),
                                      ],
                                    ),
                                  ),

                                  // 正常文字编辑页不再展示麦克风小图标；语音笔记走首页右下角独立录音浮层。
                                ],
                              ),
                            ),

                            // 极简实时转写控制条（置于工具栏上方，不遮挡正文；转写文字直接在光标处实时浮现）
                            if (_isSpeechUiActive)
                              _buildVoiceDictationBar(
                                isDarkMode: isDarkMode,
                                iconColor: iconColor,
                                textColor: textColor,
                                secondaryTextColor: secondaryTextColor,
                                dividerColor: dividerColor,
                              ),

                            // 图片预览区域：九宫格（长按拖动排序）；全屏下
                            // 默认一行，上滑展开，可展开时给外层套上滑/下滑手势
                            if (_imageList.isNotEmpty)
                              _buildImageSection(
                                dividerColor,
                                imageSectionHeight,
                                expandable: widget.fullScreen &&
                                    !_hasVideo &&
                                    _imageGridContentHeight(screenSize.width) >
                                        _imageGridHeaderHeight +
                                            _imageGridTopPadding +
                                            _imageGridTileSize(
                                              screenSize.width,
                                            ) +
                                            _imageGridBottomPadding,
                              ),

                            // 更多选项栏（条件显示）
                            if (_showingMoreOptions)
                              Container(
                                margin: const EdgeInsets.fromLTRB(12, 8, 12, 0),
                                decoration: BoxDecoration(
                                  color: backgroundColor,
                                  borderRadius: BorderRadius.circular(12),
                                  border: Border.all(
                                    color: dividerColor.withValues(alpha: 0.3),
                                  ),
                                  boxShadow: [
                                    BoxShadow(
                                      color: isDarkMode
                                          ? Colors.black.withValues(alpha: 0.3)
                                          : Colors.grey.withValues(alpha: 0.1),
                                      blurRadius: 4,
                                      offset: const Offset(0, 2),
                                    ),
                                  ],
                                ),
                                child: SizedBox(
                                  height: 50,
                                  child: SingleChildScrollView(
                                    scrollDirection: Axis.horizontal,
                                    child: Row(
                                      children: [
                                        const SizedBox(width: 8),

                                        // 下划线
                                        _buildMoreOptionButton(
                                          icon: Icons.format_underlined,
                                          onPressed: () {
                                            _wrapSelectedText('<u>', '</u>');
                                            setState(
                                              () => _showingMoreOptions = false,
                                            );
                                          },
                                          secondaryTextColor:
                                              secondaryTextColor,
                                        ),

                                        // 链接
                                        _buildMoreOptionButton(
                                          icon: Icons.link,
                                          onPressed: () {
                                            setState(
                                              () => _showingMoreOptions = false,
                                            );
                                            _showLinkDialog();
                                          },
                                          secondaryTextColor:
                                              secondaryTextColor,
                                        ),

                                        // 引用格式
                                        _buildMoreOptionButton(
                                          icon: Icons.format_quote,
                                          onPressed: () {
                                            _insertQuoteLine();
                                            setState(
                                              () => _showingMoreOptions = false,
                                            );
                                          },
                                          secondaryTextColor:
                                              secondaryTextColor,
                                        ),

                                        // 标题
                                        _buildMoreOptionButton(
                                          icon: Icons.title,
                                          onPressed: () {
                                            _toggleHeading();
                                            setState(
                                              () => _showingMoreOptions = false,
                                            );
                                          },
                                          secondaryTextColor:
                                              secondaryTextColor,
                                        ),

                                        // 代码
                                        _buildMoreOptionButton(
                                          icon: Icons.code,
                                          onPressed: () {
                                            _wrapSelectedText('`', '`');
                                            setState(
                                              () => _showingMoreOptions = false,
                                            );
                                          },
                                          secondaryTextColor:
                                              secondaryTextColor,
                                        ),

                                        // 笔记引用（使用@图标）
                                        _buildMoreOptionButton(
                                          icon: Icons.alternate_email,
                                          onPressed: () {
                                            _showNoteReferenceDialog();
                                            setState(
                                              () => _showingMoreOptions = false,
                                            );
                                          },
                                          secondaryTextColor:
                                              secondaryTextColor,
                                        ),

                                        const SizedBox(width: 8),
                                      ],
                                    ),
                                  ),
                                ),
                              ),

                            // AI 选项栏（条件显示）
                            if (_showingAIOptions)
                              Container(
                                margin: const EdgeInsets.fromLTRB(12, 8, 12, 0),
                                decoration: BoxDecoration(
                                  color: backgroundColor,
                                  borderRadius: BorderRadius.circular(12),
                                  border: Border.all(
                                    color: dividerColor.withValues(alpha: 0.3),
                                  ),
                                  boxShadow: [
                                    BoxShadow(
                                      color: isDarkMode
                                          ? Colors.black.withValues(alpha: 0.3)
                                          : Colors.grey.withValues(alpha: 0.1),
                                      blurRadius: 4,
                                      offset: const Offset(0, 2),
                                    ),
                                  ],
                                ),
                                child: SizedBox(
                                  height: 50,
                                  child: Row(
                                    children: [
                                      const SizedBox(width: 8),

                                      // AI 续写 - 使用魔法棒图标表示AI自动续写
                                      _buildMoreOptionButton(
                                        icon: Icons.auto_fix_high,
                                        onPressed: () {
                                          setState(
                                            () => _showingAIOptions = false,
                                          );
                                          _aiContinueWriting();
                                        },
                                        secondaryTextColor: secondaryTextColor,
                                      ),

                                      // 智能标签 - 使用价签图标表示标签
                                      _buildMoreOptionButton(
                                        icon: Icons.local_offer_outlined,
                                        onPressed: () {
                                          setState(
                                            () => _showingAIOptions = false,
                                          );
                                          _aiGenerateTags();
                                        },
                                        secondaryTextColor: secondaryTextColor,
                                      ),

                                      const SizedBox(width: 8),
                                    ],
                                  ),
                                ),
                              ),

                            // 底部功能栏和发送按钮
                            Container(
                              height: toolbarHeight,
                              decoration: BoxDecoration(
                                color: backgroundColor,
                                border: Border(
                                  top: BorderSide(
                                    color: dividerColor,
                                    width: 0.5,
                                  ),
                                ),
                              ),
                              child: Row(
                                children: [
                                  // 功能按钮容器
                                  Expanded(
                                    child: SingleChildScrollView(
                                      scrollDirection: Axis.horizontal,
                                      child: Row(
                                        children: [
                                          const SizedBox(width: 12),

                                          // # 标签按钮
                                          _buildToolbarIconButton(
                                            icon: Text(
                                              '#',
                                              style: TextStyle(
                                                fontSize: 20,
                                                fontWeight: FontWeight.bold,
                                                color: secondaryTextColor,
                                              ),
                                            ),
                                            onPressed: () => _insertText('#'),
                                            iconColor: secondaryTextColor,
                                            activeColor: iconColor,
                                          ),

                                          // 图片按钮
                                          _buildToolbarIconButton(
                                            icon: Icon(
                                              Icons.photo_outlined,
                                              size: 20,
                                              color: secondaryTextColor,
                                            ),
                                            onPressed: _pickImage,
                                            iconColor: secondaryTextColor,
                                            activeColor: iconColor,
                                          ),

                                          // 视频按钮（与图片互斥）
                                          _buildToolbarIconButton(
                                            icon: Icon(
                                              Icons.videocam_outlined,
                                              size: 20,
                                              color: secondaryTextColor,
                                            ),
                                            onPressed: _pickVideo,
                                            iconColor: secondaryTextColor,
                                            activeColor: iconColor,
                                          ),

                                          // 🎯 待办按钮
                                          _buildToolbarIconButton(
                                            icon: Icon(
                                              Icons.check_box_outlined,
                                              size: 20,
                                              color: secondaryTextColor,
                                            ),
                                            onPressed: _insertTodoItem,
                                            iconColor: secondaryTextColor,
                                            activeColor: iconColor,
                                          ),

                                          // AI 按钮 - 与工具栏统一，点击展开/收起选项
                                          _buildToolbarIconButton(
                                            icon: Icon(
                                              _showingAIOptions
                                                  ? Icons.keyboard_arrow_down
                                                  : Icons.auto_awesome,
                                              size: 20,
                                              color: secondaryTextColor,
                                            ),
                                            onPressed: () {
                                              setState(() {
                                                _showingAIOptions =
                                                    !_showingAIOptions;
                                              });
                                            },
                                            iconColor: secondaryTextColor,
                                            activeColor: iconColor,
                                            isActive: _showingAIOptions,
                                          ),

                                          // B 粗体按钮
                                          _buildToolbarIconButton(
                                            icon: Text(
                                              'B',
                                              style: TextStyle(
                                                fontSize: 20,
                                                fontWeight: FontWeight.bold,
                                                color: secondaryTextColor,
                                              ),
                                            ),
                                            onPressed: _toggleBold,
                                            iconColor: secondaryTextColor,
                                            activeColor: iconColor,
                                            isActive:
                                                _textController.isMarkActive(
                                              MemoTextMark.bold,
                                            ),
                                          ),

                                          // 列表按钮
                                          _buildToolbarIconButton(
                                            icon: Icon(
                                              Icons.format_list_bulleted,
                                              size: 20,
                                              color: secondaryTextColor,
                                            ),
                                            onPressed: _insertBulletItem,
                                            iconColor: secondaryTextColor,
                                            activeColor: iconColor,
                                          ),

                                          // 更多按钮
                                          _buildToolbarIconButton(
                                            icon: Icon(
                                              _showingMoreOptions
                                                  ? Icons.keyboard_arrow_down
                                                  : Icons.more_horiz,
                                              size: 20,
                                              color: secondaryTextColor,
                                            ),
                                            onPressed: _showMoreOptions,
                                            iconColor: secondaryTextColor,
                                            activeColor: iconColor,
                                            isActive: _showingMoreOptions,
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),

                                  // 发送按钮
                                  // 直接监听输入内容，不再依赖外层 build 重建：
                                  // 首行打字不改变行数，原先按钮会一直保持灰色。
                                  // 全屏模式的保存入口是右上「完成」，这里不再重复
                                  if (!widget.fullScreen)
                                    ValueListenableBuilder<TextEditingValue>(
                                      valueListenable: _textController,
                                      builder: (context, textValue, _) {
                                        final canSave =
                                            textValue.text.trim().isNotEmpty ||
                                                _imageList.isNotEmpty;
                                        return Container(
                                          padding:
                                              const EdgeInsets.only(right: 12),
                                          child: Container(
                                            width: 70,
                                            height: 32,
                                            decoration: BoxDecoration(
                                              color: canSave
                                                  ? (isDarkMode
                                                      ? AppTheme
                                                          .primaryLightColor
                                                      : AppTheme.primaryColor)
                                                  : (isDarkMode
                                                      ? Colors.grey[700]
                                                      : Colors.grey[300]),
                                              borderRadius:
                                                  BorderRadius.circular(16),
                                            ),
                                            child: IconButton(
                                              // 保存期间给个转圈：之前只是把按钮
                                              // 置灰，用户点完看不到任何反馈，主观上
                                              // 就会把几百毫秒的写入放大成「卡死」。
                                              icon: _isSaving
                                                  ? const SizedBox(
                                                      width: 16,
                                                      height: 16,
                                                      child:
                                                          CircularProgressIndicator(
                                                        strokeWidth: 2,
                                                        valueColor:
                                                            AlwaysStoppedAnimation<
                                                                Color>(
                                                          Colors.white,
                                                        ),
                                                      ),
                                                    )
                                                  : const Icon(
                                                      Icons.send,
                                                      color: Colors.white,
                                                      size: 18,
                                                    ),
                                              padding: EdgeInsets.zero,
                                              onPressed: (canSave && !_isSaving)
                                                  ? _saveNote
                                                  : null,
                                            ),
                                          ),
                                        );
                                      },
                                    ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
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

  // 九宫格布局参数（拖动排序的坐标反算依赖这几个值，别只改 GridView）
  static const int _imageGridColumns = 3;
  static const double _imageGridSpacing = 8;
  static const double _imageGridHPadding = 16;
  static const double _imageGridTopPadding = 4;
  static const double _imageGridBottomPadding = 16;

  /// 标题行（「N 张图片 · 长按拖动排序」）的高度。
  ///
  /// 写死是为了让图片区总高能在 build 里先算出来——这个高度同时决定卡片高度，
  /// 不能等布局完成再回填（回填会让首帧高度跳一下）。
  static const double _imageGridHeaderHeight = 22;

  /// 全屏图片区顶部的拖拽横条总高（横条 4px + 上下各 5px 留白）。
  /// 只在可展开的全屏编辑里显示，告诉用户按住这里上滑/下滑。
  static const double _imageDragHandleHeight = 14;

  /// 单格边长。网格撑满屏宽，左右各留 [_imageGridHPadding]，格间留
  /// [_imageGridSpacing]；高度预估与拖动坐标反算必须共用这一个式子。
  static double _imageGridTileSize(double width) =>
      (width -
          _imageGridHPadding * 2 -
          _imageGridSpacing * (_imageGridColumns - 1)) /
      _imageGridColumns;

  /// 九宫格行数（图片按 3 列铺开）。
  int get _imageRows =>
      (_imageList.length + _imageGridColumns - 1) ~/ _imageGridColumns;

  /// 九宫格内容总高：标题行 + 行数 × 格子 + 行间距 + 底部留白。
  ///
  /// 底部留白由 Column 末尾的 SizedBox 提供，**不在 GridView 的 padding 里**：
  /// 放进滚动视图的话第一屏视口会多出这段高度，第一行下面就会露出第二行的上沿，
  /// 看起来像图片被裁了一半。
  ///
  /// 图片越多越高，屏幕放不下时由图片区高度与卡片高度上限共同收口，
  /// 溢出的部分在格子里滚动，不再留一条固定的空高度。
  double _imageGridContentHeight(double width) {
    if (_imageList.isEmpty) {
      return 0;
    }
    final rows = _imageRows;
    return _imageGridHeaderHeight +
        _imageGridTopPadding +
        rows * _imageGridTileSize(width) +
        (rows - 1) * _imageGridSpacing +
        _imageGridBottomPadding;
  }

  /// 在 [budget] 里能放下的完整行数对应的高度（至少一行，至多全部）。
  ///
  /// 只给整数行：卡片被屏幕钳住时，图片区拿到的预算往往不是整行高度，照着
  /// 预算给就会露出半行残图，读起来像加载失败。
  double _imageGridFitHeight(double budget, double width) {
    final target = _imageGridContentHeight(width);
    if (budget >= target) {
      return target;
    }
    final tile = _imageGridTileSize(width);
    // 首行不含行间距，所以先把固定部分减掉、再补一个 spacing 才能按步长取整。
    final fit = ((budget -
                _imageGridHeaderHeight -
                _imageGridTopPadding -
                _imageGridBottomPadding +
                _imageGridSpacing) /
            (tile + _imageGridSpacing))
        .floor()
        .clamp(1, _imageRows);
    return _imageGridHeaderHeight +
        _imageGridTopPadding +
        fit * tile +
        (fit - 1) * _imageGridSpacing +
        _imageGridBottomPadding;
  }

  /// 让位动画时长。拖动时读起来是「跟着手走」而不是「慢半拍」。
  static const Duration _imageGridSwapDuration = Duration(milliseconds: 130);

  /// 图片区：九宫格，长按格子拖动排序。
  ///
  /// 高度由调用方按行数算好后传入；不足时裁掉下沿（滚动交给内层 GridView），
  /// 所以这里只需要一个裁剪壳，不再有两态切换。高度用 [AnimatedContainer]：
  /// 键盘弹起 / 收起时它要和卡片位移同一条曲线一起收，否则图片区先缩、卡片后缩，
  /// 读起来就是「拉一下再跳一下」。
  Widget _buildImageSection(
    Color dividerColor,
    double height, {
    bool expandable = false,
  }) {
    if (_hasVideo) {
      return _buildVideoSection(dividerColor);
    }
    Widget section = AnimatedContainer(
      key: const ValueKey('note-editor-image-section'),
      // 拖动中高度逐帧跟手：动画时长必须归零，否则 AnimatedContainer 会
      // 追着目标高度跑，横条明显滞后于手指。松手吸附时才临时开 240ms。
      duration: _imageSectionDragHeight != null
          ? Duration.zero
          : _heightTransitionDuration,
      curve: Curves.easeOutCubic,
      // 展开收起动画收尾时把时长归零：平时键盘高度调整走 Duration.zero，
      // 只有展开/收起那一刻临时给了 240ms。
      onEnd: () {
        if (_heightTransitionDuration != Duration.zero && mounted) {
          setState(() => _heightTransitionDuration = Duration.zero);
        }
      },
      // 宽度必须显式给满：Column 默认 center，容器宽度一旦退回「由内容决定」，
      // 格子边长就会跟着内容重算。
      width: double.infinity,
      height: height,
      child: DecoratedBox(
        decoration: BoxDecoration(
          border: Border(
            top: BorderSide(color: dividerColor, width: 0.5),
          ),
        ),
        child: ClipRect(
          child: _buildImageGrid(
            scrollable: !expandable || _imageSectionExpanded,
            expandable: expandable,
          ),
        ),
      ),
    );

    // 可展开时整个图片区吃上滑/下滑手势：收起状态九宫格不滚，
    // 纵向拖动全归这里；展开后格子自己滚，收起手势走标题行。
    // 拖动中高度实时跟手（Duration.zero 直改），松手才吸附回边界。
    if (expandable) {
      section = GestureDetector(
        onVerticalDragStart: _handleImageSectionDragStart,
        onVerticalDragUpdate: _handleImageSectionDragUpdate,
        onVerticalDragEnd: _handleImageSectionDragEnd,
        child: section,
      );
    }
    return section;
  }

  /// 拖动中图片区的实时高度（null = 不在拖动）。
  /// 横条与标题行都在图片区顶部，高度一动它们就跟着走。
  double? _imageSectionDragHeight;

  /// 拖动起点的高度与累计位移：高度 = 起点 - 位移，钳在收起/展开边界。
  double _imageSectionDragBaseHeight = 0;
  double _imageSectionDragDelta = 0;

  void _handleImageSectionDragStart(DragStartDetails details) {
    final bounds = _currentImageSectionBounds();
    if (bounds == null) {
      return;
    }
    _imageSectionDragBaseHeight = _imageSectionDragHeight ??
        (_imageSectionExpanded ? bounds.$2 : bounds.$1);
    _imageSectionDragDelta = 0;
    // 拖动首帧就从当前高度开始跟随；duration 置零确保不追赶动画
    setState(() => _imageSectionDragHeight = _imageSectionDragBaseHeight);
  }

  void _handleImageSectionDragUpdate(DragUpdateDetails details) {
    if (_imageSectionDragHeight == null) {
      return;
    }
    _imageSectionDragDelta += details.delta.dy;
    final bounds = _currentImageSectionBounds();
    if (bounds == null) {
      return;
    }
    final next = (_imageSectionDragBaseHeight - _imageSectionDragDelta)
        .clamp(bounds.$1, bounds.$2);
    if ((next - _imageSectionDragHeight!).abs() > 0.01) {
      setState(() => _imageSectionDragHeight = next);
    }
  }

  /// 松手：按位置（过半）或甩动速度吸附到收起/展开态，吸附带 240ms 动画。
  /// 高度已经停在目标边界上时不开动画（没有变化，开了也不触发 onEnd 归零）。
  void _handleImageSectionDragEnd(DragEndDetails details) {
    final velocity = details.primaryVelocity ?? 0;
    final bounds = _currentImageSectionBounds();
    final dragHeight = _imageSectionDragHeight;
    _imageSectionDragHeight = null;
    _imageSectionDragBaseHeight = 0;
    _imageSectionDragDelta = 0;
    if (bounds == null || dragHeight == null) {
      return;
    }
    final (collapsed, expanded) = bounds;
    final range = expanded - collapsed;
    final progress = range > 0 ? (dragHeight - collapsed) / range : 0.0;
    final bool expand;
    if (velocity < -120) {
      expand = true;
    } else if (velocity > 120) {
      expand = false;
    } else {
      expand = progress >= 0.5;
    }
    final targetHeight = expand ? expanded : collapsed;
    final needAnimate = (dragHeight - targetHeight).abs() > 0.5;
    if (expand == _imageSectionExpanded && !needAnimate) {
      return;
    }
    setState(() {
      _imageSectionExpanded = expand;
      if (needAnimate) {
        _heightTransitionDuration = const Duration(milliseconds: 240);
      }
    });
  }

  /// 视频卡片高度。视频只放一个，不做九宫格，所以高度是定值。
  static const double _videoCardHeight = 180;

  /// 全屏顶栏高度（详情页底部信息条也按这个高度对齐）。
  static const double _fullScreenHeaderHeight = 50;

  /// 底部工具栏高度。
  static const double _editorToolbarHeight = 50;

  /// 全屏编辑时展开图片区后给正文保留的最低高度（约 5 行），
  /// 图片再多正文也不被挤没。
  static const double _minTextAreaHeight = 120;

  /// 全屏图片区的两个高度边界：(收起高 = 一行，展开高)。
  /// 展开高最多吃到「可用高度 - 顶栏 - 工具栏 - 正文最低高度」，
  /// 收在整行边界，剩下的行交给九宫格内部滚动。
  (double, double) _fullscreenImageSectionBounds(
    double width,
    double availableHeight,
    double toolbarHeight,
  ) {
    final tile = _imageGridTileSize(width);
    final oneRow = _imageDragHandleHeight +
        _imageGridHeaderHeight +
        _imageGridTopPadding +
        tile +
        _imageGridBottomPadding;
    final target = _imageGridContentHeight(width) + _imageDragHandleHeight;
    if (target <= oneRow) {
      return (target, target);
    }
    final maxAllowed = availableHeight -
        _fullScreenHeaderHeight -
        toolbarHeight -
        _minTextAreaHeight;
    final fitRows = ((maxAllowed -
                _imageDragHandleHeight -
                _imageGridHeaderHeight -
                _imageGridTopPadding -
                _imageGridBottomPadding +
                _imageGridSpacing) /
            (tile + _imageGridSpacing))
        .floor()
        .clamp(1, _imageRows);
    final capped = _imageDragHandleHeight +
        _imageGridHeaderHeight +
        _imageGridTopPadding +
        fitRows * tile +
        (fitRows - 1) * _imageGridSpacing +
        _imageGridBottomPadding;
    return (oneRow, math.min(target, math.max(oneRow, capped)));
  }

  /// 全屏编辑的可用高度口径：屏幕 - 键盘 - 状态栏/手势条，与 build 里
  /// availableHeight 同一公式；拖拽跟随要在手势回调里重复用到。
  double _fullscreenAvailableHeight(
    Size screenSize,
    EdgeInsets padding,
    double keyboardInset,
  ) =>
      screenSize.height - keyboardInset - padding.top - padding.bottom;

  /// 手势回调里取当前图片区的两个高度边界；不可展开时返回 null。
  (double, double)? _currentImageSectionBounds() {
    if (!widget.fullScreen || _hasVideo || _imageList.isEmpty) {
      return null;
    }
    final mediaQuery = MediaQuery.of(context);
    final availableHeight = _fullscreenAvailableHeight(
      mediaQuery.size,
      mediaQuery.padding,
      mediaQuery.viewInsets.bottom,
    );
    return _fullscreenImageSectionBounds(
      mediaQuery.size.width,
      availableHeight,
      _editorToolbarHeight,
    );
  }

  /// 全屏编辑的图片区高度：收起一行 / 展开到上限；拖动中实时跟随手指
  /// （钳在两个边界之间），松手后按目标态回边界。
  double _fullscreenImageSectionHeight(
    double width,
    double availableHeight,
    double toolbarHeight,
  ) {
    final (collapsed, expanded) =
        _fullscreenImageSectionBounds(width, availableHeight, toolbarHeight);
    if (_imageSectionDragHeight != null) {
      return _imageSectionDragHeight!.clamp(collapsed, expanded);
    }
    return _imageSectionExpanded ? expanded : collapsed;
  }

  /// 视频区总高：标题行 + 上内边距 + 卡片 + 底部留白，与九宫格同一套算法口径。
  double get _videoSectionHeight =>
      _imageGridHeaderHeight +
      _imageGridTopPadding +
      _videoCardHeight +
      _imageGridBottomPadding;

  /// 视频区：一张封面卡片，不参与九宫格与拖动排序。
  Widget _buildVideoSection(Color dividerColor) {
    final isDarkMode = Theme.of(context).brightness == Brightness.dark;
    final secondaryTextColor = isDarkMode ? Colors.grey[400] : Colors.grey[700];
    final item = _imageList.first;
    final label = _formatBytes(item.sizeBytes);

    return Container(
      key: const ValueKey('note-editor-video-section'),
      width: double.infinity,
      decoration: BoxDecoration(
        border: Border(
          top: BorderSide(color: dividerColor, width: 0.5),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            height: _imageGridHeaderHeight,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  '视频 · 点击预览',
                  style: TextStyle(fontSize: 12, color: secondaryTextColor),
                ),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(
              _imageGridHPadding,
              _imageGridTopPadding,
              _imageGridHPadding,
              0,
            ),
            child: NoteVideoCard(
              videoPath: item.path,
              height: _videoCardHeight,
              label: label,
              onRemove: () => _removeImage(0),
            ),
          ),
          const SizedBox(height: _imageGridBottomPadding),
        ],
      ),
    );
  }

  Widget _buildImageGrid({bool scrollable = true, bool expandable = false}) {
    final isDarkMode = Theme.of(context).brightness == Brightness.dark;
    final secondaryTextColor = isDarkMode ? Colors.grey[400] : Colors.grey[700];
    final sortHint = '${_imageList.length} 张图片 · 长按拖动排序';
    final hint = expandable
        ? (scrollable ? '$sortHint · 下滑收起' : '$sortHint · 上滑展开')
        : sortHint;
    return Column(
      children: [
        // 拖拽横条：只在可展开的全屏编辑里出现，视觉上告诉用户
        // 按住这个区域上滑展开、下滑收起。
        if (expandable)
          SizedBox(
            height: _imageDragHandleHeight,
            child: GestureDetector(
              onVerticalDragStart: _handleImageSectionDragStart,
              onVerticalDragUpdate: _handleImageSectionDragUpdate,
              onVerticalDragEnd: _handleImageSectionDragEnd,
              child: Center(
                child: Container(
                  width: 36,
                  height: 4,
                  decoration: BoxDecoration(
                    color: (isDarkMode
                            ? Colors.grey.shade600
                            : Colors.grey.shade400)
                        .withValues(alpha: 0.6),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
            ),
          ),
        // 高度必须固定：它已经算进图片区总高，这里若随字号/字体缩放变高，卡片
        // 就会比预算的矮一截，九宫格底部被裁。
        SizedBox(
          height: _imageGridHeaderHeight,
          child: GestureDetector(
            // 展开后格子自己吃纵向滚动手势，收起只能从标题行拖
            onVerticalDragStart:
                expandable ? _handleImageSectionDragStart : null,
            onVerticalDragUpdate:
                expandable ? _handleImageSectionDragUpdate : null,
            onVerticalDragEnd: expandable ? _handleImageSectionDragEnd : null,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  hint,
                  style: TextStyle(fontSize: 12, color: secondaryTextColor),
                ),
              ),
            ),
          ),
        ),
        Expanded(
          child: LayoutBuilder(
            builder: (context, constraints) {
              // 格子是正方形，间距两个方向一致，所以横竖位移都用同一个步长。
              final tileSize = _imageGridTileSize(constraints.maxWidth);
              final stride = tileSize + _imageGridSpacing;
              return GridView.builder(
                key: _imageGridKey,
                controller: _imageGridScrollController,
                // 收起状态不滚：一行高度里纵向拖动要归「上滑展开」手势。
                physics:
                    scrollable ? null : const NeverScrollableScrollPhysics(),
                padding: const EdgeInsets.fromLTRB(
                  _imageGridHPadding,
                  _imageGridTopPadding,
                  _imageGridHPadding,
                  0,
                ),
                // 拖动排序时每帧都会重建，省掉 keep-alive 的额外开销。
                addAutomaticKeepAlives: false,
                gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: _imageGridColumns,
                  crossAxisSpacing: _imageGridSpacing,
                  mainAxisSpacing: _imageGridSpacing,
                ),
                itemCount: _imageList.length,
                itemBuilder: (context, index) =>
                    _buildGridImageItem(index, tileSize, stride),
              );
            },
          ),
        ),
        // 底部留白放在滚动视图**外面**：放进去第一屏视口就多出一段，第一行下面
        // 会露出第二行的上沿。
        const SizedBox(height: _imageGridBottomPadding),
      ],
    );
  }

  /// 九宫格里的一格。
  ///
  /// 拖动时不再用 `DragTarget` 做「放下才交换」，而是：
  /// 1. 长按起拖记下原始下标；
  /// 2. 指针每次移动按坐标反算压住了哪一格（[_updateGridDragHover]）；
  /// 3. 被跨越的格子用 [AnimatedSlide] 实时让开一格，看起来像整块在流动；
  /// 4. 松手才真正改数据顺序，位移与重排在同一帧抵掉，不会看到回弹。
  Widget _buildGridImageItem(int index, double tileSize, double stride) {
    final image = _imageList[index];
    return AnimatedSlide(
      key: ObjectKey(image),
      offset: _gridTileDisplacement(index, stride, tileSize),
      // 松手那一刻要让位移瞬间归零：数据重排和位移复位必须落在同一帧，否则会
      // 先看到格子滑回原位、再跳到新位置的两段动作。
      duration:
          _dragSourceIndex == null ? Duration.zero : _imageGridSwapDuration,
      curve: Curves.easeOut,
      child: LongPressDraggable<int>(
        data: index,
        // 让位后原位置的半透明占位要跟着「空位」走，所以拖起来的是哪一格就只有
        // 那一格变淡。
        childWhenDragging: Opacity(
          opacity: 0.25,
          child: _buildGridTile(
            image,
            index,
            showDelete: false,
            interactive: false,
          ),
        ),
        feedback: Material(
          color: Colors.transparent,
          elevation: 8,
          borderRadius: BorderRadius.circular(10),
          child: SizedBox(
            width: tileSize,
            height: tileSize,
            child: _buildGridTile(
              image,
              index,
              showDelete: false,
              interactive: false,
            ),
          ),
        ),
        onDragStarted: () => setState(() {
          _dragSourceIndex = index;
          _dragHoverIndex = index;
        }),
        onDragUpdate: (details) => _updateGridDragHover(details.globalPosition),
        onDragEnd: (details) => _finishGridDrag(),
        onDraggableCanceled: (velocity, offset) =>
            _finishGridDrag(cancelled: true),
        child: _buildGridTile(image, index),
      ),
    );
  }

  /// 第 [index] 格在拖动中应该偏移多少像素。
  ///
  /// 把网格按行优先展平成一维序列：从起拖格拖到被压住的格子时，中间被越过的
  /// 格子依次顶上（或退后）一格。跨行时横纵位移分开算，所以第二行第一列会正确
  /// 斜着挪。
  Offset _gridTileDisplacement(int index, double stride, double tileSize) {
    final from = _dragSourceIndex;
    final to = _dragHoverIndex;
    if (from == null || to == null) {
      return Offset.zero;
    }
    final steps = gridSwapSteps(
      index: index,
      from: from,
      to: to,
      columns: _imageGridColumns,
    );
    if (steps == null) {
      return Offset.zero;
    }
    // AnimatedSlide 的 offset 是相对自身尺寸的比例，格子是正方形、步长也相等，
    // 横纵可以共用一个换算系数。
    final unit = stride / tileSize;
    return Offset(steps.dx * unit, steps.dy * unit);
  }

  /// 按指针位置反算压在哪个格子上。
  ///
  /// 不用 `DragTarget` 是因为格子会让位，「指针没动、命中目标却变了」会让
  /// DragTarget 反复触发 onMove/onLeave，让位动画来回抖。坐标反算则完全取决于
  /// 指针本身，稳定。
  void _updateGridDragHover(Offset globalPosition) {
    final from = _dragSourceIndex;
    if (from == null) {
      return;
    }
    final box = _imageGridKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize || _imageList.isEmpty) {
      return;
    }
    final local = box.globalToLocal(globalPosition);
    final tileSize = _imageGridTileSize(box.size.width);
    final stride = tileSize + _imageGridSpacing;
    final scrolled = _imageGridScrollController.hasClients
        ? _imageGridScrollController.offset
        : 0.0;

    // 列先夹住：指针在左右边距里时 floor 会算出 -1 或 3，直接代入会把「同一行
    // 第一格」错算成「上一行最后一格」。
    final col = ((local.dx - _imageGridHPadding) / stride)
        .floor()
        .clamp(0, _imageGridColumns - 1);
    final row =
        ((local.dy + scrolled - _imageGridTopPadding) / stride).floor().clamp(
              0,
              (_imageList.length + _imageGridColumns - 1) ~/ _imageGridColumns,
            );
    final index =
        (row * _imageGridColumns + col).clamp(0, _imageList.length - 1);
    if (index != _dragHoverIndex) {
      setState(() => _dragHoverIndex = index);
    }
  }

  /// 松手：先清掉让位状态，再把数据真正挪过去。
  ///
  /// 两次 setState 在同一帧内生效，位移归零与列表重排同时发生，视觉上没有回弹。
  void _finishGridDrag({bool cancelled = false}) {
    final from = _dragSourceIndex;
    final to = _dragHoverIndex;
    if (from == null) {
      return;
    }
    setState(() {
      _dragSourceIndex = null;
      _dragHoverIndex = null;
    });
    if (!cancelled && to != null && from != to) {
      _moveImage(from, to);
    }
  }

  Widget _buildGridTile(
    _ImageItem image,
    int index, {
    bool showDelete = true,
    bool highlighted = false,
    bool interactive = true,
  }) {
    // 点一下看大图。视频有独立的播放卡，这里不接管，否则会打开一个只能看
    // 封面的图片查看器；下标按「过滤掉视频后的图片序列」算，与查看器翻页一致。
    // 拖拽幽灵和占位拿不到点击，interactive:false 时连列表都不建——拖拽时
    // 九个格子每帧重建，多余的列表分配会实打实吃掉帧率。
    var viewerIndex = -1;
    var viewerPaths = const <String>[];
    if (interactive &&
        !image.isVideo &&
        _imageList.any((item) => identical(item, image))) {
      viewerPaths = <String>[
        for (final item in _imageList)
          if (!item.isVideo) item.path,
      ];
      viewerIndex = <_ImageItem>[
        for (final item in _imageList)
          if (!item.isVideo) item,
      ].indexWhere((item) => identical(item, image));
    }

    return GestureDetector(
      onTap: viewerIndex < 0
          ? null
          : () => ImageViewerScreen.open(
                context,
                imagePaths: viewerPaths,
                initialIndex: viewerIndex,
              ),
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(10),
          border: Border.all(
            color: highlighted
                ? AppTheme.primaryColor
                : Colors.grey.withValues(alpha: 0.3),
            width: highlighted ? 2 : 1,
          ),
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(9),
          child: Stack(
            fit: StackFit.expand,
            children: [
              _buildImageWidget(image.path),
              if (showDelete)
                Positioned(
                  top: 4,
                  right: 4,
                  child: GestureDetector(
                    onTap: () => _removeImage(index),
                    child: Container(
                      width: 22,
                      height: 22,
                      decoration: BoxDecoration(
                        color: Colors.black.withValues(alpha: 0.5),
                        shape: BoxShape.circle,
                      ),
                      child: const Icon(
                        Icons.close,
                        color: Colors.white,
                        size: 16,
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

  /// 把第 [from] 张图片移动到第 [to] 个位置。
  ///
  /// `_mdCodes` 跟着图片一起走；`_imageAnchors` 视为正文里的「插槽」保持不动，
  /// 拖动只是让图片换到别的插槽。这样保存后的 Markdown 顺序与列表一致，
  /// 也不会把原本插在正文中间的图片整体挪到文末。
  void _moveImage(int from, int to) {
    if (from == to || from < 0 || from >= _imageList.length) {
      return;
    }
    final target = to.clamp(0, _imageList.length - 1);
    if (target == from) {
      return;
    }
    setState(() {
      _imageList.insert(target, _imageList.removeAt(from));
      if (from < _mdCodes.length) {
        final code = _mdCodes.removeAt(from);
        _mdCodes.insert(target.clamp(0, _mdCodes.length), code);
      }
    });
  }

  // 删除图片
  void _removeImage(int index) {
    setState(() {
      if (index < _imageList.length) {
        _imageList.removeAt(index);

        if (index < _mdCodes.length) {
          _mdCodes.removeAt(index);
        }
        if (index < _imageAnchors.length) {
          _imageAnchors.removeAt(index);
        }
      }
    });
  }

  // 在当前光标位置插入文本
  void _insertText(String text) {
    _textController.insertPlainText(text);
  }

  void _insertVisualLinePrefix(String prefix) {
    final currentText = _textController.text;
    final selection = _textController.selection;
    final cursorPos = selection.isValid ? selection.start : currentText.length;

    final searchOffset = math.max(0, cursorPos - 1);
    var lineStart = currentText.lastIndexOf('\n', searchOffset);
    lineStart = lineStart == -1 ? 0 : lineStart + 1;

    final lineEndIndex = currentText.indexOf('\n', cursorPos);
    final lineEnd = lineEndIndex == -1 ? currentText.length : lineEndIndex;
    final line = currentText.substring(lineStart, lineEnd);
    final existingPrefixMatch = _visualPrefixRegex.firstMatch(line);
    final cleanLine = existingPrefixMatch == null
        ? line
        : '${existingPrefixMatch.group(1) ?? ''}'
            '${line.substring(existingPrefixMatch.end)}';

    final indent =
        _leadingWhitespaceRegex.firstMatch(cleanLine)?.group(0) ?? '';
    final nextLine = '$indent$prefix${cleanLine.substring(indent.length)}';
    final nextText = currentText.replaceRange(lineStart, lineEnd, nextLine);
    final cursorDelta = nextLine.length - line.length;

    _textController.value = TextEditingValue(
      text: nextText,
      selection: TextSelection.collapsed(
        offset: math.max(0, cursorPos + cursorDelta),
      ),
    );
  }

  // 🎯 插入/取消待办事项（用户看到复选框，保存时转为 Memos Markdown）
  void _insertTodoItem() {
    final currentText = _textController.text;
    final selection = _textController.selection;
    final cursorPos = selection.isValid ? selection.start : currentText.length;

    final searchOffset = math.max(0, cursorPos - 1);
    var lineStart = currentText.lastIndexOf('\n', searchOffset);
    lineStart = lineStart == -1 ? 0 : lineStart + 1;

    final lineEndIndex = currentText.indexOf('\n', cursorPos);
    final lineEnd = lineEndIndex == -1 ? currentText.length : lineEndIndex;
    final line = currentText.substring(lineStart, lineEnd);

    final todoMatch = _todoLinePrefixRegex.firstMatch(line);
    if (todoMatch != null) {
      final indent = todoMatch.group(1) ?? '';
      final prefixEnd = lineStart + todoMatch.end;
      final nextLine = '$indent${line.substring(todoMatch.end)}';
      final nextText = currentText.replaceRange(lineStart, lineEnd, nextLine);
      final removedLen = todoMatch.end - indent.length;
      final nextCursor = cursorPos <= lineStart + indent.length
          ? cursorPos
          : cursorPos < prefixEnd
              ? lineStart + indent.length
              : cursorPos - removedLen;
      _textController.value = TextEditingValue(
        text: nextText,
        selection: TextSelection.collapsed(
          offset: nextCursor.clamp(0, nextText.length),
        ),
      );
      return;
    }

    _insertVisualLinePrefix('☐ ');
  }

  void _insertBulletItem() {
    _insertVisualLinePrefix('• ');
  }

  void _insertQuoteLine() {
    _insertVisualLinePrefix('│ ');
  }

  void _toggleBold() {
    _restoreSelectionForFormatting();
    _textController.toggleMark(MemoTextMark.bold);
    setState(() {});
  }

  void _toggleInlineCode() {
    _restoreSelectionForFormatting();
    _textController.toggleMark(MemoTextMark.code);
    setState(() {});
  }

  void _toggleUnderline() {
    _restoreSelectionForFormatting();
    _textController.toggleMark(MemoTextMark.underline);
    setState(() {});
  }

  void _toggleHeading() {
    _textController.toggleCurrentLineHeading();
    setState(() {});
  }

  Future<void> _showLinkDialog() async {
    final selection = _textController.selection;
    final selectedText = selection.isValid && !selection.isCollapsed
        ? _textController.text.substring(selection.start, selection.end)
        : '';
    final labelController = TextEditingController(text: selectedText);
    final urlController = TextEditingController();

    final result = await showDialog<Map<String, String>>(
      context: context,
      builder: (context) {
        final isDarkMode = Theme.of(context).brightness == Brightness.dark;
        return AlertDialog(
          title: Text(AppLocalizationsSimple.of(context)?.addLink ?? '添加链接'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: labelController,
                decoration: InputDecoration(
                  labelText:
                      AppLocalizationsSimple.of(context)?.displayText ?? '显示文字',
                  border: const OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: urlController,
                keyboardType: TextInputType.url,
                decoration: InputDecoration(
                  labelText:
                      AppLocalizationsSimple.of(context)?.linkAddress ?? '链接地址',
                  border: const OutlineInputBorder(),
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(
                AppLocalizationsSimple.of(context)?.cancel ?? '取消',
                style: TextStyle(
                  color: isDarkMode
                      ? AppTheme.darkTextSecondaryColor
                      : AppTheme.textSecondaryColor,
                ),
              ),
            ),
            TextButton(
              onPressed: () => Navigator.pop(context, {
                'label': labelController.text,
                'url': urlController.text,
              }),
              child: Text(AppLocalizationsSimple.of(context)?.confirm ?? '确定'),
            ),
          ],
        );
      },
    );

    labelController.dispose();
    urlController.dispose();

    if (result == null) {
      return;
    }
    _textController.insertLink(result['label'] ?? '', result['url'] ?? '');
    setState(() {});
  }

  // 用指定的标记包裹所选文本
  void _wrapSelectedText(String prefix, String suffix) {
    if (prefix == '**' && suffix == '**') {
      _toggleBold();
      return;
    }

    if (prefix == '`' && suffix == '`') {
      _toggleInlineCode();
      return;
    }

    if (prefix == '<u>' && suffix == '</u>') {
      _toggleUnderline();
      return;
    }

    _textController.insertPlainText(prefix + suffix);
  }

  // 构建图片Widget，处理认证问题
  /// 编辑器图格的解码宽度（物理像素）。
  ///
  /// 必须和列表卡片 / 详情页九宫格用同一个档位（[kGridTileDecodeWidth]），否则
  /// `ImageCache` 的 key 不同，从首页双击进编辑器时会把同一批图再解码一份：缓存
  /// 条目凭空 +N，首次进入要卡上一秒左右（1.1.86 实测 5 张图的笔记）。
  ///
  /// 不设这个值时会按原图尺寸解码：一张 4000x3000 的手机照片就是 45.8MB 位图，
  /// 九宫格首帧要解 9 张（实测 412MB / 514ms），中端机直接 GC 风暴。
  static const int _imageDecodeWidth = kGridTileDecodeWidth;

  Widget _buildImageWidget(String uriString) {
    final localSource = NoteThumbnail.localSource(uriString) ??
        (path.isAbsolute(uriString) ? File(uriString) : null);
    if (localSource != null) {
      return NoteThumbnail(
        source: localSource,
        width: _imageDecodeWidth,
        placeholder: ColoredBox(color: Colors.grey[200]!),
        errorBuilder: (context, error, stackTrace) => Container(
          color: Colors.grey[200],
          child: const Icon(Icons.broken_image, color: Colors.grey),
        ),
      );
    }

    if (isLegacyRemoteMediaPath(uriString)) {
      // 旧版服务器资源路径：账号已退役，没有再联网解析的入口。
      return Container(
        color: Colors.grey[200],
        child: const Icon(Icons.broken_image, color: Colors.grey),
      );
    }

    // 其他情况使用常规Image
    return Image(
      image: ResizeImage.resizeIfNeeded(
        _imageDecodeWidth,
        null,
        _getImageProvider(uriString),
      ),
      fit: BoxFit.cover,
      errorBuilder: (context, error, stackTrace) {
        debugPrint('Image error for $uriString: $error');
        return Container(
          color: Colors.grey[200],
          child: const Icon(Icons.broken_image, color: Colors.grey),
        );
      },
    );
  }

  // 根据URI获取适当的ImageProvider
  ImageProvider _getImageProvider(String uriString) {
    try {
      if (uriString.startsWith('http://') || uriString.startsWith('https://')) {
        // 网络图片
        return NetworkImage(uriString);
      } else if (isLegacyRemoteMediaPath(uriString)) {
        // 旧版服务器资源路径已无在线来源，交回调用方的 errorBuilder 兜底。
        return const AssetImage('assets/images/logo.webp');
      } else if (uriString.startsWith('resource:')) {
        // 资源图片
        final assetPath = uriString.replaceFirst('resource:', '');
        return AssetImage(assetPath);
      } else {
        // 尝试作为本地文件处理
        try {
          return FileImage(File(uriString));
        } on Object catch (e) {
          debugPrint('Error loading image: $e for $uriString');
          // 默认使用资源图片
          return const AssetImage('assets/images/logo.webp');
        }
      }
    } on Object catch (e) {
      debugPrint('Error in _getImageProvider: $e');
      return const AssetImage('assets/images/logo.webp');
    }
  }

  // 显示更多Markdown选项
  // 显示笔记引用对话框
  Future<void> _showNoteReferenceDialog() async {
    _restoreSelectionForFormatting();
    final insertionSelection = _textController.selection;
    final reference = _textController.selectedReference;
    if (reference != null) {
      final title = await _showReferenceTitle(
        _textController.text.substring(reference.start, reference.end),
      );
      if (mounted && title != null) {
        _textController.renameReference(reference, title);
        _lastUsableSelection = null;
        _keepEditorFocused();
      }
      return;
    }

    final isDarkMode = Theme.of(context).brightness == Brightness.dark;
    final appProvider = Provider.of<AppProvider>(context, listen: false);
    // 过滤掉当前正在编辑的笔记
    final allNotes = appProvider.notes
        .where((note) => note.id != widget.currentNoteId)
        .toList();

    final noteId = await showDialog<String>(
      context: context,
      builder: (context) => NoteReferenceDialog(
        isDarkMode: isDarkMode,
        allNotes: allNotes,
        onReferenceSelected: (id) => Navigator.pop(context, id),
      ),
    );
    if (!mounted || noteId == null) {
      return;
    }
    final note = appProvider.getNoteById(noteId);
    if (note == null) {
      SnackBarUtils.showError(
        context,
        AppLocalizationsSimple.of(context)?.noteNotFound ?? '找不到要引用的笔记',
      );
      return;
    }
    final title =
        await _showReferenceTitle(NoteReference.defaultTitle(note.content));
    if (mounted && title != null) {
      _textController.selection = insertionSelection;
      _textController.insertReference(note.id, title: title);
      // The previous selection has been consumed by this insertion. The next
      // reference starts at the new cursor unless the user makes a selection.
      _lastUsableSelection = null;
      _keepEditorFocused();
    }
  }

  Future<String?> _showReferenceTitle(String initialTitle) {
    var title = initialTitle;
    return showDialog<String>(
      context: context,
      builder: (context) {
        final l10n = AppLocalizationsSimple.of(context);
        return AlertDialog(
          title: Text(l10n?.referenceTitle ?? '引用标题'),
          content: TextFormField(
            initialValue: initialTitle,
            autofocus: true,
            textInputAction: TextInputAction.done,
            onChanged: (value) => title = value,
            onFieldSubmitted: (value) => Navigator.pop(context, value),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(l10n?.cancel ?? '取消'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(context, title),
              child: Text(l10n?.confirm ?? '确定'),
            ),
          ],
        );
      },
    );
  }

  void _showMoreOptions() {
    _preserveCurrentSelection();
    setState(() {
      _showingMoreOptions = !_showingMoreOptions;
    });
    _keepEditorFocused();
  }

  void _preserveCurrentSelection() {
    final selection = _textController.selection;
    if (selection.isValid && !selection.isCollapsed) {
      _lastUsableSelection = selection;
    }
  }

  void _restoreSelectionForFormatting() {
    final selection = _textController.selection;
    if (selection.isValid && !selection.isCollapsed) {
      _lastUsableSelection = selection;
      return;
    }

    final lastSelection = _lastUsableSelection;
    if (lastSelection == null || !lastSelection.isValid) {
      return;
    }
    if (lastSelection.start < 0 ||
        lastSelection.end > _textController.text.length ||
        lastSelection.isCollapsed) {
      return;
    }
    _textController.selection = lastSelection;
  }

  void _keepEditorFocused() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) {
        return;
      }
      _textFocusNode.requestFocus();
    });
  }

  /// 空白区单击：把光标落到点击处（越界时由 RenderEditable 夹到最近的位置）。
  void _handleBlankAreaTapDown(TapDownDetails details) {
    final editableState = _editableTextState();
    if (editableState == null) {
      return;
    }
    final renderEditable = editableState.renderEditable;
    renderEditable.handleTapDown(details);
    renderEditable.selectPosition(cause: SelectionChangedCause.tap);
  }

  /// 空白区双击：选中点击处最近的词并弹出系统工具栏。
  ///
  /// 走的是 Flutter 自己的选词与工具栏（`RenderEditable.selectWord` /
  /// `EditableTextState.showToolbar`），所以行为和长按框选出来的那个工具栏
  /// 完全一致，不是另造一个菜单。
  void _handleBlankAreaDoubleTapDown(TapDownDetails details) {
    final editableState = _editableTextState();
    // 空笔记没有词可选，交给单击逻辑落光标就够了。
    if (editableState == null || _textController.text.isEmpty) {
      return;
    }
    final renderEditable = editableState.renderEditable;
    // selectWord 依赖上一次 tapDown 记录的位置，必须先喂进去。
    renderEditable.handleTapDown(details);
    renderEditable.selectWord(cause: SelectionChangedCause.doubleTap);
    // 选区叠加层是在选词之后那一帧才建好的，工具栏得等下一帧再显示。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) {
        return;
      }
      _editableTextState()?.showToolbar();
    });
  }

  /// 点在当前光标所在的位置时，把系统工具栏叫出来。
  ///
  /// Flutter 只在双击选词、长按拖动之后 showToolbar；光标已经落在字中间
  /// （selection 折叠）时再点同一个字，框架只是把光标摆回原地 —— 位置没变，
  /// 也就没有选区变化事件，复制/粘贴菜单根本不会出现。
  ///
  /// 这里旁听指针抬起：把落点换算成字符位置，正好等于当前光标就手动弹菜单。
  /// 用 [Listener] 而不是 GestureDetector 是有意的 —— 它不参与手势竞技场，
  /// TextField 该落的落点、该选的词、双击判定一律照旧。
  void _handleBodyPointerUp(PointerUpEvent event) {
    final downPos = _bodyPointerDownPos;
    _bodyPointerDownPos = null;
    if ((downPos == null ||
            (event.position - downPos).distance <= kTouchSlop) &&
        _tryToggleTodoCheckboxAt(event.position)) {
      return;
    }

    final editableState = _editableTextState();
    if (editableState == null || !_textFocusNode.hasFocus) {
      return;
    }

    final renderEditable = editableState.renderEditable;
    if (!renderEditable.hasSize) {
      return;
    }

    final selection = _textController.selection;
    if (!selection.isValid || !selection.isCollapsed) {
      return;
    }

    // 注意 getPositionForPoint 收的是全局坐标，内部自己会转局部，别再转一次。
    final tapped = renderEditable.getPositionForPoint(event.position);
    // 点在别处就是在挪光标，交给 TextField 自己处理。
    if (tapped.offset != selection.baseOffset) {
      return;
    }

    // 抬起时 Flutter 的单击还得过一道双击判定才落定，落定过程会再摆一次光标；
    // 等这一帧收尾再弹，避免刚出来就被收起。若这时选区已经变成选词（用户其实
    // 是在双击），说明框架自己会弹，这里就不插手。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) {
        return;
      }
      final current = _textController.selection;
      if (!_textFocusNode.hasFocus ||
          !current.isValid ||
          !current.isCollapsed) {
        return;
      }
      _editableTextState()?.showToolbar();
    });
  }

  /// 点击待办行首复选框（`☐` / `☑`）时直接切换完成状态，避免弹出编辑菜单。
  bool _tryToggleTodoCheckboxAt(Offset globalPosition) {
    final editableState = _editableTextState();
    if (editableState == null) {
      return false;
    }

    final renderEditable = editableState.renderEditable;
    if (!renderEditable.hasSize) {
      return false;
    }

    final text = _textController.text;
    if (text.isEmpty) {
      return false;
    }

    final tapped = renderEditable.getPositionForPoint(globalPosition);
    final safeOffset = tapped.offset.clamp(0, text.length);
    final lineStart =
        safeOffset == 0 ? 0 : text.lastIndexOf('\n', safeOffset - 1) + 1;
    final rawLineEnd = text.indexOf('\n', safeOffset);
    final lineEnd = rawLineEnd == -1 ? text.length : rawLineEnd;
    final line = text.substring(lineStart, lineEnd);

    final match = _todoLinePrefixRegex.firstMatch(line);
    if (match == null) {
      return false;
    }

    final indent = match.group(1) ?? '';
    final boxOffset = lineStart + indent.length;
    final localTap = renderEditable.globalToLocal(globalPosition);
    final boxStartRect =
        renderEditable.getLocalRectForCaret(TextPosition(offset: boxOffset));
    final boxEndRect = renderEditable
        .getLocalRectForCaret(TextPosition(offset: boxOffset + 2));

    final withinY = localTap.dy >= boxStartRect.top - 4 &&
        localTap.dy <= boxStartRect.bottom + 4;
    final withinX = localTap.dx >= boxStartRect.left - 8 &&
        localTap.dx <= math.max(boxStartRect.left + 16, boxEndRect.left) + 4;
    if (!withinY || !withinX) {
      return false;
    }

    final toggled = _textController.toggleTodoAtOffset(boxOffset);
    if (!toggled) {
      return false;
    }

    editableState.hideToolbar();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) {
        return;
      }
      final currentEditable = _editableTextState();
      currentEditable?.hideToolbar();
      final currentSelection = _textController.selection;
      if (currentSelection.isValid &&
          currentSelection.isCollapsed &&
          currentSelection.baseOffset >= boxOffset &&
          currentSelection.baseOffset <= boxOffset + 1) {
        final targetOffset =
            (boxOffset + 2).clamp(0, _textController.text.length);
        _textController.selection =
            TextSelection.collapsed(offset: targetOffset);
      }
    });
    return true;
  }

  /// TextField 不对外暴露内部的 [EditableTextState]，而选词、显示工具栏这些能力
  /// 都在它身上。优先从 `_textFieldKey` 的极浅子树查找，避免每次点击整页 DFS。
  EditableTextState? _editableTextState() {
    final root = (_textFieldKey.currentContext ?? context) as Element;
    EditableTextState? found;
    void visit(Element element) {
      if (found != null) {
        return;
      }
      if (element is StatefulElement && element.state is EditableTextState) {
        found = element.state as EditableTextState;
        return;
      }
      element.visitChildren(visit);
    }

    root.visitChildren(visit);
    return found;
  }

  void _focusEditorAfterOpen() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) {
        return;
      }
      FocusScope.of(context).requestFocus(_textFocusNode);
      // 全屏路由首帧即可聚焦，不需要等底部弹层入场后再抢一次焦点。
      if (widget.fullScreen) {
        return;
      }
      Future<void>.delayed(const Duration(milliseconds: 180), () {
        if (!mounted) {
          return;
        }
        FocusScope.of(context).requestFocus(_textFocusNode);
      });
    });
  }

  // 防止重复点击的标志
  //
  // 之前是 bool + try/finally 复位，但开始/停止都要 await 平台通道调用；某些机型
  // 上这些调用会一直不返回，标志就永久停在 true，之后点麦克风、点"正在聆听"整条
  // 都变成哑的 —— 用户看到的就是"停不了"。改成带超时的判断：最多挡 3 秒，
  // 卡住的等待不会再把这个按钮锁死。
  static const Duration _speechToggleGuard = Duration(seconds: 3);
  DateTime? _speechToggleStartedAt;

  /// 语音入口是否可见：与首页同一口径（设置里开启 + 讯飞密钥填全）。
  bool get _speechEnabled => Provider.of<AppProvider>(context, listen: false)
      .appConfig
      .speechInputEnabled;

  /// 识别"哑火"看门狗：开始后这么久既没声音也没出字，就判定识别没工作。
  static const Duration _speechSilenceTimeout = Duration(seconds: 12);
  Timer? _speechWatchdog;
  bool _speechHeardAnySound = false;

  bool get _isProcessing {
    final startedAt = _speechToggleStartedAt;
    return startedAt != null &&
        DateTime.now().difference(startedAt) < _speechToggleGuard;
  }

  /// 讯飞的 VAD 判停（说完停顿 3s）会把这一段结束掉：
  /// 把结果落进正文并复位"录音中"状态，用户不用再点一次停止。
  void _handleSpeechDone(String text) {
    _speechWatchdog?.cancel();
    if (!mounted || !_isSpeechListening) {
      return;
    }
    final recognized =
        text.trim().isNotEmpty ? text.trim() : _partialSpeechText.trim();
    _commitLiveDictationText(recognized);
    _stopVoiceElapsedTimer();
    setState(() {
      _isSpeechListening = false;
      _partialSpeechText = '';
    });
    // 顺手释放麦克风，下次点击能立刻重新开始
    unawaited(_speechService.stopListening());
  }

  /// 识别中途出错（没有识别引擎、被别的应用占用、没网…）：
  /// 把界面从"正在聆听"收回来，并把原因告诉用户。
  ///
  /// 讯飞只在出错时回调一次，之前没人接，录音条就会一直挂在屏幕上。
  void _handleSpeechError(String message) {
    _speechWatchdog?.cancel();
    if (!mounted || !_isSpeechListening) {
      return;
    }
    debugPrint('NoteEditor: 语音识别出错 - $message');
    _discardLiveDictationText();
    _stopVoiceElapsedTimer();
    setState(() {
      _isSpeechListening = false;
      _partialSpeechText = '';
    });
    SnackBarUtils.showError(context, message);
  }

  // 启动识别（可重用）
  Future<void> _startRecognition() async {
    final success = await _speechService.startListening(
      appConfig: Provider.of<AppProvider>(context, listen: false).appConfig,
      onResult: (text) async {
        if (text.isNotEmpty && mounted) {
          // 有结果说明识别链路是通的，看门狗可以撤了
          _speechWatchdog?.cancel();
          // 原地实时更新正文光标处的转写片段（不触发整页 setState）
          _partialSpeechText = text;
          _updateLiveDictationText(text);
        }
      },
      // 🎤 监听音量变化，确认麦克风链路活跃
      onSoundLevel: (level) {
        if (mounted && level > 0.1) {
          _speechHeardAnySound = true;
          _speechWatchdog?.cancel();
        }
      },
      // 讯飞判停把这次识别收尾了：
      // 把文本落进正文并把"录音中"状态复位，避免按钮一直停在停止态。
      onDone: _handleSpeechDone,
      // 识别中途出错（没有识别引擎 / 被别的应用占用 / 没网）：
      // 立刻把界面从"正在聆听"收回来，并把原因告诉用户。
      onError: _handleSpeechError,
    );

    if (!success) {
      _stopVoiceElapsedTimer();
      if (mounted) {
        setState(() {
          _isSpeechListening = false;
        });
      }
      return;
    }

    // 系统"假装"启动成功时（没有识别引擎 / 麦克风被别的应用占着），
    // 既不会有结果也不会有错误回调，界面就一直挂在"正在聆听"。
    // 这里起一个看门狗：只要期间既没听到声音也没出过字，就自己收尾并说明原因。
    _speechHeardAnySound = false;
    _speechWatchdog?.cancel();
    _speechWatchdog = Timer(_speechSilenceTimeout, () {
      if (!mounted || !_isSpeechListening || _speechHeardAnySound) {
        return;
      }
      if (_partialSpeechText.isNotEmpty) {
        return;
      }
      debugPrint('NoteEditor: 识别长时间无输入，判定识别未工作');
      _abortSpeechWithHint('没有检测到麦克风输入，语音识别可能不可用');
    });
  }

  /// 看门狗判定识别没有真正工作时，收尾并提示。
  void _abortSpeechWithHint(String message) {
    _speechWatchdog?.cancel();
    _stopVoiceElapsedTimer();
    if (mounted) {
      setState(() {
        _isSpeechListening = false;
        _partialSpeechText = '';
      });
      SnackBarUtils.showError(context, message);
    }
    unawaited(_speechService.stopListening());
  }

  // 开始/停止语音识别
  Future<void> _toggleSpeechRecognition() async {
    // 防止重复点击
    if (_isProcessing) {
      // 模型准备期间点击不再静默丢弃：直接取消本次准备。
      if (_useLocalSpeech && _isLocalSpeechPreparing) {
        _cancelLocalSpeechPreparing();
      } else {
        debugPrint('NoteEditor: 操作进行中，忽略重复点击');
      }
      return;
    }

    // 本地语音输入（离线，内置模型）走独立会话。
    if (_useLocalSpeech) {
      await _toggleLocalSpeechRecognition();
      return;
    }

    _speechToggleStartedAt = DateTime.now();

    try {
      if (_isSpeechListening) {
        debugPrint('NoteEditor: 停止语音识别');
        _speechWatchdog?.cancel();
        // 停止语音识别 - 将当前识别的文本定稿落入正文
        final recognizedText = _partialSpeechText.trim().isNotEmpty
            ? _partialSpeechText.trim()
            : _speechService.lastRecognizedText.trim();
        _commitLiveDictationText(recognizedText);
        _stopVoiceElapsedTimer();

        // 🎯 先复位界面，再去等平台释放麦克风：
        // 平台调用即使卡住，用户也不会再看到"正在聆听"一直挂在屏幕上
        setState(() {
          _isSpeechListening = false;
          _partialSpeechText = '';
        });

        // 🔥 Android: 确保完全释放麦克风资源（带超时，卡住也不拖死界面）
        await _speechService.stopListening().timeout(
              const Duration(seconds: 3),
              onTimeout: () {},
            );

        // 🎯 给用户反馈，确认已停止
        if (mounted) {
          debugPrint('NoteEditor: ✅ 语音识别已停止，麦克风已释放');
        }
      } else {
        debugPrint('NoteEditor: 开始语音识别');
        // 开始语音识别
        final hasPermission = await _speechService.checkPermission();
        if (!hasPermission) {
          final granted = await _speechService.requestPermission();
          if (!granted) {
            if (mounted) {
              SnackBarUtils.showError(
                context,
                AppLocalizationsSimple.of(context)
                        ?.microphonePermissionRequired ??
                    '需要麦克风权限才能使用语音识别',
              );
            }
            return;
          }
        }

        // 清空之前的识别结果并记录光标锚点
        _beginLiveDictationAnchor();
        setState(() {
          _partialSpeechText = '';
          _isSpeechListening = true;
        });

        // 启动识别
        await _startRecognition();
      }
    } finally {
      // 立刻释放防抖标志；即使上面的 await 一直不返回，_isProcessing 也会在
      // [_speechToggleGuard] 之后自动过期，按钮不会永久失效
      _speechToggleStartedAt = null;
    }
  }

  // ── 本地语音输入（1.1.158，内置模型，离线）────────────────────────────

  /// 本地语音输入的开始/停止切换：同一时刻只有一个 VoiceInputController。
  Future<void> _toggleLocalSpeechRecognition() async {
    if (_isLocalSpeechFinishing) {
      return;
    }
    _speechToggleStartedAt = DateTime.now();
    try {
      if (_isLocalSpeechPreparing) {
        _cancelLocalSpeechPreparing();
      } else if (_isLocalSpeechListening) {
        await _stopLocalSpeechRecognition();
      } else {
        await _startLocalSpeechRecognition();
      }
    } finally {
      _speechToggleStartedAt = null;
    }
  }

  Future<void> _startLocalSpeechRecognition() async {
    final voiceModelId =
        Provider.of<AppProvider>(context, listen: false).appConfig.voiceModelId;
    try {
      final hasPermission = await _speechService.checkPermission();
      if (!hasPermission) {
        final granted = await _speechService.requestPermission();
        if (!granted) {
          if (mounted) {
            SnackBarUtils.showError(
              context,
              AppLocalizationsSimple.of(context)
                      ?.microphonePermissionRequired ??
                  '需要麦克风权限才能使用语音识别',
            );
          }
          return;
        }
      }

      if (!mounted) {
        return;
      }
      // 先进入「准备中」状态（独立于真正聆听），加载模型/启动录音期间就有明确反馈，
      // 且随时可再点一次取消，不会被防抖静默吞掉。
      final token = ++_localSpeechStartToken;
      _localWaveLevelsNotifier.value = const <double>[0, 0, 0, 0, 0];
      setState(() {
        _partialSpeechText = '';
        _isLocalSpeechPreparing = true;
        _isLocalSpeechFinishing = false;
        _isLocalSpeechListening = false;
        _isSpeechListening = false;
      });

      final service = _resolveLocalVoiceService(voiceModelId);
      final controller = await service.createController();
      if (!mounted || token != _localSpeechStartToken) {
        if (controller != null) {
          _cancelControllerQuietly(controller);
        }
        return;
      }
      if (controller == null) {
        _resetLocalSpeechUi();
        if (service.needsModelDownload) {
          // 已去掉随包内置模型：首次使用需联网下载，明确引导去设置页。
          ScaffoldMessenger.of(context)
            ..clearSnackBars()
            ..showSnackBar(
              SnackBar(
                content: const Text('尚未下载语音模型，请先在「语音模型」中下载'),
                action: SnackBarAction(
                  label: '去下载',
                  onPressed: () {
                    ScaffoldMessenger.of(context).clearSnackBars();
                    context.push('/voice-model-settings');
                  },
                ),
              ),
            );
        } else {
          final detail = service.lastError;
          SnackBarUtils.showError(
            context,
            detail == null || detail.isEmpty
                ? '本地语音模型初始化失败'
                : '本地语音模型初始化失败：$detail',
          );
        }
        return;
      }
      _voiceInputController = controller;
      controller.addListener(_onLocalVoiceChanged);

      final ok = await controller.start();
      if (!mounted || token != _localSpeechStartToken) {
        // 启动期间被取消：无论录音是否已真正开始，都立刻收掉。
        controller.removeListener(_onLocalVoiceChanged);
        _cancelControllerQuietly(controller);
        return;
      }
      if (!ok) {
        controller.removeListener(_onLocalVoiceChanged);
        _voiceInputController = null;
        _resetLocalSpeechUi();
        SnackBarUtils.showError(context, controller.error ?? '无法开始录音');
        return;
      }
      _beginLiveDictationAnchor();
      setState(() {
        _isLocalSpeechPreparing = false;
        _isLocalSpeechListening = true;
        _isSpeechListening = true;
      });
    } on Object catch (e) {
      debugPrint('NoteEditor: 本地语音启动异常 $e');
      final pending = _voiceInputController;
      _voiceInputController = null;
      if (pending != null) {
        pending.removeListener(_onLocalVoiceChanged);
        _cancelControllerQuietly(pending);
      }
      _resetLocalSpeechUi();
      if (mounted) {
        SnackBarUtils.showError(context, '本地语音启动失败：$e');
      }
    }
  }

  /// 取当前可用的本地语音服务（全局复用已加载的 ONNX 引擎；换模型时自动重建）。
  LocalVoiceInputService _resolveLocalVoiceService(String? voiceModelId) =>
      LocalVoiceInputService.sharedFor(voiceModelId);

  void _cancelControllerQuietly(VoiceInputController controller) {
    unawaited(
      controller.cancel().catchError((Object e) {
        debugPrint('NoteEditor: 取消本地语音失败 $e');
      }),
    );
  }

  /// 模型加载 / 启动录音期间取消：作废 token，让等待中的启动流程自行收尾。
  void _cancelLocalSpeechPreparing() {
    _localSpeechStartToken++;
    final controller = _voiceInputController;
    _voiceInputController = null;
    if (controller != null) {
      controller.removeListener(_onLocalVoiceChanged);
      _cancelControllerQuietly(controller);
    }
    _resetLocalSpeechUi();
    if (mounted) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          const SnackBar(
            content: Text('已取消语音输入'),
            duration: Duration(milliseconds: 900),
          ),
        );
    }
  }

  void _beginLiveDictationAnchor() {
    final text = _textController.text;
    final selection = _textController.selection;
    final start = selection.isValid
        ? math.min(selection.start, selection.end).clamp(0, text.length)
        : text.length;
    final end = selection.isValid
        ? math.max(selection.start, selection.end).clamp(start, text.length)
        : start;
    if (end > start) {
      final replaced = text.replaceRange(start, end, '');
      _textController.value = TextEditingValue(
        text: replaced,
        selection: TextSelection.collapsed(offset: start),
      );
    }
    _liveDictationStart = start;
    _liveDictationLength = 0;
    _textController.setLiveDictationRange(null);

    _voiceElapsedTimer?.cancel();
    _voiceElapsedSecondsNotifier.value = 0;
    _voiceElapsedTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) {
        return;
      }
      _voiceElapsedSecondsNotifier.value++;
    });
  }

  void _stopVoiceElapsedTimer() {
    _voiceElapsedTimer?.cancel();
    _voiceElapsedTimer = null;
    _voiceElapsedSecondsNotifier.value = 0;
  }

  void _updateLiveDictationText(String nextText) {
    final text = _textController.text;
    final start = (_liveDictationStart ?? text.length).clamp(0, text.length);
    final end = (start + _liveDictationLength).clamp(start, text.length);
    if (text.substring(start, end) == nextText && _liveDictationStart != null) {
      return;
    }
    _liveDictationStart = start;
    _liveDictationLength = nextText.length;
    final updated = text.replaceRange(start, end, nextText);
    _textController.value = TextEditingValue(
      text: updated,
      selection: TextSelection.collapsed(offset: start + nextText.length),
    );
    _textController.setLiveDictationRange(
      nextText.isEmpty
          ? null
          : TextRange(start: start, end: start + nextText.length),
    );
  }

  void _commitLiveDictationText(String finalText) {
    final trimmed = finalText.trim();
    final startAnchor = _liveDictationStart;
    if (startAnchor != null) {
      final text = _textController.text;
      final start = startAnchor.clamp(0, text.length);
      final end = (start + _liveDictationLength).clamp(start, text.length);
      final updated = text.replaceRange(start, end, trimmed);
      _textController.value = TextEditingValue(
        text: updated,
        selection: TextSelection.collapsed(offset: start + trimmed.length),
      );
    } else if (trimmed.isNotEmpty) {
      _insertText(trimmed);
    }
    _liveDictationStart = null;
    _liveDictationLength = 0;
    _textController.setLiveDictationRange(null);
  }

  void _discardLiveDictationText() {
    final startAnchor = _liveDictationStart;
    if (startAnchor != null && _liveDictationLength > 0) {
      final text = _textController.text;
      final start = startAnchor.clamp(0, text.length);
      final end = (start + _liveDictationLength).clamp(start, text.length);
      final updated = text.replaceRange(start, end, '');
      _textController.value = TextEditingValue(
        text: updated,
        selection: TextSelection.collapsed(offset: start),
      );
    }
    _liveDictationStart = null;
    _liveDictationLength = 0;
    _textController.setLiveDictationRange(null);
  }

  /// 取消当前语音听写：丢弃本次临时转写文字与未确认录音。
  void _cancelSpeechSession() {
    if (_isLocalSpeechPreparing) {
      _cancelLocalSpeechPreparing();
      return;
    }
    if (_useLocalSpeech) {
      _localSpeechStartToken++;
      final controller = _voiceInputController;
      _voiceInputController = null;
      if (controller != null) {
        controller.removeListener(_onLocalVoiceChanged);
        _cancelControllerQuietly(controller);
      }
      _discardLiveDictationText();
      _resetLocalSpeechUi();
      if (mounted) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            const SnackBar(
              content: Text('已取消语音输入'),
              duration: Duration(seconds: 2),
            ),
          );
      }
      return;
    }
    _speechWatchdog?.cancel();
    _discardLiveDictationText();
    _stopVoiceElapsedTimer();
    setState(() {
      _isSpeechListening = false;
      _partialSpeechText = '';
    });
    unawaited(_speechService.stopListening());
  }

  /// 本地语音启动失败/被取消/停止完成时把界面恢复到未聆听状态。
  void _resetLocalSpeechUi() {
    _localSpeechStartToken++;
    _stopVoiceElapsedTimer();
    _localWaveLevelsNotifier.value = const <double>[0, 0, 0, 0, 0];
    if (!mounted) {
      return;
    }
    setState(() {
      _isLocalSpeechListening = false;
      _isLocalSpeechPreparing = false;
      _isLocalSpeechFinishing = false;
      _isSpeechListening = false;
      _partialSpeechText = '';
    });
  }

  void _onLocalVoiceChanged() {
    final c = _voiceInputController;
    if (c == null || !mounted) {
      return;
    }
    if (c.phase == VoiceInputPhase.recording) {
      if (c.text != _partialSpeechText) {
        _partialSpeechText = c.text;
        _updateLiveDictationText(c.text);
      }
      final prev = _localWaveLevelsNotifier.value;
      _localWaveLevelsNotifier.value = <double>[
        prev[1],
        prev[2],
        prev[3],
        prev[4],
        c.soundLevel.clamp(0.0, 1.0),
      ];
      if (!_isSpeechListening) {
        setState(() {
          _isSpeechListening = true;
        });
      }
    }
  }

  Future<void> _stopLocalSpeechRecognition() async {
    _localSpeechStartToken++;
    final controller = _voiceInputController;
    _voiceInputController = null;
    if (controller == null) {
      _resetLocalSpeechUi();
      return;
    }
    controller.removeListener(_onLocalVoiceChanged);
    _stopVoiceElapsedTimer();
    if (mounted) {
      setState(() {
        _isLocalSpeechListening = false;
        _isSpeechListening = false;
        _isLocalSpeechPreparing = false;
        _isLocalSpeechFinishing = true;
      });
    }

    VoiceInputDraft? draft;
    try {
      draft = await controller.stop().timeout(const Duration(seconds: 8));
    } on Object catch (e) {
      debugPrint('NoteEditor: 停止本地语音失败 $e');
      _cancelControllerQuietly(controller);
      if (mounted) {
        SnackBarUtils.showError(context, '停止录音超时，已取消本次识别');
      }
    }
    if (!mounted) {
      return;
    }
    final finalText = draft?.text.trim() ?? '';
    final hasText = finalText.isNotEmpty;
    if (hasText) {
      _commitLiveDictationText(finalText);
    } else if (_partialSpeechText.trim().isNotEmpty) {
      _commitLiveDictationText(_partialSpeechText);
    } else {
      _discardLiveDictationText();
    }
    if (draft != null && draft.recordingReady) {
      _pendingRecordings.add(draft);
    }
    _localWaveLevelsNotifier.value = const <double>[0, 0, 0, 0, 0];
    setState(() {
      _isLocalSpeechFinishing = false;
      _isLocalSpeechListening = false;
      _isLocalSpeechPreparing = false;
      _isSpeechListening = false;
      _partialSpeechText = '';
    });
    if (!hasText && draft != null) {
      SnackBarUtils.showInfo(context, '已停止录音，未识别到文字');
    }
  }

  /// 保存成功后，把本次编辑里已确认的录音写进 `note_recordings` 关联表。
  Future<void> _bindPendingRecordings(String? noteId) async {
    if (noteId == null || noteId.isEmpty || _pendingRecordings.isEmpty) {
      return;
    }
    final repo = NoteRecordingRepository();
    for (final draft in _pendingRecordings) {
      final path = draft.recordingPath;
      if (path == null) {
        continue;
      }
      final f = File(path);
      if (!await f.exists()) {
        continue;
      }
      final recordingId = draft.sessionId.isNotEmpty
          ? draft.sessionId
          : 'rec-${DateTime.now().microsecondsSinceEpoch}';
      final bytes = await f.length();
      final recording = NoteRecording(
        recordingId: recordingId,
        noteId: noteId,
        relativePath: RecordingStorageService.relativePathFor(recordingId),
        durationMs: draft.recordingDurationMs,
        byteLength: bytes,
        sha256: await RecordingStorageService().sha256Of(f),
        createdAt: DateTime.now(),
        sortOrder: await repo.nextSortOrder(noteId),
      );
      await repo.save(recording);
    }
    _pendingRecordings.clear();
  }

  RecordingTranscriber? _makeEditorTranscriber() {
    final appProvider = Provider.of<AppProvider>(context, listen: false);
    final service =
        LocalVoiceInputService.sharedFor(appProvider.appConfig.voiceModelId);
    return LazyRecordingTranscriber(service);
  }

  void _onEditorRecordingRetranscribed(NoteRecording recording, String text) {
    final trimmed = text.trim();
    if (trimmed.isEmpty || !mounted) {
      return;
    }
    final current = _textController.text;
    final next = current.isEmpty
        ? trimmed
        : (current.endsWith('\n') ? '$current$trimmed' : '$current\n$trimmed');
    _textController.value = TextEditingValue(
      text: next,
      selection: TextSelection.collapsed(offset: next.length),
    );
    SnackBarUtils.showSuccess(context, '已把识别文字补进正文');
  }

  Widget _buildMoreOptionButton({
    required IconData icon,
    required VoidCallback onPressed,
    required Color secondaryTextColor,
  }) =>
      Listener(
        onPointerDown: (_) => _preserveCurrentSelection(),
        child: IconButton(
          icon: Icon(
            icon,
            size: 20,
            color: secondaryTextColor,
          ),
          onPressed: () {
            onPressed();
            _keepEditorFocused();
          },
          padding: const EdgeInsets.all(8),
          constraints: const BoxConstraints(),
          visualDensity: VisualDensity.compact,
        ),
      );

  Widget _buildToolbarIconButton({
    required Widget icon,
    required VoidCallback onPressed,
    required Color iconColor,
    Color? activeColor,
    bool isActive = false,
  }) {
    final effectiveActiveColor = activeColor ?? iconColor;
    return Container(
      width: 36,
      height: 36,
      margin: const EdgeInsets.symmetric(horizontal: 1),
      decoration: BoxDecoration(
        color: isActive ? effectiveActiveColor.withValues(alpha: 0.12) : null,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Listener(
        onPointerDown: (_) => _preserveCurrentSelection(),
        child: IconButton(
          icon: IconTheme(
            data: IconThemeData(
              color: isActive ? effectiveActiveColor : iconColor,
              size: 20,
            ),
            child: DefaultTextStyle.merge(
              style: TextStyle(
                color: isActive ? effectiveActiveColor : iconColor,
                fontSize: 20,
                fontWeight: FontWeight.w700,
              ),
              child: icon,
            ),
          ),
          onPressed: () {
            onPressed();
            _keepEditorFocused();
          },
          padding: const EdgeInsets.all(8),
          constraints: const BoxConstraints(),
          visualDensity: VisualDensity.compact,
        ),
      ),
    );
  }

  String _formatVoiceElapsed(int totalSeconds) {
    final m = (totalSeconds ~/ 60).toString().padLeft(2, '0');
    final s = (totalSeconds % 60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  /// 极简实时转写控制条：纸面质感细条，位于工具栏上方，不遮挡正文。
  Widget _buildVoiceDictationBar({
    required bool isDarkMode,
    required Color iconColor,
    required Color textColor,
    required Color secondaryTextColor,
    required Color dividerColor,
  }) {
    final isPreparing = _isLocalSpeechPreparing;
    final isFinishing = _isLocalSpeechFinishing;
    final isBusy = isPreparing || isFinishing;
    final surfaceColor =
        isDarkMode ? const Color(0xFF1F2326) : const Color(0xFFF6F7F8);
    final statusLabel = isPreparing
        ? '正在准备语音听写…'
        : isFinishing
            ? '正在整理识别结果…'
            : '实时转写';

    return Container(
      margin: const EdgeInsets.fromLTRB(12, 6, 12, 2),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: surfaceColor,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: dividerColor.withValues(alpha: isDarkMode ? 0.35 : 0.55),
          width: 0.8,
        ),
      ),
      child: Row(
        children: [
          if (isBusy)
            SizedBox(
              width: 14,
              height: 14,
              child: CircularProgressIndicator(
                strokeWidth: 1.8,
                color: iconColor,
              ),
            )
          else
            _buildSoundWaveAnimation(iconColor),
          const SizedBox(width: 10),
          Expanded(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: isPreparing ? _cancelLocalSpeechPreparing : null,
              child: Row(
                children: [
                  Flexible(
                    child: Text(
                      statusLabel,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: textColor.withValues(alpha: 0.85),
                        fontSize: 13,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                  if (!isBusy) ...[
                    const SizedBox(width: 8),
                    ValueListenableBuilder<int>(
                      valueListenable: _voiceElapsedSecondsNotifier,
                      builder: (context, elapsedSeconds, _) => Text(
                        _formatVoiceElapsed(elapsedSeconds),
                        style: TextStyle(
                          color: secondaryTextColor,
                          fontSize: 12,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
          if (!isFinishing)
            TextButton(
              onPressed: _cancelSpeechSession,
              style: TextButton.styleFrom(
                foregroundColor: secondaryTextColor,
                padding: const EdgeInsets.symmetric(horizontal: 10),
                minimumSize: const Size(0, 30),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              child: const Text(
                '取消',
                style: TextStyle(fontSize: 13, fontWeight: FontWeight.w500),
              ),
            ),
          if (!isBusy) ...[
            const SizedBox(width: 4),
            FilledButton(
              onPressed: _toggleSpeechRecognition,
              style: FilledButton.styleFrom(
                backgroundColor: iconColor,
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(horizontal: 12),
                minimumSize: const Size(0, 30),
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(8),
                ),
                elevation: 0,
              ),
              child: const Text(
                '完成',
                style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
              ),
            ),
          ],
        ],
      ),
    );
  }

  // 极简紧凑声波条（5 根竖条，随真实音量微幅起伏）
  Widget _buildSoundWaveAnimation(Color color) =>
      ValueListenableBuilder<List<double>>(
        valueListenable: _localWaveLevelsNotifier,
        builder: (context, waveLevels, _) => Row(
          mainAxisSize: MainAxisSize.min,
          children: List.generate(
            waveLevels.length,
            (index) {
              final listening = _isLocalSpeechListening;
              final level = listening
                  ? waveLevels[index]
                  : (_isSpeechUiActive ? 0.15 : 0.0);
              final height = (4 + math.sqrt(level) * 14).clamp(4.0, 18.0);
              return AnimatedContainer(
                duration: const Duration(milliseconds: 110),
                curve: Curves.easeOut,
                width: 2.5,
                height: height,
                margin: const EdgeInsets.symmetric(horizontal: 1.5),
                decoration: BoxDecoration(
                  color: color.withValues(alpha: listening ? 0.88 : 0.5),
                  borderRadius: BorderRadius.circular(1.5),
                ),
              );
            },
          ),
        ),
      );

  // ================ ✨ AI 功能方法 ================

  /// AI 续写
  Future<void> _aiContinueWriting() async {
    final content = _textController.text.trim();

    if (content.isEmpty) {
      SnackBarUtils.showError(
        context,
        AppLocalizationsSimple.of(context)?.aiContentRequired ??
            'Please enter some content first',
      );
      return;
    }

    if (_isAIProcessing) {
      return;
    }

    setState(() => _isAIProcessing = true);

    // 显示持久加载提示（使用主题色）
    ScaffoldMessenger.of(context).hideCurrentSnackBar();
    final isDarkMode = Theme.of(context).brightness == Brightness.dark;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Row(
          children: [
            const SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: Colors.white,
              ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Text(
                AppLocalizationsSimple.of(context)
                        ?.aiContinueWritingProcessing ??
                    '✨ AI is continuing...',
                style: const TextStyle(color: Colors.white, fontSize: 14),
              ),
            ),
          ],
        ),
        duration: const Duration(minutes: 2),
        backgroundColor:
            isDarkMode ? AppTheme.primaryLightColor : AppTheme.primaryColor,
        behavior: SnackBarBehavior.floating,
      ),
    );

    try {
      final appProvider = Provider.of<AppProvider>(context, listen: false);
      final appConfig = appProvider.appConfig;
      final apiKey = appConfig.aiApiKey;
      final apiUrl = appConfig.aiApiUrl;
      final model = appConfig.aiModel;

      if (apiKey == null || apiUrl == null) {
        ScaffoldMessenger.of(context).hideCurrentSnackBar();
        SnackBarUtils.showError(
          context,
          AppLocalizationsSimple.of(context)?.aiConfigRequired ??
              'Please configure AI in settings first',
        );
        setState(() => _isAIProcessing = false);
        return;
      }

      // 🚀 使用革命性引擎（上下文增强 + 质量保证）
      final (continuation, error) = await _aiService.continueWriting(
        content: content,
        apiKey: apiKey,
        apiUrl: apiUrl,
        model: model,
        allNotes: appProvider.notes, // 🔥 传入所有笔记作为上下文
        customPrompt: appConfig.useCustomPrompt
            ? appConfig.customContinuationPrompt
            : null, // 🔥 传递自定义续写提示词
      );
      if (!mounted) {
        return;
      }

      ScaffoldMessenger.of(context).hideCurrentSnackBar();

      if (error != null) {
        SnackBarUtils.showError(context, error);
        setState(() => _isAIProcessing = false);
        return;
      }

      if (continuation != null) {
        // 在光标位置插入续写内容
        final currentText = _textController.text;
        final rawCursorPos = _textController.selection.baseOffset;
        final cursorPos = rawCursorPos < 0
            ? currentText.length
            : rawCursorPos.clamp(0, currentText.length);
        final newText =
            '${currentText.substring(0, cursorPos)}\n\n$continuation${currentText.substring(cursorPos)}';

        _textController.text = newText;
        _textController.selection = TextSelection.collapsed(
          offset: cursorPos + continuation.length + 2,
        );

        SnackBarUtils.showSuccess(
          context,
          AppLocalizationsSimple.of(context)?.aiContinueWritingSuccess ??
              '✅ AI continue completed!',
        );
      }
    } on Object catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).hideCurrentSnackBar();
        SnackBarUtils.showError(context, 'AI 续写失败: $e');
      }
    } finally {
      if (mounted) {
        setState(() => _isAIProcessing = false);
      }
    }
  }

  /// AI 生成标签
  Future<void> _aiGenerateTags() async {
    final content = _textController.text.trim();

    if (content.isEmpty) {
      SnackBarUtils.showError(
        context,
        AppLocalizationsSimple.of(context)?.aiContentRequired ??
            'Please enter some content first',
      );
      return;
    }

    if (_isAIProcessing) {
      return;
    }

    setState(() => _isAIProcessing = true);

    // 显示持久加载提示（使用主题色）
    ScaffoldMessenger.of(context).hideCurrentSnackBar();
    final isDarkMode = Theme.of(context).brightness == Brightness.dark;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Row(
          children: [
            const SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: Colors.white,
              ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Text(
                AppLocalizationsSimple.of(context)?.aiTagsProcessing ??
                    '🏷️ AI is generating tags...',
                style: const TextStyle(color: Colors.white, fontSize: 14),
              ),
            ),
          ],
        ),
        duration: const Duration(minutes: 2),
        backgroundColor:
            isDarkMode ? AppTheme.primaryLightColor : AppTheme.primaryColor,
        behavior: SnackBarBehavior.floating,
      ),
    );

    try {
      final appProvider = Provider.of<AppProvider>(context, listen: false);
      final apiKey = appProvider.appConfig.aiApiKey;
      final apiUrl = appProvider.appConfig.aiApiUrl;
      final model = appProvider.appConfig.aiModel;

      if (apiKey == null || apiUrl == null) {
        ScaffoldMessenger.of(context).hideCurrentSnackBar();
        SnackBarUtils.showError(
          context,
          AppLocalizationsSimple.of(context)?.aiConfigRequired ??
              'Please configure AI in settings first',
        );
        setState(() => _isAIProcessing = false);
        return;
      }

      final (tags, error) = await _aiService.generateTags(
        content: content,
        apiKey: apiKey,
        apiUrl: apiUrl,
        model: model,
        allNotes: appProvider.notes,
      );
      if (!mounted) {
        return;
      }

      ScaffoldMessenger.of(context).hideCurrentSnackBar();

      if (error != null) {
        SnackBarUtils.showError(context, error);
        setState(() => _isAIProcessing = false);
        return;
      }

      if (tags != null && tags.isNotEmpty) {
        // 在内容末尾添加标签
        final tagsText = tags.map((t) => '#$t').join(' ');
        final newText = '$content\n\n$tagsText';

        _textController.text = newText;
        _textController.selection =
            TextSelection.collapsed(offset: newText.length);

        SnackBarUtils.showSuccess(
          context,
          AppLocalizationsSimple.of(context)?.aiTagsSuccess(tags.length) ??
              '✅ Generated ${tags.length} tags!',
        );
      }
    } on Object catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).hideCurrentSnackBar();
        SnackBarUtils.showError(context, 'AI 标签生成失败: $e');
      }
    } finally {
      if (mounted) {
        setState(() => _isAIProcessing = false);
      }
    }
  }
}

/// 九宫格拖动排序时，第 [index] 格应该朝哪个方向挪几格。
///
/// 把网格按行优先展平成一维序列：被拖动的格子从 [from] 移到 [to] 时，中间被
/// 越过的格子依次顶上（或退后）一格。返回值以「格」为单位，[Offset.dx] 是列、
/// [Offset.dy] 是行，*不* 需要挪动时返回 null。
///
/// 抽成纯函数是为了能直接测跨行这类边界：第二行第一列被推挤时要斜着走
/// （dx = 1, dy = -1），单看一维下标很容易算错。
@visibleForTesting
Offset? gridSwapSteps({
  required int index,
  required int from,
  required int to,
  required int columns,
}) {
  if (columns <= 0 || from == to || index == from) {
    return null;
  }
  final int target;
  if (from < to) {
    // 往后拖：区间 (from, to] 的格子各退一格
    if (index <= from || index > to) {
      return null;
    }
    target = index - 1;
  } else {
    // 往前拖：区间 [to, from) 的格子各进一格
    if (index >= from || index < to) {
      return null;
    }
    target = index + 1;
  }
  final colDelta = (target % columns) - (index % columns);
  final rowDelta = (target ~/ columns) - (index ~/ columns);
  if (colDelta == 0 && rowDelta == 0) {
    return null;
  }
  return Offset(colDelta.toDouble(), rowDelta.toDouble());
}

// 媒体项：图片或视频。一条笔记只允许其中一种（见 [_pickVideo]）。
class _ImageItem {
  _ImageItem({
    required this.path,
    required this.alt,
    this.isVideo = false,
    this.sizeBytes = 0,
  });
  final String path;
  final String alt;

  /// 视频与图片走同一套插入 / 锚点机制，只在渲染上分流。
  final bool isVideo;

  /// 视频体积（用于卡片上的体积标签）。
  final int sizeBytes;

  // 复制方法，用于更新状态
  _ImageItem copyWith({
    String? path,
    String? alt,
    bool? isVideo,
    int? sizeBytes,
  }) =>
      _ImageItem(
        path: path ?? this.path,
        alt: alt ?? this.alt,
        isVideo: isVideo ?? this.isVideo,
        sizeBytes: sizeBytes ?? this.sizeBytes,
      );
}
