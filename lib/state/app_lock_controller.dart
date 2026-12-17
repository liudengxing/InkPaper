import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:inkpaper/services/app_lock/app_lock_record.dart';
import 'package:inkpaper/services/app_lock/app_lock_service.dart';
import 'package:inkpaper/services/app_lock/biometric_auth.dart';
import 'package:inkpaper/services/app_lock/secure_screen.dart';

/// 启动锁的运行时状态：是否处于锁定、指纹是否可用、前后台切换时何时上锁。
///
/// 锁定的判定规则（用户 2026-12 定稿）：默认「立即锁定」——只要 App 退到后台，
/// 回来时一律先过锁屏，没有宽限期。唯一的例外是正在弹系统指纹框（指纹框本身
/// 可能触发一次 onPause），以及刚解锁后极短的一小段时间，避免解锁瞬间被自己
/// 的 pause 事件重新锁上。
class AppLockController extends ChangeNotifier {
  AppLockController({
    required AppLockService service,
    BiometricAuthenticator? biometrics,
    SecureScreen secureScreen = const SecureScreen(),
    DateTime Function()? now,
  })  : _service = service,
        _biometrics = biometrics ?? LocalAuthBiometricAuthenticator(),
        _secureScreen = secureScreen,
        _now = now ?? DateTime.now;

  /// 指纹框开着时收到的 pause，到 resume 之间超过这个时长就认为用户真的切出去过。
  ///
  /// 只用于「弹着指纹框又被切到后台」这一种情况；平时的 pause 一律立刻上锁。
  static const Duration transientFocusLoss = Duration(milliseconds: 500);

  final AppLockService _service;
  final BiometricAuthenticator _biometrics;
  final SecureScreen _secureScreen;
  final DateTime Function() _now;

  bool _initialized = false;
  bool _locked = false;
  bool _biometricAvailable = false;
  bool _biometricPromptOpen = false;

  /// 指纹框开着期间收到的 pause 时刻。指纹框自己会让 Activity 失去前台，
  /// 这一下不能直接算「用户离开」，但也不能丢——真的切出去要能补锁。
  DateTime? _pausedDuringPrompt;
  int? _biometricUnlockOnResume;
  Completer<bool>? _biometricSetupOnResume;

  /// 解锁请求的版本号：每次「进入锁定」都加一，让所有在途的异步解锁作废。
  ///
  /// 只靠 `_locked` 判断是不够的：验证还在跑的时候切后台，`lock()` 会因为「本来
  /// 就是锁定态」而提前返回，随后验证完成就把界面解开了。
  int _unlockEpoch = 0;

  void _invalidatePendingUnlocks() => _unlockEpoch++;

  /// 这次解锁请求是否还属于当前这一轮（期间没有进过后台/重新上锁）。
  bool _unlockStillWanted(int epoch) => epoch == _unlockEpoch;

  int? get settingsSession =>
      _locked || _pausedDuringPrompt != null ? null : _unlockEpoch;

  bool isSettingsSessionCurrent(int session) => settingsSession == session;

  Future<LockVerification> verifySettingsCredential(
    String secret, {
    required int session,
  }) async {
    if (!isSettingsSessionCurrent(session)) {
      return const LockVerification.cancelled();
    }
    final result = await _service.verifySecret(secret);
    if (!isSettingsSessionCurrent(session) || !result.configured) {
      return const LockVerification.cancelled();
    }
    return result;
  }

  AppLockService get service => _service;

  bool get initialized => _initialized;

  bool get locked => _locked;

  bool get enabled => _service.isEnabled;

  /// 启动时读取启动锁记录失败（读不到或已损坏）。
  bool get loadFailed => _service.loadFailed;

  AppLockLoadFailure? get loadFailure => _service.loadFailure;

  LockMethod get method => _service.method;

  bool get biometricEnabled => _service.biometricEnabled;

  bool get biometricAvailable => _biometricAvailable;

  /// 锁屏上是否应该主动弹指纹：开了指纹、硬件可用、且没有因为换指纹而失效。
  bool get biometricReady => biometricEnabled && _biometricAvailable;

