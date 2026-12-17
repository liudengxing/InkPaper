import 'dart:async';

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

/// 把「派生哈希」这一步卡住，精确控制验证何时完成。
class _ControlledService extends AppLockService {
  _ControlledService({required super.store, super.iterations});

  Completer<void> pinGate = Completer<void>();
  Completer<void> patternGate = Completer<void>();
  Completer<void>? settingsGate;

  @override
  Future<LockVerification> verifySecret(String secret) async {
    final gate = settingsGate;
    if (gate != null) {
      await gate.future;
    }
    return super.verifySecret(secret);
  }

  @override
  Future<LockVerification> verifyPin(String pin) async {
    await pinGate.future;
    return super.verifyPin(pin);
  }

  @override
  Future<LockVerification> verifyPattern(List<int> indices) async {
    await patternGate.future;
    return super.verifyPattern(indices);
  }
}

class _ControlledBiometrics implements BiometricAuthenticator {
  bool available = true;
  List<String> enrolled = const ['fingerprint'];
  BiometricOutcome outcome = BiometricOutcome.success;

  /// 模拟系统指纹框：authGate 卡住时弹窗「还没出结果」。
  Completer<void>? authGate;

  /// 模拟「核验登记信息」这一次额外 await 的窗口。
  Completer<void>? enrolledGate;

  @override
  Future<BiometricOutcome> authenticate({required String reason}) async {
    final gate = authGate;
    if (gate != null) {
      await gate.future;
    }
    return outcome;
  }

  @override
  Future<List<String>> enrolledBiometrics() async {
    final gate = enrolledGate;
    if (gate != null) {
      await gate.future;
    }
    return enrolled;
  }

  @override
  Future<bool> isAvailable() async => available;
}

