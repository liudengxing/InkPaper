// ============================================================================
// WP-11 · WebDAV 自动同步调度器（纯 Dart，无 Flutter UI / 平台通道依赖）
//
// 职责：
// - 本地保存 / 删除后 5–10 秒防抖（默认 6s，可配置并夹取）触发增量同步；
//   连续多次 `markLocalChange()` 重置防抖计时，整轮只触发一次；
// - 应用切回前台时，距上次同步超过宽限（默认 2 分钟）自动拉取一次，
//   不足宽限不触发；
// - 防重入：正在同步时再次触发只标记 pending，当前同步结束后补跑一次，
//   全程不会并发两次同步；
// - 失败按指数退避重排，异常被捕获转为 error 状态，不向外抛未捕获异常；
// - 启停、dispose、状态/错误/最后同步时间可读，listener 供主控刷新状态点。
//
// 接线方式（主控第三步）：
// - 构造时注入同步动作 `onSync`，包装 `AppProvider.syncWithWebDav()`：
//   ```dart
//   final scheduler = WebDavAutoSyncScheduler(
//     onSync: (_) async { await appProvider.syncWithWebDav(); },
//   );
//   ```
// - 笔记保存 / 删除流程末尾调用 `scheduler.markLocalChange()`；
//   生命周期切回前台时调用 `scheduler.onAppForeground()`；
//   同步成功后引擎侧会更新时间戳，调度器也会在动作成功后自动记时；
//   需要外部覆盖时间戳时调用 `markSynced()`。
// ============================================================================

import 'dart:async';

/// 同步触发来源，供主控区分本轮同步是防抖、前台回归、手动还是退避重试。
enum SyncTrigger {
  /// 本地保存 / 删除后的防抖触发。
  localChange,

  /// 应用从后台切回前台。
  foreground,

  /// 用户手动触发（立即执行，不走防抖）。
  manual,

  /// 失败后的指数退避重试。
  retry,
}

/// 调度器可读状态机。
enum SchedulerStatus {
  /// 空闲：没有待办，也不在同步。
  idle,

  /// 防抖计时中（等待本地改动静默后再同步）。
  debouncing,

  /// 正在执行同步。
  syncing,

  /// 同步进行中，已有后续触发排队，结束后补跑一次。
  pending,

  /// 上一轮同步失败（等待退避重试或被手动恢复）。
  error,

  /// 已停用（未启用 / 已 stop / 已 dispose）。
  disabled,
}

/// 同步动作回调：[trigger] 标明本轮触发来源；动作内部抛出的异常由调度器
/// 捕获并转为 [SchedulerStatus.error]，不会向外抛未捕获异常。
typedef WebDavSyncAction = Future<void> Function(SyncTrigger trigger);

/// 调度器状态变更回调（纯函数，不依赖 Flutter Listenable）。
typedef SchedulerListener = void Function();

/// 可注入的定时器句柄：默认实现包一层 `dart:async` [Timer]，
/// 单测里用 fake 句柄手动 fire / 断言延迟时长。
abstract class SchedulerTimerHandle {
  /// 取消定时器；取消后不再触发回调。
  void cancel();

  /// 定时器是否仍处于激活状态（未取消、尚未触发）。
  bool get isActive;
}

/// 定时器工厂注入点：给定延迟与回调，返回一个句柄。
typedef SchedulerTimerFactory = SchedulerTimerHandle Function(
  Duration delay,
  void Function() onTick,
);

/// 默认定时器工厂：包一层 dart:async [Timer]。
class _AsyncTimerHandle implements SchedulerTimerHandle {
  _AsyncTimerHandle(this._timer);

  final Timer _timer;
  bool _cancelled = false;

  @override
  void cancel() {
    _cancelled = true;
    _timer.cancel();
  }

  @override
  bool get isActive => !_cancelled && _timer.isActive;
}

SchedulerTimerHandle _defaultTimerFactory(
  Duration delay,
  void Function() onTick,
) =>
    _AsyncTimerHandle(Timer(delay, onTick));

