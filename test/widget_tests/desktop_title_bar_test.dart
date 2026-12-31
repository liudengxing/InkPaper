// ============================================================================
// WP-04 · DesktopTitleBar Widget 测试
// 覆盖：38px 高度与发丝线 / 品牌标识 / 命令框渲染与点击 / 三个窗口按钮回调 /
// 折叠回调 / 拖动与双击回调 / 同步状态语义 / Tooltip 与 Semantics。
// 全程纯 Widget 测试，不依赖 window_manager 等平台通道。
// ============================================================================

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/screens/desktop/desktop_style.dart';
import 'package:inkpaper/screens/desktop/shell/desktop_title_bar.dart';

/// 回调记录器。
class _Rec {
  int toggleNav = 0;
  int palette = 0;
  int minimize = 0;
  int maxToggle = 0;
  int close = 0;
  int beginDrag = 0;
  int doubleTap = 0;
}

Future<_Rec> _pump(
  WidgetTester tester, {
  DesktopTitleSyncState state = DesktopTitleSyncState.idle,
  bool isMaximized = false,
  bool navCollapsed = false,
  bool zenMode = false,
  DesktopAppearance appearance = DesktopAppearance.cleanWhite,
  ValueChanged<DesktopAppearance>? onSelectAppearance,
}) async {
  final rec = _Rec();
  await tester.pumpWidget(
    MaterialApp(
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF2C9678)),
        useMaterial3: true,
      ),
      home: Scaffold(
        body: DesktopTitleBar(
          navCollapsed: navCollapsed,
          zenMode: zenMode,
          appearance: appearance,
          onSelectAppearance: onSelectAppearance,
          syncState: state,
          isMaximized: isMaximized,
          onToggleNav: () => rec.toggleNav++,
          onOpenCommandPalette: () => rec.palette++,
          onMinimize: () => rec.minimize++,
          onMaximizeToggle: () => rec.maxToggle++,
          onClose: () => rec.close++,
          onBeginDrag: () => rec.beginDrag++,
          onDoubleTapTitle: () => rec.doubleTap++,
        ),
      ),
    ),
  );
  await tester.pump();
  return rec;
}

/// 按 Tooltip 文案定位（Tooltip 的 message 不是子树文本，不能用 widgetWithText）。
Finder _tooltip(String message) => find.byWidgetPredicate(
      (widget) => widget is Tooltip && widget.message == message,
    );

/// 按 Semantics label 定位 Semantics 节点。
Finder _semantics(String label) => find.byWidgetPredicate(
      (widget) => widget is Semantics && widget.properties.label == label,
    );

