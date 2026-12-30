// ============================================================================
// WP-04 · 自定义纸本标题栏（DesktopTitleBar）
//
// 对外接口：
//   - 枚举：[DesktopTitleSyncState]（idle / syncing / error）
//   - 常量：[kDesktopTitleBarHeight]、[kDesktopCaptionButtonWidth]、
//     [kDesktopCommandBoxMinWidth]、[kDesktopCommandBoxMaxWidth]、
//     [kDesktopCommandBoxHeight]
//   - 组件：[DesktopTitleBar]
//
// 标题栏本身只提供「拖动区 + 按钮回调」：隐藏原生标题栏由主控在装配时调用
// `windowManager.setTitleBarStyle(TitleBarStyle.hidden)` 完成；原生窗口拖动
// 经 [onBeginDrag] 回调交给主控接 `windowManager.startDragging()`，双击还原
// 经 [onDoubleTapTitle] 上交。组件不直接持有 windowManager 引用，Widget 测试
// 在没有平台通道的环境下也能完整驱动。
//
// 视觉口径（对齐 WINDOWS_UI_AESTHETIC_SPEC v2.0 §4.1）：高 42px，底部 1px 发丝线；
// 中央命令触发框 160~380 × 28，8px 圆角；右侧三个窗口按钮 44 × 42。
// ============================================================================

import 'dart:async';

import 'package:flutter/gestures.dart' show kPrimaryButton, PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:inkpaper/screens/desktop/desktop_liquid_glass.dart';
import 'package:inkpaper/screens/desktop/desktop_paper.dart';
import 'package:inkpaper/screens/desktop/desktop_style.dart';
import 'package:inkpaper/widgets/settings_icons.dart';

/// 标题栏高度（素白工作台顶栏 42px）。
const double kDesktopTitleBarHeight = 42;

/// 右侧窗口按钮宽度（Windows 11 节奏，44 × 42）。
const double kDesktopCaptionButtonWidth = 44;

/// 中央命令触发框宽度下限 / 上限。
const double kDesktopCommandBoxMinWidth = 160;
const double kDesktopCommandBoxMaxWidth = 380;

/// 中央命令触发框高度。
const double kDesktopCommandBoxHeight = 28;

/// 顶栏同步微状态。
enum DesktopTitleSyncState {
  /// 空闲：已同步 / 暂无同步任务。
  idle,

  /// 正在同步。
  syncing,

  /// 同步出错。
  error,
}

/// 顶栏外观快捷切换项。
enum DesktopAppearance {
  /// 素白（浅色冷中性）。
  cleanWhite('素白'),

  /// 暖纸（浅色微暖纸面）。
  warmPaper('暖纸'),

  /// 墨夜（深色模式）。
  dark('墨夜'),

  /// 液态玻璃（浅色 iOS 26 / macOS Tahoe 通透悬浮玻璃）。
  liquidGlass('液态玻璃'),

  /// 深色液态玻璃（夜间星云极光 + 烟熏高光折射玻璃）。
  darkLiquidGlass('深色液态玻璃');

  const DesktopAppearance(this.label);

  final String label;
}

/// 自定义纸本标题栏：左侧折叠按钮 + 品牌标识，中央命令面板触发框，
/// 右侧同步状态点 + 最小化 / 最大化还原 / 关闭按钮。
///
/// 所有动作经回调注入；回调为空时对应按钮仍然渲染，点击不崩溃。
class DesktopTitleBar extends StatelessWidget {
  const DesktopTitleBar({
    this.navCollapsed = false,
    this.syncState = DesktopTitleSyncState.idle,
    this.isMaximized = false,
    this.appearance = DesktopAppearance.cleanWhite,
    this.onSelectAppearance,
    this.glassBackdropMode = DesktopGlassBackdropMode.aurora,
    this.onSelectGlassBackdropMode,
    this.brandLabel = 'InkPaper',
    this.commandHint = '搜索或输入命令…',
    this.zenMode = false,
    this.onExitZenMode,
    this.onToggleNav,
    this.onBack,
    this.onOpenCommandPalette,
    this.onSyncTap,
    this.onMinimize,
    this.onMaximizeToggle,
    this.onClose,
    this.onBeginDrag,
    this.onDoubleTapTitle,
    super.key,
  });

