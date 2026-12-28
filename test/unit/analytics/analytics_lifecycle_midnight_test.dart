import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/services/analytics/analytics_config.dart';
import 'package:inkpaper/services/analytics/analytics_event.dart';
import 'package:inkpaper/services/analytics/analytics_event_repository.dart';
import 'package:inkpaper/services/analytics/analytics_lifecycle_observer.dart';

import 'analytics_test_harness.dart';

const String _installId = '11111111-1111-4111-8111-000000000001';
const String _appVersion = '1.1.156';

class _ManualTimer implements Timer {
  _ManualTimer(this.requestedDelay, this.callback);

  final Duration requestedDelay;
  final void Function() callback;

  bool _cancelled = false;
  bool _fired = false;

  @override
  int get tick => 0;

  @override
  bool get isActive => !_cancelled && !_fired;

  @override
  void cancel() {
    _cancelled = true;
  }

  void fire() {
    if (!isActive) {
      return;
    }
    _fired = true;
    callback();
  }
}

class _TimerRecorder {
  final List<_ManualTimer> created = <_ManualTimer>[];

  Timer Function(Duration, void Function()) create() {
    return (delay, callback) {
      final timer = _ManualTimer(delay, callback);
      created.add(timer);
      return timer;
    };
  }

  List<Duration> get requestedDelays =>
      created.map((timer) => timer.requestedDelay).toList(growable: false);

  _ManualTimer get lastCreatedTimer => created.last;
}

class _ControlledRepository implements AnalyticsEventRepository {
  bool hasActiveResult = false;
  int lookupFailuresRemaining = 0;
  Completer<bool>? lookupGate;
  final Completer<void> lookupStarted = Completer<void>();
  final Set<String> enqueuedStatDates = <String>{};

  int lookupCalls = 0;
  int enqueueCalls = 0;

  @override
  Future<bool> hasActiveForDate(String installId, String statDate) {
    lookupCalls++;
    if (!lookupStarted.isCompleted) {
      lookupStarted.complete();
    }
    if (lookupFailuresRemaining > 0) {
      lookupFailuresRemaining--;
      throw StateError('temporary lookup failure');
    }
    final gate = lookupGate;
    if (gate != null) {
      return gate.future;
    }
    return Future<bool>.value(
      hasActiveResult || enqueuedStatDates.contains(statDate),
    );
  }

