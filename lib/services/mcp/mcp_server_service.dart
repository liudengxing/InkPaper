import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:inkpaper/models/mcp_config.dart';
import 'package:inkpaper/services/mcp/mcp_protocol.dart';
import 'package:inkpaper/services/mcp/mcp_tool_registry.dart';

/// 本地回环 Streamable HTTP MCP Server 生命周期与安全网关服务。
class McpServerService extends ChangeNotifier {
  McpServerService({
    required this.registry,
    required this.configProvider,
    required this.tokenProvider,
    required this.isAppLockedProvider,
    this.serverVersion = '1.2.0',
    int? maxRequestBodyBytes,
  }) : _maxRequestBodyBytes =
            maxRequestBodyBytes ?? McpServerService.maxRequestBodyBytes;

  /// 默认单次 HTTP 请求体上限（2 MB）。
  static const int maxRequestBodyBytes = 2 * 1024 * 1024;

  final McpToolRegistry registry;
  final McpConfig Function() configProvider;
  final String Function() tokenProvider;
  final bool Function() isAppLockedProvider;
  final String serverVersion;
  final int _maxRequestBodyBytes;

  HttpServer? _server;
  String? _lastError;

  bool get isRunning => _server != null;
  int? get boundPort => _server?.port;
  String? get lastError => _lastError;

  /// 启动本地回环 HTTP 服务（重复调用幂等）。
  Future<void> start({int? portOverride}) async {
    if (_server != null) {
      return;
    }

    final targetPort = portOverride ?? configProvider().port;
    try {
      final server = await HttpServer.bind(
        InternetAddress.loopbackIPv4,
        targetPort,
      );
      _server = server;
      _lastError = null;
      unawaited(
        server.forEach(_handleHttpRequest).catchError((Object error) {
          _lastError = error.toString();
          notifyListeners();
        }),
      );
      notifyListeners();
    } on SocketException catch (error) {
      final text = error.toString().toLowerCase();
      if (text.contains('10048') ||
          text.contains('address already in use') ||
          text.contains('only one usage of each socket address')) {
        _lastError = '端口 $targetPort 已被占用，请更换端口后重试';
      } else {
        _lastError = error.toString();
      }
      notifyListeners();
      rethrow;
    } on Object catch (error) {
      _lastError = error.toString();
      notifyListeners();
      rethrow;
    }
  }

  /// 安全停止 HTTP 服务。
  Future<void> stop() async {
    final server = _server;
    if (server == null) {
      return;
    }
    _server = null;
    await server.close(force: true);
    notifyListeners();
  }

  /// 重启 HTTP 服务。
  Future<void> restart({int? portOverride}) async {
    await stop();
    await start(portOverride: portOverride);
  }

  @override
  void dispose() {
    final server = _server;
    _server = null;
    if (server != null) {
      unawaited(server.close(force: true));
    }
    super.dispose();
  }

  /// 生成 Streamable HTTP 客户端配置 JSON 片段（Cursor / Antigravity 等）。
  static String buildHttpClientConfigSnippet({
    required int port,
    required String token,
  }) {
    final payload = <String, dynamic>{
      'mcpServers': <String, dynamic>{
        'inkpaper': <String, dynamic>{
          'url': 'http://127.0.0.1:$port/mcp',
          'headers': <String, dynamic>{
            'Authorization': 'Bearer $token',
          },
        },
      },
    };
    return const JsonEncoder.withIndent('  ').convert(payload);
  }

  /// 生成 stdio 桥接器配置 JSON 片段（Claude Desktop 等）。
  static String buildStdioBridgeConfigSnippet({
    required int port,
    required String token,
    String bridgePath = 'inkpaper-mcp.exe',
  }) {
    final payload = <String, dynamic>{
      'mcpServers': <String, dynamic>{
        'inkpaper': <String, dynamic>{
          'command': bridgePath,
          'env': <String, dynamic>{
            'INKPAPER_MCP_URL': 'http://127.0.0.1:$port/mcp',
            'INKPAPER_MCP_TOKEN': token,
          },
        },
      },
    };
    return const JsonEncoder.withIndent('  ').convert(payload);
  }

