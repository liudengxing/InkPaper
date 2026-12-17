import 'package:flutter/material.dart';
import 'package:inkpaper/l10n/app_localizations_simple.dart';
import 'package:inkpaper/providers/app_provider.dart';
import 'package:inkpaper/services/memos_import_runner.dart';
import 'package:inkpaper/utils/snackbar_utils.dart';
import 'package:inkpaper/widgets/settings_icons.dart';
import 'package:inkpaper/widgets/settings_kit.dart';
import 'package:provider/provider.dart';

/// 「从 Memos 导入」页面。
///
/// 只做三件事：收地址与令牌、选读取范围、把结果说清楚。
/// * **凭据只用于这一次导入**：令牌只进 [MemosImportRunner.run]，用完随会话
///   丢弃，不写偏好、不进日志、页面销毁也不留副本。
/// * **一条都没写时不假装成功**：清单不完整、读取失败、写库失败都各自提示，
///   并且都能直接「重试」。
/// * **附件不齐的条目单独计数**：那些笔记整条没写进库，重试时只会补它们。
class MemosImportScreen extends StatefulWidget {
  const MemosImportScreen({super.key, this.runner});

  /// 测试注入用；不传时用生产编排（真实会话 + 真实导入器）。
  final MemosImportRunner? runner;

  @override
  State<MemosImportScreen> createState() => _MemosImportScreenState();
}

class _MemosImportScreenState extends State<MemosImportScreen> {
  final TextEditingController _serverController = TextEditingController();
  final TextEditingController _tokenController = TextEditingController();

  MemosImportScopePreset _scope = MemosImportScopePreset.extended;
  bool _isRunning = false;
  MemosImportSummary? _summary;

  @override
  void dispose() {
    _serverController.dispose();
    _tokenController.dispose();
    super.dispose();
  }

  MemosImportRunner get _runner => widget.runner ?? MemosImportRunner();

  void _clearFailedResult() {
    if (_summary?.isSuccess == false) {
      setState(() => _summary = null);
    }
  }

