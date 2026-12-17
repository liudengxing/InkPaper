import 'dart:math' as math;

import 'package:inkpaper/services/app_lock/app_lock_crypto.dart';
import 'package:inkpaper/services/app_lock/app_lock_record.dart';
import 'package:inkpaper/services/app_lock/app_lock_store.dart';
import 'package:inkpaper/utils/logger.dart';

/// 读取启动锁记录失败的种类。
enum AppLockLoadFailure {
  /// 存储读取失败（安全存储抛错等）。
  unavailable,

  /// 记录存在但解析不出来（数据损坏）。
  corrupt,
}

/// 一次凭据校验的结果。
class LockVerification {
  const LockVerification({
    required this.success,
    required this.failedAttempts,
    required this.lockout,
    this.configured = true,
    this.cancelled = false,
  });

  const LockVerification.notConfigured()
      : success = true,
        failedAttempts = 0,
        lockout = Duration.zero,
        configured = false,
        cancelled = false;

  /// 凭据其实是对的，但这期间 App 进过后台：这次解锁作废。
  const LockVerification.cancelled()
      : success = false,
        failedAttempts = 0,
        lockout = Duration.zero,
        configured = true,
        cancelled = true;

  final bool success;

  /// 连续失败次数（成功后清零，触发冷却后继续累加）。
  final int failedAttempts;

  /// 还需要等待多久才能再试；为零表示现在可以输入。
  final Duration lockout;

  final bool configured;

  /// 凭据校验通过，却因为它跨越了一次「真实离开」而被丢弃。
  ///
  /// UI 必须把它和「密码错了」区分开：不报错、不抖、不累计冷却，只是把输入框
  /// 清空等用户重新输入。
  final bool cancelled;

  bool get isLockedOut => lockout > Duration.zero;

  /// 距离触发冷却还剩几次机会。
  int get attemptsLeftBeforeCooldown => math.max(
        0,
        AppLockService.maxAttemptsBeforeCooldown - failedAttempts,
      );
}

/// 启动锁的核心逻辑：凭据设置、校验、连续失败冷却、指纹开关。
///
/// 这一层不碰 UI 和生命周期，方便单测；锁屏与门禁由 AppLockController 驱动。
class AppLockService {
  AppLockService({
    AppLockStore? store,
    int iterations = AppLockCrypto.defaultIterations,
  })  : _store = store ?? SecureAppLockStore(),
        _iterations = iterations;

  /// 连续失败到这个次数后开始冷却。
  static const int maxAttemptsBeforeCooldown = 5;

  /// 冷却梯度：第 5 次失败 30 秒，之后逐级加长，封顶 15 分钟。
  static const List<Duration> cooldownSteps = <Duration>[
    Duration(seconds: 30),
    Duration(minutes: 1),
    Duration(minutes: 2),
    Duration(minutes: 5),
    Duration(minutes: 15),
  ];

  static const int pinLength = 6;

  /// 九点图案至少连接 4 个点（与 Android 系统图案锁一致）。
  static const int minPatternPoints = 4;

  final AppLockStore _store;
  final int _iterations;

  AppLockRecord? _record;
  bool _loaded = false;
  Future<AppLockRecord?>? _loading;
  AppLockLoadFailure? _loadFailure;

  /// 当前记录（未加载时为 null）。
  AppLockRecord? get record => _record;

  /// 读取启动锁记录是否失败。失败时 [isEnabled] 为 false，但调用方不能把它
  /// 当成「没有开锁」——必须继续上锁并允许重试。
  bool get loadFailed => _loadFailure != null;

  AppLockLoadFailure? get loadFailure => _loadFailure;

  bool get isEnabled {
    final record = _record;
    return record != null && record.enabled && record.hasCredential;
  }

  LockMethod get method => _record?.method ?? LockMethod.pin;

  bool get biometricEnabled => isEnabled && (_record?.biometric ?? false);

  int get iterations => _record?.iterations ?? _iterations;

  /// 当前记录离可以再次尝试验证还要等多久；没有冷却时为零。
  ///
  /// 锁屏重新挂载（从后台回来、页面重建）时用它在第一时间恢复倒计时，
  /// 不然键盘看着能用，输完六位才被告知还要等。
  Duration get lockoutRemaining {
    final record = _record;
    if (record == null || !record.enabled || !record.hasCredential) {
      return Duration.zero;
    }
    return record.lockoutRemaining;
  }

