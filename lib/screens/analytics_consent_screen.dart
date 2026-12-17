import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:inkpaper/services/analytics/analytics_coordinator.dart';
import 'package:inkpaper/widgets/settings_icons.dart';
import 'package:inkpaper/widgets/settings_kit.dart';

/// 小纸笔记欢迎页，可附带首次用户体验计划邀请。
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
  bool _joinCandidate = true;
  bool _busy = false;
  bool _readingPrivacy = false;
  // 授权可能先于身份写入成功。此时不能把 accepted 当作欢迎页之前的决定。
  bool _needsWithdrawal = false;
  bool _rolledBack = false;

  bool get _isCurrent =>
      mounted && (ModalRoute.of(context)?.isCurrent ?? false);

  Future<void> _openPrivacy() async {
    if (_busy || _readingPrivacy || !_isCurrent) {
      return;
    }
    _readingPrivacy = true;
    try {
      await context.push('/settings/privacy', extra: false);
    } finally {
      _readingPrivacy = false;
    }
  }

  Future<void> _enter(_Choice choice) async {
    if (_busy || _readingPrivacy || !_isCurrent) {
      return;
    }
    if (choice == _Choice.join && !_joinCandidate) {
      return;
    }
    setState(() => _busy = true);
    if (!widget.offerProgram) {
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
                ? '未能确认退出，重启后仍可能参与。请重试退出。'
                : choice == _Choice.join
                    ? '加入未完成，请重试或选择不加入。'
                    : '未能保存选择，下次启动可能会再次询问。',
          ),
        ),
      );
    }
    if (saved || (choice != _Choice.join && !_needsWithdrawal)) {
      context.go('/');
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
    if (!_isCurrent || (previous.hasDecided && !retryJoin)) {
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
    final accent = SettingsPalette.accent(context);
    final showJoin = widget.offerProgram && _joinCandidate && !_needsWithdrawal;

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) {
          _enter(_Choice.back);
        }
      },
      child: SettingsScaffold(
        title: '欢迎使用小纸笔记',
        showBack: false,
        bottomBar: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (_busy) ...[
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: LinearProgressIndicator(color: accent),
              ),
            ],
            if (showJoin) ...[
              SettingsPrimaryButton(
                label: '同意加入并进入 Ink Paper',
                glyph: SettingsGlyph.check,
                onPressed: _busy ? null : () => _enter(_Choice.join),
              ),
              const SizedBox(height: 8),
              SettingsSecondaryButton(
                label: '不加入，直接进入',
                onPressed: _busy ? null : () => _enter(_Choice.decline),
              ),
            ] else
              SettingsPrimaryButton(
                label: _needsWithdrawal ? '重试退出并进入 Ink Paper' : '进入 Ink Paper',
                glyph: _needsWithdrawal
                    ? SettingsGlyph.refresh
                    : SettingsGlyph.chevronRight,
                onPressed: _busy ? null : () => _enter(_Choice.decline),
              ),
          ],
        ),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 18, 4, 0),
            child: Text(
              'Ink Paper',
              style: theme.textTheme.displaySmall?.copyWith(
                fontFamily: 'InkPaperBrand',
                fontWeight: FontWeight.w700,
                color: theme.colorScheme.onSurface,
                height: 1.1,
              ),
            ),
          ),
          if (widget.offerProgram) ...[
            SettingsSection(
              children: [
                SettingsSwitchRow(
                  glyph: SettingsGlyph.shield,
                  title: '加入用户体验计划',
                  value: _joinCandidate && !_needsWithdrawal,
                  onChanged: _busy || _needsWithdrawal
                      ? null
                      : (value) => setState(() => _joinCandidate = value),
                ),
              ],
            ),
            const SettingsInfo(
              '参与后会上传随机安装编号、安装和每日活跃事件、版本、平台与时间，用于改进小纸。'
              '笔记内容不会随统计上传。可在设置的「隐私政策」中随时退出。',
            ),
          ],
          SettingsSection(
            children: [
              SettingsRow(
                glyph: SettingsGlyph.lock,
                title: '阅读隐私政策',
                onTap: _busy ? null : _openPrivacy,
              ),
            ],
          ),
        ],
      ),
    );
  }
}
