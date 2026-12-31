import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:image/image.dart' as img;
import 'package:inkpaper/models/cognitive_map_models.dart';
import 'package:inkpaper/models/insight_lens.dart';
import 'package:inkpaper/models/mcp_config.dart';
import 'package:inkpaper/models/note_model.dart';
import 'package:inkpaper/platform/desktop_notification_service.dart';
import 'package:inkpaper/platform/desktop_tray_service.dart';
import 'package:inkpaper/platform/platform_capabilities.dart';
import 'package:inkpaper/providers/app_provider.dart';
import 'package:inkpaper/services/ai_insight_service.dart';
import 'package:inkpaper/services/chinese_word_segmenter.dart';
import 'package:inkpaper/services/cognitive_map_engine.dart';
import 'package:inkpaper/services/cognitive_map_repository.dart';
import 'package:inkpaper/services/cognitive_map_snapshot.dart';
import 'package:inkpaper/services/database_service.dart';
import 'package:inkpaper/services/insight_history_service.dart';
import 'package:inkpaper/services/local_reference_service.dart';
import 'package:inkpaper/services/mcp/mcp_audit_log.dart';
import 'package:inkpaper/services/mcp/mcp_client_config_writer.dart';
import 'package:inkpaper/services/mcp/mcp_cognitive_map_handler.dart';
import 'package:inkpaper/services/mcp/mcp_insight_handler.dart';
import 'package:inkpaper/services/mcp/mcp_note_handlers.dart';
import 'package:inkpaper/services/mcp/mcp_privacy_filter.dart';
import 'package:inkpaper/services/mcp/mcp_server_service.dart';
import 'package:inkpaper/services/mcp/mcp_tool_registry.dart';
import 'package:inkpaper/services/note_actions_service.dart';
import 'package:inkpaper/services/note_edit_history_service.dart';
import 'package:inkpaper/state/app_lock_controller.dart';
import 'package:path/path.dart' as path;
import 'package:shared_preferences/shared_preferences.dart';

/// 桌面端当前激活标签页上下文提供函数。
typedef McpActiveContextProvider = Future<McpActiveContext?> Function();

/// MCP 连接自检结果。
class McpConnectionTestResult {
  const McpConnectionTestResult({
    required this.ok,
    required this.message,
    this.port,
    this.locked = false,
    this.allowWrite = false,
    this.toolCount = 0,
    this.latencyMs = 0,
  });

  final bool ok;
  final int? port;
  final bool locked;
  final bool allowWrite;
  final int toolCount;
  final int latencyMs;
  final String message;
}

/// MCP Server 全局生命周期、配置与安全 Token 控制器。
class McpController extends ChangeNotifier {
  McpController._()
      : auditLog = McpAuditLog(),
        _secureStorage = const FlutterSecureStorage();

  /// 用于单元测试的独立实例构造函数。
  @visibleForTesting
  McpController.forTesting({
    McpAuditLog? auditLog,
    FlutterSecureStorage? secureStorage,
    McpConfig initialConfig = const McpConfig(),
    String initialToken = '',
  })  : auditLog = auditLog ?? McpAuditLog(),
        _secureStorage = secureStorage ?? const FlutterSecureStorage(),
        _config = initialConfig,
        _token = initialToken;

  static final McpController instance = McpController._();

  static const String configPrefsKey = 'mcp_server_config_v1';
  static const String tokenSecureKey = 'mcp_server_bearer_token_v1';
  static const String _tokenFallbackPrefsKey =
      'mcp_server_bearer_token_fallback_v1';

  final McpAuditLog auditLog;
  final FlutterSecureStorage _secureStorage;
  final McpClientConfigWriter _clientConfigWriter = McpClientConfigWriter();

  McpConfig _config = const McpConfig();
  String _token = '';
  McpServerService? _server;
  String? _controllerError;
  bool _initialized = false;
  ChineseWordSegmenter? _wordSegmenter;
  Uint8List? _dictionaryBytes;
  Future<ChineseWordSegmenter?>? _segmenterLoadFuture;

  static const String _fallbackSkillMarkdown = '''
# 小纸 InkPaper MCP Skill

你已连接本地优先笔记应用「小纸（InkPaper）」的 MCP Server。

## 使用原则
- 优先使用 `search_notes`、`get_knowledge_overview`、`find_related_notes` 获取上下文，再调用 `get_notes` 精读全文。
- 涉及主题脉络或跨笔记洞察时，结合 `get_cognitive_map` 与 `run_insight_lens`。
- 执行写操作（`create_note`、`append_to_note`、`edit_note`、`toggle_todo`、`save_insight_report`）前确保用户明确授权，局部修改优先使用 `edit_note`。
- 默认尊重用户的隐私标签过滤与脱敏设置，不试图绕过受限笔记。
''';

