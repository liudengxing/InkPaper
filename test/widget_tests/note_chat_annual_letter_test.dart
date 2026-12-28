import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/l10n/app_localizations_simple.dart';
import 'package:inkpaper/models/app_config_model.dart';
import 'package:inkpaper/models/note_model.dart';
import 'package:inkpaper/providers/app_provider.dart';
import 'package:inkpaper/screens/note_chat_screen.dart';
import 'package:inkpaper/services/notes_qa_service.dart';
import 'package:provider/provider.dart';

class _LetterProvider extends AppProvider {
  _LetterProvider({
    required this.samples,
    required AppConfig config,
  }) : _config = config;

  final List<Note> samples;
  final AppConfig _config;
  final List<String> createdContents = <String>[];

  @override
  AppConfig get appConfig => _config;

  @override
  Future<List<Note>> loadAllNotesSnapshot() async => samples;

  @override
  Future<Note> createNote(
    String content, {
    DateTime? createdAt,
    DateTime? updatedAt,
  }) async {
    final trimmed = content.trimRight();
    createdContents.add(trimmed);
    final now = createdAt ?? DateTime(2026, 12, 28);
    return Note(
      id: 'created_${createdContents.length}',
      content: trimmed,
      createdAt: now,
      updatedAt: updatedAt ?? now,
    );
  }
}

class _FakeLetterQaService extends NotesQaService {
  final List<List<String>> receivedNoteIds = <List<String>>[];
  final List<String> receivedQuestions = <String>[];
  int? receivedYear;
  String? receivedScopeLabel;
  bool? receivedIsFullYear;
  bool? receivedExcludeWeReadSync;
  int? receivedMaxNotes;
  int? receivedPerNoteLimit;

  @override
  Future<QaAnswer> writeAnnualLetter({
    required AppConfig config,
    required List<Note> notes,
    required List<QaTurn> history,
    required String question,
    int? year,
    String? scopeLabel,
    bool isFullYear = true,
    bool excludeWeReadSync = true,
    int? maxNotes,
    int? perNoteLimit,
  }) async {
    receivedNoteIds.add(notes.map((n) => n.id).toList());
    receivedQuestions.add(question);
    receivedYear = year ?? NotesQaService.resolveAnnualLetterYear();
    receivedScopeLabel = scopeLabel;
    receivedIsFullYear = isFullYear;
    receivedExcludeWeReadSync = excludeWeReadSync;
    receivedMaxNotes = maxNotes;
    receivedPerNoteLimit = perNoteLimit;
    return QaAnswer(
      answer: '这是一封写给你的 2026 年测试回信。',
      context: NotesQaService.buildAnnualLetterContext(
        notes,
        excludeWeReadSync: excludeWeReadSync,
      ),
    );
  }
}

