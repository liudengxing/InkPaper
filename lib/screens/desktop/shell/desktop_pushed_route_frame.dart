import 'dart:async';

import 'package:flutter/material.dart';
import 'package:inkpaper/platform/desktop_backdrop_service.dart';
import 'package:inkpaper/platform/desktop_window_service.dart';
import 'package:inkpaper/screens/desktop/desktop_liquid_glass.dart';
import 'package:inkpaper/screens/desktop/desktop_style.dart';
import 'package:inkpaper/screens/desktop/shell/desktop_title_bar.dart';

/// 桌面端从编辑区或工作区 push 出的二级页面外框：在页面内容上方常驻自绘
/// [DesktopTitleBar]，避免整屏路由盖掉窗口拖动区与最小化 / 最大化 / 关闭三键；
/// 液态玻璃皮肤下与主壳保持同源底层银雾/DWM 透视画布与圆角玻璃岛材质。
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
    final isGlass = DesktopTokens.isLiquidGlass(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;

    final frameColumn = Column(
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
        Expanded(
          child: isGlass
              ? BackdropGroup(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(10, 4, 10, 10),
                    child: LiquidGlassSurface(
                      tintColor: DesktopTokens.paperSurface(context),
                      useBackdropGroup: true,
                      child: child,
                    ),
                  ),
                )
              : child,
        ),
      ],
    );

    if (!isGlass) {
      return Scaffold(body: frameColumn);
    }

    return ValueListenableBuilder<bool>(
      valueListenable: DesktopBackdropService.instance.systemBackdropActive,
      builder: (context, systemBackdropActive, _) {
        final useTransparentBg = systemBackdropActive;
        return Scaffold(
          backgroundColor: useTransparentBg
              ? Colors.transparent
              : (isDark
                  ? DesktopDarkLiquidGlassTokens.backdropBase
                  : DesktopLiquidGlassTokens.backdropBase),
          body: Stack(
            fit: StackFit.expand,
            children: <Widget>[
              DesktopLiquidGlassBackdrop(
                systemBackdropActive: useTransparentBg,
              ),
              frameColumn,
            ],
          ),
        );
      },
    );
  }
}
