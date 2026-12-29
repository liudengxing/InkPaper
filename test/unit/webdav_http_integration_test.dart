// ============================================================
// WebDAV 真实 HTTP 链路集成测试
//
// `webdav_folder_sync_test.dart` 用的是内存假 WebDavService：只验证同步引擎
// 的状态机，测不到「gzip 上传 → GET 下载」「MKCOL 建目录」「PROPFIND 列目录」
// 「PUT 流式上传图片」「DELETE 归档」这些真正走 HTTP 的约定。
//
// 这里起一个只监听 127.0.0.1 的内存 WebDAV 服务端（dart:io HttpServer），
// 接真实的 WebDavService（webdav_client + dio + dart:io HttpClient），
// 两台机器各自用独立客户端对同一个服务端跑同步。
// ============================================================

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

/// 1×1 的 PNG，够小但确实是可解码的图片字节。
final Uint8List _tinyPng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
);

/// flutter_test 默认会把所有 dart:io HttpClient 请求替换成返回 400 的假客户端；
/// 本文件要连本机环回的真实 WebDAV 服务，必须恢复真实 HttpClient。
class _RealHttpOverrides extends HttpOverrides {}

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

/// 监听 127.0.0.1 的内存 WebDAV 服务端。
///
/// 只实现同步引擎实际会用到的子集：OPTIONS / PROPFIND / MKCOL / PUT / GET /
/// DELETE / COPY / MOVE / HEAD，并支持 Basic 认证握手（握手流程与
/// webdav_client 的「先无认证 → 401 升级 Basic → 重试」一致）。
class _LoopbackWebDavServer {
  HttpServer? _server;

  /// 远端文件，key 为不带尾部斜杠的绝对路径。
  final Map<String, List<int>> files = <String, List<int>>{};

  /// 远端目录，key 统一带尾部斜杠（根目录为 '/'）。
  final Set<String> dirs = <String>{'/'};

  /// 每个 HTTP 方法被调用的次数（如 'MKCOL': 3）。
  final Map<String, int> methodCounts = <String, int>{};

  /// 每次请求的「方法 + 路径」，便于断言真正走过哪些 HTTP 调用。
  final List<String> requests = <String>[];

  /// 服务端返回 401 的次数（验证认证握手确实发生）。
  int unauthorizedCount = 0;

  String? _expectedAuthorization;

  int get port => _server!.port;

  String get baseUrl => 'http://127.0.0.1:$port/';

  void requireCredentials(String user, String password) {
    _expectedAuthorization =
        'Basic ${base64Encode(utf8.encode('$user:$password'))}';
  }

  Future<void> start() async {
    _server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server!.listen(_handle);
  }

  Future<void> close() async {
    await _server?.close(force: true);
    _server = null;
  }

  // ── 路径工具 ────────────────────────────────────────────────────────────

  static String _cleanPath(String raw) {
    var path = raw.startsWith('/') ? raw : '/$raw';
    path = path.replaceAll(RegExp('/+'), '/');
    return path;
  }

  static String _dirKey(String raw) {
    final path = _cleanPath(raw);
    return path.endsWith('/') ? path : '$path/';
  }

  /// '/InkPaper/sync/notes/' → '/InkPaper/sync/'；'/InkPaper/' → '/'。
  static String _parentOf(String path) {
    final trimmed =
        path.endsWith('/') ? path.substring(0, path.length - 1) : path;
    final index = trimmed.lastIndexOf('/');
    if (index <= 0) {
      return '/';
    }
    return trimmed.substring(0, index + 1);
  }

  // ── 请求处理 ────────────────────────────────────────────────────────────

