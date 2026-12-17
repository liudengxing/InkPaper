import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:inkpaper/l10n/app_localizations_simple.dart';
import 'package:inkpaper/screens/app_lock/widgets/pattern_pad.dart';
import 'package:inkpaper/screens/app_lock/widgets/pin_dots.dart';
import 'package:inkpaper/screens/app_lock/widgets/pin_keypad.dart';
import 'package:inkpaper/services/app_lock/app_lock_record.dart';
import 'package:inkpaper/services/app_lock/app_lock_service.dart';
import 'package:inkpaper/services/app_lock/biometric_auth.dart';
import 'package:inkpaper/state/app_lock_controller.dart';

/// 锁屏。密码/图案是主凭据，指纹只是快捷方式；指纹连续失败 3 次后只留主凭据。
class AppLockScreen extends StatefulWidget {
  const AppLockScreen({required this.controller, super.key});

  final AppLockController controller;

  @override
  State<AppLockScreen> createState() => _AppLockScreenState();
}

class _AppLockScreenState extends State<AppLockScreen>
    with WidgetsBindingObserver {
  /// 指纹最多自动/手动重试的次数。
  static const int maxBiometricTries = 3;

  /// 锁屏挂上后稍等片刻再弹系统指纹框：让锁屏先画出来，又不会让用户干等。
  static const Duration autoBiometricDelay = Duration(milliseconds: 160);

  String _pin = '';
  String? _error;
  bool _verifying = false;
  int _shakeTick = 0;
  int _patternResetToken = 0;
  bool _patternError = false;
  int _biometricTries = 0;
  bool _biometricHidden = false;
  bool _showForgotHelp = false;
  bool _biometricInFlight = false;
  bool _interruptedByOwnPrompt = false;

  DateTime? _cooldownEnd;
  Timer? _autoPromptTimer;
  Timer? _cooldownTimer;
  Timer? _patternErrorTimer;

  bool get _inCooldown =>
      _cooldownEnd != null && _cooldownEnd!.isAfter(DateTime.now());

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // 重新进入锁屏（从后台回来或页面重建）时，把还在走的冷却倒计时接上，
    // 不然键盘看着能用，输完六位才被告知还要等。
    final remaining = widget.controller.lockoutRemaining;
    if (remaining > Duration.zero) {
      _startCooldown(remaining);
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _scheduleAutoBiometric();
      }
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _autoPromptTimer?.cancel();
    _cooldownTimer?.cancel();
    _patternErrorTimer?.cancel();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      final fromOwnPrompt = _interruptedByOwnPrompt;
      _interruptedByOwnPrompt = false;
      if (!fromOwnPrompt) {
        // 从真正的后台回来（而不是指纹框自己收起）：重新主动弹一次指纹。
        _scheduleAutoBiometric();
      }
      return;
    }
    // 指纹框自己也会让 Activity 失去前台。那一下之后回来的 resumed 不能再
    // 自动弹一次，否则用户刚点取消，指纹框马上又弹回来。
    if (_biometricInFlight) {
      _interruptedByOwnPrompt = true;
    }
  }

  void _scheduleAutoBiometric() {
    _autoPromptTimer?.cancel();
    if (!widget.controller.biometricReady || _biometricHidden) {
      return;
    }
    _autoPromptTimer = Timer(autoBiometricDelay, () {
      if (!mounted) {
        return;
      }
      final lifecycle = WidgetsBinding.instance.lifecycleState;
      if (lifecycle != null && lifecycle != AppLifecycleState.resumed) {
        // 还在后台：别在后台弹系统指纹框，等 resume 再弹。
        return;
      }
      if (_pin.isNotEmpty) {
        // 用户已经开始敲密码了，别在这时弹指纹框打断输入。
        return;
      }
      unawaited(_tryBiometric());
    });
  }

  LockMethod get _method => widget.controller.method;

  bool get _biometricVisible =>
      widget.controller.biometricReady && !_biometricHidden;

  void _handleDigit(String digit) {
    if (_verifying || _inCooldown || _pin.length >= AppLockService.pinLength) {
      return;
    }
    setState(() {
      _pin += digit;
      _error = null;
    });
    if (_pin.length == AppLockService.pinLength) {
      // 输满六位立刻开始验证，不再人为等 90ms：最后一颗圆点和「正在验证…」
      // 会在同一帧里画出来。
      unawaited(_submitPin(_pin));
    }
  }

  void _handleDelete() {
    if (_verifying || _inCooldown || _pin.isEmpty) {
      return;
    }
    setState(() {
      _pin = _pin.substring(0, _pin.length - 1);
      _error = null;
    });
  }

  Future<void> _submitPin(String pin) async {
    setState(() => _verifying = true);
    LockVerification result;
    try {
      result = await widget.controller.submitPin(pin);
    } on Object {
      // 校验过程中出现意外异常时，必须回到可输入状态，不能一直「正在验证…」。
      if (!mounted) {
        return;
      }
      setState(() {
        _verifying = false;
        _pin = '';
        _error = AppLocalizationsSimple.of(context)!.appLockVerifyFailed;
        _shakeTick++;
      });
      unawaited(HapticFeedback.mediumImpact());
      return;
    }
    if (!mounted || result.success) {
      return;
    }
    if (result.cancelled) {
      // 密码是对的，但这期间 App 进过后台：不报错、不抖、不计冷却，
      // 只把输入清空，等用户回来重新输入。
      setState(() {
        _verifying = false;
        _pin = '';
        _error = null;
      });
      return;
    }
    setState(() {
      _verifying = false;
      _pin = '';
      _error = _failureText(result, isPattern: false);
      _shakeTick++;
    });
    unawaited(HapticFeedback.mediumImpact());
    _startCooldown(result.lockout);
  }

  Future<void> _submitPattern(List<int> indices) async {
    if (_verifying || _inCooldown) {
      return;
    }
    setState(() {
      _verifying = true;
      _patternError = false;
      _error = null;
    });
    LockVerification result;
    try {
      result = await widget.controller.submitPattern(indices);
    } on Object {
      if (!mounted) {
        return;
      }
      setState(() {
        _verifying = false;
        _patternError = false;
        _error = AppLocalizationsSimple.of(context)!.appLockVerifyFailed;
        _shakeTick++;
      });
      unawaited(HapticFeedback.mediumImpact());
      return;
    }
    if (!mounted || result.success) {
      return;
    }
    if (result.cancelled) {
      setState(() {
        _verifying = false;
        _patternError = false;
        _patternResetToken++;
        _error = null;
      });
      return;
    }
    setState(() {
      _verifying = false;
      _patternError = true;
      _patternResetToken++;
      _error = _failureText(result, isPattern: true);
      _shakeTick++;
    });
    unawaited(HapticFeedback.mediumImpact());
    _startCooldown(result.lockout);
    // 图案盘的红圈过一会儿淡掉，免得一直像报错。
    _patternErrorTimer?.cancel();
    _patternErrorTimer = Timer(const Duration(milliseconds: 800), () {
      if (mounted && _patternError) {
        setState(() => _patternError = false);
      }
    });
  }

  String _failureText(LockVerification result, {required bool isPattern}) {
    final l10n = AppLocalizationsSimple.of(context)!;
    if (result.isLockedOut) {
      return l10n.appLockTooManyAttempts
          .replaceAll('%s', _formatDuration(result.lockout));
    }
    final base = isPattern ? l10n.appLockWrongPattern : l10n.appLockWrongPin;
    final left = result.attemptsLeftBeforeCooldown;
    if (left <= 0) {
      return base;
    }
    return '$base · ${l10n.appLockAttemptsLeft.replaceAll('%d', '$left')}';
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
        // 冷却结束、键盘重新可用：像刚进锁屏那样自动弹一次指纹，
        // 用户不用再自己去找指纹键。
        _scheduleAutoBiometric();
        return;
      }
      setState(() {});
    });
  }

  String _formatDuration(Duration duration) {
    // 向上取整：还剩 29.2 秒时显示 00:30 而不是 00:29，倒计时更符合直觉。
    final seconds = (duration.inMilliseconds / 1000).ceil().clamp(0, 3599);
    final minutes = (seconds ~/ 60).toString().padLeft(2, '0');
    final rest = (seconds % 60).toString().padLeft(2, '0');
    return '$minutes:$rest';
  }

  Future<void> _tryBiometric() async {
    if (_verifying ||
        _inCooldown ||
        _biometricInFlight ||
        _biometricHidden ||
        !widget.controller.biometricReady) {
      return;
    }
    final l10n = AppLocalizationsSimple.of(context)!;
    _biometricInFlight = true;
    setState(() => _error = null);
    BiometricOutcome? outcome;
    try {
      outcome = await widget.controller.authenticateWithBiometrics(
        reason: l10n.appLockBiometricReason,
      );
    } on Object {
      // 平台异常不能让锁屏「点了没反应」：给一次可见的失败反馈。
      if (mounted) {
        setState(() {
          _error = l10n.appLockVerifyFailed;
          _shakeTick++;
        });
        unawaited(HapticFeedback.mediumImpact());
      }
    } finally {
      _biometricInFlight = false;
    }
    if (!mounted || outcome == null) {
      return;
    }
    switch (outcome) {
      case BiometricOutcome.success:
        return;
      case BiometricOutcome.cancelled:
      case BiometricOutcome.fallback:
        // 用户取消/回退到密码盘：只是这一次不用指纹，指纹入口要留着，
        // 不然点了取消就再也点不了指纹了。
        break;
      case BiometricOutcome.failed:
        _biometricTries++;
        final exhausted = _biometricTries >= maxBiometricTries;
        setState(() {
          _biometricHidden = exhausted;
          _error = exhausted
              ? l10n.appLockBiometricFallback
              : l10n.appLockBiometricFailed;
          _shakeTick++;
        });
        unawaited(HapticFeedback.mediumImpact());
      case BiometricOutcome.lockedOut:
      case BiometricOutcome.unavailable:
        setState(() {
          _biometricHidden = true;
          _error = l10n.appLockBiometricFallback;
        });
      case BiometricOutcome.enrollmentChanged:
        // 指纹本身通过了，但设备上的登记已经变了：这次不算解锁，只提示改用
        // 主凭据。指纹入口也一并收起，避免反复弹一个注定不会成功的验证框。
        setState(() {
          _biometricHidden = true;
          _error = l10n.appLockBiometricEnrollmentChanged;
        });
    }
  }

  void _showForgotSheet() {
    // 门禁挂在 MaterialApp.builder 里、位于 Navigator 之上，这里的 context 没有
    // Navigator 祖先，showDialog 会直接抛异常。帮助层改为画在锁屏自己的 Stack 里。
    setState(() => _showForgotHelp = true);
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final l10n = AppLocalizationsSimple.of(context)!;
    final isPattern = _method == LockMethod.pattern;
    // 冷却中的提示每秒重算一次（_cooldownTimer 会触发重建），倒计时才会真的走。
    final cooldown =
        _inCooldown ? _cooldownEnd!.difference(DateTime.now()) : Duration.zero;
    final error = cooldown > Duration.zero
        ? l10n.appLockTooManyAttempts
            .replaceAll('%s', _formatDuration(cooldown))
        : _error;

    final screen = Scaffold(
      backgroundColor: colors.surface,
      body: DecoratedBox(
        decoration: BoxDecoration(
          gradient: RadialGradient(
            center: const Alignment(0, -0.9),
            radius: 1.2,
            colors: [
              colors.primary.withValues(alpha: 0.08),
              colors.surface,
            ],
            stops: const [0, 0.75],
          ),
        ),
        child: SafeArea(
          child: Column(
            children: [
              Expanded(
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    // 图案盘需要独占手势：高度不够时缩盘，而不是让外层滚动
                    // 视图抢走竖直方向的拖拽（那会让图案画到一半变成滚动）。
                    final padSize = math.min(
                      300.0,
                      math.max(200.0, constraints.maxHeight - 330),
                    );
                    return SingleChildScrollView(
                      padding: const EdgeInsets.fromLTRB(24, 16, 24, 8),
                      physics: isPattern
                          ? const NeverScrollableScrollPhysics()
                          : null,
                      child: ConstrainedBox(
                        constraints: BoxConstraints(
                          minHeight: math.max(0, constraints.maxHeight - 24),
                        ),
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            _Header(
                              title: l10n.appLockLockedTitle,
                              subtitle: l10n.appLockLockedSubtitle,
                            ),
                            const SizedBox(height: 30),
                            if (widget.controller.loadFailed)
                              ..._buildLoadFailedBody(l10n)
                            else if (!isPattern)
                              ..._buildPinBody(l10n, error)
                            else
                              ..._buildPatternBody(l10n, padSize, error),
                          ],
                        ),
                      ),
                    );
                  },
                ),
              ),
              _ForgotButton(onTap: _showForgotSheet),
              const SizedBox(height: 12),
            ],
          ),
        ),
      ),
    );

    if (!_showForgotHelp) {
      return screen;
    }
    return Stack(
      children: [screen, _buildForgotHelp(l10n)],
    );
  }

  Widget _buildForgotHelp(AppLocalizationsSimple l10n) {
    return Positioned.fill(
      child: ColoredBox(
        color: Colors.black54,
        child: Center(
          child: AlertDialog(
            title: Text(l10n.appLockForgotTitle),
            content: Text(l10n.appLockForgotBody),
            actions: [
              TextButton(
                onPressed: () => setState(() => _showForgotHelp = false),
                child: Text(l10n.appLockDone),
              ),
            ],
          ),
        ),
      ),
    );
  }

  List<Widget> _buildLoadFailedBody(AppLocalizationsSimple l10n) {
    return [
      Icon(
        Icons.error_outline_rounded,
        size: 40,
        color: Theme.of(context).colorScheme.error,
      ),
      const SizedBox(height: 12),
      Text(
        l10n.appLockLoadFailed,
        textAlign: TextAlign.center,
        style: const TextStyle(fontSize: 14),
      ),
      const SizedBox(height: 20),
      FilledButton(
        onPressed: _retryLoad,
        child: Text(l10n.appLockRetry),
      ),
    ];
  }

  Future<void> _retryLoad() async {
    await widget.controller.retryLoad();
    if (!mounted) {
      return;
    }
    setState(() {});
  }

  List<Widget> _buildPinBody(AppLocalizationsSimple l10n, String? error) {
    return [
      PinDots(
        count: AppLockService.pinLength,
        filled: _pin.length,
        error: error != null && !_verifying,
      ),
      const SizedBox(height: 12),
      _StatusLine(
        text: _verifying ? l10n.appLockVerifying : error,
        tick: _shakeTick,
        isError: error != null && _verifying == false,
      ),
      const SizedBox(height: 20),
      PinKeypad(
        enabled: !_verifying && !_inCooldown,
        onDigit: _handleDigit,
        onDelete: _handleDelete,
        onBiometric: _biometricVisible ? _tryBiometric : null,
      ),
    ];
  }

  List<Widget> _buildPatternBody(
    AppLocalizationsSimple l10n,
    double padSize,
    String? error,
  ) {
    return [
      PatternPad(
        enabled: !_verifying && !_inCooldown,
        error: _patternError,
        size: padSize,
        resetToken: _patternResetToken,
        onInputStarted: () => _autoPromptTimer?.cancel(),
        onCompleted: _submitPattern,
      ),
      const SizedBox(height: 10),
      Text(
        l10n.appLockPatternHint,
        style: TextStyle(
          fontSize: 12,
          color:
              Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.45),
        ),
      ),
      const SizedBox(height: 14),
      _StatusLine(
        text: _verifying ? l10n.appLockVerifying : error,
        tick: _shakeTick,
        isError: error != null && !_verifying,
      ),
      if (_biometricVisible)
        TextButton.icon(
          onPressed: _verifying || _inCooldown ? null : _tryBiometric,
          icon: const Icon(Icons.fingerprint_rounded, size: 20),
          label: Text(l10n.appLockUseBiometric),
        ),
    ];
  }
}

