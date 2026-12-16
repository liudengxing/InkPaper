import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/services/app_lock/app_lock_record.dart';
import 'package:inkpaper/services/app_lock/app_lock_service.dart';
import 'package:inkpaper/services/app_lock/app_lock_store.dart';
import 'package:inkpaper/services/app_lock/biometric_auth.dart';
import 'package:inkpaper/services/app_lock/secure_screen.dart';
import 'package:inkpaper/state/app_lock_controller.dart';

class _ScriptedStore implements AppLockStore {
  AppLockReadResult result = const AppLockRecordMissing();
  bool failWrites = false;
  int writes = 0;
  AppLockRecord? written;

  @override
  Future<AppLockReadResult> read() async => result;

  @override
  Future<void> write(AppLockRecord record) async {
    writes++;
    if (failWrites) {
      throw StateError('disk full');
    }
    written = record;
  }

  @override
  Future<void> clear() async {
    written = null;
  }
}

class _FakeBiometrics implements BiometricAuthenticator {
  @override
  Future<BiometricOutcome> authenticate({required String reason}) async =>
      BiometricOutcome.unavailable;

  @override
  Future<List<String>> enrolledBiometrics() async => const <String>[];

  @override
  Future<bool> isAvailable() async => false;
}

class _NoopSecureScreen extends SecureScreen {
  const _NoopSecureScreen();

  @override
  Future<void> setLocked(bool locked) async {}
}