  /// 供桌面端工作台注册当前打开的笔记上下文。
  McpActiveContextProvider? activeContextProvider;

  McpConfig get config => _config;
  String get token => _token;
  bool get isRunning => _server?.isRunning ?? false;
  int? get boundPort => _server?.boundPort;
  String? get lastError => _controllerError ?? _server?.lastError;
  bool get isSupportedPlatform => PlatformCapabilities.isDesktop;
  bool get isInitialized => _initialized;

  /// 绑定应用核心依赖、读取配置/Token，并在桌面端满足条件时自动启动。
  Future<void> initialize({
    required AppProvider appProvider,
    required AppLockController appLockController,
    String serverVersion = '1.2.0',
  }) async {
    _config = await _loadConfig();
    _token = await _loadOrCreateToken();

    final databaseService = DatabaseService();
    const snapshotStore = CognitiveMapSnapshotStore();
    final noteDataSource = _AppNoteDataSource(
      appProvider: appProvider,
      databaseService: databaseService,
      activeContextProvider: () async {
        final provider = activeContextProvider;
        if (provider == null) {
          return null;
        }
        return provider();
      },
      onWriteNotify: _notifyWrite,
    );
    final cognitiveMapDataSource = _AppCognitiveMapDataSource(
      databaseService: databaseService,
      snapshotStore: snapshotStore,
      ensureWordSegmenter: _ensureWordSegmenter,
      dictionaryBytesProvider: () => _dictionaryBytes,
    );
    final insightDataSource = _AppInsightDataSource(
      databaseService: databaseService,
      snapshotStore: snapshotStore,
      lensStore: const InsightLensStore(),
      historyService: InsightHistoryService.instance,
      onWriteNotify: _notifyWrite,
    );

    unawaited(_ensureWordSegmenter());

    McpPrivacyFilter privacyFilterProvider() => McpPrivacyFilter(_config);

    final registry = McpToolRegistry(
      noteHandlers: McpNoteHandlers(
        dataSource: noteDataSource,
        privacyFilterProvider: privacyFilterProvider,
        wordTokenizer: _tokenizeWithJieba,
      ),
      cognitiveMapHandler: McpCognitiveMapHandler(
        dataSource: cognitiveMapDataSource,
        privacyFilterProvider: privacyFilterProvider,
      ),
      insightHandler: McpInsightHandler(
        dataSource: insightDataSource,
        privacyFilterProvider: privacyFilterProvider,
      ),
      configProvider: () => _config,
      auditLog: auditLog,
      serverVersion: serverVersion,
    );

    _detachServer();
    final server = McpServerService(
      registry: registry,
      configProvider: () => _config,
      tokenProvider: () => _token,
      isAppLockedProvider: () => appLockController.locked,
      serverVersion: serverVersion,
    );
    server.addListener(_onServerChanged);
    _server = server;
    _initialized = true;
    notifyListeners();

    if (PlatformCapabilities.isDesktop &&
        _config.enabled &&
        _config.autoStart) {
      try {
        await start();
      } on Object catch (error) {
        _controllerError = error.toString();
        debugPrint('⚠️ MCP 自动启动失败: $error');
        notifyListeners();
      }
    }

    _syncTrayMcpStatus();
  }

  /// 更新配置并持久化，按变更内容自动启停或重启服务。
  Future<void> updateConfig(McpConfig nextConfig) async {
    final previous = _config;
    _config = nextConfig;
    await _saveConfig(nextConfig);
    notifyListeners();

    if (!previous.enabled && nextConfig.enabled) {
      if (isSupportedPlatform) {
        await start();
      }
      return;
    }

    if (previous.enabled && !nextConfig.enabled) {
      await stop();
      return;
    }

    if (isRunning && previous.port != nextConfig.port) {
      await restart();
    }
  }

  /// 重新生成 32 字节随机十六进制 Bearer Token 并持久化。
  Future<String> regenerateToken() async {
    final nextToken = _generateRandomHexToken();
    _token = nextToken;
    await _persistToken(nextToken);
    notifyListeners();
    return nextToken;
  }

