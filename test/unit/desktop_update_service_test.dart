// ============================================================================
// WP-15 · DesktopUpdateService 单元测试
// 覆盖：语义化版本比较边界 / 有更新 / 无更新 / 查询失败 / 下载校验成功 /
// 校验失败删除半成品 / 下载异常 / 取消 / 非 Windows 短路 / 拉起安装器 /
// 状态监听 / Release JSON 解析。
// 全程注入 fake HTTP / 文件 / 进程适配器，不触真实网络、文件系统与进程。
// ============================================================================

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/platform/desktop_update_service.dart';

/// fake HTTP 适配器：按队列吐出 Release JSON，记录下载调用，可模拟失败。
class FakeHttp implements DesktopUpdateHttpClient {
  final List<Map<String, dynamic>> releaseQueue = <Map<String, dynamic>>[];
  final List<String> fetchCalls = <String>[];
  final List<Uri> fetchTextCalls = <Uri>[];
  final List<DownloadedInstaller> downloads = <DownloadedInstaller>[];
  final List<Uri> downloadUrls = <Uri>[];
  final List<String> downloadFileNames = <String>[];
  final List<int?> downloadExpectedBytes = <int?>[];
  final Map<Uri, String> textResponses = <Uri, String>{};
  int closeCount = 0;
  bool failFetch = false;
  bool failFetchText = false;
  bool failDownload = false;
  Future<void> Function()? onDownloadStart;
  String fakeInstallerPath = r'C:\fake\InkPaper-Setup-1.1.159.exe';
  int fakeInstallerBytes = 20480000;

  @override
  Future<Map<String, dynamic>> fetchLatestRelease(String apiUrl) async {
    fetchCalls.add(apiUrl);
    if (failFetch) {
      throw StateError('network down');
    }
    if (releaseQueue.isEmpty) {
      throw StateError('no queued release');
    }
    return releaseQueue.removeAt(0);
  }

  @override
  Future<String> fetchText(Uri url) async {
    fetchTextCalls.add(url);
    if (failFetchText) {
      throw StateError('text fetch failed');
    }
    final text = textResponses[url];
    if (text == null) {
      throw StateError('no text response for $url');
    }
    return text;
  }

  @override
  Future<DownloadedInstaller> downloadInstaller({
    required Uri url,
    required Directory directory,
    required String fileName,
    int? expectedBytes,
    void Function(int received, int? total)? onProgress,
  }) async {
    downloadUrls.add(url);
    downloadFileNames.add(fileName);
    downloadExpectedBytes.add(expectedBytes);
    if (onDownloadStart != null) {
      await onDownloadStart!();
    }
    if (failDownload) {
      throw StateError('connection reset');
    }
    onProgress?.call(fakeInstallerBytes, fakeInstallerBytes);
    final installer =
        DownloadedInstaller(path: fakeInstallerPath, bytes: fakeInstallerBytes);
    downloads.add(installer);
    return installer;
  }

  @override
  void close() {
    closeCount++;
  }
}

/// fake 文件适配器：内存返回哈希，记录删除动作。
class FakeFiles implements DesktopUpdateFileAdapter {
  String hashToReturn = 'a'.padLeft(64, 'a');
  bool failHash = false;
  final List<String> deleted = <String>[];

  @override
  Future<Directory> resolveDownloadDir() async => Directory('fake-downloads');

  @override
  Future<String> sha256HexOf(String path) async {
    if (failHash) {
      throw StateError('hash io failure');
    }
    return hashToReturn;
  }

  @override
  Future<void> deleteQuietly(String path) async {
    deleted.add(path);
  }
}

/// fake 进程启动回调：记录拉起参数，可模拟启动失败。
class FakeProcess {
  final List<String> launchedPaths = <String>[];
  bool failLaunch = false;

  Future<bool> call(String executablePath, List<String> arguments) async {
    launchedPaths.add(executablePath);
    return !failLaunch;
  }
}

