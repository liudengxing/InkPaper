// ============================================================================
// WP-12 · Windows 开机自启服务（DesktopAutostartService）
//
// 对外接口：
//   - 枚举：[DesktopAutostartStatus]（idle / active / disabled / failed）
//   - 适配器：[DesktopAutostartAdapter]（真实实现 [LaunchAtStartupDesktopAutostartAdapter]）
//   - 存储：[DesktopAutostartStore]（生产实现 [SharedPreferencesDesktopAutostartStore]）
//   - 服务：[DesktopAutostartService]（单例 `instance`，可注入适配器 / 存储）
//
// 持久化两个偏好：「开机自启」[kDesktopAutostartEnabledKey] 与「静默启动到
// 托盘」[kDesktopAutostartSilentStartKey]。静默启动的运行时行为（启动参数 /
// 窗口显隐）由主控在 `main.dart` / 壳层消费，本服务只持久化并提供 getter。
//
// 设计口径：所有对 `launch_at_startup` 的调用都收口在适配器内；服务经注入
// 适配器与内存 fake 存储可在纯 Dart 单测中驱动，不触碰真实平台通道。非
// Windows 环境短路；适配器异常降级记录 [lastError]，不向外抛出。
//
// 状态同步策略（ensureInitialized）：以持久化偏好为准，与系统真实注册表
// 状态不一致时按偏好调用 enable / disable；系统侧失败不回滚偏好（保留用户
// 选择），状态降级为 [DesktopAutostartStatus.failed]，下次初始化再同步。
// ============================================================================

import 'dart:io';

import 'package:inkpaper/platform/platform_capabilities.dart';
import 'package:launch_at_startup/launch_at_startup.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 「开机自启」偏好持久化键。
const String kDesktopAutostartEnabledKey = 'desktop.autostart.enabled';

/// 「静默启动到托盘」偏好持久化键。
const String kDesktopAutostartSilentStartKey = 'desktop.autostart.silentStart';

/// 默认应用名（传给 `LaunchAtStartup.setup(appName:)`）。
const String kDesktopAutostartDefaultAppName = 'InkPaper';

/// 自启生命周期 / 可用状态。
enum DesktopAutostartStatus {
  /// 尚未初始化。
  idle,

  /// 已注册开机自启并处于活跃状态。
  active,

  /// 偏好关闭或运行环境不支持，未注册。
  disabled,

  /// 注册 / 注销失败（注册表异常 / 通道异常），已降级。
  failed,
}

/// 自启能力适配器抽象接口。
///
/// 生产实现 [LaunchAtStartupDesktopAutostartAdapter] 封装
/// `launch_at_startup` 0.3.1；测试侧注入 fake，保证不触发真实平台通道。
abstract class DesktopAutostartAdapter {
  /// 初始化插件（等价 `LaunchAtStartup.setup(appName:, appPath:, args:)`）。
  ///
  /// [args] 为随开机启动传给应用的参数（静默启动时为 `['--minimized']`）。
  Future<void> setup({
    required String appName,
    required String appPath,
    List<String> args = const <String>[],
  });

  /// 注册开机自启，返回系统侧是否成功。
  Future<bool> enable();

  /// 注销开机自启，返回系统侧是否成功。
  Future<bool> disable();

  /// 读取系统当前真实注册状态。
  Future<bool> isEnabled();
}

/// 自启偏好存储抽象接口。
abstract class DesktopAutostartStore {
  Future<bool?> readBool(String key);

  Future<void> writeBool(String key, bool value);
}

/// 生产实现：读写 [SharedPreferences]。
class SharedPreferencesDesktopAutostartStore implements DesktopAutostartStore {
  const SharedPreferencesDesktopAutostartStore();

  @override
  Future<bool?> readBool(String key) async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(key);
  }

  @override
  Future<void> writeBool(String key, bool value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(key, value);
  }
}

/// 桌面开机自启服务：单例 + 可替换适配器 / 存储。
class DesktopAutostartService {
  DesktopAutostartService({
    DesktopAutostartAdapter? adapter,
    DesktopAutostartStore? store,
    bool? isWindows,
    String? appName,
    String? appPath,
  })  : _adapter = adapter ?? LaunchAtStartupDesktopAutostartAdapter(),
        _store = store ?? const SharedPreferencesDesktopAutostartStore(),
        _platformEnabled = isWindows ?? PlatformCapabilities.isWindows,
        _appName = appName ?? kDesktopAutostartDefaultAppName,
        _appPath = appPath;

  /// 全局单例：主控在 `lib/main.dart` / 设置页装配时使用。
  static final DesktopAutostartService instance = DesktopAutostartService();

  final DesktopAutostartAdapter _adapter;
  final DesktopAutostartStore _store;
  final bool _platformEnabled;
  final String _appName;
  final String? _appPath;

  bool _preferenceEnabled = false;
  bool _silentStart = false;
  bool _initialized = false;
  DesktopAutostartStatus _status = DesktopAutostartStatus.idle;
  String? _lastError;

  /// 用户偏好是否开启开机自启。
  bool get isEnabled => _preferenceEnabled;

  /// 用户偏好是否静默启动到托盘。
  bool get isSilentStart => _silentStart;

  /// 当前运行环境是否具备开机自启能力（非 Windows 恒为 false）。
  bool get isPlatformEnabled => _platformEnabled;

  /// 当前生命周期 / 可用状态。
  DesktopAutostartStatus get status => _status;

  /// 最近一次系统侧失败原因（无失败为 null）。
  String? get lastError => _lastError;

