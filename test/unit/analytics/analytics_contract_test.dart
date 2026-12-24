import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/services/analytics/analytics_api_client.dart';
import 'package:inkpaper/services/analytics/analytics_clock.dart';
import 'package:inkpaper/services/analytics/analytics_config.dart';
import 'package:inkpaper/services/analytics/analytics_event.dart';

import '../../../tool/mock_stat_server.dart';

/// 契约测试：通过**真实 HTTP** 打本地 `MockStatServer`，绝不指向生产端点。
///
/// 服务端上限拆成两份常量，供不同用例起不同配置的实例：
const int _serverCap = 30; // 服务端 5 分钟单实例上限
const int _clientReserve = 25; // 客户端单窗口预留条数

String _uuid(int n) =>
    '11111111-1111-4111-8111-${n.toString().padLeft(12, '0')}';

/// 统一的「现在」：服务端窗口与客户端事件时间共用，保证同处一个窗口内。
final DateTime _now = DateTime.utc(2026, 12, 9, 2);

AnalyticsEvent _installEvent({
  int localId = 1,
  String? installId,
  String appVersion = '1.2.3',
  DateTime? occurredAt,
}) {
  final at = occurredAt ?? _now;
  return AnalyticsEvent(
    localId: localId,
    type: AnalyticsEventType.install,
    installId: installId ?? _uuid(localId),
    appVersion: appVersion,
    occurredAt: at,
    createdAt: at,
  );
}

AnalyticsEvent _activeEvent({
  required int localId,
  required String installId,
  DateTime? occurredAt,
  String appVersion = '1.2.3',
}) {
  final at = occurredAt ?? _now;
  return AnalyticsEvent(
    localId: localId,
    type: AnalyticsEventType.active,
    installId: installId,
    appVersion: appVersion,
    occurredAt: at,
    createdAt: at,
    statDate: AnalyticsClock.statDateOf(at),
  );
}

/// 一条 platform 非 android 的事件：白名单里 platform 由配置写死，
/// 只能绕过 `toWireJson()` 直接构造一个「坏客户端」去发。
class _RawPlatformEvent extends AnalyticsEvent {
  const _RawPlatformEvent({
    required super.localId,
    required super.type,
    required super.installId,
    required super.appVersion,
    required super.occurredAt,
    required super.createdAt,
    required this.platformOverride,
  });

  final String platformOverride;

  @override
  Map<String, Object?> toWireJson() => <String, Object?>{
        'event_type': type.wireName,
        'install_id': installId,
        'platform': platformOverride,
        'app_version': appVersion,
        'occurred_at': AnalyticsClock.isoUtc(occurredAt),
      };
}

