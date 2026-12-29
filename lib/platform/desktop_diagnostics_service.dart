// ============================================================================
// WP-16 · 桌面诊断日志打包服务（DesktopDiagnosticsService）
//
// 对外接口：
//   - 结果模型：[DesktopDiagnosticsResult] / [DesktopDiagnosticsSnapshot] /
//     [DiagnosticsPackageEntry]
//   - 适配器：[DiagnosticsAdapter]（文件系统读写、日志来源、zip 编码、环境信息）
//     生产实现 [IoDiagnosticsAdapter]，测试侧注入内存 fake，不触碰真实文件系统
//     与平台通道。
//   - 服务：[DesktopDiagnosticsService]（单例 `instance`，可注入适配器与版本号）
//
// 职责：一键收集「脱敏后的环境信息 + 错误日志 + 同步冲突日志」打成 zip 诊断包，
// 供「关于 / 帮助」页「导出诊断日志」调用。日志缺失 / 为空 / 读取失败 / 编码失败
// 均降级为明确的失败或占位说明，不向外抛出未捕获异常。
//
// 脱敏口径（纯函数 [redactSensitiveText] / [sanitizePath]，可单测）：
//   - 路径中的用户段（`C:\Users\<name>`、`/home/<name>`、`/Users/<name>`）
//     替换为 `<user>`；
//   - 用户名环境变量（USERNAME / USER / LOGNAME）值替换为 `<redacted>`；
//   - token / password / secret / apiKey / authorization / cookie 等键名
//     （JSON、键值对、URL query 三种形态）的值替换为 `<redacted>`；
//   - `Authorization: Bearer <token>` 头只抹掉凭证部分，保留方案名。
// ============================================================================

import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:archive/archive.dart';
import 'package:inkpaper/platform/app_storage.dart';
import 'package:inkpaper/platform/platform_capabilities.dart';
import 'package:path/path.dart' as p;

/// 诊断包内单个条目的描述（文件名 + 未压缩字节数）。
class DiagnosticsPackageEntry {
  const DiagnosticsPackageEntry({
    required this.name,
    required this.sizeBytes,
  });

  /// 包内相对文件名（使用 `/` 分隔）。
  final String name;

  /// 未压缩字节数。
  final int sizeBytes;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'name': name,
        'sizeBytes': sizeBytes,
      };
}

/// 打包前的脱敏快照：环境信息、错误日志、同步冲突日志与包内条目清单。
class DesktopDiagnosticsSnapshot {
  const DesktopDiagnosticsSnapshot({
    required this.environment,
    required this.errorLog,
    required this.syncConflictLog,
    required this.includedFiles,
  });

  /// 脱敏后的环境信息（键值对，值已过 `redactSensitiveText`）。
  final Map<String, String> environment;

  /// 脱敏后的错误日志原文；无日志时为占位说明文字。
  final String errorLog;

  /// 脱敏后的同步冲突日志（JSON 文本）；无冲突记录时为占位说明文字。
  final String syncConflictLog;

  /// 包内条目文件名清单。
  final List<String> includedFiles;

  /// 环境信息的只读副本，供报告展示。
  Map<String, String> get environmentView => Map<String, String>.unmodifiable(
        environment,
      );
}

/// 一次导出操作的结果。
class DesktopDiagnosticsResult {
  const DesktopDiagnosticsResult({
    required this.success,
    this.outputPath,
    this.sizeBytes,
    this.includedFiles = const <String>[],
    this.environmentSummary,
    this.error,
  });

  /// 是否成功写出诊断包。
  final bool success;

  /// 诊断包绝对路径（成功时非空）。
  final String? outputPath;

  /// 诊断包压缩后字节数（成功时非空）。
  final int? sizeBytes;

  /// 包内条目文件名清单。
  final List<String> includedFiles;

  /// 脱敏后的环境摘要（多行文本，便于直接展示 / 复制）。
  final String? environmentSummary;

  /// 失败原因（成功时为 null）。
  final String? error;

  /// 是否处于失败状态。
  bool get hasError => error != null;
}

/// 诊断服务适配器抽象：文件系统、日志来源、zip 编码与环境信息全部收口在这里，
/// 便于在纯 Dart 单测中注入内存 fake，不触碰真实磁盘与平台通道。
abstract class DiagnosticsAdapter {
  /// 收集原始环境信息（尚未二次脱敏；服务层会统一再过一遍脱敏）。
  Map<String, String> collectEnvironment();

