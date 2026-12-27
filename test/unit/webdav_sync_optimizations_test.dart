import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/models/webdav_transfer_result.dart';
import 'package:inkpaper/screens/note_edit_history_screen.dart';
import 'package:inkpaper/services/database_service.dart';
import 'package:inkpaper/services/webdav_folder_sync.dart';
import 'package:inkpaper/services/webdav_service.dart';
import 'package:inkpaper/utils/snackbar_utils.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _FakeResponse {
  const _FakeResponse(this.statusCode, {this.headers});

  final int statusCode;
  final Object? headers;
}

class _FakeDioException implements Exception {
  const _FakeDioException(this.statusCode, {this.headers});

  final int statusCode;
  final Object? headers;

  _FakeResponse get response => _FakeResponse(statusCode, headers: headers);
}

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

  group('runWebDavWithRetry', () {
    test('retries HTTP 503 with exponential backoff and succeeds on attempt 3',
        () async {
      final delays = <Duration>[];
      var attempts = 0;

      final result = await runWebDavWithRetry<String>(
        () async {
          attempts++;
          if (attempts < 3) {
            throw const _FakeDioException(503);
          }
          return 'ok';
        },
        sleep: (delay) async => delays.add(delay),
      );

      expect(result, 'ok');
      expect(attempts, 3);
      expect(
        delays,
        const <Duration>[
          Duration(seconds: 1),
          Duration(seconds: 2),
        ],
      );
    });

    test('retries HTTP 429 with exponential backoff and succeeds on attempt 3',
        () async {
      final delays = <Duration>[];
      var attempts = 0;

      final result = await runWebDavWithRetry<String>(
        () async {
          attempts++;
          if (attempts < 3) {
            throw const _FakeDioException(429);
          }
          return 'ok';
        },
        sleep: (delay) async => delays.add(delay),
      );

      expect(result, 'ok');
      expect(attempts, 3);
      expect(
        delays,
        const <Duration>[
          Duration(seconds: 1),
          Duration(seconds: 2),
        ],
      );
    });

    test('respects numeric Retry-After header seconds clamped to maxDelay',
        () async {
      final delays = <Duration>[];
      var attempts = 0;

      final result = await runWebDavWithRetry<String>(
        () async {
          attempts++;
          if (attempts == 1) {
            throw const _FakeDioException(
              503,
              headers: <String, List<String>>{
                'Retry-After': <String>['3'],
              },
            );
          }
          if (attempts == 2) {
            throw const _FakeDioException(
              503,
              headers: <String, String>{
                'retry-after': '20',
              },
            );
          }
          if (attempts == 3) {
            throw const _FakeDioException(
              503,
              headers: <String, String>{
                'retry-after': 'invalid-date',
              },
            );
          }
          return 'ok';
        },
        sleep: (delay) async => delays.add(delay),
      );

      expect(result, 'ok');
      expect(attempts, 4);
      expect(
        delays,
        const <Duration>[
          Duration(seconds: 3),
          Duration(seconds: 16),
          Duration(seconds: 4),
        ],
      );
    });

    test('does not retry HTTP 404 or HTTP 401', () async {
      for (final status in const <int>[404, 401]) {
        final delays = <Duration>[];
        var attempts = 0;

        await expectLater(
          runWebDavWithRetry<void>(
            () async {
              attempts++;
              throw _FakeDioException(status);
            },
            sleep: (delay) async => delays.add(delay),
          ),
          throwsA(isA<_FakeDioException>()),
        );

        expect(attempts, 1);
        expect(delays, isEmpty);
      }
    });

    test('rethrows after exhausting maxAttempts', () async {
      final delays = <Duration>[];
      var attempts = 0;

      await expectLater(
        runWebDavWithRetry<void>(
          () async {
            attempts++;
            throw WebDavException('上传', '/note.json', '503', statusCode: 503);
          },
          sleep: (delay) async => delays.add(delay),
        ),
        throwsA(isA<WebDavException>()),
      );

      expect(attempts, 5);
      expect(
        delays,
        const <Duration>[
          Duration(seconds: 1),
          Duration(seconds: 2),
          Duration(seconds: 4),
          Duration(seconds: 8),
        ],
      );
    });
  });

  group('WebDavTransferResult', () {
    test('roundtrips sync operation fields through json', () {
      final finishedAt = DateTime.utc(2026, 12, 27, 5, 30);
      final original = WebDavTransferResult(
        isBackup: true,
        operation: 'sync',
        success: true,
        finishedAt: finishedAt,
        notes: 3,
        downloaded: 2,
        deleted: 1,
        conflicts: 1,
        resources: 4,
        errors: 1,
        errorSamples: const <String>['note-1 failed'],
        message: 'note-1 failed',
        rateLimited: true,
      );

      final decoded = WebDavTransferResult.fromJson(original.toJson());
      expect(decoded.isSync, isTrue);
      expect(decoded.operation, 'sync');
      expect(decoded.notes, 3);
      expect(decoded.downloaded, 2);
      expect(decoded.deleted, 1);
      expect(decoded.conflicts, 1);
      expect(decoded.resources, 4);
      expect(decoded.errors, 1);
      expect(decoded.errorSamples, const <String>['note-1 failed']);
      expect(decoded.message, 'note-1 failed');
      expect(decoded.rateLimited, isTrue);
    });

    test('falls back to backup/restore for legacy json without operation', () {
      final backupJson = <String, dynamic>{
        'isBackup': true,
        'success': true,
        'finishedAt': '2026-12-27T05:30:00.000Z',
        'notes': 2,
      };
      final backup = WebDavTransferResult.fromJson(backupJson);
      expect(backup.operation, 'backup');
      expect(backup.isSync, isFalse);
      expect(backup.downloaded, 0);
      expect(backup.deleted, 0);
      expect(backup.conflicts, 0);

      final restoreJson = <String, dynamic>{
        'isBackup': false,
        'success': true,
        'finishedAt': '2026-12-27T05:30:00.000Z',
        'notes': 5,
      };
      final restore = WebDavTransferResult.fromJson(restoreJson);
      expect(restore.operation, 'restore');
      expect(restore.isSync, isFalse);
    });
  });

  group('syncSnapshotShardKey and SyncAssetRef bundle', () {
    test('syncSnapshotShardKey is deterministic single lowercase hex char', () {
      final hexChar = RegExp(r'^[0-9a-f]$');
      for (final id in const <String>['note-1', 'note-2', 'abc', '中文笔记']) {
        final key = syncSnapshotShardKey(id);
        expect(key, matches(hexChar));
        expect(syncSnapshotShardKey(id), key);
      }
    });

    test('SyncAssetRef bundle roundtrips through SyncNoteFile json', () {
      final now = DateTime.utc(2026, 12, 27, 6);
      final note = SyncNoteFile(
        id: 'n-bundle',
        content: '![img](file:///tmp/a.png)',
        createdAt: now,
        updatedAt: now,
        tags: const <String>[],
        isPinned: false,
        reminderTime: null,
        deleted: false,
        deletedAt: null,
        hash: 'a' * 40,
        deviceId: 'dev-1',
        rev: 1,
        assets: const <SyncAssetRef>[
          SyncAssetRef(
            ref: 'file:///tmp/a.png',
            name: '0123456789abcdef01234567.png',
            size: 123,
            bundle: 'bundle_2026-12-27_0.zip',
          ),
          SyncAssetRef(
            ref: 'file:///tmp/b.png',
            name: 'fedcba9876543210fedcba98.png',
            size: 456,
          ),
        ],
      );

      final json = note.toJson();
      final decoded = SyncNoteFile.fromJson(json);
      expect(decoded.assets, hasLength(2));
      expect(decoded.assets[0].bundle, 'bundle_2026-12-27_0.zip');
      expect(decoded.assets[1].bundle, isNull);
      final rawAssets = json['assets'] as List<dynamic>;
      expect((rawAssets[1] as Map).containsKey('bundle'), isFalse);
    });
  });
}
