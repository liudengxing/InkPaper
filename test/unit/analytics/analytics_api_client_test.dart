import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:inkpaper/services/analytics/analytics_api_client.dart';
import 'package:inkpaper/services/analytics/analytics_config.dart';
import 'package:inkpaper/services/analytics/analytics_event.dart';

/// 记录假客户端到底看到了什么，便于断言请求体与请求头。
class _CapturedRequest {
  _CapturedRequest({
    required this.method,
    required this.url,
    required this.headers,
    required this.body,
  });

  final String method;
  final Uri url;
  final Map<String, String> headers;
  final String body;
}

/// 基于 `http.BaseClient` 的假客户端：
/// - 走 `post()` → `_sendUnstreamed()` → `send()` 的真实调用链；
/// - 若给了 [onSend] 就先回调（用来抛异常 / 短路），否则返回 [statusCode]/[responseBody]。
class _FakeClient extends http.BaseClient {
  _FakeClient();

  int statusCode = 200;
  String responseBody = '{"ok":true,"accepted":0,"rejected":[]}';

  Future<void> Function(http.BaseRequest request, String body)? onSend;

  final List<_CapturedRequest> captured = <_CapturedRequest>[];

  int get requestCount => captured.length;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final bodyBytes = await request.finalize().toBytes();
    final body = utf8.decode(bodyBytes);
    captured.add(
      _CapturedRequest(
        method: request.method,
        url: request.url,
        headers: Map<String, String>.from(request.headers),
        body: body,
      ),
    );
    final hook = onSend;
    if (hook != null) {
      await hook(request, body);
    }
    return http.StreamedResponse(
      Stream<List<int>>.value(utf8.encode(responseBody)),
      statusCode,
      request: request,
    );
  }
}

/// 发送时直接抛异常的假客户端（复现「断网 / DNS 失败」）。
class _ThrowingClient extends http.BaseClient {
  _ThrowingClient(this.error);

  final Exception error;
  int sendCount = 0;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    sendCount++;
    throw error;
  }
}

AnalyticsEvent _event({
  int localId = 1,
  AnalyticsEventType type = AnalyticsEventType.install,
  String installId = '11111111-1111-4111-8111-000000000001',
  String appVersion = '1.2.3',
  DateTime? occurredAt,
}) {
  final at = occurredAt ?? DateTime.utc(2026, 12, 9, 2);
  return AnalyticsEvent(
    localId: localId,
    type: type,
    installId: installId,
    appVersion: appVersion,
    occurredAt: at,
    createdAt: at,
    statDate: type == AnalyticsEventType.active ? '2026-12-09' : null,
  );
}

