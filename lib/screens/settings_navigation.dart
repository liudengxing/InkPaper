import 'package:flutter/widgets.dart';
import 'package:go_router/go_router.dart';
import 'package:inkpaper/widgets/settings_desktop_scope.dart';

/// 设置页内跳转：桌面端设置工作区里走右侧内容栈（左侧目录保持不动），
/// 其他平台（或独立打开的旧路由）继续用 go_router 整页推入。
Future<void> pushSettingsDestination(
  BuildContext context,
  String location,
) async {
  final scope = SettingsDesktopScope.maybeOf(context);
  if (scope != null) {
    await scope.openLocation(location);
    return;
  }
  if (context.mounted) {
    await context.push(location);
  }
}

/// 设置页内的关闭/返回动作：桌面端收进右侧内容栈（根页则退出设置工作区），
/// 其他平台保留原来的路由返回行为。
void closeSettingsDestination(BuildContext context) {
  final scope = SettingsDesktopScope.maybeOf(context);
  if (scope != null) {
    scope.closeCurrent();
    return;
  }
  final router = GoRouter.maybeOf(context);
  if (router != null && router.canPop()) {
    context.pop();
  } else {
    Navigator.of(context).maybePop();
  }
}

/// 桌面设置工作区里保存成功后应留在当前页；移动端页面保持原来的「保存后返回」。
bool isEmbeddedInDesktopSettings(BuildContext context) =>
    SettingsDesktopScope.maybeOf(context) != null;