  /// 启动本地回环 MCP Server。
  Future<void> start() async {
    final server = _server;
    if (server == null) {
      _controllerError = 'MCP 服务尚未初始化';
      notifyListeners();
      return;
    }
    _controllerError = null;
    try {
      await server.start();
      unawaited(_ensureWordSegmenter());
    } on Object catch (error) {
      _controllerError = error.toString();
      notifyListeners();
      rethrow;
    }
  }

  /// 停止本地回环 MCP Server。
  Future<void> stop() async {
    final server = _server;
    if (server == null) {
      return;
    }
    await server.stop();
  }

  /// 重启本地回环 MCP Server。
  Future<void> restart() async {
    final server = _server;
    if (server == null) {
      return;
    }
    _controllerError = null;
    try {
      await server.restart();
    } on Object catch (error) {
      _controllerError = error.toString();
      notifyListeners();
      rethrow;
    }
  }

  /// 自动探测桌面端 `inkpaper-mcp.exe` 绝对路径。
  String resolveStdioBridgePath() {
    if (PlatformCapabilities.isWindows) {
      try {
        return path.join(
          File(Platform.resolvedExecutable).parent.path,
          'inkpaper-mcp.exe',
        );
      } on Object catch (error) {
        debugPrint('⚠️ 解析 inkpaper-mcp.exe 路径失败: $error');
      }
    }
    return 'inkpaper-mcp.exe';
  }

  /// 生成 Streamable HTTP 客户端配置片段（Cursor / Antigravity 等）。
  String buildHttpClientSnippet() =>
      McpServerService.buildHttpClientConfigSnippet(
        port: boundPort ?? _config.port,
        token: _token,
      );

  /// 生成 stdio 桥接器配置片段（Claude Desktop 等）。
  String buildStdioBridgeSnippet({String? bridgePath}) {
    final resolvedPath = (bridgePath == null || bridgePath.trim().isEmpty)
        ? resolveStdioBridgePath()
        : bridgePath;
    return McpServerService.buildStdioBridgeConfigSnippet(
      port: boundPort ?? _config.port,
      token: _token,
      bridgePath: resolvedPath,
    );
  }

  /// 检查目标客户端 MCP 配置文件状态。
  McpClientConfigStatus inspectClientConfig(McpClientTarget target) =>
      _clientConfigWriter.inspect(target);

  /// 预览写入目标客户端后的完整配置 JSON。
  String previewClientConfig(McpClientTarget target) =>
      _clientConfigWriter.previewMergedJson(
        target: target,
        port: boundPort ?? _config.port,
        token: _token,
        bridgePath: resolveStdioBridgePath(),
      );

  /// 将当前 MCP 配置安全合并写入目标客户端配置文件。
  Future<({String configPath, String? backupPath})> applyClientConfig(
    McpClientTarget target,
  ) =>
      _clientConfigWriter.applyConfig(
        target: target,
        port: boundPort ?? _config.port,
        token: _token,
        bridgePath: resolveStdioBridgePath(),
      );

