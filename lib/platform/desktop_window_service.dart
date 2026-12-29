import 'dart:async';
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:inkpaper/platform/platform_capabilities.dart';
// ignore: depend_on_referenced_packages
import 'package:screen_retriever/screen_retriever.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:window_manager/window_manager.dart';

/// WP-03：桌面窗口服务（单实例由原生层 `windows/runner/main.cpp` 的互斥锁保证；
/// 本模块负责窗口几何记忆、多屏安全校验与关闭防丢拦截）。
///
/// ## 对外接口一览
///
/// - [DesktopWindowService]：主服务。
///   - 构造可注入 [DesktopWindowAdapter]（窗口适配器）与 [DesktopWindowStore]
///     （持久化存储）；测试可注入 fake，不触碰真实插件通道。
///   - `ensureInitialized`：初始化插件、读取关闭偏好、注册关闭监听、拦截关闭信号。
///   - `applyRestoredGeometry`：恢复上次位置 / 尺寸 / 最大化状态（含越界回退）。
///   - `configureCloseHandlers`：注入编辑器防抖落盘回调、退出回调、最小化到托盘回调。
///   - `setCloseAction` / `closeAction`：读取 / 写入关闭行为偏好。
///   - `persistCurrentGeometry`：把当前几何落盘（关闭前由服务内部调用，也可供主控在
///     窗口拖拽 / 缩放结束后主动调用）。
///   - `dispose`：移除监听，释放适配器引用。
/// - [DesktopWindowAdapter]：真实窗口能力抽象接口，生产实现为
///   [WindowManagerDesktopWindowAdapter]（封装 window_manager 0.5.2 经典 API）。
/// - [DesktopWindowStore]：持久化存储抽象接口，生产实现为
///   [SharedPreferencesDesktopWindowStore]。
/// - [DesktopCloseAction]：关闭行为枚举（退出 / 最小化到托盘）。
///
/// ## 主控在 `lib/main.dart` 的接线方式
///
/// 1. `WidgetsFlutterBinding.ensureInitialized()` 之后、`runApp` 之前：
///    ```dart
///    await DesktopWindowService.instance.ensureInitialized();
///    ```
/// 2. `runApp(...)` 之后（首帧就绪、`waitUntilReadyToShow` 时机）恢复几何并显示：
///    ```dart
///    await DesktopWindowService.instance.applyRestoredGeometry();
///    ```
/// 3. 编辑区防抖落盘能力可用后，注入关闭流程所需回调（主控从编辑区控制器取
///    `flushSave`；托盘 / 退出回调按 WP-04 托盘服务落地后再接）：
///    ```dart
///    DesktopWindowService.instance.configureCloseHandlers(
///      flushSave: editorController.flushSave,
///      onMinimizeToTray: () => trayService.hideToTray(),
///      onExit: () => appProvider.shutdown(),
///    );
///    ```
/// 关闭拦截由本服务内部监听 `WindowListener.onWindowClose` 完成：先带超时执行
/// `flushSave`，再按持久化偏好走「退出」或「最小化到托盘」，流程进行中重复触发
/// 关闭不会二次执行。

/// 关闭窗口时的用户偏好动作。
enum DesktopCloseAction {
  /// 直接退出应用（默认行为）。
  exit,

  /// 最小化到系统托盘（WP-04 托盘服务落地后由回调接住）。
  minimizeToTray;

  /// 从持久化字符串还原；未知 / 空值一律回退到 [DesktopCloseAction.exit]。
  factory DesktopCloseAction.fromString(String? value) {
    return value == DesktopCloseAction.minimizeToTray.name
        ? DesktopCloseAction.minimizeToTray
        : DesktopCloseAction.exit;
  }
}

/// 桌面窗口持久化存储接口。
///
/// 抽象出来是为了让服务可以用内存 fake 注入做单测，而不必依赖
/// `SharedPreferences.getInstance()` 的平台通道；生产实现默认走 [SharedPreferences]。
abstract class DesktopWindowStore {
  Future<double?> readDouble(String key);

  Future<void> writeDouble(String key, double value);

  Future<bool?> readBool(String key);

  Future<void> writeBool(String key, bool value);

