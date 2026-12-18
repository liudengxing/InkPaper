// ============================================================
// B3 WebDAV「包含录音」（方案 6.3）
//   - 开关默认关：不开启时 backup 的 notes.json 没有 recordingManifest，
//     也不会上传 recordings/ 下的文件
//   - 开启后 backup 上传录音并在 notes.json 带 recordingManifest
//   - 另一台机器 restore 后 note_recordings + 录音文件还原
// ============================================================

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/models/note_model.dart';
import 'package:inkpaper/models/note_recording.dart';
import 'package:inkpaper/models/webdav_config.dart';
import 'package:inkpaper/services/database_service.dart';
import 'package:inkpaper/services/note_recording_repository.dart';
import 'package:inkpaper/services/webdav_service.dart';
import 'package:inkpaper/services/webdav_sync_engine.dart';
import 'package:inkpaper/utils/attachment_cache.dart';
import 'package:inkpaper/utils/thumb_cache.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:webdav_client/webdav_client.dart' as webdav;

class _FakePathProvider extends PathProviderPlatform
    with MockPlatformInterfaceMixin {
  _FakePathProvider(this.root);

  final String root;

  @override
  Future<String?> getApplicationDocumentsPath() async => root;

  @override
  Future<String?> getTemporaryPath() async => root;

  @override
  Future<String?> getApplicationSupportPath() async => root;
}

class _FakeWebDavService implements WebDavService {
  _FakeWebDavService(this._config);

  WebDavConfig? _config;

  final Map<String, List<int>> files = <String, List<int>>{};
  final Set<String> directories = <String>{};
  final List<String> uploads = <String>[];

  @override
  WebDavConfig? get config => _config;

  @override
  Future<void> initialize(WebDavConfig config) async {
    _config = config;
  }

  @override
  Future<bool> testConnection() async => true;

  @override
  Future<void> createFolder(String path) async {
    directories.add(path);
  }

  @override
  Future<bool> exists(String path) async {
    if (files.containsKey(path)) {
      return true;
    }
    return directories.contains(path) || directories.contains('$path/');
  }

  @override
  Future<void> uploadFile(String remotePath, String content) async {
    files[remotePath] = utf8.encode(content);
    uploads.add(remotePath);
  }

  @override
  Future<void> uploadBinaryFile(String remotePath, List<int> bytes) async {
    files[remotePath] = List<int>.from(bytes);
    uploads.add(remotePath);
  }

  @override
  Future<void> uploadFileFromPath(String remotePath, String localPath) async {
    files[remotePath] = await File(localPath).readAsBytes();
    uploads.add(remotePath);
  }

  @override
  Future<String> downloadFile(String remotePath) async {
    final bytes = files[remotePath];
    if (bytes == null) {
      throw Exception('远程文件不存在：$remotePath');
    }
    return utf8.decode(bytes);
  }

  @override
  Future<List<int>> downloadBinaryFile(String remotePath) async {
    final bytes = files[remotePath];
    if (bytes == null) {
      throw Exception('远程文件不存在：$remotePath');
    }
    return List<int>.from(bytes);
  }

  @override
  Future<void> downloadFileToPath(String remotePath, String localPath) async {
    final bytes = files[remotePath];
    if (bytes == null) {
      throw Exception('远程文件不存在：$remotePath');
    }
    final target = File(localPath);
    await target.parent.create(recursive: true);
    await target.writeAsBytes(bytes);
  }

  @override
  Future<void> deleteFile(String remotePath) async {
    files.remove(remotePath);
  }

  @override
  Future<List<webdav.File>> listFiles(String path) async {
    final prefix = path.endsWith('/') ? path : '$path/';
    return files.keys
        .where((key) => key.startsWith(prefix))
        .map((key) => webdav.File(name: p.basename(key), path: key))
        .toList();
  }

  @override
  Future<webdav.File?> getFileInfo(String path) async {
    if (!files.containsKey(path)) {
      return null;
    }
    return webdav.File(name: p.basename(path), path: path);
  }

  @override
  Future<void> moveFile(String fromPath, String toPath) async {
    final bytes = files.remove(fromPath);
    if (bytes != null) {
      files[toPath] = bytes;
    }
  }

  @override
  Future<void> copyFile(
    String fromPath,
    String toPath, {
    bool overwrite = false,
  }) async {
    final bytes = files[fromPath];
    if (bytes != null) {
      files[toPath] = List<int>.from(bytes);
    }
  }

  @override
  void dispose() {}
}

