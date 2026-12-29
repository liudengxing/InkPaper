// ============================================================================
// WP-04 · 全局速记热键服务（DesktopHotkeyService）
//
// 对外接口：
//   - 枚举：[DesktopHotkeyStatus]（idle / active / disabled / failed）
//   - 适配器：[DesktopHotkeyAdapter]（真实实现 [HotkeyManagerDesktopHotkeyAdapter]）
//   - 存储：[DesktopHotkeyStore]（生产实现 [SharedPreferencesDesktopHotkeyStore]）
//   - 服务：[DesktopHotkeyService]（单例 `instance`，回调注入）
//
// 默认热键 Ctrl+Shift+N（system scope）唤起窗口并新建速记；注册失败（被其他
// 应用占用等）不崩溃，降级为 [DesktopHotkeyStatus.failed] 并记录 [lastError]。
// 非 Windows 环境短路；重复初始化幂等。
//
// 设计口径：所有对 `hotkey_manager` 的调用都收口在适配器内；服务经注入适配器
// 与 fake 存储可在纯 Dart 单测中驱动，不触碰真实平台通道。
// ============================================================================

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:hotkey_manager/hotkey_manager.dart';
import 'package:inkpaper/platform/platform_capabilities.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 热键偏好持久化键（统一 `desktop.hotkey.` 前缀）。
const String kDesktopHotkeyQuickCaptureKey =
    'desktop.hotkey.quickCaptureEnabled';

/// 热键生命周期 / 可用状态。
enum DesktopHotkeyStatus {
  /// 尚未初始化。
  idle,

  /// 已注册并处于活跃状态。
  active,

  /// 偏好关闭或运行环境不支持，未注册。
  disabled,

  /// 注册失败（被占用 / 通道异常），已降级。
  failed,
}

/// 热键能力适配器抽象接口。
///
/// 生产实现 [HotkeyManagerDesktopHotkeyAdapter] 封装 `hotkey_manager` 0.2.3；
/// 测试侧注入 fake，保证不触发真实平台通道。
abstract class DesktopHotkeyAdapter {
  Future<void> ensureInitialized();

  Future<void> register(Object hotKey, {required VoidCallback onTrigger});

  Future<void> unregister(Object hotKey);

  Future<void> unregisterAll();
}

/// 热键偏好存储抽象接口。
abstract class DesktopHotkeyStore {
  Future<bool?> readBool(String key);

  Future<void> writeBool(String key, bool value);
}

/// 生产实现：读写 [SharedPreferences]。
class SharedPreferencesDesktopHotkeyStore implements DesktopHotkeyStore {
  const SharedPreferencesDesktopHotkeyStore();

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

/// 桌面全局热键服务：单例 + 回调注入 + 可替换适配器 / 存储。
class DesktopHotkeyService {
  DesktopHotkeyService({
    DesktopHotkeyAdapter? adapter,
    DesktopHotkeyStore? store,
    bool? isWindows,
    HotKey? hotKey,
    this.onQuickCapture,
  })  : _adapter = adapter ?? HotkeyManagerDesktopHotkeyAdapter(),
        _store = store ?? const SharedPreferencesDesktopHotkeyStore(),
        _platformEnabled = isWindows ?? PlatformCapabilities.isWindows,
        _hotKey = hotKey ?? defaultQuickCaptureHotKey;

  /// 全局单例：主控在 `lib/main.dart` / 壳层装配时使用。
  static final DesktopHotkeyService instance = DesktopHotkeyService();

  /// 默认速记热键：Ctrl+Shift+N（system scope）。
  static HotKey get defaultQuickCaptureHotKey => HotKey(
        key: LogicalKeyboardKey.keyN,
        modifiers: <HotKeyModifier>[
          HotKeyModifier.control,
          HotKeyModifier.shift,
        ],
      );

  final DesktopHotkeyAdapter _adapter;
  final DesktopHotkeyStore _store;
  final bool _platformEnabled;
  final HotKey _hotKey;

  bool _preferenceEnabled = true;
  bool _registered = false;
  DesktopHotkeyStatus _status = DesktopHotkeyStatus.idle;
  String? _lastError;
  Future<void>? _initFuture;
  Future<void> _opChain = Future<void>.value();

  Future<void> _serialize(Future<void> Function() action) {
    final next = _opChain.then((_) => action());
    _opChain = next.then<void>((_) {}, onError: (Object _) {});
    return next;
  }

  /// 热键触发回调（主控接唤起窗口 + 新建速记 / 悬浮速记框）。
  VoidCallback? onQuickCapture;

