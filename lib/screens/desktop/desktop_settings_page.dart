import 'package:flutter/material.dart';
import 'package:inkpaper/screens/desktop/desktop_liquid_glass.dart';
import 'package:inkpaper/screens/desktop/desktop_paper.dart';
import 'package:inkpaper/screens/desktop/desktop_settings_destinations.dart';
import 'package:inkpaper/screens/desktop/desktop_style.dart';
import 'package:inkpaper/widgets/settings_desktop_scope.dart';
import 'package:inkpaper/widgets/settings_icons.dart';
import 'package:inkpaper/widgets/settings_kit.dart';

/// Windows 风格的桌面设置工作区：左侧纸本目录常驻，右侧内容栈显示设置子页。
///
/// 取代了之前的「滑出抽屉 + 整页跳转移动端设置页」：点左目录任一项只切换
/// 右侧内容，不离开工作区；子页内部再进入二级设置（如 偏好设置 → 首页标签
/// 屏蔽、备份与导入 → 本地备份/恢复、实验室 → 安全设置）也在右侧内容栈里
/// 推进，`SettingsScaffold` 自动切换成桌面页头并显示返回箭头。
class DesktopSettingsPage extends StatefulWidget {
  const DesktopSettingsPage({
    required this.initialLocation,
    required this.onExit,
    super.key,
  });

  /// 打开时选中的左侧目录 location；默认 '/preferences'。
  final String initialLocation;

  /// 退出设置工作区，回到三栏笔记壳（左目录顶部返回按钮或右栏根页关闭）。
  final VoidCallback onExit;

  static const double railWidth = 272;
  static const double compactRailWidth = 220;

  @override
  State<DesktopSettingsPage> createState() => _DesktopSettingsPageState();
}

class _DesktopSettingsPageState extends State<DesktopSettingsPage> {
  late String _selectedLocation;
  late GlobalKey<NavigatorState> _paneNavKey;

  @override
  void initState() {
    super.initState();
    _selectedLocation = widget.initialLocation.trim().isEmpty
        ? '/preferences'
        : widget.initialLocation;
    _paneNavKey =
        GlobalKey<NavigatorState>(debugLabel: 'desktop-settings-pane');
  }

  @override
  void didUpdateWidget(covariant DesktopSettingsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.initialLocation != widget.initialLocation) {
      final next = widget.initialLocation.trim().isEmpty
          ? '/preferences'
          : widget.initialLocation;
      if (next != _selectedLocation) {
        _selectedLocation = next;
        _paneNavKey = GlobalKey<NavigatorState>(
          debugLabel: 'desktop-settings-pane',
        );
      }
    }
  }

  void _selectLocation(String location) {
    final canPop = _paneNavKey.currentState?.canPop() ?? false;
    if (location == _selectedLocation && !canPop) {
      return;
    }
    // 切换左目录 = 重开右侧内容栈；点当前项则回到该项根页。
    setState(() {
      _selectedLocation = location;
      _paneNavKey = GlobalKey<NavigatorState>(
        debugLabel: 'desktop-settings-pane',
      );
    });
  }

  Future<void> _openLocation(String location) async {
    final navigator = _paneNavKey.currentState;
    if (navigator == null) {
      return;
    }
    await navigator.push<void>(
      MaterialPageRoute<void>(
        builder: (_) => buildDesktopSettingsDestination(location),
      ),
    );
  }

  void _closeCurrent() {
    final navigator = _paneNavKey.currentState;
    if (navigator != null && navigator.canPop()) {
      navigator.pop();
      return;
    }
    widget.onExit();
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final isGlass = DesktopTokens.isLiquidGlass(context);
    final groups = buildDesktopSettingsGroups(context);

    return ColoredBox(
      key: const Key('desktop-settings-page'),
      color: isGlass ? Colors.transparent : colors.surface,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final railWidth = constraints.maxWidth < 980
              ? DesktopSettingsPage.compactRailWidth
              : DesktopSettingsPage.railWidth;
          final rail = SizedBox(
            width: railWidth,
            child: _SettingsRail(
              groups: groups,
              selectedLocation: _selectedLocation,
              onSelect: _selectLocation,
              onExit: widget.onExit,
            ),
          );
          final content = ColoredBox(
            key: const Key('desktop-settings-content'),
            color: isGlass ? Colors.transparent : colors.surface,
            child: SettingsDesktopScope(
              openLocation: _openLocation,
              closeCurrent: _closeCurrent,
              transparentBackground: isGlass,
              child: Navigator(
                key: _paneNavKey,
                onGenerateRoute: (settings) => MaterialPageRoute<void>(
                  settings: settings,
                  builder: (_) =>
                      buildDesktopSettingsDestination(_selectedLocation),
                ),
              ),
            ),
          );
          if (isGlass) {
            return BackdropGroup(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(10, 4, 10, 10),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    LiquidGlassSurface(
                      tintColor: DesktopTokens.navSurface(context),
                      useBackdropGroup: true,
                      child: rail,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: LiquidGlassSurface(
                        tintColor: DesktopTokens.paperSurface(context),
                        useBackdropGroup: true,
                        child: content,
                      ),
                    ),
                  ],
                ),
              ),
            );
          }
          return Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              rail,
              Container(
                width: 1,
                color: DesktopTokens.hairline(context),
              ),
              Expanded(child: content),
            ],
          );
        },
      ),
    );
  }
}

