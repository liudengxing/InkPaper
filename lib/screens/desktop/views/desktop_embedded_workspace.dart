// ============================================================================
// WP-10 · 桌面内嵌工作区外壳
//
// 在保留左侧导航栏的前提下，内嵌展示随机漫步 / AI 洞察 / 问笔记 / 认知地图等
// 工作区页面。纯外壳组件：页头（标题 + 可选副标题 + 右侧操作区）+ 1px 发丝线，
// 内容区按阅读单栏限宽（默认 740px，可配置）居中，不生成移动端 AppBar / 返回
// 箭头。现有页面由主控装配时包进 [child] 即可，外壳不强制接入任何具体页面。
// ============================================================================

import 'package:flutter/material.dart';
import 'package:inkpaper/screens/desktop/desktop_style.dart';

/// 桌面内嵌工作区容器。
class DesktopEmbeddedWorkspace extends StatelessWidget {
  const DesktopEmbeddedWorkspace({
    required this.title,
    required this.child,
    super.key,
    this.subtitle,
    this.actions = const <Widget>[],
    this.maxContentWidth = 740,
    this.centered = true,
    this.scrollable = true,
    this.padding = const EdgeInsets.fromLTRB(12, 12, 12, 20),
  });

  /// 是否把正文套进 [SingleChildScrollView]。
  ///
  /// 内嵌自带 `Scaffold` / `Expanded` / `ListView` 的页面（随机漫步 / AI 洞察 /
  /// 问笔记）时传 `false`：改用 `Expanded` + 居中限宽容器，由子页面自行滚动，
  /// 避免 unbounded height 崩溃。
  final bool scrollable;

  /// 页头标题（桌面页头口径）。
  final String title;

  /// 可选副标题（置于标题下方，次要墨色）。
  final String? subtitle;

  /// 页头右侧操作区（图标按钮 / 筛选项等，由主控组装）。
  final List<Widget> actions;

  /// 内容主体。
  final Widget child;

  /// 内容单栏最大宽度：阅读类 740，宽内容页面由主控调大。
  final double maxContentWidth;

  /// 是否水平居中；false 时内容靠左对齐。
  final bool centered;

  /// 内容区内边距。
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final fullWidth = maxContentWidth.isInfinite;
    Widget buildBody() => fullWidth
        ? child
        : Align(
            alignment: centered ? Alignment.topCenter : Alignment.topLeft,
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: maxContentWidth),
              child: child,
            ),
          );

    final isGlass = DesktopTokens.isLiquidGlass(context);
    return ColoredBox(
      color: isGlass ? Colors.transparent : DesktopTokens.paperSurface(context),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Padding(
            padding: isGlass
                ? const EdgeInsets.fromLTRB(18, 12, 16, 10)
                : const EdgeInsets.fromLTRB(12, 10, 12, 8),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(title, style: DesktopText.title(context)),
                      if (subtitle != null && subtitle!.isNotEmpty) ...[
                        const SizedBox(height: 3),
                        Text(subtitle!, style: DesktopText.meta(context)),
                      ],
                    ],
                  ),
                ),
                if (actions.isNotEmpty)
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: actions,
                  ),
              ],
            ),
          ),
          DesktopTokens.hairlineDivider(context),
          Expanded(
            child: scrollable
                ? SingleChildScrollView(
                    padding: padding,
                    child: buildBody(),
                  )
                : Padding(
                    padding: padding,
                    child: buildBody(),
                  ),
          ),
        ],
      ),
    );
  }
}
