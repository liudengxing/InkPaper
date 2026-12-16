import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/services/analytics/analytics_api_client.dart';
import 'package:inkpaper/services/analytics/analytics_consent.dart';
import 'package:inkpaper/services/analytics/analytics_coordinator.dart';
import 'package:inkpaper/services/analytics/analytics_event.dart';
import 'package:inkpaper/services/analytics/analytics_upload_gate.dart';
import 'package:inkpaper/services/analytics/analytics_upload_worker.dart';
import 'package:inkpaper/services/analytics/analytics_uploader.dart';

import 'analytics_test_harness.dart';

class _Api extends AnalyticsApiClient {
  int calls = 0;
  bool accept = true;
  Future<void> Function()? onSend;

  @override
  Future<AnalyticsUploadOutcome> send(List<AnalyticsEvent> events) async {
    calls++;
    await onSend?.call();
    return accept
        ? AnalyticsUploadOutcome(
            status: AnalyticsUploadStatus.ok,
            accepted: events.length,
          )
        : const AnalyticsUploadOutcome(
            status: AnalyticsUploadStatus.networkError,
            errorCode: 'SYNTHETIC_OFFLINE',
          );
  }

  @override
  void close() {}
}

class _Gate extends AnalyticsUploadGate {
  Future<void> Function()? onReserve;

  @override
  Future<int> reserve(int count) async {
    final callback = onReserve;
    onReserve = null;
    await callback?.call();
    return count;
  }

  @override
  Future<void> release(int count) async {}

  @override
  Future<void> reset() async {}
}

class _Worker extends AnalyticsUploadWorker {
  _Worker() : super(supported: false);

  @override
  Future<void> cancel() async {}

  @override
  Future<bool> expedite() async => true;
}