void main() {
  late InMemoryAppLockStore store;
  late _ControlledService service;
  late _ControlledBiometrics biometrics;
  late DateTime now;

  setUp(() async {
    store = InMemoryAppLockStore();
    service = _ControlledService(store: store, iterations: 500);
    await service.setCredential(method: LockMethod.pin, secret: '123456');
    biometrics = _ControlledBiometrics();
    now = DateTime(2026, 1, 1, 12);
  });

  AppLockController buildController() => AppLockController(
        service: service,
        biometrics: biometrics,
        secureScreen: const _NoopSecureScreen(),
        now: () => now,
      );

  Future<AppLockController> lockedController() async {
    final controller = buildController();
    await controller.initialize();
    expect(controller.locked, isTrue);
    return controller;
  }

  Future<AppLockController> unlockedController() async {
    final controller = await lockedController();
    service.pinGate.complete();
    await controller.submitPin('123456');
    expect(controller.locked, isFalse);
    return controller;
  }

  test('关闭启动锁的正确凭据在后台验证完成时作废', () async {
    final controller = await unlockedController();
    final session = controller.settingsSession!;
    service.settingsGate = Completer<void>();
    final pending = controller.verifySettingsCredential(
      '123456',
      session: session,
    );

    await controller.onAppPaused();
    service.settingsGate!.complete();
    final result = await pending;
    expect(result.cancelled, isTrue);
    expect(controller.locked, isTrue);
    expect(store.record?.hasCredential, isTrue);
  });

  test('关闭前即使重新解锁，也不能继续使用旧会话的确认结果', () async {
    final controller = await unlockedController();
    final session = controller.settingsSession!;
    final result = await controller.verifySettingsCredential(
      '123456',
      session: session,
    );
    expect(result.success, isTrue);

    await controller.onAppPaused();
    await controller.onAppResumed();
    await controller.submitPin('123456');
    await controller.disable(session: session);
    expect(controller.enabled, isTrue);
    final restarted = AppLockService(store: store, iterations: 500);
    await restarted.load();
    expect(restarted.isEnabled, isTrue);
  });

  for (final resumeAfter in [
    const Duration(milliseconds: 300),
    const Duration(milliseconds: 600),
  ]) {
    test('开启指纹：回调先到时按恢复时间 $resumeAfter 决定是否保存', () async {
      final controller = await unlockedController();
      biometrics.authGate = Completer<void>();
      final pending = controller.enableBiometrics(
        reason: '开启指纹',
        session: controller.settingsSession!,
      );

      await controller.onAppPaused();
      now = now.add(const Duration(milliseconds: 100));
      biometrics.authGate!.complete();
      await Future<void>.delayed(Duration.zero);

      // 在恢复事件前终止进程，下一次启动仍应读到关闭的开关。
      final restarted = AppLockService(store: store, iterations: 500);
      await restarted.load();
      expect(restarted.biometricEnabled, isFalse);

      now = now.add(resumeAfter - const Duration(milliseconds: 100));
      await controller.onAppResumed();

      final shortPause = resumeAfter <= AppLockController.transientFocusLoss;
      expect(
        await pending,
        shortPause ? BiometricOutcome.success : BiometricOutcome.cancelled,
      );
      expect(controller.locked, !shortPause);
      expect(store.record?.biometric, shortPause);
    });
  }

  test('系统取消开启指纹时不保存开关', () async {
    final controller = await unlockedController();
    biometrics.outcome = BiometricOutcome.cancelled;
    final result = await controller.enableBiometrics(
      reason: '开启指纹',
      session: controller.settingsSession!,
    );

    expect(result, BiometricOutcome.cancelled);
    expect(store.record?.biometric, isFalse);
    expect(controller.locked, isFalse);
  });

  group('P1-D 密码验证期间切后台', () {
    test('正确 PIN 验证过程中切后台：回到前台仍然锁定', () async {
      final controller = await lockedController();

      final pending = controller.submitPin('123456');
      await controller.onAppPaused();
      service.pinGate.complete();
      final result = await pending;

      expect(result.success, isFalse, reason: '过期的验证不能报成功');
      expect(controller.locked, isTrue);

      now = now.add(const Duration(seconds: 10));
      await controller.onAppResumed();
      expect(controller.locked, isTrue, reason: '后台完成的验证不能解锁当前界面');
    });

    test('正确图案验证过程中切后台：回到前台仍然锁定', () async {
      await service.setCredential(
        method: LockMethod.pattern,
        secret: '0-1-2-5',
      );
      final controller = await lockedController();

      final pending = controller.submitPattern(const [0, 1, 2, 5]);
      await controller.onAppPaused();
      service.patternGate.complete();
      final result = await pending;

      expect(result.success, isFalse);
      expect(controller.locked, isTrue);

      now = now.add(const Duration(seconds: 10));
      await controller.onAppResumed();
      expect(controller.locked, isTrue);
    });

    test('切后台后验证才在后台完成，也不能解锁', () async {
      final controller = await lockedController();

      final pending = controller.submitPin('123456');
      await controller.onAppPaused();
      now = now.add(const Duration(seconds: 3));
      // 验证在后台完成：此时根本没有人看得到锁屏。
      service.pinGate.complete();
      await pending;
      expect(controller.locked, isTrue);

      now = now.add(const Duration(seconds: 7));
      await controller.onAppResumed();
      expect(controller.locked, isTrue);
    });

    test('切后台再回到前台之后，旧验证才完成：仍然锁定', () async {
      final controller = await lockedController();

      final pending = controller.submitPin('123456');
      await controller.onAppPaused();
      now = now.add(const Duration(seconds: 5));
      await controller.onAppResumed();
      expect(controller.locked, isTrue);

      service.pinGate.complete();
      final result = await pending;
      expect(result.success, isFalse);
      expect(controller.locked, isTrue, reason: '回前台后完成的旧验证不能解锁');
    });

    test('验证完成与切后台几乎同时发生：以「已进入后台」为准', () async {
      final controller = await lockedController();

      final pending = controller.submitPin('123456');
      // 先让验证把最后一步排进微任务队列，再立刻切后台。
      service.pinGate.complete();
      await controller.onAppPaused();
      await pending;

      expect(controller.locked, isTrue);
    });

    test('连续多次 pause/resume 后旧请求不能解锁', () async {
      final controller = await lockedController();

      final pending = controller.submitPin('123456');
      for (var i = 0; i < 3; i++) {
        await controller.onAppPaused();
        now = now.add(const Duration(seconds: 2));
        await controller.onAppResumed();
      }
      service.pinGate.complete();
      await pending;

      expect(controller.locked, isTrue);
    });

    test('旧请求失效后重新输入正确密码可以正常解锁', () async {
      final controller = await lockedController();

      final stale = controller.submitPin('123456');
      await controller.onAppPaused();
      service.pinGate.complete();
      await stale;
      expect(controller.locked, isTrue);

      now = now.add(const Duration(seconds: 2));
      await controller.onAppResumed();

      // 用户回来重新输入：这次必须能解开。
      service.pinGate = Completer<void>()..complete();
      final fresh = await controller.submitPin('123456');
      expect(fresh.success, isTrue);
      expect(controller.locked, isFalse);
    });

    test('核验指纹登记这一次 await 期间切后台，也不能解锁', () async {
      // 主凭据验证通过后还要 await 一次「读设备登记」，这段窗口同样要判过期。
      final controller = buildController();
      await service.setBiometricEnabled(
        true,
        enrolledBiometrics: const ['fingerprint'],
      );
      await controller.initialize();
      biometrics.enrolled = const ['fingerprint', 'face'];
      biometrics.enrolledGate = Completer<void>();

      final pending = controller.submitPin('123456');
      service.pinGate.complete();
      // 等验证跑到「读登记」那一步。
      await Future<void>.delayed(Duration.zero);
      await controller.onAppPaused();
      biometrics.enrolledGate!.complete();
      final result = await pending;

      expect(result.success, isFalse);
      expect(controller.locked, isTrue);
    });
  });

  group('P1-D 正常路径不受影响', () {
    test('没有切后台时 PIN 解锁照常', () async {
      final controller = await lockedController();
      service.pinGate.complete();
      final result = await controller.submitPin('123456');
      expect(result.success, isTrue);
      expect(controller.locked, isFalse);
    });

    test('没有切后台时图案解锁照常', () async {
      await service.setCredential(
        method: LockMethod.pattern,
        secret: '0-1-2-5',
      );
      final controller = await lockedController();
      service.patternGate.complete();
      final result = await controller.submitPattern(const [0, 1, 2, 5]);
      expect(result.success, isTrue);
      expect(controller.locked, isFalse);
    });

    test('系统指纹弹窗自己造成的失焦仍能完成解锁', () async {
      final controller = await lockedController();
      await controller.setBiometricEnabled(true);
      expect(controller.biometricReady, isTrue);

      biometrics.authGate = Completer<void>();
      final pending = controller.authenticateWithBiometrics(reason: '解锁');
      // 弹窗一出现就 pause，300ms 后回来：属于弹窗抖动，不算离开。
      await controller.onAppPaused();
      now = now.add(const Duration(milliseconds: 300));
      await controller.onAppResumed();
      biometrics.authGate!.complete();

      expect(await pending, BiometricOutcome.success);
      expect(controller.locked, isFalse);
    });

    test('指纹验证期间真实切后台（10 秒），回来必须锁定', () async {
      final controller = await lockedController();
      await controller.setBiometricEnabled(true);

      biometrics.authGate = Completer<void>();
      final pending = controller.authenticateWithBiometrics(reason: '解锁');
      await controller.onAppPaused();
      now = now.add(const Duration(seconds: 10));
      await controller.onAppResumed();
      biometrics.authGate!.complete();

      final outcome = await pending;
      expect(outcome, isNot(BiometricOutcome.success));
      expect(controller.locked, isTrue);
    });

    for (final delayBeforeResult in [
      const Duration(milliseconds: 100),
      const Duration(seconds: 10),
    ]) {
      test('F 指纹回调先到，恢复前一直锁定（结果耗时 $delayBeforeResult）', () async {
        final controller = await lockedController();
        await controller.setBiometricEnabled(true);
        biometrics.authGate = Completer<void>();
        final pending = controller.authenticateWithBiometrics(reason: '解锁');

        await controller.onAppPaused();
        now = now.add(delayBeforeResult);
        biometrics.authGate!.complete();
        expect(
          await pending,
          delayBeforeResult > AppLockController.transientFocusLoss
              ? BiometricOutcome.cancelled
              : BiometricOutcome.success,
        );
        expect(controller.locked, isTrue);

        // 短暂停时回调给出的成功也只是挂起，最终以 resume 时的总时长为准。
        now = now.add(const Duration(seconds: 10));
        await controller.onAppResumed();
        expect(controller.locked, isTrue);
      });
    }

    test('解锁后立刻切后台仍然上锁（原有行为）', () async {
      final controller = await lockedController();
      service.pinGate.complete();
      await controller.submitPin('123456');
      expect(controller.locked, isFalse);

      now = now.add(const Duration(milliseconds: 100));
      await controller.onAppPaused();
      expect(controller.locked, isTrue);
    });
  });
}
