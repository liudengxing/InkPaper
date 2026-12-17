import 'package:flutter/material.dart';
import 'package:inkpaper/screens/app_lock/lock_screen.dart';
import 'package:inkpaper/state/app_lock_controller.dart';

/// 盖在整个路由之上的锁屏门禁。
///
/// 放在 MaterialApp.builder 里，而不是每条路由自己判断：这样冷启动进任何页面
/// （包括深链直接打开某条笔记）都会先被挡下，也不会有「先进去再弹锁」的一帧
/// 内容泄露。锁定时下层路由仍然保留状态，只是被 IgnorePointer /
/// ExcludeSemantics 隔离，解锁后回到原处。
class AppLockGate extends StatefulWidget {
  const AppLockGate({
    required this.controller,
    required this.child,
    super.key,
  });

  final AppLockController controller;
  final Widget child;

  @override
  State<AppLockGate> createState() => _AppLockGateState();
}

class _AppLockGateState extends State<AppLockGate> {
  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_onLockChanged);
  }

  @override
  void didUpdateWidget(covariant AppLockGate oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_onLockChanged);
      widget.controller.addListener(_onLockChanged);
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onLockChanged);
    super.dispose();
  }

  void _onLockChanged() {
    if (!mounted) {
      return;
    }
    if (widget.controller.locked) {
      // 锁屏一出现就把焦点从下面的输入框/编辑器上摘掉。
      FocusManager.instance.primaryFocus?.unfocus();
    }
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final locked = widget.controller.locked;
    return Stack(
      fit: StackFit.expand,
      children: [
        // 锁屏盖住时，下层路由既不该被看见，也不该继续跑动画/重绘：
        // Visibility 保留 State 和布局（解锁后原地回来，不丢滚动位置），
        // 但跳过整棵子树的绘制；TickerMode 把下层的动画控制器一起静音，
        // 锁屏期间不再空转。
        Visibility(
          visible: !locked,
          maintainState: true,
          maintainAnimation: true,
          maintainSize: true,
          child: TickerMode(
            enabled: !locked,
            child: ExcludeSemantics(
              excluding: locked,
              child: IgnorePointer(
                ignoring: locked,
                child: widget.child,
              ),
            ),
          ),
        ),
        if (locked) AppLockScreen(controller: widget.controller),
      ],
    );
  }
}