  /// 初始化：读取两个偏好，以偏好为准同步系统注册表状态；非 Windows 短路。
  Future<void> ensureInitialized() async {
    if (!_platformEnabled) {
      _status = DesktopAutostartStatus.disabled;
      return;
    }

    _preferenceEnabled = await _readBool(kDesktopAutostartEnabledKey, false);
    _silentStart = await _readBool(kDesktopAutostartSilentStartKey, false);

    try {
      await _adapter.setup(
        appName: _appName,
        appPath: _resolveAppPath(),
        args: _resolveArgs(),
      );
    } on Object catch (error) {
      _status = DesktopAutostartStatus.failed;
      _lastError = error.toString();
      return;
    }

    bool systemEnabled;
    try {
      systemEnabled = await _adapter.isEnabled();
    } on Object catch (error) {
      _status = DesktopAutostartStatus.failed;
      _lastError = error.toString();
      return;
    }

    _initialized = true;
    if (systemEnabled != _preferenceEnabled) {
      await _applyEnabled(_preferenceEnabled);
    } else {
      _status = _preferenceEnabled
          ? DesktopAutostartStatus.active
          : DesktopAutostartStatus.disabled;
      _lastError = null;
    }
  }

  /// 开启 / 关闭开机自启：持久化偏好，并按需注册 / 注销系统项。
  Future<void> setEnabled(bool value) async {
    _preferenceEnabled = value;
    await _persistBool(kDesktopAutostartEnabledKey, value);

    if (!_platformEnabled) {
      _status = DesktopAutostartStatus.disabled;
      return;
    }
    final setupOk = await _ensureSetup();
    if (!setupOk) {
      return;
    }
    await _applyEnabled(value);
  }

  /// 写入「静默启动到托盘」偏好。
  ///
  /// 若已开启开机自启，会立即以新参数重新注册系统自启项，确保注册表命令行
  /// 中的 `--minimized` 与开关同步；未开启时仅复位初始化标记，下次开启生效。
  Future<void> setSilentStart(bool value) async {
    _silentStart = value;
    await _persistBool(kDesktopAutostartSilentStartKey, value);
    if (!_platformEnabled) {
      return;
    }
    _initialized = false;
    if (!_preferenceEnabled) {
      return;
    }
    try {
      await _adapter.setup(
        appName: _appName,
        appPath: _resolveAppPath(),
        args: _resolveArgs(),
      );
      _initialized = true;
      _lastError = null;
    } on Object catch (error) {
      _status = DesktopAutostartStatus.failed;
      _lastError = error.toString();
      return;
    }
    await _applyEnabled(true);
  }

  /// 复位服务状态；退出应用前由主控调用。
  Future<void> dispose() async {
    _initialized = false;
    _status = DesktopAutostartStatus.idle;
  }

  // ── 内部 ──────────────────────────────────────────────────────────────────

  String _resolveAppPath() {
    final path = _appPath ?? Platform.resolvedExecutable;
    if (path.contains(' ') && !(path.startsWith('"') && path.endsWith('"'))) {
      return '"$path"';
    }
    return path;
  }

  List<String> _resolveArgs() =>
      _silentStart ? const <String>['--minimized'] : const <String>[];

  Future<bool> _ensureSetup() async {
    if (_initialized) {
      return true;
    }
    try {
      await _adapter.setup(
        appName: _appName,
        appPath: _resolveAppPath(),
        args: _resolveArgs(),
      );
      _initialized = true;
      _lastError = null;
      return true;
    } on Object catch (error) {
      _status = DesktopAutostartStatus.failed;
      _lastError = error.toString();
      return false;
    }
  }

  Future<void> _applyEnabled(bool value) async {
    try {
      final ok = value ? await _adapter.enable() : await _adapter.disable();
      if (ok) {
        _status = value
            ? DesktopAutostartStatus.active
            : DesktopAutostartStatus.disabled;
        _lastError = null;
      } else {
        _status = DesktopAutostartStatus.failed;
        _lastError =
            'adapter returned false when ${value ? 'enabling' : 'disabling'}';
      }
    } on Object catch (error) {
      // 系统侧失败不回滚内存偏好 / 持久化偏好，保留用户选择；下次初始化再同步。
      _status = DesktopAutostartStatus.failed;
      _lastError = error.toString();
    }
  }

  Future<bool> _readBool(String key, bool fallback) async {
    try {
      return await _store.readBool(key) ?? fallback;
    } on Object {
      return fallback;
    }
  }

  Future<void> _persistBool(String key, bool value) async {
    try {
      await _store.writeBool(key, value);
    } on Object {
      // 写失败不影响内存态。
    }
  }
}

/// 真实适配器：封装 `launch_at_startup` 0.3.1。
///
/// 仅本类直接引用 `launch_at_startup`；服务层与测试侧不依赖该插件。
class LaunchAtStartupDesktopAutostartAdapter
    implements DesktopAutostartAdapter {
  LaunchAtStartupDesktopAutostartAdapter();

  @override
  Future<void> setup({
    required String appName,
    required String appPath,
    List<String> args = const <String>[],
  }) async {
    if (args.isEmpty) {
      launchAtStartup.setup(appName: appName, appPath: appPath);
    } else {
      launchAtStartup.setup(appName: appName, appPath: appPath, args: args);
    }
  }

  @override
  Future<bool> enable() => launchAtStartup.enable();

  @override
  Future<bool> disable() => launchAtStartup.disable();

  @override
  Future<bool> isEnabled() => launchAtStartup.isEnabled();
}
