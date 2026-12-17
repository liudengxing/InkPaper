import 'dart:async';

import 'package:flutter/material.dart';
import 'package:inkpaper/l10n/app_localizations_simple.dart';
import 'package:inkpaper/screens/app_lock/widgets/pattern_pad.dart';
import 'package:inkpaper/screens/app_lock/widgets/pin_dots.dart';
import 'package:inkpaper/screens/app_lock/widgets/pin_keypad.dart';
import 'package:inkpaper/services/app_lock/app_lock_record.dart';
import 'package:inkpaper/services/app_lock/app_lock_service.dart';
import 'package:inkpaper/state/app_lock_controller.dart';

/// 弹一个「输入当前密码/图案」的底部面板。验证通过返回 true。
///
/// 用在「开启指纹」「修改凭据」「关闭启动锁」之前：这些动作都会改变安全边界，
/// 必须先证明操作者是本机主人。
Future<bool> showCredentialPrompt(
  BuildContext context, {
  required AppLockController controller,
  required int session,
  String? title,
}) async {
  final result = await showModalBottomSheet<bool>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    backgroundColor: Theme.of(context).colorScheme.surface,
    builder: (sheetContext) => _CredentialPromptSheet(
      controller: controller,
      session: session,
      title: title,
    ),
  );
  return (result ?? false) && controller.isSettingsSessionCurrent(session);
}

class _CredentialPromptSheet extends StatefulWidget {
  const _CredentialPromptSheet({
    required this.controller,
    required this.session,
    this.title,
  });

  final AppLockController controller;
  final int session;
  final String? title;

  @override
  State<_CredentialPromptSheet> createState() => _CredentialPromptSheetState();
}

class _CredentialPromptSheetState extends State<_CredentialPromptSheet> {
  final FocusNode _focusNode = FocusNode();

  String _pin = '';
  String? _error;
  bool _busy = false;
  int _patternResetToken = 0;
  DateTime? _cooldownEnd;
  Timer? _cooldownTimer;

  AppLocalizationsSimple get _l10n => AppLocalizationsSimple.of(context)!;

  LockMethod get _method => widget.controller.method;

  bool get _inCooldown =>
      _cooldownEnd != null && _cooldownEnd!.isAfter(DateTime.now());

  @override
  void initState() {
    super.initState();
    _focusNode.requestFocus();
  }

  @override
  void dispose() {
    _cooldownTimer?.cancel();
    _focusNode.dispose();
    super.dispose();
  }

  void _handleDigit(String digit) {
    if (_busy || _inCooldown || _pin.length >= AppLockService.pinLength) {
      return;
    }
    setState(() {
      _pin += digit;
      _error = null;
    });
    if (_pin.length == AppLockService.pinLength) {
      // 输满六位立刻验证，不再人为等 90ms。
      unawaited(_submit(_pin));
    }
  }

  void _handleDelete() {
    if (_busy || _pin.isEmpty) {
      return;
    }
    setState(() {
      _pin = _pin.substring(0, _pin.length - 1);
      _error = null;
    });
  }

  Future<void> _submit(String secret) async {
    setState(() => _busy = true);
    LockVerification result;
    try {
      result = await widget.controller.verifySettingsCredential(
        secret,
        session: widget.session,
      );
    } on Object {
      if (!mounted) {
        return;
      }
      setState(() {
        _busy = false;
        _pin = '';
        _patternResetToken++;
        _error = _l10n.appLockVerifyFailed;
      });
      return;
    }
    if (!mounted) {
      return;
    }
    if (ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    if (result.success || result.cancelled) {
      Navigator.of(context).pop(result.success);
      return;
    }
    setState(() {
      _busy = false;
      _pin = '';
      _patternResetToken++;
      _error = result.isLockedOut
          ? _l10n.appLockTooManyAttempts
              .replaceAll('%s', _formatDuration(result.lockout))
          : _l10n.appLockWrongCurrent;
    });
    _startCooldown(result.lockout);
  }

  void _startCooldown(Duration lockout) {
    _cooldownTimer?.cancel();
    if (lockout <= Duration.zero) {
      _cooldownEnd = null;
      return;
    }
    _cooldownEnd = DateTime.now().add(lockout);
    _cooldownTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted) {
        timer.cancel();
        return;
      }
      if (!_inCooldown) {
        timer.cancel();
        setState(() {
          _cooldownEnd = null;
          _error = null;
        });
        return;
      }
      setState(() {});
    });
  }

  String _formatDuration(Duration duration) {
    final seconds = (duration.inMilliseconds / 1000).ceil().clamp(0, 3599);
    final minutes = (seconds ~/ 60).toString().padLeft(2, '0');
    final rest = (seconds % 60).toString().padLeft(2, '0');
    return '$minutes:$rest';
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final isPattern = _method == LockMethod.pattern;
    // 冷却中的提示每秒重算，倒计时才会跟着走。
    final cooldown =
        _inCooldown ? _cooldownEnd!.difference(DateTime.now()) : Duration.zero;
    final error = cooldown > Duration.zero
        ? _l10n.appLockTooManyAttempts
            .replaceAll('%s', _formatDuration(cooldown))
        : _error;
    return Padding(
      padding: EdgeInsets.only(
        left: 24,
        right: 24,
        top: 4,
        bottom: MediaQuery.of(context).viewInsets.bottom + 20,
      ),
      child: SingleChildScrollView(
        physics: isPattern ? const NeverScrollableScrollPhysics() : null,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              widget.title ?? _l10n.appLockVerifyTitle,
              style: Theme.of(context)
                  .textTheme
                  .titleMedium
                  ?.copyWith(fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 6),
            Text(
              isPattern
                  ? _l10n.appLockDrawToContinue
                  : _l10n.appLockEnterToContinue,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: colors.onSurface.withValues(alpha: 0.5),
                  ),
            ),
            const SizedBox(height: 20),
            if (!isPattern) ...[
              PinDots(
                count: AppLockService.pinLength,
                filled: _pin.length,
                error: error != null,
              ),
              const SizedBox(height: 8),
              SizedBox(
                height: 24,
                child: Center(
                  child: Text(
                    error ?? '',
                    style: TextStyle(fontSize: 13, color: colors.error),
                  ),
                ),
              ),
              PinKeypad(
                enabled: !_busy && !_inCooldown,
                onDigit: _handleDigit,
                onDelete: _handleDelete,
              ),
            ] else ...[
              PatternPad(
                enabled: !_busy && !_inCooldown,
                error: error != null,
                resetToken: _patternResetToken,
                size: 260,
                onCompleted: (indices) => _submit(indices.join('-')),
              ),
              const SizedBox(height: 8),
              SizedBox(
                height: 24,
                child: Center(
                  child: Text(
                    error ?? _l10n.appLockPatternHint,
                    style: TextStyle(
                      fontSize: 13,
                      color: error == null
                          ? colors.onSurface.withValues(alpha: 0.45)
                          : colors.error,
                    ),
                  ),
                ),
              ),
            ],
            const SizedBox(height: 4),
            TextButton(
              onPressed: _busy ? null : () => Navigator.of(context).pop(false),
              child: Text(_l10n.appLockBack),
            ),
          ],
        ),
      ),
    );
  }
}