  /// 读一次记录并缓存。并发调用共用同一个 Future。
  Future<AppLockRecord?> load() {
    if (_loaded) {
      return Future<AppLockRecord?>.value(_record);
    }
    return _loading ??= _load();
  }

  Future<AppLockRecord?> _load() async {
    try {
      final result = await _store.read();
      switch (result) {
        case AppLockRecordFound(:final record):
          _record = record;
          _loadFailure = null;
          _loaded = true;
        case AppLockRecordMissing():
          _record = null;
          _loadFailure = null;
          _loaded = true;
        case AppLockRecordCorrupt():
          _record = null;
          _loadFailure = AppLockLoadFailure.corrupt;
        case AppLockReadFailed():
          _record = null;
          _loadFailure = AppLockLoadFailure.unavailable;
      }
    } finally {
      _loading = null;
    }
    return _record;
  }

  /// 设置（或更换）密码/图案。成功后立即生效，失败计数清零。
  Future<void> setCredential({
    required LockMethod method,
    required String secret,
    List<String> enrolledBiometrics = const <String>[],
  }) async {
    if (!isValidSecret(method, secret)) {
      throw ArgumentError('凭据格式不合法');
    }
    final salt = AppLockCrypto.randomSalt();
    final hash = await AppLockCrypto.deriveAsync(
      secret: secret,
      salt: salt,
      iterations: _iterations,
    );
    final next = AppLockRecord(
      enabled: true,
      method: method,
      salt: AppLockCrypto.encodeBase64(salt),
      hash: AppLockCrypto.encodeBase64(hash),
      iterations: _iterations,
      // 换密码时不自动继承指纹开关：旧指纹授权可能是在旧密码下给出的，
      // 让用户在设置页重新显式开启一次更稳妥。
      enrolledBiometrics: enrolledBiometrics,
      updatedAtMs: DateTime.now().millisecondsSinceEpoch,
    );
    await _persist(next);
  }

  /// 关闭启动锁并抹掉凭据。
  Future<void> disable() async {
    await _store.clear();
    _record = null;
    _loaded = true;
  }

  /// 开关指纹解锁。开启时必须已经有主凭据。
  Future<void> setBiometricEnabled(
    bool enabled, {
    List<String> enrolledBiometrics = const <String>[],
  }) async {
    final current = _record;
    if (current == null || !current.enabled || !current.hasCredential) {
      throw StateError('还没有设置密码或图案');
    }
    if (enabled && enrolledBiometrics.isEmpty) {
      // 空基线会被 [biometricEnrollmentMatches] 当成「任何一按都匹配」，
      // 等于把指纹解锁变成免验证入口。读不到登记就宁可不开。
      throw StateError('没有读到设备上已登记的生物识别信息');
    }
    final next = current.copyWith(
      biometric: enabled,
      enrolledBiometrics: enabled ? enrolledBiometrics : const <String>[],
      updatedAtMs: DateTime.now().millisecondsSinceEpoch,
    );
    await _persist(next);
  }

  /// 校验数字密码。
  Future<LockVerification> verifyPin(String pin) => verifySecret(pin);

  /// 校验九点图案。
  Future<LockVerification> verifyPattern(List<int> indices) {
    if (indices.length < minPatternPoints || indices.length > 9) {
      return Future<LockVerification>.value(
        const LockVerification(
          success: false,
          failedAttempts: 0,
          lockout: Duration.zero,
        ),
      );
    }
    return verifySecret(AppLockCrypto.patternToString(indices));
  }

