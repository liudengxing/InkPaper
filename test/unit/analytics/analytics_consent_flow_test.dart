import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/services/analytics/analytics_api_client.dart';
import 'package:inkpaper/services/analytics/analytics_config.dart';
import 'package:inkpaper/services/analytics/analytics_consent.dart';
import 'package:inkpaper/services/analytics/analytics_coordinator.dart';
import 'package:inkpaper/services/analytics/analytics_event.dart';
import 'package:inkpaper/services/analytics/analytics_event_repository.dart';
import 'package:inkpaper/services/analytics/analytics_upload_worker.dart';
import 'package:inkpaper/services/analytics/install_identity_manager.dart';
import 'package:sqflite/sqflite.dart';

import 'analytics_test_harness.dart';

/// V1.1「InkPaper 用户体验改善计划」授权机制的端到端测试。
///
/// 覆盖任务书 §11.1（授权）与 §六（重点测试场景 1–15）。
///
/// 所有用例都通过依赖注入把 **ApiClient 换成一个永不联网的假实现**，
/// 并断言它被调用的次数——「未授权时完全不访问统计接口」这条要求必须由
/// 调用次数证明，而不是靠肉眼读代码。
void main() {
  late AnalyticsTestHarness harness;
  late _CountingApiClient api;
  late _RecordingWorker worker;

  setUp(() async {
    // `_ManualTimer.live` 是静态列表，跨用例会残留上一个用例的计时器，
    // 导致「结算」时误触旧回调。每个用例开始前清空。
    _ManualTimer.live.clear();
    harness = AnalyticsTestHarness();
    await harness.setUp();
    api = _CountingApiClient();
    worker = _RecordingWorker();
  });

  tearDown(() async {
    await harness.tearDown();
  });

  /// 构造一个把全部外部依赖换成测试替身的协调器。
  AnalyticsCoordinator buildCoordinator({
    bool buildEnabled = true,
    AnalyticsConsentManager? consent,
    AnalyticsEventRepository? repository,
  }) {
    final consentManager = consent ??
        AnalyticsConsentManager(
          supportDirectoryProvider: () async => harness.supportDirectory,
          clock: harness.clock,
        );
    return AnalyticsCoordinator(
      identityManager: harness.identityManager(),
      repository: repository ?? harness.repository,
      consentManager: consentManager,
      apiClient: api,
      gate: harness.unlimitedGate(),
      clock: harness.clock,
      worker: worker,
      uploadEnabled: buildEnabled,
      appVersion: '1.2.3',
      // 前台计时用可手动触发的计时器：真实 Timer 不会跟随 Fake 时钟推进，
      // 否则「前台满 10 秒」这类用例只能靠 sleep，既慢又不稳定。
      timerFactory: (delay, callback) => _ManualTimer(callback),
    );
  }

  Future<File> consentFile() async => File(
        '${harness.supportDirectory.path}${Platform.pathSeparator}'
        '${AnalyticsConsentManager.fileName}',
      );

  Future<File> identityFile() async => File(
        '${harness.supportDirectory.path}${Platform.pathSeparator}'
        '${InstallIdentityManager.fileName}',
      );

  File analyticsDatabaseFile() => File(
        '${harness.supportDirectory.path}${Platform.pathSeparator}'
        '${AnalyticsConfig.databaseName}',
      );

  // ---------------------------------------------------------------------------
  // 07：拒绝统计不能在用户机器上留下一个统计库文件
  // ---------------------------------------------------------------------------

  group('07 拒绝统计不留库文件', () {
    test('首次拒绝只写授权选择，不创建 analytics.db', () async {
      final dbFile = analyticsDatabaseFile();
      final repository = AnalyticsEventRepository(
        clock: harness.clock,
        databaseProvider: () => databaseFactory.openDatabase(
          dbFile.path,
          options: OpenDatabaseOptions(
            version: AnalyticsEventRepository.schemaVersion,
            onCreate: (db, version) =>
                AnalyticsEventRepository.debugCreateSchema(db),
          ),
        ),
        databaseExistsProvider: dbFile.exists,
      );
      final coordinator = buildCoordinator(repository: repository);

      await coordinator.declineConsent();

      expect(
        await dbFile.exists(),
        isFalse,
        reason: '「暂不参与」不该为了清空反而把这个库建出来',
      );
      expect((await coordinator.consentState()).status, ConsentStatus.declined);
      coordinator.dispose();
    });

    test('已经有统计库时撤回授权会清空它', () async {
      final dbFile = analyticsDatabaseFile();
      final db = await databaseFactory.openDatabase(
        dbFile.path,
        options: OpenDatabaseOptions(
          version: AnalyticsEventRepository.schemaVersion,
          onCreate: (db, version) =>
              AnalyticsEventRepository.debugCreateSchema(db),
        ),
      );
      final repository = AnalyticsEventRepository(
        clock: harness.clock,
        databaseProvider: () async => db,
        databaseExistsProvider: dbFile.exists,
      );
      await repository.enqueueActive(
        installId: '11111111-1111-4111-8111-000000000001',
        appVersion: '1.2.3',
        occurredAt: harness.clock.now(),
        statDate: harness.clock.todayStatDate(),
      );
      expect(await dbFile.exists(), isTrue);
      expect(await repository.count(), 1);

      final coordinator = buildCoordinator(repository: repository);
      await coordinator.withdrawConsent();

      expect(await repository.count(), 0);
      expect((await coordinator.consentState()).status, ConsentStatus.declined);

      coordinator.dispose();
      // Windows 上不关连接，临时目录会删不掉。
      await db.close();
    });
  });

  // ---------------------------------------------------------------------------
  // 场景 1–5：首次启动告知与选择
  // ---------------------------------------------------------------------------

  group('首次启动与选择', () {
    test('1. 首次启动时授权状态为 unknown（需要展示告知页）', () async {
      final coordinator = buildCoordinator();
      final state = await coordinator.consentState();

      expect(state.status, ConsentStatus.unknown);
      expect(state.hasDecided, isFalse);
      expect(await consentFile().then((f) => f.exists()), isFalse);
      coordinator.dispose();
    });

    test('2. 同意后生成 UUID，并产生一条 install 事件', () async {
      final coordinator = buildCoordinator();
      // 上传成功会删掉已上报事件，这里先让第一轮上传失败，把事件留在队列里，
      // 才能观察到「确实产生了一条 install」。
      api.failNext = true;
      final ok = await coordinator.grantConsent();

      expect(ok, isTrue);
      final installId = await coordinator.currentInstallId();
      expect(installId, isNotNull);
      expect(installId, harness.generatedUuids.single);

      final events = await harness.repository.all();
      expect(events, hasLength(1));
      expect(events.single.type.wireName, 'install');
      expect(events.single.installId, installId);

      final state = await coordinator.consentState();
      expect(state.status, ConsentStatus.accepted);
      expect(state.consentedAt, isNotNull);
      expect(state.version, AnalyticsConsentManager.currentVersion);
      coordinator.dispose();
    });

    test('3. 拒绝后没有 UUID、没有事件、没有队列', () async {
      final coordinator = buildCoordinator();
      await coordinator.withdrawConsent();

      expect(await coordinator.currentInstallId(), isNull);
      expect(await identityFile().then((f) => f.exists()), isFalse);
      expect(await harness.repository.count(), 0);
      expect(harness.generatedUuids, isEmpty);

      final state = await coordinator.consentState();
      expect(state.status, ConsentStatus.declined);
      expect(state.declinedAt, isNotNull);
      coordinator.dispose();
    });

    test('4. 拒绝后重启不再弹窗（状态已 decided 且持久化）', () async {
      final coordinator = buildCoordinator();
      await coordinator.withdrawConsent();
      coordinator.dispose();

      // 模拟进程重启：新的授权管理器，无内存缓存，只读盘。
      final restarted = AnalyticsConsentManager(
        supportDirectoryProvider: () async => harness.supportDirectory,
        clock: harness.clock,
      );
      final state = await restarted.read();

      expect(state.status, ConsentStatus.declined);
      expect(state.hasDecided, isTrue);
    });

    test('关闭告知页（未选择）也落成 declined，避免重复弹窗', () async {
      final coordinator = buildCoordinator();
      await coordinator.dismissConsentPrompt();

      final state = await coordinator.consentState();
      expect(state.status, ConsentStatus.declined);
      expect(state.hasDecided, isTrue);
      // 但和「明确拒绝」区分开：关页不写 declinedAt。
      expect(state.declinedAt, isNull);
      // 同样不产生任何统计数据。
      expect(await coordinator.currentInstallId(), isNull);
      expect(await harness.repository.count(), 0);
      coordinator.dispose();
    });

    test('5. 设置页可以主动开启（拒绝后再同意）', () async {
      final coordinator = buildCoordinator();
      await coordinator.withdrawConsent();
      expect((await coordinator.consentState()).status, ConsentStatus.declined);

      final ok = await coordinator.grantConsent();
      expect(ok, isTrue);

      final state = await coordinator.consentState();
      expect(state.status, ConsentStatus.accepted);
      expect(state.declinedAt, isNull, reason: '重新同意后必须清掉旧的拒绝时间');
      expect(await coordinator.currentInstallId(), isNotNull);
      coordinator.dispose();
    });
  });

  // ---------------------------------------------------------------------------
  // 场景 6–7：正常产生事件
  // ---------------------------------------------------------------------------

  group('同意后正常统计', () {
    test('6. 开启后产生 install，且时间取同意时刻而非安装时刻', () async {
      // 安装很久之后才同意：把时钟推到 10 天后。
      harness.clock.advance(const Duration(days: 10));
      final coordinator = buildCoordinator();
      api.failNext = true; // 留住事件以便观察
      await coordinator.grantConsent();

      final events = await harness.repository.all();
      final install = events.singleWhere((e) => e.type.wireName == 'install');
      // 差值应远小于 10 天——install 记的是同意时间，不回填到安装日。
      expect(
        harness.clock.now().difference(install.occurredAt).inMinutes.abs(),
        lessThan(5),
      );
      coordinator.dispose();
    });

    test('7. 前台满 10 秒产生 active，不足 10 秒不产生', () async {
      final coordinator = buildCoordinator();
      await coordinator.grantConsent();
      // 清掉 grant 时的 install，只看 active。
      await harness.repository.clear();
      // 让之后的所有上传都失败，active 才会留在队列里可观察。
      api.alwaysFail = true;

      // 不足 10 秒：5 秒后进后台。
      harness.clock.advance(const Duration(seconds: 5));
      coordinator.onAppPaused();
      await _flushAsync();
      // 暂停会取消计时器，这里不该有待触发的计时器。
      expect(_ManualTimer.live, isEmpty, reason: '进后台必须取消前台计时');
      expect(await harness.repository.count(), 0);

      // 重新回前台，满 10 秒。
      coordinator.onAppResumed();
      // onAppResumed 内部要先异步过授权检查才启动计时，必须等它跑完。
      await _flushAsync();
      expect(_ManualTimer.live, hasLength(1), reason: '回前台应重新排一次计时');

      harness.clock.advance(const Duration(seconds: 11));
      await _settleActive(coordinator);
      await _flushAsync();
      expect(await harness.repository.count(), 1);
      coordinator.dispose();
    });

    test('同一天重复打开只产生一条 active', () async {
      final coordinator = buildCoordinator();
      await coordinator.grantConsent();
      await harness.repository.clear();

      // 让上传持续失败，事件才会留在队列里供计数；
      // 否则第一条 active 上报成功后就被删了，count() 永远是 0。
      api.failNext = true;

      for (var i = 0; i < 3; i++) {
        coordinator.onAppResumed();
        await _flushAsync();
        harness.clock.advance(const Duration(seconds: 12));
        await _settleActive(coordinator);
        coordinator.onAppPaused();
        await _flushAsync();
        api.failNext = true; // 每轮都保持失败
      }

      final events = await harness.repository.all();
      final actives = events.where((e) => e.type.wireName == 'active').toList();
      expect(actives, hasLength(1), reason: '同一天多次打开只能有一条 active');
      coordinator.dispose();
    });
  });

  // ---------------------------------------------------------------------------
  // 场景 8–14：退出与未授权行为
  // ---------------------------------------------------------------------------

  group('退出计划', () {
    test('8. 关闭后停止产生 active', () async {
      final coordinator = buildCoordinator();
      await coordinator.grantConsent();
      await harness.repository.clear();

      await coordinator.withdrawConsent();

      coordinator.onAppResumed();
      harness.clock.advance(const Duration(seconds: 30));
      await _settleActive(coordinator);

      expect(await harness.repository.count(), 0);
      coordinator.dispose();
    });

    test('9. 关闭后清理本地队列', () async {
      final coordinator = buildCoordinator();
      api.failNext = true; // 上传失败，事件留在队列里
      await coordinator.grantConsent();
      expect(await harness.repository.count(), greaterThan(0));

      await coordinator.withdrawConsent();
      expect(await harness.repository.count(), 0);
      coordinator.dispose();
    });

    test('10. 关闭后删除安装 UUID', () async {
      final coordinator = buildCoordinator();
      await coordinator.grantConsent();
      final before = await coordinator.currentInstallId();
      expect(before, isNotNull);

      await coordinator.withdrawConsent();

      expect(await coordinator.currentInstallId(), isNull);
      expect(await identityFile().then((f) => f.exists()), isFalse);
      coordinator.dispose();
    });

    test('11. 关闭后已调度任务不能继续上传（后台入口二次检查）', () async {
      final coordinator = buildCoordinator();
      await coordinator.grantConsent();
      final callsAfterGrant = api.callCount;
      expect(callsAfterGrant, greaterThan(0), reason: '同意后应尝试上报一次');

      await coordinator.withdrawConsent();
      final callsAfterWithdraw = api.callCount;

      // 模拟 WorkManager 在取消前已经把 Worker 拉起来。
      final report = await coordinator.runBackgroundUpload();

      expect(
        api.callCount,
        callsAfterWithdraw,
        reason: '退出后后台任务不得再访问统计接口',
      );
      expect(report.sent, 0);
      coordinator.dispose();
    });

    test('12. 重新开启生成新 UUID，不复用旧身份', () async {
      final coordinator = buildCoordinator();
      await coordinator.grantConsent();
      final first = await coordinator.currentInstallId();

      await coordinator.withdrawConsent();
      await coordinator.grantConsent();
      final second = await coordinator.currentInstallId();

      expect(first, isNotNull);
      expect(second, isNotNull);
      expect(second, isNot(first));
      expect(harness.generatedUuids, hasLength(2));
      coordinator.dispose();
    });

    test('13. 重新开启不补传之前的数据', () async {
      final coordinator = buildCoordinator();
      // 让第一轮上传失败，把 install 事件留在队列里。
      api.failNext = true;
      await coordinator.grantConsent();
      final oldInstallId = await coordinator.currentInstallId();
      final pendingBefore = await harness.repository.count();
      expect(pendingBefore, greaterThan(0));

      await coordinator.withdrawConsent();
      expect(await harness.repository.count(), 0, reason: '退出必须清空队列');

      api.failNext = true; // 让新一轮的 install 也留在队列里便于观察
      await coordinator.grantConsent();

      // 重新开启后队列里只应有新身份产生的那条 install。
      final events = await harness.repository.all();
      final newInstallId = await coordinator.currentInstallId();
      expect(newInstallId, isNot(oldInstallId));
      expect(events, isNotEmpty);
      for (final event in events) {
        expect(
          event.installId,
          newInstallId,
          reason: '退出前的旧事件不得进入新队列',
        );
      }
      coordinator.dispose();
    });

    test('14. 未授权时完全不访问统计接口', () async {
      final coordinator = buildCoordinator();

      await coordinator.start();
      coordinator.onAppResumed();
      harness.clock.advance(const Duration(seconds: 30));
      await _settleActive(coordinator);
      await coordinator.requestUpload();
      await coordinator.runBackgroundUpload();
      coordinator.onAppPaused();
      await Future<void>.delayed(Duration.zero);

      expect(api.callCount, 0, reason: '未授权时不得发起任何统计请求');
      expect(await harness.repository.count(), 0);
      expect(harness.generatedUuids, isEmpty, reason: '未授权时不得生成 UUID');
      coordinator.dispose();
    });

    test('14b. 未授权时不会创建 analytics.db 文件', () async {
      final coordinator = buildCoordinator();
      await coordinator.start();

      final dbFile = File(
        '${harness.supportDirectory.path}${Platform.pathSeparator}'
        '${AnalyticsConfig.databaseName}',
      );
      // 测试用内存库，所以这里断言的是「没有走到仓储层」的间接证据：
      // 队列计数为 0 且 UUID 未生成。
      expect(await coordinator.pendingEventCount(), 0);
      expect(await dbFile.exists(), isFalse);
      coordinator.dispose();
    });
  });

  // ---------------------------------------------------------------------------
  // 编译期总开关
  // ---------------------------------------------------------------------------

  group('编译期总开关', () {
    test('总开关关闭时 grantConsent 不写授权、不生成 UUID、不联网', () async {
      final coordinator = buildCoordinator(buildEnabled: false);

      final ok = await coordinator.grantConsent();

      expect(ok, isFalse);
      final state = await coordinator.consentState();
      expect(
        state.status,
        ConsentStatus.unknown,
        reason: '不开放统计的构建不应把用户选择记成已同意',
      );
      expect(harness.generatedUuids, isEmpty);
      expect(api.callCount, 0);
      expect(await harness.repository.count(), 0);
      coordinator.dispose();
    });

    test('总开关关闭时 start() 什么都不做', () async {
      final coordinator = buildCoordinator(buildEnabled: false);
      await coordinator.start();

      expect(api.callCount, 0);
      expect(harness.generatedUuids, isEmpty);
      expect(await harness.repository.count(), 0);
      coordinator.dispose();
    });

    test('用户同意但总开关关闭时，isParticipationActive 仍为 false', () async {
      // 先在有授权的构建里同意，再用「总开关关闭」的构建去读。
      final consent = AnalyticsConsentManager(
        supportDirectoryProvider: () async => harness.supportDirectory,
        clock: harness.clock,
      );
      await consent.accept();

      final disabled = buildCoordinator(buildEnabled: false, consent: consent);
      expect(await disabled.isParticipationActive(), isFalse);
      disabled.dispose();
    });
  });

  // ---------------------------------------------------------------------------
  // 授权状态持久化
  // ---------------------------------------------------------------------------

  group('授权状态持久化', () {
    test('四个字段都能落盘并读回', () async {
      final manager = AnalyticsConsentManager(
        supportDirectoryProvider: () async => harness.supportDirectory,
        clock: harness.clock,
      );
      await manager.accept();

      final file = await consentFile();
      expect(await file.exists(), isTrue);
      final raw = await file.readAsString();
      expect(raw, contains('"status":"accepted"'));
      expect(raw, contains('"version":1'));
      expect(raw, contains('consented_at'));

      manager.debugResetCache();
      final state = await manager.read();
      expect(state.status, ConsentStatus.accepted);
      expect(state.version, AnalyticsConsentManager.currentVersion);
      expect(state.consentedAt, isNotNull);
    });

    test('重复 accept 不刷新同意时间', () async {
      final manager = AnalyticsConsentManager(
        supportDirectoryProvider: () async => harness.supportDirectory,
        clock: harness.clock,
      );
      final first = await manager.accept();
      harness.clock.advance(const Duration(hours: 3));
      final second = await manager.accept();

      expect(second.consentedAt, first.consentedAt);
    });

    test('文件损坏时按 unknown 处理，不抛异常', () async {
      final file = await consentFile();
      await file.parent.create(recursive: true);
      await file.writeAsString('{ this is not json');

      final manager = AnalyticsConsentManager(
        supportDirectoryProvider: () async => harness.supportDirectory,
        clock: harness.clock,
      );
      final state = await manager.read();
      expect(state.status, ConsentStatus.unknown);
      expect(state.hasDecided, isFalse);
    });

    test('isEnabled 同时要求总开关与用户授权', () async {
      final manager = AnalyticsConsentManager(
        supportDirectoryProvider: () async => harness.supportDirectory,
        clock: harness.clock,
      );
      expect(await manager.isEnabled(buildEnabled: true), isFalse);
      expect(await manager.isEnabled(buildEnabled: false), isFalse);

      await manager.accept();
      expect(await manager.isEnabled(buildEnabled: true), isTrue);
      expect(await manager.isEnabled(buildEnabled: false), isFalse);

      await manager.decline();
      expect(await manager.isEnabled(buildEnabled: true), isFalse);
    });
  });

  // ---------------------------------------------------------------------------
  // 场景 15：未授权不影响原有功能
  // ---------------------------------------------------------------------------

  group('未授权不影响原有功能', () {
    test('15. 未授权时所有统计入口都不抛异常', () async {
      final coordinator = buildCoordinator();
      // 每个入口都调用一次，任何一个抛出都会让本用例失败。
      await coordinator.start();
      coordinator.onAppResumed();
      coordinator.onAppPaused();
      await coordinator.requestUpload();
      await coordinator.runBackgroundUpload();
      await coordinator.dismissConsentPrompt();
      await coordinator.withdrawConsent();
      await coordinator.withdrawConsent(); // 幂等：重复退出不应报错

      expect(await coordinator.isParticipationActive(), isFalse);
      coordinator.dispose();
    });

    test('退出后再次退出是幂等的', () async {
      final coordinator = buildCoordinator();
      await coordinator.grantConsent();
      await coordinator.withdrawConsent();
      await coordinator.withdrawConsent();

      expect((await coordinator.consentState()).status, ConsentStatus.declined);
      expect(await harness.repository.count(), 0);
      coordinator.dispose();
    });
  });

  // ---------------------------------------------------------------------------
  // 欢迎页只弹一次：welcomeSeen 持久标记
  // ---------------------------------------------------------------------------

  group('欢迎页只弹一次', () {
    test('没看过欢迎页时 welcomeSeen 为 false', () async {
      final coordinator = buildCoordinator();
      expect((await coordinator.consentState()).welcomeSeen, isFalse);
      coordinator.dispose();
    });

    test('markWelcomeSeen 写入并跨重启保留', () async {
      final coordinator = buildCoordinator();
      await coordinator.markWelcomeSeen();
      expect((await coordinator.consentState()).welcomeSeen, isTrue);
      coordinator.dispose();

      // 模拟进程重启：新的授权管理器读盘。
      final restarted = AnalyticsConsentManager(
        supportDirectoryProvider: () async => harness.supportDirectory,
        clock: harness.clock,
      );
      expect((await restarted.read()).welcomeSeen, isTrue);
    });

    test('markWelcomeSeen 不改授权状态：不生成身份，也不允许统计', () async {
      final coordinator = buildCoordinator();
      await coordinator.markWelcomeSeen();

      final state = await coordinator.consentState();
      expect(state.status, ConsentStatus.unknown);
      expect(state.hasDecided, isFalse);
      expect(state.allowsCollection, isFalse);
      expect(await coordinator.currentInstallId(), isNull);
      expect(await harness.repository.count(), 0);
      expect(harness.generatedUuids, isEmpty);
      coordinator.dispose();
    });

    test('同意的同时就记下 welcomeSeen', () async {
      final coordinator = buildCoordinator();
      api.failNext = true; // 留住事件
      await coordinator.grantConsent();
      expect((await coordinator.consentState()).welcomeSeen, isTrue);
      coordinator.dispose();
    });

    test('拒绝也记下 welcomeSeen（拒绝后不再弹）', () async {
      final coordinator = buildCoordinator();
      await coordinator.withdrawConsent();
      expect((await coordinator.consentState()).welcomeSeen, isTrue);
      coordinator.dispose();
    });

    test('重复 markWelcomeSeen 幂等，不刷新同意时间', () async {
      final coordinator = buildCoordinator();
      api.failNext = true;
      await coordinator.grantConsent();
      final acceptedAt = (await coordinator.consentState()).consentedAt;
      harness.clock.advance(const Duration(hours: 3));

      await coordinator.markWelcomeSeen();
      final state = await coordinator.consentState();
      expect(state.consentedAt, acceptedAt);
      expect(state.welcomeSeen, isTrue);
      coordinator.dispose();
    });
  });
}

