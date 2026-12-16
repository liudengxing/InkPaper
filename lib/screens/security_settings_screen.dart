import 'package:flutter/material.dart';
import 'package:inkpaper/l10n/app_localizations_simple.dart';
import 'package:inkpaper/screens/app_lock/credential_prompt.dart';
import 'package:inkpaper/screens/app_lock/lock_setup_screen.dart';
import 'package:inkpaper/services/app_lock/app_lock_record.dart';
import 'package:inkpaper/services/app_lock/biometric_auth.dart';
import 'package:inkpaper/state/app_lock_controller.dart';
import 'package:inkpaper/widgets/menu_list.dart';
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
    final colors = Theme.of(context).colorScheme;
    final enabled = controller.enabled;

    return Scaffold(
      backgroundColor: colors.surface,
      appBar: AppBar(
        backgroundColor: colors.surface,
        surfaceTintColor: Colors.transparent,
        title: Text(l10n.appLock),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
        children: [
          _BetaWarningBanner(text: l10n.appLockBetaWarning),
          const SizedBox(height: 12),
          MenuSection(
            title: l10n.appLock,
            children: [
              MenuSwitch(
                icon: Icons.lock_outline_rounded,
                title: l10n.appLock,
                subtitle: l10n.appLockDescription,
                value: enabled,
                onChanged: (value) => _setEnabled(context, controller, value),
              ),
              if (enabled) ...[
                MenuRow(
                  icon: controller.method == LockMethod.pin
                      ? Icons.dialpad_rounded
                      : Icons.grid_on_rounded,
                  title: l10n.appLockUnlockMethod,
                  value: controller.method == LockMethod.pin
                      ? l10n.appLockMethodPin
                      : l10n.appLockMethodPattern,
                  onTap: () => _changeCredential(context, controller),
                ),
                MenuSwitch(
                  icon: Icons.fingerprint_rounded,
                  title: l10n.appLockBiometric,
                  subtitle: controller.biometricAvailable
                      ? l10n.appLockBiometricHint
                      : l10n.appLockBiometricUnavailable,
                  value: controller.biometricEnabled,
                  onChanged: controller.biometricAvailable
                      ? (value) => _setBiometric(context, controller, value)
                      : (_) => _showUnavailable(context),
                ),
                _StaticRow(
                  icon: Icons.timer_outlined,
                  title: l10n.appLockImmediate,
                  subtitle: l10n.appLockImmediateHint,
                  value: l10n.appLockOn,
                ),
              ],
            ],
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(6, 0, 6, 24),
            child: Text(
              l10n.appLockSecurityNote,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: colors.onSurface.withValues(alpha: 0.45),
                    height: 1.55,
                  ),
            ),
          ),
        ],
      ),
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
    final verified = await showCredentialPrompt(
      context,
      controller: controller,
      title: l10n.appLockTurnOff,
    );
    if (verified) {
      await controller.disable();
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
    final verified = await showCredentialPrompt(
      context,
      controller: controller,
      title: l10n.appLockEnableBiometricTitle,
    );
    if (!verified || !context.mounted) {
      return;
    }
    final enabled = await controller.setBiometricEnabled(true);
    if (!enabled) {
      if (context.mounted) {
        _showUnavailable(context);
      }
      return;
    }
    final outcome = await controller.authenticateWithBiometrics(
      reason: l10n.appLockBiometricReason,
    );
    if (outcome == BiometricOutcome.success) {
      return;
    }
    // 没验过就回收开关，避免出现「开了但从没成功用过」的状态。
    await controller.setBiometricEnabled(false);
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

/// 「启动锁」还在测试阶段：页面顶部醒目的黄色提示条。
class _BetaWarningBanner extends StatelessWidget {
  const _BetaWarningBanner({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final background =
        isDark ? const Color(0xFF3A2E12) : const Color(0xFFFFF3CD);
    final border = isDark ? const Color(0xFF7B5E1A) : const Color(0xFFF0C36D);
    final foreground =
        isDark ? const Color(0xFFFFE08A) : const Color(0xFF5C4400);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: border, width: 1.2),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.warning_amber_rounded, color: foreground, size: 24),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              text,
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: foreground,
                    fontWeight: FontWeight.w600,
                    height: 1.45,
                  ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 只展示、不可点的设置行（例如「立即锁定」——目前没有别的锁定时机可选）。
class _StaticRow extends StatelessWidget {
  const _StaticRow({
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.value,
  });

  final IconData icon;
  final String title;
  final String subtitle;
  final String value;

  @override
  Widget build(BuildContext context) {
    final foreground = Theme.of(context).colorScheme.onSurface;
    final secondary = foreground.withValues(alpha: 0.68);
    return ListTile(
      visualDensity: menuListDensity,
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 5),
      leading: Icon(icon, color: foreground.withValues(alpha: 0.84)),
      title: Text(title),
      subtitle: Text(subtitle, style: TextStyle(color: secondary)),
      trailing: Text(value, style: TextStyle(color: secondary)),
    );
  }
}
