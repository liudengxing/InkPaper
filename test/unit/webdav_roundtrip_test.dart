import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/models/note_model.dart';
import 'package:inkpaper/models/webdav_config.dart';
import 'package:inkpaper/services/database_service.dart';
import 'package:inkpaper/services/webdav_service.dart';
import 'package:inkpaper/services/webdav_sync_engine.dart';
import 'package:inkpaper/utils/attachment_cache.dart';
import 'package:inkpaper/utils/local_file_uri.dart';
import 'package:inkpaper/utils/thumb_cache.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:webdav_client/webdav_client.dart' as webdav;

/// 1×1 的 PNG，够小但确实是可解码的图片字节。
final Uint8List _tinyPng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
);

String _asFileUri(String path) => 'file://$path';

/// 从正文里取出第一张图/视频的本地路径，兼容标准与历史 `file://` URI。
String _localPathFromContent(String content) {
  final match = RegExp(r'!\[[^\]]*\]\(([^)]+)\)').firstMatch(content);
  expect(match, isNotNull, reason: '正文里应当还能找到媒体引用：$content');
  return localPathFromFileUri(match!.group(1)!);
}

void _expectStandardFileUri(String uriText, String expectedLocalPath) {
  expect(
    uriText.startsWith('file:///'),
    isTrue,
    reason: '应输出标准 file:/// URI：$uriText',
  );
  expect(
    RegExp('^file://[a-zA-Z]:').hasMatch(uriText),
    isFalse,
    reason: '不得回退到 file://C: 错误形式：$uriText',
  );
  expect(uriText, toLocalFileUri(expectedLocalPath));
}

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

/// 内存版 WebDAV 服务：只实现引擎真正会调用的那几个方法。
///
/// 用字典而不是本地 HttpServer，是为了把「引擎侧清单生成、内容寻址命名、
/// 恢复路径映射、正文改写」这些真正要验的逻辑单独拎出来；HTTP 协议层由
/// `webdav_payload_test` 与真机验证覆盖。
class _FakeWebDavService implements WebDavService {
  _FakeWebDavService(this._config);

  final WebDavConfig? _config;

  final Map<String, List<int>> files = <String, List<int>>{};
  final Set<String> directories = <String>{};
  final List<String> uploads = <String>[];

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

  int downloadToPathAttempts = 0;
  int? failDownloadToPathAfter;

