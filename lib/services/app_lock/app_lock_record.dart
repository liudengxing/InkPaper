import 'dart:convert';
import 'dart:typed_data';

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

  /// 严格解析：认不出的写法返回 null（调用方按「记录损坏」处理）。
  static LockMethod? tryParse(String? value) {
    return switch (value) {
      'pin' => LockMethod.pin,
      'pattern' => LockMethod.pattern,
      _ => null,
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

  /// 解析持久化记录。**任何缺字段或类型不符都返回 null**，由调用方按「损坏」
  /// 处理（保持锁定 + 提供重试），绝不退化成「没开锁」。
  ///
  /// 只校验盐和哈希是不够的：`enabled` 缺失时 `json['enabled'] == true` 会静默
  /// 变成 false，控制器于是既不认为已启用、也不认为读取失败，直接把笔记露出来。
  ///
  /// 必需字段（凭证本身）：`v`、`enabled`、`method`、`salt`、`hash`、`iterations`。
  /// 其余是簿记信息，缺失时给默认值——它们不影响「能不能解锁」。
  static AppLockRecord? fromJson(Map<String, dynamic> json) {
    if (json['v'] != currentVersion) {
      return null;
    }
    final enabled = json['enabled'];
    if (enabled is! bool) {
      return null;
    }
    final method = LockMethod.tryParse(json['method'] as String?);
    if (method == null) {
      return null;
    }
    final salt = json['salt'];
    final hash = json['hash'];
    if (salt is! String || hash is! String) {
      return null;
    }
    if (!_isUsableSalt(salt) || !_isUsableHash(hash)) {
      return null;
    }
    final iterations = json['iterations'];
    if (iterations is! int || iterations <= 0 || iterations > _maxIterations) {
      return null;
    }
    final enrolled = json['enrolledBiometrics'];
    final failedAttempts = json['failedAttempts'];
    final lockedUntilMs = json['lockedUntilMs'];
    final updatedAtMs = json['updatedAtMs'];
    return AppLockRecord(
      enabled: enabled,
      method: method,
      salt: salt,
      hash: hash,
      iterations: iterations,
      biometric: json['biometric'] == true,
      enrolledBiometrics: enrolled is List
          ? enrolled.whereType<String>().toList(growable: false)
          : const <String>[],
      failedAttempts:
          failedAttempts is int && failedAttempts >= 0 ? failedAttempts : 0,
      lockedUntilMs:
          lockedUntilMs is int && lockedUntilMs > 0 ? lockedUntilMs : 0,
      updatedAtMs: updatedAtMs is int ? updatedAtMs : 0,
    );
  }

  /// 迭代次数的上限：正常是 12 万，超过一百万只可能是记录被改坏了，
  /// 而按这种次数派生会把解锁流程拖死（等于本机拒绝服务）。
  static const int _maxIterations = 1000000;

  /// 盐至少要能被 base64 解出来、且不是一两个字节的占位。
  static bool _isUsableSalt(String value) {
    final bytes = _tryBase64(value);
    return bytes != null && bytes.length >= _minSaltBytes;
  }

  /// 哈希必须是 base64、且长度正好是 SHA-256 的 32 字节。
  static bool _isUsableHash(String value) {
    final bytes = _tryBase64(value);
    return bytes != null && bytes.length == 32;
  }

  static const int _minSaltBytes = 8;

  static Uint8List? _tryBase64(String value) {
    if (value.isEmpty) {
      return null;
    }
    try {
      return base64Decode(value);
    } on Object {
      return null;
    }
  }
}
