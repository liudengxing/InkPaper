import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/services/app_lock/app_lock_crypto.dart';

void main() {
  final salt = Uint8List.fromList(List<int>.generate(16, (i) => i));

  group('AppLockCrypto', () {
    test('同样的秘密与盐派生出同样的结果', () {
      final a = AppLockCrypto.derive(
        secret: '123456',
        salt: salt,
        iterations: 200,
      );
      final b = AppLockCrypto.derive(
        secret: '123456',
        salt: salt,
        iterations: 200,
      );
      expect(a, b);
      expect(a.length, AppLockCrypto.keyLength);
    });

    test('不同秘密 / 不同盐 / 不同迭代次数都会改变结果', () {
      final base = AppLockCrypto.derive(
        secret: '123456',
        salt: salt,
        iterations: 200,
      );
      final otherSecret = AppLockCrypto.derive(
        secret: '123457',
        salt: salt,
        iterations: 200,
      );
      final otherSalt = AppLockCrypto.derive(
        secret: '123456',
        salt: Uint8List.fromList(List<int>.generate(16, (i) => i + 1)),
        iterations: 200,
      );
      final otherIterations = AppLockCrypto.derive(
        secret: '123456',
        salt: salt,
        iterations: 400,
      );
      expect(base, isNot(otherSecret));
      expect(base, isNot(otherSalt));
      expect(base, isNot(otherIterations));
    });

    test('随机盐每次都不一样且长度固定', () {
      final a = AppLockCrypto.randomSalt();
      final b = AppLockCrypto.randomSalt();
      expect(a.length, AppLockCrypto.saltLength);
      expect(a, isNot(b));
    });

    test('常量时间比较只认完全相同的字节', () {
      final a = Uint8List.fromList([1, 2, 3, 4]);
      expect(
        AppLockCrypto.constantTimeEquals(a, Uint8List.fromList(a)),
        isTrue,
      );
      expect(
        AppLockCrypto.constantTimeEquals(a, Uint8List.fromList([1, 2, 3, 5])),
        isFalse,
      );
      expect(
        AppLockCrypto.constantTimeEquals(a, Uint8List.fromList([1, 2, 3])),
        isFalse,
      );
    });

    test('盐太短或迭代次数非法会被拒绝', () {
      expect(
        () => AppLockCrypto.derive(
          secret: '123456',
          salt: Uint8List(4),
          iterations: 100,
        ),
        throwsArgumentError,
      );
      expect(
        () => AppLockCrypto.derive(
          secret: '123456',
          salt: salt,
          iterations: 0,
        ),
        throwsArgumentError,
      );
    });

    test('图案序列化可往返，非法格式返回 null', () {
      const indices = [0, 1, 2, 5, 8];
      final encoded = AppLockCrypto.patternToString(indices);
      expect(encoded, '0-1-2-5-8');
      expect(AppLockCrypto.parsePattern(encoded), indices);
      expect(AppLockCrypto.parsePattern(''), isNull);
      expect(AppLockCrypto.parsePattern('0-9'), isNull);
      expect(AppLockCrypto.parsePattern('a-b'), isNull);
    });

    test('base64 编解码可往返', () {
      final bytes = AppLockCrypto.randomSalt();
      final encoded = AppLockCrypto.encodeBase64(bytes);
      expect(AppLockCrypto.decodeBase64(encoded), bytes);
    });
  });
}
