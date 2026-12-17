import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/services/analytics/analytics_api_client.dart';
import 'package:inkpaper/services/analytics/analytics_consent.dart';
import 'package:inkpaper/services/analytics/analytics_coordinator.dart';
import 'package:inkpaper/services/analytics/analytics_event.dart';
import 'package:inkpaper/services/analytics/analytics_event_repository.dart';
import 'package:inkpaper/services/analytics/analytics_upload_gate.dart';
import 'package:inkpaper/services/analytics/analytics_upload_worker.dart';
import 'package:inkpaper/services/analytics/install_identity_manager.dart';

import 'package:sqflite_common_ffi/sqflite_ffi.dart';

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
    AnalyticsEventRepository? repository,
    AnalyticsUploadGate? gate,
    Timer Function(Duration, Future<void> Function())? timerFactory,
  }) =>
      coordinator = AnalyticsCoordinator(
        identityManager: identity ?? harness.identityManager(),
        repository: repository ?? harness.repository,
        consentManager: AnalyticsConsentManager(
          supportDirectoryProvider: () async => harness.supportDirectory,
          clock: harness.clock,
        ),
        apiClient: apiClient ?? api,
        gate: gate ?? _Gate(),
        clock: harness.clock,
        worker: uploadWorker ?? worker,
        uploadEnabled: true,
        appVersion: '1.1.157',
        timerFactory: timerFactory,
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

  Future<void> stripLegacyFields({bool stripConsent = true}) async {
    if (stripConsent) {
      final raw = jsonDecode(await consentFile().readAsString()) as Map;
      (raw['consent'] as Map)
        ..remove('round_id')
        ..remove('pending_cleanup')
        ..remove('cleanup_id');
      await consentFile().writeAsString(jsonEncode(raw));
    }
    final raw = jsonDecode(await identityFile().readAsString()) as Map;
    raw.remove('consent_round_id');
    await identityFile().writeAsString(jsonEncode(raw));
  }

  Future<AnalyticsEvent?> enqueueActive(
    AnalyticsEventRepository repository,
    String installId,
  ) =>
      repository.enqueueActive(
        installId: installId,
        appVersion: '1.1.157',
        occurredAt: harness.clock.now(),
        statDate: harness.clock.todayStatDate(),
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

    for (final startOnUpgrade in [true, false]) {
      test('I 可验证的旧版持续授权保留 UUID 和同意时间（启动=$startOnUpgrade）', () async {
        final original = build();
        final oldId = await seedRound(original);
        final oldConsent = await consent().read(refresh: true);
        original.dispose();
        await stripLegacyFields();
        harness.clock.advance(const Duration(hours: 1));

        final upgraded = restart();
        if (startOnUpgrade) {
          await upgraded.start();
        } else {
          expect(await upgraded.grantConsent(), isTrue);
        }

        final state = await consent().read(refresh: true);
        expect(state.consentedAt, oldConsent.consentedAt);
        expect(state.roundId, isNotEmpty);
        expect(await upgraded.currentInstallId(), oldId);
        final raw = jsonDecode(await identityFile().readAsString()) as Map;
        expect(raw['consent_round_id'], state.roundId);
        expect(harness.generatedUuids, [oldId]);
      });
    }

    test('I 旧 install 事件可验证晚于同意时刻写入的身份', () async {
      final original = build();
      final oldId = await seedRound(original);
      final state = await consent().read(refresh: true);
      await stripLegacyFields();
      final raw = jsonDecode(await identityFile().readAsString()) as Map;
      raw['first_launch_at'] = state.consentedAt!
          .add(const Duration(milliseconds: 50))
          .toIso8601String();
      await identityFile().writeAsString(jsonEncode(raw));
      await harness.repository.enqueueInstall(
        installId: oldId,
        appVersion: '1.1.157',
        occurredAt: state.consentedAt!,
      );

      final next = restart();
      await next.start();
      expect(await next.currentInstallId(), oldId);
      expect(harness.generatedUuids, [oldId]);
      original.dispose();
    });

    for (final declined in [true, false]) {
      test('I 无归属旧身份重授时换号且不发送旧事件（曾拒绝=$declined）', () async {
        final original = build();
        final oldId = await seedRound(original);
        await enqueueActive(harness.repository, oldId);
        await harness.repository
            .markActiveReported(harness.clock.todayStatDate());
        if (declined) {
          await consent().decline();
        } else {
          await consentFile().delete();
        }
        await stripLegacyFields(stripConsent: declined);
        harness.clock.advance(const Duration(hours: 1));

        final next = restart();
        expect(await next.grantConsent(), isTrue);
        final fresh = await next.currentInstallId();
        expect(fresh, isNotNull);
        expect(fresh, isNot(oldId));
        expect(api.installIds, contains(fresh));
        expect(api.installIds, isNot(contains(oldId)));
        expect(harness.repository.reportedActiveDates, isEmpty);
        original.dispose();
      });
    }

    test('I 旧版 accepted 与无轮次身份时间不符时不沿用 UUID', () async {
      final original = build();
      final oldId = await seedRound(original);
      await stripLegacyFields();
      final raw = jsonDecode(await identityFile().readAsString()) as Map;
      raw['first_launch_at'] = harness.clock
          .now()
          .subtract(const Duration(days: 1))
          .toIso8601String();
      await identityFile().writeAsString(jsonEncode(raw));

      final next = restart();
      await next.start();
      expect(await next.currentInstallId(), isNot(oldId));
      expect(api.installIds, isNot(contains(oldId)));
      original.dispose();
    });

    test('G 后台的旧身份缓存不能与新授权拼成一批', () async {
      final foreground = build();
      final oldId = await seedRound(foreground);
      final cached = harness.identityManager();
      expect(await cached.getInstallId(), oldId);
      final background = build(identity: cached);

      expect(await foreground.withdrawConsent(), isTrue);
      expect(await foreground.grantConsent(), isTrue);
      final fresh = (await foreground.currentInstallId())!;
      expect(fresh, isNot(oldId));
      await enqueueActive(harness.repository, oldId);
      await enqueueActive(harness.repository, fresh);
      api.installIds.clear();

      await background.runBackgroundUpload();
      expect(api.installIds, [fresh]);
      expect(await harness.repository.pendingCountForInstall(oldId), 1);
      foreground.dispose();
    });

    test('G 取批后撤回重授，旧批不发且旧上传不接手新轮', () async {
      final foreground = build();
      final oldId = await seedRound(foreground);
      await enqueueActive(harness.repository, oldId);
      final blocked = _BlockedGate();
      final background = build(gate: blocked);
      final upload = background.runBackgroundUpload();

      try {
        await blocked.entered.future.timeout(const Duration(seconds: 5));
        expect(await foreground.withdrawConsent(), isTrue);
        expect(await foreground.grantConsent(), isTrue);
        final fresh = (await foreground.currentInstallId())!;
        await enqueueActive(harness.repository, fresh);
        api.installIds.clear();

        blocked.resume.complete();
        expect((await upload).sent, 0);
        expect(api.installIds, isEmpty);
        expect(await harness.repository.pendingCountForInstall(fresh), 1);
      } finally {
        if (!blocked.resume.isCompleted) {
          blocked.resume.complete();
        }
        await upload;
        foreground.dispose();
      }
    });

    test('G 旧轮开始的前台计时不能向新一轮入队', () async {
      final ready = Completer<Future<void> Function()>();
      final original = build(
        timerFactory: (_, callback) {
          if (!ready.isCompleted) {
            ready.complete(callback);
          }
          return Timer(const Duration(days: 1), () {});
        },
      );
      final oldId = await seedRound(original);
      final tick = await ready.future;
      final next = restart();
      expect(await next.withdrawConsent(), isTrue);
      expect(await next.grantConsent(), isTrue);
      api.installIds.clear();
      harness.clock.advance(const Duration(seconds: 11));
      await tick();
      expect(await harness.repository.all(), isEmpty);
      expect(api.installIds, isEmpty);
      expect(await next.currentInstallId(), isNot(oldId));
      original.dispose();
    });

    test('H 两个授权管理器共享同一磁盘写锁', () async {
      final entered = Completer<void>();
      final release = Completer<void>();
      final first = consent().withLocalState(() async {
        entered.complete();
        await release.future;
      });
      await entered.future.timeout(const Duration(seconds: 5));
      final second = consent().withLocalState(() async {
        expect(release.isCompleted, isTrue);
      });
      try {
        await expectLater(
          second.timeout(const Duration(milliseconds: 100)),
          throwsA(isA<TimeoutException>()),
        );
      } finally {
        release.complete();
        await first;
        await second;
      }
    });

    test('H 旧后台清理解除 cancel 后保留新轮身份、队列和已上报日期', () async {
      final databasePath = '${harness.supportDirectory.path}/round-test.db';
      final db = await openDatabase(
        databasePath,
        version: AnalyticsEventRepository.schemaVersion,
        onCreate: (db, _) => AnalyticsEventRepository.debugCreateSchema(db),
      );
      addTearDown(db.close);
      AnalyticsEventRepository repository() => AnalyticsEventRepository(
            clock: harness.clock,
            databaseProvider: () async => db,
            databaseExistsProvider: () async => true,
          );

      final first = build(repository: repository());
      expect(await first.grantConsent(), isTrue);
      final oldId = await first.currentInstallId();
      await consent().decline();

      final blocked = _BlockedCancelWorker();
      final workerRepository = repository();
      final background =
          build(uploadWorker: blocked, repository: workerRepository);
      final cleanup = background.runBackgroundUpload();
      try {
        await blocked.entered.future.timeout(const Duration(seconds: 5));
        final freshRepository = repository();
        final foreground = build(repository: freshRepository);
        expect(
          await foreground.grantConsent().timeout(const Duration(seconds: 5)),
          isTrue,
        );
        final fresh = (await foreground.currentInstallId())!;
        expect(fresh, isNot(oldId));
        await enqueueActive(freshRepository, fresh);
        final statDate = harness.clock.todayStatDate();
        await freshRepository.markActiveReported(statDate);
        final state = await consent().read(refresh: true);
        final events = await freshRepository.all();
        expect(events, hasLength(1));
        expect(events.single.installId, fresh);
        api.installIds.clear();

        blocked.release.complete();
        expect((await cleanup).sent, 0);

        final readBack = repository();
        await readBack.loadReportedDates();
        expect(readBack.reportedActiveDates, {statDate});
        expect(
          (await readBack.all())
              .map((event) => (event.localId, event.installId)),
          events.map((event) => (event.localId, event.installId)),
        );
        expect(await harness.identityManager().getInstallId(), fresh);
        expect((await consent().read(refresh: true)).roundId, state.roundId);
        expect(api.installIds, isEmpty);
      } finally {
        if (!blocked.release.isCompleted) {
          blocked.release.complete();
        }
        await cleanup;
        background.dispose();
        first.dispose();
      }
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

class _BlockedGate extends _Gate {
  final entered = Completer<void>();
  final resume = Completer<void>();

  @override
  Future<int> reserve(int count) async {
    entered.complete();
    await resume.future;
    return count;
  }
}

class _BlockedCancelWorker extends _Worker {
  final entered = Completer<void>();
  final release = Completer<void>();

  @override
  Future<void> cancel() async {
    entered.complete();
    await release.future;
  }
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
      getOrCreateInstallIdWithState({
    String? consentRound,
    String? verifiedLegacyInstallId,
  }) =>
          _inner.getOrCreateInstallIdWithState(
            consentRound: consentRound,
            verifiedLegacyInstallId: verifiedLegacyInstallId,
          );

  @override
  Future<AnalyticsRoundIdentity?> readRoundIdentity(String roundId) =>
      _inner.readRoundIdentity(roundId);

  @override
  Future<({String installId, DateTime firstLaunchAt})?> readLegacyIdentity() =>
      _inner.readLegacyIdentity();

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
      getOrCreateInstallIdWithState({
    String? consentRound,
    String? verifiedLegacyInstallId,
  }) =>
          _inner.getOrCreateInstallIdWithState(
            consentRound: consentRound,
            verifiedLegacyInstallId: verifiedLegacyInstallId,
          );

  @override
  Future<AnalyticsRoundIdentity?> readRoundIdentity(String roundId) =>
      _inner.readRoundIdentity(roundId);

  @override
  Future<({String installId, DateTime firstLaunchAt})?> readLegacyIdentity() =>
      _inner.readLegacyIdentity();

  @override
  Future<bool> clearInstallId() async {
    throw StateError('identity cleanup interrupted');
  }

  @override
  void debugResetCache() => _inner.debugResetCache();
}
