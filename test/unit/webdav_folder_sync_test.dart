import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/models/note_model.dart';
import 'package:inkpaper/models/webdav_config.dart';
import 'package:inkpaper/services/database_service.dart';
import 'package:inkpaper/services/webdav_folder_sync.dart';
import 'package:inkpaper/services/webdav_service.dart';
import 'package:inkpaper/services/webdav_sync_engine.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:webdav_client/webdav_client.dart' as webdav;

/// 1×1 的 PNG，够小但确实是可解码的图片字节。
final Uint8List _tinyPng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
);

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

/// 内存版 WebDAV 服务（与 webdav_roundtrip_test 同构）：只实现引擎会用到的方法。
class _FakeWebDavService implements WebDavService {
  _FakeWebDavService(this._config);

  final WebDavConfig? _config;

  final Map<String, List<int>> files = <String, List<int>>{};
  final Set<String> directories = <String>{};
  final List<String> uploads = <String>[];
  final List<String> downloads = <String>[];
  final List<String> binaryDownloads = <String>[];
  final List<String> deletions = <String>[];
  final Map<String, ({String? eTag, DateTime? mTime})> fileMeta =
      <String, ({String? eTag, DateTime? mTime})>{};

  /// 设置后，下一次 uploadFile 会抛异常（模拟网络中断）。
  bool failNextUpload = false;
  String? delayPut;
  String? delayedBody;

  void Function(String path)? beforeUpload;
  void Function(String path)? beforeUploadFileFromPath;
  Future<void> Function(String path)? beforeDownload;
  void Function(String path)? beforeDelete;

  @override
  WebDavConfig? get config => _config;

