import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/l10n/app_localizations_simple.dart';
import 'package:inkpaper/models/app_config_model.dart';
import 'package:inkpaper/models/note_model.dart';
import 'package:inkpaper/providers/app_provider.dart';
import 'package:inkpaper/screens/note_chat_screen.dart';
import 'package:inkpaper/services/notes_qa_service.dart';
import 'package:inkpaper/utils/notes_context_builder.dart';
import 'package:inkpaper/widgets/settings_kit.dart';
import 'package:provider/provider.dart';

class _ScopeProvider extends AppProvider {
  _ScopeProvider({this.snapshotReady, List<Note>? samples})
      : samples = samples ?? _defaultSamples;

  final Future<void>? snapshotReady;
  final List<Note> samples;
  static final _defaultSamples = <Note>[
    Note(
      id: 'older',
      content: '旧范围中的私密笔记内容，只用于本地合成验证。',
      createdAt: DateTime(2000),
      updatedAt: DateTime(2000),
      tags: ['private'],
    ),
    Note(
      id: 'recent',
      content: '新的工作笔记正文，只用于本地合成验证。',
      createdAt: DateTime.now().subtract(const Duration(days: 1)),
      updatedAt: DateTime.now().subtract(const Duration(days: 1)),
      tags: ['work'],
    ),
  ];

  @override
  AppConfig get appConfig => AppConfig(aiApiPreset: AppConfig.AI_PRESET_CUSTOM);

  @override
  Future<List<Note>> loadAllNotesSnapshot() async {
    await snapshotReady;
    return samples;
  }
}

class _RecordingQa extends NotesQaService {
  final histories = <List<QaTurn>>[];
  final noteIds = <List<String>>[];
  final limits = <(int?, int?)>[];
  Completer<void>? pending;

  @override
  Future<QaAnswer> ask({
    required AppConfig config,
    required List<Note> notes,
    required List<QaTurn> history,
    required String question,
    int? maxNotes,
    int? perNoteLimit,
  }) async {
    histories.add(List<QaTurn>.from(history));
    noteIds.add(notes.map((note) => note.id).toList());
    limits.add((maxNotes, perNoteLimit));
    await pending?.future;
    return QaAnswer(
      answer: '合成回答 ${histories.length}：旧范围中的私密内容',
      context: NotesContextBuilder.build(notes),
    );
  }
}