Future<Database> _openMemoryDb() async {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;
  return databaseFactory.openDatabase(
    inMemoryDatabasePath,
    options: OpenDatabaseOptions(
      version: DatabaseService.schemaVersion,
      singleInstance: false,
      onCreate: (db, version) => DatabaseService.createSchema(db),
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory rootA;
  late Directory rootB;
  late Directory thumbsDir;
  late Database dbA;
  late Database dbB;
  late _FakeWebDavService dav;

  const baseConfig = WebDavConfig(
    serverUrl: 'https://dav.example.com',
    username: 'u',
    password: 'p',
  );

  const withRecordings = WebDavConfig(
    serverUrl: 'https://dav.example.com',
    username: 'u',
    password: 'p',
    backupRecordings: true,
  );

  void useMachine(Directory root, Database db) {
    PathProviderPlatform.instance = _FakePathProvider(root.path);
    AttachmentCache.instance.debugSetImagesDir(p.join(root.path, 'images'));
    DatabaseService.debugOverrideDatabase(db);
  }

  setUp(() async {
    rootA = Directory.systemTemp.createTempSync('inkpaper_davrec_a');
    rootB = Directory.systemTemp.createTempSync('inkpaper_davrec_b');
    thumbsDir = Directory.systemTemp.createTempSync('inkpaper_davrec_thumbs');
    dbA = await _openMemoryDb();
    dbB = await _openMemoryDb();
    dav = _FakeWebDavService(baseConfig);
    ThumbCache.instance.debugSeed(dirPath: thumbsDir.path);
    ThumbCache.instance.debugSetEncoder(
      (bytes, width, lossless) async =>
          ThumbCache.debugEncode(bytes, width, lossless: lossless),
    );
    ThumbCache.instance.debugSetAutoGenerateOnMiss(false);
    ThumbCache.instance.debugSetNativeDecoder((path, width) async => null);
  });

  tearDown(() async {
    await ThumbCache.instance.debugSettle();
    DatabaseService.debugOverrideDatabase(null);
    AttachmentCache.instance.debugSetImagesDir(null);
    await dbA.close();
    await dbB.close();
    for (final dir in <Directory>[rootA, rootB, thumbsDir]) {
      if (dir.existsSync()) {
        dir.deleteSync(recursive: true);
      }
    }
  });

  /// 在 root 里造一条笔记 + 一段录音（wav 字节固定）。
  Future<void> seedRecording(
    Directory root,
    String noteId,
    String recordingId,
  ) async {
    final data = Uint8List.fromList(
      List<int>.generate(64, (i) => (i * 7 + 3) % 256),
    );
    final dir = Directory(p.join(root.path, 'recordings'));
    dir.createSync(recursive: true);
    File(p.join(dir.path, '$recordingId.wav')).writeAsBytesSync(data);
    await DatabaseService().saveNote(
      Note(
        id: noteId,
        content: '带录音的笔记',
        createdAt: DateTime(2026, 12, 19),
        updatedAt: DateTime(2026, 12, 19),
      ),
    );
    await NoteRecordingRepository().save(
      NoteRecording(
        recordingId: recordingId,
        noteId: noteId,
        relativePath: 'recordings/$recordingId.wav',
        durationMs: 1200,
        byteLength: data.length,
        sha256: sha256.convert(data).toString(),
        createdAt: DateTime(2026, 12, 19),
      ),
    );
  }

  test('WDREC-01 开关默认关 → backup 不带 recordingManifest，也不上传录音', () async {
    useMachine(rootA, dbA);
    await seedRecording(rootA, 'n1', 'r1');

    final stats = await WebDavSyncEngine(dav, DatabaseService()).backup();
    expect(stats.recordingUploaded, 0);

    final payload =
        jsonDecode(utf8.decode(dav.files['/InkPaper/notes.json']!)) as Map;
    expect(payload.containsKey('recordingManifest'), isFalse);
    expect(
      dav.files.keys.where((key) => key.contains('/recordings/')),
      isEmpty,
    );
  });

  test('WDREC-02 开关开 → 上传录音并写 recordingManifest；另一台机器恢复还原', () async {
    useMachine(rootA, dbA);
    await seedRecording(rootA, 'n1', 'r1');
    dav = _FakeWebDavService(withRecordings);

    final backupStats = await WebDavSyncEngine(dav, DatabaseService()).backup();
    expect(backupStats.recordingUploaded, 1);
    expect(dav.files.containsKey('/InkPaper/recordings/r1.wav'), isTrue);

    final payload =
        jsonDecode(utf8.decode(dav.files['/InkPaper/notes.json']!)) as Map;
    final manifest = payload['recordingManifest'] as List<dynamic>;
    expect(manifest, hasLength(1));
    final first = manifest.first as Map<String, dynamic>;
    expect(first['recordingId'], 'r1');
    expect(first['noteId'], 'n1');

    // 换 B 机
    useMachine(rootB, dbB);
    final restoreStats =
        await WebDavSyncEngine(dav, DatabaseService()).restore();
    expect(restoreStats.recordingRestored, 1);

    final restored = await NoteRecordingRepository().listForNote('n1');
    expect(restored.single.recordingId, 'r1');
    expect(
      File(p.join(rootB.path, 'recordings', 'r1.wav')).existsSync(),
      isTrue,
    );
  });

  test('WDREC-03 已删除的笔记（不在 notes 里）的录音不进新备份', () async {
    useMachine(rootA, dbA);
    await seedRecording(rootA, 'n1', 'r1');
    await seedRecording(rootA, 'n2', 'r2'); // n2 软删 → 不在 getNotes 里
    await DatabaseService().softDeleteNote('n2');
    dav = _FakeWebDavService(withRecordings);

    final stats = await WebDavSyncEngine(dav, DatabaseService()).backup();
    expect(stats.recordingUploaded, 1);
    expect(dav.files.containsKey('/InkPaper/recordings/r1.wav'), isTrue);
    expect(dav.files.containsKey('/InkPaper/recordings/r2.wav'), isFalse);
  });
}
