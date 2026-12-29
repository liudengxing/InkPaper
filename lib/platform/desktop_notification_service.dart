// ============================================================================
// WP-12 · Windows 系统提醒通知服务（DesktopNotificationService）
//
// 对外接口：
//   - 纯函数：[truncateDesktopNotificationText]（标题 / 正文截断）
//   - 描述值对象：[DesktopNotificationDescriptor]
//   - 适配器：[DesktopNotificationAdapter]（真实实现 [LocalNotifierDesktopNotificationAdapter]）
//   - 服务：[DesktopNotificationService]（单例 `instance`，回调注入）
//
// 设计口径：所有对 `local_notifier` 的调用都收口在适配器内；服务经注入适配器
// 可在纯 Dart 单测中用 fake 驱动，不触碰真实平台通道。非 Windows 环境全部
// 短路，重复 `ensureInitialized` 幂等；适配器异常降级记录 [lastError]，不向外
// 抛出未捕获异常。
//
// 点击回传：`local_notifier` 的 `onClick` 回调不携带参数，服务内部维护
// 「通知 identifier → noteId / reminderId」映射，点击时按映射还原后路由到
// [DesktopNotificationService.onNotificationTap]。
// ============================================================================

import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:inkpaper/platform/platform_capabilities.dart';
import 'package:local_notifier/local_notifier.dart';

/// 提醒通知标题最大字符数（超出按省略号截断）。
const int kDesktopNotificationMaxTitleLength = 64;

/// 提醒通知正文最大字符数（超出按省略号截断）。
const int kDesktopNotificationMaxBodyLength = 256;

/// 默认应用名（传给 `LocalNotifier.setup(appName:)`）。
const String kDesktopNotificationDefaultAppName = 'InkPaper';

/// 截断通知文案：去除首尾空白；超出 [maxLength] 时保留前 [maxLength - 1]
/// 个字符并追加省略号。空串原样返回。
String truncateDesktopNotificationText(String text, int maxLength) {
  final trimmed = text.trim();
  if (trimmed.length <= maxLength) {
    return trimmed;
  }
  if (maxLength <= 1) {
    return trimmed.substring(0, maxLength);
  }
  return '${trimmed.substring(0, maxLength - 1)}…';
}

/// 一次通知展示的不可变描述（与适配器解耦；回调在服务侧绑定）。
class DesktopNotificationDescriptor {
  const DesktopNotificationDescriptor({
    required this.identifier,
    required this.title,
    this.body,
    this.onClick,
    this.onClose,
  });

  /// 通知唯一标识（服务侧生成，关闭 / 去重使用）。
  final String identifier;

  /// 通知标题。
  final String title;

  /// 通知正文（可空）。
  final String? body;

  /// 点击通知时触发的回调（适配器不感知业务参数）。
  final VoidCallback? onClick;

  /// 通知关闭时触发的回调（用于清理服务侧绑定表）。
  final VoidCallback? onClose;
}

/// 通知能力适配器抽象接口。
///
/// 生产实现 [LocalNotifierDesktopNotificationAdapter] 封装 `local_notifier`
/// 0.1.6；测试侧注入 fake，保证不触发真实平台通道。
abstract class DesktopNotificationAdapter {
  /// 初始化插件（等价 `LocalNotifier.setup(appName:)`）。
  Future<void> setup({required String appName});

  /// 展示一条通知（等价 `LocalNotification.show()`）。
  Future<void> notify(DesktopNotificationDescriptor descriptor);

  /// 关闭指定通知并销毁其监听注册。
  Future<void> close(String identifier);

  /// 关闭并销毁全部通知。
  Future<void> closeAll();

  /// 释放适配器持有的通知资源。
  Future<void> dispose();
}

/// 桌面提醒通知服务：单例 + 回调注入 + 可替换适配器。
///
/// 点击回调由主控在装配时注入：
/// `onNotificationTap(noteId, reminderId)` 接提醒导航 / 应用内到点状态跳转。
class DesktopNotificationService {
  DesktopNotificationService({
    DesktopNotificationAdapter? adapter,
    bool? isWindows,
    String? appName,
  })  : _adapter = adapter ?? LocalNotifierDesktopNotificationAdapter(),
        _platformEnabled = isWindows ?? PlatformCapabilities.isWindows,
        _appName = appName ?? kDesktopNotificationDefaultAppName;

  /// 全局单例：主控在 `lib/main.dart` / 壳层装配时使用。
  static final DesktopNotificationService instance =
      DesktopNotificationService();

  final DesktopNotificationAdapter _adapter;
  final bool _platformEnabled;
  final String _appName;

  bool _initialized = false;
  Future<void>? _initFuture;
  String? _lastError;
  int _sequence = 0;

  /// 「通知 identifier → 业务载荷」绑定表。
  final Map<String, _NotificationBinding> _bindings =
      <String, _NotificationBinding>{};

  /// 点击通知回调：参数为可选的笔记 ID / 提醒 ID。
  void Function(String? noteId, String? reminderId)? onNotificationTap;

  /// 是否已完成初始化。
  bool get isInitialized => _initialized;

  /// 当前运行环境是否具备系统通知能力（非 Windows 恒为 false）。
  bool get isPlatformEnabled => _platformEnabled;

  /// 最近一次适配器失败原因（无失败为 null）。
  String? get lastError => _lastError;

  /// 当前仍驻留的通知条数（供测试 / 调试断言）。
  int get activeNotificationCount => _bindings.length;

  /// 注入点击回调。
  void configureCallbacks({
    void Function(String? noteId, String? reminderId)? onNotificationTap,
  }) {
    this.onNotificationTap = onNotificationTap;
  }

