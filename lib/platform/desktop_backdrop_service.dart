import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:inkpaper/platform/platform_capabilities.dart';
import 'package:inkpaper/screens/desktop/desktop_liquid_glass.dart';
import 'package:inkpaper/screens/desktop/desktop_style.dart';

/// Windows 11 原生 DWM 桌面透视材质（Mica / Acrylic）桥接服务。
///
/// 通过 `inkpaper/desktop_backdrop` 通道调用 `windows/runner/flutter_window.cpp`
/// 中的 `DwmSetWindowAttribute(DWMWA_SYSTEMBACKDROP_TYPE)` 与无冲突的原生 DWM
/// 边框扩展（不调用会覆盖 Win11 DWM 的旧版 `windowManager.setBackgroundColor`）；
/// 在非 Windows 平台、Windows 10 或测试环境下自动安全回退到纯净银雾底图，零黑屏风险。
class DesktopBackdropService {
  DesktopBackdropService._();

  static final DesktopBackdropService instance = DesktopBackdropService._();

  static const MethodChannel _channel =
      MethodChannel('inkpaper/desktop_backdrop');

  /// 当前是否已成功激活 Windows 11 原生 DWM 透视材质。
  final ValueNotifier<bool> systemBackdropActive = ValueNotifier<bool>(false);

  String? _lastSignature;
  ({
    DesktopPaperSkin skin,
    bool isDark,
    DesktopGlassBackdropMode mode
  })? _lastRequest;

  /// 根据当前皮肤、明暗度与底景模式同步原生窗口材质。
  Future<bool> apply({
    required DesktopPaperSkin skin,
    required bool isDark,
    required DesktopGlassBackdropMode mode,
  }) async {
    _lastRequest = (skin: skin, isDark: isDark, mode: mode);
    final wantNative = PlatformCapabilities.isWindows &&
        skin == DesktopPaperSkin.liquidGlass &&
        mode != DesktopGlassBackdropMode.aurora;
    final nativeMode = !wantNative
        ? 'none'
        : (mode == DesktopGlassBackdropMode.desktopAcrylic
            ? 'acrylic'
            : 'mica');
    final signature = '$nativeMode|$isDark';
    if (_lastSignature == signature) {
      return systemBackdropActive.value;
    }
    _lastSignature = signature;

    if (!PlatformCapabilities.isWindows) {
      systemBackdropActive.value = false;
      return false;
    }

    try {
      final applied = await _channel.invokeMethod<bool>(
        'setBackdrop',
        <String, Object>{
          'mode': nativeMode,
          'dark': isDark,
        },
      );
      final active = wantNative && (applied ?? false);
      systemBackdropActive.value = active;
      return active;
    } on Object {
      systemBackdropActive.value = false;
      return false;
    }
  }

  /// 在窗口隐藏原生标题栏（`setTitleBarStyleHidden` 会重置 DWM 边距）后重新同步。
  Future<bool> reapply() async {
    final request = _lastRequest;
    if (request == null) {
      return systemBackdropActive.value;
    }
    _lastSignature = null;
    return apply(
      skin: request.skin,
      isDark: request.isDark,
      mode: request.mode,
    );
  }
}