  /// 侧边栏当前是否为折叠态（切换图标 / tooltip 文案用）。
  final bool navCollapsed;

  /// 同步微状态。
  final DesktopTitleSyncState syncState;

  /// 窗口当前是否处于最大化态（最大化按钮图标随之切换为还原）。
  final bool isMaximized;

  /// 当前外观（素白 / 暖纸 / 墨夜 / 液态玻璃 / 深色液态玻璃）。
  final DesktopAppearance appearance;

  /// 外观切换回调；非空且非禅模式时在窗口按钮左侧渲染快捷菜单按钮。
  final ValueChanged<DesktopAppearance>? onSelectAppearance;

  /// 当前液态玻璃底景模式（纯净银雾 / 透视桌面 Mica / 透视桌面 Acrylic）。
  final DesktopGlassBackdropMode glassBackdropMode;

  /// 液态玻璃底景切换回调；处于液态玻璃皮肤且非空时在外观菜单底部展示底景子分组。
  final ValueChanged<DesktopGlassBackdropMode>? onSelectGlassBackdropMode;

  /// 品牌标识文案。
  final String brandLabel;

  /// 中央命令框提示文案。
  final String commandHint;

  /// 折叠 / 展开侧边栏回调。
  final VoidCallback? onToggleNav;

  /// 非空时左侧渲染「返回上一页」按钮替代折叠侧边栏按钮（用于二级路由页）。
  final VoidCallback? onBack;

  /// 禅模式：隐藏命令框、品牌文案与同步状态点，仅保留退出按钮、拖动区与窗口三键。
  final bool zenMode;

  /// 退出禅模式回调；为空时回退到 [onToggleNav]。
  final VoidCallback? onExitZenMode;

  /// 打开命令面板回调。
  final VoidCallback? onOpenCommandPalette;

  /// 点击顶栏同步状态点回调（如出错态点击重试同步）。
  final VoidCallback? onSyncTap;

  /// 最小化窗口回调。
  final VoidCallback? onMinimize;

  /// 最大化 / 还原切换回调。
  final VoidCallback? onMaximizeToggle;

  /// 关闭窗口回调。
  final VoidCallback? onClose;

  /// 拖动开始回调（主控接 `windowManager.startDragging()`）。
  final VoidCallback? onBeginDrag;

