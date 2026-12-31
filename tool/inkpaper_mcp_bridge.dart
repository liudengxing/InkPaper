import 'dart:async';
import 'dart:convert';
import 'dart:io';

const String _defaultUrl = 'http://127.0.0.1:27123/mcp';
const String _envUrlKey = 'INKPAPER_MCP_URL';
const String _envTokenKey = 'INKPAPER_MCP_TOKEN';
const Duration _connectTimeout = Duration(seconds: 5);
const Duration _requestTimeout = Duration(seconds: 60);

class _BridgeConfig {
  const _BridgeConfig({
    required this.uri,
    required this.token,
    this.showHelp = false,
  });

  final Uri uri;
  final String token;
  final bool showHelp;
}

Future<void> main(List<String> args) async {
  final _BridgeConfig config;
  try {
    config = _parseConfig(args, Platform.environment);
  } on FormatException catch (e) {
    stderr.writeln('[inkpaper-mcp-bridge] 参数错误: ${e.message}');
    _printUsage(stderr);
    exitCode = 2;
    return;
  }

  if (config.showHelp) {
    _printUsage(stdout);
    return;
  }

  final client = HttpClient()..connectionTimeout = _connectTimeout;

  try {
    final lines = stdin.transform(utf8.decoder).transform(const LineSplitter());
    await for (final rawLine in lines) {
      final line = rawLine.trim();
      if (line.isEmpty) {
        continue;
      }
      await _handleMessage(client, config, line);
    }
  } finally {
    client.close(force: true);
  }
}

_BridgeConfig _parseConfig(List<String> args, Map<String, String> env) {
  String? cliUrl;
  String? cliToken;
  var showHelp = false;

  for (var i = 0; i < args.length; i++) {
    final arg = args[i];
    if (arg == '--help' || arg == '-h') {
      showHelp = true;
    } else if (arg == '--url') {
      if (i + 1 >= args.length) {
        throw const FormatException('--url 缺少参数值');
      }
      cliUrl = args[++i];
    } else if (arg.startsWith('--url=')) {
      cliUrl = arg.substring('--url='.length);
    } else if (arg == '--token') {
      if (i + 1 >= args.length) {
        throw const FormatException('--token 缺少参数值');
      }
      cliToken = args[++i];
    } else if (arg.startsWith('--token=')) {
      cliToken = arg.substring('--token='.length);
    } else {
      throw FormatException('未知参数: $arg');
    }
  }

  final rawUrl = (cliUrl?.trim().isNotEmpty ?? false)
      ? cliUrl!.trim()
      : (env[_envUrlKey]?.trim().isNotEmpty ?? false)
          ? env[_envUrlKey]!.trim()
          : _defaultUrl;

  final Uri uri;
  try {
    uri = Uri.parse(rawUrl);
  } on FormatException {
    throw FormatException('无效的 MCP 服务地址: $rawUrl');
  }
  if (!uri.hasScheme || (uri.scheme != 'http' && uri.scheme != 'https')) {
    throw FormatException('MCP 服务地址必须使用 http 或 https 协议: $rawUrl');
  }

  final token = cliToken ?? env[_envTokenKey] ?? '';

  return _BridgeConfig(
    uri: uri,
    token: token.trim(),
    showHelp: showHelp,
  );
}

