// ============================================================
// 方案 §7.2「删除录音」必测场景：
//   - 播放中删除第一段，第二段仍可播。
//   - 比较删除前后正文、标签、图片、提醒及笔记 ID（这里聚焦录音区块：
//     删一段只动 note_recordings + 文件，不碰 notes 正文）。
//   - 覆盖取消、删除最后一段。
//
// 用 _FakePlayback 模拟播放状态（真实 audioplayers 需要平台插件），
// 只验证 NoteRecordingsSection 的删除行为与 UI 状态。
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

/// 假播放服务：不碰真实播放器，只维护 currentId / isPlaying 状态，
/// 让「播放中删除」这一场景可在 widget 测试里复现。
class _FakePlayback extends RecordingPlaybackService {
  String? _id;
  bool _playing = false;
  int stopCalls = 0;

  @override
  String? get currentId => _id;

  @override
  bool isPlayingId(String id) => _id == id && _playing;

  @override
  Future<void> toggle(String id, String path) async {
    if (_id == id && _playing) {
      _playing = false;
      return;
    }
    _id = id;
    _playing = true;
  }

  @override
  Future<void> play(String id, String path) async {
    _id = id;
    _playing = true;
  }

  @override
  Future<void> stop() async {
    stopCalls++;
    _id = null;
    _playing = false;
  }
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
    tmp = await Directory.systemTemp.createTemp('inkpaper_rec_del_');
    storage = RecordingStorageService(documentsDirectory: () async => tmp);
  });

  tearDown(() async {
    DatabaseService.debugOverrideDatabase(null);
    await db.close();
    if (await tmp.exists()) {
      await tmp.delete(recursive: true);
    }
  });

  Future<void> add(String id, {int sort = 0}) async {
    final rec = NoteRecording(
      recordingId: id,
      noteId: 'n1',
      relativePath: RecordingStorageService.relativePathFor(id),
      durationMs: 1000,
      byteLength: 100,
      sortOrder: sort,
    );
    await repo.save(rec);
    final f = await storage.newRecordingFile(id);
    await f.writeAsBytes(List<int>.filled(100, 7));
  }

  Future<void> flush(WidgetTester tester) async {
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 20));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
  }

  Widget app(RecordingPlaybackService playback) => MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: NoteRecordingsSection(
              noteId: 'n1',
              repository: repo,
              storage: storage,
              playback: playback,
            ),
          ),
        ),
      );

  /// 打开第 index 段的「更多」菜单并点「删除这段录音」→ 确认「删除」。
  Future<void> deleteSegment(WidgetTester tester, int index) async {
    await tester.tap(find.byTooltip('更多').at(index));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    await tester.tap(find.text('删除这段录音'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    await tester.tap(find.text('删除'));
    await flush(tester);
    await flush(tester);
  }

  testWidgets('播放中删除第一段 → 第二段仍在且可播，播放被停止', (tester) async {
    await tester.runAsync(() => add('r1'));
    await tester.runAsync(() => add('r2', sort: 1));
    final playback = _FakePlayback();
    await tester.pumpWidget(app(playback));
    await flush(tester);

    // 两段都渲染、都可播
    expect(find.byIcon(Icons.play_circle_fill), findsNWidgets(2));

    // 让第一段处于「播放中」
    await tester.runAsync(() => playback.play('r1', '/x/r1.wav'));
    await tester.pump();
    expect(playback.currentId, 'r1');
    expect(playback.isPlayingId('r1'), isTrue);

    // 播放中删除第一段
    await deleteSegment(tester, 0);

    // 播放被停掉（_doDelete 里 currentId==r1 → stop）
    expect(playback.stopCalls, greaterThanOrEqualTo(1));
    expect(playback.currentId, isNull);

    // 第一段没了，第二段仍在且可播
    expect(find.textContaining('录音 1'), findsOneWidget); // 现在只剩一段
    expect(find.byIcon(Icons.play_circle_fill), findsOneWidget);

    // 数据层：只剩 r2
    final rows = await tester.runAsync(() => repo.listForNote('n1'));
    expect(rows!.length, 1);
    expect(rows.first.recordingId, 'r2');
    // 文件也删了
    final gone = await tester.runAsync(
      () => storage.exists(RecordingStorageService.relativePathFor('r1')),
    );
    expect(gone, isFalse);
  });

  testWidgets('删除最后一段 → 区块整体消失', (tester) async {
    await tester.runAsync(() => add('r1'));
    final playback = _FakePlayback();
    await tester.pumpWidget(app(playback));
    await flush(tester);
    expect(find.byIcon(Icons.play_circle_fill), findsOneWidget);

    await deleteSegment(tester, 0);

    expect(find.byIcon(Icons.play_circle_fill), findsNothing);
    final rows = await tester.runAsync(() => repo.listForNote('n1'));
    expect(rows, isEmpty);
  });

  testWidgets('删除确认框点「取消」→ 一段都不删', (tester) async {
    await tester.runAsync(() => add('r1'));
    await tester.runAsync(() => add('r2', sort: 1));
    final playback = _FakePlayback();
    await tester.pumpWidget(app(playback));
    await flush(tester);

    await tester.tap(find.byTooltip('更多').first);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    await tester.tap(find.text('删除这段录音'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    await tester.tap(find.text('取消'));
    await flush(tester);

    expect(find.byIcon(Icons.play_circle_fill), findsNWidgets(2));
    final rows = await tester.runAsync(() => repo.listForNote('n1'));
    expect(rows!.length, 2);
  });
}
