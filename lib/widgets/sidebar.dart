import 'dart:async';
import 'dart:math';
import 'dart:ui';

import 'package:flutter/foundation.dart' show compute;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:inkpaper/l10n/app_localizations_simple.dart';
import 'package:inkpaper/models/note_media_filter.dart';
import 'package:inkpaper/models/note_model.dart';
import 'package:inkpaper/models/sidebar_config.dart';
import 'package:inkpaper/providers/app_provider.dart';
import 'package:inkpaper/services/tag_stats_service.dart';
import 'package:inkpaper/themes/app_theme.dart';
import 'package:inkpaper/utils/tag_path_utils.dart';
import 'package:inkpaper/widgets/heatmap.dart';
import 'package:inkpaper/widgets/settings_icons.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 侧边栏每一行菜单共用的几何参数。
///
/// 「全部标签」是单独实现的可展开项，早先自己写了一套 16 / 16 / 8 的参数，
/// 结果图标比其它项右移 8dp、圆角只有一半、行间距还大 3dp。两处都从这里取，
/// 不允许再各写一套 —— 加新菜单项时也一样，否则肉眼一看就是错位。
const EdgeInsets _sidebarRowMargin = EdgeInsets.symmetric(horizontal: 8);
const EdgeInsets _sidebarRowPadding = EdgeInsets.symmetric(
  horizontal: 8,
);
const double _sidebarRowRadius = 10;
const double _sidebarIconGap = 16;
const double _sidebarRowHeight = 50;

// 添加一个动画过渡效果组件
class AnimatedMenuWidget extends StatefulWidget {
  const AnimatedMenuWidget({
    required this.child,
    required this.index,
    super.key,
  });
  final Widget child;
  final int index;

  @override
  State<AnimatedMenuWidget> createState() => _AnimatedMenuWidgetState();
}

class _AnimatedMenuWidgetState extends State<AnimatedMenuWidget>
    with SingleTickerProviderStateMixin {
  late AnimationController _controller;
  late Animation<Offset> _slideAnimation;
  late Animation<double> _opacityAnimation;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: Duration(milliseconds: 300 + widget.index * 50), // 添加级联效果
    );

    _slideAnimation = Tween<Offset>(
      begin: const Offset(-0.3, 0),
      end: Offset.zero,
    ).animate(
      CurvedAnimation(
        parent: _controller,
        curve: Curves.easeOutCubic,
      ),
    );

    _opacityAnimation = Tween<double>(
      begin: 0,
      end: 1,
    ).animate(
      CurvedAnimation(
        parent: _controller,
        curve: Curves.easeOut,
      ),
    );

    // 自动开始动画
    _controller.forward();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => SlideTransition(
        position: _slideAnimation,
        child: FadeTransition(
          opacity: _opacityAnimation,
          child: widget.child,
        ),
      );
}

class _SidebarTagRow {
  const _SidebarTagRow({
    required this.node,
    required this.depth,
  });

  final Map<String, dynamic> node;
  final int depth;

  String get path => node['path']?.toString() ?? '';
}

class Sidebar extends StatefulWidget {
  const Sidebar({super.key, this.isDrawer = true});
  final bool isDrawer;

  @override
  State<Sidebar> createState() => _SidebarState();
}

class _SidebarState extends State<Sidebar> {
  // 🎯 热力图显示状态现在从AppConfig读取（统一管理）
  bool _isLoading = true; // 是否正在加载偏好设置
  bool _animationsEnabled = true;
  bool _blurEnabled = false;
  bool _tagsExpanded = false;
  // 「有图片 / 有视频」是「全部笔记」的下级菜单，默认收起。抽屉每次重建
  // 都会复位：这两个只是筛选入口，不需要像标签那样记住展开状态。
  bool _mediaFilterExpanded = false;
  bool _navigationPending = false;
  final Set<String> _expandedTagPaths = {};
  Future<Map<String, dynamic>>? _tagTreeFuture;
  String? _tagTreeSignature;
  String? _tagTreeNotesSignature;
  List<Map<String, dynamic>> _cachedTagTreeNotesJson = const [];
  int _cachedTagCount = 0;
  String? _lastSelectedTagPath;

  static const int _tagPreviewLimit = 12;

  // 置顶标签（路径），显示在标签区顶部、“全部标签”之上
  List<String> _pinnedTagPaths = const [];