DesktopUpdateService _buildService({
  FakeHttp? http,
  FakeFiles? files,
  FakeProcess? process,
  bool isWindows = true,
  String currentVersion = '1.1.158',
  List<String>? apiUrls,
}) {
  return DesktopUpdateService(
    httpClient: http ?? FakeHttp(),
    fileAdapter: files ?? FakeFiles(),
    processAdapter: (process ?? FakeProcess()).call,
    isWindows: isWindows,
    currentVersion: currentVersion,
    apiUrls: apiUrls ??
        const <String>['https://gitee.com/latest', 'https://github.com/latest'],
  );
}

Map<String, dynamic> _releaseJson({
  String tag = 'v1.1.159',
  String asset = 'InkPaper-Setup-1.1.159.exe',
  String url =
      'https://github.com/liudengxing/InkPaper/releases/download/v1.1.159/InkPaper-Setup-1.1.159.exe',
  String? checksum,
  String? digest,
  int size = 20480000,
  String body = '修复若干问题',
  List<Map<String, dynamic>>? extraAssets,
}) {
  return <String, dynamic>{
    'tag_name': tag,
    'name': '1.1.159',
    'body': body,
    'published_at': '2026-12-24T10:00:00Z',
    'assets': <Map<String, dynamic>>[
      <String, dynamic>{
        'name': asset,
        'browser_download_url': url,
        'size': size,
        if (checksum != null) 'sha256': checksum,
        if (digest != null) 'digest': digest,
      },
      ...?extraAssets,
    ],
  };
}

