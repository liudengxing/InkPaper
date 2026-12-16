/// 启动锁的解锁方式。
enum LockMethod {
  pin,
  pattern;

  static LockMethod fromName(String? value) {
    return switch (value) {
      'pattern' => LockMethod.pattern,
      _ => LockMethod.pin,
    };
  }

  String get storageName => name;
}

/// 启动锁的持久化记录。
///
/// 只存派生结果，不存密码/图案原文；`failedAttempts` 与 `lockedUntilMs` 也放在
/// 这里，保证杀进程重开不能绕过输错冷却。
class AppLockRecord {
  const AppLockRecord({
    required this.enabled,
    required this.method,
    required this.salt,
    required this.hash,
    required this.iterations,
    this.biometric = false,
    this.enrolledBiometrics = const <String>[],
    this.failedAttempts = 0,
    this.lockedUntilMs = 0,
    this.updatedAtMs = 0,
  });

  static const int currentVersion = 1;

  final bool enabled;
  final LockMethod method;

  /// base64 盐。
  final String salt;

  /// base64 PBKDF2 结果。
  final String hash;
  final int iterations;

  /// 是否允许用指纹解锁。只有设置了主凭据才可能为 true。
  final bool biometric;

  /// 开启指纹时设备上已登记的生物识别类型，用于发现「换了指纹」。
  final List<String> enrolledBiometrics;

  final int failedAttempts;
  final int lockedUntilMs;
  final int updatedAtMs;

  bool get hasCredential => salt.isNotEmpty && hash.isNotEmpty;

  bool get isLockedOut => lockedUntilMs > DateTime.now().millisecondsSinceEpoch;

  Duration get lockoutRemaining {
    final remaining = lockedUntilMs - DateTime.now().millisecondsSinceEpoch;
    return remaining <= 0 ? Duration.zero : Duration(milliseconds: remaining);
  }

  AppLockRecord copyWith({
    bool? enabled,
    LockMethod? method,
    String? salt,
    String? hash,
    int? iterations,
    bool? biometric,
    List<String>? enrolledBiometrics,
    int? failedAttempts,
    int? lockedUntilMs,
    int? updatedAtMs,
  }) {
    return AppLockRecord(
      enabled: enabled ?? this.enabled,
      method: method ?? this.method,
      salt: salt ?? this.salt,
      hash: hash ?? this.hash,
      iterations: iterations ?? this.iterations,
      biometric: biometric ?? this.biometric,
      enrolledBiometrics: enrolledBiometrics ?? this.enrolledBiometrics,
      failedAttempts: failedAttempts ?? this.failedAttempts,
      lockedUntilMs: lockedUntilMs ?? this.lockedUntilMs,
      updatedAtMs: updatedAtMs ?? this.updatedAtMs,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'v': currentVersion,
        'enabled': enabled,
        'method': method.storageName,
        'salt': salt,
        'hash': hash,
        'iterations': iterations,
        'biometric': biometric,
        'enrolledBiometrics': enrolledBiometrics,
        'failedAttempts': failedAttempts,
        'lockedUntilMs': lockedUntilMs,
        'updatedAtMs': updatedAtMs,
      };

  static AppLockRecord? fromJson(Map<String, dynamic> json) {
    final salt = json['salt'];
    final hash = json['hash'];
    if (salt is! String || hash is! String || salt.isEmpty || hash.isEmpty) {
      return null;
    }
    final iterations = json['iterations'];
    return AppLockRecord(
      enabled: json['enabled'] == true,
      method: LockMethod.fromName(json['method'] as String?),
      salt: salt,
      hash: hash,
      iterations: iterations is int && iterations > 0 ? iterations : 120000,
      biometric: json['biometric'] == true,
      enrolledBiometrics: (json['enrolledBiometrics'] as List<dynamic>?)
              ?.whereType<String>()
              .toList(growable: false) ??
          const <String>[],
      failedAttempts: (json['failedAttempts'] as num?)?.toInt() ?? 0,
      lockedUntilMs: (json['lockedUntilMs'] as num?)?.toInt() ?? 0,
      updatedAtMs: (json['updatedAtMs'] as num?)?.toInt() ?? 0,
    );
  }
}
