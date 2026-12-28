import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/services/analytics/analytics_clock.dart';
import 'package:inkpaper/services/analytics/analytics_config.dart';
import 'package:inkpaper/services/analytics/analytics_event.dart';
import 'package:inkpaper/services/analytics/analytics_lifecycle_observer.dart';

import 'analytics_test_harness.dart';

const String _installId = '11111111-1111-4111-8111-000000000001';
const String _appVersion = '1.1.156';

/// 记录计时器请求的延迟，但**不真正触发**回调。
///
/// 观察者只在 `onResumed` / `tick` 时通过 `timerFactory` 请求计时器；测试关心的是
/// 「请求的剩余时长」，以及 `dispose` / `onPaused` 之后计时器是否被取消。把回调
/// 真正挂到事件循环上（`Timer(Duration.zero, cb)`）会让回调里的 `tick()` 与测试
/// 手动调用的 `tick()` 相互叠加，破坏「不重复调度」这类断言，因此这里做成不触发、
/// 只记录的确定性计时器。
class _RecordingTimer implements Timer {
  _RecordingTimer(this.requestedDelay, this.callback);

  final Duration requestedDelay;
  final void Function() callback;

  bool _cancelled = false;
  final int _tickCounter = 0;

  @override
  int get tick => _tickCounter;

  @override
  bool get isActive => !_cancelled;

  @override
  void cancel() {
    _cancelled = true;
  }
}

/// 收集 `timerFactory` 每次调度请求的 `(延迟, 回调)`，以及创建出来的计时器。
class _TimerRecorder {
  Timer Function(Duration, void Function()) create() {
    return (delay, callback) {
      final timer = _RecordingTimer(delay, callback);
      scheduled.add((delay, callback));
      created.add(timer);
      return timer;
    };
  }

  final List<(Duration, void Function())> scheduled =
      <(Duration, void Function())>[];
  final List<_RecordingTimer> created = <_RecordingTimer>[];

  List<Duration> get requestedDelays =>
      scheduled.map((entry) => entry.$1).toList(growable: false);

  _RecordingTimer get lastCreatedTimer => created.last;
}

AnalyticsLifecycleObserver _buildObserver({
  required AnalyticsTestHarness harness,
  required _TimerRecorder recorder,
  Future<String?> Function()? installIdResolver,
  Future<void> Function()? onActiveRecorded,
}) {
  return AnalyticsLifecycleObserver(
    repository: harness.repository,
    installIdResolver: installIdResolver ?? () async => _installId,
    appVersionResolver: () => _appVersion,
    clock: harness.clock,
    onActiveRecorded: onActiveRecorded,
    timerFactory: recorder.create(),
  );
}

