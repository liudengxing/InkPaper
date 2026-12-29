// ============================================================================
// WP-15 · Windows 应用内更新服务（DesktopUpdateService）
//
// 对外接口：
//   - 枚举：[DesktopUpdateStatus]
//   - 模型：[DesktopUpdateInfo] / [DesktopUpdateCheckResult] /
//     [DesktopUpdateDownloadResult] / [DownloadedInstaller]
//   - 适配器：[DesktopUpdateHttpClient] / [DesktopUpdateFileAdapter] /
//     [DesktopUpdateProcessLauncher]（真实实现 [HttpDesktopUpdateAdapter] /
//     [LocalDesktopUpdateFileAdapter] / [LocalDesktopUpdateProcessAdapter]）
//   - 纯函数：[compareSemVer]、[parseDesktopRelease]
//   - 服务：[DesktopUpdateService]（单例 `instance`，适配器 / 平台标记 / 当前
//     版本号 / 数据源均可注入，便于纯单测）
//
// 职责边界：
//   - 只负责「查版本 → 下载安装包 → 校验 SHA256 → 拉起安装器」；更新弹窗、
//     进度 UI 由主控在 about_screen / 更新弹窗层接线，本服务只暴露状态与结果。
//   - HTTP / 文件 / 进程三类副作用全部收口在适配器内；服务层不直接触网、
//     不直接读写文件、不直接起进程。测试侧注入 fake，不碰真实平台通道。
//   - 非 Windows 环境短路：查询 / 下载 / 拉起均返回明确的不支持结果，不抛异常。
//   - 所有适配器异常收敛为 [lastError] 与失败结果，不向外抛出。
//
// 校验策略：
//   - Release 资产带 `sha256`（或同名 `.sha256` 资产回填）时，下载完成后必须
//     逐字节比对；不匹配即删除半成品并标记失败。
//   - 远端没有提供校验和时跳过哈希校验（`DesktopUpdateDownloadResult.verified`
//     为 false），不阻塞更新流程；该策略由发布端保证资产完整。
// ============================================================================

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:inkpaper/config/app_config.dart';
import 'package:inkpaper/platform/platform_capabilities.dart';
import 'package:inkpaper/services/app_info_service.dart';
import 'package:inkpaper/utils/logger.dart';
import 'package:path/path.dart' as p;

/// 允许的桌面端安装包下载域名（含子域名）。
const List<String> kAllowedDesktopUpdateHosts = <String>[
  'github.com',
  'objects.githubusercontent.com',
  'release-assets.githubusercontent.com',
  'gitee.com',
];

final RegExp _safeInstallerFileNamePattern = RegExp(
  r'^[A-Za-z0-9._-]+\.exe$',
  caseSensitive: false,
);

final RegExp _preferredInstallerAssetPattern = RegExp(
  r'^InkPaper-Setup-.*\.exe$',
  caseSensitive: false,
);

final RegExp _sha256LinePattern = RegExp(r'^([0-9a-fA-F]{64})\s+\*?(.+?)\s*$');

/// 校验更新下载 / 校验和 URL 是否使用 HTTPS 且属于允许域名白名单。
void validateDesktopUpdateUrl(Uri url) {
  if (url.scheme.toLowerCase() != 'https') {
    throw const DesktopUpdateException('更新地址协议不安全（仅支持 HTTPS）');
  }
  var host = url.host.trim().toLowerCase();
  while (host.endsWith('.')) {
    host = host.substring(0, host.length - 1);
  }
  if (host.isEmpty) {
    throw const DesktopUpdateException('更新地址缺少域名');
  }
  final allowed = kAllowedDesktopUpdateHosts.any(
    (domain) => host == domain || host.endsWith('.$domain'),
  );
  if (!allowed) {
    throw DesktopUpdateException('更新地址域名不在允许列表中：$host');
  }
}

