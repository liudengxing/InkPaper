import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/services/app_lock/app_lock_record.dart';
import 'package:inkpaper/services/app_lock/app_lock_service.dart';
import 'package:inkpaper/services/app_lock/app_lock_store.dart';
import 'package:inkpaper/services/app_lock/biometric_auth.dart';
import 'package:inkpaper/services/app_lock/secure_screen.dart';
import 'package:inkpaper/state/app_lock_controller.dart';

class _NoopSecureScreen extends SecureScreen {
  const _NoopSecureScreen();

  @override
  Future<void> setLocked(bool locked) async {}
}

class _FakeBiometrics implements BiometricAuthenticator {
  bool available = true;
  List<String> enrolled = const <String>[];

  @override
  Future<BiometricOutcome> authenticate({required String reason}) async =>
      BiometricOutcome.success;

  @override
  Future<List<String>> enrolledBiometrics() async => enrolled;

  @override
  Future<bool> isAvailable() async => available;
}

void main() {
  late InMemoryAppLockStore store;
  late AppLockService service;
  late _FakeBiometrics biometrics;

  setUp(() async {
    store = InMemoryAppLockStore();
    service = AppLockService(store: store, iterations: 500);
    await service.setCredential(method: LockMethod.pin, secret: '123456');
    biometrics = _FakeBiometrics();
  });

  AppLockController buildController() => AppLockController(
        service: service,
        biometrics: biometrics,
        secureScreen: const _NoopSecureScreen(),
      );

  group('02 空基线不能当作「匹配」', () {
    test('记录里的登记为空时不算匹配', () async {
      expect(
        service.biometricEnrollmentMatches(const <String>[]),
        isFalse,
        reason: '空基线等于「谁都算匹配」，不能再当成通过',
      );
    });

    test('设备读数也为空时不算匹配', () async {
      await service.setBiometricEnabled(
        true,
        enrolledBiometrics: const <String>['fingerprint'],
      );
      expect(service.biometricEnrollmentMatches(const <String>[]), isFalse);
    });

    test('服务层拒绝用空基线开启指纹', () async {
      await expectLater(
        service.setBiometricEnabled(true),
        throwsA(isA<StateError>()),
      );
      expect(service.biometricEnabled, isFalse);
    });

    test('控制器读不到登记时不开启指纹', () async {
      // 设备上明明有指纹，但这一次读取登记失败（返回空）。
      biometrics.enrolled = const <String>[];
      final controller = buildController();
      await controller.initialize();

      final enabled = await controller.setBiometricEnabled(true);
      expect(enabled, isFalse);
      expect(controller.biometricEnabled, isFalse);
      expect(controller.biometricReady, isFalse);
      expect(
        store.record?.enrolledBiometrics,
        isEmpty,
        reason: '没开启就不该留下空基线',
      );
    });

    test('老版本留下的空基线上，指纹通过也要回到主凭据', () async {
      // 模拟旧版本写下的记录：biometric=true，但登记列表是空的。
      store.record = store.record!.copyWith(
        biometric: true,
        enrolledBiometrics: const <String>[],
      );
      biometrics.enrolled = const <String>['fingerprint'];

      // 换一个 service 实例重新读盘，模拟「下次启动」。
      final controller = AppLockController(
        service: AppLockService(store: store, iterations: 500),
        biometrics: biometrics,
        secureScreen: const _NoopSecureScreen(),
      );
      await controller.initialize();
      expect(controller.biometricReady, isTrue);

      final outcome =
          await controller.authenticateWithBiometrics(reason: 'test');
      expect(outcome, BiometricOutcome.enrollmentChanged);
      expect(controller.locked, isTrue, reason: '空基线不代表同一批手指，不能放行');
      expect(controller.biometricEnabled, isFalse);

      // 主凭据仍可用。
      final result = await controller.submitPin('123456');
      expect(result.success, isTrue);
      expect(controller.locked, isFalse);
    });
  });
}
