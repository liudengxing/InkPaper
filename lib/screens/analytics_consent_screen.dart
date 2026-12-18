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

  Future<void> _showProgramDetails() async {
    if (_busy || _readingPrivacy || !_isCurrent) {
      return;
    }
    final readPolicy = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        scrollable: true,
        title: const Text('用户体验计划'),
        content: const Text(
          '开启开关并点击「进入 Ink Paper」即表示同意加入。关闭开关也能正常使用全部笔记功能。\n\n'
          '加入后，小纸会上传随机安装编号、安装和每日活跃事件、版本、平台与时间，用于改进产品。不会上传笔记内容。\n\n'
          '你可以随时在「设置 → 隐私政策 → 用户体验计划」中退出。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('阅读隐私政策'),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('知道了'),
          ),
        ],
      ),
    );
    if ((readPolicy ?? false) && mounted) {
      await _openPrivacy();
    }
  }

  void _toggleProgram(bool value) {
    if (!_busy && !_needsWithdrawal && _isCurrent) {
      setState(() => _joinCandidate = value);
    }
  }

  Widget _programRow() {
    final enabled = !_busy && !_needsWithdrawal;
    final selected = _joinCandidate && !_needsWithdrawal;
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: SettingsMetrics.rowHorizontalPadding,
        vertical: 8,
      ),
      child: Row(
        children: [
          Expanded(
            child: Row(
              children: [
                Flexible(
                  child: Semantics(
                    toggled: selected,
                    enabled: enabled,
                    child: InkWell(
                      onTap: enabled ? () => _toggleProgram(!selected) : null,
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(minHeight: 48),
                        child: const Align(
                          widthFactor: 1,
                          alignment: Alignment.centerLeft,
                          child: Text(
                            '加入用户体验计划',
                            style: TextStyle(
                              fontSize: 15.5,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                IconButton(
                  tooltip: '了解用户体验计划',
                  onPressed: _busy ? null : _showProgramDetails,
                  icon: Icon(
                    Icons.error_outline_rounded,
                    size: 18,
                    color: SettingsPalette.icon(context),
                  ),
                ),
              ],
            ),
          ),
          ExcludeFocus(
            child: ExcludeSemantics(
              child: SettingsSwitch(
                value: selected,
                onChanged: enabled ? _toggleProgram : null,
              ),
            ),
          ),
        ],
      ),
    );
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
                ? '未能确认退出，重启后仍可能参与。请点击「进入 Ink Paper」重试退出。'
                : choice == _Choice.join
                    ? '加入未完成，请重试或关闭开关后进入。'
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
    final join = widget.offerProgram && _joinCandidate && !_needsWithdrawal;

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
        actions: widget.offerProgram
            ? null
            : [
                IconButton(
                  tooltip: '阅读隐私政策',
                  onPressed: _busy ? null : _openPrivacy,
                  icon: const Icon(Icons.privacy_tip_outlined),
                ),
              ],
        bottomBar: SettingsPrimaryButton(
          label: '进入 Ink Paper',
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
              'Ink Paper',
              style: theme.textTheme.displaySmall?.copyWith(
                fontFamily: 'InkPaperBrand',
                fontWeight: FontWeight.w700,
                color: theme.colorScheme.onSurface,
                height: 1.1,
              ),
            ),
          ),
          if (widget.offerProgram) SettingsSection(children: [_programRow()]),
        ],
      ),
    );
  }
}