  /// 标题栏双击回调（主控接最大化 / 还原切换）。
  final VoidCallback? onDoubleTapTitle;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: '窗口标题栏',
      child: SizedBox(
        height: kDesktopTitleBarHeight,
        child: LayoutBuilder(
          builder: (context, constraints) {
            final maxWidth = constraints.maxWidth.isFinite
                ? constraints.maxWidth
                : MediaQuery.sizeOf(context).width;
            const leftReserved = 180.0;
            final rightReserved =
                zenMode ? 132.0 : (onSelectAppearance != null ? 176.0 : 132.0);
            final commandWidth =
                (maxWidth - leftReserved - rightReserved).clamp(
              kDesktopCommandBoxMinWidth,
              kDesktopCommandBoxMaxWidth,
            );
            final isGlass = DesktopTokens.isLiquidGlass(context);
            final stack = Stack(
              children: <Widget>[
                // 背景层：普通皮肤用 navSurface 纸面 + 发丝线；液态玻璃采用 macOS Tahoe
                // 无界融合顶栏，底层柔雾极光直接贯通顶部，只让控件本身以玻璃胶囊悬浮。
                Positioned.fill(
                  child: Container(
                    height: kDesktopTitleBarHeight,
                    decoration: BoxDecoration(
                      color: isGlass
                          ? Colors.transparent
                          : DesktopTokens.navSurface(context),
                      border: isGlass
                          ? null
                          : Border(
                              bottom: BorderSide(
                                color: DesktopTokens.hairline(context),
                              ),
                            ),
                    ),
                  ),
                ),
                // 拖动 / 双击层：位于控件之下，Listener 在按下瞬间触发拖动，
                // 不受手势竞技场约 18px slop 阈值影响，双击第二击不重复进入拖动。
                Positioned.fill(
                  child: _TitleBarDragSurface(
                    onBeginDrag: onBeginDrag,
                    onDoubleTap: onDoubleTapTitle,
                  ),
                ),
                // 中央命令框：相对整条标题栏精确居中，不受左右区宽度差影响。
                if (!zenMode)
                  Positioned.fill(
                    child: Center(
                      child: _buildCommandBox(context, commandWidth),
                    ),
                  ),
                // 上层控件：左右贴边排布，优先命中避免窄窗重叠时误触命令框。
                Positioned(
                  left: 0,
                  top: 0,
                  height: kDesktopTitleBarHeight,
                  child: zenMode ? _buildZenLeft(context) : _buildLeft(context),
                ),
                Positioned(
                  right: 0,
                  top: 0,
                  height: kDesktopTitleBarHeight,
                  child: _buildRight(context),
                ),
              ],
            );
            return isGlass ? BackdropGroup(child: stack) : stack;
          },
        ),
      ),
    );
  }

  // ── 左侧：折叠按钮 + 品牌 ────────────────────────────────────────────────

  Widget _buildLeft(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        if (onBack != null)
          _CaptionIconButton(
            tooltip: '返回',
            semantics: '返回上一页',
            onTap: onBack,
            child: SettingsIcon(
              SettingsGlyph.chevronLeft,
              size: 17,
              color: DesktopTokens.icon(context),
            ),
          )
        else
          _CaptionIconButton(
            tooltip: navCollapsed ? '展开侧边栏' : '折叠侧边栏',
            semantics: '切换侧边栏',
            onTap: onToggleNav,
            child: SettingsIcon(
              navCollapsed ? SettingsGlyph.menu : SettingsGlyph.sidebar,
              size: 17,
              color: DesktopTokens.icon(context),
            ),
          ),
        const SizedBox(width: 8),
        Padding(
          padding: const EdgeInsets.only(left: 4),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: Image.asset(
                  'assets/images/logo.webp',
                  width: 18,
                  height: 18,
                  fit: BoxFit.cover,
                  errorBuilder: (_, __, ___) => SettingsIcon(
                    SettingsGlyph.draft,
                    size: 16,
                    color: DesktopTokens.accent(context),
                  ),
                ),
              ),
              const SizedBox(width: 6),
              Text(
                brandLabel,
                style: TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w600,
                  letterSpacing: 0.2,
                  color: Theme.of(context).colorScheme.onSurface,
                ),
              ),
              if (syncState != DesktopTitleSyncState.idle) ...<Widget>[
                const SizedBox(width: 4),
                _SyncDot(state: syncState, onTap: onSyncTap),
              ],
            ],
          ),
        ),
        const SizedBox(width: 12),
      ],
    );
  }

  // ── 禅模式左侧：极简退出禅模式入口 ──────────────────────────────────────

  Widget _buildZenLeft(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(left: 8),
      child: Tooltip(
        message: '退出禅模式',
        child: InkWell(
          onTap: onExitZenMode ?? onToggleNav,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                SettingsIcon(
                  SettingsGlyph.zen,
                  size: 15,
                  color: DesktopTokens.icon(context),
                ),
                const SizedBox(width: 6),
                Text('退出禅模式', style: DesktopText.meta(context)),
              ],
            ),
          ),
        ),
      ),
    );
  }

  // ── 中央：命令面板触发框 ────────────────────────────────────────────────

  Widget _buildCommandBox(BuildContext context, double width) {
    return Tooltip(
      message: '打开命令面板 (Ctrl+K)',
      child: _HoverSurface(
        onTap: onOpenCommandPalette,
        semantics: '打开命令面板 (Ctrl+K)',
        hoverColor: DesktopTokens.hover(context),
        child: SizedBox(
          width: width,
          height: kDesktopCommandBoxHeight,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10),
            child: Row(
              children: <Widget>[
                SettingsIcon(
                  SettingsGlyph.search,
                  size: 14,
                  color: DesktopTokens.faint(context),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    commandHint,
                    overflow: TextOverflow.ellipsis,
                    style: DesktopText.meta(context),
                  ),
                ),
                const SizedBox(width: 8),
                const _KeyCap(label: 'Ctrl K'),
              ],
            ),
          ),
        ),
      ),
    );
  }

  // ── 右侧：外观快捷切换 + 窗口按钮 ──────────────────────────────────────

  Widget _buildRight(BuildContext context) {
    final isGlass = DesktopTokens.isLiquidGlass(context);
    final windowButtons = <Widget>[
      _CaptionButton(
        tooltip: '最小化',
        semantics: '最小化窗口',
        onTap: onMinimize,
        compactGlass: isGlass,
        child: const SettingsIcon(
          SettingsGlyph.captionMinimize,
          size: 15,
        ),
      ),
      _CaptionButton(
        tooltip: isMaximized ? '还原' : '最大化',
        semantics: isMaximized ? '还原窗口' : '最大化窗口',
        onTap: onMaximizeToggle,
        compactGlass: isGlass,
        child: SettingsIcon(
          isMaximized
              ? SettingsGlyph.captionRestore
              : SettingsGlyph.captionMaximize,
          size: 15,
        ),
      ),
      _CaptionButton(
        tooltip: '关闭',
        semantics: '关闭窗口',
        danger: true,
        onTap: onClose,
        compactGlass: isGlass,
        child: const SettingsIcon(
          SettingsGlyph.close,
          size: 15,
        ),
      ),
    ];
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        if (!zenMode && onSelectAppearance != null)
          _AppearanceMenuButton(
            appearance: appearance,
            onSelected: onSelectAppearance!,
            glassBackdropMode: glassBackdropMode,
            onSelectGlassBackdropMode: onSelectGlassBackdropMode,
          ),
        if (isGlass)
          Padding(
            padding: const EdgeInsets.only(left: 4, right: 10),
            child: Center(
              child: LiquidGlassRefractionPill(
                borderRadius: DesktopLiquidGlassTokens.pillRadius,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 2),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: windowButtons,
                  ),
                ),
              ),
            ),
          )
        else
          ...windowButtons,
      ],
    );
  }
}

