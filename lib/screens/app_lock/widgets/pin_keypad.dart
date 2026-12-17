import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:inkpaper/l10n/app_localizations_simple.dart';

/// 自绘数字键盘。不用系统键盘的原因：不弹输入法、不留输入法候选词记录、
/// 六位输满即自动提交，节奏和系统锁屏一致。
class PinKeypad extends StatelessWidget {
  const PinKeypad({
    required this.onDigit,
    required this.onDelete,
    this.onBiometric,
    this.enabled = true,
    super.key,
  });

  final ValueChanged<String> onDigit;
  final VoidCallback onDelete;

  /// 传 null 表示不显示指纹键。
  final VoidCallback? onBiometric;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    // 语义标签跟随界面语言，读屏用户听到的不再是写死的中文。
    final l10n = AppLocalizationsSimple.of(context);
    final biometricLabel = l10n?.appLockUseBiometric ?? '使用指纹';
    final deleteLabel = l10n?.appLockDelete ?? '删除';
    Widget key(String digit) => _KeyButton(
          label: digit,
          semanticsLabel: digit,
          enabled: enabled,
          onTap: () => onDigit(digit),
        );

    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 330),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          _row([key('1'), key('2'), key('3')]),
          _row([key('4'), key('5'), key('6')]),
          _row([key('7'), key('8'), key('9')]),
          _row([
            if (onBiometric != null)
              _KeyButton(
                icon: Icons.fingerprint_rounded,
                semanticsLabel: biometricLabel,
                enabled: enabled,
                onTap: onBiometric!,
              )
            else
              const SizedBox(width: 72, height: 64),
            key('0'),
            _KeyButton(
              icon: Icons.backspace_outlined,
              semanticsLabel: deleteLabel,
              enabled: enabled,
              onTap: onDelete,
            ),
          ]),
        ],
      ),
    );
  }

  Widget _row(List<Widget> children) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 5),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceEvenly,
          children: children,
        ),
      );
}

class _KeyButton extends StatelessWidget {
  const _KeyButton({
    required this.semanticsLabel,
    required this.enabled,
    required this.onTap,
    this.label,
    this.icon,
  });

  final String? label;
  final IconData? icon;
  final String semanticsLabel;
  final bool enabled;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Semantics(
      button: true,
      label: semanticsLabel,
      enabled: enabled,
      child: SizedBox(
        width: 72,
        height: 64,
        child: Material(
          type: MaterialType.transparency,
          child: InkResponse(
            onTap: enabled
                ? () {
                    HapticFeedback.selectionClick();
                    onTap();
                  }
                : null,
            radius: 34,
            splashColor: colors.primary.withValues(alpha: 0.08),
            highlightColor: colors.primary.withValues(alpha: 0.06),
            child: Center(
              child: label != null
                  ? Text(
                      label!,
                      style: TextStyle(
                        fontSize: 26,
                        fontWeight: FontWeight.w400,
                        color: colors.onSurface.withValues(
                          alpha: enabled ? 0.9 : 0.3,
                        ),
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    )
                  : Icon(
                      icon,
                      size: 25,
                      color: colors.onSurface.withValues(
                        alpha: enabled ? 0.7 : 0.24,
                      ),
                    ),
            ),
          ),
        ),
      ),
    );
  }
}
