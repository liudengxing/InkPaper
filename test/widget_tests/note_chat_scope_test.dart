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
import 'package:provider/provider.dart';

class _ScopeProvider extends AppProvider {
  _ScopeProvider({this.snapshotReady});

  final Future<void>? snapshotReady;
  final samples = <Note>[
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
  await tester.tap(find.widgetWithText(FilledButton, '确定'));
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
    await tester.tap(find.text('7天内'));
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
        await tester.tap(find.text('7天内'));
        await tester.tap(find.widgetWithText(OutlinedButton, '取消'));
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
}