  /// 初始化通知插件：非 Windows 短路；并发或重复调用幂等共享同一次初始化。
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
      await _adapter.setup(appName: _appName);
      _initialized = true;
      _lastError = null;
    } on Object catch (error) {
      _lastError = error.toString();
    } finally {
      _initFuture = null;
    }
  }

  /// 展示一条提醒 Toast。
  ///
  /// [title] / [body] 经纯函数截断后下发；[noteId] / [reminderId] 仅用于
  /// 点击回传路由，不上屏。返回生成的通知 identifier；非 Windows 或初始化失败
  /// 时返回 `null`。
  Future<String?> show({
    required String title,
    String? body,
    String? noteId,
    String? reminderId,
  }) async {
    if (!_platformEnabled) {
      return null;
    }
    if (!_initialized) {
      await ensureInitialized();
      if (!_initialized) {
        return null;
      }
    }

    final identifier = _nextIdentifier();
    final binding = _NotificationBinding(
      identifier: identifier,
      noteId: noteId,
      reminderId: reminderId,
    );
    _bindings[identifier] = binding;

    final descriptor = DesktopNotificationDescriptor(
      identifier: identifier,
      title: truncateDesktopNotificationText(
        title,
        kDesktopNotificationMaxTitleLength,
      ),
      body: body == null
          ? null
          : truncateDesktopNotificationText(
              body,
              kDesktopNotificationMaxBodyLength,
            ),
      onClick: () => _handleTap(identifier),
      onClose: () => _bindings.remove(identifier),
    );

    try {
      await _adapter.notify(descriptor);
      _lastError = null;
      return identifier;
    } on Object catch (error) {
      _bindings.remove(identifier);
      _lastError = error.toString();
      return null;
    }
  }

  /// 关闭指定通知；identifier 不存在或非 Windows 时安全忽略。
  Future<void> close(String identifier) async {
    if (!_platformEnabled || !_bindings.containsKey(identifier)) {
      return;
    }
    _bindings.remove(identifier);
    try {
      await _adapter.close(identifier);
      _lastError = null;
    } on Object catch (error) {
      _lastError = error.toString();
    }
  }

  /// 关闭并清除全部通知。
  Future<void> closeAll() async {
    if (!_platformEnabled || _bindings.isEmpty) {
      return;
    }
    _bindings.clear();
    try {
      await _adapter.closeAll();
      _lastError = null;
    } on Object catch (error) {
      _lastError = error.toString();
    }
  }

  /// 释放全部通知并复位初始化状态；退出应用前由主控调用。
  Future<void> dispose() async {
    if (_platformEnabled && _bindings.isNotEmpty) {
      _bindings.clear();
      try {
        await _adapter.dispose();
      } on Object catch (error) {
        _lastError = error.toString();
      }
    }
    _initialized = false;
  }

  // ── 内部 ──────────────────────────────────────────────────────────────────

  String _nextIdentifier() {
    _sequence += 1;
    return 'inkpaper-notification-${DateTime.now().microsecondsSinceEpoch}-$_sequence';
  }

  void _handleTap(String identifier) {
    final binding = _bindings.remove(identifier);
    if (binding == null) {
      return;
    }
    final callback = onNotificationTap;
    if (callback == null) {
      return;
    }
    try {
      callback(binding.noteId, binding.reminderId);
    } on Object catch (error) {
      _lastError = error.toString();
    }
  }
}

/// 通知业务载荷绑定（identifier 与笔记 / 提醒 ID 的映射记录）。
class _NotificationBinding {
  const _NotificationBinding({
    required this.identifier,
    this.noteId,
    this.reminderId,
  });

  final String identifier;
  final String? noteId;
  final String? reminderId;
}

/// 真实适配器：封装 `local_notifier` 0.1.6。
///
/// 仅本类直接引用 `local_notifier`；服务层与测试侧不依赖该插件。
class LocalNotifierDesktopNotificationAdapter
    implements DesktopNotificationAdapter {
  LocalNotifierDesktopNotificationAdapter();

  final Map<String, LocalNotification> _notifications =
      <String, LocalNotification>{};

  @override
  Future<void> setup({required String appName}) async {
    await localNotifier.setup(appName: appName);
  }

  @override
  Future<void> notify(DesktopNotificationDescriptor descriptor) async {
    final notification = LocalNotification(
      identifier: descriptor.identifier,
      title: descriptor.title,
      body: descriptor.body,
    );
    notification
      ..onClick = () {
        // local_notifier 0.1.6 在 onClick 后仍会触发 onClose 且内部对通知句柄强解包，
        // 此处不提前 destroy，留待 onClose 统一清理原生资源。
        descriptor.onClick?.call();
      }
      ..onClose = (LocalNotificationCloseReason _) {
        _notifications.remove(descriptor.identifier);
        descriptor.onClose?.call();
        unawaited(
          notification.destroy().catchError((Object _) {}),
        );
      };
    _notifications[descriptor.identifier] = notification;
    try {
      await notification.show();
    } on Object {
      _notifications.remove(descriptor.identifier);
      unawaited(
        notification.destroy().catchError((Object _) {}),
      );
      rethrow;
    }
  }

  @override
  Future<void> close(String identifier) async {
    final notification = _notifications.remove(identifier);
    if (notification == null) {
      return;
    }
    await notification.destroy();
  }

  @override
  Future<void> closeAll() async {
    final notifications = _notifications.values.toList(growable: false);
    _notifications.clear();
    for (final notification in notifications) {
      await notification.destroy();
    }
  }

  @override
  Future<void> dispose() async {
    await closeAll();
  }
}
