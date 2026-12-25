import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/models/webdav_config.dart';
import 'package:inkpaper/platform/app_storage.dart';
import 'package:inkpaper/services/database_service.dart';
import 'package:inkpaper/services/sync/webdav_v2.dart';
import 'package:inkpaper/services/sync/webdav_v2_assets.dart';
import 'package:inkpaper/services/sync/webdav_v2_client.dart';
import 'package:inkpaper/services/sync/webdav_v2_http.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const _v2Config = WebDavConfig(
  serverUrl: 'https://example.invalid/dav',
  syncPath: '/Backup/',
  username: 'tester',
  password: 'secret',
  enabled: true,
  syncV2Enabled: true,
);

/// 仅实现 V2 接口 get/put 的最小内存 WebDAV（带强 ETag 条件请求）。
class _MemTransport extends WebDavV2HttpTransport {
  _MemTransport() : super(_v2Config);

  final Map<String, WebDavV2Response> files = <String, WebDavV2Response>{};
  int _revision = 0;

  @override
  Future<WebDavV2ProbeResult> probe() async => const WebDavV2ProbeResult();

  @override
  Future<bool> namespaceIsEmpty() async =>
      files.keys.every((key) => key == WebDavV2.manifestPath);

  @override
  Future<WebDavV2Response> get(String path, {String? ifNoneMatch}) async {
    final existing = files[path];
    if (existing == null) {
      return const WebDavV2Response(statusCode: HttpStatus.notFound);
    }
    if (ifNoneMatch != null && ifNoneMatch == existing.etag) {
      return WebDavV2Response(statusCode: 304, etag: existing.etag);
    }
    return existing;
  }

  @override
  Future<WebDavV2Response> put(
    String path,
    List<int> body, {
    String? ifMatch,
    String? ifNoneMatch,
  }) async {
    final existing = files[path];
    if ((ifNoneMatch == '*' && existing != null) ||
        (ifMatch != null && existing?.etag != ifMatch)) {
      return WebDavV2Response(
        statusCode: HttpStatus.preconditionFailed,
        etag: existing?.etag,
      );
    }
    final etag = '"mem-${++_revision}"';
    final response = WebDavV2Response(
      statusCode: existing == null ? HttpStatus.created : HttpStatus.ok,
      body: body,
      etag: etag,
    );
    files[path] = WebDavV2Response(
      statusCode: HttpStatus.ok,
      body: body,
      etag: etag,
    );
    return response;
  }

  @override
  void close() {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory supportDir;
  late Directory documentsDir;
  const pathProviderChannel = MethodChannel('plugins.flutter.io/path_provider');

  setUp(() async {
    supportDir = await Directory.systemTemp.createTemp('ip_v2_support_');
    documentsDir = await Directory.systemTemp.createTemp('ip_v2_documents_');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      pathProviderChannel,
      (call) async {
        switch (call.method) {
          case 'getApplicationSupportDirectory':
            return supportDir.path;
          case 'getApplicationDocumentsDirectory':
            return documentsDir.path;
          default:
            return supportDir.path;
        }
      },
    );
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    sqfliteFfiInit();
  });

  tearDown(() async {
    debugDefaultTargetPlatformOverride = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(pathProviderChannel, null);
    DatabaseService.debugOverrideDatabase(null);
    if (await supportDir.exists()) {
      await supportDir.delete(recursive: true);
    }
    if (await documentsDir.exists()) {
      await documentsDir.delete(recursive: true);
    }
  });

  test('桌面端 getAppDataDirectory 使用 ApplicationSupport 而非 Documents', () async {
    final dir = await getAppDataDirectory();
    expect(dir.path, supportDir.path);
    expect(await dir.exists(), isTrue);
  });

  test('WebDavV2Assets 默认 dataDirectory 对齐 getAppDataDirectory', () async {
    final supportImage =
        File(p.join(supportDir.path, 'images', 'from_support.png'));
    await supportImage.parent.create(recursive: true);
    await supportImage.writeAsBytes(<int>[1, 2, 3, 4]);

    final docsImage =
        File(p.join(documentsDir.path, 'images', 'from_docs.png'));
    await docsImage.parent.create(recursive: true);
    await docsImage.writeAsBytes(<int>[5, 6, 7, 8]);

    final transport = _MemTransport();
    final assets = WebDavV2Assets(transport);

    final ref = await assets.encodePath('images/from_support.png');
    expect(ref, startsWith('inkpaper-asset://'));

    // 对照：仅存在于 Documents 目录下的图片不应再被默认 dataDirectory 找到。
    await expectLater(
      assets.encodePath('images/from_docs.png'),
      throwsA(
        isA<WebDavV2AssetException>().having(
          (e) => e.failure,
          'failure',
          WebDavV2AssetFailure.unavailable,
        ),
      ),
    );
  });

  test(
      'WebDavV2Client 默认 backupRoot 在 setup 时写入 ApplicationSupport/sync/backups',
      () async {
    final db = await databaseFactoryFfi.openDatabase(
      inMemoryDatabasePath,
      options: OpenDatabaseOptions(
        singleInstance: false,
        version: DatabaseService.schemaVersion,
        onCreate: (db, _) => DatabaseService.createSchema(db),
      ),
    );
    addTearDown(db.close);
    DatabaseService.debugOverrideDatabase(db);
    addTearDown(() => DatabaseService.debugOverrideDatabase(null));

    final transport = _MemTransport();
    final client = WebDavV2Client(
      DatabaseService(),
      _v2Config,
      transport: transport,
    );

    // 未显式 allowSetup 时拒绝自动建库。
    await expectLater(
      client.sync(),
      throwsA(isA<WebDavV2SetupRequired>()),
    );
    expect(
      await Directory(p.join(supportDir.path, 'sync', 'backups')).exists(),
      isFalse,
    );

    await client.sync(allowSetup: true);

    final supportBackups =
        Directory(p.join(supportDir.path, 'sync', 'backups'));
    final backupFiles = await supportBackups
        .list()
        .where((entity) => entity is File && entity.path.endsWith('.json'))
        .toList();
    expect(backupFiles, hasLength(1));
    expect(
      p.basename(backupFiles.single.path),
      startsWith('pre_v2_'),
    );
    final backupJson = jsonDecode(
      await (backupFiles.single as File).readAsString(),
    );
    expect(backupJson, isA<Map<String, dynamic>>());

    // Documents 目录下不应再生成同步备份目录。
    expect(
      await Directory(p.join(documentsDir.path, 'sync', 'backups')).exists(),
      isFalse,
    );
  });
}
