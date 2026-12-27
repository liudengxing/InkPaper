// ============================================================================
// WP-04 · DesktopTrayService 单元测试
// 覆盖：初始化幂等 / 非 Windows 短路 / 回调路由 / 禁用不驻留 / 状态更新 / 释放。
// 全程注入 fake 适配器，不触碰真实 tray_manager 平台通道。
// ============================================================================

import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/platform/desktop_tray_service.dart';

/// 内存 fake 托盘适配器：记录全部调用。
class FakeTrayAdapter implements DesktopTrayAdapter {
  final List<String> calls = <String>[];
  final List<DesktopTrayListener> listeners = <DesktopTrayListener>[];
  List<DesktopTrayMenuItem> menu = <DesktopTrayMenuItem>[];
  String? tooltip;
  String? iconPath;
  bool destroyed = false;

  @override
  Future<void> ensureInitialized() async {
    calls.add('ensureInitialized');
  }

  @override
  Future<void> setIcon(String assetPath) async {
    calls.add('setIcon');
    iconPath = assetPath;
  }

  @override
  Future<void> setToolTip(String text) async {
    calls.add('setToolTip');
    tooltip = text;
  }

  @override
  Future<void> setContextMenu(List<DesktopTrayMenuItem> items) async {
    calls.add('setContextMenu');
    menu = List<DesktopTrayMenuItem>.of(items);
  }

  @override
  Future<void> show() async {
    calls.add('show');
  }

  @override
  Future<void> hide() async {
    calls.add('hide');
  }

  @override
  Future<void> destroy() async {
    calls.add('destroy');
    destroyed = true;
  }

  @override
  Future<void> popUpContextMenu() async {
    calls.add('popUpContextMenu');
  }

  @override
  void addListener(DesktopTrayListener listener) {
    listeners.add(listener);
  }

  @override
  void removeListener(DesktopTrayListener listener) {
    listeners.remove(listener);
  }
}

DesktopTrayService _buildService({
  FakeTrayAdapter? adapter,
  bool isWindows = true,
}) {
  final usedAdapter = adapter ?? FakeTrayAdapter();
  return DesktopTrayService(
    adapter: usedAdapter,
    isWindows: isWindows,
  );
}