  @override
  Future<void> downloadFileToPath(String remotePath, String localPath) async {
    downloadToPathAttempts++;
    final limit = failDownloadToPathAfter;
    if (limit != null && downloadToPathAttempts > limit) {
      throw WebDavException(
        '下载',
        remotePath,
        'GET HTTP 503 Service Unavailable',
        statusCode: HttpStatus.serviceUnavailable,
      );
    }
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
    if (bytes == null) {
      throw Exception('远程文件不存在：$fromPath');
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
  late Directory thumbsDir;
  late Database dbA;
  late Database dbB;
  late _FakeWebDavService dav;

  const config = WebDavConfig(
    serverUrl: 'https://dav.example.com',
    username: 'u',
    password: 'p',
  );

  /// 把全局单例切到「某台机器」：文档目录、附件缓存目录与数据库一起换。
  void useMachine(Directory root, Database db) {
    PathProviderPlatform.instance = _FakePathProvider(root.path);
    AttachmentCache.instance.debugSetImagesDir(p.join(root.path, 'images'));
    DatabaseService.debugOverrideDatabase(db);
  }

  setUp(() async {
    rootA = Directory.systemTemp.createTempSync('inkpaper_dav_a');
    rootB = Directory.systemTemp.createTempSync('inkpaper_dav_b');
    thumbsDir = Directory.systemTemp.createTempSync('inkpaper_dav_thumbs');
    dbA = await _openMemoryDb();
    dbB = await _openMemoryDb();
    dav = _FakeWebDavService(config);
    ThumbCache.instance.debugSeed(dirPath: thumbsDir.path);
    ThumbCache.instance.debugSetEncoder(
      (bytes, width, lossless) async =>
          ThumbCache.debugEncode(bytes, width, lossless: lossless),
    );
    ThumbCache.instance.debugSetAutoGenerateOnMiss(false);
    ThumbCache.instance.debugSetNativeDecoder((path, width) async => null);
  });

  tearDown(() async {
    // 恢复流程里 `ThumbCache.ensure` 是 unawaited 的，先等它静下来再删目录，
    // 否则 Windows 上会撞 PathAccessException。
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

  test('WEBDAV-01 备份按内容寻址上传附件，恢复在另一台机器落地并改写正文', () async {
    useMachine(rootA, dbA);
    final imageFile = File(p.join(rootA.path, 'picture.png'))
      ..writeAsBytesSync(_tinyPng);
    await DatabaseService().saveNote(
      Note(
        id: 'note-local',
        content: '看图 ![图](${_asFileUri(imageFile.path)}) 结束',
        createdAt: DateTime(2026, 1, 5),
        updatedAt: DateTime(2026, 1, 5),
      ),
    );

    final backupStats = await WebDavSyncEngine(dav, DatabaseService()).backup();
    expect(backupStats.uploaded, 1);
    expect(backupStats.resourceUploaded, 1);

    final digest = sha1.convert(_tinyPng).toString();
    expect(dav.files.containsKey('/InkPaper/resources/$digest.png'), isTrue);
    expect(dav.files.containsKey('/InkPaper/notes.json'), isTrue);

    final payload = jsonDecode(utf8.decode(dav.files['/InkPaper/notes.json']!))
        as Map<String, dynamic>;
    expect(payload['version'], '2.0');
    expect(payload['noteCount'], 1);
    final manifest = payload['resourceManifest'] as List<dynamic>;
    expect(manifest, hasLength(1));
    final record = manifest.first as Map<String, dynamic>;
    expect(record['originalPath'], _asFileUri(imageFile.path));
    expect(record['webdavPath'], '/InkPaper/resources/$digest.png');

    // 换到 B 机：文档目录、附件目录、数据库全换，只有 WebDAV 那朵云共用。
    useMachine(rootB, dbB);
    final restoreStats =
        await WebDavSyncEngine(dav, DatabaseService()).restore();
    expect(restoreStats.resourceRestored, 1);
    expect(restoreStats.errors, 0);

    final restored = await DatabaseService().getNoteById('note-local');
    expect(restored, isNotNull);
    expect(restored!.content, contains('看图 '));
    expect(restored.content, isNot(contains(_asFileUri(imageFile.path))));
    final restoredPath = _localPathFromContent(restored.content);
    expect(p.isWithin(rootB.path, restoredPath), isTrue);
    expect(File(restoredPath).existsSync(), isTrue);
    expect(await File(restoredPath).readAsBytes(), _tinyPng);
  });

  test('WEBDAV-02 外链图片既不上传也不改写', () async {
    useMachine(rootA, dbA);
    await DatabaseService().saveNote(
      Note(
        id: 'note-external',
        content: '外链 ![图](https://cdn.example.com/a.png)',
        createdAt: DateTime(2026, 1, 2),
        updatedAt: DateTime(2026, 1, 2),
      ),
    );

    final backupStats = await WebDavSyncEngine(dav, DatabaseService()).backup();
    expect(backupStats.resourceUploaded, 0);
    expect(
      dav.files.keys.where((key) => key.startsWith('/InkPaper/resources/')),
      isEmpty,
    );

    useMachine(rootB, dbB);
    await WebDavSyncEngine(dav, DatabaseService()).restore();
    final restored = await DatabaseService().getNoteById('note-external');
    expect(restored!.content, contains('https://cdn.example.com/a.png'));
  });

  test('WEBDAV-03 同一资源再次备份不重复上传', () async {
    useMachine(rootA, dbA);
    final imageFile = File(p.join(rootA.path, 'again.png'))
      ..writeAsBytesSync(_tinyPng);
    await DatabaseService().saveNote(
      Note(
        id: 'note-again',
        content: '![图](${_asFileUri(imageFile.path)})',
        createdAt: DateTime(2026, 1, 3),
        updatedAt: DateTime(2026, 1, 3),
      ),
    );

    final engine = WebDavSyncEngine(dav, DatabaseService());
    await engine.backup();
    final uploadsAfterFirst = dav.uploads.length;

    final second = await engine.backup();
    expect(second.resourceUploaded, 0);
    expect(second.resourceSkipped, 1);
    // 第二次只多了 notes.json 一次上传。
    expect(dav.uploads.length, uploadsAfterFirst + 1);
  });

  test('WEBDAV-04 恢复前把本地笔记写进应急备份目录', () async {
    useMachine(rootA, dbA);
    final imageFile = File(p.join(rootA.path, 'safe.png'))
      ..writeAsBytesSync(_tinyPng);
    await DatabaseService().saveNote(
      Note(
        id: 'note-shared',
        content: '![图](${_asFileUri(imageFile.path)})',
        createdAt: DateTime(2026, 1, 4),
        updatedAt: DateTime(2026, 1, 4),
      ),
    );
    await WebDavSyncEngine(dav, DatabaseService()).backup();

    useMachine(rootB, dbB);
    await DatabaseService().saveNote(
      Note(
        id: 'note-local-b',
        content: 'B 机本地笔记',
        createdAt: DateTime(2026, 1, 5),
        updatedAt: DateTime(2026, 1, 5),
      ),
    );

    await WebDavSyncEngine(dav, DatabaseService()).restore();

    final emergency = dav.files.keys
        .where(
          (key) => key.startsWith('/InkPaper/emergency/local-before-restore-'),
        )
        .toList();
    expect(emergency, hasLength(1));
    final saved = jsonDecode(utf8.decode(dav.files[emergency.single]!))
        as Map<String, dynamic>;
    expect(saved['type'], 'local-before-webdav-restore');
    expect(saved['noteCount'], 1);
  });

  test('WEBDAV-05 includeVideos 关闭时视频延后且正文保持原样', () async {
    useMachine(rootA, dbA);
    final videoFile = File(p.join(rootA.path, 'clip.mp4'))
      ..writeAsBytesSync(<int>[0, 1, 2, 3, 4]);
    await DatabaseService().saveNote(
      Note(
        id: 'note-video',
        content: '![视频](${_asFileUri(videoFile.path)})',
        createdAt: DateTime(2026, 1, 6),
        updatedAt: DateTime(2026, 1, 6),
      ),
    );

    await WebDavSyncEngine(dav, DatabaseService()).backup();
    expect(dav.files.keys.where((key) => key.endsWith('.mp4')), hasLength(1));

    useMachine(rootB, dbB);
    final stats = await WebDavSyncEngine(
      dav,
      DatabaseService(),
    ).restore(includeVideos: false);
    expect(stats.videoDeferred, 1);
    expect(stats.videoRestored, 0);

    final restored = await DatabaseService().getNoteById('note-video');
    expect(restored!.content, contains(_asFileUri(videoFile.path)));
  });

  test('WEBDAV-06 标准 file:/// 引用可被旧引擎识别备份，恢复输出标准 toLocalFileUri', () async {
    useMachine(rootA, dbA);
    final imageFile = File(p.join(rootA.path, '标准 路径.png'))
      ..writeAsBytesSync(_tinyPng);
    final standardUri = toLocalFileUri(imageFile.path);
    expect(standardUri.startsWith('file:///'), isTrue);

    await DatabaseService().saveNote(
      Note(
        id: 'note-standard-uri',
        content: '标准 ![图]($standardUri)',
        resourceList: <Map<String, dynamic>>[
          <String, dynamic>{'externalLink': standardUri},
        ],
        createdAt: DateTime(2026, 1, 7),
        updatedAt: DateTime(2026, 1, 7),
      ),
    );

    final backupStats = await WebDavSyncEngine(dav, DatabaseService()).backup();
    expect(backupStats.resourceUploaded, 1);
    expect(backupStats.errors, 0);
    final digest = sha1.convert(_tinyPng).toString();
    expect(dav.files['/InkPaper/resources/$digest.png'], _tinyPng);

    useMachine(rootB, dbB);
    final restoreStats =
        await WebDavSyncEngine(dav, DatabaseService()).restore();
    expect(restoreStats.resourceRestored, 1);
    expect(restoreStats.errors, 0);

    final restored = await DatabaseService().getNoteById('note-standard-uri');
    expect(restored, isNotNull);
    final restoredPath = _localPathFromContent(restored!.content);
    expect(p.isWithin(rootB.path, restoredPath), isTrue);
    expect(File(restoredPath).readAsBytesSync(), _tinyPng);
    _expectStandardFileUri(
      RegExp(r'!\[[^\]]*\]\(([^)]+)\)').firstMatch(restored.content)!.group(1)!,
      restoredPath,
    );
    expect(restored.resourceList, isNotEmpty);
    _expectStandardFileUri(
      restored.resourceList.first['externalLink'].toString(),
      restoredPath,
    );
  });

  test(
      r'WEBDAV-07 历史 file://C:\ 与 file://C:%5C 引用备份识别且不抛 FormatException，恢复为标准 URI',
      () async {
    useMachine(rootA, dbA);
    final dirA = Directory(p.join(rootA.path, '本地 目录'))
      ..createSync(recursive: true);
    final fileBackslash = File(p.join(dirA.path, 'legacy back.png'))
      ..writeAsBytesSync(_tinyPng);
    final fileEncoded = File(p.join(dirA.path, 'legacy encoded.png'))
      ..writeAsBytesSync(<int>[..._tinyPng, 0x42]);

    // 形如 file://C:\... 与 file://C:%5CUsers%5C...（文件名里保留一个空格同时覆盖 %20 解码）。
    final legacyBackslash = 'file://${fileBackslash.path}';
    final legacyPercentBackslash =
        'file://${fileEncoded.path.replaceAll(r'\', '%5C').replaceAll(' ', '%20')}';

    await DatabaseService().saveNote(
      Note(
        id: 'note-legacy-1',
        content: '![a]($legacyBackslash)',
        createdAt: DateTime(2026, 1, 8),
        updatedAt: DateTime(2026, 1, 8),
      ),
    );
    await DatabaseService().saveNote(
      Note(
        id: 'note-legacy-2',
        content: '![b]($legacyPercentBackslash)',
        createdAt: DateTime(2026, 1, 8),
        updatedAt: DateTime(2026, 1, 8),
      ),
    );

    final backupStats = await WebDavSyncEngine(dav, DatabaseService()).backup();
    expect(backupStats.resourceUploaded, 2);
    expect(backupStats.errors, 0);

    useMachine(rootB, dbB);
    final restoreStats =
        await WebDavSyncEngine(dav, DatabaseService()).restore();
    expect(restoreStats.resourceRestored, 2);
    expect(restoreStats.errors, 0);

    for (final entry in <String, List<int>>{
      'note-legacy-1': _tinyPng,
      'note-legacy-2': <int>[..._tinyPng, 0x42],
    }.entries) {
      final restored = await DatabaseService().getNoteById(entry.key);
      expect(restored, isNotNull);
      final restoredPath = _localPathFromContent(restored!.content);
      expect(p.isWithin(rootB.path, restoredPath), isTrue);
      expect(File(restoredPath).readAsBytesSync(), entry.value);
      _expectStandardFileUri(
        RegExp(r'!\[[^\]]*\]\(([^)]+)\)')
            .firstMatch(restored.content)!
            .group(1)!,
        restoredPath,
      );
    }
  });

  test('WEBDAV-08 恢复附件遇到 HTTP 503 限流立即熔断，不再死磕剩余文件且保留已恢复内容', () async {
    useMachine(rootA, dbA);
    final dirA = Directory(p.join(rootA.path, 'images'))
      ..createSync(recursive: true);
    for (var i = 0; i < 4; i++) {
      final f = File(p.join(dirA.path, 'img_$i.png'))
        ..writeAsBytesSync(<int>[..._tinyPng, i]);
      await DatabaseService().saveNote(
        Note(
          id: 'note-rl-$i',
          content: '图 $i ![](${_asFileUri(f.path)})',
          createdAt: DateTime(2026, 2, i + 1),
          updatedAt: DateTime(2026, 2, i + 1),
        ),
      );
    }

    final backupStats = await WebDavSyncEngine(dav, DatabaseService()).backup();
    expect(backupStats.resourceUploaded, 4);

    useMachine(rootB, dbB);
    dav.downloadToPathAttempts = 0;
    dav.failDownloadToPathAfter = 1; // 第 1 张成功，第 2 张触发 503 限流

    final restoreStats =
        await WebDavSyncEngine(dav, DatabaseService()).restore();
    expect(restoreStats.rateLimited, isTrue);
    expect(restoreStats.resourceRestored, 1);
    expect(restoreStats.errors, 3, reason: '剩余 3 张计入未完成错误，但立刻熔断');
    expect(
      dav.downloadToPathAttempts,
      2,
      reason: '第 2 张触发 503 后必须立即熔断，不得继续请求第 3/4 张',
    );
    // 笔记本身仍成功合并落库
    expect((await DatabaseService().getNotes()).length, 4);
  });

  test('WEBDAV-09 达到阈值时图片打包进不可变 ZIP 分包，换机恢复整包下载解压且校验 SHA-1', () async {
    useMachine(rootA, dbA);
    final dirA = Directory(p.join(rootA.path, 'images'))
      ..createSync(recursive: true);
    final expectedByNoteId = <String, List<int>>{};
    for (var i = 0; i < 4; i++) {
      final payload = <int>[..._tinyPng, 0x10 + i, 0x20 + i];
      final f = File(p.join(dirA.path, 'bundle_$i.png'))
        ..writeAsBytesSync(payload);
      final noteId = 'note-bundle-$i';
      expectedByNoteId[noteId] = payload;
      await DatabaseService().saveNote(
        Note(
          id: noteId,
          content: '分包图 $i ![](${_asFileUri(f.path)})',
          createdAt: DateTime(2026, 3, i + 1),
          updatedAt: DateTime(2026, 3, i + 1),
        ),
      );
    }

    final engineA = WebDavSyncEngine(
      dav,
      DatabaseService(),
      assetBundleThreshold: 3,
    );
    final backupStats = await engineA.backup();
    expect(backupStats.resourceUploaded, 4);
    expect(backupStats.errors, 0);

    final bundleUploads = dav.uploads
        .where((u) => u.contains('/resources/bundles/bundle_'))
        .toList();
    final singleResourceUploads = dav.uploads
        .where(
          (u) =>
              u.contains('/resources/') && !u.contains('/resources/bundles/'),
        )
        .toList();
    expect(bundleUploads.length, 1, reason: '4 张小图应合并为 1 次 ZIP 分包上传');
    expect(singleResourceUploads, isEmpty);

    // 换机恢复：仅 1 次 downloadFileToPath（整包 ZIP）即可还原全部 4 张图
    useMachine(rootB, dbB);
    dav.downloadToPathAttempts = 0;
    dav.failDownloadToPathAfter = null;
    final restoreStats = await WebDavSyncEngine(
      dav,
      DatabaseService(),
      assetBundleThreshold: 3,
    ).restore();
    expect(restoreStats.resourceRestored, 4);
    expect(restoreStats.errors, 0);
    expect(dav.downloadToPathAttempts, 1, reason: '恢复 4 张打包图片只需下载 1 个 ZIP');

    for (final entry in expectedByNoteId.entries) {
      final restored = await DatabaseService().getNoteById(entry.key);
      expect(restored, isNotNull);
      final localPath = _localPathFromContent(restored!.content);
      expect(p.isWithin(rootB.path, localPath), isTrue);
      expect(File(localPath).readAsBytesSync(), entry.value);
    }
  });

  test('WEBDAV-10 后续增量新增少量图片复用旧不可变分包，仅单文件上传新图', () async {
    useMachine(rootA, dbA);
    final dirA = Directory(p.join(rootA.path, 'images'))
      ..createSync(recursive: true);
    for (var i = 0; i < 3; i++) {
      final f = File(p.join(dirA.path, 'init_$i.png'))
        ..writeAsBytesSync(<int>[..._tinyPng, 0x30 + i]);
      await DatabaseService().saveNote(
        Note(
          id: 'note-inc-$i',
          content: '初批 $i ![](${_asFileUri(f.path)})',
          createdAt: DateTime(2026, 4, i + 1),
          updatedAt: DateTime(2026, 4, i + 1),
        ),
      );
    }

    final engine1 = WebDavSyncEngine(
      dav,
      DatabaseService(),
      assetBundleThreshold: 3,
    );
    expect((await engine1.backup()).errors, 0);
    final uploadsAfterFirst = dav.uploads.length;

    // 增量新增 1 张新图（低于阈值 3）：不重打旧包，只单文件上传新图 + 更新 notes.json
    final addedFile = File(p.join(dirA.path, 'delta_new.png'))
      ..writeAsBytesSync(<int>[..._tinyPng, 0x99]);
    await DatabaseService().saveNote(
      Note(
        id: 'note-inc-new',
        content: '增量新图 ![](${_asFileUri(addedFile.path)})',
        createdAt: DateTime(2026, 4, 10),
        updatedAt: DateTime(2026, 4, 10),
      ),
    );

    final engine2 = WebDavSyncEngine(
      dav,
      DatabaseService(),
      assetBundleThreshold: 3,
    );
    final secondStats = await engine2.backup();
    expect(secondStats.errors, 0);
    expect(secondStats.resourceSkipped, 3, reason: '旧分包里的 3 张图必须直接复用跳过');
    expect(secondStats.resourceUploaded, 1, reason: '只上传 1 张新增图片');

    final secondUploads = dav.uploads.sublist(uploadsAfterFirst);
    expect(
      secondUploads.where((u) => u.contains('/resources/bundles/')),
      isEmpty,
      reason: '已有不可变分包不得重新打包或重传',
    );
    expect(
      secondUploads.where((u) => u.contains('/resources/')).length,
      1,
    );

    // 换机恢复：1 次 ZIP 分包 + 1 次增量单文件，全部 4 张图完整还原
    useMachine(rootB, dbB);
    dav.downloadToPathAttempts = 0;
    final restoreStats = await WebDavSyncEngine(
      dav,
      DatabaseService(),
      assetBundleThreshold: 3,
    ).restore();
    expect(restoreStats.resourceRestored, 4);
    expect(restoreStats.errors, 0);
    expect(dav.downloadToPathAttempts, 2);
  });

  test('WEBDAV-11 旧单文件备份无 bundle 字段仍完全兼容，超阈值大图与视频走独立文件', () async {
    useMachine(rootA, dbA);
    final dirA = Directory(p.join(rootA.path, 'images'))
      ..createSync(recursive: true);
    final small1 = File(p.join(dirA.path, 's1.png'))
      ..writeAsBytesSync(<int>[..._tinyPng, 1]);
    final small2 = File(p.join(dirA.path, 's2.png'))
      ..writeAsBytesSync(<int>[..._tinyPng, 2]);
    final largeImg = File(p.join(dirA.path, 'big.png'))
      ..writeAsBytesSync(List<int>.filled(2048, 7));

    await DatabaseService().saveNote(
      Note(
        id: 'note-mix',
        content:
            '![](${_asFileUri(small1.path)})\n![](${_asFileUri(small2.path)})\n![](${_asFileUri(largeImg.path)})',
        createdAt: DateTime(2026, 5),
        updatedAt: DateTime(2026, 5),
      ),
    );

    final engine = WebDavSyncEngine(
      dav,
      DatabaseService(),
      assetBundleThreshold: 2,
      maxBundledSingleAssetBytes: 1024, // 大于 1KB 走独立文件
    );
    final stats = await engine.backup();
    expect(stats.resourceUploaded, 3);
    expect(
      dav.uploads.where((u) => u.contains('/resources/bundles/')).length,
      1,
    );
    expect(
      dav.uploads
          .where(
            (u) =>
                u.contains('/resources/') && !u.contains('/resources/bundles/'),
          )
          .length,
      1,
      reason: '超过单文件上限的大图应走独立文件上传',
    );

    useMachine(rootB, dbB);
    dav.downloadToPathAttempts = 0;
    final restored = await WebDavSyncEngine(
      dav,
      DatabaseService(),
      assetBundleThreshold: 2,
      maxBundledSingleAssetBytes: 1024,
    ).restore();
    expect(restored.resourceRestored, 3);
    expect(restored.errors, 0);
    expect(dav.downloadToPathAttempts, 2, reason: '1 个 ZIP 包 + 1 个独立大图');
  });
}
