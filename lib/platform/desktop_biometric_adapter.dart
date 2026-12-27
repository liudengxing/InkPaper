// ============================================================================
// WP-12 · Windows Hello 桌面生物识别适配器（DesktopBiometricAdapter）
//
// 对外接口：
//   - 枚举：[DesktopBiometricAvailability]（available / unavailable /
//     notEnrolled / unsupported）、[DesktopBiometricResult]（success /
//     failed / cancelled / unavailable / fallbackPassword）
//   - 平台抽象：[DesktopBiometricPlatform]（真实实现
//     [LocalAuthDesktopBiometricAdapter]）
//   - 门面：[DesktopBiometricAdapter]（单例 `instance`，可注入平台实现）
//
// 设计口径：所有对 `local_auth` 的调用都收口在真实适配器内；门面经注入平台
// 实现可在纯 Dart 单测中用 fake 驱动，不触碰真实平台通道。非 Windows 环境
// 直接返回 unsupported / unavailable；无硬件、未录入、用户取消、锁定或
// 异常一律平滑回退为明确枚举结果，不向外抛出未捕获异常。
//
// 与既有移动端生物识别认证器（`lib/services/app_lock/biometric_auth.dart`）
// 平行，互不改动；桌面端解锁流程由主控在 app_lock 装配时接入本门面。
//
// Windows 注意事项（pub-cache 核对）：`local_auth_windows 2.0.2` 不支持
// `biometricOnly: true`（传入会抛 `UnsupportedError`），因此真实适配器固定
// 以 `biometricOnly: false` 调起系统 Windows Hello 弹窗。
// ============================================================================

import 'package:flutter/services.dart';
import 'package:inkpaper/platform/platform_capabilities.dart';
import 'package:local_auth/local_auth.dart';

/// 桌面生物识别能力可用性。
enum DesktopBiometricAvailability {
  /// 硬件可用且已录入生物识别，可直接调起验证。
  available,

  /// 设备无生物识别硬件，或硬件当前不可用。
  unavailable,

  /// 设备支持生物识别，但尚未录入指纹 / 人脸。
  notEnrolled,

  /// 当前运行平台不支持桌面生物识别（非 Windows）。
  unsupported,
}

/// 一次桌面生物识别验证的结果。
enum DesktopBiometricResult {
  /// 验证通过。
  success,

  /// 挑战失败（指纹 / 人脸不匹配），或设备级错误 / 临时锁定。
  failed,

  /// 用户主动取消，或弹窗被系统收起 / 超时。
  cancelled,

  /// 设备不可用 / 未录入 / 无凭据。
  unavailable,

  /// 用户在系统弹窗中选择改用密码等备用凭据。
  fallbackPassword,
}

/// 生物识别平台抽象接口。
///
/// 生产实现 [LocalAuthDesktopBiometricAdapter] 封装 `local_auth` 3.0.3；
/// 测试侧注入 fake，保证不触发真实平台通道。
abstract class DesktopBiometricPlatform {
  /// 设备是否具备生物识别 / 设备凭据能力（不要求已录入）。
  Future<bool> isDeviceSupported();

  /// 设备当前是否已录入可用的生物识别类型。
  Future<bool> hasEnrolledBiometrics();

  /// 调起系统验证弹窗；返回 true 表示挑战通过，false 表示挑战失败。
  Future<bool> authenticate({required String reason});
}

/// 桌面生物识别门面：可用性探测 + 解锁封装。
class DesktopBiometricAdapter {
  DesktopBiometricAdapter({
    DesktopBiometricPlatform? platform,
    bool? isWindows,
  })  : _platform = platform ?? LocalAuthDesktopBiometricAdapter(),
        _platformEnabled = isWindows ?? PlatformCapabilities.isWindows;

  /// 全局单例：主控在应用锁 / 启动解锁装配时使用。
  static final DesktopBiometricAdapter instance = DesktopBiometricAdapter();

  final DesktopBiometricPlatform _platform;
  final bool _platformEnabled;
  String? _lastError;

  /// 当前运行平台是否支持桌面生物识别（非 Windows 恒为 false）。
  bool get isSupportedOnPlatform => _platformEnabled;

