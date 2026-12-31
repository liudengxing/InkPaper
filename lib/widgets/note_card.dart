import 'dart:async';
import 'dart:io';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter_slidable/flutter_slidable.dart';
import 'package:go_router/go_router.dart';
import 'package:inkpaper/l10n/app_localizations_simple.dart';
import 'package:inkpaper/models/note_model.dart';
import 'package:inkpaper/providers/app_provider.dart';
import 'package:inkpaper/screens/image_viewer_screen.dart';
import 'package:inkpaper/themes/app_theme.dart';
import 'package:inkpaper/utils/image_cache_manager.dart'; // 🔥 添加长期缓存管理器
import 'package:inkpaper/utils/image_decode_width.dart';
import 'package:inkpaper/utils/memos_content_helper.dart';
import 'package:inkpaper/utils/note_preview_builder.dart';
import 'package:inkpaper/utils/note_reference.dart';
import 'package:inkpaper/utils/note_timestamp_format.dart';
import 'package:inkpaper/utils/snackbar_utils.dart';
import 'package:inkpaper/utils/tag_utils.dart' as tag_utils;
import 'package:inkpaper/utils/text_style_helper.dart';
import 'package:inkpaper/utils/todo_parser.dart';
import 'package:inkpaper/widgets/live_photo_badge.dart';
import 'package:inkpaper/widgets/note_actions_ui.dart';
import 'package:inkpaper/widgets/note_card_recordings_bar.dart';
import 'package:inkpaper/widgets/note_image_grid.dart';
import 'package:inkpaper/widgets/note_more_options_menu.dart';
import 'package:inkpaper/widgets/note_preview_text.dart';
import 'package:inkpaper/widgets/note_thumbnail.dart';
import 'package:inkpaper/widgets/note_video_card.dart';
import 'package:inkpaper/widgets/saveable_image.dart';
import 'package:provider/provider.dart';

/// 卡片时间戳格式。
///
/// 格式化器与缩减规则抽到 `utils/note_timestamp_format.dart`，与详情页共用。

class NoteCard extends StatefulWidget {
  const NoteCard({
    required this.note,
    required this.onEdit,
    required this.onDelete,
    required this.onPin,
    this.onNoteUpdated, // 新增：笔记更新回调（用于统一组件）
    this.disableTagNavigation = false, // 🎯 是否禁用标签点击跳转（避免无限嵌套）
    this.onTagTap,
    this.highlightQuery,
    this.isExample = false, // 示例笔记：更多菜单里的删除也走 onDelete
    this.playDeleteExit,
    super.key,
  });
  final Note note; // 🚀 直接传递完整Note对象，避免查找
  final VoidCallback onEdit;
  final VoidCallback onDelete;
  final VoidCallback onPin;
  final VoidCallback? onNoteUpdated; // 可选的笔记更新回调
  final bool isExample; // 是否为示例笔记（未落库）

  /// 删除时先播放「行从右往左退出」的动效，动效结束再真删。
  /// 卡片自己不知道所在列表长什么样，由列表页注入。
  final Future<void> Function()? playDeleteExit;
  final bool disableTagNavigation; // 是否禁用标签跳转
  final ValueChanged<String>? onTagTap;
  final String? highlightQuery;

  // 🚀 便捷访问属性
  String get content => note.content;

  /// 卡片右上角展示的时间：统一用创建时间，与详情页一致。
  ///
  /// 之前取的是 updatedAt，而详情页展示 createdAt、首页默认又按 createdAt 排序，
  /// 结果同一条笔记在列表里和详情里是两个时间，列表的日期顺序看起来也乱。
  /// 编辑时间本身还会随待办勾选、同步不断变化，不适合当"这条笔记是什么时候写的"。
  DateTime get timestamp => note.createdAt;
  List<String> get tags => note.tags;
  bool get isPinned => note.isPinned;
  String get id => note.id;

  @override
  State<NoteCard> createState() => _NoteCardState();
}

class _CardDoubleTapRecognizer extends DoubleTapGestureRecognizer {
  late bool Function(Offset position) isOnExpansionButton;

  // 让按钮的单击在抬手时完成，避免卡片双击编辑扣住这次手势约 300ms。
  @override
  bool isPointerAllowed(PointerDownEvent event) =>
      !isOnExpansionButton(event.position) && super.isPointerAllowed(event);
}