  Future<void> _handle(HttpRequest request) async {
    final method = request.method.toUpperCase();
    final rawPath = _cleanPath(request.uri.path);
    methodCounts[method] = (methodCounts[method] ?? 0) + 1;
    requests.add('$method $rawPath');

    final expected = _expectedAuthorization;
    if (expected != null &&
        request.headers.value(HttpHeaders.authorizationHeader) != expected) {
      unauthorizedCount++;
      await request.drain<void>();
      request.response.statusCode = HttpStatus.unauthorized;
      request.response.headers.set(
        HttpHeaders.wwwAuthenticateHeader,
        'Basic realm="InkPaper Loopback"',
      );
      request.response.headers.contentLength = 0;
      await request.response.close();
      return;
    }

    final response = request.response;
    switch (method) {
      case 'OPTIONS':
        await request.drain<void>();
        response.headers.set('DAV', '1, 2');
        response.headers.set(
          'Allow',
          'OPTIONS, PROPFIND, MKCOL, GET, HEAD, PUT, DELETE, COPY, MOVE',
        );
        await _respond(response, HttpStatus.ok);
        return;
      case 'PROPFIND':
        await request.drain<void>();
        await _handlePropfind(response, rawPath);
        return;
      case 'MKCOL':
        await request.drain<void>();
        final key = _dirKey(rawPath);
        if (dirs.contains(key)) {
          await _respond(response, HttpStatus.methodNotAllowed);
        } else if (!dirs.contains(_parentOf(key))) {
          await _respond(response, HttpStatus.conflict);
        } else {
          dirs.add(key);
          await _respond(response, HttpStatus.created);
        }
        return;
      case 'PUT':
        final bytes = await _readBody(request);
        if (rawPath.endsWith('/')) {
          await _respond(response, HttpStatus.methodNotAllowed);
          return;
        }
        if (!dirs.contains(_parentOf(rawPath))) {
          await _respond(response, HttpStatus.conflict);
          return;
        }
        final existed = files.containsKey(rawPath);
        files[rawPath] = bytes;
        await _respond(
          response,
          existed ? HttpStatus.noContent : HttpStatus.created,
        );
        return;
      case 'GET':
      case 'HEAD':
        await request.drain<void>();
        final bytes = files[rawPath];
        if (bytes == null) {
          await _respond(response, HttpStatus.notFound);
          return;
        }
        response.statusCode = HttpStatus.ok;
        response.headers
            .set(HttpHeaders.contentTypeHeader, 'application/octet-stream');
        response.headers.contentLength = bytes.length;
        if (method == 'GET') {
          response.add(bytes);
        }
        await response.close();
        return;
      case 'DELETE':
        await request.drain<void>();
        if (files.remove(rawPath) != null) {
          await _respond(response, HttpStatus.noContent);
          return;
        }
        final dirKey = _dirKey(rawPath);
        if (dirKey != '/' && dirs.contains(dirKey)) {
          dirs.removeWhere((d) => d == dirKey || d.startsWith(dirKey));
          files.removeWhere((f, _) => f.startsWith(dirKey));
          await _respond(response, HttpStatus.noContent);
        } else {
          await _respond(response, HttpStatus.notFound);
        }
        return;
      case 'COPY':
      case 'MOVE':
        await request.drain<void>();
        final destination = request.headers.value('destination');
        final source = files[rawPath];
        if (destination == null || source == null) {
          await _respond(response, HttpStatus.notFound);
          return;
        }
        final destPath = _cleanPath(Uri.parse(destination).path);
        if (!dirs.contains(_parentOf(destPath))) {
          await _respond(response, HttpStatus.conflict);
          return;
        }
        final existed = files.containsKey(destPath);
        files[destPath] = List<int>.from(source);
        if (method == 'MOVE') {
          files.remove(rawPath);
        }
        await _respond(
          response,
          existed ? HttpStatus.noContent : HttpStatus.created,
        );
        return;
      default:
        await request.drain<void>();
        await _respond(response, HttpStatus.methodNotAllowed);
        return;
    }
  }

  Future<void> _handlePropfind(HttpResponse response, String rawPath) async {
    final key = _dirKey(rawPath);
    if (dirs.contains(key)) {
      final buffer = StringBuffer(
        '<?xml version="1.0" encoding="utf-8"?>'
        '<D:multistatus xmlns:D="DAV:">',
      );
      // 第一个 response 必须是目录自身：webdav_client 解析时会跳过它。
      _writeEntry(buffer, key, isDir: true, size: 0);
      final childDirs =
          dirs.where((d) => d != key && _parentOf(d) == key).toList()..sort();
      for (final dir in childDirs) {
        _writeEntry(buffer, dir, isDir: true, size: 0);
      }
      final childFiles = files.keys.where((f) => _parentOf(f) == key).toList()
        ..sort();
      for (final file in childFiles) {
        _writeEntry(buffer, file, isDir: false, size: files[file]!.length);
      }
      buffer.write('</D:multistatus>');
      await _respond(
        response,
        multiStatus,
        body: utf8.encode(buffer.toString()),
        contentType: 'application/xml; charset=utf-8',
      );
      return;
    }
    final bytes = files[rawPath];
    if (bytes != null) {
      final buffer = StringBuffer(
        '<?xml version="1.0" encoding="utf-8"?>'
        '<D:multistatus xmlns:D="DAV:">',
      );
      _writeEntry(buffer, rawPath, isDir: false, size: bytes.length);
      buffer.write('</D:multistatus>');
      await _respond(
        response,
        multiStatus,
        body: utf8.encode(buffer.toString()),
        contentType: 'application/xml; charset=utf-8',
      );
      return;
    }
    await _respond(response, HttpStatus.notFound);
  }