  Future<String?> readString(String key);

  Future<void> writeString(String key, String value);
}

/// 生产实现：读写 [SharedPreferences]。
class SharedPreferencesDesktopWindowStore implements DesktopWindowStore {
  const SharedPreferencesDesktopWindowStore();

  @override
  Future<double?> readDouble(String key) async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getDouble(key);
  }

  @override
  Future<void> writeDouble(String key, double value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble(key, value);
  }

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

  @override
  Future<String?> readString(String key) async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(key);
  }

  @override
  Future<void> writeString(String key, String value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(key, value);
  }
}

/// 窗口事件监听抽象（解耦 window_manager 的 `WindowListener` mixin）。
// ignore: one_member_abstracts
abstract class DesktopWindowListener {
  /// 原生关闭信号触发时回调。
  void onWindowClose();

  /// 窗口最大化（含双击标题栏 / 系统菜单 / Snap）时回调。
  void onWindowMaximize();

  /// 窗口退出最大化（还原）时回调。
  void onWindowUnmaximize();
}

/// 真实窗口能力抽象接口。
///
/// 所有对 `windowManager` 的调用都必须经过本接口；生产实现
/// [WindowManagerDesktopWindowAdapter] 封装 window_manager 0.5.2 经典 API，
/// 测试侧用 fake 实现，保证不触发真实平台通道。
abstract class DesktopWindowAdapter {
  Future<void> ensureInitialized();

  Future<void> waitUntilReadyToShow();

  Future<Rect> getBounds();

  Future<void> setBounds(Rect bounds);

  Future<void> setSize(Size size);

  Future<void> setMinimumSize(Size size);

  Future<bool> isMaximized();

  Future<bool> isMinimized();

  Future<void> maximize();

  Future<void> unmaximize();

  Future<void> minimize();

  Future<void> startDragging();

  /// 隐藏原生标题栏（保留系统窗口边框与阴影，改用自绘纸本标题栏）。
  Future<void> setTitleBarStyleHidden();

  Future<void> show();

  Future<void> hide();

  Future<void> focus();

  Future<void> destroy();

  Future<void> setPreventClose(bool preventClose);

  /// 当前所有显示器的可视区域（逻辑像素）；首项作为主显示器。
  Future<List<Rect>> getDisplayAreas();

  void addListener(DesktopWindowListener listener);

  void removeListener(DesktopWindowListener listener);
}

/// window_manager 0.5.2 经典 API 适配器（0.6.0 nativeapi 破坏性重写未使用）。
class WindowManagerDesktopWindowAdapter implements DesktopWindowAdapter {
  WindowManagerDesktopWindowAdapter();

  final Map<DesktopWindowListener, _WindowManagerListenerDelegate> _delegates =
      {};

  @override
  Future<void> ensureInitialized() => windowManager.ensureInitialized();

  @override
  Future<void> waitUntilReadyToShow() => windowManager.waitUntilReadyToShow();

  @override
  Future<Rect> getBounds() => windowManager.getBounds();

  @override
  Future<void> setBounds(Rect bounds) => windowManager.setBounds(bounds);

  @override
  Future<void> setSize(Size size) => windowManager.setSize(size);

  @override
  Future<void> setMinimumSize(Size size) => windowManager.setMinimumSize(size);

  @override
  Future<bool> isMaximized() => windowManager.isMaximized();

  @override
  Future<bool> isMinimized() => windowManager.isMinimized();

  @override
  Future<void> maximize() => windowManager.maximize();

  @override
  Future<void> unmaximize() => windowManager.unmaximize();

  @override
  Future<void> minimize() => windowManager.minimize();

  @override
  Future<void> startDragging() => windowManager.startDragging();

  @override
  Future<void> setTitleBarStyleHidden() => windowManager.setTitleBarStyle(
        TitleBarStyle.hidden,
        windowButtonVisibility: false,
      );

  @override
  Future<void> show() => windowManager.show();

  @override
  Future<void> hide() => windowManager.hide();

  @override
  Future<void> focus() => windowManager.focus();

  @override
  Future<void> destroy() => windowManager.destroy();

