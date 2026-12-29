import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_slidable/flutter_slidable.dart';
import 'package:go_router/go_router.dart';
import 'package:inkpaper/l10n/app_localizations_simple.dart';
import 'package:inkpaper/models/note_model.dart';
import 'package:inkpaper/models/sort_order.dart';
import 'package:inkpaper/providers/app_provider.dart';
import 'package:inkpaper/services/database_service.dart';
import 'package:inkpaper/themes/app_theme.dart';
import 'package:inkpaper/themes/app_typography.dart';
import 'package:inkpaper/utils/note_sorting_helper.dart';
import 'package:inkpaper/utils/responsive_utils.dart';
import 'package:inkpaper/utils/snackbar_utils.dart';
import 'package:inkpaper/utils/tag_path_utils.dart';
import 'package:inkpaper/widgets/note_actions_ui.dart';
import 'package:inkpaper/widgets/note_card.dart';
import 'package:inkpaper/widgets/note_editor.dart';
import 'package:inkpaper/widgets/note_editor_page.dart';
import 'package:inkpaper/widgets/settings_kit.dart';
import 'package:provider/provider.dart';

/// 标签笔记详情页 - 显示某个标签下的所有笔记
/// 采用与主页相同的布局和交互
class TagNotesScreen extends StatefulWidget {
  const TagNotesScreen({
    required this.tagName,
    super.key,
  });

  final String tagName;

  @override
  State<TagNotesScreen> createState() => _TagNotesScreenState();
}

class _TagNotesScreenState extends State<TagNotesScreen> {
  // 全量查库，而不是过滤内存里的分页列表：
  // 首页只加载了前几页（getNotesPaged 每页 50 条），没滑到的笔记
  // 不在 appProvider.notes 里，过滤内存列表会漏掉它们。
  List<Note>? _allNotes;
  Timer? _reloadDebounce;
  bool _reloading = false;
  bool _dirty = false;
  AppProvider? _listenedProvider;
  int _lastLoadedRevision = -1;
  List<Note>? _lastProviderNotes;