  /// 校验任意凭据。负责冷却判定、失败计数和落盘。
  Future<LockVerification> verifySecret(String secret) async {
    await load();
    if (loadFailed) {
      // 读取失败不等于没设锁：不能返回 notConfigured（success=true）。
      return const LockVerification(
        success: false,
        failedAttempts: 0,
        lockout: Duration.zero,
      );
    }
    final current = _record;
    if (current == null || !current.enabled || !current.hasCredential) {
      return const LockVerification.notConfigured();
    }

    // 冷却期内不计算哈希：既省电，也让「每秒重试一次」没有意义。
    if (current.isLockedOut) {
      return LockVerification(
        success: false,
        failedAttempts: current.failedAttempts,
        lockout: current.lockoutRemaining,
      );
    }

    final salt = AppLockCrypto.decodeBase64(current.salt);
    final expected = AppLockCrypto.decodeBase64(current.hash);
    final actual = await AppLockCrypto.deriveAsync(
      secret: secret,
      salt: salt,
      iterations: current.iterations,
    );

    if (AppLockCrypto.constantTimeEquals(actual, expected)) {
      // 已存在的记录可能还是旧的高迭代次数（比如 120000，解锁要等 1 秒）。
      // 这次校验成功、手里正好有明文，就顺手用新的默认次数量新派生一份并落盘，
      // 下一次解锁就快了。不改密码本身。
      var upgraded = current;
      var didUpgrade = false;
      if (current.iterations != _iterations) {
        final newSalt = AppLockCrypto.randomSalt();
        final newHash = await AppLockCrypto.deriveAsync(
          secret: secret,
          salt: newSalt,
          iterations: _iterations,
        );
        upgraded = current.copyWith(
          salt: AppLockCrypto.encodeBase64(newSalt),
          hash: AppLockCrypto.encodeBase64(newHash),
          iterations: _iterations,
        );
        didUpgrade = true;
      }
      if (upgraded.failedAttempts != 0 ||
          upgraded.lockedUntilMs != 0 ||
          didUpgrade) {
        final reset = upgraded.copyWith(
          failedAttempts: 0,
          lockedUntilMs: 0,
          updatedAtMs: DateTime.now().millisecondsSinceEpoch,
        );
        try {
          await _persist(reset);
        } on Object catch (error) {
          // 清零失败次数只是顺手的维护：密码已经校验通过，不能因为这次写入
          // 失败把用户卡在「正在验证…」里。
          Log.custom('AppLock').error('清零启动锁失败次数失败', error: error);
        }
      }
      return const LockVerification(
        success: true,
        failedAttempts: 0,
        lockout: Duration.zero,
      );
    }

    final failedAttempts = current.failedAttempts + 1;
    final cooldown = _cooldownFor(failedAttempts);
    final next = current.copyWith(
      failedAttempts: failedAttempts,
      lockedUntilMs: cooldown == Duration.zero
          ? 0
          : DateTime.now().add(cooldown).millisecondsSinceEpoch,
      updatedAtMs: DateTime.now().millisecondsSinceEpoch,
    );
    _record = next;
    _safeWrite(next);
    return LockVerification(
      success: false,
      failedAttempts: failedAttempts,
      lockout: cooldown,
    );
  }

  /// 记录里的生物识别集合是否仍与设备当前登记的一致。
  ///
  /// 用户新增或删除了指纹时，旧记录视为失效：要求重新输入主凭据，并在解锁后
  /// 由设置页确认是否继续使用指纹。
  bool biometricEnrollmentMatches(List<String> current) {
    final recorded = _record?.enrolledBiometrics ?? const <String>[];
    if (recorded.isEmpty || current.isEmpty) {
      // 基线或本次读数为空：没有任何证据说明「还是同一批手指」。空基线尤其不能
      // 当作匹配——老版本允许开指纹时把空集合存下来，那样任何指纹都算通过。
      return false;
    }
    final a = recorded.toSet();
    final b = current.toSet();
    return a.length == b.length && a.containsAll(b);
  }

  static Duration _cooldownFor(int failedAttempts) {
    if (failedAttempts < maxAttemptsBeforeCooldown) {
      return Duration.zero;
    }
    final index = math.min(
      failedAttempts - maxAttemptsBeforeCooldown,
      cooldownSteps.length - 1,
    );
    return cooldownSteps[index];
  }

  static bool isValidSecret(LockMethod method, String secret) {
    switch (method) {
      case LockMethod.pin:
        return RegExp(r'^\d{6}$').hasMatch(secret);
      case LockMethod.pattern:
        final indices = AppLockCrypto.parsePattern(secret);
        if (indices == null) {
          return false;
        }
        if (indices.length < minPatternPoints || indices.length > 9) {
          return false;
        }
        return indices.toSet().length == indices.length;
    }
  }

  Future<void> _persist(AppLockRecord next) async {
    try {
      await _store.write(next);
    } on Object catch (error) {
      Log.custom('AppLock').error('保存启动锁记录失败', error: error);
      rethrow;
    }
    // 只有持久化成功才替换内存记录：写失败时内存与磁盘保持一致（还是旧记录）。
    _record = next;
    _loaded = true;
    _loadFailure = null;
  }

  /// 失败计数属于「尽力而为」的写入：写不进去也不能让校验流程崩掉。
  void _safeWrite(AppLockRecord next) {
    _store.write(next).catchError((Object error) {
      Log.custom('AppLock').error('保存启动锁失败计数失败', error: error);
    });
  }
}