  @override
  Future<void> initialize(WebDavConfig config) async {}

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
    beforeUpload?.call(remotePath);
    if (delayPut == remotePath) {
      delayedBody = content;
      delayPut = null;
      throw WebDavException('upload', remotePath, 'timeout', statusCode: 504);
    }
    if (failNextUpload) {
      failNextUpload = false;
      throw WebDavException('upload', remotePath, 'simulated network failure');
    }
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
    beforeUploadFileFromPath?.call(remotePath);
    files[remotePath] = await File(localPath).readAsBytes();
    uploads.add(remotePath);
  }

  @override
  Future<String> downloadFile(String remotePath) async {
    downloads.add(remotePath);
    final hook = beforeDownload;
    if (hook != null) {
      await hook(remotePath);
    }
    final bytes = files[remotePath];
    if (bytes == null) {
      throw WebDavException('download', remotePath, 'missing', statusCode: 404);
    }
    return utf8.decode(bytes);
  }

  @override
  Future<List<int>> downloadBinaryFile(String remotePath) async {
    binaryDownloads.add(remotePath);
    final bytes = files[remotePath];
    if (bytes == null) {
      throw WebDavException('download', remotePath, 'missing', statusCode: 404);
    }
    return List<int>.from(bytes);
  }

  @override
  Future<void> downloadFileToPath(String remotePath, String localPath) async {
    final bytes = files[remotePath];
    if (bytes == null) {
      throw WebDavException('download', remotePath, 'missing', statusCode: 404);
    }
    final target = File(localPath);
    await target.parent.create(recursive: true);
    await target.writeAsBytes(bytes);
  }

  @override
  Future<void> deleteFile(String remotePath) async {
    beforeDelete?.call(remotePath);
    deletions.add(remotePath);
    files.remove(remotePath);
  }

  @override
  Future<List<webdav.File>> listFiles(String path) async {
    final prefix = path.endsWith('/') ? path : '$path/';
    return files.keys.where((key) => key.startsWith(prefix)).map((key) {
      final meta = fileMeta[key];
      return webdav.File(
        name: p.basename(key),
        path: key,
        eTag: meta?.eTag,
        mTime: meta?.mTime,
      );
    }).toList();
  }

  @override
  Future<webdav.File?> getFileInfo(String path) async {
    if (!files.containsKey(path)) {
      return null;
    }
    final meta = fileMeta[path];
    return webdav.File(
      name: p.basename(path),
      path: path,
      eTag: meta?.eTag,
      mTime: meta?.mTime,
    );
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
    if (bytes == null) {
      throw WebDavException('download', fromPath, 'missing', statusCode: 404);
    }
    if (overwrite || !files.containsKey(toPath)) {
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
  late Database dbA;
  late Database dbB;
  late _FakeWebDavService dav;

  const config = WebDavConfig(
    serverUrl: 'https://dav.example.com',
    username: 'u',
    password: 'p',
  );
  const manifestPath = '/InkPaper/sync/manifest.json';
  const notePath = '/InkPaper/sync/notes/note-1.json';

  void useMachine(Directory root, Database db) {
    PathProviderPlatform.instance = _FakePathProvider(root.path);
    DatabaseService.debugOverrideDatabase(db);
  }

  /// A 机时间总是早于 B 机一点，避免任何依赖「谁更晚」的偶然通过。
  WebDavFolderSyncEngine engineFor(Directory root, String name, int minute) {
    return WebDavFolderSyncEngine(
      dav,
      DatabaseService(),
      stateFilePath: p.join(root.path, 'sync_state.json'),
      deviceName: name,
      clock: () => DateTime(2026, 12, 20, 10, minute),
    );
  }

  Future<SyncStats> runA(int minute) async {
    useMachine(rootA, dbA);
    final stats = await engineFor(rootA, 'PC-A', minute).sync();
    return stats;
  }

  Future<SyncStats> runB(int minute) async {
    useMachine(rootB, dbB);
    final stats = await engineFor(rootB, 'PC-B', minute).sync();
    return stats;
  }

  Map<String, dynamic> manifest() => jsonDecode(
        utf8.decode(dav.files[manifestPath]!),
      ) as Map<String, dynamic>;

  Future<Map<String, Note>> activeNotes() async {
    final notes = await DatabaseService().getNotes();
    return <String, Note>{for (final n in notes) n.id: n};
  }

  Future<Map<String, Note>> deletedNotes() async {
    final notes = await DatabaseService().getDeletedNotes();
    return <String, Note>{for (final n in notes) n.id: n};
  }

  Note makeNote(String id, String content, {int hour = 10}) => Note(
        id: id,
        content: content,
        createdAt: DateTime(2026, 12, 20, hour),
        updatedAt: DateTime(2026, 12, 20, hour),
      );

  Future<void> seedSharedNote() async {
    useMachine(rootA, dbA);
    await DatabaseService().saveNote(makeNote('note-1', '共同基线'));
    expect((await runA(1)).uploaded, 1);
    expect((await runB(2)).downloaded, 1);
  }

  Future<void> editSharedNote(String content, int hour) async {
    await DatabaseService().saveNote(
      Note(
        id: 'note-1',
        content: content,
        createdAt: DateTime(2026, 12, 20, 10),
        updatedAt: DateTime(2026, 12, 20, hour),
      ),
    );
  }

  Map<String, dynamic> stateFor(Directory root) => jsonDecode(
        File(p.join(root.path, 'sync_state.json')).readAsStringSync(),
      ) as Map<String, dynamic>;

  Object? sharedNoteBase(Directory root) =>
      (stateFor(root)['notes'] as Map)['note-1'];

  Object? sharedNoteEntry() => (manifest()['notes'] as Map)['note-1'];

  setUp(() async {
    rootA = Directory.systemTemp.createTempSync('inkpaper_sync_a');
    rootB = Directory.systemTemp.createTempSync('inkpaper_sync_b');
    dbA = await _openMemoryDb();
    dbB = await _openMemoryDb();
    dav = _FakeWebDavService(config);
  });

  tearDown(() async {
    DatabaseService.debugOverrideDatabase(null);
    await dbA.close();
    await dbB.close();
    for (final dir in <Directory>[rootA, rootB]) {
      if (dir.existsSync()) {
        dir.deleteSync(recursive: true);
      }
    }
  });

  test('SYNC-01 首次同步：本地备份、设备标识、双向新增笔记互通且二次同步幂等', () async {
    useMachine(rootA, dbA);
    await DatabaseService().saveNote(makeNote('note-a', 'A 机的笔记 #工作'));

    final firstA = await runA(1);
    expect(firstA.uploaded, 1);
    expect(firstA.errors, 0);

    // 首次同步前本地备份存在。
    final backupDir = Directory(p.join(rootA.path, 'sync', 'backups'));
    final backups = backupDir
        .listSync()
        .whereType<File>()
        .where((f) => p.basename(f.path).startsWith('pre_sync_'))
        .toList();
    expect(backups, hasLength(1));
    final backupJson =
        jsonDecode(backups.first.readAsStringSync()) as Map<String, dynamic>;
    expect((backupJson['notes'] as List).length, 1);

    // 远端目录协议结构。
    expect(dav.files.containsKey('/InkPaper/sync/manifest.json'), isTrue);
    expect(dav.files.containsKey('/InkPaper/sync/notes/note-a.json'), isTrue);
    final m = manifest();
    expect(m['protocol'], WebDavFolderSyncEngine.protocolVersion);
    expect((m['devices'] as Map).length, 1);
    expect((m['notes'] as Map).containsKey('note-a'), isTrue);
    final deviceFiles = dav.files.keys
        .where((k) => k.startsWith('/InkPaper/sync/devices/'))
        .toList();
    expect(deviceFiles, hasLength(1));

    // B 机有自己的一条笔记，首次同步后两边都各有两条。
    useMachine(rootB, dbB);
    await DatabaseService().saveNote(makeNote('note-b', 'B 机的笔记 #生活'));
    final firstB = await runB(2);
    expect(firstB.uploaded, 1);
    expect(firstB.downloaded, 1);
    expect(firstB.errors, 0);

    final notesB = await activeNotes();
    expect(notesB.keys.toSet(), <String>{'note-a', 'note-b'});
    expect(notesB['note-a']!.content, 'A 机的笔记 #工作');
    expect(notesB['note-a']!.tags, contains('工作'));

    // 两台设备各有独立设备 ID。
    final devices = manifest()['devices'] as Map<String, dynamic>;
    expect(devices.length, 2);
    final stateA = jsonDecode(
      File(p.join(rootA.path, 'sync_state.json')).readAsStringSync(),
    ) as Map<String, dynamic>;
    final stateB = jsonDecode(
      File(p.join(rootB.path, 'sync_state.json')).readAsStringSync(),
    ) as Map<String, dynamic>;
    expect(stateA['deviceId'], isNot(stateB['deviceId']));

    // B 的第二条笔记回到 A 机；随后两边再同步都是幂等的。
    final secondA = await runA(3);
    expect(secondA.downloaded, 1);
    expect(secondA.uploaded, 0);
    expect(secondA.errors, 0);
    final notesA = await activeNotes();

    expect(notesA.keys.toSet(), <String>{'note-a', 'note-b'});
    expect(notesA['note-b']!.content, 'B 机的笔记 #生活');

    final idleA = await runA(4);
    final idleB = await runB(5);
    expect(
      idleA.uploaded + idleA.downloaded + idleA.deleted + idleA.conflicts,
      0,
    );
    expect(
      idleB.uploaded + idleB.downloaded + idleB.deleted + idleB.conflicts,
      0,
    );
  });

  test('SYNC-02 修改双向传播：A 修改 → B 获取；B 修改 → A 获取', () async {
    useMachine(rootA, dbA);
    await DatabaseService().saveNote(makeNote('note-1', '原始内容'));
    await runA(1);
    await runB(2);

    // A 修改并同步。
    useMachine(rootA, dbA);
    await DatabaseService().saveNote(
      Note(
        id: 'note-1',
        content: '原始内容 + A 追加',
        createdAt: DateTime(2026, 12, 20, 10),
        updatedAt: DateTime(2026, 12, 20, 11),
      ),
    );
    final upA = await runA(3);
    expect(upA.uploaded, 1);
    expect(upA.conflicts, 0);

    final downB = await runB(4);
    expect(downB.downloaded, 1);
    expect(downB.conflicts, 0);
    final notesB = await activeNotes();
    expect(notesB['note-1']!.content, '原始内容 + A 追加');

    // B 修改并同步，A 再拉取。
    useMachine(rootB, dbB);
    await DatabaseService().saveNote(
      Note(
        id: 'note-1',
        content: '原始内容 + A 追加 + B 补充',
        createdAt: DateTime(2026, 12, 20, 10),
        updatedAt: DateTime(2026, 12, 20, 12),
      ),
    );
    final upB = await runB(5);
    expect(upB.uploaded, 1);
    expect(upB.conflicts, 0);

    final downA = await runA(6);
    expect(downA.downloaded, 1);
    expect(downA.conflicts, 0);
    final notesA = await activeNotes();
    expect(notesA['note-1']!.content, '原始内容 + A 追加 + B 补充');
  });

  test('SYNC-03 离线并发修改：冲突保留双版本，两端最终都有 A 版与 B 版', () async {
    useMachine(rootA, dbA);
    await DatabaseService().saveNote(makeNote('note-1', '共同基线'));
    await runA(1);
    await runB(2);

    // 离线：两台设备各自修改同一条笔记。
    useMachine(rootA, dbA);
    await DatabaseService().saveNote(
      Note(
        id: 'note-1',
        content: 'A 的离线版本',
        createdAt: DateTime(2026, 12, 20, 10),
        updatedAt: DateTime(2026, 12, 20, 11),
      ),
    );
    useMachine(rootB, dbB);
    await DatabaseService().saveNote(
      Note(
        id: 'note-1',
        content: 'B 的离线版本',
        createdAt: DateTime(2026, 12, 20, 10),
        updatedAt: DateTime(2026, 12, 20, 11, 30),
      ),
    );

    // A 先同步上去。
    final upA = await runA(3);
    expect(upA.uploaded, 1);
    expect(upA.conflicts, 0);

    // B 同步：检测到冲突，B 版本留在原笔记，A 版本另存冲突副本。
    final syncB = await runB(4);
    expect(syncB.conflicts, 1);
    expect(syncB.errors, 0);
    final notesB = await activeNotes();
    expect(notesB.length, 2, reason: '原笔记 + 1 条冲突副本，不能丢任何一个版本');
    expect(notesB['note-1']!.content, 'B 的离线版本');
    final copyB = notesB.values.firstWhere((n) => n.id != 'note-1');
    expect(copyB.content, contains('同步冲突副本'));
    expect(copyB.content, contains('A 的离线版本'));

    // 冲突日志落盘。
    final log = await readSyncConflictLog(
      stateFilePath: p.join(rootB.path, 'sync_state.json'),
    );
    expect(log, hasLength(1));
    expect(log.first['kind'], 'both_edited');
    expect(log.first['noteId'], 'note-1');
    expect(log.first['conflictCopyId'], copyB.id);

    // A 再同步：拿到 B 版本作为原笔记 + 冲突副本，两端内容集合一致。
    final pullA = await runA(5);
    expect(pullA.errors, 0);
    expect(pullA.conflicts, 0);
    expect(pullA.downloaded, greaterThanOrEqualTo(1));
    final notesA = await activeNotes();
    expect(notesA['note-1']!.content, 'B 的离线版本');
    expect(notesA.containsKey(copyB.id), isTrue);
    expect(notesA[copyB.id]!.content, contains('A 的离线版本'));

    // 两端静默。
    final idleB = await runB(6);
    expect(idleB.conflicts, 0);
    expect(idleB.uploaded, 0);
    expect(idleB.downloaded, 0);
  });

  test('SYNC-04 删除传播：墓碑写入 manifest、活动文件归档到 trash、对端进入最近删除且可恢复', () async {
    useMachine(rootA, dbA);
    await DatabaseService().saveNote(makeNote('note-del', '将被删除的笔记'));
    await runA(1);
    await runB(2);

    useMachine(rootA, dbA);
    await DatabaseService().softDeleteNote('note-del');
    final delA = await runA(3);
    expect(delA.deleted, 1);
    expect(delA.errors, 0);

    // 远端：旧正文暂留，墓碑落入 manifest，trash 里保留可恢复的归档。
    expect(dav.files.containsKey('/InkPaper/sync/notes/note-del.json'), isTrue);
    expect(dav.files.containsKey('/InkPaper/sync/trash/note-del.json'), isTrue);
    final entry = (manifest()['notes'] as Map)[p.basename('note-del')] as Map;
    expect(entry['deleted'], isTrue);
    expect(entry['deletedAt'], isNotNull);
    expect(entry['hash'], deletedNoteHash('note-del'));

    // B 同步后本地进入最近删除（不再出现在活动列表）。
    final delB = await runB(4);
    expect(delB.deleted, 1);
    expect(delB.errors, 0);
    expect((await activeNotes()).containsKey('note-del'), isFalse);
    final deletedB = await deletedNotes();
    expect(deletedB.containsKey('note-del'), isTrue);
    expect(deletedB['note-del']!.content, '将被删除的笔记');

    // 再同步幂等。
    final idleA = await runA(5);
    final idleB = await runB(6);
    expect(idleA.deleted + idleA.downloaded + idleA.uploaded, 0);
    expect(idleB.deleted + idleB.downloaded + idleB.uploaded, 0);

    // 最近删除里可以恢复（数据没有真的消失）。
    useMachine(rootB, dbB);
    await DatabaseService().restoreDeletedNote('note-del');
    expect((await activeNotes()).containsKey('note-del'), isTrue);
  });

  test('SYNC-05 删除 vs 修改：已删除的一边不会抹掉另一边更晚的修改', () async {
    useMachine(rootA, dbA);
    await DatabaseService().saveNote(makeNote('note-x', '基线内容'));
    await runA(1);
    await runB(2);

    // A 删除并同步。
    useMachine(rootA, dbA);
    await DatabaseService().softDeleteNote('note-x');
    await runA(3);

    // B 在不知情的情况下修改并同步。
    useMachine(rootB, dbB);
    await DatabaseService().saveNote(
      Note(
        id: 'note-x',
        content: 'B 的修改不能被删除吞掉',
        createdAt: DateTime(2026, 12, 20, 10),
        updatedAt: DateTime(2026, 12, 20, 12),
      ),
    );
    final syncB = await runB(4);
    expect(syncB.conflicts, 1);
    expect(syncB.errors, 0);
    final notesB = await activeNotes();
    expect(notesB['note-x']!.content, 'B 的修改不能被删除吞掉');

    // 远端被复活（覆盖墓碑），A 同步后也找回这条修改。
    final entry = (manifest()['notes'] as Map)['note-x'] as Map;
    expect(entry['deleted'], isFalse);
    final pullA = await runA(5);
    expect(pullA.conflicts, 1);
    final notesA = await activeNotes();
    expect(notesA['note-x']!.content, 'B 的修改不能被删除吞掉');
  });

  test('SYNC-06 图片附件：内容寻址上传、对端下载并改写为本地路径', () async {
    useMachine(rootA, dbA);
    final imagesDir = Directory(p.join(rootA.path, 'images'))
      ..createSync(recursive: true);
    final imageFile = File(p.join(imagesDir.path, 'photo.png'))
      ..writeAsBytesSync(_tinyPng);
    final ref = 'file://${imageFile.path}';
    await DatabaseService().saveNote(
      makeNote('note-img', '看图 ![图]($ref) 结束'),
    );

    final upA = await runA(1);
    expect(upA.uploaded, 1);
    expect(upA.resourceUploaded, 1);
    expect(upA.errors, 0);
    final digest = sha1.convert(_tinyPng).toString();
    final assetName = '${digest.substring(0, 24)}.png';
    expect(dav.files.containsKey('/InkPaper/sync/assets/$assetName'), isTrue);

    // 笔记文件里记录了原始引用与内容寻址名。
    final record = jsonDecode(
      utf8.decode(dav.files['/InkPaper/sync/notes/note-img.json']!),
    ) as Map<String, dynamic>;
    final assets = record['assets'] as List<dynamic>;
    expect(assets, hasLength(1));
    expect((assets.first as Map)['ref'], ref);
    expect((assets.first as Map)['name'], assetName);

    // B 同步：下载图片到自己的 images 目录并改写正文里的引用。
    final downB = await runB(2);
    expect(downB.downloaded, 1);
    expect(downB.errors, 0);
    final notesB = await activeNotes();
    final contentB = notesB['note-img']!.content;
    expect(contentB, isNot(contains(ref)));
    expect(contentB, contains('sync_$assetName'));
    final localPathB = p.join(rootB.path, 'images', 'sync_$assetName');
    expect(File(localPathB).existsSync(), isTrue);
    expect(File(localPathB).readAsBytesSync(), _tinyPng);

    // B 回传时不应重复上传同一个资源文件。
    final idleB = await runB(3);
    expect(idleB.uploaded, 0);
    expect(idleB.resourceUploaded, 0);
    // A 再同步也不应重复上传（基线已一致，内容没变）。
    final idleA = await runA(4);
    expect(idleA.uploaded, 0);
    expect(idleA.resourceUploaded, 0);
  });

  test('SYNC-07 笔记文件损坏（指纹不一致）计入错误但不影响其它笔记同步', () async {
    useMachine(rootA, dbA);
    await DatabaseService().saveNote(makeNote('good', '好笔记'));
    await runA(1);

    // 伪造一条 manifest 里有、但内容被篡改的远端笔记。
    useMachine(rootB, dbB);
    await DatabaseService().saveNote(makeNote('bad', 'B 的坏前身'));
    await runB(2);
    const badFile = '/InkPaper/sync/notes/bad.json';
    final badRecord =
        jsonDecode(utf8.decode(dav.files[badFile]!)) as Map<String, dynamic>;
    badRecord['content'] = '被篡改的正文';
    dav.files[badFile] = utf8.encode(jsonEncode(badRecord));

    // A 新增一条笔记后同步：坏笔记报错，好笔记照常上传。
    useMachine(rootA, dbA);
    await DatabaseService().saveNote(makeNote('new-a', 'A 的新笔记'));
    final stats = await runA(3);
    expect(stats.errors, greaterThanOrEqualTo(1));
    expect(stats.errorSamples.join('\n'), contains('bad'));
    expect(stats.uploaded, 1);
    expect(dav.files.containsKey('/InkPaper/sync/notes/new-a.json'), isTrue);
  });

  test('SYNC-08 远端协议版本更高时拒绝写入，本地与远端都保持原样', () async {
    useMachine(rootA, dbA);
    await DatabaseService().saveNote(makeNote('n1', '内容'));
    dav.files['/InkPaper/sync/manifest.json'] = utf8.encode(
      jsonEncode(<String, dynamic>{
        'protocol': WebDavFolderSyncEngine.protocolVersion + 1,
        'notes': <String, dynamic>{},
        'devices': <String, dynamic>{},
      }),
    );
    final before = Map<String, List<int>>.from(dav.files);
    final uploadsBefore = dav.uploads.length;

    useMachine(rootA, dbA);
    await expectLater(
      engineFor(rootA, 'PC-A', 9).sync(),
      throwsA(isA<WebDavSyncProtocolException>()),
    );
    expect(dav.uploads.length, uploadsBefore);
    expect(dav.files.keys.toSet(), before.keys.toSet());
    expect((await activeNotes()).containsKey('n1'), isTrue);
  });

  test('SYNC-09 单条笔记上传失败：计入错误、基线不推进、清单不包含新内容，重试后恢复', () async {
    useMachine(rootA, dbA);
    await DatabaseService().saveNote(makeNote('n1', '第一次上传'));
    // 第一次同步正常建立结构。
    await runA(1);

    // 修改后再次同步，模拟上传笔记文件时网络失败。
    useMachine(rootA, dbA);
    await DatabaseService().saveNote(
      Note(
        id: 'n1',
        content: '第二次修改',
        createdAt: DateTime(2026, 12, 20, 10),
        updatedAt: DateTime(2026, 12, 20, 11),
      ),
    );
    final notesBefore = manifest()['notes'];
    dav.failNextUpload = true;
    final failed = await runA(2);
    expect(failed.errors, 1);
    expect(failed.errorSamples.join('\n'), contains('n1'));
    // manifest 里的笔记清单没有被推进（提交点不包含未上传成功的内容）。
    expect(jsonEncode(manifest()['notes']), jsonEncode(notesBefore));
    // 本地基线也没有推进，下次同步仍会重试上传。
    final state = jsonDecode(
      File(p.join(rootA.path, 'sync_state.json')).readAsStringSync(),
    ) as Map<String, dynamic>;
    expect(
      ((state['notes'] as Map<String, dynamic>)['n1']
          as Map<String, dynamic>)['baseHash'],
      isNot(
        syncNoteHash(
          content: '第二次修改',
          isPinned: false,
          tags: const <String>[],
        ),
      ),
    );

    // 重试成功，B 端拿到第二次修改的内容。
    final retry = await runA(3);
    expect(retry.uploaded, 1);
    expect(retry.errors, 0);
    final downB = await runB(4);
    expect(downB.downloaded, 1);
    final notesB = await activeNotes();
    expect(notesB['n1']!.content, '第二次修改');
  });

  for (final failure in <String>['网络异常', '无效 JSON', '无效清单结构', 'HTTP 404']) {
    test('清单读取遇到 $failure 时停止同步并保留本地基线', () async {
      await seedSharedNote();
      useMachine(rootA, dbA);
      await editSharedNote('待同步的本地修改', 11);
      switch (failure) {
        case '网络异常':
          dav.beforeDownload = (path) async {
            if (path == manifestPath) {
              throw WebDavException('download', path, 'simulated timeout');
            }
          };
          break;
        case '无效 JSON':
          dav.files[manifestPath] = utf8.encode('{');
          break;
        case '无效清单结构':
          final malformed = manifest();
          (malformed['notes'] as Map)['note-1'] = 'invalid entry';
          dav.files[manifestPath] = utf8.encode(jsonEncode(malformed));
          break;
        case 'HTTP 404':
          dav.files.remove(manifestPath);
          break;
      }

      final filesBefore = <String, List<int>>{
        for (final entry in dav.files.entries)
          entry.key: List<int>.of(entry.value),
      };
      final stateBefore = stateFor(rootA);
      dav.uploads.clear();
      dav.deletions.clear();

      await expectLater(
        runA(3),
        failure == 'HTTP 404' ? throwsStateError : throwsA(isA<Exception>()),
      );

      expect(dav.uploads, isEmpty);
      expect(dav.deletions, isEmpty);
      expect(dav.files, filesBefore);
      expect(stateFor(rootA), stateBefore);
      expect((await activeNotes())['note-1']!.content, '待同步的本地修改');
    });
  }

  test('首次同步收到含 404 字样的网络错误时也不会创建清单', () async {
    useMachine(rootA, dbA);
    await DatabaseService().saveNote(makeNote('note-1', '首次同步的正文'));
    dav.beforeDownload = (path) async {
      if (path == manifestPath) {
        throw WebDavException(
          'download',
          path,
          'proxy connection 404 timed out',
        );
      }
    };

    await expectLater(runA(1), throwsA(isA<Exception>()));

    expect(dav.uploads, isEmpty);
    expect(dav.deletions, isEmpty);
    expect(dav.files, isEmpty);
    expect(File(p.join(rootA.path, 'sync_state.json')).existsSync(), isFalse);
  });

  for (final failDownload in <bool>[true, false]) {
    final step = failDownload ? '下载远端正文' : '上传冲突副本';
    test('冲突时 $step 失败会保留两端原正文和基线', () async {
      await seedSharedNote();
      useMachine(rootA, dbA);
      await editSharedNote('A 的远端版本', 11);
      expect((await runA(3)).uploaded, 1);
      useMachine(rootB, dbB);
      await editSharedNote('B 的本地版本', 12);

      final bodyBefore = List<int>.of(dav.files[notePath]!);
      final entryBefore = sharedNoteEntry();
      final baseBefore = sharedNoteBase(rootB);
      dav.uploads.clear();
      if (failDownload) {
        dav.beforeDownload = (path) async {
          if (path == notePath) {
            throw WebDavException('download', path, 'simulated timeout');
          }
        };
      } else {
        dav.beforeUpload = (path) {
          if (path.startsWith('/InkPaper/sync/notes/') && path != notePath) {
            throw WebDavException('upload', path, 'simulated timeout');
          }
        };
      }

      final failed = await runB(4);
      expect(failed.errors, greaterThanOrEqualTo(1));
      expect(failed.errorSamples.join('\n'), contains('note-1'));
      expect(dav.uploads, isNot(contains(notePath)));
      expect(dav.files[notePath], bodyBefore);
      expect(sharedNoteEntry(), entryBefore);
      expect(sharedNoteBase(rootB), baseBefore);
      expect((await activeNotes())['note-1']!.content, 'B 的本地版本');
    });
  }

  test('下载远端正文期间的本地新编辑会保留，并在重试时进入冲突处理', () async {
    await seedSharedNote();
    useMachine(rootA, dbA);
    await editSharedNote('A 的远端修改', 11);
    expect((await runA(3)).uploaded, 1);
    final baseBefore = sharedNoteBase(rootB);

    dav.beforeDownload = (path) async {
      if (path == notePath) {
        dav.beforeDownload = null;
        await editSharedNote('B 在下载期间的修改', 12);
      }
    };

    final skipped = await runB(4);
    expect(skipped.errors, greaterThanOrEqualTo(1));
    expect(skipped.downloaded, 0);
    expect((await activeNotes())['note-1']!.content, 'B 在下载期间的修改');
    expect(sharedNoteBase(rootB), baseBefore);

    final retried = await runB(5);
    expect(retried.errors, 0);
    expect(retried.conflicts, 1);
    final notes = await activeNotes();
    expect(notes['note-1']!.content, 'B 在下载期间的修改');
    expect(
      notes.values.map((note) => note.content),
      anyElement(contains('A 的远端修改')),
    );
  });

  test('删除归档失败时保留远端活动正文，重试成功后才传播删除', () async {
    await seedSharedNote();
    useMachine(rootA, dbA);
    await DatabaseService().softDeleteNote('note-1');
    const archivePath = '/InkPaper/sync/trash/note-1.json';
    final bodyBefore = List<int>.of(dav.files[notePath]!);
    final entryBefore = sharedNoteEntry();
    final baseBefore = sharedNoteBase(rootA);
    dav.beforeUpload = (path) {
      if (path == archivePath) {
        throw WebDavException('upload', path, 'simulated archive failure');
      }
    };

    final failed = await runA(3);
    expect(failed.errors, greaterThanOrEqualTo(1));
    expect(failed.deleted, 0);
    expect(dav.deletions, isNot(contains(notePath)));
    expect(dav.files[notePath], bodyBefore);
    expect(sharedNoteEntry(), entryBefore);
    expect(sharedNoteBase(rootA), baseBefore);
    expect((await deletedNotes())['note-1']!.content, '共同基线');

    dav.beforeUpload = null;
    final retried = await runA(4);
    expect(retried.errors, 0);
    expect(retried.deleted, 1);
    expect(dav.files.containsKey(archivePath), isTrue);
    expect(dav.files[notePath], bodyBefore);
    expect((sharedNoteEntry() as Map?)!['deleted'], isTrue);
  });

  test('事务拒绝覆盖下载期间新增的同 ID 笔记和刚修改的置顶状态', () async {
    useMachine(rootA, dbA);
    final db = DatabaseService();
    final incoming = makeNote('note-1', '远端');
    await db.saveNote(makeNote('note-1', '本机'));
    await expectLater(
      db.applyWebDavNoteIfUnchanged(expected: null, incoming: incoming),
      throwsStateError,
    );
    final snapshot = (await db.getNoteById('note-1'))!;
    await db.saveNote(snapshot.copyWith(isPinned: true));
    await expectLater(
      db.applyWebDavNoteIfUnchanged(
        expected: snapshot,
        incoming: snapshot,
        deleteAt: DateTime(2026, 12, 21),
      ),
      throwsStateError,
    );
    final saved = (await db.getNoteById('note-1'))!;
    expect(saved.isPinned, isTrue);
    expect(saved.content, '本机');
    expect(await db.getPendingDeleteCount(), 0);
  });

  test('下载期间主动删除不能被旧快照复活，确认恢复后撤销待补交删除', () async {
    useMachine(rootA, dbA);
    final db = DatabaseService();
    await db.saveNote(makeNote('note-1', '原文'));
    final active = (await db.getNoteById('note-1'))!;
    final incoming = makeNote('note-1', '远端新版本');
    await db.softDeleteNote('note-1');
    await expectLater(
      db.applyWebDavNoteIfUnchanged(expected: active, incoming: incoming),
      throwsStateError,
    );
    expect(await db.getNoteById('note-1'), isNull);
    final deleted = (await db.getDeletedNotes()).single;
    await db.applyWebDavNoteIfUnchanged(expected: deleted, incoming: incoming);
    expect((await db.getNoteById('note-1'))!.content, '远端新版本');
    expect(await db.getDeletedNotes(), isEmpty);
    expect(await db.getPendingDeleteCount(), 0);
  });

  test('首次上传正文后清单失败，重启仍能重新提交', () async {
    useMachine(rootA, dbA);
    await DatabaseService().saveNote(makeNote('note-1', '首条笔记'));
    dav.beforeUpload = (path) {
      if (path == manifestPath && dav.files.containsKey(notePath)) {
        throw WebDavException('upload', path, 'offline');
      }
    };
    await expectLater(runA(1), throwsA(isA<WebDavException>()));
    expect(manifest()['notes'], isEmpty);
    dav.beforeUpload = null;
    expect((await runA(2)).errors, 0);
    expect((await runB(3)).errors, 0);
    expect((await activeNotes())['note-1']!.content, '首条笔记');
  });

  for (final editAgain in [false, true]) {
    test('活动正文上传后清单中断可恢复，后续编辑=$editAgain', () async {
      await seedSharedNote();
      useMachine(rootA, dbA);
      await editSharedNote('第一版', 11);
      final before = sharedNoteEntry();
      dav.beforeUpload = (path) {
        if (path == manifestPath) {
          throw WebDavException('upload', path, 'offline');
        }
      };
      await expectLater(runA(3), throwsA(isA<WebDavException>()));
      expect(sharedNoteEntry(), before);
      expect(utf8.decode(dav.files[notePath]!), contains('第一版'));
      dav.beforeUpload = null;
      if (editAgain) {
        await editSharedNote('第二版', 12);
      }
      expect((await runA(4)).errors, 0);
      expect((await runA(5)).errors, 0);
      expect((await runB(6)).errors, 0);
      final notes = await activeNotes();
      expect(notes, hasLength(1));
      expect(notes['note-1']!.content, editAgain ? '第二版' : '第一版');
    });
  }

  test('清单提交失败后允许另一台设备先同步其他笔记，再恢复本机意图', () async {
    await seedSharedNote();
    useMachine(rootA, dbA);
    await editSharedNote('A 的新编辑', 11);
    dav.beforeUpload = (path) {
      if (path == manifestPath) {
        throw WebDavException('upload', path, 'offline');
      }
    };
    await expectLater(runA(3), throwsA(isA<WebDavException>()));
    dav.beforeUpload = null;
    useMachine(rootB, dbB);
    await DatabaseService().saveNote(makeNote('other', '另一条'));
    expect((await runB(4)).errors, 0);
    expect((await runA(5)).errors, 0);
    expect((await runB(6)).errors, 0);
    final notes = await activeNotes();
    expect(notes['note-1']!.content, 'A 的新编辑');
    expect(notes['other']!.content, '另一条');
  });

  test('正文 PUT 超时但服务端稍后完成，重试可补交清单', () async {
    await seedSharedNote();
    useMachine(rootA, dbA);
    await editSharedNote('延迟提交', 11);
    final before = sharedNoteEntry();
    dav.delayPut = notePath;
    expect((await runA(3)).errors, greaterThan(0));
    expect(sharedNoteEntry(), before);
    dav.files[notePath] = utf8.encode(dav.delayedBody!);
    expect((await runA(4)).errors, 0);
    expect((await runB(5)).errors, 0);
    expect((await activeNotes())['note-1']!.content, '延迟提交');
  });

  test('首次备份目录不可写时停止，不产生远端变更', () async {
    useMachine(rootA, dbA);
    await DatabaseService().saveNote(makeNote('note-1', '未备份的笔记'));
    await File(p.join(rootA.path, 'sync')).writeAsString('blocked');
    await expectLater(runA(1), throwsA(isA<FileSystemException>()));
    expect(dav.files, isEmpty);
    expect(dav.directories, isEmpty);
    expect((await activeNotes())['note-1']!.content, '未备份的笔记');
  });

  test('分批检查点：checkpointBatchSize=2 且第 4 条上传超时时保留前 2 条已提交进度', () async {
    useMachine(rootA, dbA);
    final db = DatabaseService();
    for (var i = 1; i <= 5; i++) {
      await db.saveNote(makeNote('note-$i', '内容 $i'));
    }
    dav.delayPut = '/InkPaper/sync/notes/note-4.json';
    final statePath = p.join(rootA.path, 'sync_state.json');
    final engine = WebDavFolderSyncEngine(
      dav,
      db,
      stateFilePath: statePath,
      deviceName: 'PC-A',
      clock: () => DateTime(2026, 12, 20, 10, 1),
      checkpointBatchSize: 2,
      requestPacingDelay: Duration.zero,
    );

    final stats = await engine.sync();

    expect(stats.uploaded, 2);
    expect(stats.errors, greaterThan(0));

    final manifestNotes = manifest()['notes'] as Map<String, dynamic>;
    expect(manifestNotes.keys.toSet(), {'note-1', 'note-2'});

    final savedState = stateFor(rootA);
    expect(savedState['lastSyncAt'], isNull);
    final stateNotes = savedState['notes'] as Map<String, dynamic>;
    expect(stateNotes.keys.toSet(), {'note-1', 'note-2'});

    final pendingRoot = Directory('$statePath.pending');
    final pendingFiles = pendingRoot
        .listSync(recursive: true)
        .whereType<File>()
        .where((f) => f.path.endsWith('.json'))
        .toList();
    final pendingIds = pendingFiles
        .map(
          (f) => (jsonDecode(f.readAsStringSync())
              as Map<String, dynamic>)['id'] as String,
        )
        .toSet();
    expect(pendingIds, {'note-3', 'note-4'});
  });

  test('断点续传首次同步（lastSyncAt 为空但已有基线）不重复生成全量备份', () async {
    await seedSharedNote();
    useMachine(rootA, dbA);
    final statePath = p.join(rootA.path, 'sync_state.json');
    final stateJson = stateFor(rootA);
    stateJson['lastSyncAt'] = null;
    expect((stateJson['notes'] as Map).isNotEmpty, isTrue);
    File(statePath).writeAsStringSync(jsonEncode(stateJson));

    final backupDir = Directory(p.join(rootA.path, 'sync', 'backups'));
    final beforeBackups = backupDir.existsSync()
        ? backupDir
            .listSync()
            .whereType<File>()
            .map((f) => p.basename(f.path))
            .toSet()
        : <String>{};

    final stats = await engineFor(rootA, 'PC-A', 5).sync();
    expect(stats.errors, 0);

    final afterBackups = backupDir.existsSync()
        ? backupDir
            .listSync()
            .whereType<File>()
            .map((f) => p.basename(f.path))
            .toSet()
        : <String>{};
    expect(afterBackups, beforeBackups);
  });

  test('onProgress 回调单调递增且最终计数与 SyncStats 一致', () async {
    useMachine(rootA, dbA);
    final db = DatabaseService();
    for (var i = 1; i <= 4; i++) {
      await db.saveNote(makeNote('up-$i', '上传 $i'));
    }
    final eventsA = <WebDavSyncProgress>[];
    final statsA = await WebDavFolderSyncEngine(
      dav,
      db,
      stateFilePath: p.join(rootA.path, 'sync_state.json'),
      deviceName: 'PC-A',
      clock: () => DateTime(2026, 12, 20, 10, 1),
      requestPacingDelay: Duration.zero,
    ).sync(onProgress: eventsA.add);

    expect(eventsA, isNotEmpty);
    expect(eventsA.first.processed, 0);
    expect(eventsA.last.processed, eventsA.last.total);
    expect(eventsA.last.total, 4);
    expect(eventsA.last.uploaded, statsA.uploaded);
    expect(eventsA.last.downloaded, statsA.downloaded);
    for (var i = 1; i < eventsA.length; i++) {
      expect(
        eventsA[i].processed,
        greaterThanOrEqualTo(eventsA[i - 1].processed),
      );
    }

    useMachine(rootB, dbB);
    final eventsB = <WebDavSyncProgress>[];
    final statsB = await WebDavFolderSyncEngine(
      dav,
      DatabaseService(),
      stateFilePath: p.join(rootB.path, 'sync_state.json'),
      deviceName: 'PC-B',
      clock: () => DateTime(2026, 12, 20, 10, 2),
      requestPacingDelay: Duration.zero,
    ).sync(onProgress: eventsB.add);

    expect(eventsB, isNotEmpty);
    expect(eventsB.first.processed, 0);
    expect(eventsB.last.processed, 4);
    expect(eventsB.last.uploaded, statsB.uploaded);
    expect(eventsB.last.downloaded, statsB.downloaded);
    for (var i = 1; i < eventsB.length; i++) {
      expect(
        eventsB[i].processed,
        greaterThanOrEqualTo(eventsB[i - 1].processed),
      );
    }
  });

  test('请求节流仅对发生变更的笔记调用 sleep，无变化笔记零延迟', () async {
    useMachine(rootA, dbA);
    final db = DatabaseService();
    for (var i = 1; i <= 3; i++) {
      await db.saveNote(makeNote('pace-$i', '节流 $i'));
    }
    final delays = <Duration>[];
    final engine = WebDavFolderSyncEngine(
      dav,
      db,
      stateFilePath: p.join(rootA.path, 'sync_state.json'),
      deviceName: 'PC-A',
      clock: () => DateTime(2026, 12, 20, 10, 1),
      sleep: (d) async => delays.add(d),
    );

    final firstStats = await engine.sync();
    expect(firstStats.uploaded, 3);
    expect(delays, hasLength(3));
    expect(delays, everyElement(const Duration(milliseconds: 120)));

    delays.clear();
    final secondStats = await engine.sync();
    expect(secondStats.uploaded, 0);
    expect(secondStats.downloaded, 0);
    expect(secondStats.deleted, 0);
    expect(delays, isEmpty);
  });

  test('恢复未完成写入意图期间触发 onProgress 并达到 total', () async {
    await seedSharedNote();
    useMachine(rootA, dbA);
    await editSharedNote('待恢复内容', 11);
    dav.delayPut = notePath;
    expect((await runA(3)).errors, greaterThan(0));
    dav.files[notePath] = utf8.encode(dav.delayedBody!);

    final events = <WebDavSyncProgress>[];
    final stats = await engineFor(rootA, 'PC-A', 4).sync(
      onProgress: events.add,
    );
    expect(stats.errors, 0);

    final recoveryEvents = events.where((e) => e.stage.contains('恢复')).toList();
    expect(recoveryEvents, isNotEmpty);
    expect(
      recoveryEvents.any((e) => e.total > 0 && e.processed == e.total),
      isTrue,
    );
  });

  test('批量分片快照上传下载往返：A→B 全量走 snapshots/*.json.gz，后续 B 单条编辑可回传 A', () async {
    useMachine(rootA, dbA);
    final db = DatabaseService();
    for (var i = 1; i <= 4; i++) {
      await db.saveNote(makeNote('note-$i', '快照笔记 $i'));
    }

    dav.uploads.clear();
    final upA = await WebDavFolderSyncEngine(
      dav,
      db,
      stateFilePath: p.join(rootA.path, 'sync_state.json'),
      deviceName: 'PC-A',
      clock: () => DateTime(2026, 12, 20, 10, 1),
      snapshotThreshold: 3,
      requestPacingDelay: Duration.zero,
    ).sync();

    expect(upA.errors, 0);
    expect(upA.uploaded, 4);
    final uploadedShards = dav.uploads
        .where(
          (path) =>
              path.startsWith('/InkPaper/sync/snapshots/') &&
              path.endsWith('.json.gz'),
        )
        .toList();
    expect(uploadedShards, isNotEmpty);
    expect(
      dav.uploads.where((path) => path.startsWith('/InkPaper/sync/notes/')),
      isEmpty,
    );

    useMachine(rootB, dbB);
    dav.downloads.clear();
    dav.binaryDownloads.clear();
    final downB = await WebDavFolderSyncEngine(
      dav,
      DatabaseService(),
      stateFilePath: p.join(rootB.path, 'sync_state.json'),
      deviceName: 'PC-B',
      clock: () => DateTime(2026, 12, 20, 10, 2),
      snapshotThreshold: 3,
      requestPacingDelay: Duration.zero,
    ).sync();

    expect(downB.errors, 0);
    expect(downB.downloaded, 4);
    expect(
      dav.binaryDownloads.where(
        (path) =>
            path.startsWith('/InkPaper/sync/snapshots/') &&
            path.endsWith('.json.gz'),
      ),
      isNotEmpty,
    );
    expect(
      dav.downloads.where((path) => path.startsWith('/InkPaper/sync/notes/')),
      isEmpty,
    );
    final notesB = await activeNotes();
    expect(notesB.keys.toSet(), {'note-1', 'note-2', 'note-3', 'note-4'});
    for (var i = 1; i <= 4; i++) {
      expect(notesB['note-$i']!.content, '快照笔记 $i');
    }

    // B 增量修改 note-1（来自快照，远端无单条 note-1.json）。
    await editSharedNote('B 修改后的快照笔记 1', 12);
    dav.uploads.clear();
    final editB = await WebDavFolderSyncEngine(
      dav,
      DatabaseService(),
      stateFilePath: p.join(rootB.path, 'sync_state.json'),
      deviceName: 'PC-B',
      clock: () => DateTime(2026, 12, 20, 10, 3),
      snapshotThreshold: 3,
      requestPacingDelay: Duration.zero,
    ).sync();

    expect(editB.errors, 0);
    expect(editB.uploaded, 1);
    expect(dav.uploads, contains('/InkPaper/sync/notes/note-1.json'));

    // A 拉取 B 的增量修改。
    useMachine(rootA, dbA);
    final pullA = await WebDavFolderSyncEngine(
      dav,
      DatabaseService(),
      stateFilePath: p.join(rootA.path, 'sync_state.json'),
      deviceName: 'PC-A',
      clock: () => DateTime(2026, 12, 20, 10, 4),
      snapshotThreshold: 3,
      requestPacingDelay: Duration.zero,
    ).sync();

    expect(pullA.errors, 0);
    expect(pullA.downloaded, 1);
    expect((await activeNotes())['note-1']!.content, 'B 修改后的快照笔记 1');
  });

  test('旧版 sync/snapshot.json.gz 向后兼容回退下载', () async {
    final now = DateTime.utc(2026, 12, 20, 10, 1);
    final legacyNotes = <String, dynamic>{};
    final manifestNotes = <String, dynamic>{};
    for (var i = 1; i <= 4; i++) {
      final id = 'legacy-$i';
      final content = '旧快照笔记 $i';
      final hash = syncNoteHash(
        content: content,
        isPinned: false,
        tags: const <String>[],
      );
      legacyNotes[id] = SyncNoteFile(
        id: id,
        content: content,
        createdAt: now,
        updatedAt: now,
        tags: const <String>[],
        isPinned: false,
        reminderTime: null,
        deleted: false,
        deletedAt: null,
        hash: hash,
        deviceId: 'legacy-device',
        rev: 1,
        assets: const <SyncAssetRef>[],
      ).toJson();
      manifestNotes[id] = RemoteNoteEntry(
        hash: hash,
        updatedAt: now,
        deleted: false,
        deviceId: 'legacy-device',
        rev: 1,
      ).toJson();
    }
    dav.files[manifestPath] = utf8.encode(
      jsonEncode(<String, dynamic>{
        'protocol': WebDavFolderSyncEngine.protocolVersion,
        'updatedAt': now.toIso8601String(),
        'updatedBy': 'legacy-device',
        'devices': <String, dynamic>{},
        'notes': manifestNotes,
      }),
    );
    dav.files['/InkPaper/sync/snapshot.json.gz'] = gzip.encode(
      utf8.encode(
        jsonEncode(<String, dynamic>{
          'protocol': WebDavFolderSyncEngine.protocolVersion,
          'updatedAt': now.toIso8601String(),
          'notes': legacyNotes,
        }),
      ),
    );

    useMachine(rootB, dbB);
    dav.downloads.clear();
    dav.binaryDownloads.clear();
    final downB = await WebDavFolderSyncEngine(
      dav,
      DatabaseService(),
      stateFilePath: p.join(rootB.path, 'sync_state.json'),
      deviceName: 'PC-B',
      clock: () => DateTime(2026, 12, 20, 10, 2),
      snapshotThreshold: 10,
      requestPacingDelay: Duration.zero,
    ).sync();

    expect(downB.errors, 0);
    expect(downB.downloaded, 4);
    expect(dav.binaryDownloads, contains('/InkPaper/sync/snapshot.json.gz'));
    final notesB = await activeNotes();
    expect(
      notesB.keys.toSet(),
      {'legacy-1', 'legacy-2', 'legacy-3', 'legacy-4'},
    );
    for (var i = 1; i <= 4; i++) {
      expect(notesB['legacy-$i']!.content, '旧快照笔记 $i');
    }
  });

  test('自动快照整理：单条 notes/*.json 达到阈值后合并进分片并清理旧单条', () async {
    useMachine(rootA, dbA);
    final db = DatabaseService();
    for (var i = 1; i <= 4; i++) {
      await db.saveNote(makeNote('cmp-$i', '整理笔记 $i'));
    }

    dav.deletions.clear();
    final upA = await WebDavFolderSyncEngine(
      dav,
      db,
      stateFilePath: p.join(rootA.path, 'sync_state.json'),
      deviceName: 'PC-A',
      clock: () => DateTime(2026, 12, 20, 10, 1),
      snapshotThreshold: 10,
      compactionThreshold: 3,
      requestPacingDelay: Duration.zero,
    ).sync();

    expect(upA.errors, 0);
    expect(upA.uploaded, 4);
    expect(
      dav.files.keys.where((k) => k.startsWith('/InkPaper/sync/notes/')),
      isEmpty,
    );
    expect(
      dav.files.keys.where(
        (k) =>
            k.startsWith('/InkPaper/sync/snapshots/') && k.endsWith('.json.gz'),
      ),
      isNotEmpty,
    );
    expect(
      dav.deletions.where((k) => k.startsWith('/InkPaper/sync/notes/')).length,
      4,
    );

    useMachine(rootB, dbB);
    final downB = await WebDavFolderSyncEngine(
      dav,
      DatabaseService(),
      stateFilePath: p.join(rootB.path, 'sync_state.json'),
      deviceName: 'PC-B',
      clock: () => DateTime(2026, 12, 20, 10, 2),
      snapshotThreshold: 3,
      requestPacingDelay: Duration.zero,
    ).sync();

    expect(downB.errors, 0);
    expect(downB.downloaded, 4);
    final notesB = await activeNotes();
    for (var i = 1; i <= 4; i++) {
      expect(notesB['cmp-$i']!.content, '整理笔记 $i');
    }
  });

  test('批量附件 Zip 打包：A 上传 1 个 zip，B 解压还原全部 4 张图片', () async {
    useMachine(rootA, dbA);
    final imagesDir = Directory(p.join(rootA.path, 'images'))
      ..createSync(recursive: true);
    final expectedByName = <String, List<int>>{};
    final refs = <String>[];
    for (var i = 0; i < 4; i++) {
      final bytes = Uint8List.fromList(<int>[..._tinyPng, i]);
      final file = File(p.join(imagesDir.path, 'bundle_img_$i.png'))
        ..writeAsBytesSync(bytes);
      final digest = sha1.convert(bytes).toString().substring(0, 24);
      expectedByName['$digest.png'] = bytes;
      refs.add('file://${file.path}');
    }

    final db = DatabaseService();
    await db.saveNote(makeNote('b-1', '图1 ![a](${refs[0]}) ![b](${refs[1]})'));
    await db.saveNote(makeNote('b-2', '图2 ![c](${refs[2]})'));
    await db.saveNote(makeNote('b-3', '图3 ![d](${refs[3]})'));

    dav.uploads.clear();
    final upA = await WebDavFolderSyncEngine(
      dav,
      db,
      stateFilePath: p.join(rootA.path, 'sync_state.json'),
      deviceName: 'PC-A',
      clock: () => DateTime(2026, 12, 20, 10, 1),
      snapshotThreshold: 3,
      assetBundleThreshold: 3,
      requestPacingDelay: Duration.zero,
    ).sync();

    expect(upA.errors, 0);
    expect(upA.uploaded, 3);
    expect(upA.resourceUploaded, 4);
    final bundleUploads = dav.uploads
        .where(
          (path) =>
              path.startsWith('/InkPaper/sync/asset_bundles/') &&
              path.endsWith('.zip'),
        )
        .toList();
    expect(bundleUploads, hasLength(1));
    expect(
      dav.uploads.where((path) => path.startsWith('/InkPaper/sync/assets/')),
      isEmpty,
    );

    useMachine(rootB, dbB);
    dav.binaryDownloads.clear();
    final downB = await WebDavFolderSyncEngine(
      dav,
      DatabaseService(),
      stateFilePath: p.join(rootB.path, 'sync_state.json'),
      deviceName: 'PC-B',
      clock: () => DateTime(2026, 12, 20, 10, 2),
      snapshotThreshold: 3,
      assetBundleThreshold: 3,
      requestPacingDelay: Duration.zero,
    ).sync();

    expect(downB.errors, 0);
    expect(downB.downloaded, 3);
    expect(
      dav.binaryDownloads.where(
        (path) => path.startsWith('/InkPaper/sync/asset_bundles/'),
      ),
      hasLength(1),
    );
    expect(
      dav.binaryDownloads.where(
        (path) => path.startsWith('/InkPaper/sync/assets/'),
      ),
      isEmpty,
    );

    for (final entry in expectedByName.entries) {
      final restored = File(p.join(rootB.path, 'images', 'sync_${entry.key}'));
      expect(restored.existsSync(), isTrue, reason: entry.key);
      expect(restored.readAsBytesSync(), entry.value, reason: entry.key);
    }
  });

  test('lowRequestMode 与坚果云自动检测：单条新增上传不探测远端 notes/*.json', () async {
    for (final caseEntry in <({String name, String url, bool? override})>[
      (name: 'explicit', url: 'https://dav.example.com', override: true),
      (
        name: 'jianguoyun',
        url: 'https://dav.jianguoyun.com/dav/',
        override: null,
      ),
    ]) {
      final localDav = _FakeWebDavService(
        WebDavConfig(
          serverUrl: caseEntry.url,
          username: 'u',
          password: 'p',
        ),
      );
      final localRoot =
          Directory.systemTemp.createTempSync('inkpaper_low_${caseEntry.name}');
      final localDb = await _openMemoryDb();
      try {
        PathProviderPlatform.instance = _FakePathProvider(localRoot.path);
        DatabaseService.debugOverrideDatabase(localDb);
        await DatabaseService().saveNote(makeNote('solo-1', '单条新笔记'));

        final stats = await WebDavFolderSyncEngine(
          localDav,
          DatabaseService(),
          stateFilePath: p.join(localRoot.path, 'sync_state.json'),
          deviceName: 'PC-A',
          clock: () => DateTime(2026, 12, 20, 10, 1),
          lowRequestMode: caseEntry.override,
          requestPacingDelay: Duration.zero,
        ).sync();

        expect(stats.errors, 0, reason: caseEntry.name);
        expect(stats.uploaded, 1, reason: caseEntry.name);
        expect(
          localDav.downloads
              .where((path) => path.startsWith('/InkPaper/sync/notes/')),
          isEmpty,
          reason: caseEntry.name,
        );
      } finally {
        await localDb.close();
        if (localRoot.existsSync()) {
          localRoot.deleteSync(recursive: true);
        }
      }
    }
  });

  test('上传期间遇到 HTTP 503 限流立即安全暂停并保留已提交进度', () async {
    useMachine(rootA, dbA);
    final db = DatabaseService();
    for (var i = 1; i <= 5; i++) {
      await db.saveNote(makeNote('note-$i', '限流内容 $i'));
    }
    final attemptedPaths = <String>[];
    dav.beforeUpload = (path) {
      attemptedPaths.add(path);
      if (path == '/InkPaper/sync/notes/note-4.json') {
        throw WebDavException('upload', path, 'rate limit', statusCode: 503);
      }
    };

    final stats = await WebDavFolderSyncEngine(
      dav,
      db,
      stateFilePath: p.join(rootA.path, 'sync_state.json'),
      deviceName: 'PC-A',
      clock: () => DateTime(2026, 12, 20, 10, 1),
      checkpointBatchSize: 2,
      requestPacingDelay: Duration.zero,
    ).sync();

    expect(stats.rateLimited, isTrue);
    expect(stats.uploaded, 2);
    expect(
      attemptedPaths,
      isNot(contains('/InkPaper/sync/notes/note-5.json')),
    );
  });

  test('恢复未完成写入意图期间遇到 HTTP 503 限流返回 rateLimited 且不抛异常', () async {
    await seedSharedNote();
    useMachine(rootA, dbA);
    await editSharedNote('待恢复遇到限流', 11);
    dav.delayPut = notePath;
    expect((await runA(3)).errors, greaterThan(0));
    dav.files[notePath] = utf8.encode(dav.delayedBody!);

    dav.beforeDownload = (path) async {
      if (path == notePath) {
        throw WebDavException('download', path, 'rate limit', statusCode: 503);
      }
    };

    final stats = await WebDavFolderSyncEngine(
      dav,
      DatabaseService(),
      stateFilePath: p.join(rootA.path, 'sync_state.json'),
      deviceName: 'PC-A',
      clock: () => DateTime(2026, 12, 20, 10, 4),
      requestPacingDelay: Duration.zero,
    ).sync();

    expect(stats.rateLimited, isTrue);
    expect(stats.errors, 1);
    expect(stats.errorSamples, contains(kWebDavRateLimitPausedMessage));
  });

  test('Fix 1: 批量打包的附件被同轮增量笔记复用时保留 bundle 且不单独上传', () async {
    // 先在远端建立一条已同步的笔记，使下一轮对它的修改走增量 _collectUploadAssets。
    await seedSharedNote();

    useMachine(rootA, dbA);
    final db = DatabaseService();
    final imagesDir = Directory(p.join(rootA.path, 'images'));
    await imagesDir.create(recursive: true);

    final sharedImg = File(p.join(imagesDir.path, 'shared_0.png'));
    await sharedImg.writeAsBytes(_tinyPng);
    final extraImg = File(p.join(imagesDir.path, 'extra_1.png'));
    final extraBytes = List<int>.from(_tinyPng)..add(1);
    await extraImg.writeAsBytes(extraBytes);

    final sharedRef = 'file://${sharedImg.path.replaceAll(r'\', '/')}';
    final extraRef = 'file://${extraImg.path.replaceAll(r'\', '/')}';
    final sharedAssetName =
        '${sha1.convert(_tinyPng).toString().substring(0, 24)}.png';

    // 批量新增笔记引用两个附件，触发 assetBundleThreshold: 2 打包上传。
    await db.saveNote(makeNote('bulk-1', '![a]($sharedRef)'));
    await db.saveNote(makeNote('bulk-2', '![b]($extraRef)'));
    // 已存在的 shared 笔记也改成引用 sharedImg，会在同一轮主循环中走 _collectUploadAssets。
    await editSharedNote('![shared]($sharedRef)', 15);

    final statsA = await WebDavFolderSyncEngine(
      dav,
      db,
      stateFilePath: p.join(rootA.path, 'sync_state.json'),
      deviceName: 'PC-A',
      clock: () => DateTime(2026, 12, 27, 10),
      snapshotThreshold: 2,
      assetBundleThreshold: 2,
      requestPacingDelay: Duration.zero,
    ).sync();

    expect(statsA.errors, 0);
    // 附件应该只进 asset_bundles/*.zip，不单独上传到 sync/assets/。
    expect(
      dav.uploads.where((u) => u.startsWith('/InkPaper/sync/asset_bundles/')),
      hasLength(1),
    );
    expect(
      dav.uploads.where((u) => u == '/InkPaper/sync/assets/$sharedAssetName'),
      isEmpty,
    );

    final sharedRemoteJson = jsonDecode(
      utf8.decode(dav.files[notePath]!),
    ) as Map<String, dynamic>;
    final sharedAssets = sharedRemoteJson['assets'] as List<dynamic>;
    expect(sharedAssets, hasLength(1));
    final sharedAssetEntry = sharedAssets.first as Map<String, dynamic>;
    expect(sharedAssetEntry['name'], sharedAssetName);
    expect(sharedAssetEntry['bundle'], isA<String>());

    // 设备 B 拉取后应能从 bundle 完整还原附件。
    useMachine(rootB, dbB);
    final statsB = await WebDavFolderSyncEngine(
      dav,
      DatabaseService(),
      stateFilePath: p.join(rootB.path, 'sync_state.json'),
      deviceName: 'PC-B',
      clock: () => DateTime(2026, 12, 27, 10, 5),
      snapshotThreshold: 2,
      requestPacingDelay: Duration.zero,
    ).sync();

    expect(statsB.errors, 0);
    final restored = (await DatabaseService().getNotes())
        .firstWhere((n) => n.id == 'note-1');
    expect(restored.content, contains('sync_$sharedAssetName'));
    final restoredFile = File(
      p.join(rootB.path, 'images', 'sync_$sharedAssetName'),
    );
    expect(await restoredFile.exists(), isTrue);
    expect(await restoredFile.readAsBytes(), _tinyPng);
  });

  test('Fix 2: 批量上传期间单个附件非 503 失败不中断快照上传且计入 unavailable', () async {
    useMachine(rootA, dbA);
    final db = DatabaseService();
    final imagesDir = Directory(p.join(rootA.path, 'images'));
    await imagesDir.create(recursive: true);

    final img1 = File(p.join(imagesDir.path, 'ok.png'));
    await img1.writeAsBytes(_tinyPng);
    final img2 = File(p.join(imagesDir.path, 'fail.png'));
    final failBytes = List<int>.from(_tinyPng)..add(42);
    await img2.writeAsBytes(failBytes);
    final failAssetName =
        '${sha1.convert(failBytes).toString().substring(0, 24)}.png';

    await db.saveNote(
      makeNote('b1', '![ok](file://${img1.path.replaceAll(r'\', '/')})'),
    );
    await db.saveNote(
      makeNote('b2', '![fail](file://${img2.path.replaceAll(r'\', '/')})'),
    );

    dav.beforeUploadFileFromPath = (remotePath) {
      if (remotePath.endsWith(failAssetName)) {
        throw WebDavException(
          'upload',
          remotePath,
          'server error',
          statusCode: 500,
        );
      }
    };

    final stats = await WebDavFolderSyncEngine(
      dav,
      db,
      stateFilePath: p.join(rootA.path, 'sync_state.json'),
      deviceName: 'PC-A',
      clock: () => DateTime(2026, 12, 27, 11),
      snapshotThreshold: 2,
      requestPacingDelay: Duration.zero,
    ).sync();

    expect(stats.uploaded, 2);
    expect(stats.resourcesUnavailable, greaterThanOrEqualTo(1));
  });

  test('Fix 3: 快照整理按 maxCompactionPerRun 限额并经 sleep 节流', () async {
    useMachine(rootA, dbA);
    final db = DatabaseService();
    for (var i = 1; i <= 4; i++) {
      await db.saveNote(makeNote('c-$i', '整理笔记 $i'));
    }

    final sleeps = <Duration>[];
    final stats = await WebDavFolderSyncEngine(
      dav,
      db,
      stateFilePath: p.join(rootA.path, 'sync_state.json'),
      deviceName: 'PC-A',
      clock: () => DateTime(2026, 12, 27, 12),
      snapshotThreshold: 100,
      compactionThreshold: 2,
      maxCompactionPerRun: 2,
      requestPacingDelay: const Duration(milliseconds: 5),
      sleep: (d) async => sleeps.add(d),
    ).sync();

    expect(stats.errors, 0);
    expect(
      dav.deletions.where((d) => d.startsWith('/InkPaper/sync/notes/')),
      hasLength(2),
    );
    expect(
      sleeps.where((d) => d == const Duration(milliseconds: 5)).length,
      greaterThanOrEqualTo(2),
    );
  });

  test('Fix 4: 仅批量上传且无剩余增量笔记时 manifest.json 只在提交点写一次', () async {
    useMachine(rootA, dbA);
    final db = DatabaseService();
    for (var i = 1; i <= 3; i++) {
      await db.saveNote(makeNote('bulk-only-$i', '内容 $i'));
    }

    final stats = await WebDavFolderSyncEngine(
      dav,
      db,
      stateFilePath: p.join(rootA.path, 'sync_state.json'),
      deviceName: 'PC-A',
      clock: () => DateTime(2026, 12, 27, 13),
      snapshotThreshold: 2,
      requestPacingDelay: Duration.zero,
    ).sync();

    expect(stats.errors, 0);
    expect(stats.uploaded, 3);
    // 初次空清单 1 次 + commitBulkManifest 1 次 = 2 次；第 7 步不再重复写入第 3 次。
    final manifestWrites =
        dav.uploads.where((u) => u == '/InkPaper/sync/manifest.json').length;
    expect(manifestWrites, 2);

    // 已有远端清单后的纯批量上传：应只写 manifest.json 1 次。
    dav.uploads.clear();
    for (var i = 4; i <= 6; i++) {
      await db.saveNote(makeNote('bulk-only-$i', '内容 $i'));
    }
    final stats2 = await WebDavFolderSyncEngine(
      dav,
      db,
      stateFilePath: p.join(rootA.path, 'sync_state.json'),
      deviceName: 'PC-A',
      clock: () => DateTime(2026, 12, 27, 13, 5),
      snapshotThreshold: 2,
      requestPacingDelay: Duration.zero,
    ).sync();

    expect(stats2.errors, 0);
    expect(stats2.uploaded, 3);
    expect(
      dav.uploads.where((u) => u == '/InkPaper/sync/manifest.json').length,
      1,
    );
  });

  test('Opt A: manifest.json eTag 匹配且本地无变化时跳过下载 manifest.json', () async {
    await seedSharedNote();
    const manifestPath = '/InkPaper/sync/manifest.json';
    dav.fileMeta[manifestPath] = (
      eTag: '"etag-v1"',
      mTime: DateTime.utc(2026, 12, 27, 14),
    );

    useMachine(rootA, dbA);
    final first = await WebDavFolderSyncEngine(
      dav,
      DatabaseService(),
      stateFilePath: p.join(rootA.path, 'sync_state.json'),
      deviceName: 'PC-A',
      clock: () => DateTime(2026, 12, 27, 14),
      requestPacingDelay: Duration.zero,
    ).sync();
    expect(first.errors, 0);

    dav.downloads.clear();
    final second = await WebDavFolderSyncEngine(
      dav,
      DatabaseService(),
      stateFilePath: p.join(rootA.path, 'sync_state.json'),
      deviceName: 'PC-A',
      clock: () => DateTime(2026, 12, 27, 14, 5),
      requestPacingDelay: Duration.zero,
    ).sync();

    expect(second.errors, 0);
    expect(second.uploaded, 0);
    expect(second.downloaded, 0);
    expect(dav.downloads.where((d) => d == manifestPath), isEmpty);
  });

  test('Opt B: shardConcurrency: 3 并发上传与下载多分片快照准确完整', () async {
    useMachine(rootA, dbA);
    final dbAInst = DatabaseService();
    for (var i = 0; i < 12; i++) {
      await dbAInst.saveNote(makeNote('par-$i', '并发笔记内容 $i'));
    }

    final statsA = await WebDavFolderSyncEngine(
      dav,
      dbAInst,
      stateFilePath: p.join(rootA.path, 'sync_state.json'),
      deviceName: 'PC-A',
      clock: () => DateTime(2026, 12, 27, 15),
      snapshotThreshold: 2,
      shardConcurrency: 3,
      requestPacingDelay: Duration.zero,
    ).sync();
    expect(statsA.errors, 0);
    expect(statsA.uploaded, 12);

    useMachine(rootB, dbB);
    final dbBInst = DatabaseService();
    final statsB = await WebDavFolderSyncEngine(
      dav,
      dbBInst,
      stateFilePath: p.join(rootB.path, 'sync_state.json'),
      deviceName: 'PC-B',
      clock: () => DateTime(2026, 12, 27, 15, 5),
      snapshotThreshold: 2,
      shardConcurrency: 3,
      requestPacingDelay: Duration.zero,
    ).sync();
    expect(statsB.errors, 0);
    expect(statsB.downloaded, 12);
    expect((await dbBInst.getNotes()).length, 12);
  });

  test('Opt C: 低频 GC 删除超过 180 天的 trash/versions 文件并保留近期文件', () async {
    await seedSharedNote();
    final now = DateTime.utc(2026, 12, 27, 16);
    const oldPath = '/InkPaper/sync/trash/versions/shared/1-old.json';
    const newPath = '/InkPaper/sync/trash/versions/shared/2-new.json';
    dav.files[oldPath] = utf8.encode('{}');
    dav.fileMeta[oldPath] = (
      eTag: null,
      mTime: now.subtract(const Duration(days: 200)),
    );
    dav.files[newPath] = utf8.encode('{}');
    dav.fileMeta[newPath] = (
      eTag: null,
      mTime: now.subtract(const Duration(days: 10)),
    );

    useMachine(rootA, dbA);
    final stats = await WebDavFolderSyncEngine(
      dav,
      DatabaseService(),
      stateFilePath: p.join(rootA.path, 'sync_state.json'),
      deviceName: 'PC-A',
      clock: () => now,
      requestPacingDelay: Duration.zero,
    ).sync();

    expect(stats.errors, 0);
    expect(dav.files.containsKey(oldPath), isFalse);
    expect(dav.files.containsKey(newPath), isTrue);
  });

  test('Opt D: 分块扫描与懒水合在远端修改到来时仍能正确水合未改动本地笔记', () async {
    await seedSharedNote();

    // 设备 B 修改 shared 并同步到远端，使设备 A 本机相对基线未改动但需要应用远端变更。
    useMachine(rootB, dbB);
    await editSharedNote('来自设备 B 的更新', 20);
    expect((await runB(2)).errors, 0);

    useMachine(rootA, dbA);
    final statsA = await runA(3);
    expect(statsA.errors, 0);
    expect(statsA.downloaded, 1);

    final updated = (await DatabaseService().getNotes())
        .firstWhere((n) => n.id == 'note-1');
    expect(updated.content, '来自设备 B 的更新');
  });
}
