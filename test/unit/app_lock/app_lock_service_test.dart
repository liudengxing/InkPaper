import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/services/app_lock/app_lock_record.dart';
import 'package:inkpaper/services/app_lock/app_lock_service.dart';
import 'package:inkpaper/services/app_lock/app_lock_store.dart';

void main() {
  late InMemoryAppLockStore store;
  late AppLockService service;

  setUp(() {
    store = InMemoryAppLockStore();
    // 迭代次数调低：测试只验流程，不验算力。
    service = AppLockService(store: store, iterations: 500);
  });

  group('凭据规则', () {
    test('密码必须是 6 位纯数字', () {
      expect(AppLockService.isValidSecret(LockMethod.pin, '123456'), isTrue);
      expect(AppLockService.isValidSecret(LockMethod.pin, '12345'), isFalse);
      expect(AppLockService.isValidSecret(LockMethod.pin, '1234567'), isFalse);
      expect(AppLockService.isValidSecret(LockMethod.pin, '12345a'), isFalse);
      expect(AppLockService.isValidSecret(LockMethod.pin, ' 123456'), isFalse);
    });

    test('图案至少 4 点、最多 9 点且不能重复', () {
      expect(
        AppLockService.isValidSecret(LockMethod.pattern, '0-1-2-4'),
        isTrue,
      );
      expect(
        AppLockService.isValidSecret(LockMethod.pattern, '0-1-2'),
        isFalse,
      );
      expect(
        AppLockService.isValidSecret(LockMethod.pattern, '0-1-1-2'),
        isFalse,
      );
      expect(AppLockService.isValidSecret(LockMethod.pattern, '0-9'), isFalse);
    });

    test('设置凭据后立即生效，且不存明文', () async {
      await service.setCredential(method: LockMethod.pin, secret: '123456');
      expect(service.isEnabled, isTrue);
      expect(service.method, LockMethod.pin);
      expect(store.record?.hash, isNotEmpty);
      expect(store.record?.hash, isNot(contains('123456')));
      expect(store.record?.salt, isNotEmpty);
    });
  });

  group('校验', () {
    test('未设置凭据时视为无需解锁', () async {
      final result = await service.verifyPin('123456');
      expect(result.success, isTrue);
      expect(result.configured, isFalse);
    });

    test('正确密码通过并清零失败计数', () async {
      await service.setCredential(method: LockMethod.pin, secret: '123456');
      await service.verifyPin('000000');
      final ok = await service.verifyPin('123456');
      expect(ok.success, isTrue);
      expect(ok.failedAttempts, 0);
    });

    test('图案按顺序校验，顺序不同视为错误', () async {
      await service.setCredential(
        method: LockMethod.pattern,
        secret: '0-1-2-5',
      );
      expect((await service.verifyPattern([0, 1, 2, 5])).success, isTrue);
      expect((await service.verifyPattern([0, 1, 5, 2])).success, isFalse);
    });

    test('连续输错 5 次开始冷却，冷却期内正确密码也不放行', () async {
      await service.setCredential(method: LockMethod.pin, secret: '123456');
      LockVerification? last;
      for (var i = 1; i <= 5; i++) {
        last = await service.verifyPin('000000');
        expect(last.success, isFalse);
        expect(last.failedAttempts, i);
      }
      expect(last!.isLockedOut, isTrue);
      expect(last.lockout.inSeconds, greaterThanOrEqualTo(29));
      expect(last.attemptsLeftBeforeCooldown, 0);

      final duringCooldown = await service.verifyPin('123456');
      expect(duringCooldown.success, isFalse);
      expect(duringCooldown.isLockedOut, isTrue);

      await service.pendingStorageWrites;
      final revived = AppLockService(store: store, iterations: 500);
      final afterRestart = await revived.verifyPin('123456');
      expect(afterRestart.success, isFalse);
      expect(afterRestart.isLockedOut, isTrue);
      expect(afterRestart.failedAttempts, 5);
    });

    test('冷却到期后可以正常解锁，并把计数清零', () async {
      await service.setCredential(method: LockMethod.pin, secret: '123456');
      for (var i = 0; i < 5; i++) {
        await service.verifyPin('000000');
      }
      await service.pendingStorageWrites;
      final record = store.record!;
      store.record = record.copyWith(
        lockedUntilMs: DateTime.now().millisecondsSinceEpoch - 1000,
      );

      final revived = AppLockService(store: store, iterations: 500);
      final ok = await revived.verifyPin('123456');
      expect(ok.success, isTrue);
      await revived.pendingStorageWrites;
      expect(store.record?.failedAttempts, 0);
      expect(store.record?.lockedUntilMs, 0);
    });

    test('第 6 次失败进入更长的冷却', () async {
      await service.setCredential(method: LockMethod.pin, secret: '123456');
      for (var i = 0; i < 5; i++) {
        await service.verifyPin('000000');
      }
      await service.pendingStorageWrites;
      final record = store.record!;
      store.record = record.copyWith(
        lockedUntilMs: DateTime.now().millisecondsSinceEpoch - 1000,
      );
      final revived = AppLockService(store: store, iterations: 500);
      final result = await revived.verifyPin('000000');
      expect(result.success, isFalse);
      expect(result.failedAttempts, 6);
      expect(result.lockout.inSeconds, greaterThanOrEqualTo(59));
      await revived.pendingStorageWrites;
      expect(store.record?.failedAttempts, 6);
    });
  });

  group('指纹开关', () {
    test('开启指纹需要先有主凭据', () async {
      expect(
        () => service.setBiometricEnabled(true),
        throwsA(isA<StateError>()),
      );
    });

    test('开启后记录已登记的生物识别，换指纹即不再匹配', () async {
      await service.setCredential(method: LockMethod.pin, secret: '123456');
      await service.setBiometricEnabled(
        true,
        enrolledBiometrics: const ['fingerprint'],
      );
      expect(service.biometricEnabled, isTrue);
      expect(service.biometricEnrollmentMatches(['fingerprint']), isTrue);
      expect(
        service.biometricEnrollmentMatches(['fingerprint', 'face']),
        isFalse,
      );
      expect(service.biometricEnrollmentMatches(['face']), isFalse);
    });

    test('更换主凭据会关掉指纹', () async {
      await service.setCredential(method: LockMethod.pin, secret: '123456');
      await service.setBiometricEnabled(
        true,
        enrolledBiometrics: const ['fingerprint'],
      );
      await service.setCredential(
        method: LockMethod.pattern,
        secret: '0-1-2-3',
      );
      expect(service.biometricEnabled, isFalse);
      expect(service.method, LockMethod.pattern);
    });

    test('关闭启动锁会删掉整条记录', () async {
      await service.setCredential(method: LockMethod.pin, secret: '123456');
      await service.disable();
      expect(service.isEnabled, isFalse);
      expect(store.record, isNull);
    });
  });

  group('迭代次数升级', () {
    test('旧记录用旧迭代次数校验成功后，会按新的默认次数重新派生一次', () async {
      final oldService = AppLockService(store: store, iterations: 5000);
      await oldService.setCredential(method: LockMethod.pin, secret: '123456');
      expect(store.record!.iterations, 5000);

      final newService = AppLockService(store: store, iterations: 500);
      await newService.load();
      final result = await newService.verifyPin('123456');
      expect(result.success, isTrue);
      await newService.pendingStorageWrites;
      expect(store.record!.iterations, 500);

      // 升级后仍能用同一个密码校验
      final again = AppLockService(store: store, iterations: 500);
      await again.load();
      expect((await again.verifyPin('123456')).success, isTrue);
      expect((await again.verifyPin('000000')).success, isFalse);
    });
  });
}
