import 'dart:async';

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

  /// 验证过程中执行的回调：用来模拟「系统指纹框弹出时 App 被 pause」。
  Future<void> Function()? whilePrompting;

  @override
  Future<BiometricOutcome> authenticate({required String reason}) async {
    calls++;
    final hook = whilePrompting;
    if (hook != null) {
      await hook();
    }
    return outcome;
  }

  @override
  Future<List<String>> enrolledBiometrics() async => enrolled;

  @override
  Future<bool> isAvailable() async => available;
}

/// 让 read() 停在半路，用来观察 initialize() 有没有串行等待。
class _GateStore implements AppLockStore {
  final Completer<AppLockReadResult> readCompleter =
      Completer<AppLockReadResult>();

  @override
  Future<AppLockReadResult> read() => readCompleter.future;

  @override
  Future<void> write(AppLockRecord record) async {}

  @override
  Future<void> clear() async {}
}

/// 让 isAvailable() 停在半路，用来观察它和读记录是否并行。
class _GateBiometrics extends _FakeBiometrics {
  final Completer<bool> availableCompleter = Completer<bool>();
  int availableCalls = 0;

  @override
  Future<bool> isAvailable() {
    availableCalls++;
    return availableCompleter.future;
  }
}

class _ThrowingBiometrics extends _FakeBiometrics {
  @override
  Future<bool> isAvailable() async =>
      throw StateError('platform channel unavailable');
}

class _BrokenEnrollmentBiometrics extends _FakeBiometrics {
  @override
  Future<List<String>> enrolledBiometrics() async =>
      throw StateError('platform channel unavailable');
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

  test('退到后台立即上锁：解锁后 100ms 切出也锁', () async {
    final controller = buildController();
    await controller.initialize();
    await controller.submitPin('123456');
    expect(controller.locked, isFalse);

    // 解锁后 100ms 就切出去：真实离开没有「刚解锁的宽限期」。
    now = now.add(const Duration(milliseconds: 100));
    await controller.onAppPaused();
    expect(
      controller.locked,
      isTrue,
      reason: '设置页写的是「每次退到后台都要重新解锁」，再快也不能放过',
    );

    // 回前台仍然锁着。
    await controller.onAppResumed();
    expect(controller.locked, isTrue);
  });

  test('指纹框开着时真的被切到后台，回来补锁', () async {
    await service.setBiometricEnabled(
      true,
      enrolledBiometrics: const ['fingerprint'],
    );
    final controller = buildController();
    await controller.initialize();
    await controller.submitPin('123456');
    expect(controller.locked, isFalse);

    // 用户在指纹框开着的时候按了 Home：这一下 pause 只能先记下来，
    // 认证随后被系统取消。
    biometrics.outcome = BiometricOutcome.cancelled;
    biometrics.whilePrompting = () async {
      now = now.add(const Duration(milliseconds: 100));
      await controller.onAppPaused();
    };
    final outcome = await controller.authenticateWithBiometrics(reason: 'test');
    expect(outcome, BiometricOutcome.cancelled);
    expect(controller.locked, isFalse, reason: '弹窗自己收起不算离开');

    // 在后台待了 1 秒才回来：这是一次真实离开，必须过锁屏。
    now = now.add(const Duration(seconds: 1));
    await controller.onAppResumed();
    expect(
      controller.locked,
      isTrue,
      reason: '指纹框挡住的 pause 不能被当成抖动放过去',
    );
  });