class _Header extends StatelessWidget {
  const _Header({required this.title, required this.subtitle});

  final String title;
  final String subtitle;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Column(
      children: [
        Container(
          width: 58,
          height: 58,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: colors.primary.withValues(alpha: 0.08),
            border: Border.all(
              color: colors.primary.withValues(alpha: 0.16),
            ),
          ),
          child: Icon(
            Icons.lock_outline_rounded,
            size: 26,
            color: colors.primary,
          ),
        ),
        const SizedBox(height: 18),
        Text(
          title,
          textAlign: TextAlign.center,
          style: theme.textTheme.titleLarge?.copyWith(
            fontWeight: FontWeight.w500,
            letterSpacing: 0.4,
          ),
        ),
        const SizedBox(height: 6),
        Text(
          subtitle,
          textAlign: TextAlign.center,
          style: theme.textTheme.bodySmall?.copyWith(
            color: colors.onSurface.withValues(alpha: 0.5),
          ),
        ),
      ],
    );
  }
}

/// 错误提示：出现时左右轻抖一下，比单纯变红更容易被注意到。
class _StatusLine extends StatelessWidget {
  const _StatusLine({
    required this.text,
    required this.tick,
    required this.isError,
  });

  final String? text;
  final int tick;
  final bool isError;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return SizedBox(
      height: 30,
      child: Semantics(
        liveRegion: true,
        child: Center(
          child: _Shake(
            tick: tick,
            child: AnimatedOpacity(
              duration: const Duration(milliseconds: 160),
              opacity: text == null ? 0 : 1,
              child: Text(
                text ?? '',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 13,
                  color: isError
                      ? colors.error
                      : colors.onSurface.withValues(alpha: 0.5),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Shake extends StatefulWidget {
  const _Shake({required this.tick, required this.child});

  final int tick;
  final Widget child;

  @override
  State<_Shake> createState() => _ShakeState();
}

class _ShakeState extends State<_Shake> with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 320),
  );

  @override
  void didUpdateWidget(covariant _Shake oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.tick != widget.tick) {
      _controller.forward(from: 0);
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, child) {
        final t = _controller.value;
        final dx = math.sin(t * math.pi * 4) * (1 - t) * 6;
        return Transform.translate(offset: Offset(dx, 0), child: child);
      },
      child: widget.child,
    );
  }
}

class _ForgotButton extends StatelessWidget {
  const _ForgotButton({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizationsSimple.of(context)!;
    return TextButton(
      onPressed: onTap,
      child: Text(
        l10n.appLockForgot,
        style: TextStyle(
          fontSize: 13,
          color:
              Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.45),
        ),
      ),
    );
  }
}
