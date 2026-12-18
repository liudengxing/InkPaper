import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:inkpaper/services/analytics/analytics_coordinator.dart';
import 'package:inkpaper/widgets/settings_icons.dart';
import 'package:inkpaper/widgets/settings_kit.dart';

/// 首次启动的「用户服务协议和隐私政策」同意页（仿 flomo 首次启动页）。
///
/// 版式：品牌大字 → 「用户服务协议和隐私政策」标题 → 说明段落（其中
/// 《用户协议》《隐私政策》是可点的内联链接）→ 底部一个「进入 InkPaper」。
/// 不再放「加入用户体验计划」开关：该入口移到隐私政策页里，默认打开。
class AnalyticsConsentScreen extends StatefulWidget {
  const AnalyticsConsentScreen({
    required this.offerProgram,
    super.key,
    this.coordinator,
  });

  final AnalyticsCoordinator? coordinator;

  final bool offerProgram;

  @override
  State<AnalyticsConsentScreen> createState() => _AnalyticsConsentScreenState();
}

enum _Choice { join, decline, back }

class _AnalyticsConsentScreenState extends State<AnalyticsConsentScreen> {
  bool _busy = false;
  bool _readingPolicy = false;
  // 授权可能先于身份写入成功。此时不能把 accepted 当作欢迎页之前的决定。
  bool _needsWithdrawal = false;
  bool _rolledBack = false;

  bool get _isCurrent =>
      mounted && (ModalRoute.of(context)?.isCurrent ?? false);

  Future<void> _openPrivacy() async {
    if (_busy || _readingPolicy || !_isCurrent) {
      return;
    }
    _readingPolicy = true;
    try {
      await context.push('/settings/privacy');
    } finally {
      _readingPolicy = false;
    }
  }

  Future<void> _openAgreement() async {
    if (_busy || _readingPolicy || !_isCurrent) {
      return;
    }
    _readingPolicy = true;
    try {
      await context.push('/settings/agreement');
    } finally {
      _readingPolicy = false;
    }
  }