  @override
  Future<void> setPreventClose(bool preventClose) =>
      windowManager.setPreventClose(preventClose);

  @override
  Future<List<Rect>> getDisplayAreas() async {
    final displays = await screenRetriever.getAllDisplays();
    return displays
        .map((display) {
          final position = display.visiblePosition ?? Offset.zero;
          final size = display.visibleSize ?? display.size;
          return Rect.fromLTWH(
            position.dx,
            position.dy,
            size.width,
            size.height,
          );
        })
        .where((area) => area.width > 0 && area.height > 0)
        .toList();
  }

  @override
  void addListener(DesktopWindowListener listener) {
    final delegate = _WindowManagerListenerDelegate(listener);
    _delegates[listener] = delegate;
    windowManager.addListener(delegate);
  }

  @override
  void removeListener(DesktopWindowListener listener) {
    final delegate = _delegates.remove(listener);
    if (delegate != null) {
      windowManager.removeListener(delegate);
    }
  }
}

/// 把 [DesktopWindowListener] 委托桥接成 window_manager 的 [WindowListener]。
class _WindowManagerListenerDelegate with WindowListener {
  _WindowManagerListenerDelegate(this._delegate);

  final DesktopWindowListener _delegate;

  @override
  void onWindowClose() => _delegate.onWindowClose();

  @override
  void onWindowMaximize() => _delegate.onWindowMaximize();

  @override
  void onWindowUnmaximize() => _delegate.onWindowUnmaximize();
}

/// 桌面窗口服务：几何记忆 + 多屏安全校验 + 关闭防丢拦截。
///
/// 非 Windows 环境（Android / iOS / 测试环境）下所有适配器调用自动短路，
/// 不会触碰真实插件通道，避免 `MissingPluginException`。
class DesktopWindowService {
  DesktopWindowService({
    DesktopWindowAdapter? adapter,
    DesktopWindowStore? store,
    this.flushTimeout = const Duration(seconds: 2),
    Future<void> Function()? flushSave,
    Future<void> Function()? onMinimizeToTray,
    Future<void> Function()? onExit,
    bool? isWindows,
  })  : _adapter = adapter ?? WindowManagerDesktopWindowAdapter(),
        _store = store ?? const SharedPreferencesDesktopWindowStore(),
        _enabled = isWindows ?? PlatformCapabilities.isWindows,
        _flushSave = flushSave,
        _onMinimizeToTray = onMinimizeToTray,
        _onExit = onExit;

  /// 全局单例：主控在 `lib/main.dart` 接线时使用。
  static final DesktopWindowService instance = DesktopWindowService();

  /// 默认窗口尺寸（对齐审美规范 4.1：1360 × 860）。
  static const Size defaultWindowSize = Size(1360, 860);

  /// 最小窗口尺寸（对齐审美规范 4.1：960 × 600）。
  static const Size minimumWindowSize = Size(960, 600);

  // ── 持久化 key（统一 `desktop.window.` 前缀，避免与既有偏好串键） ──────────
  static const String keyX = 'desktop.window.x';
  static const String keyY = 'desktop.window.y';
  static const String keyWidth = 'desktop.window.width';
  static const String keyHeight = 'desktop.window.height';
  static const String keyMaximized = 'desktop.window.maximized';
  static const String keyCloseAction = 'desktop.window.closeAction';

  final DesktopWindowAdapter _adapter;
  final DesktopWindowStore _store;

  /// 当前运行环境是否为桌面 Windows 宿主；false 时服务全部短路。
  final bool _enabled;

  /// `flushSave` 兜底超时：超时 / 抛异常都继续走关闭流程，不卡死窗口。
  final Duration flushTimeout;

  Future<void> Function()? _flushSave;
  Future<void> Function()? _onMinimizeToTray;
  Future<void> Function()? _onExit;

  bool _initialized = false;
  bool _closing = false;
  bool _pendingMaximizeOnShow = false;
  DesktopCloseAction _closeAction = DesktopCloseAction.exit;

