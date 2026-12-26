import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/screens/note_edit_history_screen.dart';
import 'package:inkpaper/services/database_service.dart';
import 'package:inkpaper/services/webdav_folder_sync.dart';
import 'package:inkpaper/utils/snackbar_utils.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

Future<Database> _openInMemoryDb() async {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;

  return databaseFactory.openDatabase(
    inMemoryDatabasePath,
    options: OpenDatabaseOptions(
      version: DatabaseService.schemaVersion,
      singleInstance: false,
      onCreate: (db, version) async {
        await DatabaseService.createSchema(db);
      },
    ),
  );
}

void main() {
  group('WebDavFolderSyncEngine missing-asset cooldown', () {
    setUp(WebDavFolderSyncEngine.clearMissingAssetCooldown);
    tearDown(WebDavFolderSyncEngine.clearMissingAssetCooldown);

    test('expires after 30 minutes and clears immediately on demand', () {
      const key = '0123456789abcdef01234567.png';
      final t0 = DateTime.utc(2026, 12, 26, 12);

      expect(WebDavFolderSyncEngine.isAssetInCooldown(key, now: t0), isFalse);

      WebDavFolderSyncEngine.recordMissingAsset(key, now: t0);
      expect(
        WebDavFolderSyncEngine.isAssetInCooldown(
          key,
          now: t0.add(const Duration(minutes: 29, seconds: 59)),
        ),
        isTrue,
      );
      expect(
        WebDavFolderSyncEngine.isAssetInCooldown(
          key,
          now: t0.add(WebDavFolderSyncEngine.missingAssetCooldownDuration),
        ),
        isFalse,
      );

      WebDavFolderSyncEngine.recordMissingAsset(key, now: t0);
      expect(WebDavFolderSyncEngine.isAssetInCooldown(key, now: t0), isTrue);

      WebDavFolderSyncEngine.clearMissingAssetCooldown();
      expect(WebDavFolderSyncEngine.isAssetInCooldown(key, now: t0), isFalse);
    });
  });

  group('NoteEditHistoryScreen local-only hint', () {
    late Database db;

    setUp(() async {
      db = await _openInMemoryDb();
      DatabaseService.debugOverrideDatabase(db);
    });

    tearDown(() async {
      DatabaseService.debugOverrideDatabase(null);
      await db.close();
    });

    testWidgets('displays local-only caption in empty state', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: NoteEditHistoryScreen(noteId: 'missing-note-id'),
        ),
      );
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 200)),
      );
      await tester.pumpAndSettle();

      expect(find.text('历史版本仅保存在本机，不随 WebDAV 同步'), findsOneWidget);
    });
  });

  group('SnackBarUtils.showWarning', () {
    testWidgets('accepts maxLines: 5 and renders message', (tester) async {
      const message = '第一行\n第二行\n第三行\n第四行\n第五行';

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () {
                  SnackBarUtils.showWarning(
                    context,
                    message,
                    maxLines: 5,
                  );
                },
                child: const Text('触发'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('触发'));
      await tester.pumpAndSettle();

      final textWidget = tester.widget<Text>(find.text(message));
      expect(textWidget.maxLines, 5);
    });
  });
}
