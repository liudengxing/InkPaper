import 'dart:async';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/platform/desktop_window_service.dart';

/// 内存 fake 存储：替代 SharedPreferences。
class FakeWindowStore implements DesktopWindowStore {
  final doubles = <String, double>{};
  final bools = <String, bool>{};
  final strings = <String, String>{};

  @override
  Future<double?> readDouble(String key) async => doubles[key];

  @override
  Future<void> writeDouble(String key, double value) async {
    doubles[key] = value;
  }

  @override
  Future<bool?> readBool(String key) async => bools[key];

  @override
  Future<void> writeBool(String key, bool value) async {
    bools[key] = value;
  }

  @override
  Future<String?> readString(String key) async => strings[key];

  @override
  Future<void> writeString(String key, String value) async {
    strings[key] = value;
  }
}

/// fake 窗口适配器：记录全部调用，替代真实 window_manager 通道。
class FakeWindowAdapter implements DesktopWindowAdapter {
  FakeWindowAdapter({List<Rect>? areas})
      : areas = areas ?? const [Rect.fromLTWH(0, 0, 1920, 1088)];

  final List<Rect> areas;
  Rect bounds = const Rect.fromLTWH(100, 100, 1360, 860);
  Size? minimumSize;
  bool maximized = false;
  bool minimized = false;
  bool preventedClose = false;
  bool destroyed = false;

  final List<String> calls = [];
  final List<DesktopWindowListener> listeners = [];
  Error? setBoundsError;
  Error? waitUntilReadyError;

  @override
  Future<void> ensureInitialized() async {
    calls.add('ensureInitialized');
  }

  @override
  Future<void> waitUntilReadyToShow() async {
    calls.add('waitUntilReadyToShow');
    final error = waitUntilReadyError;
    if (error != null) {
      throw error;
    }
  }

  @override
  Future<Rect> getBounds() async => bounds;

  @override
  Future<void> setBounds(Rect newBounds) async {
    final error = setBoundsError;
    if (error != null) {
      throw error;
    }
    bounds = newBounds;
  }

  @override
  Future<void> setSize(Size size) async {}

  @override
  Future<void> setMinimumSize(Size size) async {
    minimumSize = size;
    calls.add('setMinimumSize');
  }

  @override
  Future<bool> isMaximized() async => maximized;

  @override
  Future<bool> isMinimized() async => minimized;

  @override
  Future<void> maximize() async {
    maximized = true;
  }

  @override
  Future<void> unmaximize() async {
    maximized = false;
    calls.add('unmaximize');
  }

  @override
  Future<void> minimize() async {
    calls.add('minimize');
  }

  @override
  Future<void> startDragging() async {
    calls.add('startDragging');
  }

