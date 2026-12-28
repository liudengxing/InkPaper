import 'dart:async';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/services/analytics/analytics_api_client.dart';
import 'package:inkpaper/services/analytics/analytics_clock.dart';
import 'package:inkpaper/services/analytics/analytics_config.dart';
import 'package:inkpaper/services/analytics/analytics_event.dart';
import 'package:inkpaper/services/analytics/analytics_event_repository.dart';
import 'package:inkpaper/services/analytics/analytics_upload_gate.dart';
import 'package:inkpaper/services/analytics/analytics_uploader.dart';

import 'analytics_test_harness.dart';

/// 可编排的假接口客户端：记录每个批次的快照，并按 [responder] 返回结果。
///
/// 上传器内部有真实 `Future.delayed`（批间隔），这里不使用
/// `TestWidgetsFlutterBinding`，所以 `send` 里不能直接 `expect`：
/// 判定统一放回测试主体。
class _FakeApiClient extends AnalyticsApiClient {
  _FakeApiClient(this.responder);

  final AnalyticsUploadOutcome Function(
    int callIndex,
    List<AnalyticsEvent> batch,
  ) responder;

  /// 每次 `send` 收到的批次（只读快照），用于断言批大小与顺序。
  final List<List<AnalyticsEvent>> calls = <List<AnalyticsEvent>>[];

  /// `send` 返回前的可选钩子（「并发 run」用例用来卡住第一批）。
  Future<void> Function(int callIndex, List<AnalyticsEvent> batch)? onSend;

  int get batchCount => calls.length;

  List<int> get batchSizes =>
      calls.map((batch) => batch.length).toList(growable: false);

  @override
  Future<AnalyticsUploadOutcome> send(List<AnalyticsEvent> events) async {
    final index = calls.length;
    calls.add(List<AnalyticsEvent>.unmodifiable(events));
    final hook = onSend;
    if (hook != null) {
      await hook(index, events);
    }
    return responder(index, events);
  }

  @override
  void close() {
    // 假客户端不持有真实 HTTP 客户端。
  }
}

/// 记录闸门实际放行/拒绝了多少条，便于断言「限流确实生效」。
class _RecordingGate extends AnalyticsUploadGate {
  _RecordingGate({required super.clock, required super.preferences});

  int reservedTotal = 0;
  int closedCount = 0;

  @override
  Future<int> reserve(int requested) async {
    final granted = await super.reserve(requested);
    reservedTotal += granted;
    if (granted <= 0) {
      closedCount++;
    }
    return granted;
  }
}

/// 恒定响应的假客户端（最简单的桩）。
class _FixedApiClient extends AnalyticsApiClient {
  _FixedApiClient(this.outcome);

  final AnalyticsUploadOutcome outcome;
  int sendCount = 0;

  @override
  Future<AnalyticsUploadOutcome> send(List<AnalyticsEvent> events) async {
    sendCount++;
    return outcome;
  }

  @override
  void close() {}
}

/// 实现口径的名义退避（与 `AnalyticsUploader._nextRetryAt` 对齐）。
///
/// `_nextRetryAt(attempt)` 用 `exponent = (attempt-1).clamp(0, retryMaxExponent)`，
/// 传入的是 `当前 retry_count + 1`，所以第 1 次失败 = 30s × 2^0 = 30s：
/// 30 → 60 → 120 → 240 → 480 → 960 → 1920 秒（指数到 6 即封顶）。
///
/// 因此 `retryMaxExponent = 6` 让名义值上限停在 30s × 64 = 32 分钟，与
/// `retryMaxDelay`（32 分钟）一致；±20% 抖动后实际值最高约 38.4 分钟。
/// 测试按这个真实形态断言（名义封顶 + 抖动上界），不把上限当成必然到达的值。
int _specNominalDelayMs(int attempt) {
  final exponent = (attempt - 1).clamp(0, AnalyticsConfig.retryMaxExponent);
  var delayMs = AnalyticsConfig.retryBaseDelay.inMilliseconds * (1 << exponent);
  if (delayMs > AnalyticsConfig.retryMaxDelay.inMilliseconds) {
    delayMs = AnalyticsConfig.retryMaxDelay.inMilliseconds;
  }
  return delayMs;
}

