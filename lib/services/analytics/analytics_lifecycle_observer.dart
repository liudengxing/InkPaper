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
/// - 跨过北京时间零点后，新的一天从零点重新连续满足 10 秒才产生新的 active；
/// - 当天结算后只保留一个下一午夜计时器，不在前台按 10 秒反复查库；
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

  /// 当前是否处在前台。
  bool _inForeground = false;

  /// 计时起点（前台连续停留的开始时刻）。
  DateTime? _foregroundSince;

  /// 当前计时窗口所属的北京统计日期。
  String? _windowStatDate;

  /// 当日已真实产生或确认存在的 active 所属北京统计日期。
  ///
  /// 只有队列写入成功、唯一索引确认已有 active，或查库确认已存在时才赋值。
  /// 完成以后当天不再查库，只保留下一午夜计时器。
  String? _settledStatDate;

  /// 当前前台会话已经尝试但尚未取得确定性结果。
  ///
  /// 身份暂未就绪或查库异常时不能占满当天，但同一前台会话也不能按 10 秒反复
  /// 重试。这里记录会话世代，只压住本次会话；下一次 resume 或跨日后会重新计时。
  int? _attemptedGeneration;

  /// 每次前后台切换或跨日都会递增，用来让迟到的异步回调失效。
  int _sessionGeneration = 0;

  int? _checkingGeneration;
  String? _checkingStatDate;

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
    _sessionGeneration++;
    _attemptedGeneration = null;
    final now = _clock.now();
    final statDate = AnalyticsClock.statDateOf(now);
    _windowStatDate = statDate;
    _foregroundSince = now;

    if (_settledStatDate == statDate) {
      _startNextMidnightTimer(now);
      return;
    }
    _startWindowTimer(now);
  }

  /// 进入后台：取消计时，本次前台停留作废。
  void onPaused() {
    _cancelTimer();
    _sessionGeneration++;
    _attemptedGeneration = null;
    _withInstallId = null;
    _inForeground = false;
    _foregroundSince = null;
    _windowStatDate = null;
  }

  /// 主动停止（App 退出 / 测试收尾）。
  void dispose() {
    _cancelTimer();
    _sessionGeneration++;
    _attemptedGeneration = null;
    _withInstallId = null;
    _inForeground = false;
    _foregroundSince = null;
    _windowStatDate = null;
    _settledStatDate = null;
  }

  /// 立即结算一次「是否已满足条件」。
  ///
  /// 计时器在 Doze 或极端节流下可能晚触发，所以结算只看**实际经过的时长**，
  /// 不依赖计时器是否准点。协调器也会在启动、网络恢复等时机调用一次。
  Future<void> tick() async {
    if (!_inForeground) {
      return;
    }

    final now = _clock.now();
    final statDate = AnalyticsClock.statDateOf(now);
    _beginWindowIfDateChanged(now, statDate);

    final since = _foregroundSince;
    if (since == null) {
      return;
    }
    if (_settledStatDate == statDate ||
        _attemptedGeneration == _sessionGeneration) {
      _startNextMidnightTimer(now);
      return;
    }

    final elapsed = now.difference(since);
    if (elapsed < _threshold) {
      _startWindowTimer(now);
      return;
    }

    if (_checkingGeneration == _sessionGeneration &&
        _checkingStatDate == statDate) {
      return;
    }
    await _recordActive(
      now: now,
      statDate: statDate,
      generation: _sessionGeneration,
      windowStart: since,
    );
  }

  void _beginWindowIfDateChanged(DateTime now, String statDate) {
    if (_windowStatDate == statDate) {
      return;
    }

    // 跨日是一个新会话：旧日期正在等待的身份或查库结果必须失效。
    _cancelTimer();
    _sessionGeneration++;
    _attemptedGeneration = null;
    _windowStatDate = statDate;
    _foregroundSince = _shanghaiDayStart(now);
  }

  void _startWindowTimer(DateTime now) {
    final since = _foregroundSince;
    if (since == null) {
      return;
    }
    final remaining = _nonNegative(_threshold - now.difference(since));
    final untilMidnight = _nonNegative(_nextMidnight(now).difference(now));
    _startTimer(
      remaining <= untilMidnight ? remaining : untilMidnight,
    );
  }

  void _startNextMidnightTimer(DateTime now) {
    _startTimer(_nonNegative(_nextMidnight(now).difference(now)));
  }

  void _startTimer(Duration delay) {
    _cancelTimer();
    if (!_allowsRecording()) {
      return;
    }
    final generation = _sessionGeneration;
    late Timer currentTimer;
    currentTimer = _timerFactory(delay, () {
      if (!identical(_timer, currentTimer)) {
        return Future<void>.value();
      }
      _timer = null;
      if (!_inForeground || generation != _sessionGeneration) {
        return Future<void>.value();
      }
      return tick();
    });
    _timer = currentTimer;
  }

  void _cancelTimer() {
    _timer?.cancel();
    _timer = null;
  }

  Future<void> _recordActive({
    required DateTime now,
    required String statDate,
    required int generation,
    required DateTime windowStart,
  }) async {
    _cancelTimer();
    _checkingGeneration = generation;
    _checkingStatDate = statDate;
    try {
      // 授权二次检查：用户可能在计时期间退出了计划。
      if (!_allowsRecording()) {
        _log.debug('Skipping active: participation disabled');
        return;
      }

      bool stillCurrent() =>
          _isCurrentWindow(generation, statDate, windowStart) &&
          _allowsRecording();

      Future<AnalyticsEvent?> record(String installId) async {
        if (!stillCurrent()) {
          return null;
        }
        final already = await _repository.hasActiveForDate(installId, statDate);
        if (!stillCurrent()) {
          return null;
        }
        if (already) {
          _log.debug('Active already recorded for $statDate');
          _settledStatDate = statDate;
          return null;
        }
        final event = await _repository.enqueueActive(
          installId: installId,
          appVersion: _appVersionResolver(),
          occurredAt: now,
          statDate: statDate,
        );
        if (!_isCurrentWindow(generation, statDate, windowStart)) {
          return null;
        }
        _settledStatDate = statDate;
        return event;
      }

      final writer = _withInstallId;
      final AnalyticsEvent? event;
      if (writer != null) {
        event = await writer(record);
        if (event == null && _settledStatDate != statDate && stillCurrent()) {
          // 身份尚未就绪或授权在读盘期间变化：本会话不再按 10 秒重试，
          // 只保留下一午夜计时器，等下一次 resume 再试。
          _attemptedGeneration = generation;
        }
      } else {
        final installId = await _installIdResolver();
        if (!stillCurrent()) {
          return;
        }
        if (installId == null) {
          _log.debug('Skipping active: install identity not ready');
          _attemptedGeneration = generation;
          return;
        }
        event = await record(installId);
      }
      if (!stillCurrent()) {
        return;
      }
      if (event != null) {
        _log.info('Recorded daily active', data: {'stat_date': statDate});
        final callback = _onActiveRecorded;
        if (callback != null) {
          await callback();
        }
      }
    } on Object catch (error) {
      _log.warning(
        'Recording daily active failed',
        data: {'error': '$error'},
      );
      if (_isCurrentWindow(generation, statDate, windowStart) &&
          _allowsRecording()) {
        // 本日已经完成一次尝试。保留下一午夜计时，但不在前台按 10 秒重试。
        _attemptedGeneration = generation;
      }
    } finally {
      if (_checkingGeneration == generation && _checkingStatDate == statDate) {
        _checkingGeneration = null;
        _checkingStatDate = null;
      }
      _finishDailyWindow(generation, statDate);
    }
  }

  void _finishDailyWindow(int generation, String statDate) {
    if (!_inForeground || generation != _sessionGeneration) {
      // 后台、dispose 或新的前台会话已经接管计时，旧回调不得取消它。
      return;
    }

    final now = _clock.now();
    final currentStatDate = AnalyticsClock.statDateOf(now);
    if (currentStatDate != statDate) {
      _beginWindowIfDateChanged(now, currentStatDate);
      _startWindowTimer(now);
      return;
    }

    if (_settledStatDate == statDate || _attemptedGeneration == generation) {
      _startNextMidnightTimer(now);
    } else {
      _cancelTimer();
    }
  }

  bool _isCurrentWindow(
    int generation,
    String statDate,
    DateTime windowStart,
  ) {
    return _inForeground &&
        generation == _sessionGeneration &&
        _windowStatDate == statDate &&
        _foregroundSince == windowStart &&
        AnalyticsClock.statDateOf(_clock.now()) == statDate;
  }

  bool _allowsRecording() {
    final allowed = _isAllowed;
    return allowed == null || allowed();
  }

  static DateTime _shanghaiDayStart(DateTime instant) {
    final shanghai = instant.toUtc().add(AnalyticsConfig.shanghaiOffset);
    return DateTime.utc(shanghai.year, shanghai.month, shanghai.day)
        .subtract(AnalyticsConfig.shanghaiOffset);
  }

  static DateTime _nextMidnight(DateTime instant) {
    final shanghai = instant.toUtc().add(AnalyticsConfig.shanghaiOffset);
    return DateTime.utc(shanghai.year, shanghai.month, shanghai.day + 1)
        .subtract(AnalyticsConfig.shanghaiOffset);
  }

  static Duration _nonNegative(Duration duration) =>
      duration.isNegative ? Duration.zero : duration;
}