/// 防抖延迟合法区间（秒）：本地改动静默多久后触发增量同步。
const Duration kMinDebounceDelay = Duration(seconds: 5);
const Duration kMaxDebounceDelay = Duration(seconds: 10);

Duration _clampDebounceDelay(Duration input) {
  final ms = input.inMilliseconds.clamp(
    kMinDebounceDelay.inMilliseconds,
    kMaxDebounceDelay.inMilliseconds,
  );
  return Duration(milliseconds: ms);
}

/// WebDAV 自动同步调度器。
///
/// 纯 Dart：时钟、定时器工厂、同步动作、listener 均可注入，方便用 fake
/// 时钟 / fake 定时器做全分支单测。
class WebDavAutoSyncScheduler {
  WebDavAutoSyncScheduler({
    required WebDavSyncAction onSync,
    DateTime Function()? clock,
    SchedulerTimerFactory? timerFactory,
    Duration? debounceDelay,
    Duration? foregroundGrace,
    Duration? backoffBaseDelay,
    Duration? backoffMaxDelay,
    int? maxBackoffRetries,
    bool Function(Object error)? isPermanentError,
  })  : _onSync = onSync,
        _clock = clock ?? DateTime.now,
        _timerFactory = timerFactory ?? _defaultTimerFactory,
        _debounceDelay =
            _clampDebounceDelay(debounceDelay ?? const Duration(seconds: 6)),
        _foregroundGrace = foregroundGrace ?? const Duration(minutes: 2),
        _backoffBaseDelay = backoffBaseDelay ?? const Duration(seconds: 10),
        _backoffMaxDelay = backoffMaxDelay ?? const Duration(minutes: 5),
        _maxBackoffRetries = maxBackoffRetries,
        _isPermanentError = isPermanentError;

  final WebDavSyncAction _onSync;
  final DateTime Function() _clock;
  final SchedulerTimerFactory _timerFactory;
  final Duration _debounceDelay;
  final Duration _foregroundGrace;
  final Duration _backoffBaseDelay;
  final Duration _backoffMaxDelay;
  final int? _maxBackoffRetries;
  final bool Function(Object error)? _isPermanentError;

  bool _enabled = false;
  bool _disposed = false;
  bool _syncing = false;
  bool _pending = false;
  SyncTrigger? _pendingTrigger;
  SchedulerTimerHandle? _debounceTimer;
  SchedulerTimerHandle? _backoffTimer;
  DateTime? _lastSyncedAt;
  DateTime? _pausedUntil;
  String? _lastError;
  int _failureCount = 0;
  final List<SchedulerListener> _listeners = <SchedulerListener>[];

  // ── 只读状态 ───────────────────────────────────────────────────────────────

  /// 调度器是否处于启用状态。
  bool get isEnabled => _enabled && !_disposed;

  /// 当前状态机取值。
  SchedulerStatus get status {
    if (!isEnabled) {
      return SchedulerStatus.disabled;
    }
    if (_syncing) {
      return _pending ? SchedulerStatus.pending : SchedulerStatus.syncing;
    }
    if (_pending) {
      return SchedulerStatus.pending;
    }
    if (_debounceTimer?.isActive ?? false) {
      return SchedulerStatus.debouncing;
    }
    if (_lastError != null) {
      return SchedulerStatus.error;
    }
    return SchedulerStatus.idle;
  }

  /// 是否已有后续触发排队（当前同步结束后补跑一次）。
  bool get isPending => _pending;

  /// 排队中的触发来源（无排队时为 null）。
  SyncTrigger? get pendingTrigger => _pendingTrigger;

  /// 最近一次同步成功时间（未同步过时为 null）。
  DateTime? get lastSyncedAt => _lastSyncedAt;

  /// 最近一次同步失败的错误信息（成功或重置后为 null）。
  String? get lastError => _lastError;

  /// 连续失败次数（成功后归零）。
  int get failureCount => _failureCount;

  /// 自动同步冷却截止时间（例如触发 429/503 限流后暂停自动触发）。
  DateTime? get pausedUntil => _pausedUntil;

