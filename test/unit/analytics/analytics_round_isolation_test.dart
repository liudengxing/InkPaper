import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/services/analytics/analytics_api_client.dart';
import 'package:inkpaper/services/analytics/analytics_consent.dart';
import 'package:inkpaper/services/analytics/analytics_coordinator.dart';
import 'package:inkpaper/services/analytics/analytics_event.dart';
import 'package:inkpaper/services/analytics/analytics_upload_gate.dart';
import 'package:inkpaper/services/analytics/analytics_upload_worker.dart';
import 'package:inkpaper/services/analytics/install_identity_manager.dart';

import 'analytics_test_harness.dart';

class _Api extends AnalyticsApiClient {
  final List<String> installIds = <String>[];
  int calls = 0;
  bool accept = true;

  @override
  Future<AnalyticsUploadOutcome> send(List<AnalyticsEvent> events) async {
    calls++;
    installIds.addAll(events.map((event) => event.installId));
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

class _Worker extends AnalyticsUploadWorker {
  _Worker() : super(supported: false);

  bool throwOnCancel = false;
  int cancelCalls = 0;

  @override
  Future<void> cancel() async {
    cancelCalls++;
    if (throwOnCancel) {
      throw StateError('interrupted cleanup');
    }
  }

  @override
  Future<bool> ensureScheduled() async => true;

  @override
  Future<bool> expedite() async => true;
}

class _Gate extends AnalyticsUploadGate {
  @override
  Future<int> reserve(int count) async => count;

  @override
  Future<void> release(int count) async {}

  @override
  Future<void> reset() async {}
}

void main() {
  late AnalyticsTestHarness harness;
  late _Api api;
  late _Worker worker;
  AnalyticsCoordinator? coordinator;

  setUp(() async {
    harness = AnalyticsTestHarness();
    await harness.setUp();
    api = _Api();
    worker = _Worker();
  });

  tearDown(() async {
    coordinator?.dispose();
    coordinator = null;
    await harness.tearDown();
  });

  AnalyticsCoordinator build({
    InstallIdentityManager? identity,
    _Api? apiClient,
    _Worker? uploadWorker,
  }) =>
      coordinator = AnalyticsCoordinator(
        identityManager: identity ?? harness.identityManager(),
        repository: harness.repository,
        consentManager: AnalyticsConsentManager(
          supportDirectoryProvider: () async => harness.supportDirectory,
          clock: harness.clock,
        ),
        apiClient: apiClient ?? api,
        gate: _Gate(),
        clock: harness.clock,
        worker: uploadWorker ?? worker,
        uploadEnabled: true,
        appVersion: '1.1.157',
      );

  /// 模拟「进程被杀后重新启动」：新的身份管理器 + 新的协调器，同一个私有目录。
  AnalyticsCoordinator restart({_Api? apiClient, _Worker? uploadWorker}) =>
      build(
        identity: harness.identityManager(resetCache: true),
        apiClient: apiClient,
        uploadWorker: uploadWorker,
      );

  Future<String> seedRound(AnalyticsCoordinator c) async {
    await c.grantConsent();
    final id = (await c.currentInstallId())!;
    // 让 install 事件留在本地：模拟「上传一直失败」。
    api.accept = false;
    await c.requestUpload(reason: 'seed');
    api.accept = true;
    // 前面那次失败的请求已经记进 installIds 了，清掉它才能断言「新一轮没有带旧身份」。
    api.installIds.clear();
    api.calls = 0;
    return id;
  }

  AnalyticsConsentManager consent() => AnalyticsConsentManager(
        supportDirectoryProvider: () async => harness.supportDirectory,
        clock: harness.clock,
      );

  File consentFile() => File(
        '${harness.supportDirectory.path}'
        '${Platform.pathSeparator}${AnalyticsConsentManager.fileName}',
      );

  File identityFile() => File(
        '${harness.supportDirectory.path}'
        '${Platform.pathSeparator}${InstallIdentityManager.fileName}',
      );

  group('P1-E 撤回后的数据隔离', () {
    test('worker.cancel() 抛异常也要把身份清干净：重新同意换新 UUID', () async {
      final first = build();
      final oldId = await seedRound(first);

      worker.throwOnCancel = true;
      await first.withdrawConsent();
      worker.throwOnCancel = false;

      final second = restart();
      await second.grantConsent();
      await second.runBackgroundUpload();

      final newId = await second.currentInstallId();
      expect(newId, isNotNull);
      expect(newId, isNot(oldId), reason: '清理失败也不能复用旧身份');
      expect(
        api.installIds,
        isNot(contains(oldId)),
        reason: '新一轮一次请求都不该带上旧 installId',
      );
      expect(api.installIds, contains(newId));
    });

    test('拒绝状态落盘后进程立刻退出：重启再同意不能复用旧身份', () async {
      final first = build();
      final oldId = await seedRound(first);

      // 模拟崩溃点：授权文件已经写成 declined，清理一步都没来得及跑。
      await AnalyticsConsentManager(
        supportDirectoryProvider: () async => harness.supportDirectory,
        clock: harness.clock,
      ).decline();

      final second = restart();
      await second.start();
      await second.grantConsent();
      await second.runBackgroundUpload();

      final newId = await second.currentInstallId();
      expect(newId, isNot(oldId));
      expect(api.installIds, isNot(contains(oldId)));
    });

    test('清理进行到一半退出：重启后能继续清理并换新 UUID', () async {
      final first = build();
      final oldId = await seedRound(first);

      // 删身份这一步失败（其余步骤正常）：撤回完成但隔离没做全。
      final brokenIdentity = _FailingIdentityManager(
        inner: harness.identityManager(),
      );
      final second = build(identity: brokenIdentity);
      await second.withdrawConsent();
      expect(await brokenIdentity.getInstallId(), oldId);

      // 重启：新的身份管理器指向同一份文件，重新同意时旧身份必须被换掉。
      final third = restart();
      await third.start();
      await third.grantConsent();
      await third.runBackgroundUpload();

      final newId = await third.currentInstallId();
      expect(newId, isNot(oldId));
      expect(api.installIds, isNot(contains(oldId)));
    });

    test('重复同意保持幂等：UUID 与轮次都不变', () async {
      final c = build();
      await c.grantConsent();
      final firstId = await c.currentInstallId();
      final firstRound = (await c.consentState()).roundId;

      await c.grantConsent();

      expect(await c.currentInstallId(), firstId);
      expect((await c.consentState()).roundId, firstRound);
    });

    test('撤回后重新同意的安装事件用新身份，旧事件不上传', () async {
      final first = build();
      final oldId = await seedRound(first);
      await first.withdrawConsent();

      final second = restart();
      await second.grantConsent();
      await second.runBackgroundUpload();

      final newId = await second.currentInstallId();
      expect(api.installIds, isNot(contains(oldId)));
      expect(api.installIds, contains(newId));
    });
  });

  group('P1-E 清理失败与恢复', () {
    test('清队列抛异常：其它步骤照做，并留下待清理标记', () async {
      final first = build();
      final oldId = await seedRound(first);

      harness.repository.debugFailQueueCleanup();
      final report = await first.withdrawConsentDetailed();
      harness.repository.debugFailQueueCleanup(false);

      expect(report.consentPersisted, isTrue);
      expect(report.cleanup.complete, isFalse);
      expect(report.cleanup.failures, contains('queue'));
      expect(report.fullyComplete, isFalse);
      // 单步失败不影响其它步骤：身份照样被删掉。
      expect(await first.currentInstallId(), isNull);
      final state = await consent().read(refresh: true);
      expect(state.status, ConsentStatus.declined);
      expect(state.pendingCleanup, isTrue, reason: '清理没做完就必须留标记');
      expect(oldId, isNotEmpty);
    });

    test('清理没做完时重新同意被挡住，且不生成身份、不发请求', () async {
      final first = build();
      await seedRound(first);
      harness.repository.debugFailQueueCleanup();
      await first.withdrawConsent();

      // 清理仍然失败（数据库打不开的那种）：同意必须被挡住。
      final second = restart();
      final report = await second.grantConsentDetailed();

      expect(report.status, AnalyticsGrantStatus.blockedByPendingCleanup);
      expect(report.granted, isFalse);
      expect(await second.currentInstallId(), isNull);

      final upload = await second.runBackgroundUpload();
      expect(upload.sent, 0);
      expect(api.calls, 0);

      // 故障排掉后再试一次：这次能清干净，于是正式开启。
      harness.repository.debugFailQueueCleanup(false);
      final retried = await second.grantConsentDetailed();
      expect(retried.status, AnalyticsGrantStatus.granted);
    });

    test('重启后自动补完清理，并撤掉待清理标记', () async {
      final first = build();
      await seedRound(first);
      harness.repository.debugFailQueueCleanup();
      await first.withdrawConsent();
      harness.repository.debugFailQueueCleanup(false);
      expect((await consent().read(refresh: true)).pendingCleanup, isTrue);

      final second = restart();
      await second.start();

      final state = await consent().read(refresh: true);
      expect(state.pendingCleanup, isFalse, reason: '启动时应把上次没做完的清理补完');
      expect(await identityFile().exists(), isFalse);
      expect(await harness.repository.count(), 0);
      expect(api.calls, 0, reason: '未授权时后台补报不得发请求');
    });

    test('重复清理保持幂等', () async {
      final c = build();
      await seedRound(c);

      final first = await c.withdrawConsentDetailed();
      final second = await c.withdrawConsentDetailed();

      expect(first.fullyComplete, isTrue);
      expect(second.fullyComplete, isTrue, reason: '第二次清理只是再删一遍空队列');
      expect(await harness.repository.count(), 0);
      expect((await consent().read(refresh: true)).pendingCleanup, isFalse);
    });

    test('多个清理步骤同时失败：两个都记下来，补好后才能重新同意', () async {
      final first = build();
      final oldId = await seedRound(first);

      harness.repository.debugFailQueueCleanup();
      final brokenIdentity = _ThrowingIdentityManager(
        inner: harness.identityManager(),
      );
      final second = build(identity: brokenIdentity);
      final report = await second.withdrawConsentDetailed();
      harness.repository.debugFailQueueCleanup(false);

      expect(
        report.cleanup.failures,
        containsAll(<String>['queue', 'identity']),
      );

      final third = restart();
      // 这一次同意会在内部先把上次没做完的清理补完，然后才建身份。
      final granted = await third.grantConsentDetailed();
      expect(granted.status, AnalyticsGrantStatus.granted);
      expect(await third.currentInstallId(), isNot(oldId));
      expect((await consent().read(refresh: true)).pendingCleanup, isFalse);
    });

    test('清理未完成期间后台 Worker 被拉起：先补清理，不发请求', () async {
      final first = build();
      await seedRound(first);
      harness.repository.debugFailQueueCleanup();
      await first.withdrawConsent();
      harness.repository.debugFailQueueCleanup(false);

      final second = restart();
      final report = await second.runBackgroundUpload();

      expect(report.sent, 0);
      expect(api.calls, 0);
      expect((await consent().read(refresh: true)).pendingCleanup, isFalse);
    });

    test('授权写盘失败与清理失败同时发生：两个结论都要如实返回', () async {
      final first = build();
      await seedRound(first);

      // 让授权写盘必然失败：把落盘临时路径占成一个目录。
      await Directory('${consentFile().path}.tmp').create();
      harness.repository.debugFailQueueCleanup();
      final report = await first.withdrawConsentDetailed();
      harness.repository.debugFailQueueCleanup(false);
      await Directory('${consentFile().path}.tmp').delete();

      expect(report.consentPersisted, isFalse);
      expect(report.cleanup.complete, isFalse);
      expect(report.fullyComplete, isFalse);
      // 授权文件已经被删掉：下次启动读不到授权 = 重新询问，不会复活统计。
      expect(await consentFile().exists(), isFalse);
    });

    test('旧版本没有轮次的身份在正常同意时沿用同一 UUID', () async {
      const legacyId = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
      await identityFile().writeAsString(
        jsonEncode(<String, Object?>{
          'version': 1,
          'install_id': legacyId,
          'first_launch_at': '2026-12-01T00:00:00.000Z',
        }),
      );

      final c = restart();
      await c.grantConsent();

      expect(await c.currentInstallId(), legacyId, reason: '升级用户不该被换号');
      final raw = jsonDecode(await identityFile().readAsString());
      final round = (await c.consentState()).roundId;
      expect((raw as Map<String, Object?>)['consent_round_id'], round);
    });

    test('迟到的旧身份事件进不了新一轮的上传批次', () async {
      final c = build();
      final oldId = await seedRound(c);
      await c.withdrawConsent();

      // 最坏情况：撤回后仍有代码把旧身份的事件写进队列（清理已成功，但事件是
      // 清理之后才落地的）。上传时必须靠身份过滤把它挡在外面。
      await harness.repository.enqueueActive(
        installId: oldId,
        appVersion: '1.1.157',
        occurredAt: harness.clock.now(),
        statDate: harness.clock.todayStatDate(),
      );

      final second = restart();
      await second.grantConsent();
      await second.runBackgroundUpload();

      expect(api.installIds, isNot(contains(oldId)));
      expect(await harness.repository.pendingCountForInstall(oldId), 1);
    });
  });
}

/// 删除身份永远失败的替身：用来模拟「清理进行到一半」。
class _FailingIdentityManager extends InstallIdentityManager {
  _FailingIdentityManager({required InstallIdentityManager inner})
      : _inner = inner;

  final InstallIdentityManager _inner;

  @override
  Future<String?> getInstallId() => _inner.getInstallId();

  @override
  Future<String> getOrCreateInstallId() => _inner.getOrCreateInstallId();

  @override
  Future<({String installId, bool createdNow, DateTime firstLaunchAt})>
      getOrCreateInstallIdWithState({String? consentRound}) =>
          _inner.getOrCreateInstallIdWithState(consentRound: consentRound);

  @override
  Future<bool> clearInstallId() async => false;

  @override
  void debugResetCache() => _inner.debugResetCache();
}

/// 删除身份直接抛异常的替身：用来验证「异常」和「返回 false」两种失败都兜得住。
class _ThrowingIdentityManager extends InstallIdentityManager {
  _ThrowingIdentityManager({required InstallIdentityManager inner})
      : _inner = inner;

  final InstallIdentityManager _inner;

  @override
  Future<String?> getInstallId() => _inner.getInstallId();

  @override
  Future<String> getOrCreateInstallId() => _inner.getOrCreateInstallId();

  @override
  Future<({String installId, bool createdNow, DateTime firstLaunchAt})>
      getOrCreateInstallIdWithState({String? consentRound}) =>
          _inner.getOrCreateInstallIdWithState(consentRound: consentRound);

  @override
  Future<bool> clearInstallId() async {
    throw StateError('identity cleanup interrupted');
  }

  @override
  void debugResetCache() => _inner.debugResetCache();
}