void main() {
  group('结构与渲染', () {
    testWidgets('标题栏高 42px，包含品牌标识与命令框', (tester) async {
      await _pump(tester);

      final size = tester.getSize(find.byType(DesktopTitleBar));
      expect(size.height, kDesktopTitleBarHeight);
      expect(find.text('InkPaper'), findsOneWidget);
      expect(find.text('搜索或输入命令…'), findsOneWidget);
      expect(find.text('Ctrl K'), findsOneWidget);
    });

    testWidgets('品牌区域渲染 InkPaper logo 图片', (tester) async {
      await _pump(tester);

      final logoImage = find.byWidgetPredicate((widget) {
        if (widget is! Image) {
          return false;
        }
        final provider = widget.image;
        return provider is AssetImage &&
            provider.assetName == 'assets/images/logo.webp';
      });
      expect(logoImage, findsOneWidget);
    });

    testWidgets('命令框宽在 160~380 之间、高 28 且相对整条标题栏居中', (tester) async {
      await _pump(tester);

      final box = find.byWidgetPredicate(
        (widget) =>
            widget is SizedBox && widget.height == kDesktopCommandBoxHeight,
      );
      expect(box, findsOneWidget);
      final size = tester.getSize(box);
      expect(
        size.width,
        inInclusiveRange(
          kDesktopCommandBoxMinWidth,
          kDesktopCommandBoxMaxWidth,
        ),
      );
      expect(size.width, kDesktopCommandBoxMaxWidth);
      expect(
        tester.getCenter(box).dx,
        moreOrLessEquals(
          tester.getCenter(find.byType(DesktopTitleBar)).dx,
          epsilon: 0.5,
        ),
      );
    });

    testWidgets('三个窗口按钮均带 Tooltip 与 Semantics', (tester) async {
      await _pump(tester);

      expect(_tooltip('最小化'), findsOneWidget);
      expect(_tooltip('最大化'), findsOneWidget);
      expect(_tooltip('关闭'), findsOneWidget);
      expect(_semantics('最小化窗口'), findsOneWidget);
      expect(_semantics('最大化窗口'), findsOneWidget);
      expect(_semantics('关闭窗口'), findsOneWidget);
    });
  });

  group('按钮回调', () {
    testWidgets('点命令框触发 onOpenCommandPalette', (tester) async {
      final rec = await _pump(tester);

      await tester.tap(_tooltip('打开命令面板 (Ctrl+K)'));
      await tester.pump();

      expect(rec.palette, 1);
    });

    testWidgets('点折叠按钮触发 onToggleNav', (tester) async {
      final rec = await _pump(tester);

      await tester.tap(_tooltip('折叠侧边栏'));
      await tester.pump();

      expect(rec.toggleNav, 1);
    });

    testWidgets('最小化 / 最大化 / 关闭按钮分别触发对应回调', (tester) async {
      final rec = await _pump(tester);

      await tester.tap(_tooltip('最小化'));
      await tester.pump();
      expect(rec.minimize, 1);

      await tester.tap(_tooltip('最大化'));
      await tester.pump();
      expect(rec.maxToggle, 1);

      await tester.tap(_tooltip('关闭'));
      await tester.pump();
      expect(rec.close, 1);
    });

    testWidgets('最大化态下按钮 tooltip 切换为还原', (tester) async {
      await _pump(tester, isMaximized: true);

      expect(_tooltip('还原'), findsOneWidget);
      expect(_tooltip('最大化'), findsNothing);
    });
  });

  group('拖动与双击', () {
    testWidgets('标题栏拖动触发 onBeginDrag', (tester) async {
      final rec = await _pump(tester);

      // 在空白纸本区域发起拖动（控件按钮区域由各自内层识别器处理）。
      final gesture = await tester.startGesture(
        tester.getTopLeft(find.byType(DesktopTitleBar)) + const Offset(620, 19),
      );
      await gesture.moveBy(const Offset(30, 0));
      await gesture.up();
      await tester.pump(const Duration(milliseconds: 50));

      expect(rec.beginDrag, greaterThan(0));
    });

    testWidgets('标题栏双击触发 onDoubleTapTitle', (tester) async {
      final rec = await _pump(tester);

      final point = tester.getTopLeft(find.byType(DesktopTitleBar)) +
          const Offset(620, 19);
      await tester.tapAt(point);
      await tester.pump(const Duration(milliseconds: 80));
      await tester.tapAt(point);
      await tester.pump(const Duration(milliseconds: 80));

      expect(rec.doubleTap, 1);
    });
  });

  group('同步状态', () {
    testWidgets('idle 完全隐藏状态点，syncing / error 渲染 Tooltip 与 Semantics',
        (tester) async {
      await _pump(tester);
      expect(_tooltip('已同步'), findsNothing);
      expect(_semantics('已同步'), findsNothing);
      expect(
        find.descendant(
          of: find.byType(DesktopTitleBar),
          matching: find.byWidgetPredicate((widget) {
            if (widget is! Container) {
              return false;
            }
            final decoration = widget.decoration as BoxDecoration?;
            return decoration?.shape == BoxShape.circle;
          }),
        ),
        findsNothing,
      );

      await _pump(tester, state: DesktopTitleSyncState.syncing);
      expect(_tooltip('正在同步…'), findsOneWidget);
      expect(_semantics('正在同步…'), findsOneWidget);

      await _pump(tester, state: DesktopTitleSyncState.error);
      expect(_tooltip('同步出错，点击重试'), findsOneWidget);
      expect(_semantics('同步出错，点击重试'), findsOneWidget);
    });

    testWidgets('错误态状态点使用 danger 色', (tester) async {
      await _pump(tester, state: DesktopTitleSyncState.error);

      final dot = find.descendant(
        of: find.byType(DesktopTitleBar),
        matching: find.byWidgetPredicate((widget) {
          if (widget is! Container) {
            return false;
          }
          final decoration = widget.decoration as BoxDecoration?;
          return decoration?.shape == BoxShape.circle;
        }),
      );
      expect(dot, findsOneWidget);
      final box = tester.widget<Container>(dot);
      final decoration = box.decoration as BoxDecoration?;
      expect(
        decoration?.color,
        DesktopTokens.danger(
          tester.element(find.byType(DesktopTitleBar)),
        ),
      );
    });
  });

  group('三态外观切换', () {
    testWidgets('点击按钮打开 素白 / 暖纸 / 墨夜 菜单并回调，禅模式隐藏', (tester) async {
      final selected = <DesktopAppearance>[];
      await _pump(
        tester,
        onSelectAppearance: selected.add,
      );

      final button = _tooltip('切换外观（当前：素白）');
      expect(button, findsOneWidget);

      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(find.text('素白'), findsOneWidget);
      expect(find.text('暖纸'), findsOneWidget);
      expect(find.text('墨夜'), findsOneWidget);

      await tester.tap(find.text('暖纸'));
      await tester.pumpAndSettle();
      expect(selected, <DesktopAppearance>[DesktopAppearance.warmPaper]);

      await _pump(
        tester,
        zenMode: true,
        appearance: DesktopAppearance.warmPaper,
        onSelectAppearance: selected.add,
      );
      expect(_tooltip('切换外观（当前：暖纸）'), findsNothing);
    });
  });

  group('审美口径兜底', () {
    testWidgets('未引入 Material 实心图标（无 Icons.* 渲染）', (tester) async {
      await _pump(tester);

      expect(
        find.byWidgetPredicate((widget) => widget is Icon),
        findsNothing,
      );
    });

    testWidgets('标题栏背景取自 navSurface token', (tester) async {
      await _pump(tester);

      final container = tester.widget<Container>(
        find.descendant(
          of: find.byType(DesktopTitleBar),
          matching: find.byType(Container).first,
        ),
      );
      final decoration = container.decoration as BoxDecoration?;
      expect(decoration?.color, isNotNull);
      final barContext = tester.element(find.byType(DesktopTitleBar));
      expect(
        decoration?.color,
        DesktopTokens.navSurface(barContext),
      );
    });
  });
}
