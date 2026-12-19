// ============================================================
// 方案 5.2「录音缺失或损坏时正文仍可打开和修改。展示『录音文件不可用』，
// 支持从有效备份恢复或移除失效引用，避免每次打开都重试播放。」
//
// NoteRecordingsSection 的缺失态：
//   - note_recordings 有行但文件不在 → 显示「录音文件不可用」，播放按钮禁用
//   - 菜单里是「移除失效引用」→ 点掉后行没了
//   - 文件还在的段正常显示播放按钮
// ============================================================

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/models/note_recording.dart';
import 'package:inkpaper/services/database_service.dart';
import 'package:inkpaper/services/note_recording_repository.dart';
import 'package:inkpaper/services/recording_playback_service.dart';
import 'package:inkpaper/services/recording_storage_service.dart';
import 'package:inkpaper/widgets/note_recordings_section.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

Future<Database> _openTestDb() async {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;
  return databaseFactory.openDatabase(
    inMemoryDatabasePath,
    options: OpenDatabaseOptions(
      version: DatabaseService.schemaVersion,
      singleInstance: false,
      onCreate: (db, v) async {
        await DatabaseService.createSchema(db);
      },
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Database db;
  late Directory tmp;
  late NoteRecordingRepository repo;
  late RecordingStorageService storage;

  setUp(() async {
    db = await _openTestDb();
    DatabaseService.debugOverrideDatabase(db);
    repo = NoteRecordingRepository();
    tmp = await Directory.systemTemp.createTemp('inkpaper_rec_section_');
    storage = RecordingStorageService(documentsDirectory: () async => tmp);
  });

  tearDown(() async {
    DatabaseService.debugOverrideDatabase(null);
    await db.close();
    if (await tmp.exists()) {
      await tmp.delete(recursive: true);
    }
  });

  Future<void> add(
    String id, {
    required bool withFile,
    int sort = 0,
  }) async {
    final rec = NoteRecording(
      recordingId: id,
      noteId: 'n1',
      relativePath: RecordingStorageService.relativePathFor(id),
      durationMs: 1000,
      byteLength: 100,
      sortOrder: sort,
    );
    await repo.save(rec);
    if (withFile) {
      final f = await storage.newRecordingFile(id);
      await f.writeAsBytes(List<int>.filled(100, 7));
    }
  }

  /// testWidgets 的 fake-async 区里真实 IO（sqflite FFI、文件）不会自己跑完，
  /// 必须放进 runAsync。照 flomo/local_backup 测试的写法。
  Future<void> addInTest(
    WidgetTester tester,
    String id, {
    required bool withFile,
    int sort = 0,
  }) async {
    await tester.runAsync(() => add(id, withFile: withFile, sort: sort));
  }

  Widget app() => MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: NoteRecordingsSection(
              noteId: 'n1',
              repository: repo,
              storage: storage,
              playback: RecordingPlaybackService(),
            ),
          ),
        ),
      );

  /// 让真实文件 IO 与界面异步链都有推进机会（照 flomo 测试的 _settle 写法）。
  /// 定次数跑（异步链里有多段 await，每次 runAsync 只推进一段）。
  Future<void> flush(WidgetTester tester) async {
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 20));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
  }

  testWidgets('文件在 → 显示播放按钮与时长', (tester) async {
    await addInTest(tester, 'r1', withFile: true);
    await tester.pumpWidget(app());
    await flush(tester);

    expect(find.byIcon(Icons.play_circle_fill), findsOneWidget);
    expect(find.textContaining('录音 1'), findsOneWidget);
    expect(find.textContaining('录音文件不可用'), findsNothing);
  });

  testWidgets('文件缺失 → 显示「录音文件不可用」且播放按钮不可点', (tester) async {
    await addInTest(tester, 'r1', withFile: false);
    await tester.pumpWidget(app());
    await flush(tester);

    expect(find.textContaining('录音文件不可用'), findsOneWidget);
    expect(find.byIcon(Icons.play_circle_fill), findsNothing);
    expect(find.byIcon(Icons.report_problem_outlined), findsOneWidget);
  });

  testWidgets('缺失段的菜单是「移除失效引用」，点后整段消失', (tester) async {
    await addInTest(tester, 'r1', withFile: false);
    await tester.pumpWidget(app());
    await flush(tester);

    await tester.tap(find.byTooltip('更多'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.text('移除失效引用'), findsOneWidget);
    expect(find.text('删除这段录音'), findsNothing);

    await tester.tap(find.text('移除失效引用'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.text('删除这段录音？'), findsOneWidget);
    await tester.tap(find.text('删除'));
    await flush(tester);
    await flush(tester);
    expect(find.textContaining('录音文件不可用'), findsNothing);
    final remaining = await tester.runAsync(() => repo.listForNote('n1'));
    expect(remaining, isEmpty);
  });

  testWidgets('一段缺一段好 → 只标缺失那段，另一段仍可播', (tester) async {
    await addInTest(tester, 'r1', withFile: true);
    await addInTest(tester, 'r2', withFile: false, sort: 1);
    await tester.pumpWidget(app());
    await flush(tester);

    expect(find.textContaining('录音文件不可用'), findsOneWidget);
    expect(find.byIcon(Icons.play_circle_fill), findsOneWidget);
  });

  // B3「录两段→保存→两段都在」的 widget 层串接：repository 存两段（sort 0/1），
  // NoteRecordingsSection 应把两段都渲染出来、都带播放按钮，顺序按 sort_order。
  testWidgets('两段录音都保存 → 区块里两段都在且都可播', (tester) async {
    await addInTest(tester, 'r1', withFile: true);
    await addInTest(tester, 'r2', withFile: true, sort: 1);
    await tester.pumpWidget(app());
    await flush(tester);

    // 两段都有播放按钮、都无缺失提示
    expect(find.byIcon(Icons.play_circle_fill), findsNWidgets(2));
    expect(find.textContaining('录音文件不可用'), findsNothing);
    // 两段标题都在（「录音 1」「录音 2」）
    expect(find.textContaining('录音 1'), findsOneWidget);
    expect(find.textContaining('录音 2'), findsOneWidget);

    // 数据层确认：两段都落库、sort_order 递增
    final rows = await tester.runAsync(() => repo.listForNote('n1'));
    expect(rows!.length, 2);
    expect(rows.map((r) => r.sortOrder).toList(), [0, 1]);
  });
}
