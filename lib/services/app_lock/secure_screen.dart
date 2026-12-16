import 'package:flutter/services.dart';
import 'package:inkpaper/utils/logger.dart';

/// 原生窗口防护：锁定时给 Activity 加 FLAG_SECURE。
///
/// 只有 Android 有实现；其它平台调用会被通道异常吞掉，不影响 Flutter 侧逻辑。
/// Kotlin 侧见 `MainActivity.kt` 的 secure_window 通道。
class SecureScreen {
  const SecureScreen();

  static const MethodChannel _channel =
      MethodChannel('com.didichou.inkpaper/secure_window');

  Future<void> setLocked(bool locked) async {
    try {
      await _channel.invokeMethod<void>('setSecure', locked);
    } on MissingPluginException {
      // 单元测试 / 非 Android 平台没有原生实现：静默跳过。
    } on PlatformException catch (error) {
      Log.custom('AppLock').warning('设置窗口防护失败: ${error.message}');
    }
  }
}
