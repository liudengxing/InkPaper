// ============================================================================
// WP-04 · 系统托盘服务（DesktopTrayService）
//
// 对外接口：
//   - 枚举：[DesktopTrayAction]（showWindow / newNote / quickCapture / exit）
//   - 菜单条目：[DesktopTrayMenuItem]
//   - 适配器：[DesktopTrayAdapter]（真实实现 [TrayManagerDesktopTrayAdapter]）
//   - 服务：[DesktopTrayService]（单例 `instance`，回调注入）
//
// 设计口径：所有对 `tray_manager` 的调用都收口在适配器内；服务经注入适配器
// 可在纯 Dart 单测中用 fake 驱动，不触碰真实平台通道。非 Windows 环境全部
// 短路，重复 `ensureInitialized` 幂等。
//
// 托盘图标资源（主控装配须知）：
// tray_manager 0.5.3 在 Windows 上经 `LoadImage(LR_LOADFROMFILE, IMAGE_ICON)`
// 加载图标，只认 `.ico`，且 Dart 侧把路径解析为
// `<exeDir>/data/flutter_assets/<iconAssetPath>`。因此图标必须作为 Flutter
// 资产打入 `data/flutter_assets`（不能只放在 `windows/runner/resources/`
// 作为 Win32 资源）。默认资产路径 [kDefaultTrayIconAssetPath]；主控装配时需把
// `windows/runner/resources/app_icon.ico` 复制到该资产路径并在 `pubspec.yaml`
// 的 `assets:` 中登记（pubspec 由主控维护，本子代理不改）。
// ============================================================================

import 'dart:async';

import 'package:inkpaper/platform/platform_capabilities.dart';
import 'package:tray_manager/tray_manager.dart';

/// 默认托盘图标资产路径（相对 `data/flutter_assets`）。
const String kDefaultTrayIconAssetPath = 'assets/images/app_icon.ico';

/// 托盘右键菜单动作标识。
enum DesktopTrayAction {
  /// 显示 / 聚焦主窗口。
  showWindow,

  /// 新建一篇速记。
  newNote,

  /// 打开快速速记（悬浮速记框，预留）。
  quickCapture,

  /// 启停本地 MCP 服务。
  toggleMcp,

  /// 退出应用。
  exit,
}

/// 托盘右键菜单条目（与适配器解耦的不可变值对象）。
class DesktopTrayMenuItem {
  const DesktopTrayMenuItem({
    required this.action,
    required this.label,
    this.separatorAfter = false,
  });

  /// 动作标识。
  final DesktopTrayAction action;

  /// 菜单文案（中文）。
  final String label;

  /// 是否在本条之后追加一条分隔线。
  final bool separatorAfter;
}

/// 托盘事件监听抽象（解耦 `TrayListener` mixin）。
abstract class DesktopTrayListener {
  /// 左键单击托盘图标。
  void onTrayPrimaryAction() {}

  /// 右键单击托盘图标。
  void onTraySecondaryAction() {}

  /// 右键菜单某条目被点击。
  void onTrayMenuItem(DesktopTrayAction action) {}
}

/// 托盘能力适配器抽象接口。
///
/// 生产实现 [TrayManagerDesktopTrayAdapter] 封装 `tray_manager` 0.5.3；
/// 测试侧注入 fake，保证不触发真实平台通道。
abstract class DesktopTrayAdapter {
  Future<void> ensureInitialized();

  Future<void> setIcon(String assetPath);

  Future<void> setToolTip(String text);

  Future<void> setContextMenu(List<DesktopTrayMenuItem> items);

  /// 托盘驻留：真实实现中托盘图标在 `setIcon` 后常驻，无独立显隐调用，
  /// 因此默认为空操作；彻底移除托盘图标走 [destroy]。
  Future<void> show();

  Future<void> hide();

  Future<void> destroy();

  /// 弹出右键上下文菜单（Windows 上 `tray_manager` 需主动触发）。
  Future<void> popUpContextMenu();