  /// 自检本地 MCP Server 的 `/health` 与 `/mcp` `tools/list` 连通性。
  Future<McpConnectionTestResult> testConnection() async {
    final port = boundPort;
    if (!isRunning || port == null) {
      return McpConnectionTestResult(
        ok: false,
        port: boundPort ?? _config.port,
        allowWrite: _config.allowWrite,
        message: 'MCP 服务未运行',
      );
    }

    const timeout = Duration(seconds: 5);
    final stopwatch = Stopwatch()..start();
    final client = HttpClient()..connectionTimeout = timeout;

    try {
      // 1. GET /health
      final healthReq = await client
          .getUrl(Uri.parse('http://127.0.0.1:$port/health'))
          .timeout(timeout);
      final healthResp = await healthReq.close().timeout(timeout);
      final healthBody =
          await utf8.decoder.bind(healthResp).join().timeout(timeout);
      if (healthResp.statusCode != HttpStatus.ok) {
        return McpConnectionTestResult(
          ok: false,
          port: port,
          allowWrite: _config.allowWrite,
          latencyMs: stopwatch.elapsedMilliseconds,
          message: '健康检查失败（HTTP ${healthResp.statusCode}）',
        );
      }

      var locked = false;
      final healthDecoded = jsonDecode(healthBody);
      if (healthDecoded is Map) {
        locked = healthDecoded['locked'] == true;
      }

      // 2. POST /mcp tools/list
      final mcpReq = await client
          .postUrl(Uri.parse('http://127.0.0.1:$port/mcp'))
          .timeout(timeout);
      mcpReq.headers.set(HttpHeaders.authorizationHeader, 'Bearer $_token');
      mcpReq.headers.contentType = ContentType.json;
      final rpcPayload = utf8.encode(
        jsonEncode(<String, dynamic>{
          'jsonrpc': '2.0',
          'id': 1,
          'method': 'tools/list',
          'params': const <String, dynamic>{},
        }),
      );
      mcpReq.add(rpcPayload);
      final mcpResp = await mcpReq.close().timeout(timeout);
      final mcpBody = await utf8.decoder.bind(mcpResp).join().timeout(timeout);
      final latencyMs = stopwatch.elapsedMilliseconds;

      if (mcpResp.statusCode != HttpStatus.ok) {
        return McpConnectionTestResult(
          ok: false,
          port: port,
          locked: locked,
          allowWrite: _config.allowWrite,
          latencyMs: latencyMs,
          message: 'MCP 接口响应异常（HTTP ${mcpResp.statusCode}）',
        );
      }

      final mcpDecoded = jsonDecode(mcpBody);
      var toolCount = 0;
      if (mcpDecoded is Map) {
        final error = mcpDecoded['error'];
        if (error is Map) {
          final errMsg = error['message']?.toString() ?? '未知错误';
          return McpConnectionTestResult(
            ok: false,
            port: port,
            locked: locked,
            allowWrite: _config.allowWrite,
            latencyMs: latencyMs,
            message: 'MCP 返回错误：$errMsg',
          );
        }
        final result = mcpDecoded['result'];
        if (result is Map && result['tools'] is List) {
          toolCount = (result['tools'] as List).length;
        }
      }

      final statusText = locked ? '连接正常（当前应用已锁定）' : '连接正常';
      return McpConnectionTestResult(
        ok: true,
        port: port,
        locked: locked,
        allowWrite: _config.allowWrite,
        toolCount: toolCount,
        latencyMs: latencyMs,
        message: '$statusText · $toolCount 个工具 · ${latencyMs}ms',
      );
    } on TimeoutException {
      return McpConnectionTestResult(
        ok: false,
        port: port,
        allowWrite: _config.allowWrite,
        latencyMs: stopwatch.elapsedMilliseconds,
        message: '连接超时（5s）',
      );
    } on Object catch (error) {
      return McpConnectionTestResult(
        ok: false,
        port: port,
        allowWrite: _config.allowWrite,
        latencyMs: stopwatch.elapsedMilliseconds,
        message: '连接失败：$error',
      );
    } finally {
      stopwatch.stop();
      client.close(force: true);
    }
  }

  /// 探测 `skills/inkpaper/SKILL.md` 文件路径，返回第一个存在的路径。
  String? resolveSkillFilePath() {
    final candidates = <String>[];
    try {
      candidates.add(
        path.join(
          File(Platform.resolvedExecutable).parent.path,
          'skills',
          'inkpaper',
          'SKILL.md',
        ),
      );
    } on Object {
      // Ignore executable path errors.
    }
    try {
      candidates.add(
        path.join(
          Directory.current.path,
          'skills',
          'inkpaper',
          'SKILL.md',
        ),
      );
    } on Object {
      // Ignore cwd errors.
    }

    for (final candidate in candidates) {
      try {
        if (File(candidate).existsSync()) {
          return candidate;
        }
      } on Object {
        continue;
      }
    }
    return null;
  }

  /// 读取 `SKILL.md` 全文；若本地文件不存在或读取失败，返回内置精简版。
  Future<String> loadSkillMarkdown() async {
    final skillPath = resolveSkillFilePath();
    if (skillPath != null) {
      try {
        final content = await File(skillPath).readAsString();
        if (content.trim().isNotEmpty) {
          return content;
        }
      } on Object catch (error) {
        debugPrint('⚠️ 读取 SKILL.md 失败，回退内置版本: $error');
      }
    }
    return _fallbackSkillMarkdown;
  }

  Future<ChineseWordSegmenter?> _ensureWordSegmenter() {
    final existing = _wordSegmenter;
    if (existing != null) {
      return Future<ChineseWordSegmenter?>.value(existing);
    }
    final inFlight = _segmenterLoadFuture;
    if (inFlight != null) {
      return inFlight;
    }
    final future = _loadWordSegmenter();
    _segmenterLoadFuture = future;
    return future;
  }

