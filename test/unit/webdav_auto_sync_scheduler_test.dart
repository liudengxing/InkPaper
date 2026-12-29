// ============================================================================
// WP-11 · WebDavAutoSyncScheduler 单测
// 用 fake clock / fake timer 覆盖：
// - 防抖：多次 markLocalChange 只触发一次；防抖时长夹取到 5–10s；
// - 前台回归：距上次同步 >2 分钟触发，不足不触发，从未同步触发；
// - 防重入：同步中再次触发只排队，结束后补跑一次，全程不并发；
// - 手动触发立即执行；stop 后不再触发；dispose 后不触发；
// - 失败进入 error 状态、指数退避重排，重试成功后归零；异常不外抛。
// ============================================================================

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/services/webdav_auto_sync_scheduler.dart';

class _FakeTimer implements SchedulerTimerHandle {
  _FakeTimer(this.delay, this.onTick);

  final Duration delay;
  void Function()? onTick;
  bool _cancelled = false;

  void fire() {
    final callback = onTick;
    onTick = null;
    if (!_cancelled) {
      callback?.call();
    }
  }

  @override
  void cancel() {
    _cancelled = true;
    onTick = null;
  }

  @override
  bool get isActive => !_cancelled && onTick != null;
}

class _Recorder {
  final List<SyncTrigger> calls = <SyncTrigger>[];
  final List<Completer<void>> completers = <Completer<void>>[];
  int concurrent = 0;
  int maxConcurrent = 0;
  int failCount = 0;
  int failUntil = 0;

  Future<void> action(SyncTrigger trigger) async {
    failCount += 1;
    if (failCount <= failUntil) {
      throw StateError('sync failed $failCount');
    }
    calls.add(trigger);
    concurrent += 1;
    if (concurrent > maxConcurrent) {
      maxConcurrent = concurrent;
    }
    final completer = Completer<void>();
    completers.add(completer);
    await completer.future;
    concurrent -= 1;
  }
}

class _Harness {
  _Harness({
    Duration? debounceDelay,
    Duration? foregroundGrace,
    int failUntil = 0,
  }) {
    clock = DateTime(2026, 1, 1, 9);
    recorder = _Recorder()..failUntil = failUntil;
    scheduler = WebDavAutoSyncScheduler(
      onSync: recorder.action,
      clock: () => clock,
      timerFactory: (delay, onTick) {
        final timer = _FakeTimer(delay, onTick);
        timers.add(timer);
        return timer;
      },
      debounceDelay: debounceDelay,
      foregroundGrace: foregroundGrace,
    );
  }

  late DateTime clock;
  late _Recorder recorder;
  late WebDavAutoSyncScheduler scheduler;
  final List<_FakeTimer> timers = <_FakeTimer>[];

  _FakeTimer get latestTimer => timers.last;

  Future<void> pump([int times = 4]) async {
    for (var i = 0; i < times; i += 1) {
      await Future<void>.delayed(Duration.zero);
    }
  }

  void completeLatest() {
    recorder.completers.last.complete();
  }
}

