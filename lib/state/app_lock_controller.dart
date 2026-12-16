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

  /// 解锁后这段时间内忽略 pause，防止系统键盘/弹窗收起时的抖动把 App 锁上。
  static const Duration unlockGrace = Duration(seconds: 2);

  /// pause 到 resume 之间超过这个时长，就认为用户真的切出去过，而不是系统弹窗
  /// 造成的短暂失焦。用于「刚解锁 2 秒内切出再返回」的补锁判定。
  static const Duration transientFocusLoss = Duration(milliseconds: 500);

  final AppLockService _service;
  final BiometricAuthenticator _biometrics;
  final SecureScreen _secureScreen;
  final DateTime Function() _now;

  bool _initialized = false;
  bool _locked = false;
  bool _biometricAvailable = false;
  bool _biometricPromptOpen = false;
  DateTime? _suppressAutoLockUntil;

  /// 宽限期里收到的 pause 时刻。宽限期内不立刻上锁，但必须记住这一刻：
  /// 如果用户真的切出又回来，resume 时要靠它补上锁屏。
  DateTime? _suppressedPauseAt;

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

  bool get _autoLockSuppressed =>
      _suppressAutoLockUntil != null &&
      _now().isBefore(_suppressAutoLockUntil!);

  /// 启动时调用：读配置，有锁就立刻进入锁定态。
  Future<void> initialize() async {
    await _service.load();
    // 指纹开关未开时也要探测：设置页要能判断「指纹解锁」这一行是否能点。
    _biometricAvailable = await _biometrics.isAvailable();
    // 读取失败（读取失败或记录损坏）时不能当作没开锁：继续上锁，等待重试。
    _locked = enabled || loadFailed;
    _initialized = true;
    await _applySecureFlag();
    notifyListeners();
  }

  /// 读取启动锁记录失败后重试。再次读取成功前始终保持锁定。
  Future<void> retryLoad() async {
    if (!loadFailed) {
      return;
    }
    await _service.load();
    _biometricAvailable = await _biometrics.isAvailable();
    _locked = enabled || loadFailed;
    _initialized = true;
    await _applySecureFlag();
    notifyListeners();
  }

  /// App 进入后台。
  Future<void> onAppPaused() async {
    if (!enabled || _biometricPromptOpen) {
      return;
    }
    if (_autoLockSuppressed) {
      // 解锁后的宽限期里先不锁：这一下可能只是系统弹窗/键盘收起。但要记下
      // 时刻，真切出去再回来时由 [onAppResumed] 补锁。
      _suppressedPauseAt ??= _now();
      return;
    }
    _suppressedPauseAt = null;
    await lock();
  }

  /// App 回到前台。「立即锁定」在 pause 时就已经上锁，这里兜底处理那些没收到
  /// pause 的进程（比如被系统直接冻结后恢复），保证回来后一定先见到锁屏。
  Future<void> onAppResumed() async {
    final pausedAt = _suppressedPauseAt;
    _suppressedPauseAt = null;
    if (!enabled || _biometricPromptOpen) {
      return;
    }
    if (pausedAt != null && _now().difference(pausedAt) > transientFocusLoss) {
      // 宽限期里 pause 过、而且离开的时间超过弹窗抖动的量级：这是一次真实的
      // 切出与返回，回来必须过锁屏，不能因为还在宽限期内就放过去。
      await lock();
      return;
    }
    if (_autoLockSuppressed) {
      return;
    }
    await lock();
  }

  Future<void> lock() async {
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
    final result = await run();
    if (result.success) {
      // 主凭据已经验证通过，这次放行与指纹登记无关；换过指纹只影响快捷入口。
      await _reconcileBiometricEnrollment();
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
    _biometricPromptOpen = true;
    try {
      final outcome = await _biometrics.authenticate(reason: reason);
      if (outcome == BiometricOutcome.success) {
        // 指纹通过只说明「这台设备上登记过的手指按对了」。设备新增/删除了
        // 指纹，或记录已经读不出来，都说明这次验证的依据变了：必须先核验再
        // 放行。先解锁再核验会留下一段「笔记已经可见、锁还判定未解锁」的窗口。
        if (!await _reconcileBiometricEnrollment()) {
          _biometricAvailable = await _biometrics.isAvailable();
          notifyListeners();
          return BiometricOutcome.enrollmentChanged;
        }
        await _markUnlocked();
      }
      return outcome;
    } finally {
      _biometricPromptOpen = false;
    }
  }

  /// 设置 / 更换密码或图案。会清掉指纹开关，需要用户在设置页重新开启。
  Future<void> setCredential({
    required LockMethod method,
    required String secret,
  }) async {
    final enrolled = await _biometrics.enrolledBiometrics();
    await _service.setCredential(
      method: method,
      secret: secret,
      enrolledBiometrics: enrolled,
    );
    _biometricAvailable = await _biometrics.isAvailable();
    notifyListeners();
  }

  /// 开启 / 关闭指纹解锁。开启前调用方应已校验过主凭据。
  Future<bool> setBiometricEnabled(bool enabled) async {
    if (enabled) {
      final available = await _biometrics.isAvailable();
      if (!available) {
        _biometricAvailable = false;
        notifyListeners();
        return false;
      }
      final enrolled = await _biometrics.enrolledBiometrics();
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
  Future<void> disable() async {
    await _service.disable();
    _locked = false;
    notifyListeners();
    await _applySecureFlag();
  }

  /// 重新从存储读取（设置页在本机之外改过记录时用）。
  Future<void> reload() async {
    await _service.load();
    _biometricAvailable = await _biometrics.isAvailable();
    notifyListeners();
  }

  /// 重新探测设备指纹能力（进入「启动锁」设置页时调用）。
  ///
  /// 用户可能刚去系统设置里录了指纹 / 删了指纹，这里只刷新可用性，不改任何记录。
  Future<void> refreshBiometricAvailability() async {
    final available = await _biometrics.isAvailable();
    if (available == _biometricAvailable) {
      return;
    }
    _biometricAvailable = available;
    notifyListeners();
  }

  Future<void> _markUnlocked() async {
    _locked = false;
    _suppressAutoLockUntil = _now().add(unlockGrace);
    _suppressedPauseAt = null;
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
    final current = await _biometrics.enrolledBiometrics();
    if (_service.biometricEnrollmentMatches(current)) {
      return true;
    }
    try {
      await _service.setBiometricEnabled(false);
    } on Object {
      // 开关落盘失败也不能放行：内存里的记录同样已经不再可信。
    }
    _biometricAvailable = await _biometrics.isAvailable();
    notifyListeners();
    return false;
  }

  Future<void> _applySecureFlag() => _secureScreen.setLocked(_locked);
}
