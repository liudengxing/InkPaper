import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:inkpaper/l10n/app_localizations_simple.dart';
import 'package:inkpaper/screens/app_lock/widgets/pattern_pad.dart';
import 'package:inkpaper/screens/app_lock/widgets/pin_dots.dart';
import 'package:inkpaper/screens/app_lock/widgets/pin_keypad.dart';
import 'package:inkpaper/services/app_lock/app_lock_record.dart';
import 'package:inkpaper/services/app_lock/app_lock_service.dart';
import 'package:inkpaper/services/app_lock/biometric_auth.dart';
import 'package:inkpaper/state/app_lock_controller.dart';

/// 设置 / 修改启动锁凭据的流程：先验证旧凭据（修改时）→ 输入 → 确认 → 保存 →
/// 可选开启指纹。保存成功后 pop(true)。
class LockSetupScreen extends StatefulWidget {
  const LockSetupScreen({
    required this.controller,
    this.requireCurrent = false,
    super.key,
  });

  final AppLockController controller;

  /// 修改已有启动锁时为 true：先验证当前密码/图案。
  final bool requireCurrent;

  @override
  State<LockSetupScreen> createState() => _LockSetupScreenState();
}

enum _Phase { verifyCurrent, enter, confirm }

class _LockSetupScreenState extends State<LockSetupScreen> {
  late LockMethod _method = widget.controller.method;
  _Phase _phase = _Phase.enter;
  int? _verifiedSession;
  String _pin = '';
  String _firstSecret = '';
  String? _error;
  bool _busy = false;
  int _patternResetToken = 0;
  DateTime? _cooldownEnd;
  Timer? _cooldownTimer;

  bool get _inCooldown =>
      _cooldownEnd != null && _cooldownEnd!.isAfter(DateTime.now());

  AppLocalizationsSimple get _l10n => AppLocalizationsSimple.of(context)!;

  @override
  void initState() {
    super.initState();
    if (widget.requireCurrent && widget.controller.enabled) {
      _phase = _Phase.verifyCurrent;
      _method = widget.controller.method;
    }
  }