void main() {
  test('防抖：连续多次 markLocalChange 只触发一次，延迟为 6s', () async {
    final h = _Harness();
    h.scheduler.start();

    h.scheduler.markLocalChange();
    h.scheduler.markLocalChange();
    h.scheduler.markLocalChange();

    expect(h.recorder.calls, isEmpty);
    expect(h.timers.where((t) => t.isActive), hasLength(1));
    expect(h.latestTimer.delay, const Duration(seconds: 6));

    h.latestTimer.fire();
    await h.pump();

    expect(h.recorder.calls, <SyncTrigger>[SyncTrigger.localChange]);
    expect(h.scheduler.status, SchedulerStatus.syncing);

    h.completeLatest();
    await h.pump();
    expect(h.scheduler.status, SchedulerStatus.idle);
  });

  test('防抖时长夹取到 5–10s：3s→5s，15s→10s', () {
    final short = _Harness(debounceDelay: const Duration(seconds: 3));
    short.scheduler.start();
    short.scheduler.markLocalChange();
    expect(short.latestTimer.delay, const Duration(seconds: 5));

    final long = _Harness(debounceDelay: const Duration(seconds: 15));
    long.scheduler.start();
    long.scheduler.markLocalChange();
    expect(long.latestTimer.delay, const Duration(seconds: 10));
  });

  test('前台回归：距上次同步 >2 分钟触发，不足宽限不触发，从未同步触发', () async {
    // 已同步过，且超过宽限。
    final h = _Harness(foregroundGrace: const Duration(minutes: 2));
    h.scheduler.start();
    h.scheduler.markSynced(h.clock);
    h.clock = h.clock.add(const Duration(minutes: 3));
    h.scheduler.onAppForeground();
    await h.pump();
    expect(h.recorder.calls, <SyncTrigger>[SyncTrigger.foreground]);
    h.completeLatest();
    await h.pump();

    // 不足宽限：不再触发。
    h.clock = h.clock.add(const Duration(seconds: 30));
    h.scheduler.onAppForeground();
    await h.pump();
    expect(h.recorder.calls, hasLength(1));

    // 从未同步过：视为超过宽限，触发一次。
    final fresh = _Harness(foregroundGrace: const Duration(minutes: 2));
    fresh.scheduler.start();
    fresh.scheduler.onAppForeground();
    await fresh.pump();
    expect(fresh.recorder.calls, <SyncTrigger>[SyncTrigger.foreground]);
  });

  test('防重入：同步中再次触发只排队，结束后补跑一次，全程不并发', () async {
    final h = _Harness();
    h.scheduler.start();

    h.scheduler.markLocalChange();
    h.latestTimer.fire();
    await h.pump();
    expect(h.recorder.calls, <SyncTrigger>[SyncTrigger.localChange]);
    expect(h.scheduler.status, SchedulerStatus.syncing);

    // 同步中：本地改动 / 前台 / 手动都记入排队，只补跑一次。
    h.scheduler.markLocalChange();
    h.scheduler.onAppForeground();
    h.scheduler.manualSync();
    expect(h.scheduler.isPending, isTrue);
    expect(h.scheduler.pendingTrigger, SyncTrigger.manual);
    expect(h.scheduler.status, SchedulerStatus.pending);

    h.completeLatest();
    await h.pump();

    expect(h.recorder.calls, hasLength(2));
    expect(h.recorder.calls.last, SyncTrigger.manual);
    expect(h.recorder.maxConcurrent, 1);

    h.completeLatest();
    await h.pump();
    expect(h.recorder.concurrent, 0);
    expect(h.scheduler.status, SchedulerStatus.idle);
  });

  test('manualSync 立即触发，不走防抖定时器', () async {
    final h = _Harness();
    h.scheduler.start();

    h.scheduler.manualSync();
    await h.pump();

    expect(h.recorder.calls, <SyncTrigger>[SyncTrigger.manual]);
    expect(h.timers, isEmpty);
    h.completeLatest();
    await h.pump();
  });

  test('stop 后 markLocalChange / manualSync 都不再触发', () async {
    final h = _Harness();
    h.scheduler.start();
    h.scheduler.stop();

    h.scheduler.markLocalChange();
    h.scheduler.manualSync();
    h.scheduler.onAppForeground();
    await h.pump();

    expect(h.recorder.calls, isEmpty);
    expect(h.timers, isEmpty);
    expect(h.scheduler.status, SchedulerStatus.disabled);
  });

  test('失败进入 error 状态并按指数退避重排，重试成功后归零', () async {
    final h = _Harness(failUntil: 2);
    h.scheduler.start();

    h.scheduler.manualSync();
    await h.pump();
    expect(h.scheduler.status, SchedulerStatus.error);
    expect(h.scheduler.lastError, contains('sync failed'));
    expect(h.scheduler.failureCount, 1);
    expect(h.latestTimer.delay, const Duration(seconds: 10));

    // 退避定时器 fire → 第二次仍失败，退避翻倍到 20s。
    h.latestTimer.fire();
    await h.pump();
    expect(h.scheduler.failureCount, 2);
    expect(h.latestTimer.delay, const Duration(seconds: 20));

    // 再 fire → 动作成功，错误状态清零。
    h.latestTimer.fire();
    await h.pump();
    h.completeLatest();
    await h.pump();
    expect(h.scheduler.status, SchedulerStatus.idle);
    expect(h.scheduler.failureCount, 0);
    expect(h.scheduler.lastError, isNull);
    expect(h.scheduler.lastSyncedAt, isNotNull);
    expect(h.recorder.calls, <SyncTrigger>[SyncTrigger.retry]);
  });

  test('dispose 后未触发的定时器 fire 也不再回调', () async {
    final h = _Harness();
    h.scheduler.start();
    h.scheduler.markLocalChange();
    h.scheduler.dispose();

    h.latestTimer.fire();
    await h.pump();

    expect(h.recorder.calls, isEmpty);
    expect(h.scheduler.status, SchedulerStatus.disabled);
  });

  test('同步动作抛异常不会从调度器入口外抛', () async {
    final h = _Harness(failUntil: 99);
    h.scheduler.start();

    Object? caught;
    try {
      h.scheduler.markLocalChange();
      h.latestTimer.fire();
      await h.pump();
      h.scheduler.manualSync();
      await h.pump();
    } on Object catch (error) {
      caught = error;
    }

    expect(caught, isNull);
    expect(h.scheduler.status, SchedulerStatus.error);
  });

  test('退避延迟在 failures>=51/65 时不溢出为负数，始终夹取到 maxDelay', () async {
    final h = _Harness(failUntil: 100);
    h.scheduler.start();

    for (var i = 0; i < 65; i += 1) {
      if (i == 0) {
        h.scheduler.manualSync();
      } else {
        h.latestTimer.fire();
      }
      await h.pump();
      expect(h.scheduler.failureCount, i + 1);
      final delay = h.latestTimer.delay;
      expect(delay.isNegative, isFalse, reason: 'failure ${i + 1}');
      expect(
        delay,
        lessThanOrEqualTo(const Duration(minutes: 5)),
        reason: 'failure ${i + 1}',
      );
      if (i + 1 >= 6) {
        expect(delay, const Duration(minutes: 5), reason: 'failure ${i + 1}');
      }
    }
  });

  test('manualSync 开始执行时取消尚未触发的防抖定时器', () async {
    final h = _Harness();
    h.scheduler.start();

    h.scheduler.markLocalChange();
    final debounce = h.latestTimer;
    expect(debounce.isActive, isTrue);

    h.scheduler.manualSync();
    await h.pump();
    expect(debounce.isActive, isFalse);
    expect(h.recorder.calls, <SyncTrigger>[SyncTrigger.manual]);

    debounce.fire();
    h.completeLatest();
    await h.pump();
    expect(h.recorder.calls, <SyncTrigger>[SyncTrigger.manual]);
  });

  test('同步中 stop/dispose 后失败不会泄漏退避定时器', () async {
    final h = _Harness();
    h.scheduler.start();

    final completer = Completer<void>();
    final scheduler = WebDavAutoSyncScheduler(
      onSync: (_) => completer.future,
      clock: () => h.clock,
      timerFactory: (delay, onTick) {
        final timer = _FakeTimer(delay, onTick);
        h.timers.add(timer);
        return timer;
      },
    )..start();

    scheduler.manualSync();
    await h.pump();
    scheduler.stop();

    completer.completeError(StateError('network failure'));
    await h.pump();

    expect(h.timers.where((t) => t.isActive), isEmpty);
    expect(scheduler.status, SchedulerStatus.disabled);
  });

  test('同步中排队优先级：localChange 不会降级已排队的 manual 触发', () async {
    final h = _Harness();
    h.scheduler.start();

    h.scheduler.manualSync();
    await h.pump();
    expect(h.scheduler.status, SchedulerStatus.syncing);

    h.scheduler.manualSync();
    h.scheduler.markLocalChange();
    expect(h.scheduler.pendingTrigger, SyncTrigger.manual);

    h.completeLatest();
    await h.pump();
    expect(h.recorder.calls, <SyncTrigger>[
      SyncTrigger.manual,
      SyncTrigger.manual,
    ]);
    h.completeLatest();
    await h.pump();
  });

  test('pauseUntil 冷却期内抑制自动触发，手动同步仍可立即执行并解除冷却', () async {
    final h = _Harness();
    h.scheduler.start();

    h.scheduler.pauseUntil(h.clock.add(const Duration(minutes: 25)));
    expect(h.scheduler.isPaused, isTrue);

    h.scheduler.markLocalChange();
    h.scheduler.onAppForeground();
    await h.pump();
    expect(h.timers.where((t) => t.isActive), isEmpty);
    expect(h.recorder.calls, isEmpty);

    // 冷却期过后再改本地，恢复防抖调度。
    h.clock = h.clock.add(const Duration(minutes: 26));
    expect(h.scheduler.isPaused, isFalse);
    h.scheduler.markLocalChange();
    expect(h.timers.where((t) => t.isActive), hasLength(1));

    // 重新暂停后手动同步立即打破冷却。
    h.scheduler.pauseUntil(h.clock.add(const Duration(minutes: 25)));
    h.scheduler.manualSync();
    await h.pump();
    expect(h.scheduler.isPaused, isFalse);
    expect(h.recorder.calls, <SyncTrigger>[SyncTrigger.manual]);
    h.completeLatest();
    await h.pump();
  });

  test('永久性错误或超出 maxBackoffRetries 后停止继续排退避重试', () async {
    final clock = DateTime(2026, 1, 1, 9);
    final timers = <_FakeTimer>[];
    final permanentScheduler = WebDavAutoSyncScheduler(
      onSync: (_) async => throw StateError('permanent auth error'),
      clock: () => clock,
      timerFactory: (delay, onTick) {
        final t = _FakeTimer(delay, onTick);
        timers.add(t);
        return t;
      },
      isPermanentError: (_) => true,
    )..start();

    permanentScheduler.manualSync();
    await Future<void>.delayed(Duration.zero);
    expect(permanentScheduler.status, SchedulerStatus.error);
    expect(timers, isEmpty);

    final cappedTimers = <_FakeTimer>[];
    final cappedScheduler = WebDavAutoSyncScheduler(
      onSync: (_) async => throw StateError('transient'),
      clock: () => clock,
      timerFactory: (delay, onTick) {
        final t = _FakeTimer(delay, onTick);
        cappedTimers.add(t);
        return t;
      },
      maxBackoffRetries: 2,
    )..start();

    cappedScheduler.manualSync();
    await Future<void>.delayed(Duration.zero);
    expect(cappedTimers, hasLength(1));

    cappedTimers.last.fire();
    await Future<void>.delayed(Duration.zero);
    expect(cappedTimers, hasLength(2));

    cappedTimers.last.fire();
    await Future<void>.delayed(Duration.zero);
    // 第 3 次失败超出 maxBackoffRetries=2，不再排新定时器。
    expect(cappedTimers, hasLength(2));
    expect(cappedScheduler.failureCount, 3);
  });
}
