import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/services/analytics/analytics_api_client.dart';
import 'package:inkpaper/services/analytics/analytics_event.dart';
import 'package:inkpaper/services/analytics/analytics_uploader.dart';

import 'analytics_test_harness.dart';

class _Reject extends AnalyticsApiClient {
  AnalyticsUploadOutcome Function(List<AnalyticsEvent>)? response;

  @override
  Future<AnalyticsUploadOutcome> send(List<AnalyticsEvent> events) async =>
      response?.call(events) ??
      AnalyticsUploadOutcome(
        status: AnalyticsUploadStatus.ok,
        rejected: [
          for (var i = 0; i < events.length; i++)
            AnalyticsRejectedItem(index: i, code: 'TEMPORARILY_UNAVAILABLE'),
        ],
      );

  @override
  void close() {}
}

void main() {
  test('部分成功响应连续拒绝时按每条事件真实次数指数退避', () async {
    final h = AnalyticsTestHarness();
    await h.setUp();
    try {
      await h.repository.enqueueInstall(
        installId: '11111111-1111-4111-8111-000000000001',
        appVersion: '1.1.157',
        occurredAt: h.clock.now(),
      );
      final uploader = AnalyticsUploader(
        repository: h.repository,
        apiClient: _Reject(),
        gate: h.unlimitedGate(),
        clock: h.clock,
        batchInterval: Duration.zero,
        random: Random(13),
      );
      for (var attempt = 1; attempt <= 3; attempt++) {
        final now = h.clock.now().toUtc();
        await uploader.run();
        final event = (await h.repository.all()).single;
        final delay = event.nextRetryAt!.difference(now);
        final nominal = 30 * (1 << (attempt - 1));
        expect(event.retryCount, attempt);
        expect(
          delay.inMilliseconds,
          inInclusiveRange(nominal * 800, nominal * 1200),
        );
        h.clock.set(event.nextRetryAt!.add(const Duration(seconds: 1)));
      }
    } finally {
      await h.tearDown();
    }
  });

  test('同批新旧事件分别退避，已接受事件删除，未确认事件继续保留', () async {
    final h = AnalyticsTestHarness();
    await h.setUp();
    try {
      final old = (await h.repository.enqueueInstall(
        installId: '11111111-1111-4111-8111-000000000001',
        appVersion: '1.1.157',
        occurredAt: h.clock.now(),
      ))!;
      final api = _Reject();
      final uploader = AnalyticsUploader(
        repository: h.repository,
        apiClient: api,
        gate: h.unlimitedGate(),
        clock: h.clock,
        batchInterval: Duration.zero,
        random: Random(13),
      );
      for (var i = 0; i < 2; i++) {
        await uploader.run();
        final event = (await h.repository.all()).single;
        h.clock.set(event.nextRetryAt!.add(const Duration(seconds: 1)));
      }
      final fresh = (await h.repository.enqueueActive(
        installId: old.installId,
        appVersion: '1.1.157',
        occurredAt: h.clock.now(),
        statDate: h.clock.todayStatDate(),
      ))!;
      final accepted = (await h.repository.enqueueActive(
        installId: old.installId,
        appVersion: '1.1.157',
        occurredAt: h.clock.now(),
        statDate: '2026-12-08',
      ))!;
      api.response = (events) => AnalyticsUploadOutcome(
            status: AnalyticsUploadStatus.ok,
            accepted: 1,
            rejected: [
              for (var i = 0; i < events.length; i++)
                if (events[i].localId != accepted.localId)
                  AnalyticsRejectedItem(index: i, code: 'INTERNAL_ERROR'),
            ],
          );
      final now = h.clock.now().toUtc();
      await uploader.run();
      final remaining = await h.repository.all();
      expect(
        remaining.map((e) => e.localId),
        containsAll([old.localId, fresh.localId]),
      );
      expect(
        remaining.map((e) => e.localId),
        isNot(contains(accepted.localId)),
      );
      final older = remaining.singleWhere((e) => e.localId == old.localId);
      final newer = remaining.singleWhere((e) => e.localId == fresh.localId);
      expect(older.retryCount, 3);
      expect(newer.retryCount, 1);
      expect(
        older.nextRetryAt!.difference(now).inMilliseconds,
        inInclusiveRange(96000, 144000),
      );
      expect(
        newer.nextRetryAt!.difference(now).inMilliseconds,
        inInclusiveRange(24000, 36000),
      );
    } finally {
      await h.tearDown();
    }
  });
}