  Future<void> _enter(_Choice choice) async {
    if (_busy || _readingPolicy || !_isCurrent) {
      return;
    }
    setState(() => _busy = true);
    if (!widget.offerProgram) {
      await _markWelcomeSeen(
        widget.coordinator ?? AnalyticsCoordinator.instance,
      );
      if (!mounted) {
        return;
      }
      context.go('/');
      return;
    }

    var saved = false;
    try {
      saved = await _saveChoice(choice);
    } on Object {
      // 不把失败当作授权，也不因无法保存拒绝而拦住用户。
    }
    if (!mounted) {
      return;
    }
    setState(() => _busy = false);
    if (!_isCurrent) {
      return;
    }
    if (!saved) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            _needsWithdrawal
                ? '未能确认退出，重启后仍可能参与。请点击「进入 InkPaper」重试退出。'
                : choice == _Choice.join
                    ? '加入未完成，请重试或关闭开关后进入。'
                    : '未能保存选择，下次启动可能会再次询问。',
          ),
        ),
      );
    }
    if (saved || (choice != _Choice.join && !_needsWithdrawal)) {
      await _markWelcomeSeen(
        widget.coordinator ?? AnalyticsCoordinator.instance,
      );
      if (!mounted) {
        return;
      }
      context.go('/');
    }
  }

  Future<void> _markWelcomeSeen(AnalyticsCoordinator coordinator) async {
    try {
      await coordinator.markWelcomeSeen();
    } on Object {
      // 记录失败不应拦住用户进入首页：下次启动会再弹一次欢迎页而已。
    }
  }

  Future<bool> _saveChoice(_Choice choice) async {
    final coordinator = widget.coordinator ?? AnalyticsCoordinator.instance;
    if (_needsWithdrawal) {
      return _retryWithdrawal(coordinator);
    }
    final previous = await coordinator.consentState();
    final retryJoin =
        _rolledBack && choice == _Choice.join && !previous.isAccepted;
    if (!_isCurrent ||
        (previous.hasDecided && previous.welcomeSeen && !retryJoin)) {
      return previous.hasDecided;
    }
    switch (choice) {
      case _Choice.join:
        _needsWithdrawal = true;
        try {
          if (await coordinator.grantConsent()) {
            _needsWithdrawal = false;
            return true;
          }
        } on Object {
          // 无法判断同意是否已落盘，按部分成功处理。
        }
        _rolledBack = await _retryWithdrawal(coordinator);
        return false;
      case _Choice.decline:
        final report = await coordinator.withdrawConsentDetailed();
        return report.consentPersisted;
      case _Choice.back:
        // 老用户重看欢迎页时按返回：保留原选择，不改写授权状态。
        if (previous.hasDecided) {
          return true;
        }
        await coordinator.dismissConsentPrompt();
        return (await coordinator.consentState()).hasDecided;
    }
  }

  Future<bool> _retryWithdrawal(AnalyticsCoordinator coordinator) async {
    final report = await coordinator.withdrawConsentDetailed();
    _needsWithdrawal = !report.consentPersisted;
    return report.consentPersisted;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final join = widget.offerProgram && !_needsWithdrawal;

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) {
          _enter(_Choice.back);
        }
      },
      child: SettingsScaffold(
        title: '',
        showBack: false,
        bottomBar: SettingsPrimaryButton(
          label: '进入 InkPaper',
          glyph: SettingsGlyph.chevronRight,
          busy: _busy,
          onPressed: _busy
              ? null
              : () => _enter(join ? _Choice.join : _Choice.decline),
        ),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 18, 4, 0),
            child: Text(
              'InkPaper',
              style: theme.textTheme.displaySmall?.copyWith(
                fontFamily: 'InkPaperBrand',
                fontWeight: FontWeight.w700,
                color: theme.colorScheme.onSurface,
                height: 1.1,
              ),
            ),
          ),
          const SizedBox(height: 44),
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 0, 4, 0),
            child: Text(
              '用户服务协议和隐私政策',
              style: TextStyle(
                fontSize: 20,
                fontWeight: FontWeight.w600,
                color: colors.onSurface,
              ),
            ),
          ),
          const SizedBox(height: 18),
          _PolicyParagraph(
            children: [
              const TextSpan(text: '感谢你选择 InkPaper。\n\n'),
              const TextSpan(
                text:
                    '为了帮你更好地记录、整理、回顾过往记录，我们将依据《用户协议》和《隐私政策》来帮你了解：我们如何收集个人信息、如何使用及存储个人信息，以及你享有的相关权利。\n\n',
              ),
              const TextSpan(text: '在你开始使用我们的服务前，请务必仔细阅读'),
              TextSpan(
                text: '《用户协议》',
                style: _linkStyle(context),
                recognizer: TapGestureRecognizer()..onTap = _openAgreement,
              ),
              const TextSpan(text: '和'),
              TextSpan(
                text: '《隐私政策》',
                style: _linkStyle(context),
                recognizer: TapGestureRecognizer()..onTap = _openPrivacy,
              ),
              const TextSpan(text: '，尤其是加粗等标志性内容。\n\n'),
              const TextSpan(
                text:
                    '使用 AI 功能时，你的内容会发送给第三方大模型，用于相关理解和生成，不会用于模型训练。AI 有时也会出错，重要内容请再次核对。\n\n',
              ),
              const TextSpan(
                text: '如果你同意，请点击「进入 InkPaper」，开始接受我们的服务。',
              ),
            ],
          ),
          const SizedBox(height: 26),
        ],
      ),
    );
  }

  TextStyle _linkStyle(BuildContext context) => TextStyle(
        fontSize: 14.5,
        height: 1.75,
        color: SettingsPalette.accent(context),
        fontWeight: FontWeight.w500,
        decoration: TextDecoration.underline,
        decorationColor: SettingsPalette.accent(context),
      );
}

/// 一段可点内联链接的正文段落（Text.rich 承载 TextSpan）。
class _PolicyParagraph extends StatelessWidget {
  const _PolicyParagraph({required this.children});

  final List<InlineSpan> children;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 0, 4, 0),
      child: Text.rich(
        TextSpan(
          children: children,
          style: TextStyle(
            fontSize: 14.5,
            height: 1.75,
            color: colors.onSurface.withValues(alpha: 0.78),
          ),
        ),
      ),
    );
  }
}