  static const int multiStatus = 207;

  static void _writeEntry(
    StringBuffer buffer,
    String href, {
    required bool isDir,
    required int size,
  }) {
    buffer.write(
      '<D:response><D:href>${const HtmlEscape().convert(href)}</D:href>'
      '<D:propstat><D:prop>',
    );
    if (isDir) {
      buffer.write('<D:resourcetype><D:collection/></D:resourcetype>');
    } else {
      buffer.write(
        '<D:resourcetype/>'
        '<D:getcontentlength>$size</D:getcontentlength>'
        '<D:getcontenttype>application/octet-stream</D:getcontenttype>'
        '<D:getetag>"$size"</D:getetag>',
      );
    }
    buffer.write(
      '</D:prop><D:status>HTTP/1.1 200 OK</D:status></D:propstat></D:response>',
    );
  }

  static Future<List<int>> _readBody(HttpRequest request) async {
    final builder = BytesBuilder(copy: false);
    await for (final chunk in request) {
      builder.add(chunk);
    }
    return builder.takeBytes();
  }

  static Future<void> _respond(
    HttpResponse response,
    int status, {
    List<int>? body,
    String? contentType,
  }) async {
    response.statusCode = status;
    if (contentType != null) {
      response.headers.set(HttpHeaders.contentTypeHeader, contentType);
    }
    if (body != null) {
      response.headers.contentLength = body.length;
      response.add(body);
    } else {
      response.headers.contentLength = 0;
    }
    await response.close();
  }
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
  HttpOverrides.global = _RealHttpOverrides();

  late _LoopbackWebDavServer server;
  late Directory rootA;
  late Directory rootB;
  late Database dbA;
  late Database dbB;
  late WebDavConfig config;
  late WebDavService davA;
  late WebDavService davB;

  void useMachine(Directory root, Database db) {
    PathProviderPlatform.instance = _FakePathProvider(root.path);
    DatabaseService.debugOverrideDatabase(db);
  }

  /// A 机时间总是早于 B 机一点，避免任何依赖「谁更晚」的偶然通过。
  WebDavFolderSyncEngine engineFor(
    WebDavService dav,
    Directory root,
    String name,
    int minute,
  ) {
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
    return engineFor(davA, rootA, 'PC-A', minute).sync();
  }

  Future<SyncStats> runB(int minute) async {
    useMachine(rootB, dbB);
    return engineFor(davB, rootB, 'PC-B', minute).sync();
  }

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

  Map<String, dynamic> remoteManifest() => jsonDecode(
        utf8.decode(gzip.decode(server.files['/InkPaper/sync/manifest.json']!)),
      ) as Map<String, dynamic>;

  setUp(() async {
    server = _LoopbackWebDavServer();
    await server.start();
    rootA = Directory.systemTemp.createTempSync('inkpaper_http_a');
    rootB = Directory.systemTemp.createTempSync('inkpaper_http_b');
    dbA = await _openMemoryDb();
    dbB = await _openMemoryDb();
    config = WebDavConfig(
      serverUrl: server.baseUrl,
      username: 'alice',
      password: 'app-pass',
    );
    davA = WebDavService();
    davB = WebDavService();
    await davA.initialize(config);
    await davB.initialize(config);
  });

  tearDown(() async {
    davA.dispose();
    davB.dispose();
    DatabaseService.debugOverrideDatabase(null);
    await dbA.close();
    await dbB.close();
    await server.close();
    for (final dir in <Directory>[rootA, rootB]) {
      if (dir.existsSync()) {
        dir.deleteSync(recursive: true);
      }
    }
  });