void main() {
  group('parseResponse — 200 正常与异常结构', () {
    test('a. 200 + ok/accepted/rejected([]) → ok, accepted 3, 无 rejected', () {
      final client = AnalyticsApiClient();
      final outcome = client.parseResponse(
        200,
        '{"ok":true,"accepted":3,"rejected":[]}',
      );

      expect(outcome.status, AnalyticsUploadStatus.ok);
      expect(outcome.isSuccess, isTrue);
      expect(outcome.accepted, 3);
      expect(outcome.rejected, isEmpty);
      expect(outcome.httpStatus, 200);
    });

    test('b. 200 + 带 rejected 数组 → 逐条解析 index+code，状态仍是 ok', () {
      final client = AnalyticsApiClient();
      final outcome = client.parseResponse(
        200,
        '{"ok":true,"accepted":2,"rejected":['
        '{"index":1,"code":"INVALID_PLATFORM"},'
        '{"index":4,"code":"RATE_LIMITED_INSTALL"}]}',
      );

      expect(outcome.status, AnalyticsUploadStatus.ok);
      expect(outcome.accepted, 2);
      expect(outcome.rejected, hasLength(2));
      expect(outcome.rejected[0].index, 1);
      expect(outcome.rejected[0].code, 'INVALID_PLATFORM');
      expect(outcome.rejected[1].index, 4);
      expect(outcome.rejected[1].code, 'RATE_LIMITED_INSTALL');
    });

    test('c. 200 + 畸形 JSON → invalidResponse（绝不是 ok）', () {
      final client = AnalyticsApiClient();
      final outcome = client.parseResponse(200, '{"ok":true,"accepted":');

      expect(outcome.status, AnalyticsUploadStatus.invalidResponse);
      expect(outcome.isSuccess, isFalse);
      expect(outcome.accepted, 0);
    });

    test('d. 200 + {"ok":true} 且无 accepted/rejected 键 → invalidResponse', () {
      final client = AnalyticsApiClient();
      final outcome = client.parseResponse(200, '{"ok":true}');

      expect(outcome.status, AnalyticsUploadStatus.invalidResponse);
      expect(outcome.isSuccess, isFalse);
    });

    test('e. 200 + rejected 不是数组 → invalidResponse', () {
      final client = AnalyticsApiClient();
      final outcome = client.parseResponse(
        200,
        '{"ok":true,"accepted":3,"rejected":"nope"}',
      );

      expect(outcome.status, AnalyticsUploadStatus.invalidResponse);
      expect(outcome.isSuccess, isFalse);
    });

    test('f. 200 + 计数不自洽（accepted 5 但只发了 3 条）→ 仍 ok 且原样给 accepted', () {
      final client = AnalyticsApiClient();
      final outcome = client.parseResponse(
        200,
        '{"ok":true,"accepted":5,"rejected":[]}',
      );

      // 解析层不校验「发给它的条数」（它根本不知道发了多少条），
      // 只做结构校验；条数一致性由上传器负责。
      expect(outcome.status, AnalyticsUploadStatus.ok);
      expect(outcome.isSuccess, isTrue);
      expect(outcome.accepted, 5);
      expect(outcome.rejected, isEmpty);
    });
  });

  group('parseResponse — 非 200', () {
    test('g. 503 → serverUnavailable，errorCode 含 HTTP_503', () {
      final client = AnalyticsApiClient();
      final outcome = client.parseResponse(
        503,
        '{"ok":false,"error":"TEMPORARILY_UNAVAILABLE"}',
      );

      expect(outcome.status, AnalyticsUploadStatus.serverUnavailable);
      expect(outcome.isSuccess, isFalse);
      expect(outcome.httpStatus, 503);
      expect(outcome.errorCode, contains('HTTP_503'));
    });

    test('h. 400 + FUNCTIONS_PARAM_INVALID → requestRejected 并暴露 errorCode',
        () {
      final client = AnalyticsApiClient();
      final outcome = client.parseResponse(
        400,
        '{"ok":false,"error":"FUNCTIONS_PARAM_INVALID"}',
      );

      expect(outcome.status, AnalyticsUploadStatus.requestRejected);
      expect(outcome.isSuccess, isFalse);
      expect(outcome.httpStatus, 400);
      expect(outcome.errorCode, 'FUNCTIONS_PARAM_INVALID');
    });

    test(
        'i. 200 + {"ok":false,"error":"TEMPORARILY_UNAVAILABLE"} → serverUnavailable',
        () {
      final client = AnalyticsApiClient();
      final outcome = client.parseResponse(
        200,
        '{"ok":false,"error":"TEMPORARILY_UNAVAILABLE"}',
      );

      expect(outcome.status, AnalyticsUploadStatus.serverUnavailable);
      expect(outcome.isSuccess, isFalse);
      expect(outcome.errorCode, 'TEMPORARILY_UNAVAILABLE');
    });
  });

  group('send — 网络与请求体', () {
    test('j. send 遇到抛异常的 client → networkError', () async {
      final client = _ThrowingClient(
        http.ClientException('Connection refused'),
      );
      final api = AnalyticsApiClient(
        client: client,
        endpoint: Uri.parse('http://127.0.0.1:1/api/stat'),
      );

      final outcome = await api.send(<AnalyticsEvent>[_event()]);

      expect(outcome.status, AnalyticsUploadStatus.networkError);
      expect(outcome.isSuccess, isFalse);
      expect(outcome.accepted, 0);
      expect(client.sendCount, 1);
      expect(outcome.errorCode, isNotNull);
    });

    test('k. send 的请求体是 {"events":[...]}，每条恰好 5 个白名单字段', () async {
      final client = _FakeClient()
        ..responseBody = '{"ok":true,"accepted":2,"rejected":[]}';
      final api = AnalyticsApiClient(
        client: client,
        endpoint: Uri.parse('http://127.0.0.1:9/api/stat'),
      );

      final events = <AnalyticsEvent>[
        _event(),
        _event(
          localId: 2,
          type: AnalyticsEventType.active,
          occurredAt: DateTime.utc(2026, 12, 9, 3, 30),
        ),
      ];
      final outcome = await api.send(events);

      expect(outcome.status, AnalyticsUploadStatus.ok);
      expect(outcome.accepted, 2);
      expect(client.requestCount, 1);

      final request = client.captured.single;
      expect(request.method, 'POST');
      expect(
        request.headers['Content-Type'] ?? request.headers['content-type'],
        'application/json',
      );

      final decoded = jsonDecode(request.body) as Map<String, dynamic>;
      expect(decoded.keys.toSet(), <String>{'events'});
      final wireEvents =
          (decoded['events'] as List).cast<Map<String, dynamic>>().toList();
      expect(wireEvents, hasLength(2));
      for (final wire in wireEvents) {
        expect(
          wire.keys.toSet(),
          equals(analyticsWireFieldWhitelist),
          reason: '上行字段必须与白名单完全相等，不许多也不许少',
        );
        expect(wire['platform'], AnalyticsConfig.platform);
        expect(wire['install_id'], events.first.installId);
        expect(wire['app_version'], '1.2.3');
      }
      expect(wireEvents[0]['event_type'], 'install');
      expect(wireEvents[1]['event_type'], 'active');
      expect(wireEvents[1]['occurred_at'], '2026-12-09T03:30:00.000Z');
    });

    test('l. send 空列表短路为 ok/accepted 0，且不发任何网络请求', () async {
      final client = _FakeClient();
      final api = AnalyticsApiClient(
        client: client,
        endpoint: Uri.parse('http://127.0.0.1:9/api/stat'),
      );

      final outcome = await api.send(const <AnalyticsEvent>[]);

      expect(outcome.status, AnalyticsUploadStatus.ok);
      expect(outcome.isSuccess, isTrue);
      expect(outcome.accepted, 0);
      expect(outcome.rejected, isEmpty);
      expect(client.requestCount, 0);
    });
  });

  group('send — 端到端状态映射（假客户端）', () {
    test('503 响应经 send 映射为 serverUnavailable', () async {
      final client = _FakeClient()
        ..statusCode = 503
        ..responseBody = '{"ok":false,"error":"TEMPORARILY_UNAVAILABLE"}';
      final api = AnalyticsApiClient(
        client: client,
        endpoint: Uri.parse('http://127.0.0.1:9/api/stat'),
      );

      final outcome = await api.send(<AnalyticsEvent>[_event()]);

      expect(outcome.status, AnalyticsUploadStatus.serverUnavailable);
      expect(outcome.errorCode, contains('HTTP_503'));
    });

    test('超时经 send 映射为 networkError/TIMEOUT', () async {
      final client = _FakeClient()
        ..onSend = (request, body) =>
            Future<void>.delayed(const Duration(milliseconds: 200));
      final api = AnalyticsApiClient(
        client: client,
        endpoint: Uri.parse('http://127.0.0.1:9/api/stat'),
        timeout: const Duration(milliseconds: 20),
      );

      final outcome = await api.send(<AnalyticsEvent>[_event()]);

      expect(outcome.status, AnalyticsUploadStatus.networkError);
      expect(outcome.errorCode, 'TIMEOUT');
    });
  });
}
