import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/models/sidebar_config.dart';
import 'package:inkpaper/providers/app_provider.dart';
import 'package:inkpaper/screens/sidebar_customization_screen.dart';
import 'package:inkpaper/widgets/settings_icons.dart';
import 'package:inkpaper/widgets/settings_kit.dart';
import 'package:inkpaper/widgets/sidebar.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

Widget _wrap(Widget child, {AppProvider? provider}) => provider != null
    ? ChangeNotifierProvider<AppProvider>.value(
        value: provider,
        child: MaterialApp(home: child),
      )
    : ChangeNotifierProvider(
        create: (_) => AppProvider(),
        child: MaterialApp(home: child),
      );

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });
  testWidgets('侧栏设置项使用独立齿轮，复用线框尺寸', (tester) async {
    final row = SidebarMenuItem.fromId('settings')!;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) {
            return Row(
              children: [
                SettingsIcon(
                  sidebarMenuGlyph(row),
                  color: SettingsPalette.icon(context),
                ),
                const SizedBox(width: SettingsMetrics.iconGap),
                const Text('设置', style: SettingsPalette.rowTitle),
              ],
            );
          },
        ),
      ),
    );
    final title = find.text('设置');
    expect(tester.widget<Text>(title).style, SettingsPalette.rowTitle);
    final line = find.ancestor(of: title, matching: find.byType(Row));
    final sideIcon = tester.widget<SettingsIcon>(
      find.descendant(of: line, matching: find.byType(SettingsIcon)),
    );
    expect(sideIcon.glyph, SettingsGlyph.settings);
    expect(sideIcon.size, SettingsMetrics.iconSize);
    expect(
      sidebarMenuGlyph(SidebarMenuItem.fromId('all_notes')!),
      isNot(sideIcon.glyph),
    );
  });

  group('SidebarCustomizationScreen（A-11 sliver 化回归）', () {
    testWidgets('SB-01 页面渲染为 CustomScrollView，菜单项列表用 SliverReorderableList',
        (tester) async {
      await tester.pumpWidget(_wrap(const SidebarCustomizationScreen()));
      await tester.pump();

      expect(find.byType(SidebarCustomizationScreen), findsOneWidget);
      expect(find.byType(CustomScrollView), findsWidgets);
      // A-11：菜单项排序列表必须是 sliver 版，不再是嵌套 ReorderableListView
      expect(find.byType(SliverReorderableList), findsOneWidget);
      expect(find.byType(ReorderableListView), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('SB-02 分组标题与开关项正常布局，滚动到底部不抛异常', (tester) async {
      await tester.pumpWidget(_wrap(const SidebarCustomizationScreen()));
      await tester.pump();

      // 分组标题（sliver 版与 _buildSection 共用 _buildSectionHeader）
      expect(find.text('菜单项'), findsOneWidget);
      expect(find.byType(Switch), findsWidgets);

      await tester.drag(
        find.byType(CustomScrollView).first,
        const Offset(0, -800),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
    });

    testWidgets('SB-03 切换「显示活动记录」开关立即保存且不抛异常', (tester) async {
      final provider = AppProvider();
      addTearDown(provider.dispose);
      final initialShowHeatmap = provider.appConfig.sidebarConfig.showHeatmap;

      await tester.pumpWidget(
        _wrap(const SidebarCustomizationScreen(), provider: provider),
      );
      await tester.pump();

      final firstSwitch = find.byType(Switch).first;
      await tester.tap(firstSwitch, warnIfMissed: false);
      await tester.pumpAndSettle();

      expect(find.byType(SidebarCustomizationScreen), findsOneWidget);
      expect(
        provider.appConfig.sidebarConfig.showHeatmap,
        !initialShowHeatmap,
      );
      expect(find.text('保存'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('SB-04 拖动手柄可重排菜单项并立即生效（无「保存」按钮）', (tester) async {
      final provider = AppProvider();
      addTearDown(provider.dispose);
      final initialOrder = List<String>.from(
        provider.appConfig.sidebarConfig.itemOrder,
      );

      await tester.pumpWidget(
        _wrap(const SidebarCustomizationScreen(), provider: provider),
      );
      await tester.pump();

      // 明确拖「随机回顾」那一行的手柄（手柄是 ListTile 的 leading，
      // 不是整行祖先）：默认菜单顺序变了（有图片插在全部笔记之后）
      // 也不能影响本用例的语义。
      final tile = find.ancestor(
        of: find.text('随机回顾'),
        matching: find.byType(ListTile),
      );
      final handle = find.descendant(
        of: tile.first,
        matching: find.byIcon(Icons.drag_handle_rounded),
      );

      // ReorderableDragStartListener 按下即开始拖动，需跨过一行高度才会换位。
      // 菜单项会随功能增加变长（「有视频」就是后加的），先把它滚进可视区再拖，
      // 否则拖拽起点落在屏幕外，命中失败、换位根本没发生。
      await tester.ensureVisible(handle);
      await tester.pumpAndSettle();
      await tester.timedDrag(
        handle,
        const Offset(0, 140),
        const Duration(milliseconds: 600),
        warnIfMissed: false,
      );
      await tester.pumpAndSettle();

      // 实时保存：不再显示右上角「保存」按钮，新顺序立即写入 AppProvider。
      expect(find.text('保存'), findsNothing);
      expect(
        provider.appConfig.sidebarConfig.itemOrder,
        isNot(equals(initialOrder)),
      );
      expect(tester.takeException(), isNull);
    });
  });
}
