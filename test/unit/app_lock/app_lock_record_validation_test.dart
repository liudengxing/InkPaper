import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/services/app_lock/app_lock_record.dart';
import 'package:inkpaper/services/app_lock/app_lock_service.dart';
import 'package:inkpaper/services/app_lock/app_lock_store.dart';
import 'package:inkpaper/services/app_lock/biometric_auth.dart';
import 'package:inkpaper/services/app_lock/secure_screen.dart';
import 'package:inkpaper/state/app_lock_controller.dart';

/// 纯 Dart 单测里没有原生窗口通道。
class _NoopSecureScreen extends SecureScreen {
  const _NoopSecureScreen();

  @override
  Future<void> setLocked(bool locked) async {}
}

class _FakeBiometrics implements BiometricAuthenticator {
  @override
  Future<BiometricOutcome> authenticate({required String reason}) async =>
      BiometricOutcome.success;

  @override
  Future<List<String>> enrolledBiometrics() async => const ['fingerprint'];

  @override
  Future<bool> isAvailable() async => true;
}

/// 32 字节哈希 / 16 字节盐的 base64，只求结构合法。
final String _hash32 = base64Encode(List<int>.filled(32, 7));
final String _salt16 = base64Encode(List<int>.filled(16, 3));

/// 一份字段齐全、结构合法的记录。
Map<String, dynamic> _validJson() => <String, dynamic>{
      'v': AppLockRecord.currentVersion,
      'enabled': true,
      'method': LockMethod.pin.storageName,
      'salt': _salt16,
      'hash': _hash32,
      'iterations': 500,
      'biometric': false,
      'enrolledBiometrics': <String>[],
      'failedAttempts': 0,
      'lockedUntilMs': 0,
      'updatedAtMs': 0,
    };

AppLockController _controllerFor(AppLockService service) => AppLockController(
      service: service,
      biometrics: _FakeBiometrics(),
      secureScreen: const _NoopSecureScreen(),
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('01/A 记录解析：缺字段或类型不符一律当作损坏', () {
    test('结构合法的记录能解析出来', () {
      final record = AppLockRecord.fromJson(_validJson());
      expect(record, isNotNull);
      expect(record!.enabled, isTrue);
      expect(record.method, LockMethod.pin);
      expect(record.hasCredential, isTrue);
    });

    test('缺 enabled → 解析失败（不能退化成「没开锁」）', () {
      final json = _validJson()..remove('enabled');
      expect(AppLockRecord.fromJson(json), isNull);
    });

    test('enabled 类型不对 → 解析失败', () {
      final json = _validJson()..['enabled'] = 'true';
      expect(AppLockRecord.fromJson(json), isNull);
    });

    test('版本号缺失或不认识 → 解析失败', () {
      expect(AppLockRecord.fromJson(_validJson()..remove('v')), isNull);
      expect(AppLockRecord.fromJson(_validJson()..['v'] = 99), isNull);
    });

    test('解锁方式缺失或不是 pin/pattern → 解析失败', () {
      expect(AppLockRecord.fromJson(_validJson()..remove('method')), isNull);
      expect(AppLockRecord.fromJson(_validJson()..['method'] = 'face'), isNull);
    });

    test('迭代次数缺失 / 非正 / 大到离谱 → 解析失败', () {
      expect(
        AppLockRecord.fromJson(_validJson()..remove('iterations')),
        isNull,
      );
      expect(AppLockRecord.fromJson(_validJson()..['iterations'] = 0), isNull);
      expect(
        AppLockRecord.fromJson(_validJson()..['iterations'] = 999999999),
        isNull,
        reason: '按这种次数派生等于让本机解锁时卡死',
      );
    });

    test('盐或哈希不是合法的 base64 / 长度不对 → 解析失败', () {
      expect(AppLockRecord.fromJson(_validJson()..['salt'] = ''), isNull);
      expect(AppLockRecord.fromJson(_validJson()..['salt'] = 'xx'), isNull);
      expect(AppLockRecord.fromJson(_validJson()..['hash'] = 'xx'), isNull);
      expect(
        AppLockRecord.fromJson(
          _validJson()..['hash'] = base64Encode([1, 2, 3]),
        ),
        isNull,
        reason: '哈希不是 32 字节说明记录被动过',
      );
    });

    test('簿记字段缺失时给默认值，不影响凭证解析', () {
      final json = _validJson()
        ..remove('biometric')
        ..remove('enrolledBiometrics')
        ..remove('failedAttempts')
        ..remove('lockedUntilMs')
        ..remove('updatedAtMs');
      final record = AppLockRecord.fromJson(json);
      expect(record, isNotNull);
      expect(record!.biometric, isFalse);
      expect(record.enrolledBiometrics, isEmpty);
      expect(record.failedAttempts, 0);
    });

    test('空字符串存储不是「没有记录」', () async {
      FlutterSecureStorage.setMockInitialValues(<String, String>{
        SecureAppLockStore.storageKey: '   ',
      });
      final result = await SecureAppLockStore().read();
      expect(result, isA<AppLockRecordCorrupt>());
    });
  });

  group('01/A 端到端：损坏记录保持锁定', () {
    setUp(() {
      FlutterSecureStorage.setMockInitialValues(<String, String>{});
    });

    test('缺 enabled 的记录（盐哈希都有效）也必须锁住', () async {
      FlutterSecureStorage.setMockInitialValues(<String, String>{
        SecureAppLockStore.storageKey:
            jsonEncode(_validJson()..remove('enabled')),
      });

      final service =
          AppLockService(store: SecureAppLockStore(), iterations: 500);
      final controller = _controllerFor(service);
      await controller.initialize();

      expect(
        controller.locked,
        isTrue,
        reason: '读不懂的记录不能当成「没开锁」，否则笔记直接露出来',
      );
      expect(controller.loadFailed, isTrue);
      expect(controller.loadFailure, AppLockLoadFailure.corrupt);

      // 就算用户输对了密码，损坏记录也不能放行：先重试读取，再谈解锁。
      final result = await controller.submitPin('123456');
      expect(result.success, isFalse);
      expect(controller.locked, isTrue);
    });

    test('合法记录仍然正常锁定、正确密码能解开', () async {
      final service =
          AppLockService(store: SecureAppLockStore(), iterations: 500);
      await service.setCredential(method: LockMethod.pin, secret: '123456');

      final controller = _controllerFor(
        AppLockService(store: SecureAppLockStore(), iterations: 500),
      );
      await controller.initialize();
      expect(controller.locked, isTrue);
      expect(controller.loadFailed, isFalse);

      final result = await controller.submitPin('123456');
      expect(result.success, isTrue);
      expect(controller.locked, isFalse);
    });

    test('全新安装没有记录时直接进入（不误锁）', () async {
      final controller = _controllerFor(
        AppLockService(store: SecureAppLockStore(), iterations: 500),
      );
      await controller.initialize();
      expect(controller.locked, isFalse);
      expect(controller.loadFailed, isFalse);
    });

    test('正常关闭启动锁之后不再锁（记录被删除）', () async {
      final service =
          AppLockService(store: SecureAppLockStore(), iterations: 500);
      await service.setCredential(method: LockMethod.pin, secret: '654321');
      await service.disable();

      final controller = _controllerFor(
        AppLockService(store: SecureAppLockStore(), iterations: 500),
      );
      await controller.initialize();
      expect(controller.locked, isFalse);
      expect(controller.loadFailed, isFalse);
    });
  });
}