class _NoteCardState extends State<NoteCard>
    with SingleTickerProviderStateMixin {
  // Feed cards collapse only the text body. Media is laid out separately.
  static const int _maxLines = 6;

  // 懒创建按压缩放控制器：列表滑动经过的卡片从未被按下，不必每张预建 Ticker / AnimationController。
  AnimationController? _controller;
  Animation<double>? _scaleAnimation;
  final ValueNotifier<bool> _expandedNotifier = ValueNotifier<bool>(false);
  final GlobalKey _expansionButtonKey = GlobalKey();
  Note? _optimisticNote;

  // 按当前 Note 实例缓存媒体路径、预览结果与 Live 图判断，避免每次 build 重复扫正则和 stat 磁盘。
  Note? _derivedNote;
  NoteMediaPaths _cachedMediaPaths = NoteMediaPaths.empty;
  NotePreview _cachedPreview = NotePreview.empty;
  String _cachedExpansionText = '';
  final Map<String, bool> _livePhotoCache = <String, bool>{};

  /// 估算「全文」按钮是否必要，不再做 TextPainter 精确测量。
  /// 只扫描前 600 个字符：6 行预览最多用到一两百字，足够判断。

  Note get _effectiveNote => _optimisticNote ?? widget.note;

  void _ensureDerivedData(Note note) {
    if (identical(_derivedNote, note)) {
      return;
    }
    _derivedNote = note;
    _cachedMediaPaths = MemosContentHelper.extractNoteMediaPaths(note);
    _cachedPreview = NotePreviewCache.resolve(note.content);
    _cachedExpansionText =
        MemosContentHelper.previewTextForExpansion(_cachedPreview.text);
    _livePhotoCache.clear();
  }

  bool _shouldShowLivePhotoBadge(String imagePath) =>
      _livePhotoCache.putIfAbsent(
        imagePath,
        () => LivePhotoBadge.shouldShow(imagePath),
      );

  AnimationController _ensurePressController() {
    final existing = _controller;
    if (existing != null) {
      return existing;
    }
    final created = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 150),
    );
    _controller = created;
    _scaleAnimation = Tween<double>(begin: 0, end: 1).animate(
      CurvedAnimation(parent: created, curve: Curves.easeInOut),
    );
    return created;
  }

  void _handlePressDown() {
    final hadController = _controller != null;
    final controller = _ensurePressController();
    if (!hadController && mounted) {
      setState(() {});
    }
    unawaited(controller.forward());
  }

  void _handlePressRelease() {
    final controller = _controller;
    if (controller != null) {
      unawaited(controller.reverse());
    }
  }

  @override
  void initState() {
    super.initState();
  }

  @override
  void didUpdateWidget(covariant NoteCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_optimisticNote != null &&
        (oldWidget.note.id != widget.note.id ||
            oldWidget.note.content != widget.note.content ||
            oldWidget.note.updatedAt != widget.note.updatedAt)) {
      _optimisticNote = null;
    }
  }

  @override
  void dispose() {
    _controller?.dispose();
    _expandedNotifier.dispose();
    super.dispose();
  }

  Future<void> _copyNoteContent() async {
    final text = MemosContentHelper.previewVisibleText(widget.content).trim();
    final copyText = text.isEmpty ? widget.content.trim() : text;
    if (copyText.isEmpty) {
      return;
    }

    await Clipboard.setData(ClipboardData(text: copyText));
    if (!mounted) {
      return;
    }
    unawaited(HapticFeedback.selectionClick());
    SnackBarUtils.showSuccess(context, '已复制笔记内容');
  }

  // 处理标签和Markdown内容
  Widget _buildContent() {
    final isDarkMode = Theme.of(context).brightness == Brightness.dark;
    final note = _effectiveNote;
    _ensureDerivedData(note);

    final mediaPaths = _cachedMediaPaths;
    final imagePaths = mediaPaths.images;
    // 视频与图片互斥，一条笔记最多一段，取第一条即可
    final videoPaths = mediaPaths.videos;

    // 轻量预览：一次解析成纯文本 + 样式区间，渲染侧只产出一个 Text.rich。
    final preview = _cachedPreview;
    final hasTextContent = !preview.isEmpty;

    // 用实际显示的正文估算行数，避免为了「展开」重新解析原文。
    final expansionText = _cachedExpansionText;

    return LayoutBuilder(
      builder: (context, constraints) {
        final availableWidth = constraints.maxWidth;
        final needsExpansion = note.content.length > defaultPreviewParseLimit ||
            _shouldOfferExpansion(
              expansionText,
              availableWidth,
              AppTextStyles.bodyLarge(context, height: 1.6).fontSize ?? 15,
            );

        // 计算图片网格尺寸（对齐详情页 NoteImageGrid 微信朋友圈式动态列数）
        const spacing = 6.0;
        final imageCount = imagePaths.length > 9 ? 9 : imagePaths.length;
        final columns = NoteImageGrid.columnsForCount(imageCount);
        final imageWidth = columns == 1
            ? (availableWidth * 0.65).clamp(0.0, 220.0)
            : (availableWidth - spacing * (columns - 1)) / columns;
        final rowsNeeded =
            imageCount == 0 ? 0 : ((imageCount - 1) ~/ columns + 1);

        // 解码尺寸按格子实际像素宽度定，不要固定 720：
        // 动态网格每格宽度随列数变化，固定 720 宽会多解出大量多余像素，
        // 十几张图就能把 ImageCache 顶满并触发反复回收。
        final decodeWidth =
            (imageWidth * MediaQuery.devicePixelRatioOf(context)).round();

        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (hasTextContent || needsExpansion)
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  ValueListenableBuilder<bool>(
                    valueListenable: _expandedNotifier,
                    builder: (context, isExpanded, child) => NotePreviewText(
                      content: note.content,
                      trimTrailingWhitespace:
                          imagePaths.isNotEmpty || videoPaths.isNotEmpty,
                      parseLimit: isExpanded
                          ? note.content.length
                          : defaultPreviewParseLimit,
                      style: AppTextStyles.bodyLarge(
                        context,
                        height: 1.6,
                        color: isDarkMode
                            ? AppTheme.darkTextPrimaryColor
                            : AppTheme.textPrimaryColor,
                      ),
                      accentColor: isDarkMode
                          ? AppTheme.primaryLightColor
                          : AppTheme.primaryColor,
                      maxLines:
                          (!isExpanded && needsExpansion) ? _maxLines : null,
                      highlightQuery: widget.highlightQuery,
                      onCheckboxTap: _toggleTodoItem,
                      onLinkTap: (href) {
                        final id = NoteReference.targetFromHref(href);
                        if (id != null && id.isNotEmpty) {
                          context.push('/note/${Uri.encodeComponent(id)}');
                        } else {
                          _openNote(context);
                        }
                      },
                      // 正文里的 #标签 可点击：直接进该标签的笔记列表，
                      // 比先跳详情再找标签少一步（标签页复用现有路由与筛选逻辑）
                      onTagTap: (tagPath) => context.pushNamed(
                        'tag-notes',
                        queryParameters: {'tag': tagPath},
                      ),
                    ),
                  ),
                  if (needsExpansion)
                    ValueListenableBuilder<bool>(
                      valueListenable: _expandedNotifier,
                      builder: (context, isExpanded, _) => GestureDetector(
                        key: _expansionButtonKey,
                        onTap: () {
                          // 🎯 切换展开/收起状态
                          _expandedNotifier.value = !_expandedNotifier.value;
                        },
                        behavior: HitTestBehavior.opaque,
                        child: Padding(
                          padding: const EdgeInsets.only(top: 4, bottom: 4),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                isExpanded
                                    ? (AppLocalizationsSimple.of(context)
                                            ?.collapse ??
                                        '收起')
                                    : (AppLocalizationsSimple.of(context)
                                            ?.fullText ??
                                        '展开'), // flomo 用「展开」，比「全文」更短
                                style: AppTextStyles.bodyMedium(
                                  context,
                                  color: isDarkMode
                                      ? AppTheme.primaryLightColor
                                      : AppTheme.primaryColor,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                              const SizedBox(width: 2),
                              Icon(
                                isExpanded
                                    ? Icons.keyboard_arrow_up
                                    : Icons.keyboard_arrow_down,
                                size: 16,
                                color: isDarkMode
                                    ? AppTheme.primaryLightColor
                                    : AppTheme.primaryColor,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            if (videoPaths.isNotEmpty)
              Padding(
                padding: EdgeInsets.only(top: hasTextContent ? 10.0 : 0),
                child: NoteVideoCard(
                  videoPath: videoPaths.first,
                  height: 180,
                ),
              )
            else if (imagePaths.isNotEmpty)
              Padding(
                padding: EdgeInsets.only(top: hasTextContent ? 10.0 : 0),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    for (var row = 0; row < rowsNeeded; row++) ...[
                      if (row > 0) const SizedBox(height: spacing),
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          for (var col = 0; col < columns; col++)
                            if (row * columns + col < imageCount) ...[
                              if (col > 0) const SizedBox(width: spacing),
                              Builder(
                                builder: (context) {
                                  final index = row * columns + col;
                                  final imageItem = SizedBox(
                                    width: imageWidth,
                                    height: imageWidth,
                                    child: _buildUniformImageItem(
                                      imagePaths[index],
                                      imagePaths: imagePaths,
                                      index: index,
                                      decodeWidth: decodeWidth,
                                    ),
                                  );

                                  if (index != 8 || imagePaths.length <= 9) {
                                    return imageItem;
                                  }

                                  return SizedBox(
                                    width: imageWidth,
                                    height: imageWidth,
                                    child: Stack(
                                      fit: StackFit.expand,
                                      children: [
                                        imageItem,
                                        Material(
                                          color: Colors.transparent,
                                          child: InkWell(
                                            onTap: () =>
                                                _showAllImages(imagePaths),
                                            child: Container(
                                              decoration: BoxDecoration(
                                                color: Colors.black
                                                    .withValues(alpha: 0.6),
                                                borderRadius:
                                                    BorderRadius.circular(8),
                                              ),
                                              alignment: Alignment.center,
                                              child: Text(
                                                '+${imagePaths.length - 8}',
                                                style: const TextStyle(
                                                  color: Colors.white,
                                                  fontSize: 16,
                                                  fontWeight: FontWeight.bold,
                                                ),
                                              ),
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  );
                                },
                              ),
                            ],
                        ],
                      ),
                    ],
                  ],
                ),
              ),
            if (!widget.isExample)
              NoteCardRecordingsBar(
                noteId: note.id,
                hasTextAbove: hasTextContent ||
                    videoPaths.isNotEmpty ||
                    imagePaths.isNotEmpty,
              ),
          ],
        );
      },
    );
  }

  /// 估算文本是否超过 [_maxLines] 行。
  ///
  /// 用字符宽度估算替代 `TextPainter.layout`：后者每张卡片每次 build 都要
  /// 跑一遍完整文本排版，是列表滚动时最贵的一步。这里宽度按字号折算，
  /// 全角字符记 1 个、半角记 0.55 个，误差只影响「全文」按钮是否出现，
  /// 不影响文本本身的截断（`Text.rich` 的 ellipsis 会兜底）。
  bool _shouldOfferExpansion(
    String text,
    double maxWidth,
    double fontSize,
  ) {
    if (maxWidth <= 0 || fontSize <= 0) {
      return false;
    }

    // 只扫前 600 字符，6 行预览用不到更多
    final sample = text.length > 600 ? text.substring(0, 600) : text;
    final charsPerLine = (maxWidth / fontSize).floor();
    if (charsPerLine <= 0) {
      return false;
    }

    var lines = 0;
    for (final segment in sample.split('\n')) {
      final visual = _visualLength(segment);
      lines += visual == 0 ? 1 : (visual / charsPerLine).ceil();
      if (lines > _maxLines) {
        return true;
      }
    }
    return false;
  }

  double _visualLength(String value) {
    var width = 0.0;
    for (var i = 0; i < value.length; i++) {
      final code = value.codeUnitAt(i);
      // 拉丁字符、数字、常见半角标点按 0.55 折算，CJK 与全角按 1
      width += code < 0x2E80 ? 0.55 : 1.0;
    }
    return width;
  }

  /// 解码前的静态占位块。
  ///
  /// 刻意不放转圈动画：N 张图同时等待时，N 个逐帧动画会让整张卡片每帧重绘，
  /// 反而比空占位更卡。
  Widget _buildThumbPlaceholder() {
    final isDarkMode = Theme.of(context).brightness == Brightness.dark;
    return ColoredBox(
      color: isDarkMode ? AppTheme.darkCardColor : Colors.grey[200]!,
    );
  }

  // 构建统一大小的单个图片项
  Widget _buildUniformImageItem(
    String imagePath, {
    List<String>? imagePaths,
    int index = 0,
    int? decodeWidth,
  }) {
    try {
      final source = NoteThumbnail.localSource(imagePath);
      final thumb = NoteThumbnail.peek(source, _memDecodeWidth(decodeWidth));
      final cachedInMemory = thumb != null &&
          PaintingBinding.instance.imageCache.containsKey(FileImage(thumb));
      return GestureDetector(
        onTap: () => _showFullscreenImage(
          imagePath,
          imagePaths: imagePaths,
          initialIndex: index,
        ),
        child: Container(
          width: double.infinity,
          height: 120, // 添加明确的高度
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(8),
            color: Colors.grey[200],
          ),
          child: Stack(
            fit: StackFit.expand,
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: _DeferredThumbnail(
                  key: ValueKey((imagePath, _memDecodeWidth(decodeWidth))),
                  immediate: cachedInMemory,
                  placeholder: _buildThumbPlaceholder(),
                  builder: () => _buildImageWidget(
                    imagePath,
                    context,
                    decodeWidth: decodeWidth,
                    localSource: source,
                    knownThumb: thumb,
                  ),
                ),
              ),
              // Live 图：右下角之外最容易看到的位置，缩略图只有 120 高
              if (_shouldShowLivePhotoBadge(imagePath))
                const Positioned(
                  right: 6,
                  top: 6,
                  child: LivePhotoBadge(),
                ),
            ],
          ),
        ),
      );
    } on Object catch (e) {
      if (kDebugMode) {
        debugPrint('Error building image item: $e for path $imagePath');
      }
      return DecoratedBox(
        decoration: BoxDecoration(
          color: Colors.grey[300],
          borderRadius: BorderRadius.circular(8),
        ),
        child: Center(child: Icon(Icons.broken_image, color: Colors.grey[600])),
      );
    }
  }

  // 显示所有图片
  void _showAllImages(List<String> imagePaths) {
    try {
      ImageViewerScreen.open(context, imagePaths: imagePaths);
    } on Object catch (e) {
      if (kDebugMode) {
        debugPrint('Error showing all images: $e');
      }
      SnackBarUtils.showError(
        context,
        AppLocalizationsSimple.of(context)?.cannotDisplayImage ?? '无法显示图片',
      );
    }
  }

  // 显示全屏图片
  void _showFullscreenImage(
    String imagePath, {
    List<String>? imagePaths,
    int initialIndex = 0,
  }) {
    try {
      final paths = imagePaths ?? [imagePath];
      ImageViewerScreen.open(
        context,
        imagePaths: paths,
        initialIndex: initialIndex,
      );
    } on Object catch (e) {
      if (kDebugMode) {
        debugPrint('Error showing fullscreen image: $e');
      }
      SnackBarUtils.showError(
        context,
        AppLocalizationsSimple.of(context)?.cannotDisplayImage ?? '无法显示图片',
      );
    }
  }

  // 🎯 切换指定索引的待办事项
  void _toggleTodoItem(int todoIndex) {
    final currentNote = _effectiveNote;
    final todos = TodoParser.parseTodos(currentNote.content);
    if (todoIndex < 0 || todoIndex >= todos.length) {
      if (kDebugMode) {
        debugPrint('NoteCard: 待办事项索引越界 $todoIndex/${todos.length}');
      }
      return;
    }

    // 切换待办事项的状态
    final todo = todos[todoIndex];
    final newContent =
        TodoParser.toggleTodoAtLine(currentNote.content, todo.lineNumber);

    if (kDebugMode) {
      debugPrint(
        'NoteCard: 切换待办事项 #$todoIndex 行${todo.lineNumber}: "${todo.text}"',
      );
    }

    setState(() {
      _optimisticNote = currentNote.copyWith(
        content: newContent,
        updatedAt: DateTime.now(),
        tags: tag_utils.extractTagsFromContent(newContent),
        isSynced: false,
      );
    });

    // 更新笔记
    final appProvider = Provider.of<AppProvider>(context, listen: false);
    appProvider.updateNote(currentNote, newContent).then((success) {
      if (kDebugMode) {
        debugPrint('NoteCard: 待办事项状态已更新 success=$success');
      }
      if (!mounted) {
        return;
      }
      if (!success) {
        setState(() {
          _optimisticNote = null;
        });
        SnackBarUtils.showError(
          context,
          AppLocalizationsSimple.of(context)?.updateFailed ?? '更新失败',
        );
      }
    }).catchError((error) {
      if (kDebugMode) {
        debugPrint('NoteCard: 更新待办事项失败: $error');
      }
      if (!mounted) {
        return;
      }
      setState(() {
        _optimisticNote = null;
      });
      SnackBarUtils.showError(
        context,
        AppLocalizationsSimple.of(context)?.updateFailed ?? '更新失败',
      );
    });
  }

  // 构建图片组件，支持不同类型的图片源，支持长按保存
  /// 卡片格子的解码宽度（物理像素），与九宫格、编辑器共用的档位口径一致。
  int _memDecodeWidth(int? decodeWidth) => decodeWidth == null
      ? 720
      : gridTileDecodeWidth(decodeWidth.toDouble(), 1);

  Widget _buildImageWidget(
    String imagePath,
    BuildContext context, {
    int? decodeWidth,
    File? localSource,
    File? knownThumb,
  }) {
    // 缩略图按卡片格子的实际像素宽度解码；全屏查看由 ImageViewerScreen 自己加载原图。
    // 网格缩略图统一收敛到 480/720 两个粗档，与详情页九宫格共用同一份缓存，
    // 进出详情时不必把同一批图重新解码一遍。
    final memWidth = _memDecodeWidth(decodeWidth);
    try {
      if (localSource != null) {
        return NoteThumbnail(
          source: localSource,
          width: memWidth,
          cachedThumbnail: knownThumb,
          placeholder: _buildThumbPlaceholder(),
          errorBuilder: (context, error, stackTrace) => Center(
            child: Icon(Icons.broken_image, color: Colors.grey[600]),
          ),
        );
      }

      if (imagePath.startsWith('http://') || imagePath.startsWith('https://')) {
        // 🚀 网络图片 - 90天长期缓存，支持长按保存
        return SaveableImage(
          imageUrl: imagePath,
          child: CachedNetworkImage(
            imageUrl: imagePath,
            cacheManager: ImageCacheManager.authImageCache, // 🔥 90天缓存
            fit: BoxFit.cover,
            memCacheWidth: memWidth,
            fadeInDuration: const Duration(milliseconds: 150),
            fadeOutDuration: const Duration(milliseconds: 50),
            placeholder: (context, url) => Container(
              color: Colors.grey[300],
              child: const SizedBox(),
            ),
            errorWidget: (context, url, error) {
              // 🔥 离线模式：即使网络失败，也尝试从缓存加载
              return FutureBuilder<File?>(
                future: _getCachedImageFile(url),
                builder: (context, snapshot) {
                  if (snapshot.hasData && snapshot.data != null) {
                    return Image.file(
                      snapshot.data!,
                      fit: BoxFit.cover,
                      cacheWidth: memWidth,
                      gaplessPlayback: true,
                      filterQuality: FilterQuality.low,
                    );
                  }
                  return Container(
                    color: Colors.grey[300],
                    child: Icon(
                      Icons.broken_image,
                      color: Colors.grey[600],
                      size: 20,
                    ),
                  );
                },
              );
            },
          ),
        );
      }

      // 默认情况
      // if (kDebugMode) debugPrint('NoteCard: 未知图片路径格式: $imagePath');
      return Center(child: Icon(Icons.broken_image, color: Colors.grey[600]));
    } on Object catch (e) {
      if (kDebugMode) {
        debugPrint('Error in _buildImageWidget: $e for $imagePath');
      }
      return Center(child: Icon(Icons.broken_image, color: Colors.grey[600]));
    }
  }

  // 🔥 从缓存获取图片文件（离线模式）
  Future<File?> _getCachedImageFile(String url) async {
    try {
      final fileInfo =
          await ImageCacheManager.authImageCache.getFileFromCache(url);
      return fileInfo?.file;
    } on Object catch (e) {
      if (kDebugMode) {
        debugPrint('获取缓存图片失败: $e');
      }
      return null;
    }
  }

  // 显示更多选项菜单（使用统一组件，和详情页完全相同的功能）
  void _showMoreOptions(BuildContext context) {
    NoteMoreOptionsMenu.show(
      context: context,
      note: widget.note,
      onNoteUpdated: widget.onNoteUpdated, // 传递回调
      onDeleteOverride: widget.isExample ? widget.onDelete : null,
      playDeleteExit: widget.playDeleteExit,
    );
  }

  /// 进详情前先把图片预取掉：解码/读缓存挤进路由转场，详情首帧不再等图。
  void _precacheDetailImages(BuildContext context) {
    if (widget.isExample) {
      return;
    }
    final imagePaths = MemosContentHelper.extractNoteImagePaths(widget.note);
    if (imagePaths.isEmpty) {
      return;
    }
    NoteImageGrid.precacheNoteImages(context, imagePaths);
  }

  /// 侧滑操作项：圆形小图标 + 文字（flomo 风格）。
  ///
  /// 背景保持透明，露出页面底色，而不是一整条彩色块。
  Widget _buildSlideAction({
    required IconData icon,
    required String label,
    required Color color,
    required VoidCallback onPressed,
  }) {
    final isDarkMode = Theme.of(context).brightness == Brightness.dark;
    return CustomSlidableAction(
      onPressed: (actionContext) {
        unawaited(Slidable.of(actionContext)?.close());
        onPressed();
      },
      backgroundColor: Colors.transparent,
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: color.withValues(alpha: isDarkMode ? 0.2 : 0.12),
              shape: BoxShape.circle,
            ),
            child: Icon(icon, size: 19, color: color),
          ),
          const SizedBox(height: 6),
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: 11,
              height: 1.1,
              color: isDarkMode ? Colors.grey[400] : Colors.grey[700],
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isDarkMode = Theme.of(context).brightness == Brightness.dark;
    final cardColor = isDarkMode ? AppTheme.darkCardColor : Colors.white;
    final cardShadow = isDarkMode
        ? null
        : [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.025),
              blurRadius: 6,
              offset: const Offset(0, 1),
            ),
          ];
    // 圆角对齐 flomo：卡片=cornerRadiusLarge(12)，图片=cornerRadiusMedium(6)
    final cardRadius = BorderRadius.circular(12);
    final borderColor = widget.isPinned
        ? AppTheme.primaryColor.withValues(alpha: isDarkMode ? 0.5 : 0.32)
        : (isDarkMode
            ? Colors.white.withValues(alpha: 0.06)
            : Colors.black.withValues(alpha: 0.05));

    return Container(
      // 间距对齐 flomo：左右 12dp，卡片之间 8dp（flomo 的卡片是紧贴的窄缝）
      margin: const EdgeInsets.fromLTRB(
        12,
        0,
        12,
        8,
      ),
      child: ClipRRect(
        borderRadius: cardRadius,
        child: Slidable(
          key: ValueKey(widget.id),
          dragStartBehavior: DragStartBehavior.start,
          // flomo 式滑出：小圆图标 + 文字，底色透明，不糊一大块颜色
          endActionPane: ActionPane(
            motion: const DrawerMotion(),
            extentRatio: 0.23,
            children: [
              _buildSlideAction(
                icon: Icons.hub_outlined,
                label:
                    AppLocalizationsSimple.of(context)?.relatedNotes ?? '相关笔记',
                color: AppTheme.primaryColor,
                onPressed: () => NoteActionsUi.showRelatedNotes(
                  context: context,
                  note: widget.note,
                ),
              ),
            ],
          ),
          child: _buildPressableCardBody(
            cardColor: cardColor,
            cardRadius: cardRadius,
            cardShadow: cardShadow,
            borderColor: borderColor,
            isDarkMode: isDarkMode,
          ),
        ), // 🔥 Slidable 结束
      ), // 🔥 ClipRRect 结束
    );
  }

  void _openNote(BuildContext context) {
    if (widget.isExample) {
      widget.onEdit();
      return;
    }
    _precacheDetailImages(context);
    context.push('/note/${Uri.encodeComponent(widget.id)}');
  }

  Widget _buildPressableCardBody({
    required Color cardColor,
    required BorderRadius cardRadius,
    required List<BoxShadow>? cardShadow,
    required Color borderColor,
    required bool isDarkMode,
  }) {
    final cardBody = _buildCardBody(
      cardColor: cardColor,
      cardRadius: cardRadius,
      cardShadow: cardShadow,
      borderColor: borderColor,
      isDarkMode: isDarkMode,
    );
    final controller = _controller;
    final scaleAnimation = _scaleAnimation;
    if (controller == null || scaleAnimation == null) {
      return cardBody;
    }
    return AnimatedBuilder(
      animation: controller,
      // 静态子树交给 child。否则按下时的缩放动画会按帧重建整棵卡片
      // 子树：正文预览、待办 span 切分、图片网格全部重跑一遍。
      child: cardBody,
      builder: (context, child) => Transform.scale(
        scale: 1.0 - (scaleAnimation.value * 0.03),
        child: child,
      ),
    );
  }

  /// 卡片静态内容。
  ///
  /// 从 build 抽出是为了让 `AnimatedBuilder` 通过 `child` 复用：按下缩放的
  /// 每一帧只需要重建一个 `Transform`，不必重跑正文预览、span 切分和图片网格。
  Widget _buildCardBody({
    required Color cardColor,
    required BorderRadius cardRadius,
    required List<BoxShadow>? cardShadow,
    required Color borderColor,
    required bool isDarkMode,
  }) {
    final body = GestureDetector(
      onTapDown: (_) => _handlePressDown(),
      onTapUp: (_) => _handlePressRelease(),
      onTapCancel: _handlePressRelease,
      onTap: () => _openNote(context),
      onLongPress: _copyNoteContent,
      behavior: HitTestBehavior.translucent,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: cardColor,
          borderRadius: cardRadius,
          boxShadow: cardShadow,
          border: Border.all(
            color: borderColor,
            width: widget.isPinned ? 1 : 0.5,
          ),
        ),
        child: Padding(
          // 顶部收窄：时间行本身很薄，14 的留白会把正文整体压下去
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    formatNoteTimestamp(widget.timestamp),
                    style: TextStyle(
                      // 对齐 flomo：fontTiny 10sp + textSubtle(#949494)，比正文更小更细
                      fontSize: 10,
                      height: 1.1,
                      fontWeight: FontWeight.w300,
                      letterSpacing: 0.2,
                      color: isDarkMode
                          ? AppTheme.darkTimestampColor
                          : AppTheme.timestampColor,
                    ),
                  ),
                  Builder(
                    builder: (btnContext) => SizedBox(
                      // 头部做薄：32 → 28，按钮不再决定整行高度
                      width: 28,
                      height: 28,
                      child: IconButton(
                        tooltip:
                            AppLocalizationsSimple.of(context)?.more ?? '更多',
                        icon: Icon(
                          Icons.more_horiz,
                          color: isDarkMode
                              ? AppTheme.darkTextSecondaryColor
                              : AppTheme.textPrimaryColor,
                          size: 16,
                        ),
                        padding: EdgeInsets.zero,
                        visualDensity: VisualDensity.compact,
                        constraints: const BoxConstraints(),
                        onPressed: () => _showMoreOptions(btnContext),
                      ),
                    ),
                  ),
                ],
              ),
              // flomo 的 card_header marginBottom 是 4dp，这里同步收紧
              const SizedBox(height: 4),
              Flexible(
                child: _buildContent(),
              ),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Flexible(child: _buildReferences()),
                ],
              ),
            ],
          ),
        ),
      ),
    );
    return RawGestureDetector(
      gestures: {
        _CardDoubleTapRecognizer:
            GestureRecognizerFactoryWithHandlers<_CardDoubleTapRecognizer>(
          _CardDoubleTapRecognizer.new,
          (recognizer) {
            recognizer
              ..isOnExpansionButton = _isOnExpansionButton
              ..onDoubleTap = () => widget.onEdit();
          },
        ),
      },
      child: body,
    );
  }

  bool _isOnExpansionButton(Offset position) {
    final box = _expansionButtonKey.currentContext?.findRenderObject();
    return box is RenderBox &&
        box.hasSize &&
        (Offset.zero & box.size).contains(box.globalToLocal(position));
  }

  // 构建引用和被引用的小图标
  Widget _buildReferences() {
    final isDarkMode = Theme.of(context).brightness == Brightness.dark;
    final referenceColor =
        isDarkMode ? AppTheme.primaryLightColor : AppTheme.primaryColor;

    final currentNote = widget.note;

    // 如果没有引用关系，返回空Widget
    if (currentNote.relations.isEmpty) {
      return const SizedBox.shrink();
    }

    // 分析引用关系
    final outgoingRefs = <Map<String, dynamic>>[]; // 当前笔记引用的其他笔记（↗）
    final incomingRefs = <Map<String, dynamic>>[]; // 其他笔记引用当前笔记（↖）

    final currentId = widget.id;

    // 检查当前笔记的引用关系
    for (final relation in currentNote.relations) {
      final type = relation['type'];
      if (type == 1 || type == 'REFERENCE') {
        final memoId = relation['memoId']?.toString();
        if (memoId == currentId || memoId == null || memoId.isEmpty) {
          outgoingRefs.add(relation);
        }
      }
    }

    // 检查当前笔记的被引用关系
    for (final relation in currentNote.relations) {
      final type = relation['type'];
      if (type == 'REFERENCED_BY') {
        final relatedMemoId = relation['relatedMemoId']?.toString();
        if (relatedMemoId == currentId) {
          incomingRefs.add(relation);
        }
      }
    }

    if (outgoingRefs.isEmpty && incomingRefs.isEmpty) {
      return const SizedBox.shrink();
    }

    // 返回简洁的角标样式（只显示引用图标）
    return Container(
      margin: const EdgeInsets.only(top: 8),
      constraints: const BoxConstraints(), // 防止溢出
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          // 引用其他笔记的图标（↗）
          if (outgoingRefs.isNotEmpty)
            InkWell(
              onTap: () => _showReferencesSheet(currentNote),
              borderRadius: BorderRadius.circular(4),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                margin: const EdgeInsets.only(right: 6),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.north_east, // 右斜上方箭头
                      size: 12,
                      color: referenceColor,
                    ),
                    const SizedBox(width: 3),
                    Text(
                      '${outgoingRefs.length}',
                      style: TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w600,
                        color: referenceColor,
                      ),
                    ),
                  ],
                ),
              ),
            ),

          // 被其他笔记引用的图标（↖）
          if (incomingRefs.isNotEmpty)
            InkWell(
              onTap: () => _showReferencesSheet(currentNote),
              borderRadius: BorderRadius.circular(4),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.north_west, // 左斜上方箭头
                      size: 12,
                      color: referenceColor,
                    ),
                    const SizedBox(width: 3),
                    Text(
                      '${incomingRefs.length}',
                      style: TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.w600,
                        color: referenceColor,
                      ),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }

  // 📝 显示引用关系侧边栏
  void _showReferencesSheet(Note note) {
    NoteActionsUi.showReferences(
      context: context,
      note: note,
    );
  }
}

