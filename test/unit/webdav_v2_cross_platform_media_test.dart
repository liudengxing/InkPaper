import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/models/webdav_config.dart';
import 'package:inkpaper/services/sync/webdav_v2_assets.dart';
import 'package:inkpaper/services/sync/webdav_v2_http.dart';
import 'package:inkpaper/utils/local_file_uri.dart';
import 'package:path/path.dart' as p;

const _user = 'loopback-user';
const _pass = 'loopback-pass';

/// 本机回环 HTTP WebDAV Server：真实 TCP 连接、Basic Auth、MKCOL、条件 PUT、带 ETag 的 GET。
class _LoopbackDavServer {
  _LoopbackDavServer(this._server) {
    _server.listen(_handle);
  }

  final HttpServer _server;
  final Set<String> collections = <String>{'/'};
  final Map<String, ({String etag, List<int> body})> files =
      <String, ({String etag, List<int> body})>{};
  int _version = 0;

  static Future<_LoopbackDavServer> start() async => _LoopbackDavServer(
        await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
      );

  String get baseUrl => 'http://127.0.0.1:${_server.port}';

  Future<void> close() => _server.close(force: true);

  Future<void> _handle(HttpRequest request) async {
    final path = '/${request.uri.pathSegments.join('/')}';
    final response = request.response;
    final auth = request.headers.value(HttpHeaders.authorizationHeader);
    if (auth != 'Basic ${base64Encode(utf8.encode('$_user:$_pass'))}') {
      response.statusCode = HttpStatus.unauthorized;
      await response.close();
      return;
    }

    final body =
        await request.fold(<int>[], (acc, chunk) => acc..addAll(chunk));
    final current = files[path];
    final ifMatch = request.headers.value(HttpHeaders.ifMatchHeader);
    final ifNoneMatch = request.headers.value(HttpHeaders.ifNoneMatchHeader);

    switch (request.method) {
      case 'MKCOL':
        collections.add(path);
        response.statusCode = HttpStatus.created;
      case 'GET':
        if (current == null) {
          response.statusCode = HttpStatus.notFound;
        } else if (ifNoneMatch != null && ifNoneMatch == current.etag) {
          response.statusCode = HttpStatus.notModified;
        } else {
          response.headers.set(HttpHeaders.etagHeader, current.etag);
          response.add(current.body);
        }
      case 'PUT':
        final parent = path.substring(0, path.lastIndexOf('/') + 1);
        if (!collections.contains(parent)) {
          response.statusCode = HttpStatus.conflict;
        } else if ((ifNoneMatch == '*' && current != null) ||
            (ifMatch != null && ifMatch != current?.etag)) {
          response.statusCode = HttpStatus.preconditionFailed;
        } else {
          final etag = '"v${++_version}"';
          files[path] = (etag: etag, body: body);
          response.headers.set(HttpHeaders.etagHeader, etag);
          response.statusCode =
              current == null ? HttpStatus.created : HttpStatus.noContent;
        }
      case 'DELETE':
        files.remove(path);
        response.statusCode = HttpStatus.noContent;
      default:
        response.statusCode = HttpStatus.methodNotAllowed;
    }
    await response.close();
  }
}