  /// 窗口最大化状态（标题栏「最大化 / 还原」按钮图标随此值切换）。
  ///
  /// 启动恢复时按持久化状态初始化，之后由 `onWindowMaximize` /
  /// `onWindowUnmaximize` 通知以及 [toggleMaximizeWindow] 同步更新。
  final ValueNotifier<bool> isMaximizedNotifier = ValueNotifier<bool>(false);

  /// 当前关闭行为偏好（默认退出）。
  DesktopCloseAction get closeAction => _closeAction;

  /// 当前是否处于最大化状态。
  bool get isMaximized => isMaximizedNotifier.value;

  /// 关闭流程是否正在进行（防重入判定用）。
  bool get isClosing => _closing;

  /// 内部关闭事件监听：桥接适配器回调到 [_handleWindowClose]。
  late final _ServiceCloseListener _closeListener = _ServiceCloseListener(this);

  /// 初始化窗口插件、读取关闭偏好、注册关闭监听并拦截原生关闭信号。
  ///
  /// 非 Windows 环境直接短路；重复调用幂等。
  Future<void> ensureInitialized() async {
    if (!_enabled || _initialized) {
      return;
    }
    await _adapter.ensureInitialized();
    await _loadClosePreference();
    _adapter.addListener(_closeListener);
    await _adapter.setPreventClose(true);
    _initialized = true;
  }

  /// 恢复上次保存的窗口位置 / 尺寸 / 最大化状态；越界则居中回退默认尺寸。
  ///
  /// 应在 `runApp` 之后、首帧就绪时机调用；内部会 `waitUntilReadyToShow`、
  /// 应用几何、按需最大化。`showOnReady` 为 true 时最后 `show()` + `focus()`；
  /// 为 false（开机静默启动 `--minimized`）时仅 `hide()`，不闪现窗口或抢焦点。
  Future<void> applyRestoredGeometry({bool showOnReady = true}) async {
    if (!_enabled) {
      return;
    }
    final areas = await _safeGetDisplayAreas();
    final stored = await _readStoredBounds();
    final maximized = await _readStoredMaximized();

    final resolved = resolveRestoredBounds(
      stored: stored,
      displays: areas,
    );

    // 自绘纸本标题栏：隐藏原生标题栏（仅改样式，不动 Win32 窗口类名与标题，
    // WP-03 的 FindWindowW 单实例唤起不受影响）。
    if (showOnReady) {
      _pendingMaximizeOnShow = false;
      var appliedMaximized = maximized;
      try {
        await _adapter.waitUntilReadyToShow();
        await _adapter.setMinimumSize(minimumWindowSize);
        await _adapter.setTitleBarStyleHidden();
        await _adapter.setBounds(resolved);
        if (maximized) {
          await _adapter.maximize();
        }
      } on Object {
        // 即使 waitUntilReadyToShow / 隐藏标题栏 / 恢复边界 / 最大化任一步抛错，
        // 也要继续显示并聚焦窗口，避免窗口永久停留在隐藏状态。
        appliedMaximized = false;
      } finally {
        isMaximizedNotifier.value = appliedMaximized;
        try {
          await _adapter.show();
        } on Object {
          // 忽略。
        }
        try {
          await _adapter.focus();
        } on Object {
          // 忽略。
        }
      }
    } else {
      await _adapter.waitUntilReadyToShow();
      await _adapter.setMinimumSize(minimumWindowSize);
      await _adapter.setTitleBarStyleHidden();
      await _adapter.setBounds(resolved);
      // 静默启动时不在 hide 之前触发 maximize，避免 Windows 上
      // PostMessage(SC_MAXIMIZE) 与 SW_HIDE 竞态闪现窗口；改为首次显示时应用。
      _pendingMaximizeOnShow = maximized;
      isMaximizedNotifier.value = maximized;
      await _adapter.hide();
    }
  }

  /// 标题栏「最小化」按钮：走原生最小化（不进托盘）。
  Future<void> minimizeWindow() async {
    if (!_enabled) {
      return;
    }
    try {
      await _adapter.minimize();
    } on Object {
      // 平台通道不可用（测试环境）时静默忽略。
    }
  }