  test('HTTP-01 真实往返：A 上传 → B 下载 → A 取回且二次同步幂等', () async {
    useMachine(rootA, dbA);
    await DatabaseService().saveNote(makeNote('note-a', 'A 机的笔记 #工作'));

    final firstA = await runA(1);
    expect(firstA.errors, 0, reason: firstA.errorSamples.join('\n'));
    expect(firstA.uploaded, 1);

    // 同步引擎真的通过 HTTP 建了目录、传了文件、列了资源，且不发送多余 OPTIONS 探测。
    expect(
      server.methodCounts.keys,
      containsAll(<String>['MKCOL', 'PROPFIND', 'PUT', 'GET']),
    );
    expect(server.methodCounts['OPTIONS'] ?? 0, 0);
    expect(
      server.dirs,
      containsAll(<String>[
        '/InkPaper/',
        '/InkPaper/sync/',
        '/InkPaper/sync/notes/',
        '/InkPaper/sync/devices/',
        '/InkPaper/sync/trash/',
        '/InkPaper/sync/assets/',
      ]),
    );
    expect(
      server.files.containsKey('/InkPaper/sync/notes/note-a.json'),
      isTrue,
    );

    // 上传落盘的是 gzip 内容（WebDavService.uploadFile 的压缩约定），
    // 且服务端收到的 manifest 能被解压并解析出协议版本与笔记条目。
    final manifestBytes = server.files['/InkPaper/sync/manifest.json']!;
    expect(manifestBytes.take(2), <int>[0x1f, 0x8b]);
    final manifest = remoteManifest();
    expect(manifest['protocol'], WebDavFolderSyncEngine.protocolVersion);
    expect((manifest['notes'] as Map).containsKey('note-a'), isTrue);
    expect((manifest['devices'] as Map).length, 1);

    // B 机带自己的一条笔记首次同步：从服务端下载 A 的笔记文件。
    useMachine(rootB, dbB);
    await DatabaseService().saveNote(makeNote('note-b', 'B 机的笔记 #生活'));
    final firstB = await runB(2);
    expect(firstB.errors, 0, reason: firstB.errorSamples.join('\n'));
    expect(firstB.uploaded, 1);
    expect(firstB.downloaded, 1);
    final notesB = await activeNotes();
    expect(notesB.keys.toSet(), <String>{'note-a', 'note-b'});
    expect(notesB['note-a']!.content, 'A 机的笔记 #工作');
    expect(notesB['note-a']!.tags, contains('工作'));

    // 两台设备各自登记在 manifest 里。
    expect((remoteManifest()['devices'] as Map).length, 2);

    // A 再同步取回 B 的笔记；随后双方都是幂等的（没有多余 PUT/DELETE）。
    int notePuts() => server.requests
        .where((r) => r.startsWith('PUT /InkPaper/sync/notes/'))
        .length;
    final notePutsBeforeIdle = notePuts();
    final secondA = await runA(3);
    expect(secondA.errors, 0, reason: secondA.errorSamples.join('\n'));
    expect(secondA.downloaded, 1);
    expect((await activeNotes()).keys.toSet(), <String>{'note-a', 'note-b'});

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
    // 静默同步仍会刷新设备文件与 manifest，但不应再上传任何笔记文件。
    expect(
      notePuts(),
      notePutsBeforeIdle,
      reason: '内容没变化的笔记不应被重复 PUT',
    );
  });

  test('HTTP-02 并发修改冲突：真实拉取对端版本并在本地保留两份', () async {
    useMachine(rootA, dbA);
    await DatabaseService().saveNote(makeNote('note-1', '共同基线'));
    expect((await runA(1)).errors, 0);
    expect((await runB(2)).errors, 0);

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

    final upA = await runA(3);
    expect(upA.errors, 0, reason: upA.errorSamples.join('\n'));
    expect(upA.uploaded, 1);
    expect(upA.conflicts, 0);

    // B 同步：通过 HTTP 下载 A 的版本，检测冲突并另存冲突副本。
    final syncB = await runB(4);
    expect(syncB.errors, 0, reason: syncB.errorSamples.join('\n'));
    expect(syncB.conflicts, 1);
    final notesB = await activeNotes();
    expect(notesB.length, 2);
    expect(notesB['note-1']!.content, 'B 的离线版本');
    final copyB = notesB.values.firstWhere((n) => n.id != 'note-1');
    expect(copyB.content, contains('同步冲突副本'));
    expect(copyB.content, contains('A 的离线版本'));

    final log = await readSyncConflictLog(
      stateFilePath: p.join(rootB.path, 'sync_state.json'),
    );
    expect(log, hasLength(1));
    expect(log.first['kind'], 'both_edited');
    expect(log.first['noteId'], 'note-1');
    expect(log.first['conflictCopyId'], copyB.id);

    // A 再同步：拿到 B 版本作为原笔记 + 冲突副本，两端内容一致。
    final pullA = await runA(5);
    expect(pullA.errors, 0, reason: pullA.errorSamples.join('\n'));
    expect(pullA.conflicts, 0);
    expect(pullA.downloaded, greaterThanOrEqualTo(1));
    final notesA = await activeNotes();
    expect(notesA['note-1']!.content, 'B 的离线版本');
    expect(notesA.containsKey(copyB.id), isTrue);
    expect(notesA[copyB.id]!.content, contains('A 的离线版本'));

    final idleB = await runB(6);
    expect(idleB.conflicts, 0);
    expect(idleB.uploaded, 0);
    expect(idleB.downloaded, 0);
  });