  @override
  void initState() {
    super.initState();
    // 🎯 不再需要单独加载热力图偏好，直接从AppConfig读取
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        setState(() {
          _isLoading = false;
        });
        unawaited(_loadPinnedTags());
      }
    });

    // 侧边栏菜单的级联动画只在首次打开时播放一次。
    // 否则每次路由变化（context.go）都会重建 Sidebar，导致动画反复执行，体感“卡顿”。
    SharedPreferences.getInstance().then((prefs) {
      final key = widget.isDrawer
          ? 'sidebar_animated_once_drawer'
          : 'sidebar_animated_once_panel';
      final already = prefs.getBool(key) ?? false;
      if (!already) {
        prefs.setBool(key, true);
        return;
      }
      if (mounted) {
        setState(() {
          _animationsEnabled = false;
        });
      }
    });

    // BackdropFilter 在低端机/抽屉切换场景非常容易造成掉帧。
    // 这里默认关闭模糊（保留半透明背景），后续如需可做成设置开关。
    _blurEnabled = false;
  }

  // 🎯 大厂级丝滑导航：侧边栏与页面切换的黄金节奏（精确调试版）
  // 📊 动画协调说明（Material Design + 实测最佳参数）：
  // - Drawer关闭动画：约250ms（系统默认）
  // - 页面切换动画：400ms（从容的节奏）
  // - 🔥 黄金延迟：120ms（让侧边栏先收回约50%，建立节奏感）
  // - 视觉效果：侧边栏从容收回→页面平滑推进→丝滑衔接✨
  //
  // 为什么是120ms？（经过精确测试的最佳值）
  // - 50ms：太快，两个动画冲突，有闪动感 ❌
  // - 80ms：略快，节奏不够从容 ⚠️
  // - 120ms：侧边栏收回约50%，节奏刚好，最丝滑 ✅
  // - 150ms：稍慢，但也可接受 ⚠️
  // - 200ms：太慢，有停顿感 ❌
  //
  // 时间轴（最佳节奏）：
  // 0ms → 侧边栏开始收回（用户看到动作）
  // 120ms → 页面开始切换（侧边栏已收回50%）
  //         此时用户已看清侧边栏收回
  //         页面开始平滑推进
  // 250ms → 侧边栏完全收回
  // 520ms → 页面切换完成（400ms动画）
  // 总时长：520ms（从容、丝滑、无闪动）
  void _navigateWithSmoothTransition({
    required BuildContext context,
    required String path,
  }) {
    if (_navigationPending) {
      return;
    }
    _navigationPending = true;

    final navigator = Navigator.of(context);
    final router = GoRouter.of(context);
    // 侧边栏里除了「全部笔记」，进去的都是二级页。判断依据只能是当前
    // location：抽屉还没关，这里读到的一定是上一页。
    final fromHome = GoRouterState.of(context).matchedLocation == '/';

    // 1️⃣ 移动端：关闭侧边栏（触发收回动画）
    if (widget.isDrawer) {
      navigator.pop();
    }

    // 2️⃣ 等待后开始页面切换
    // 移动端：等待120ms让侧边栏先收回约50%
    // 桌面端：等待50ms避免Navigator锁定
    final delay = widget.isDrawer ? 120 : 50;
    Future.delayed(Duration(milliseconds: delay), () {
      try {
        if (path == '/') {
          // 回首页：栈清成只剩首页
          router.go(path);
        } else if (fromHome) {
          // 用 push 而不是 go：go 会把栈替换成只有目标页，系统返回键直接
          // 把 App 退到后台。push 之后栈是 [/, 目标页]，返回就回列表。
          router.push(path);
        } else {
          // 已经在二级页之间横跳：替换掉栈顶那一页，不让栈越叠越深
          // （否则连点几个菜单，要按好几次返回才回到首页）。
          router.pushReplacement(path);
        }
      } finally {
        _navigationPending = false;
      }
    });
  }

  BoxDecoration _selectedRowDecoration(
    bool isDarkMode,
    BorderRadius radius,
  ) =>
      BoxDecoration(
        color: _selectedRowColor(isDarkMode),
        borderRadius: radius,
      );

  // 构建菜单项
  Widget _buildMenuItem({
    required BuildContext context,
    required SettingsGlyph glyph,
    required String title,
    required String path,
    required bool isSelected,
    required int index, // 添加索引参数
    VoidCallback? onTapExtra,
  }) {
    final isDarkMode = Theme.of(context).brightness == Brightness.dark;
    final accentColor =
        isDarkMode ? AppTheme.primaryLightColor : AppTheme.primaryColor;
    final itemColor = isSelected
        ? _selectedForeground(isDarkMode)
        : (isDarkMode
            ? AppTheme.darkTextPrimaryColor.withValues(alpha: 0.85)
            : AppTheme.textPrimaryColor.withValues(alpha: 0.85));

    final radius = BorderRadius.circular(_sidebarRowRadius);

    final content = Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: radius,
        onTap: () {
          // 有图片 / 有视频和「全部笔记」共用 `/` 路由，切换筛选只能靠这里
          // 补一次；放在导航之前，进页面时列表已经是筛过的数据。
          onTapExtra?.call();
          // 如果不是当前选中项，才执行导航
          if (!isSelected) {
            // 🎯 使用新的丝滑导航方法
            _navigateWithSmoothTransition(
              context: context,
              path: path,
            );
          } else {
            // 🔧 如果是当前页面，只在移动端（drawer模式）关闭侧边栏
            // 桌面端不需要关闭，避免调用pop导致导航栈为空
            if (widget.isDrawer) {
              Navigator.of(context).pop();
            }
          }
        },
        splashColor: accentColor.withValues(alpha: 0.1),
        highlightColor: Colors.transparent,
        child: Container(
          height: _sidebarRowHeight,
          padding: _sidebarRowPadding,
          child: Row(
            children: [
              SettingsIcon(glyph, color: itemColor),
              const SizedBox(width: _sidebarIconGap),
              Text(
                title,
                style: TextStyle(
                  fontSize: 15.5,
                  height: 1.3,
                  color: itemColor,
                  fontWeight: isSelected ? FontWeight.w600 : FontWeight.w500,
                ),
              ),
            ],
          ),
        ),
      ),
    );

    final menuItem = Container(
      key: isSelected ? const ValueKey('sidebarSelectedRow') : null,
      margin: _sidebarRowMargin,
      decoration:
          isSelected ? _selectedRowDecoration(isDarkMode, radius) : null,
      child: content,
    );

    // 使用动画包装菜单项
    if (!_animationsEnabled) {
      return menuItem;
    }
    return AnimatedMenuWidget(index: index, child: menuItem);
  }

  Widget _buildTagTree({
    required BuildContext context,
    required bool isDarkMode,
    required List<Map<String, dynamic>> notesJson,
    required String? selectedTagPath,
  }) =>
      FutureBuilder<Map<String, dynamic>>(
        future: _getTagTreeFuture(notesJson),
        builder: (context, snap) {
          if (snap.connectionState == ConnectionState.waiting) {
            return _buildTagTreeStatus(
              context,
              glyph: SettingsGlyph.clock,
              label: _localizedText(
                context,
                zh: '整理标签中',
                en: 'Organizing tags',
              ),
            );
          }

          if (snap.hasError) {
            return _buildTagTreeStatus(
              context,
              glyph: SettingsGlyph.warning,
              label: _localizedText(
                context,
                zh: '标签加载失败',
                en: 'Failed to load tags',
              ),
            );
          }

          final payload = snap.data;
          if (payload == null) {
            return const SizedBox.shrink();
          }
          final roots = (payload['roots'] as List?)
                  ?.whereType<Map<String, dynamic>>()
                  .toList() ??
              const [];

          if (roots.isEmpty) {
            return _buildTagTreeStatus(
              context,
              glyph: SettingsGlyph.tag,
              label: AppLocalizationsSimple.of(context)?.noTagsYet ?? '还没有任何标签',
            );
          }

          final rows = _buildSidebarTagRows(
            roots,
            selectedTagPath: selectedTagPath,
          );
          final totalNodes =
              (payload['totalUniqueTags'] as int?) ?? rows.length;

          return Column(
            children: [
              for (final row in rows)
                _buildSidebarTagRow(
                  context: context,
                  isDarkMode: isDarkMode,
                  node: row.node,
                  depth: row.depth,
                  selectedTagPath: selectedTagPath,
                ),
              _buildViewAllTagsRow(
                context,
                isDarkMode,
                hiddenCount: (totalNodes - rows.length).clamp(0, totalNodes),
              ),
            ],
          );
        },
      );

  /// 切到某个媒体筛选并进入笔记列表。
  ///
  /// 「全部笔记 / 有图片 / 有视频」本来就是同一条 `/` 路由上的三种筛选，
  /// 只有在已经在首页时才不需要导航，否则先切筛选再走页面切换。
  void _openMediaFilter(BuildContext context, NoteMediaFilter filter) {
    final provider = Provider.of<AppProvider>(context, listen: false);
    final onHome = GoRouterState.of(context).matchedLocation == '/';
    unawaited(provider.setMediaFilter(filter));
    if (onHome) {
      if (widget.isDrawer) {
        Navigator.of(context).pop();
      }
      return;
    }
    _navigateWithSmoothTransition(
      context: context,
      path: '/',
    );
  }

  /// 「全部笔记」父项 + 下级「有图片 / 有视频」。
  ///
  /// 三项共用 `/` 路由，平铺在侧栏等于用三个同级入口表达同一条路线上的
  /// 三种筛选，读起来像三个独立页面。收成父子后：父项负责进列表，子项
  /// 负责切筛选。展开状态不持久化，抽屉重建即收起。
  Widget _buildNotesExpandableItem({
    required BuildContext context,
    required SidebarMenuItem menuItem,
    required String currentPath,
    required NoteMediaFilter activeFilter,
    required List<SidebarMenuItem> filters,
    required int index,
  }) {
    final isDarkMode = Theme.of(context).brightness == Brightness.dark;
    final accentColor =
        isDarkMode ? AppTheme.primaryLightColor : AppTheme.primaryColor;
    // 有子筛选时父项不铺底色：否则父项和子项会同时高亮，两层绿块叠在一起。
    // 这时父项只负责「说明我在哪个筛选下」，高亮交给子项。
    final onHome = currentPath == menuItem.path;
    final showSelected = onHome && activeFilter == NoteMediaFilter.all;
    final itemColor = showSelected
        ? _selectedForeground(isDarkMode)
        : (isDarkMode
            ? AppTheme.darkTextPrimaryColor.withValues(alpha: 0.85)
            : AppTheme.textPrimaryColor.withValues(alpha: 0.85));
    final mutedColor = isDarkMode ? Colors.grey[500] : const Color(0xFF7A818C);
    final radius = BorderRadius.circular(_sidebarRowRadius);

    // 收起时父项右侧标出当前是哪一档，否则用户看不到「自己在有图片里」。
    String? activeFilterLabel;
    for (final filter in filters) {
      if (filter.mediaFilter == activeFilter) {
        activeFilterLabel = filter.getLocalizedLabel(context);
        break;
      }
    }

    final row = Row(
      children: [
        Expanded(
          child: Material(
            color: Colors.transparent,
            child: InkWell(
              borderRadius: radius,
              onTap: () => _openMediaFilter(context, NoteMediaFilter.all),
              splashColor: accentColor.withValues(alpha: 0.1),
              highlightColor: Colors.transparent,
              child: Container(
                height: _sidebarRowHeight,
                padding: _sidebarRowPadding,
                child: Row(
                  children: [
                    SettingsIcon(
                      _menuGlyph(menuItem),
                      color: itemColor,
                    ),
                    const SizedBox(width: _sidebarIconGap),
                    Text(
                      _getMenuItemTitle(context, menuItem),
                      style: TextStyle(
                        fontSize: 15.5,
                        height: 1.3,
                        color: itemColor,
                        fontWeight:
                            showSelected ? FontWeight.w600 : FontWeight.w500,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        if (filters.isNotEmpty)
          Material(
            color: Colors.transparent,
            child: InkWell(
              key: const ValueKey('sidebarMediaFilterToggle'),
              borderRadius: BorderRadius.circular(12),
              onTap: () => setState(
                () => _mediaFilterExpanded = !_mediaFilterExpanded,
              ),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(6, 8, 10, 8),
                child: Row(
                  children: [
                    if (activeFilterLabel != null && !_mediaFilterExpanded)
                      Padding(
                        padding: const EdgeInsets.only(right: 4),
                        child: Text(
                          activeFilterLabel,
                          style: TextStyle(
                            fontSize: 12.5,
                            color: accentColor,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                    SettingsIcon(
                      _mediaFilterExpanded
                          ? SettingsGlyph.chevronDown
                          : SettingsGlyph.chevronRight,
                      size: 16,
                      color: mutedColor,
                    ),
                  ],
                ),
              ),
            ),
          ),
      ],
    );

    final header = Container(
      key: showSelected ? const ValueKey('sidebarSelectedRow') : null,
      margin: _sidebarRowMargin,
      decoration:
          showSelected ? _selectedRowDecoration(isDarkMode, radius) : null,
      child: row,
    );

    // 子项沿用「全部标签」那套层级线索：整体右缩进 + 左侧一条竖线。
    final body = !_mediaFilterExpanded
        ? const SizedBox.shrink()
        : Container(
            margin: const EdgeInsets.fromLTRB(26, 0, 10, 4),
            padding: const EdgeInsets.only(left: 10),
            decoration: BoxDecoration(
              border: Border(
                left: BorderSide(
                  color: isDarkMode
                      ? AppTheme.darkDividerColor.withValues(alpha: 0.7)
                      : const Color(0xFFE6E8EC),
                ),
              ),
            ),
            child: Column(
              children: [
                for (final filter in filters)
                  _buildMediaFilterChild(
                    context: context,
                    isDarkMode: isDarkMode,
                    item: filter,
                    activeFilter: activeFilter,
                  ),
              ],
            ),
          );

    final combined = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [header, body],
    );
    if (!_animationsEnabled) {
      return combined;
    }
    return AnimatedMenuWidget(index: index, child: combined);
  }

  Widget _buildMediaFilterChild({
    required BuildContext context,
    required bool isDarkMode,
    required SidebarMenuItem item,
    required NoteMediaFilter activeFilter,
  }) {
    final accentColor =
        isDarkMode ? AppTheme.primaryLightColor : AppTheme.primaryColor;
    final isSelected = item.mediaFilter == activeFilter;
    final color = isSelected
        ? _selectedForeground(isDarkMode)
        : (isDarkMode
            ? AppTheme.darkTextPrimaryColor.withValues(alpha: 0.8)
            : AppTheme.textPrimaryColor.withValues(alpha: 0.8));

    final radius = BorderRadius.circular(_sidebarRowRadius);
    return Container(
      margin: const EdgeInsets.symmetric(vertical: 1),
      decoration:
          isSelected ? _selectedRowDecoration(isDarkMode, radius) : null,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: radius,
          onTap: () => _openMediaFilter(context, item.mediaFilter!),
          splashColor: accentColor.withValues(alpha: 0.08),
          highlightColor: Colors.transparent,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Row(
              children: [
                SettingsIcon(_menuGlyph(item), size: 18, color: color),
                const SizedBox(width: 14),
                Text(
                  item.getLocalizedLabel(context),
                  style: TextStyle(
                    fontSize: 13.5,
                    color: color,
                    fontWeight: isSelected ? FontWeight.w600 : FontWeight.w400,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildAllTagsExpandableItem({
    required BuildContext context,
    required bool isDarkMode,
    required List<Note> notes,
    required String currentPath,
    required String? selectedTagPath,
    required int index,
    required SidebarMenuItem menuItem,
  }) {
    final notesJson = _tagTreeNotesJsonFor(notes);

    final isSelected = currentPath == menuItem.path ||
        currentPath.startsWith('${menuItem.path}/');
    final activeColor = _selectedForeground(isDarkMode);
    final itemColor = isSelected
        ? activeColor
        : (isDarkMode
            ? AppTheme.darkTextPrimaryColor.withValues(alpha: 0.85)
            : AppTheme.textPrimaryColor.withValues(alpha: 0.85));

    final tagCount = _cachedTagCount;
    // 和上面的普通菜单项共用同一套几何参数（见文件顶部常量）。
    final content = Material(
      color: Colors.transparent,
      child: InkWell(
        borderRadius: BorderRadius.circular(_sidebarRowRadius),
        onTap: () => setState(() => _tagsExpanded = !_tagsExpanded),
        child: Container(
          height: _sidebarRowHeight,
          padding: _sidebarRowPadding,
          child: Row(
            children: [
              SettingsIcon(
                _menuGlyph(menuItem),
                color: itemColor,
              ),
              const SizedBox(width: _sidebarIconGap),
              Expanded(
                child: Text(
                  _getMenuItemTitle(context, menuItem),
                  style: TextStyle(
                    fontSize: 15.5,
                    height: 1.3,
                    color: itemColor,
                    fontWeight: isSelected ? FontWeight.w600 : FontWeight.w500,
                  ),
                ),
              ),
              _buildHeaderTagCount(
                context: context,
                count: tagCount,
                selectedColor: activeColor,
                isSelected: isSelected,
              ),
              const SizedBox(width: 8),
              Tooltip(
                message: _tagsExpanded
                    ? _localizedText(context, zh: '收起标签', en: 'Collapse tags')
                    : _localizedText(context, zh: '展开标签', en: 'Expand tags'),
                child: Padding(
                  padding: const EdgeInsets.all(4),
                  child: SettingsIcon(
                    _tagsExpanded
                        ? SettingsGlyph.chevronDown
                        : SettingsGlyph.chevronRight,
                    size: 16,
                    color: isSelected
                        ? activeColor
                        : (isDarkMode ? Colors.grey[500] : Colors.grey[500]),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );

    final header = Container(
      key: isSelected ? const ValueKey('sidebarSelectedRow') : null,
      margin: _sidebarRowMargin,
      decoration: isSelected
          ? _selectedRowDecoration(
              isDarkMode,
              BorderRadius.circular(_sidebarRowRadius),
            )
          : null,
      child: content,
    );

    final body = !_tagsExpanded
        ? const SizedBox.shrink()
        : Container(
            // 层级线对齐父行的图标列，子项文字才和父项文字落在同一条竖线上。
            margin: EdgeInsets.fromLTRB(
              _sidebarRowMargin.left + _sidebarRowPadding.left,
              0,
              16,
              10,
            ),
            padding: const EdgeInsets.fromLTRB(0, 4, 0, 4),
            decoration: BoxDecoration(
              border: Border(
                left: BorderSide(
                  color: isDarkMode
                      ? AppTheme.darkDividerColor.withValues(alpha: 0.7)
                      : const Color(0xFFE6E8EC),
                ),
              ),
            ),
            child: Column(
              children: [
                _buildTagTree(
                  context: context,
                  isDarkMode: isDarkMode,
                  notesJson: notesJson,
                  selectedTagPath: selectedTagPath,
                ),
              ],
            ),
          );

    final combined = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [header, body],
    );
    if (!_animationsEnabled) {
      return combined;
    }
    return AnimatedMenuWidget(index: index, child: combined);
  }

  Widget _buildSidebarTagRow({
    required BuildContext context,
    required bool isDarkMode,
    required Map<String, dynamic> node,
    required int depth,
    required String? selectedTagPath,
  }) {
    final path = node['path']?.toString() ?? '';
    final name = node['name']?.toString() ?? path;
    final count = _nodeCount(node);
    final children = _nodeChildren(node);
    final hasChildren = children.isNotEmpty;
    final expanded = _expandedTagPaths.contains(path);
    final isSelected = selectedTagPath == path;
    final activeColor = _selectedForeground(isDarkMode);
    final textColor = isSelected
        ? activeColor
        : (isDarkMode
            ? AppTheme.darkTextPrimaryColor
            : AppTheme.textPrimaryColor);
    final mutedColor = isDarkMode ? Colors.grey[500] : const Color(0xFF7A818C);

    return Padding(
      padding:
          EdgeInsets.only(left: 8 + depth * 14.0, right: 4, top: 1, bottom: 1),
      child: Container(
        height: 34,
        padding: const EdgeInsets.only(left: 4, right: 8),
        decoration: BoxDecoration(
          color:
              isSelected ? _selectedRowColor(isDarkMode) : Colors.transparent,
          borderRadius: BorderRadius.circular(7),
        ),
        child: Row(
          children: [
            SizedBox(
              width: 22,
              child: hasChildren
                  ? Tooltip(
                      message: expanded
                          ? _localizedText(context, zh: '收起', en: 'Collapse')
                          : _localizedText(context, zh: '展开', en: 'Expand'),
                      child: Material(
                        color: Colors.transparent,
                        child: InkWell(
                          borderRadius: BorderRadius.circular(6),
                          onTap: () => _toggleTagPath(path),
                          child: SettingsIcon(
                            expanded
                                ? SettingsGlyph.chevronDown
                                : SettingsGlyph.chevronRight,
                            size: 16,
                            color: isSelected ? activeColor : mutedColor,
                          ),
                        ),
                      ),
                    )
                  : Center(
                      child: depth == 0
                          ? SettingsIcon(
                              SettingsGlyph.tag,
                              size: 13,
                              color: isSelected
                                  ? activeColor
                                  : (isDarkMode
                                      ? Colors.grey[600]
                                      : Colors.grey[400]),
                            )
                          : Container(
                              width: 4,
                              height: 4,
                              decoration: BoxDecoration(
                                color: isSelected
                                    ? activeColor
                                    : (isDarkMode
                                        ? Colors.grey[600]
                                        : Colors.grey[400]),
                                shape: BoxShape.circle,
                              ),
                            ),
                    ),
            ),
            const SizedBox(width: 4),
            Expanded(
              child: Material(
                color: Colors.transparent,
                child: InkWell(
                  borderRadius: BorderRadius.circular(7),
                  onTap: () => _openTagDetail(context, path),
                  onLongPress: () => _showTagActions(context, path),
                  child: Tooltip(
                    message: '#$path',
                    waitDuration: const Duration(milliseconds: 500),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                        name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13,
                          height: 1.1,
                          letterSpacing: 0,
                          color: textColor,
                          fontWeight: isSelected || depth == 0
                              ? FontWeight.w600
                              : FontWeight.w500,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 8),
            _buildTagCountBadge(
              count: count,
              isDarkMode: isDarkMode,
              isSelected: isSelected,
              compact: true,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildViewAllTagsRow(
    BuildContext context,
    bool isDarkMode, {
    required int hiddenCount,
  }) {
    final color = isDarkMode ? Colors.grey[400]! : const Color(0xFF647084);
    final label = hiddenCount > 0
        ? _localizedText(
            context,
            zh: '查看全部标签 · 还有 $hiddenCount 个',
            en: 'View all tags · $hiddenCount more',
          )
        : _localizedText(context, zh: '查看全部标签', en: 'View all tags');

    return Padding(
      padding: const EdgeInsets.only(left: 8, right: 4, top: 4),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(7),
          onTap: () => _navigateWithSmoothTransition(
            context: context,
            path: '/tags',
          ),
          child: Container(
            height: 32,
            padding: const EdgeInsets.only(left: 30, right: 8),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      height: 1.1,
                      letterSpacing: 0,
                      color: color,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                SettingsIcon(
                  SettingsGlyph.chevronRight,
                  size: 14,
                  color: color,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildTagTreeStatus(
    BuildContext context, {
    required SettingsGlyph glyph,
    required String label,
  }) {
    final isDarkMode = Theme.of(context).brightness == Brightness.dark;
    final color = isDarkMode ? Colors.grey[500]! : const Color(0xFF7A818C);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 14, 12, 12),
      child: Row(
        children: [
          SettingsIcon(glyph, size: 15, color: color),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 13,
                height: 1.1,
                letterSpacing: 0,
                color: color,
                fontWeight: FontWeight.w500,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildTagCountBadge({
    required int count,
    required bool isDarkMode,
    required bool isSelected,
    bool compact = false,
  }) {
    final bgColor = isSelected
        ? _selectedForeground(isDarkMode)
            .withValues(alpha: isDarkMode ? 0.24 : 0.12)
        : (isDarkMode ? const Color(0xFF242936) : const Color(0xFFEEF1F5));
    final textColor = isSelected
        ? _selectedForeground(isDarkMode)
        : (isDarkMode ? Colors.grey[400]! : const Color(0xFF7A818C));

    return Container(
      constraints: BoxConstraints(minWidth: compact ? 22 : 26),
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 6 : 7,
        vertical: compact ? 1 : 2,
      ),
      decoration: BoxDecoration(
        color: bgColor,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        count > 999 ? '999+' : '$count',
        textAlign: TextAlign.center,
        style: TextStyle(
          fontSize: compact ? 11 : 12,
          height: 1.15,
          letterSpacing: 0,
          color: textColor,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }

  Widget _buildHeaderTagCount({
    required BuildContext context,
    required int count,
    required Color selectedColor,
    required bool isSelected,
  }) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final textColor = isSelected
        ? selectedColor
        : (isDark ? Colors.grey[500]! : const Color(0xFF7A818C));
    final label = _localizedText(
      context,
      zh: '$count 个',
      en: '$count',
    );

    return Text(
      label,
      maxLines: 1,
      overflow: TextOverflow.fade,
      softWrap: false,
      style: TextStyle(
        fontSize: 12,
        height: 1.1,
        letterSpacing: 0,
        color: textColor,
        fontWeight: FontWeight.w600,
      ),
    );
  }

  List<_SidebarTagRow> _buildSidebarTagRows(
    List<Map<String, dynamic>> roots, {
    required String? selectedTagPath,
  }) {
    final rows = <_SidebarTagRow>[];

    void collect(Map<String, dynamic> node, int depth) {
      if (rows.length >= _tagPreviewLimit) {
        return;
      }

      rows.add(_SidebarTagRow(node: node, depth: depth));
      final path = node['path']?.toString() ?? '';
      if (!_expandedTagPaths.contains(path)) {
        return;
      }

      for (final child in _nodeChildren(node)) {
        collect(child, depth + 1);
        if (rows.length >= _tagPreviewLimit) {
          break;
        }
      }
    }

    for (final root in roots) {
      collect(root, 0);
      if (rows.length >= _tagPreviewLimit) {
        break;
      }
    }

    if (selectedTagPath != null &&
        selectedTagPath.isNotEmpty &&
        rows.every((row) => row.path != selectedTagPath)) {
      final selectedNode = _findNodeByPath(roots, selectedTagPath);
      if (selectedNode != null) {
        final depth = selectedTagPath.split('/').length - 1;
        if (rows.length >= _tagPreviewLimit) {
          rows.removeLast();
        }
        rows.add(_SidebarTagRow(node: selectedNode, depth: depth));
      }
    }

    return rows;
  }

  Future<Map<String, dynamic>> _getTagTreeFuture(
    List<Map<String, dynamic>> notesJson,
  ) {
    final signature = _tagTreeSignatureFor(notesJson);
    if (_tagTreeFuture == null || _tagTreeSignature != signature) {
      _tagTreeSignature = signature;
      _tagTreeFuture = compute(buildTagTreePayloadFromNoteJson, notesJson);
    }
    return _tagTreeFuture!;
  }

  List<Map<String, dynamic>> _tagTreeNotesJsonFor(List<Note> notes) {
    final signature = _tagTreeSignatureForNotes(notes);
    if (_tagTreeNotesSignature == signature) {
      return _cachedTagTreeNotesJson;
    }

    _tagTreeNotesSignature = signature;
    final tags = <String>{};
    _cachedTagTreeNotesJson = notes.map((note) {
      final normalizedTags = note.tags
          .map((tag) => tag.trim())
          .where((tag) => tag.isNotEmpty)
          .toList(growable: false);
      for (final tag in normalizedTags) {
        final parts = tag
            .split('/')
            .map((part) => part.trim())
            .where((part) => part.isNotEmpty)
            .toList(growable: false);
        for (var i = 0; i < parts.length; i++) {
          tags.add(parts.sublist(0, i + 1).join('/'));
        }
      }
      return <String, dynamic>{
        'id': note.id,
        'tags': normalizedTags,
      };
    }).toList(growable: false);
    _cachedTagCount = tags.length;
    return _cachedTagTreeNotesJson;
  }

  String _tagTreeSignatureForNotes(List<Note> notes) {
    final parts = <String>[];
    for (final note in notes) {
      final tags = note.tags
          .map((tag) => tag.trim())
          .where((tag) => tag.isNotEmpty)
          .toList()
        ..sort();
      parts.add('${note.id}:${tags.join(',')}');
    }
    parts.sort();
    return parts.join('|');
  }

  String _tagTreeSignatureFor(List<Map<String, dynamic>> notesJson) {
    final parts = <String>[];
    for (final note in notesJson) {
      final id = note['id']?.toString() ?? '';
      final rawTags = note['tags'];
      if (rawTags is! List) {
        parts.add('$id:');
        continue;
      }

      final tags = rawTags
          .whereType<String>()
          .map((tag) => tag.trim())
          .where((tag) => tag.isNotEmpty)
          .toList()
        ..sort();
      parts.add('$id:${tags.join(',')}');
    }
    parts.sort();
    return parts.join('|');
  }

  void _toggleTagPath(String path) {
    setState(() {
      if (_expandedTagPaths.contains(path)) {
        _expandedTagPaths.remove(path);
      } else {
        _expandedTagPaths.add(path);
      }
    });
  }

  void _openTagDetail(BuildContext context, String tagPath) {
    final normalizedTagPath = normalizeIncomingTagPath(tagPath);
    if (normalizedTagPath == null) {
      return;
    }
    if (_navigationPending) {
      return;
    }
    _navigationPending = true;

    final navigator = Navigator.of(context);
    final router = GoRouter.of(context);
    if (widget.isDrawer) {
      navigator.pop();
    }

    final delay = widget.isDrawer ? 120 : 50;
    Future.delayed(Duration(milliseconds: delay), () {
      try {
        final currentPath = router.routerDelegate.currentConfiguration.uri.path;
        final isSwitchingTag = currentPath == '/tags/detail';
        if (isSwitchingTag) {
          router.replaceNamed(
            'tag-notes',
            queryParameters: {'tag': normalizedTagPath},
          );
        } else {
          router.pushNamed(
            'tag-notes',
            queryParameters: {'tag': normalizedTagPath},
          );
        }
      } finally {
        _navigationPending = false;
      }
    });
  }

  void _copyTag(BuildContext context, String tagPath) {
    Clipboard.setData(ClipboardData(text: '#$tagPath'));
    final messenger = ScaffoldMessenger.maybeOf(context);
    messenger?.showSnackBar(
      SnackBar(
        content: Text(
          AppLocalizationsSimple.of(context)?.copySuccess ?? '已复制',
        ),
        behavior: SnackBarBehavior.floating,
        duration: const Duration(milliseconds: 1200),
      ),
    );
  }

  String? _selectedTagPathFromRoute(BuildContext context) {
    final uri = GoRouterState.of(context).uri;
    if (uri.path != '/tags/detail') {
      _lastSelectedTagPath = null;
      return null;
    }

    final tagPath = normalizeIncomingTagPath(uri.queryParameters['tag'] ?? '');
    if (tagPath == null) {
      _lastSelectedTagPath = null;
      return null;
    }

    if (_lastSelectedTagPath != tagPath) {
      _lastSelectedTagPath = tagPath;
      _tagsExpanded = true;
      final parts = tagPath.split('/');
      for (var i = 0; i < parts.length - 1; i++) {
        _expandedTagPaths.add(parts.sublist(0, i + 1).join('/'));
      }
    }

    return tagPath;
  }

  Map<String, dynamic>? _findNodeByPath(
    List<Map<String, dynamic>> nodes,
    String path,
  ) {
    for (final node in nodes) {
      if (node['path']?.toString() == path) {
        return node;
      }
      final child = _findNodeByPath(_nodeChildren(node), path);
      if (child != null) {
        return child;
      }
    }
    return null;
  }

  List<Map<String, dynamic>> _nodeChildren(Map<String, dynamic> node) =>
      (node['children'] as List?)?.whereType<Map<String, dynamic>>().toList() ??
      const [];

  int _nodeCount(Map<String, dynamic> node) {
    final count = node['count'];
    if (count is int) {
      return count;
    }
    if (count is num) {
      return count.toInt();
    }
    return 0;
  }

  Color _selectedForeground(bool isDarkMode) =>
      isDarkMode ? AppTheme.primaryLightColor : AppTheme.primaryDarkColor;

  Color _selectedRowColor(bool isDarkMode) =>
      isDarkMode ? const Color(0xFF17352E) : const Color(0xFFE5F4EC);

  String _localizedText(
    BuildContext context, {
    required String zh,
    required String en,
  }) =>
      Localizations.localeOf(context).languageCode == 'zh' ? zh : en;

  /// 侧边栏选中态。
  ///
  /// 「全部笔记 / 有图片 / 有视频」共用 `/` 这一条路由，只能靠当前媒体筛选
  /// 区分；其余菜单项还是按路径判断。父项「全部笔记」现在不看筛选，只要
  /// 在首页就算选中，子项自己再按 [NoteMediaFilter] 分。
  bool _isMenuItemSelected(
    SidebarMenuItem item,
    String currentPath,
    NoteMediaFilter active,
  ) {
    if (currentPath != item.path) {
      return false;
    }
    final filter = item.mediaFilter;
    return filter == null || filter == active;
  }

  // 🎯 动态生成菜单项（基于用户配置）
  List<Widget> _buildDynamicMenuItems(
    BuildContext context,
    String currentPath,
    SidebarConfig config,
    List<Note> notes,
  ) {
    final items = <Widget>[];
    final visibleMenuItems = config.getOrderedVisibleItems();
    final activeMediaFilter =
        Provider.of<AppProvider>(context, listen: false).mediaFilter;

    // 从索引3开始（0-2被头部占用）
    var menuIndex = 3;

    // 「全部标签」固定排在最后（flomo：标签区收尾就是全部标签入口）
    SidebarMenuItem? allTagsItem;

    // 「有图片 / 有视频」不再是顶层项，收进「全部笔记」的下级菜单。
    // 只认可见的那几个，用户在设置里关掉的就不会出现在子菜单里。
    final mediaFilters = visibleMenuItems
        .where(
          (item) => item.id == 'image_gallery' || item.id == 'video_gallery',
        )
        .toList();

    for (final menuItem in visibleMenuItems) {
      if (menuItem.id == 'all_tags') {
        allTagsItem = menuItem;
        continue;
      }
      if (menuItem.id == 'image_gallery' || menuItem.id == 'video_gallery') {
        continue;
      }

      if (menuItem.id == 'all_notes') {
        items.add(
          _buildNotesExpandableItem(
            context: context,
            menuItem: menuItem,
            currentPath: currentPath,
            activeFilter: activeMediaFilter,
            filters: mediaFilters,
            index: menuIndex++,
          ),
        );
        continue;
      }

      items.add(
        _buildMenuItem(
          context: context,
          glyph: _menuGlyph(menuItem),
          title: _getMenuItemTitle(context, menuItem),
          path: menuItem.path,
          isSelected: _isMenuItemSelected(
            menuItem,
            currentPath,
            activeMediaFilter,
          ),
          index: menuIndex++,
          onTapExtra: menuItem.mediaFilter == null
              ? null
              : () => unawaited(
                    Provider.of<AppProvider>(context, listen: false)
                        .setMediaFilter(menuItem.mediaFilter!),
                  ),
        ),
      );
    }

    // 置顶标签区（没有置顶时不占位置）
    if (_pinnedTagPaths.isNotEmpty) {
      items.add(_buildPinnedTagsSection(context, _pinnedTagPaths));
    }

    // ✅ 标签树放进「全部标签」，并固定在最后
    if (allTagsItem != null) {
      items.add(
        _buildAllTagsExpandableItem(
          context: context,
          isDarkMode: Theme.of(context).brightness == Brightness.dark,
          notes: notes,
          currentPath: currentPath,
          selectedTagPath: _selectedTagPathFromRoute(context),
          index: menuIndex++,
          menuItem: allTagsItem,
        ),
      );
    }

    return items;
  }

  Future<void> _loadPinnedTags() async {
    try {
      final prefs =
          Provider.of<AppProvider>(context, listen: false).preferencesService;
      final pinned = await prefs.getPinnedTagPaths();
      if (!mounted) {
        return;
      }
      if (pinned.length == _pinnedTagPaths.length &&
          (pinned.isEmpty || pinned.join('|') == _pinnedTagPaths.join('|'))) {
        return;
      }
      setState(() => _pinnedTagPaths = pinned);
    } on Object catch (e) {
      debugPrint('Sidebar: 加载置顶标签失败: $e');
    }
  }

  Future<void> _togglePinnedTag(String path) async {
    final next = <String>[..._pinnedTagPaths];
    if (next.contains(path)) {
      next.remove(path);
    } else {
      next.add(path);
    }
    setState(() => _pinnedTagPaths = next);
    try {
      final prefs =
          Provider.of<AppProvider>(context, listen: false).preferencesService;
      await prefs.savePinnedTagPaths(next);
    } on Object catch (e) {
      debugPrint('Sidebar: 保存置顶标签失败: $e');
    }
  }

  Future<void> _showTagActions(BuildContext context, String path) async {
    final isDarkMode = Theme.of(context).brightness == Brightness.dark;
    final isPinned = _pinnedTagPaths.contains(path);
    final selected = await showModalBottomSheet<String>(
      context: context,
      backgroundColor: isDarkMode ? const Color(0xFF1C1C1E) : Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (sheetContext) => SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const SettingsIcon(SettingsGlyph.pin),
              title: Text(
                isPinned
                    ? _localizedText(
                        sheetContext,
                        zh: '取消置顶标签',
                        en: 'Unpin tag',
                      )
                    : _localizedText(
                        sheetContext,
                        zh: '置顶标签',
                        en: 'Pin tag',
                      ),
              ),
              onTap: () => Navigator.of(sheetContext).pop('pin'),
            ),
            ListTile(
              leading: const SettingsIcon(SettingsGlyph.copy),
              title: Text(
                _localizedText(sheetContext, zh: '复制标签', en: 'Copy tag'),
              ),
              onTap: () => Navigator.of(sheetContext).pop('copy'),
            ),
          ],
        ),
      ),
    );
    if (!mounted || selected == null || !context.mounted) {
      return;
    }
    if (selected == 'copy') {
      _copyTag(context, path);
      return;
    }
    await _togglePinnedTag(path);
  }

  Widget _buildPinnedTagsSection(BuildContext context, List<String> paths) {
    final isDarkMode = Theme.of(context).brightness == Brightness.dark;
    final mutedColor = isDarkMode ? Colors.grey[500] : const Color(0xFF7A818C);

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 2),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(left: 16, bottom: 4),
            child: Text(
              _localizedText(context, zh: '置顶标签', en: 'Pinned tags'),
              style: TextStyle(
                fontSize: 11,
                letterSpacing: 0.4,
                color: mutedColor,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          for (final path in paths)
            _buildPinnedTagRow(context, path, isDarkMode),
        ],
      ),
    );
  }

  Widget _buildPinnedTagRow(
    BuildContext context,
    String path,
    bool isDarkMode,
  ) {
    final isSelected = _selectedTagPathFromRoute(context) == path;
    final activeColor = _selectedForeground(isDarkMode);
    final textColor = isSelected
        ? activeColor
        : (isDarkMode
            ? AppTheme.darkTextPrimaryColor
            : AppTheme.textPrimaryColor);
    final segments = path.split('/').where((p) => p.isNotEmpty).toList();
    final label = segments.isEmpty ? path : segments.last;

    return Container(
      height: 34,
      margin: const EdgeInsets.only(bottom: 1),
      padding: const EdgeInsets.symmetric(horizontal: 8),
      decoration: BoxDecoration(
        color: isSelected ? _selectedRowColor(isDarkMode) : Colors.transparent,
        borderRadius: BorderRadius.circular(7),
      ),
      child: Row(
        children: [
          SettingsIcon(
            SettingsGlyph.pin,
            size: 13,
            color: isSelected
                ? activeColor
                : (isDarkMode ? Colors.grey[600] : Colors.grey[400]),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Material(
              color: Colors.transparent,
              child: InkWell(
                borderRadius: BorderRadius.circular(7),
                onTap: () => _openTagDetail(context, path),
                onLongPress: () => _showTagActions(context, path),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      height: 1.1,
                      color: textColor,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// 侧边栏菜单项对应的自绘图标（与设置页同一套 1.5 线宽图标）。
  SettingsGlyph _menuGlyph(SidebarMenuItem item) {
    switch (item.id) {
      case 'all_notes':
        return SettingsGlyph.grid;
      case 'image_gallery':
        return SettingsGlyph.image;
      case 'video_gallery':
        return SettingsGlyph.video;
      case 'random_review':
        return SettingsGlyph.shuffle;
      case 'random_walk':
        return SettingsGlyph.nodes;
      case 'all_tags':
        return SettingsGlyph.tag;
      case 'periodic_review':
        return SettingsGlyph.book;
      case 'ai_insight':
        return SettingsGlyph.sparkle;
      case 'settings':
        return SettingsGlyph.tune;
      default:
        return SettingsGlyph.folder;
    }
  }

  // 获取菜单项的本地化标题
  String _getMenuItemTitle(BuildContext context, SidebarMenuItem menuItem) {
    final l10n = AppLocalizationsSimple.of(context);

    switch (menuItem.id) {
      case 'all_notes':
        return l10n?.allNotes ?? '全部笔记';
      case 'random_review':
        return l10n?.randomReview ?? '随机回顾';
      case 'random_walk':
        return menuItem.getLocalizedLabel(context);
      case 'all_tags':
        return l10n?.allTags ?? '全部标签';
      case 'periodic_review':
        return l10n?.periodicReview ?? '周期回顾';
      case 'settings':
        return l10n?.settings ?? '设置';
      default:
        return menuItem.label;
    }
  }

  @override
  Widget build(BuildContext context) {
    final currentPath = GoRouterState.of(context).matchedLocation;
    final sidebarConfig = context
        .select<AppProvider, SidebarConfig>((p) => p.appConfig.sidebarConfig);
    // 统计用全量快照：首页只分页加载首屏 50 条，直接用 p.notes 会把
    // 「笔记数」显示成 50、字数/天数也只算到那 50 条。
    final notes =
        context.select<AppProvider, List<Note>>((p) => p.statisticsNotes);
    final totalNotes =
        context.select<AppProvider, int>((p) => p.totalNotesCount);
    final isStatisticsReady =
        context.select<AppProvider, bool>((p) => p.isStatisticsReady);
    if (!isStatisticsReady) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!context.mounted) {
          return;
        }
        unawaited(context.read<AppProvider>().ensureStatisticsNotesLoaded());
      });
    }
    final isDarkMode = Theme.of(context).brightness == Brightness.dark;
    // 账号体系已退役，侧边栏不再有个人中心卡片；顶部直接进热力图。

    return Drawer(
      // 🔥 大厂标准：侧边栏宽度
      // - 手机：屏幕宽度的 80%
      // - 最大不超过 360dp（Material Design 3 规范）
      width: min(MediaQuery.of(context).size.width * 0.8, 360),
      backgroundColor: Theme.of(context).colorScheme.surface,
      elevation: 0,
      shape: const RoundedRectangleBorder(),
      child: ClipRRect(
        child: BackdropFilter(
          // 模糊很吃性能：默认关闭，用 0 达到“无模糊但结构不改”
          filter: _blurEnabled
              ? ImageFilter.blur(sigmaX: 8, sigmaY: 8)
              : ImageFilter.blur(),
          child: SafeArea(
            child: RepaintBoundary(
              child: SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // 热力图 - 极简版（参考GitHub/Notion设计）- 整体控制显示/隐藏
                    if (!_isLoading && sidebarConfig.showHeatmap)
                      AnimatedMenuWidget(
                        index: 1,
                        child: Padding(
                          // flomo 风格：热力图不再套卡片方框，直接铺在抽屉背景上
                          // 没有个人中心卡片时顶部留一点呼吸空间，否则贴着状态栏
                          padding: const EdgeInsets.fromLTRB(20, 12, 20, 8),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  SettingsIcon(
                                    SettingsGlyph.activity,
                                    size: 15,
                                    color: isDarkMode
                                        ? AppTheme.primaryLightColor
                                        : AppTheme.primaryColor,
                                  ),
                                  const SizedBox(width: 6),
                                  Expanded(
                                    child: Text(
                                      AppLocalizationsSimple.of(context)
                                              ?.activityLog ??
                                          '活动记录',
                                      style: TextStyle(
                                        fontSize: 12.5,
                                        fontWeight: FontWeight.w600,
                                        letterSpacing: 0.75,
                                        color: Theme.of(context)
                                            .colorScheme
                                            .onSurface
                                            .withValues(alpha: 0.55),
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                              // 热力图
                              const SizedBox(height: 8),
                              RepaintBoundary(
                                child: Heatmap(
                                  notes: notes,
                                  totalNotes: totalNotes,
                                  // 26 列小方格下 grid 颜色太淡会糊成一片，
                                  // 无活动格调深一档保证点阵可读
                                  cellColor: isDarkMode
                                      ? const Color(0xFF3A3A3C)
                                      : const Color(0xFFE6E8EB),
                                  activeColor: isDarkMode
                                      ? AppTheme.primaryLightColor
                                          .withValues(alpha: 0.9)
                                      : AppTheme.primaryColor
                                          .withValues(alpha: 0.9),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),

                    // 分类标题
                    AnimatedMenuWidget(
                      index: 2,
                      child: Padding(
                        // 与菜单块内容左对齐（margin 10 + 内边距 14）
                        padding: const EdgeInsets.fromLTRB(
                          20,
                          22,
                          20,
                          6,
                        ),
                        child: Text(
                          AppLocalizationsSimple.of(context)?.functionMenu ??
                              '功能菜单',
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                            letterSpacing: 0.75,
                            color: Theme.of(context)
                                .colorScheme
                                .onSurface
                                .withValues(alpha: 0.55),
                          ),
                        ),
                      ),
                    ),

                    // 🎯 动态菜单区（根据用户配置生成）
                    // 参考Apple/Notion：允许用户自定义侧边栏显示
                    ..._buildDynamicMenuItems(
                      context,
                      currentPath,
                      sidebarConfig,
                      notes,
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
}