  /// 标题栏「最大化 / 还原」按钮：切换最大化状态并同步 [isMaximizedNotifier]。
  Future<void> toggleMaximizeWindow() async {
    if (!_enabled) {
      return;
    }
    try {
      final maximized = await _adapter.isMaximized();
      if (maximized) {
        await _adapter.unmaximize();
      } else {
        await _adapter.maximize();
      }
      isMaximizedNotifier.value = !maximized;
    } on Object {
      // 平台通道不可用（测试环境）时静默忽略。
    }
  }

  /// 标题栏空白区拖动 / 双击：交给原生开始拖动窗口。
  Future<void> startDraggingWindow() async {
    if (!_enabled) {
      return;
    }
    try {
      await _adapter.startDragging();
    } on Object {
      // 忽略。
    }
  }

  /// 从托盘 / 全局热键唤起：显示并聚焦主窗口。
  Future<void> showAndFocus() async {
    if (!_enabled) {
      return;
    }
    try {
      await _adapter.show();
      if (_pendingMaximizeOnShow) {
        _pendingMaximizeOnShow = false;
        await _adapter.maximize();
        isMaximizedNotifier.value = true;
      }
      await _adapter.focus();
    } on Object {
      // 忽略。
    }
  }

  /// 关闭到托盘：窗口隐藏（进程与界面状态保留）。
  Future<void> hideWindow() async {
    if (!_enabled) {
      return;
    }
    try {
      await _adapter.hide();
    } on Object {
      // 忽略。
    }
  }

  /// 自绘标题栏关闭按钮：复用关闭防丢流程（Alt+F4 / 原生关闭走同一条路径）。
  Future<void> requestClose() async {
    if (!_enabled) {
      return;
    }
    await _handleWindowClose();
  }

  /// 主动同步一次最大化状态（例如从托盘还原后兜底校准）。
  Future<bool> refreshMaximized() async {
    if (!_enabled) {
      return isMaximizedNotifier.value;
    }
    try {
      final maximized = await _adapter.isMaximized();
      isMaximizedNotifier.value = maximized;
      return maximized;
    } on Object {
      return isMaximizedNotifier.value;
    }
  }

  /// 真正销毁窗口（托盘「退出」等不经过原生关闭信号的退出路径使用）。
  Future<void> destroyWindow() async {
    if (!_enabled) {
      return;
    }
    try {
      await _adapter.destroy();
    } on Object {
      // 窗口已销毁 / 通道不可用时忽略。
    }
  }

  /// 强制退出应用：跳过「最小化到托盘」偏好，保存几何并带超时执行
  /// `flushSave` / `onExit` 后解除关闭拦截并销毁窗口。
  Future<void> forceExit() async {
    if (!_enabled || _closing) {
      return;
    }
    _closing = true;
    try {
      final snapshot = await _captureGeometry();
      try {
        await _adapter.hide();
      } on Object {
        // 隐藏失败不阻断退出流程。
      }
      await Future.wait<void>([
        if (snapshot != null) _writeGeometry(snapshot),
        _runFlushSaveSafely(),
      ]);
      await _runCallbackSafelyWithTimeout(_onExit);
      try {
        await _adapter.setPreventClose(false);
      } on Object {
        // 解除关闭拦截失败不阻断销毁窗口。
      }
      await _adapter.destroy();
    } on Object {
      _closing = false;
    }
  }

  /// 注入关闭流程所需回调。
  ///
  /// [flushSave]：编辑器防抖落盘回调（关闭前 await，带 [flushTimeout] 兜底）。
  /// [onMinimizeToTray]：偏好为最小化到托盘时执行；缺省则偏好回退为退出。
  /// [onExit]：真正退出前执行的收尾回调（如断开同步、写运行态）；缺省直接销毁窗口。
  void configureCloseHandlers({
    required Future<void> Function() flushSave,
    Future<void> Function()? onMinimizeToTray,
    Future<void> Function()? onExit,
  }) {
    _flushSave = flushSave;
    _onMinimizeToTray = onMinimizeToTray;
    _onExit = onExit;
  }

  /// 持久化关闭行为偏好。
  Future<void> setCloseAction(DesktopCloseAction action) async {
    _closeAction = action;
    unawaited(_persistString(keyCloseAction, action.name));
  }

