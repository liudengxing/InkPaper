import 'dart:async';

import 'package:flutter/material.dart';
import 'package:inkpaper/platform/desktop_window_service.dart';
import 'package:inkpaper/screens/desktop/shell/desktop_title_bar.dart';

/// 桌面端从编辑区 push 出的二级页面外框：在页面内容上方常驻自绘
/// [DesktopTitleBar]，避免整屏路由盖掉窗口拖动区与最小化 / 最大化 / 关闭三键。
class DesktopPushedRouteFrame extends StatelessWidget {
  const DesktopPushedRouteFrame({
    required this.child,
    this.title = 'InkPaper',
    super.key,
  });

  final Widget child;
  final String title;

  @override
  Widget build(BuildContext context) {
    final window = DesktopWindowService.instance;
    return Scaffold(
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ValueListenableBuilder<bool>(
            valueListenable: window.isMaximizedNotifier,
            builder: (context, isMaximized, _) => DesktopTitleBar(
              brandLabel: title,
              isMaximized: isMaximized,
              onBack: () => Navigator.of(context).maybePop(),
              onMinimize: () => unawaited(window.minimizeWindow()),
              onMaximizeToggle: () => unawaited(window.toggleMaximizeWindow()),
              onClose: () => unawaited(window.requestClose()),
              onBeginDrag: () => unawaited(window.startDraggingWindow()),
              onDoubleTapTitle: () => unawaited(window.toggleMaximizeWindow()),
            ),
          ),
          Expanded(child: child),
        ],
      ),
    );
  }
}