void main() {
  late AnalyticsTestHarness harness;
  late _Api api;
  late _Gate gate;
  late _Worker worker;
  AnalyticsCoordinator? coordinator;

  setUp(() async {
    harness = AnalyticsTestHarness();
    await harness.setUp();
    api = _Api();
    gate = _Gate();
    worker = _Worker();
  });

  tearDown(() async {
    coordinator?.dispose();
    coordinator = null;
    await harness.tearDown();
  });

  AnalyticsConsentManager consentManager() => AnalyticsConsentManager(
        supportDirectoryProvider: () async => harness.supportDirectory,
        clock: harness.clock,
      );

  AnalyticsCoordinator build({
    AnalyticsConsentManager? consent,
    _Api? apiClient,
    AnalyticsUploadGate? uploadGate,
  }) =>
      coordinator = AnalyticsCoordinator(
        identityManager: harness.identityManager(),
        repository: harness.repository,
        consentManager: consent ?? consentManager(),
        apiClient: apiClient ?? api,
        gate: uploadGate ?? gate,
        clock: harness.clock,
        worker: worker,
        uploadEnabled: true,
        appVersion: '1.1.157',
      );

  File consentFile() => File(
        '${harness.supportDirectory.path}'
        '${Platform.pathSeparator}${AnalyticsConsentManager.fileName}',
      );

  Future<void> seedActive(AnalyticsCoordinator c) async {
    final id = (await c.currentInstallId())!;
    await harness.repository.enqueueActive(
      installId: id,
      appVersion: '1.1.157',
      occurredAt: harness.clock.now(),
      statDate: harness.clock.todayStatDate(),
    );
  }

  // ---------------------------------------------------------------------------
  // B：撤回写盘失败不能「假装退出成功」
  // ---------------------------------------------------------------------------
  group('03/B 撤回持久化失败', () {
    test('写盘失败时旧授权文件立即失效，重启不会恢复同意', () async {
      final c = build();
      expect(await c.grantConsent(), isTrue);
      expect(await consentFile().exists(), isTrue);

      // 让下一次写入必然失败：把落盘用的临时路径占成一个目录。
      await Directory('${consentFile().path}.tmp').create();

      final persisted = await c.withdrawConsent();
      expect(persisted, isFalse, reason: '没写进磁盘就不能报成功');
      expect(
        await consentFile().exists(),
        isFalse,
        reason: '旧文件里写的是 accepted，留着它下次启动就会复活统计',
      );

      // 重建管理器与协调器，模拟重新启动。
      final freshConsent = consentManager();
      expect(await freshConsent.isEnabled(buildEnabled: true), isFalse);
      expect(
        (await freshConsent.read(refresh: true)).status,
        ConsentStatus.unknown,
      );
    });

    test('写盘失败后本次运行立刻停发，也不再生成身份', () async {
      final c = build();
      await c.grantConsent();
      await Directory('${consentFile().path}.tmp').create();

      await c.withdrawConsent();
      expect(await c.isParticipationActive(), isFalse);
      expect(await c.currentInstallId(), isNull);

      final before = api.calls;
      await c.requestUpload(reason: 'after-failure');
      expect(api.calls, before, reason: '停发不能只是「界面看起来关了」');

      // 重启后同样不发、不建身份。
      final restarted = build(consent: consentManager());
      await restarted.start();
      expect(api.calls, before);
      expect(await restarted.currentInstallId(), isNull);
    });

    test('写盘成功时撤回仍然返回 true', () async {
      final c = build();
      await c.grantConsent();
      expect(await c.withdrawConsent(), isTrue);
      expect(await consentFile().exists(), isTrue);
      final state = await consentManager().read(refresh: true);
      expect(state.status, ConsentStatus.declined);
    });
  });

  // ---------------------------------------------------------------------------
  // C：另一实例手上的旧批次不能在新一轮同意后发送
  // ---------------------------------------------------------------------------
  group('03/C 旧批次归属', () {
    test('后台实例：撤回并重新同意之后，取出的旧批次不得发送', () async {
      final background = build();
      await background.grantConsent();
      await seedActive(background);
      harness.clock.advance(const Duration(hours: 1));

      // 后台取到批次，正卡在限流额度上。
      final entered = Completer<void>();
      final release = Completer<void>();
      gate.onReserve = () async {
        entered.complete();
        await release.future;
      };
      final before = api.calls;
      final upload = background.requestUpload(reason: 'background');
      await entered.future;

      // 前台（另一个实例）撤回并重新同意：共享同一份授权文件与队列。
      final foreground = AnalyticsCoordinator(
        identityManager: harness.identityManager(),
        repository: harness.repository,
        consentManager: consentManager(),
        apiClient: _Api(),
        gate: harness.unlimitedGate(),
        clock: harness.clock,
        worker: _Worker(),
        uploadEnabled: true,
        appVersion: '1.1.157',
      );
      await foreground.withdrawConsent();
      await foreground.grantConsent();
      expect(
        await background.isParticipationActive(),
        isTrue,
        reason: '单看布尔值后台确实「已授权」，所以必须靠轮次判断归属',
      );

      release.complete();
      await upload;

      expect(api.calls, before, reason: '旧批次的请求一次都不该发出去');
      foreground.dispose();
    });

    test('取批后轮次变化：不发请求，事件留在队列', () async {
      var round = 'round-a';
      final fallbackGate = _Gate();
      fallbackGate.onReserve = () async => round = 'round-b';
      final uploader = AnalyticsUploader(
        repository: harness.repository,
        apiClient: api,
        gate: fallbackGate,
        clock: harness.clock,
        currentRoundId: () async => round,
      );
      await harness.repository.enqueueActive(
        installId: 'install-1',
        appVersion: '1.1.157',
        occurredAt: harness.clock.now(),
        statDate: harness.clock.todayStatDate(),
      );

      final report = await uploader.run();
      expect(api.calls, 0);
      expect(report.sent, 0);
      expect(await harness.repository.count(), 1);
    });

    test('回包迟到且期间轮次已变：不删条目、不记已报日期', () async {
      var round = 'round-a';
      final uploader = AnalyticsUploader(
        repository: harness.repository,
        apiClient: api,
        gate: harness.unlimitedGate(),
        clock: harness.clock,
        currentRoundId: () async => round,
      );
      await harness.repository.enqueueActive(
        installId: 'install-1',
        appVersion: '1.1.157',
        occurredAt: harness.clock.now(),
        statDate: harness.clock.todayStatDate(),
      );
      final pending = await harness.repository.fetchBatch(limit: 1);
      final eventId = pending.single.localId;

      // 请求发出去之后，用户撤回并重新同意。
      api.onSend = () async => round = 'round-b';
      final report = await uploader.run();

      expect(report.accepted, 0);
      expect(
        await harness.repository.count(),
        1,
        reason: '迟到的成功回包属于上一轮，不能删新一轮的数据',
      );
      // 单独清掉队列行，只看「已报日期」快照有没有被旧回包写过。
      await harness.repository.deleteByIds(<int>[eventId]);
      expect(
        await harness.repository.hasActiveForDate(
          'install-1',
          harness.clock.todayStatDate(),
        ),
        isFalse,
        reason: '已报日期也不能被旧回包改写',
      );
    });

    test('轮次没变时正常发送并清队列', () async {
      const round = 'round-a';
      final uploader = AnalyticsUploader(
        repository: harness.repository,
        apiClient: api,
        gate: harness.unlimitedGate(),
        clock: harness.clock,
        currentRoundId: () async => round,
      );
      await harness.repository.enqueueActive(
        installId: 'install-1',
        appVersion: '1.1.157',
        occurredAt: harness.clock.now(),
        statDate: harness.clock.todayStatDate(),
      );

      final report = await uploader.run();
      expect(api.calls, 1);
      expect(report.accepted, 1);
      expect(await harness.repository.count(), 0);
    });
  });

  // ---------------------------------------------------------------------------
  // 轮次标识本身
  // ---------------------------------------------------------------------------
  group('轮次标识', () {
    test('每次重新同意都会换新的轮次标识', () async {
      final manager = consentManager();
      final first = await manager.accept();
      expect(first.roundId, isNotNull);
      expect(first.roundId, isNotEmpty);

      // 重复同意不刷新（沿用同一轮）。
      final again = await manager.accept();
      expect(again.roundId, first.roundId);

      await manager.decline();
      final second = await manager.accept();
      expect(second.roundId, isNot(first.roundId));
    });

    test('拒绝后不再带轮次标识', () async {
      final manager = consentManager();
      await manager.accept();
      final declined = await manager.decline();
      expect(declined.roundId, isNull);
    });

    test('轮次标识会落盘，独立实例可读', () async {
      final manager = consentManager();
      final accepted = await manager.accept();
      final other = consentManager();
      final read = await other.read(refresh: true);
      expect(read.roundId, accepted.roundId);
    });
  });
}