  void addListener(DesktopTrayListener listener);

  void removeListener(DesktopTrayListener listener);
}

/// 桌面托盘服务：单例 + 回调注入 + 可替换适配器。
///
/// 回调由主控在装配时注入：`onShowWindow` 接 windowManager show/focus，
/// `onNewNote` / `onQuickCapture` 接新建笔记 / 悬浮速记，`onExit` 接退出流程。
class DesktopTrayService {
  DesktopTrayService({
    DesktopTrayAdapter? adapter,
    bool? isWindows,
    String? iconAssetPath,
    String? tooltip,
  })  : _adapter = adapter ?? TrayManagerDesktopTrayAdapter(),
        _platformEnabled = isWindows ?? PlatformCapabilities.isWindows,
        _iconAssetPath = iconAssetPath ?? kDefaultTrayIconAssetPath,
        _tooltip = tooltip ?? 'InkPaper';

  /// 全局单例：主控在 `lib/main.dart` / 壳层装配时使用。
  static final DesktopTrayService instance = DesktopTrayService();

  final DesktopTrayAdapter _adapter;
  final String _iconAssetPath;
  final bool _platformEnabled;

  String _tooltip;
  String? _mcpMenuLabel;
  bool _initialized = false;
  bool _visible = false;
  Future<void>? _initFuture;

  Future<void> Function()? onShowWindow;
  Future<void> Function()? onNewNote;
  Future<void> Function()? onQuickCapture;
  Future<void> Function()? onToggleMcp;
  Future<void> Function()? onExit;

  /// 是否已完成初始化。
  bool get isInitialized => _initialized;

  /// 托盘当前是否驻留可见。
  bool get isVisible => _visible;

  /// 当前运行环境是否具备托盘能力（非 Windows 恒为 false）。
  bool get isPlatformEnabled => _platformEnabled;

  /// 内部监听：把适配器事件转发到服务的回调路由。
  late final _ServiceTrayListener _internalListener =
      _ServiceTrayListener(this);

  /// 注入菜单动作回调。
  void configureCallbacks({
    Future<void> Function()? onShowWindow,
    Future<void> Function()? onNewNote,
    Future<void> Function()? onQuickCapture,
    Future<void> Function()? onToggleMcp,
    Future<void> Function()? onExit,
  }) {
    this.onShowWindow = onShowWindow;
    this.onNewNote = onNewNote;
    this.onQuickCapture = onQuickCapture;
    this.onToggleMcp = onToggleMcp;
    this.onExit = onExit;
  }

  /// 初始化托盘：非 Windows 短路；并发或重复调用幂等共享同一次初始化。
  Future<void> ensureInitialized() {
    if (!_platformEnabled || _initialized) {
      return Future<void>.value();
    }
    final inFlight = _initFuture;
    if (inFlight != null) {
      return inFlight;
    }
    final future = _doInitialize();
    _initFuture = future;
    return future;
  }

  Future<void> _doInitialize() async {
    try {
      await _adapter.ensureInitialized();
      await _adapter.setIcon(_iconAssetPath);
      await _adapter.setToolTip(_tooltip);
      await _rebuildContextMenu();
      _adapter.addListener(_internalListener);
      _initialized = true;
      await show();
    } finally {
      _initFuture = null;
    }
  }

  /// 启用 / 禁用托盘。禁用时移除托盘图标；重新启用后重新初始化驻留。
  Future<void> setEnabled(bool enabled) async {
    if (!_platformEnabled) {
      return;
    }
    if (enabled) {
      if (!_initialized) {
        await ensureInitialized();
      }
      await show();
    } else {
      await hide();
    }
  }

  /// 托盘驻留显示（真实实现为空操作，图标在初始化后已常驻）。
  Future<void> show() async {
    if (!_platformEnabled || !_initialized) {
      return;
    }
    await _adapter.show();
    _visible = true;
  }

