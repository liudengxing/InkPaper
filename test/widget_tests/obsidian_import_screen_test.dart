// ============================================================
// OBS-03 · 「从 Obsidian 导入」页面
//
// 页面只依赖契约（prepare/commit/rebind/retry）、目录会话和暂存快照读取器，
// 这里全部注入假实现：不碰真实 SAF、不碰真实 vault、不写库。
//
// 重点不是「按钮能点」，而是几条容易回退的约定：
// 1. 读取失败的空占位草稿与缺图草稿**不能**被页面二次过滤，重试范围靠它们的身份；
// 2. 补图重试只提交失败子集，空集合不扩成全库，指纹变化要求重新预览；
// 3. 迟到结果按世代丢弃，导入中拦返回与重复提交，快照读者归零才释放会话；
// 4. 零新增不刷新已浏览窗口。
// ============================================================

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/l10n/app_localizations_simple.dart';
import 'package:inkpaper/models/obsidian_import_models.dart';
import 'package:inkpaper/screens/obsidian_import_screen.dart';
import 'package:inkpaper/services/obsidian_import_contract.dart';
import 'package:inkpaper/services/obsidian_staging_reader.dart';
import 'package:inkpaper/services/obsidian_vault_directory_service.dart' as saf;
import 'package:inkpaper/widgets/settings_kit.dart';

/// 页面拿到的来源；sourceId 固定，测试不依赖生成的 ID。
final ObsidianImportSource _source =
    ObsidianImportSource(sourceId: 'obsidian-1', displayName: '我的 Vault');

String _sourceKey(String path) => 'obsidian-1|$path';

ObsidianRelativePath _rel(String path) =>
    ObsidianRelativePath.fromScannedPath(path);

saf.ObsidianVaultSnapshot _safSnapshot(
  String root, {
  String sessionId = 'session-1',
}) =>
    saf.ObsidianVaultSnapshot(
      sessionId: sessionId,
      localRootPath: root,
      persisted: true,
      scannedNotes: 3,
      scannedImages: 1,
      skippedFiles: 2,
      copiedBytes: 4096,
    );

ObsidianVaultSnapshot _snapshot(
  List<(String path, String fingerprint)> files, {
  String root = 'root-2',
}) =>
    ObsidianVaultSnapshot(
      sourceId: 'obsidian-1',
      rootPath: root,
      files: [
        for (final file in files)
          ObsidianVaultFile.infer(
            relativePath: _rel(file.$1),
            fingerprint: file.$2,
            sizeInBytes: 10,
          ),
      ],
      capturedAt: DateTime(2026, 12, 6),
    );

ObsidianImportDiagnostic _error(
  String path,
  ObsidianDiagnosticCode code,
  String message,
) =>
    ObsidianImportDiagnostic(
      code: code,
      message: message,
      severity: ObsidianDiagnosticSeverity.error,
      sourceKey: _sourceKey(path),
      relativePath: _rel(path),
    );

ObsidianImportDiagnostic _warning(
  String path,
  ObsidianDiagnosticCode code,
  String message,
) =>
    ObsidianImportDiagnostic(
      code: code,
      message: message,
      sourceKey: _sourceKey(path),
      relativePath: _rel(path),
    );

ObsidianNoteDraft _draft(
  String path, {
  required String content,
  String fingerprint = 'fp-same',
  DateTime? createdAt,
  List<ObsidianImportDiagnostic> diagnostics = const [],
}) =>
    ObsidianNoteDraft(
      identity: ObsidianNoteIdentity(
        sourceId: 'obsidian-1',
        relativePath: _rel(path),
      ),
      title: path.split('/').last.replaceAll('.md', ''),
      content: content,
      rawMarkdown: content,
      frontmatter: const ObsidianFrontmatter.absent(),
      fileFingerprint: fingerprint,
      createdAt: createdAt,
      diagnostics: diagnostics,
    );

ObsidianImportPlan _plan(
  List<ObsidianNoteDraft> drafts, {
  List<ObsidianImportDiagnostic> diagnostics = const [],
  List<ObsidianDuplicateCandidate> duplicates = const [],
}) =>
    ObsidianImportPlan(
      planId: 'plan-1',
      source: _source,
      snapshotRoot: 'root-1',
      drafts: drafts,
      duplicates: duplicates,
      diagnostics: diagnostics,
    );

ObsidianImportSummary _summary({
  ObsidianImportOutcome outcome = ObsidianImportOutcome.completed,
  int imported = 0,
  int skipped = 0,
  int failed = 0,
  int missingImages = 0,
  List<String> failedKeys = const [],
  List<String> requiresPreview = const [],
  List<ObsidianImportDiagnostic> diagnostics = const [],
}) =>
    ObsidianImportSummary(
      outcome: outcome,
      importedNotes: imported,
      skippedDuplicates: skipped,
      failedNotes: failed,
      missingImages: missingImages,
      failedSourceKeys: failedKeys,
      requiresPreviewSourceKeys: requiresPreview,
      diagnostics: diagnostics,
    );

class _FakeVaultService implements saf.ObsidianVaultSessionService {
  int pickCalls = 0;
  int refreshCalls = 0;
  final List<String> releases = <String>[];
  Completer<saf.ObsidianVaultSnapshot?>? pickGate;

  /// 依次返回的目录会话；用完后回落到 session-1。
  final List<saf.ObsidianVaultSnapshot> pickQueue =
      <saf.ObsidianVaultSnapshot>[];
  saf.ObsidianVaultSnapshot refreshResult = _safSnapshot('root-2');

  /// 可替换的刷新行为（模拟授权被撤销）。
  Future<saf.ObsidianVaultSnapshot> Function(String sessionId)? onRefresh;

  @override
  Future<saf.ObsidianVaultSnapshot?> pickVault() async {
    pickCalls += 1;
    if (pickGate != null) {
      return pickGate!.future;
    }
    if (pickQueue.isNotEmpty) {
      return pickQueue.removeAt(0);
    }
    return _safSnapshot('root-1');
  }

  @override
  Future<saf.ObsidianVaultSnapshot> refreshVault(String sessionId) async {
    refreshCalls += 1;
    final handler = onRefresh;
    if (handler != null) {
      return handler(sessionId);
    }
    return refreshResult;
  }

  @override
  Future<void> releaseVault(String sessionId) async {
    releases.add(sessionId);
  }
}

class _FakeRegistry implements ObsidianSourceRegistry {
  final Map<String, ObsidianImportSource> sources = {};
  final Map<String, ObsidianImportBinding> bindings = {};
  int registerCalls = 0;
  int listCalls = 0;
  int removeCalls = 0;

  /// 可控的来源列表响应，用来摆出「列表迟到」的窗口。
  Completer<List<ObsidianImportSource>>? listGate;

  /// 非空时 list 抛出该异常，用来摆出来源读取失败。
  Exception? listError;

  @override
  Future<ObsidianImportSource> register({
    required String sourceId,
    String displayName = '',
  }) async {
    registerCalls += 1;
    final source =
        ObsidianImportSource(sourceId: sourceId, displayName: displayName);
    sources[sourceId] = source;
    return source;
  }

  @override
  Future<ObsidianImportSource?> find(String sourceId) async =>
      sources[sourceId];

  @override
  Future<List<ObsidianImportSource>> list() async {
    listCalls += 1;
    final error = listError;
    if (error != null) {
      throw error;
    }
    final gate = listGate;
    if (gate != null) {
      return gate.future;
    }
    return sources.values.toList();
  }

  @override
  Future<void> remove(String sourceId) async {
    removeCalls += 1;
    sources.remove(sourceId);
  }

  @override
  Future<ObsidianImportBinding?> bindingFor(String sourceKey) async =>
      bindings[sourceKey];

  @override
  Future<List<ObsidianImportBinding>> bindingsForSource(
    String sourceId,
  ) async =>
      [
        for (final binding in bindings.values)
          if (binding.sourceId == sourceId) binding,
      ];