  /// 读取错误日志原文；无日志 / 读取失败返回 null。
  Future<String?> readErrorLog();

  /// 读取同步冲突日志（JSON 文本）；无冲突记录 / 读取失败返回 null。
  Future<String?> readSyncConflictLog();

  /// 准备输出目录（递归创建），返回目录绝对路径；[overrideDir] 为空时使用默认目录。
  Future<String> prepareOutputDirectory(String? overrideDir);

  /// 写出字节到指定绝对路径。
  Future<void> writeBytes(String path, List<int> bytes);

  /// 把「文件名 → 字节」的条目表编码为 zip 字节流。
  List<int> encodeZip(Map<String, List<int>> entries);
}

/// 生产实现：真实文件系统 + `archive` 包编码。
///
/// 日志默认读取应用数据目录下的既有日志文件；同步冲突读取 `sync/state.json`
/// 的 `conflicts` 列表。任何 IO 异常都向上抛，由服务层统一降级。
class IoDiagnosticsAdapter implements DiagnosticsAdapter {
  const IoDiagnosticsAdapter();

  /// 错误日志候选文件名（相对应用数据目录，按顺序取第一个存在的）。
  static const List<String> errorLogCandidates = <String>[
    'logs/error.log',
    'logs/inkpaper.log',
    'error.log',
  ];

  /// 同步状态文件相对路径。
  static const String syncStateRelativePath = 'sync/state.json';

  @override
  Map<String, String> collectEnvironment() {
    final env = <String, String>{
      'appName': 'InkPaper',
      'operatingSystem': Platform.operatingSystem,
      'operatingSystemVersion': Platform.operatingSystemVersion,
      'locale': Platform.localeName,
      'executable': Platform.executable,
      'resolvedExecutable': Platform.resolvedExecutable,
      'isDesktop': '${PlatformCapabilities.isDesktop}',
      'isWindows': '${PlatformCapabilities.isWindows}',
      'hasSystemNotifications':
          '${PlatformCapabilities.hasSystemNotifications}',
      'hasBiometricLock': '${PlatformCapabilities.hasBiometricLock}',
      'hasSpeechInput': '${PlatformCapabilities.hasSpeechInput}',
      'hasSystemGallery': '${PlatformCapabilities.hasSystemGallery}',
    };
    return env;
  }

  /// 错误日志读取上限（字节）：仅读末尾 2 MB，防止超大日志导致 OOM。
  static const int maxErrorLogBytes = 2 * 1024 * 1024;

  @override
  Future<String?> readErrorLog() async {
    final root = await getAppDataDirectory();
    for (final relative in errorLogCandidates) {
      final file = File(p.join(root.path, relative));
      if (await file.exists()) {
        final text = await _readTailUtf8(file, maxErrorLogBytes);
        if (text.trim().isNotEmpty) {
          return text;
        }
      }
    }
    return null;
  }

  static const int _maxSyncStateBytes = 16 * 1024 * 1024;

  static Future<String> _readTailUtf8(File file, int maxBytes) async {
    final length = await file.length();
    if (length <= maxBytes) {
      return utf8.decode(await file.readAsBytes(), allowMalformed: true);
    }
    final raf = await file.open();
    try {
      await raf.setPosition(length - maxBytes);
      final bytes = await raf.read(maxBytes);
      final tail = utf8.decode(bytes, allowMalformed: true);
      return '[... 日志过大，已截断仅保留末尾 2 MB ...]\n$tail';
    } finally {
      await raf.close();
    }
  }

  @override
  Future<String?> readSyncConflictLog() async {
    final root = await getAppDataDirectory();
    final file = File(p.join(root.path, syncStateRelativePath));
    if (!await file.exists()) {
      return null;
    }
    if (await file.length() > _maxSyncStateBytes) {
      return '[... sync/state.json 超过 16 MB，已跳过解析冲突列表 ...]';
    }
    final decoded = jsonDecode(
      utf8.decode(await file.readAsBytes(), allowMalformed: true),
    );
    if (decoded is! Map<String, dynamic>) {
      return null;
    }
    final conflicts = decoded['conflicts'];
    if (conflicts is! List || conflicts.isEmpty) {
      return null;
    }
    return const JsonEncoder.withIndent('  ').convert(<String, dynamic>{
      'conflicts': conflicts,
    });
  }

  @override
  Future<String> prepareOutputDirectory(String? overrideDir) async {
    final hasOverride = overrideDir?.trim().isNotEmpty ?? false;
    final dir =
        Directory(hasOverride ? overrideDir! : Directory.systemTemp.path);
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return dir.absolute.path;
  }

