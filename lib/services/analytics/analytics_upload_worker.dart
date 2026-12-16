import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:inkpaper/services/analytics/analytics_config.dart';
import 'package:inkpaper/utils/logger.dart';

/// 与 Android 原生 WorkManager 的桥。
///
/// 为什么用原生 WorkManager 而不是 Flutter 侧的任务框架（任务书 §8.2）：
/// 项目里目前没有任何任务调度插件，WorkManager 是 Android 官方推荐的、带持久化
/// 与网络约束的后台调度器；再引入一个 Flutter 插件只是把它再包一层，属于重复依赖。
///
/// 职责边界很清楚：**这里只负责「什么时候唤醒」**，真正的上传逻辑仍在 Dart 的
/// `AnalyticsUploader` 里跑（Worker 会起一个 headless FlutterEngine 调
/// `uploadNow` 入口），所以协议、限流、部分成功的实现只有一份。
class AnalyticsUploadWorker {
  AnalyticsUploadWorker({
    MethodChannel? channel,
    bool? supported,
  })  : _channel =
            channel ?? const MethodChannel('com.didichou.inkpaper/analytics'),
        _supported = supported ?? Platform.isAndroid;

  /// 与 `MainActivity.kt` 中的 `ANALYTICS_CHANNEL` 必须一致。
  static const String channelName = 'com.didichou.inkpaper/analytics';

  /// Worker 的 Dart 入口名（由 `analytics_worker_entry.dart` 里的
  /// `@pragma('vm:entry-point')` 函数注册）。
  static const String dartEntrypoint = 'inkpaperAnalyticsUpload';

  final MethodChannel _channel;
  final bool _supported;
  final Logger _log = Log.analytics;

  /// 确保后台补报任务已排期（幂等：WorkManager 侧用 `KEEP` 策略，重复调用不会堆任务）。
  ///
  /// 返回是否成功登记。不支持平台（iOS / 桌面）或原生侧异常时返回 false，
  /// 调用方据此降级为「只在前台补报」，不影响任何功能。
  Future<bool> ensureScheduled() async {
    if (!_supported) {
      return false;
    }
    try {
      final ok = await _channel.invokeMethod<bool>('ensureUploadWorker', {
        'entrypoint': dartEntrypoint,
      });
      return ok ?? false;
    } on Object catch (error) {
      // 通道不存在（旧版 APK 热更新、单元测试环境）都走这里。
      _log.debug('Analytics upload worker unavailable: $error');
      return false;
    }
  }

  /// 取消后台补报任务（例如用户关闭统计时）。
  Future<void> cancel() async {
    if (!_supported) {
      return;
    }
    try {
      await _channel.invokeMethod<void>('cancelUploadWorker');
    } on Object catch (error) {
      _log.debug('Cancelling analytics upload worker failed: $error');
    }
  }

  /// 让系统尽快跑一次（网络恢复后调用）。
  Future<bool> expedite() async {
    if (!_supported) {
      return false;
    }
    try {
      final ok = await _channel.invokeMethod<bool>('expediteUploadWorker', {
        'entrypoint': dartEntrypoint,
      });
      return ok ?? false;
    } on Object catch (error) {
      _log.debug('Expediting analytics upload worker failed: $error');
      return false;
    }
  }

  /// 后台补报任务的最短间隔（WorkManager 的周期任务下限是 15 分钟）。
  static const Duration periodicInterval = Duration(minutes: 15);

  /// 上报开关是否允许后台补报。
  bool get enabled => AnalyticsConfig.uploadEnabled && _supported;
}
