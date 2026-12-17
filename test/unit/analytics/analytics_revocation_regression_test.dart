import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/services/analytics/analytics_api_client.dart';
import 'package:inkpaper/services/analytics/analytics_consent.dart';
import 'package:inkpaper/services/analytics/analytics_coordinator.dart';
import 'package:inkpaper/services/analytics/analytics_event.dart';
import 'package:inkpaper/services/analytics/analytics_lifecycle_observer.dart';
import 'package:inkpaper/services/analytics/analytics_upload_gate.dart';
import 'package:inkpaper/services/analytics/analytics_upload_worker.dart';

import 'analytics_test_harness.dart';

class _Api extends AnalyticsApiClient {
  int calls = 0;
  bool accept = false;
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
  Future<void> Function()? onCancel;
  int expedited = 0;

  @override
  Future<void> cancel() async => onCancel?.call();

  @override
  Future<bool> expedite() async {
    expedited++;
    return true;
  }
}

class _ForegroundObserver implements AnalyticsLifecycleObserver {
  bool foreground = false;
  @override
  void onResumed({AnalyticsActiveWriter? withInstallId}) => foreground = true;
  @override
  void onPaused() => foreground = false;
  @override
  void dispose() => foreground = false;
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName} not used');
}

class _PausedConsent extends AnalyticsConsentManager {
  _PausedConsent(AnalyticsTestHarness harness)
      : super(
          supportDirectoryProvider: () async => harness.supportDirectory,
          clock: harness.clock,
        );
  Completer<void>? captured;
  Future<void>? pause;

  @override
  Future<ConsentState> read({bool refresh = false}) async {
    final state = await super.read(refresh: refresh);
    final wait = pause;
    pause = null;
    if (wait != null) {
      captured!.complete();
      await wait;
    }
    return state;
  }
}

void main() {
  late AnalyticsTestHarness harness;
  late _Api api;
  late _Gate gate;
  late _Worker worker;
  late AnalyticsConsentManager consent;
  AnalyticsCoordinator? coordinator;

  setUp(() async {
    harness = AnalyticsTestHarness();
    await harness.setUp();
    api = _Api();
    gate = _Gate();
    worker = _Worker();
    consent = AnalyticsConsentManager(
      supportDirectoryProvider: () async => harness.supportDirectory,
      clock: harness.clock,
    );
  });

  tearDown(() async {
    coordinator?.dispose();
    coordinator = null;
    await harness.tearDown();
  });

  AnalyticsCoordinator build() => coordinator = AnalyticsCoordinator(
        identityManager: harness.identityManager(),
        repository: harness.repository,
        consentManager: consent,
        apiClient: api,
        gate: gate,
        clock: harness.clock,
        worker: worker,
        uploadEnabled: true,
        appVersion: '1.1.157',
      );

  test('撤回完成后，已取得批次和限流额度也不再发送', () async {
    final c = build();
    await c.grantConsent();
    harness.clock.advance(const Duration(hours: 1));
    final before = api.calls;
    gate.onReserve = c.withdrawConsent;
    await c.requestUpload();
    expect(api.calls, before);
    expect(await harness.repository.count(), 0);
    expect(await c.isParticipationActive(), isFalse);
  });

  test('独立后台授权管理器不能沿用前台撤回前的 accepted 缓存', () async {
    final background = AnalyticsConsentManager(
      supportDirectoryProvider: () async => harness.supportDirectory,
    );
    await consent.accept();
    expect(await background.isEnabled(buildEnabled: true), isTrue);
    await consent.decline();
    expect(await background.isEnabled(buildEnabled: true), isFalse);
  });

  test('撤回期间返回的旧授权结果不能重新打开协调器闸门', () async {
    final paused = _PausedConsent(harness);
    consent = paused;
    final c = build();
    await c.grantConsent();
    harness.clock.advance(const Duration(hours: 1));
    final before = api.calls;
    final release = Completer<void>();
    paused.captured = Completer<void>();
    paused.pause = release.future;
    final upload = c.requestUpload();
    await paused.captured!.future;
    await c.withdrawConsent();
    release.complete();
    await upload;
    c.onAppPaused();
    expect(worker.expedited, 0);
    expect(api.calls, before);
    expect(await c.isParticipationActive(), isFalse);
  });

  test('取消后台任务尚未完成时，撤回状态已可被另一实例读到', () async {
    final c = build();
    await c.grantConsent();
    final entered = Completer<void>();
    final release = Completer<void>();
    worker.onCancel = () async {
      entered.complete();
      await release.future;
    };
    final withdrawal = c.withdrawConsent();
    await entered.future;
    final background = AnalyticsConsentManager(
      supportDirectoryProvider: () async => harness.supportDirectory,
    );
    final allowed = await background.isEnabled(buildEnabled: true);
    release.complete();
    await withdrawal;
    expect(allowed, isFalse);
  });

  test('撤回后的迟到成功响应不能重新写入已上报日期', () async {
    api.accept = true;
    final c = build();
    await c.grantConsent();
    final id = (await c.currentInstallId())!;
    await harness.repository.enqueueActive(
      installId: id,
      appVersion: '1.1.157',
      occurredAt: harness.clock.now(),
      statDate: harness.clock.todayStatDate(),
    );
    final entered = Completer<void>();
    final release = Completer<void>();
    api.onSend = () async {
      entered.complete();
      await release.future;
    };
    final upload = c.requestUpload();
    await entered.future;
    await c.withdrawConsent();
    release.complete();
    await upload;
    expect(await harness.repository.count(), 0);
    expect(
      await harness.repository.hasActiveForDate(
        id,
        harness.clock.todayStatDate(),
      ),
      isFalse,
    );
  });

  test('授权读取期间退到后台，迟到的 resume 不得重启前台计时', () async {
    final paused = _PausedConsent(harness);
    final observer = _ForegroundObserver();
    final c = coordinator = AnalyticsCoordinator(
      identityManager: harness.identityManager(),
      repository: harness.repository,
      consentManager: paused,
      apiClient: api,
      gate: gate,
      clock: harness.clock,
      worker: worker,
      observer: observer,
      uploadEnabled: true,
      appVersion: '1.1.157',
    );
    await c.grantConsent();
    c.onAppPaused();
    final release = Completer<void>();
    paused.captured = Completer<void>();
    paused.pause = release.future;
    c.onAppResumed();
    await paused.captured!.future;
    c.onAppPaused();
    release.complete();
    await pumpEventQueue();
    expect(observer.foreground, isFalse);
  });
}
