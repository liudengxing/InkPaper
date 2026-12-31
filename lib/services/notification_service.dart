import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:go_router/go_router.dart';
import 'package:inkpaper/config/app_config.dart';
import 'package:inkpaper/services/reminder_notification_service.dart';

/// 通知服务 - 使用原生Android AlarmManager实现
abstract class NotificationAppProviderBridge {
  Future<void> cancelNoteReminder(String noteId);

  Future<void> refreshUnreadAnnouncementsCount();
}

class NotificationService {
  factory NotificationService() => _instance;
  NotificationService._internal();
  static final NotificationService _instance = NotificationService._internal();

  final FlutterLocalNotificationsPlugin _notifications =
      FlutterLocalNotificationsPlugin();
  bool _initialized = false;

  // 🔥 原生Android AlarmManager Method Channel
  static const platform = MethodChannel(AppConfig.channelNativeAlarm);

  // 通知点击回调
  Function(int noteId)? _onNotificationTapped;

  // 🔥 简单方案：自己维护提醒列表和定时器
  final Map<int, Timer> _activeTimers = {};
  final Map<int, DateTime> _scheduledReminders = {};

  // 🔥 noteId hashCode到原始字符串ID的映射（用于通知点击查找笔记）
  static final Map<int, String> noteIdMapping = {};

  // 🔥 全局GoRouter引用，用于通知点击跳转
  static GoRouter? _globalRouter;
  static NotificationAppProviderBridge?
      _globalAppProvider; // 🔥 全局AppProvider引用

  // 🔥 提醒通知服务
  final ReminderNotificationService _reminderNotificationService =
      ReminderNotificationService();

  /// 设置全局GoRouter引用
  static void setGlobalRouter(GoRouter router) {
    _globalRouter = router;
  }

  /// 设置全局AppProvider引用
  static void setGlobalAppProvider(NotificationAppProviderBridge appProvider) {
    _globalAppProvider = appProvider;
  }

  /// 设置通知点击回调
  void setNotificationTapCallback(Function(int noteId) callback) {
    _onNotificationTapped = callback;
  }

  /// 清理无效的测试提醒（noteId=0等）
  Future<void> clearInvalidReminders() async {
    try {
      // 🔥 取消 noteId=0 的测试提醒（Android AlarmManager）
      try {
        await platform.invokeMethod('cancelAlarm', {'noteId': 0});
      } on PlatformException {
        // The test alarm may not exist on this device.
      }

      // 🔥 取消 flutter_local_notifications 中的 noteId=0 通知
      await _notifications.cancel(0);
    } on Object catch (_) {
      // Invalid-reminder cleanup must not block notification initialization.
    }
  }

  /// 初始化通知服务
  Future<void> initialize() async {
    if (_initialized) {
      return;
    }
    debugPrint('🔔 [NotificationService] 初始化通知服务');

    // 🔥 首先清理无效的测试提醒
    await clearInvalidReminders();

    // Android初始化配置
    const androidSettings =
        AndroidInitializationSettings('@mipmap/ic_launcher');

    // iOS初始化配置
    // 🔥 关键：不要在初始化时自动请求权限！
    // 应该在用户真正需要时（设置提醒时）才请求
    const iosSettings = DarwinInitializationSettings(
      requestAlertPermission: false, // 改为false，避免过早请求
      requestBadgePermission: false, // 改为false
      requestSoundPermission: false, // 改为false
    );

    const initSettings = InitializationSettings(
      android: androidSettings,
      iOS: iosSettings,
      macOS: iosSettings,
      linux: LinuxInitializationSettings(defaultActionName: 'Open'),
    );

    // 初始化，并设置通知点击回调
    await _notifications.initialize(
      initSettings,
      onDidReceiveNotificationResponse: (NotificationResponse response) async {
        // 🔥 处理通知点击 - 标记为已读并跳转
        final payload = response.payload;
        if (payload != null) {
          // 🔥 修复：payload现在是原始的noteId字符串，不再是hashCode
          final noteIdString = payload;
          final noteHashCode = noteIdString.hashCode;

          // 🔥 标记提醒通知为已点击（在数据库中查找并更新）
          try {
            final allReminders = await _reminderNotificationService
                .getReminderNotificationsByNoteId(noteIdString);
            if (allReminders.isNotEmpty) {
              // 找到最近触发的未读通知并标记为已点击
              final unreadReminder = allReminders.firstWhere(
                (r) => !r.isClicked,
                orElse: () => allReminders.first,
              );
              await _reminderNotificationService
                  .markAsClicked(unreadReminder.id);
            }
          } on Object catch (_) {
            // Marking a notification as clicked is best-effort.
          }

          // 🎯 清除笔记的提醒时间并刷新未读数（大厂逻辑：点击系统通知=已查看）
          final appProvider = _globalAppProvider;
          if (appProvider != null) {
            try {
              await appProvider.cancelNoteReminder(noteIdString);
              await appProvider.refreshUnreadAnnouncementsCount();
            } on Object catch (_) {
              // Note reminder cleanup is best-effort after notification tap.
            }
          }

          // 🔥 市面上常见做法：点击通知后立即取消该通知
          unawaited(_notifications.cancel(noteHashCode));
          _scheduledReminders.remove(noteHashCode);
          _activeTimers.remove(noteHashCode);

          // 🔥 直接使用全局Router跳转
          if (_globalRouter != null) {
            await Future.delayed(const Duration(milliseconds: 300));
            try {
              _globalRouter!.go('/note/$noteIdString');
            } on Object catch (_) {
              // Navigation can fail if the router is not ready yet.
            }
          }

          // 调用回调（如果有的话）
          if (_onNotificationTapped != null) {
            _onNotificationTapped!(noteHashCode);
          }
        }
      },
    );

    // 🔥 关键：提前创建通知渠道（小米设备必须！）
    await _createNotificationChannel();

    _initialized = true;
  }

