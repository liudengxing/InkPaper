import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/services/app_lock/app_lock_record.dart';
import 'package:inkpaper/services/app_lock/app_lock_service.dart';
import 'package:inkpaper/services/app_lock/app_lock_store.dart';

class _BlockedWrite {
  final started = Completer<AppLockRecord>();
  final release = Completer<void>();
}

/// 写盘可以被人为卡住的存储：用来确认「成功清零失败计数」不等待落盘返回。
class _SlowWriteStore implements AppLockStore {
  _SlowWriteStore(this._inner);

  final AppLockStore _inner;
  _BlockedWrite? _nextBlockedWrite;
  bool failNextWrite = false;

  _BlockedWrite blockNextWrite() {
    final write = _BlockedWrite();
    _nextBlockedWrite = write;
    addTearDown(() {
      if (!write.release.isCompleted) {
        write.release.complete();
      }
    });
    return write;
  }

  @override
  Future<AppLockReadResult> read() => _inner.read();

  @override
  Future<void> write(AppLockRecord record) async {
    if (failNextWrite) {
      failNextWrite = false;
      throw StateError('secure storage unavailable');
    }
    final blockedWrite = _nextBlockedWrite;
    if (blockedWrite != null) {
      _nextBlockedWrite = null;
      blockedWrite.started.complete(record);
      await blockedWrite.release.future;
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
    await service.pendingStorageWrites;

    final resetWrite = store.blockNextWrite();

    final ok = await service.verifyPin('123456').timeout(
          const Duration(seconds: 2),
        );
    expect(ok.success, isTrue);
    expect((await resetWrite.started.future).failedAttempts, 0);
    expect(inner.record?.failedAttempts, 1, reason: '清零写入还未完成');
    expect(service.record?.failedAttempts, 0);

    // 内存里已经是清零后的记录：再错一次应该是第 1 次，而不是接着算第 2 次。
    final again = await service.verifyPin('000000');
    expect(again.failedAttempts, 1);

    resetWrite.release.complete();
    await service.pendingStorageWrites;
    expect(inner.record?.failedAttempts, 1);
  });

  test('清零写入失败后，再次验证成功会重试并在重启时读到零', () async {
    final inner = InMemoryAppLockStore();
    final store = _SlowWriteStore(inner);
    final service = AppLockService(store: store, iterations: 500);
    await service.setCredential(method: LockMethod.pin, secret: '123456');
    await service.verifyPin('000000');
    await service.pendingStorageWrites;
    expect(inner.record?.failedAttempts, 1);

    store.failNextWrite = true;
    expect((await service.verifyPin('123456')).success, isTrue);
    await service.pendingStorageWrites;
    expect(inner.record?.failedAttempts, 1);
    expect(service.record?.failedAttempts, 0);

    expect((await service.verifyPin('123456')).success, isTrue);
    await service.pendingStorageWrites;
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
    await service.pendingStorageWrites;
    final resetWrite = store.blockNextWrite();
    await service.verifyPin('123456');
    expect((await resetWrite.started.future).failedAttempts, 0);
    var sessionCurrent = true;
    final pending = service.disable(canCommit: () => sessionCurrent);
    sessionCurrent = false;

    resetWrite.release.complete();
    expect(await pending, isFalse);
    expect(inner.record?.hasCredential, isTrue);
  });

  test('关闭会排在旧计数写入之后，旧记录无法复活', () async {
    final inner = InMemoryAppLockStore();
    final store = _SlowWriteStore(inner);
    final service = AppLockService(store: store, iterations: 500);
    await service.setCredential(method: LockMethod.pin, secret: '123456');
    final attemptWrite = store.blockNextWrite();
    await service.verifyPin('000000');
    expect((await attemptWrite.started.future).failedAttempts, 1);

    final pending = service.disable();
    attemptWrite.release.complete();
    expect(await pending, isTrue);
    await service.pendingStorageWrites;
    expect(inner.record, isNull);
  });

  test('旧计数写盘结束后保存新凭据，重启仍使用新密码', () async {
    final inner = InMemoryAppLockStore();
    final store = _SlowWriteStore(inner);
    final service = AppLockService(store: store, iterations: 500);
    await service.setCredential(method: LockMethod.pin, secret: '123456');
    final attemptWrite = store.blockNextWrite();
    await service.verifyPin('000000');
    expect((await attemptWrite.started.future).failedAttempts, 1);

    final pending =
        service.setCredential(method: LockMethod.pin, secret: '654321');
    attemptWrite.release.complete();
    expect(await pending, isTrue);
    await service.pendingStorageWrites;

    final restarted = AppLockService(store: inner, iterations: 500);
    expect((await restarted.verifyPin('654321')).success, isTrue);
    expect((await restarted.verifyPin('123456')).success, isFalse);
  });
}