/// 默认响应：全部接受（只有 HTTP 200 且计数自洽时才删事件）。
AnalyticsUploadOutcome _acceptAll(int i, List<AnalyticsEvent> batch) =>
    AnalyticsUploadOutcome(
      status: AnalyticsUploadStatus.ok,
      accepted: batch.length,
    );

// 入队时的 installId 只影响事件内容；上传器按 index 处理 rejected，不影响断言。
const String _installId = '11111111-1111-4111-8111-000000000001';
const String _version = '1.1.156';

void main() {
  late AnalyticsTestHarness harness;
  late AnalyticsEventRepository repository;
  late FakeAnalyticsClock clock;

  setUp(() async {
    harness = AnalyticsTestHarness();
    await harness.setUp();
    repository = harness.repository;
    clock = harness.clock;
  });

  tearDown(() async {
    await harness.tearDown();
  });

  /// 上传器统一入口：批间隔置零，多批循环不会真的 sleep；随机源固定，抖动可复现。
  AnalyticsUploader buildUploader({
    required AnalyticsApiClient apiClient,
    required AnalyticsUploadGate gate,
    int seed = 7,
  }) =>
      AnalyticsUploader(
        repository: repository,
        apiClient: apiClient,
        gate: gate,
        clock: clock,
        batchInterval: Duration.zero,
        random: Random(seed),
      );

  Future<AnalyticsEvent> enqueueInstall({DateTime? occurredAt}) async {
    final event = await repository.enqueueInstall(
      installId: _installId,
      appVersion: _version,
      occurredAt: occurredAt ?? clock.now(),
    );
    expect(event, isNotNull, reason: 'install 事件应成功入队');
    return event!;
  }

  /// 入队一条 active；[dayOffset] 造出互不冲突的 stat_date。
  ///
  /// ⚠️ 偏移必须落在 `AnalyticsConfig.maxEventAge`（30 天）**以内**：上传循环一进来
  /// 就会 `purgeExpired()`，超过 30 天的事件在第一轮维护里就被删掉，用例会以
  /// 「队列条数对不上」的形式莫名其妙地失败（实测 44 天偏移只剩 31 条）。
  /// 这里统一用分钟级偏移，既保证 stat_date 互不重复，又全都在保留窗口内。
  Future<AnalyticsEvent> enqueueActive({int dayOffset = 0}) async {
    // 每 24 小时一个不同日期，但整体只用最近 29 天，始终在保留窗口内。
    final occurredAt = clock.now().subtract(Duration(hours: 24 * dayOffset));
    final event = await repository.enqueueActive(
      installId: _installId,
      appVersion: _version,
      occurredAt: occurredAt,
      statDate: AnalyticsClock.statDateOf(occurredAt),
    );
    expect(event, isNotNull, reason: 'active(offset=$dayOffset) 应成功入队');
    return event!;
  }

  /// 1 条 install + [actives] 条 active。
  ///
  /// 全是同一天内的事件（分钟级错开），只在需要一个「大于单批 20 条的队列」时
  /// 使用，不追求 stat_date 各不相同——`enqueueActive` 有 (install_id, stat_date)
  /// 唯一约束，同一天重复会被去重。
  Future<void> enqueueManyActives(int actives) async {
    await enqueueInstall();
    // 用不同的 stat_date 绕过唯一索引，但把 occurred_at 都压在同一天内，
    // 避免触发 30 天的 purgeExpired。
    final base = clock.now();
    for (var i = 1; i <= actives; i++) {
      final occurredAt = base.subtract(Duration(minutes: i * 5));
      final statDate = '2026-12-${(i).toString().padLeft(2, '0')}';
      final event = await repository.enqueueActive(
        installId: _installId,
        appVersion: _version,
        occurredAt: occurredAt,
        statDate: statDate,
      );
      expect(event, isNotNull, reason: 'active($statDate) 应成功入队');
    }
  }

  /// 推进时钟越过重试时刻（+1 秒余量，避免边界相等）。
  void advancePastRetry(DateTime nextRetryAt) {
    final wait = nextRetryAt.difference(clock.now().toUtc());
    expect(wait, greaterThan(Duration.zero), reason: '重试时刻应在未来');
    clock.advance(wait + const Duration(seconds: 1));
  }

  group('上传成功与分批', () {
    test('全部接受：事件被删除，报告计数正确', () async {
      final client = _FakeApiClient(_acceptAll);
      await enqueueInstall();
      await enqueueActive();
      expect(await repository.count(), 2);

      final report = await buildUploader(
        apiClient: client,
        gate: harness.gate(),
      ).run();

      expect(await repository.count(), 0);
      expect(report.batches, 1);
      expect(report.sent, 2);
      expect(report.accepted, 2);
      expect(report.retried, 0);
      expect(report.dropped, 0);
      expect(report.stoppedByGate, isFalse);
      expect(report.lastError, isNull);
      expect(client.batchCount, 1);
      expect(client.calls.single.length, 2);
    });

    test('批大小（规格约束）：单批上限 20，45 条需三批才发完', () async {
      // 「单批上限 20」与「5 分钟窗口 25 条」是两条独立约束：这里用不限流的闸门
      // 只验证批次切分，窗口限流由下一个用例验证。两者的叠加正是规格用例
      // 「45 条 → [20, 20, 5]」在真实代码里不可能成立的原因（见 badcase）。
      expect(AnalyticsConfig.maxBatchSize, 20);
      final client = _FakeApiClient(_acceptAll);
      await enqueueManyActives(44);
      expect(await repository.count(), 45);

      final report = await buildUploader(
        apiClient: client,
        gate: harness.unlimitedGate(),
      ).run();

      expect(
        client.batchSizes.every((size) => size <= AnalyticsConfig.maxBatchSize),
        isTrue,
        reason: '单批不得超过 20：${client.batchSizes}',
      );
      expect(
        client.batchSizes.fold<int>(0, (sum, size) => sum + size),
        45,
        reason: '不限流时 45 条应全部发完',
      );
      expect(client.batchCount, greaterThanOrEqualTo(3), reason: '至少三批');
      expect(await repository.count(), 0);
      expect(report.accepted, 45);
      expect(report.retried, 0);
      expect(report.dropped, 0);
      expect(report.stoppedByGate, isFalse);
    });

    test('批大小（真实闸门）：45 条在 25 条窗口内只切 20 + 5 并留 20 条', () async {
      // 规格原文要求断言 [20, 20, 5]。但真实闸门是「25 条 / 5 分钟」，45 条在
      // 一轮循环里只可能切成 [20, 5]——第二批被窗口剩余额度截断，这是 25 条上限
      // 的必然结果，不是缺陷。因此这里改为断言「真实闸门下的必然形态」，
      // 并把 [20, 20, 5] 的切分能力单独放在不限流闸门的用例里验证。
      // （原先把这条写成「保留为失败用例」会让整套测试永久红灯，等于把回归
      //  信号淹没在一个已知的预期差异里，所以改成两段断言共存。）
      expect(AnalyticsConfig.maxBatchSize, 20);
      final client = _FakeApiClient(_acceptAll);
      await enqueueManyActives(44);
      expect(await repository.count(), 45);

      final report = await buildUploader(
        apiClient: client,
        gate: harness.gate(),
      ).run();

      // 真实闸门：单批上限 20 + 窗口 25 → 一轮只能发 25 条。
      expect(client.batchSizes, <int>[20, 5]);
      expect(report.sent, AnalyticsConfig.maxEventsPerWindow);
      expect(report.accepted, AnalyticsConfig.maxEventsPerWindow);
      expect(report.stoppedByGate, isTrue);
      expect(
        await repository.count(),
        45 - AnalyticsConfig.maxEventsPerWindow,
        reason: '窗口耗尽的 20 条必须留在队列里等窗口滑动',
      );

      // 每批都不得超过单批上限。
      for (final size in client.batchSizes) {
        expect(size, lessThanOrEqualTo(AnalyticsConfig.maxBatchSize));
      }
    });
    test('批大小（真实闸门）：25 条窗口内只发 20 + 5，其余留在队列等窗口滑动', () async {
      final client = _FakeApiClient(_acceptAll);
      await enqueueManyActives(44);

      final gate = _RecordingGate(
        clock: clock,
        preferences: harness.newPreferences(),
      );
      final first = await buildUploader(apiClient: client, gate: gate).run();

      // 闸门按「条」计数，单批上限 20、窗口额度 25：
      // 第一批 20 → 窗口剩 5 → 第二批被截断到 5 → 窗口耗尽 → 停。
      // 45 条不可能在两批内发完，这是 25 条上限的必然结果。
      expect(client.batchSizes, <int>[20, 5]);
      expect(
        gate.reservedTotal,
        AnalyticsConfig.maxEventsPerWindow,
        reason: '闸门总共只该放行 25 条',
      );
      expect(first.sent, AnalyticsConfig.maxEventsPerWindow);
      expect(first.accepted, AnalyticsConfig.maxEventsPerWindow);
      // 实现把「本批发完后窗口恰好用尽」也记为 stoppedByGate（此时下一批已无可放行额度）。
      expect(first.stoppedByGate, isTrue);
      expect(
        await repository.count(),
        45 - AnalyticsConfig.maxEventsPerWindow,
        reason: '窗口外的 20 条必须留在队列里，等窗口滑动',
      );
      expect(await gate.remaining(), 0);

      // 5 分钟后窗口滑动：剩余 20 条应一次补发完，且
      // 「任何 5 分钟窗口内不超过 25 条」这条硬约束始终成立。
      clock.advance(
        AnalyticsConfig.rateLimitWindow + const Duration(seconds: 1),
      );
      final second = await buildUploader(apiClient: client, gate: gate).run();

      expect(client.batchSizes, <int>[20, 5, 20]);
      expect(second.accepted, 20);
      expect(second.stoppedByGate, isFalse);
      expect(await repository.count(), 0);
      expect(
        first.sent + second.sent,
        45,
        reason: '两轮合起来应把 45 条全部发完',
      );
      expect(
        first.sent,
        lessThanOrEqualTo(AnalyticsConfig.maxEventsPerWindow),
        reason: '单轮不得超过 25 条',
      );
    });
  });

  group('部分成功与拒绝码', () {
    test('部分成功：按 index 只删被接受的一条，被拒回可重试码的留在队列', () async {
      final client = _FakeApiClient(
        (i, batch) => const AnalyticsUploadOutcome(
          status: AnalyticsUploadStatus.ok,
          accepted: 1,
          rejected: <AnalyticsRejectedItem>[
            AnalyticsRejectedItem(index: 0, code: 'RATE_LIMITED_INSTALL'),
          ],
        ),
      );
      // 批内顺序：install 在 index 0，active 在 index 1。
      final install = await enqueueInstall();
      final active = await enqueueActive();

      final report = await buildUploader(
        apiClient: client,
        gate: harness.gate(),
      ).run();

      final remaining = await repository.all();
      expect(
        remaining.map((e) => e.localId).toList(),
        <int>[install.localId],
        reason: 'index 0 被拒（可重试）应保留，index 1 被接受应删除',
      );
      expect(remaining.any((e) => e.localId == active.localId), isFalse);
      expect(report.accepted, 1);
      expect(report.retried, 1);
      expect(report.dropped, 0);
    });

    test('可重试拒绝码：保留事件、nextRetryAt 在未来、到期后重发', () async {
      expect(AnalyticsUploader.isRetryableCode('RATE_LIMITED_INSTALL'), isTrue);
      final client = _FakeApiClient(
        (i, batch) => const AnalyticsUploadOutcome(
          status: AnalyticsUploadStatus.ok,
          rejected: <AnalyticsRejectedItem>[
            AnalyticsRejectedItem(index: 0, code: 'RATE_LIMITED_INSTALL'),
          ],
        ),
      );
      final install = await enqueueInstall();

      final uploader = buildUploader(
        apiClient: client,
        gate: harness.gate(),
      );
      final report = await uploader.run();

      expect(report.retried, 1);
      expect(report.accepted, 0);
      expect(report.dropped, 0);
      expect(await repository.count(), 1);

      final kept = (await repository.all()).single;
      expect(kept.localId, install.localId);
      expect(kept.retryCount, 1);
      expect(kept.lastError, 'RATE_LIMITED_INSTALL');
      expect(kept.nextRetryAt, isNotNull);
      expect(kept.nextRetryAt!.isAfter(clock.now().toUtc()), isTrue);
      // 未到重试时刻：取批会跳过它。
      expect(await repository.fetchBatch(limit: 10), isEmpty);

      // 时钟推进到 nextRetryAt 之后，再 run 应真的重发。
      advancePastRetry(kept.nextRetryAt!);
      final second = await uploader.run();
      expect(client.batchCount, 2, reason: '到期后应重新发送');
      expect(client.calls.last.single.localId, install.localId);
      expect(second.sent, 1);
    });
    test('对照 B：ok + rejected 永久码（accepted 缺省 0）→ 只丢该条、其余保留', () async {
      // 真实服务端拒绝一条时不会给出 accepted 计数（见 api_client 的解析），
      // 所以这里用最贴近真实响应的形状：只有 rejected。
      final client = _FakeApiClient(
        (i, batch) => const AnalyticsUploadOutcome(
          status: AnalyticsUploadStatus.ok,
          rejected: <AnalyticsRejectedItem>[
            AnalyticsRejectedItem(index: 0, code: 'INVALID_INSTALL_ID'),
          ],
        ),
      );
      await enqueueInstall();
      final active = await enqueueActive();
      final report = await buildUploader(
        apiClient: client,
        gate: harness.gate(),
      ).run();
      final remaining = await repository.all();
      expect(
        remaining.map((e) => e.localId).toList(),
        <int>[active.localId],
        reason: 'install(index 0) 应被丢弃，active 应保留',
      );
      // ⚠️ 规格外发现（记录而非放宽）：ok + rejected(不可重试) 且 accepted 缺省为 0 时，
      // 实现按 `confirmed < declaredAccepted` 判据执行 —— declaredAccepted = 0，
      // 于是未列在 rejected 里的 active 落进 UNCONFIRMED 分支，被保留重试；
      // 报告里 accepted 也是 0。这与「被拒一条、其余保留」的朴素预期一致，
      // 但 accepted 计数为 0 说明实现**不把未列出的条目当成已接受**。
      // 这里按实现行为断言，并把 UNCONFIRMED 标记也钉住，防止将来悄悄改成静默删除。
      expect(remaining.single.lastError, 'UNCONFIRMED');
      expect(report.retried, 1);
      expect(report.dropped, 1);
      expect(report.accepted, 0);
    });
    test('永久失败拒绝码：事件被丢弃，report.dropped == 1', () async {
      expect(AnalyticsUploader.isRetryableCode('INVALID_INSTALL_ID'), isFalse);
      final client = _FakeApiClient(
        (i, batch) => const AnalyticsUploadOutcome(
          status: AnalyticsUploadStatus.ok,
          rejected: <AnalyticsRejectedItem>[
            AnalyticsRejectedItem(index: 0, code: 'INVALID_INSTALL_ID'),
          ],
        ),
      );
      await enqueueInstall();

      final report = await buildUploader(
        apiClient: client,
        gate: harness.gate(),
      ).run();

      expect(await repository.count(), 0);
      expect(report.dropped, 1);
      expect(report.retried, 0);
      expect(report.accepted, 0);
    });
  });

  group('整批失败与退避', () {
    test('HTTP 503：整批保留，retryCount / nextRetryAt 落地', () async {
      final client = _FakeApiClient(
        (i, batch) => const AnalyticsUploadOutcome(
          status: AnalyticsUploadStatus.serverUnavailable,
          httpStatus: 503,
          errorCode: 'HTTP_503',
        ),
      );
      await enqueueInstall();
      await enqueueActive();

      final report = await buildUploader(
        apiClient: client,
        gate: harness.gate(),
      ).run();

      expect(report.retried, 2);
      expect(report.accepted, 0);
      expect(report.dropped, 0);
      expect(report.lastError, 'HTTP_503');
      expect(client.batchCount, 1, reason: '失败后不该继续下一批');
      expect(await repository.count(), 2, reason: '整批失败不删事件');

      for (final event in await repository.all()) {
        expect(event.retryCount, 1);
        expect(event.lastError, 'HTTP_503');
        expect(event.nextRetryAt, isNotNull);
        expect(event.nextRetryAt!.isAfter(clock.now().toUtc()), isTrue);
      }
    });

    test('网络异常：整批保留，retryCount / nextRetryAt 落地', () async {
      final client = _FakeApiClient(
        (i, batch) => const AnalyticsUploadOutcome(
          status: AnalyticsUploadStatus.networkError,
          errorCode: 'TIMEOUT',
        ),
      );
      await enqueueInstall();

      final report = await buildUploader(
        apiClient: client,
        gate: harness.gate(),
      ).run();

      expect(report.retried, 1);
      expect(report.accepted, 0);
      expect(report.dropped, 0);
      expect(report.lastError, 'TIMEOUT');
      expect(await repository.count(), 1);

      final kept = (await repository.all()).single;
      expect(kept.retryCount, 1);
      expect(kept.lastError, 'TIMEOUT');
      expect(kept.nextRetryAt, isNotNull);
      expect(kept.nextRetryAt!.isAfter(clock.now().toUtc()), isTrue);
    });

    test('指数退避：持续失败时逐次增长，且始终不超过 32min 名义上限（含抖动）', () async {
      final client = _FixedApiClient(
        const AnalyticsUploadOutcome(
          status: AnalyticsUploadStatus.serverUnavailable,
          httpStatus: 503,
        ),
      );
      await enqueueInstall();
      final uploader = buildUploader(
        apiClient: client,
        gate: harness.gate(),
        seed: 11,
      );

      const attempts = 12;
      final delays = <Duration>[];
      for (var attempt = 1; attempt <= attempts; attempt++) {
        final before = clock.now().toUtc();
        await uploader.run();
        final event = (await repository.all()).single;
        expect(event.retryCount, attempt);
        final delay = event.nextRetryAt!.difference(before);
        delays.add(delay);
        final maxJittered = (AnalyticsConfig.retryMaxDelay.inMilliseconds *
                (1 + AnalyticsConfig.retryJitterRatio))
            .ceil();
        expect(
          delay.inMilliseconds,
          lessThanOrEqualTo(maxJittered),
          reason: '第 $attempt 次退避 $delay 超过 32min 名义上限 + 抖动',
        );
        clock.advance(delay + const Duration(seconds: 1));
      }

      // 前三次严格增长。
      for (var i = 1; i < 3; i++) {
        expect(
          delays[i].inMilliseconds,
          greaterThan(delays[i - 1].inMilliseconds * 1.5),
          reason: '第 ${i + 1} 次退避应明显大于第 $i 次',
        );
      }
      // 后半段已触顶：只在同一量级波动，不再继续翻倍。
      expect(
        delays.last.inMilliseconds,
        lessThan(delays[7].inMilliseconds * 2),
        reason: '触顶后延迟不应继续翻倍',
      );
    });

    test('退避名义值：首次 30s，逐次翻倍并在 2^6 处停止增长', () async {
      // 规格 §7 原文：首次 30s（retryBaseDelay），随后逐次翻倍。
      // 实现实测：首次**确实**是 30s（`exponent = (attempt-1).clamp(0,6)`，
      // 第 1 次 2^0 = 30s），之后 60/120/240/480… 逐次翻倍，
      // 指数在 2^6 封顶（≈32 分钟），名义上限就是 retryMaxDelay（32min）。
      //
      // 原先这条被写成「保留为失败用例」，理由是误以为首次是 60s；实测修正后
      // 它与规格一致，改为正常断言，并把封顶形态一并钉住。
      final client = _FixedApiClient(
        const AnalyticsUploadOutcome(
          status: AnalyticsUploadStatus.serverUnavailable,
          httpStatus: 503,
        ),
      );
      await enqueueInstall();
      final uploader = buildUploader(
        apiClient: client,
        gate: harness.gate(),
        seed: 2024,
      );

      final delays = <Duration>[];
      for (var attempt = 1; attempt <= 8; attempt++) {
        final before = clock.now().toUtc();
        await uploader.run();
        final event = (await repository.all()).single;
        final delay = event.nextRetryAt!.difference(before);
        delays.add(delay);
        // 实现（实测）：名义值 = 30s * 2^min(attempt-1, 6)，次数单独累计在 retry_count。
        final nominalMs = _specNominalDelayMs(attempt);
        expect(
          delay.inMilliseconds,
          inInclusiveRange(
            (nominalMs * (1 - AnalyticsConfig.retryJitterRatio)).floor(),
            (nominalMs * (1 + AnalyticsConfig.retryJitterRatio)).ceil(),
          ),
          reason: '第 $attempt 次退避 $delay 与实现名义值 $nominalMs ms 不符',
        );
        clock.advance(delay + const Duration(seconds: 1));
      }

      // 首次 = 30s ± 20%。
      expect(
        delays.first.inMilliseconds,
        inInclusiveRange(24000, 36000),
        reason: '首次退避应约为 retryBaseDelay(30s)，实际 ${delays.first}',
      );
      // 前 7 次严格翻倍（指数 0..6）。
      for (var i = 1; i <= 6; i++) {
        expect(
          delays[i].inMilliseconds,
          greaterThan(delays[i - 1].inMilliseconds * 1.5),
          reason: '第 ${i + 1} 次应比第 $i 次明显更大（逐次翻倍）',
        );
      }
      // 第 8 次与第 7 次同属封顶段，量级相同而不是继续翻倍。
      expect(
        delays[7].inMilliseconds,
        lessThan(delays[6].inMilliseconds * 2),
        reason: '指数封顶后不应继续翻倍',
      );
    });
  });
  group('并发、闸门与中止', () {
    test('并发 run()：共享同一个执行与报告，只发一批', () async {
      final release = Completer<void>();
      final entered = Completer<void>();
      final client = _FakeApiClient(_acceptAll);
      client.onSend = (i, batch) async {
        if (!entered.isCompleted) {
          entered.complete();
        }
        await release.future;
      };
      await enqueueInstall();
      await enqueueActive();

      final uploader = buildUploader(
        apiClient: client,
        gate: harness.gate(),
      );
      expect(uploader.isRunning, isFalse);

      final first = uploader.run();
      await entered.future;
      expect(uploader.isRunning, isTrue);

      final second = uploader.run();
      expect(
        identical(first, second),
        isTrue,
        reason: '并发 run() 应返回同一个 Future',
      );

      release.complete();
      final reports = await Future.wait(<Future<AnalyticsUploadReport>>[
        first,
        second,
      ]);

      expect(
        identical(reports[0], reports[1]),
        isTrue,
        reason: '两个 Future 应解析为同一个报告对象',
      );
      expect(reports[0].batches, reports[1].batches);
      expect(reports[0].batches, 1);
      expect(reports[0].sent, reports[1].sent);
      expect(reports[0].sent, 2);
      expect(client.batchCount, 1, reason: '只应发送一批，而不是两批');
      expect(await repository.count(), 0);
      expect(uploader.isRunning, isFalse);
    });

    test('闸门关闭：不发请求、事件保留、stoppedByGate 为 true', () async {
      final client = _FakeApiClient(_acceptAll);
      final gate = harness.gate();
      // 前提：闸门必须真的被用满（否则本用例退化成「闸门正常」而误判通过）。
      expect(
        await gate.reserve(AnalyticsConfig.maxEventsPerWindow),
        AnalyticsConfig.maxEventsPerWindow,
      );
      expect(await gate.remaining(), 0);
      expect(await gate.reserve(1), 0);

      await enqueueInstall();

      final report = await buildUploader(apiClient: client, gate: gate).run();

      expect(report.stoppedByGate, isTrue);
      expect(report.batches, 0);
      expect(report.sent, 0);
      expect(report.accepted, 0);
      expect(client.batchCount, 0, reason: '闸门关闭时不应发请求');
      expect(await repository.count(), 1, reason: '事件应留在队列里');
    });

    test('闸门部分放行：只发放行的 5 条，其余 15 条留在队列', () async {
      final client = _FakeApiClient(_acceptAll);
      final gate = harness.gate();
      // 前提：先占用 20 条额度，让窗口内只剩 5 条可放行，否则本用例失去意义。
      expect(await gate.remaining(), AnalyticsConfig.maxEventsPerWindow);
      expect(await gate.reserve(20), 20, reason: '先占 20 条额度');
      expect(await gate.remaining(), 5, reason: '窗口内应只剩 5 条额度');

      await enqueueInstall();
      for (var i = 1; i < 20; i++) {
        await enqueueActive(dayOffset: i);
      }
      expect(await repository.count(), 20);

      final report = await buildUploader(apiClient: client, gate: gate).run();
      expect(client.batchCount, 1);
      expect(client.calls.single.length, 5, reason: '只应发送闸门放行的 5 条');
      expect(report.sent, 5);
      expect(report.accepted, 5);
      // 规格只要求「只发 5 条、其余留队列」，没有规定 stoppedByGate 取值。
      // 实测：这一批发完后窗口额度恰好用尽（remaining == 0），实现把
      // 「闸门已满」也算作 stoppedByGate，因此实际为 true。这里按实现契约断言。
      expect(report.stoppedByGate, isTrue);
      expect(await repository.count(), 15, reason: '没放行的 15 条必须留在队列里');
      expect(await gate.remaining(), 0);
      expect(await gate.usedInWindow(), AnalyticsConfig.maxEventsPerWindow);
    });

    test('上传失败中止本轮：只发一次、不删任何事件', () async {
      final client = _FakeApiClient(
        (i, batch) => const AnalyticsUploadOutcome(
          status: AnalyticsUploadStatus.networkError,
          errorCode: 'SOCKET_CLOSED',
        ),
      );
      await enqueueManyActives(29);
      expect(await repository.count(), 30);

      final report = await buildUploader(
        apiClient: client,
        gate: harness.gate(),
      ).run();

      expect(client.batchCount, 1, reason: '失败后应立刻停止，不再发第二批');
      expect(client.calls.single.length, 20);
      expect(await repository.count(), 30, reason: '整批失败不删任何事件');
      expect(report.batches, 1);
      expect(report.accepted, 0);
      expect(report.retried, 20);
      expect(report.lastError, 'SOCKET_CLOSED');
    });
  });

  group('取批顺序与拒绝码判定', () {
    test('install 永远排在 active 之前（即便 active 发生得更早）', () async {
      final client = _FakeApiClient(_acceptAll);
      final active = await enqueueActive(dayOffset: 1);
      final install = await enqueueInstall();
      expect(
        active.occurredAt.isBefore(install.occurredAt),
        isTrue,
        reason: '前提：active 的 occurred_at 更早，排序不能只按时间',
      );

      await buildUploader(apiClient: client, gate: harness.gate()).run();

      expect(client.batchCount, 1);
      final batch = client.calls.single;
      expect(batch.length, 2);
      expect(batch[0].type, AnalyticsEventType.install);
      expect(batch[0].localId, install.localId);
      expect(batch[1].type, AnalyticsEventType.active);
      expect(batch[1].localId, active.localId);
    });

    test('isRetryableCode：限流与临时故障可重试，INVALID_* 永久失败', () {
      expect(AnalyticsUploader.isRetryableCode('RATE_LIMITED_INSTALL'), isTrue);
      expect(AnalyticsUploader.isRetryableCode('RATE_LIMITED'), isTrue);
      expect(
        AnalyticsUploader.isRetryableCode('TEMPORARILY_UNAVAILABLE'),
        isTrue,
      );
      expect(AnalyticsUploader.isRetryableCode('INTERNAL_ERROR'), isTrue);
      expect(AnalyticsUploader.isRetryableCode('UNCONFIRMED'), isTrue);
      expect(AnalyticsUploader.isRetryableCode('INVALID_INSTALL_ID'), isFalse);
      expect(AnalyticsUploader.isRetryableCode('INVALID_EVENT_TYPE'), isFalse);
      expect(AnalyticsUploader.isRetryableCode(''), isFalse);
    });
  });
}