  test('HTTP-03 图片附件：流式 PUT 上传、GET 下载落盘并改写正文引用', () async {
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
    expect(upA.errors, 0, reason: upA.errorSamples.join('\n'));
    expect(upA.uploaded, 1);
    expect(upA.resourceUploaded, 1);

    // 服务端收到的是图片原始字节（不是 gzip），内容寻址命名与 sha1 一致。
    final digest = sha1.convert(_tinyPng).toString();
    final assetName = '${digest.substring(0, 24)}.png';
    final remoteAssetPath = '/InkPaper/sync/assets/$assetName';
    expect(server.files.containsKey(remoteAssetPath), isTrue);
    expect(server.files[remoteAssetPath], _tinyPng);

    // B 同步：通过真实 HTTP 下载 manifest、笔记与图片二进制，写入自己的 images 目录。
    final downB = await runB(2);
    expect(downB.errors, 0, reason: downB.errorSamples.join('\n'));
    expect(downB.downloaded, 1);
    final contentB = (await activeNotes())['note-img']!.content;
    expect(contentB, isNot(contains(ref)));
    expect(contentB, contains('sync_$assetName'));
    final localPathB = p.join(rootB.path, 'images', 'sync_$assetName');
    expect(File(localPathB).existsSync(), isTrue);
    expect(File(localPathB).readAsBytesSync(), _tinyPng);

    // 对端不用重复上传同一张图；A 再同步也不重新传。
    final idleB = await runB(3);
    expect(idleB.uploaded, 0);
    expect(idleB.resourceUploaded, 0);
    final idleA = await runA(4);
    expect(idleA.uploaded, 0);
    expect(idleA.resourceUploaded, 0);
  });

  test('HTTP-04 删除传播：保留旧正文、上传 trash 归档并更新墓碑', () async {
    useMachine(rootA, dbA);
    await DatabaseService().saveNote(makeNote('note-del', '将被删除的笔记'));
    expect((await runA(1)).errors, 0);
    expect((await runB(2)).errors, 0);

    useMachine(rootA, dbA);
    await DatabaseService().softDeleteNote('note-del');
    final delA = await runA(3);
    expect(delA.errors, 0, reason: delA.errorSamples.join('\n'));
    expect(delA.deleted, 1);
    expect(
      server.requests,
      isNot(contains('DELETE /InkPaper/sync/notes/note-del.json')),
    );
    expect(
      server.files.containsKey('/InkPaper/sync/notes/note-del.json'),
      isTrue,
    );
    expect(
      server.files.containsKey('/InkPaper/sync/trash/note-del.json'),
      isTrue,
    );
    final entry = (remoteManifest()['notes'] as Map)['note-del'] as Map;
    expect(entry['deleted'], isTrue);
    expect(entry['deletedAt'], isNotNull);
    expect(entry['hash'], deletedNoteHash('note-del'));

    // B 同步：下载墓碑与 trash 归档后本地进入最近删除，仍可恢复。
    final delB = await runB(4);
    expect(delB.errors, 0, reason: delB.errorSamples.join('\n'));
    expect(delB.deleted, 1);
    expect((await activeNotes()).containsKey('note-del'), isFalse);
    final deletedB = await deletedNotes();
    expect(deletedB.containsKey('note-del'), isTrue);
    expect(deletedB['note-del']!.content, '将被删除的笔记');

    final idleA = await runA(5);
    final idleB = await runB(6);
    expect(idleA.deleted + idleA.downloaded + idleA.uploaded, 0);
    expect(idleB.deleted + idleB.downloaded + idleB.uploaded, 0);

    useMachine(rootB, dbB);
    await DatabaseService().restoreDeletedNote('note-del');
    expect((await activeNotes()).containsKey('note-del'), isTrue);
  });

