import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/models/webdav_config.dart';
import 'package:inkpaper/screens/desktop/desktop_nav_panel.dart';
import 'package:inkpaper/screens/desktop/desktop_style.dart';
import 'package:inkpaper/screens/desktop/desktop_tag_tree.dart';
import 'package:inkpaper/screens/desktop/state/desktop_workspace_controller.dart';
import 'package:inkpaper/widgets/settings_icons.dart';

List<DesktopTagNode> _sampleTagTree() {
  return buildDesktopTagTree(const <String, int>{
    '读书': 2,
    '读书/历史': 3,
  });
}

Future<void> _pumpNav(
  WidgetTester tester, {
  required bool collapsed,
  List<DesktopTagNode> tagTree = const <DesktopTagNode>[],
  Set<String> expandedTags = const <String>{},
}) async {
  final width = collapsed
      ? DesktopTokens.navCollapsedWidth
      : DesktopTokens.navExpandedWidth;

  await tester.pumpWidget(
    MaterialApp(
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF2C9678)),
        useMaterial3: true,
      ),
      home: Scaffold(
        body: SizedBox(
          width: width,
          height: 760,
          child: DesktopNavPanel(
            section: DesktopSection.all,
            view: DesktopWorkspaceView.notes,
            activeTag: null,
            collapsed: collapsed,
            totalNotes: 12,
            trashCount: 1,
            conflictCount: 0,
            tagTree: tagTree,
            expandedTags: expandedTags,
            webDavConfig: const WebDavConfig(),
            lastWebDavResult: null,
            webDavSyncing: false,
            onNewNote: () {},
            onSelectSection: (_) {},
            onSelectView: (_) {},
            onSelectTag: (_) {},
            onToggleTagExpanded: (_) {},
            onTagContextMenu: (_, __) {},
            onOpenSettings: () {},
            onSyncNow: () {},
            onOpenWebDav: () {},
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('收起与展开时导航图标及同步图标水平与垂直位置零偏移', (tester) async {
    Future<Map<SettingsGlyph, Offset>> captureIconPositions({
      required bool collapsed,
    }) async {
      await _pumpNav(tester, collapsed: collapsed);
      expect(tester.takeException(), isNull);

      final result = <SettingsGlyph, Offset>{};
      for (final glyph in <SettingsGlyph>[
        SettingsGlyph.book,
        SettingsGlyph.clock,
        SettingsGlyph.pin,
        SettingsGlyph.checklist,
        SettingsGlyph.trash,
        SettingsGlyph.shuffle,
        SettingsGlyph.sparkle,
        SettingsGlyph.chat,
        SettingsGlyph.settings,
        SettingsGlyph.cloud,
      ]) {
        final finder = find.byWidgetPredicate(
          (w) => w is SettingsIcon && w.glyph == glyph,
        );
        expect(finder, findsOneWidget, reason: '应找到图标 $glyph');
        result[glyph] = tester.getTopLeft(finder);
      }
      return result;
    }

    final expandedPos = await captureIconPositions(collapsed: false);
    final collapsedPos = await captureIconPositions(collapsed: true);

    for (final entry in expandedPos.entries) {
      expect(
        collapsedPos[entry.key]!.dx,
        closeTo(entry.value.dx, 0.01),
        reason: '图标 ${entry.key} 在收起/展开间不应水平跳动',
      );
      expect(
        collapsedPos[entry.key]!.dy,
        closeTo(entry.value.dy, 0.01),
        reason: '图标 ${entry.key} 在收起/展开间不应垂直跳动',
      );
      expect(
        collapsedPos[entry.key]!.dx,
        closeTo(23.0, 0.01),
        reason: '18px 图标左缘应在 x=23.0（中心 32.0）',
      );
    }
  });

  testWidgets('点击「标签」分组头可收起与展开标签树', (tester) async {
    await _pumpNav(
      tester,
      collapsed: false,
      tagTree: _sampleTagTree(),
      expandedTags: const <String>{'读书'},
    );

    expect(find.text('读书'), findsOneWidget);
    expect(find.text('历史'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('desktop-nav-tags-header')));
    await tester.pumpAndSettle();

    expect(find.text('读书'), findsNothing);
    expect(find.text('历史'), findsNothing);

    await tester.tap(find.byKey(const ValueKey('desktop-nav-tags-header')));
    await tester.pumpAndSettle();

    expect(find.text('读书'), findsOneWidget);
    expect(find.text('历史'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('无标签时点击「标签」分组头可隐藏与显示空态提示', (tester) async {
    await _pumpNav(tester, collapsed: false);

    expect(find.text('还没有标签，在笔记里输入 #标签'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('desktop-nav-tags-header')));
    await tester.pumpAndSettle();

    expect(find.text('还没有标签，在笔记里输入 #标签'), findsNothing);

    await tester.tap(find.byKey(const ValueKey('desktop-nav-tags-header')));
    await tester.pumpAndSettle();

    expect(find.text('还没有标签，在笔记里输入 #标签'), findsOneWidget);
  });
}
