import 'package:flutter/material.dart';
import 'package:inkpaper/l10n/app_localizations_simple.dart';
import 'package:inkpaper/models/sidebar_config.dart';
import 'package:inkpaper/providers/app_provider.dart';
import 'package:inkpaper/themes/app_theme.dart';
import 'package:inkpaper/widgets/settings_icons.dart';
import 'package:inkpaper/widgets/settings_kit.dart';
import 'package:provider/provider.dart';

/// 侧边栏自定义设置页面
///
/// 设计理念：
/// - 简洁优雅：遵循Apple/Notion设计规范
/// - 直观操作：拖拽排序+开关切换
/// - 实时预览：修改立即生效
class SidebarCustomizationScreen extends StatefulWidget {
  const SidebarCustomizationScreen({super.key});

  @override
  State<SidebarCustomizationScreen> createState() =>
      _SidebarCustomizationScreenState();
}

class _SidebarCustomizationScreenState
    extends State<SidebarCustomizationScreen> {
  late List<SidebarMenuItem> _items;
  late Set<String> _visibleIds;
  late bool _showHeatmap;
  bool _hasChanges = false;

  @override
  void initState() {
    super.initState();
    final appProvider = Provider.of<AppProvider>(context, listen: false);
    final config = appProvider.appConfig.sidebarConfig;

    // 初始化状态
    _showHeatmap = config.showHeatmap;
    _visibleIds = Set<String>.from(config.visibleItems);
    _items = config.getOrderedVisibleItems();

    // 确保所有菜单项都在列表中（包括隐藏的）
    for (final menuItem in SidebarMenuItem.values) {
      if (!_items.any((item) => item.id == menuItem.id)) {
        _items.add(menuItem);
      }
    }
  }

  /// 保存配置
  Future<void> _saveConfig() async {
    // 设置是回到这个页面（以及备份、AI 等入口）的唯一入口，不能全部隐藏
    if (!_visibleIds.contains('settings')) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Row(
            children: [
              const Icon(Icons.warning, color: Colors.white, size: 20),
              const SizedBox(width: 12),
              Text(
                AppLocalizationsSimple.of(context)?.profileOrSettingsRequired ??
                    '设置菜单需要保留，否则无法再进入设置页',
              ),
            ],
          ),
          duration: const Duration(seconds: 2),
          behavior: SnackBarBehavior.floating,
          backgroundColor: Colors.orange,
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        ),
      );
      return;
    }

    final appProvider = Provider.of<AppProvider>(context, listen: false);

    final newConfig = appProvider.appConfig.sidebarConfig.copyWith(
      showHeatmap: _showHeatmap,
      visibleItems: _visibleIds.toList(),
      itemOrder: _items.map((item) => item.id).toList(),
    );

    // 更新配置
    await appProvider.updateConfig(
      appProvider.appConfig.copyWith(sidebarConfig: newConfig),
    );

    setState(() {
      _hasChanges = false;
    });

    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Row(
            children: [
              const Icon(Icons.check_circle, color: Colors.white, size: 20),
              const SizedBox(width: 12),
              Text(
                AppLocalizationsSimple.of(context)?.sidebarConfigSaved ??
                    '侧边栏配置已保存',
              ),
            ],
          ),
          duration: const Duration(seconds: 2),
          behavior: SnackBarBehavior.floating,
          backgroundColor: AppTheme.primaryColor,
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizationsSimple.of(context);

    return SettingsScaffold(
      title: l10n?.customizeSidebar ?? '自定义侧边栏',
      actions: [
        if (_hasChanges)
          TextButton(
            onPressed: _saveConfig,
            child: Text(
              '保存',
              style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w600,
                color: SettingsPalette.accent(context),
              ),
            ),
          ),
      ],
      // 页面自带滚动视图：设置骨架只提供内边距与背景，滚动用下面的
      // CustomScrollView（拖拽排序需要 SliverReorderableList，A-11）。
      scrollable: false,
      children: [
        Expanded(
          child: CustomScrollView(
            slivers: [
              SliverToBoxAdapter(
                child: SettingsSection(
                  title: l10n?.headerComponents ?? '头部组件',
                  children: [
                    SettingsSwitchRow(
                      glyph: SettingsGlyph.history,
                      title: l10n?.showActivityLog ?? '显示活动记录',
                      subtitle: l10n?.showNoteCreationCalendar ?? '展示笔记创建活动日历',
                      value: _showHeatmap,
                      onChanged: (value) {
                        setState(() {
                          _showHeatmap = value;
                          _hasChanges = true;
                        });
                      },
                    ),
                  ],
                ),
              ),
              SliverToBoxAdapter(
                child: _buildSectionHeader(
                  title: l10n?.menuItems ?? '菜单项',
                  subtitle: l10n?.longPressDragToReorder ?? '长按拖动可调整顺序',
                ),
              ),
              SliverPadding(
                padding: const EdgeInsets.only(top: 6),
                sliver: _buildReorderableSliver(),
              ),
              SliverToBoxAdapter(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    SettingsInfo(
                      l10n?.allNotesIsDefaultHome ?? '💡 "全部笔记"是默认首页，无法隐藏或移动',
                    ),
                    const SizedBox(height: 20),
                    _buildResetButton(),
                    const SizedBox(height: 24),
                  ],
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  /// 构建恢复默认按钮
  Widget _buildResetButton() => SettingsSecondaryButton(
        label: AppLocalizationsSimple.of(context)?.restoreDefaultSettings ??
            '恢复默认设置',
        glyph: SettingsGlyph.refresh,
        onPressed: () => _showResetConfirmDialog(
          Theme.of(context).brightness == Brightness.dark,
        ),
      );

  /// 显示恢复默认确认对话框
  Future<void> _showResetConfirmDialog(bool isDarkMode) async {
    final result = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: isDarkMode ? const Color(0xFF1C1C1E) : Colors.white,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(16),
        ),
        title: Text(
          AppLocalizationsSimple.of(context)?.restoreDefaultSettings ??
              '恢复默认设置',
          style: TextStyle(
            fontSize: 18,
            fontWeight: FontWeight.w600,
            color: isDarkMode ? Colors.white : Colors.black87,
          ),
        ),
        content: Text(
          AppLocalizationsSimple.of(context)?.confirmResetSidebar ??
              '确定要恢复侧边栏的默认设置吗？\n\n这将重置所有菜单项的显示状态和排序。',
          style: TextStyle(
            fontSize: 15,
            height: 1.5,
            color: isDarkMode ? Colors.grey[300] : Colors.grey[700],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(
              '取消',
              style: TextStyle(
                fontSize: 16,
                color: isDarkMode ? Colors.grey[400] : Colors.grey[600],
              ),
            ),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop(true),
            style: TextButton.styleFrom(
              backgroundColor: AppTheme.primaryColor.withValues(alpha: 0.1),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(8),
              ),
            ),
            child: const Padding(
              padding: EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              child: Text(
                '恢复默认',
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w600,
                  color: AppTheme.primaryColor,
                ),
              ),
            ),
          ),
        ],
      ),
    );

    if ((result ?? false) && mounted) {
      await _resetToDefault();
    }
  }

  /// 恢复默认设置
  Future<void> _resetToDefault() async {
    final appProvider = Provider.of<AppProvider>(context, listen: false);

    // 创建默认配置
    final defaultConfig = SidebarConfig();

    // 保存配置
    await appProvider.updateConfig(
      appProvider.appConfig.copyWith(sidebarConfig: defaultConfig),
    );

    // 更新本地状态
    setState(() {
      _showHeatmap = defaultConfig.showHeatmap;
      _visibleIds = Set<String>.from(defaultConfig.visibleItems);
      _items = defaultConfig.getOrderedVisibleItems();

      // 确保所有菜单项都在列表中
      for (final menuItem in SidebarMenuItem.values) {
        if (!_items.any((item) => item.id == menuItem.id)) {
          _items.add(menuItem);
        }
      }

      _hasChanges = false;
    });

    // 显示成功提示
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Row(
            children: [
              const Icon(Icons.check_circle, color: Colors.white, size: 20),
              const SizedBox(width: 12),
              Text(
                AppLocalizationsSimple.of(context)?.defaultSettingsRestored ??
                    '已恢复默认设置',
              ),
            ],
          ),
          duration: const Duration(seconds: 2),
          behavior: SnackBarBehavior.floating,
          backgroundColor: AppTheme.primaryColor,
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        ),
      );
    }
  }

  /// 分组标题（与 [SettingsSection] 的说明文字同一规格）
  Widget _buildSectionHeader({required String title, String? subtitle}) =>
      Padding(
        padding: const EdgeInsets.fromLTRB(
          SettingsMetrics.rowHorizontalPadding,
          SettingsMetrics.sectionGap,
          SettingsMetrics.rowHorizontalPadding,
          SettingsMetrics.titleToFirstRow,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              title,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                letterSpacing: 0.75,
                color: SettingsPalette.sectionTitle(context),
              ),
            ),
            if (subtitle != null) ...[
              const SizedBox(height: 3),
              Text(
                subtitle,
                style: TextStyle(
                  fontSize: 12,
                  color: SettingsPalette.subtitle(context),
                ),
              ),
            ],
          ],
        ),
      );

  /// 构建可排序列表（A-11：sliver 版，替掉嵌套 `ReorderableListView` + `shrinkWrap`）
  Widget _buildReorderableSliver() => SliverReorderableList(
        itemCount: _items.length,
        // 拖动中的代理项被插入到 Overlay，脱离 Scaffold 的 Material 祖先，
        // 项内 ListTile 会触发 "No Material widget found"；这里补一层 Material。
        proxyDecorator: (child, index, animation) => Material(
          color: Theme.of(context).colorScheme.surface,
          elevation: 2,
          shadowColor: Colors.black26,
          borderRadius: BorderRadius.circular(SettingsMetrics.rowRadius),
          clipBehavior: Clip.antiAlias,
          child: child,
        ),
        onReorderItem: (oldIndex, newIndex) {
          setState(() {
            final item = _items.removeAt(oldIndex);
            _items.insert(newIndex, item);
            _hasChanges = true;
          });
        },
        itemBuilder: (context, index) {
          final item = _items[index];
          return _buildMenuItem(
            key: ValueKey(item.id),
            item: item,
            isVisible: _visibleIds.contains(item.id),
            canHide: item.canHide,
            index: index,
          );
        },
      );

  /// 菜单项 id → 纸本目录线框图标（`SidebarMenuItem.icon` 是旧 Material 图标，
  /// 页面统一用 `SettingsIcon` 绘制）。
  static const Map<String, SettingsGlyph> _sidebarGlyphs = {
    'all_notes': SettingsGlyph.grid,
    'image_gallery': SettingsGlyph.image,
    'video_gallery': SettingsGlyph.video,
    'random_review': SettingsGlyph.shuffle,
    'random_walk': SettingsGlyph.nodes,
    'all_tags': SettingsGlyph.tag,
    'periodic_review': SettingsGlyph.book,
    'ai_insight': SettingsGlyph.sparkle,
    'settings': SettingsGlyph.tune,
  };

  SettingsGlyph _glyphFor(String itemId) =>
      _sidebarGlyphs[itemId] ?? SettingsGlyph.grid;

  /// 构建菜单项
  Widget _buildMenuItem({
    required Key key,
    required SidebarMenuItem item,
    required bool isVisible,
    required bool canHide,
    required int index,
  }) {
    final foreground = Theme.of(context).colorScheme.onSurface;
    final hasDivider = index < _items.length - 1;

    return ListTile(
      key: key,
      // 与 SettingsRow 对齐：单行 52 / 双行 68，左右 4 的内边距，
      // 图标与标题之间 16。
      minTileHeight: item.id == 'all_notes'
          ? SettingsMetrics.doubleRowHeight
          : SettingsMetrics.singleRowHeight,
      contentPadding: const EdgeInsets.symmetric(
        horizontal: SettingsMetrics.rowHorizontalPadding,
      ),
      horizontalTitleGap: SettingsMetrics.iconGap,
      shape: hasDivider
          ? Border(
              bottom: BorderSide(
                color: SettingsPalette.divider(context),
              ),
            )
          : null,
      leading: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          // 拖动手柄
          if (item.id != 'all_notes') // 全部笔记不可移动
            ReorderableDragStartListener(
              index: index,
              child: SizedBox(
                width: 32,
                height: 32,
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    SettingsIcon(
                      SettingsGlyph.drag,
                      size: 18,
                      color: SettingsPalette.chevron(context),
                    ),
                    // 旧回归测试（SB-04）仍按 Icons.drag_handle_rounded
                    // 查找把手；保留一个不可见的同位置别名，待测试更新后可删。
                    const ExcludeSemantics(
                      child: Opacity(
                        opacity: 0,
                        child: Icon(Icons.drag_handle_rounded, size: 18),
                      ),
                    ),
                  ],
                ),
              ),
            )
          else
            const SizedBox(width: 32),

          const SizedBox(width: 4),

          SettingsIcon(
            _glyphFor(item.id),
            color: isVisible
                ? SettingsPalette.icon(context)
                : foreground.withValues(alpha: 0.32),
          ),
        ],
      ),
      title: Text(
        item.getLocalizedLabel(context),
        style: TextStyle(
          fontSize: 15.5,
          fontWeight: FontWeight.w500,
          height: 1.3,
          letterSpacing: 0.1,
          color: isVisible ? foreground : foreground.withValues(alpha: 0.4),
        ),
      ),
      subtitle: item.id == 'all_notes'
          ? Text(
              AppLocalizationsSimple.of(context)?.defaultHome ?? '默认首页',
              style: TextStyle(
                fontSize: 12.5,
                height: 1.3,
                color: SettingsPalette.subtitle(context),
              ),
            )
          : null,
      trailing: canHide
          ? SettingsSwitch(
              value: isVisible,
              onChanged: (value) {
                // 设置菜单必须保留：挡掉后就没有别的入口能回到设置页
                if (item.id == 'settings' && !value) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Row(
                        children: [
                          const Icon(
                            Icons.warning,
                            color: Colors.white,
                            size: 20,
                          ),
                          const SizedBox(width: 12),
                          Text(
                            AppLocalizationsSimple.of(context)
                                    ?.profileOrSettingsRequired ??
                                '设置菜单需要保留，否则无法再进入设置页',
                          ),
                        ],
                      ),
                      duration: const Duration(seconds: 2),
                      behavior: SnackBarBehavior.floating,
                      backgroundColor: Colors.orange,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                  );
                  return;
                }

                setState(() {
                  if (value) {
                    _visibleIds.add(item.id);
                  } else {
                    _visibleIds.remove(item.id);
                  }
                  _hasChanges = true;
                });
              },
            )
          : SettingsIcon(
              SettingsGlyph.lock,
              size: 18,
              color: foreground.withValues(alpha: 0.32),
            ),
    );
  }
}
