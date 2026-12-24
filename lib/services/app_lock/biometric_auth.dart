import 'dart:io';

import 'package:flutter/services.dart';
import 'package:inkpaper/platform/desktop_biometric_adapter.dart';
import 'package:inkpaper/platform/platform_capabilities.dart';
import 'package:inkpaper/utils/logger.dart';
import 'package:local_auth/local_auth.dart';

/// 一次指纹验证的结果。
enum BiometricOutcome {
  /// 识别通过。
  success,

  /// 指纹不匹配（对应「允许重试」的失败）。
  failed,

  /// 用户主动取消，或弹窗被系统收起；不计入失败次数。
  cancelled,

  /// 设备不可用 / 没有录入指纹 / 权限或硬件问题。
  unavailable,

  /// 连续失败过多被系统临时锁定。
  lockedOut,

  /// 验证通过了，但设备的生物识别登记与开启指纹时不同（换过指纹/人脸）。
  ///
  /// 这种情况**不解锁**：本次验证依据的登记信息已经变了，必须改用主凭据，并由
  /// 用户回设置页重新确认是否继续使用指纹。
  enrollmentChanged,

  /// 用户选择了「使用密码」。
  fallback,
}

/// 指纹能力的抽象，方便测试替换。
abstract class BiometricAuthenticator {
  Future<bool> isAvailable();

  /// 设备当前已登记的生物识别类型，用于检测「换过指纹」。
  Future<List<String>> enrolledBiometrics();

  Future<BiometricOutcome> authenticate({required String reason});
}

/// 生产实现：local_auth（Android BiometricPrompt）。
class LocalAuthBiometricAuthenticator implements BiometricAuthenticator {
  LocalAuthBiometricAuthenticator({
    LocalAuthentication? auth,
    DesktopBiometricAdapter? desktopAdapter,
  })  : _auth = auth ?? LocalAuthentication(),
        _desktop = desktopAdapter ?? DesktopBiometricAdapter.instance;

  final LocalAuthentication _auth;
  final DesktopBiometricAdapter _desktop;

  @override
  Future<bool> isAvailable() async {
    if (PlatformCapabilities.isWindows) {
      try {
        final availability = await _desktop.checkAvailability();
        return availability == DesktopBiometricAvailability.available;
      } on Object catch (error) {
        Log.custom('AppLock').warning('检测 Windows Hello 能力失败: $error');
        return false;
      }
    }
    if (!Platform.isAndroid && !Platform.isIOS) {
      return false;
    }
    try {
      if (!await _auth.isDeviceSupported()) {
        return false;
      }
      final enrolled = await _auth.getAvailableBiometrics();
      return enrolled.isNotEmpty;
    } on Object catch (error) {
      Log.custom('AppLock').warning('检测指纹能力失败: $error');
      return false;
    }
  }

  @override
  Future<List<String>> enrolledBiometrics() async {
    if (PlatformCapabilities.isWindows) {
      try {
        final availability = await _desktop.checkAvailability();
        return availability == DesktopBiometricAvailability.available
            ? const <String>['windows_hello']
            : const <String>[];
      } on Object catch (error) {
        Log.custom('AppLock').warning('读取 Windows Hello 状态失败: $error');
        return const <String>[];
      }
    }
    try {
      final types = await _auth.getAvailableBiometrics();
      return types.map((type) => type.name).toList(growable: false);
    } on Object catch (error) {
      Log.custom('AppLock').warning('读取已登记指纹失败: $error');
      return const <String>[];
    }
  }

  @override
  Future<BiometricOutcome> authenticate({required String reason}) async {
    if (PlatformCapabilities.isWindows) {
      try {
        final result = await _desktop.authenticate(reason: reason);
        return switch (result) {
          DesktopBiometricResult.success => BiometricOutcome.success,
          DesktopBiometricResult.failed => BiometricOutcome.failed,
          DesktopBiometricResult.cancelled => BiometricOutcome.cancelled,
          DesktopBiometricResult.unavailable => BiometricOutcome.unavailable,
          DesktopBiometricResult.fallbackPassword => BiometricOutcome.fallback,
        };
      } on Object catch (error) {
        Log.custom('AppLock').warning('Windows Hello 验证异常: $error');
        return BiometricOutcome.unavailable;
      }
    }
    try {
      final ok = await _auth.authenticate(
        localizedReason: reason,
        // 只接受指纹/人脸：设备 PIN 是另一套凭据，混进来会让用户分不清
        // 「App 密码」和「手机锁屏密码」。
        biometricOnly: true,
        // 指玻璃上的一下按压不该被系统当成转账级别交易。
        sensitiveTransaction: false,
      );
      return ok ? BiometricOutcome.success : BiometricOutcome.failed;
    } on LocalAuthException catch (error) {
      return _mapException(error.code);
    } on PlatformException catch (error) {
      Log.custom('AppLock').warning('指纹验证异常: ${error.code}');
      return BiometricOutcome.unavailable;
    } on Object catch (error) {
      Log.custom('AppLock').warning('指纹验证异常: $error');
      return BiometricOutcome.unavailable;
    }
  }

  BiometricOutcome _mapException(LocalAuthExceptionCode code) {
    return switch (code) {
      LocalAuthExceptionCode.userCanceled ||
      LocalAuthExceptionCode.systemCanceled ||
      LocalAuthExceptionCode.userRequestedFallback ||
      LocalAuthExceptionCode.timeout ||
      LocalAuthExceptionCode.uiUnavailable ||
      LocalAuthExceptionCode.authInProgress =>
        BiometricOutcome.cancelled,
      LocalAuthExceptionCode.temporaryLockout ||
      LocalAuthExceptionCode.biometricLockout =>
        BiometricOutcome.lockedOut,
      LocalAuthExceptionCode.noBiometricHardware ||
      LocalAuthExceptionCode.noBiometricsEnrolled ||
      LocalAuthExceptionCode.noCredentialsSet ||
      LocalAuthExceptionCode.biometricHardwareTemporarilyUnavailable =>
        BiometricOutcome.unavailable,
      LocalAuthExceptionCode.deviceError ||
      LocalAuthExceptionCode.unknownError =>
        BiometricOutcome.failed,
    };
  }
}
