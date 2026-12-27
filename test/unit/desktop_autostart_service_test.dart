// ============================================================================
// WP-12 · DesktopAutostartService 单元测试
// 覆盖：默认值 / 偏好读取与系统状态同步 / 开关持久化 round-trip / 静默偏好
// 不触发系统调用 / 适配器异常降级 / 非 Windows 短路 / 幂等 / 释放。
// 全程注入 fake 适配器与内存 fake 存储，不触碰真实平台通道。
// ============================================================================

import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/platform/desktop_autostart_service.dart';

/// 内存 fake 自启适配器：记录 setup / enable / disable / isEnabled 调用，
/// 可模拟注册表真实状态与各环节失败。
class FakeAutostartAdapter implements DesktopAutostartAdapter {
  final List<String> calls = <String>[];
  bool systemEnabled = false;
  bool failSetup = false;
  bool failEnable = false;
  bool failDisable = false;

  List<List<String>> setupArgs = <List<String>>[];
  List<String> setupPaths = <String>[];

  @override
  Future<void> setup({
    required String appName,
    required String appPath,
    List<String> args = const <String>[],
  }) async {
    calls.add('setup');
    setupPaths.add(appPath);
    setupArgs.add(List<String>.of(args));
    if (failSetup) {
      throw StateError('setup failed');
    }
  }

  @override
  Future<bool> enable() async {
    calls.add('enable');
    if (failEnable) {
      throw StateError('enable failed');
    }
    systemEnabled = true;
    return true;
  }

  @override
  Future<bool> disable() async {
    calls.add('disable');
    if (failDisable) {
      throw StateError('disable failed');
    }
    systemEnabled = false;
    return true;
  }

  @override
  Future<bool> isEnabled() async {
    calls.add('isEnabled');
    return systemEnabled;
  }
}

/// 内存 fake 存储：替代 SharedPreferences。
class FakeAutostartStore implements DesktopAutostartStore {
  final Map<String, bool> values = <String, bool>{};

  @override
  Future<bool?> readBool(String key) async => values[key];

  @override
  Future<void> writeBool(String key, bool value) async {
    values[key] = value;
  }
}

DesktopAutostartService _buildService({
  FakeAutostartAdapter? adapter,
  FakeAutostartStore? store,
  bool isWindows = true,
}) {
  return DesktopAutostartService(
    adapter: adapter ?? FakeAutostartAdapter(),
    store: store ?? FakeAutostartStore(),
    isWindows: isWindows,
  );
}