  Future<void> _handleHttpRequest(HttpRequest request) async {
    try {
      final path = request.uri.path;
      final method = request.method.toUpperCase();

      if (path == '/health') {
        if (method != 'GET') {
          await _writePlain(
            request.response,
            HttpStatus.methodNotAllowed,
            'Method Not Allowed',
          );
          return;
        }
        await _writeJson(
          request.response,
          HttpStatus.ok,
          <String, dynamic>{
            'status': 'ok',
            'locked': isAppLockedProvider(),
            'version': serverVersion,
          },
        );
        return;
      }

      if (path != '/mcp') {
        await _writePlain(request.response, HttpStatus.notFound, 'Not Found');
        return;
      }

      if (method != 'POST' && method != 'DELETE') {
        await _writePlain(
          request.response,
          HttpStatus.methodNotAllowed,
          'Method Not Allowed',
        );
        return;
      }

      // 1. Origin 校验（防御跨站 / DNS Rebinding）
      final origin = request.headers.value('origin');
      if (!_isAllowedOrigin(origin)) {
        await _writePlain(
          request.response,
          HttpStatus.forbidden,
          'Forbidden Origin',
        );
        return;
      }

      // 2. Bearer Token 校验（常量时间比较）
      if (!_isAuthorized(
        request.headers.value(HttpHeaders.authorizationHeader),
      )) {
        await _writePlain(
          request.response,
          HttpStatus.unauthorized,
          'Unauthorized',
        );
        return;
      }

      // Streamable HTTP 客户端会话关闭请求
      if (method == 'DELETE') {
        request.response.statusCode = HttpStatus.noContent;
        await request.response.close();
        return;
      }

      // 3. 流式读取请求体并限制大小，解析 JSON
      final builder = BytesBuilder(copy: false);
      var totalBytes = 0;
      var payloadTooLarge = false;
      await for (final chunk in request) {
        totalBytes += chunk.length;
        if (totalBytes > _maxRequestBodyBytes) {
          if (!payloadTooLarge) {
            payloadTooLarge = true;
            builder.clear();
          }
          continue;
        }
        if (!payloadTooLarge) {
          builder.add(chunk);
        }
      }
      if (payloadTooLarge) {
        request.response.persistentConnection = false;
        await _writePlain(
          request.response,
          HttpStatus.requestEntityTooLarge,
          'Payload Too Large',
        );
        return;
      }

      final Object? decoded;
      try {
        final rawBody = utf8.decode(builder.takeBytes());
        decoded = jsonDecode(rawBody);
      } on FormatException {
        await _writeJson(
          request.response,
          HttpStatus.ok,
          const McpJsonRpcResponse.error(
            null,
            McpErrorCodes.parseError,
            'Parse error: invalid JSON',
          ).toJson(),
        );
        return;
      }

      if (decoded is! Map) {
        await _writeJson(
          request.response,
          HttpStatus.ok,
          const McpJsonRpcResponse.error(
            null,
            McpErrorCodes.invalidRequest,
            'Invalid Request: expected JSON object',
          ).toJson(),
        );
        return;
      }

      final jsonMap = Map<String, dynamic>.from(decoded);
      final rawId = jsonMap['id'];
      final requestId = (rawId is String || rawId is num) ? rawId : null;

      // 4. 启动锁校验
      if (configProvider().requireUnlocked && isAppLockedProvider()) {
        await _writeJson(
          request.response,
          HttpStatus.ok,
          McpJsonRpcResponse.error(
            requestId,
            McpErrorCodes.appLocked,
            'APP_LOCKED: 小纸当前处于锁定状态，请先解锁桌面端',
          ).toJson(),
        );
        return;
      }

      // 5. 解析并分发 JSON-RPC 请求
      final McpJsonRpcRequest rpcRequest;
      try {
        rpcRequest = McpJsonRpcRequest.fromJson(jsonMap);
      } on McpException catch (error) {
        await _writeJson(
          request.response,
          HttpStatus.ok,
          McpJsonRpcResponse.error(
            requestId,
            error.code,
            error.message,
            data: error.data,
          ).toJson(),
        );
        return;
      }

      final rpcResponse = await registry.handleRequest(rpcRequest);
      if (rpcResponse == null) {
        request.response.statusCode = HttpStatus.accepted;
        await request.response.close();
        return;
      }

      await _writeJson(
        request.response,
        HttpStatus.ok,
        rpcResponse.toJson(),
      );
    } on Object catch (error) {
      _lastError = error.toString();
      try {
        await _writeJson(
          request.response,
          HttpStatus.internalServerError,
          const McpJsonRpcResponse.error(
            null,
            McpErrorCodes.internalError,
            'Internal server error',
          ).toJson(),
        );
      } on Object {
        // Response may already be closed.
      }
    }
  }

  bool _isAuthorized(String? authHeader) {
    final expectedToken = tokenProvider().trim();
    if (expectedToken.isEmpty || authHeader == null) {
      return false;
    }
    const prefix = 'bearer ';
    final trimmed = authHeader.trim();
    if (trimmed.length <= prefix.length ||
        trimmed.substring(0, prefix.length).toLowerCase() != prefix) {
      return false;
    }
    final providedToken = trimmed.substring(prefix.length).trim();
    return _constantTimeEquals(providedToken, expectedToken);
  }

  static bool _isAllowedOrigin(String? origin) {
    if (origin == null) {
      return true;
    }
    final trimmed = origin.trim();
    if (trimmed.isEmpty || trimmed == 'null') {
      return true;
    }
    final uri = Uri.tryParse(trimmed);
    if (uri == null || uri.scheme != 'http') {
      return false;
    }
    final host = uri.host.toLowerCase();
    return host == 'localhost' || host == '127.0.0.1';
  }

  static bool _constantTimeEquals(String a, String b) {
    final bytesA = utf8.encode(a);
    final bytesB = utf8.encode(b);
    if (bytesA.length != bytesB.length) {
      return false;
    }
    var diff = 0;
    for (var i = 0; i < bytesA.length; i++) {
      diff |= bytesA[i] ^ bytesB[i];
    }
    return diff == 0;
  }

  static Future<void> _writeJson(
    HttpResponse response,
    int statusCode,
    Map<String, dynamic> body,
  ) async {
    response.statusCode = statusCode;
    response.headers.set(
      HttpHeaders.contentTypeHeader,
      'application/json; charset=utf-8',
    );
    response.write(jsonEncode(body));
    await response.close();
  }

  static Future<void> _writePlain(
    HttpResponse response,
    int statusCode,
    String body,
  ) async {
    response.statusCode = statusCode;
    response.headers.set(
      HttpHeaders.contentTypeHeader,
      'text/plain; charset=utf-8',
    );
    response.write(body);
    await response.close();
  }
}