void main() {
  group('compareSemVer 版本比较边界', () {
    test('1.10.0 > 1.9.9（数字段按数值不按字典序）', () {
      expect(compareSemVer('1.10.0', '1.9.9'), greaterThan(0));
    });

    test('1.2 == 1.2.0（缺失段按 0 补齐）', () {
      expect(compareSemVer('1.2', '1.2.0'), 0);
    });

    test('v 前缀与 +build 后缀不影响比较', () {
      expect(compareSemVer('v1.1.159', '1.1.159+10262'), 0);
      expect(compareSemVer('1.0.0+1', '1.0.0+2'), 0);
    });

    test('预发布版本低于正式版', () {
      expect(compareSemVer('1.2.3-beta', '1.2.3'), lessThan(0));
      expect(compareSemVer('1.2.3', '1.2.3-beta'), greaterThan(0));
    });

    test('预发布标识符逐段比较', () {
      expect(compareSemVer('1.2.3-beta.2', '1.2.3-beta.1'), greaterThan(0));
      expect(compareSemVer('1.0.0-alpha', '1.0.0-alpha.1'), lessThan(0));
      expect(compareSemVer('1.2.0-rc-2', '1.2.0-rc-1'), greaterThan(0));
      expect(compareSemVer('1.2.0-rc-1', '1.2.0'), lessThan(0));
    });

    test('常规顺序：1.2.3 > 1.2.2，1.2.3 < 1.2.4，2.0.0 > 1.9.9', () {
      expect(compareSemVer('1.2.3', '1.2.2'), greaterThan(0));
      expect(compareSemVer('1.2.3', '1.2.4'), lessThan(0));
      expect(compareSemVer('2.0.0', '1.9.9'), greaterThan(0));
    });
  });

  group('checkForUpdate 检查更新', () {
    test('发现新版本：状态 updateAvailable，info 携带远端资产', () async {
      final http = FakeHttp()..releaseQueue.add(_releaseJson());
      final service = _buildService(http: http);

      final result = await service.checkForUpdate();

      expect(result.ok, isTrue);
      expect(result.info?.latestVersion, '1.1.159');
      expect(result.info?.hasUpdate, isTrue);
      expect(result.info?.assetName, 'InkPaper-Setup-1.1.159.exe');
      expect(result.info?.downloadUrl?.host, 'github.com');
      expect(service.status, DesktopUpdateStatus.updateAvailable);
      expect(service.lastError, isNull);
    });

    test('已是最新：状态 upToDate', () async {
      final http = FakeHttp()..releaseQueue.add(_releaseJson(tag: 'v1.1.158'));
      final service = _buildService(http: http);

      final result = await service.checkForUpdate();

      expect(result.ok, isTrue);
      expect(result.info?.hasUpdate, isFalse);
      expect(service.status, DesktopUpdateStatus.upToDate);
    });

    test('全部数据源失败：error 状态，lastError 记录，不向外抛', () async {
      final http = FakeHttp()..failFetch = true;
      final service = _buildService(http: http);

      DesktopUpdateCheckResult? result;
      Object? thrown;
      try {
        result = await service.checkForUpdate();
      } on Object catch (e) {
        thrown = e;
      }

      expect(thrown, isNull);
      expect(result?.ok, isFalse);
      expect(result?.error, isNotNull);
      expect(service.status, DesktopUpdateStatus.error);
      expect(service.lastError, isNotNull);
      expect(http.fetchCalls.length, 2);
    });

    test('Gitee 仅含 APK 缺 .exe 时自动回退到 GitHub', () async {
      final giteeApkOnly = _releaseJson(
        asset: 'InkPaper-v1.1.159-android.apk',
        url:
            'https://gitee.com/liudengxing233/ink-paper/releases/download/v1.1.159/InkPaper-v1.1.159-android.apk',
      );
      final githubWithExe = _releaseJson();
      final http = FakeHttp()
        ..releaseQueue.addAll(<Map<String, dynamic>>[
          giteeApkOnly,
          githubWithExe,
        ]);
      final service = _buildService(http: http);

      final result = await service.checkForUpdate();

      expect(http.fetchCalls.length, 2);
      expect(result.ok, isTrue);
      expect(result.info?.sourceId, 'github');
      expect(result.info?.assetName, 'InkPaper-Setup-1.1.159.exe');
      expect(result.info?.downloadUrl, isNotNull);
      expect(service.status, DesktopUpdateStatus.updateAvailable);
    });

    test('全部数据源均缺 .exe 时返回失败而非 ok: true', () async {
      final apkOnly = _releaseJson(
        asset: 'InkPaper-v1.1.159-android.apk',
        url:
            'https://github.com/liudengxing/InkPaper/releases/download/v1.1.159/InkPaper-v1.1.159-android.apk',
      );
      final http = FakeHttp()
        ..releaseQueue.addAll(<Map<String, dynamic>>[apkOnly, apkOnly]);
      final service = _buildService(http: http);

      final result = await service.checkForUpdate();

      expect(http.fetchCalls.length, 2);
      expect(result.ok, isFalse);
      expect(service.status, DesktopUpdateStatus.error);
      expect(service.lastError, contains('.exe'));
    });

    test('非 Windows：直接 unsupported，不发请求', () async {
      final http = FakeHttp();
      final service = _buildService(http: http, isWindows: false);

      final result = await service.checkForUpdate();

      expect(result.ok, isFalse);
      expect(service.status, DesktopUpdateStatus.unsupported);
      expect(http.fetchCalls, isEmpty);
    });

    test('状态监听在检查流转时被回调', () async {
      final http = FakeHttp()..releaseQueue.add(_releaseJson());
      final service = _buildService(http: http);
      final states = <DesktopUpdateStatus>[];
      service.addListener(() => states.add(service.status));

      await service.checkForUpdate();

      expect(states, contains(DesktopUpdateStatus.checking));
      expect(states, contains(DesktopUpdateStatus.updateAvailable));
    });
  });

  group('downloadAndVerify 下载与校验', () {
    test('校验和匹配：readyToInstall，verified 为 true，路径回传', () async {
      final http = FakeHttp();
      final files = FakeFiles()..hashToReturn = 'c'.padLeft(64, 'c');
      final service = _buildService(http: http, files: files);
      final info = parseDesktopRelease(
        _releaseJson(checksum: 'C'.padLeft(64, 'C')),
        currentVersion: '1.1.158',
      );

      final result = await service.downloadAndVerify(info);

      expect(result.ok, isTrue);
      expect(result.verified, isTrue);
      expect(result.installerPath, http.fakeInstallerPath);
      expect(service.status, DesktopUpdateStatus.readyToInstall);
      expect(files.deleted, isEmpty);
    });

    test('无校验和：跳过哈希校验，verified 为 false 仍可继续', () async {
      final http = FakeHttp();
      final files = FakeFiles();
      final service = _buildService(http: http, files: files);
      final info = parseDesktopRelease(
        _releaseJson(),
        currentVersion: '1.1.158',
      );

      final result = await service.downloadAndVerify(info);

      expect(result.ok, isTrue);
      expect(result.verified, isFalse);
      expect(service.status, DesktopUpdateStatus.readyToInstall);
    });

    test('校验和不匹配：error，半成品被删除，不进入 readyToInstall', () async {
      final http = FakeHttp();
      final files = FakeFiles()..hashToReturn = 'mismatch';
      final service = _buildService(http: http, files: files);
      final info = parseDesktopRelease(
        _releaseJson(checksum: 'b'.padLeft(64, 'b')),
        currentVersion: '1.1.158',
      );

      final result = await service.downloadAndVerify(info);

      expect(result.ok, isFalse);
      expect(result.error, contains('校验和不匹配'));
      expect(service.status, DesktopUpdateStatus.error);
      expect(files.deleted, contains(http.fakeInstallerPath));
    });

    test('下载抛异常：error 记录 lastError，不外抛', () async {
      final http = FakeHttp()..failDownload = true;
      final files = FakeFiles();
      final service = _buildService(http: http, files: files);
      final info = parseDesktopRelease(
        _releaseJson(),
        currentVersion: '1.1.158',
      );

      DesktopUpdateDownloadResult? result;
      Object? thrown;
      try {
        result = await service.downloadAndVerify(info);
      } on Object catch (e) {
        thrown = e;
      }

      expect(thrown, isNull);
      expect(result?.ok, isFalse);
      expect(result?.error, isNotNull);
      expect(service.status, DesktopUpdateStatus.error);
      expect(service.lastError, isNotNull);
    });

    test('下载中取消：状态 cancelled，并删除已下载文件', () async {
      final completer = Completer<void>();
      final http = FakeHttp()
        ..onDownloadStart = () async {
          await completer.future;
        };
      final files = FakeFiles();
      final service = _buildService(http: http, files: files);
      final info = parseDesktopRelease(
        _releaseJson(),
        currentVersion: '1.1.158',
      );

      final future = service.downloadAndVerify(info);
      await Future<void>.delayed(Duration.zero);
      service.cancel();
      completer.complete();

      final result = await future;

      expect(result.cancelled, isTrue);
      expect(result.ok, isFalse);
      expect(http.closeCount, 1);
      expect(service.status, DesktopUpdateStatus.cancelled);
      expect(files.deleted, contains(http.fakeInstallerPath));
    });

    test('cancel() 后仍可继续检查更新并重新下载', () async {
      final expectedHash = 'd'.padLeft(64, 'd');
      final http = FakeHttp()
        ..releaseQueue.add(_releaseJson(checksum: expectedHash));
      final files = FakeFiles()..hashToReturn = expectedHash;
      final service = _buildService(http: http, files: files);

      service.cancel();
      final check = await service.checkForUpdate();
      expect(check.ok, isTrue);

      final download = await service.downloadAndVerify(check.info!);
      expect(download.ok, isTrue);
      expect(download.verified, isTrue);
      expect(service.status, DesktopUpdateStatus.readyToInstall);
    });

    test('SHA256SUMS.txt 回退校验：匹配时 verified 为 true', () async {
      final expectedHash = 'e'.padLeft(64, 'e');
      final checksumUrl = Uri.parse(
        'https://github.com/liudengxing/InkPaper/releases/download/v1.1.159/SHA256SUMS.txt',
      );
      final http = FakeHttp()
        ..textResponses[checksumUrl] =
            '$expectedHash  inkpaper-setup-1.1.159.exe\n'
                '${'f'.padLeft(64, 'f')}  InkPaper-Portable-1.1.159.zip\n';
      final files = FakeFiles()..hashToReturn = expectedHash;
      final service = _buildService(http: http, files: files);
      final info = parseDesktopRelease(
        _releaseJson(
          extraAssets: <Map<String, dynamic>>[
            <String, dynamic>{
              'name': 'SHA256SUMS.txt',
              'browser_download_url': checksumUrl.toString(),
              'size': 200,
            },
          ],
        ),
        currentVersion: '1.1.158',
      );

      expect(info.checksumSha256, isNull);
      expect(info.checksumFileUrl, checksumUrl);

      final result = await service.downloadAndVerify(info);

      expect(result.ok, isTrue);
      expect(result.verified, isTrue);
      expect(http.fetchTextCalls, <Uri>[checksumUrl]);
      expect(files.deleted, isEmpty);
    });

    test('拒绝非 HTTPS 或不在白名单的下载域名', () async {
      final http = FakeHttp();
      final files = FakeFiles();
      final service = _buildService(http: http, files: files);

      final httpInfo = parseDesktopRelease(
        _releaseJson(
          url:
              'http://github.com/liudengxing/InkPaper/releases/download/v1.1.159/InkPaper-Setup-1.1.159.exe',
        ),
        currentVersion: '1.1.158',
      );
      final httpResult = await service.downloadAndVerify(httpInfo);
      expect(httpResult.ok, isFalse);
      expect(httpResult.error, contains('HTTPS'));

      final badHostInfo = parseDesktopRelease(
        _releaseJson(
          url: 'https://github.com.evil.example/InkPaper-Setup-1.1.159.exe',
        ),
        currentVersion: '1.1.158',
      );
      final badHostResult = await service.downloadAndVerify(badHostInfo);
      expect(badHostResult.ok, isFalse);
      expect(badHostResult.error, contains('域名'));
      expect(http.downloadUrls, isEmpty);

      expect(
        () => validateDesktopUpdateUrl(
          Uri.parse(
            'https://objects.githubusercontent.com/github-production-release-asset/InkPaper-Setup-1.1.159.exe',
          ),
        ),
        returnsNormally,
      );
      expect(
        () => validateDesktopUpdateUrl(
          Uri.parse(
            'https://release-assets.githubusercontent.com/asset/InkPaper-Setup-1.1.159.exe',
          ),
        ),
        returnsNormally,
      );
      expect(
        () => validateDesktopUpdateUrl(
          Uri.parse('https://dl.gitee.com/InkPaper-Setup-1.1.159.exe'),
        ),
        returnsNormally,
      );
    });

    test('assetName 路径穿越会被清理为安全 basename，非法文件名被拒绝', () async {
      final http = FakeHttp();
      final files = FakeFiles();
      final service = _buildService(http: http, files: files);

      final traversalInfo = parseDesktopRelease(
        _releaseJson(asset: r'..\..\evil\InkPaper-Setup-1.1.159.exe'),
        currentVersion: '1.1.158',
      );
      final okResult = await service.downloadAndVerify(traversalInfo);
      expect(okResult.ok, isTrue);
      expect(http.downloadFileNames, <String>['InkPaper-Setup-1.1.159.exe']);

      final invalidInfo = parseDesktopRelease(
        _releaseJson(asset: '../../bad name.exe'),
        currentVersion: '1.1.158',
      );
      final invalidResult = await service.downloadAndVerify(invalidInfo);
      expect(invalidResult.ok, isFalse);
      expect(invalidResult.error, contains('文件名'));
      expect(http.downloadFileNames.length, 1);
    });

    test('非 Windows：下载直接 unsupported，不触适配器', () async {
      final http = FakeHttp();
      final service = _buildService(http: http, isWindows: false);
      final info = parseDesktopRelease(
        _releaseJson(),
        currentVersion: '1.1.158',
      );

      final result = await service.downloadAndVerify(info);

      expect(result.ok, isFalse);
      expect(service.status, DesktopUpdateStatus.unsupported);
      expect(http.downloadUrls, isEmpty);
    });
  });

  group('launchInstaller 拉起安装器', () {
    test('成功拉起：记录路径，状态 installing', () async {
      final process = FakeProcess();
      final service = _buildService(process: process);

      final ok = await service.launchInstaller(r'C:\fake\setup.exe');

      expect(ok, isTrue);
      expect(process.launchedPaths, [r'C:\fake\setup.exe']);
      expect(service.status, DesktopUpdateStatus.installing);
    });

    test('适配器返回 false：error 状态，不抛异常', () async {
      final process = FakeProcess()..failLaunch = true;
      final service = _buildService(process: process);

      final ok = await service.launchInstaller(r'C:\fake\setup.exe');

      expect(ok, isFalse);
      expect(service.status, DesktopUpdateStatus.error);
      expect(service.lastError, isNotNull);
    });

    test('非 Windows：拉起失败，不触进程适配器', () async {
      final process = FakeProcess();
      final service = _buildService(process: process, isWindows: false);

      final ok = await service.launchInstaller(r'C:\fake\setup.exe');

      expect(ok, isFalse);
      expect(process.launchedPaths, isEmpty);
    });
  });

  group('parseDesktopRelease JSON 解析', () {
    test('选中 .exe 资产并回填大小 / 校验和 / 发布时间', () {
      final info = parseDesktopRelease(
        _releaseJson(checksum: 'abc123', size: 12345),
        currentVersion: '1.1.158',
        sourceId: 'github',
      );

      expect(info.latestVersion, '1.1.159');
      expect(info.assetName, 'InkPaper-Setup-1.1.159.exe');
      expect(info.sizeBytes, 12345);
      expect(info.checksumSha256, 'abc123');
      expect(info.publishedAt, DateTime.utc(2026, 12, 24, 10));
      expect(info.sourceId, 'github');
      expect(info.releaseNotes, '修复若干问题');
    });

    test('优先选择 InkPaper-Setup-*.exe 并解析 GitHub digest 前缀', () {
      final digestHex = '1'.padLeft(64, '1');
      final info = parseDesktopRelease(
        _releaseJson(
          asset: 'helper-tool.exe',
          url:
              'https://github.com/liudengxing/InkPaper/releases/download/v1.1.159/helper-tool.exe',
          extraAssets: <Map<String, dynamic>>[
            <String, dynamic>{
              'name': 'InkPaper-Setup-1.1.159.exe',
              'browser_download_url':
                  'https://github.com/liudengxing/InkPaper/releases/download/v1.1.159/InkPaper-Setup-1.1.159.exe',
              'size': 33333,
              'digest': 'sha256:${digestHex.toUpperCase()}',
            },
            <String, dynamic>{
              'name': 'SHA256SUMS.txt',
              'browser_download_url':
                  'https://github.com/liudengxing/InkPaper/releases/download/v1.1.159/SHA256SUMS.txt',
              'size': 128,
            },
          ],
        ),
        currentVersion: '1.1.158',
        sourceId: 'github',
      );

      expect(info.assetName, 'InkPaper-Setup-1.1.159.exe');
      expect(info.sizeBytes, 33333);
      expect(info.checksumSha256, digestHex);
      expect(
        info.checksumFileUrl?.toString(),
        'https://github.com/liudengxing/InkPaper/releases/download/v1.1.159/SHA256SUMS.txt',
      );
    });

    test('缺少 tag_name 时抛出可读异常', () {
      expect(
        () => parseDesktopRelease(<String, dynamic>{}, currentVersion: '1.0.0'),
        throwsA(isA<DesktopUpdateException>()),
      );
    });
  });

  test('dispose 后不再响应操作并复位状态', () async {
    final service = _buildService();
    await service.dispose();

    expect(service.status, DesktopUpdateStatus.idle);
    final check = await service.checkForUpdate();
    expect(check.ok, isFalse);
    final launch = await service.launchInstaller('x.exe');
    expect(launch, isFalse);
  });
}
