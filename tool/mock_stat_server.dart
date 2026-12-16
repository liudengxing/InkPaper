// Mock `/api/stat` 服务：**只用于测试**，绝不指向生产 CloudBase。
//
// 用途：
// 1. `flutter test` 里的契约测试直接起这个 `HttpServer`，走真实 HTTP 往返；
// 2. 手动联调时 `dart run tool/mock_stat_server.dart` 起在 127.0.0.1:8787，
//    再用 `--dart-define=ANALYTICS_UPLOAD_ENABLED=true` 与一个把 endpoint 指到
//    本机的构建去跑（见 `docs/CloudBase/STATS_PHASE2_TEST_REPORT.md`）。
//
// 它复刻了第一阶段接口的关键行为，包括最容易踩的几处：
// - 每个安装实例 5 分钟 30 条上限（超出返回 rejected + RATE_LIMITED_INSTALL）；
// - 单批 50 条上限；
// - install 与 active 的幂等（重复上传不报错，计入 accepted）；
// - 非法字段 / 非法 UUID / 非法事件类型返回 rejected + 具体 code。
import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// 一条被服务端接受的事件（用于断言「服务端到底收到了什么」）。
class MockStatRecord {
  MockStatRecord({
    required this.eventType,
    required this.installId,
    required this.platform,
    required this.appVersion,
    required this.occurredAt,
  });

  final String eventType;
  final String installId;
  final String platform;
  final String appVersion;
  final String occurredAt;

  @override
  String toString() =>
      'MockStatRecord($eventType, $installId, $appVersion, $occurredAt)';
}

/// 服务端可注入的故障模式。
enum MockStatFailure {
  /// 正常处理。
  none,

  /// 整个请求返回 503（模拟网关不可用）。
  serviceUnavailable,

  /// 返回 200 但响应体不是 JSON（模拟被截断）。
  brokenJson,

  /// 返回 500。
  internalError,
}

/// Mock 服务实例。
class MockStatServer {
  MockStatServer({this.maxEventsPerBatch = 50, this.maxPerWindow = 30});

  final int maxEventsPerBatch;
  final int maxPerWindow;

  HttpServer? _server;

  /// 收到的所有请求体（按到达顺序），供断言「客户端到底发了什么」。
  final List<Map<String, dynamic>> receivedRequests = <Map<String, dynamic>>[];

  /// 被接受的事件。
  final List<MockStatRecord> accepted = <MockStatRecord>[];

  /// 每个 install_id 最近 5 分钟的接受时刻。
  final Map<String, List<DateTime>> _windowHits = <String, List<DateTime>>{};

  /// 已见过 (install_id) 与 (install_id, stat_date) 用于幂等。
  final Set<String> _seenInstall = <String>{};
  final Set<String> _seenActiveDates = <String>{};

  /// 注入的故障；处理一次请求后自动复位（便于「第一次失败、第二次成功」）。
  MockStatFailure failure = MockStatFailure.none;

  /// 服务端时钟（测试可注入，模拟窗口滑动）。
  DateTime Function() now = DateTime.now;

  int get port => _server?.port ?? 0;

  Uri get endpoint => Uri.parse('http://127.0.0.1:$port/api/stat');

  /// 收到的请求次数。
  int get requestCount => receivedRequests.length;

  /// 收到的事件总数（跨所有请求）。
  int get receivedEventCount => receivedRequests.fold<int>(
        0,
        (sum, body) => sum + ((body['events'] as List?)?.length ?? 0),
      );