  @override
  Future<AnalyticsEvent?> enqueueActive({
    required String installId,
    required String appVersion,
    required DateTime occurredAt,
    required String statDate,
  }) async {
    enqueueCalls++;
    enqueuedStatDates.add(statDate);
    return AnalyticsEvent(
      localId: enqueueCalls,
      type: AnalyticsEventType.active,
      installId: installId,
      appVersion: appVersion,
      occurredAt: occurredAt.toUtc(),
      createdAt: occurredAt.toUtc(),
      statDate: statDate,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName} not used');
}

AnalyticsLifecycleObserver _buildObserver({
  required AnalyticsTestHarness harness,
  required _TimerRecorder recorder,
  AnalyticsEventRepository? repository,
  Future<String?> Function()? installIdResolver,
  bool Function()? isAllowed,
}) {
  return AnalyticsLifecycleObserver(
    repository: repository ?? harness.repository,
    installIdResolver: installIdResolver ?? () async => _installId,
    appVersionResolver: () => _appVersion,
    clock: harness.clock,
    timerFactory: recorder.create(),
    isAllowed: isAllowed,
  );
}

/// 异步链路只让出零时长事件循环，不依赖真实计时等待。
Future<void> _flushAsyncWork() async {
  for (var index = 0; index < 5; index++) {
    await Future<void>.delayed(Duration.zero);
  }
}

void main() {
  late AnalyticsTestHarness harness;
  late _TimerRecorder recorder;

  setUp(() async {
    harness = AnalyticsTestHarness();
    await harness.setUp();
    recorder = _TimerRecorder();
  });

  tearDown(() async {
    await harness.tearDown();
  });

  test('零点前已达标后，持续前台在下一午夜从零重新计时并记录新一天', () async {
    harness.clock.set(DateTime.utc(2026, 12, 9, 15, 59, 40));
    final observer = _buildObserver(harness: harness, recorder: recorder);

    observer.onResumed();
    harness.clock.advance(const Duration(seconds: 10));
    await observer.tick();

    expect(await harness.repository.count(), 1);
    expect((await harness.repository.all()).single.statDate, '2026-12-09');
    expect(
      recorder.requestedDelays,
      hasLength(2),
      reason: '当天达标后必须额外安排下一午夜，不能取消全部计时',
    );
    expect(
      recorder.requestedDelays.last,
      const Duration(seconds: 10),
      reason: '当天达标后只应等待下一北京午夜',
    );
    expect(recorder.lastCreatedTimer.isActive, isTrue);

    harness.clock.advance(const Duration(seconds: 10));
    recorder.lastCreatedTimer.fire();

    expect(await harness.repository.count(), 1, reason: '午夜刚到不足 10 秒');
    expect(
      recorder.requestedDelays.last,
      AnalyticsConfig.activeThreshold,
      reason: '午夜后应改用完整 10 秒计时',
    );

    harness.clock.advance(const Duration(seconds: 10));
    await observer.tick();

    expect(await harness.repository.count(), 2);
    final events = await harness.repository.all();
    expect(events.last.statDate, '2026-12-10');
    expect(events.last.occurredAt, DateTime.utc(2026, 12, 9, 16, 0, 10));
  });

  test('零点前不足 10 秒跨日后，新一天必须重新满足完整阈值', () async {
    harness.clock.set(DateTime.utc(2026, 12, 9, 15, 59, 50));
    final observer = _buildObserver(harness: harness, recorder: recorder);

    observer.onResumed();
    harness.clock.advance(const Duration(seconds: 5));
    await observer.tick();

    expect(await harness.repository.count(), 0);
    expect(recorder.requestedDelays.last, const Duration(seconds: 5));

    harness.clock.advance(const Duration(seconds: 5));
    await observer.tick();

    expect(
      await harness.repository.count(),
      0,
      reason: '跨日前的 5 秒不得计入新一天',
    );
    expect(
      recorder.requestedDelays.last,
      AnalyticsConfig.activeThreshold,
      reason: '午夜后应重新请求完整 10 秒',
    );

    harness.clock.advance(const Duration(seconds: 10));
    await observer.tick();

    expect(await harness.repository.count(), 1);
    expect((await harness.repository.all()).single.statDate, '2026-12-10');
  });

  test('下一午夜前进入后台会取消计时，跨日后恢复前台重新凑满 10 秒', () async {
    harness.clock.set(DateTime.utc(2026, 12, 9, 15, 59, 40));
    final observer = _buildObserver(harness: harness, recorder: recorder);

    observer.onResumed();
    harness.clock.advance(const Duration(seconds: 10));
    await observer.tick();
    expect(await harness.repository.count(), 1);

    harness.clock.advance(const Duration(seconds: 5));
    observer.onPaused();
    expect(recorder.lastCreatedTimer.isActive, isFalse);

    harness.clock.advance(const Duration(seconds: 20));
    expect(await harness.repository.count(), 1, reason: '后台期间不得记录新活跃');

    observer.onResumed();
    expect(
      recorder.requestedDelays.last,
      AnalyticsConfig.activeThreshold,
      reason: '跨日后恢复前台应从恢复时刻重新请求 10 秒',
    );

    harness.clock.advance(const Duration(seconds: 9));
    await observer.tick();
    expect(await harness.repository.count(), 1);

    harness.clock.advance(const Duration(seconds: 1));
    await observer.tick();
    expect(await harness.repository.count(), 2);
    expect((await harness.repository.all()).last.statDate, '2026-12-10');
  });

  test('身份解析迟到且期间经历后台和重复前台时，不按新会话入队', () async {
    final repository = _ControlledRepository();
    final installId = Completer<String?>();
    final observer = _buildObserver(
      harness: harness,
      recorder: recorder,
      repository: repository,
      installIdResolver: () => installId.future,
    );

    observer.onResumed();
    harness.clock.advance(const Duration(seconds: 10));
    recorder.lastCreatedTimer.fire();

    observer.onPaused();
    harness.clock.advance(const Duration(seconds: 3));
    observer.onResumed();

    expect(
      recorder.requestedDelays.last,
      AnalyticsConfig.activeThreshold,
      reason: '恢复前台必须重新开始完整 10 秒',
    );

    installId.complete(_installId);
    await _flushAsyncWork();

    expect(repository.lookupCalls, 0);
    expect(repository.enqueueCalls, 0);
    expect(
      recorder.lastCreatedTimer.isActive,
      isTrue,
      reason: '旧异步回调不得取消新会话的计时器',
    );
  });

  test('当日查库结果迟到且期间已恢复前台时，不迟到入队或取消新计时', () async {
    final repository = _ControlledRepository()..lookupGate = Completer<bool>();
    final observer = _buildObserver(
      harness: harness,
      recorder: recorder,
      repository: repository,
    );

    observer.onResumed();
    harness.clock.advance(const Duration(seconds: 10));
    recorder.lastCreatedTimer.fire();
    await repository.lookupStarted.future;

    observer.onPaused();
    harness.clock.advance(const Duration(seconds: 4));
    observer.onResumed();
    repository.lookupGate!.complete(false);
    await _flushAsyncWork();

    expect(repository.lookupCalls, 1);
    expect(repository.enqueueCalls, 0);
    expect(recorder.lastCreatedTimer.isActive, isTrue);
  });

  test('已上报日期只查库一次，当天反复 tick 不产生 10 秒轮询', () async {
    final repository = _ControlledRepository()..hasActiveResult = true;
    final observer = _buildObserver(
      harness: harness,
      recorder: recorder,
      repository: repository,
    );

    observer.onResumed();
    harness.clock.advance(const Duration(seconds: 10));
    await observer.tick();

    expect(repository.lookupCalls, 1);
    expect(repository.enqueueCalls, 0);
    expect(recorder.lastCreatedTimer.isActive, isTrue);

    await observer.tick();
    await observer.tick();

    expect(repository.lookupCalls, 1, reason: '当天结算后不得重复查库');
    expect(repository.enqueueCalls, 0);
  });

  test('身份首次未就绪时本会话不轮询，pause/resume 后当天重新满 10 秒成功', () async {
    harness.clock.set(DateTime.utc(2026, 12, 9, 2));
    var resolverCalls = 0;
    final observer = _buildObserver(
      harness: harness,
      recorder: recorder,
      installIdResolver: () async {
        resolverCalls++;
        return resolverCalls == 1 ? null : _installId;
      },
    );

    observer.onResumed();
    harness.clock.advance(const Duration(seconds: 10));
    await observer.tick();

    expect(await harness.repository.count(), 0);
    expect(resolverCalls, 1);
    expect(
      recorder.lastCreatedTimer.requestedDelay,
      const Duration(hours: 13, minutes: 59, seconds: 50),
      reason: '身份失败后本会话只挂下一午夜',
    );

    await observer.tick();
    expect(
      resolverCalls,
      1,
      reason: '同一前台会话失败后不得每 10 秒重试身份',
    );

    observer.onPaused();
    harness.clock.advance(const Duration(seconds: 2));
    observer.onResumed();

    expect(
      recorder.lastCreatedTimer.requestedDelay,
      AnalyticsConfig.activeThreshold,
      reason: '新前台会话应重新凑 10 秒尝试当天活跃',
    );

    harness.clock.advance(const Duration(seconds: 10));
    await observer.tick();

    expect(await harness.repository.count(), 1);
    expect((await harness.repository.all()).single.statDate, '2026-12-09');
    expect(recorder.lastCreatedTimer.isActive, isTrue);
  });

  test('首次查库异常时本会话不轮询，新前台会话成功且下一日继续尝试', () async {
    harness.clock.set(DateTime.utc(2026, 12, 9, 2));
    final repository = _ControlledRepository()..lookupFailuresRemaining = 1;
    final observer = _buildObserver(
      harness: harness,
      recorder: recorder,
      repository: repository,
    );

    observer.onResumed();
    harness.clock.advance(const Duration(seconds: 10));
    await observer.tick();

    expect(repository.lookupCalls, 1);
    expect(repository.enqueueCalls, 0);
    expect(
      recorder.lastCreatedTimer.requestedDelay,
      const Duration(hours: 13, minutes: 59, seconds: 50),
      reason: '查库异常后本会话只挂下一午夜',
    );

    await observer.tick();
    expect(
      repository.lookupCalls,
      1,
      reason: '同一前台会话失败后不得每 10 秒查库',
    );

    observer.onPaused();
    harness.clock.advance(const Duration(seconds: 2));
    observer.onResumed();
    expect(
      recorder.lastCreatedTimer.requestedDelay,
      AnalyticsConfig.activeThreshold,
      reason: '新前台会话应重新凑 10 秒尝试当天活跃',
    );

    harness.clock.advance(const Duration(seconds: 10));
    await observer.tick();

    expect(repository.lookupCalls, 2);
    expect(repository.enqueueCalls, 1);
    expect(recorder.lastCreatedTimer.isActive, isTrue);

    harness.clock.set(DateTime.utc(2026, 12, 9, 16));
    recorder.lastCreatedTimer.fire();
    expect(
      recorder.lastCreatedTimer.requestedDelay,
      AnalyticsConfig.activeThreshold,
    );

    harness.clock.advance(const Duration(seconds: 10));
    await observer.tick();

    expect(repository.lookupCalls, 3);
    expect(repository.enqueueCalls, 2, reason: '下一日应重新开始 10 秒并尝试记录');
  });
  test('授权关闭后不重新挂午夜计时器', () async {
    var allowed = true;
    final observer = _buildObserver(
      harness: harness,
      recorder: recorder,
      isAllowed: () => allowed,
    );
    observer.onResumed();
    harness.clock.advance(const Duration(seconds: 10));
    await observer.tick();
    expect(recorder.lastCreatedTimer.isActive, isTrue);
    allowed = false;
    await observer.tick();
    expect(recorder.created.any((timer) => timer.isActive), isFalse);
    observer.onPaused();
    observer.onResumed();
    expect(recorder.created.any((timer) => timer.isActive), isFalse);
    observer.dispose();
  });
}