  /// 当前是否正处于自动同步冷却窗口内。
  bool get isPaused => _pausedUntil != null && _clock().isBefore(_pausedUntil!);

  /// 当前失败次数对应的退避延迟（供状态展示 / 测试断言）。
  Duration get currentBackoffDelay => _backoffDelayFor(_failureCount);

  // ── listener ───────────────────────────────────────────────────────────────

  /// 注册状态变更回调；重复注册同一实例不会叠加。
  void addListener(SchedulerListener listener) {
    if (!_listeners.contains(listener)) {
      _listeners.add(listener);
    }
  }

  /// 移除已注册的回调。
  void removeListener(SchedulerListener listener) {
    _listeners.remove(listener);
  }

  void _notify() {
    for (final listener in List<SchedulerListener>.from(_listeners)) {
      listener();
    }
  }

  // ── 启停与生命周期 ─────────────────────────────────────────────────────────

  /// 启用调度器；已启用时幂等。
  void start() {
    if (_disposed) {
      return;
    }
    if (!_enabled) {
      _enabled = true;
      _notify();
    }
  }

  /// 停用调度器：取消未触发的防抖 / 退避定时器，清空排队，不再回调。
  void stop() {
    if (!_enabled && !_disposed) {
      return;
    }
    _enabled = false;
    _cancelTimers();
    _pending = false;
    _pendingTrigger = null;
    _pausedUntil = null;
    _notify();
  }

  /// 启停开关：[enabled] 为 true 等价 [start]，false 等价 [stop]。
  void setEnabled(bool enabled) {
    if (enabled) {
      start();
    } else {
      stop();
    }
  }

  /// 释放调度器：停用并清空 listener；此后所有入口都不再触发同步。
  void dispose() {
    _disposed = true;
    stop();
    _listeners.clear();
  }

  void _cancelTimers() {
    _debounceTimer?.cancel();
    _debounceTimer = null;
    _backoffTimer?.cancel();
    _backoffTimer = null;
  }

  /// 暂停自动触发（本地改动 / 前台回归 / 退避重试）直到 [until]，
  /// 手动触发仍允许立即执行并清除冷却。
  void pauseUntil(DateTime until) {
    if (!isEnabled) {
      return;
    }
    _pausedUntil = until;
    _cancelTimers();
    if (_pending && _pendingTrigger != SyncTrigger.manual) {
      _pending = false;
      _pendingTrigger = null;
    }
    _notify();
  }

  /// 立即解除冷却窗口。
  void clearPause() {
    if (_pausedUntil == null) {
      return;
    }
    _pausedUntil = null;
    _notify();
  }

  // ── 触发入口 ────────────────────────────────────────────────────────────────

  /// 标记一次本地改动（保存 / 删除 / 标签变更等）：重置防抖计时，
  /// 防抖窗口内只触发一次增量同步；正在同步时记入排队。
  void markLocalChange() {
    if (!isEnabled || isPaused) {
      return;
    }
    if (_syncing) {
      _queue(SyncTrigger.localChange);
      return;
    }
    _restartDebounce();
  }

  /// 应用切回前台：距上次同步超过宽限时间才自动同步；不足宽限不触发；
  /// 正在同步时记入排队，结束后补跑一次。
  void onAppForeground() {
    if (!isEnabled || isPaused) {
      return;
    }
    if (_syncing) {
      _queue(SyncTrigger.foreground);
      return;
    }
    if (!_shouldSyncOnForeground) {
      return;
    }
    unawaited(_runSync(SyncTrigger.foreground));
  }

  /// 手动触发：立即执行，不走防抖；正在同步时记入排队，结束后补跑一次。
  void manualSync() {
    if (!isEnabled) {
      return;
    }
    _pausedUntil = null;
    if (_syncing) {
      _queue(SyncTrigger.manual);
      return;
    }
    unawaited(_runSync(SyncTrigger.manual));
  }

  /// 外部记录一次成功同步时间（动作成功后调度器也会自动记时，一般无需手动调）。
  /// 同时清空错误状态与失败计数，取消待触发的退避重试。
  void markSynced([DateTime? at]) {
    _lastSyncedAt = at ?? _clock();
    _pausedUntil = null;
    _lastError = null;
    _failureCount = 0;
    _backoffTimer?.cancel();
    _backoffTimer = null;
    _notify();
  }

