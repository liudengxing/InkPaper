// ============================================================================
// WP-08 · DesktopCommandPalette 组件与模糊匹配测试
// 覆盖：纯函数过滤（中文子串 / 英文忽略大小写 / 子序列 / 空 query / 空结果）、
// 分组渲染、键帽徽章、键盘 ↑/↓/Enter/Esc、鼠标点击、笔记 / 标签 / 命令回调。
// ============================================================================

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/screens/desktop/shell/desktop_command_palette.dart';

DesktopCommandPaletteData _sampleData() => const DesktopCommandPaletteData(
      notes: <DesktopPaletteNote>[
        DesktopPaletteNote(id: 'note-1', title: '会议纪要', firstTag: '工作'),
        DesktopPaletteNote(id: 'note-2', title: '读书清单'),
      ],
      tags: <DesktopPaletteTag>[
        DesktopPaletteTag(tag: '工作', count: 3),
        DesktopPaletteTag(tag: '生活', count: 1),
      ],
      commands: <DesktopPaletteCommand>[
        DesktopPaletteCommand(
          id: 'cmd-new',
          label: '新建笔记',
          shortcut: 'Ctrl N',
        ),
        DesktopPaletteCommand(
          id: 'cmd-sync',
          label: '立即同步',
          shortcut: 'Ctrl S',
        ),
        DesktopPaletteCommand(
          id: 'cmd-zen',
          label: '切换禅模式',
          shortcut: 'Ctrl Shift Z',
        ),
      ],
    );

class _PaletteHarness {
  _PaletteHarness({
    required this.selectedNotes,
    required this.selectedTags,
    required this.invokedCommands,
  });

  final List<String> selectedNotes;
  final List<String> selectedTags;
  final List<String> invokedCommands;
}

