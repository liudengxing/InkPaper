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
// 视觉口径（对齐 WINDOWS_UI_AESTHETIC_SPEC 4.1）：高 38px，底部 1px 发丝线；
// 中央命令触发框 260~360 × 26；右侧三个窗口按钮 44 × 38。
// ============================================================================

import 'package:flutter/material.dart';
import 'package:inkpaper/screens/desktop/desktop_style.dart';
import 'package:inkpaper/widgets/settings_icons.dart';

/// 标题栏高度（纸本顶栏 38px）。
const double kDesktopTitleBarHeight = 38;

/// 右侧窗口按钮宽度（Windows 11 节奏，44 × 38）。
const double kDesktopCaptionButtonWidth = 44;

/// 中央命令触发框宽度下限 / 上限。
const double kDesktopCommandBoxMinWidth = 260;
const double kDesktopCommandBoxMaxWidth = 360;

/// 中央命令触发框高度。
const double kDesktopCommandBoxHeight = 26;

/// 顶栏同步微状态。
enum DesktopTitleSyncState {
  /// 空闲：已同步 / 暂无同步任务。
  idle,

  /// 正在同步。
  syncing,

  /// 同步出错。
  error,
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
    this.brandLabel = 'InkPaper',
    this.commandHint = '搜索或输入命令…',
    this.onToggleNav,
    this.onOpenCommandPalette,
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

  /// 品牌标识文案。
  final String brandLabel;

  /// 中央命令框提示文案。
  final String commandHint;

  /// 折叠 / 展开侧边栏回调。
  final VoidCallback? onToggleNav;

  /// 打开命令面板回调。
  final VoidCallback? onOpenCommandPalette;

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
      child: Stack(
        children: <Widget>[
          // 背景层：纸本表面 + 底部发丝线。
          Container(
            height: kDesktopTitleBarHeight,
            decoration: BoxDecoration(
              color: DesktopTokens.elevatedSurface(context),
              border: Border(
                bottom: BorderSide(
                  color: DesktopTokens.hairline(context),
                ),
              ),
            ),
          ),
          // 拖动 / 双击层：位于控件之下，空白区域才命中，避免与内层点击识别器
          // 在同一手势 arena 竞争。
          Positioned.fill(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onPanStart: (_) => onBeginDrag?.call(),
              onDoubleTap: onDoubleTapTitle,
            ),
          ),
          // 上层控件：左侧折叠 + 品牌、中央命令框、右侧状态点与窗口按钮。
          SizedBox(
            height: kDesktopTitleBarHeight,
            child: Row(
              children: <Widget>[
                _buildLeft(context),
                Expanded(
                  child: Center(
                    child: _buildCommandBox(context),
                  ),
                ),
                _buildRight(context),
              ],
            ),
          ),
        ],
      ),
    );
  }

  // ── 左侧：折叠按钮 + 品牌 ────────────────────────────────────────────────

  Widget _buildLeft(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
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
              SettingsIcon(
                SettingsGlyph.draft,
                size: 16,
                color: DesktopTokens.accent(context),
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
            ],
          ),
        ),
        const SizedBox(width: 12),
      ],
    );
  }

  // ── 中央：命令面板触发框 ────────────────────────────────────────────────

  Widget _buildCommandBox(BuildContext context) {
    return Tooltip(
      message: '打开命令面板 (Ctrl+K)',
      child: _HoverSurface(
        onTap: onOpenCommandPalette,
        semantics: '打开命令面板 (Ctrl+K)',
        hoverColor: DesktopTokens.hover(context),
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            minWidth: kDesktopCommandBoxMinWidth,
            maxWidth: kDesktopCommandBoxMaxWidth,
          ),
          child: SizedBox(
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
      ),
    );
  }

  // ── 右侧：同步状态点 + 窗口按钮 ─────────────────────────────────────────

  Widget _buildRight(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        _SyncDot(state: syncState),
        const SizedBox(width: 4),
        _CaptionButton(
          tooltip: '最小化',
          semantics: '最小化窗口',
          onTap: onMinimize,
          child: const _CaptionShape(kind: _CaptionKind.minimize),
        ),
        _CaptionButton(
          tooltip: isMaximized ? '还原' : '最大化',
          semantics: isMaximized ? '还原窗口' : '最大化窗口',
          onTap: onMaximizeToggle,
          child: _CaptionShape(
            kind: isMaximized ? _CaptionKind.restore : _CaptionKind.maximize,
          ),
        ),
        _CaptionButton(
          tooltip: '关闭',
          semantics: '关闭窗口',
          danger: true,
          onTap: onClose,
          child: SettingsIcon(
            SettingsGlyph.close,
            size: 16,
            color: DesktopTokens.icon(context),
          ),
        ),
      ],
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
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(4),
        border: Border.all(color: DesktopTokens.hairline(context)),
        color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.03),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 11,
          height: 1.3,
          fontFamily: 'Consolas',
          color: DesktopTokens.muted(context),
        ),
      ),
    );
  }
}