  /// 启动时调用：读配置，有锁就立刻进入锁定态。
  Future<void> initialize() async {
    // 读安全存储和探测指纹能力互不依赖，并行发起：启动只等较慢的那一项。
    final availableFuture = _probeBiometricAvailability();
    await _service.load();
    // 读取失败（读取失败或记录损坏）时不能当作没开锁：继续上锁，等待重试。
    _locked = enabled || loadFailed;
    _initialized = true;
    final secureFlagFuture = _applySecureFlag();
    // 指纹开关未开时也要探测：设置页要能判断「指纹解锁」这一行是否能点。
    _biometricAvailable = await availableFuture;
    await secureFlagFuture;
    notifyListeners();
  }

  /// 读取启动锁记录失败后重试。再次读取成功前始终保持锁定。
  Future<void> retryLoad() async {
    if (!loadFailed) {
      return;
    }
    final availableFuture = _probeBiometricAvailability();
    await _service.load();
    _locked = enabled || loadFailed;
    _initialized = true;
    final secureFlagFuture = _applySecureFlag();
    _biometricAvailable = await availableFuture;
    await secureFlagFuture;
    notifyListeners();
  }

  /// 探测指纹能力；任何平台异常都按「不可用」处理，不能卡住启动或解锁。
  Future<bool> _probeBiometricAvailability() async {
    try {
      return await _biometrics.isAvailable();
    } on Object {
      return false;
    }
  }

  /// 当前冷却还剩多久；锁屏重新挂载时用它在第一时间恢复倒计时。
  Duration get lockoutRemaining => _service.lockoutRemaining;

  /// App 进入后台。
  ///
  /// 「退到后台一律先过锁屏」是设置页写明的行为，所以这里不设宽限期：只要真的
  /// 离开（`paused`，而不是系统弹窗造成的 `inactive`），立刻上锁。唯一的例外是
  /// 我们自己的指纹框——它会让 Activity 失去前台，那一瞬间要记下来由 resume 判断。
  Future<void> onAppPaused() async {
    if (!enabled) {
      _invalidatePendingUnlocks();
      return;
    }
    if (_biometricPromptOpen || _pausedDuringPrompt != null) {
      _pausedDuringPrompt ??= _now();
      return;
    }
    _pausedDuringPrompt = null;
    // 真的离开了：此刻还在跑的解锁请求一律作废（lock() 内部会推进版本号）。
    await lock();
  }

  /// App 回到前台。
  ///
  /// 正常切出在 pause 时就已经上锁，这里只补一种时序：指纹框开着的时候被切到
  /// 后台——那时 pause 被当成「弹窗抖动」记了下来，回来的这一刻要知道它其实
  /// 是一次真实离开。
  Future<void> onAppResumed() async {
    final pausedAt = _pausedDuringPrompt;
    final pendingEpoch = _biometricUnlockOnResume;
    _pausedDuringPrompt = null;
    _biometricUnlockOnResume = null;
    if (!enabled || pausedAt == null) {
      _completeBiometricSetupResume(false);
      return;
    }
    if (_now().difference(pausedAt) > transientFocusLoss) {
      await lock();
      return;
    }
    _completeBiometricSetupResume(true);
    if (pendingEpoch != null &&
        biometricReady &&
        _unlockStillWanted(pendingEpoch)) {
      await _markUnlocked();
    }
  }

  Future<void> lock() async {
    // 只要进入锁定，之前发起、还没落地的解锁请求全部失效——哪怕此刻本来就已经
    // 是锁定态（验证还在跑的时候 App 被切到后台，正是这种情况）。
    _invalidatePendingUnlocks();
    _completeBiometricSetupResume(false);
    if (_locked || !enabled) {
      return;
    }
    _locked = true;
    notifyListeners();
    await _applySecureFlag();
  }

  /// 用数字密码解锁。
  Future<LockVerification> submitPin(String pin) =>
      _submit(() => _service.verifyPin(pin));

  /// 用九点图案解锁。
  Future<LockVerification> submitPattern(List<int> indices) =>
      _submit(() => _service.verifyPattern(indices));