/// 标题栏拖动层：`Listener` 左键按下立即回调 `onBeginDrag`，不依赖平移手势
/// 阈值；300ms 内的第二次相邻按下视为双击第二击，不重复进入原生拖动循环，
/// 交由 `GestureDetector.onDoubleTap` 触发最大化 / 还原切换。
class _TitleBarDragSurface extends StatefulWidget {
  const _TitleBarDragSurface({
    this.onBeginDrag,
    this.onDoubleTap,
  });

  final VoidCallback? onBeginDrag;
  final VoidCallback? onDoubleTap;

  @override
  State<_TitleBarDragSurface> createState() => _TitleBarDragSurfaceState();
}

class _TitleBarDragSurfaceState extends State<_TitleBarDragSurface> {
  static const Duration _doubleTapWindow = Duration(milliseconds: 300);

  bool _secondTapExpected = false;
  Timer? _windowTimer;

  void _handlePointerDown(PointerDownEvent event) {
    if (event.kind == PointerDeviceKind.mouse &&
        (event.buttons & kPrimaryButton) == 0) {
      return;
    }
    // 用 Timer 跟踪双击窗口：真实环境与 Widget 测试的假时钟（pump）天然同步，
    // 不依赖 DateTime.now() 墙钟（测试泵帧推进假时间时墙钟不前进）。
    final isSecondTap = _secondTapExpected;
    _windowTimer?.cancel();
    if (isSecondTap) {
      _secondTapExpected = false;
      return;
    }
    _secondTapExpected = true;
    _windowTimer = Timer(_doubleTapWindow, () {
      _secondTapExpected = false;
    });
    widget.onBeginDrag?.call();
  }

  @override
  void dispose() {
    _windowTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onDoubleTap: widget.onDoubleTap,
      child: Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: _handlePointerDown,
        child: const SizedBox.expand(),
      ),
    );
  }
}

