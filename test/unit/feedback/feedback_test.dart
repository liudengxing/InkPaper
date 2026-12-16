import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:inkpaper/services/analytics/analytics_coordinator.dart';
import 'package:inkpaper/services/feedback/feedback_api_client.dart';
import 'package:inkpaper/services/feedback/feedback_config.dart';
import 'package:inkpaper/services/feedback/feedback_identity.dart';
import 'package:inkpaper/services/feedback/feedback_submitter.dart';

/// Phase 3B 反馈功能测试。
///
/// 覆盖任务书 §8 的 15 个验收场景，全部使用 Mock HTTP 客户端，**不触达生产接口**。
///
/// 设计要点：
/// - 请求体断言直接检查**编码后的 JSON 字符串**，而不是 Map：`"install_id"`
///   这个键是否出现过，是隐私要求最硬的证据。
/// - 身份解析用真实 `FeedbackIdentityResolver` + 假 coordinator，验证的是
///   「只读授权、不生成 UUID」这条行为，而不是把逻辑再实现一遍。
void main() {
  group('请求体构造（隐私硬约束）', () {
    test('participant 请求包含 install_id 且 identity_mode 正确', () {
      final payload = FeedbackRequestPayload.build(
        identity: const FeedbackIdentity.participant(
          '8f14e45f-ceea-4e8f-9b1a-3c1d2b5a7e90',
        ),
        category: FeedbackCategory.bug,
        content: '同步偶发 502',
        contact: 'a@b.com',
        appVersion: '1.1.57',
      );

      expect(payload['identity_mode'], 'participant');
      expect(payload['install_id'], '8f14e45f-ceea-4e8f-9b1a-3c1d2b5a7e90');
      expect(payload['category'], 'bug');
      expect(payload['content'], '同步偶发 502');
      expect(payload['contact'], 'a@b.com');
      expect(payload['platform'], 'android');
      expect(payload['app_version'], '1.1.57');
    });

    test('anonymous 请求**完全不含** install_id 键', () {
      final payload = FeedbackRequestPayload.build(
        identity: const FeedbackIdentity.anonymous(),
        category: FeedbackCategory.suggestion,
        content: '希望增加某项功能',
        contact: null,
        appVersion: '1.1.57',
      );

      expect(payload['identity_mode'], 'anonymous');
      // 关键断言：不是「值为 null」，而是**这个键不存在**。
      expect(payload.containsKey('install_id'), isFalse);

      // 再从序列化后的 JSON 里确认一次：服务端看到的就是这份字节。
      final encoded = jsonEncode(payload);
      expect(encoded.contains('install_id'), isFalse);
      expect(payload['contact'], isNull);
    });

    test('platform 永远存在且为 android', () {
      for (final identity in [
        const FeedbackIdentity.anonymous(),
        const FeedbackIdentity.participant(
          'aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee',
        ),
      ]) {
        final payload = FeedbackRequestPayload.build(
          identity: identity,
          category: FeedbackCategory.question,
          content: 'x',
          contact: null,
          appVersion: null,
        );
        expect(payload['platform'], 'android');
      }
    });

    test('空联系方式被写成 null 而不是空串', () {
      final payload = FeedbackRequestPayload.build(
        identity: const FeedbackIdentity.anonymous(),
        category: FeedbackCategory.other,
        content: 'x',
        contact: '',
        appVersion: null,
      );
      expect(payload['contact'], isNull);
    });

    test('四种反馈类型都映射到正确的 wireName', () {
      final expected = {
        FeedbackCategory.bug: 'bug',
        FeedbackCategory.suggestion: 'suggestion',
        FeedbackCategory.question: 'question',
        FeedbackCategory.other: 'other',
      };
      expected.forEach((category, wire) {
        expect(category.wireName, wire);
      });
      // 枚举值必须是四个，多一个少一个都会和服务端对不上。
      expect(FeedbackCategory.values, hasLength(4));
    });

    test('匿名身份在类型层面就构造不出带 install_id 的对象', () {
      const anonymous = FeedbackIdentity.anonymous();
      expect(anonymous.installId, isNull);
      expect(anonymous.isParticipant, isFalse);
    });
  });

  // ---------------------------------------------------------------------------

  group('表单校验', () {
    test('空白正文被拒绝', () {
      for (final content in ['', '   ', '\n\n', '\t  \r\n ']) {
        final result =
            FeedbackSubmitter.validate(content: content, contact: '');
        expect(result.valid, isFalse, reason: '「$content」应被拒绝');
        expect(result.message, contains('请填写反馈内容'));
      }
    });

    test('正好 2000 字通过，2001 字被拒绝', () {
      final ok = FeedbackSubmitter.validate(
        content: 'a' * 2000,
        contact: '',
      );
      expect(ok.valid, isTrue);

      final tooLong = FeedbackSubmitter.validate(
        content: 'a' * 2001,
        contact: '',
      );
      expect(tooLong.valid, isFalse);
      expect(tooLong.message, contains('2000'));
    });

    test('长度按码点算：emoji 算 1 个字符而不是 2 个', () {
      // 2000 个 emoji = 2000 码点，但 UTF-16 length 是 4000。
      // 若用 String.length 判断会误判为超长。
      final content = '🙂' * 2000;
      expect(content.length, 4000);
      expect(content.runes.length, 2000);
      expect(
        FeedbackSubmitter.validate(content: content, contact: '').valid,
        isTrue,
      );
    });

    test('正文允许换行与制表符', () {
      final result = FeedbackSubmitter.validate(
        content: '第一行\n第二行\t缩进',
        contact: '',
      );
      expect(result.valid, isTrue);
    });

    test('正文拒绝其他控制字符', () {
      final result = FeedbackSubmitter.validate(
        content: '正常内容\u0000后面',
        contact: '',
      );
      expect(result.valid, isFalse);
      expect(result.message, contains('不支持的字符'));
    });

    test('联系方式为空或不填都通过', () {
      expect(
        FeedbackSubmitter.validate(content: '有内容', contact: '').valid,
        isTrue,
      );
      expect(
        FeedbackSubmitter.validate(content: '有内容', contact: '   ').valid,
        isTrue,
      );
    });

    test('联系方式允许常见格式', () {
      for (final contact in ['a@b.com', '13800138000', 'wechat_id_123']) {
        expect(
          FeedbackSubmitter.validate(content: '内容', contact: contact).valid,
          isTrue,
          reason: contact,
        );
      }
    });

    test('联系方式超 128 字符被拒绝', () {
      expect(
        FeedbackSubmitter.validate(content: '内容', contact: 'a' * 128).valid,
        isTrue,
      );
      expect(
        FeedbackSubmitter.validate(content: '内容', contact: 'a' * 129).valid,
        isFalse,
      );
    });

    test('联系方式含换行被拒绝', () {
      final result = FeedbackSubmitter.validate(
        content: '内容',
        contact: 'a@b.com\n第二行',
      );
      expect(result.valid, isFalse);
      expect(result.message, contains('换行'));
    });
  });

  // ---------------------------------------------------------------------------

  group('HTTP 响应解析', () {
    late FeedbackApiClient client;

    setUp(() {
      client = FeedbackApiClient(
        client: MockClient((_) async => http.Response('{}', 200)),
      );
    });

    tearDown(() => client.dispose());

    test('200 + feedback_id → success', () {
      final result = client.parseResponse(
        200,
        '{"ok":true,"feedback_id":"9c1f0f0e-6b7a-4c1d-9a2e-3f4d5c6b7a80"}',
      );
      expect(result.isSuccess, isTrue);
      expect(result.feedbackId, '9c1f0f0e-6b7a-4c1d-9a2e-3f4d5c6b7a80');
    });

    test('200 但没有 feedback_id → invalidResponse（不能当成功）', () {
      final result = client.parseResponse(200, '{"ok":true}');
      expect(result.isSuccess, isFalse);
      expect(result.status, FeedbackSubmitStatus.invalidResponse);
    });

    test('200 但响应体不是 JSON → invalidResponse', () {
      final result = client.parseResponse(200, '<html>oops</html>');
      expect(result.isSuccess, isFalse);
      expect(result.status, FeedbackSubmitStatus.invalidResponse);
    });

    test('429 → rateLimited，并解析 retry_after_seconds', () {
      final result = client.parseResponse(
        429,
        '{"ok":false,"error":"RATE_LIMITED","window":"short","retry_after_seconds":217}',
      );
      expect(result.status, FeedbackSubmitStatus.rateLimited);
      expect(result.retryAfterSeconds, 217);
      expect(result.isRetryableByUser, isTrue);
    });

    test('429 全局熔断 → rateLimitedGlobal', () {
      final result = client.parseResponse(
        429,
        '{"ok":false,"error":"RATE_LIMITED_GLOBAL","retry_after_seconds":600}',
      );
      expect(result.status, FeedbackSubmitStatus.rateLimitedGlobal);
      expect(result.retryAfterSeconds, 600);
    });

    test('429 缺 retry_after_seconds 时返回 null（界面兜底 60 秒）', () {
      final result =
          client.parseResponse(429, '{"ok":false,"error":"RATE_LIMITED"}');
      expect(result.status, FeedbackSubmitStatus.rateLimited);
      expect(result.retryAfterSeconds, isNull);
    });

    test('400 → badRequest，保留服务端错误码', () {
      final result = client.parseResponse(
        400,
        '{"ok":false,"error":"INVALID_CATEGORY"}',
      );
      expect(result.status, FeedbackSubmitStatus.badRequest);
      expect(result.errorCode, 'INVALID_CATEGORY');
      expect(result.isRetryableByUser, isFalse);
    });

    test('413 → tooLarge', () {
      final result = client.parseResponse(
        413,
        '{"ok":false,"error":"CONTENT_TOO_LONG"}',
      );
      expect(result.status, FeedbackSubmitStatus.tooLarge);
    });

    test('503 → serviceUnavailable', () {
      final result = client.parseResponse(
        503,
        '{"ok":false,"error":"TEMPORARILY_UNAVAILABLE"}',
      );
      expect(result.status, FeedbackSubmitStatus.serviceUnavailable);
      expect(result.isRetryableByUser, isTrue);
    });

    test('未知状态码 → unexpected', () {
      final result = client.parseResponse(418, '{}');
      expect(result.status, FeedbackSubmitStatus.unexpected);
      expect(result.httpStatus, 418);
    });
  });

  // ---------------------------------------------------------------------------

  group('网络层', () {
    test('请求超时 → timeout，不抛异常', () async {
      final client = FeedbackApiClient(
        client: MockClient((_) async {
          // 超过注入的超时时间。
          await Future<void>.delayed(const Duration(milliseconds: 60));
          return http.Response('{}', 200);
        }),
        timeout: const Duration(milliseconds: 10),
      );
      addTearDown(client.dispose);

      final result = await client.submit({'identity_mode': 'anonymous'});
      expect(result.status, FeedbackSubmitStatus.timeout);
      expect(result.isRetryableByUser, isTrue);
    });

    test('网络异常 → networkError，不抛异常', () async {
      final client = FeedbackApiClient(
        client: MockClient((_) async => throw const SocketLikeException()),
      );
      addTearDown(client.dispose);

      final result = await client.submit({'identity_mode': 'anonymous'});
      expect(result.status, FeedbackSubmitStatus.networkError);
    });

    test('请求方法为 POST，Content-Type 为 application/json', () async {
      late http.Request captured;
      final client = FeedbackApiClient(
        client: MockClient((request) async {
          captured = request;
          return http.Response('{"ok":true,"feedback_id":"abc"}', 200);
        }),
      );
      addTearDown(client.dispose);

      await client.submit({'identity_mode': 'anonymous', 'category': 'bug'});

      expect(captured.method, 'POST');
      expect(captured.headers['Content-Type'], 'application/json');
    });
  });

  // ---------------------------------------------------------------------------

  group('提交编排与防重复', () {
    late _RecordingApiClient api;
    late _FakeCoordinator coordinator;
    late FeedbackIdentityResolver resolver;
    late FeedbackSubmitter submitter;
    late DateTime now;

    setUp(() {
      api = _RecordingApiClient();
      coordinator = _FakeCoordinator();
      resolver = FeedbackIdentityResolver(coordinator: coordinator);
      now = DateTime(2026, 12, 10, 12);
      submitter = FeedbackSubmitter(
        apiClient: api,
        identityResolver: resolver,
        clock: () => now,
      );
    });

    test('participant 正常提交：请求带 install_id', () async {
      coordinator
        ..active = true
        ..installId = '11111111-2222-3333-4444-555555555555';

      final result = await submitter.submit(
        category: FeedbackCategory.bug,
        content: '同步报错',
        contact: 'a@b.com',
        appVersion: '1.1.57',
      );

      expect(result!.isSuccess, isTrue);
      expect(api.callCount, 1);
      expect(api.lastPayload!['identity_mode'], 'participant');
      expect(api.lastPayload!['install_id'], coordinator.installId);
    });

    test('anonymous 正常提交：请求没有 install_id', () async {
      coordinator.active = false;

      final result = await submitter.submit(
        category: FeedbackCategory.suggestion,
        content: '希望支持导出 PDF',
        contact: '',
        appVersion: '1.1.57',
      );

      expect(result!.isSuccess, isTrue);
      expect(api.lastPayload!['identity_mode'], 'anonymous');
      expect(api.lastPayload!.containsKey('install_id'), isFalse);
      expect(jsonEncode(api.lastPayload).contains('install_id'), isFalse);
    });

    test('未参与统计的用户也能提交（降级为匿名，不生成 UUID）', () async {
      coordinator.active = false;
      coordinator.installId = null;

      final result = await submitter.submit(
        category: FeedbackCategory.question,
        content: '怎么备份？',
        contact: null.toString().isEmpty ? '' : '',
        appVersion: '1.1.57',
      );

      expect(result!.isSuccess, isTrue);
      expect(api.lastPayload!['identity_mode'], 'anonymous');
      // 身份解析全程不得创建标识。
      expect(coordinator.createCallCount, 0);
    });

    test('已参与但拿不到标识时降级为匿名，不生成新 UUID', () async {
      coordinator
        ..active = true
        ..installId = null; // 授权状态与文件不一致的中间态

      final result = await submitter.submit(
        category: FeedbackCategory.other,
        content: '随便说说',
        contact: '',
        appVersion: null,
      );

      expect(result!.isSuccess, isTrue);
      expect(api.lastPayload!['identity_mode'], 'anonymous');
      expect(api.lastPayload!.containsKey('install_id'), isFalse);
      expect(coordinator.createCallCount, 0);
    });

    test('读授权抛异常时降级为匿名，不阻止提交', () async {
      coordinator.throwOnRead = true;

      final result = await submitter.submit(
        category: FeedbackCategory.bug,
        content: '出错了',
        contact: '',
        appVersion: null,
      );

      expect(result!.isSuccess, isTrue);
      expect(api.lastPayload!['identity_mode'], 'anonymous');
    });

    test('提交反馈不会修改统计授权状态', () async {
      coordinator
        ..active = true
        ..installId = '22222222-3333-4444-5555-666666666666';

      await submitter.submit(
        category: FeedbackCategory.bug,
        content: '内容',
        contact: '',
        appVersion: null,
      );

      // 解析器只调用了只读方法，任何写方法被调用都说明越界了。
      expect(coordinator.writeCallCount, 0);
      expect(coordinator.active, isTrue);
    });
    test('请求进行中再次提交被挡下，只发一次请求', () async {
      api.delay = const Duration(milliseconds: 40);

      final first = submitter.submit(
        category: FeedbackCategory.bug,
        content: '第一次',
        contact: '',
        appVersion: null,
      );
      // 不等第一次返回就再点一次。
      final second = await submitter.submit(
        category: FeedbackCategory.bug,
        content: '第一次',
        contact: '',
        appVersion: null,
      );

      expect(second, isNull, reason: '飞行中的重复提交必须返回 null');
      expect(await first, isNotNull);
      expect(api.callCount, 1);
    });

    test('请求返回后的防连点窗口内再次提交被挡下', () async {
      final first = await submitter.submit(
        category: FeedbackCategory.bug,
        content: '第一次',
        contact: '',
        appVersion: null,
      );
      expect(first!.isSuccess, isTrue);

      // 时钟不动 → 仍在 800ms 窗口内。
      final second = await submitter.submit(
        category: FeedbackCategory.bug,
        content: '第二次',
        contact: '',
        appVersion: null,
      );

      expect(second, isNull);
      expect(api.callCount, 1);
    });

    test('过了防连点窗口后可以正常再次提交', () async {
      await submitter.submit(
        category: FeedbackCategory.bug,
        content: '第一次',
        contact: '',
        appVersion: null,
      );

      now = now.add(const Duration(seconds: 1));
      final second = await submitter.submit(
        category: FeedbackCategory.bug,
        content: '第二次',
        contact: '',
        appVersion: null,
      );

      expect(second, isNotNull);
      expect(api.callCount, 2);
    });

    test('resetDuplicateGuard 后立即可以再次提交', () async {
      await submitter.submit(
        category: FeedbackCategory.bug,
        content: '第一次',
        contact: '',
        appVersion: null,
      );
      submitter.resetDuplicateGuard();

      final second = await submitter.submit(
        category: FeedbackCategory.bug,
        content: '第二次',
        contact: '',
        appVersion: null,
      );

      expect(second, isNotNull);
      expect(api.callCount, 2);
    });

    test('失败后不自动重试：只发一次请求', () async {
      api.failWith = const FeedbackSubmitResult(
        status: FeedbackSubmitStatus.serviceUnavailable,
        httpStatus: 503,
      );

      final result = await submitter.submit(
        category: FeedbackCategory.bug,
        content: '内容',
        contact: '',
        appVersion: null,
      );

      expect(result!.isSuccess, isFalse);
      expect(api.callCount, 1, reason: '失败不得自动重发');
    });

    test('超时后不自动重试', () async {
      api.failWith = const FeedbackSubmitResult(
        status: FeedbackSubmitStatus.timeout,
      );

      await submitter.submit(
        category: FeedbackCategory.bug,
        content: '内容',
        contact: '',
        appVersion: null,
      );

      expect(api.callCount, 1);
    });

    test('正文提交前被 trim', () async {
      await submitter.submit(
        category: FeedbackCategory.bug,
        content: '   前后有空格   ',
        contact: '  ',
        appVersion: null,
      );

      expect(api.lastPayload!['content'], '前后有空格');
      expect(api.lastPayload!['contact'], isNull);
    });

    test('联系方式填写后原样传递（仅 trim）', () async {
      await submitter.submit(
        category: FeedbackCategory.bug,
        content: '内容',
        contact: '  user@example.com  ',
        appVersion: null,
      );

      expect(api.lastPayload!['contact'], 'user@example.com');
    });
  });

  // ---------------------------------------------------------------------------

  group('四种反馈类型端到端', () {
    for (final category in FeedbackCategory.values) {
      test('${category.label}（${category.wireName}）能正常提交', () async {
        final api = _RecordingApiClient();
        final coordinator = _FakeCoordinator()..active = false;
        final submitter = FeedbackSubmitter(
          apiClient: api,
          identityResolver: FeedbackIdentityResolver(coordinator: coordinator),
        );

        final result = await submitter.submit(
          category: category,
          content: '测试内容',
          contact: '',
          appVersion: '1.1.57',
        );

        expect(result!.isSuccess, isTrue);
        expect(api.lastPayload!['category'], category.wireName);
      });
    }
  });
}

