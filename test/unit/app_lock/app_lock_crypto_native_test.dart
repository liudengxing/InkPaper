import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/services/app_lock/app_lock_crypto.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('com.didichou.inkpaper/app_lock_crypto');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final salt = Uint8List.fromList(List<int>.generate(16, (i) => i));

  setUp(() {
    messenger.setMockMethodCallHandler(channel, null);
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
  });

  test('迭代次数够高时优先走原生通道，并采用原生的结果', () async {
    const iterations = 1200;
    final expected = AppLockCrypto.derive(
      secret: '123456',
      salt: salt,
      iterations: iterations,
    );
    MethodCall? seen;
    messenger.setMockMethodCallHandler(channel, (call) async {
      seen = call;
      final args = Map<String, Object?>.from(call.arguments as Map);
      return AppLockCrypto.derive(
        secret: args['secret']! as String,
        salt: args['salt']! as Uint8List,
        iterations: args['iterations']! as int,
      );
    });

    final actual = await AppLockCrypto.deriveAsync(
      secret: '123456',
      salt: salt,
      iterations: iterations,
    );

    expect(actual, expected);
    expect(seen?.method, 'derive');
    final args = Map<String, Object?>.from(seen!.arguments as Map);
    expect(args['keyLength'], AppLockCrypto.keyLength);
  });

  test('原生返回长度不对时回退到 Dart 实现', () async {
    const iterations = 1200;
    final expected = AppLockCrypto.derive(
      secret: '123456',
      salt: salt,
      iterations: iterations,
    );
    messenger.setMockMethodCallHandler(channel, (call) async => Uint8List(4));

    final actual = await AppLockCrypto.deriveAsync(
      secret: '123456',
      salt: salt,
      iterations: iterations,
    );

    expect(actual, expected);
  });

  test('原生通道抛异常时回退到 Dart 实现', () async {
    const iterations = 1200;
    final expected = AppLockCrypto.derive(
      secret: '123456',
      salt: salt,
      iterations: iterations,
    );
    messenger.setMockMethodCallHandler(
      channel,
      (call) async => throw PlatformException(code: 'DERIVE_FAILED'),
    );

    final actual = await AppLockCrypto.deriveAsync(
      secret: '123456',
      salt: salt,
      iterations: iterations,
    );

    expect(actual, expected);
  });

  test('迭代次数低（测试用的参数）时不走原生通道', () async {
    var called = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      called++;
      return Uint8List(AppLockCrypto.keyLength);
    });

    final actual = await AppLockCrypto.deriveAsync(
      secret: '123456',
      salt: salt,
      iterations: 200,
    );

    expect(called, 0);
    expect(
      actual,
      AppLockCrypto.derive(secret: '123456', salt: salt, iterations: 200),
    );
  });
}
