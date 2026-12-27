// ============================================================================
// WP-12 · DesktopBiometricAdapter 单元测试
// 覆盖：可用性四态 / 成功失败 / 取消 / 备用凭据 / 锁定 / 无硬件 / 异常降级 /
// 非 Windows 短路。全程注入 fake 平台实现，不触碰真实 local_auth 通道。
// ============================================================================

import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/platform/desktop_biometric_adapter.dart';
import 'package:local_auth/local_auth.dart';

/// 内存 fake 生物识别平台：可切换支持 / 录入 / 验证结果，并模拟异常。
class FakeBiometricPlatform implements DesktopBiometricPlatform {
  bool supported = true;
  bool enrolled = true;
  bool authResult = true;
  dynamic availabilityError;
  dynamic authError;
  int authenticateCalls = 0;

  @override
  Future<bool> isDeviceSupported() async {
    if (availabilityError != null) {
      throw availabilityError!;
    }
    return supported;
  }

  @override
  Future<bool> hasEnrolledBiometrics() async => enrolled;

  @override
  Future<bool> authenticate({required String reason}) async {
    authenticateCalls += 1;
    if (authError != null) {
      throw authError!;
    }
    return authResult;
  }
}

DesktopBiometricAdapter _buildAdapter({
  FakeBiometricPlatform? platform,
  bool isWindows = true,
}) {
  return DesktopBiometricAdapter(
    platform: platform ?? FakeBiometricPlatform(),
    isWindows: isWindows,
  );
}

void main() {
  group('可用性探测', () {
    test('支持且已录入 → available', () async {
      final platform = FakeBiometricPlatform();
      final adapter = _buildAdapter(platform: platform);

      final availability = await adapter.checkAvailability();

      expect(availability, DesktopBiometricAvailability.available);
      expect(adapter.lastError, isNull);
    });

    test('支持但未录入 → notEnrolled', () async {
      final platform = FakeBiometricPlatform()..enrolled = false;
      final adapter = _buildAdapter(platform: platform);

      expect(
        await adapter.checkAvailability(),
        DesktopBiometricAvailability.notEnrolled,
      );
    });

    test('无硬件 / 不支持 → unavailable', () async {
      final platform = FakeBiometricPlatform()..supported = false;
      final adapter = _buildAdapter(platform: platform);

      expect(
        await adapter.checkAvailability(),
        DesktopBiometricAvailability.unavailable,
      );
    });

    test('探测异常平滑回退为 unavailable 并记录 lastError', () async {
      final platform = FakeBiometricPlatform()
        ..availabilityError = StateError('hub bus');
      final adapter = _buildAdapter(platform: platform);

      final availability = await adapter.checkAvailability();

      expect(availability, DesktopBiometricAvailability.unavailable);
      expect(adapter.lastError, isNotNull);
    });

    test('非 Windows → unsupported，且不调用平台通道', () async {
      final platform = FakeBiometricPlatform();
      final adapter = _buildAdapter(platform: platform, isWindows: false);

      expect(adapter.isSupportedOnPlatform, isFalse);
      expect(
        await adapter.checkAvailability(),
        DesktopBiometricAvailability.unsupported,
      );
      expect(platform.authenticateCalls, 0);
    });
  });

  group('验证结果映射', () {
    test('挑战通过 → success', () async {
      final platform = FakeBiometricPlatform()..authResult = true;
      final adapter = _buildAdapter(platform: platform);

      final result = await adapter.authenticate(reason: '解锁小纸');

      expect(result, DesktopBiometricResult.success);
      expect(adapter.lastError, isNull);
    });

    test('Windows 上平台返回 false → cancelled（避免取消 3 次被误判失败隐藏入口）', () async {
      final platform = FakeBiometricPlatform()..authResult = false;
      final adapter = _buildAdapter(platform: platform);

      expect(
        await adapter.authenticate(reason: '解锁小纸'),
        DesktopBiometricResult.cancelled,
      );
    });

    test('用户取消 / 系统取消 / 超时 → cancelled', () async {
      for (final code in <LocalAuthExceptionCode>[
        LocalAuthExceptionCode.userCanceled,
        LocalAuthExceptionCode.systemCanceled,
        LocalAuthExceptionCode.timeout,
      ]) {
        final platform = FakeBiometricPlatform()
          ..authError = LocalAuthException(code: code);
        final adapter = _buildAdapter(platform: platform);

        expect(
          await adapter.authenticate(reason: '解锁小纸'),
          DesktopBiometricResult.cancelled,
          reason: 'code ${code.name}',
        );
      }
    });

    test('用户选择备用凭据 → fallbackPassword', () async {
      final platform = FakeBiometricPlatform()
        ..authError = const LocalAuthException(
          code: LocalAuthExceptionCode.userRequestedFallback,
        );
      final adapter = _buildAdapter(platform: platform);

      expect(
        await adapter.authenticate(reason: '解锁小纸'),
        DesktopBiometricResult.fallbackPassword,
      );
    });

    test('临时 / 生物识别锁定 → failed', () async {
      for (final code in <LocalAuthExceptionCode>[
        LocalAuthExceptionCode.temporaryLockout,
        LocalAuthExceptionCode.biometricLockout,
      ]) {
        final platform = FakeBiometricPlatform()
          ..authError = LocalAuthException(code: code);
        final adapter = _buildAdapter(platform: platform);

        expect(
          await adapter.authenticate(reason: '解锁小纸'),
          DesktopBiometricResult.failed,
          reason: 'code ${code.name}',
        );
      }
    });

    test('无硬件 / 未录入 / 无凭据 → unavailable', () async {
      for (final code in <LocalAuthExceptionCode>[
        LocalAuthExceptionCode.noBiometricHardware,
        LocalAuthExceptionCode.noBiometricsEnrolled,
        LocalAuthExceptionCode.noCredentialsSet,
        LocalAuthExceptionCode.biometricHardwareTemporarilyUnavailable,
      ]) {
        final platform = FakeBiometricPlatform()
          ..authError = LocalAuthException(code: code);
        final adapter = _buildAdapter(platform: platform);

        expect(
          await adapter.authenticate(reason: '解锁小纸'),
          DesktopBiometricResult.unavailable,
          reason: 'code ${code.name}',
        );
      }
    });

    test('设备错误 / 未知错误 → failed 并记录 lastError', () async {
      final platform = FakeBiometricPlatform()
        ..authError = const LocalAuthException(
          code: LocalAuthExceptionCode.deviceError,
        );
      final adapter = _buildAdapter(platform: platform);

      final result = await adapter.authenticate(reason: '解锁小纸');

      expect(result, DesktopBiometricResult.failed);
      expect(adapter.lastError, contains('deviceError'));
    });

    test('未知异常 → failed 且不向外抛出', () async {
      final platform = FakeBiometricPlatform()..authError = StateError('boom');
      final adapter = _buildAdapter(platform: platform);

      final result = await adapter.authenticate(reason: '解锁小纸');

      expect(result, DesktopBiometricResult.failed);
      expect(adapter.lastError, contains('boom'));
    });

    test('非 Windows 直接返回 unavailable，不调平台通道', () async {
      final platform = FakeBiometricPlatform();
      final adapter = _buildAdapter(platform: platform, isWindows: false);

      final result = await adapter.authenticate(reason: '解锁小纸');

      expect(result, DesktopBiometricResult.unavailable);
      expect(platform.authenticateCalls, 0);
    });
  });
}