  Future<void> _runImport() async {
    if (_isRunning) {
      return;
    }
    final server = _serverController.text.trim();
    final token = _tokenController.text.trim();
    final l10n = AppLocalizationsSimple.of(context);

    if (server.isEmpty) {
      SnackBarUtils.showError(
        context,
        l10n?.memosServerRequired ?? '请填写服务器地址',
      );
      return;
    }
    if (token.isEmpty) {
      SnackBarUtils.showError(
        context,
        l10n?.memosTokenRequired ?? '请填写访问令牌',
      );
      return;
    }

    setState(() {
      _isRunning = true;
      _summary = null;
    });

    MemosImportSummary? summary;
    try {
      summary = await _runner.run(
        serverUrl: server,
        accessToken: token,
        scope: _scope,
      );
    } on Object catch (e) {
      // 编排层已把已知失败转成结局，走到这里是意料之外的问题，同样只提示不炸。
      if (!mounted) {
        return;
      }
      setState(() => _isRunning = false);
      SnackBarUtils.showError(context, '$e', maxLines: 3);
      return;
    }

    if (!mounted) {
      return;
    }
    setState(() {
      _isRunning = false;
      _summary = summary;
    });

    final result = summary;
    if (result.isSuccess && result.stats.hasChanges) {
      // 刷新首页，否则新笔记要等下次启动才出现。
      // 只重读已浏览的窗口：整库回填会把分页状态归零，之后滑到底
      // 又会按第 1 页把已经加载过的笔记再追加一遍。
      final appProvider = Provider.of<AppProvider>(context, listen: false);
      await appProvider.refreshLoadedNotesWindow();
    }

    if (!mounted) {
      return;
    }
    if (result.isSuccess) {
      SnackBarUtils.showSuccess(
        context,
        result.isNoop
            ? (l10n?.memosImportNoop ?? '没有需要导入的新笔记')
            : (l10n?.memosImportFinished ?? '导入完成'),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizationsSimple.of(context);
    final colors = Theme.of(context).colorScheme;
    final accent = SettingsPalette.accent(context);
    const indent = SettingsMetrics.iconSize + SettingsMetrics.iconGap;

    return SettingsScaffold(
      title: l10n?.memosImport ?? '从 Memos 导入',
      bottomBar: SettingsPrimaryButton(
        label: _isRunning
            ? (l10n?.memosImportRunning ?? '正在导入…')
            : (l10n?.memosImportStart ?? '开始导入'),
        glyph: SettingsGlyph.download,
        busy: _isRunning,
        onPressed: _isRunning ? null : _runImport,
      ),
      children: [
        // 一句「这东西只读、凭据不留」的说明。放在最前面，省得用户去猜。
        SettingsInfo(
          l10n?.memosImportIntro ??
              '导入是只读的：只会读取笔记，不会修改服务器上的任何内容。'
                  '访问令牌只用于这一次导入，不会被保存。',
        ),
        const SizedBox(height: 22),
        SettingsField(
          label: l10n?.memosServerAddress ?? '服务器地址',
          controller: _serverController,
          hint: 'https://memos.example.com',
          keyboardType: TextInputType.url,
          prefixGlyph: SettingsGlyph.server,
          enabled: !_isRunning,
          onChanged: (_) => _clearFailedResult(),
        ),
        _buildTokenField(l10n),
        const SizedBox(height: 6),
        Padding(
          padding:
              const EdgeInsets.only(left: SettingsMetrics.rowHorizontalPadding),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  SettingsIcon(
                    SettingsGlyph.filter,
                    color: SettingsPalette.icon(context),
                  ),
                  const SizedBox(width: SettingsMetrics.iconGap),
                  Expanded(
                    child: Text(
                      l10n?.memosReadScope ?? '读取上限',
                      style: TextStyle(
                        fontSize: 15.5,
                        fontWeight: FontWeight.w500,
                        height: 1.3,
                        color: colors.onSurface,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Padding(
                padding: const EdgeInsets.only(left: indent),
                child: Text(
                  l10n?.memosReadScopeHint ??
                      '这是本次要读取的完整清单上限。清单没读全就整次不写库，可以调大上限后重试。',
                  style: TextStyle(
                    fontSize: 12.5,
                    height: 1.45,
                    color: SettingsPalette.subtitle(context),
                  ),
                ),
              ),
              const SizedBox(height: 12),
              Padding(
                padding: const EdgeInsets.only(left: indent),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: MemosImportScopePreset.values.map((preset) {
                    final selected = _scope == preset;
                    return ChoiceChip(
                      label: Text(_scopeLabel(l10n, preset)),
                      selected: selected,
                      onSelected: _isRunning
                          ? null
                          : (value) {
                              if (value) {
                                setState(() => _scope = preset);
                              }
                            },
                      showCheckmark: false,
                      backgroundColor: Colors.transparent,
                      selectedColor: accent.withValues(alpha: 0.14),
                      surfaceTintColor: Colors.transparent,
                      side: BorderSide(
                        color: selected
                            ? accent.withValues(alpha: 0.5)
                            : colors.onSurface.withValues(alpha: 0.14),
                      ),
                      labelStyle: TextStyle(
                        fontSize: 13.5,
                        color: selected
                            ? accent
                            : colors.onSurface.withValues(alpha: 0.72),
                        fontWeight:
                            selected ? FontWeight.w600 : FontWeight.w400,
                      ),
                    );
                  }).toList(),
                ),
              ),
            ],
          ),
        ),
        if (_summary != null) _buildResultSection(_summary!),
      ],
    );
  }

  /// 令牌输入框与 [SettingsField] 同一套纸面样式，但保留
  /// `autocorrect: false` / `enableSuggestions: false`（SettingsField 未暴露
  /// 这两个参数），避免输入法把令牌写进建议或自动纠正。
  Widget _buildTokenField(AppLocalizationsSimple? l10n) {
    final colors = Theme.of(context).colorScheme;
    final borderColor = colors.onSurface.withValues(alpha: 0.12);
    OutlineInputBorder border(Color color, [double width = 1]) =>
        OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: BorderSide(color: color, width: width),
        );
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.only(left: 2, bottom: 7),
            child: Text(
              l10n?.memosAccessToken ?? '访问令牌',
              style: TextStyle(
                fontSize: 12,
                letterSpacing: 0.2,
                color: SettingsPalette.subtitle(context),
              ),
            ),
          ),
          TextField(
            controller: _tokenController,
            enabled: !_isRunning,
            onChanged: (_) => _clearFailedResult(),
            obscureText: true,
            autocorrect: false,
            enableSuggestions: false,
            style: TextStyle(fontSize: 14.5, color: colors.onSurface),
            decoration: InputDecoration(
              isDense: true,
              hintText: l10n?.memosAccessTokenHint ?? '在 Memos 的「设置 → 访问令牌」里生成',
              hintStyle: TextStyle(
                fontSize: 14,
                color: colors.onSurface.withValues(alpha: 0.35),
              ),
              prefixIcon: Padding(
                padding: const EdgeInsets.only(left: 12, right: 10),
                child: SettingsIcon(
                  SettingsGlyph.key,
                  size: 18,
                  color: SettingsPalette.icon(context),
                ),
              ),
              prefixIconConstraints: const BoxConstraints(
                minWidth: 40,
                minHeight: 20,
              ),
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 14,
                vertical: 13,
              ),
              filled: true,
              fillColor: colors.onSurface.withValues(alpha: 0.022),
              border: border(borderColor),
              enabledBorder: border(borderColor),
              disabledBorder: border(borderColor),
              focusedBorder: border(SettingsPalette.accent(context), 1.2),
            ),
          ),
        ],
      ),
    );
  }

  String _scopeLabel(
    AppLocalizationsSimple? l10n,
    MemosImportScopePreset preset,
  ) {
    switch (preset) {
      case MemosImportScopePreset.recent:
        return l10n?.memosScopeRecent ?? '最多 100 条';
      case MemosImportScopePreset.extended:
        return l10n?.memosScopeExtended ?? '最多 500 条';
      case MemosImportScopePreset.everything:
        return l10n?.memosScopeEverything ?? '最多 2 万条';
    }
  }

  Widget _buildResultSection(MemosImportSummary summary) {
    final l10n = AppLocalizationsSimple.of(context);
    final stats = summary.stats;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 26),
        SettingsSection(
          title: summary.isSuccess
              ? (l10n?.memosImportResultTitle ?? '导入结果')
              : (l10n?.memosImportFailedTitle ?? '导入未完成'),
          children: [
            SettingsRow(
              glyph: summary.isSuccess
                  ? SettingsGlyph.checkCircle
                  : SettingsGlyph.warning,
              title: _headline(l10n, summary),
              showChevron: false,
              trailing: summary.isSuccess
                  ? null
                  : IconButton(
                      tooltip:
                          MaterialLocalizations.of(context).closeButtonTooltip,
                      onPressed: _clearFailedResult,
                      icon: Icon(
                        Icons.close_rounded,
                        size: 20,
                        color: SettingsPalette.icon(context),
                      ),
                    ),
            ),
            if (summary.isSuccess) ...[
              SettingsRow(
                title: l10n?.memosStatInserted ?? '新增',
                value: '${stats.inserted}',
              ),
              if (stats.repairedAttachmentNotes > 0)
                SettingsRow(
                  title: l10n?.memosStatRepairedAttachments ?? '已补回附件的笔记',
                  value: '${stats.repairedAttachmentNotes}',
                ),
              if (summary.skippedTotal > 0)
                SettingsRow(
                  title: l10n?.memosStatSkipped ?? '跳过（已导入或已在回收站）',
                  value: '${summary.skippedTotal}',
                ),
              if (stats.savedAttachments > 0)
                SettingsRow(
                  title: l10n?.memosStatAttachments ?? '已保存附件',
                  value: '${stats.savedAttachments}',
                ),
              if (stats.rewrittenReferences > 0)
                SettingsRow(
                  title: l10n?.memosStatReferences ?? '已改写引用',
                  value: '${stats.rewrittenReferences}',
                ),
              if (stats.unresolvedReferences > 0)
                SettingsRow(
                  title: l10n?.memosStatUnresolvedRefs ?? '未找到目标的引用',
                  value: '${stats.unresolvedReferences}',
                ),
              if (summary.failedAttachmentNotes > 0)
                SettingsRow(
                  title: l10n?.memosStatFailedAttachments ?? '附件不齐而整条跳过',
                  value: '${summary.failedAttachmentNotes}',
                ),
            ],
          ],
        ),
        if (summary.errorDetail != null) ...[
          const SizedBox(height: 6),
          SettingsInfo(summary.errorDetail!, danger: !summary.isSuccess),
        ],
        if (stats.attachmentFailures.isNotEmpty) ...[
          const SizedBox(height: 6),
          SettingsInfo(
            stats.attachmentFailures
                .take(5)
                .map((failure) => '· $failure')
                .join('\n'),
            danger: true,
          ),
        ],
        if (summary.needsRetry) ...[
          const SizedBox(height: 14),
          Align(
            alignment: Alignment.centerRight,
            child: SettingsSecondaryButton(
              key: const ValueKey<String>('memosImportRetryButton'),
              label: l10n?.retry ?? '重试',
              glyph: SettingsGlyph.refresh,
              onPressed: _isRunning ? null : _runImport,
            ),
          ),
        ],
      ],
    );
  }

  String _headline(AppLocalizationsSimple? l10n, MemosImportSummary summary) {
    final scope = _scopeLabel(l10n, summary.scope);
    switch (summary.outcome) {
      case MemosImportOutcome.completed:
        if (summary.isNoop) {
          return l10n?.memosHeadlineNoop ?? '服务器上没有需要导入的新笔记。';
        }
        return (l10n?.memosHeadlineCompleted ?? '已从 {server} 读取并导入。')
            .replaceAll('{server}', summary.serverLabel);
      case MemosImportOutcome.incompleteList:
        return (l10n?.memosHeadlineIncomplete ??
                '笔记清单没有读完（{scope}），为避免导入残缺数据，这次一条都没有写入。')
            .replaceAll('{scope}', scope);
      case MemosImportOutcome.failedList:
        return l10n?.memosHeadlineFailedList ?? '读取笔记清单失败，这次一条都没有写入。';
      case MemosImportOutcome.writeFailed:
        return l10n?.memosHeadlineWriteFailed ?? '写入本地数据库失败，改动已回滚，可以直接重试。';
      case MemosImportOutcome.connectionFailed:
        return l10n?.memosHeadlineConnectFailed ?? '无法连接到服务器，请检查地址与访问令牌。';
    }
  }
}
