// ============================================================================
// WP-10 · 编辑区多标签栏 Widget 测试
// 覆盖：渲染与脏标记、点击切换、关闭按钮、鼠标中键关闭、右键菜单、更多菜单
// 关闭其他 / 关闭全部、空标签收缩、窄宽多标签无溢出。
// ============================================================================

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/screens/desktop/desktop_style.dart';
import 'package:inkpaper/screens/desktop/editor/desktop_editor_tabs.dart';
import 'package:inkpaper/widgets/settings_icons.dart';

class _Recorder {
  final List<String> selected = <String>[];
  final List<String> closed = <String>[];
  final List<String> closedOthers = <String>[];
  int closeAllCalls = 0;
}

const _tabs = <DesktopEditorTab>[
  DesktopEditorTab(id: 'a', title: '笔记 A'),
  DesktopEditorTab(id: 'b', title: '笔记 B', isDirty: true),
  DesktopEditorTab(id: 'c', title: '笔记 C'),
];

Future<_Recorder> _pump(
  WidgetTester tester, {
  List<DesktopEditorTab> tabs = _tabs,
  String? activeId = 'b',
  double width = 600,
}) async {
  tester.view.physicalSize = Size(width, 200);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);

  final recorder = _Recorder();
  await tester.pumpWidget(
    MaterialApp(
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF2C9678)),
        useMaterial3: true,
      ),
      home: Scaffold(
        body: DesktopEditorTabs(
          tabs: tabs,
          activeId: activeId,
          onSelect: recorder.selected.add,
          onClose: recorder.closed.add,
          onCloseOthers: recorder.closedOthers.add,
          onCloseAll: () => recorder.closeAllCalls++,
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return recorder;
}

Future<void> _dispatchMouse(
  WidgetTester tester,
  String tabTitle,
  int buttons,
) async {
  final center = tester.getCenter(find.text(tabTitle));
  await tester.sendEventToBinding(
    PointerDownEvent(
      position: center,
      buttons: buttons,
      kind: PointerDeviceKind.mouse,
    ),
  );
  await tester.pump();
  await tester.sendEventToBinding(
    PointerUpEvent(
      position: center,
      buttons: buttons,
      kind: PointerDeviceKind.mouse,
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('渲染三个标签，脏标记语义可见', (tester) async {
    await _pump(tester);

    expect(find.text('笔记 A'), findsOneWidget);
    expect(find.text('笔记 B'), findsOneWidget);
    expect(find.text('笔记 C'), findsOneWidget);
    final dirtyDot = find.byWidgetPredicate(
      (widget) =>
          widget is Container &&
          widget.constraints?.maxWidth == 7 &&
          widget.constraints?.maxHeight == 7,
    );
    expect(dirtyDot, findsOneWidget);
  });

  testWidgets('点击标签触发 onSelect', (tester) async {
    final recorder = await _pump(tester);

    await tester.tap(find.text('笔记 C'));
    await tester.pumpAndSettle();
    expect(recorder.selected, <String>['c']);
  });

  testWidgets('关闭按钮触发 onClose', (tester) async {
    final recorder = await _pump(tester);

    await tester.tap(find.byTooltip('关闭标签').first);
    await tester.pumpAndSettle();
    expect(recorder.closed, <String>['a']);
  });

  testWidgets('鼠标中键点击标签关闭对应标签', (tester) async {
    final recorder = await _pump(tester);

    await _dispatchMouse(tester, '笔记 A', kMiddleMouseButton);
    expect(recorder.closed, <String>['a']);
    expect(recorder.selected, isEmpty);
  });

  testWidgets('右键标签弹出菜单，关闭其他回调保留当前 id', (tester) async {
    final recorder = await _pump(tester);

    await _dispatchMouse(tester, '笔记 B', kSecondaryButton);
    expect(find.text('关闭其他'), findsOneWidget);

    await tester.tap(find.text('关闭其他'));
    await tester.pumpAndSettle();
    expect(recorder.closedOthers, <String>['b']);
  });

  testWidgets('右键非激活标签并选择关闭其他，保留被点击的标签', (tester) async {
    final recorder = await _pump(tester);

    await _dispatchMouse(tester, '笔记 A', kSecondaryButton);
    expect(find.text('关闭其他'), findsOneWidget);

    await tester.tap(find.text('关闭其他'));
    await tester.pumpAndSettle();
    expect(recorder.closedOthers, <String>['a']);
  });

  testWidgets('更多菜单：关闭其他 / 关闭全部', (tester) async {
    final recorder = await _pump(tester);

    await tester.tap(find.byTooltip('标签页操作'));
    await tester.pumpAndSettle();
    expect(find.text('关闭其他'), findsOneWidget);
    expect(find.text('关闭全部'), findsOneWidget);

    await tester.tap(find.text('关闭其他'));
    await tester.pumpAndSettle();
    expect(recorder.closedOthers, <String>['b']);

    await tester.tap(find.byTooltip('标签页操作'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('关闭全部'));
    await tester.pumpAndSettle();
    expect(recorder.closeAllCalls, 1);
  });

  testWidgets('标签栏高 34px，激活态为 paperSurface + 2px accent 底线，更多按钮用 chevronDown',
      (tester) async {
    await _pump(tester);

    expect(tester.getSize(find.byType(DesktopEditorTabs)).height, 34);
    final activeTile = tester.widget<Container>(
      find
          .ancestor(
            of: find.text('笔记 B'),
            matching: find.byType(Container),
          )
          .first,
    );
    final context = tester.element(find.byType(DesktopEditorTabs));
    final deco = activeTile.decoration! as BoxDecoration;
    expect(deco.color, DesktopTokens.paperSurface(context));
    expect(
      (deco.border! as Border).bottom.color,
      DesktopTokens.accent(context),
    );
    expect((deco.border! as Border).bottom.width, 2);

    final overflowIcon = tester.widget<SettingsIcon>(
      find.descendant(
        of: find.byTooltip('标签页操作'),
        matching: find.byType(SettingsIcon),
      ),
    );
    expect(overflowIcon.glyph, SettingsGlyph.chevronDown);
  });

  testWidgets('空标签列表收缩为不占位', (tester) async {
    await _pump(tester, tabs: const [], activeId: null);
    expect(find.text('笔记 A'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('360 窄宽下多标签横向滚动无溢出', (tester) async {
    final many = List<DesktopEditorTab>.generate(
      8,
      (i) => DesktopEditorTab(id: 't$i', title: '标签页 $i'),
    );
    await _pump(tester, tabs: many, width: 360);
    expect(tester.takeException(), isNull);
  });
}