void main() {
  late _LoopbackDavServer server;
  late Directory workspace;
  late Directory androidDataDir;
  late Directory windowsDataDir;
  late WebDavV2HttpTransport androidTransport;
  late WebDavV2HttpTransport windowsTransport;
  late WebDavV2Assets androidAssets;
  late WebDavV2Assets windowsAssets;

  setUp(() async {
    server = await _LoopbackDavServer.start();
    workspace = await Directory.systemTemp.createTemp('dav-cross-media-');
    final rawAndroidDir =
        await Directory(p.join(workspace.path, 'android-data')).create();
    final rawWindowsDir =
        await Directory(p.join(workspace.path, 'windows-data')).create();
    // 解析 8.3 短路径名（如 Z:\BUILD-~1），保证后续 p.isWithin 与落盘路径一致。
    androidDataDir = Directory(await rawAndroidDir.resolveSymbolicLinks());
    windowsDataDir = Directory(await rawWindowsDir.resolveSymbolicLinks());

    WebDavV2HttpTransport makeTransport() => WebDavV2HttpTransport(
          WebDavConfig(
            serverUrl: '${server.baseUrl}/dav',
            syncPath: '/跨平台 联调/',
            username: _user,
            password: _pass,
            enabled: true,
            syncV2Enabled: true,
          ),
          requestTimeout: const Duration(seconds: 30),
        );

    androidTransport = makeTransport();
    windowsTransport = makeTransport();
    androidAssets = WebDavV2Assets(
      androidTransport,
      dataDirectory: () async => androidDataDir,
    );
    windowsAssets = WebDavV2Assets(
      windowsTransport,
      dataDirectory: () async => windowsDataDir,
    );
  });

  tearDown(() async {
    androidTransport.close();
    windowsTransport.close();
    await server.close();
    if (await workspace.exists()) {
      await workspace.delete(recursive: true);
    }
  });

  test('纯 POSIX 与 Windows 盘符路径映射在跨平台往返中保持一致', () {
    const androidPath =
        '/data/user/0/com.didichou.inkpaper/app_flutter/images/图片 1.png';
    final androidUri = toLocalFileUri(androidPath);
    expect(androidUri, startsWith('file:///data/'));
    expect(localPathFromFileUri(androidUri), androidPath);

    const windowsPath = r'D:\InkPaper\images\图片 1.png';
    final windowsUri = toLocalFileUri(windowsPath);
    expect(windowsUri, startsWith('file:///D:/InkPaper/'));
    expect(windowsUri, isNot(contains(r'\')));
    expect(localPathFromFileUri(windowsUri), windowsPath);
  });

  test(
      '本机回环 HTTP WebDAV：Android 上传图片 → Windows 下载改写为 file:///C:/... '
      '→ 反向再同步，SHA-256 一致且 URI 全标准', () async {
    // 1. 模拟 Android 侧落盘一张 PNG（带空格与中文文件名），正文使用历史遗留的 file:// 拼接。
    final pngBytes = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
    );
    final expectedSha = sha256.convert(pngBytes).toString();
    final androidFile = File(
      p.join(androidDataDir.path, 'images', '手机 截图.png'),
    )..createSync(recursive: true);
    await androidFile.writeAsBytes(pngBytes, flush: true);
    final legacyAndroidRef = 'file://${androidFile.path}';

    final androidNote = '安卓端图片\n![图片]($legacyAndroidRef)';
    final remoteContent = await androidAssets.encode(androidNote);
    expect(remoteContent, contains('inkpaper-asset://$expectedSha.png'));

    // 2. Windows 侧从同一回环 WebDAV 拉取并改写为本机 file:// URI。
    final windowsNote = await windowsAssets.decode(remoteContent);
    final match =
        RegExp(r'!\[图片\]\((file:\/\/[^)]+)\)').firstMatch(windowsNote);
    expect(match, isNotNull, reason: windowsNote);
    final winUriText = match!.group(1)!;

    // 必须是 file:/// 三段式，host 为空，绝不出现 file://C:\ 或反斜杠。
    expect(winUriText, startsWith('file:///'));
    expect(
      RegExp('^file://[a-zA-Z]:', caseSensitive: false).hasMatch(winUriText),
      isFalse,
    );
    expect(winUriText, isNot(contains(r'\')));
    final parsedWinUri = Uri.parse(winUriText);
    expect(parsedWinUri.host, isEmpty);

    final winLocalPath = localPathFromFileUri(winUriText);
    expect(winLocalPath, isNot(startsWith('/C:')));
    expect(p.isWithin(windowsDataDir.path, winLocalPath), isTrue);
    final downloaded = File(winLocalPath);
    expect(await downloaded.exists(), isTrue);
    expect(
      sha256.convert(await downloaded.readAsBytes()).toString(),
      expectedSha,
    );

    // 3. Windows 再用标准引用二次上传并反向落回另一端。
    final secondBytes = <int>[...pngBytes, 1, 2, 3, 4];
    // 放到 Windows 目录验证 Windows 写入端标准 URI 上传。
    final windowsSource = File(
      p.join(windowsDataDir.path, 'images', '回程 图片.png'),
    )..createSync(recursive: true);
    await windowsSource.writeAsBytes(secondBytes, flush: true);
    final secondSha = sha256.convert(secondBytes).toString();

    final windowsOut = 'Windows 回程 ![图](${toLocalFileUri(windowsSource.path)})';
    final encodedByWindows = await windowsAssets.encode(windowsOut);
    expect(encodedByWindows, contains('inkpaper-asset://$secondSha.png'));
    // 正文里除 inkpaper-asset:// 外不再有非标准 file://C:\。
    expect(encodedByWindows, isNot(contains('file://C:')));

    final backToAndroid = await androidAssets.decode(encodedByWindows);
    final backMatch =
        RegExp(r'!\[图\]\((file:\/\/[^)]+)\)').firstMatch(backToAndroid);
    expect(backMatch, isNotNull, reason: backToAndroid);
    final backLocalPath = localPathFromFileUri(backMatch!.group(1)!);
    expect(backLocalPath, isNot(startsWith('/C:')));
    expect(p.isWithin(androidDataDir.path, backLocalPath), isTrue);
    expect(
      sha256.convert(File(backLocalPath).readAsBytesSync()).toString(),
      secondSha,
    );

    // 4. 验证 legacy `file://C:\...` 输入给 encode 也能被正确找到本地文件。
    final legacyEncoded =
        await windowsAssets.encode('旧格式 ![旧](file://${windowsSource.path})');
    expect(legacyEncoded, '旧格式 ![旧](inkpaper-asset://$secondSha.png)');
  });
}
