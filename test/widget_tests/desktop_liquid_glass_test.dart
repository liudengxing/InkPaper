import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/models/note_model.dart';
import 'package:inkpaper/models/sort_order.dart';
import 'package:inkpaper/platform/desktop_speech_service.dart';
import 'package:inkpaper/screens/desktop/desktop_liquid_glass.dart';
import 'package:inkpaper/screens/desktop/desktop_note_list.dart';
import 'package:inkpaper/screens/desktop/desktop_style.dart';
import 'package:inkpaper/screens/desktop/desktop_typography.dart';
import 'package:inkpaper/screens/desktop/editor/desktop_editor_tabs.dart';
import 'package:inkpaper/screens/desktop/editor/editor_autocomplete_overlay.dart';
import 'package:inkpaper/screens/desktop/editor/editor_floating_toolbar.dart';
import 'package:inkpaper/screens/desktop/editor/editor_tag_suggestions.dart';
import 'package:inkpaper/screens/desktop/editor/editor_voice_bar.dart';
import 'package:inkpaper/screens/desktop/list/desktop_batch_action_bar.dart';
import 'package:inkpaper/screens/desktop/list/desktop_filter_bar.dart';
import 'package:inkpaper/screens/desktop/shell/desktop_pushed_route_frame.dart';
import 'package:inkpaper/screens/desktop/shell/desktop_shortcuts_dialog.dart';
import 'package:inkpaper/screens/desktop/shell/desktop_title_bar.dart';
import 'package:inkpaper/screens/desktop/state/desktop_layout_controller.dart';
import 'package:inkpaper/screens/desktop/views/desktop_sync_conflict_view.dart';
import 'package:inkpaper/screens/desktop/views/desktop_todo_view.dart';
import 'package:inkpaper/screens/desktop/views/desktop_trash_view.dart';
import 'package:inkpaper/widgets/settings_desktop_scope.dart';
import 'package:inkpaper/widgets/settings_icons.dart';
import 'package:inkpaper/widgets/settings_kit.dart';

class _MemoryLayoutStore implements DesktopLayoutStore {
  final Map<String, double> doubles = <String, double>{};
  final Map<String, bool> bools = <String, bool>{};
  final Map<String, String> strings = <String, String>{};

  @override
  Future<double?> readDouble(String key) async => doubles[key];

  @override
  Future<void> writeDouble(String key, double value) async {
    doubles[key] = value;
  }

  @override
  Future<bool?> readBool(String key) async => bools[key];

  @override
  Future<void> writeBool(String key, bool value) async {
    bools[key] = value;
  }

  @override
  Future<String?> readString(String key) async => strings[key];

  @override
  Future<void> writeString(String key, String value) async {
    strings[key] = value;
  }
}

Note _note(String id, String content) {
  final now = DateTime(2026, 12, 29, 20, 30);
  return Note(
    id: id,
    content: content,
    tags: Note.extractTagsFromContent(content),
    createdAt: now,
    updatedAt: now,
  );
}