  @override
  Future<void> saveBinding(ObsidianImportBinding binding) async {
    bindings[binding.sourceKey] = binding;
  }
}

class _FakeImportService implements ObsidianImportService {
  final List<ObsidianPrepareRequest> prepareCalls = [];
  final List<ObsidianCommitRequest> commitCalls = [];

  Completer<ObsidianImportPlan>? prepareGate;
  Completer<ObsidianImportSummary>? commitGate;

  ObsidianImportPlan Function(ObsidianPrepareRequest request)? planFor;
  ObsidianImportSummary Function(ObsidianCommitRequest request)? summaryFor;

  @override
  Future<ObsidianImportPlan> prepare(ObsidianPrepareRequest request) async {
    prepareCalls.add(request);
    if (prepareGate != null) {
      return prepareGate!.future;
    }
    return planFor!(request);
  }

  @override
  Future<ObsidianImportSummary> commit(ObsidianCommitRequest request) async {
    commitCalls.add(request);
    if (commitGate != null) {
      return commitGate!.future;
    }
    return summaryFor!(request);
  }
}

/// 打开页面；[push] 为 true 时经过一层路由，便于测试返回拦截。
Future<void> _pumpScreen(
  WidgetTester tester, {
  required _FakeImportService service,
  required _FakeRegistry registry,
  required _FakeVaultService vault,
  required ObsidianStagingSnapshotReader reader,
  ObsidianImportAfterCommit? onImported,
  bool push = false,
}) async {
  tester.view.physicalSize = const Size(1200, 3200);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);

  final page = ObsidianImportScreen(
    importService: service,
    sourceRegistry: registry,
    sessionService: vault,
    snapshotReader: reader,
    onImported: onImported ?? (_) async {},
  );

  await tester.pumpWidget(
    MaterialApp(
      locale: const Locale('zh'),
      supportedLocales: const [Locale('zh'), Locale('en')],
      localizationsDelegates: const [
        AppLocalizationsSimple.delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      home: push ? _Launcher(page: page) : page,
    ),
  );

  // 首帧只建出 MaterialApp，Localizations 装载后才有页面内容。
  await tester.pumpAndSettle();
  if (push) {
    await tester.tap(find.text('打开导入页'));
    await tester.pumpAndSettle();
  }
}

class _Launcher extends StatelessWidget {
  const _Launcher({required this.page});

  final Widget page;

  @override
  Widget build(BuildContext context) => Scaffold(
        body: Center(
          child: ElevatedButton(
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(builder: (_) => page),
            ),
            child: const Text('打开导入页'),
          ),
        ),
      );
}

/// 选择目录 → 新建来源。
Future<void> _pickAndConfirmSource(WidgetTester tester) async {
  await tester.tap(find.widgetWithText(SettingsPrimaryButton, '选择文件夹'));
  await tester.pumpAndSettle();
  await tester.tap(find.widgetWithText(SettingsPrimaryButton, '确认来源'));
  await tester.pumpAndSettle();
}

/// 选择目录 → 新建来源 → 预览。
Future<void> _preview(WidgetTester tester) async {
  await _pickAndConfirmSource(tester);
  await tester.tap(find.widgetWithText(SettingsPrimaryButton, '预览导入'));
  await tester.pumpAndSettle();
}

String _statValue(WidgetTester tester, String label) {
  final row =
      find.ancestor(of: find.text(label), matching: find.byType(Row)).first;
  final values = tester
      .widgetList<Text>(find.descendant(of: row, matching: find.byType(Text)))
      .map((text) => text.data)
      .whereType<String>()
      .toList();
  return values.last;
}

