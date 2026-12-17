import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:inkpaper/utils/logger.dart';
import 'package:pointycastle/export.dart';

/// 启动锁的凭据派生。
///
/// 这里只负责「把一个秘密（6 位数字密码 / 九点图案）变成一段不可逆的校验值」：
/// 密码和图案原文永远不会落盘，secure storage 里只有盐和派生结果。校验时用
/// 常量时间比较，避免按字节提前返回带来的时序侧信道。
///
/// 派生参数（PBKDF2-HMAC-SHA256、16 字节随机盐、120000 次迭代）写进记录本身，
/// 将来上调迭代次数时老记录仍按自己的参数校验，不需要强制用户改密码。
class AppLockCrypto {
  AppLockCrypto._();

  /// 默认迭代次数。120000 次在真机上实测要等 1 秒上下，体感太慢；
  /// 降到 30000（约为原来的 1/4 耗时）。防暴力猜的主力是「连错 5 次就冷却」
  /// 的限速，迭代次数只是给离线爆破增加成本，30000 仍远高于早期 1000 次的量级。
  static const int defaultIterations = 30000;

  static const int saltLength = 16;
  static const int keyLength = 32;

  /// Android 原生 PBKDF2 通道，Kotlin 侧见 `AppLockCryptoChannel.kt`。
  static const MethodChannel _nativeChannel =
      MethodChannel('com.didichou.inkpaper/app_lock_crypto');

  static final Random _secureRandom = Random.secure();

  /// 16 字节随机盐（base64 存储）。
  static Uint8List randomSalt() {
    final bytes = Uint8List(saltLength);
    for (var i = 0; i < saltLength; i++) {
      bytes[i] = _secureRandom.nextInt(256);
    }
    return bytes;
  }

  /// PBKDF2-HMAC-SHA256 派生 32 字节校验值。
  static Uint8List derive({
    required String secret,
    required Uint8List salt,
    int iterations = defaultIterations,
  }) {
    if (salt.length < 8) {
      throw ArgumentError.value(salt.length, 'salt', '盐至少 8 字节');
    }
    if (iterations < 1) {
      throw ArgumentError.value(iterations, 'iterations', '迭代次数必须为正');
    }
    final derivator = PBKDF2KeyDerivator(HMac(SHA256Digest(), 64))
      ..init(Pbkdf2Parameters(salt, iterations, keyLength));
    return derivator.process(Uint8List.fromList(utf8.encode(secret)));
  }

  /// 在后台派生，避免 30000 次 HMAC 卡住锁屏的点击反馈。
  ///
  /// Android 上优先走原生 PBKDF2（系统 Conscrypt 的原生实现）：同样 30000 次
  /// 迭代，纯 Dart 要一两百毫秒，原生只要几毫秒。原生通道不可用（单元测试、
  /// 老系统缺算法）时退回后台 isolate 的纯 Dart 实现，两条路径结果一致。
  static Future<Uint8List> deriveAsync({
    required String secret,
    required Uint8List salt,
    int iterations = defaultIterations,
  }) async {
    // 迭代次数太低时（测试）直接同步算，省掉 isolate 往返。
    if (iterations < 1000) {
      return derive(secret: secret, salt: salt, iterations: iterations);
    }
    final native = await _deriveOnPlatform(
      secret: secret,
      salt: salt,
      iterations: iterations,
    );
    if (native != null) {
      return native;
    }
    return compute(
      _deriveInIsolate,
      <String, Object>{
        'secret': secret,
        'salt': salt,
        'iterations': iterations,
      },
    );
  }

  /// 走 Android 原生 PBKDF2；拿不到合法结果就返回 null，让调用方回退到 Dart 实现。
  static Future<Uint8List?> _deriveOnPlatform({
    required String secret,
    required Uint8List salt,
    required int iterations,
  }) async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) {
      return null;
    }
    final watch = Stopwatch()..start();
    try {
      final result = await _nativeChannel.invokeMethod<Uint8List>(
        'derive',
        <String, Object>{
          'secret': secret,
          'salt': salt,
          'iterations': iterations,
          'keyLength': keyLength,
        },
      );
      if (result != null && result.length == keyLength) {
        Log.custom('AppLock').debug(
          'PBKDF2 原生派生 $iterations 次耗时 ${watch.elapsedMilliseconds}ms',
        );
        return result;
      }
      Log.custom('AppLock').warning('PBKDF2 原生派生返回长度不对，回退 Dart isolate');
    } on Object catch (error) {
      // 没有原生实现（单元测试、非 Android 平台）或原生派生失败：静默回退。
      Log.custom('AppLock').warning('PBKDF2 原生派生不可用，回退 Dart isolate: $error');
    }
    return null;
  }

  /// 常量时间比较；长度不同直接返回 false（长度本身不是秘密）。
  static bool constantTimeEquals(List<int> a, List<int> b) {
    if (a.length != b.length) {
      return false;
    }
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a[i] ^ b[i];
    }
    return diff == 0;
  }

  static String encodeBase64(List<int> bytes) => base64Encode(bytes);

  static Uint8List decodeBase64(String value) => base64Decode(value);

  /// 九点图案的连接顺序序列化成 `0-3-6-7`，和数字密码走同一条派生/校验路径。
  static String patternToString(List<int> indices) => indices.join('-');

  /// 把图案序列解析回点位；格式非法返回 null。
  static List<int>? parsePattern(String value) {
    if (value.isEmpty) {
      return null;
    }
    final parts = value.split('-');
    final indices = <int>[];
    for (final part in parts) {
      final index = int.tryParse(part);
      if (index == null || index < 0 || index > 8) {
        return null;
      }
      indices.add(index);
    }
    return indices;
  }
}

Uint8List _deriveInIsolate(Map<String, Object> input) {
  return AppLockCrypto.derive(
    secret: input['secret']! as String,
    salt: input['salt']! as Uint8List,
    iterations: input['iterations']! as int,
  );
}
