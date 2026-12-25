// ============================================================================
// WP-04 · DesktopHotkeyService 单元测试
// 覆盖：注册 / 幂等 / 偏好持久化 / 开关注销与重注册 / 失败降级 / 触发回调 / 释放。
// 全程注入 fake 适配器与 fake 存储，不触碰真实 hotkey_manager 平台通道。
// ============================================================================

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hotkey_manager/hotkey_manager.dart';
import 'package:inkpaper/platform/desktop_hotkey_service.dart';

/// 内存 fake 热键适配器：记录注册 / 注销调用，可模拟注册失败。
class FakeHotkeyAdapter implements DesktopHotkeyAdapter {
  final List<String> calls = <String>[];
  final List<Object> registered = <Object>[];
  bool unregisterAllCalled = false;
  bool failNext = false;
  VoidCallback? onTrigger;

  @override
  Future<void> ensureInitialized() async {
    calls.add('ensureInitialized');
  }

  @override
  Future<void> register(
    Object hotKey, {
    required VoidCallback onTrigger,
  }) async {
    if (failNext) {
      throw StateError('hotkey already occupied');
    }
    calls.add('register');
    registered.add(hotKey);
    this.onTrigger = onTrigger;
  }

  @override
  Future<void> unregister(Object hotKey) async {
    calls.add('unregister');
    registered.remove(hotKey);
  }

  @override
  Future<void> unregisterAll() async {
    unregisterAllCalled = true;
  }
}

/// 内存 fake 存储：替代 SharedPreferences。
class FakeHotkeyStore implements DesktopHotkeyStore {
  final Map<String, bool> values = <String, bool>{};

  @override
  Future<bool?> readBool(String key) async => values[key];

  @override
  Future<void> writeBool(String key, bool value) async {
    values[key] = value;
  }
}

DesktopHotkeyService _buildService({
  FakeHotkeyAdapter? adapter,
  FakeHotkeyStore? store,
  bool isWindows = true,
}) {
  return DesktopHotkeyService(
    adapter: adapter ?? FakeHotkeyAdapter(),
    store: store ?? FakeHotkeyStore(),
    isWindows: isWindows,
  );
}

void main() {
  group('注册与幂等', () {
    test('ensureInitialized 开启状态下注册默认热键', () async {
      final adapter = FakeHotkeyAdapter();
      final service = _buildService(adapter: adapter);

      await service.ensureInitialized();

      expect(service.isActive, isTrue);
      expect(service.status, DesktopHotkeyStatus.active);
      expect(adapter.calls, contains('register'));
      expect(adapter.registered.length, 1);
    });

    test('重复 ensureInitialized 幂等，只注册一次', () async {
      final adapter = FakeHotkeyAdapter();
      final service = _buildService(adapter: adapter);

      await service.ensureInitialized();
      await service.ensureInitialized();

      expect(adapter.calls.where((c) => c == 'register').length, 1);
    });

    test('默认热键为 Ctrl+Shift+N（system scope）', () {
      final hotKey = DesktopHotkeyService.defaultQuickCaptureHotKey;
      expect(
        hotKey.modifiers,
        <HotKeyModifier>[HotKeyModifier.control, HotKeyModifier.shift],
      );
      expect(hotKey.scope, HotKeyScope.system);
    });
  });

  group('偏好持久化与开关', () {
    test('偏好关闭时不注册，状态为 disabled', () async {
      final adapter = FakeHotkeyAdapter();
      final store = FakeHotkeyStore();
      store.values[kDesktopHotkeyQuickCaptureKey] = false;
      final service = _buildService(adapter: adapter, store: store);

      await service.ensureInitialized();

      expect(service.status, DesktopHotkeyStatus.disabled);
      expect(service.isActive, isFalse);
      expect(adapter.calls, isNot(contains('ensureInitialized')));
      expect(adapter.registered, isEmpty);
    });

    test('setEnabled(false) 持久化并注销；setEnabled(true) 重新注册', () async {
      final adapter = FakeHotkeyAdapter();
      final store = FakeHotkeyStore();
      final service = _buildService(adapter: adapter, store: store);
      await service.ensureInitialized();

      await service.setEnabled(false);
      expect(store.values[kDesktopHotkeyQuickCaptureKey], isFalse);
      expect(service.status, DesktopHotkeyStatus.disabled);
      expect(adapter.calls, contains('unregister'));
      expect(adapter.registered, isEmpty);

      await service.setEnabled(true);
      expect(store.values[kDesktopHotkeyQuickCaptureKey], isTrue);
      expect(service.isActive, isTrue);
      expect(adapter.registered.length, 1);
    });
  });

  group('失败降级', () {
    test('注册失败不崩溃，状态为 failed 并记录原因', () async {
      final adapter = FakeHotkeyAdapter();
      adapter.failNext = true;
      final service = _buildService(adapter: adapter);

      await service.ensureInitialized();

      expect(service.status, DesktopHotkeyStatus.failed);
      expect(service.isActive, isFalse);
      expect(service.lastError, isNotNull);
      expect(service.lastError, contains('occupied'));
    });
  });

  group('触发回调与释放', () {
    test('热键触发时调用 onQuickCapture', () async {
      final adapter = FakeHotkeyAdapter();
      final service = _buildService(adapter: adapter);
      var triggerCount = 0;
      service.configureCallbacks(onQuickCapture: () => triggerCount++);
      await service.ensureInitialized();

      adapter.onTrigger?.call();

      expect(triggerCount, 1);
    });

    test('dispose 注销热键并释放适配器', () async {
      final adapter = FakeHotkeyAdapter();
      final service = _buildService(adapter: adapter);
      await service.ensureInitialized();

      await service.dispose();

      expect(adapter.calls, contains('unregister'));
      expect(adapter.unregisterAllCalled, isTrue);
      expect(service.isActive, isFalse);
      expect(service.status, DesktopHotkeyStatus.idle);
    });

    test('非 Windows 环境短路，不注册', () async {
      final adapter = FakeHotkeyAdapter();
      final service = _buildService(adapter: adapter, isWindows: false);

      await service.ensureInitialized();

      expect(service.status, DesktopHotkeyStatus.disabled);
      expect(adapter.calls, isEmpty);
    });
  });
}