  test('指纹弹窗短暂停后在 resume 时解锁', () async {
    await service.setBiometricEnabled(
      true,
      enrolledBiometrics: const ['fingerprint'],
    );
    final controller = buildController();
    await controller.initialize();

    // 指纹框触发 pause，成功回调先于 resume 到达。
    biometrics.whilePrompting = () async {
      now = now.add(const Duration(milliseconds: 200));
      await controller.onAppPaused();
    };

    final outcome = await controller.authenticateWithBiometrics(reason: 'test');
    expect(outcome, BiometricOutcome.success);
    expect(controller.locked, isTrue);

    // resume 落在短暂失焦阈值内，应用刚才挂起的验证。
    now = now.add(const Duration(milliseconds: 200));
    await controller.onAppResumed();
    expect(controller.locked, isFalse);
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

  test('指纹通过但登记发生变化时先核验、不解锁', () async {
    await service.setBiometricEnabled(
      true,
      enrolledBiometrics: const ['fingerprint'],
    );
    final controller = buildController();
    await controller.initialize();
    expect(controller.locked, isTrue);

    // 用户去系统设置里新增了一副人脸：指纹本身能通过，但登记已经变了。
    biometrics.enrolled = const ['fingerprint', 'face'];
    final outcome = await controller.authenticateWithBiometrics(reason: 'test');

    expect(outcome, BiometricOutcome.enrollmentChanged);
    expect(
      controller.locked,
      isTrue,
      reason: '登记变化必须在放行前拦下，先解锁再核验会露出笔记',
    );
    expect(controller.biometricEnabled, isFalse);
    expect(controller.biometricReady, isFalse);

    // 主凭据仍能恢复：这次改动不该把用户挡在自己的笔记外面。
    final result = await controller.submitPin('123456');
    expect(result.success, isTrue);
    expect(controller.locked, isFalse);
  });

  test('登记没变时指纹照常解锁', () async {
    await service.setBiometricEnabled(
      true,
      enrolledBiometrics: const ['fingerprint'],
    );
    final controller = buildController();
    await controller.initialize();

    final outcome = await controller.authenticateWithBiometrics(reason: 'test');
    expect(outcome, BiometricOutcome.success);
    expect(controller.locked, isFalse);
    expect(controller.biometricEnabled, isTrue);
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

  test('启动时读取记录与探测指纹并行，不串行互等', () async {
    final gateStore = _GateStore();
    final gateBiometrics = _GateBiometrics();
    final controller = AppLockController(
      service: AppLockService(store: gateStore, iterations: 500),
      biometrics: gateBiometrics,
      secureScreen: const _NoopSecureScreen(),
      now: () => now,
    );

    final init = controller.initialize();
    await Future<void>.delayed(Duration.zero);
    expect(
      gateBiometrics.availableCalls,
      1,
      reason: '安全存储还没读完，就应该已经发起指纹探测',
    );

    gateStore.readCompleter.complete(const AppLockRecordMissing());
    gateBiometrics.availableCompleter.complete(true);
    await init;
    expect(controller.biometricAvailable, isTrue);
    expect(controller.locked, isFalse);
  });

  test('指纹能力探测抛异常时按不可用处理，不卡住启动', () async {
    final controller = AppLockController(
      service: service,
      biometrics: _ThrowingBiometrics(),
      secureScreen: const _NoopSecureScreen(),
      now: () => now,
    );
    await controller.initialize();
    expect(controller.biometricAvailable, isFalse);
    expect(controller.locked, isTrue);

    final result = await controller.submitPin('123456');
    expect(result.success, isTrue);
    expect(controller.locked, isFalse);
  });

  test('冷却中 lockoutRemaining 报告剩余时间，锁屏重建可据此恢复倒计时', () async {
    expect(buildController().lockoutRemaining, Duration.zero);
    for (var i = 0; i < AppLockService.maxAttemptsBeforeCooldown; i++) {
      await service.verifySecret('000000');
    }
    final controller = buildController();
    await controller.initialize();
    expect(controller.locked, isTrue);
    expect(controller.lockoutRemaining, greaterThan(Duration.zero));
    expect(
      controller.lockoutRemaining,
      lessThanOrEqualTo(const Duration(seconds: 30)),
    );
  });

  test('读取指纹登记抛异常时按登记变化处理，先核验、不解锁', () async {
    await service.setBiometricEnabled(
      true,
      enrolledBiometrics: const ['fingerprint'],
    );
    final controller = AppLockController(
      service: service,
      biometrics: _BrokenEnrollmentBiometrics(),
      secureScreen: const _NoopSecureScreen(),
      now: () => now,
    );
    await controller.initialize();
    expect(controller.biometricReady, isTrue);

    final outcome = await controller.authenticateWithBiometrics(reason: 'test');
    expect(outcome, BiometricOutcome.enrollmentChanged);
    expect(controller.locked, isTrue);
    expect(controller.biometricEnabled, isFalse);
  });
}