  @override
  Future<void> writeBytes(String path, List<int> bytes) async {
    final file = File(path);
    await file.parent.create(recursive: true);
    await file.writeAsBytes(bytes, flush: true);
  }

  @override
  List<int> encodeZip(Map<String, List<int>> entries) {
    final archive = Archive();
    entries.forEach((name, bytes) {
      archive.addFile(ArchiveFile(name, bytes.length, bytes));
    });
    return ZipEncoder().encode(archive) ?? const <int>[];
  }
}

/// 桌面诊断日志打包服务。
class DesktopDiagnosticsService {
  DesktopDiagnosticsService({
    DiagnosticsAdapter? adapter,
    String? appVersion,
    String? flutterVersion,
    String? dartVersion,
    Map<String, String>? extraEnvironment,
    DateTime Function()? clock,
  })  : _adapter = adapter ?? const IoDiagnosticsAdapter(),
        _appVersion = appVersion,
        _flutterVersion = flutterVersion,
        _dartVersion = dartVersion,
        _extraEnvironment = extraEnvironment,
        _clock = clock ?? DateTime.now;

  /// 全局单例：主控在「关于 / 帮助」页装配「导出诊断日志」入口时使用。
  static final DesktopDiagnosticsService instance = DesktopDiagnosticsService();

  final DiagnosticsAdapter _adapter;
  final String? _appVersion;
  final String? _flutterVersion;
  final String? _dartVersion;
  final Map<String, String>? _extraEnvironment;
  final DateTime Function() _clock;

  static const String _errorLogEntryName = 'error.log';
  static const String _syncConflictEntryName = 'sync_conflicts.json';
  static const String _environmentEntryName = 'environment.txt';
  static const String _manifestEntryName = 'manifest.txt';

  // ---- 纯函数：脱敏（可在单测中直接调用） ----------------------------------

  static final RegExp _winUserPathRegExp =
      RegExp(r'([A-Za-z]:[\\/]Users)([\\/])[^\\/]+');
  static final RegExp _posixUserPathRegExp = RegExp('(/home/|/Users/)[^/]+');
  static final RegExp _urlUserInfoRegExp =
      RegExp(r'([A-Za-z][A-Za-z0-9+.-]*://)[^/\s@?#]+@');
  static final RegExp _authHeaderRegExp = RegExp(
    r'(Authorization\s*:\s*(?:[A-Za-z]+\s+)?)\S+',
    caseSensitive: false,
  );
  static final RegExp _userEnvRegExp =
      RegExp(r'^\s*(USERNAME|USER|LOGNAME)\s*[:=]\s*.*$', multiLine: true);
  static final RegExp _jsonSecretRegExp = RegExp(
    '("(?:${_secretKeyRegExp.pattern})"\\s*:\\s*)"[^"]*"',
    caseSensitive: false,
  );
  static final RegExp _kvSecretRegExp = RegExp(
    '((?:^|[\\s,&?{(;\\[])(?:${_secretKeyValueRegExp.pattern})\\s*[:=]\\s*)'
    r'[^\s,&});\]]+',
    multiLine: true,
    caseSensitive: false,
  );
  static final RegExp _bareSkTokenRegExp = RegExp(r'\bsk-[A-Za-z0-9_-]{16,}');
  static final RegExp _bareNtnTokenRegExp = RegExp(r'\bntn_[A-Za-z0-9_-]+');
  static final RegExp _bareSecretTokenRegExp =
      RegExp(r'\bsecret_[A-Za-z0-9_-]+');

  /// 抹掉路径里的用户段：Windows `C:\Users\<name>`、POSIX `/home/<name>`、
  /// `/Users/<name>`，统一替换为 `<user>`。
  static String sanitizePath(String input) {
    var output = input.replaceAllMapped(
      _winUserPathRegExp,
      (match) => '${match.group(1)}${match.group(2)}<user>',
    );
    output = output.replaceAllMapped(
      _posixUserPathRegExp,
      (match) => '${match.group(1)}<user>',
    );
    return output;
  }

  /// 敏感键名核心片段（避免误伤 `author` 等普通字段，对 `auth` 加负向前瞻）。
  static const String _secretKeyBase =
      '(?:token|access[_-]?token|refresh[_-]?token|password|passwd|secret|'
      'api[_-]?key|apikey|authorization|cookie|session|credential|'
      'access[_-]?key|secret[_-]?key|api[_-]?secret|app[_-]?secret|'
      'app[_-]?key|private[_-]?key|client[_-]?secret|'
      'auth(?![a-z])|authentication)';