  @override
  Future<void> setTitleBarStyleHidden() async {
    calls.add('setTitleBarStyleHidden');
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
  Future<void> focus() async {
    calls.add('focus');
  }

  @override
  Future<void> destroy() async {
    destroyed = true;
  }

  @override
  Future<void> setPreventClose(bool preventClose) async {
    preventedClose = preventClose;
  }

  @override
  Future<List<Rect>> getDisplayAreas() async => areas;

  @override
  void addListener(DesktopWindowListener listener) {
    listeners.add(listener);
  }

  @override
  void removeListener(DesktopWindowListener listener) {
    listeners.remove(listener);
  }
}

DesktopWindowService _buildService({
  FakeWindowAdapter? adapter,
  FakeWindowStore? store,
  Duration flushTimeout = const Duration(milliseconds: 10),
  Future<void> Function()? flushSave,
  Future<void> Function()? onMinimizeToTray,
  Future<void> Function()? onExit,
}) {
  return DesktopWindowService(
    adapter: adapter ?? FakeWindowAdapter(),
    store: store ?? FakeWindowStore(),
    flushTimeout: flushTimeout,
    flushSave: flushSave,
    onMinimizeToTray: onMinimizeToTray,
    onExit: onExit,
    isWindows: true,
  );
}

void main() {
  group('ensureInitialized', () {
    test('注册关闭监听并拦截原生关闭信号', () async {
      final adapter = FakeWindowAdapter();
      final service = _buildService(adapter: adapter);

      await service.ensureInitialized();

      expect(adapter.listeners.length, 1);
      expect(adapter.preventedClose, isTrue);
    });
  });

  group('几何恢复', () {
    test('首次启动（无存储）回退默认 1360×860 并居中于主显示器', () async {
      final adapter = FakeWindowAdapter();
      final service = _buildService(adapter: adapter);

      await service.applyRestoredGeometry();

      // 主显示器 1920×1088，中心 (960, 544)；默认尺寸 1360×860。
      expect(adapter.bounds, const Rect.fromLTWH(280, 114, 1360, 860));
      expect(adapter.maximized, isFalse);
      expect(adapter.calls, contains('show'));
      expect(adapter.calls, contains('focus'));
    });

    test('恢复上次保存的坐标、宽高与最大化状态', () async {
      final store = FakeWindowStore()
        ..doubles[DesktopWindowService.keyX] = 200
        ..doubles[DesktopWindowService.keyY] = 120
        ..doubles[DesktopWindowService.keyWidth] = 1200
        ..doubles[DesktopWindowService.keyHeight] = 700
        ..bools[DesktopWindowService.keyMaximized] = true;
      final adapter = FakeWindowAdapter();
      final service = _buildService(adapter: adapter, store: store);

      await service.applyRestoredGeometry();

      expect(adapter.bounds, const Rect.fromLTWH(200, 120, 1200, 700));
      expect(adapter.maximized, isTrue);
    });

    test('坐标落在已不存在的显示器上时回退居中默认尺寸', () async {
      final store = FakeWindowStore()
        ..doubles[DesktopWindowService.keyX] = 3000
        ..doubles[DesktopWindowService.keyY] = 2000
        ..doubles[DesktopWindowService.keyWidth] = 1200
        ..doubles[DesktopWindowService.keyHeight] = 700;
      final adapter = FakeWindowAdapter();
      final service = _buildService(adapter: adapter, store: store);

      await service.applyRestoredGeometry();

      expect(adapter.bounds, const Rect.fromLTWH(280, 114, 1360, 860));
    });

    test('宽高低于最小尺寸 960×600 时被钳制到下限', () async {
      final store = FakeWindowStore()
        ..doubles[DesktopWindowService.keyX] = 200
        ..doubles[DesktopWindowService.keyY] = 120
        ..doubles[DesktopWindowService.keyWidth] = 400
        ..doubles[DesktopWindowService.keyHeight] = 300;
      final adapter = FakeWindowAdapter();
      final service = _buildService(adapter: adapter, store: store);

      await service.applyRestoredGeometry();

      expect(adapter.bounds, const Rect.fromLTWH(200, 120, 960, 600));
    });

    test(
        'applyRestoredGeometry(showOnReady: true) 在 setBounds 抛错时仍 show + focus',
        () async {
      final adapter = FakeWindowAdapter()..setBoundsError = StateError('boom');
      final service = _buildService(adapter: adapter);

      await service.applyRestoredGeometry();

      expect(adapter.calls, contains('show'));
      expect(adapter.calls, contains('focus'));
    });

    test(
        'applyRestoredGeometry(showOnReady: true) 在 waitUntilReadyToShow 抛错时仍 show + focus',
        () async {
      final adapter = FakeWindowAdapter()
        ..waitUntilReadyError = StateError('ready boom');
      final service = _buildService(adapter: adapter);

      await service.applyRestoredGeometry();

      expect(adapter.calls, contains('show'));
      expect(adapter.calls, contains('focus'));
    });

    test('applyRestoredGeometry 设置最小窗口尺寸 960×600，最小化时不覆写正常坐标', () async {
      final store = FakeWindowStore()
        ..doubles[DesktopWindowService.keyX] = 200
        ..doubles[DesktopWindowService.keyY] = 120
        ..doubles[DesktopWindowService.keyWidth] = 1200
        ..doubles[DesktopWindowService.keyHeight] = 700;
      final adapter = FakeWindowAdapter();
      final service = _buildService(adapter: adapter, store: store);

      await service.applyRestoredGeometry();
      expect(adapter.minimumSize, DesktopWindowService.minimumWindowSize);

      // 模拟最小化时 Windows 返回 (-32000, -32000)
      adapter
        ..minimized = true
        ..bounds = const Rect.fromLTWH(-32000, -32000, 160, 28);
      await service.persistCurrentGeometry();

      expect(store.doubles[DesktopWindowService.keyX], 200);
      expect(store.doubles[DesktopWindowService.keyY], 120);
      expect(store.doubles[DesktopWindowService.keyWidth], 1200);
      expect(store.doubles[DesktopWindowService.keyHeight], 700);
    });

    test('当前几何与最大化状态持久化后可被新实例 round-trip 恢复', () async {
      final store = FakeWindowStore();
      final firstAdapter = FakeWindowAdapter()
        ..bounds = const Rect.fromLTWH(300, 200, 1280, 800)
        ..maximized = true;
      final first = _buildService(adapter: firstAdapter, store: store);

      await first.persistCurrentGeometry();

      final secondAdapter = FakeWindowAdapter();
      final second = _buildService(adapter: secondAdapter, store: store);
      await second.applyRestoredGeometry();

      expect(secondAdapter.bounds, const Rect.fromLTWH(300, 200, 1280, 800));
      expect(secondAdapter.maximized, isTrue);
    });
  });

  group('关闭拦截', () {
    test('关闭流程在 flushSave 完成前先调用 hide()', () async {
      final adapter = FakeWindowAdapter();
      final flushGate = Completer<void>();
      var flushCompleted = false;
      final service = _buildService(
        adapter: adapter,
        flushTimeout: const Duration(seconds: 5),
        flushSave: () async {
          await flushGate.future;
          flushCompleted = true;
        },
      );
      await service.ensureInitialized();

      adapter.listeners.single.onWindowClose();
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(adapter.calls, contains('hide'));
      expect(flushCompleted, isFalse);

      flushGate.complete();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(flushCompleted, isTrue);
      expect(adapter.destroyed, isTrue);
    });

    test('flushSave 正常完成后执行默认退出流程', () async {
      final adapter = FakeWindowAdapter();
      var flushed = false;
      var exited = false;
      final service = _buildService(
        adapter: adapter,
        flushSave: () async {
          flushed = true;
        },
        onExit: () async {
          exited = true;
        },
      );
      await service.ensureInitialized();

      adapter.listeners.single.onWindowClose();
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(flushed, isTrue);
      expect(exited, isTrue);
      expect(adapter.preventedClose, isFalse);
      expect(adapter.destroyed, isTrue);
    });

    test('flushSave 超时后仍继续退出流程，不卡死窗口', () async {
      final adapter = FakeWindowAdapter();
      var exited = false;
      final service = _buildService(
        adapter: adapter,
        flushSave: () => Future<void>.delayed(const Duration(seconds: 5)),
        onExit: () async {
          exited = true;
        },
      );
      await service.ensureInitialized();

      adapter.listeners.single.onWindowClose();
      await Future<void>.delayed(const Duration(milliseconds: 30));

      expect(exited, isTrue);
      expect(adapter.destroyed, isTrue);
    });

    test('flushSave 抛异常后仍继续退出流程', () async {
      final adapter = FakeWindowAdapter();
      var exited = false;
      final service = _buildService(
        adapter: adapter,
        flushSave: () => throw StateError('boom'),
        onExit: () async {
          exited = true;
        },
      );
      await service.ensureInitialized();

      adapter.listeners.single.onWindowClose();
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(exited, isTrue);
      expect(adapter.destroyed, isTrue);
    });

    test('偏好为最小化到托盘时调用托盘回调，不退出应用', () async {
      final store = FakeWindowStore()
        ..strings[DesktopWindowService.keyCloseAction] =
            DesktopCloseAction.minimizeToTray.name;
      final adapter = FakeWindowAdapter();
      var toTray = false;
      var exited = false;
      final service = _buildService(
        adapter: adapter,
        store: store,
        flushSave: () async {},
        onMinimizeToTray: () async {
          toTray = true;
        },
        onExit: () async {
          exited = true;
        },
      );
      await service.ensureInitialized();

      expect(service.closeAction, DesktopCloseAction.minimizeToTray);

      adapter.listeners.single.onWindowClose();
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(toTray, isTrue);
      expect(exited, isFalse);
      expect(adapter.destroyed, isFalse);
    });

    test('关闭流程进行中重复触发不会二次执行（防重入）', () async {
      final adapter = FakeWindowAdapter();
      var flushCount = 0;
      var exitCount = 0;
      final gate = Completer<void>();
      final service = _buildService(
        adapter: adapter,
        flushTimeout: const Duration(seconds: 5),
        flushSave: () async {
          flushCount++;
          await gate.future;
        },
        onExit: () async {
          exitCount++;
        },
      );
      await service.ensureInitialized();

      adapter.listeners.single.onWindowClose();
      adapter.listeners.single.onWindowClose();
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(flushCount, 1);
      expect(exitCount, 0);

      gate.complete();
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(exitCount, 1);
      expect(adapter.destroyed, isTrue);
    });

    test('setCloseAction 持久化关闭偏好并可被读取', () async {
      final store = FakeWindowStore();
      final service = _buildService(store: store);

      await service.setCloseAction(DesktopCloseAction.minimizeToTray);

      expect(
        store.strings[DesktopWindowService.keyCloseAction],
        DesktopCloseAction.minimizeToTray.name,
      );
      expect(service.closeAction, DesktopCloseAction.minimizeToTray);
    });
  });

  group('标题栏窗口控制（Wave 2）', () {
    test('几何恢复前隐藏原生标题栏，且顺序在 waitUntilReadyToShow 之后', () async {
      final adapter = FakeWindowAdapter();
      final service = _buildService(adapter: adapter);

      await service.applyRestoredGeometry();

      final readyIndex = adapter.calls.indexOf('waitUntilReadyToShow');
      final hiddenIndex = adapter.calls.indexOf('setTitleBarStyleHidden');
      final showIndex = adapter.calls.indexOf('show');
      expect(hiddenIndex, greaterThan(readyIndex));
      expect(hiddenIndex, lessThan(showIndex));
    });

    test('静默启动 showOnReady: false 时恢复几何并推迟最大化到首次显示', () async {
      final adapter = FakeWindowAdapter();
      final store = FakeWindowStore()
        ..bools[DesktopWindowService.keyMaximized] = true;
      final service = _buildService(adapter: adapter, store: store);
      await service.ensureInitialized();

      await service.applyRestoredGeometry(showOnReady: false);

      expect(adapter.calls, contains('setTitleBarStyleHidden'));
      expect(adapter.maximized, isFalse);
      expect(service.isMaximizedNotifier.value, isTrue);
      expect(adapter.calls, isNot(contains('show')));
      expect(adapter.calls, isNot(contains('focus')));
      expect(adapter.calls.last, 'hide');

      await service.showAndFocus();
      expect(adapter.maximized, isTrue);
      expect(service.isMaximizedNotifier.value, isTrue);
      expect(adapter.calls, contains('show'));
      expect(adapter.calls, contains('focus'));
    });

    test('forceExit 忽略最小化到托盘偏好并解除关闭拦截后销毁窗口', () async {
      final adapter = FakeWindowAdapter();
      var toTray = false;
      var flushed = false;
      var exited = false;
      final service = _buildService(
        adapter: adapter,
        flushSave: () async {
          flushed = true;
        },
        onMinimizeToTray: () async {
          toTray = true;
        },
        onExit: () async {
          exited = true;
        },
      );
      await service.ensureInitialized();
      await service.setCloseAction(DesktopCloseAction.minimizeToTray);

      await service.forceExit();

      expect(toTray, isFalse);
      expect(flushed, isTrue);
      expect(exited, isTrue);
      expect(adapter.preventedClose, isFalse);
      expect(adapter.destroyed, isTrue);
    });

    test('onExit 与 onMinimizeToTray 超时后不卡死关闭流程', () async {
      final trayAdapter = FakeWindowAdapter();
      final trayService = _buildService(
        adapter: trayAdapter,
        onMinimizeToTray: () =>
            Future<void>.delayed(const Duration(seconds: 5)),
      );
      await trayService.ensureInitialized();
      await trayService.setCloseAction(DesktopCloseAction.minimizeToTray);
      await trayService.requestClose();
      expect(trayService.isClosing, isFalse);

      final exitAdapter = FakeWindowAdapter();
      final exitService = _buildService(
        adapter: exitAdapter,
        onExit: () => Future<void>.delayed(const Duration(seconds: 5)),
      );
      await exitService.ensureInitialized();
      await exitService.requestClose();
      expect(exitAdapter.preventedClose, isFalse);
      expect(exitAdapter.destroyed, isTrue);
    });

    test('默认 showOnReady: true 行为不变：应用几何后 show + focus 且不 hide', () async {
      final adapter = FakeWindowAdapter();
      final service = _buildService(adapter: adapter);
      await service.ensureInitialized();

      await service.applyRestoredGeometry();

      expect(adapter.calls.last, 'focus');
      expect(adapter.calls, contains('show'));
      expect(adapter.calls, isNot(contains('hide')));
    });

    test('最大化 / 还原事件同步到 isMaximizedNotifier', () async {
      final adapter = FakeWindowAdapter();
      final service = _buildService(adapter: adapter);
      await service.ensureInitialized();

      adapter.listeners.single.onWindowMaximize();
      expect(service.isMaximized, isTrue);

      adapter.listeners.single.onWindowUnmaximize();
      expect(service.isMaximized, isFalse);
    });

    test('toggleMaximizeWindow 在最大化与还原间切换并同步通知器', () async {
      final adapter = FakeWindowAdapter();
      final service = _buildService(adapter: adapter);

      await service.toggleMaximizeWindow();
      expect(adapter.maximized, isTrue);
      expect(service.isMaximized, isTrue);

      await service.toggleMaximizeWindow();
      expect(adapter.maximized, isFalse);
      expect(service.isMaximized, isFalse);
    });

    test('最小化 / 开始拖动 / 唤起聚焦 / 隐藏 走适配器', () async {
      final adapter = FakeWindowAdapter();
      final service = _buildService(adapter: adapter);

      await service.minimizeWindow();
      await service.startDraggingWindow();
      await service.hideWindow();
      await service.showAndFocus();

      expect(
        adapter.calls,
        containsAll(
          <String>['minimize', 'startDragging', 'hide', 'show', 'focus'],
        ),
      );
    });

    test('requestClose 复用关闭防丢流程并走最小化到托盘回调', () async {
      final adapter = FakeWindowAdapter();
      var toTray = false;
      final service = _buildService(
        adapter: adapter,
        onMinimizeToTray: () async {
          toTray = true;
        },
      );
      await service.setCloseAction(DesktopCloseAction.minimizeToTray);

      await service.requestClose();

      expect(toTray, isTrue);
      expect(adapter.destroyed, isFalse);
    });

    test('非 Windows 环境全部动作短路，不触碰适配器', () async {
      final adapter = FakeWindowAdapter();
      final service = DesktopWindowService(
        adapter: adapter,
        store: FakeWindowStore(),
        isWindows: false,
      );

      await service.applyRestoredGeometry();
      await service.minimizeWindow();
      await service.toggleMaximizeWindow();
      await service.startDraggingWindow();
      await service.showAndFocus();
      await service.hideWindow();
      await service.requestClose();

      expect(adapter.calls, isEmpty);
    });
  });
}