  List<Note>? _cachedSourceNotes;
  SortOrder? _cachedSortOrder;
  String? _cachedTagName;
  List<Note> _cachedTagNotes = const <Note>[];
  int _cachedChildCount = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_reload());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final provider = context.read<AppProvider>();
    if (!identical(provider, _listenedProvider)) {
      _listenedProvider?.removeListener(_onProviderChanged);
      _listenedProvider = provider..addListener(_onProviderChanged);
    }
  }

  @override
  void dispose() {
    _reloadDebounce?.cancel();
    _listenedProvider?.removeListener(_onProviderChanged);
    super.dispose();
  }

  void _onProviderChanged() {
    final provider = _listenedProvider;
    if (provider != null &&
        _allNotes != null &&
        DatabaseService.notesRevision == _lastLoadedRevision &&
        identical(provider.notes, _lastProviderNotes)) {
      return;
    }
    // 防抖合并通知风暴（同步/分页加载时会连发通知），
    // 全量查库本身很快（<10ms），卡顿来自整页重建。
    _reloadDebounce ??= Timer(const Duration(milliseconds: 250), () {
      _reloadDebounce = null;
      unawaited(_reload());
    });
  }

  Future<void> _reload() async {
    if (_reloading) {
      _dirty = true;
      return;
    }
    _reloading = true;
    try {
      final provider = context.read<AppProvider>();
      final revision = DatabaseService.notesRevision;
      final providerNotes = provider.notes;
      final all = await provider.getAllVisibleNotes();
      if (!mounted) {
        return;
      }
      _lastLoadedRevision = revision;
      _lastProviderNotes = providerNotes;
      setState(() => _allNotes = all);
    } finally {
      _reloading = false;
      if (_dirty && mounted) {
        _dirty = false;
        unawaited(_reload());
      }
    }
  }

  void _switchTag(String tagName) {
    final nextTag = normalizeIncomingTagPath(tagName);
    final currentTag = _normalizedTagName;
    if (nextTag == null || nextTag == currentTag) {
      return;
    }
    context.pushNamed(
      'tag-notes',
      queryParameters: {'tag': nextTag},
    );
  }

  void _handleBack() {
    if (context.canPop()) {
      context.pop();
    } else {
      context.go('/tags');
    }
  }

  @override
  Widget build(BuildContext context) {
    // 🛡️ 防御性检查：标签名不能为空
    final tagName = _normalizedTagName;
    if (tagName.isEmpty) {
      final l10n = AppLocalizationsSimple.of(context);
      return Scaffold(
        appBar: AppBar(
          title: Text(l10n?.routeErrorTitle ?? '错误'),
        ),
        body: Center(
          child: Text(l10n?.invalidTagName ?? '标签名称无效'),
        ),
      );
    }

    final isDarkMode = Theme.of(context).brightness == Brightness.dark;
    final backgroundColor =
        isDarkMode ? AppTheme.darkBackgroundColor : AppTheme.backgroundColor;

    final sortOrder = context.select<AppProvider, SortOrder>(
      (p) => p.sortOrder,
    );
    final allVisibleNotes = _allNotes;
    if (allVisibleNotes == null) {
      // 首次全量查询（SQLite <10ms），转圈代替闪空态
      return Scaffold(
        backgroundColor: backgroundColor,
        appBar: AppBar(
          backgroundColor: backgroundColor,
          elevation: 0,
          scrolledUnderElevation: 0,
          surfaceTintColor: Colors.transparent,
          leading: AppBarNavButton.back(context, onPressed: _handleBack),
          title: Text('#$tagName'),
        ),
        body: const Center(child: CircularProgressIndicator()),
      );
    }
    final (currentNotes, childCount) = _resolveTagNotes(
      allVisibleNotes,
      sortOrder,
      tagName,
    );
    final notesCount = currentNotes.length;

    return Scaffold(
      backgroundColor: backgroundColor,
      appBar: AppBar(
        backgroundColor: backgroundColor,
        elevation: 0,
        scrolledUnderElevation: 0,
        surfaceTintColor: Colors.transparent,
        leading: AppBarNavButton.back(context, onPressed: _handleBack),
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              '#$tagName',
              style: AppTypography.getTitleStyle(
                context,
                fontSize: 18,
                fontWeight: FontWeight.w600,
                color: isDarkMode
                    ? AppTheme.darkTextPrimaryColor
                    : AppTheme.textPrimaryColor,
              ),
              overflow: TextOverflow.ellipsis,
            ),
            Text(
              childCount > 0
                  ? '$notesCount ${AppLocalizationsSimple.of(context)?.notes ?? "条笔记"} · 含子标签'
                  : '$notesCount ${AppLocalizationsSimple.of(context)?.notes ?? "条笔记"}',
              style: AppTypography.getCaptionStyle(
                context,
                color: isDarkMode
                    ? AppTheme.darkTextSecondaryColor
                    : AppTheme.textSecondaryColor,
              ).copyWith(fontSize: 12),
            ),
          ],
        ),
      ),
      body: currentNotes.isEmpty
          ? _buildEmptyState(context)
          : switch (ResponsiveUtils.getScreenType(context)) {
              ScreenType.mobile => _buildNotesList(context, currentNotes),
              ScreenType.tablet =>
                _buildNotesGrid(context, currentNotes, crossAxisCount: 2),
              ScreenType.desktop =>
                _buildNotesGrid(context, currentNotes, crossAxisCount: 3),
            },
      // 🎯 右下角添加按钮，默认带当前标签
      floatingActionButton: FloatingActionButton(
        onPressed: () {
          _showAddNoteDialog(context);
        },
        backgroundColor: AppTheme.primaryColor,
        tooltip: AppLocalizationsSimple.of(context)?.createNote ?? '创建笔记',
        child: const Icon(
          Icons.add,
          color: Colors.white,
        ),
      ),
    );
  }

  String get _normalizedTagName =>
      normalizeIncomingTagPath(widget.tagName) ?? '';

  (List<Note>, int) _resolveTagNotes(
    List<Note> allVisibleNotes,
    SortOrder sortOrder,
    String tagName,
  ) {
    if (identical(_cachedSourceNotes, allVisibleNotes) &&
        _cachedSortOrder == sortOrder &&
        _cachedTagName == tagName) {
      return (_cachedTagNotes, _cachedChildCount);
    }
    final filtered = allVisibleNotes.where((note) {
      return note.tags.any((tag) => tagPathMatches(tag, tagName));
    }).toList()
      ..sort(noteComparator(sortOrder));
    final prefix = '$tagName/';
    var childCount = 0;
    for (final note in filtered) {
      final hasChild = note.tags.any((tag) {
        final normalizedTag = normalizeIncomingTagPath(tag);
        return normalizedTag != null && normalizedTag.startsWith(prefix);
      });
      if (hasChild) {
        childCount++;
      }
    }
    _cachedSourceNotes = allVisibleNotes;
    _cachedSortOrder = sortOrder;
    _cachedTagName = tagName;
    _cachedTagNotes = filtered;
    _cachedChildCount = childCount;
    return (filtered, childCount);
  }

  // 🎯 显示添加笔记对话框，默认带当前标签
  void _showAddNoteDialog(BuildContext hostContext) {
    showModalBottomSheet(
      context: hostContext,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (sheetContext) => NoteEditor(
        initialContent: '#$_normalizedTagName ', // 🎯 预填充当前标签
        onSave: (content) async {
          if (content.trim().isNotEmpty) {
            try {
              final appProvider =
                  Provider.of<AppProvider>(hostContext, listen: false);
              final created = await appProvider.createNote(content);

              if (sheetContext.mounted) {
                Navigator.pop(sheetContext); // 关闭编辑器
              }
              if (mounted) {
                SnackBarUtils.showSuccess(
                  context,
                  AppLocalizationsSimple.of(context)?.noteCreatedSuccess ??
                      '笔记已创建',
                );
              }
              return created.id;
            } on Object catch (e) {
              if (mounted) {
                SnackBarUtils.showError(
                  context,
                  '${AppLocalizationsSimple.of(context)?.createFailed ?? '创建失败'}: $e',
                );
              }
            }
          }
          return null;
        },
      ),
    );
  }

  // 🎯 编辑已有笔记：走全屏编辑器，卡片只留给新建
  void _showEditNoteForm(Note note) {
    NoteEditorPage.open(
      context,
      noteId: note.id,
      initialContent: note.content,
      onSave: (content) async {
        if (content.trim().isEmpty) {
          return;
        }
        try {
          final appProvider = Provider.of<AppProvider>(context, listen: false);
          await appProvider.updateNote(note, content);
        } on Object catch (e) {
          if (mounted && context.mounted) {
            SnackBarUtils.showError(
              context,
              '更新失败: $e',
            );
          }
        }
      },
    );
  }

  // 空状态（增强引导）
  Widget _buildEmptyState(BuildContext context) {
    final isDarkMode = Theme.of(context).brightness == Brightness.dark;

    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          // 动画图标
          Container(
            width: 120,
            height: 120,
            decoration: BoxDecoration(
              color: AppTheme.primaryColor.withValues(alpha: 0.05),
              shape: BoxShape.circle,
            ),
            child: Icon(
              Icons.edit_note,
              size: 60,
              color: AppTheme.primaryColor.withValues(alpha: 0.5),
            ),
          ),
          SizedBox(height: ResponsiveUtils.responsiveSpacing(context, 32)),
          Text(
            '还没有带 #$_normalizedTagName 的笔记',
            style: AppTypography.getBodyStyle(
              context,
              fontSize: 18,
              fontWeight: FontWeight.w600,
              color: isDarkMode ? Colors.grey[300] : Colors.grey[800],
            ),
          ),
          SizedBox(height: ResponsiveUtils.responsiveSpacing(context, 12)),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 40),
            child: Text(
              '创建一条笔记会自动带上 #$_normalizedTagName',
              textAlign: TextAlign.center,
              style: AppTypography.getCaptionStyle(
                context,
                color: isDarkMode ? Colors.grey[600] : Colors.grey[500],
              ).copyWith(fontSize: 14, height: 1.5),
            ),
          ),
          SizedBox(height: ResponsiveUtils.responsiveSpacing(context, 32)),
          // CTA按钮
          ElevatedButton.icon(
            onPressed: () => _showAddNoteDialog(context),
            icon: const Icon(Icons.add, size: 20),
            label: Text(
              '创建带 #$_normalizedTagName 的笔记',
            ),
            style: ElevatedButton.styleFrom(
              backgroundColor: AppTheme.primaryColor,
              foregroundColor: Colors.white,
              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
            ),
          ),
        ],
      ),
    );
  }

  // 移动端列表布局（与主页完全一致）
  Widget _buildNotesList(
    BuildContext context,
    List<Note> notes,
  ) =>
      SlidableAutoCloseBehavior(
        child: ListView.builder(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: EdgeInsets.zero, // 🎯 与主页一致：零padding
          itemCount: notes.length,
          itemBuilder: (context, index) {
            final note = notes[index];
            return RepaintBoundary(
              key: ValueKey(note.id), // 🚀 性能优化：避免不必要的重建
              child: NoteCard(
                key: ValueKey('card_${note.id}'), // 🚀 与主页一致
                note: note,
                onTagTap: _switchTag,
                onEdit: () {
                  // 🎯 与主页完全一致：弹出底部编辑器
                  _showEditNoteForm(note);
                },
                onDelete: () {
                  // 与首页、回顾页同一条删除路径：二次确认 + 原生提示条。
                  // 这一页的列表由 provider 通知触发全量重查（防抖 250ms），
                  // 行退出动效会跟重查抢，所以这里不播。
                  NoteActionsUi.deleteNote(
                    context: context,
                    note: note,
                    onDeleted: () {},
                  );
                },
                onPin: () async {
                  final appProvider =
                      Provider.of<AppProvider>(context, listen: false);
                  await appProvider.togglePinStatus(note);
                  // Consumer 会自动监听 Provider 变化并更新UI
                },
              ),
            );
          },
        ),
      );

  // 平板/桌面端列表布局（与主页完全一致）
  Widget _buildNotesGrid(
    BuildContext context,
    List<Note> notes, {
    required int crossAxisCount,
  }) =>
      SlidableAutoCloseBehavior(
        child: ListView.builder(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: ResponsiveUtils.responsivePadding(
            context,
            all: 16,
          ),
          itemCount: notes.length,
          itemBuilder: (context, index) {
            final note = notes[index];
            return Padding(
              // 与 NoteCard 自带 margin 叠加后，桌面端总间距 16dp（原 28dp）
              padding: EdgeInsets.only(
                bottom: ResponsiveUtils.responsiveSpacing(context, 8),
              ),
              child: RepaintBoundary(
                key: ValueKey(note.id), // 🚀 性能优化：避免不必要的重建
                child: NoteCard(
                  key: ValueKey('card_${note.id}'), // 🚀 与主页一致
                  note: note,
                  onTagTap: _switchTag,
                  onEdit: () {
                    // 🎯 与主页完全一致：弹出底部编辑器
                    _showEditNoteForm(note);
                  },
                  onDelete: () {
                    NoteActionsUi.deleteNote(
                      context: context,
                      note: note,
                      onDeleted: () {},
                    );
                  },
                  onPin: () async {
                    final appProvider =
                        Provider.of<AppProvider>(context, listen: false);
                    await appProvider.togglePinStatus(note);
                    // Consumer 会自动监听 Provider 变化并更新UI
                  },
                ),
              ),
            );
          },
        ),
      );
}
