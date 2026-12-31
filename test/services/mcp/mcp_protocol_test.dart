import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/models/mcp_config.dart';
import 'package:inkpaper/services/mcp/mcp_audit_log.dart';
import 'package:inkpaper/services/mcp/mcp_protocol.dart';

void main() {
  group('McpConfig', () {
    test('provides safe defaults without token fields', () {
      const config = McpConfig();

      expect(config.enabled, isFalse);
      expect(config.autoStart, isFalse);
      expect(config.port, 27123);
      expect(config.allowWrite, isFalse);
      expect(config.excludedTags, const <String>['私密']);
      expect(config.includedTags, isEmpty);
      expect(config.maskSensitiveData, isTrue);
      expect(config.requireUnlocked, isTrue);
      expect(config.notifyOnWrite, isTrue);

      final json = config.toJson();
      expect(json.containsKey('token'), isFalse);
      expect(json.containsKey('bearerToken'), isFalse);
    });

    test('supports round-trip serialization, copyWith, and value equality', () {
      const original = McpConfig(
        enabled: true,
        autoStart: true,
        port: 28000,
        allowWrite: true,
        excludedTags: <String>['私密', '日记'],
        includedTags: <String>['工作', '公开'],
        maskSensitiveData: false,
        requireUnlocked: false,
        notifyOnWrite: false,
      );

      final restored = McpConfig.fromJson(original.toJson());
      expect(restored, equals(original));
      expect(restored.hashCode, equals(original.hashCode));

      final legacy = McpConfig.fromJson(const <String, dynamic>{
        'enabled': true,
        'port': 27123,
      });
      expect(legacy.includedTags, isEmpty);
      expect(legacy.notifyOnWrite, isTrue);

      final updated = original.copyWith(
        port: 29000,
        allowWrite: false,
        includedTags: <String>['工作'],
        notifyOnWrite: true,
      );
      expect(updated.port, 29000);
      expect(updated.allowWrite, isFalse);
      expect(updated.includedTags, const <String>['工作']);
      expect(updated.notifyOnWrite, isTrue);
      expect(updated, isNot(equals(original)));
    });

    test('falls back to defaultPort when port in json is out of range', () {
      final lowPort = McpConfig.fromJson(const <String, dynamic>{'port': 80});
      final highPort =
          McpConfig.fromJson(const <String, dynamic>{'port': 70000});

      expect(lowPort.port, McpConfig.defaultPort);
      expect(highPort.port, McpConfig.defaultPort);
      expect(McpConfig.isValidPort(1024), isTrue);
      expect(McpConfig.isValidPort(65535), isTrue);
      expect(McpConfig.isValidPort(1023), isFalse);
      expect(McpConfig.isValidPort(65536), isFalse);
    });

    test('rejects invalid port in constructor assertion', () {
      expect(
        () => McpConfig(port: 80),
        throwsA(isA<AssertionError>()),
      );
    });
  });

  group('McpJsonRpcRequest', () {
    test('parses standard request and notification', () {
      final request = McpJsonRpcRequest.fromJson(const <String, dynamic>{
        'jsonrpc': '2.0',
        'id': 1,
        'method': 'initialize',
        'params': <String, dynamic>{'protocolVersion': mcpProtocolVersion},
      });

      expect(request.id, 1);
      expect(request.method, 'initialize');
      expect(request.isNotification, isFalse);
      expect(request.params['protocolVersion'], mcpProtocolVersion);

      final notification = McpJsonRpcRequest.fromJson(const <String, dynamic>{
        'jsonrpc': '2.0',
        'method': 'notifications/initialized',
      });

      expect(notification.id, isNull);
      expect(notification.isNotification, isTrue);
      expect(notification.params, isEmpty);
    });

    test('throws McpException for invalid version, method, id, or params', () {
      expect(
        () => McpJsonRpcRequest.fromJson(const <String, dynamic>{
          'jsonrpc': '1.0',
          'id': 1,
          'method': 'ping',
        }),
        throwsA(
          isA<McpException>().having(
            (e) => e.code,
            'code',
            McpErrorCodes.invalidRequest,
          ),
        ),
      );

      expect(
        () => McpJsonRpcRequest.fromJson(const <String, dynamic>{
          'jsonrpc': '2.0',
          'id': 1,
          'method': '',
        }),
        throwsA(
          isA<McpException>().having(
            (e) => e.code,
            'code',
            McpErrorCodes.invalidRequest,
          ),
        ),
      );

      expect(
        () => McpJsonRpcRequest.fromJson(const <String, dynamic>{
          'jsonrpc': '2.0',
          'id': <String>['bad'],
          'method': 'ping',
        }),
        throwsA(
          isA<McpException>().having(
            (e) => e.code,
            'code',
            McpErrorCodes.invalidRequest,
          ),
        ),
      );

      expect(
        () => McpJsonRpcRequest.fromJson(const <String, dynamic>{
          'jsonrpc': '2.0',
          'id': 1,
          'method': 'tools/call',
          'params': 'not-an-object',
        }),
        throwsA(
          isA<McpException>().having(
            (e) => e.code,
            'code',
            McpErrorCodes.invalidParams,
          ),
        ),
      );
    });
  });

  group('McpJsonRpcResponse', () {
    test('serializes success response', () {
      const response =
          McpJsonRpcResponse.success('req-1', <String, dynamic>{'ok': true});

      expect(response.isError, isFalse);
      expect(response.toJson(), <String, dynamic>{
        'jsonrpc': '2.0',
        'id': 'req-1',
        'result': <String, dynamic>{'ok': true},
      });
    });

    test('serializes error response with optional data', () {
      const withoutData = McpJsonRpcResponse.error(
        2,
        McpErrorCodes.appLocked,
        'App is locked',
      );
      expect(withoutData.isError, isTrue);
      expect(withoutData.toJson(), <String, dynamic>{
        'jsonrpc': '2.0',
        'id': 2,
        'error': <String, dynamic>{
          'code': -32001,
          'message': 'App is locked',
        },
      });

      const withData = McpJsonRpcResponse.error(
        3,
        McpErrorCodes.noteRestricted,
        'Restricted',
        data: <String, dynamic>{'noteId': 'n1'},
      );
      expect(withData.toJson(), <String, dynamic>{
        'jsonrpc': '2.0',
        'id': 3,
        'error': <String, dynamic>{
          'code': -32003,
          'message': 'Restricted',
          'data': <String, dynamic>{'noteId': 'n1'},
        },
      });
    });
  });

  group('MCP protocol models', () {
    test('exposes expected protocol version and error codes', () {
      expect(mcpProtocolVersion, '2025-03-26');
      expect(McpErrorCodes.parseError, -32700);
      expect(McpErrorCodes.invalidRequest, -32600);
      expect(McpErrorCodes.methodNotFound, -32601);
      expect(McpErrorCodes.invalidParams, -32602);
      expect(McpErrorCodes.internalError, -32603);
      expect(McpErrorCodes.appLocked, -32001);
      expect(McpErrorCodes.writeDisabled, -32002);
      expect(McpErrorCodes.noteRestricted, -32003);
      expect(McpErrorCodes.notFound, -32004);
    });

    test('serializes tool, result, resource, and prompt definitions', () {
      const tool = McpToolDefinition(
        name: 'search_notes',
        description: 'Search local notes',
        inputSchema: <String, dynamic>{'type': 'object'},
        annotations: McpToolAnnotations(
          readOnlyHint: true,
          idempotentHint: true,
        ),
      );
      final toolJson = tool.toJson();
      expect(toolJson['name'], 'search_notes');
      expect(toolJson.containsKey('requiresWrite'), isFalse);
      expect(toolJson['annotations'], <String, dynamic>{
        'readOnlyHint': true,
        'destructiveHint': false,
        'idempotentHint': true,
        'openWorldHint': false,
      });

      final textResult = McpToolResult.text('hello');
      expect(textResult.toJson(), <String, dynamic>{
        'content': <Map<String, dynamic>>[
          <String, dynamic>{'type': 'text', 'text': 'hello'},
        ],
        'isError': false,
      });

      final jsonResult = McpToolResult.json(<String, dynamic>{'count': 3});
      expect(
        jsonDecode(
          jsonResult.content.first['text'] as String,
        ),
        <String, dynamic>{'count': 3},
      );
      expect(jsonResult.isError, isFalse);

      final errorResult = McpToolResult.error('boom');
      expect(errorResult.isError, isTrue);
      expect(errorResult.content.first['text'], 'boom');

      final imageWithoutCaption = McpToolResult.image(
        base64Data: 'aGVsbG8=',
        mimeType: 'image/png',
      );
      expect(imageWithoutCaption.isError, isFalse);
      expect(imageWithoutCaption.toJson(), <String, dynamic>{
        'content': <Map<String, dynamic>>[
          <String, dynamic>{
            'type': 'image',
            'data': 'aGVsbG8=',
            'mimeType': 'image/png',
          },
        ],
        'isError': false,
      });

      final imageWithCaption = McpToolResult.image(
        base64Data: 'aGVsbG8=',
        mimeType: 'image/jpeg',
        caption: 'photo.jpg',
      );
      expect(imageWithCaption.toJson(), <String, dynamic>{
        'content': <Map<String, dynamic>>[
          <String, dynamic>{
            'type': 'image',
            'data': 'aGVsbG8=',
            'mimeType': 'image/jpeg',
          },
          <String, dynamic>{
            'type': 'text',
            'text': 'photo.jpg',
          },
        ],
        'isError': false,
      });

      const resource = McpResourceDefinition(
        uri: 'inkpaper://overview',
        name: 'Overview',
        description: 'Knowledge overview',
        mimeType: 'application/json',
      );
      expect(resource.toJson()['uri'], 'inkpaper://overview');

      const prompt = McpPromptDefinition(
        name: 'insight_default',
        description: 'Default insight lens',
        arguments: <McpPromptArgument>[
          McpPromptArgument(
            name: 'tags',
            description: 'Optional tags',
          ),
        ],
      );
      expect(prompt.toJson(), <String, dynamic>{
        'name': 'insight_default',
        'description': 'Default insight lens',
        'arguments': <Map<String, dynamic>>[
          <String, dynamic>{
            'name': 'tags',
            'description': 'Optional tags',
            'required': false,
          },
        ],
      });
    });
  });

  group('McpAuditLog', () {
    test('keeps newest first, caps at maxEntries, and supports clear', () {
      final log = McpAuditLog();
      var notifications = 0;
      log.addListener(() => notifications++);

      for (var i = 0; i < 105; i++) {
        log.record(
          method: 'tools/call',
          toolName: 'search_notes',
          summary: 'call-$i',
          durationMs: i,
          success: true,
          affectedNoteIds: <String>['n-$i'],
        );
      }

      expect(log.entries.length, 100);
      expect(log.entries.first.summary, 'call-104');
      expect(log.entries.last.summary, 'call-5');
      expect(notifications, 105);

      expect(
        () => log.entries.clear(),
        throwsUnsupportedError,
      );

      log.clear();
      expect(log.entries, isEmpty);
      expect(notifications, 106);

      // Clearing an empty log does not emit another notification.
      log.clear();
      expect(notifications, 106);
    });
  });
}