void main() {
  test('DesktopLayoutController persists and restores liquidGlass skin',
      () async {
    final store = _MemoryLayoutStore();
    final controller = DesktopLayoutController(store: store);
    addTearDown(controller.dispose);

    controller.setPaperSkin(DesktopPaperSkin.liquidGlass);
    expect(controller.paperSkin, DesktopPaperSkin.liquidGlass);
    expect(
      store.strings[DesktopLayoutController.keyPaperSkin],
      DesktopPaperSkin.liquidGlass.persistenceName,
    );

    final restored = DesktopLayoutController(store: store);
    addTearDown(restored.dispose);
    await restored.load();
    expect(restored.paperSkin, DesktopPaperSkin.liquidGlass);

    controller.setGlassBackdropMode(DesktopGlassBackdropMode.desktopAcrylic);
    expect(
      store.strings[DesktopLayoutController.keyGlassBackdropMode],
      DesktopGlassBackdropMode.desktopAcrylic.persistenceName,
    );
    final restored2 = DesktopLayoutController(store: store);
    addTearDown(restored2.dispose);
    await restored2.load();
    expect(
      restored2.glassBackdropMode,
      DesktopGlassBackdropMode.desktopAcrylic,
    );
  });

  testWidgets(
      'DesktopTokens resolves both light and dark Liquid Glass palettes',
      (tester) async {
    late bool lightGlass;
    late bool lightDarkGlass;
    late Color glassNav;
    late Color glassPaper;
    late Color glassInk;
    late Color glassAccent;

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(
          brightness: Brightness.light,
          colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF2C9678)),
        ),
        home: DesktopPaperSkinScope(
          skin: DesktopPaperSkin.liquidGlass,
          child: Builder(
            builder: (context) {
              lightGlass = DesktopTokens.isLiquidGlass(context);
              lightDarkGlass = DesktopTokens.isDarkLiquidGlass(context);
              glassNav = DesktopTokens.navSurface(context);
              glassPaper = DesktopTokens.paperSurface(context);
              glassInk = DesktopTokens.inkPrimary(context);
              glassAccent = DesktopTokens.accent(context);
              return const SizedBox.shrink();
            },
          ),
        ),
      ),
    );

    expect(lightGlass, isTrue);
    expect(lightDarkGlass, isFalse);
    expect(glassNav, DesktopLiquidGlassTokens.navSurface);
    expect(glassPaper, DesktopLiquidGlassTokens.paperSurface);
    expect(glassInk, DesktopLiquidGlassTokens.inkPrimary);
    expect(glassAccent, DesktopLiquidGlassTokens.systemAccent);

    late bool darkGlass;
    late bool darkIsDarkGlass;
    late Color darkNav;
    late Color darkPaper;
    late Color darkInk;
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(
          brightness: Brightness.dark,
          colorScheme: ColorScheme.fromSeed(
            brightness: Brightness.dark,
            seedColor: const Color(0xFF47B995),
          ),
        ),
        home: DesktopPaperSkinScope(
          skin: DesktopPaperSkin.liquidGlass,
          child: Builder(
            key: const ValueKey('dark-glass-probe'),
            builder: (context) {
              darkGlass = DesktopTokens.isLiquidGlass(context);
              darkIsDarkGlass = DesktopTokens.isDarkLiquidGlass(context);
              darkNav = DesktopTokens.navSurface(context);
              darkPaper = DesktopTokens.paperSurface(context);
              darkInk = DesktopTokens.inkPrimary(context);
              return const SizedBox.shrink();
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(darkGlass, isTrue);
    expect(darkIsDarkGlass, isTrue);
    expect(darkNav, DesktopDarkLiquidGlassTokens.navSurface);
    expect(darkPaper, DesktopDarkLiquidGlassTokens.paperSurface);
    expect(darkInk, DesktopDarkLiquidGlassTokens.inkPrimary);
  });

  testWidgets('DesktopTitleBar exposes 液态玻璃, 深色液态玻璃, and 玻璃底景 options',
      (tester) async {
    final selected = <DesktopAppearance>[];
    final selectedBackdrops = <DesktopGlassBackdropMode>[];
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(
          brightness: Brightness.light,
          colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF2C9678)),
        ),
        home: DesktopPaperSkinScope(
          skin: DesktopPaperSkin.liquidGlass,
          child: Scaffold(
            body: Stack(
              children: <Widget>[
                const DesktopLiquidGlassBackdrop(),
                DesktopTitleBar(
                  appearance: DesktopAppearance.liquidGlass,
                  onSelectAppearance: selected.add,
                  onSelectGlassBackdropMode: selectedBackdrops.add,
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(DesktopLiquidGlassBackdrop), findsOneWidget);
    expect(find.byType(LiquidGlassRefractionPill), findsNWidgets(4));
    expect(
      DesktopAppearance.values,
      const <DesktopAppearance>[
        DesktopAppearance.cleanWhite,
        DesktopAppearance.warmPaper,
        DesktopAppearance.dark,
        DesktopAppearance.liquidGlass,
        DesktopAppearance.darkLiquidGlass,
      ],
    );

    final button = find.byTooltip('切换外观（当前：液态玻璃）');
    expect(button, findsOneWidget);
    await tester.tap(button);
    await tester.pumpAndSettle();

    expect(find.text('素白'), findsOneWidget);
    expect(find.text('暖纸'), findsOneWidget);
    expect(find.text('墨夜'), findsOneWidget);
    expect(find.text('液态玻璃'), findsOneWidget);
    expect(find.text('深色液态玻璃'), findsOneWidget);
    expect(find.text('玻璃底景'), findsOneWidget);
    expect(find.text('纯净银雾'), findsOneWidget);
    expect(find.text('透视桌面（Mica）'), findsOneWidget);
    expect(find.text('透视桌面（Acrylic）'), findsOneWidget);
    final menuGlass = tester.widget<LiquidGlassSurface>(
      find.byType(LiquidGlassSurface).last,
    );
    expect(menuGlass.enableBlur, isTrue);

    await tester.tap(find.text('透视桌面（Acrylic）'));
    await tester.pumpAndSettle();
    expect(
      selectedBackdrops,
      <DesktopGlassBackdropMode>[DesktopGlassBackdropMode.desktopAcrylic],
    );

    await tester.tap(button);
    await tester.pumpAndSettle();
    await tester.tap(find.text('深色液态玻璃'));
    await tester.pumpAndSettle();
    expect(selected, <DesktopAppearance>[DesktopAppearance.darkLiquidGlass]);
  });

  testWidgets(
      'EditorFloatingToolbar renders LiquidGlassBlendCluster in glass mode',
      (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(
          brightness: Brightness.light,
          colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF2C9678)),
        ),
        home: DesktopPaperSkinScope(
          skin: DesktopPaperSkin.liquidGlass,
          child: Scaffold(
            body: Center(
              child: SizedBox(
                width: 360,
                child: EditorFloatingToolbar(
                  onH1: () {},
                  onH2: () {},
                  onBold: () {},
                  onItalic: () {},
                  onUnderline: () {},
                  onStrikethrough: () {},
                  onInlineCode: () {},
                  onLink: () {},
                  onImage: () {},
                  onVoice: () {},
                  onAi: () {},
                  onMoreAction: (_) {},
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.byType(LiquidGlassBlendCluster), findsOneWidget);
  });

  testWidgets('LiquidGlassSurface clips with ClipRSuperellipse squircle',
      (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 240,
            height: 160,
            child: LiquidGlassSurface(
              child: Center(child: Text('Squircle Glass')),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.byType(ClipRSuperellipse), findsOneWidget);
  });

  testWidgets(
      'DesktopEditorTabs renders floating glass pill tabs in glass mode',
      (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(
          brightness: Brightness.dark,
          colorScheme: ColorScheme.fromSeed(
            brightness: Brightness.dark,
            seedColor: const Color(0xFF47B995),
          ),
        ),
        home: DesktopPaperSkinScope(
          skin: DesktopPaperSkin.liquidGlass,
          child: Scaffold(
            body: DesktopEditorTabs(
              tabs: const <DesktopEditorTab>[
                DesktopEditorTab(id: 'a', title: '笔记一'),
                DesktopEditorTab(id: 'b', title: '笔记二', isDirty: true),
              ],
              activeId: 'b',
              onSelect: (_) {},
              onClose: (_) {},
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.text('笔记一'), findsOneWidget);
    expect(find.text('笔记二'), findsOneWidget);
    expect(tester.getSize(find.byType(DesktopEditorTabs)).height, 42);
  });

  testWidgets(
      'DesktopNoteList renders specular glass cards and scroll fade without overflow',
      (tester) async {
    final controller = TextEditingController();
    final focusNode = FocusNode();
    addTearDown(controller.dispose);
    addTearDown(focusNode.dispose);

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(
          brightness: Brightness.light,
          colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF2C9678)),
        ),
        home: DesktopPaperSkinScope(
          skin: DesktopPaperSkin.liquidGlass,
          child: Scaffold(
            body: Stack(
              children: <Widget>[
                const DesktopLiquidGlassBackdrop(),
                SizedBox(
                  width: 260,
                  height: 600,
                  child: DesktopNoteList(
                    title: '全部笔记',
                    totalCount: 2,
                    notes: <Note>[
                      _note('n1', '液态玻璃体验\n清爽磨砂玻璃卡片 #设计'),
                      _note('n2', '普通笔记\n第二条卡片摘要 #日常'),
                    ],
                    selectedNoteId: 'n1',
                    searchController: controller,
                    searchFocusNode: focusNode,
                    onSearchChanged: (_) {},
                    onClearSearch: () {},
                    onSelect: (_) {},
                    onContextMenu: (_, __) {},
                    onNewNote: () {},
                    onLoadMore: () {},
                    onRefresh: () {},
                    sortOrder: SortOrder.newest,
                    onSortChanged: (_) {},
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.byType(ShaderMask), findsOneWidget);
    expect(find.byType(LiquidGlassFrostedStrip), findsOneWidget);
    final selectedTile = find.byKey(const ValueKey('desktop-note-tile-n1'));
    final animated = tester.widget<AnimatedContainer>(
      find.descendant(
        of: selectedTile,
        matching: find.byType(AnimatedContainer),
      ),
    );
    final decoration = animated.decoration! as BoxDecoration;
    expect(
      decoration.borderRadius,
      BorderRadius.circular(DesktopLiquidGlassTokens.cardRadius),
    );
    expect(decoration.gradient, isNotNull);
    expect(decoration.boxShadow, DesktopLiquidGlassTokens.selectedCardShadow);
  });

  testWidgets(
      'EditorVoiceBar, EditorAutocompleteOverlay, and embedded SettingsScaffold integrate with Liquid Glass',
      (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(
          brightness: Brightness.light,
          colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF2C9678)),
        ),
        home: DesktopPaperSkinScope(
          skin: DesktopPaperSkin.liquidGlass,
          child: Scaffold(
            body: Column(
              children: <Widget>[
                const EditorVoiceBar(
                  state: DesktopSpeechState.recording,
                  elapsed: Duration(seconds: 12),
                  partialText: '正在记录液态玻璃体验',
                  finalText: '',
                  amplitude: 0.5,
                ),
                EditorAutocompleteOverlay(
                  items: const <TagSuggestion>[
                    TagSuggestion(
                      fullPath: '设计',
                      label: '设计',
                      depth: 0,
                      matchedIndexes: <int>[],
                      score: 100,
                    ),
                  ],
                  selectedIndex: 0,
                  takeFocus: false,
                  onSelect: (_) {},
                  onDismiss: () {},
                ),
                Expanded(
                  child: SettingsDesktopScope(
                    openLocation: (_) async {},
                    closeCurrent: () {},
                    transparentBackground: true,
                    child: const SettingsScaffold(
                      title: '外观偏好',
                      children: <Widget>[Text('内容')],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final voiceGlass = tester.widget<LiquidGlassSurface>(
      find.descendant(
        of: find.byType(EditorVoiceBar),
        matching: find.byType(LiquidGlassSurface),
      ),
    );
    expect(voiceGlass.enableBlur, isTrue);

    final acGlass = tester.widget<LiquidGlassSurface>(
      find.descendant(
        of: find.byType(EditorAutocompleteOverlay),
        matching: find.byType(LiquidGlassSurface),
      ),
    );
    expect(acGlass.enableBlur, isTrue);

    final settingsBg = tester.widget<ColoredBox>(
      find
          .descendant(
            of: find.byType(SettingsScaffold),
            matching: find.byType(ColoredBox),
          )
          .first,
    );
    expect(settingsBg.color, Colors.transparent);
  });

  testWidgets(
      'DesktopLiquidGlassTheme strips green accent across SettingsKit and SettingsDialog',
      (tester) async {
    final lightBase = ThemeData(
      brightness: Brightness.light,
      colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF2C9678)),
    );
    final darkBase = ThemeData(
      brightness: Brightness.dark,
      colorScheme: ColorScheme.fromSeed(
        brightness: Brightness.dark,
        seedColor: const Color(0xFF47B995),
      ),
    );

    final lightGlassTheme = DesktopLiquidGlassTheme.apply(lightBase);
    final darkGlassTheme = DesktopLiquidGlassTheme.apply(darkBase);
    expect(
      lightGlassTheme.colorScheme.primary,
      DesktopLiquidGlassTokens.systemAccent,
    );
    expect(
      darkGlassTheme.colorScheme.primary,
      DesktopDarkLiquidGlassTokens.systemAccent,
    );
    expect(
      darkGlassTheme.colorScheme.secondary,
      DesktopDarkLiquidGlassTokens.systemAccent,
    );

    late Color resolvedAccent;
    late Color resolvedOnAccent;
    await tester.pumpWidget(
      MaterialApp(
        theme: darkGlassTheme,
        home: DesktopPaperSkinScope(
          skin: DesktopPaperSkin.liquidGlass,
          child: SettingsDesktopScope(
            openLocation: (_) async {},
            closeCurrent: () {},
            transparentBackground: true,
            child: SettingsScaffold(
              title: '偏好设置',
              children: <Widget>[
                Builder(
                  builder: (context) {
                    resolvedAccent = SettingsPalette.accent(context);
                    resolvedOnAccent = SettingsPalette.onAccent(context);
                    return SettingsSection(
                      title: '外观',
                      children: <Widget>[
                        SettingsSwitchRow(
                          title: '跟随系统主题',
                          glyph: SettingsGlyph.tune,
                          value: true,
                          onChanged: (_) {},
                        ),
                      ],
                    );
                  },
                ),
                SettingsPrimaryButton(
                  label: '保存设置',
                  onPressed: () {},
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(resolvedAccent, DesktopDarkLiquidGlassTokens.systemAccent);
    expect(resolvedOnAccent, Colors.white);
    final switchWidget = tester.widget<Switch>(find.byType(Switch));
    expect(
      switchWidget.trackColor!.resolve(const <WidgetState>{
        WidgetState.selected,
      }),
      DesktopDarkLiquidGlassTokens.systemAccent,
    );

    // SettingsDialog renders inside LiquidGlassSurface in glass mode.
    await tester.pumpWidget(
      MaterialApp(
        theme: lightGlassTheme,
        home: DesktopPaperSkinScope(
          skin: DesktopPaperSkin.liquidGlass,
          child: Scaffold(
            body: SettingsDialog(
              title: '液态玻璃弹窗',
              children: <Widget>[
                SettingsChoiceRow(
                  label: '选项一',
                  selected: true,
                  onTap: () {},
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.byType(LiquidGlassSurface), findsOneWidget);
  });

  testWidgets(
      'Secondary desktop views, pushed route frame, and overlays adapt to Liquid Glass',
      (tester) async {
    final glassTheme = DesktopLiquidGlassTheme.apply(
      ThemeData(
        brightness: Brightness.light,
        colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF2C9678)),
      ),
    );

    // 1. DesktopPushedRouteFrame wraps content in Backdrop + LiquidGlassSurface.
    await tester.pumpWidget(
      MaterialApp(
        theme: glassTheme,
        home: const DesktopPaperSkinScope(
          skin: DesktopPaperSkin.liquidGlass,
          child: DesktopPushedRouteFrame(
            title: '洞察历史',
            child: Center(child: Text('二级路由内容')),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.byType(DesktopLiquidGlassBackdrop), findsOneWidget);
    expect(find.byType(LiquidGlassSurface), findsOneWidget);

    // 2. Todo / Trash / SyncConflict / BatchActionBar / FilterBar / Shortcuts / Toast.
    final toastController = DesktopToastController();
    addTearDown(toastController.dispose);
    toastController.show(
      title: '已保存修改',
      duration: const Duration(seconds: 30),
    );

    await tester.pumpWidget(
      MaterialApp(
        theme: glassTheme,
        home: DesktopPaperSkinScope(
          skin: DesktopPaperSkin.liquidGlass,
          child: DesktopToastOverlay(
            controller: toastController,
            child: Scaffold(
              body: Column(
                children: <Widget>[
                  DesktopFilterBar(
                    filter: const DesktopNoteFilter(),
                    onChanged: (_) {},
                  ),
                  Expanded(
                    child: DesktopTodoView(
                      entries: const <DesktopTodoEntry>[
                        DesktopTodoEntry(
                          noteId: 'n1',
                          noteTitle: '计划',
                          todoText: '排查液态玻璃全页面',
                          lineIndex: 0,
                          checked: true,
                          tagLabels: <String>['设计'],
                        ),
                      ],
                      onToggleTodo: (_) {},
                      onOpenNote: (_) {},
                    ),
                  ),
                  DesktopBatchActionBar(
                    selectedIds: const <String>{'n1'},
                    onAddTags: (_) {},
                    onPin: (_) {},
                    onExportMarkdown: (_) {},
                    onDelete: (_) {},
                    onClearSelection: () {},
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    // BatchActionBar + Toast card each render a LiquidGlassSurface.
    expect(find.byType(LiquidGlassSurface), findsNWidgets(2));

    await tester.pumpWidget(
      MaterialApp(
        theme: glassTheme,
        home: DesktopPaperSkinScope(
          skin: DesktopPaperSkin.liquidGlass,
          child: Scaffold(
            body: DesktopTrashView(
              items: const <DesktopTrashItem>[
                DesktopTrashItem(
                  id: 't1',
                  title: '已删除笔记',
                  snippet: '摘要',
                  remainingDays: 29,
                ),
              ],
              onRestore: (_) {},
              onRestoreMany: (_) {},
              onPurge: (_) {},
              onPurgeMany: (_) {},
              onEmptyTrash: () {},
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.byType(LiquidGlassRefractionPill), findsOneWidget);

    await tester.pumpWidget(
      MaterialApp(
        theme: glassTheme,
        home: DesktopPaperSkinScope(
          skin: DesktopPaperSkin.liquidGlass,
          child: Scaffold(
            body: DesktopSyncConflictView(
              entries: const <SyncConflictEntry>[
                SyncConflictEntry(
                  id: 'c1',
                  title: '冲突笔记',
                  localContent: '本地内容',
                  remoteContent: '远端内容',
                ),
              ],
              onKeepLocal: (_) {},
              onKeepRemote: (_) {},
              onMergeAndSave: (_, __) {},
              onKeepBoth: (_) {},
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(
      MaterialApp(
        theme: glassTheme,
        home: const DesktopPaperSkinScope(
          skin: DesktopPaperSkin.liquidGlass,
          child: Scaffold(
            body: DesktopShortcutsDialog(
              groups: defaultDesktopShortcutGroups,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.byType(LiquidGlassSurface), findsOneWidget);
  });
}
