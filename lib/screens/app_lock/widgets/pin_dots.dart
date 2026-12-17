import 'package:flutter/material.dart';
import 'package:inkpaper/l10n/app_localizations_simple.dart';

/// 密码输入框上方的一排圆点。
class PinDots extends StatelessWidget {
  const PinDots({
    required this.count,
    required this.filled,
    this.error = false,
    super.key,
  });

  final int count;
  final int filled;
  final bool error;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final active = error ? colors.error : colors.primary;
    final inactive = colors.onSurface.withValues(alpha: 0.24);
    final l10n = AppLocalizationsSimple.of(context);
    final progressLabel = l10n?.appLockPinProgress
        .replaceAll('%d', '$filled')
        .replaceAll('%s', '$count');
    return Semantics(
      label: progressLabel,
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          for (var i = 0; i < count; i++)
            AnimatedContainer(
              duration: const Duration(milliseconds: 120),
              curve: Curves.easeOut,
              margin: const EdgeInsets.symmetric(horizontal: 8),
              width: 14,
              height: 14,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: i < filled ? active : Colors.transparent,
                border: Border.all(
                  color: i < filled ? active : inactive,
                  width: 1.4,
                ),
              ),
            ),
        ],
      ),
    );
  }
}