  /// 键值对形态专用核心片段（不含 authorization，后者由请求头规则保留方案名处理）。
  static const String _secretKeyValueBase =
      '(?:token|access[_-]?token|refresh[_-]?token|password|passwd|secret|'
      'api[_-]?key|apikey|cookie|session|credential|'
      'access[_-]?key|secret[_-]?key|api[_-]?secret|app[_-]?secret|'
      'app[_-]?key|private[_-]?key|client[_-]?secret|'
      'auth(?![a-z])|authentication)';

  /// 敏感键名（小写匹配）。覆盖带前/后缀的 JSON、键值对、URL query 形态。
  static final RegExp _secretKeyRegExp = RegExp(
    '[A-Za-z0-9_-]*$_secretKeyBase[A-Za-z0-9_-]*',
    caseSensitive: false,
  );

  /// 键值对形态专用键名（不含 authorization，后者由请求头规则单独处理）。
  static final RegExp _secretKeyValueRegExp = RegExp(
    '[A-Za-z0-9_-]*$_secretKeyValueBase[A-Za-z0-9_-]*',
    caseSensitive: false,
  );

  /// 脱敏整段文本：路径用户段 → URL userinfo → Authorization 头 → 用户名环境变量
  /// → JSON → 键值对 → 常见令牌格式兜底。
  static String redactSensitiveText(String input) {
    var output = sanitizePath(input);

    // URL userinfo：scheme://user:pass@host → scheme://<redacted>@host。
    output = output.replaceAllMapped(
      _urlUserInfoRegExp,
      (match) => '${match.group(1)}<redacted>@',
    );

    // Authorization: <Scheme> <credential>（或无 scheme），保留方案名并抹掉凭证。
    output = output.replaceAllMapped(
      _authHeaderRegExp,
      (match) => '${match.group(1)}<redacted>',
    );

    // 用户名环境变量值（USERNAME / USER / LOGNAME）。
    output = output.replaceAllMapped(
      _userEnvRegExp,
      (match) => '${match.group(1)}=<redacted>',
    );

    // JSON 形态："aiApiKey": "xxxx" / "webdavPassword": "xxxx"。
    output = output.replaceAllMapped(
      _jsonSecretRegExp,
      (match) => '${match.group(1)}"<redacted>"',
    );

    // 键值对形态：token=xxxx / {token: xxxx} / (password: xxxx) / URL query。
    output = output.replaceAllMapped(
      _kvSecretRegExp,
      (match) => '${match.group(1)}<redacted>',
    );

    // 常见裸令牌格式兜底（无键名上下文时仍脱敏）。
    output = output.replaceAll(_bareSkTokenRegExp, '<redacted>');
    output = output.replaceAll(_bareNtnTokenRegExp, '<redacted>');
    output = output.replaceAll(_bareSecretTokenRegExp, '<redacted>');

    return output;
  }

  // ---- 环境快照 -----------------------------------------------------------

  static const String _noErrorLogText = '无错误日志（未找到错误日志文件或日志为空）。';
  static const String _noConflictText = '无同步冲突记录。';

  Future<String?> _safeReadErrorLog() async {
    try {
      return await _adapter.readErrorLog();
    } on Object {
      return null;
    }
  }

  Future<String?> _safeReadSyncConflictLog() async {
    try {
      return await _adapter.readSyncConflictLog();
    } on Object {
      return null;
    }
  }

  String _formatEnvironment(Map<String, String> env) {
    final lines = env.entries.map((e) => '${e.key}: ${e.value}');
    return lines.join('\n');
  }

  String _two(int v) => v.toString().padLeft(2, '0');

  /// 键名本身属于敏感字段时，值整体抹掉（环境表只有键值，没有文本上下文）。
  bool _isSecretKey(String key) => _secretKeyRegExp.hasMatch(key);

