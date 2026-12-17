import 'package:flutter/material.dart';
import 'package:inkpaper/l10n/app_localizations_simple.dart';
import 'package:inkpaper/screens/app_lock/credential_prompt.dart';
import 'package:inkpaper/screens/app_lock/lock_setup_screen.dart';
import 'package:inkpaper/services/app_lock/app_lock_record.dart';
import 'package:inkpaper/services/app_lock/biometric_auth.dart';
import 'package:inkpaper/state/app_lock_controller.dart';
import 'package:inkpaper/widgets/settings_icons.dart';
import 'package:inkpaper/widgets/settings_kit.dart';
import 'package:provider/provider.dart';

/// 设置 → 安全：启动锁的开关、解锁方式、指纹、锁定时机。
class SecuritySettingsScreen extends StatefulWidget {
  const SecuritySettingsScreen({super.key});

  @override
  State<SecuritySettingsScreen> createState() => _SecuritySettingsScreenState();
}

class _SecuritySettingsScreenState extends State<SecuritySettingsScreen> {
  @override
  void initState() {
    super.initState();
    // 用户可能刚去系统设置里录了指纹 —— 进页面时重新探测一次可用性。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        context.read<AppLockController>().refreshBiometricAvailability();
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final controller = context.watch<AppLockController>();
    final l10n = AppLocalizationsSimple.of(context)!;
    final enabled = controller.enabled;

    return SettingsScaffold(
      title: l10n.appLock,
      children: [
        SettingsInfo(l10n.appLockBetaWarning, danger: true),
        SettingsSection(
          title: l10n.appLock,
          children: [
            SettingsSwitchRow(
              glyph: SettingsGlyph.lock,
              title: l10n.appLock,
              subtitle: l10n.appLockDescription,
              value: enabled,
              onChanged: (value) => _setEnabled(context, controller, value),
            ),
            if (enabled) ...[
              SettingsRow(
                glyph: controller.method == LockMethod.pin
                    ? SettingsGlyph.key
                    : SettingsGlyph.grid,
                title: l10n.appLockUnlockMethod,
                value: controller.method == LockMethod.pin
                    ? l10n.appLockMethodPin
                    : l10n.appLockMethodPattern,
                onTap: () => _changeCredential(context, controller),
              ),
              SettingsSwitchRow(
                glyph: SettingsGlyph.shield,
                title: l10n.appLockBiometric,
                subtitle: controller.biometricAvailable
                    ? l10n.appLockBiometricHint
                    : l10n.appLockBiometricUnavailable,
                value: controller.biometricEnabled,
                onChanged: controller.biometricAvailable
                    ? (value) => _setBiometric(context, controller, value)
                    : (_) => _showUnavailable(context),
              ),
              SettingsRow(
                glyph: SettingsGlyph.clock,
                title: l10n.appLockImmediate,
                subtitle: l10n.appLockImmediateHint,
                value: l10n.appLockOn,
                showChevron: false,
              ),
            ],
          ],
        ),
        SettingsInfo(l10n.appLockSecurityNote),
      ],
    );
  }

  Future<void> _setEnabled(
    BuildContext context,
    AppLockController controller,
    bool value,
  ) async {
    final l10n = AppLocalizationsSimple.of(context)!;
    if (value) {
      final result = await Navigator.of(context).push<LockSetupResult>(
        MaterialPageRoute<LockSetupResult>(
          builder: (_) => LockSetupScreen(controller: controller),
        ),
      );
      if ((result?.saved ?? false) && context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(l10n.appLockOn)),
        );
      }
      return;
    }
    final session = controller.settingsSession;
    if (session == null) {
      return;
    }
    final verified = await showCredentialPrompt(
      context,
      controller: controller,
      session: session,
      title: l10n.appLockTurnOff,
    );
    if (verified && context.mounted) {
      await controller.disable(session: session);
    }
  }

  Future<void> _changeCredential(
    BuildContext context,
    AppLockController controller,
  ) async {
    await Navigator.of(context).push<LockSetupResult>(
      MaterialPageRoute<LockSetupResult>(
        builder: (_) => LockSetupScreen(
          controller: controller,
          requireCurrent: true,
        ),
      ),
    );
  }

  Future<void> _setBiometric(
    BuildContext context,
    AppLockController controller,
    bool value,
  ) async {
    final l10n = AppLocalizationsSimple.of(context)!;
    if (!value) {
      await controller.setBiometricEnabled(false);
      return;
    }
    final session = controller.settingsSession;
    if (session == null) {
      return;
    }
    final verified = await showCredentialPrompt(
      context,
      controller: controller,
      session: session,
      title: l10n.appLockEnableBiometricTitle,
    );
    if (!verified || !context.mounted) {
      return;
    }
    final outcome = await controller.enableBiometrics(
      reason: l10n.appLockBiometricReason,
      session: session,
    );
    if (outcome == BiometricOutcome.success ||
        !controller.isSettingsSessionCurrent(session)) {
      return;
    }
    if (outcome == BiometricOutcome.unavailable && context.mounted) {
      _showUnavailable(context);
      return;
    }
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(l10n.appLockBiometricFailed)),
      );
    }
  }

  void _showUnavailable(BuildContext context) {
    final l10n = AppLocalizationsSimple.of(context)!;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(l10n.appLockBiometricUnavailable)),
    );
  }
}
