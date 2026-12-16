import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/services/analytics/analytics_clock.dart';
import 'package:inkpaper/services/analytics/analytics_config.dart';
import 'package:inkpaper/services/analytics/analytics_event.dart';
import 'package:inkpaper/services/analytics/analytics_event_repository.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'analytics_test_harness.dart';

/// 本地统计事件队列（SQLite）的行为契约：去重、取批顺序、重试、裁剪、已上报日期。
void main() {
  // 固定标识，保证失败信息可复现。
  const installA = '11111111-1111-4111-8111-000000000001';
  const installB = '11111111-1111-4111-8111-000000000002';
  const version = '1.2.3';

  late AnalyticsTestHarness harness;
  late AnalyticsEventRepository repository;

  // 每个用例自己持有的连接。harness 的 `:memory:` 库在 sqflite_common_ffi 下
  // 按连接隔离，所以「第二个仓库实例读同一份数据」用临时文件库来做。
  late List<Database> connections;
  String? databasePath;

  setUp(() async {
    harness = AnalyticsTestHarness();
    await harness.setUp();
    repository = harness.repository;
    connections = <Database>[];
    databasePath = null;
  });

  tearDown(() async {
    await repository.clear();
    for (final db in connections) {
      await db.close();
    }
    final path = databasePath;
    if (path != null) {
      for (final candidate in [
        path,
        '$path-journal',
        '$path-wal',
        '$path-shm',
      ]) {
        final file = File(candidate);
        if (file.existsSync()) {
          await file.delete();
        }
      }
    }
    await harness.tearDown();
  });

  /// 另建一个仓库实例，指向同一份真实数据——同一安装、同一张表，只是换了
  /// `maxQueueSize` 或进程内状态（模拟重启后的新实例）。
  ///
  /// harness 的 `:memory:` 库按连接隔离，所以这里换用一个临时文件库；
  /// 需要多个实例协作的用例必须**全程**用它自己的仓库读写，不能混用 harness 的。
  Future<AnalyticsEventRepository> newRepositoryOverSameDatabase({
    int maxQueueSize = AnalyticsConfig.maxQueueSize,
  }) async {
    final path = databasePath ??=
        '${harness.supportDirectory.path}${Platform.pathSeparator}analytics.db';
    final db = await databaseFactory.openDatabase(
      path,
      options: OpenDatabaseOptions(
        version: AnalyticsEventRepository.schemaVersion,
        singleInstance: false,
        onCreate: (db, version) =>
            AnalyticsEventRepository.debugCreateSchema(db),
      ),
    );
    connections.add(db);
    return AnalyticsEventRepository(
      clock: harness.clock,
      maxQueueSize: maxQueueSize,
      databaseProvider: () async => db,
    );
  }

  /// 在给定仓库上入队 install；默认走 harness 的队列。
  Future<AnalyticsEvent> enqueueInstall(
    String installId, {
    DateTime? occurredAt,
    AnalyticsEventRepository? on,
  }) async {
    final event = await (on ?? repository).enqueueInstall(
      installId: installId,
      appVersion: version,
      occurredAt: occurredAt ?? harness.clock.now(),
    );
    expect(event, isNotNull, reason: '首次入队必须成功');
    return event!;
  }

  /// 在给定仓库上入队 active；默认走 harness 的队列。
  Future<AnalyticsEvent> enqueueActive(
    String installId,
    String statDate, {
    DateTime? occurredAt,
    AnalyticsEventRepository? on,
  }) async {
    final event = await (on ?? repository).enqueueActive(
      installId: installId,
      appVersion: version,
      occurredAt: occurredAt ?? harness.clock.now(),
      statDate: statDate,
    );
    expect(event, isNotNull, reason: '新日期首次入队必须成功');
    return event!;
  }

  group('enqueueInstall', () {
    test('写入给定 install_id / app_version / occurred_at，count 变 1，localId 为正',
        () async {
      final occurredAt = DateTime.utc(2026, 12, 9, 1, 30);

      final event = await repository.enqueueInstall(
        installId: installA,
        appVersion: version,
        occurredAt: occurredAt,
      );

      expect(event, isNotNull);
      expect(event!.type, AnalyticsEventType.install);
      expect(event.installId, installA);
      expect(event.appVersion, version);
      expect(event.occurredAt, occurredAt.toUtc());
      expect(event.statDate, isNull, reason: 'install 没有自然日语义');
      expect(event.localId, greaterThan(0));
      expect(await repository.count(), 1);

      final stored = (await repository.all()).single;
      expect(stored.localId, event.localId);
      expect(stored.installId, installA);
      expect(stored.appVersion, version);
      expect(stored.occurredAt, occurredAt.toUtc());
      expect(stored.createdAt, harness.clock.now().toUtc());

      expect(await repository.hasInstallEvent(installA), isTrue);
      expect(await repository.hasPendingInstall(), isTrue);
    });

    test('同一 install_id 只允许一条 install，第二次返回 null 且 count 仍是 1', () async {
      await enqueueInstall(installA);

      final duplicate = await repository.enqueueInstall(
        installId: installA,
        appVersion: version,
        occurredAt: harness.clock.now().add(const Duration(days: 3)),
      );

      expect(duplicate, isNull);
      expect(await repository.count(), 1);
      expect(
        (await repository.all()).single.occurredAt,
        harness.clock.now().toUtc(),
        reason: '重复入队不得改写已有事件的首次启动时间',
      );
    });

    test('不同 install_id 产生第二条 install', () async {
      await enqueueInstall(installA);
      await enqueueInstall(installB);

      expect(await repository.count(), 2);
      expect(await repository.hasInstallEvent(installA), isTrue);
      expect(await repository.hasInstallEvent(installB), isTrue);
      final installs = (await repository.all())
          .where((e) => e.type == AnalyticsEventType.install)
          .toList();
      expect(installs.map((e) => e.installId), [installA, installB]);
    });
  });

  group('enqueueActive', () {
    test('写入 statDate；同一 (install_id, stat_date) 重复返回 null 且 count 保持 1',
        () async {
      const statDate = '2026-12-09';

      final event = await repository.enqueueActive(
        installId: installA,
        appVersion: version,
        occurredAt: harness.clock.now(),
        statDate: statDate,
      );

      expect(event, isNotNull);
      expect(event!.type, AnalyticsEventType.active);
      expect(event.statDate, statDate);
      expect(event.installId, installA);
      expect(event.appVersion, version);
      expect(event.localId, greaterThan(0));
      expect(await repository.count(), 1);

      harness.clock.advance(const Duration(hours: 5));
      final duplicate = await repository.enqueueActive(
        installId: installA,
        appVersion: version,
        occurredAt: harness.clock.now(),
        statDate: statDate,
      );

      expect(duplicate, isNull, reason: '当天多次打开只产生一次');
      expect(await repository.count(), 1);
    });

    test('不同 stat_date 产生第二条 active', () async {
      await enqueueActive(installA, '2026-12-09');
      harness.clock.advance(const Duration(days: 1));
      await enqueueActive(installA, '2026-12-10');

      expect(await repository.count(), 2);
      final dates = (await repository.all()).map((e) => e.statDate).toList();
      expect(dates, ['2026-12-09', '2026-12-10']);
    });

    test('不同 install_id 的同一 stat_date 各自产生一条 active', () async {
      await enqueueActive(installA, '2026-12-09');
      await enqueueActive(installB, '2026-12-09');

      expect(await repository.count(), 2);
    });
  });

  group('fetchBatch', () {
    test('install 先于 active，即使 active 发生时间更早', () async {
      final early = DateTime.utc(2026, 12, 1, 0, 0, 1);
      final late = DateTime.utc(2026, 12, 9, 1);
      await enqueueActive(installA, '2026-12-01', occurredAt: early);
      await enqueueInstall(installA, occurredAt: late);

      final batch = await repository.fetchBatch(limit: 10);

      expect(batch, hasLength(2));
      expect(
        batch.first.type,
        AnalyticsEventType.install,
        reason: 'install 必须排在同一实例的 active 之前',
      );
      expect(batch[1].type, AnalyticsEventType.active);
      expect(batch[1].occurredAt, early);
    });

    test('同类型内按 occurred_at 升序', () async {
      await enqueueActive(
        installA,
        '2026-12-07',
        occurredAt: DateTime.utc(2026, 12, 7, 2),
      );
      await enqueueActive(
        installA,
        '2026-12-05',
        occurredAt: DateTime.utc(2026, 12, 5, 2),
      );
      await enqueueActive(
        installA,
        '2026-12-06',
        occurredAt: DateTime.utc(2026, 12, 6, 2),
      );

      final batch = await repository.fetchBatch(limit: 10);

      expect(
        batch.map((e) => e.statDate),
        ['2026-12-05', '2026-12-06', '2026-12-07'],
      );
    });

    test('遵守 limit，且按同一排序截断', () async {
      await enqueueActive(
        installA,
        '2026-12-06',
        occurredAt: DateTime.utc(2026, 12, 6),
      );
      await enqueueActive(
        installA,
        '2026-12-07',
        occurredAt: DateTime.utc(2026, 12, 7),
      );
      await enqueueInstall(installA, occurredAt: DateTime.utc(2026, 12, 8));

      final first = await repository.fetchBatch(limit: 2);
      expect(first, hasLength(2));
      expect(first.first.type, AnalyticsEventType.install);
      expect(first[1].statDate, '2026-12-06');

      final single = await repository.fetchBatch(limit: 1);
      expect(single, hasLength(1));
      expect(single.single.type, AnalyticsEventType.install);

      final empty = await repository.fetchBatch(limit: 0);
      expect(empty, isEmpty);
    });

    test('没有事件时返回空列表', () async {
      expect(await repository.fetchBatch(limit: 20), isEmpty);
    });
  });

  group('deleteByIds', () {
    test('只删除给定的 id', () async {
      final install = await enqueueInstall(installA);
      final active1 = await enqueueActive(installA, '2026-12-08');
      final active2 = await enqueueActive(installA, '2026-12-09');

      final removed =
          await repository.deleteByIds([install.localId, active1.localId]);

      expect(removed, 2);
      expect(await repository.count(), 1);
      final remaining = (await repository.all()).single;
      expect(remaining.localId, active2.localId);
      expect(remaining.statDate, '2026-12-09');
      expect(await repository.hasInstallEvent(installA), isFalse);
      expect(await repository.hasPendingInstall(), isFalse);
    });

    test('空集合与不存在的 id 都不删任何东西', () async {
      await enqueueInstall(installA);

      expect(await repository.deleteByIds(const <int>[]), 0);
      expect(await repository.deleteByIds([999999]), 0);
      expect(await repository.count(), 1);
    });
  });

  group('scheduleRetry', () {
    test('retryCount +1、写入 nextRetryAt / lastError，并按时间窗过滤取批', () async {
      final event = await enqueueInstall(installA);
      expect(event.retryCount, 0);
      expect(event.nextRetryAt, isNull);
      expect(event.lastError, isNull);

      final retryAt = harness.clock.now().add(const Duration(minutes: 5));
      await repository.scheduleRetry(
        ids: [event.localId],
        nextRetryAt: retryAt,
        errorCode: 'NETWORK',
      );

      final retried = (await repository.all()).single;
      expect(retried.retryCount, 1);
      expect(retried.nextRetryAt, retryAt);
      expect(retried.lastError, 'NETWORK');

      expect(
        await repository.fetchBatch(limit: 10),
        isEmpty,
        reason: 'next_retry_at 在未来时必须跳过',
      );

      // 还差 1 秒：仍在退避窗口内。
      harness.clock.advance(const Duration(minutes: 4, seconds: 59));
      expect(await repository.fetchBatch(limit: 10), isEmpty);

      // 越过 nextRetryAt：重新可取。
      harness.clock.advance(const Duration(seconds: 1));
      final batch = await repository.fetchBatch(limit: 10);
      expect(batch, hasLength(1));
      expect(batch.single.localId, event.localId);
      expect(batch.single.retryCount, 1);
      expect(batch.single.lastError, 'NETWORK');
    });

    test('多次失败累加 retryCount', () async {
      final event = await enqueueInstall(installA);

      for (var i = 1; i <= 3; i++) {
        await repository.scheduleRetry(
          ids: [event.localId],
          nextRetryAt: harness.clock.now().add(const Duration(seconds: 30)),
          errorCode: 'ERR_$i',
        );
        final current = (await repository.all()).single;
        expect(current.retryCount, i);
        expect(current.lastError, 'ERR_$i');
        harness.clock.advance(const Duration(minutes: 1));
      }
    });

    test('空集合不产生任何更新', () async {
      final event = await enqueueInstall(installA);

      await repository.scheduleRetry(
        ids: const <int>[],
        nextRetryAt: harness.clock.now().add(const Duration(hours: 1)),
        errorCode: 'NETWORK',
      );

      final untouched = (await repository.all()).single;
      expect(untouched.localId, event.localId);
      expect(untouched.retryCount, 0);
      expect(untouched.nextRetryAt, isNull);
      expect(await repository.fetchBatch(limit: 10), hasLength(1));
    });
  });

  group('nextRetryAt', () {
    test('没有安排重试时返回 null', () async {
      await enqueueInstall(installA);
      expect(await repository.nextRetryAt(), isNull);
    });

    test('返回所有已安排重试中最早的时刻', () async {
      final first = await enqueueInstall(installA);
      final second = await enqueueActive(installA, '2026-12-09');
      final t1 = harness.clock.now().add(const Duration(minutes: 10));
      final t2 = harness.clock.now().add(const Duration(minutes: 1));

      await repository.scheduleRetry(
        ids: [first.localId],
        nextRetryAt: t1,
        errorCode: 'NETWORK',
      );
      await repository.scheduleRetry(
        ids: [second.localId],
        nextRetryAt: t2,
        errorCode: 'TIMEOUT',
      );

      expect(await repository.nextRetryAt(), t2);
    });

    test('删除唯一被推迟的事件后重新变为 null', () async {
      final event = await enqueueInstall(installA);
      await repository.scheduleRetry(
        ids: [event.localId],
        nextRetryAt: harness.clock.now().add(const Duration(minutes: 1)),
        errorCode: 'NETWORK',
      );
      expect(await repository.nextRetryAt(), isNotNull);

      await repository.deleteByIds([event.localId]);
      expect(await repository.nextRetryAt(), isNull);
    });
  });

  group('purgeExpired', () {
    test('删除超过 maxEventAge(30 天) 的事件，保留较新的', () async {
      expect(AnalyticsConfig.maxEventAge, const Duration(days: 30));
      final now = harness.clock.now();

      // 31 天前：过期。
      await enqueueActive(
        installA,
        '2026-11-08',
        occurredAt: now.subtract(const Duration(days: 31)),
      );
      // 29 天前：保留。
      await enqueueActive(
        installA,
        '2026-11-10',
        occurredAt: now.subtract(const Duration(days: 29)),
      );
      // 刚刚：保留。
      await enqueueInstall(installA, occurredAt: now);
      expect(await repository.count(), 3);

      final purged = await repository.purgeExpired();

      expect(purged, 1);
      expect(await repository.count(), 2);
      final remaining = await repository.all();
      expect(remaining.map((e) => e.statDate), [null, '2026-11-10']);
      expect(await repository.hasInstallEvent(installA), isTrue);
    });

    test('没有过期事件时返回 0', () async {
      await enqueueInstall(installA);
      expect(await repository.purgeExpired(), 0);
      expect(await repository.count(), 1);
    });
  });

  group('trimToLimit', () {
    test('裁到 maxQueueSize，优先丢最旧的 active，install 存活', () async {
      final limited = await newRepositoryOverSameDatabase(maxQueueSize: 5);
      // 1 条 install + 6 条 active = 7 条，超出 2 条。
      await enqueueInstall(
        installA,
        occurredAt: harness.clock.now(),
        on: limited,
      );
      for (var day = 1; day <= 6; day++) {
        await enqueueActive(
          installA,
          '2026-12-0$day',
          occurredAt: DateTime.utc(2026, 12, day, 2),
          on: limited,
        );
      }
      expect(await limited.count(), 7);

      final dropped = await limited.trimToLimit();

      expect(dropped, 2);
      expect(await limited.count(), limited.maxQueueSize);
      expect(
        await limited.hasInstallEvent(installA),
        isTrue,
        reason: 'install 丢了就再也补不回来，裁剪必须保留它',
      );
      final activeDates = (await limited.all())
          .where((e) => e.type == AnalyticsEventType.active)
          .map((e) => e.statDate);
      expect(
        activeDates,
        ['2026-12-03', '2026-12-04', '2026-12-05', '2026-12-06'],
        reason: '丢的必须是最旧的两条 active',
      );
    });

    test('未超上限时不做任何事', () async {
      final limited = await newRepositoryOverSameDatabase(maxQueueSize: 5);
      await enqueueInstall(installA, on: limited);
      await enqueueActive(installA, '2026-12-09', on: limited);

      expect(await limited.trimToLimit(), 0);
      expect(await limited.count(), 2);
    });
  });

  group('reportedActiveDates / markActiveReported', () {
    test('标记后即使 active 行被删除，hasActiveForDate 仍为 true', () async {
      const statDate = '2026-12-09';
      expect(repository.reportedActiveDates, isEmpty);

      expect(await repository.markActiveReported(statDate), isTrue);
      expect(repository.reportedActiveDates, {statDate});
      expect(
        await repository.markActiveReported(statDate),
        isFalse,
        reason: '重复标记返回 false',
      );
      expect(repository.reportedActiveDates, {statDate});

      // 模拟「上传成功后行被删除」。
      final event = await enqueueActive(installA, statDate);
      expect(await repository.deleteByIds([event.localId]), 1);
      expect(await repository.count(), 0);

      expect(
        await repository.hasActiveForDate(installA, statDate),
        isTrue,
        reason: '队列里没有行时，已上报记录必须兜住',
      );
    });

    test('已上报日期写进 meta 表，loadReportedDates 后新实例仍能看到', () async {
      const statDate = '2026-12-09';
      final writer = await newRepositoryOverSameDatabase();
      expect(await writer.markActiveReported(statDate), isTrue);
      expect(await writer.markActiveReported('2026-12-08'), isTrue);

      // 第一个实例的进程内状态是权威来源；新实例里它是空的，只能靠 meta 表。
      expect(writer.reportedActiveDates, {'2026-12-08', '2026-12-09'});
      final fresh = await newRepositoryOverSameDatabase();
      expect(fresh.reportedActiveDates, isEmpty);
      expect(
        await fresh.hasActiveForDate(installA, statDate),
        isFalse,
        reason: '还没加载已上报日期、队列里也没有行时，不能凭空为 true',
      );

      await fresh.loadReportedDates();

      expect(
        fresh.reportedActiveDates,
        {'2026-12-08', '2026-12-09'},
        reason: '已上报日期必须持久化在 meta 表里，重启后能读回来',
      );
      expect(await fresh.hasActiveForDate(installA, statDate), isTrue);
    });

    test('reportedActiveDates 是只读快照', () async {
      await repository.markActiveReported('2026-12-09');
      expect(
        () => repository.reportedActiveDates.add('2026-12-10'),
        throwsUnsupportedError,
      );
    });
  });

  group('hasActiveForDate', () {
    test('队列中仍有该日 active 时为 true，未记录过的日期为 false', () async {
      await enqueueActive(installA, '2026-12-09');

      expect(await repository.hasActiveForDate(installA, '2026-12-09'), isTrue);
      expect(
        await repository.hasActiveForDate(installA, '2026-12-10'),
        isFalse,
      );
      expect(
        await repository.hasActiveForDate(installB, '2026-12-09'),
        isFalse,
      );
    });

    test('没有 active 时为 false', () async {
      await enqueueInstall(installA);
      expect(
        await repository.hasActiveForDate(installA, '2026-12-09'),
        isFalse,
      );
    });
  });

  group('all', () {
    test('返回完整快照，install 在前、其余按 occurred_at 升序', () async {
      await enqueueActive(
        installA,
        '2026-12-07',
        occurredAt: DateTime.utc(2026, 12, 7, 2),
      );
      await enqueueActive(
        installA,
        '2026-12-08',
        occurredAt: DateTime.utc(2026, 12, 8, 2),
      );
      await enqueueInstall(installA, occurredAt: DateTime.utc(2026, 12, 9, 2));
      await enqueueInstall(installB, occurredAt: DateTime.utc(2026, 12, 9, 3));

      final snapshot = await repository.all();

      expect(snapshot, hasLength(4));
      expect(
        snapshot.map((e) => e.type),
        [
          AnalyticsEventType.install,
          AnalyticsEventType.install,
          AnalyticsEventType.active,
          AnalyticsEventType.active,
        ],
      );
      expect(snapshot[0].installId, installA);
      expect(snapshot[1].installId, installB);
      expect(snapshot[2].statDate, '2026-12-07');
      expect(snapshot[3].statDate, '2026-12-08');
    });

    test('空队列返回空列表', () async {
      expect(await repository.all(), isEmpty);
      expect(await repository.count(), 0);
    });
  });

  group('辅助行为', () {
    test('statDate 与 occurred_at 按 UTC 毫秒往返一致', () async {
      final occurredAt = DateTime.utc(2026, 12, 9, 2, 0, 0, 123);
      await enqueueActive(
        installA,
        AnalyticsClock.statDateOf(occurredAt),
        occurredAt: occurredAt,
      );

      final stored = (await repository.all()).single;
      expect(stored.occurredAt.isUtc, isTrue);
      expect(stored.occurredAt, occurredAt);
      expect(
        stored.occurredAt.millisecondsSinceEpoch,
        occurredAt.millisecondsSinceEpoch,
      );
      expect(stored.statDate, '2026-12-09');
    });

    test('clear 清空队列但不影响已上报日期', () async {
      await enqueueInstall(installA);
      await repository.markActiveReported('2026-12-09');

      expect(await repository.clear(), 1);
      expect(await repository.count(), 0);
      expect(repository.reportedActiveDates, {'2026-12-09'});
    });
  });
}