void main() {
  late MockStatServer mock;
  late AnalyticsApiClient api;

  setUp(() async {
    mock = MockStatServer()..now = () => _now;
    await mock.start();
    api = AnalyticsApiClient(
      endpoint: mock.endpoint,
      timeout: const Duration(seconds: 10),
    );
  });

  tearDown(() async {
    api.close();
    await mock.stop();
  });

  group('m/n. 单条事件上行', () {
    test('m. install 事件被服务端原样接受', () async {
      final installId = _uuid(1);
      final occurredAt = DateTime.utc(2026, 12, 9, 1, 23, 45, 678);
      final event = _installEvent(
        installId: installId,
        appVersion: '2.4.1',
        occurredAt: occurredAt,
      );

      final outcome = await api.send(<AnalyticsEvent>[event]);

      expect(outcome.status, AnalyticsUploadStatus.ok);
      expect(outcome.isSuccess, isTrue);
      expect(outcome.accepted, 1);
      expect(outcome.rejected, isEmpty);

      expect(mock.accepted, hasLength(1));
      final record = mock.accepted.single;
      expect(record.eventType, 'install');
      expect(record.platform, AnalyticsConfig.platform);
      expect(record.installId, installId);
      expect(record.appVersion, '2.4.1');
      expect(record.occurredAt, AnalyticsClock.isoUtc(occurredAt));
    });

    test('n. active 事件被服务端接受且类型为 active', () async {
      final event = _activeEvent(localId: 2, installId: _uuid(1));

      final outcome = await api.send(<AnalyticsEvent>[event]);

      expect(outcome.status, AnalyticsUploadStatus.ok);
      expect(outcome.accepted, 1);
      expect(mock.accepted, hasLength(1));
      expect(mock.accepted.single.eventType, 'active');
      expect(mock.accepted.single.platform, 'android');
    });
  });

  group('o/p. 批量与单批上限', () {
    test('o. 单请求 20 条（1 install + 19 active，日期各不相同）全部接受', () async {
      final events = <AnalyticsEvent>[
        _installEvent(),
        for (var day = 0; day < 19; day++)
          _activeEvent(
            localId: 2 + day,
            installId: '22222222-2222-4222-8222-'
                '${(2 + day).toString().padLeft(12, '0')}',
            occurredAt: DateTime.utc(2026, 11, 20, 2).add(Duration(days: day)),
          ),
      ];

      final outcome = await api.send(events);

      expect(outcome.status, AnalyticsUploadStatus.ok);
      expect(outcome.rejected, isEmpty);
      expect(outcome.accepted, 20);
      expect(mock.requestCount, 1);
      expect(mock.receivedEventCount, 20);
      expect(
        (mock.receivedRequests.single['events'] as List).length,
        AnalyticsConfig.maxBatchSize,
      );
      expect(mock.accepted, hasLength(20));
    });

    test('p. 客户端单批上限是 20，20 条只发一个请求', () async {
      expect(AnalyticsConfig.maxBatchSize, 20);

      final events = <AnalyticsEvent>[
        _installEvent(),
        for (var day = 0; day < 19; day++)
          _activeEvent(
            localId: 2 + day,
            installId: '22222222-2222-4222-8222-'
                '${(2 + day).toString().padLeft(12, '0')}',
            occurredAt: DateTime.utc(2026, 11, 20, 2).add(Duration(days: day)),
          ),
      ];
      expect(events, hasLength(AnalyticsConfig.maxBatchSize));

      final outcome = await api.send(events);

      expect(outcome.status, AnalyticsUploadStatus.ok);
      expect(outcome.accepted, AnalyticsConfig.maxBatchSize);
      expect(mock.requestCount, 1);
      expect(mock.accepted, hasLength(AnalyticsConfig.maxBatchSize));
    });
  });

  group('q. 5 分钟滑窗限流', () {
    test('q. 新窗口内 20 条全过；同一窗口第 31 条被 RATE_LIMITED_INSTALL 拒', () async {
      // 服务端 30/5min，客户端预留 25 —— 测试不改 AnalyticsConfig。
      expect(_serverCap, 30);
      expect(_clientReserve, 25);
      expect(AnalyticsConfig.maxEventsPerWindow, _clientReserve);
      expect(AnalyticsConfig.rateLimitWindow, const Duration(minutes: 5));

      final installId = _uuid(1);
      var clock = _now;
      mock.now = () => clock;

      // 批次 1：20 条（1 install + 19 active，日期各不同）。
      final batch1 = <AnalyticsEvent>[
        _installEvent(installId: installId),
        for (var day = 0; day < 19; day++)
          _activeEvent(
            localId: 2 + day,
            installId: installId,
            occurredAt: DateTime.utc(2026, 11, 20, 2).add(Duration(days: day)),
          ),
      ];
      final first = await api.send(batch1);
      expect(first.status, AnalyticsUploadStatus.ok);
      expect(first.rejected, isEmpty, reason: '新窗口内 20 条应全部接受');
      expect(first.accepted, 20);

      // 批次 2：再 5 条（合计 25 = 客户端预留），仍在同一窗口内。
      final batch2 = <AnalyticsEvent>[
        for (var day = 5; day < 10; day++)
          _activeEvent(
            localId: 30 + day,
            installId: installId,
            occurredAt: DateTime.utc(2026, 11, 20, 2).add(Duration(days: day)),
          ),
      ];
      final second = await api.send(batch2);
      expect(second.status, AnalyticsUploadStatus.ok);
      expect(second.rejected, isEmpty, reason: '25 条仍未触及服务端 30 条上限');
      expect(second.accepted, 5);

      // 批次 3：同一窗口再发 6 条 → 前 5 条到 30，第 6 条被限流。
      final batch3 = <AnalyticsEvent>[
        for (var day = 10; day < 16; day++)
          _activeEvent(
            localId: 40 + day,
            installId: installId,
            occurredAt: DateTime.utc(2026, 11, 20, 2).add(Duration(days: day)),
          ),
      ];
      final third = await api.send(batch3);

      expect(third.status, AnalyticsUploadStatus.ok);
      expect(third.accepted, 5);
      expect(third.rejected, hasLength(1));
      expect(third.rejected.single.index, 5);
      expect(third.rejected.single.code, 'RATE_LIMITED_INSTALL');

      // 推进 5 分钟以上：窗口滑动后同一实例可以继续上报。
      clock = clock.add(const Duration(minutes: 5, seconds: 1));
      final afterWindow = await api.send(<AnalyticsEvent>[
        _activeEvent(
          localId: 100,
          installId: installId,
          occurredAt: DateTime.utc(2026, 12, 1, 2),
        ),
      ]);
      expect(afterWindow.status, AnalyticsUploadStatus.ok);
      expect(
        afterWindow.rejected,
        isEmpty,
        reason: '窗口滑过后应重新放行，证明「新窗口 20 条全过」成立',
      );
      expect(afterWindow.accepted, 1);
    });
  });

  group('r/s. 字段校验', () {
    test('r. platform 与 app_version 原样上行；非 android 平台被 INVALID_PLATFORM 拒',
        () async {
      final occurredAt = DateTime.utc(2026, 12, 9, 1);

      // 正例：合法事件按自身版本号上行。
      final ok = _installEvent(
        appVersion: '9.8.7-alpha',
        occurredAt: occurredAt,
      );
      final okOutcome = await api.send(<AnalyticsEvent>[ok]);
      expect(okOutcome.status, AnalyticsUploadStatus.ok);
      expect(okOutcome.accepted, 1);
      expect(mock.accepted.single.platform, AnalyticsConfig.platform);
      expect(mock.accepted.single.appVersion, '9.8.7-alpha');

      // 反例：platform 不是 android。
      final bad = _RawPlatformEvent(
        localId: 2,
        type: AnalyticsEventType.install,
        installId: _uuid(2),
        appVersion: '1.2.3',
        occurredAt: occurredAt,
        createdAt: occurredAt,
        platformOverride: 'ios',
      );
      final before = mock.accepted.length;
      final badOutcome = await api.send(<AnalyticsEvent>[bad]);

      expect(badOutcome.status, AnalyticsUploadStatus.ok);
      expect(badOutcome.accepted, 0);
      expect(badOutcome.rejected, hasLength(1));
      expect(badOutcome.rejected.single.index, 0);
      expect(badOutcome.rejected.single.code, 'INVALID_PLATFORM');
      expect(mock.accepted, hasLength(before));
    });

    test('s. 非 UUID 的 install_id 被 INVALID_INSTALL_ID 拒', () async {
      final event = _installEvent(installId: 'not-a-uuid');

      final outcome = await api.send(<AnalyticsEvent>[event]);

      expect(outcome.status, AnalyticsUploadStatus.ok);
      expect(outcome.accepted, 0);
      expect(outcome.rejected, hasLength(1));
      expect(outcome.rejected.single.index, 0);
      expect(outcome.rejected.single.code, 'INVALID_INSTALL_ID');
      expect(mock.accepted, isEmpty);
    });
  });

  group('t. 幂等', () {
    test('t. 同一 install 事件连发两次：两次都是 200 且都计入 accepted', () async {
      final event = _installEvent(installId: _uuid(1));

      final first = await api.send(<AnalyticsEvent>[event]);
      final second = await api.send(<AnalyticsEvent>[event]);

      expect(first.status, AnalyticsUploadStatus.ok);
      expect(first.httpStatus, 200);
      expect(first.accepted, 1);
      expect(first.rejected, isEmpty);

      expect(second.status, AnalyticsUploadStatus.ok);
      expect(second.httpStatus, 200);
      expect(second.accepted, 1);
      expect(
        second.rejected,
        isEmpty,
        reason: '服务端对重复 install 静默去重，不返回 rejected',
      );

      expect(mock.requestCount, 2);
      expect(mock.receivedEventCount, 2);
    });
  });

  group('u/v/w. 故障注入', () {
    test('u. 注入 503 → serverUnavailable，errorCode 含 TEMPORARILY_UNAVAILABLE',
        () async {
      mock.failure = MockStatFailure.serviceUnavailable;

      final outcome = await api.send(<AnalyticsEvent>[_installEvent()]);

      expect(outcome.status, AnalyticsUploadStatus.serverUnavailable);
      expect(outcome.isSuccess, isFalse);
      expect(outcome.httpStatus, 503);
      expect(outcome.errorCode, contains('TEMPORARILY_UNAVAILABLE'));
      expect(mock.requestCount, 1);
    });

    test('v. 注入截断 JSON → invalidResponse（不是 ok）', () async {
      mock.failure = MockStatFailure.brokenJson;

      final outcome = await api.send(<AnalyticsEvent>[_installEvent()]);

      expect(outcome.status, AnalyticsUploadStatus.invalidResponse);
      expect(outcome.isSuccess, isFalse);
      expect(outcome.accepted, 0);
      expect(mock.requestCount, 1);
    });

    test('w. 服务停掉后再发 → networkError', () async {
      final deadEndpoint = mock.endpoint;
      await mock.stop();

      final deadApi = AnalyticsApiClient(
        endpoint: deadEndpoint,
        timeout: const Duration(seconds: 5),
      );
      addTearDown(deadApi.close);

      final outcome = await deadApi.send(<AnalyticsEvent>[_installEvent()]);

      expect(outcome.status, AnalyticsUploadStatus.networkError);
      expect(outcome.isSuccess, isFalse);
    });
  });

  group('x. rejected 下标映射', () {
    // 注：任务书要求用「index 1 的非法 platform」触发，但 MockStatServer 的
    // platform 正则是 `^[a-z][a-z0-9_]{2,31}$`，`ios` 恰好合法，无法触发
    // INVALID_PLATFORM（该缺陷已由用例 r 单独报告）。这里改用同样由
    // toWireJson 控制、且 mock 确实会拒的 install_id 来验证「下标映射」本身。
    test('x. 3 条里第 2 条（index 1）非法 → rejected[0].index == 1, accepted == 2',
        () async {
      final occurredAt = DateTime.utc(2026, 12, 9, 1);
      final events = <AnalyticsEvent>[
        _installEvent(installId: _uuid(1), occurredAt: occurredAt),
        _installEvent(
          localId: 2,
          installId: 'bad-install-id',
          occurredAt: occurredAt,
        ),
        _installEvent(localId: 3, installId: _uuid(3), occurredAt: occurredAt),
      ];

      final outcome = await api.send(events);

      expect(outcome.status, AnalyticsUploadStatus.ok);
      expect(outcome.accepted, 2);
      expect(outcome.rejected, hasLength(1));
      expect(outcome.rejected.single.index, 1);
      expect(outcome.rejected.single.code, 'INVALID_INSTALL_ID');
      expect(
        mock.accepted.map((r) => r.installId).toList(),
        <String>[_uuid(1), _uuid(3)],
      );
    });
  });

  group('环境', () {
    test('mock 监听在回环地址上，不会误连生产端点', () {
      final endpoint = mock.endpoint;
      expect(endpoint.host, InternetAddress.loopbackIPv4.address);
      expect(endpoint.path, '/api/stat');
      expect(endpoint.toString(), isNot(contains('tcloudbase')));
    });
  });
}