Future<_PaletteHarness> _openPalette(
  WidgetTester tester, {
  DesktopCommandPaletteData? data,
}) async {
  final selectedNotes = <String>[];
  final selectedTags = <String>[];
  final invokedCommands = <String>[];
  final harness = _PaletteHarness(
    selectedNotes: selectedNotes,
    selectedTags: selectedTags,
    invokedCommands: invokedCommands,
  );

  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => Center(
            child: ElevatedButton(
              onPressed: () => showDesktopCommandPalette(
                context,
                data: data ?? _sampleData(),
                onSelectNote: selectedNotes.add,
                onSelectTag: selectedTags.add,
              ),
              child: const Text('打开面板'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();

  await tester.tap(find.text('打开面板'));
  await tester.pumpAndSettle();
  return harness;
}

void main() {
  group('模糊匹配纯函数', () {
    test('中文子串命中', () {
      expect(fuzzyMatchScore('会议纪要', '会议'), isNotNull);
    });

    test('英文忽略大小写命中', () {
      expect(fuzzyMatchScore('Meeting Note', 'meeting'), isNotNull);
      expect(fuzzyMatchScore('Meeting Note', 'NOTE'), isNotNull);
    });

    test('英文子序列兜底命中', () {
      expect(fuzzyMatchScore('Random Walk', 'rw'), isNotNull);
    });

    test('无命中返回 null', () {
      expect(fuzzyMatchScore('读书笔记', 'zzz'), isNull);
    });

    test('空 query 放行全部，默认顺序：笔记 → 标签 → 命令', () {
      final entries = filterDesktopPaletteEntries(_sampleData(), '');
      expect(entries, hasLength(7));
      expect(entries.map((e) => e.kind).toList(), <DesktopPaletteKind>[
        DesktopPaletteKind.note,
        DesktopPaletteKind.note,
        DesktopPaletteKind.tag,
        DesktopPaletteKind.tag,
        DesktopPaletteKind.command,
        DesktopPaletteKind.command,
        DesktopPaletteKind.command,
      ]);
    });

    test('中文关键词过滤后只留命中项', () {
      final entries = filterDesktopPaletteEntries(_sampleData(), '会议');
      expect(entries, hasLength(1));
      expect(entries.single.note!.id, 'note-1');
    });

    test('无结果返回空列表', () {
      final entries = filterDesktopPaletteEntries(_sampleData(), '不存在的关键词');
      expect(entries, isEmpty);
    });

    test('支持带或不带 # 前缀搜索标签，并匹配笔记 tags 中非首个标签', () {
      const data = DesktopCommandPaletteData(
        notes: <DesktopPaletteNote>[
          DesktopPaletteNote(
            id: 'n-multi',
            title: '日常记录',
            firstTag: '生活',
            tags: <String>['生活', '碎碎念'],
          ),
          DesktopPaletteNote(
            id: 'n-other',
            title: '工作周报',
            firstTag: '工作',
            tags: <String>['工作'],
          ),
        ],
        tags: <DesktopPaletteTag>[
          DesktopPaletteTag(tag: '碎碎念', count: 1),
          DesktopPaletteTag(tag: '工作', count: 1),
        ],
      );

      for (final q in const <String>['碎碎念', '#碎碎念']) {
        final entries = filterDesktopPaletteEntries(data, q);
        expect(entries.any((e) => e.note?.id == 'n-multi'), isTrue, reason: q);
        expect(entries.any((e) => e.tag?.tag == '碎碎念'), isTrue, reason: q);
        expect(
          entries.any((e) => e.note?.id == 'n-other'),
          isFalse,
          reason: q,
        );
      }
    });
  });

  group('buildDesktopDefaultCommands 工厂', () {
    test('包含禅模式占位命令与既有语义命令', () {
      final commands = buildDesktopDefaultCommands();
      final labels = commands.map((c) => c.label).toList();
      expect(labels, contains('切换禅模式'));
      expect(labels, contains('新建笔记'));
      expect(labels, contains('立即同步'));
      expect(labels, contains('打开设置'));
      expect(labels, contains('待办中心'));

      final zen = commands.firstWhere((c) => c.id == 'toggle-zen');
      expect(zen.shortcut, 'Ctrl Shift Z');
      // 未注入动作时 onInvoke 为空，仅占位。
      expect(zen.onInvoke, isNull);
    });
  });

  group('DesktopCommandPalette 组件', () {
    testWidgets('打开后展示笔记 / 标签 / 命令分组与键帽提示', (tester) async {
      await _openPalette(tester);

      expect(find.text('笔记'), findsOneWidget);
      expect(find.text('标签'), findsOneWidget);
      expect(find.text('命令'), findsOneWidget);
      expect(find.text('会议纪要'), findsOneWidget);
      expect(find.text('工作'), findsOneWidget);
      expect(find.text('新建笔记'), findsOneWidget);

      // 键帽：Ctrl / N 两枚。
      expect(find.text('Ctrl'), findsWidgets);
      expect(find.text('N'), findsOneWidget);
      expect(find.text('Z'), findsOneWidget);
    });

    testWidgets('输入关键词后列表实时过滤', (tester) async {
      await _openPalette(tester);

      await tester.enterText(find.byType(TextField), '会议');
      await tester.pumpAndSettle();

      expect(find.text('会议纪要'), findsOneWidget);
      expect(find.text('读书清单'), findsNothing);
      expect(find.text('新建笔记'), findsNothing);
    });

    testWidgets('↓ 移动到笔记后 Enter 触发 onSelectNote', (tester) async {
      final harness = await _openPalette(tester);

      // 默认选中 note-1；↓ 到 note-2。
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();

      expect(harness.selectedNotes, <String>['note-2']);
      expect(harness.selectedTags, isEmpty);
      expect(harness.invokedCommands, isEmpty);
      expect(find.byType(DesktopCommandPalette), findsNothing);
    });

    testWidgets('↓ 跨组移动到标签后 Enter 触发 onSelectTag', (tester) async {
      final harness = await _openPalette(tester);

      // 顺序：note-1(0) note-2(1) 工作(2) 生活(3)。
      for (var i = 0; i < 3; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pumpAndSettle();
      }
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();

      expect(harness.selectedTags, <String>['生活']);
      expect(harness.selectedNotes, isEmpty);
    });

    testWidgets('↓ 移动到命令后 Enter 执行命令回调', (tester) async {
      final invoked = <String>[];
      final data = DesktopCommandPaletteData(
        commands: <DesktopPaletteCommand>[
          DesktopPaletteCommand(
            id: 'cmd-new',
            label: '新建笔记',
            shortcut: 'Ctrl N',
            onInvoke: () async => invoked.add('cmd-new'),
          ),
        ],
      );
      await _openPalette(tester, data: data);

      // 命令在第 0 位（无笔记 / 标签），直接 Enter。
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();

      expect(invoked, <String>['cmd-new']);
      expect(find.byType(DesktopCommandPalette), findsNothing);
    });

    testWidgets('Esc 关闭面板', (tester) async {
      await _openPalette(tester);
      expect(find.byType(DesktopCommandPalette), findsOneWidget);

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();

      expect(find.byType(DesktopCommandPalette), findsNothing);
    });

    testWidgets('无结果显示空态，Enter 不崩溃', (tester) async {
      await _openPalette(tester);

      await tester.enterText(find.byType(TextField), '不存在的关键词');
      await tester.pumpAndSettle();

      expect(find.text('没有匹配的条目'), findsOneWidget);
      expect(find.text('按 Esc 关闭面板'), findsOneWidget);

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      // 空结果不执行任何条目，面板保持打开。
      expect(find.byType(DesktopCommandPalette), findsOneWidget);
    });

    testWidgets('鼠标点击笔记行触发 onSelectNote', (tester) async {
      final harness = await _openPalette(tester);

      await tester.tap(find.text('会议纪要'));
      await tester.pumpAndSettle();

      expect(harness.selectedNotes, <String>['note-1']);
      expect(find.byType(DesktopCommandPalette), findsNothing);
    });

    testWidgets('鼠标点击标签行触发 onSelectTag', (tester) async {
      final harness = await _openPalette(tester);

      await tester.tap(find.text('工作'));
      await tester.pumpAndSettle();

      expect(harness.selectedTags, <String>['工作']);
      expect(find.byType(DesktopCommandPalette), findsNothing);
    });

    testWidgets('过滤后不同分组分数交错时，键盘 ↓ 仍严格按展示分组顺序移动', (tester) async {
      const data = DesktopCommandPaletteData(
        notes: <DesktopPaletteNote>[
          // 子串在靠后位置，得分低于 tag 的前缀命中，但展示顺序仍在「笔记」组。
          DesktopPaletteNote(id: 'n-late', title: '这是一个关于同步的记录'),
        ],
        tags: <DesktopPaletteTag>[
          DesktopPaletteTag(tag: '同步', count: 3),
        ],
      );
      final harness = await _openPalette(tester, data: data);

      await tester.enterText(find.byType(TextField), '同步');
      await tester.pumpAndSettle();

      // 第 0 项为视觉上的第一条（笔记组），↓ 1 次落到标签组。
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();

      expect(harness.selectedTags, <String>['同步']);
      expect(harness.selectedNotes, isEmpty);
    });

    testWidgets('在子路由中关闭命令面板只关闭面板，不误 pop 底层路由', (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (rootContext) => Scaffold(
              body: ElevatedButton(
                onPressed: () {
                  Navigator.of(rootContext).push(
                    MaterialPageRoute<void>(
                      builder: (subContext) => Scaffold(
                        body: Column(
                          children: <Widget>[
                            const Text('底层子页面'),
                            ElevatedButton(
                              onPressed: () => showDesktopCommandPalette(
                                subContext,
                                data: _sampleData(),
                              ),
                              child: const Text('打开面板'),
                            ),
                          ],
                        ),
                      ),
                    ),
                  );
                },
                child: const Text('进入子页面'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('进入子页面'));
      await tester.pumpAndSettle();
      expect(find.text('底层子页面'), findsOneWidget);

      await tester.tap(find.text('打开面板'));
      await tester.pumpAndSettle();
      expect(find.byType(DesktopCommandPalette), findsOneWidget);

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();

      expect(find.byType(DesktopCommandPalette), findsNothing);
      expect(find.text('底层子页面'), findsOneWidget);
    });
  });
}
