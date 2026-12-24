import 'package:flutter/foundation.dart';

/// 平台能力判断。
///
/// 业务层只问「当前平台能不能做某件事」，不直接散落 `Platform.isAndroid`
/// 之类的判断，这样 Android / Windows 共享同一套业务代码。
///
/// 判断依据是 [defaultTargetPlatform] 而不是 `dart:io` 的 `Platform`：
/// 在 Flutter 测试环境里它默认是 Android，单元测试与 Widget 测试不会因为
/// 跑在 Windows 开发机上就走进桌面分支。
abstract final class PlatformCapabilities {
  const PlatformCapabilities._();

  static bool get isAndroid =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  static bool get isIOS =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS;

  static bool get isWindows =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.windows;

  static bool get isMacOS =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.macOS;

  static bool get isLinux =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.linux;

  /// 桌面端（Windows / macOS / Linux）。
  static bool get isDesktop => isWindows || isMacOS || isLinux;

  /// 移动端（Android / iOS）。
  static bool get isMobile => isAndroid || isIOS;

  /// 原生闹钟通道（AlarmManager / native_alarm）只在 Android 上存在。
  static bool get hasNativeAlarmChannel => isAndroid;

  /// 系统级通知能力：Android/iOS 走 flutter_local_notifications，
  /// Windows 走 local_notifier（WP-12 `DesktopNotificationService`）。
  static bool get hasSystemNotifications => isAndroid || isIOS || isWindows;

  /// 生物识别（指纹/人脸）启动锁：移动端走系统 BiometricPrompt，
  /// Windows 走 Windows Hello（WP-12 `DesktopBiometricAdapter`）；
  /// 无硬件 / 取消时平滑回退应用密码。
  static bool get hasBiometricLock => isAndroid || isIOS || isWindows;

  /// 保存图片/视频到系统相册（image_gallery_saver_plus）只在移动端可用。
  static bool get hasSystemGallery => isAndroid || isIOS;

  /// 系统分享面板（Android 原生通道）只在 Android 上可用；桌面端用导出/默认程序打开。
  static bool get hasSystemShareSheet => isAndroid;

  /// 应用内更新（下载 APK 并安装）只在 Android 上可用。
  static bool get hasInAppApkUpdate => isAndroid;

  /// 语音输入（record + sherpa_onnx 离线转写）：移动端与 Windows 桌面端可用。
  static bool get hasSpeechInput => isAndroid || isIOS || isWindows;

  /// 桌面小组件（AppWidgetProvider）只在 Android 上存在。
  static bool get hasHomeWidgets => isAndroid;

  /// 剪贴板图片读写：桌面端没有相册/图片选择器，但文件选择器可用。
  static bool get hasImagePicker => true;
}
