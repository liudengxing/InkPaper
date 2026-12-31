import 'dart:convert';

/// MCP 协议版本号（Streamable HTTP 规范）。
const String mcpProtocolVersion = '2025-03-26';

/// JSON-RPC 2.0 标准错误码及 InkPaper MCP 自定义业务错误码。
abstract final class McpErrorCodes {
  static const int parseError = -32700;
  static const int invalidRequest = -32600;
  static const int methodNotFound = -32601;
  static const int invalidParams = -32602;
  static const int internalError = -32603;

  static const int appLocked = -32001;
  static const int writeDisabled = -32002;
  static const int noteRestricted = -32003;
  static const int notFound = -32004;
}

/// MCP 协议/业务异常。
class McpException implements Exception {
  const McpException({
    required this.code,
    required this.message,
    this.data,
  });

  final int code;
  final String message;
  final Object? data;

  @override
  String toString() => 'McpException($code): $message';
}

/// JSON-RPC 2.0 请求对象。
class McpJsonRpcRequest {
  const McpJsonRpcRequest({
    required this.method,
    this.id,
    this.params = const <String, dynamic>{},
  });

  factory McpJsonRpcRequest.fromJson(Map<String, dynamic> json) {
    final jsonrpc = json['jsonrpc'];
    if (jsonrpc != '2.0') {
      throw const McpException(
        code: McpErrorCodes.invalidRequest,
        message: 'Invalid jsonrpc version; expected "2.0"',
      );
    }

    final method = json['method'];
    if (method is! String || method.isEmpty) {
      throw const McpException(
        code: McpErrorCodes.invalidRequest,
        message: 'Missing or invalid method field',
      );
    }

    final id = json['id'];
    if (id != null && id is! String && id is! num) {
      throw const McpException(
        code: McpErrorCodes.invalidRequest,
        message: 'Invalid id field; expected string, number, or null',
      );
    }

    final rawParams = json['params'];
    final Map<String, dynamic> params;
    if (rawParams == null) {
      params = const <String, dynamic>{};
    } else if (rawParams is Map) {
      params = Map<String, dynamic>.from(rawParams);
    } else {
      throw const McpException(
        code: McpErrorCodes.invalidParams,
        message: 'Invalid params field; expected object',
      );
    }

    return McpJsonRpcRequest(
      id: id,
      method: method,
      params: params,
    );
  }

  final Object? id;
  final String method;
  final Map<String, dynamic> params;

  bool get isNotification => id == null;
}

/// JSON-RPC 2.0 响应对象。
class McpJsonRpcResponse {
  const McpJsonRpcResponse.success(this.id, this.result)
      : errorCode = null,
        errorMessage = null,
        errorData = null;

  const McpJsonRpcResponse.error(
    this.id,
    int code,
    String message, {
    Object? data,
  })  : result = null,
        errorCode = code,
        errorMessage = message,
        errorData = data;

  final Object? id;
  final Object? result;
  final int? errorCode;
  final String? errorMessage;
  final Object? errorData;

  bool get isError => errorCode != null;

  Map<String, dynamic> toJson() {
    if (isError) {
      return <String, dynamic>{
        'jsonrpc': '2.0',
        'id': id,
        'error': <String, dynamic>{
          'code': errorCode,
          'message': errorMessage,
          if (errorData != null) 'data': errorData,
        },
      };
    }
    return <String, dynamic>{
      'jsonrpc': '2.0',
      'id': id,
      'result': result,
    };
  }
}

/// MCP Tool 行为注解。
class McpToolAnnotations {
  const McpToolAnnotations({
    this.readOnlyHint = false,
    this.destructiveHint = false,
    this.idempotentHint = false,
    this.openWorldHint = false,
  });

  final bool readOnlyHint;
  final bool destructiveHint;
  final bool idempotentHint;
  final bool openWorldHint;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'readOnlyHint': readOnlyHint,
        'destructiveHint': destructiveHint,
        'idempotentHint': idempotentHint,
        'openWorldHint': openWorldHint,
      };
}

/// MCP Tool 定义。
class McpToolDefinition {
  const McpToolDefinition({
    required this.name,
    required this.description,
    required this.inputSchema,
    this.annotations = const McpToolAnnotations(),
    this.requiresWrite = false,
  });

  final String name;
  final String description;
  final Map<String, dynamic> inputSchema;
  final McpToolAnnotations annotations;
  final bool requiresWrite;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'name': name,
        'description': description,
        'inputSchema': inputSchema,
        'annotations': annotations.toJson(),
      };
}

/// MCP `tools/call` 标准返回结果。
class McpToolResult {
  const McpToolResult({
    required this.content,
    this.isError = false,
  });

  factory McpToolResult.text(String text, {bool isError = false}) =>
      McpToolResult(
        content: <Map<String, dynamic>>[
          <String, dynamic>{
            'type': 'text',
            'text': text,
          },
        ],
        isError: isError,
      );

  factory McpToolResult.json(Object data, {bool isError = false}) =>
      McpToolResult.text(jsonEncode(data), isError: isError);

  factory McpToolResult.image({
    required String base64Data,
    required String mimeType,
    String? caption,
  }) =>
      McpToolResult(
        content: <Map<String, dynamic>>[
          <String, dynamic>{
            'type': 'image',
            'data': base64Data,
            'mimeType': mimeType,
          },
          if (caption != null && caption.isNotEmpty)
            <String, dynamic>{
              'type': 'text',
              'text': caption,
            },
        ],
      );

  factory McpToolResult.error(String message) =>
      McpToolResult.text(message, isError: true);

  final List<Map<String, dynamic>> content;
  final bool isError;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'content': content,
        'isError': isError,
      };
}

/// MCP Resource 定义。
class McpResourceDefinition {
  const McpResourceDefinition({
    required this.uri,
    required this.name,
    required this.description,
    required this.mimeType,
  });

  final String uri;
  final String name;
  final String description;
  final String mimeType;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'uri': uri,
        'name': name,
        'description': description,
        'mimeType': mimeType,
      };
}

/// MCP Prompt 参数定义。
class McpPromptArgument {
  const McpPromptArgument({
    required this.name,
    required this.description,
    this.required = false,
  });

  final String name;
  final String description;
  final bool required;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'name': name,
        'description': description,
        'required': required,
      };
}

/// MCP Prompt 定义。
class McpPromptDefinition {
  const McpPromptDefinition({
    required this.name,
    required this.description,
    this.arguments = const <McpPromptArgument>[],
  });

  final String name;
  final String description;
  final List<McpPromptArgument> arguments;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'name': name,
        'description': description,
        'arguments': arguments.map((arg) => arg.toJson()).toList(),
      };
}
