import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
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

  /// 在后台 isolate 里派生，避免 120k 次 HMAC 卡住锁屏的点击反馈。
  static Future<Uint8List> deriveAsync({
    required String secret,
    required Uint8List salt,
    int iterations = defaultIterations,
  }) async {
    // 迭代次数太低时（测试）直接同步算，省掉 isolate 往返。
    if (iterations < 1000) {
      return derive(secret: secret, salt: salt, iterations: iterations);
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