  /// 读取当前窗口几何并落盘；存储 / 适配器异常一律忽略，不回滚内存态。
  Future<void> persistCurrentGeometry() async {
    if (!_enabled) {
      return;
    }
    final snapshot = await _captureGeometry();
    if (snapshot != null) {
      await _writeGeometry(snapshot);
    }
  }

  Future<({Rect bounds, bool maximized, bool minimized})?>
      _captureGeometry() async {
    try {
      final bounds = await _adapter.getBounds();
      final maximized = await _adapter.isMaximized();
      final minimized = await _adapter.isMinimized();
      return (bounds: bounds, maximized: maximized, minimized: minimized);
    } on Object {
      return null;
    }
  }

  Future<void> _writeGeometry(
    ({Rect bounds, bool maximized, bool minimized}) snapshot,
  ) async {
    try {
      // 最小化时 Windows 返回 (-32000, -32000) 坐标，绝不能覆写正常窗口位置；
      // 最大化时若已有正常尺寸记录则仅保存 maximized 标记，保留还原前的正常边界。
      final isMinimizedCoords = snapshot.minimized ||
          snapshot.bounds.left <= -10000 ||
          snapshot.bounds.top <= -10000;
      final hasStoredBounds =
          snapshot.maximized && (await _readStoredBounds()) != null;
      final shouldWriteBounds = !isMinimizedCoords && !hasStoredBounds;
      await Future.wait<void>([
        if (shouldWriteBounds) ...<Future<void>>[
          _store.writeDouble(keyX, snapshot.bounds.left),
          _store.writeDouble(keyY, snapshot.bounds.top),
          _store.writeDouble(keyWidth, snapshot.bounds.width),
          _store.writeDouble(keyHeight, snapshot.bounds.height),
        ],
        _store.writeBool(keyMaximized, snapshot.maximized),
      ]);
    } on Object {
      // 写失败不回滚内存态：下次启动再回默认即可。
    }
  }

  /// 移除适配器监听；应用退出前可调用，避免回调悬空。
  Future<void> dispose() async {
    if (!_enabled) {
      return;
    }
    _adapter.removeListener(_closeListener);
    _initialized = false;
  }

  // ── 关闭流程 ──────────────────────────────────────────────────────────────

  Future<void> _handleWindowClose() async {
    // 防重入：关闭流程进行中再次触发关闭，直接返回，不重复执行。
    if (_closing) {
      return;
    }
    _closing = true;
    try {
      final snapshot = await _captureGeometry();
      // 先立即隐藏窗口再落盘和执行回调，消除点击关闭时的卡顿感。
      try {
        await _adapter.hide();
      } on Object {
        // 隐藏失败不阻断关闭流程。
      }
      await Future.wait<void>([
        if (snapshot != null) _writeGeometry(snapshot),
        _runFlushSaveSafely(),
      ]);
      if (_shouldMinimizeToTray()) {
        await _runCallbackSafelyWithTimeout(_onMinimizeToTray);
        // 托盘路径下进程存活，复位重入标记以便下一次关闭仍可拦截。
        _closing = false;
      } else {
        await _runCallbackSafelyWithTimeout(_onExit);
        try {
          await _adapter.setPreventClose(false);
        } on Object {
          // 解除关闭拦截失败不阻断销毁窗口。
        }
        await _adapter.destroy();
      }
    } on Object {
      // 关闭流程自身异常也不能卡死窗口；复位重入标记，交还原生默认行为。
      _closing = false;
    }
  }

  bool _shouldMinimizeToTray() =>
      _closeAction == DesktopCloseAction.minimizeToTray &&
      _onMinimizeToTray != null;

  Future<void> _runFlushSaveSafely() async {
    final flushSave = _flushSave;
    if (flushSave == null) {
      return;
    }
    try {
      await flushSave().timeout(flushTimeout);
    } on Object {
      // 超时（TimeoutException）或落盘抛异常：继续走关闭流程，不卡死窗口。
    }
  }

  Future<void> _runCallbackSafelyWithTimeout(
    Future<void> Function()? callback,
  ) async {
    if (callback == null) {
      return;
    }
    try {
      await callback().timeout(flushTimeout);
    } on Object {
      // 超时或收尾回调异常不阻断后续关闭动作。
    }
  }

