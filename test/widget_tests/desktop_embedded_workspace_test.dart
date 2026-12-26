// ============================================================================
// WP-10 · 桌面内嵌工作区外壳 Widget 测试
// 覆盖：标题 / 副标题 / 右侧操作区 / 内容主体渲染、单栏限宽约束、窄宽无溢出。
// ============================================================================

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/screens/desktop/desktop_style.dart';
import 'package:inkpaper/screens/desktop/views/desktop_embedded_workspace.dart';

Future<void> _pump(
  WidgetTester tester, {
  double width = 600,
  double maxContentWidth = 740,
  List<Widget> actions = const <Widget>[],
}) async {
  tester.view.physicalSize = Size(width, 600);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);

  await tester.pumpWidget(
    MaterialApp(
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF2C9678)),
        useMaterial3: true,
      ),
      home: Scaffold(
        body: DesktopEmbeddedWorkspace(
          title: '随机漫步',
          subtitle: '从全库随机挑一篇值得回看的笔记',
          actions: actions,
          maxContentWidth: maxContentWidth,
          child: const Text('工作区内容主体'),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('渲染标题、副标题、操作区与内容主体', (tester) async {
    await _pump(
      tester,
      actions: const <Widget>[Text('刷新'), SizedBox(width: 8), Text('收藏')],
    );

    expect(find.text('随机漫步'), findsOneWidget);
    expect(find.text('从全库随机挑一篇值得回看的笔记'), findsOneWidget);
    expect(find.text('刷新'), findsOneWidget);
    expect(find.text('收藏'), findsOneWidget);
    expect(find.text('工作区内容主体'), findsOneWidget);
  });

  testWidgets('无操作区与空副标题时正常渲染', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(
          colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF2C9678)),
          useMaterial3: true,
        ),
        home: const Scaffold(
          body: DesktopEmbeddedWorkspace(
            title: '认知地图',
            child: Text('地图内容'),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('认知地图'), findsOneWidget);
    expect(find.text('地图内容'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('内容区套用可配置单栏限宽', (tester) async {
    await _pump(tester, maxContentWidth: 1040);

    final constrained = tester.widget<ConstrainedBox>(
      find.byWidgetPredicate(
        (widget) =>
            widget is ConstrainedBox && widget.constraints.maxWidth == 1040,
      ),
    );
    expect(constrained.constraints.maxWidth, 1040);
  });

  testWidgets('600 与 360 窄宽下无溢出且无异常', (tester) async {
    for (final width in <double>[600, 360]) {
      await _pump(tester, width: width);
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('根容器使用 DesktopTokens.paperSurface 底色且无限宽时铺满可用宽度', (tester) async {
    tester.view.physicalSize = const Size(1200, 700);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(
          colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF2C9678)),
          useMaterial3: true,
        ),
        home: const Scaffold(
          body: SizedBox(
            width: 1200,
            height: 700,
            child: DesktopEmbeddedWorkspace(
              title: 'AI 洞察',
              maxContentWidth: double.infinity,
              scrollable: false,
              padding: EdgeInsets.zero,
              child: ColoredBox(
                key: ValueKey('full-width-child'),
                color: Colors.transparent,
                child: SizedBox.expand(),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final workspaceContext =
        tester.element(find.byType(DesktopEmbeddedWorkspace));
    final rootBox = tester.widget<ColoredBox>(
      find
          .descendant(
            of: find.byType(DesktopEmbeddedWorkspace),
            matching: find.byType(ColoredBox),
          )
          .first,
    );
    expect(rootBox.color, DesktopTokens.paperSurface(workspaceContext));

    final childWidth =
        tester.getSize(find.byKey(const ValueKey('full-width-child'))).width;
    expect(childWidth, 1200);
    expect(tester.takeException(), isNull);
  });
}