void main() {
  group('初始化与幂等', () {
    test('ensureInitialized 注册图标 / 提示 / 菜单并驻留', () async {
      final adapter = FakeTrayAdapter();
      final service = _buildService(adapter: adapter);

      await service.ensureInitialized();

      expect(service.isInitialized, isTrue);
      expect(service.isVisible, isTrue);
      expect(adapter.calls, contains('ensureInitialized'));
      expect(adapter.calls, contains('setIcon'));
      expect(adapter.calls, contains('setToolTip'));
      expect(adapter.calls, contains('setContextMenu'));
      expect(adapter.calls, contains('show'));
      expect(adapter.listeners.length, 1);
      expect(adapter.menu.length, 4);
      expect(
        adapter.menu
            .firstWhere((item) => item.action == DesktopTrayAction.quickCapture)
            .separatorAfter,
        isTrue,
      );
      expect(
        adapter.menu
            .firstWhere((item) => item.action == DesktopTrayAction.exit)
            .separatorAfter,
        isFalse,
      );
    });

    test('重复 ensureInitialized 幂等，适配器只执行一轮', () async {
      final adapter = FakeTrayAdapter();
      final service = _buildService(adapter: adapter);

      await service.ensureInitialized();
      await service.ensureInitialized();

      expect(adapter.calls.where((c) => c == 'setIcon').length, 1);
      expect(adapter.calls.where((c) => c == 'setContextMenu').length, 1);
      expect(adapter.listeners.length, 1);
    });

    test('非 Windows 环境全部短路，适配器零调用', () async {
      final adapter = FakeTrayAdapter();
      final service = _buildService(adapter: adapter, isWindows: false);

      await service.ensureInitialized();

      expect(service.isInitialized, isFalse);
      expect(adapter.calls, isEmpty);
      expect(adapter.listeners, isEmpty);
    });
  });

  group('回调路由', () {
    test('菜单动作按枚举路由到对应回调', () async {
      final adapter = FakeTrayAdapter();
      final service = _buildService(adapter: adapter);
      var showWindow = 0;
      var newNote = 0;
      var quickCapture = 0;
      var exit = 0;
      service.configureCallbacks(
        onShowWindow: () async => showWindow++,
        onNewNote: () async => newNote++,
        onQuickCapture: () async => quickCapture++,
        onExit: () async => exit++,
      );
      await service.ensureInitialized();

      for (final action in DesktopTrayAction.values) {
        adapter.listeners.first.onTrayMenuItem(action);
      }

      expect(showWindow, 1);
      expect(newNote, 1);
      expect(quickCapture, 1);
      expect(exit, 1);
    });

    test('左键单击托盘路由到 onShowWindow', () async {
      final adapter = FakeTrayAdapter();
      final service = _buildService(adapter: adapter);
      var showCalls = 0;
      service.configureCallbacks(onShowWindow: () async => showCalls++);
      await service.ensureInitialized();

      adapter.listeners.first.onTrayPrimaryAction();

      expect(showCalls, 1);
    });

    test('右键单击托盘弹出上下文菜单', () async {
      final adapter = FakeTrayAdapter();
      final service = _buildService(adapter: adapter);
      await service.ensureInitialized();

      adapter.listeners.first.onTraySecondaryAction();
      await Future<void>.delayed(Duration.zero);

      expect(adapter.calls, contains('popUpContextMenu'));
    });

    test('回调为空时路由不崩溃', () async {
      final adapter = FakeTrayAdapter();
      final service = _buildService(adapter: adapter);
      await service.ensureInitialized();

      adapter.listeners.first.onTrayMenuItem(DesktopTrayAction.exit);
      adapter.listeners.first.onTrayPrimaryAction();

      expect(adapter.destroyed, isFalse);
    });
  });

  group('启用 / 禁用与状态更新', () {
    test('setEnabled(false) 调 hide，setEnabled(true) 调 show', () async {
      final adapter = FakeTrayAdapter();
      final service = _buildService(adapter: adapter);
      await service.ensureInitialized();

      await service.setEnabled(false);
      expect(adapter.calls, contains('hide'));
      expect(service.isVisible, isFalse);

      await service.setEnabled(true);
      expect(adapter.calls, contains('show'));
      expect(service.isVisible, isTrue);
    });

    test('非 Windows 下 setEnabled 不触碰适配器', () async {
      final adapter = FakeTrayAdapter();
      final service = _buildService(adapter: adapter, isWindows: false);

      await service.setEnabled(false);
      await service.setEnabled(true);

      expect(adapter.calls, isEmpty);
    });

    test('updateStatus 更新托盘提示文案', () async {
      final adapter = FakeTrayAdapter();
      final service = _buildService(adapter: adapter);
      await service.ensureInitialized();

      await service.updateStatus(tooltip: 'InkPaper · 12 篇笔记');

      expect(adapter.tooltip, 'InkPaper · 12 篇笔记');
    });
  });

  group('释放', () {
    test('dispose 移除监听并销毁托盘图标', () async {
      final adapter = FakeTrayAdapter();
      final service = _buildService(adapter: adapter);
      await service.ensureInitialized();

      await service.dispose();

      expect(adapter.listeners, isEmpty);
      expect(adapter.destroyed, isTrue);
      expect(service.isInitialized, isFalse);
      expect(service.isVisible, isFalse);
    });

    test('未初始化时 dispose 为 no-op', () async {
      final adapter = FakeTrayAdapter();
      final service = _buildService(adapter: adapter);

      await service.dispose();

      expect(adapter.calls, isEmpty);
    });
  });
}