void main() {
  group('默认值与初始化同步', () {
    test('无偏好时默认关闭，系统未注册不触发 enable', () async {
      final adapter = FakeAutostartAdapter();
      final store = FakeAutostartStore();
      final service = _buildService(adapter: adapter, store: store);

      await service.ensureInitialized();

      expect(service.isEnabled, isFalse);
      expect(service.isSilentStart, isFalse);
      expect(service.status, DesktopAutostartStatus.disabled);
      expect(adapter.calls, contains('setup'));
      expect(adapter.calls, contains('isEnabled'));
      expect(adapter.calls, isNot(contains('enable')));
      expect(adapter.calls, isNot(contains('disable')));
    });

    test('偏好开启且系统未注册：按偏好同步注册', () async {
      final adapter = FakeAutostartAdapter()..systemEnabled = false;
      final store = FakeAutostartStore()
        ..values[kDesktopAutostartEnabledKey] = true;
      final service = _buildService(adapter: adapter, store: store);

      await service.ensureInitialized();

      expect(adapter.calls, contains('enable'));
      expect(service.status, DesktopAutostartStatus.active);
    });

    test('偏好关闭但系统已注册：按偏好同步注销', () async {
      final adapter = FakeAutostartAdapter()..systemEnabled = true;
      final store = FakeAutostartStore()
        ..values[kDesktopAutostartEnabledKey] = false;
      final service = _buildService(adapter: adapter, store: store);

      await service.ensureInitialized();

      expect(adapter.calls, contains('disable'));
      expect(service.status, DesktopAutostartStatus.disabled);
    });

    test('初始化读取静默启动偏好并回填 getter', () async {
      final adapter = FakeAutostartAdapter();
      final store = FakeAutostartStore()
        ..values[kDesktopAutostartSilentStartKey] = true;
      final service = _buildService(adapter: adapter, store: store);

      await service.ensureInitialized();

      expect(service.isSilentStart, isTrue);
    });

    test('重复 ensureInitialized 幂等：状态已一致不再重复注册', () async {
      final adapter = FakeAutostartAdapter()..systemEnabled = true;
      final store = FakeAutostartStore()
        ..values[kDesktopAutostartEnabledKey] = true;
      final service = _buildService(adapter: adapter, store: store);

      await service.ensureInitialized();
      await service.ensureInitialized();

      expect(adapter.calls.where((c) => c == 'enable').length, 0);
      expect(adapter.calls.where((c) => c == 'disable').length, 0);
    });
  });

  group('开关与偏好持久化', () {
    test('setEnabled(true) 持久化并注册；setEnabled(false) 持久化并注销', () async {
      final adapter = FakeAutostartAdapter();
      final store = FakeAutostartStore();
      final service = _buildService(adapter: adapter, store: store);
      await service.ensureInitialized();

      await service.setEnabled(true);
      expect(store.values[kDesktopAutostartEnabledKey], isTrue);
      expect(service.isEnabled, isTrue);
      expect(adapter.calls, contains('enable'));
      expect(service.status, DesktopAutostartStatus.active);

      await service.setEnabled(false);
      expect(store.values[kDesktopAutostartEnabledKey], isFalse);
      expect(service.isEnabled, isFalse);
      expect(adapter.calls, contains('disable'));
      expect(service.status, DesktopAutostartStatus.disabled);
    });

    test('setSilentStart 仅持久化，不触发任何系统自启调用', () async {
      final adapter = FakeAutostartAdapter();
      final store = FakeAutostartStore();
      final service = _buildService(adapter: adapter, store: store);
      await service.ensureInitialized();
      adapter.calls.clear();

      await service.setSilentStart(true);

      expect(store.values[kDesktopAutostartSilentStartKey], isTrue);
      expect(service.isSilentStart, isTrue);
      expect(adapter.calls, isEmpty);
    });
  });

  group('失败降级', () {
    test('enable 失败降级为 failed，保留内存偏好且不向外抛出', () async {
      final adapter = FakeAutostartAdapter()..failEnable = true;
      final store = FakeAutostartStore();
      final service = _buildService(adapter: adapter, store: store);

      await service.setEnabled(true);

      expect(service.status, DesktopAutostartStatus.failed);
      expect(service.lastError, isNotNull);
      expect(service.lastError, contains('enable failed'));
      expect(service.isEnabled, isTrue);
      expect(store.values[kDesktopAutostartEnabledKey], isTrue);
    });

    test('setup 失败状态为 failed 并记录原因', () async {
      final adapter = FakeAutostartAdapter()..failSetup = true;
      final service = _buildService(adapter: adapter);

      await service.ensureInitialized();

      expect(service.status, DesktopAutostartStatus.failed);
      expect(service.lastError, contains('setup failed'));
    });

    test('enable 曾失败后再次 setEnabled 不会卡死在 failed', () async {
      final adapter = FakeAutostartAdapter()..failEnable = true;
      final service = _buildService(adapter: adapter);
      await service.ensureInitialized();

      await service.setEnabled(true);
      expect(service.status, DesktopAutostartStatus.failed);

      adapter.failEnable = false;
      await service.setEnabled(true);
      expect(service.status, DesktopAutostartStatus.active);
      expect(service.lastError, isNull);
    });

    test('setSilentStart 中 setup 失败后未标记已初始化，恢复后可重试成功', () async {
      final adapter = FakeAutostartAdapter();
      final service = _buildService(adapter: adapter);
      await service.ensureInitialized();
      await service.setEnabled(true);
      expect(service.status, DesktopAutostartStatus.active);

      adapter.failSetup = true;
      await service.setSilentStart(true);
      expect(service.status, DesktopAutostartStatus.failed);

      adapter.failSetup = false;
      await service.setEnabled(true);
      expect(service.status, DesktopAutostartStatus.active);
      expect(adapter.setupArgs.last, <String>['--minimized']);
    });

    test('包含空格的 appPath 会自动包裹双引号', () async {
      final adapter = FakeAutostartAdapter();
      final service = DesktopAutostartService(
        adapter: adapter,
        store: FakeAutostartStore(),
        isWindows: true,
        appPath: r'C:\Program Files\InkPaper\inkpaper.exe',
      );

      await service.ensureInitialized();

      expect(
        adapter.setupPaths.single,
        r'"C:\Program Files\InkPaper\inkpaper.exe"',
      );
    });
  });

  group('平台短路与释放', () {
    test('非 Windows 环境短路，不调用适配器', () async {
      final adapter = FakeAutostartAdapter();
      final service = _buildService(adapter: adapter, isWindows: false);

      await service.ensureInitialized();
      await service.setEnabled(true);

      expect(service.isPlatformEnabled, isFalse);
      expect(service.status, DesktopAutostartStatus.disabled);
      expect(adapter.calls, isEmpty);
    });

    test('dispose 复位为 idle', () async {
      final adapter = FakeAutostartAdapter();
      final service = _buildService(adapter: adapter);
      await service.ensureInitialized();

      await service.dispose();

      expect(service.status, DesktopAutostartStatus.idle);
    });
  });
}