  @override
  void dispose() {
    _cooldownTimer?.cancel();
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
      // 输满六位立刻进入下一步，不再人为等 90ms。
      unawaited(_onPinComplete(_pin));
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

  Future<void> _onPinComplete(String pin) async {
    switch (_phase) {
      case _Phase.verifyCurrent:
        await _verifyCurrent(pin);
      case _Phase.enter:
        setState(() {
          _firstSecret = pin;
          _pin = '';
          _phase = _Phase.confirm;
          _error = null;
        });
      case _Phase.confirm:
        if (pin == _firstSecret) {
          await _save(_firstSecret);
        } else {
          setState(() {
            _pin = '';
            _firstSecret = '';
            _phase = _Phase.enter;
            _error = _l10n.appLockPinMismatch;
          });
        }
    }
  }

  Future<void> _onPatternComplete(List<int> indices) async {
    final secret = indices.join('-');
    switch (_phase) {
      case _Phase.verifyCurrent:
        await _verifyCurrent(secret);
      case _Phase.enter:
        setState(() {
          _firstSecret = secret;
          _patternResetToken++;
          _phase = _Phase.confirm;
          _error = null;
        });
      case _Phase.confirm:
        if (secret == _firstSecret) {
          await _save(_firstSecret);
        } else {
          setState(() {
            _firstSecret = '';
            _patternResetToken++;
            _phase = _Phase.enter;
            _error = _l10n.appLockPatternMismatch;
          });
        }
    }
  }

  Future<void> _verifyCurrent(String secret) async {
    final session = widget.controller.settingsSession;
    if (session == null) {
      return;
    }
    setState(() => _busy = true);
    final result = await widget.controller.verifySettingsCredential(
      secret,
      session: session,
    );
    if (!mounted) {
      return;
    }
    if (result.success) {
      setState(() {
        _busy = false;
        _pin = '';
        _patternResetToken++;
        _phase = _Phase.enter;
        _verifiedSession = session;
        _error = null;
      });
      return;
    }
    setState(() {
      _busy = false;
      _pin = '';
      _patternResetToken++;
      _error = result.cancelled ? null : _currentFailureText(result);
    });
    _startCooldown(result.lockout);
  }

  String _currentFailureText(LockVerification result) {
    if (result.isLockedOut) {
      return _l10n.appLockTooManyAttempts
          .replaceAll('%s', _formatDuration(result.lockout));
    }
    return _l10n.appLockWrongCurrent;
  }

  Future<void> _save(String secret) async {
    final session = widget.requireCurrent
        ? _verifiedSession
        : widget.controller.settingsSession;
    if (session == null ||
        !widget.controller.isSettingsSessionCurrent(session)) {
      _resetAfterStaleSession();
      return;
    }
    setState(() {
      _busy = true;
      _pin = '';
      _error = null;
    });
    try {
      final saved = await widget.controller.setCredential(
        method: _method,
        secret: secret,
        session: session,
      );
      if (!saved) {
        if (mounted) {
          _resetAfterStaleSession();
        }
        return;
      }
    } on Object {
      if (mounted) {
        setState(() {
          _busy = false;
          _phase = _Phase.enter;
          _firstSecret = '';
          _error = _l10n.appLockSaveFailed;
        });
      }
      return;
    }
    if (!mounted) {
      return;
    }
    final fingerprintEnabled = await _offerFingerprint();
    if (!mounted) {
      return;
    }
    Navigator.of(context).pop(
      LockSetupResult(
        saved: true,
        fingerprintEnabled: fingerprintEnabled,
      ),
    );
  }

  void _resetAfterStaleSession() {
    setState(() {
      _busy = false;
      _verifiedSession = null;
      _phase = widget.requireCurrent ? _Phase.verifyCurrent : _Phase.enter;
      _method = widget.controller.method;
      _firstSecret = '';
      _pin = '';
      _patternResetToken++;
      _error = null;
    });
  }

  /// 保存成功后询问是否开启指纹；只有真的验过一次指纹才保留开关。
  Future<bool> _offerFingerprint() async {
    final session = widget.controller.settingsSession;
    if (session == null || !widget.controller.biometricAvailable) {
      return false;
    }
    final enable = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(_l10n.appLockEnableBiometricTitle),
        content: Text(_l10n.appLockEnableBiometricBody),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(_l10n.appLockLater),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(_l10n.appLockEnable),
          ),
        ],
      ),
    );
    if (enable != true || !mounted) {
      return false;
    }
    final outcome = await widget.controller.enableBiometrics(
      reason: _l10n.appLockBiometricReason,
      session: session,
    );
    return outcome == BiometricOutcome.success;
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

  String get _instruction {
    switch (_phase) {
      case _Phase.verifyCurrent:
        return _method == LockMethod.pin
            ? _l10n.appLockEnterToContinue
            : _l10n.appLockDrawToContinue;
      case _Phase.enter:
        return _method == LockMethod.pin
            ? _l10n.appLockEnterPin
            : _l10n.appLockEnterPattern;
      case _Phase.confirm:
        return _method == LockMethod.pin
            ? _l10n.appLockConfirmPin
            : _l10n.appLockConfirmPattern;
    }
  }

  void _selectMethod(LockMethod method) {
    if (method == _method) {
      return;
    }
    setState(() {
      _method = method;
      _phase = _Phase.enter;
      _firstSecret = '';
      _pin = '';
      _patternResetToken++;
      _error = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final canSwitchMethod = _phase != _Phase.verifyCurrent;
    // 冷却中的提示每秒重算，倒计时才会跟着走。
    final cooldown =
        _inCooldown ? _cooldownEnd!.difference(DateTime.now()) : Duration.zero;
    final error = cooldown > Duration.zero
        ? _l10n.appLockTooManyAttempts
            .replaceAll('%s', _formatDuration(cooldown))
        : _error;
    return PopScope(
      canPop: !_busy,
      child: Scaffold(
        backgroundColor: colors.surface,
        appBar: AppBar(
          backgroundColor: colors.surface,
          surfaceTintColor: Colors.transparent,
          title: Text(
            widget.requireCurrent && _phase == _Phase.verifyCurrent
                ? _l10n.appLockVerifyTitle
                : widget.requireCurrent
                    ? _l10n.appLockChangeTitle
                    : _l10n.appLockSetTitle,
          ),
        ),
        body: SafeArea(
          child: Column(
            children: [
              Expanded(
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    // 图案盘不该和外层滚动抢竖直拖拽，空间不够时缩盘。
                    final padSize = math.min(
                      300.0,
                      math.max(200.0, constraints.maxHeight - 430),
                    );
                    return SingleChildScrollView(
                      padding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
                      physics: _method == LockMethod.pattern
                          ? const NeverScrollableScrollPhysics()
                          : null,
                      child: Column(
                        children: [
                          if (canSwitchMethod) ...[
                            SegmentedButton<LockMethod>(
                              segments: [
                                ButtonSegment(
                                  value: LockMethod.pin,
                                  label: Text(_l10n.appLockMethodPin),
                                  icon: const Icon(
                                    Icons.dialpad_rounded,
                                    size: 18,
                                  ),
                                ),
                                ButtonSegment(
                                  value: LockMethod.pattern,
                                  label: Text(_l10n.appLockMethodPattern),
                                  icon: const Icon(
                                    Icons.grid_on_rounded,
                                    size: 18,
                                  ),
                                ),
                              ],
                              selected: {_method},
                              showSelectedIcon: false,
                              onSelectionChanged: _busy
                                  ? null
                                  : (selection) =>
                                      _selectMethod(selection.first),
                            ),
                            const SizedBox(height: 26),
                          ] else
                            const SizedBox(height: 8),
                          Text(
                            _instruction,
                            style: Theme.of(context)
                                .textTheme
                                .titleMedium
                                ?.copyWith(
                                  fontWeight: FontWeight.w500,
                                ),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            widget.requireCurrent &&
                                    _phase != _Phase.verifyCurrent
                                ? _l10n.appLockBiometricReenable
                                : _l10n.appLockSetupSubtitle,
                            textAlign: TextAlign.center,
                            style: Theme.of(context)
                                .textTheme
                                .bodySmall
                                ?.copyWith(
                                  color:
                                      colors.onSurface.withValues(alpha: 0.5),
                                ),
                          ),
                          const SizedBox(height: 26),
                          if (_method == LockMethod.pin)
                            ..._buildPinBody(error)
                          else
                            ..._buildPatternBody(padSize, error),
                        ],
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  List<Widget> _buildPinBody(String? error) {
    return [
      PinDots(
        count: AppLockService.pinLength,
        filled: _pin.length,
        error: error != null,
      ),
      const SizedBox(height: 14),
      SizedBox(
        height: 26,
        child: Center(
          child: Text(
            error ?? '',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 13,
              color: error == null
                  ? Colors.transparent
                  : Theme.of(context).colorScheme.error,
            ),
          ),
        ),
      ),
      const SizedBox(height: 10),
      PinKeypad(
        enabled: !_busy && !_inCooldown,
        onDigit: _handleDigit,
        onDelete: _handleDelete,
      ),
    ];
  }

  List<Widget> _buildPatternBody(double padSize, String? error) {
    return [
      PatternPad(
        enabled: !_busy && !_inCooldown,
        error: error != null,
        size: padSize,
        resetToken: _patternResetToken,
        onCompleted: _onPatternComplete,
      ),
      const SizedBox(height: 10),
      SizedBox(
        height: 26,
        child: Center(
          child: Text(
            error ?? _l10n.appLockPatternHint,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 13,
              color: error == null
                  ? Theme.of(context)
                      .colorScheme
                      .onSurface
                      .withValues(alpha: 0.45)
                  : Theme.of(context).colorScheme.error,
            ),
          ),
        ),
      ),
      if (_busy) ...[
        const SizedBox(height: 8),
        Text(
          _l10n.appLockSettingUp,
          style: TextStyle(
            fontSize: 12,
            color:
                Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.4),
          ),
        ),
      ],
    ];
  }
}

/// 设置流程的返回值。
class LockSetupResult {
  const LockSetupResult({required this.saved, this.fingerprintEnabled = false});

  final bool saved;
  final bool fingerprintEnabled;
}
