import 'dart:async';

import 'package:inkpaper/services/analytics/analytics_clock.dart';
import 'package:inkpaper/services/analytics/analytics_config.dart';
import 'package:inkpaper/services/analytics/analytics_event.dart';
import 'package:inkpaper/services/analytics/analytics_event_repository.dart';
import 'package:inkpaper/utils/logger.dart';

typedef AnalyticsActiveWriter = Future<AnalyticsEvent?> Function(
  Future<AnalyticsEvent?> Function(String installId) record,
);

/// 前台连续停留检测：达到 10 秒才记一次当日活跃。
///
/// 规则（任务书 §6）：
/// - 只有前台**连续**停留满 10 秒才算活跃；中途退到后台要重新计时；
/// - 同一天多次打开只产生一条 active；
/// - 跨过北京时间零点后，新的一天需要重新满足条件才会产生新的 active；
/// - 进程被杀时计时器随之消失，下次启动重新计时（不会凭空补一条）。
///
/// 与 `main.dart` 里已有的 `AppLifecycleListener` 对接：只接收「已在前台 / 已到后台」
/// 两种信号，不自己注册 `WidgetsBindingObserver`，避免出现两套前后台判定。
class AnalyticsLifecycleObserver {
  AnalyticsLifecycleObserver({
    required AnalyticsEventRepository repository,
    required Future<String?> Function() installIdResolver,
    required String Function() appVersionResolver,
    AnalyticsClock? clock,
    Duration threshold = AnalyticsConfig.activeThreshold,
    Future<void> Function()? onActiveRecorded,
    Timer Function(Duration, Future<void> Function())? timerFactory,
    bool Function()? isAllowed,
  })  : _repository = repository,
        _installIdResolver = installIdResolver,
        _appVersionResolver = appVersionResolver,
        _clock = clock ?? const AnalyticsClock(),
        _threshold = threshold,
        _onActiveRecorded = onActiveRecorded,
        _timerFactory = timerFactory ?? _defaultTimerFactory,
        _isAllowed = isAllowed;

  static Timer _defaultTimerFactory(Duration delay, void Function() callback) =>
      Timer(delay, callback);

  final AnalyticsEventRepository _repository;
  final Future<String?> Function() _installIdResolver;
  final String Function() _appVersionResolver;
  final AnalyticsClock _clock;
  final Duration _threshold;
  final Future<void> Function()? _onActiveRecorded;
  final Timer Function(Duration, Future<void> Function()) _timerFactory;

  /// 同步授权检查（可选）。
  ///
  /// 为什么需要第二道检查：前台计时是异步的，用户完全可能在「开始计时」之后、
  /// 「10 秒到点」之前关掉参与开关。没有这道检查，计时器回调仍会往队列里写一条
  /// active —— 而队列刚被清空、身份刚被删除，这条事件会带着旧身份落进新队列。
  ///
  /// 为 null 时不做检查（单元测试里直接构造观察者的场景）。
  final bool Function()? _isAllowed;

  final Logger _log = Log.analytics;

  Timer? _timer;
  AnalyticsActiveWriter? _withInstallId;
  int _foregroundGeneration = 0;

  /// 当前是否处在前台。
  bool _inForeground = false;

  /// 计时起点（前台连续停留的开始时刻）。
  DateTime? _foregroundSince;

  bool get isInForeground => _inForeground;

  /// 计时起点；不在计时中时为 null。测试用。
  DateTime? get foregroundSince => _foregroundSince;

  /// 进入前台：开始 10 秒计时。
  void onResumed({AnalyticsActiveWriter? withInstallId}) {
    if (_inForeground) {
      // 某些平台会连续发两次 resumed，不重置计时，否则永远凑不满 10 秒。
      return;
    }
    _withInstallId = withInstallId;
    _inForeground = true;
    _foregroundSince = _clock.now();
    _startTimer(_remainingToThreshold());
  }

  /// 进入后台：取消计时，本次前台停留作废。
  void onPaused() {
    _foregroundGeneration++;
    _withInstallId = null;
    _cancelTimer();
    _inForeground = false;
    _foregroundSince = null;
  }

  /// 主动停止（App 退出 / 测试收尾）。
  void dispose() => onPaused();

  /// 立即结算一次「是否已满足条件」。
  ///
  /// 计时器在 Doze 或极端节流下可能晚触发，所以结算只看**实际经过的时长**，
  /// 不依赖计时器是否准点。协调器也会在启动、网络恢复等时机调用一次。
  Future<void> tick() async {
    final since = _foregroundSince;
    if (!_inForeground || since == null) {
      return;
    }
    final elapsed = _clock.now().difference(since);
    if (elapsed < _threshold) {
      // 还没满：按剩余时长重新挂一次计时（覆盖计时器被提前触发的情况）。
      _startTimer(_threshold - elapsed);
      return;
    }
    await _recordActive();
  }

  Duration _remainingToThreshold() {
    final since = _foregroundSince;
    if (since == null) {
      return _threshold;
    }
    final elapsed = _clock.now().difference(since);
    final remaining = _threshold - elapsed;
    return remaining.isNegative ? Duration.zero : remaining;
  }

  void _startTimer(Duration delay) {
    _cancelTimer();
    _timer = _timerFactory(delay, tick);
  }

  void _cancelTimer() {
    _timer?.cancel();
    _timer = null;
  }

  Future<void> _recordActive() async {
    final now = _clock.now();
    final statDate = AnalyticsClock.statDateOf(now);
    try {
      // 授权二次检查：用户可能在计时期间退出了计划。
      final allowed = _isAllowed;
      if (allowed != null && !allowed()) {
        _log.debug('Skipping active: participation disabled');
        _cancelTimer();
        return;
      }
      final generation = _foregroundGeneration;
      Future<AnalyticsEvent?> record(String installId) async {
        if (generation != _foregroundGeneration ||
            await _repository.hasActiveForDate(installId, statDate) ||
            generation != _foregroundGeneration) {
          return null;
        }
        return _repository.enqueueActive(
          installId: installId,
          appVersion: _appVersionResolver(),
          occurredAt: now,
          statDate: statDate,
        );
      }

      final writer = _withInstallId;
      final AnalyticsEvent? event;
      if (writer != null) {
        event = await writer(record);
      } else {
        final installId = await _installIdResolver();
        event = installId == null ? null : await record(installId);
      }
      if (generation != _foregroundGeneration) {
        return;
      }
      if (event != null) {
        _log.info('Recorded daily active', data: {'stat_date': statDate});
        final callback = _onActiveRecorded;
        if (callback != null) {
          await callback();
        }
      }
      if (generation == _foregroundGeneration) {
        _cancelTimer();
      }
    } on Object catch (error) {
      _log.warning('Recording daily active failed', data: {'error': '$error'});
    }
  }
}