/// 键帽徽章：命令框右侧的 `Ctrl K` 提示。
class _KeyCap extends StatelessWidget {
  const _KeyCap({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: DesktopTokens.noteCardBorder(context)),
        color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.03),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 11,
          height: 1.2,
          fontFamily: 'Consolas',
          fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
          color: DesktopTokens.muted(context),
        ),
      ),
    );
  }
}

/// 同步微状态点。
class _SyncDot extends StatelessWidget {
  const _SyncDot({required this.state, this.onTap});

  final DesktopTitleSyncState state;
  final VoidCallback? onTap;

  Color _color(BuildContext context) {
    switch (state) {
      case DesktopTitleSyncState.idle:
        return DesktopTokens.icon(context);
      case DesktopTitleSyncState.syncing:
        return DesktopTokens.accent(context);
      case DesktopTitleSyncState.error:
        return DesktopTokens.danger(context);
    }
  }

  String _tooltip() {
    switch (state) {
      case DesktopTitleSyncState.idle:
        return '已同步';
      case DesktopTitleSyncState.syncing:
        return '正在同步…';
      case DesktopTitleSyncState.error:
        return '同步出错，点击重试';
    }
  }

  @override
  Widget build(BuildContext context) {
    final dot = Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
      child: Container(
        width: 8,
        height: 8,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: _color(context),
        ),
      ),
    );
    final interactive = onTap != null && state == DesktopTitleSyncState.error;
    return Tooltip(
      message: _tooltip(),
      child: Semantics(
        label: _tooltip(),
        button: interactive,
        child: interactive
            ? MouseRegion(
                cursor: SystemMouseCursors.click,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: onTap,
                  child: dot,
                ),
              )
            : dot,
      ),
    );
  }
}

/// 顶栏外观与玻璃底景快捷切换按钮。
class _AppearanceMenuButton extends StatefulWidget {
  const _AppearanceMenuButton({
    required this.appearance,
    required this.onSelected,
    this.glassBackdropMode = DesktopGlassBackdropMode.aurora,
    this.onSelectGlassBackdropMode,
  });

  final DesktopAppearance appearance;
  final ValueChanged<DesktopAppearance> onSelected;
  final DesktopGlassBackdropMode glassBackdropMode;
  final ValueChanged<DesktopGlassBackdropMode>? onSelectGlassBackdropMode;

  @override
  State<_AppearanceMenuButton> createState() => _AppearanceMenuButtonState();
}

class _AppearanceMenuButtonState extends State<_AppearanceMenuButton> {
  final GlobalKey _anchorKey = GlobalKey();
  bool _hovered = false;

  Future<void> _open() async {
    final anchorContext = _anchorKey.currentContext;
    if (anchorContext == null) {
      return;
    }
    final anchorBox = anchorContext.findRenderObject();
    if (anchorBox is! RenderBox) {
      return;
    }
    final overlay = Overlay.of(context);
    final overlayBox = overlay.context.findRenderObject();
    if (overlayBox is! RenderBox) {
      return;
    }
    final topLeft = anchorBox.localToGlobal(Offset.zero, ancestor: overlayBox);
    final bottomRight = anchorBox.localToGlobal(
      anchorBox.size.bottomRight(Offset.zero),
      ancestor: overlayBox,
    );
    final rect = Rect.fromPoints(topLeft, bottomRight);
    final position = RelativeRect.fromRect(
      rect.translate(0, rect.height + 6),
      Offset.zero & overlayBox.size,
    );
    final showGlassBackdrops = widget.onSelectGlassBackdropMode != null &&
        (widget.appearance == DesktopAppearance.liquidGlass ||
            widget.appearance == DesktopAppearance.darkLiquidGlass);
    final selected = await showDesktopPaperMenu<Object>(
      context: context,
      position: position,
      entries: <DesktopPaperMenuEntry<Object>>[
        for (final item in DesktopAppearance.values)
          DesktopPaperMenuItem<Object>(
            value: item,
            label: item.label,
            selected: item == widget.appearance,
          ),
        if (showGlassBackdrops) ...<DesktopPaperMenuEntry<Object>>[
          const DesktopPaperMenuDivider<Object>(),
          const DesktopPaperMenuHeader<Object>('玻璃底景'),
          for (final mode in DesktopGlassBackdropMode.values)
            DesktopPaperMenuItem<Object>(
              value: mode,
              label: mode.label,
              selected: mode == widget.glassBackdropMode,
            ),
        ],
      ],
    );
    if (!mounted || selected == null) {
      return;
    }
    if (selected is DesktopAppearance) {
      widget.onSelected(selected);
    } else if (selected is DesktopGlassBackdropMode) {
      widget.onSelectGlassBackdropMode?.call(selected);
    }
  }