  Future<LockVerification> _submit(
    Future<LockVerification> Function() run,
  ) async {
    final epoch = _unlockEpoch;
    final result = await run();
    if (result.success) {
      if (!_unlockStillWanted(epoch)) {
        return const LockVerification.cancelled();
      }
      // 主凭据已经验证通过，这次放行与指纹登记无关；换过指纹只影响快捷入口。
      await _reconcileBiometricEnrollment();
      // 核验登记是一次额外的 await：这中间同样可能切到后台。
      if (!_unlockStillWanted(epoch)) {
        return const LockVerification.cancelled();
      }
      if (_pausedDuringPrompt != null) {
        return const LockVerification.cancelled();
      }
      await _markUnlocked();
    }
    return result;
  }

  /// 弹指纹。返回的结果由锁屏决定怎么展示；成功会顺带解锁。
  Future<BiometricOutcome> authenticateWithBiometrics({
    required String reason,
  }) async {
    if (!biometricReady) {
      return BiometricOutcome.unavailable;
    }
    if (_biometricPromptOpen || _pausedDuringPrompt != null) {
      return BiometricOutcome.cancelled;
    }
    final epoch = _unlockEpoch;
    _biometricPromptOpen = true;
    try {
      final outcome = await _biometrics.authenticate(reason: reason);
      if (outcome == BiometricOutcome.success) {
        if (!_unlockStillWanted(epoch)) {
          // 弹窗期间真的切出去过：这一按作废，回来后要重新解锁。
          return BiometricOutcome.cancelled;
        }
        // 指纹通过只说明「这台设备上登记过的手指按对了」。设备新增/删除了
        // 指纹，或记录已经读不出来，都说明这次验证的依据变了：必须先核验再
        // 放行。先解锁再核验会留下一段「笔记已经可见、锁还判定未解锁」的窗口。
        if (!await _reconcileBiometricEnrollment()) {
          _biometricAvailable = await _probeBiometricAvailability();
          notifyListeners();
          return BiometricOutcome.enrollmentChanged;
        }
        if (!_unlockStillWanted(epoch)) {
          return BiometricOutcome.cancelled;
        }
        final pausedAt = _pausedDuringPrompt;
        if (pausedAt != null) {
          if (_now().difference(pausedAt) > transientFocusLoss) {
            return BiometricOutcome.cancelled;
          }
          // 系统回调可能先于 resume。先保留验证结果，界面继续锁定。
          _biometricUnlockOnResume = epoch;
          return outcome;
        }
        await _markUnlocked();
      }
      return outcome;
    } finally {
      _biometricPromptOpen = false;
    }
  }

  void _completeBiometricSetupResume(bool accepted) {
    final pending = _biometricSetupOnResume;
    _biometricSetupOnResume = null;
    pending?.complete(accepted);
  }

  /// 验证指纹并开启设置。系统回调先到时，等前台恢复后再确认能否保存。
  Future<BiometricOutcome> enableBiometrics({
    required String reason,
    required int session,
  }) async {
    if (!isSettingsSessionCurrent(session) || _biometricPromptOpen) {
      return BiometricOutcome.cancelled;
    }
    if (!biometricAvailable || !enabled) {
      return BiometricOutcome.unavailable;
    }

    _biometricPromptOpen = true;
    try {
      final outcome = await _biometrics.authenticate(reason: reason);
      if (outcome != BiometricOutcome.success) {
        return outcome;
      }
      if (!_unlockStillWanted(session)) {
        return BiometricOutcome.cancelled;
      }
      if (_pausedDuringPrompt != null) {
        final resumed = _biometricSetupOnResume = Completer<bool>();
        if (!await resumed.future) {
          return BiometricOutcome.cancelled;
        }
      }
    } finally {
      _biometricPromptOpen = false;
    }

    if (!isSettingsSessionCurrent(session)) {
      return BiometricOutcome.cancelled;
    }
    final enrolled = await _biometrics.enrolledBiometrics();
    if (enrolled.isEmpty) {
      return BiometricOutcome.unavailable;
    }
    final saved = await _service.setBiometricEnabled(
      true,
      enrolledBiometrics: enrolled,
      canCommit: () => isSettingsSessionCurrent(session),
    );
    if (!saved) {
      return BiometricOutcome.cancelled;
    }
    notifyListeners();
    return BiometricOutcome.success;
  }