  Future<ChineseWordSegmenter?> _loadWordSegmenter() async {
    try {
      final data = await rootBundle.load(chineseDictionaryAsset);
      final bytes = data.buffer.asUint8List(
        data.offsetInBytes,
        data.lengthInBytes,
      );
      _dictionaryBytes = bytes;
      final segmenter = ChineseWordSegmenter(bytes);
      _wordSegmenter = segmenter;
      return segmenter;
    } on Object catch (error) {
      debugPrint('⚠️ 加载中文分词词典失败，回退默认二元切分: $error');
      return null;
    } finally {
      _segmenterLoadFuture = null;
    }
  }

  Iterable<String> _tokenizeWithJieba(String text) {
    final segmenter = _wordSegmenter;
    if (segmenter == null) {
      unawaited(_ensureWordSegmenter());
      return const <String>[];
    }
    return <String>[
      for (final (start, end) in segmenter.words(text))
        text.substring(start, end),
    ];
  }

  void _notifyWrite(String body) {
    if (!_config.notifyOnWrite || !PlatformCapabilities.isDesktop) {
      return;
    }
    try {
      unawaited(
        DesktopNotificationService.instance
            .show(title: '小纸 MCP', body: body)
            .catchError((Object _) => null),
      );
    } on Object {
      // Never let notification errors affect MCP write operations.
    }
  }

  /// 应用退出时调用，确保监听端口被安全释放。
  Future<void> shutdown() async {
    await stop();
  }

  void _onServerChanged() {
    _syncTrayMcpStatus();
    notifyListeners();
  }

  void _syncTrayMcpStatus() {
    if (!PlatformCapabilities.isWindows) {
      return;
    }
    unawaited(
      DesktopTrayService.instance
          .updateMcpStatus(running: isRunning, port: boundPort)
          .catchError((Object _) {}),
    );
  }

  void _detachServer() {
    final previous = _server;
    if (previous != null) {
      previous.removeListener(_onServerChanged);
      previous.dispose();
      _server = null;
    }
  }

  @override
  void dispose() {
    _detachServer();
    super.dispose();
  }

  Future<McpConfig> _loadConfig() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(configPrefsKey);
      if (raw == null || raw.trim().isEmpty) {
        return const McpConfig();
      }
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        return McpConfig.fromJson(Map<String, dynamic>.from(decoded));
      }
    } on Object catch (error) {
      debugPrint('⚠️ 读取 MCP 配置失败，使用默认值: $error');
    }
    return const McpConfig();
  }

  Future<void> _saveConfig(McpConfig config) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(configPrefsKey, jsonEncode(config.toJson()));
    } on Object catch (error) {
      debugPrint('⚠️ 保存 MCP 配置失败: $error');
    }
  }

  Future<String> _loadOrCreateToken() async {
    try {
      final stored = await _secureStorage.read(key: tokenSecureKey);
      if (stored != null && stored.trim().isNotEmpty) {
        return stored.trim();
      }
    } on Object catch (error) {
      debugPrint('⚠️ 读取 SecureStorage MCP Token 失败，尝试降级读取: $error');
    }

    try {
      final prefs = await SharedPreferences.getInstance();
      final fallback = prefs.getString(_tokenFallbackPrefsKey);
      if (fallback != null && fallback.trim().isNotEmpty) {
        return fallback.trim();
      }
    } on Object catch (error) {
      debugPrint('⚠️ 降级读取 MCP Token 失败: $error');
    }

    final generated = _generateRandomHexToken();
    await _persistToken(generated);
    return generated;
  }

  Future<void> _persistToken(String token) async {
    try {
      await _secureStorage.write(key: tokenSecureKey, value: token);
      return;
    } on Object catch (error) {
      debugPrint(
        '⚠️ 写入 SecureStorage MCP Token 失败，降级写入 SharedPreferences: $error',
      );
    }

    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_tokenFallbackPrefsKey, token);
    } on Object catch (error) {
      debugPrint('⚠️ 降级写入 MCP Token 失败（仅保留在内存）: $error');
    }
  }

  static String _generateRandomHexToken({int byteLength = 32}) {
    final random = Random.secure();
    final buffer = StringBuffer();
    for (var i = 0; i < byteLength; i++) {
      buffer.write(random.nextInt(256).toRadixString(16).padLeft(2, '0'));
    }
    return buffer.toString();
  }
}

class _AppNoteDataSource extends McpNoteDataSource {
  _AppNoteDataSource({
    required AppProvider appProvider,
    required DatabaseService databaseService,
    required McpActiveContextProvider activeContextProvider,
    required void Function(String body) onWriteNotify,
  })  : _appProvider = appProvider,
        _databaseService = databaseService,
        _activeContextProvider = activeContextProvider,
        _onWriteNotify = onWriteNotify;