/// `AnalyticsLifecycleObserver`：前台连续停留满 10 秒才记一次当日活跃。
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

  group('前台不足 10 秒', () {
    test('前台停留 5 秒不入队，且计时器按剩余 5 秒重新调度', () async {
      final observer = _buildObserver(harness: harness, recorder: recorder);

      observer.onResumed();
      expect(
        recorder.requestedDelays,
        [AnalyticsConfig.activeThreshold],
        reason: 'onResumed 应按完整阈值 10 秒挂计时器',
      );

      harness.clock.advance(const Duration(seconds: 5));
      await observer.tick();

      expect(await harness.repository.count(), 0, reason: '不足 10 秒不产生 active');
      expect(
        recorder.requestedDelays,
        [
          AnalyticsConfig.activeThreshold,
          const Duration(seconds: 5),
        ],
        reason: '剩余时长为阈值减已停留时长，应请求 5 秒',
      );
    });
  });

  group('前台超过 10 秒', () {
    test('前台停留满 10 秒入队一条 active，日期与时刻取自时钟', () async {
      final observer = _buildObserver(harness: harness, recorder: recorder);

      observer.onResumed();
      harness.clock.advance(const Duration(seconds: 10));
      await observer.tick();

      expect(await harness.repository.count(), 1);

      final events = await harness.repository.all();
      final event = events.single;
      expect(event.type, AnalyticsEventType.active);
      // 默认起始 UTC 2026-12-09 02:00:00，前进 10 秒后北京为 10:00:10，仍是 12-09。
      expect(event.statDate, '2026-12-09');
      expect(event.statDate, AnalyticsClock.statDateOf(harness.clock.now()));
      expect(event.occurredAt, harness.clock.now().toUtc());
      expect(event.installId, _installId);
      expect(event.appVersion, _appVersion);
      expect(
        recorder.requestedDelays,
        hasLength(2),
        reason: '当天结算后应保留下一北京午夜的计时器',
      );
      expect(
        recorder.lastCreatedTimer.isActive,
        isTrue,
        reason: '下一午夜计时器应处于活动状态',
      );
    });
  });

  group('多次 resumed 不重置计时', () {
    test('连续两次 onResumed 只调度一次，且不重新从 10 秒开始', () async {
      final observer = _buildObserver(harness: harness, recorder: recorder);

      observer.onResumed();
      observer.onResumed();

      expect(
        recorder.requestedDelays,
        [AnalyticsConfig.activeThreshold],
        reason: '已在前台时第二次 resumed 不应重置、也不应重新调度',
      );

      harness.clock.advance(const Duration(seconds: 10));
      await observer.tick();

      expect(await harness.repository.count(), 1);
      expect(recorder.requestedDelays, hasLength(2));
      expect(
        recorder.lastCreatedTimer.isActive,
        isTrue,
        reason: '满足条件后把当前日计时换成下一午夜计时',
      );
    });
  });

  group('中途退到后台要重新计时', () {
    test('退后台清空累计，重新进入前台后需重新满 10 秒', () async {
      final observer = _buildObserver(harness: harness, recorder: recorder);

      observer.onResumed();
      harness.clock.advance(const Duration(seconds: 8));
      observer.onPaused();
      harness.clock.advance(const Duration(seconds: 5));
      observer.onResumed();
      harness.clock.advance(const Duration(seconds: 3));
      await observer.tick();

      expect(
        await harness.repository.count(),
        0,
        reason: '第二次前台只累计了 3 秒，不足阈值',
      );
      expect(
        recorder.requestedDelays.last,
        const Duration(seconds: 7),
        reason: '剩余时长应为 10 - 3 = 7 秒',
      );

      harness.clock.advance(const Duration(seconds: 7));
      await observer.tick();

      expect(await harness.repository.count(), 1);
    });
  });

  group('同一天重复打开只产生一条', () {
    test('当天已记录 active 后，新实例再次满足条件也不重复入队', () async {
      final first = _buildObserver(harness: harness, recorder: recorder);
      first.onResumed();
      harness.clock.advance(const Duration(seconds: 10));
      await first.tick();
      expect(await harness.repository.count(), 1);
      first.dispose();

      // 模拟同一天再次打开 App：新观察者、新计时器记录器。
      final secondRecorder = _TimerRecorder();
      final second = _buildObserver(
        harness: harness,
        recorder: secondRecorder,
      );
      second.onResumed();
      harness.clock.advance(const Duration(seconds: 10));
      await second.tick();

      expect(
        await harness.repository.count(),
        1,
        reason: '同一北京自然日只允许一条 active',
      );
    });
  });

  group('跨天活跃', () {
    test('跨过北京零点后按新一天记录，同一天不重复', () async {
      harness.clock.set(DateTime.utc(2026, 12, 9, 15, 59, 50));
      final observer = _buildObserver(harness: harness, recorder: recorder);

      observer.onResumed();
      // 前进 15 秒：北京 2026-12-10 00:00:05，跨过零点后只经过 5 秒。
      harness.clock.advance(const Duration(seconds: 15));
      await observer.tick();

      expect(
        await harness.repository.count(),
        0,
        reason: '新一天必须从零点重新连续满足 10 秒',
      );
      expect(recorder.requestedDelays.last, const Duration(seconds: 5));

      harness.clock.advance(const Duration(seconds: 5));
      await observer.tick();

      expect(await harness.repository.count(), 1);
      final events = await harness.repository.all();
      expect(events.single.statDate, '2026-12-10');

      // 同一新自然日再次结算，不应追加第二条。
      await observer.tick();
      expect(await harness.repository.count(), 1);
    });
  });

  group('跨零点后新日期要重新满足条件', () {
    test('零点前未满足，跨零点后必须重新满 10 秒才记录新一天', () async {
      harness.clock.set(DateTime.utc(2026, 12, 9, 15, 59, 50));
      final observer = _buildObserver(harness: harness, recorder: recorder);

      observer.onResumed();
      harness.clock.advance(const Duration(seconds: 5));
      await observer.tick();

      expect(await harness.repository.count(), 0, reason: '零点前不足 10 秒');
      expect(
        recorder.requestedDelays.last,
        const Duration(seconds: 5),
        reason: '零点前剩余时长为 5 秒',
      );

      // 先到零点。新一天从 00:00 重新计时。
      harness.clock.advance(const Duration(seconds: 5));
      await observer.tick();
      expect(await harness.repository.count(), 0);
      expect(
        recorder.requestedDelays.last,
        AnalyticsConfig.activeThreshold,
        reason: '零点后应重新请求完整 10 秒',
      );

      harness.clock.advance(const Duration(seconds: 10));
      await observer.tick();

      expect(await harness.repository.count(), 1);
      final events = await harness.repository.all();
      expect(
        events.single.statDate,
        '2026-12-10',
        reason: 'active 应归属跨零点后的新日期',
      );
    });
  });

  group('进程被杀不补事件', () {
    test('阈值未到就 dispose，重启后不会凭空补出当天 active', () async {
      final observer = _buildObserver(harness: harness, recorder: recorder);

      observer.onResumed();
      harness.clock.advance(const Duration(seconds: 5));
      observer.dispose();

      expect(
        recorder.lastCreatedTimer.isActive,
        isFalse,
        reason: 'dispose 必须取消已挂的计时器',
      );

      // 模拟进程被杀后的重启：新的观察者、同一个仓库与时钟。
      final restarted = _buildObserver(harness: harness, recorder: recorder);
      restarted.onResumed();
      await restarted.tick();

      final statDate = AnalyticsClock.statDateOf(harness.clock.now());
      expect(await harness.repository.count(), 0);
      expect(
        await harness.repository.hasActiveForDate(_installId, statDate),
        isFalse,
        reason: '原前台时段不得补出 active',
      );
    });
  });

  group('installId 尚未就绪', () {
    test('installIdResolver 返回 null 时不入队、也不抛异常', () async {
      final observer = _buildObserver(
        harness: harness,
        recorder: recorder,
        installIdResolver: () async => null,
      );

      observer.onResumed();
      harness.clock.advance(const Duration(seconds: 10));
      await observer.tick();

      expect(await harness.repository.count(), 0);
    });
  });

  group('tick 在后台不做事', () {
    test('已进入后台时 tick 不产生任何事件', () async {
      final observer = _buildObserver(harness: harness, recorder: recorder);

      observer.onPaused();
      await observer.tick();

      expect(await harness.repository.count(), 0);
      expect(recorder.scheduled, isEmpty, reason: '后台结算不应重新挂计时器');
    });

    test('从未进入前台时 tick 同样什么都不做', () async {
      final observer = _buildObserver(harness: harness, recorder: recorder);

      await observer.tick();

      expect(await harness.repository.count(), 0);
      expect(recorder.scheduled, isEmpty);
    });
  });

  group('onActiveRecorded 回调', () {
    test('记录 active 时回调恰好触发一次', () async {
      var calls = 0;
      final observer = _buildObserver(
        harness: harness,
        recorder: recorder,
        onActiveRecorded: () async {
          calls++;
        },
      );

      observer.onResumed();
      harness.clock.advance(const Duration(seconds: 10));
      await observer.tick();

      expect(calls, 1);

      // 同一天再次结算：当天已有 active，不应再回调。
      await observer.tick();
      expect(calls, 1);
    });
  });

  group('foregroundSince / isInForeground 状态', () {
    test('初始、前台、后台的状态与计时起点符合预期', () {
      final observer = _buildObserver(harness: harness, recorder: recorder);

      expect(observer.isInForeground, isFalse);
      expect(observer.foregroundSince, isNull);

      observer.onResumed();
      expect(observer.isInForeground, isTrue);
      expect(observer.foregroundSince, harness.clock.now());

      observer.onPaused();
      expect(observer.isInForeground, isFalse);
      expect(observer.foregroundSince, isNull);
    });

    test('dispose 后状态与计时起点被清空', () {
      final observer = _buildObserver(harness: harness, recorder: recorder);

      observer.onResumed();
      observer.dispose();

      expect(observer.isInForeground, isFalse);
      expect(observer.foregroundSince, isNull);
    });
  });
}
