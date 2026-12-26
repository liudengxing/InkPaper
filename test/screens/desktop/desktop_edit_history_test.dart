import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/models/note_model.dart';
import 'package:inkpaper/providers/app_provider.dart';
import 'package:inkpaper/screens/desktop/desktop_editor_pane.dart';
import 'package:inkpaper/services/database_service.dart';
import 'package:inkpaper/services/note_edit_history_service.dart';
import 'package:provider/provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

Note _makeNote(String id, String content) {
  final now = DateTime(2026, 12, 26, 14);
  return Note(
    id: id,
    content: content,
    tags: Note.extractTagsFromContent(content),
    createdAt: now,
    updatedAt: now,
  );
}

class _FakeProvider extends AppProvider {
  _FakeProvider(this._notes);

  final List<Note> _notes;
  final List<String> updatedContents = <String>[];

  @override
  List<Note> get notes => List<Note>.unmodifiable(_notes);

  @override
  Note? getNoteById(String noteId) {
    for (final note in _notes) {
      if (note.id == noteId) {
        return note;
      }
    }
    return null;
  }

  @override
  Future<bool> updateNote(Note note, String newContent) async {
    updatedContents.add(newContent);
    return true;
  }
}

Widget _wrapPane({
  required AppProvider provider,
  required Note? note,
  GlobalKey<DesktopEditorPaneState>? editorKey,
}) =>
    ChangeNotifierProvider<AppProvider>.value(
      value: provider,
      child: MaterialApp(
        theme: ThemeData(
          colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF2C9678)),
        ),
        home: Scaffold(
          body: DesktopEditorPane(
            key: editorKey,
            note: note,
            onCreated: (_) {},
            onDeleted: (_) {},
            onCancelDraft: () {},
            onTagTap: (_) {},
          ),
        ),
      ),
    );

void main() {
  sqfliteFfiInit();
  late Database db;

  setUpAll(() {
    TestWidgetsFlutterBinding.ensureInitialized();
    const recordChannel = MethodChannel('com.llfbandit.record/messages');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(recordChannel, (_) async => null);
  });

  tearDownAll(() {
    const recordChannel = MethodChannel('com.llfbandit.record/messages');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(recordChannel, null);
  });

  setUp(() async {
    db = await databaseFactoryFfi.openDatabase(
      inMemoryDatabasePath,
      options: OpenDatabaseOptions(
        version: DatabaseService.schemaVersion,
        onCreate: (database, version) => DatabaseService.createSchema(database),
      ),
    );
    DatabaseService.debugOverrideDatabase(db);
  });

  tearDown(() async {
    DatabaseService.debugOverrideDatabase(null);
    await db.close();
  });

  testWidgets('编辑已有笔记并触发保存时，写入保存前的原始内容快照', (tester) async {
    final note = _makeNote('n1', '原始正文');
    final provider = _FakeProvider(<Note>[note]);
    final editorKey = GlobalKey<DesktopEditorPaneState>();
    addTearDown(provider.dispose);

    await tester.pumpWidget(
      _wrapPane(provider: provider, note: note, editorKey: editorKey),
    );
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(EditableText).first, '修改后的正文');
    await tester.pump();
    await tester.runAsync(() async {
      await editorKey.currentState!.flushSave();
      await Future<void>.delayed(const Duration(milliseconds: 20));
    });
    await tester.pumpAndSettle();

    expect(provider.updatedContents, <String>['修改后的正文']);

    final snapshots = await tester.runAsync(
      () => NoteEditHistoryService.instance.listSnapshots(note.id),
    );
    expect(snapshots, isNotNull);
    expect(snapshots!.length, 1);
    expect(snapshots.first.content, '原始正文');
  });

  testWidgets('同一编辑会话内连续多次自动保存不会产生多份中间快照', (tester) async {
    final note = _makeNote('n2', '初始版本');
    final provider = _FakeProvider(<Note>[note]);
    final editorKey = GlobalKey<DesktopEditorPaneState>();
    addTearDown(provider.dispose);

    await tester.pumpWidget(
      _wrapPane(provider: provider, note: note, editorKey: editorKey),
    );
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(EditableText).first, '第一次修改');
    await tester.pump();
    await tester.runAsync(() async {
      await editorKey.currentState!.flushSave();
      await Future<void>.delayed(const Duration(milliseconds: 20));
    });
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(EditableText).first, '第二次修改');
    await tester.pump();
    await tester.runAsync(() async {
      await editorKey.currentState!.flushSave();
      await Future<void>.delayed(const Duration(milliseconds: 20));
    });
    await tester.pumpAndSettle();

    expect(provider.updatedContents, <String>['第一次修改', '第二次修改']);

    final snapshots = await tester.runAsync(
      () => NoteEditHistoryService.instance.listSnapshots(note.id),
    );
    expect(snapshots, isNotNull);
    expect(snapshots!.length, 1);
    expect(snapshots.first.content, '初始版本');
  });

  testWidgets('切换到另一篇笔记会重置会话标记并记录新笔记的编辑前快照', (tester) async {
    final noteA = _makeNote('note-a', '笔记 A 原文');
    final noteB = _makeNote('note-b', '笔记 B 原文');
    final provider = _FakeProvider(<Note>[noteA, noteB]);
    final editorKey = GlobalKey<DesktopEditorPaneState>();
    addTearDown(provider.dispose);

    await tester.pumpWidget(
      _wrapPane(provider: provider, note: noteA, editorKey: editorKey),
    );
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(EditableText).first, '笔记 A 新内容');
    await tester.pump();
    await tester.runAsync(() async {
      await editorKey.currentState!.flushSave();
      await Future<void>.delayed(const Duration(milliseconds: 20));
    });
    await tester.pumpAndSettle();

    await tester.pumpWidget(
      _wrapPane(provider: provider, note: noteB, editorKey: editorKey),
    );
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(EditableText).first, '笔记 B 新内容');
    await tester.pump();
    await tester.runAsync(() async {
      await editorKey.currentState!.flushSave();
      await Future<void>.delayed(const Duration(milliseconds: 20));
    });
    await tester.pumpAndSettle();

    final snapshotsA = await tester.runAsync(
      () => NoteEditHistoryService.instance.listSnapshots(noteA.id),
    );
    final snapshotsB = await tester.runAsync(
      () => NoteEditHistoryService.instance.listSnapshots(noteB.id),
    );

    expect(snapshotsA!.length, 1);
    expect(snapshotsA.first.content, '笔记 A 原文');
    expect(snapshotsB!.length, 1);
    expect(snapshotsB.first.content, '笔记 B 原文');
  });
}