  final AppProvider _appProvider;
  final DatabaseService _databaseService;
  final McpActiveContextProvider _activeContextProvider;
  final void Function(String body) _onWriteNotify;

  static const Set<String> _imageExtensions = <String>{
    '.png',
    '.jpg',
    '.jpeg',
    '.gif',
    '.webp',
    '.bmp',
    '.heic',
    '.heif',
    '.tif',
    '.tiff',
  };
  static final RegExp _markdownImageRegex =
      RegExp(r'!\[[^\]]*\]\(([^)\s]+)(?:\s+"[^"]*")?\)');

  @override
  Future<List<Note>> listNotes() => _databaseService.getNotes();

  @override
  Future<Note?> getNoteById(String id) => _databaseService.getNoteById(id);

  @override
  Future<McpActiveContext?> getActiveContext() => _activeContextProvider();

  @override
  Future<McpNoteImageData?> loadNoteImage(
    Note note,
    int attachmentIndex,
  ) async {
    final imagePaths = _extractLocalImagePaths(note);
    if (attachmentIndex < 0 || attachmentIndex >= imagePaths.length) {
      return null;
    }

    final filePath = imagePaths[attachmentIndex];
    final file = File(filePath);
    if (!file.existsSync()) {
      return null;
    }

    final Uint8List rawBytes;
    try {
      rawBytes = await file.readAsBytes();
    } on Object {
      return null;
    }

    final encoded = await Isolate.run(
      () => _decodeAndResizeToJpeg(rawBytes),
    );
    if (encoded == null) {
      return null;
    }

    return McpNoteImageData(
      base64Data: base64Encode(encoded.bytes),
      mimeType: 'image/jpeg',
      filename: path.basename(filePath),
      width: encoded.width,
      height: encoded.height,
      sizeBytes: encoded.bytes.length,
    );
  }

  @override
  Future<bool> linkNotes(String fromNoteId, String toNoteId) async {
    final success = await LocalReferenceService.instance
        .createReference(fromNoteId, toNoteId);
    if (success) {
      _onWriteNotify('外部 AI 已建立一条笔记双链');
    }
    return success;
  }

  static List<String> _extractLocalImagePaths(Note note) {
    final result = <String>[];
    final seen = <String>{};

    void addCandidate(String? raw, {bool mimeIsImage = false}) {
      final normalized = _normalizeLocalPath(raw);
      if (normalized == null) {
        return;
      }
      final ext = path.extension(normalized).toLowerCase();
      if (!mimeIsImage && !_imageExtensions.contains(ext)) {
        return;
      }
      if (seen.add(normalized)) {
        result.add(normalized);
      }
    }

    for (final resource in note.resourceList) {
      final mime = (resource['type'] ?? resource['mimeType'] ?? '')
          .toString()
          .toLowerCase();
      final mimeIsImage = mime.startsWith('image/');
      final candidate = (resource['localPath'] ??
              resource['path'] ??
              resource['filePath'] ??
              resource['externalLink'])
          ?.toString();
      addCandidate(candidate, mimeIsImage: mimeIsImage);
    }

    for (final match in _markdownImageRegex.allMatches(note.content)) {
      final rawUrl = match.group(1)?.trim();
      addCandidate(rawUrl);
    }

    return result;
  }

  static String? _normalizeLocalPath(String? raw) {
    if (raw == null) {
      return null;
    }
    var trimmed = raw.trim();
    if (trimmed.isEmpty) {
      return null;
    }
    final lower = trimmed.toLowerCase();
    if (lower.startsWith('http://') || lower.startsWith('https://')) {
      return null;
    }
    if (lower.startsWith('file://')) {
      try {
        trimmed = Uri.parse(trimmed).toFilePath();
      } on Object {
        return null;
      }
    }
    return trimmed;
  }

  static ({Uint8List bytes, int width, int height})? _decodeAndResizeToJpeg(
    Uint8List rawBytes,
  ) {
    final decoded = img.decodeImage(rawBytes);
    if (decoded == null) {
      return null;
    }
    final maxSide = max(decoded.width, decoded.height);
    final img.Image resized;
    if (maxSide > 1600) {
      if (decoded.width >= decoded.height) {
        resized = img.copyResize(decoded, width: 1600);
      } else {
        resized = img.copyResize(decoded, height: 1600);
      }
    } else {
      resized = decoded;
    }
    final jpgBytes = img.encodeJpg(resized, quality: 82);
    return (
      bytes: jpgBytes,
      width: resized.width,
      height: resized.height,
    );
  }

