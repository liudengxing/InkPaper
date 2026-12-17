import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/services/app_lock/app_lock_record.dart';
import 'package:inkpaper/services/app_lock/app_lock_service.dart';
import 'package:inkpaper/services/app_lock/app_lock_store.dart';

/// 写盘可以被人为卡住的存储：用来确认「成功清零失败计数」不等待落盘返回。
class _SlowWriteStore implements AppLockStore {
  _SlowWriteStore(this._inner);

  final AppLockStore _inner;
  final List<Completer<void>> pending = [];
  bool blockWrites = false;
  bool failNextWrite = false;

  @override
  Future<AppLockReadResult> read() => _inner.read();

  @override
  Future<void> write(AppLockRecord record) async {
    if (failNextWrite) {
      failNextWrite = false;
      throw StateError('secure storage unavailable');
    }
    if (blockWrites) {
      final gate = Completer<void>();
      pending.add(gate);
      await gate.future;
    }
    await _inner.write(record);
  }

  @override
  Future<void> clear() => _inner.clear();
}

void main() {
  test('正确密码通过后不等清零写盘返回，内存里的失败计数已经清零', () async {
    final inner = InMemoryAppLockStore();
    final store = _SlowWriteStore(inner);
    final service = AppLockService(store: store, iterations: 500);
    await service.setCredential(method: LockMethod.pin, secret: '123456');

    // 先错一次：失败计数 1（这次写盘正常完成）。
    final wrong = await service.verifyPin('000000');
    expect(wrong.success, isFalse);
    expect(wrong.failedAttempts, 1);

    // 之后的写盘都卡住：旧实现会 await 清零那次写入，verifyPin 就回不来。
    store.blockWrites = true;

    final ok = await service.verifyPin('123456').timeout(
          const Duration(seconds: 2),
        );
    expect(ok.success, isTrue);
    expect(store.pending, isNotEmpty, reason: '清零那次写入还在后台挂着');
    expect(service.record?.failedAttempts, 0);

    // 内存里已经是清零后的记录：再错一次应该是第 1 次，而不是接着算第 2 次。
    final again = await service.verifyPin('000000');
    expect(again.failedAttempts, 1);

    store.blockWrites = false;
    store.pending.single.complete();
    await Future<void>.delayed(Duration.zero);
    expect(inner.record?.failedAttempts, 1);
  });

  test('清零写入失败后，再次验证成功会重试并在重启时读到零', () async {
    final inner = InMemoryAppLockStore();
    final store = _SlowWriteStore(inner);
    final service = AppLockService(store: store, iterations: 500);
    await service.setCredential(method: LockMethod.pin, secret: '123456');
    await service.verifyPin('000000');
    await Future<void>.delayed(Duration.zero);
    expect(inner.record?.failedAttempts, 1);

    store.failNextWrite = true;
    expect((await service.verifyPin('123456')).success, isTrue);
    await Future<void>.delayed(Duration.zero);
    expect(inner.record?.failedAttempts, 1);
    expect(service.record?.failedAttempts, 0);

    expect((await service.verifyPin('123456')).success, isTrue);
    await Future<void>.delayed(Duration.zero);
    final restarted = AppLockService(store: inner, iterations: 500);
    await restarted.load();
    expect(restarted.record?.failedAttempts, 0);
  });

  test('清零还在写盘时，关闭请求会在实际执行前重查会话', () async {
    final inner = InMemoryAppLockStore();
    final store = _SlowWriteStore(inner);
    final service = AppLockService(store: store, iterations: 500);
    await service.setCredential(method: LockMethod.pin, secret: '123456');
    await service.verifyPin('000000');
    await Future<void>.delayed(Duration.zero);
    store.blockWrites = true;
    await service.verifyPin('123456');
    var sessionCurrent = true;
    final pending = service.disable(canCommit: () => sessionCurrent);
    sessionCurrent = false;

    store.blockWrites = false;
    store.pending.single.complete();
    expect(await pending, isFalse);
    expect(inner.record?.hasCredential, isTrue);
  });

  test('关闭会排在旧计数写入之后，旧记录无法复活', () async {
    final inner = InMemoryAppLockStore();
    final store = _SlowWriteStore(inner);
    final service = AppLockService(store: store, iterations: 500);
    await service.setCredential(method: LockMethod.pin, secret: '123456');
    store.blockWrites = true;
    await service.verifyPin('000000');

    final pending = service.disable();
    store.blockWrites = false;
    store.pending.single.complete();
    expect(await pending, isTrue);
    expect(inner.record, isNull);
  });

  test('旧计数写盘结束后保存新凭据，重启仍使用新密码', () async {
    final inner = InMemoryAppLockStore();
    final store = _SlowWriteStore(inner);
    final service = AppLockService(store: store, iterations: 500);
    await service.setCredential(method: LockMethod.pin, secret: '123456');
    store.blockWrites = true;
    await service.verifyPin('000000');

    final pending =
        service.setCredential(method: LockMethod.pin, secret: '654321');
    store.blockWrites = false;
    store.pending.single.complete();
    await pending;

    final restarted = AppLockService(store: inner, iterations: 500);
    expect((await restarted.verifyPin('654321')).success, isTrue);
    expect((await restarted.verifyPin('123456')).success, isFalse);
  });
}
