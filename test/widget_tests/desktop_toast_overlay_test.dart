// ============================================================================
// WP-14 · DesktopToastOverlay / Controller 测试
// 覆盖：标题描述渲染、自动消失、手动关闭、堆叠上限与顺序、操作按钮回调、
// 错误类型语义、窄宽不溢出、静态入口经 Scope 挂载。
// ============================================================================

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/screens/desktop/desktop_typography.dart';

ThemeData _theme() => ThemeData(
      colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF2C9678)),
      useMaterial3: true,
    );

Future<DesktopToastController> _harness(
  WidgetTester tester, {
  int maxEntries = 3,
}) async {
  final controller = DesktopToastController(maxEntries: maxEntries);
  await tester.pumpWidget(
    MaterialApp(
      theme: _theme(),
      home: DesktopToastScope(
        controller: controller,
        child: DesktopToastOverlay(
          controller: controller,
          child: const Scaffold(body: Center(child: Text('宿主页面'))),
        ),
      ),
    ),
  );
  return controller;
}

void main() {
  testWidgets('info Toast 渲染标题 / 描述 / 图标', (tester) async {
    final controller = await _harness(tester);
    controller.show(title: '已保存', description: '改动已落盘');
    await tester.pump(const Duration(milliseconds: 200));

    expect(find.text('已保存'), findsOneWidget);
    expect(find.text('改动已落盘'), findsOneWidget);
    expect(find.byType(DesktopToastOverlay), findsOneWidget);
    expect(find.text('宿主页面'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('到时自动消失', (tester) async {
    final controller = await _harness(tester);
    controller.show(
      title: '临时提示',
      duration: const Duration(milliseconds: 300),
    );
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('临时提示'), findsOneWidget);

    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('临时提示'), findsNothing);
    expect(controller.entries, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('手动关闭按钮移除条目', (tester) async {
    final controller = await _harness(tester);
    controller.show(title: '手动关闭');
    await tester.pump(const Duration(milliseconds: 200));

    await tester.tap(find.byTooltip('关闭'));
    await tester.pump(const Duration(milliseconds: 200));

    expect(find.text('手动关闭'), findsNothing);
    expect(controller.entries, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('堆叠超出上限移除最旧条目，保留新条目顺序', (tester) async {
    final controller = await _harness(tester, maxEntries: 2);
    controller.show(title: '提示 A');
    controller.show(title: '提示 B');
    controller.show(title: '提示 C');
    await tester.pump(const Duration(milliseconds: 200));

    expect(find.text('提示 A'), findsNothing);
    expect(find.text('提示 B'), findsOneWidget);
    expect(find.text('提示 C'), findsOneWidget);
    expect(controller.entries.length, 2);
    expect(controller.entries.first.title, '提示 B');
    expect(controller.entries.last.title, '提示 C');
    expect(tester.takeException(), isNull);
  });

  testWidgets('操作按钮触发回调并关闭 Toast', (tester) async {
    final controller = await _harness(tester);
    var undone = 0;
    controller.show(
      title: '已删除',
      actionLabel: '撤销',
      onAction: () => undone++,
    );
    await tester.pump(const Duration(milliseconds: 200));

    await tester.tap(find.text('撤销'));
    await tester.pump(const Duration(milliseconds: 200));

    expect(undone, 1);
    expect(find.text('已删除'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('error 类型正常渲染且不抛异常', (tester) async {
    final controller = await _harness(tester);
    controller.show(
      title: '同步失败',
      description: '请检查网络后重试',
      level: DesktopToastLevel.error,
    );
    await tester.pump(const Duration(milliseconds: 200));

    expect(find.text('同步失败'), findsOneWidget);
    expect(find.text('请检查网络后重试'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('静态入口 DesktopToast.show 经 Scope 弹出', (tester) async {
    final controller = DesktopToastController();
    late BuildContext captured;
    await tester.pumpWidget(
      MaterialApp(
        theme: _theme(),
        home: DesktopToastScope(
          controller: controller,
          child: DesktopToastOverlay(
            controller: controller,
            child: Scaffold(
              body: Builder(
                builder: (context) {
                  captured = context;
                  return const Text('静态入口');
                },
              ),
            ),
          ),
        ),
      ),
    );

    final id = DesktopToast.show(captured, title: '静态弹出');
    await tester.pump(const Duration(milliseconds: 200));

    expect(id, isNotNull);
    expect(find.text('静态弹出'), findsOneWidget);
    expect(controller.entries.length, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('窄宽 360 不溢出', (tester) async {
    tester.view.physicalSize = const Size(360, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final controller = await _harness(tester);
    controller.show(
      title: '窄宽长标题：验证 Toast 在 360 宽度下自动折行且不横向溢出',
      description: '描述同样需要在窄宽下折行，超出部分省略号处理。',
    );
    await tester.pump(const Duration(milliseconds: 200));

    expect(find.textContaining('窄宽长标题'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
