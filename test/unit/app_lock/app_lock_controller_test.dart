import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/services/app_lock/app_lock_record.dart';
import 'package:inkpaper/services/app_lock/app_lock_service.dart';
import 'package:inkpaper/services/app_lock/app_lock_store.dart';
import 'package:inkpaper/services/app_lock/biometric_auth.dart';
import 'package:inkpaper/services/app_lock/secure_screen.dart';
import 'package:inkpaper/state/app_lock_controller.dart';

/// 纯 Dart 单测里没有原生窗口通道，用一个不摸 MethodChannel 的假实现。
class _NoopSecureScreen extends SecureScreen {
  const _NoopSecureScreen();

  @override
  Future<void> setLocked(bool locked) async {}
}

class _FakeBiometrics implements BiometricAuthenticator {
  bool available = true;
  List<String> enrolled = const ['fingerprint'];
  BiometricOutcome outcome = BiometricOutcome.success;
  int calls = 0;

  @override
  Future<BiometricOutcome> authenticate({required String reason}) async {
    calls++;
    return outcome;
  }

  @override
  Future<List<String>> enrolledBiometrics() async => enrolled;

  @override
  Future<bool> isAvailable() async => available;
}

void main() {
  late InMemoryAppLockStore store;
  late AppLockService service;
  late DateTime now;
  late _FakeBiometrics biometrics;

  setUp(() async {
    store = InMemoryAppLockStore();
    service = AppLockService(store: store, iterations: 500);
    await service.setCredential(method: LockMethod.pin, secret: '123456');
    now = DateTime(2026, 1, 1, 12);
    biometrics = _FakeBiometrics();
  });

  AppLockController buildController() => AppLockController(
        service: service,
        biometrics: biometrics,
        secureScreen: const _NoopSecureScreen(),
        now: () => now,
      );

  test('有锁时启动即锁定，输对密码后解锁', () async {
    final controller = buildController();
    await controller.initialize();
    expect(controller.locked, isTrue);

    final result = await controller.submitPin('123456');
    expect(result.success, isTrue);
    expect(controller.locked, isFalse);
  });

  test('输错密码保持锁定', () async {
    final controller = buildController();
    await controller.initialize();
    final result = await controller.submitPin('000000');
    expect(result.success, isFalse);
    expect(controller.locked, isTrue);
  });

  test('退到后台立即上锁，解锁宽限期内不重复上锁', () async {
    final controller = buildController();
    await controller.initialize();
    await controller.submitPin('123456');
    expect(controller.locked, isFalse);

    // 刚解锁的一瞬间（宽限期内）收到 pause 不上锁。
    now = now.add(const Duration(milliseconds: 500));
    await controller.onAppPaused();
    expect(controller.locked, isFalse);

    // 超过宽限期后再退后台，立刻锁定。
    now = now.add(const Duration(seconds: 5));
    await controller.onAppPaused();
    expect(controller.locked, isTrue);

    // 回前台仍然锁着。
    await controller.onAppResumed();
    expect(controller.locked, isTrue);
  });

  test('指纹通过即解锁；连续失败会返回失败结果', () async {
    await service.setBiometricEnabled(
      true,
      enrolledBiometrics: const ['fingerprint'],
    );
    final controller = buildController();
    await controller.initialize();
    expect(controller.biometricReady, isTrue);

    biometrics.outcome = BiometricOutcome.failed;
    final failed = await controller.authenticateWithBiometrics(
      reason: 'test',
    );
    expect(failed, BiometricOutcome.failed);
    expect(controller.locked, isTrue);

    biometrics.outcome = BiometricOutcome.success;
    final ok = await controller.authenticateWithBiometrics(reason: 'test');
    expect(ok, BiometricOutcome.success);
    expect(controller.locked, isFalse);
  });

  test('换过指纹后不再认为指纹可用', () async {
    await service.setBiometricEnabled(
      true,
      enrolledBiometrics: const ['fingerprint'],
    );
    final controller = buildController();
    await controller.initialize();

    biometrics.enrolled = const ['fingerprint', 'face'];
    await controller.submitPin('123456');
    expect(controller.biometricEnabled, isFalse);
  });

  test('关闭启动锁后不再锁定', () async {
    final controller = buildController();
    await controller.initialize();
    await controller.disable();
    expect(controller.locked, isFalse);
    expect(controller.enabled, isFalse);
    await controller.onAppPaused();
    expect(controller.locked, isFalse);
  });

  test('没有设置凭据时启动不锁定', () async {
    final emptyService = AppLockService(
      store: InMemoryAppLockStore(),
      iterations: 500,
    );
    final controller = AppLockController(
      service: emptyService,
      biometrics: biometrics,
      secureScreen: const _NoopSecureScreen(),
      now: () => now,
    );
    await controller.initialize();
    expect(controller.locked, isFalse);
  });

  test('指纹开关未开时也能探测到设备指纹可用（设置页要能点开指纹）', () async {
    final controller = buildController();
    await controller.initialize();
    // 还没开指纹（biometricEnabled == false），但设备有指纹 → 仍应可用
    expect(controller.biometricEnabled, isFalse);
    expect(controller.biometricAvailable, isTrue);
  });

  test('refreshBiometricAvailability 能发现用户刚录的指纹', () async {
    biometrics.available = false;
    final controller = buildController();
    await controller.initialize();
    expect(controller.biometricAvailable, isFalse);

    // 用户去系统设置里录了指纹
    biometrics.available = true;
    await controller.refreshBiometricAvailability();
    expect(controller.biometricAvailable, isTrue);
  });
}