  test('HTTP-05 认证：预发 Basic 凭据一次成功（无 401 往返）；错误密码连接失败', () async {
    server.requireCredentials('alice', 'app-pass');
    davA.dispose();
    davA = WebDavService();
    await davA.initialize(
      WebDavConfig(
        serverUrl: server.baseUrl,
        username: 'alice',
        password: 'app-pass',
      ),
    );

    expect(await davA.testConnection(), isTrue);
    expect(
      server.unauthorizedCount,
      0,
      reason: '客户端应直接预发 Basic 认证，减少多余 401 往返',
    );
    // 连接测试会写入并清理探测文件。
    expect(
      server.requests
          .any((r) => r.startsWith('PUT /InkPaper/.InkPaper-connection-')),
      isTrue,
    );
    expect(
      server.requests
          .any((r) => r.startsWith('DELETE /InkPaper/.InkPaper-connection-')),
      isTrue,
    );
    expect(
      server.files.keys.where((k) => k.contains('.InkPaper-connection-')),
      isEmpty,
    );

    final wrongPassword = WebDavService();
    await wrongPassword.initialize(
      WebDavConfig(
        serverUrl: server.baseUrl,
        username: 'alice',
        password: 'wrong-password',
      ),
    );
    expect(await wrongPassword.testConnection(), isFalse);
    expect(server.unauthorizedCount, greaterThan(0));
    wrongPassword.dispose();
  });

  test('HTTP-06 getFileInfo 正确返回文件元信息并触发零变更同步单次 PROPFIND 短路', () async {
    useMachine(rootA, dbA);
    await DatabaseService().saveNote(makeNote('note-etag', 'ETag 短路测试'));
    expect((await runA(1)).errors, 0);

    final info = await davA.getFileInfo('/InkPaper/sync/manifest.json');
    expect(info, isNotNull);
    expect(info!.isDir, isFalse);
    expect(info.size, server.files['/InkPaper/sync/manifest.json']!.length);
    expect(info.eTag, isNotNull);
    expect(await davA.getFileInfo('/InkPaper/sync/missing.json'), isNull);

    final requestsBefore = server.requests.length;
    final idle = await runA(2);
    expect(idle.errors, 0);
    expect(idle.uploaded + idle.downloaded + idle.deleted, 0);
    // 零变更快速短路：只发一次 PROPFIND 校验 manifest ETag，不 GET 也不 PUT。
    final idleRequests = server.requests.sublist(requestsBefore);
    expect(idleRequests, <String>['PROPFIND /InkPaper/sync/manifest.json']);
  });

  test(
      'HTTP-07 downloadFileToPath 跟随跨源 302 下载且剥离 Authorization，GET 不带 Content-Length',
      () async {
    String? cdnAuthHeader;
    int? cdnContentLength;
    final cdnServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() async => cdnServer.close(force: true));
    final payload = List<int>.generate(4096, (i) => i % 251);
    cdnServer.listen((HttpRequest req) async {
      cdnAuthHeader = req.headers.value(HttpHeaders.authorizationHeader);
      cdnContentLength = req.headers.contentLength;
      req.response.statusCode = HttpStatus.ok;
      req.response.headers.contentLength = payload.length;
      req.response.add(payload);
      await req.response.close();
    });

    final originServer = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() async => originServer.close(force: true));
    int? originGetContentLength;
    originServer.listen((HttpRequest req) async {
      originGetContentLength = req.headers.contentLength;
      req.response.statusCode = HttpStatus.found;
      req.response.headers.set(
        HttpHeaders.locationHeader,
        'http://${cdnServer.address.address}:${cdnServer.port}/signed/img.jpg',
      );
      await req.response.close();
    });

    final client = WebDavService();
    addTearDown(client.dispose);
    await client.initialize(
      WebDavConfig(
        serverUrl:
            'http://${originServer.address.address}:${originServer.port}',
        username: 'alice',
        password: 'secret-password',
      ),
    );

    final outFile = File(p.join(rootA.path, 'redirected.jpg'));
    await client.downloadFileToPath(
      '/InkPaper/resources/img.jpg',
      outFile.path,
    );

    expect(outFile.readAsBytesSync(), payload);
    expect(originGetContentLength, -1, reason: 'GET 请求不应携带 Content-Length: 0');
    expect(cdnContentLength, -1, reason: '跨源重定向后的 GET 不应携带 Content-Length');
    expect(cdnAuthHeader, isNull, reason: '跨源重定向必须剥离 Basic Authorization');
  });
}