  /// 隐藏托盘：仅在已初始化时调用适配器 hide；不注销内部监听。
  Future<void> hide() async {
    if (!_initialized) {
      return;
    }
    await _adapter.hide();
    _visible = false;
  }

  /// 更新托盘悬停提示 / 状态文案（备注数、同步态等由主控拼好传入）。
  Future<void> updateStatus({String? tooltip}) async {
    if (tooltip != null) {
      _tooltip = tooltip;
    }
    if (!_initialized) {
      return;
    }
    await _adapter.setToolTip(_tooltip);
  }

  /// 更新托盘菜单中的 MCP 服务状态项。
  Future<void> updateMcpStatus({required bool running, int? port}) async {
    _mcpMenuLabel = running ? 'MCP: 运行中 (:${port ?? ''})' : 'MCP: 已停止（点击启动）';
    if (!_initialized) {
      return;
    }
    await _rebuildContextMenu();
  }

  /// 释放托盘：移除监听并销毁托盘图标。
  Future<void> dispose() async {
    final inFlight = _initFuture;
    if (inFlight != null) {
      try {
        await inFlight;
      } on Object {
        // 初始化失败不影响释放。
      }
    }
    if (!_initialized) {
      return;
    }
    _adapter.removeListener(_internalListener);
    await _adapter.destroy();
    _initialized = false;
    _visible = false;
  }

  // ── 内部 ────────────────────────────────────────────────────────────────

  Future<void> _rebuildContextMenu() async {
    final items = <DesktopTrayMenuItem>[
      const DesktopTrayMenuItem(
        action: DesktopTrayAction.showWindow,
        label: '显示主窗口',
      ),
      const DesktopTrayMenuItem(
        action: DesktopTrayAction.newNote,
        label: '新建速记',
      ),
      const DesktopTrayMenuItem(
        action: DesktopTrayAction.quickCapture,
        label: '快速速记',
        separatorAfter: true,
      ),
    ];
    final mcpLabel = _mcpMenuLabel;
    if (mcpLabel != null) {
      items.add(
        DesktopTrayMenuItem(
          action: DesktopTrayAction.toggleMcp,
          label: mcpLabel,
          separatorAfter: true,
        ),
      );
    }
    items.add(
      const DesktopTrayMenuItem(
        action: DesktopTrayAction.exit,
        label: '退出',
      ),
    );
    await _adapter.setContextMenu(items);
  }

  Future<void> _invoke(DesktopTrayAction action) async {
    switch (action) {
      case DesktopTrayAction.showWindow:
        await _runCallback(onShowWindow);
      case DesktopTrayAction.newNote:
        await _runCallback(onNewNote);
      case DesktopTrayAction.quickCapture:
        await _runCallback(onQuickCapture);
      case DesktopTrayAction.toggleMcp:
        await _runCallback(onToggleMcp);
      case DesktopTrayAction.exit:
        await _runCallback(onExit);
    }
  }

  Future<void> _runCallback(Future<void> Function()? callback) async {
    if (callback == null) {
      return;
    }
    try {
      await callback();
    } on Object {
      // 托盘回调异常不抛到平台通道层。
    }
  }
}

/// 内部监听实现：把适配器事件交给服务路由。
class _ServiceTrayListener implements DesktopTrayListener {
  _ServiceTrayListener(this._service);

  final DesktopTrayService _service;

  @override
  void onTrayPrimaryAction() {
    unawaited(_service._invoke(DesktopTrayAction.showWindow));
  }

  @override
  void onTraySecondaryAction() {
    unawaited(_service._adapter.popUpContextMenu());
  }

  @override
  void onTrayMenuItem(DesktopTrayAction action) {
    unawaited(_service._invoke(action));
  }
}

/// 真实适配器：封装 `tray_manager` 0.5.3。
///
/// 仅本类直接引用 `tray_manager`；服务层与测试侧不依赖该插件。
class TrayManagerDesktopTrayAdapter implements DesktopTrayAdapter {
  TrayManagerDesktopTrayAdapter();