Future<AppLockRecord> _seedRecord() async {
  final memory = InMemoryAppLockStore();
  final seed = AppLockService(store: memory, iterations: 500);
  await seed.setCredential(method: LockMethod.pin, secret: '123456');
  return memory.record!;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('读取启动锁记录失败 / 损坏绝不能当成没开锁（01）', () {
    test('存储读取失败：loadFailed=true 且 verify 返回失败而不是 notConfigured', () async {
      final store = _ScriptedStore()
        ..result = AppLockReadFailed(StateError('secure storage down'));
      final service = AppLockService(store: store, iterations: 500);

      await service.load();
      expect(service.loadFailed, isTrue);
      expect(service.loadFailure, AppLockLoadFailure.unavailable);
      expect(service.isEnabled, isFalse);

      final result = await service.verifyPin('123456');
      expect(result.success, isFalse);
      expect(result.configured, isTrue);
    });

    test('记录损坏：loadFailure=corrupt，同样拒绝放行', () async {
      final store = _ScriptedStore()
        ..result = const AppLockRecordCorrupt(FormatException('坏 JSON'));
      final service = AppLockService(store: store, iterations: 500);

      await service.load();
      expect(service.loadFailed, isTrue);
      expect(service.loadFailure, AppLockLoadFailure.corrupt);
      expect((await service.verifyPin('123456')).success, isFalse);
    });

    test('读取失败后重试成功：load 会再次读，然后原密码正常解锁', () async {
      final record = await _seedRecord();
      final store = _ScriptedStore()
        ..result = AppLockReadFailed(StateError('transient'));
      final service = AppLockService(store: store, iterations: 500);

      await service.load();
      expect(service.loadFailed, isTrue);

      store.result = AppLockRecordFound(record);
      await service.load();
      expect(service.loadFailed, isFalse);
      expect(service.isEnabled, isTrue);
      final ok = await service.verifyPin('123456');
      expect(ok.success, isTrue);
    });

    test('全新安装 / 没有记录仍然直接进入（不误锁）', () async {
      final store = _ScriptedStore();
      final service = AppLockService(store: store, iterations: 500);

      await service.load();
      expect(service.loadFailed, isFalse);
      expect(service.isEnabled, isFalse);
      final result = await service.verifyPin('123456');
      expect(result.success, isTrue);
      expect(result.configured, isFalse);
    });
  });

  group('SecureAppLockStore 区分缺失 / 损坏 / 读取失败', () {
    setUp(() {
      FlutterSecureStorage.setMockInitialValues(<String, String>{});
    });

    test('空存储 → AppLockRecordMissing', () async {
      final result = await SecureAppLockStore().read();
      expect(result, isA<AppLockRecordMissing>());
    });

    test('不是合法 JSON → AppLockRecordCorrupt', () async {
      FlutterSecureStorage.setMockInitialValues(<String, String>{
        SecureAppLockStore.storageKey: '{not json',
      });
      final result = await SecureAppLockStore().read();
      expect(result, isA<AppLockRecordCorrupt>());
    });

    test('是 JSON 但缺必要字段 → AppLockRecordCorrupt', () async {
      FlutterSecureStorage.setMockInitialValues(<String, String>{
        SecureAppLockStore.storageKey: jsonEncode(<String, Object>{
          'enabled': true,
        }),
      });
      final result = await SecureAppLockStore().read();
      expect(result, isA<AppLockRecordCorrupt>());
    });

    test('合法记录 → AppLockRecordFound 且字段一致', () async {
      final store = SecureAppLockStore();
      final service = AppLockService(store: store, iterations: 500);
      await service.setCredential(method: LockMethod.pin, secret: '123456');

      final result = await SecureAppLockStore().read();
      expect(result, isA<AppLockRecordFound>());
      final found = result as AppLockRecordFound;
      expect(found.record.enabled, isTrue);
      expect(found.record.method, LockMethod.pin);
      expect(found.record.hash, isNotEmpty);
    });
  });

  group('保存启动锁失败不能先改内存（04）', () {
    test('首次设置保存失败：service 仍未启用，重试成功后才生效', () async {
      final store = _ScriptedStore()..failWrites = true;
      final service = AppLockService(store: store, iterations: 500);

      await expectLater(
        service.setCredential(method: LockMethod.pin, secret: '123456'),
        throwsStateError,
      );
      expect(service.isEnabled, isFalse);
      expect(service.record, isNull);

      store.failWrites = false;
      await service.setCredential(method: LockMethod.pin, secret: '123456');
      expect(service.isEnabled, isTrue);
      expect((await service.verifyPin('123456')).success, isTrue);
    });

    test('修改密码保存失败：内存里仍是旧凭据，旧密码还能解锁', () async {
      final store = _ScriptedStore();
      final service = AppLockService(store: store, iterations: 500);
      await service.setCredential(method: LockMethod.pin, secret: '123456');

      store.failWrites = true;
      await expectLater(
        service.setCredential(method: LockMethod.pin, secret: '654321'),
        throwsStateError,
      );
      expect(service.isEnabled, isTrue);
      expect((await service.verifyPin('123456')).success, isTrue);
    });

    test('正确密码后的清零写入失败，仍返回 success 且不抛异常', () async {
      final store = _ScriptedStore();
      final service = AppLockService(store: store, iterations: 500);
      await service.setCredential(method: LockMethod.pin, secret: '123456');
      await service.verifyPin('000000');
      await service.verifyPin('000000');
      expect(service.record?.failedAttempts, 2);

      store.failWrites = true;
      final result = await service.verifyPin('123456');
      expect(result.success, isTrue);
    });

    test('开关指纹保存失败：不改内存状态并抛出，让调用方知道保存失败', () async {
      final store = _ScriptedStore();
      final service = AppLockService(store: store, iterations: 500);
      await service.setCredential(method: LockMethod.pin, secret: '123456');

      store.failWrites = true;
      await expectLater(
        service.setBiometricEnabled(
          true,
          enrolledBiometrics: const ['fingerprint'],
        ),
        throwsStateError,
      );
      expect(service.biometricEnabled, isFalse);
    });
  });

  group('AppLockController：读取失败保持锁定并可重试（01）', () {
    test('initialize 在读取失败时仍上锁，retryLoad 成功后可以正常解锁', () async {
      final record = await _seedRecord();
      final store = _ScriptedStore()
        ..result = AppLockReadFailed(StateError('transient'));
      final service = AppLockService(store: store, iterations: 500);
      final controller = AppLockController(
        service: service,
        biometrics: _FakeBiometrics(),
        secureScreen: const _NoopSecureScreen(),
      );

      await controller.initialize();
      expect(controller.locked, isTrue);
      expect(controller.loadFailed, isTrue);
      expect(controller.loadFailure, AppLockLoadFailure.unavailable);

      store.result = AppLockRecordFound(record);
      await controller.retryLoad();
      expect(controller.loadFailed, isFalse);
      expect(controller.locked, isTrue);
      final result = await controller.submitPin('123456');
      expect(result.success, isTrue);
      expect(controller.locked, isFalse);
    });

    test('initialize 在记录损坏时保持锁定；retryLoad 不改变结果时仍锁定', () async {
      final store = _ScriptedStore()
        ..result = const AppLockRecordCorrupt(FormatException('bad'));
      final service = AppLockService(store: store, iterations: 500);
      final controller = AppLockController(
        service: service,
        biometrics: _FakeBiometrics(),
        secureScreen: const _NoopSecureScreen(),
      );

      await controller.initialize();
      expect(controller.locked, isTrue);
      expect(controller.loadFailure, AppLockLoadFailure.corrupt);

      await controller.retryLoad();
      expect(controller.locked, isTrue);
      expect(controller.loadFailed, isTrue);
    });

    test('initialize 在确认没有记录时直接进入', () async {
      final store = _ScriptedStore();
      final service = AppLockService(store: store, iterations: 500);
      final controller = AppLockController(
        service: service,
        biometrics: _FakeBiometrics(),
        secureScreen: const _NoopSecureScreen(),
      );

      await controller.initialize();
      expect(controller.locked, isFalse);
      expect(controller.loadFailed, isFalse);
    });
  });
}