  /// 当前运行环境是否具备全局热键能力（非 Windows 恒为 false）。
  bool get isPlatformEnabled => _platformEnabled;

  /// 用户偏好是否开启速记热键。
  bool get isEnabled => _preferenceEnabled;

  /// 当前热键是否已注册。
  bool get isActive => _registered;

  /// 当前生命周期 / 可用状态。
  DesktopHotkeyStatus get status => _status;

  /// 最近一次注册失败原因（无失败为 null）。
  String? get lastError => _lastError;

  /// 当前使用的热键定义（供设置页展示 / 未来自定义）。
  HotKey get hotKey => _hotKey;

  /// 初始化：读取偏好，开启状态下注册热键；非 Windows 或偏好关闭短路。
  /// 并发调用共享同一次初始化，且与 `setEnabled` / `dispose` 严格串行化。
  Future<void> ensureInitialized() {
    if (!_platformEnabled) {
      _status = DesktopHotkeyStatus.disabled;
      return Future<void>.value();
    }
    final inFlight = _initFuture;
    if (inFlight != null) {
      return inFlight;
    }
    final future = _serialize(() async {
      try {
        _preferenceEnabled = await _readPreference();
        if (!_preferenceEnabled) {
          _status = DesktopHotkeyStatus.disabled;
          return;
        }
        await _register();
      } finally {
        _initFuture = null;
      }
    });
    _initFuture = future;
    return future;
  }

  /// 开启 / 关闭速记热键：持久化偏好，并按需注册 / 注销。
  Future<void> setEnabled(bool value) => _serialize(() async {
        _preferenceEnabled = value;
        await _persistPreference(value);
        if (!_platformEnabled) {
          _status = DesktopHotkeyStatus.disabled;
          return;
        }
        if (value) {
          await _register();
        } else {
          await _unregister();
          _status = DesktopHotkeyStatus.disabled;
        }
      });

  /// 注入触发回调。
  void configureCallbacks({VoidCallback? onQuickCapture}) {
    this.onQuickCapture = onQuickCapture;
  }

  /// 注销热键并释放适配器；退出应用前由主控调用。
  Future<void> dispose() => _serialize(() async {
        await _unregister();
        try {
          await _adapter.unregisterAll();
        } on Object {
          // 释放阶段异常忽略。
        }
        _registered = false;
        _status = DesktopHotkeyStatus.idle;
      });

  // ── 内部 ────────────────────────────────────────────────────────────────

  Future<void> _register() async {
    if (_registered) {
      return;
    }
    try {
      await _adapter.ensureInitialized();
      await _adapter.register(
        _hotKey,
        onTrigger: () => onQuickCapture?.call(),
      );
      _registered = true;
      _status = DesktopHotkeyStatus.active;
      _lastError = null;
    } on Object catch (e) {
      // 被其他应用占用 / 通道异常：降级为 failed，不向调用方抛异常。
      _registered = false;
      _status = DesktopHotkeyStatus.failed;
      _lastError = e.toString();
    }
  }

  Future<void> _unregister() async {
    if (!_registered) {
      return;
    }
    // 在 await 原生 unregister 之前先复位标志，防止重复注销命中
    // hotkey_manager_windows C++ map::at 抛出 std::out_of_range 终止进程。
    _registered = false;
    try {
      await _adapter.unregister(_hotKey);
    } on Object {
      // 注销失败忽略。
    }
  }

  Future<bool> _readPreference() async {
    try {
      return await _store.readBool(kDesktopHotkeyQuickCaptureKey) ?? true;
    } on Object {
      return true;
    }
  }

  Future<void> _persistPreference(bool value) async {
    try {
      await _store.writeBool(kDesktopHotkeyQuickCaptureKey, value);
    } on Object {
      // 写失败不影响内存态。
    }
  }
}

/// 真实适配器：封装 `hotkey_manager` 0.2.3。
///
/// 仅本类直接引用 `hotkey_manager`；服务层与测试侧不依赖该插件。
class HotkeyManagerDesktopHotkeyAdapter implements DesktopHotkeyAdapter {
  HotkeyManagerDesktopHotkeyAdapter();

  @override
  Future<void> ensureInitialized() async {}

  @override
  Future<void> register(
    Object hotKey, {
    required VoidCallback onTrigger,
  }) async {
    await hotKeyManager.register(
      hotKey as HotKey,
      keyDownHandler: (_) => onTrigger(),
    );
  }

  @override
  Future<void> unregister(Object hotKey) async {
    await hotKeyManager.unregister(hotKey as HotKey);
  }

  @override
  Future<void> unregisterAll() async {
    await hotKeyManager.unregisterAll();
  }
}
