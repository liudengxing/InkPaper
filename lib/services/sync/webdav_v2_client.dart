import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:inkpaper/models/webdav_config.dart';
import 'package:inkpaper/platform/app_storage.dart';
import 'package:inkpaper/services/database_service.dart';
import 'package:inkpaper/services/sync/webdav_v2.dart';
import 'package:inkpaper/services/sync/webdav_v2_http.dart';
import 'package:inkpaper/services/sync/webdav_v2_notes.dart';
import 'package:inkpaper/services/webdav_sync_engine.dart' show SyncStats;
import 'package:path/path.dart' as p;
import 'package:uuid/uuid.dart';

class WebDavV2SetupRequired implements Exception {
  const WebDavV2SetupRequired([this.message = '请先在 WebDAV 设置中手动确认多端同步']);

  final String message;

  @override
  String toString() => 'WebDavV2SetupRequired: $message';
}

/// Only a manual setup may initialize or join a namespace. A disappeared
/// manifest in an already bound namespace is always treated as data loss.
class WebDavV2Client {
  WebDavV2Client(this.db, this.config, {this.transport, this.backupRoot});

  final DatabaseService db;
  final WebDavConfig config;
  final WebDavV2HttpTransport? transport;
  final Directory? backupRoot;
  static final _active = <String>{};

  Future<SyncStats> sync({bool allowSetup = false}) async {
    if (!config.enabled || !config.isValid || !config.usesSecureTransport) {
      throw StateError('请启用 WebDAV 并检查连接配置');
    }
    final database = await db.database;
    if (!_active.add(database.path)) {
      throw StateError('已有同步任务运行中');
    }
    WebDavV2HttpTransport? owned;
    try {
      final client = transport ?? (owned = WebDavV2HttpTransport(config));
      final canonicalServerUrl = _canonicalServerUrl(config.serverUrl);
      final scope = sha256
          .convert(
            utf8.encode(
              jsonEncode([
                canonicalServerUrl,
                config.username,
                config.fullSyncPath,
              ]),
            ),
          )
          .toString();
      await database.execute('CREATE TABLE IF NOT EXISTS webdav_v2_binding ('
          'scope TEXT PRIMARY KEY, library TEXT NOT NULL UNIQUE, '
          'device TEXT NOT NULL, active INTEGER NOT NULL)');
      final rows = await database
          .query('webdav_v2_binding', where: 'scope = ?', whereArgs: [scope]);
      final binding = rows.isEmpty ? null : rows.single;
      final setup = binding == null || binding['active'] != 1;
      if (setup && !allowSetup) {
        throw const WebDavV2SetupRequired();
      }
      if (setup) {
        final result = await client.probe();
        if (!result.supported) {
          throw StateError('WebDAV 条件写入验证未通过，请检查服务器和网络。已停止同步。');
        }
      }
      final manifest = await client.get(WebDavV2.manifestPath);
      if (manifest.statusCode == 404 && binding != null) {
        throw StateError('已绑定的同步库缺少清单，请先恢复远端数据');
      }
      if (manifest.statusCode != 404 && manifest.statusCode != 200) {
        throw StateError('同步清单读取失败，HTTP ${manifest.statusCode}');
      }
      if (manifest.statusCode == 404 && !await client.namespaceIsEmpty()) {
        throw StateError('远端目录存在未识别的数据，已停止建库');
      }
      final device = binding?['device'] as String? ?? const Uuid().v4();
      if (setup) {
        final root = backupRoot ?? await getAppDataDirectory();
        final folder = await Directory(p.join(root.path, 'sync', 'backups'))
            .create(recursive: true);
        await File(p.join(folder.path, 'pre_v2_${const Uuid().v4()}.json'))
            .writeAsString(await db.exportNotesToJson(), flush: true);
      }
      var current = manifest;
      if (manifest.statusCode == 404) {
        final body = utf8.encode(
          jsonEncode({
            'protocol': 2,
            'libraryId': const Uuid().v4(),
            'generation': 1,
            'commitId': const Uuid().v4(),
            'notes': {},
            'conflicts': {},
          }),
        );
        final written =
            await client.put(WebDavV2.manifestPath, body, ifNoneMatch: '*');
        if (![200, 201, 204, 412].contains(written.statusCode)) {
          throw StateError('创建同步库失败，HTTP ${written.statusCode}');
        }
        current = await client.get(WebDavV2.manifestPath);
      }
      if (current.statusCode != 200 || !isWebDavV2StrongEtag(current.etag)) {
        throw StateError('同步清单缺失或服务器未提供强 ETag');
      }
      final remote = WebDavV2Manifest.decode(current.body);
      if (binding != null && binding['library'] != remote.libraryId) {
        throw StateError('远端库已更换，已停止同步以保护本机笔记');
      }
      if (setup) {
        await database.transaction((txn) async {
          await txn.update('webdav_v2_binding', {'active': 0});
          if (binding == null) {
            final existingLibrary = await txn.query(
              'webdav_v2_binding',
              where: 'library = ?',
              whereArgs: [remote.libraryId],
            );
            if (existingLibrary.isNotEmpty) {
              await txn.update(
                'webdav_v2_binding',
                {'scope': scope, 'device': device, 'active': 1},
                where: 'library = ?',
                whereArgs: [remote.libraryId],
              );
            } else {
              await txn.insert('webdav_v2_binding', {
                'scope': scope,
                'library': remote.libraryId,
                'device': device,
                'active': 1,
              });
            }
          } else {
            await txn.update(
              'webdav_v2_binding',
              {'active': 1},
              where: 'scope = ?',
              whereArgs: [scope],
            );
          }
        });
      }
      return await WebDavV2Notes(
        db,
        client,
        deviceId: device,
        libraryId: remote.libraryId,
      ).run();
    } finally {
      owned?.close();
      _active.remove(database.path);
    }
  }

  static String _canonicalServerUrl(String rawUrl) {
    final trimmed = rawUrl.trim();
    final parsed = Uri.tryParse(trimmed);
    if (parsed == null || parsed.scheme.isEmpty || parsed.host.isEmpty) {
      return trimmed.replaceFirst(RegExp(r'/+$'), '');
    }
    final scheme = parsed.scheme.toLowerCase();
    final host = parsed.host.toLowerCase();
    final isDefaultPort = (scheme == 'http' && parsed.port == 80) ||
        (scheme == 'https' && parsed.port == 443);
    final path = parsed.path.replaceFirst(RegExp(r'/+$'), '');
    final normalized = Uri(
      scheme: scheme,
      host: host,
      port: parsed.hasPort && !isDefaultPort ? parsed.port : null,
      path: path,
    );
    return normalized.toString().replaceFirst(RegExp(r'/+$'), '');
  }
}
