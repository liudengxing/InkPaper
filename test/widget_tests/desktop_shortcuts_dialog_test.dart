// ============================================================================
// WP-14 · DesktopShortcutsDialog 组件测试
// 覆盖：默认分组 / 键帽渲染、Esc 关闭、遮罩关闭、关闭按钮、关键词过滤、
// 窄宽不溢出、自定义分组注入。
// ============================================================================

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/screens/desktop/shell/desktop_shortcuts_dialog.dart';

ThemeData _theme() => ThemeData(
      colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF2C9678)),
      useMaterial3: true,
    );

Future<void> _openDialog(
  WidgetTester tester, {
  List<DesktopShortcutGroup>? groups,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: _theme(),
      home: Scaffold(
        body: Builder(
          builder: (context) => Center(
            child: ElevatedButton(
              onPressed: () =>
                  showDesktopShortcutsDialog(context, groups: groups),
              child: const Text('打开速查表'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('打开速查表'));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('默认分组渲染全部真实桌面快捷键与键帽', (tester) async {
    await _openDialog(tester);

    expect(find.text('快捷键速查表'), findsWidgets);
    expect(find.text('切换实时渲染 / 纯源码'), findsOneWidget);
    expect(find.text('上移 / 下移当前块'), findsOneWidget);
    expect(find.text('放大 / 缩小 / 重置字号'), findsOneWidget);
    expect(find.text('全局'), findsOneWidget);
    expect(find.text('编辑区'), findsOneWidget);
    expect(find.text('列表与导航'), findsOneWidget);
    expect(find.text('命令面板与浮层'), findsOneWidget);
    expect(find.text('系统'), findsOneWidget);

    // 键帽按 token 拆成独立徽章：Ctrl / N、Ctrl / Shift / Z、Ctrl / J、Ctrl / /。
    expect(find.text('Ctrl'), findsWidgets);
    expect(find.text('N'), findsNWidgets(2));
    expect(find.text('Shift'), findsNWidgets(4));
    expect(find.text('Z'), findsOneWidget);
    expect(find.text('J'), findsOneWidget);
    expect(find.text('/'), findsNWidgets(2));
    expect(find.text('Esc'), findsNWidgets(3));
    expect(tester.takeException(), isNull);
  });

  testWidgets('Esc 关闭弹窗', (tester) async {
    await _openDialog(tester);
    expect(find.byType(DesktopShortcutsDialog), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();

    expect(find.byType(DesktopShortcutsDialog), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('点击遮罩关闭弹窗', (tester) async {
    await _openDialog(tester);
    expect(find.byType(DesktopShortcutsDialog), findsOneWidget);

    await tester.tapAt(const Offset(12, 12));
    await tester.pumpAndSettle();

    expect(find.byType(DesktopShortcutsDialog), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('关闭按钮点击关闭弹窗', (tester) async {
    await _openDialog(tester);
    expect(find.byType(DesktopShortcutsDialog), findsOneWidget);

    await tester.tap(find.byTooltip('关闭'));
    await tester.pumpAndSettle();

    expect(find.byType(DesktopShortcutsDialog), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('关键词过滤仅保留匹配条目', (tester) async {
    await _openDialog(tester);

    await tester.enterText(find.byType(TextField), '禅');
    await tester.pumpAndSettle();

    expect(find.text('切换禅模式'), findsOneWidget);
    expect(find.text('新建笔记'), findsNothing);
    expect(find.text('没有匹配的快捷键'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('无匹配时展示空态', (tester) async {
    await _openDialog(tester);

    await tester.enterText(find.byType(TextField), '不存在的关键词');
    await tester.pumpAndSettle();

    expect(find.text('没有匹配的快捷键'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('窄宽 360 不溢出', (tester) async {
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    await _openDialog(tester);
    expect(tester.takeException(), isNull);
  });

  testWidgets('支持注入自定义分组', (tester) async {
    const customGroups = <DesktopShortcutGroup>[
      DesktopShortcutGroup(
        title: '自定义',
        items: <DesktopShortcutItem>[
          DesktopShortcutItem(label: '演示动作', shortcut: 'Ctrl D'),
        ],
      ),
    ];
    await _openDialog(tester, groups: customGroups);

    expect(find.text('自定义'), findsOneWidget);
    expect(find.text('演示动作'), findsOneWidget);
    expect(find.text('Ctrl'), findsOneWidget);
    expect(find.text('D'), findsOneWidget);
    expect(find.text('全局'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('在二级路由中打开并关闭快捷键弹窗时不会二次 pop 底层路由', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: _theme(),
        home: Scaffold(
          body: Builder(
            builder: (context) => ElevatedButton(
              onPressed: () => Navigator.of(context).push<void>(
                MaterialPageRoute<void>(
                  builder: (secondContext) => Scaffold(
                    body: ElevatedButton(
                      onPressed: () =>
                          showDesktopShortcutsDialog(secondContext),
                      child: const Text('二级页打开速查表'),
                    ),
                  ),
                ),
              ),
              child: const Text('进入二级页'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('进入二级页'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('二级页打开速查表'));
    await tester.pumpAndSettle();
    expect(find.byType(DesktopShortcutsDialog), findsOneWidget);

    await tester.tap(find.byTooltip('关闭'));
    await tester.pumpAndSettle();

    expect(find.byType(DesktopShortcutsDialog), findsNothing);
    expect(find.text('二级页打开速查表'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