  bool get _shouldSyncOnForeground {
    final last = _lastSyncedAt;
    if (last == null) {
      return true;
    }
    return _clock().difference(last) >= _foregroundGrace;
  }

  static int _triggerPriority(SyncTrigger trigger) {
    switch (trigger) {
      case SyncTrigger.manual:
        return 3;
      case SyncTrigger.foreground:
        return 2;
      case SyncTrigger.localChange:
        return 1;
      case SyncTrigger.retry:
        return 0;
    }
  }

  void _queue(SyncTrigger trigger) {
    _pending = true;
    final current = _pendingTrigger;
    if (current == null ||
        _triggerPriority(trigger) >= _triggerPriority(current)) {
      _pendingTrigger = trigger;
    }
    _notify();
  }

  void _restartDebounce() {
    _debounceTimer?.cancel();
    _debounceTimer = _timerFactory(_debounceDelay, () {
      _debounceTimer = null;
      if (!isEnabled || isPaused) {
        return;
      }
      unawaited(_runSync(SyncTrigger.localChange));
    });
    _notify();
  }

  // ── 同步执行与防重入 ────────────────────────────────────────────────────────

  Future<void> _runSync(SyncTrigger trigger) async {
    if (!isEnabled || _syncing) {
      if (_syncing && isEnabled) {
        _queue(trigger);
      }
      return;
    }
    if (trigger != SyncTrigger.manual && isPaused) {
      return;
    }

    _cancelTimers();
    _syncing = true;
    _notify();

    try {
      await _onSync(trigger);
      if (!isEnabled) {
        return;
      }
      _lastError = null;
      _failureCount = 0;
      _backoffTimer?.cancel();
      _backoffTimer = null;
      _lastSyncedAt = _clock();
    } on Object catch (error) {
      if (!isEnabled) {
        return;
      }
      _lastError = error.toString();
      _failureCount += 1;
      final permanent = _isPermanentError?.call(error) ?? false;
      final limit = _maxBackoffRetries;
      final withinLimit = limit == null || _failureCount <= limit;
      if (!permanent && withinLimit && !isPaused) {
        _scheduleBackoff();
      }
    } finally {
      _syncing = false;
      // 本轮结束后，若期间有后续触发排队，补跑一次（本地改动重走防抖，其余立即跑）。
      final hasPending = _pending;
      final nextTrigger = _pendingTrigger ?? SyncTrigger.localChange;
      _pending = false;
      _pendingTrigger = null;
      _notify();

      if (hasPending && isEnabled) {
        if (nextTrigger == SyncTrigger.manual) {
          unawaited(_runSync(nextTrigger));
        } else if (!isPaused) {
          if (nextTrigger == SyncTrigger.localChange) {
            _restartDebounce();
          } else {
            unawaited(_runSync(nextTrigger));
          }
        }
      }
    }
  }

  Duration _backoffDelayFor(int failures) {
    final maxMs = _backoffMaxDelay.inMilliseconds;
    var ms = _backoffBaseDelay.inMilliseconds;
    if (ms >= maxMs || failures <= 1) {
      return Duration(milliseconds: ms > maxMs ? maxMs : ms);
    }
    for (var i = 1; i < failures && ms < maxMs; i += 1) {
      if (ms > maxMs ~/ 2) {
        ms = maxMs;
        break;
      }
      ms *= 2;
    }
    return Duration(milliseconds: ms > maxMs ? maxMs : ms);
  }

  void _scheduleBackoff() {
    if (!isEnabled || isPaused) {
      return;
    }
    _backoffTimer?.cancel();
    final delay = _backoffDelayFor(_failureCount);
    _backoffTimer = _timerFactory(delay, () {
      _backoffTimer = null;
      if (!isEnabled || isPaused) {
        return;
      }
      unawaited(_runSync(SyncTrigger.retry));
    });
    _notify();
  }
}