  /// 创建通知渠道（小米等设备必须提前创建）
  Future<void> _createNotificationChannel() async {
    debugPrint('📢 [NotificationService] 创建通知渠道');

    final androidPlugin = _notifications.resolvePlatformSpecificImplementation<
        AndroidFlutterLocalNotificationsPlugin>();

    if (androidPlugin != null) {
      // 创建通知渠道
      const channel = AndroidNotificationChannel(
        'note_reminders', // 渠道ID（必须与发送通知时一致）
        '笔记提醒', // 渠道名称
        description: '笔记定时提醒通知',
        importance: Importance.high, // 高重要性
      );

      await androidPlugin.createNotificationChannel(channel);
    }
  }

  /// 检查通知权限是否已授予
  Future<bool> areNotificationsEnabled() async {
    try {
      final androidPlugin =
          _notifications.resolvePlatformSpecificImplementation<
              AndroidFlutterLocalNotificationsPlugin>();
      if (androidPlugin != null) {
        final granted = await androidPlugin.areNotificationsEnabled();
        return granted ?? false;
      }

      return false;
    } on Object {
      return false;
    }
  }

  /// 检查并请求精确闹钟权限
  Future<bool> checkAndRequestExactAlarmPermission() async {
    final androidPlugin = _notifications.resolvePlatformSpecificImplementation<
        AndroidFlutterLocalNotificationsPlugin>();

    if (androidPlugin != null) {
      // 尝试请求精确闹钟权限
      final hasPermission = await androidPlugin.requestExactAlarmsPermission();

      if (hasPermission ?? false) {
        return true;
      } else {
        debugPrint('   Settings → Apps → InkPaper → Alarms & reminders');
        debugPrint('   开启 "Allow setting alarms and reminders"');
        return false;
      }
    }
    return true;
  }

  /// 🔥 简单方案：设置笔记提醒（使用 Timer 而不是系统调度）
  Future<bool> scheduleNoteReminder({
    required int noteId,
    required String noteIdString,
    required String title,
    required String body,
    required DateTime reminderTime,
    BuildContext? context,
  }) async {
    await initialize();
    final now = DateTime.now();
    if (reminderTime.isBefore(now)) {
      return false;
    }

    // 取消旧的 Timer（如果存在）
    _activeTimers[noteId]?.cancel();
    _scheduledReminders.remove(noteId);

    debugPrint('📅 调度时间: $reminderTime');

    try {
      // Android 不要求精确闹钟权限；原生层会在无权限时使用普通闹钟兜底。
      final androidPlugin =
          _notifications.resolvePlatformSpecificImplementation<
              AndroidFlutterLocalNotificationsPlugin>();

      if (androidPlugin != null) {
        await androidPlugin.canScheduleExactNotifications();
      }

      // 🔥 保存映射关系（重要：用于通知点击时反查笔记）
      NotificationService.noteIdMapping[noteId] = noteIdString;

      // Android 使用原生 AlarmManager。
      // noteIdString 随闹钟一路带到通知点击载荷，进程重启后也能定位原笔记。
      try {
        final success = await platform.invokeMethod('scheduleAlarm', {
          'noteId': noteId,
          'noteIdString': noteIdString,
          'title': title,
          'body': body,
          'triggerTime': reminderTime.millisecondsSinceEpoch,
        });

        if (success == true) {
          _scheduledReminders[noteId] = reminderTime;

          // 🔥 Android的保存逻辑在AlarmReceiver中触发时保存
          // 这里只记录调度成功，不保存到数据库

          return true;
        }
        return false;
      } on PlatformException {
        return false;
      }
    } on Object {
      debugPrint('═══════════════════════════════════════\n');
      return false;
    }
  }

  /// 取消笔记提醒
  Future<void> cancelNoteReminder(int noteId) async {
    try {
      // 清理记录
      _scheduledReminders.remove(noteId);
      _activeTimers.remove(noteId);

      // Android取消原生AlarmManager调度
      try {
        await platform.invokeMethod('cancelAlarm', {'noteId': noteId});
      } on PlatformException {
        // The native alarm may already have been removed.
      }

      // iOS和Android都取消flutter_local_notifications的通知
      await _notifications.cancel(noteId);
    } on Object catch (_) {
      // Cancel is idempotent and can safely fail for missing notifications.
    }
  }
}