  // ── 持久化读取 ────────────────────────────────────────────────────────────

  Future<void> _loadClosePreference() async {
    try {
      final raw = await _store.readString(keyCloseAction);
      _closeAction = DesktopCloseAction.fromString(raw);
    } on Object {
      _closeAction = DesktopCloseAction.exit;
    }
  }

  Future<Rect?> _readStoredBounds() async {
    try {
      final x = await _store.readDouble(keyX);
      final y = await _store.readDouble(keyY);
      final width = await _store.readDouble(keyWidth);
      final height = await _store.readDouble(keyHeight);
      if (x == null || y == null || width == null || height == null) {
        return null;
      }
      return Rect.fromLTWH(x, y, width, height);
    } on Object {
      return null;
    }
  }

  Future<bool> _readStoredMaximized() async {
    try {
      return await _store.readBool(keyMaximized) ?? false;
    } on Object {
      return false;
    }
  }

  Future<List<Rect>> _safeGetDisplayAreas() async {
    try {
      return await _adapter.getDisplayAreas();
    } on Object {
      return const <Rect>[];
    }
  }

  Future<void> _persistString(String key, String value) async {
    try {
      await _store.writeString(key, value);
    } on Object {
      // 写失败忽略。
    }
  }

  // ── 纯几何逻辑（可脱离适配器 / 存储单测） ──────────────────────────────────

  /// 依据已保存几何与当前显示器可视区域，解析出启动时应应用的窗口边界。
  ///
  /// - [stored] 为空（首次启动 / 缺字段）：回退 [defaultSize] 居中于主显示器。
  /// - 宽 / 高低于 [minSize]：钳制到 [minSize] 下限。
  /// - 窗口与任一显示器可视区域重叠不足 25%（如显示器已拔掉、坐标落在
  ///   已不存在的屏幕上）：回退 [defaultSize] 居中。
  static Rect resolveRestoredBounds({
    required Rect? stored,
    required List<Rect> displays,
    Size minSize = minimumWindowSize,
    Size defaultSize = defaultWindowSize,
  }) {
    Rect fallback() {
      final primary = displays.isEmpty
          ? Rect.fromLTWH(0, 0, defaultSize.width, defaultSize.height)
          : displays.first;
      final center = primary.center;
      return Rect.fromLTWH(
        center.dx - defaultSize.width / 2,
        center.dy - defaultSize.height / 2,
        defaultSize.width,
        defaultSize.height,
      );
    }

    if (stored == null ||
        stored.isEmpty ||
        stored.width.isNaN ||
        stored.height.isNaN) {
      return fallback();
    }

    final width = stored.width < minSize.width ? minSize.width : stored.width;
    final height =
        stored.height < minSize.height ? minSize.height : stored.height;
    final clamped = Rect.fromLTWH(stored.left, stored.top, width, height);

    final visible = displays.any((area) => _isLikelyVisible(clamped, area));
    if (!visible) {
      return fallback();
    }
    return clamped;
  }

  /// 判定窗口在某显示器可视区域内是否「大概率仍可见」：相交且重叠面积
  /// 不小于窗口自身面积的 25%，避免窗口大半飘到屏幕外。
  static bool _isLikelyVisible(Rect window, Rect area) {
    if (!window.overlaps(area)) {
      return false;
    }
    final overlap = window.intersect(area);
    if (overlap.isEmpty) {
      return false;
    }
    final overlapArea = overlap.width * overlap.height;
    final windowArea = window.width * window.height;
    return windowArea > 0 && overlapArea >= windowArea * 0.25;
  }
}

/// 内部监听器：把适配器侧关闭事件转发给服务实例。
class _ServiceCloseListener implements DesktopWindowListener {
  _ServiceCloseListener(this._service);

  final DesktopWindowService _service;

  @override
  void onWindowClose() {
    unawaited(_service._handleWindowClose());
  }

  @override
  void onWindowMaximize() {
    _service.isMaximizedNotifier.value = true;
  }

  @override
  void onWindowUnmaximize() {
    _service.isMaximizedNotifier.value = false;
  }
}
