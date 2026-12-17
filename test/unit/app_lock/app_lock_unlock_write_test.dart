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

  @override
  Future<AppLockReadResult> read() => _inner.read();

  @override
  Future<void> write(AppLockRecord record) async {
    await _inner.write(record);
    if (blockWrites) {
      final gate = Completer<void>();
      pending.add(gate);
      await gate.future;
    }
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
    expect(inner.record?.failedAttempts, 0);

    // 内存里已经是清零后的记录：再错一次应该是第 1 次，而不是接着算第 2 次。
    final again = await service.verifyPin('000000');
    expect(again.failedAttempts, 1);

    for (final gate in store.pending) {
      if (!gate.isCompleted) {
        gate.complete();
      }
    }
    await Future<void>.delayed(Duration.zero);
  });
}