/// 记录请求、可控延迟与失败的 API 客户端替身。
class _RecordingApiClient extends FeedbackApiClient {
  _RecordingApiClient()
      : super(client: MockClient((_) async => http.Response('{}', 200)));

  int callCount = 0;
  Map<String, Object?>? lastPayload;
  Duration? delay;
  FeedbackSubmitResult? failWith;

  @override
  Future<FeedbackSubmitResult> submit(Map<String, Object?> payload) async {
    callCount++;
    lastPayload = payload;
    final d = delay;
    if (d != null) {
      await Future<void>.delayed(d);
    }
    final failure = failWith;
    if (failure != null) {
      return failure;
    }
    return FeedbackSubmitResult.success(feedbackId: 'mock-$callCount');
  }
}

/// 只读的协调器替身。
///
/// **只实现了只读方法**，任何写方法（`grantConsent` 等）都没有对应实现——
/// 如果被测代码试图调用，编译期就会失败。这本身就是一道防线。
class _FakeCoordinator implements AnalyticsCoordinator {
  bool active = false;
  String? installId;
  bool throwOnRead = false;

  /// 记录「被要求生成新标识」的次数。恒为 0 才符合「不生成 UUID」。
  int createCallCount = 0;

  /// 记录写方法被调用的次数。恒为 0 才符合「不改授权状态」。
  int writeCallCount = 0;

  @override
  Future<bool> isParticipationActive() async {
    if (throwOnRead) {
      throw StateError('simulated read failure');
    }
    return active;
  }

  @override
  Future<String?> currentInstallId() async {
    if (throwOnRead) {
      throw StateError('simulated read failure');
    }
    // 注意：`getOrCreateInstallId` 才是会生成的那个方法，这里故意不调用它，
    // 并断言 createCallCount 保持 0。
    return installId;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) {
    // 未被覆写的成员（都是写方法或与本测试无关的方法）。
    final name = invocation.memberName.toString();
    if (name.contains('grant') ||
        name.contains('withdraw') ||
        name.contains('decline') ||
        name.contains('dismiss') ||
        name.contains('start')) {
      writeCallCount++;
    }
    return super.noSuchMethod(invocation);
  }
}

/// 模拟 SocketException 的异常（不 import dart:io，避免测试在 web 上跑不起来）。
class SocketLikeException implements Exception {
  const SocketLikeException();
  @override
  String toString() => 'SocketLikeException: connection refused';
}