  @override
  Future<Note> createNote({
    required String content,
    bool isPinned = false,
    DateTime? reminderTime,
    List<String> relatedNoteIds = const <String>[],
  }) async {
    var created = await _appProvider.createNote(content);

    if (reminderTime != null) {
      final reminderSaved =
          await _appProvider.setNoteReminder(created.id, reminderTime);
      if (reminderSaved) {
        created = created.copyWith(reminderTime: reminderTime);
      }
    }

    if (isPinned) {
      final pinned = await _appProvider.togglePinStatus(created);
      if (pinned) {
        created = created.copyWith(isPinned: true);
      }
    }

    for (final targetId in relatedNoteIds) {
      final trimmed = targetId.trim();
      if (trimmed.isEmpty || trimmed == created.id) {
        continue;
      }
      await LocalReferenceService.instance.createReference(created.id, trimmed);
    }

    final result = (await _databaseService.getNoteById(created.id)) ?? created;
    _onWriteNotify('外部 AI 已新建一条笔记');
    return result;
  }

  @override
  Future<Note> updateNoteContent(Note note, String newContent) async {
    await NoteEditHistoryService.instance.addSnapshot(
      noteId: note.id,
      content: note.content,
    );
    await NoteActionsService.updateContent(_appProvider, note, newContent);
    final updated = (await _databaseService.getNoteById(note.id)) ??
        note.copyWith(content: newContent, updatedAt: DateTime.now());
    _onWriteNotify('外部 AI 已更新笔记（已自动保存编辑历史）');
    return updated;
  }
}

class _AppCognitiveMapDataSource implements McpCognitiveMapDataSource {
  _AppCognitiveMapDataSource({
    required DatabaseService databaseService,
    required CognitiveMapSnapshotStore snapshotStore,
    required Future<ChineseWordSegmenter?> Function() ensureWordSegmenter,
    required Uint8List? Function() dictionaryBytesProvider,
  })  : _databaseService = databaseService,
        _snapshotStore = snapshotStore,
        _ensureWordSegmenter = ensureWordSegmenter,
        _dictionaryBytesProvider = dictionaryBytesProvider;

  final DatabaseService _databaseService;
  final CognitiveMapSnapshotStore _snapshotStore;
  final Future<ChineseWordSegmenter?> Function() _ensureWordSegmenter;
  final Uint8List? Function() _dictionaryBytesProvider;
  Future<CognitiveMapData?>? _inFlightRebuild;

  @override
  Future<CognitiveMapData?> loadMapData({bool rebuildIfMissing = true}) async {
    final snapshot = await _snapshotStore.load(
      algorithmVersion: CognitiveMapRepository.defaultAlgorithmVersion,
    );
    if (snapshot != null) {
      return snapshot.data;
    }
    if (!rebuildIfMissing) {
      return null;
    }

    final inFlight = _inFlightRebuild;
    if (inFlight != null) {
      return inFlight;
    }

    final future = _rebuildAndSaveSnapshot();
    _inFlightRebuild = future;
    try {
      return await future;
    } finally {
      if (identical(_inFlightRebuild, future)) {
        _inFlightRebuild = null;
      }
    }
  }

  Future<CognitiveMapData?> _rebuildAndSaveSnapshot() async {
    final allNotes = await _databaseService.getNotes();
    final visibleNotes = allNotes
        .where(
          (note) =>
              note.deletedAt == null &&
              note.rowStatus != 'DELETED' &&
              note.rowStatus != 'ARCHIVED',
        )
        .toList(growable: false);
    final mapNotes = visibleNotes
        .map(
          (note) => CognitiveMapNote(
            id: note.id,
            content: note.content,
            createdAtIso: note.createdAt.toIso8601String(),
            tags: note.tags,
          ),
        )
        .toList(growable: false);
    if (mapNotes.isEmpty) {
      return CognitiveMapData(
        points: const <CognitiveMapPoint>[],
        themes: const <CognitiveMapTheme>[],
      );
    }

    await _ensureWordSegmenter();
    final dictBytes = _dictionaryBytesProvider();
    final mapData = await Isolate.run(() {
      final seg = dictBytes == null ? null : ChineseWordSegmenter(dictBytes);
      return buildCognitiveMap(
        mapNotes,
        wordBoundaries: seg?.boundaries,
      );
    });
    final entries = <String>[
      for (final note in mapNotes)
        '${note.id}:${_stableHash('${note.createdAtIso}\u0000${note.tags.join('\u0001')}\u0000${note.content}')}',
    ];
    final builtSnapshot = CognitiveMapSnapshot(
      algorithmVersion: CognitiveMapRepository.defaultAlgorithmVersion,
      generatedAt: DateTime.now().toUtc(),
      fingerprint: _stableHash(entries.join('\n')),
      entries: entries,
      data: mapData,
    );
    try {
      await _snapshotStore.save(builtSnapshot);
    } on Object catch (error) {
      debugPrint('⚠️ 保存重建的认知地图快照失败: $error');
    }
    return mapData;
  }

