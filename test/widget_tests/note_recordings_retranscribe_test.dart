// ============================================================
// 方案 5.3「录音有效，识别失败或无字 → 试听、重新转写、手动补字、
// 仅保存录音或放弃。重试复用同一附件，避免重复录音」。
//
// NoteRecordingsSection 的「重新转写」：
//   - 有 transcriberFactory + 文件在 → 菜单出现「重新转写」
//   - 点它 → 调 transcriber → 成功后回调 onRetranscribed(recording, text)
//   - 转写状态被写成 done，且不新增录音行（复用同一附件）
//   - 没模型（factory 返回 null）→ 提示，不崩
// ============================================================

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/models/note_recording.dart';
import 'package:inkpaper/services/database_service.dart';
import 'package:inkpaper/services/local_speech_recognizer.dart';
import 'package:inkpaper/services/note_recording_repository.dart';
import 'package:inkpaper/services/recording_playback_service.dart';
import 'package:inkpaper/services/recording_storage_service.dart';
import 'package:inkpaper/services/recording_transcriber.dart';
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

/// 假转写器：返回固定文字，记录被调用次数与文件路径。
class _FakeTranscriber implements RecordingTranscriber {
  _FakeTranscriber(this.reply);

  final String? reply;
  int calls = 0;
  String? lastPath;

  @override
  int get chunkBytes => 3200;

  @override
  LocalSpeechEngine get engine => throw UnsupportedError('fake');

  @override
  Future<String?> transcribeFile(String path) async {
    calls++;
    lastPath = path;
    return reply;
  }

  @override
  String transcribePcm16(Uint8List pcm) => throw UnsupportedError('fake');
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
    tmp = await Directory.systemTemp.createTemp('inkpaper_rec_retrans_');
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
    String status = NoteRecording.transcriptionStatusFailed,
  }) async {
    final rec = NoteRecording(
      recordingId: id,
      noteId: 'n1',
      relativePath: RecordingStorageService.relativePathFor(id),
      durationMs: 1000,
      byteLength: 100,
      transcriptionStatus: status,
    );
    await repo.save(rec);
    if (withFile) {
      final f = await storage.newRecordingFile(id);
      await f.writeAsBytes(List<int>.filled(100, 7));
    }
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

  Widget app({
    RecordingTranscriber? Function()? factory,
    void Function(NoteRecording, String)? onRetranscribed,
  }) =>
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: NoteRecordingsSection(
              noteId: 'n1',
              repository: repo,
              storage: storage,
              playback: RecordingPlaybackService(),
              transcriberFactory: factory,
              onRetranscribed: onRetranscribed,
            ),
          ),
        ),
      );

  testWidgets('菜单里有「重新转写」；点击后回调文字，状态变 done，不新增录音', (tester) async {
    await tester.runAsync(() => add('r1', withFile: true));
    final fake = _FakeTranscriber('这是重新转写出来的文字');
    NoteRecording? gotRec;
    String? gotText;
    await tester.pumpWidget(
      app(
        factory: () => fake,
        onRetranscribed: (r, t) {
          gotRec = r;
          gotText = t;
        },
      ),
    );
    await flush(tester);

    await tester.tap(find.byTooltip('更多'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.text('重新转写'), findsOneWidget);

    await tester.tap(find.text('重新转写'));
    await flush(tester);
    await flush(tester);

    expect(fake.calls, 1);
    expect(fake.lastPath, contains('r1.wav'));
    expect(gotText, '这是重新转写出来的文字');
    expect(gotRec?.recordingId, 'r1');

    final rows = await tester.runAsync(() => repo.listForNote('n1'));
    expect(rows!.length, 1, reason: '复用同一附件，不新增录音');
    expect(
      rows.first.transcriptionStatus,
      NoteRecording.transcriptionStatusDone,
    );
  });

  testWidgets('没有可用模型（factory 返回 null）→ 提示且不崩', (tester) async {
    await tester.runAsync(() => add('r1', withFile: true));
    await tester.pumpWidget(app(factory: () => null));
    await flush(tester);

    await tester.tap(find.byTooltip('更多'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    await tester.tap(find.text('重新转写'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));

    expect(find.textContaining('没有可用的语音模型'), findsOneWidget);
  });

  testWidgets('转写返回空 → 提示「没有识别出文字」', (tester) async {
    await tester.runAsync(() => add('r1', withFile: true));
    final fake = _FakeTranscriber('   ');
    await tester.pumpWidget(app(factory: () => fake));
    await flush(tester);

    await tester.tap(find.byTooltip('更多'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    await tester.tap(find.text('重新转写'));
    await flush(tester);

    expect(find.textContaining('没有识别出文字'), findsOneWidget);
  });
}