  @override
  Widget build(BuildContext context) {
    final tooltip = '切换外观（当前：${widget.appearance.label}）';
    final isGlass = DesktopTokens.isLiquidGlass(context);
    final iconWidget = SettingsIcon(
      SettingsGlyph.theme,
      size: 16,
      color: DesktopTokens.icon(context),
    );
    return Tooltip(
      message: tooltip,
      child: Semantics(
        label: tooltip,
        button: true,
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          onEnter: (_) => setState(() => _hovered = true),
          onExit: (_) => setState(() => _hovered = false),
          child: GestureDetector(
            key: _anchorKey,
            behavior: HitTestBehavior.opaque,
            onTap: _open,
            child: isGlass
                ? SizedBox(
                    width: 38,
                    height: kDesktopTitleBarHeight,
                    child: Center(
                      child: LiquidGlassRefractionPill(
                        borderRadius: DesktopLiquidGlassTokens.pillRadius,
                        child: SizedBox(
                          width: 28,
                          height: 28,
                          child: Center(child: iconWidget),
                        ),
                      ),
                    ),
                  )
                : Container(
                    width: 38,
                    height: kDesktopTitleBarHeight,
                    color: _hovered
                        ? DesktopTokens.hover(context)
                        : Colors.transparent,
                    child: Center(child: iconWidget),
                  ),
          ),
        ),
      ),
    );
  }
}

/// 窗口按钮（最小化 / 最大化 / 关闭）：44 × 38，hover 微底；
/// 危险态（关闭）hover 使用克制的危险底，图标文字反白。
class _CaptionButton extends StatefulWidget {
  const _CaptionButton({
    required this.tooltip,
    required this.semantics,
    required this.child,
    this.onTap,
    this.danger = false,
    this.compactGlass = false,
  });

  final String tooltip;
  final String semantics;
  final Widget child;
  final VoidCallback? onTap;
  final bool danger;
  final bool compactGlass;

  @override
  State<_CaptionButton> createState() => _CaptionButtonState();
}

class _CaptionButtonState extends State<_CaptionButton> {
  bool _hovered = false;

  void _handleEnter(_) => setState(() => _hovered = true);
  void _handleExit(_) => setState(() => _hovered = false);

  @override
  Widget build(BuildContext context) {
    final background = _hovered
        ? (widget.danger
            ? DesktopTokens.danger(context)
            : DesktopTokens.hover(context))
        : Colors.transparent;
    final contentColor = widget.danger && _hovered
        ? DesktopTokens.onAccent(context)
        : DesktopTokens.icon(context);

    return Tooltip(
      message: widget.tooltip,
      child: Semantics(
        label: widget.semantics,
        button: true,
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          onEnter: _handleEnter,
          onExit: _handleExit,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: widget.onTap,
            child: widget.compactGlass
                ? Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 2,
                      vertical: 2,
                    ),
                    child: Container(
                      width: 28,
                      height: 24,
                      decoration: BoxDecoration(
                        color: background,
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Center(
                        child: IconTheme(
                          data: IconThemeData(color: contentColor),
                          child: widget.child,
                        ),
                      ),
                    ),
                  )
                : Container(
                    width: kDesktopCaptionButtonWidth,
                    height: kDesktopTitleBarHeight,
                    color: background,
                    child: Center(
                      child: IconTheme(
                        data: IconThemeData(color: contentColor),
                        child: widget.child,
                      ),
                    ),
                  ),
          ),
        ),
      ),
    );
  }
}