  static String _stableHash(String value) {
    var fnv = 0x811c9dc5;
    var djb = 0x1505;
    for (final unit in value.codeUnits) {
      fnv = ((fnv ^ unit) * 0x01000193) & 0xffffffff;
      djb = ((djb * 33) + unit) & 0xffffffff;
    }
    final left = fnv.toRadixString(16).padLeft(8, '0');
    final right = djb.toRadixString(16).padLeft(8, '0');
    return '$left$right';
  }

  @override
  Future<Map<String, Note>> loadNotesByIds(Iterable<String> ids) async {
    final list = ids.toList(growable: false);
    if (list.isEmpty) {
      return const <String, Note>{};
    }
    final notes = await _databaseService.getNotesByIds(list);
    return <String, Note>{
      for (final note in notes) note.id: note,
    };
  }

  @override
  Future<List<Note>> listAllNotes() => _databaseService.getNotes();
}

class _AppInsightDataSource implements McpInsightDataSource {
  _AppInsightDataSource({
    required DatabaseService databaseService,
    required CognitiveMapSnapshotStore snapshotStore,
    required InsightLensStore lensStore,
    required InsightHistoryService historyService,
    required void Function(String body) onWriteNotify,
  })  : _databaseService = databaseService,
        _snapshotStore = snapshotStore,
        _lensStore = lensStore,
        _historyService = historyService,
        _onWriteNotify = onWriteNotify;

  final DatabaseService _databaseService;
  final CognitiveMapSnapshotStore _snapshotStore;
  final InsightLensStore _lensStore;
  final InsightHistoryService _historyService;
  final void Function(String body) _onWriteNotify;

  @override
  Future<List<InsightLens>> listLenses() => _lensStore.load();

  @override
  Future<List<Note>> listAllNotes() => _databaseService.getNotes();

  @override
  Future<Set<String>?> getThemeNoteIds(String themeId) async {
    final snapshot = await _snapshotStore.load(
      algorithmVersion: CognitiveMapRepository.defaultAlgorithmVersion,
    );
    if (snapshot == null) {
      return null;
    }

    if (themeId == ungroupedThemeId) {
      return <String>{
        for (final point in snapshot.data.points)
          if (!point.isGrouped) point.noteId,
      };
    }

    final themeExists = snapshot.data.themes.any((t) => t.id == themeId);
    if (!themeExists) {
      return null;
    }

    return <String>{
      for (final point in snapshot.data.points)
        if (point.themeId == themeId) point.noteId,
    };
  }

  @override
  Future<List<InsightReportEntry>> listHistory({
    String? lensId,
    int limit = 10,
  }) async {
    final normalizedLensId = lensId?.trim();
    if (normalizedLensId == null || normalizedLensId.isEmpty) {
      return _historyService.list(limit: limit);
    }

    final entries = await _historyService.list();
    return entries
        .where((entry) => entry.lensId == normalizedLensId)
        .take(limit)
        .toList(growable: false);
  }

  @override
  Future<int?> saveReport({
    required String lensId,
    required String lensName,
    required String scopeLabel,
    required int noteCount,
    required String content,
    String title = '',
    String summary = '',
    String reasoning = '',
    List<String> sourceIds = const <String>[],
  }) async {
    final savedId = await _historyService.save(
      lensId: lensId,
      lensName: lensName,
      scopeLabel: scopeLabel,
      noteCount: noteCount,
      content: content,
      title: title,
      summary: summary,
      reasoning: reasoning,
      sourceIds: sourceIds,
    );
    if (savedId != null) {
      _onWriteNotify('外部 AI 已保存一份洞察报告');
    }
    return savedId;
  }
}