/// 让协调器内部的异步回调跑完。
///
/// `onAppResumed()` / `onAppPaused()` 是同步方法，但内部用 `unawaited` 启动了一条
/// 异步链：先过授权检查（其中可能读磁盘上的授权文件），再启动计时。测试如果
/// 不等这条链跑完就断言「计时器已排上」，会看到「还没开始」的假象。
///
/// 用真实时间片而不是单纯的 `Duration.zero`：文件 IO 完成的事件不一定排在
/// 微任务队列里，光刷微任务刷不出来。
Future<void> _flushAsync() async {
  for (var i = 0; i < 4; i++) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

/// 让前台观察者结算一次。
///
/// 生产里由 `Timer` 在 10 秒后触发；测试里计时器被换成 [_ManualTimer]，
/// 不会自己触发，所以这里显式唤醒它——与现有 `analytics_lifecycle_test.dart`
/// 的做法一致，避免依赖真实时间。
Future<void> _settleActive(AnalyticsCoordinator coordinator) async {
  for (final timer in _ManualTimer.takeAll()) {
    await timer.fire();
  }
}

/// 不会自动触发的计时器，由测试手动 [fire]。
///
/// 每个用例只应唤醒**自己**创建的计时器：静态 `live` 列表如果跨用例共享，
/// 上一个用例遗留的计时器会被误触发，导致回调落在已 dispose 的协调器上
/// （并行跑全量时尤其明显）。所以用 [takeAll] 一次性取走并清空。
class _ManualTimer implements Timer {
  _ManualTimer(this.callback) {
    live.add(this);
  }

  /// 当前挂着的计时器（每次结算后清空）。
  static final List<_ManualTimer> live = <_ManualTimer>[];

  /// 取走全部挂着的计时器并清空列表，避免重复触发。
  static List<_ManualTimer> takeAll() {
    final taken = List<_ManualTimer>.from(live);
    live.clear();
    return taken;
  }

  final Future<void> Function() callback;
  bool _cancelled = false;
  final int _tickCounter = 0;

  @override
  int get tick => _tickCounter;

  @override
  bool get isActive => !_cancelled;

  Future<void> fire() async {
    if (_cancelled) {
      return;
    }
    _cancelled = true;
    await callback();
  }

  @override
  void cancel() {
    _cancelled = true;
    live.remove(this);
  }
}

/// 只计数、不联网的 API 客户端替身。
///
/// 关键职责是让「未授权时 callCount == 0」成为可断言的事实。
class _CountingApiClient extends AnalyticsApiClient {
  _CountingApiClient();

  int callCount = 0;
  bool failNext = false;

  /// 置 true 后所有后续请求都失败（用于「事件留在队列里」的观察）。
  bool alwaysFail = false;

  @override
  Future<AnalyticsUploadOutcome> send(List<AnalyticsEvent> events) async {
    callCount++;
    if (alwaysFail || failNext) {
      failNext = false;
      return const AnalyticsUploadOutcome(
        status: AnalyticsUploadStatus.networkError,
        errorCode: 'SIMULATED_OFFLINE',
      );
    }
    return AnalyticsUploadOutcome(
      status: AnalyticsUploadStatus.ok,
      accepted: events.length,
    );
  }
}

/// 记录调用、不触达原生通道的 Worker 替身。
class _RecordingWorker extends AnalyticsUploadWorker {
  _RecordingWorker() : super(supported: false);

  int ensureCount = 0;
  int cancelCount = 0;
  int expediteCount = 0;

  @override
  Future<bool> ensureScheduled() async {
    ensureCount++;
    return true;
  }

  @override
  Future<void> cancel() async {
    cancelCount++;
  }

  @override
  Future<bool> expedite() async {
    expediteCount++;
    return true;
  }
}