  Future<void> start({int port = 0}) async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, port);
    _server = server;
    unawaited(_serve(server));
  }

  Future<void> stop() async {
    await _server?.close(force: true);
    _server = null;
  }

  Future<void> _serve(HttpServer server) async {
    await for (final request in server) {
      try {
        await _handle(request);
      } on Object catch (error) {
        request.response.statusCode = 500;
        request.response.write('{"ok":false,"error":"MOCK_CRASH","detail":'
            '"${error.toString().replaceAll('"', "'")}"}');
        await request.response.close();
      }
    }
  }

  Future<void> _handle(HttpRequest request) async {
    if (request.method != 'POST' || request.uri.path != '/api/stat') {
      request.response.statusCode = 404;
      request.response.write('{"ok":false,"error":"NOT_FOUND"}');
      await request.response.close();
      return;
    }

    final rawBody = await utf8.decoder.bind(request).join();
    Map<String, dynamic> body;
    try {
      final decoded = jsonDecode(rawBody);
      if (decoded is! Map<String, dynamic>) {
        throw const FormatException('body is not an object');
      }
      body = decoded;
    } on Object {
      request.response.statusCode = 400;
      request.response.write('{"ok":false,"error":"FUNCTIONS_PARAM_INVALID"}');
      await request.response.close();
      return;
    }
    receivedRequests.add(body);

    final injected = failure;
    failure = MockStatFailure.none;
    switch (injected) {
      case MockStatFailure.serviceUnavailable:
        request.response.statusCode = 503;
        request.response
            .write('{"ok":false,"error":"TEMPORARILY_UNAVAILABLE"}');
        await request.response.close();
        return;
      case MockStatFailure.brokenJson:
        request.response.statusCode = 200;
        request.response.write('{"ok":true,"accepted":');
        await request.response.close();
        return;
      case MockStatFailure.internalError:
        request.response.statusCode = 500;
        request.response.write('{"ok":false,"error":"INTERNAL_ERROR"}');
        await request.response.close();
        return;
      case MockStatFailure.none:
        break;
    }

    final events = body['events'];
    if (events is! List) {
      request.response.statusCode = 400;
      request.response.write('{"ok":false,"error":"INVALID_EVENTS"}');
      await request.response.close();
      return;
    }

    final rejected = <Map<String, Object?>>[];
    var acceptedCount = 0;

    if (events.length > maxEventsPerBatch) {
      request.response.statusCode = 400;
      request.response.write('{"ok":false,"error":"BATCH_TOO_LARGE"}');
      await request.response.close();
      return;
    }

    for (var i = 0; i < events.length; i++) {
      final item = events[i];
      if (item is! Map) {
        rejected.add({'index': i, 'code': 'INVALID_EVENT'});
        continue;
      }
      final eventType = item['event_type']?.toString() ?? '';
      final installId = item['install_id']?.toString() ?? '';
      final platform = item['platform']?.toString() ?? '';
      final appVersion = item['app_version']?.toString() ?? '';
      final occurredAt = item['occurred_at']?.toString() ?? '';

      if (eventType != 'install' && eventType != 'active') {
        rejected.add({'index': i, 'code': 'INVALID_EVENT_TYPE'});
        continue;
      }
      if (!_uuidV4.hasMatch(installId)) {
        rejected.add({'index': i, 'code': 'INVALID_INSTALL_ID'});
        continue;
      }
      if (!_platformPattern.hasMatch(platform)) {
        rejected.add({'index': i, 'code': 'INVALID_PLATFORM'});
        continue;
      }
      if (appVersion.isEmpty || appVersion.length > 32) {
        rejected.add({'index': i, 'code': 'INVALID_APP_VERSION'});
        continue;
      }
      final occurred = DateTime.tryParse(occurredAt);
      if (occurred == null) {
        rejected.add({'index': i, 'code': 'INVALID_OCCURRED_AT'});
        continue;
      }
      if (occurred.isAfter(now().toUtc().add(const Duration(minutes: 10)))) {
        rejected.add({'index': i, 'code': 'OCCURRED_AT_FUTURE'});
        continue;
      }
      if (occurred.isBefore(now().toUtc().subtract(const Duration(days: 31)))) {
        rejected.add({'index': i, 'code': 'OCCURRED_AT_TOO_OLD'});
        continue;
      }

      // 限流：单实例 5 分钟窗口。
      final hits = _windowHits.putIfAbsent(installId, () => <DateTime>[]);
      final cutoff = now().toUtc().subtract(const Duration(minutes: 5));
      hits.removeWhere((t) => t.isBefore(cutoff));
      if (hits.length >= maxPerWindow) {
        rejected.add({'index': i, 'code': 'RATE_LIMITED_INSTALL'});
        continue;
      }

      // 幂等：同一 install 只建一次；同一 (install, stat_date) 只计一次日活。
      if (eventType == 'install') {
        _seenInstall.add(installId);
      } else {
        final statDate = _shanghaiDate(occurred);
        final key = '$installId|$statDate';
        if (_seenActiveDates.contains(key)) {
          // 幂等命中：服务端视为成功（已存在），计入 accepted。
          hits.add(now().toUtc());
          acceptedCount++;
          continue;
        }
        _seenActiveDates.add(key);
      }

      hits.add(now().toUtc());
      acceptedCount++;
      accepted.add(
        MockStatRecord(
          eventType: eventType,
          installId: installId,
          platform: platform,
          appVersion: appVersion,
          occurredAt: occurredAt,
        ),
      );
    }

    request.response.statusCode = 200;
    request.response.headers.contentType = ContentType.json;
    request.response.write(
      jsonEncode(<String, Object?>{
        'ok': true,
        'accepted': acceptedCount,
        'rejected': rejected,
      }),
    );
    await request.response.close();
  }

  static String _shanghaiDate(DateTime instant) {
    final shanghai = instant.toUtc().add(const Duration(hours: 8));
    final m = shanghai.month.toString().padLeft(2, '0');
    final d = shanghai.day.toString().padLeft(2, '0');
    return '${shanghai.year}-$m-$d';
  }

  static final RegExp _uuidV4 = RegExp(
    r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
  );

  /// 平台白名单。第一阶段服务端只接受 `android`（见任务书「平台：android」），
  /// Mock 按同一口径校验，避免测试用例用 `ios` 之类的值蒙混过关。
  static final RegExp _platformPattern = RegExp(r'^android$');

  /// 清空所有状态（同一实例内多轮测试复用）。
  void reset() {
    receivedRequests.clear();
    accepted.clear();
    _windowHits.clear();
    _seenInstall.clear();
    _seenActiveDates.clear();
    failure = MockStatFailure.none;
  }
}

/// 手动联调入口：`dart run tool/mock_stat_server.dart [port]`。
Future<void> main(List<String> args) async {
  final port = args.isEmpty ? 8787 : int.tryParse(args.first) ?? 8787;
  final server = MockStatServer();
  await server.start(port: port);
  // ignore: avoid_print
  print('Mock /api/stat listening on ${server.endpoint}');
  // ignore: avoid_print
  print('Ctrl+C 停止。每个请求的 events 会打印在下面。');

  // 每 2 秒打印一次累计统计，便于人眼观察。
  Timer.periodic(const Duration(seconds: 2), (_) {
    // ignore: avoid_print
    print(
      'requests=${server.requestCount} events=${server.receivedEventCount} '
      'accepted=${server.accepted.length}',
    );
  });
}