class _SettingsRail extends StatelessWidget {
  const _SettingsRail({
    required this.groups,
    required this.selectedLocation,
    required this.onSelect,
    required this.onExit,
  });

  final List<DesktopSettingsGroup> groups;
  final String selectedLocation;
  final ValueChanged<String> onSelect;
  final VoidCallback onExit;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final isGlass = DesktopTokens.isLiquidGlass(context);

    return ColoredBox(
      color: isGlass ? Colors.transparent : colors.surface,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 14, 12, 10),
            child: Row(
              children: [
                if (isGlass)
                  LiquidGlassRefractionPill(
                    borderRadius: 999,
                    enableStretch: false,
                    child: DesktopPaperIconButton(
                      key: const ValueKey('desktop-settings-exit'),
                      tooltip: '返回笔记',
                      glyph: SettingsGlyph.chevronLeft,
                      onTap: onExit,
                    ),
                  )
                else
                  DesktopPaperIconButton(
                    key: const ValueKey('desktop-settings-exit'),
                    tooltip: '返回笔记',
                    glyph: SettingsGlyph.chevronLeft,
                    onTap: onExit,
                  ),
                SizedBox(width: isGlass ? 8 : 4),
                Expanded(
                  child: Semantics(
                    header: true,
                    child: Text(
                      '设置',
                      style: TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.w600,
                        height: 1.3,
                        letterSpacing: 0.2,
                        color: colors.onSurface,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          DesktopTokens.hairlineDivider(context),
          Expanded(
            child: ListView(
              key: const Key('desktop-settings-rail'),
              padding: const EdgeInsets.fromLTRB(12, 2, 12, 16),
              children: [
                for (final group in groups) ...[
                  Padding(
                    padding: const EdgeInsets.fromLTRB(10, 18, 10, 6),
                    child: Text(
                      group.title,
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        letterSpacing: 0.75,
                        color: SettingsPalette.sectionTitle(context),
                      ),
                    ),
                  ),
                  for (final entry in group.entries)
                    _SettingsRailItem(
                      entry: entry,
                      selected: entry.location == selectedLocation,
                      onTap: () => onSelect(entry.location),
                    ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _SettingsRailItem extends StatelessWidget {
  const _SettingsRailItem({
    required this.entry,
    required this.selected,
    required this.onTap,
  });

  final DesktopSettingsEntry entry;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final accent = DesktopTokens.accent(context);
    final isGlass = DesktopTokens.isLiquidGlass(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final iconColor = selected ? accent : DesktopTokens.icon(context);
    final radius = BorderRadius.circular(isGlass ? 12 : 6);

    return Semantics(
      button: true,
      selected: selected,
      label: entry.label,
      child: DecoratedBox(
        decoration: isGlass && selected
            ? BoxDecoration(
                borderRadius: radius,
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: isDark
                      ? <Color>[
                          Colors.white.withValues(alpha: 0.19),
                          Colors.white.withValues(alpha: 0.10),
                        ]
                      : <Color>[
                          Colors.white.withValues(alpha: 0.90),
                          Colors.white.withValues(alpha: 0.62),
                        ],
                ),
                border: Border.all(
                  color: Colors.white.withValues(alpha: isDark ? 0.30 : 0.96),
                ),
                boxShadow: <BoxShadow>[
                  BoxShadow(
                    color: Colors.black.withValues(alpha: isDark ? 0.28 : 0.08),
                    blurRadius: 12,
                    offset: const Offset(0, 3),
                  ),
                ],
              )
            : const BoxDecoration(),
        child: Material(
          color: Colors.transparent,
          borderRadius: radius,
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            key: ValueKey('desktop-settings-rail-${entry.location}'),
            onTap: onTap,
            hoverColor: DesktopTokens.hover(context),
            focusColor: accent.withValues(alpha: 0.10),
            borderRadius: radius,
            child: SizedBox(
              height: 40,
              child: Padding(
                padding: const EdgeInsets.only(left: 4, right: 10),
                child: Row(
                  children: [
                    SizedBox(
                      width: 2,
                      height: 16,
                      child: ColoredBox(
                        color:
                            selected && !isGlass ? accent : Colors.transparent,
                      ),
                    ),
                    const SizedBox(width: 6),
                    SettingsIcon(entry.glyph, size: 18, color: iconColor),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        entry.label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: DesktopText.navItem(context, selected: selected),
                      ),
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