/// 清理并校验安装包文件名，防止路径穿越与非法扩展名。
String sanitizeInstallerFileName(String rawName) {
  final normalized = rawName.replaceAll(r'\', '/').trim();
  final base = p.posix.basename(normalized);
  if (base.isEmpty ||
      base.startsWith('.') ||
      base.contains('..') && base == '..' ||
      !_safeInstallerFileNamePattern.hasMatch(base)) {
    throw DesktopUpdateException('安装包文件名不合法：$rawName');
  }
  return base;
}

/// 解析 `SHA256SUMS.txt` 内容，按 basename（忽略大小写）匹配 [assetFileName]。
String? parseSha256SumsForAsset(String content, String assetFileName) {
  final target = p.posix.basename(assetFileName.replaceAll(r'\', '/').trim());
  if (target.isEmpty) {
    return null;
  }
  final targetLower = target.toLowerCase();
  for (final rawLine in content.split(RegExp(r'\r?\n'))) {
    final line = rawLine.trim();
    if (line.isEmpty) {
      continue;
    }
    final match = _sha256LinePattern.firstMatch(line);
    if (match == null) {
      continue;
    }
    final entryHash = match.group(1)!.toLowerCase();
    final entryName =
        p.posix.basename(match.group(2)!.replaceAll(r'\', '/').trim());
    if (entryName.toLowerCase() == targetLower) {
      return entryHash;
    }
  }
  return null;
}

String? _normalizeSha256Checksum(Object? raw) {
  if (raw is! String) {
    return null;
  }
  var value = raw.trim();
  if (value.isEmpty) {
    return null;
  }
  if (value.toLowerCase().startsWith('sha256:')) {
    value = value.substring('sha256:'.length).trim();
  }
  if (value.isEmpty) {
    return null;
  }
  return value.toLowerCase();
}

/// 更新生命周期 / 可用状态。
enum DesktopUpdateStatus {
  /// 空闲，尚未发起过检查。
  idle,

  /// 正在查询远端 Release。
  checking,

  /// 已是最新版本。
  upToDate,

  /// 发现新版本。
  updateAvailable,

  /// 正在下载安装包。
  downloading,

  /// 正在校验安装包哈希。
  verifying,

  /// 安装包已下载并校验通过，等待拉起安装器。
  readyToInstall,

  /// 安装器已拉起。
  installing,

  /// 进入失败状态（网络 / 校验 / 进程异常）。
  error,

  /// 用户主动取消。
  cancelled,

  /// 当前平台不支持应用内更新。
  unsupported,
}

/// 远端 Release 解析出的一条更新信息。
class DesktopUpdateInfo {
  const DesktopUpdateInfo({
    required this.currentVersion,
    required this.latestVersion,
    this.releaseName = '',
    this.releaseNotes = '',
    this.downloadUrl,
    this.assetName,
    this.publishedAt,
    this.sizeBytes,
    this.checksumSha256,
    this.checksumFileUrl,
    this.sourceId = '',
  });

  /// 本机版本（来自打包元数据，形如 `1.1.159`）。
  final String currentVersion;

  /// 远端最新版本（已去掉 `v` 前缀，形如 `1.1.159`）。
  final String latestVersion;

  /// Release 标题。
  final String releaseName;

  /// Release 说明（markdown，来自 Release body）。
  final String releaseNotes;

  /// 安装包直链（找不到时为 null）。
  final Uri? downloadUrl;

  /// 命中的远端资产文件名。
  final String? assetName;

  /// 发布时间。
  final DateTime? publishedAt;

  /// 安装包字节数（远端不返回时为 null）。
  final int? sizeBytes;

  /// 期望的 SHA256（小写 hex；未提供时为 null）。
  final String? checksumSha256;

  /// 同级 `SHA256SUMS.txt` 资产直链（找不到时为 null）。
  final Uri? checksumFileUrl;

  /// 命中哪个数据源（`gitee` / `github`）。
  final String sourceId;

  /// 远端版本是否比本机新。
  bool get hasUpdate => compareSemVer(latestVersion, currentVersion) > 0;
}

/// 一次更新检查的结果。
class DesktopUpdateCheckResult {
  const DesktopUpdateCheckResult({
    required this.ok,
    this.info,
    this.error,
    this.cancelled = false,
  });

  /// 检查是否成功（false 表示失败 / 取消 / 不支持）。
  final bool ok;

  /// 解析出的更新信息（失败时为 null）。
  final DesktopUpdateInfo? info;

  /// 可直接展示给用户的失败原因。
  final String? error;

  /// 是否由用户主动取消。
  final bool cancelled;
}

/// 一次安装包下载 + 校验的结果。
class DesktopUpdateDownloadResult {
  const DesktopUpdateDownloadResult({
    required this.ok,
    this.installerPath,
    this.error,
    this.cancelled = false,
    this.verified = false,
  });

  /// 下载并校验是否成功。
  final bool ok;

  /// 本地安装包路径（成功时非空）。
  final String? installerPath;

  /// 可直接展示给用户的失败原因。
  final String? error;

  /// 是否由用户主动取消。
  final bool cancelled;

  /// 是否完成过 SHA256 校验且通过（无校验和时为 false）。
  final bool verified;
}

/// HTTP 适配器抽象：版本查询与安装包下载。
abstract class DesktopUpdateHttpClient {
  /// 拉取 latest Release JSON，返回解码后的 Map。
  Future<Map<String, dynamic>> fetchLatestRelease(String apiUrl);

  /// 拉取文本资产（如 `SHA256SUMS.txt`）。
  Future<String> fetchText(Uri url);

  /// 把安装包下载到 [directory] 下的 [fileName]，返回本地路径与字节数。
  Future<DownloadedInstaller> downloadInstaller({
    required Uri url,
    required Directory directory,
    required String fileName,
    int? expectedBytes,
    void Function(int received, int? total)? onProgress,
  });

  /// 关闭底层连接（取消进行中的请求时调用）。
  void close();
}

/// 下载完成的安装包。
class DownloadedInstaller {
  const DownloadedInstaller({required this.path, required this.bytes});

  final String path;
  final int bytes;
}

/// 文件适配器抽象：下载目录、哈希计算、半成品清理。
abstract class DesktopUpdateFileAdapter {
  /// 解析安装包下载目录（不存在时创建）。
  Future<Directory> resolveDownloadDir();

  /// 计算文件 SHA256，返回小写 hex。
  Future<String> sha256HexOf(String path);

  /// 静默删除文件，不存在或失败都不抛。
  Future<void> deleteQuietly(String path);
}

/// 进程启动回调：以独立进程拉起安装器，返回是否成功发起。
///
/// 用函数类型而非单方法抽象类，避免实现类在测试侧还要包一层；真实实现见
/// [LocalDesktopUpdateProcessAdapter.launch]。
typedef DesktopUpdateProcessLauncher = Future<bool> Function(
  String executablePath,
  List<String> arguments,
);

/// 更新服务内部异常，[message] 可直接展示给用户。
class DesktopUpdateException implements Exception {
  const DesktopUpdateException(this.message, {this.cause});

  final String message;
  final Object? cause;

  @override
  String toString() => 'DesktopUpdateException: $message (${cause ?? '-'})';
}

/// 语义化版本比较：返回 `> 0` 表示 [a] 更新，`0` 相同，`< 0` 表示 [b] 更新。
///
/// 处理边界：
/// - 忽略 `v` / `V` 前缀；
/// - 忽略 `+build` 构建号；
/// - 段数不齐时缺失段按 0 补齐（`1.2` == `1.2.0`）；
/// - 预发布后缀 `-beta` / `-beta.2` 低于正式版；两段都有预发布时按标识符
///   逐个比较（数字标识符按数值，文本标识符按字典序）。
int compareSemVer(String a, String b) {
  final pa = _parseSemVer(a);
  final pb = _parseSemVer(b);
  final len = pa.segments.length > pb.segments.length
      ? pa.segments.length
      : pb.segments.length;
  for (var i = 0; i < len; i++) {
    final l = i < pa.segments.length ? pa.segments[i] : 0;
    final r = i < pb.segments.length ? pb.segments[i] : 0;
    if (l != r) {
      return l > r ? 1 : -1;
    }
  }
  final aPre = pa.prerelease;
  final bPre = pb.prerelease;
  if (aPre.isEmpty && bPre.isEmpty) {
    return 0;
  }
  if (aPre.isEmpty) {
    return 1;
  }
  if (bPre.isEmpty) {
    return -1;
  }
  final preLen = aPre.length > bPre.length ? aPre.length : bPre.length;
  for (var i = 0; i < preLen; i++) {
    if (i >= aPre.length) {
      return -1;
    }
    if (i >= bPre.length) {
      return 1;
    }
    final ai = int.tryParse(aPre[i]);
    final bi = int.tryParse(bPre[i]);
    if (ai != null && bi != null) {
      if (ai != bi) {
        return ai > bi ? 1 : -1;
      }
    } else {
      final c = aPre[i].compareTo(bPre[i]);
      if (c != 0) {
        return c > 0 ? 1 : -1;
      }
    }
  }
  return 0;
}

class _SemVer {
  const _SemVer(this.segments, this.prerelease);

  final List<int> segments;
  final List<String> prerelease;
}

_SemVer _parseSemVer(String raw) {
  var value = raw.trim();
  if (value.isEmpty) {
    return const _SemVer(<int>[], <String>[]);
  }
  if (value.startsWith('v') || value.startsWith('V')) {
    value = value.substring(1);
  }
  final core = value.split('+')[0];
  final dashIndex = core.indexOf('-');
  final main = dashIndex >= 0 ? core.substring(0, dashIndex) : core;
  final prerelease = dashIndex >= 0 ? core.substring(dashIndex + 1) : '';
  final segments = main
      .split('.')
      .map((part) => int.tryParse(part.trim()) ?? 0)
      .toList(growable: false);
  final pre = prerelease.isEmpty ? <String>[] : prerelease.split('.');
  return _SemVer(segments, pre);
}

/// 把 latest Release JSON 解析成 [DesktopUpdateInfo]。
///
/// 抽成顶层纯函数便于单测：不碰网络也能覆盖各种资产组合。Windows 安装包
/// 选择 `.exe` 资产（CI 产物 `InkPaper-Setup-<version>.exe`）。
DesktopUpdateInfo parseDesktopRelease(
  Map<String, dynamic> json, {
  required String currentVersion,
  String sourceId = '',
}) {
  final tag = (json['tag_name'] as String?)?.trim() ?? '';
  var latest = tag;
  if (latest.startsWith('v') || latest.startsWith('V')) {
    latest = latest.substring(1);
  }
  if (latest.isEmpty) {
    throw const DesktopUpdateException('返回数据缺少版本号');
  }

  Map<dynamic, dynamic>? preferredAsset;
  Map<dynamic, dynamic>? fallbackAsset;
  Uri? checksumFileUrl;
  final assets = json['assets'];
  if (assets is List) {
    for (final asset in assets) {
      if (asset is! Map) {
        continue;
      }
      final name = asset['name'];
      final url = asset['browser_download_url'];
      if (name is! String || url is! String) {
        continue;
      }
      final baseName = p.posix.basename(name.replaceAll(r'\', '/').trim());
      if (checksumFileUrl == null &&
          baseName.toLowerCase() == 'sha256sums.txt') {
        checksumFileUrl = Uri.tryParse(url);
        continue;
      }
      if (!baseName.toLowerCase().endsWith('.exe')) {
        continue;
      }
      if (_preferredInstallerAssetPattern.hasMatch(baseName)) {
        preferredAsset ??= asset;
      } else {
        fallbackAsset ??= asset;
      }
    }
  }

  final selectedAsset = preferredAsset ?? fallbackAsset;
  Uri? downloadUrl;
  String? assetName;
  int? sizeBytes;
  String? checksum;
  if (selectedAsset != null) {
    downloadUrl = Uri.tryParse(selectedAsset['browser_download_url'] as String);
    assetName = selectedAsset['name'] as String;
    final size = selectedAsset['size'];
    if (size is int) {
      sizeBytes = size;
    }
    checksum = _normalizeSha256Checksum(
      selectedAsset['sha256'] ??
          selectedAsset['checksum'] ??
          selectedAsset['digest'],
    );
  }

  final publishedRaw = (json['published_at'] as String?) ??
      (json['created_at'] as String?) ??
      '';

  return DesktopUpdateInfo(
    currentVersion: currentVersion,
    latestVersion: latest,
    releaseName: (json['name'] as String?)?.trim() ?? '',
    releaseNotes: (json['body'] as String?)?.trim() ?? '',
    downloadUrl: downloadUrl,
    assetName: assetName,
    publishedAt: DateTime.tryParse(publishedRaw),
    sizeBytes: sizeBytes,
    checksumSha256: checksum,
    checksumFileUrl: checksumFileUrl,
    sourceId: sourceId,
  );
}

/// 桌面应用内更新服务。
///
/// 装配方式：主控在 about_screen 的「检查更新」入口或启动链路调用
/// [checkForUpdate]；拿到 [DesktopUpdateInfo] 后由 UI 层展示 Changelog，用户
/// 确认后调用 [downloadAndVerify]，成功后再调 [launchInstaller] 拉起安装器。
class DesktopUpdateService {
  DesktopUpdateService({
    DesktopUpdateHttpClient? httpClient,
    DesktopUpdateFileAdapter? fileAdapter,
    DesktopUpdateProcessLauncher? processAdapter,
    bool? isWindows,
    String? currentVersion,
    List<String>? apiUrls,
  })  : _http = httpClient ?? HttpDesktopUpdateAdapter(),
        _files = fileAdapter ?? const LocalDesktopUpdateFileAdapter(),
        _process =
            processAdapter ?? const LocalDesktopUpdateProcessAdapter().launch,
        _platformEnabled = isWindows ?? PlatformCapabilities.isWindows,
        _currentVersionOverride = currentVersion,
        _apiUrls = apiUrls ??
            const [
              AppConfig.giteeLatestReleaseApi,
              AppConfig.githubLatestReleaseApi,
            ];

  /// 全局单例：主控在关于页 / 启动链路装配时使用。
  static final DesktopUpdateService instance = DesktopUpdateService();

  static const Logger _log = Logger('DesktopUpdate');

  final DesktopUpdateHttpClient _http;
  final DesktopUpdateFileAdapter _files;
  final DesktopUpdateProcessLauncher _process;
  final bool _platformEnabled;
  final String? _currentVersionOverride;
  final List<String> _apiUrls;

  DesktopUpdateStatus _status = DesktopUpdateStatus.idle;
  String? _lastError;
  DesktopUpdateInfo? _latestInfo;
  bool _cancelled = false;
  bool _disposed = false;
  final List<void Function()> _listeners = <void Function()>[];

  /// 当前生命周期 / 可用状态。
  DesktopUpdateStatus get status => _status;

  /// 最近一次失败原因（无失败为 null）。
  String? get lastError => _lastError;

  /// 最近一次解析出的更新信息。
  DesktopUpdateInfo? get latestInfo => _latestInfo;

  /// 当前环境是否具备应用内更新能力（非 Windows 恒为 false）。
  bool get isPlatformEnabled => _platformEnabled;

  /// 注册状态监听（状态流转时回调）。
  void addListener(void Function() listener) {
    if (!_listeners.contains(listener)) {
      _listeners.add(listener);
    }
  }

  /// 移除状态监听。
  void removeListener(void Function() listener) {
    _listeners.remove(listener);
  }

  /// 查询远端最新版本；依次尝试各数据源，全部失败才返回失败。
  ///
  /// [forceRefresh] 预留：将来可用于绕过内存缓存，当前每次都发请求。
  Future<DesktopUpdateCheckResult> checkForUpdate({
    bool forceRefresh = false,
  }) async {
    if (_disposed) {
      return const DesktopUpdateCheckResult(ok: false, error: '更新服务已释放');
    }
    if (!_platformEnabled) {
      _setStatus(DesktopUpdateStatus.unsupported);
      _lastError = '当前平台不支持应用内更新';
      _notify();
      return DesktopUpdateCheckResult(ok: false, error: _lastError);
    }
    if (_status == DesktopUpdateStatus.checking) {
      return DesktopUpdateCheckResult(
        ok: false,
        info: _latestInfo,
        error: '正在检查更新，请稍候',
      );
    }

    _cancelled = false;
    _lastError = null;
    _setStatus(DesktopUpdateStatus.checking);

    final currentVersion = _currentVersionOverride ?? AppInfoService.version;
    Object? lastError;
    DesktopUpdateInfo? missingInstallerInfo;
    for (final apiUrl in _apiUrls) {
      if (_cancelled) {
        _setStatus(DesktopUpdateStatus.cancelled);
        return const DesktopUpdateCheckResult(
          ok: false,
          cancelled: true,
          error: '已取消检查更新',
        );
      }
      try {
        final json = await _http.fetchLatestRelease(apiUrl);
        if (_cancelled) {
          _setStatus(DesktopUpdateStatus.cancelled);
          return const DesktopUpdateCheckResult(
            ok: false,
            cancelled: true,
            error: '已取消检查更新',
          );
        }
        final info = parseDesktopRelease(
          json,
          currentVersion: currentVersion,
          sourceId: _sourceIdFor(apiUrl),
        );
        if (info.hasUpdate && info.downloadUrl == null) {
          missingInstallerInfo ??= info;
          lastError = const DesktopUpdateException('未找到 Windows 安装包（.exe）');
          _log.warning(
            'Desktop update source missing Windows installer asset',
            data: {
              'url': apiUrl,
              'source': info.sourceId,
              'latest': info.latestVersion,
            },
          );
          continue;
        }
        _latestInfo = info;
        _setStatus(
          info.hasUpdate
              ? DesktopUpdateStatus.updateAvailable
              : DesktopUpdateStatus.upToDate,
        );
        _log.info(
          'Checked desktop release',
          data: {
            'current': info.currentVersion,
            'latest': info.latestVersion,
            'hasUpdate': info.hasUpdate,
            'source': info.sourceId,
          },
        );
        return DesktopUpdateCheckResult(ok: true, info: info);
      } on Object catch (e) {
        lastError = e;
        _log.warning(
          'Desktop update source failed',
          data: {'url': apiUrl, 'error': '$e'},
        );
      }
    }

    if (_cancelled) {
      _setStatus(DesktopUpdateStatus.cancelled);
      return const DesktopUpdateCheckResult(
        ok: false,
        cancelled: true,
        error: '已取消检查更新',
      );
    }

    _latestInfo = missingInstallerInfo ?? _latestInfo;
    _setStatus(DesktopUpdateStatus.error);
    _lastError = _readableError(lastError, '检查更新失败，请稍后重试');
    _notify();
    return DesktopUpdateCheckResult(
      ok: false,
      info: missingInstallerInfo,
      error: _lastError,
    );
  }

  /// 下载 [info] 对应的安装包并完成 SHA256 校验。
  ///
  /// 成功返回本地路径；校验不匹配 / 下载异常时删除半成品并返回失败结果。
  Future<DesktopUpdateDownloadResult> downloadAndVerify(
    DesktopUpdateInfo info, {
    void Function(int received, int? total)? onProgress,
  }) async {
    if (_disposed) {
      return const DesktopUpdateDownloadResult(ok: false, error: '更新服务已释放');
    }
    if (!_platformEnabled) {
      _setStatus(DesktopUpdateStatus.unsupported);
      _lastError = '当前平台不支持应用内更新';
      return DesktopUpdateDownloadResult(ok: false, error: _lastError);
    }
    final url = info.downloadUrl;
    if (url == null) {
      _setStatus(DesktopUpdateStatus.error);
      _lastError = '更新包地址缺失';
      return DesktopUpdateDownloadResult(ok: false, error: _lastError);
    }

    if (_status == DesktopUpdateStatus.downloading ||
        _status == DesktopUpdateStatus.verifying) {
      return const DesktopUpdateDownloadResult(ok: false, error: '已有下载任务正在进行中');
    }

    final String fileName;
    try {
      validateDesktopUpdateUrl(url);
      fileName = sanitizeInstallerFileName(
        info.assetName ?? 'InkPaper-Setup-${info.latestVersion}.exe',
      );
    } on DesktopUpdateException catch (e) {
      _setStatus(DesktopUpdateStatus.error);
      _lastError = e.message;
      return DesktopUpdateDownloadResult(ok: false, error: _lastError);
    }

    _cancelled = false;
    _lastError = null;
    _setStatus(DesktopUpdateStatus.downloading);

    final directory = await _files.resolveDownloadDir();
    if (_cancelled) {
      _setStatus(DesktopUpdateStatus.cancelled);
      return const DesktopUpdateDownloadResult(
        ok: false,
        cancelled: true,
        error: '已取消下载',
      );
    }

    DownloadedInstaller downloaded;
    try {
      downloaded = await _http.downloadInstaller(
        url: url,
        directory: directory,
        fileName: fileName,
        expectedBytes: info.sizeBytes,
        onProgress: (received, total) {
          if (!_cancelled) {
            onProgress?.call(received, total);
          }
        },
      );
    } on Object catch (e) {
      if (_cancelled) {
        _setStatus(DesktopUpdateStatus.cancelled);
        return const DesktopUpdateDownloadResult(
          ok: false,
          cancelled: true,
          error: '已取消下载',
        );
      }
      _setStatus(DesktopUpdateStatus.error);
      _lastError = _readableError(e, '下载失败，请检查网络后重试');
      return DesktopUpdateDownloadResult(ok: false, error: _lastError);
    }

    if (_cancelled) {
      await _files.deleteQuietly(downloaded.path);
      _setStatus(DesktopUpdateStatus.cancelled);
      return const DesktopUpdateDownloadResult(
        ok: false,
        cancelled: true,
        error: '已取消下载',
      );
    }

    _setStatus(DesktopUpdateStatus.verifying);
    var expected = _normalizeSha256Checksum(info.checksumSha256);
    if ((expected == null || expected.isEmpty) &&
        info.checksumFileUrl != null) {
      final checksumUrl = info.checksumFileUrl!;
      try {
        validateDesktopUpdateUrl(checksumUrl);
      } on DesktopUpdateException catch (e) {
        await _files.deleteQuietly(downloaded.path);
        _setStatus(DesktopUpdateStatus.error);
        _lastError = e.message;
        return DesktopUpdateDownloadResult(ok: false, error: _lastError);
      }
      try {
        final checksumText = await _http.fetchText(checksumUrl);
        if (_cancelled) {
          await _files.deleteQuietly(downloaded.path);
          _setStatus(DesktopUpdateStatus.cancelled);
          return const DesktopUpdateDownloadResult(
            ok: false,
            cancelled: true,
            error: '已取消下载',
          );
        }
        expected = parseSha256SumsForAsset(checksumText, fileName);
      } on Object catch (e) {
        if (_cancelled) {
          await _files.deleteQuietly(downloaded.path);
          _setStatus(DesktopUpdateStatus.cancelled);
          return const DesktopUpdateDownloadResult(
            ok: false,
            cancelled: true,
            error: '已取消下载',
          );
        }
        _log.warning(
          'Failed to fetch desktop checksum file',
          data: {'url': '$checksumUrl', 'error': '$e'},
        );
      }
    }
    var verified = false;
    if (expected == null || expected.isEmpty) {
      // 远端未提供校验和：跳过哈希校验，不阻塞更新流程。
      verified = false;
    } else {
      try {
        final actual = await _files.sha256HexOf(downloaded.path);
        verified = actual == expected.toLowerCase();
      } on Object catch (e) {
        await _files.deleteQuietly(downloaded.path);
        _setStatus(DesktopUpdateStatus.error);
        _lastError = '校验安装包失败：${_readableError(e, '哈希计算异常')}';
        return DesktopUpdateDownloadResult(ok: false, error: _lastError);
      }
      if (!verified) {
        await _files.deleteQuietly(downloaded.path);
        _setStatus(DesktopUpdateStatus.error);
        _lastError = '安装包校验和不匹配，已删除下载文件';
        return DesktopUpdateDownloadResult(ok: false, error: _lastError);
      }
    }

    _setStatus(DesktopUpdateStatus.readyToInstall);
    return DesktopUpdateDownloadResult(
      ok: true,
      installerPath: downloaded.path,
      verified: verified,
    );
  }

  /// 拉起已下载好的安装器。
  Future<bool> launchInstaller(String installerPath) async {
    if (_disposed) {
      return false;
    }
    if (!_platformEnabled) {
      _lastError = '当前平台不支持应用内更新';
      return false;
    }
    try {
      final ok = await _process(installerPath, const <String>[]);
      if (ok) {
        _setStatus(DesktopUpdateStatus.installing);
        _lastError = null;
      } else {
        _setStatus(DesktopUpdateStatus.error);
        _lastError = '安装器启动失败';
      }
      return ok;
    } on Object catch (e) {
      _setStatus(DesktopUpdateStatus.error);
      _lastError = _readableError(e, '安装器启动失败');
      return false;
    }
  }

  /// 取消进行中的检查 / 下载。
  void cancel() {
    _cancelled = true;
    _http.close();
  }

  /// 释放服务：清监听、断连接、复位状态。退出应用前由主控调用。
  Future<void> dispose() async {
    _disposed = true;
    _listeners.clear();
    _http.close();
    _status = DesktopUpdateStatus.idle;
    _notify();
  }

  // ── 内部 ──────────────────────────────────────────────────────────────────

  void _setStatus(DesktopUpdateStatus status) {
    _status = status;
    _notify();
  }

  void _notify() {
    for (final listener in List.of(_listeners)) {
      listener();
    }
  }

  String _sourceIdFor(String apiUrl) {
    if (apiUrl.contains('gitee')) {
      return 'gitee';
    }
    if (apiUrl.contains('github')) {
      return 'github';
    }
    return '';
  }

  String _readableError(Object? error, String fallback) {
    if (error is DesktopUpdateException) {
      return error.message;
    }
    if (error is String && error.isNotEmpty) {
      return error;
    }
    return fallback;
  }
}

/// 真实 HTTP 适配器：封装 `http.Client`。
///
/// 仅本类直接引用 `http`；服务层与测试侧不依赖该包。
class HttpDesktopUpdateAdapter implements DesktopUpdateHttpClient {
  HttpDesktopUpdateAdapter({http.Client Function()? clientFactory})
      : _clientFactory = clientFactory ?? http.Client.new;

  final http.Client Function() _clientFactory;
  final Set<http.Client> _activeClients = <http.Client>{};

  @override
  Future<Map<String, dynamic>> fetchLatestRelease(String apiUrl) async {
    final client = _clientFactory();
    _activeClients.add(client);
    http.Response response;
    try {
      response = await client.get(
        Uri.parse(apiUrl),
        headers: {
          'Accept': 'application/json',
          'User-Agent': AppInfoService.userAgent,
        },
      ).timeout(AppConfig.updateCheckTimeout);
    } on TimeoutException catch (e) {
      throw DesktopUpdateException('请求超时，请稍后重试', cause: e);
    } on Object catch (e) {
      throw DesktopUpdateException('网络请求失败，请检查网络后重试', cause: e);
    } finally {
      _activeClients.remove(client);
      client.close();
    }

    if (response.statusCode == 403 || response.statusCode == 429) {
      throw const DesktopUpdateException('请求过于频繁，请稍后再试');
    }
    if (response.statusCode == 404) {
      throw const DesktopUpdateException('仓库还没有已发布的正式版本');
    }
    if (response.statusCode != 200) {
      throw DesktopUpdateException('服务返回异常（HTTP ${response.statusCode}）');
    }

    final Object? decoded;
    try {
      decoded = jsonDecode(utf8.decode(response.bodyBytes));
    } on Object catch (e) {
      throw DesktopUpdateException('返回数据格式异常', cause: e);
    }
    if (decoded is! Map<String, dynamic>) {
      throw const DesktopUpdateException('返回数据格式异常');
    }
    return decoded;
  }

  @override
  Future<String> fetchText(Uri url) async {
    validateDesktopUpdateUrl(url);
    final client = _clientFactory();
    _activeClients.add(client);
    http.Response response;
    try {
      response = await client.get(
        url,
        headers: {
          'User-Agent': AppInfoService.userAgent,
        },
      ).timeout(AppConfig.updateCheckTimeout);
    } on TimeoutException catch (e) {
      throw DesktopUpdateException('校验文件请求超时', cause: e);
    } on Object catch (e) {
      throw DesktopUpdateException('校验文件请求失败', cause: e);
    } finally {
      _activeClients.remove(client);
      client.close();
    }

    if (response.statusCode != 200) {
      throw DesktopUpdateException('校验文件下载失败（HTTP ${response.statusCode}）');
    }
    return utf8.decode(response.bodyBytes);
  }

  @override
  Future<DownloadedInstaller> downloadInstaller({
    required Uri url,
    required Directory directory,
    required String fileName,
    int? expectedBytes,
    void Function(int received, int? total)? onProgress,
  }) async {
    validateDesktopUpdateUrl(url);
    final safeName = sanitizeInstallerFileName(fileName);

    final client = _clientFactory();
    _activeClients.add(client);
    final target = File('${directory.path}${Platform.pathSeparator}$safeName');
    final partial = File('${target.path}.part');
    try {
      final request = http.Request('GET', url)
        ..headers['User-Agent'] = AppInfoService.userAgent;

      http.StreamedResponse response;
      try {
        response =
            await client.send(request).timeout(AppConfig.updateDownloadTimeout);
      } on TimeoutException catch (e) {
        throw DesktopUpdateException('连接下载服务器超时，请稍后重试', cause: e);
      } on Object catch (e) {
        throw DesktopUpdateException('下载失败，请检查网络后重试', cause: e);
      }

      if (response.statusCode != 200) {
        await response.stream.drain<void>();
        throw DesktopUpdateException('下载失败（HTTP ${response.statusCode}）');
      }

      if (await partial.exists()) {
        await partial.delete();
      }

      final responseLength = response.contentLength;
      final expectedLength = (responseLength != null && responseLength > 0)
          ? responseLength
          : (expectedBytes != null && expectedBytes > 0 ? expectedBytes : null);

      final raf = await partial.open(mode: FileMode.write);
      var received = 0;
      var lastProgressMs = 0;
      try {
        await for (final chunk
            in response.stream.timeout(const Duration(seconds: 30))) {
          await raf.writeFrom(chunk);
          received += chunk.length;
          final nowMs = DateTime.now().millisecondsSinceEpoch;
          final total = expectedLength ?? responseLength;
          if (nowMs - lastProgressMs >= 100 ||
              (total != null && received >= total)) {
            lastProgressMs = nowMs;
            onProgress?.call(received, total);
          }
        }
        onProgress?.call(received, expectedLength ?? responseLength);
        await raf.flush();
        await raf.close();
      } on Object {
        try {
          await raf.close();
        } on Object {
          // 句柄已失效，关闭失败不影响后续清理。
        }
        rethrow;
      }

      if (received <= 0) {
        throw const DesktopUpdateException('下载的安装包为空，请重试');
      }
      if (expectedLength != null && received != expectedLength) {
        throw DesktopUpdateException(
          '安装包下载不完整（已接收 $received / $expectedLength 字节），请重试',
        );
      }

      if (await target.exists()) {
        await target.delete();
      }
      await partial.rename(target.path);
      return DownloadedInstaller(path: target.path, bytes: received);
    } on Object {
      try {
        if (await partial.exists()) {
          await partial.delete();
        }
      } on Object {
        // 半成品清理失败不覆盖原始错误。
      }
      rethrow;
    } finally {
      _activeClients.remove(client);
      client.close();
    }
  }

  @override
  void close() {
    for (final client in List<http.Client>.of(_activeClients)) {
      client.close();
    }
    _activeClients.clear();
  }
}

/// 真实文件适配器：系统临时目录 + crypto SHA256。
class LocalDesktopUpdateFileAdapter implements DesktopUpdateFileAdapter {
  const LocalDesktopUpdateFileAdapter();

  @override
  Future<Directory> resolveDownloadDir() async {
    final dir = Directory(
      '${Directory.systemTemp.path}${Platform.pathSeparator}inkpaper-updates',
    );
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir;
  }

  @override
  Future<String> sha256HexOf(String path) =>
      Isolate.run(() => _computeFileSha256Hex(path));

  @override
  Future<void> deleteQuietly(String path) async {
    try {
      final file = File(path);
      if (await file.exists()) {
        await file.delete();
      }
    } on Object {
      // 清理失败不该盖住真正的下载 / 校验错误。
    }
  }
}

/// 真实进程适配器：独立进程拉起安装器。
class LocalDesktopUpdateProcessAdapter {
  const LocalDesktopUpdateProcessAdapter();

  Future<bool> launch(String executablePath, List<String> arguments) async {
    await Process.start(
      executablePath,
      arguments,
      mode: ProcessStartMode.detached,
    );
    return true;
  }
}

Future<String> _computeFileSha256Hex(String path) async {
  final digest = await sha256.bind(File(path).openRead()).first;
  return digest.toString();
}