  /// 设置 / 更换密码或图案。会清掉指纹开关，需要用户在设置页重新开启。
  Future<bool> setCredential({
    required LockMethod method,
    required String secret,
    int? session,
  }) async {
    final enrolled = await _biometrics.enrolledBiometrics();
    final saved = await _service.setCredential(
      method: method,
      secret: secret,
      enrolledBiometrics: enrolled,
      canCommit:
          session == null ? null : () => isSettingsSessionCurrent(session),
    );
    if (!saved) {
      return false;
    }
    _invalidatePendingUnlocks();
    _biometricAvailable = await _probeBiometricAvailability();
    notifyListeners();
    return true;
  }

  /// 更新已有授权的指纹开关。交互式开启必须走 [enableBiometrics]。
  Future<bool> setBiometricEnabled(bool enabled) async {
    if (enabled) {
      final available = await _probeBiometricAvailability();
      if (!available) {
        _biometricAvailable = false;
        notifyListeners();
        return false;
      }
      final enrolled = await _biometrics.enrolledBiometrics();
      if (enrolled.isEmpty) {
        // 读不到设备上的登记（或读取出错）：空基线会让任何一次指纹通过都算匹配，
        // 宁可不开启，也不留一个免验证入口。
        _biometricAvailable = available;
        notifyListeners();
        return false;
      }
      await _service.setBiometricEnabled(true, enrolledBiometrics: enrolled);
      _biometricAvailable = true;
      notifyListeners();
      return true;
    }
    await _service.setBiometricEnabled(false);
    notifyListeners();
    return true;
  }

  /// 关闭启动锁（调用方负责先校验旧凭据）。
  Future<void> disable({int? session}) async {
    final cleared = await _service.disable(
      canCommit:
          session == null ? null : () => isSettingsSessionCurrent(session),
    );
    if (!cleared) {
      return;
    }
    _invalidatePendingUnlocks();
    _completeBiometricSetupResume(false);
    _locked = false;
    notifyListeners();
    await _applySecureFlag();
  }

  /// 重新从存储读取（设置页在本机之外改过记录时用）。
  Future<void> reload() async {
    await _service.load();
    _biometricAvailable = await _probeBiometricAvailability();
    notifyListeners();
  }

  /// 重新探测设备指纹能力（进入「启动锁」设置页时调用）。
  ///
  /// 用户可能刚去系统设置里录了指纹 / 删了指纹，这里只刷新可用性，不改任何记录。
  Future<void> refreshBiometricAvailability() async {
    final available = await _probeBiometricAvailability();
    if (available == _biometricAvailable) {
      return;
    }
    _biometricAvailable = available;
    notifyListeners();
  }

  Future<void> _markUnlocked() async {
    _locked = false;
    notifyListeners();
    await _applySecureFlag();
  }

  /// 换过指纹就把指纹开关关掉，下次只认主凭据；用户可回设置页重新开启。
  ///
  /// 返回登记信息是否仍然可信：true 表示没开指纹、或登记与记录一致；false 表示
  /// 检测到变化并已关闭指纹开关，调用方必须要求主凭据。
  ///
  /// 已知限制：`local_auth` 只能拿到识别**类型**（指纹/人脸/虹膜）的集合，拿不到
  /// 「同一类型下换了一根手指」。要覆盖同类型变更，需要 Android Keystore 里
  /// `setInvalidatedByBiometricEnrollment(true)` 这类由系统感知登记变化的密钥机制；
  /// 这里的集合比对至少能把「新增/删除指纹或人脸」这种情况挡在解锁之前。
  Future<bool> _reconcileBiometricEnrollment() async {
    if (!biometricEnabled) {
      return true;
    }
    List<String> current;
    try {
      current = await _biometrics.enrolledBiometrics();
    } on Object {
      // 读不到当前登记就无法确认指纹仍然可信，按「登记已变化」处理。
      current = const <String>[];
    }
    if (_service.biometricEnrollmentMatches(current)) {
      return true;
    }
    try {
      await _service.setBiometricEnabled(false);
    } on Object {
      // 开关落盘失败也不能放行：内存里的记录同样已经不再可信。
    }
    _biometricAvailable = await _probeBiometricAvailability();
    notifyListeners();
    return false;
  }

  Future<void> _applySecureFlag() => _secureScreen.setLocked(_locked);
}
