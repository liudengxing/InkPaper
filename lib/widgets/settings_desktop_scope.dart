import 'package:flutter/widgets.dart';

/// 标记「当前 Widget 位于桌面端设置页（左目录 + 右内容）的右侧内容栈内」。
///
/// 纸本设置页共用 `SettingsScaffold`、`SettingsSection` 等组件：在移动端它们
/// 各自撑起一整页 Scaffold + AppBar；在桌面端被嵌进右侧内容区时，由本 scope
/// 提供两件事：
/// 1. `SettingsScaffold` 检测到 scope 后改用桌面页头（左对齐大标题、
///    只有内层栈能返回时才出现返回箭头），不再生成 AppBar；
/// 2. 设置页里的跳转/关闭通过 [openLocation] / [closeCurrent] 走右侧内容栈，
///    左目录保持常驻，不再整页跳到旧的移动端路由。
class SettingsDesktopScope extends InheritedWidget {
  const SettingsDesktopScope({
    required this.openLocation,
    required this.closeCurrent,
    required super.child,
    this.transparentBackground = false,
    super.key,
  });

  /// 在右侧内容栈里压入一个新页面（location 与既有设置路由路径一致）。
  final Future<void> Function(String location) openLocation;

  /// 关闭当前设置子页；已经是根页时由外壳退出设置工作区。
  final VoidCallback closeCurrent;

  /// 是否由外层桌面液态玻璃岛承载背景，内层 `SettingsScaffold` 保持透明。
  final bool transparentBackground;

  static SettingsDesktopScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<SettingsDesktopScope>();

  @override
  bool updateShouldNotify(SettingsDesktopScope oldWidget) =>
      openLocation != oldWidget.openLocation ||
      closeCurrent != oldWidget.closeCurrent ||
      transparentBackground != oldWidget.transparentBackground;
}
