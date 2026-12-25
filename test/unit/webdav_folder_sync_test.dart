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
  final List<String> deletions = <String>[];

  /// 设置后，下一次 uploadFile 会抛异常（模拟网络中断）。
  bool failNextUpload = false;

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
    files[remotePath] = await File(localPath).readAsBytes();
    uploads.add(remotePath);
  }

  @override
  Future<String> downloadFile(String remotePath) async {
    final bytes = files[remotePath];
    if (bytes == null) {
      throw WebDavException('download', remotePath, '远程文件不存在');
    }
    return utf8.decode(bytes);
  }

  @override
  Future<List<int>> downloadBinaryFile(String remotePath) async {
    final bytes = files[remotePath];
    if (bytes == null) {
      throw WebDavException('download', remotePath, '远程文件不存在');
    }
    return List<int>.from(bytes);
  }

  @override
  Future<void> downloadFileToPath(String remotePath, String localPath) async {
    final bytes = files[remotePath];
    if (bytes == null) {
      throw WebDavException('download', remotePath, '远程文件不存在');
    }
    final target = File(localPath);
    await target.parent.create(recursive: true);
    await target.writeAsBytes(bytes);
  }

  @override
  Future<void> deleteFile(String remotePath) async {
    deletions.add(remotePath);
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
    if (bytes == null) {
      throw WebDavException('download', fromPath, '远程文件不存在');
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
        utf8.decode(dav.files['/InkPaper/sync/manifest.json']!),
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

    // 远端：活动文件被删除，墓碑落入 manifest，trash 里保留可恢复的归档。
    expect(
      dav.files.containsKey('/InkPaper/sync/notes/note-del.json'),
      isFalse,
    );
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
}