/// 先占位、延迟挂载的缩略图。
/// 冷图片跨卡片共享每帧的加载额度，命中内存图片缓存则直接显示。
class _DeferredThumbnail extends StatefulWidget {
  const _DeferredThumbnail({
    required this.placeholder,
    required this.builder,
    this.immediate = false,
    super.key,
  });

  final Widget placeholder;
  final Widget Function() builder;
  final bool immediate;

  @override
  State<_DeferredThumbnail> createState() => _DeferredThumbnailState();
}

class _DeferredThumbnailState extends State<_DeferredThumbnail> {
  static const int _loadsPerFrame = 2;
  static final _pending = <_DeferredThumbnailState>{};
  static bool _frameScheduled = false;

  bool _ready = false;

  @override
  void initState() {
    super.initState();
    _ready = widget.immediate;
    if (!_ready) {
      _pending.add(this);
      _scheduleFrame();
    }
  }

  @override
  void didUpdateWidget(covariant _DeferredThumbnail oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.immediate && !_ready) {
      _pending.remove(this);
      _ready = true;
    }
  }

  static void _scheduleFrame() {
    if (_frameScheduled || _pending.isEmpty) {
      return;
    }
    _frameScheduled = true;
    SchedulerBinding.instance.scheduleFrameCallback((_) {
      _frameScheduled = false;
      for (var count = 0;
          count < _loadsPerFrame && _pending.isNotEmpty;
          count++) {
        final thumbnail = _pending.first;
        _pending.remove(thumbnail);
        thumbnail.setState(() => thumbnail._ready = true);
      }
      _scheduleFrame();
    });
  }

  @override
  void dispose() {
    _pending.remove(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      _ready ? widget.builder() : widget.placeholder;
}