  final List<DesktopTrayListener> _listeners = <DesktopTrayListener>[];
  _TrayListenerDelegate? _delegate;
  bool _hasTrayIcon = false;
  String? _lastIconPath;
  String? _lastToolTip;
  List<DesktopTrayMenuItem>? _lastMenuItems;

  @override
  Future<void> ensureInitialized() async {}

  @override
  Future<void> setIcon(String assetPath) async {
    _lastIconPath = assetPath;
    await trayManager.setIcon(assetPath);
    _hasTrayIcon = true;
  }

  @override
  Future<void> setToolTip(String text) async {
    _lastToolTip = text;
    await trayManager.setToolTip(text);
  }

  @override
  Future<void> setContextMenu(List<DesktopTrayMenuItem> items) async {
    _lastMenuItems = List<DesktopTrayMenuItem>.of(items);
    final menuItems = <MenuItem>[];
    for (final item in items) {
      menuItems.add(
        MenuItem(
          key: item.action.name,
          label: item.label,
          onClick: (MenuItem menuItem) {
            for (final listener in List<DesktopTrayListener>.of(_listeners)) {
              listener.onTrayMenuItem(item.action);
            }
          },
        ),
      );
      if (item.separatorAfter) {
        menuItems.add(MenuItem.separator());
      }
    }
    await trayManager.setContextMenu(Menu(items: menuItems));
  }

  @override
  Future<void> show() async {
    if (_hasTrayIcon || _lastIconPath == null) {
      return;
    }
    await trayManager.setIcon(_lastIconPath!);
    _hasTrayIcon = true;
    if (_lastToolTip != null) {
      await trayManager.setToolTip(_lastToolTip!);
    }
    if (_lastMenuItems != null) {
      await setContextMenu(_lastMenuItems!);
    }
  }

  @override
  Future<void> hide() async {
    if (!_hasTrayIcon) {
      return;
    }
    await trayManager.destroy();
    _hasTrayIcon = false;
  }

  @override
  Future<void> destroy() async {
    await trayManager.destroy();
    _hasTrayIcon = false;
  }

  @override
  Future<void> popUpContextMenu() async {
    await trayManager.popUpContextMenu();
  }

  @override
  void addListener(DesktopTrayListener listener) {
    if (!_listeners.contains(listener)) {
      _listeners.add(listener);
    }
    _ensureDelegate();
  }

  @override
  void removeListener(DesktopTrayListener listener) {
    _listeners.remove(listener);
    if (_listeners.isEmpty) {
      final delegate = _delegate;
      if (delegate != null) {
        trayManager.removeListener(delegate);
        _delegate = null;
      }
    } else {
      _ensureDelegate();
    }
  }

  void _ensureDelegate() {
    if (_delegate == null) {
      _delegate = _TrayListenerDelegate(_listeners);
      trayManager.addListener(_delegate!);
    } else {
      _delegate!.attach(_listeners);
    }
  }
}

/// 把 `DesktopTrayListener` 列表委托桥接成 tray_manager 的 [TrayListener]。
class _TrayListenerDelegate with TrayListener {
  _TrayListenerDelegate(this._listeners);

  List<DesktopTrayListener> _listeners;

  void attach(List<DesktopTrayListener> listeners) {
    _listeners = listeners;
  }

  // tray_manager 0.5.3 Windows 插件在 WM_LBUTTONUP / WM_RBUTTONUP 上分别派发
  // onTrayIconMouseDown / onTrayIconRightMouseDown。
  @override
  void onTrayIconMouseDown() {
    for (final listener in List<DesktopTrayListener>.of(_listeners)) {
      listener.onTrayPrimaryAction();
    }
  }

  @override
  void onTrayIconRightMouseDown() {
    for (final listener in List<DesktopTrayListener>.of(_listeners)) {
      listener.onTraySecondaryAction();
    }
  }
}