void main() {
  testWidgets('预览将导入数按阻断身份去重并避开重复缺图', (tester) async {
    final service = _FakeImportService();
    final registry = _FakeRegistry();
    final vault = _FakeVaultService();

    final first = _draft('notes/first.md', content: '第一笔');
    final second = _draft('notes/second.md', content: '第二笔');
    final blocked = _draft(
      'notes/blocked.md',
      content: '正文 ![[missing.png]]',
      diagnostics: [
        _error(
          'notes/blocked.md',
          ObsidianDiagnosticCode.imageMissing,
          '图片缺失：missing.png',
        ),
        _error(
          'notes/blocked.md',
          ObsidianDiagnosticCode.fileUnreadable,
          '文件读取失败',
        ),
      ],
    );
    final duplicateMissing = _draft(
      'notes/already-here.md',
      content: '正文 ![[also-missing.png]]',
      diagnostics: [
        _error(
          'notes/already-here.md',
          ObsidianDiagnosticCode.imageMissing,
          '图片缺失：also-missing.png',
        ),
      ],
    );
    final plan = _plan(
      [first, second, blocked, duplicateMissing],
      diagnostics: [
        _error(
          'notes/blocked.md',
          ObsidianDiagnosticCode.imageMissing,
          '图片缺失：missing.png',
        ),
        _error(
          'notes/blocked.md',
          ObsidianDiagnosticCode.fileUnreadable,
          '文件读取失败',
        ),
        _error(
          'notes/already-here.md',
          ObsidianDiagnosticCode.imageMissing,
          '图片缺失：also-missing.png',
        ),
      ],
      duplicates: [
        ObsidianDuplicateCandidate(
          sourceKey: duplicateMissing.sourceKey,
          existingNoteId: 'note-existing',
          kind: ObsidianDuplicateKind.exact,
        ),
      ],
    );
    service.planFor = (_) => plan;

    await _pumpScreen(
      tester,
      service: service,
      registry: registry,
      vault: vault,
      reader: ({required sourceId, required rootPath}) async => _snapshot([
        ('notes/first.md', 'fp-same'),
        ('notes/second.md', 'fp-same'),
        ('notes/blocked.md', 'fp-same'),
        ('notes/already-here.md', 'fp-same'),
      ]),
    );
    await _preview(tester);

    expect(_statValue(tester, '将导入'), '2');
    expect(find.text('1 条记录无法导入'), findsOneWidget);
    expect(find.text('notes/already-here.md'), findsNothing);
  });

  testWidgets('全部阻断仍可提交失败摘要并进入重试', (tester) async {
    final service = _FakeImportService();
    final registry = _FakeRegistry();
    final vault = _FakeVaultService();

    final broken = _draft(
      'notes/broken.md',
      content: '',
      diagnostics: [
        _error(
          'notes/broken.md',
          ObsidianDiagnosticCode.fileUnreadable,
          '文件读取失败',
        ),
      ],
    );
    final missingImage = _draft(
      'notes/with-image.md',
      content: '正文 ![[missing.png]]',
      diagnostics: [
        _error(
          'notes/with-image.md',
          ObsidianDiagnosticCode.imageMissing,
          '图片缺失：missing.png',
        ),
      ],
    );
    final failedKeys = [
      _sourceKey('notes/broken.md'),
      _sourceKey('notes/with-image.md'),
    ];
    service.planFor = (request) => request.onlySourceKeys == null
        ? _plan(
            [broken, missingImage],
            diagnostics: [
              _error(
                'notes/broken.md',
                ObsidianDiagnosticCode.fileUnreadable,
                '文件读取失败',
              ),
              _error(
                'notes/with-image.md',
                ObsidianDiagnosticCode.imageMissing,
                '图片缺失：missing.png',
              ),
            ],
          )
        : _plan([broken, missingImage]);
    service.summaryFor = (request) => request.plan.drafts.length == 2
        ? _summary(
            outcome: ObsidianImportOutcome.failed,
            failed: 2,
            failedKeys: failedKeys,
          )
        : _summary(imported: 2);

    await _pumpScreen(
      tester,
      service: service,
      registry: registry,
      vault: vault,
      reader: ({required sourceId, required rootPath}) async => _snapshot([
        ('notes/broken.md', 'fp-same'),
        ('notes/with-image.md', 'fp-same'),
      ]),
    );
    await _preview(tester);

    expect(_statValue(tester, '将导入'), '0');
    final importButton = tester.widget<SettingsPrimaryButton>(
      find.widgetWithText(SettingsPrimaryButton, '开始导入'),
    );
    expect(importButton.onPressed, isNotNull);

    await tester.tap(find.widgetWithText(SettingsPrimaryButton, '开始导入'));
    await tester.pumpAndSettle();

    expect(service.commitCalls, hasLength(1));
    expect(find.text('导入失败'), findsOneWidget);
    expect(
      find.widgetWithText(SettingsSecondaryButton, '重试失败项'),
      findsOneWidget,
    );

    await tester.tap(find.widgetWithText(SettingsSecondaryButton, '重试失败项'));
    await tester.pumpAndSettle();

    expect(vault.refreshCalls, 1);
    expect(service.prepareCalls, hasLength(2));
    expect(service.prepareCalls.last.onlySourceKeys, failedKeys.toSet());
    expect(service.commitCalls, hasLength(2));
  });

  testWidgets('预览保留读取失败占位与缺图草稿，提交不被页面二次过滤', (tester) async {
    final service = _FakeImportService();
    final registry = _FakeRegistry();
    final vault = _FakeVaultService();

    final broken = _draft(
      'notes/broken.md',
      content: '',
      diagnostics: [
        _error(
          'notes/broken.md',
          ObsidianDiagnosticCode.fileUnreadable,
          '文件读取失败',
        ),
      ],
    );
    final missingImage = _draft(
      'notes/with-image.md',
      content: '正文 ![[missing.png]]',
      diagnostics: [
        _error(
          'notes/with-image.md',
          ObsidianDiagnosticCode.imageMissing,
          '图片缺失：missing.png',
        ),
      ],
    );
    final good = _draft(
      'notes/a.md',
      content: '正常笔记',
      createdAt: DateTime(2026, 12),
    );
    final plan = _plan(
      [broken, good, missingImage],
      diagnostics: [
        _error(
          'notes/broken.md',
          ObsidianDiagnosticCode.fileUnreadable,
          '文件读取失败',
        ),
        _error(
          'notes/with-image.md',
          ObsidianDiagnosticCode.imageMissing,
          '图片缺失：missing.png',
        ),
      ],
    );
    service.planFor = (_) => plan;
    service.summaryFor = (_) => _summary(
          outcome: ObsidianImportOutcome.partial,
          imported: 1,
          failed: 2,
          failedKeys: [
            _sourceKey('notes/broken.md'),
            _sourceKey('notes/with-image.md'),
          ],
        );

    await _pumpScreen(
      tester,
      service: service,
      registry: registry,
      vault: vault,
      reader: ({required sourceId, required rootPath}) async =>
          _snapshot([('notes/a.md', 'fp-same')]),
    );
    await _preview(tester);

    // 三条草稿都在计划里：空占位和缺图没有被页面过滤掉。
    expect(find.text('识别笔记'), findsOneWidget);
    expect(find.text('3'), findsWidgets);
    // 一条笔记只列一行：broken.md 的诊断同时挂在计划层与草稿层，若按「码 + 身份」
    // 去重会列成两行，用户以为有两条不同的失败记录。
    expect(find.text('notes/broken.md'), findsOneWidget);
    expect(find.text('notes/with-image.md'), findsOneWidget);
    expect(find.textContaining('正文读取失败，仅保留身份用于重试'), findsOneWidget);
    // 时间取值来自解析结果，页面如实展示。
    expect(find.text('时间取值'), findsOneWidget);
    expect(find.text('2026-12-01'), findsOneWidget);

    await tester.tap(find.widgetWithText(SettingsPrimaryButton, '开始导入'));
    await tester.pumpAndSettle();

    expect(service.commitCalls, hasLength(1));
    expect(
      service.commitCalls.single.plan.drafts.map((draft) => draft.sourceKey),
      containsAll(<String>[
        _sourceKey('notes/a.md'),
        _sourceKey('notes/broken.md'),
        _sourceKey('notes/with-image.md'),
      ]),
    );
    expect(find.text('部分成功'), findsOneWidget);
    expect(find.textContaining('2 条记录失败'), findsOneWidget);
  });

  testWidgets('同一条笔记有多条 error 诊断时只列一行，不重复计数', (tester) async {
    // prepare 会把解析器诊断汇总到计划层，于是同一条笔记可能同时带
    // imageMissing（缺图）与别的错误。列表若按「码 + 身份」去重会列成两行，
    // 而「可导入条数」按身份集合算，两边口径就对不上了。
    final service = _FakeImportService();
    final registry = _FakeRegistry();
    final vault = _FakeVaultService();

    final twoErrors = _draft(
      'notes/multi.md',
      content: '正文 ![[missing.png]]',
      diagnostics: [
        _error(
          'notes/multi.md',
          ObsidianDiagnosticCode.imageMissing,
          '图片缺失：missing.png',
        ),
        _error(
          'notes/multi.md',
          ObsidianDiagnosticCode.linkAmbiguous,
          '链接歧义',
        ),
      ],
    );
    final good = _draft('notes/a.md', content: '正常笔记');
    final plan = _plan(
      [twoErrors, good],
      diagnostics: [
        _error(
          'notes/multi.md',
          ObsidianDiagnosticCode.imageMissing,
          '图片缺失：missing.png',
        ),
        _error(
          'notes/multi.md',
          ObsidianDiagnosticCode.linkAmbiguous,
          '链接歧义',
        ),
      ],
    );
    service.planFor = (_) => plan;

    await _pumpScreen(
      tester,
      service: service,
      registry: registry,
      vault: vault,
      reader: ({required sourceId, required rootPath}) async =>
          _snapshot([('notes/multi.md', 'fp-multi'), ('notes/a.md', 'fp-a')]),
    );
    await _preview(tester);

    // 一条笔记只出现一次；两条诊断中只展示先出现的那条。
    expect(find.text('notes/multi.md'), findsOneWidget);
    expect(find.textContaining('图片缺失'), findsOneWidget);
    expect(find.textContaining('链接歧义'), findsNothing);
  });

  testWidgets('部分失败重试：刷新快照后只提交失败子集', (tester) async {
    final service = _FakeImportService();
    final registry = _FakeRegistry();
    final vault = _FakeVaultService();
    final importedRefresh = <int>[];

    final a = _draft('notes/a.md', content: 'A');
    final b = _draft('notes/b.md', content: 'B');
    service.planFor = (request) => request.onlySourceKeys == null
        ? _plan([a, b])
        : _plan(
            [
              for (final draft in [a, b])
                if (request.onlySourceKeys!.contains(draft.sourceKey)) draft,
            ],
          );
    service.summaryFor = (request) => request.plan.drafts.length == 2
        ? _summary(
            outcome: ObsidianImportOutcome.partial,
            imported: 1,
            failed: 1,
            failedKeys: [_sourceKey('notes/b.md')],
          )
        : _summary(imported: 1);

    await _pumpScreen(
      tester,
      service: service,
      registry: registry,
      vault: vault,
      reader: ({required sourceId, required rootPath}) async => _snapshot([
        ('notes/a.md', 'fp-same'),
        ('notes/b.md', 'fp-same'),
      ]),
      onImported: (summary) async => importedRefresh.add(summary.importedNotes),
    );

    await _preview(tester);
    await tester.tap(find.widgetWithText(SettingsPrimaryButton, '开始导入'));
    await tester.pumpAndSettle();
    expect(find.text('部分成功'), findsOneWidget);

    await tester.tap(find.widgetWithText(SettingsSecondaryButton, '重试失败项'));
    await tester.pumpAndSettle();

    expect(vault.refreshCalls, 1);
    expect(service.prepareCalls, hasLength(2));
    expect(
      service.prepareCalls.last.onlySourceKeys,
      {_sourceKey('notes/b.md')},
    );
    expect(service.commitCalls, hasLength(2));
    expect(service.commitCalls.last.plan.drafts, hasLength(1));
    expect(
      service.commitCalls.last.plan.drafts.single.sourceKey,
      _sourceKey('notes/b.md'),
    );
    expect(find.text('导入完成'), findsOneWidget);
    // 两次都确有新增，各刷新一次；没有多刷。
    expect(importedRefresh, [1, 1]);
  });

  testWidgets('指纹变化：重试要求重新预览，不拿旧计划提交', (tester) async {
    final service = _FakeImportService();
    final registry = _FakeRegistry();
    final vault = _FakeVaultService();

    final a = _draft('notes/a.md', content: 'A');
    final b = _draft('notes/b.md', content: 'B', fingerprint: 'fp-old');
    service.planFor = (_) => _plan([a, b]);
    service.summaryFor = (_) => _summary(
          outcome: ObsidianImportOutcome.partial,
          imported: 1,
          failed: 1,
          failedKeys: [_sourceKey('notes/b.md')],
        );

    await _pumpScreen(
      tester,
      service: service,
      registry: registry,
      vault: vault,
      reader: ({required sourceId, required rootPath}) async => _snapshot([
        ('notes/a.md', 'fp-same'),
        // 刷新后 b 的内容变了。
        ('notes/b.md', 'fp-new'),
      ]),
    );

    await _preview(tester);
    await tester.tap(find.widgetWithText(SettingsPrimaryButton, '开始导入'));
    await tester.pumpAndSettle();

    await tester.tap(find.widgetWithText(SettingsSecondaryButton, '重试失败项'));
    await tester.pumpAndSettle();

    expect(vault.refreshCalls, 1);
    // 没有第二次 prepare/commit：旧计划不能直接提交，也不能放宽成全库。
    expect(service.prepareCalls, hasLength(1));
    expect(service.commitCalls, hasLength(1));
    expect(find.textContaining('请重新预览后再导入'), findsOneWidget);
  });

  testWidgets('全部重复：不显示重试、零新增不刷新已浏览窗口', (tester) async {
    final service = _FakeImportService();
    final registry = _FakeRegistry();
    final vault = _FakeVaultService();
    var refreshCount = 0;

    final a = _draft('notes/a.md', content: 'A');
    service.planFor = (_) => _plan(
          [a],
          duplicates: [
            ObsidianDuplicateCandidate(
              sourceKey: a.sourceKey,
              existingNoteId: 'note-1',
              kind: ObsidianDuplicateKind.exact,
            ),
          ],
        );
    service.summaryFor = (_) =>
        _summary(outcome: ObsidianImportOutcome.allDuplicates, skipped: 1);

    await _pumpScreen(
      tester,
      service: service,
      registry: registry,
      vault: vault,
      reader: ({required sourceId, required rootPath}) async =>
          _snapshot([('notes/a.md', 'fp-same')]),
      onImported: (_) async => refreshCount += 1,
    );

    await _preview(tester);
    expect(find.text('计划里没有可新增的记录，提交不会写入任何内容。'), findsOneWidget);
    final importButton = tester.widget<SettingsPrimaryButton>(
      find.widgetWithText(SettingsPrimaryButton, '开始导入'),
    );
    expect(importButton.onPressed, isNull);

    // 即便直接走一次预览后的提交路径，零新增也不刷新。
    expect(refreshCount, 0);
    expect(find.widgetWithText(SettingsSecondaryButton, '重试失败项'), findsNothing);
  });

  testWidgets('连点开始导入只提交一次，导入中拦返回', (tester) async {
    final service = _FakeImportService();
    final registry = _FakeRegistry();
    final vault = _FakeVaultService();
    service.commitGate = Completer<ObsidianImportSummary>();

    final a = _draft('notes/a.md', content: 'A');
    service.planFor = (_) => _plan([a]);
    service.summaryFor = (_) => _summary(imported: 1);

    await _pumpScreen(
      tester,
      service: service,
      registry: registry,
      vault: vault,
      reader: ({required sourceId, required rootPath}) async =>
          _snapshot([('notes/a.md', 'fp-same')]),
      push: true,
    );

    await _preview(tester);
    await tester.tap(find.widgetWithText(SettingsPrimaryButton, '开始导入'));
    await tester.pump();

    // 第二次点击落在禁用按钮上。
    await tester.tap(find.widgetWithText(SettingsPrimaryButton, '导入中…'));
    await tester.pump();
    expect(service.commitCalls, hasLength(1));

    // 导入中返回被拦住，页面还在。
    await tester.binding.handlePopRoute();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(ObsidianImportScreen), findsOneWidget);
    expect(find.text('导入进行中，完成前不能离开'), findsOneWidget);

    service.commitGate!.complete(_summary(imported: 1));
    await tester.pumpAndSettle();
    expect(find.text('导入完成'), findsOneWidget);
  });

  testWidgets('销毁时快照仍被读：释放延后到读者归零且只释放一次', (tester) async {
    final service = _FakeImportService();
    final registry = _FakeRegistry();
    final vault = _FakeVaultService();
    final readerGate = Completer<ObsidianVaultSnapshot>();

    final a = _draft('notes/a.md', content: 'A');
    service.planFor = (_) => _plan([a]);

    await _pumpScreen(
      tester,
      service: service,
      registry: registry,
      vault: vault,
      reader: ({required sourceId, required rootPath}) => readerGate.future,
    );

    await _pickAndConfirmSource(tester);
    await tester.tap(find.widgetWithText(SettingsPrimaryButton, '预览导入'));
    await tester.pump();
    expect(vault.releases, isEmpty, reason: '读者还在读快照，不能删暂存');

    // 页面被销毁：在途结果作废，但会话等读者结束再释放。
    await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
    expect(vault.releases, isEmpty);

    readerGate.complete(_snapshot([('notes/a.md', 'fp-same')]));
    await tester.pumpAndSettle();

    expect(vault.releases, ['session-1']);
    expect(service.commitCalls, isEmpty);
  });

  testWidgets('重新授权换源：旧结果清空，旧会话释放', (tester) async {
    final service = _FakeImportService();
    final registry = _FakeRegistry();
    final vault = _FakeVaultService();

    final a = _draft('notes/a.md', content: 'A');
    service.planFor = (_) => _plan([a]);
    service.summaryFor = (_) => _summary(imported: 1);

    await _pumpScreen(
      tester,
      service: service,
      registry: registry,
      vault: vault,
      reader: ({required sourceId, required rootPath}) async =>
          _snapshot([('notes/a.md', 'fp-same')]),
    );

    await _preview(tester);
    await tester.tap(find.widgetWithText(SettingsPrimaryButton, '开始导入'));
    await tester.pumpAndSettle();
    expect(find.text('导入完成'), findsOneWidget);

    await tester.tap(find.widgetWithText(SettingsSecondaryButton, '重新授权'));
    await tester.pumpAndSettle();

    expect(vault.releases, contains('session-1'));
    expect(find.text('导入完成'), findsNothing);
    expect(find.text('确认导入来源'), findsOneWidget);
  });

  testWidgets('授权异常：刷新快照失败时按 SAF_SESSION 语义提示', (tester) async {
    final service = _FakeImportService();
    final registry = _FakeRegistry();
    final vault = _FakeVaultService();

    final a = _draft('notes/a.md', content: 'A');
    service.planFor = (_) => _plan([a]);
    service.summaryFor = (_) => _summary(
          outcome: ObsidianImportOutcome.partial,
          failed: 1,
          failedKeys: [_sourceKey('notes/a.md')],
        );

    await _pumpScreen(
      tester,
      service: service,
      registry: registry,
      vault: vault,
      reader: ({required sourceId, required rootPath}) async =>
          _snapshot([('notes/a.md', 'fp-same')]),
    );

    await _preview(tester);
    await tester.tap(find.widgetWithText(SettingsPrimaryButton, '开始导入'));
    await tester.pumpAndSettle();

    // 重试前刷新被撤销的授权。
    vault.onRefresh =
        (String sessionId) async => throw const saf.ObsidianVaultException(
              saf.ObsidianVaultFailure.session,
              'session released',
            );

    await tester.tap(find.widgetWithText(SettingsSecondaryButton, '重试失败项'));
    await tester.pumpAndSettle();

    expect(find.text('目录会话已失效，请重新选择文件夹'), findsOneWidget);
    expect(service.prepareCalls, hasLength(1));
  });

  testWidgets('权限撤销：保留失败身份、计划与本地绑定，重新授权复用原来源', (tester) async {
    final service = _FakeImportService();
    final registry = _FakeRegistry();
    final vault = _FakeVaultService();
    registry.sources[_source.sourceId] = _source;

    final existingBinding = ObsidianImportBinding(
      sourceId: _source.sourceId,
      relativePath: _rel('notes/existing.md'),
      localNoteId: 'local-note-preserved',
      fileFingerprint: 'fp-local',
      importedAt: DateTime(2026, 12),
    );
    registry.bindings[existingBinding.sourceKey] = existingBinding;

    final failed = _draft(
      'notes/failed.md',
      content: '正文 ![[missing.png]]',
      diagnostics: [
        _error(
          'notes/failed.md',
          ObsidianDiagnosticCode.imageMissing,
          '图片缺失：missing.png',
        ),
      ],
    );
    final plan = _plan([failed]);
    service.planFor = (_) => plan;
    service.summaryFor = (_) => _summary(
          outcome: ObsidianImportOutcome.partial,
          failed: 1,
          failedKeys: [failed.sourceKey],
        );

    await _pumpScreen(
      tester,
      service: service,
      registry: registry,
      vault: vault,
      reader: ({required sourceId, required rootPath}) async =>
          _snapshot([('notes/failed.md', 'fp-same')]),
    );

    await _preview(tester);
    await tester.tap(find.widgetWithText(SettingsPrimaryButton, '开始导入'));
    await tester.pumpAndSettle();
    expect(find.text('部分成功'), findsOneWidget);

    vault.onRefresh =
        (String sessionId) async => throw const saf.ObsidianVaultException(
              saf.ObsidianVaultFailure.permission,
              '授权已被回收',
            );

    await tester.tap(find.widgetWithText(SettingsSecondaryButton, '重试失败项'));
    await tester.pumpAndSettle();

    expect(find.text('文件夹授权已失效，请重新选择文件夹'), findsOneWidget);
    expect(
      find.widgetWithText(SettingsSecondaryButton, '重新授权'),
      findsOneWidget,
    );
    expect(find.text('部分成功'), findsOneWidget);
    expect(find.text('notes/failed.md'), findsWidgets);
    expect(service.prepareCalls, hasLength(1));
    expect(service.commitCalls, hasLength(1));
    expect(vault.releases, isEmpty);
    expect(registry.removeCalls, 0);
    expect(registry.sources.keys, <String>[_source.sourceId]);
    expect(
      registry.bindings[existingBinding.sourceKey],
      same(existingBinding),
    );

    vault.pickQueue.add(
      _safSnapshot('root-reauthorized', sessionId: 'session-2'),
    );
    await tester.tap(find.widgetWithText(SettingsSecondaryButton, '重新授权'));
    await tester.pumpAndSettle();

    expect(find.text('确认导入来源'), findsOneWidget);
    expect(find.text('我的 Vault'), findsWidgets);
    expect(registry.sources.keys, <String>[_source.sourceId]);

    await tester.tap(find.widgetWithText(SettingsPrimaryButton, '确认来源'));
    await tester.pumpAndSettle();

    expect(registry.registerCalls, 2);
    expect(registry.sources.keys, <String>[_source.sourceId]);
    expect(registry.removeCalls, 0);
    expect(
      registry.bindings[existingBinding.sourceKey],
      same(existingBinding),
    );
    expect(find.text('部分成功'), findsNothing);
  });

  // ── 首轮审查回归（CR-01～04） ─────────────────────────────────────────
  //
  // 样本来自 Codex 独立审查；这里保留同样的时序，用正式断言锁住修复。

  testWidgets('CR-01 选择目录后装载已有来源，可直接复用而不是被迫新建', (tester) async {
    final service = _FakeImportService();
    final registry = _FakeRegistry();
    final vault = _FakeVaultService();
    registry.sources[_source.sourceId] = _source;

    await _pumpScreen(
      tester,
      service: service,
      registry: registry,
      vault: vault,
      reader: ({required sourceId, required rootPath}) async => _snapshot([]),
    );

    await tester.tap(find.widgetWithText(SettingsPrimaryButton, '选择文件夹'));
    await tester.pumpAndSettle();

    // 换会话推进了世代，但列表不能被自己的换会话判成过期。
    final existingRadio = find.byWidgetPredicate(
      (widget) => widget is RadioListTile<bool> && widget.value == true,
    );
    await tester.tap(existingRadio);
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.text('我的 Vault'), findsWidgets);

    await tester.tap(find.widgetWithText(SettingsPrimaryButton, '确认来源'));
    await tester.pumpAndSettle();

    expect(registry.registerCalls, 1);
    expect(registry.sources.length, 1, reason: '复用已有来源不应新建第二个');
    expect(find.text('我的 Vault'), findsOneWidget);
  });

  testWidgets('CR-01 没有已有来源时不得 first 崩溃，确认按钮保持禁用', (tester) async {
    final service = _FakeImportService();
    final registry = _FakeRegistry();
    final vault = _FakeVaultService();

    await _pumpScreen(
      tester,
      service: service,
      registry: registry,
      vault: vault,
      reader: ({required sourceId, required rootPath}) async => _snapshot([]),
    );

    await tester.tap(find.widgetWithText(SettingsPrimaryButton, '选择文件夹'));
    await tester.pumpAndSettle();

    final existingRadio = find.byWidgetPredicate(
      (widget) => widget is RadioListTile<bool> && widget.value == true,
    );
    await tester.tap(existingRadio);
    await tester.pump();

    expect(tester.takeException(), isNull);
    expect(find.text('还没有已有来源，可先新建一个'), findsOneWidget);
    final confirm = tester.widget<SettingsPrimaryButton>(
      find.widgetWithText(SettingsPrimaryButton, '确认来源'),
    );
    expect(confirm.onPressed, isNull);
  });

  testWidgets('CR-01 重新选择目录会换会话、释放旧会话并重新装载来源', (tester) async {
    final service = _FakeImportService();
    final registry = _FakeRegistry();
    final vault = _FakeVaultService();
    registry.sources[_source.sourceId] = _source;
    vault.pickQueue.addAll([
      _safSnapshot('root-1'),
      _safSnapshot('root-9', sessionId: 'session-2'),
    ]);

    final a = _draft('notes/a.md', content: 'A');
    service.planFor = (_) => _plan([a]);

    await _pumpScreen(
      tester,
      service: service,
      registry: registry,
      vault: vault,
      reader: ({required sourceId, required rootPath}) async =>
          _snapshot([('notes/a.md', 'fp-same')]),
    );

    await _preview(tester);
    expect(find.text('预览'), findsWidgets);

    await tester.tap(find.widgetWithText(SettingsSecondaryButton, '重新授权'));
    await tester.pumpAndSettle();

    expect(vault.pickCalls, 2);
    expect(vault.releases, contains('session-1'));
    expect(registry.listCalls, 2, reason: '重选目录后要重新装载来源列表');
    // 旧计划随旧目录作废，回到来源确认或预览入口。
    expect(find.text('开始导入'), findsNothing);
    expect(find.text('我的 Vault'), findsWidgets);
  });

  testWidgets('CR-02 销毁后返回的目录会话必须释放，且至多一次', (tester) async {
    final service = _FakeImportService();
    final registry = _FakeRegistry();
    final vault = _FakeVaultService();
    vault.pickGate = Completer<saf.ObsidianVaultSnapshot?>();

    await _pumpScreen(
      tester,
      service: service,
      registry: registry,
      vault: vault,
      reader: ({required sourceId, required rootPath}) async => _snapshot([]),
    );

    await tester.tap(find.widgetWithText(SettingsPrimaryButton, '选择文件夹'));
    await tester.pump();

    // 目录选择还在等系统，页面先销毁。
    await tester.pumpWidget(const SizedBox.shrink());
    expect(vault.releases, isEmpty);

    vault.pickGate!.complete(_safSnapshot('late-root'));
    await tester.pumpAndSettle();

    expect(vault.releases, ['session-1']);
    // 重复完成/再次销毁不会重复释放。
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    expect(vault.releases, ['session-1']);
  });

  testWidgets('CR-02 来源列表迟到且页面已销毁：不再 setState，也不丢会话释放', (tester) async {
    final service = _FakeImportService();
    final registry = _FakeRegistry();
    final vault = _FakeVaultService();
    registry.listGate = Completer<List<ObsidianImportSource>>();

    await _pumpScreen(
      tester,
      service: service,
      registry: registry,
      vault: vault,
      reader: ({required sourceId, required rootPath}) async => _snapshot([]),
    );

    await tester.tap(find.widgetWithText(SettingsPrimaryButton, '选择文件夹'));
    await tester.pump();
    expect(vault.pickCalls, 1);

    await tester.pumpWidget(const SizedBox.shrink());
    registry.listGate!.complete([_source]);
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(vault.releases, contains('session-1'));
  });

  testWidgets('CR-03 混合重试保留源文变化的记录，不显示无保留的导入完成', (tester) async {
    final service = _FakeImportService();
    final registry = _FakeRegistry();
    final vault = _FakeVaultService();

    final a = _draft('a.md', content: 'A');
    final b = _draft('b.md', content: 'B');
    service.planFor = (request) =>
        request.onlySourceKeys == null ? _plan([a, b]) : _plan([a]);
    service.summaryFor = (request) => request.plan.drafts.length == 2
        ? _summary(
            outcome: ObsidianImportOutcome.failed,
            failed: 2,
            failedKeys: [_sourceKey('a.md'), _sourceKey('b.md')],
          )
        : _summary(imported: 1);

    await _pumpScreen(
      tester,
      service: service,
      registry: registry,
      vault: vault,
      reader: ({required sourceId, required rootPath}) async => _snapshot(
        [
          ('a.md', 'fp-same'),
          ('b.md', rootPath == 'root-2' ? 'changed' : 'fp-same'),
        ],
        root: rootPath,
      ),
    );

    await _preview(tester);
    await tester.tap(find.widgetWithText(SettingsPrimaryButton, '开始导入'));
    await tester.pumpAndSettle();
    expect(find.text('导入失败'), findsOneWidget);

    await tester.tap(find.widgetWithText(SettingsSecondaryButton, '重试失败项'));
    await tester.pumpAndSettle();

    // 稳定项重新提交，变化的 b.md 不进入子集。
    expect(
      service.commitCalls.last.plan.drafts.single.sourceKey,
      _sourceKey('a.md'),
    );
    // 具体记录仍在界面上，而不是只有泛化的帮助文字。
    expect(find.text('b.md'), findsOneWidget);
    expect(
      find.text(
        AppLocalizationsSimple(const Locale('zh'))
            .obsidianRetryRequiresPreview(1),
      ),
      findsOneWidget,
    );
    expect(find.text('部分完成，仍有记录待重新预览'), findsOneWidget);
    expect(find.text('导入完成'), findsNothing);

    // 重新预览后待预览集合清空，计划按新快照重算。
    await tester.tap(find.widgetWithText(SettingsSecondaryButton, '重新预览'));
    await tester.pumpAndSettle();
    expect(find.text('部分完成，仍有记录待重新预览'), findsNothing);
    expect(find.textContaining('b.md'), findsNothing);
    expect(service.prepareCalls.last.onlySourceKeys, isNull);
  });

  testWidgets('CR-04 提交成功但刷新失败：保留成功结果并单独告警', (tester) async {
    final service = _FakeImportService();
    final registry = _FakeRegistry();
    final vault = _FakeVaultService();
    service.planFor = (_) => _plan([_draft('a.md', content: 'A')]);
    service.summaryFor = (_) => _summary(imported: 1);

    await _pumpScreen(
      tester,
      service: service,
      registry: registry,
      vault: vault,
      reader: ({required sourceId, required rootPath}) async =>
          _snapshot([('a.md', 'fp-same')]),
      onImported: (_) async => throw StateError('refresh failed'),
    );

    await _preview(tester);
    await tester.tap(find.widgetWithText(SettingsPrimaryButton, '开始导入'));
    await tester.pumpAndSettle();

    expect(service.commitCalls, hasLength(1));
    expect(find.text('导入完成'), findsOneWidget);
    expect(find.text('导入失败'), findsNothing);
    expect(find.textContaining('笔记已写入，但刷新笔记列表失败'), findsOneWidget);
  });

  testWidgets('CR-04 重试路径同样先保留结果，刷新失败不重交已成功记录', (tester) async {
    final service = _FakeImportService();
    final registry = _FakeRegistry();
    final vault = _FakeVaultService();
    var imports = 0;

    final a = _draft('notes/a.md', content: 'A');
    final b = _draft('notes/b.md', content: 'B');
    service.planFor = (request) =>
        request.onlySourceKeys == null ? _plan([a, b]) : _plan([b]);
    service.summaryFor = (request) => request.plan.drafts.length == 2
        ? _summary(
            outcome: ObsidianImportOutcome.partial,
            imported: 1,
            failed: 1,
            failedKeys: [_sourceKey('notes/b.md')],
          )
        : _summary(imported: 1);

    await _pumpScreen(
      tester,
      service: service,
      registry: registry,
      vault: vault,
      reader: ({required sourceId, required rootPath}) async => _snapshot([
        ('notes/a.md', 'fp-same'),
        ('notes/b.md', 'fp-same'),
      ]),
      onImported: (summary) async {
        imports += summary.importedNotes;
        throw StateError('refresh failed');
      },
    );

    await _preview(tester);
    await tester.tap(find.widgetWithText(SettingsPrimaryButton, '开始导入'));
    await tester.pumpAndSettle();
    expect(find.text('部分成功'), findsOneWidget);
    expect(find.textContaining('笔记已写入，但刷新笔记列表失败'), findsOneWidget);

    await tester.tap(find.widgetWithText(SettingsSecondaryButton, '重试失败项'));
    await tester.pumpAndSettle();

    expect(service.commitCalls, hasLength(2));
    expect(
      service.commitCalls.last.plan.drafts.single.sourceKey,
      _sourceKey('notes/b.md'),
    );
    expect(find.text('导入完成'), findsOneWidget);
    expect(find.textContaining('笔记已写入，但刷新笔记列表失败'), findsOneWidget);
    // 两次提交各新增 1 条；没有把 a.md 再交一遍。
    expect(imports, 2);
  });

  // ── 第二轮审查回归（CRR-01～02） ──────────────────────────────────────
  //
  // 样本来自 Codex 第二轮独立审查：多轮重试的待预览集合归并，以及接管会话
  // 后来源列表异常被自己推进的世代吞掉。

  testWidgets('CRR-01 多轮重试累积待预览记录，第二轮无可提交项也不丢之前的', (tester) async {
    final service = _FakeImportService();
    final registry = _FakeRegistry();
    final vault = _FakeVaultService();
    var reads = 0;

    final a = _draft('a.md', content: 'A');
    final b = _draft('b.md', content: 'B');
    service.planFor = (request) =>
        request.onlySourceKeys == null ? _plan([a, b]) : _plan([a]);
    service.summaryFor = (request) => _summary(
          outcome: ObsidianImportOutcome.failed,
          failed: request.plan.drafts.length,
          failedKeys: request.plan.drafts.map((d) => d.sourceKey).toList(),
        );

    await _pumpScreen(
      tester,
      service: service,
      registry: registry,
      vault: vault,
      reader: ({required sourceId, required rootPath}) async {
        reads += 1;
        return _snapshot(
          [
            ('a.md', reads >= 3 ? 'a-changed' : 'fp-same'),
            ('b.md', reads >= 2 ? 'b-changed' : 'fp-same'),
          ],
          root: rootPath,
        );
      },
    );

    await _preview(tester);
    await tester.tap(find.widgetWithText(SettingsPrimaryButton, '开始导入'));
    await tester.pumpAndSettle();

    // 第一次重试：b 源文变化，a 未变但再次失败 → 只保留 b。
    await tester.tap(find.widgetWithText(SettingsSecondaryButton, '重试失败项'));
    await tester.pumpAndSettle();
    expect(
      find.text(
        AppLocalizationsSimple(const Locale('zh'))
            .obsidianRetryRequiresPreview(1),
      ),
      findsOneWidget,
    );
    expect(find.text('b.md'), findsOneWidget);

    // 第二次重试：a 也变化，没有可提交 key → 必须同时保留 a、b。
    await tester.tap(find.widgetWithText(SettingsSecondaryButton, '重试失败项'));
    await tester.pumpAndSettle();

    expect(service.commitCalls, hasLength(2), reason: '源文变化时不得新增提交');
    expect(
      find.text(
        AppLocalizationsSimple(const Locale('zh'))
            .obsidianRetryRequiresPreview(2),
      ),
      findsOneWidget,
    );
    expect(find.text('a.md'), findsWidgets);
    expect(find.text('b.md'), findsOneWidget);
    expect(find.text('部分完成，仍有记录待重新预览'), findsOneWidget);
    expect(find.text('导入完成'), findsNothing);
  });

  testWidgets('CRR-01 重新预览失败时保留待预览身份，不能因新操作开始就清掉', (tester) async {
    final service = _FakeImportService();
    final registry = _FakeRegistry();
    final vault = _FakeVaultService();

    final a = _draft('a.md', content: 'A');
    final b = _draft('b.md', content: 'B');
    service.planFor = (request) =>
        request.onlySourceKeys == null ? _plan([a, b]) : _plan([a]);
    service.summaryFor = (request) => request.plan.drafts.length == 2
        ? _summary(
            outcome: ObsidianImportOutcome.failed,
            failed: 2,
            failedKeys: [_sourceKey('a.md'), _sourceKey('b.md')],
          )
        : _summary(imported: 1);

    await _pumpScreen(
      tester,
      service: service,
      registry: registry,
      vault: vault,
      reader: ({required sourceId, required rootPath}) async => _snapshot(
        [
          ('a.md', 'fp-same'),
          ('b.md', rootPath == 'root-1' ? 'fp-same' : 'b-changed'),
        ],
        root: rootPath,
      ),
    );

    await _preview(tester);
    await tester.tap(find.widgetWithText(SettingsPrimaryButton, '开始导入'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(SettingsSecondaryButton, '重试失败项'));
    await tester.pumpAndSettle();
    expect(find.text('b.md'), findsOneWidget);

    // 重新预览在 prepare 阶段失败：上一轮的待预览记录必须原样回来。
    service.planFor = (_) => throw StateError('prepare exploded');
    await tester.tap(find.widgetWithText(SettingsSecondaryButton, '重新预览'));
    await tester.pumpAndSettle();

    expect(find.textContaining('prepare exploded'), findsOneWidget);
    expect(find.text('b.md'), findsOneWidget);
    expect(
      find.text(
        AppLocalizationsSimple(const Locale('zh'))
            .obsidianRetryRequiresPreview(1),
      ),
      findsOneWidget,
    );
  });

  testWidgets('CRR-02 接管会话后来源列表抛错必须显示，且能重试恢复', (tester) async {
    final service = _FakeImportService();
    final registry = _FakeRegistry();
    final vault = _FakeVaultService();
    registry.sources[_source.sourceId] = _source;
    registry.listError = Exception('registry-list-unavailable');

    await _pumpScreen(
      tester,
      service: service,
      registry: registry,
      vault: vault,
      reader: ({required sourceId, required rootPath}) async => _snapshot([]),
    );

    await tester.tap(find.widgetWithText(SettingsPrimaryButton, '选择文件夹'));
    await tester.pumpAndSettle();

    // 不能静默吞掉，也不能伪装成「没有已有来源」。
    expect(find.textContaining('registry-list-unavailable'), findsWidgets);
    expect(find.text('还没有已有来源，可先新建一个'), findsNothing);
    expect(find.byType(ObsidianImportScreen), findsOneWidget);

    // 读取失败后可直接重试列表，不必重选目录。
    registry.listError = null;
    await tester.tap(find.widgetWithText(SettingsSecondaryButton, '重试读取来源'));
    await tester.pumpAndSettle();

    expect(find.text('我的 Vault'), findsWidgets);
    expect(find.textContaining('registry-list-unavailable'), findsNothing);
    await tester.tap(find.widgetWithText(SettingsPrimaryButton, '确认来源'));
    await tester.pumpAndSettle();
    expect(registry.registerCalls, 1);
    expect(registry.sources.length, 1);
  });

  testWidgets('CRR-02 已销毁页面收到迟到的来源列表错误：不 setState、不崩溃', (tester) async {
    final service = _FakeImportService();
    final registry = _FakeRegistry();
    final vault = _FakeVaultService();
    registry.listGate = Completer<List<ObsidianImportSource>>();

    await _pumpScreen(
      tester,
      service: service,
      registry: registry,
      vault: vault,
      reader: ({required sourceId, required rootPath}) async => _snapshot([]),
    );

    await tester.tap(find.widgetWithText(SettingsPrimaryButton, '选择文件夹'));
    await tester.pump();

    await tester.pumpWidget(const SizedBox.shrink());
    registry.listGate!.completeError(Exception('late-list-error'));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(vault.releases, contains('session-1'));
  });

  testWidgets('OBS-R1 预览显示非阻断警告、去重同值副本并可看详情，导入仍可提交', (tester) async {
    final service = _FakeImportService();
    final registry = _FakeRegistry();
    final vault = _FakeVaultService();

    // 计划层与草稿层各放一份「值相等但独立」的诊断，验证按模型值去重成 2 条。
    final fmDraft = _draft(
      'notes/frontmatter.md',
      content: '正文一',
      fingerprint: 'fp-fm',
      diagnostics: [
        _warning(
          'notes/frontmatter.md',
          ObsidianDiagnosticCode.frontmatterInvalid,
          '属性块不是合法 YAML',
        ),
      ],
    );
    final linkDraft = _draft(
      'notes/ambiguous.md',
      content: '正文二',
      fingerprint: 'fp-link',
      diagnostics: [
        _warning(
          'notes/ambiguous.md',
          ObsidianDiagnosticCode.linkAmbiguous,
          '目标「目标笔记」有多个候选文件',
        ),
      ],
    );
    final plan = _plan(
      [fmDraft, linkDraft],
      diagnostics: [
        _warning(
          'notes/frontmatter.md',
          ObsidianDiagnosticCode.frontmatterInvalid,
          '属性块不是合法 YAML',
        ),
        _warning(
          'notes/ambiguous.md',
          ObsidianDiagnosticCode.linkAmbiguous,
          '目标「目标笔记」有多个候选文件',
        ),
      ],
    );
    service.planFor = (_) => plan;
    service.summaryFor = (_) => _summary(imported: 2);

    await _pumpScreen(
      tester,
      service: service,
      registry: registry,
      vault: vault,
      reader: ({required sourceId, required rootPath}) async => _snapshot([
        ('notes/frontmatter.md', 'fp-fm'),
        ('notes/ambiguous.md', 'fp-link'),
      ]),
    );
    await _preview(tester);

    expect(find.text('2 条警告'), findsOneWidget);
    expect(find.textContaining('条记录无法导入'), findsNothing);
    final warningButton = find.widgetWithText(SettingsSecondaryButton, '查看警告');
    expect(warningButton, findsOneWidget);
    final startButton = find.widgetWithText(SettingsPrimaryButton, '开始导入');
    expect(
      tester.widget<SettingsPrimaryButton>(startButton).onPressed,
      isNotNull,
    );

    await tester.ensureVisible(warningButton);
    await tester.pump();
    await tester.tap(warningButton);
    await tester.pumpAndSettle();
    expect(find.text('导入警告'), findsOneWidget);
    expect(find.text('请核对以下属性、链接等内容的处理结果。'), findsOneWidget);
    expect(find.textContaining('属性无法解析'), findsOneWidget);
    expect(find.textContaining('链接目标不唯一'), findsOneWidget);
    await tester.tap(find.widgetWithText(SettingsPrimaryButton, '关闭'));
    await tester.pumpAndSettle();
    expect(find.text('导入警告'), findsNothing);

    await tester.ensureVisible(startButton);
    await tester.tap(startButton);
    await tester.pumpAndSettle();
    expect(service.commitCalls.length, 1);
    expect(find.text('导入完成'), findsOneWidget);
  });

  testWidgets('OBS-R1 失败与属性警告同笔记：失败照旧、属性警告仍可见，来源映射失败不混入', (tester) async {
    final service = _FakeImportService();
    final registry = _FakeRegistry();
    final vault = _FakeVaultService();

    final brokenKey = _sourceKey('notes/broken.md');
    final brokenDraft = _draft(
      'notes/broken.md',
      content: '正文 ![[missing.png]]',
      fingerprint: 'fp-bad',
      diagnostics: [
        _error(
          'notes/broken.md',
          ObsidianDiagnosticCode.imageMissing,
          '缺图未提交：missing.png',
        ),
        _warning(
          'notes/broken.md',
          ObsidianDiagnosticCode.frontmatterInvalid,
          '属性块不是合法 YAML',
        ),
      ],
    );
    final goodDraft = _draft(
      'notes/frontmatter.md',
      content: '正文',
      fingerprint: 'fp-fm',
    );
    final plan = _plan(
      [goodDraft, brokenDraft],
      diagnostics: [
        _error(
          'notes/broken.md',
          ObsidianDiagnosticCode.imageMissing,
          '缺图未提交：missing.png',
        ),
        _warning(
          'notes/broken.md',
          ObsidianDiagnosticCode.frontmatterInvalid,
          '属性块不是合法 YAML',
        ),
      ],
    );
    service.planFor = (_) => plan;
    service.summaryFor = (_) => _summary(
          outcome: ObsidianImportOutcome.partial,
          imported: 1,
          failed: 1,
          failedKeys: [brokenKey],
          diagnostics: [
            _warning(
              'notes/broken.md',
              ObsidianDiagnosticCode.frontmatterInvalid,
              '属性块不是合法 YAML',
            ),
            _error(
              'notes/broken.md',
              ObsidianDiagnosticCode.imageMissing,
              '缺图未提交：missing.png',
            ),
            ObsidianImportDiagnostic(
              code: ObsidianDiagnosticCode.bindingWriteFailed,
              message: '已导入映射登记失败：db locked',
              sourceKey: _sourceKey('notes/frontmatter.md'),
              relativePath: _rel('notes/frontmatter.md'),
            ),
          ],
        );

    await _pumpScreen(
      tester,
      service: service,
      registry: registry,
      vault: vault,
      reader: ({required sourceId, required rootPath}) async => _snapshot([
        ('notes/frontmatter.md', 'fp-fm'),
        ('notes/broken.md', 'fp-bad'),
      ]),
    );
    await _preview(tester);

    // 预览阶段：既有失败区块，也有属性警告入口（同身份不再被吞）。
    expect(find.textContaining('条记录无法导入'), findsOneWidget);
    expect(find.text('1 条警告'), findsOneWidget);

    final startButton = find.widgetWithText(SettingsPrimaryButton, '开始导入');
    await tester.ensureVisible(startButton);
    await tester.tap(startButton);
    await tester.pumpAndSettle();

    // 结果阶段：失败统计与来源映射失败仍各自独立。
    expect(_statValue(tester, '失败'), '1');
    expect(find.textContaining('条记录失败'), findsOneWidget);
    expect(find.textContaining('来源映射未保存'), findsOneWidget);

    // 打开结果卡的警告详情：能看到属性警告，看不到缺图错误与来源映射失败。
    final warningButtons = find.widgetWithText(SettingsSecondaryButton, '查看警告');
    expect(warningButtons, findsOneWidget);
    await tester.ensureVisible(warningButtons.last);
    await tester.tap(warningButtons.last);
    await tester.pumpAndSettle();
    final dialog = find.byType(SettingsDialog);
    expect(
      find.descendant(of: dialog, matching: find.textContaining('属性无法解析')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: dialog, matching: find.textContaining('缺图')),
      findsNothing,
    );
    expect(
      find.descendant(of: dialog, matching: find.textContaining('来源映射未保存')),
      findsNothing,
    );
    await tester.tap(find.widgetWithText(SettingsPrimaryButton, '关闭'));
    await tester.pumpAndSettle();
  });

  testWidgets('OBS-R1 窄屏长警告列表可在详情里滚动查看', (tester) async {
    final service = _FakeImportService();
    final registry = _FakeRegistry();
    final vault = _FakeVaultService();

    const count = 12;
    final drafts = [
      for (var i = 0; i < count; i++)
        _draft(
          'notes/w$i.md',
          content: '正文$i',
          fingerprint: 'fp-$i',
          diagnostics: [
            _warning(
              'notes/w$i.md',
              ObsidianDiagnosticCode.frontmatterInvalid,
              '非法属性 $i',
            ),
          ],
        ),
    ];
    final plan = _plan(
      drafts,
      diagnostics: [
        for (var i = 0; i < count; i++)
          _warning(
            'notes/w$i.md',
            ObsidianDiagnosticCode.frontmatterInvalid,
            '非法属性 $i',
          ),
      ],
    );
    service.planFor = (_) => plan;

    await _pumpScreen(
      tester,
      service: service,
      registry: registry,
      vault: vault,
      reader: ({required sourceId, required rootPath}) async => _snapshot([
        for (var i = 0; i < count; i++) ('notes/w$i.md', 'fp-$i'),
      ]),
    );

    // 窄屏（小手机宽度）。
    tester.view.physicalSize = const Size(390, 780);
    tester.view.devicePixelRatio = 1.0;
    await tester.pumpAndSettle();
    await _preview(tester);

    expect(find.text('$count 条警告'), findsOneWidget);
    final warningButton = find.widgetWithText(SettingsSecondaryButton, '查看警告');
    await tester.ensureVisible(warningButton);
    await tester.pump();
    await tester.tap(warningButton);
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.text('导入警告'), findsOneWidget);

    // 滚到详情列表底部，最后一条仍可查看。
    await tester.dragUntilVisible(
      find.text('notes/w${count - 1}.md'),
      find.byType(ListView).last,
      const Offset(0, -80),
    );
    await tester.pumpAndSettle();
    expect(find.text('notes/w${count - 1}.md'), findsOneWidget);
  });
}