/// 同步微状态点。
class _SyncDot extends StatelessWidget {
  const _SyncDot({required this.state});

  final DesktopTitleSyncState state;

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
    return Tooltip(
      message: _tooltip(),
      child: Semantics(
        label: _tooltip(),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: Container(
            width: 8,
            height: 8,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: _color(context),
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
  });

  final String tooltip;
  final String semantics;
  final Widget child;
  final VoidCallback? onTap;
  final bool danger;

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
    final contentColor =
        widget.danger && _hovered ? DesktopTokens.onAccent(context) : null;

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
            child: Container(
              width: kDesktopCaptionButtonWidth,
              height: kDesktopTitleBarHeight,
              color: background,
              child: Center(
                child: contentColor == null
                    ? widget.child
                    : IconTheme(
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
            child: Container(
              width: 38,
              height: kDesktopTitleBarHeight,
              color:
                  _hovered ? DesktopTokens.hover(context) : Colors.transparent,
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
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: _hovered ? widget.hoverColor : Colors.transparent,
              borderRadius: BorderRadius.circular(8),
              border: Border.all(
                color: DesktopTokens.hairline(context),
              ),
            ),
            child: widget.child,
          ),
        ),
      ),
    );
  }
}

/// 原生风格窗口小图标：最小化横线 / 最大化方框 / 还原双方框。
///
/// `SettingsGlyph` 当前没有窗口专用的 caption 图标（缺口见 WP-04 回报），
/// 这里按 1.5px 线框语言用自绘几何形状表达，不使用 Material `Icons.*`。
enum _CaptionKind { minimize, maximize, restore }

class _CaptionShape extends StatelessWidget {
  const _CaptionShape({required this.kind});

  final _CaptionKind kind;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 16,
      height: 16,
      child: CustomPaint(
        painter: _CaptionShapePainter(
          kind: kind,
          color: DesktopTokens.icon(context),
        ),
      ),
    );
  }
}

class _CaptionShapePainter extends CustomPainter {
  _CaptionShapePainter({required this.kind, required this.color});

  final _CaptionKind kind;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.2
      ..strokeCap = StrokeCap.round
      ..isAntiAlias = true;

    switch (kind) {
      case _CaptionKind.minimize:
        final y = size.height / 2;
        canvas.drawLine(
          Offset(size.width * 0.2, y),
          Offset(size.width * 0.8, y),
          paint,
        );
      case _CaptionKind.maximize:
        canvas.drawRect(
          Rect.fromLTWH(
            size.width * 0.22,
            size.height * 0.22,
            size.width * 0.56,
            size.height * 0.56,
          ),
          paint,
        );
      case _CaptionKind.restore:
        canvas.drawRect(
          Rect.fromLTWH(
            size.width * 0.18,
            size.height * 0.34,
            size.width * 0.48,
            size.height * 0.48,
          ),
          paint,
        );
        canvas.drawRect(
          Rect.fromLTWH(
            size.width * 0.34,
            size.height * 0.18,
            size.width * 0.48,
            size.height * 0.48,
          ),
          paint,
        );
    }
  }

  @override
  bool shouldRepaint(_CaptionShapePainter oldDelegate) =>
      oldDelegate.kind != kind || oldDelegate.color != color;
}