  /// 收集脱敏后的环境信息与日志快照（不写文件）。
  ///
  /// 日志缺失 / 为空 / 读取失败时填入占位说明；环境信息逐项过脱敏。
  Future<DesktopDiagnosticsSnapshot> buildDiagnosticsReport() async {
    final rawEnv = _adapter.collectEnvironment();
    final env = <String, String>{};
    rawEnv.forEach((key, value) {
      env[key] = _isSecretKey(key) ? '<redacted>' : redactSensitiveText(value);
    });
    if (_appVersion != null) {
      env['appVersion'] = _appVersion!;
    }
    if (_flutterVersion != null) {
      env['flutterVersion'] = _flutterVersion!;
    }
    if (_dartVersion != null) {
      env['dartVersion'] = _dartVersion!;
    }
    _extraEnvironment?.forEach((key, value) {
      env[key] = _isSecretKey(key) ? '<redacted>' : redactSensitiveText(value);
    });
    env['exportedAt'] = _clock().toUtc().toIso8601String();

    final rawErrorLog = (await _safeReadErrorLog()) ?? _noErrorLogText;
    final rawSyncConflictLog =
        (await _safeReadSyncConflictLog()) ?? _noConflictText;
    final String errorLog;
    final String syncConflictLog;
    if (rawErrorLog.length + rawSyncConflictLog.length > 64 * 1024) {
      final redacted = await Isolate.run(
        () => _redactDiagnosticsPair((rawErrorLog, rawSyncConflictLog)),
      );
      errorLog = redacted.$1;
      syncConflictLog = redacted.$2;
    } else {
      errorLog = redactSensitiveText(rawErrorLog);
      syncConflictLog = redactSensitiveText(rawSyncConflictLog);
    }

    const includedFiles = <String>[
      _environmentEntryName,
      _errorLogEntryName,
      _syncConflictEntryName,
      _manifestEntryName,
    ];

    return DesktopDiagnosticsSnapshot(
      environment: env,
      errorLog: errorLog,
      syncConflictLog: syncConflictLog,
      includedFiles: includedFiles,
    );
  }

  /// 一键导出诊断包。返回结果对象；任何异常都收敛为失败结果，不向上抛出。
  Future<DesktopDiagnosticsResult> exportDiagnostics({
    String? outputDirectory,
  }) async {
    try {
      final snapshot = await buildDiagnosticsReport();

      final errorLog = snapshot.errorLog;
      final syncConflictLog = snapshot.syncConflictLog;
      final environmentText = _formatEnvironment(snapshot.environment);
      final entries = <String, List<int>>{
        _environmentEntryName: utf8.encode(environmentText),
        _errorLogEntryName: utf8.encode(errorLog),
        _syncConflictEntryName: utf8.encode(syncConflictLog),
      };

      final manifestLines = <String>[
        'InkPaper diagnostics package',
        'exportedAt: ${snapshot.environment['exportedAt']}',
        '',
        'Entries:',
        ...entries.entries.map(
          (e) => '  ${e.key} (${e.value.length} bytes)',
        ),
      ];
      entries[_manifestEntryName] = utf8.encode(manifestLines.join('\n'));

      final zipBytes = _adapter is IoDiagnosticsAdapter
          ? await Isolate.run(() => _encodeDiagnosticsZip(entries))
          : _adapter.encodeZip(entries);
      if (zipBytes.isEmpty) {
        return const DesktopDiagnosticsResult(
          success: false,
          error: '诊断包编码失败：产出为空。',
        );
      }

      final directory = await _adapter.prepareOutputDirectory(outputDirectory);
      final stamp = _clock().toUtc();
      final fileName = 'InkPaper-diagnostics-'
          '${stamp.year}${_two(stamp.month)}${_two(stamp.day)}-'
          '${_two(stamp.hour)}${_two(stamp.minute)}${_two(stamp.second)}.zip';
      final outputPath = p.join(directory, fileName);
      await _adapter.writeBytes(outputPath, zipBytes);

      return DesktopDiagnosticsResult(
        success: true,
        outputPath: outputPath,
        sizeBytes: zipBytes.length,
        includedFiles: List<String>.unmodifiable(entries.keys),
        environmentSummary: environmentText,
      );
    } on Object catch (error) {
      return DesktopDiagnosticsResult(
        success: false,
        error: '导出诊断包失败：$error',
      );
    }
  }

  /// 释放资源（当前无后台资源，预留供主控在销毁时调用）。
  void dispose() {}
}

(String, String) _redactDiagnosticsPair((String, String) pair) => (
      DesktopDiagnosticsService.redactSensitiveText(pair.$1),
      DesktopDiagnosticsService.redactSensitiveText(pair.$2),
    );

List<int> _encodeDiagnosticsZip(Map<String, List<int>> entries) {
  final archive = Archive();
  entries.forEach((name, bytes) {
    archive.addFile(ArchiveFile(name, bytes.length, bytes));
  });
  return ZipEncoder().encode(archive) ?? const <int>[];
}