Future<void> _mountAnnualLetter(
  WidgetTester tester, {
  required _FakeLetterQaService service,
  required _LetterProvider provider,
  Future<bool> Function(String fileName, String content)?
      onExportAnnualLetterFile,
}) async {
  tester.view.physicalSize = const Size(1000, 1800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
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
        home: NoteChatScreen(
          service: service,
          annualLetterMode: true,
          onExportAnnualLetterFile: onExportAnnualLetterFile,
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  final sampleNotes = <Note>[
    Note(
      id: 'y2025',
      content: '2025 年年底的一条旧记录，用于验证默认不会混入 2026 年终信。',
      createdAt: DateTime(2025, 12, 20),
      updatedAt: DateTime(2025, 12, 20),
    ),
    Note(
      id: 'y2026_q1',
      content: '2026 年春天开始坚持每周跑步三次，感觉整个人的精力变稳了。',
      createdAt: DateTime(2026, 3, 12),
      updatedAt: DateTime(2026, 3, 12),
    ),
    Note(
      id: 'y2026_q4',
      content: '2026 年冬天把 InkPaper 的桌面端和同步都打磨完了，很踏实。',
      createdAt: DateTime(2026, 12, 18),
      updatedAt: DateTime(2026, 12, 18),
    ),
  ];

  testWidgets('configured AI sends annual letter scoped to 2026 notes',
      (tester) async {
    final service = _FakeLetterQaService();
    final provider = _LetterProvider(
      samples: sampleNotes,
      config: AppConfig(
        aiEnabled: true,
        aiApiUrl: 'https://api.deepseek.com/v1',
        aiApiKey: 'sk-test-123',
        aiApiPreset: AppConfig.AI_PRESET_CUSTOM,
      ),
    );

    await _mountAnnualLetter(tester, service: service, provider: provider);

    expect(find.text('2026 的一封信'), findsOneWidget);
    expect(find.text('这一年，你的笔记能告诉你什么？'), findsOneWidget);
    expect(find.text('2026 全年'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('annual_letter_start')));
    await tester.pumpAndSettle();

    expect(service.receivedYear, 2026);
    expect(service.receivedMaxNotes, 500);
    expect(service.receivedPerNoteLimit, 400);
    expect(service.receivedExcludeWeReadSync, isTrue);
    expect(service.receivedNoteIds, [
      ['y2026_q1', 'y2026_q4'],
    ]);
    expect(
      service.receivedQuestions.single,
      NotesQaService.annualLetterUserPrompt,
    );
    expect(find.text('这是一封写给你的 2026 年测试回信。'), findsOneWidget);
  });

  testWidgets(
      'unconfigured AI exports txt file with 2026 non-WeRead notes only',
      (tester) async {
    String? exportedFileName;
    String? exportedContent;
    final notesWithWeRead = <Note>[
      ...sampleNotes,
      Note(
        id: 'local_wr_bm_101',
        content: '微信读书同步过来的划线内容，默认不应进入年终来信。',
        createdAt: DateTime(2026, 7, 10),
        updatedAt: DateTime(2026, 7, 10),
      ),
      Note(
        id: 'wr_tagged_note',
        content: '带微信读书标签的导入摘录，默认也不应进入年终来信。',
        createdAt: DateTime(2026, 8, 12),
        updatedAt: DateTime(2026, 8, 12),
        tags: const ['微信读书'],
      ),
    ];

    final service = _FakeLetterQaService();
    final provider = _LetterProvider(
      samples: notesWithWeRead,
      config: AppConfig(aiApiPreset: AppConfig.AI_PRESET_CUSTOM),
    );

    await _mountAnnualLetter(
      tester,
      service: service,
      provider: provider,
      onExportAnnualLetterFile: (fileName, content) async {
        exportedFileName = fileName;
        exportedContent = content;
        return true;
      },
    );

    expect(find.byKey(const ValueKey('annual_letter_start')), findsNothing);
    expect(
      find.byKey(const ValueKey('annual_letter_export_external')),
      findsOneWidget,
    );

    await tester
        .tap(find.byKey(const ValueKey('annual_letter_export_external')));
    await tester.pumpAndSettle();

    expect(exportedFileName, 'InkPaper-2026年终来信.txt');
    expect(exportedContent, isNotNull);
    expect(exportedContent, contains('2026年快要结束了，请给我写一封信吧'));
    expect(exportedContent, contains('我们已经认识了很久，这一年里，你也见过许多不同状态下的我'));
    expect(exportedContent, contains('至于写什么、怎么写、写多长，都由你决定'));
    expect(exportedContent, contains('我想读一封真正写给我的、属于2026年的信'));
    expect(exportedContent, contains('2026 年春天开始坚持每周跑步三次'));
    expect(exportedContent, contains('2026 年冬天把 InkPaper 的桌面端'));
    expect(exportedContent, isNot(contains('2025 年年底的一条旧记录')));
    expect(exportedContent, isNot(contains('微信读书同步过来的划线内容')));
    expect(exportedContent, isNot(contains('带微信读书标签的导入摘录')));
  });

  test('buildAnnualLetterContext excludes WeRead sync by default', () {
    final weReadOnly = <Note>[
      Note(
        id: 'local_wr_bm_1',
        content: '微信读书同步划线一条，用于验证即使只剩它也会默认排除。',
        createdAt: DateTime(2026, 5, 2),
        updatedAt: DateTime(2026, 5, 2),
      ),
      Note(
        id: 'book_tag',
        content: '带有微信读书标签的同步内容，同样应当默认排除。',
        createdAt: DateTime(2026, 6),
        updatedAt: DateTime(2026, 6),
        tags: const ['微信读书'],
      ),
    ];

    expect(
      NotesQaService.buildAnnualLetterContext(weReadOnly).noteCount,
      0,
    );
    expect(
      NotesQaService.buildAnnualLetterContext(
        weReadOnly,
        excludeWeReadSync: false,
      ).noteCount,
      2,
    );
  });

  test('buildAnnualLetterContext falls back for non-WeRead excluded tags', () {
    final readingOnly = <Note>[
      Note(
        id: 'book1',
        content: '今年读完的一本好书，让我重新思考了长期主义与耐心。',
        createdAt: DateTime(2026, 6),
        updatedAt: DateTime(2026, 6),
        tags: const ['阅读记录'],
      ),
    ];

    final ctx = NotesQaService.buildAnnualLetterContext(readingOnly);
    expect(ctx.noteCount, 1);
    final externalPrompt = NotesQaService.buildExternalAnnualLetterPrompt(ctx);
    expect(externalPrompt, contains('长期主义与耐心'));
    expect(externalPrompt, contains('2026-06-01'));
  });

  testWidgets('range dialog toggle can re-include WeRead synced notes',
      (tester) async {
    final notesWithWeRead = <Note>[
      ...sampleNotes,
      Note(
        id: 'local_wr_rv_99',
        content: '这是一条来自微信读书同步的想法，开关关闭后会被纳入。',
        createdAt: DateTime(2026, 9, 15),
        updatedAt: DateTime(2026, 9, 15),
      ),
    ];
    final service = _FakeLetterQaService();
    final provider = _LetterProvider(
      samples: notesWithWeRead,
      config: AppConfig(
        aiEnabled: true,
        aiApiUrl: 'https://api.deepseek.com/v1',
        aiApiKey: 'sk-test-123',
        aiApiPreset: AppConfig.AI_PRESET_CUSTOM,
      ),
    );

    await _mountAnnualLetter(tester, service: service, provider: provider);

    await tester.tap(find.text('2026 全年'));
    await tester.pumpAndSettle();

    final toggle =
        find.byKey(const ValueKey('annual_letter_exclude_weread_switch'));
    expect(toggle, findsOneWidget);
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    await tester.tap(find.text('确定'));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('annual_letter_start')));
    await tester.pumpAndSettle();

    expect(service.receivedExcludeWeReadSync, isFalse);
    expect(service.receivedNoteIds.single, contains('local_wr_rv_99'));
  });

  test('buildAnnualLetterUserPrompt adapts wording for non-full-year scope',
      () {
    expect(
      NotesQaService.buildAnnualLetterUserPrompt(),
      NotesQaService.annualLetterUserPrompt,
    );
    final allTimePrompt = NotesQaService.buildAnnualLetterUserPrompt(
      scopeLabel: '全部时间',
      isFullYear: false,
    );
    expect(allTimePrompt, contains('全部时间'));
    expect(allTimePrompt, contains('回望这些记录写这封信'));
  });

  testWidgets('range dialog shows and highlights 2026 full-year chip',
      (tester) async {
    final service = _FakeLetterQaService();
    final provider = _LetterProvider(
      samples: sampleNotes,
      config: AppConfig(
        aiEnabled: true,
        aiApiUrl: 'https://api.deepseek.com/v1',
        aiApiKey: 'sk-test-123',
        aiApiPreset: AppConfig.AI_PRESET_CUSTOM,
      ),
    );

    await _mountAnnualLetter(tester, service: service, provider: provider);

    await tester.tap(find.text('2026 全年'));
    await tester.pumpAndSettle();

    expect(find.text('选择发送范围'), findsOneWidget);
    expect(find.text('2026 全年'), findsWidgets);

    // Switch away to 「全部」, then back to 「2026 全年」.
    await tester.tap(find.text('全部'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('2026 全年').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('确定'));
    await tester.pumpAndSettle();

    expect(find.text('2026 全年'), findsOneWidget);
  });

  testWidgets(
      'empty 2026 notes with older notes prompts switch to all time first',
      (tester) async {
    final service = _FakeLetterQaService();
    final provider = _LetterProvider(
      samples: <Note>[sampleNotes.first], // only 2025 note
      config: AppConfig(
        aiEnabled: true,
        aiApiUrl: 'https://api.deepseek.com/v1',
        aiApiKey: 'sk-test-123',
        aiApiPreset: AppConfig.AI_PRESET_CUSTOM,
      ),
    );

    await _mountAnnualLetter(tester, service: service, provider: provider);

    expect(find.byKey(const ValueKey('annual_letter_start')), findsNothing);
    expect(
      find.byKey(const ValueKey('annual_letter_switch_all_time')),
      findsOneWidget,
    );

    await tester
        .tap(find.byKey(const ValueKey('annual_letter_switch_all_time')));
    await tester.pumpAndSettle();

    expect(find.text('全部时间'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('annual_letter_start')));
    await tester.pumpAndSettle();

    expect(service.receivedNoteIds, [
      ['y2025'],
    ]);
    expect(service.receivedIsFullYear, isFalse);
    expect(service.receivedScopeLabel, '全部时间');
    expect(service.receivedQuestions.single, contains('全部时间'));
  });

  testWidgets(
      'saving annual letter creates tagged note and prevents duplicates',
      (tester) async {
    final service = _FakeLetterQaService();
    final provider = _LetterProvider(
      samples: sampleNotes,
      config: AppConfig(
        aiEnabled: true,
        aiApiUrl: 'https://api.deepseek.com/v1',
        aiApiKey: 'sk-test-123',
        aiApiPreset: AppConfig.AI_PRESET_CUSTOM,
      ),
    );

    await _mountAnnualLetter(tester, service: service, provider: provider);

    await tester.tap(find.byKey(const ValueKey('annual_letter_start')));
    await tester.pumpAndSettle();

    final saveBtn = find.byKey(const ValueKey('annual_letter_save_note_1'));
    expect(saveBtn, findsOneWidget);
    expect(find.text('存为笔记'), findsOneWidget);

    await tester.tap(saveBtn);
    await tester.pumpAndSettle();

    expect(provider.createdContents, hasLength(1));
    expect(provider.createdContents.single, contains('这是一封写给你的 2026 年测试回信。'));
    expect(provider.createdContents.single, contains('#2026年终来信'));
    expect(find.text('已存为笔记'), findsOneWidget);

    // Second tap is disabled / no-op.
    await tester.tap(saveBtn);
    await tester.pumpAndSettle();
    expect(provider.createdContents, hasLength(1));
  });

  testWidgets('hides floating DeepSeek whale overlay in annual letter mode',
      (tester) async {
    final service = _FakeLetterQaService();
    final provider = _LetterProvider(
      samples: sampleNotes,
      config: AppConfig(
        aiEnabled: true,
        aiApiUrl: 'https://api.deepseek.com/v1',
        aiApiKey: 'sk-test-123',
      ),
    );

    await _mountAnnualLetter(tester, service: service, provider: provider);

    expect(
      find.text('求你不要再嘲笑这些回复了，这是我花好多 token 想的...'),
      findsNothing,
    );
  });

  test('seasonal window and dynamic year resolve accurately', () {
    expect(
      NotesQaService.isInAnnualLetterSeason(DateTime(2026, 12, 14)),
      isFalse,
    );
    expect(
      NotesQaService.isInAnnualLetterSeason(DateTime(2026, 12, 15)),
      isTrue,
    );
    expect(
      NotesQaService.isInAnnualLetterSeason(DateTime(2026, 12, 28)),
      isTrue,
    );
    expect(NotesQaService.isInAnnualLetterSeason(DateTime(2027)), isTrue);
    expect(
      NotesQaService.isInAnnualLetterSeason(DateTime(2027, 1, 15)),
      isTrue,
    );
    expect(
      NotesQaService.isInAnnualLetterSeason(DateTime(2027, 1, 16)),
      isFalse,
    );
    expect(NotesQaService.isInAnnualLetterSeason(DateTime(2026, 6)), isFalse);

    expect(
      NotesQaService.resolveAnnualLetterYear(DateTime(2026, 12, 15)),
      2026,
    );
    expect(NotesQaService.resolveAnnualLetterYear(DateTime(2027)), 2026);
    expect(NotesQaService.resolveAnnualLetterYear(DateTime(2027, 1, 15)), 2026);
    expect(
      NotesQaService.resolveAnnualLetterYear(DateTime(2027, 12, 20)),
      2027,
    );

    final autoConfig = AppConfig();
    expect(
      autoConfig.isAnnualLetterEntryVisible(DateTime(2026, 12, 15)),
      isTrue,
    );
    expect(autoConfig.isAnnualLetterEntryVisible(DateTime(2026, 6)), isFalse);

    final forcedOn = AppConfig(annualLetterEntryOverride: true);
    expect(forcedOn.isAnnualLetterEntryVisible(DateTime(2026, 6)), isTrue);

    final forcedOff = AppConfig(annualLetterEntryOverride: false);
    expect(
      forcedOff.isAnnualLetterEntryVisible(DateTime(2026, 12, 28)),
      isFalse,
    );
  });

  testWidgets(
      'range dialog hides tags and landing page shows capped/total count',
      (tester) async {
    final threeNotes2026 = <Note>[
      Note(
        id: 'n1',
        content: '第一条足够长的 2026 年测试笔记内容。',
        createdAt: DateTime(2026, 2, 10),
        updatedAt: DateTime(2026, 2, 10),
      ),
      Note(
        id: 'n2',
        content: '第二条足够长的 2026 年测试笔记内容。',
        createdAt: DateTime(2026, 6, 10),
        updatedAt: DateTime(2026, 6, 10),
      ),
      Note(
        id: 'n3',
        content: '第三条足够长的 2026 年测试笔记内容。',
        createdAt: DateTime(2026, 11, 10),
        updatedAt: DateTime(2026, 11, 10),
      ),
    ];
    final service = _FakeLetterQaService();
    final provider = _LetterProvider(
      samples: threeNotes2026,
      config: AppConfig(
        aiEnabled: true,
        aiApiUrl: 'https://api.deepseek.com/v1',
        aiApiKey: 'sk-test-123',
        aiApiPreset: AppConfig.AI_PRESET_CUSTOM,
      ),
    );

    await _mountAnnualLetter(tester, service: service, provider: provider);

    await tester.tap(find.text('2026 全年'));
    await tester.pumpAndSettle();

    // Tag section must be hidden in annual letter mode.
    expect(find.text('标签（可多选，不选=不限）'), findsNothing);
    expect(find.text('搜索标签'), findsNothing);

    // Lower maxNotes to 2 and confirm -> landing page shows selected + total.
    final dialogFields = find.descendant(
      of: find.byType(Dialog),
      matching: find.byType(TextField),
    );
    await tester.enterText(dialogFields.first, '2');
    await tester.tap(find.text('确定'));
    await tester.pumpAndSettle();

    expect(find.textContaining('2 条笔记（共 3 条，上限 2 条'), findsOneWidget);
  });
}