/// 左侧折叠按钮 / 命令框共用的图标按钮（方形 hover 微底）。
class _CaptionIconButton extends StatefulWidget {
  const _CaptionIconButton({
    required this.tooltip,
    required this.semantics,
    required this.child,
    this.onTap,
  });

  final String tooltip;
  final String semantics;
  final Widget child;
  final VoidCallback? onTap;

  @override
  State<_CaptionIconButton> createState() => _CaptionIconButtonState();
}

class _CaptionIconButtonState extends State<_CaptionIconButton> {
  bool _hovered = false;

  void _handleEnter(_) => setState(() => _hovered = true);
  void _handleExit(_) => setState(() => _hovered = false);

  @override
  Widget build(BuildContext context) {
    final isGlass = DesktopTokens.isLiquidGlass(context);
    return Tooltip(
      message: widget.tooltip,
      child: Semantics(
        label: widget.semantics,
        button: true,
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          onEnter: _handleEnter,
          onExit: _handleExit,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: widget.onTap,
            child: isGlass
                ? Padding(
                    padding: const EdgeInsets.only(left: 6),
                    child: SizedBox(
                      width: 34,
                      height: kDesktopTitleBarHeight,
                      child: Center(
                        child: LiquidGlassRefractionPill(
                          borderRadius: DesktopLiquidGlassTokens.pillRadius,
                          child: SizedBox(
                            width: 28,
                            height: 28,
                            child: Center(child: widget.child),
                          ),
                        ),
                      ),
                    ),
                  )
                : Container(
                    width: 38,
                    height: kDesktopTitleBarHeight,
                    color: _hovered
                        ? DesktopTokens.hover(context)
                        : Colors.transparent,
                    child: Center(child: widget.child),
                  ),
          ),
        ),
      ),
    );
  }
}

/// 带 hover 微底的可点表面（命令框用）。
class _HoverSurface extends StatefulWidget {
  const _HoverSurface({
    required this.child,
    required this.semantics,
    required this.hoverColor,
    this.onTap,
  });

  final Widget child;
  final String semantics;
  final Color hoverColor;
  final VoidCallback? onTap;

  @override
  State<_HoverSurface> createState() => _HoverSurfaceState();
}

class _HoverSurfaceState extends State<_HoverSurface> {
  bool _hovered = false;

  void _handleEnter(_) => setState(() => _hovered = true);
  void _handleExit(_) => setState(() => _hovered = false);

  @override
  Widget build(BuildContext context) {
    final isGlass = DesktopTokens.isLiquidGlass(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    if (isGlass) {
      return Semantics(
        label: widget.semantics,
        button: true,
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          onEnter: _handleEnter,
          onExit: _handleExit,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: widget.onTap,
            child: LiquidGlassRefractionPill(
              borderRadius: 14,
              refractionHeight: 7,
              refractionAmount: 22,
              tintAmount:
                  _hovered ? (isDark ? 0.46 : 0.44) : (isDark ? 0.34 : 0.28),
              shadows: <BoxShadow>[
                BoxShadow(
                  color: (isDark ? Colors.black : const Color(0xFF102030))
                      .withValues(
                    alpha: _hovered
                        ? (isDark ? 0.38 : 0.12)
                        : (isDark ? 0.28 : 0.07),
                  ),
                  blurRadius: _hovered ? 16 : 12,
                  offset: const Offset(0, 3),
                ),
              ],
              child: widget.child,
            ),
          ),
        ),
      );
    }

    final baseColor = DesktopTokens.noteCardSurface(context);
    final bgColor =
        _hovered ? Color.alphaBlend(widget.hoverColor, baseColor) : baseColor;
    return Semantics(
      label: widget.semantics,
      button: true,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: _handleEnter,
        onExit: _handleExit,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 100),
            decoration: BoxDecoration(
              color: bgColor,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(
                color: DesktopTokens.noteCardBorder(context),
              ),
            ),
            child: widget.child,
          ),
        ),
      ),
    );
  }
}