Future<void> _handleMessage(
  HttpClient client,
  _BridgeConfig config,
  String line,
) async {
  dynamic decoded;
  try {
    decoded = jsonDecode(line);
  } on FormatException catch (e) {
    stderr.writeln('[inkpaper-mcp-bridge] JSON 解析失败: ${e.message}');
    await _writeJsonLine(
      jsonEncode({
        'jsonrpc': '2.0',
        'id': null,
        'error': {
          'code': -32700,
          'message': 'Invalid JSON: ${e.message}',
        },
      }),
    );
    return;
  }

  final isObject = decoded is Map<String, dynamic>;
  final isNotification = isObject && !decoded.containsKey('id');
  final requestId = isObject ? decoded['id'] : null;

  try {
    final request = await client.postUrl(config.uri).timeout(_connectTimeout);
    request.headers.set(HttpHeaders.contentTypeHeader, 'application/json');
    request.headers.set(HttpHeaders.acceptHeader, 'application/json');
    if (config.token.isNotEmpty) {
      request.headers.set(
        HttpHeaders.authorizationHeader,
        'Bearer ${config.token}',
      );
    }

    final bodyBytes = utf8.encode(line);
    request.contentLength = bodyBytes.length;
    request.add(bodyBytes);

    final response = await request.close().timeout(_requestTimeout);
    final responseBody =
        await response.transform(utf8.decoder).join().timeout(_requestTimeout);
    final statusCode = response.statusCode;

    if (statusCode < 200 || statusCode >= 300) {
      stderr.writeln(
        '[inkpaper-mcp-bridge] HTTP $statusCode: '
        '${responseBody.trim().isEmpty ? '(empty body)' : responseBody.trim()}',
      );
      if (!isNotification) {
        final detail = statusCode == HttpStatus.unauthorized
            ? '认证失败（HTTP 401），请检查 Bearer Token 是否正确。'
            : '小纸 MCP 服务返回异常（HTTP $statusCode），请确认小纸桌面端已启动并开启 MCP 服务。';
        await _writeErrorResponse(requestId, detail);
      }
      return;
    }

    final trimmed = responseBody.trim();
    if (isNotification &&
        (statusCode == HttpStatus.accepted || trimmed.isEmpty)) {
      return;
    }
    if (trimmed.isEmpty) {
      if (!isNotification) {
        await _writeErrorResponse(
          requestId,
          '小纸 MCP 服务返回了空响应，请确认小纸桌面端 MCP 服务运行正常。',
        );
      }
      return;
    }

    await _writeJsonLine(_toSingleLine(trimmed));
  } on SocketException catch (e) {
    stderr.writeln(
      '[inkpaper-mcp-bridge] 无法连接 ${config.uri}: ${e.message}',
    );
    if (!isNotification) {
      await _writeErrorResponse(
        requestId,
        '无法连接到小纸 MCP 服务（${config.uri}），请启动小纸桌面端并在「实验室 → MCP」中开启服务。',
      );
    }
  } on HttpException catch (e) {
    stderr.writeln(
      '[inkpaper-mcp-bridge] HTTP 异常 (${config.uri}): ${e.message}',
    );
    if (!isNotification) {
      await _writeErrorResponse(
        requestId,
        '与小纸 MCP 服务通信失败（${e.message}），请确认小纸桌面端已启动并开启 MCP 服务。',
      );
    }
  } on TimeoutException catch (e) {
    stderr.writeln(
      '[inkpaper-mcp-bridge] 请求超时 (${config.uri}): ${e.message ?? e}',
    );
    if (!isNotification) {
      await _writeErrorResponse(
        requestId,
        '连接小纸 MCP 服务超时（${config.uri}），请确认小纸桌面端已启动并开启 MCP 服务。',
      );
    }
  } on Exception catch (e) {
    stderr.writeln('[inkpaper-mcp-bridge] 转发异常: $e');
    if (!isNotification) {
      await _writeErrorResponse(
        requestId,
        '转发请求至小纸 MCP 服务失败，请启动小纸桌面端并开启 MCP 服务（详情: $e）。',
      );
    }
  }
}

String _toSingleLine(String text) {
  if (!text.contains('\n') && !text.contains('\r')) {
    return text;
  }
  try {
    return jsonEncode(jsonDecode(text));
  } on FormatException {
    return text.replaceAll(RegExp(r'[\r\n]+'), ' ');
  }
}

Future<void> _writeErrorResponse(Object? id, String message) async {
  await _writeJsonLine(
    jsonEncode({
      'jsonrpc': '2.0',
      'id': id,
      'error': {
        'code': -32000,
        'message': message,
      },
    }),
  );
}

Future<void> _writeJsonLine(String line) async {
  stdout.writeln(line);
  await stdout.flush();
}

void _printUsage(IOSink sink) {
  sink.writeln('''
InkPaper MCP stdio ↔ Streamable HTTP 桥接器

用法:
  inkpaper-mcp [选项]

选项:
  --url <url>      小纸 MCP Streamable HTTP 端点地址
                   优先级高于环境变量 $_envUrlKey
                   默认值: $_defaultUrl
  --token <token>  Bearer 访问令牌
                   优先级高于环境变量 $_envTokenKey
  -h, --help       显示此帮助信息
''');
}