Future<void> _mount(
  WidgetTester tester,
  _RecordingQa service, {
  _ScopeProvider? provider,
}) async {
  tester.view.physicalSize = const Size(1000, 1800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  provider ??= _ScopeProvider();
  addTearDown(provider.dispose);
  await tester.pumpWidget(
    ChangeNotifierProvider<AppProvider>.value(
      value: provider,
      child: MaterialApp(
        locale: const Locale('zh'),
        supportedLocales: const [Locale('zh'), Locale('en')],
        localizationsDelegates: const [
          AppLocalizationsSimple.delegate,
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        home: NoteChatScreen(service: service),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _send(WidgetTester tester, String question) async {
  await tester.enterText(find.byType(TextField), question);
  await tester.testTextInput.receiveAction(TextInputAction.send);
  await tester.pumpAndSettle();
}

Future<void> _openScope(WidgetTester tester) async {
  await tester.tap(find.byIcon(Icons.date_range_outlined));
  await tester.pumpAndSettle();
}

Future<void> _confirmScope(WidgetTester tester) async {
  await tester.tap(
    find.descendant(
      of: find.byType(SettingsDialog),
      matching: find.text('确定'),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _unmount(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      const MethodChannel('xyz.luan/audioplayers.global'),
      (_) async => null,
    );
    messenger.setMockMethodCallHandler(
      const MethodChannel('xyz.luan/audioplayers.global/events'),
      (_) async => null,
    );
    messenger.setMockMethodCallHandler(
      const MethodChannel('xyz.luan/audioplayers'),
      (call) async {
        if (call.method == 'create') {
          final id = (call.arguments as Map)['playerId'];
          messenger.setMockMethodCallHandler(
            MethodChannel('xyz.luan/audioplayers/events/$id'),
            (_) async => null,
          );
        }
        return null;
      },
    );
  });

  testWidgets('切换标签后清空旧会话，下次发送仅含新范围笔记', (tester) async {
    final service = _RecordingQa();
    await _mount(tester, service);
    await _send(tester, '第一轮问题');
    expect(service.noteIds.single, ['older', 'recent']);
    expect(find.textContaining('合成回答 1'), findsOneWidget);
    await _openScope(tester);
    await tester.tap(find.text('#work  1'));
    await _confirmScope(tester);
    expect(find.textContaining('合成回答 1'), findsNothing);
    expect(find.text('第一轮问题'), findsNothing);
    expect(find.textContaining('已读入'), findsNothing);
    await _send(tester, '第二轮问题');
    expect(service.histories.last, isEmpty);
    expect(service.noteIds.last, ['recent']);
    await _unmount(tester);
  });

  testWidgets('改变时间范围后清空旧会话', (tester) async {
    final service = _RecordingQa();
    await _mount(tester, service);
    await _send(tester, '第一轮问题');
    await _openScope(tester);
    await tester.tap(find.text('7 天'));
    await _confirmScope(tester);
    await _send(tester, '第二轮问题');
    expect(service.histories.last, isEmpty);
    expect(service.noteIds.last, ['recent']);
    await _unmount(tester);
  });

  for (final field in <(String, int, int)>[
    ('100', 2, 400),
    ('400', 100, 200),
  ]) {
    testWidgets('改变发送长度 ${field.$1} 后清空旧会话', (tester) async {
      final service = _RecordingQa();
      await _mount(tester, service);
      await _send(tester, '第一轮问题');
      await _openScope(tester);
      final input = find.byWidgetPredicate(
        (widget) => widget is TextField && widget.controller?.text == field.$1,
      );
      await tester.ensureVisible(input);
      await tester.enterText(
        input,
        '${field.$1 == '100' ? field.$2 : field.$3}',
      );
      await _confirmScope(tester);
      await _send(tester, '第二轮问题');
      expect(service.histories.last, isEmpty);
      expect(service.limits.last, (field.$2, field.$3));
      await _unmount(tester);
    });
  }

  for (final cancel in [false, true]) {
    testWidgets('${cancel ? '取消选择' : '相同范围确认'}保留当前会话', (tester) async {
      final service = _RecordingQa();
      await _mount(tester, service);
      await _send(tester, '第一轮问题');
      await _openScope(tester);
      if (cancel) {
        await tester.tap(find.text('7 天'));
        await tester.tap(
          find.descendant(
            of: find.byType(SettingsDialog),
            matching: find.text('取消'),
          ),
        );
        await tester.pumpAndSettle();
      } else {
        await _confirmScope(tester);
      }
      expect(find.textContaining('合成回答 1'), findsOneWidget);
      await _send(tester, '第二轮问题');
      expect(service.histories.last, hasLength(1));
      expect(service.histories.last.single.question, '第一轮问题');
      expect(service.noteIds.last, ['older', 'recent']);
      await _unmount(tester);
    });
  }

  testWidgets('范围弹窗沿用纸本目录：线框图标、索引标签与统一按钮', (tester) async {
    final service = _RecordingQa();
    await _mount(tester, service);
    await _openScope(tester);

    expect(find.byType(SettingsDialog), findsOneWidget);
    expect(find.byType(SettingsFilterChip), findsNWidgets(5));
    expect(find.byType(SettingsOutlineChip), findsNWidgets(2));
    expect(
      find.byKey(const ValueKey('note_chat_custom_range')),
      findsOneWidget,
    );
    expect(find.byType(SettingsInfo), findsOneWidget);
    expect(find.byType(FilledButton), findsNothing);
    expect(find.byType(OutlinedButton), findsNothing);
    expect(find.byIcon(Icons.warning_amber_rounded), findsNothing);
    expect(find.byIcon(Icons.search), findsNothing); // 搜索标签换成线框图标

    // 弹层关闭只放弃草稿，不能把选中项写回页面。
    await tester.tap(find.text('7 天'));
    await tester.tap(
      find.descendant(
        of: find.byType(SettingsDialog),
        matching: find.text('取消'),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(SettingsDialog), findsNothing);
    expect(find.text('全部时间'), findsOneWidget);
    await _unmount(tester);
  });

  testWidgets('自选时间沿用纸本目录日历，确认后只发送区间内笔记', (tester) async {
    final service = _RecordingQa();
    await _mount(tester, service);
    await _openScope(tester);

    await tester.tap(find.byKey(const ValueKey('note_chat_custom_range')));
    await tester.pumpAndSettle();

    expect(find.text('选择笔记日期范围'), findsOneWidget);
    expect(find.text('开始日期'), findsOneWidget);
    expect(find.text('结束日期'), findsOneWidget);

    final today = DateTime.now();
    final todayDay = DateTime(today.year, today.month, today.day);
    final previousMonth = DateTime(today.year, today.month - 1);
    final start = DateTime(previousMonth.year, previousMonth.month);
    final end = todayDay;
    String key(DateTime day) =>
        '${day.year}-${day.month.toString().padLeft(2, '0')}-'
        '${day.day.toString().padLeft(2, '0')}';
    String label(DateTime day) =>
        '${day.year}.${day.month.toString().padLeft(2, '0')}.'
        '${day.day.toString().padLeft(2, '0')}';

    await tester.tap(
      find.byKey(const ValueKey('settings-date-range-prev-month')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(ValueKey('settings-date-day-${key(start)}')));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('settings-date-range-next-month')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(ValueKey('settings-date-day-${key(end)}')));
    await tester.pumpAndSettle();

    final dateDialog = find.byType(SettingsDialog).last;
    await tester.tap(
      find.descendant(of: dateDialog, matching: find.text('确定')),
    );
    await tester.pumpAndSettle();

    final days = end.difference(start).inDays + 1;
    expect(find.text('${label(start)} – ${label(end)}'), findsOneWidget);
    expect(find.text('共 $days 天'), findsOneWidget);

    await _confirmScope(tester);
    await _send(tester, '只问自选区间');
    expect(service.noteIds.last, ['recent']);
    await _unmount(tester);
  });

  testWidgets('标签栏始终保留，搜索后仍可选中标签并用于发送', (tester) async {
    final service = _RecordingQa();
    await _mount(tester, service);
    await _openScope(tester);

    expect(find.text('搜索标签'), findsOneWidget);
    expect(find.text('#work  1'), findsOneWidget);
    expect(find.text('#private  1'), findsOneWidget);

    final tagSearch = find.byWidgetPredicate(
      (widget) =>
          widget is TextField && widget.decoration?.hintText == '输入标签名筛选',
    );
    await tester.enterText(tagSearch, 'wor');
    await tester.pump();
    expect(find.text('#work  1'), findsOneWidget);
    expect(find.text('#private  1'), findsNothing);

    await tester.tap(find.text('#work  1'));
    await tester.pump();
    expect(
      tester
          .widget<SettingsOutlineChip>(
            find.byWidgetPredicate(
              (widget) =>
                  widget is SettingsOutlineChip && widget.label == '#work  1',
            ),
          )
          .selected,
      isTrue,
    );
    expect(find.text('已选 1 个'), findsOneWidget);

    await tester.enterText(tagSearch, 'zzz');
    await tester.pump();
    expect(find.text('没有匹配的标签'), findsOneWidget);
    expect(find.text('已选 1 个'), findsOneWidget);

    await tester.enterText(tagSearch, '');
    await tester.pump();
    expect(
      tester
          .widget<SettingsOutlineChip>(
            find.byWidgetPredicate(
              (widget) =>
                  widget is SettingsOutlineChip && widget.label == '#work  1',
            ),
          )
          .selected,
      isTrue,
    );

    await _confirmScope(tester);
    await _send(tester, '只问工作标签');
    expect(service.noteIds.last, ['recent']);
    expect(find.text('work'), findsOneWidget);
    await _unmount(tester);
  });

  testWidgets('没有标签时标签栏仍在，并提示如何开始使用', (tester) async {
    final service = _RecordingQa();
    await _mount(
      tester,
      service,
      provider: _ScopeProvider(
        samples: [
          Note(
            id: 'plain',
            content: '一条没有标签的普通笔记',
            createdAt: DateTime.now(),
            updatedAt: DateTime.now(),
          ),
        ],
      ),
    );
    await _openScope(tester);

    expect(find.text('搜索标签'), findsOneWidget);
    expect(find.text('没有匹配的标签'), findsNothing);
    expect(find.text('还没有标签，给笔记加上 #标签 后就能按标签筛选'), findsOneWidget);
    expect(find.text('#private  1'), findsNothing);
    await _unmount(tester);
  });

  testWidgets('发送尚未结束时禁止切换范围', (tester) async {
    final service = _RecordingQa()..pending = Completer<void>();
    await _mount(tester, service);
    await tester.enterText(find.byType(TextField), '等待中的问题');
    await tester.testTextInput.receiveAction(TextInputAction.send);
    await tester.pump();
    final button = tester.widget<TextButton>(
      find.ancestor(
        of: find.byIcon(Icons.date_range_outlined),
        matching: find.byType(TextButton),
      ),
    );
    expect(button.onPressed, isNull);
    service.pending!.complete();
    await tester.pumpAndSettle();
    await _unmount(tester);
  });

  testWidgets('加载笔记期间开始发送时不打开范围弹窗', (tester) async {
    final snapshotReady = Completer<void>();
    final service = _RecordingQa()..pending = Completer<void>();
    await _mount(
      tester,
      service,
      provider: _ScopeProvider(snapshotReady: snapshotReady.future),
    );
    await tester.tap(find.byIcon(Icons.date_range_outlined));
    await tester.pump();
    await tester.enterText(find.byType(TextField), '加载期间提问');
    await tester.testTextInput.receiveAction(TextInputAction.send);
    snapshotReady.complete();
    await tester.pump();
    await tester.pump();
    expect(service.histories, hasLength(1));
    expect(find.text('选择发送范围'), findsNothing);
    service.pending!.complete();
    await tester.pumpAndSettle();
    await _unmount(tester);
  });

  testWidgets('超过发送上限时，空态提示展示实际提交条数与总量', (tester) async {
    const cap = NotesContextBuilder.defaultMaxNotes;
    const total = cap + 5;
    final notes = List<Note>.generate(
      total,
      (i) => Note(
        id: 'n-$i',
        content: '笔记内容 $i',
        createdAt: DateTime(2026, 6).subtract(Duration(hours: i)),
        updatedAt: DateTime(2026, 6).subtract(Duration(hours: i)),
      ),
    );
    final service = _RecordingQa();
    await _mount(tester, service, provider: _ScopeProvider(samples: notes));
    await tester.pumpAndSettle();

    expect(
      find.text(
        '会把本机 $cap 条笔记（共 $total 条，上限 $cap 条，不含图片）'
        '作为资料交给 AI，回答只依据这些内容。',
      ),
      findsOneWidget,
    );
    await _unmount(tester);
  });
}
