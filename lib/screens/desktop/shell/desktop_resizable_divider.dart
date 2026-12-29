// ============================================================================
// WP-08 · 桌面三栏可拖拽分隔线（DesktopResizableDivider）
//
// 对外接口：
//   - 宽度常量：[kDesktopNavWidthMin/Max/Default]、[kDesktopListWidthMin/Max/Default]
//   - 夹取纯函数：[clampDividerWidth]
//   - 组件：[DesktopResizableDivider]
//
// 组件本身不持有业务状态：当前栏宽由父层（DesktopLayoutController）通过
// `currentWidth` 传入，拖拽 / 复位结果经 `onChanged` / `onReset` 回调上交；
// 颜色、字号一律取 DesktopTokens / SettingsPalette，不硬编码。
// ============================================================================

import 'package:flutter/material.dart';
import 'package:inkpaper/screens/desktop/desktop_style.dart';

/// 左导航栏可拖范围（对齐审美规范 4.1 与 DesktopLayoutController 常量）。
const double kDesktopNavWidthMin = 180;
const double kDesktopNavWidthMax = 320;
const double kDesktopNavWidthDefault = 224;

/// 中栏（笔记列表）可拖范围。
const double kDesktopListWidthMin = 240;
const double kDesktopListWidthMax = 460;
const double kDesktopListWidthDefault = 316;

/// 拖拽热区总宽（5px，视觉发丝线居中）。
const double kDesktopDividerHitWidth = 5;

/// 悬停时强调色微线宽度（默认发丝线 1px）。
const double kDesktopDividerHoverLineWidth = 2;

/// 默认发丝线宽度。
const double kDesktopDividerHairlineWidth = 1;

/// 把原始宽度夹取到 `[min, max]`；NaN 回落 `min`。纯函数，便于单测。
double clampDividerWidth(
  double raw, {
  required double min,
  required double max,
}) {
  if (raw.isNaN) {
    return min;
  }
  return raw.clamp(min, max);
}

/// 三栏之间的可拖拽竖线：
///
/// * 平时 1px 发丝线；鼠标进入 5px 热区后切换 `resizeColumn` 光标，
///   亮起 2px 强调色微线；
/// * 横向拖拽按 [growOnDragRight] 方向累计位移，内部完成夹取后回传新宽度；
/// * 双击恢复默认宽度（回调上交，由父层写回布局控制器）。
class DesktopResizableDivider extends StatefulWidget {
  const DesktopResizableDivider({
    required this.currentWidth,
    required this.minWidth,
    required this.maxWidth,
    required this.defaultWidth,
    required this.onChanged,
    this.onReset,
    this.onDragStart,
    this.onDragEnd,
    this.growOnDragRight = true,
    super.key,
  });

  /// 当前栏宽（来自布局控制器），作为拖拽起始宽度。
  final double currentWidth;

  /// 可拖宽度下限。
  final double minWidth;

  /// 可拖宽度上限。
  final double maxWidth;

  /// 双击复位目标宽度。
  final double defaultWidth;

  /// 夹取后的新宽度回调（父层写回布局控制器并持久化）。
  final ValueChanged<double> onChanged;

  /// 双击复位回调（父层把宽度重置为 [defaultWidth]）。
  final VoidCallback? onReset;

  /// 拖拽开始 / 结束回调（可选，用于光标态 / 埋点）。
  final VoidCallback? onDragStart;
  final VoidCallback? onDragEnd;

  /// 拖拽方向：true = 向右拖增大本栏宽度；false = 向右拖减小。
  final bool growOnDragRight;

  @override
  State<DesktopResizableDivider> createState() =>
      _DesktopResizableDividerState();
}

class _DesktopResizableDividerState extends State<DesktopResizableDivider> {
  bool _hovered = false;
  double _dragStartWidth = 0;

  /// 本次拖拽累计位移：`onPanUpdate` 给的是逐帧增量，必须累加后再叠加到起始
  /// 宽度上（父层重建前 currentWidth 尚未更新，直接加单帧 delta 会丢位移）。
  double _accumulatedDx = 0;

  void _handleDragStart(DragStartDetails details) {
    _dragStartWidth = widget.currentWidth;
    _accumulatedDx = 0;
    widget.onDragStart?.call();
  }

  void _handleDragUpdate(DragUpdateDetails details) {
    final direction = widget.growOnDragRight ? 1 : -1;
    _accumulatedDx += details.delta.dx;
    final raw = _dragStartWidth + _accumulatedDx * direction;
    final next = clampDividerWidth(
      raw,
      min: widget.minWidth,
      max: widget.maxWidth,
    );
    widget.onChanged(next);
  }

  void _handleDragEnd(DragEndDetails details) {
    widget.onDragEnd?.call();
  }

  void _handleDoubleTap() {
    widget.onReset?.call();
  }

  @override
  Widget build(BuildContext context) {
    final isGlass = DesktopTokens.isLiquidGlass(context);
    final lineColor = _hovered
        ? DesktopTokens.accent(context)
        : (isGlass ? Colors.transparent : DesktopTokens.hairline(context));

    return Semantics(
      label: '拖拽调整栏宽 · 双击复位',
      child: MouseRegion(
        cursor: SystemMouseCursors.resizeColumn,
        hitTestBehavior: HitTestBehavior.opaque,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onPanStart: _handleDragStart,
          onPanUpdate: _handleDragUpdate,
          onPanEnd: _handleDragEnd,
          onDoubleTap: _handleDoubleTap,
          child: SizedBox(
            width: kDesktopDividerHitWidth,
            height: double.infinity,
            child: Stack(
              alignment: Alignment.center,
              children: <Widget>[
                const ColoredBox(color: Colors.transparent),
                if (isGlass)
                  AnimatedContainer(
                    duration: const Duration(milliseconds: 120),
                    width: _hovered ? 3 : 2,
                    height: _hovered ? 56 : 0,
                    decoration: BoxDecoration(
                      color: lineColor.withValues(alpha: _hovered ? 0.85 : 0),
                      borderRadius: BorderRadius.circular(999),
                    ),
                  )
                else
                  Container(
                    width: _hovered
                        ? kDesktopDividerHoverLineWidth
                        : kDesktopDividerHairlineWidth,
                    color: lineColor,
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