  /// 最近一次探测 / 验证失败原因（无失败为 null）。
  String? get lastError => _lastError;

  /// 探测当前设备生物识别可用性；异常平滑回退为 unavailable。
  Future<DesktopBiometricAvailability> checkAvailability() async {
    if (!_platformEnabled) {
      _lastError = null;
      return DesktopBiometricAvailability.unsupported;
    }
    try {
      final supported = await _platform.isDeviceSupported();
      if (!supported) {
        _lastError = null;
        return DesktopBiometricAvailability.unavailable;
      }
      final enrolled = await _platform.hasEnrolledBiometrics();
      _lastError = null;
      return enrolled
          ? DesktopBiometricAvailability.available
          : DesktopBiometricAvailability.notEnrolled;
    } on Object catch (error) {
      _lastError = error.toString();
      return DesktopBiometricAvailability.unavailable;
    }
  }

  /// 调起 Windows Hello 验证；任何失败 / 取消 / 异常都映射为明确枚举结果。
  Future<DesktopBiometricResult> authenticate({required String reason}) async {
    if (!_platformEnabled) {
      _lastError = null;
      return DesktopBiometricResult.unavailable;
    }
    try {
      final ok = await _platform.authenticate(reason: reason);
      _lastError = null;
      // local_auth_windows 2.0.2 在用户取消 Windows Hello 时返回 false 而不抛异常，
      // 映射为 cancelled 以免连续取消 3 次后触发失败锁定/隐藏入口。
      return ok
          ? DesktopBiometricResult.success
          : DesktopBiometricResult.cancelled;
    } on LocalAuthException catch (error) {
      return _mapLocalAuthException(error);
    } on PlatformException catch (error) {
      _lastError = '${error.code}: ${error.message}';
      return DesktopBiometricResult.failed;
    } on Object catch (error) {
      _lastError = error.toString();
      return DesktopBiometricResult.failed;
    }
  }

  // ── 内部 ──────────────────────────────────────────────────────────────────

  DesktopBiometricResult _mapLocalAuthException(LocalAuthException error) {
    _lastError = '${error.code.name}: ${error.description ?? ''}';
    switch (error.code) {
      case LocalAuthExceptionCode.userCanceled:
      case LocalAuthExceptionCode.systemCanceled:
      case LocalAuthExceptionCode.timeout:
      case LocalAuthExceptionCode.uiUnavailable:
      case LocalAuthExceptionCode.authInProgress:
        return DesktopBiometricResult.cancelled;
      case LocalAuthExceptionCode.userRequestedFallback:
        return DesktopBiometricResult.fallbackPassword;
      case LocalAuthExceptionCode.temporaryLockout:
      case LocalAuthExceptionCode.biometricLockout:
      case LocalAuthExceptionCode.deviceError:
      case LocalAuthExceptionCode.unknownError:
        return DesktopBiometricResult.failed;
      case LocalAuthExceptionCode.noBiometricHardware:
      case LocalAuthExceptionCode.noBiometricsEnrolled:
      case LocalAuthExceptionCode.noCredentialsSet:
      case LocalAuthExceptionCode.biometricHardwareTemporarilyUnavailable:
        return DesktopBiometricResult.unavailable;
    }
  }
}

/// 真实平台实现：封装 `local_auth` 3.0.3 的 [LocalAuthentication]。
///
/// 仅本类直接引用 `local_auth`；门面与测试侧不依赖该插件。
class LocalAuthDesktopBiometricAdapter implements DesktopBiometricPlatform {
  LocalAuthDesktopBiometricAdapter({LocalAuthentication? auth})
      : _auth = auth ?? LocalAuthentication();

  final LocalAuthentication _auth;

  @override
  Future<bool> isDeviceSupported() => _auth.isDeviceSupported();

  @override
  Future<bool> hasEnrolledBiometrics() async {
    final biometrics = await _auth.getAvailableBiometrics();
    return biometrics.isNotEmpty;
  }

  @override
  Future<bool> authenticate({required String reason}) async {
    // Windows 插件不支持 biometricOnly（传 true 抛 UnsupportedError），
    // 这里允许 PIN / 密码作为系统备用凭据，由门面映射 fallbackPassword。
    return _auth.authenticate(localizedReason: reason);
  }
}
