import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:inkpaper/l10n/app_localizations_simple.dart';
import 'package:inkpaper/models/mcp_config.dart';
import 'package:inkpaper/services/mcp/mcp_audit_log.dart';
import 'package:inkpaper/services/mcp/mcp_client_config_writer.dart';
import 'package:inkpaper/services/mcp/mcp_controller.dart';
import 'package:inkpaper/widgets/settings_icons.dart';
import 'package:inkpaper/widgets/settings_kit.dart';

/// 本地 MCP 服务设置页。
class McpSettingsScreen extends StatefulWidget {
  const McpSettingsScreen({super.key, this.controller});

  /// 可选注入控制器，默认使用全局 [McpController.instance]。
  final McpController? controller;

  @override
  State<McpSettingsScreen> createState() => _McpSettingsScreenState();
}

class _McpSettingsScreenState extends State<McpSettingsScreen> {
  static const int _maxVisibleAuditEntries = 20;

  McpController get _controller => widget.controller ?? McpController.instance;

  @override
  Widget build(BuildContext context) {
    final controller = _controller;
    final l10n = AppLocalizationsSimple.of(context);

    return ListenableBuilder(
      listenable: Listenable.merge(<Listenable>[
        controller,
        controller.auditLog,
      ]),
      builder: (context, _) {
        final config = controller.config;
        final isSupported = controller.isSupportedPlatform;
        final isRunning = controller.isRunning;
        final activePort = controller.boundPort ?? config.port;
        final endpointUrl = 'http://127.0.0.1:$activePort/mcp';
        final lastError = controller.lastError?.trim();
        final auditEntries =
            controller.auditLog.entries.take(_maxVisibleAuditEntries).toList();

        return SettingsScaffold(
          title: l10n?.mcpService ?? 'MCP 服务',
          children: [
            SettingsInfo(
              isSupported
                  ? (l10n?.mcpDesktopIntro ??
                      '在本机 127.0.0.1 启动 MCP 服务，供 Cursor、Claude Desktop、Antigravity 等外部 AI 客户端安全访问你的笔记与认知地图。')
                  : (l10n?.mcpDesktopOnlyNotice ??
                      'MCP 本地服务仅支持 Windows 桌面端；手机端通过 WebDAV 同步与桌面端共享笔记'),
              danger: !isSupported,
            ),
            SettingsSection(
              title: l10n?.mcpSectionService ?? '服务',
              children: [
                SettingsSwitchRow(
                  key: const ValueKey('mcp_enabled_switch'),
                  glyph: SettingsGlyph.bolt,
                  title: l10n?.mcpEnableService ?? '启用 MCP 服务',
                  subtitle: isSupported
                      ? (l10n?.mcpEnableServiceSubtitle ??
                          '仅监听本机回环地址，不会向局域网或公网开放')
                      : (l10n?.mcpUnsupportedPlatform ?? '当前平台不支持启动本地 MCP 服务'),
                  value: config.enabled,
                  onChanged: isSupported
                      ? (enabled) => unawaited(
                            _applyConfig(config.copyWith(enabled: enabled)),
                          )
                      : null,
                ),
                SettingsRow(
                  glyph: isRunning
                      ? SettingsGlyph.checkCircle
                      : (lastError != null && lastError.isNotEmpty
                          ? SettingsGlyph.error
                          : SettingsGlyph.activity),
                  title: l10n?.mcpCurrentStatus ?? '当前状态',
                  subtitle: _statusSubtitle(
                    l10n: l10n,
                    isRunning: isRunning,
                    endpointUrl: endpointUrl,
                    lastError: lastError,
                  ),
                  value: isRunning
                      ? (l10n?.mcpStatusRunning ?? '运行中')
                      : (l10n?.mcpStatusStopped ?? '已停止'),
                  showChevron: false,
                  trailing: isRunning
                      ? Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              l10n?.mcpStatusRunning ?? '运行中',
                              style: TextStyle(
                                fontSize: 13.5,
                                fontWeight: FontWeight.w500,
                                color: SettingsPalette.accent(context),
                              ),
                            ),
                            const SizedBox(width: 8),
                            SettingsIcon(
                              SettingsGlyph.copy,
                              size: 16,
                              color: SettingsPalette.icon(context),
                            ),
                          ],
                        )
                      : null,
                  onTap: isRunning
                      ? () => unawaited(
                            _copyText(
                              endpointUrl,
                              l10n?.mcpCopiedEndpoint ?? '已复制服务地址',
                            ),
                          )
                      : null,
                ),
                SettingsSwitchRow(
                  glyph: SettingsGlyph.clock,
                  title: l10n?.mcpAutoStart ?? '随桌面端自动启动',
                  subtitle: l10n?.mcpAutoStartSubtitle ??
                      '启动 Windows 桌面端时自动拉起已启用的 MCP 服务',
                  value: config.autoStart,
                  onChanged: isSupported
                      ? (autoStart) => unawaited(
                            _applyConfig(config.copyWith(autoStart: autoStart)),
                          )
                      : null,
                ),
                SettingsRow(
                  glyph: SettingsGlyph.server,
                  title: l10n?.mcpListenPort ?? '本地监听端口',
                  subtitle: isRunning
                      ? (l10n?.mcpListenPortRunningSubtitle ?? '修改端口后将自动重启服务')
                      : (l10n?.mcpListenPortStoppedSubtitle(
                            McpConfig.defaultPort,
                            McpConfig.minPort,
                            McpConfig.maxPort,
                          ) ??
                          '默认 ${McpConfig.defaultPort}，范围 ${McpConfig.minPort}–${McpConfig.maxPort}'),
                  value: config.port.toString(),
                  onTap: () => unawaited(_editPort(config)),
                ),
                SettingsRow(
                  glyph: SettingsGlyph.refresh,
                  title: '重启服务',
                  subtitle: '重新绑定本地端口并加载最新运行状态',
                  showChevron: false,
                  onTap: isSupported && config.enabled
                      ? () => unawaited(_restartService())
                      : null,
                ),
                SettingsRow(
                  glyph: SettingsGlyph.bolt,
                  title: l10n?.mcpTestConnection ?? '测试连接',
                  subtitle: l10n?.mcpTestConnectionSubtitle ??
                      '检查本地 /health 与 tools/list 接口连通性',
                  showChevron: false,
                  onTap: isSupported && config.enabled
                      ? () => unawaited(_testConnection())
                      : null,
                ),
              ],
            ),
            SettingsSection(
              title: l10n?.mcpSectionSecurity ?? '安全与隐私',
              children: [
                SettingsSwitchRow(
                  glyph: SettingsGlyph.editNote,
                  title: l10n?.mcpAllowWrite ?? '允许 AI 写入',
                  subtitle: l10n?.mcpAllowWriteSubtitle ??
                      '默认只读；开启后支持新建/追加/局部替换/待办勾选与保存洞察报告，修改前自动保存编辑历史快照，不开放删除',
                  value: config.allowWrite,
                  onChanged: (allowWrite) => unawaited(
                    _applyConfig(config.copyWith(allowWrite: allowWrite)),
                  ),
                ),
                SettingsSwitchRow(
                  key: const ValueKey('mcp_notify_on_write_switch'),
                  glyph: SettingsGlyph.bell,
                  title: l10n?.mcpNotifyOnWrite ?? 'AI 写入时发送桌面通知',
                  subtitle: l10n?.mcpNotifyOnWriteSubtitle ??
                      '外部 AI 新建、修改笔记或保存洞察报告时弹出桌面通知',
                  value: config.notifyOnWrite,
                  onChanged: (notifyOnWrite) => unawaited(
                    _applyConfig(
                      config.copyWith(notifyOnWrite: notifyOnWrite),
                    ),
                  ),
                ),
                SettingsSwitchRow(
                  glyph: SettingsGlyph.lock,
                  title: l10n?.mcpRequireUnlocked ?? '启动锁锁定时拒绝访问',
                  subtitle: l10n?.mcpRequireUnlockedSubtitle ??
                      '当应用处于锁定状态时，拒绝所有 MCP 请求',
                  value: config.requireUnlocked,
                  onChanged: (requireUnlocked) => unawaited(
                    _applyConfig(
                      config.copyWith(requireUnlocked: requireUnlocked),
                    ),
                  ),
                ),
                SettingsSwitchRow(
                  glyph: SettingsGlyph.shield,
                  title: l10n?.mcpMaskSensitiveData ?? '敏感凭据自动脱敏',
                  subtitle: l10n?.mcpMaskSensitiveDataSubtitle ??
                      '返回内容前自动隐藏疑似 API Key、密码与令牌',
                  value: config.maskSensitiveData,
                  onChanged: (maskSensitiveData) => unawaited(
                    _applyConfig(
                      config.copyWith(maskSensitiveData: maskSensitiveData),
                    ),
                  ),
                ),
                SettingsRow(
                  glyph: SettingsGlyph.tag,
                  title: l10n?.mcpExcludedTags ?? '排除隐私标签',
                  subtitle: l10n?.mcpExcludedTagsSubtitle ??
                      '带有这些标签的笔记不会暴露给外部 AI 客户端',
                  value: _formatExcludedTagsValue(l10n, config.excludedTags),
                  onTap: () => unawaited(_editExcludedTags(config)),
                ),
                SettingsRow(
                  glyph: SettingsGlyph.filter,
                  title: l10n?.mcpIncludedTags ?? '仅允许指定标签（白名单）',
                  subtitle: config.includedTags.isEmpty
                      ? (l10n?.mcpIncludedTagsEmpty ?? '未启用（允许全部非排除标签）')
                      : (l10n?.mcpIncludedTagsHint ??
                          '使用逗号或换行分隔标签名，留空表示不启用白名单'),
                  value: _formatExcludedTagsValue(l10n, config.includedTags),
                  onTap: () => unawaited(_editIncludedTags(config)),
                ),
                SettingsRow(
                  glyph: SettingsGlyph.key,
                  title: l10n?.mcpBearerToken ?? '访问令牌（Bearer Token）',
                  subtitle: l10n?.mcpBearerTokenSubtitle ?? '点击可复制或重新生成令牌',
                  value: _maskToken(l10n, controller.token),
                  onTap: () => unawaited(_showTokenDialog()),
                ),
              ],
            ),
            SettingsSection(
              title: l10n?.mcpSectionClients ?? '接入外部 AI 客户端',
              children: [
                SettingsRow(
                  glyph: SettingsGlyph.link,
                  title:
                      l10n?.mcpCopyHttpConfig ?? '复制 Streamable HTTP 配置 JSON',
                  subtitle: l10n?.mcpCopyHttpConfigSubtitle ??
                      '适用于 Cursor、Antigravity 等原生支持 HTTP MCP 的客户端',
                  onTap: () => unawaited(
                    _copyText(
                      controller.buildHttpClientSnippet(),
                      l10n?.mcpCopiedHttpConfig ??
                          '已复制 Streamable HTTP 配置 JSON',
                    ),
                  ),
                ),
                SettingsRow(
                  glyph: SettingsGlyph.code,
                  title: l10n?.mcpCopyStdioConfig ?? '复制 stdio 桥接配置 JSON',
                  subtitle: l10n?.mcpCopyStdioConfigSubtitle ??
                      '适用于 Claude Desktop 等仅支持 stdio 的客户端',
                  onTap: () => unawaited(
                    _copyText(
                      controller.buildStdioBridgeSnippet(),
                      l10n?.mcpCopiedStdioConfig ?? '已复制 stdio 桥接配置 JSON',
                    ),
                  ),
                ),
                SettingsRow(
                  glyph: SettingsGlyph.book,
                  title: l10n?.mcpCopySkill ?? '一键复制配套 SKILL.md',
                  subtitle: l10n?.mcpCopySkillSubtitle ??
                      '复制配套技能说明，方便导入 Claude Code / Cursor / Antigravity',
                  onTap: () => unawaited(_copySkillMarkdown()),
                ),
                SettingsRow(
                  glyph: SettingsGlyph.download,
                  title: l10n?.mcpAutoWriteClaude ?? '一键写入 Claude Desktop 配置',
                  subtitle: _clientConfigSubtitle(
                    l10n: l10n,
                    isSupported: isSupported,
                    target: McpClientTarget.claudeDesktop,
                  ),
                  onTap: isSupported
                      ? () => unawaited(
                            _previewAndApplyClientConfig(
                              McpClientTarget.claudeDesktop,
                            ),
                          )
                      : null,
                ),
                SettingsRow(
                  glyph: SettingsGlyph.download,
                  title: l10n?.mcpAutoWriteCursor ?? '一键写入 Cursor 配置',
                  subtitle: _clientConfigSubtitle(
                    l10n: l10n,
                    isSupported: isSupported,
                    target: McpClientTarget.cursor,
                  ),
                  onTap: isSupported
                      ? () => unawaited(
                            _previewAndApplyClientConfig(
                              McpClientTarget.cursor,
                            ),
                          )
                      : null,
                ),
              ],
            ),
            SettingsSection(
              title: l10n?.mcpSectionAuditLog ?? '最近调用记录',
              trailing: auditEntries.isEmpty
                  ? null
                  : Text(
                      l10n?.mcpAuditLogCount(auditEntries.length) ??
                          '最近 ${auditEntries.length} 条',
                    ),
              children: auditEntries.isEmpty
                  ? [
                      SettingsRow(
                        glyph: SettingsGlyph.history,
                        title: l10n?.mcpAuditLogEmpty ?? '暂无调用记录',
                        subtitle: l10n?.mcpAuditLogEmptySubtitle ??
                            '外部客户端访问 MCP 工具后，最近的调用日志会显示在这里',
                      ),
                    ]
                  : [
                      for (final entry in auditEntries)
                        _AuditLogRow(entry: entry),
                      SettingsRow(
                        glyph: SettingsGlyph.trash,
                        title: l10n?.mcpClearAuditLog ?? '清空日志',
                        destructive: true,
                        showChevron: false,
                        onTap: () {
                          controller.auditLog.clear();
                          _showMessage(
                            l10n?.mcpAuditLogCleared ?? '已清空 MCP 调用日志',
                          );
                        },
                      ),
                    ],
            ),
          ],
        );
      },
    );
  }

  String _statusSubtitle({
    required AppLocalizationsSimple? l10n,
    required bool isRunning,
    required String endpointUrl,
    required String? lastError,
  }) {
    if (isRunning) {
      return l10n?.mcpStatusEndpointTapToCopy(endpointUrl) ??
          '$endpointUrl（点击复制）';
    }
    if (lastError != null && lastError.isNotEmpty) {
      return lastError;
    }
    return l10n?.mcpStatusNotStarted ?? '未启动';
  }

  String _formatExcludedTagsValue(
    AppLocalizationsSimple? l10n,
    List<String> tags,
  ) {
    if (tags.isEmpty) {
      return l10n?.mcpExcludedTagsNone ?? '无';
    }
    final joined = tags.join('、');
    if (joined.length <= 16) {
      return joined;
    }
    final preview = tags.take(2).join('、');
    return l10n?.mcpExcludedTagsMore(preview, tags.length) ??
        '$preview 等 ${tags.length} 个';
  }

  String _maskToken(AppLocalizationsSimple? l10n, String token) {
    final trimmed = token.trim();
    if (trimmed.isEmpty) {
      return l10n?.mcpTokenNotGenerated ?? '未生成';
    }
    if (trimmed.length <= 6) {
      return '$trimmed••••••';
    }
    return '${trimmed.substring(0, 6)}••••••';
  }

  Future<bool> _applyConfig(McpConfig nextConfig) async {
    final l10n = AppLocalizationsSimple.of(context);
    try {
      await _controller.updateConfig(nextConfig);
      return true;
    } on Object catch (error) {
      final detail = _controller.lastError?.trim();
      final message =
          (detail != null && detail.isNotEmpty) ? detail : error.toString();
      _showMessage(l10n?.mcpOperationFailed(message) ?? '操作失败：$message');
      return false;
    }
  }

  Future<void> _restartService() async {
    final l10n = AppLocalizationsSimple.of(context);
    try {
      await _controller.restart();
      _showMessage('MCP 服务已重启');
    } on Object catch (error) {
      final detail = _controller.lastError?.trim();
      final message =
          (detail != null && detail.isNotEmpty) ? detail : error.toString();
      _showMessage(l10n?.mcpOperationFailed(message) ?? '操作失败：$message');
    }
  }

  Future<void> _testConnection() async {
    final l10n = AppLocalizationsSimple.of(context);
    try {
      final result = await _controller.testConnection();
      if (result.ok) {
        final statusLabel = result.locked ? '连接正常（已锁定）' : '连接正常';
        final modeLabel = result.allowWrite ? '读写' : '只读';
        final portLabel = result.port != null ? ':${result.port}' : '';
        final parts = <String>[
          statusLabel,
          if (portLabel.isNotEmpty) portLabel,
          modeLabel,
          '${result.toolCount} 个工具',
          '${result.latencyMs}ms',
        ];
        _showMessage(parts.join(' · '));
      } else {
        _showMessage(result.message);
      }
    } on Object catch (error) {
      _showMessage(l10n?.mcpOperationFailed('$error') ?? '操作失败：$error');
    }
  }

  String _clientConfigSubtitle({
    required AppLocalizationsSimple? l10n,
    required bool isSupported,
    required McpClientTarget target,
  }) {
    if (!isSupported) {
      return l10n?.mcpUnsupportedPlatform ?? '当前平台不支持启动本地 MCP 服务';
    }
    try {
      final status = _controller.inspectClientConfig(target);
      return status.alreadyConfigured
          ? (l10n?.mcpClientConfigured(status.configPath) ??
              '已配置 · ${status.configPath}')
          : (l10n?.mcpClientNotConfigured(status.configPath) ??
              '未配置 · ${status.configPath}');
    } on Object catch (error) {
      return '$error';
    }
  }

  Future<void> _previewAndApplyClientConfig(McpClientTarget target) async {
    final l10n = AppLocalizationsSimple.of(context);
    final String previewJson;
    final McpClientConfigStatus status;
    try {
      status = _controller.inspectClientConfig(target);
      previewJson = _controller.previewClientConfig(target);
    } on Object catch (error) {
      _showMessage(l10n?.mcpOperationFailed('$error') ?? '操作失败：$error');
      return;
    }

    if (!mounted) {
      return;
    }

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) {
        final colors = Theme.of(dialogContext).colorScheme;
        return SettingsDialog(
          title: l10n?.mcpClientPreviewTitle(target.displayName) ??
              '预览 ${target.displayName} 配置',
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                status.fileExists
                    ? '目标文件：${status.configPath}\n原文件存在，写入前将自动备份为 .bak'
                    : '目标文件：${status.configPath}\n将创建新配置文件',
                style: TextStyle(
                  fontSize: 12,
                  height: 1.4,
                  color: SettingsPalette.subtitle(dialogContext),
                ),
              ),
              const SizedBox(height: 12),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 280),
                child: Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: colors.onSurface.withValues(alpha: 0.04),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: colors.onSurface.withValues(alpha: 0.08),
                    ),
                  ),
                  child: SingleChildScrollView(
                    child: SelectableText(
                      previewJson,
                      style: TextStyle(
                        fontSize: 12,
                        height: 1.45,
                        fontFamily: 'monospace',
                        color: colors.onSurface,
                      ),
                    ),
                  ),
                ),
              ),
              SettingsDialogActions(
                cancelLabel: l10n?.cancel ?? '取消',
                confirmLabel: l10n?.mcpClientConfirmWrite ?? '写入配置',
                onCancel: () => Navigator.of(dialogContext).pop(false),
                onConfirm: () => Navigator.of(dialogContext).pop(true),
              ),
            ],
          ),
        );
      },
    );

    if (confirmed != true) {
      return;
    }

    try {
      final result = await _controller.applyClientConfig(target);
      if (mounted) {
        setState(() {});
      }
      final backupNote =
          result.backupPath != null ? '（原文件已备份至 ${result.backupPath}）' : '';
      _showMessage(
        '已写入 ${target.displayName} 配置：${result.configPath}$backupNote',
      );
    } on Object catch (error) {
      _showMessage(l10n?.mcpOperationFailed('$error') ?? '操作失败：$error');
    }
  }

  Future<void> _copyText(String text, String successMessage) async {
    await Clipboard.setData(ClipboardData(text: text));
    _showMessage(successMessage);
  }

  Future<void> _copySkillMarkdown() async {
    final l10n = AppLocalizationsSimple.of(context);
    try {
      final markdown = await _controller.loadSkillMarkdown();
      final skillPath = _controller.resolveSkillFilePath();
      final message = (skillPath != null && skillPath.isNotEmpty)
          ? (l10n?.mcpCopiedSkillWithPath(skillPath) ??
              '已复制 SKILL.md（文件位置：$skillPath）')
          : (l10n?.mcpCopiedSkill ?? '已复制 SKILL.md');
      await _copyText(markdown, message);
    } on Object catch (error) {
      _showMessage(l10n?.mcpOperationFailed('$error') ?? '操作失败：$error');
    }
  }

  void _showMessage(String message) {
    if (!mounted) {
      return;
    }
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger == null) {
      return;
    }
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(message),
          behavior: SnackBarBehavior.floating,
        ),
      );
  }

  Future<void> _editPort(McpConfig config) async {
    final l10n = AppLocalizationsSimple.of(context);
    final textController = TextEditingController(text: config.port.toString());
    final formKey = GlobalKey<FormState>();

    final nextPort = await showDialog<int>(
      context: context,
      builder: (dialogContext) => SettingsDialog(
        title: l10n?.mcpListenPort ?? '本地监听端口',
        content: Form(
          key: formKey,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SettingsField(
                label: l10n?.mcpPortFieldLabel(
                      McpConfig.minPort,
                      McpConfig.maxPort,
                    ) ??
                    '端口号（${McpConfig.minPort}–${McpConfig.maxPort}）',
                controller: textController,
                autofocus: true,
                keyboardType: TextInputType.number,
                hint: McpConfig.defaultPort.toString(),
                validator: (raw) {
                  final parsed = int.tryParse((raw ?? '').trim());
                  if (parsed == null || !McpConfig.isValidPort(parsed)) {
                    return l10n?.mcpPortInvalid(
                          McpConfig.minPort,
                          McpConfig.maxPort,
                        ) ??
                        '请输入 ${McpConfig.minPort} 到 ${McpConfig.maxPort} 之间的整数';
                  }
                  return null;
                },
                onFieldSubmitted: (_) {
                  if (formKey.currentState?.validate() ?? false) {
                    Navigator.of(dialogContext)
                        .pop(int.parse(textController.text.trim()));
                  }
                },
              ),
              SettingsDialogActions(
                cancelLabel: l10n?.cancel ?? '取消',
                confirmLabel: l10n?.save ?? '保存',
                onCancel: () => Navigator.of(dialogContext).pop(),
                onConfirm: () {
                  if (formKey.currentState?.validate() ?? false) {
                    Navigator.of(dialogContext)
                        .pop(int.parse(textController.text.trim()));
                  }
                },
              ),
            ],
          ),
        ),
      ),
    );

    textController.dispose();
    if (nextPort == null || nextPort == config.port) {
      return;
    }
    final applied = await _applyConfig(config.copyWith(port: nextPort));
    if (applied) {
      _showMessage(l10n?.mcpPortUpdated(nextPort) ?? '监听端口已更新为 $nextPort');
    }
  }

  Future<void> _editExcludedTags(McpConfig config) async {
    final l10n = AppLocalizationsSimple.of(context);
    final nextTags = await _showTagsEditorDialog(
      title: l10n?.mcpExcludedTags ?? '排除隐私标签',
      hint: l10n?.mcpExcludedTagsHint ?? '使用逗号或换行分隔标签名，可不带 # 号',
      placeholder: l10n?.mcpExcludedTagsPlaceholder ?? '例如：私密, 密码, 账单',
      initialTags: config.excludedTags,
    );
    if (nextTags == null) {
      return;
    }
    final applied = await _applyConfig(config.copyWith(excludedTags: nextTags));
    if (applied) {
      _showMessage(
        nextTags.isEmpty
            ? (l10n?.mcpExcludedTagsCleared ?? '已清空排除标签')
            : (l10n?.mcpExcludedTagsUpdated(nextTags.length) ??
                '已更新排除标签（${nextTags.length} 个）'),
      );
    }
  }

  Future<void> _editIncludedTags(McpConfig config) async {
    final l10n = AppLocalizationsSimple.of(context);
    final nextTags = await _showTagsEditorDialog(
      title: l10n?.mcpIncludedTags ?? '仅允许指定标签（白名单）',
      hint: l10n?.mcpIncludedTagsHint ?? '使用逗号或换行分隔标签名，留空表示不启用白名单',
      placeholder: '例如：工作, 读书, 公开',
      initialTags: config.includedTags,
    );
    if (nextTags == null) {
      return;
    }
    final applied = await _applyConfig(config.copyWith(includedTags: nextTags));
    if (applied) {
      _showMessage(
        nextTags.isEmpty
            ? (l10n?.mcpIncludedTagsEmpty ?? '未启用（允许全部非排除标签）')
            : '已更新白名单标签（${nextTags.length} 个）',
      );
    }
  }

  Future<List<String>?> _showTagsEditorDialog({
    required String title,
    required String hint,
    required String placeholder,
    required List<String> initialTags,
  }) async {
    final l10n = AppLocalizationsSimple.of(context);
    final textController = TextEditingController(
      text: initialTags.join(', '),
    );

    final nextTags = await showDialog<List<String>>(
      context: context,
      builder: (dialogContext) {
        final theme = Theme.of(dialogContext);
        final colors = theme.colorScheme;
        final accent = SettingsPalette.accent(dialogContext);

        OutlineInputBorder border(Color color, [double width = 1]) =>
            OutlineInputBorder(
              borderRadius: BorderRadius.circular(10),
              borderSide: BorderSide(color: color, width: width),
            );

        return SettingsDialog(
          title: title,
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.only(left: 2, bottom: 7),
                child: Text(
                  hint,
                  style: TextStyle(
                    fontSize: 12,
                    letterSpacing: 0.2,
                    color: SettingsPalette.subtitle(dialogContext),
                  ),
                ),
              ),
              TextField(
                controller: textController,
                autofocus: true,
                minLines: 2,
                maxLines: 5,
                style: TextStyle(fontSize: 14.5, color: colors.onSurface),
                decoration: InputDecoration(
                  isDense: true,
                  hintText: placeholder,
                  hintStyle: TextStyle(
                    fontSize: 14,
                    color: colors.onSurface.withValues(alpha: 0.35),
                  ),
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 13,
                  ),
                  filled: true,
                  fillColor: colors.onSurface.withValues(alpha: 0.022),
                  border: border(colors.onSurface.withValues(alpha: 0.12)),
                  enabledBorder:
                      border(colors.onSurface.withValues(alpha: 0.12)),
                  focusedBorder: border(accent, 1.2),
                ),
              ),
              SettingsDialogActions(
                cancelLabel: l10n?.cancel ?? '取消',
                confirmLabel: l10n?.save ?? '保存',
                onCancel: () => Navigator.of(dialogContext).pop(),
                onConfirm: () {
                  final parsed = _parseTags(textController.text);
                  Navigator.of(dialogContext).pop(parsed);
                },
              ),
            ],
          ),
        );
      },
    );

    textController.dispose();
    return nextTags;
  }

  List<String> _parseTags(String raw) {
    final seen = <String>{};
    final result = <String>[];
    for (final segment in raw.split(RegExp(r'[,，\r\n]+'))) {
      var normalized = segment.trim();
      while (normalized.startsWith('#')) {
        normalized = normalized.substring(1).trim();
      }
      if (normalized.isEmpty || !seen.add(normalized)) {
        continue;
      }
      result.add(normalized);
    }
    return result;
  }

  Future<void> _showTokenDialog() async {
    final l10n = AppLocalizationsSimple.of(context);
    var revealed = false;

    await showDialog<void>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) {
          final token = _controller.token;
          final displayToken = revealed ? token : _maskToken(l10n, token);
          final colors = Theme.of(context).colorScheme;

          return SettingsDialog(
            title: l10n?.mcpBearerToken ?? '访问令牌（Bearer Token）',
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  decoration: BoxDecoration(
                    color: colors.onSurface.withValues(alpha: 0.04),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: colors.onSurface.withValues(alpha: 0.08),
                    ),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        child: SelectableText(
                          displayToken,
                          style: TextStyle(
                            fontSize: 13.5,
                            fontFamily: 'monospace',
                            color: colors.onSurface,
                          ),
                        ),
                      ),
                      if (token.isNotEmpty)
                        IconButton(
                          tooltip: revealed
                              ? (l10n?.mcpTokenHide ?? '隐藏令牌')
                              : (l10n?.mcpTokenShow ?? '显示令牌'),
                          onPressed: () {
                            setDialogState(() {
                              revealed = !revealed;
                            });
                          },
                          icon: SettingsIcon(
                            revealed ? SettingsGlyph.eyeOff : SettingsGlyph.eye,
                            size: 18,
                            color: SettingsPalette.icon(context),
                          ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: 16),
                SettingsPrimaryButton(
                  label: l10n?.mcpTokenCopy ?? '复制 Token',
                  glyph: SettingsGlyph.copy,
                  onPressed: token.isEmpty
                      ? null
                      : () {
                          unawaited(
                            _copyText(
                              token,
                              l10n?.mcpTokenCopied ?? '已复制 Bearer Token',
                            ),
                          );
                        },
                ),
                const SizedBox(height: 10),
                SettingsSecondaryButton(
                  label: l10n?.mcpTokenRegenerate ?? '重新生成 Token',
                  glyph: SettingsGlyph.refresh,
                  danger: true,
                  onPressed: () async {
                    final confirmed = await showSettingsConfirmDialog(
                      context,
                      title: l10n?.mcpTokenRegenerateTitle ?? '重新生成访问令牌',
                      message: l10n?.mcpTokenRegenerateMessage ??
                          '重新生成后，旧令牌将立即失效，已连接的外部 AI 客户端需要更新配置才能继续访问。确定继续吗？',
                      confirmLabel: l10n?.mcpTokenRegenerate ?? '重新生成 Token',
                      destructive: true,
                    );
                    if (confirmed != true) {
                      return;
                    }
                    try {
                      await _controller.regenerateToken();
                      if (context.mounted) {
                        setDialogState(() {});
                      }
                      _showMessage(
                        l10n?.mcpTokenRegenerated ?? '已重新生成 Bearer Token',
                      );
                    } on Object catch (error) {
                      _showMessage(
                        l10n?.mcpTokenRegenerateFailed('$error') ??
                            '重新生成失败：$error',
                      );
                    }
                  },
                ),
                const SizedBox(height: 10),
                SettingsSecondaryButton(
                  label: l10n?.close ?? '关闭',
                  onPressed: () => Navigator.of(dialogContext).pop(),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

class _AuditLogRow extends StatelessWidget {
  const _AuditLogRow({required this.entry});

  final McpAuditEntry entry;

  @override
  Widget build(BuildContext context) {
    final title = (entry.toolName != null && entry.toolName!.trim().isNotEmpty)
        ? entry.toolName!
        : entry.method;
    final detail = entry.summary.trim().isNotEmpty
        ? entry.summary.trim()
        : (entry.errorMessage?.trim() ?? '');
    final timeLabel = _formatTime(entry.timestamp);
    final metaLabel = '$timeLabel · ${entry.durationMs} ms';
    final statusColor = entry.success
        ? SettingsPalette.accent(context)
        : SettingsPalette.danger(context);

    return ConstrainedBox(
      constraints: const BoxConstraints(
        minHeight: SettingsMetrics.doubleRowHeight,
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: SettingsMetrics.rowHorizontalPadding,
          vertical: 11,
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: SettingsIcon(
                entry.success ? SettingsGlyph.checkCircle : SettingsGlyph.error,
                color: statusColor,
              ),
            ),
            const SizedBox(width: SettingsMetrics.iconGap),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w500,
                            height: 1.3,
                            color: Theme.of(context).colorScheme.onSurface,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        metaLabel,
                        style: TextStyle(
                          fontSize: 12,
                          color: SettingsPalette.value(context),
                        ),
                      ),
                    ],
                  ),
                  if (detail.isNotEmpty) ...[
                    const SizedBox(height: 3),
                    Text(
                      detail,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12.5,
                        height: 1.35,
                        color: entry.success
                            ? SettingsPalette.subtitle(context)
                            : statusColor,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  static String _formatTime(DateTime timestamp) {
    final hh = timestamp.hour.toString().padLeft(2, '0');
    final mm = timestamp.minute.toString().padLeft(2, '0');
    final ss = timestamp.second.toString().padLeft(2, '0');
    return '$hh:$mm:$ss';
  }
}
