import 'dart:async';

import 'package:flutter/material.dart';
import 'package:inkpaper/config/app_config.dart';
import 'package:inkpaper/l10n/app_localizations_simple.dart';
import 'package:inkpaper/models/webdav_config.dart';
import 'package:inkpaper/models/webdav_transfer_result.dart';
import 'package:inkpaper/providers/app_provider.dart';
import 'package:inkpaper/screens/desktop/desktop_liquid_glass.dart';
import 'package:inkpaper/screens/desktop/shell/desktop_remote_trash_section.dart';
import 'package:inkpaper/services/webdav_folder_sync.dart';
import 'package:inkpaper/themes/app_theme.dart';
import 'package:inkpaper/utils/snackbar_utils.dart';
import 'package:inkpaper/widgets/settings_icons.dart';
import 'package:inkpaper/widgets/settings_kit.dart';
import 'package:provider/provider.dart';

class WebDavSettingsScreen extends StatefulWidget {
  const WebDavSettingsScreen({super.key});

  @override
  State<WebDavSettingsScreen> createState() => _WebDavSettingsScreenState();
}

class _WebDavSettingsScreenState extends State<WebDavSettingsScreen> {
  final _formKey = GlobalKey<FormState>();
  final _serverUrlController = TextEditingController();
  final _usernameController = TextEditingController();
  final _passwordController = TextEditingController();
  final _syncPathController = TextEditingController();
  late final AppProvider _appProvider;
  Timer? _autoSaveTimer;

  bool _obscurePassword = true;
  bool _enabled = false;
  bool _syncV2Enabled = false;
  bool _autoBackup = false; // 改为自动备份
  bool _backupImages = true;
  bool _backupRecordings = false;
  String _autoBackupTiming = '每次启动'; // 备份时机
  String _selectedPreset = '自定义';
  bool _isTesting = false;
  bool _isBackingUp = false;
  bool _isRestoring = false;
  bool _isSyncing = false;
  WebDavSyncProgress? _syncProgress;
  List<String> _lastSyncErrors = const <String>[];

  @override
  void initState() {
    super.initState();
    _appProvider = Provider.of<AppProvider>(context, listen: false);
    _loadConfig();
    _serverUrlController.addListener(_scheduleAutoSave);
    _usernameController.addListener(_scheduleAutoSave);
    _passwordController.addListener(_scheduleAutoSave);
    _syncPathController.addListener(_scheduleAutoSave);
  }

  @override
  void dispose() {
    if (_autoSaveTimer?.isActive ?? false) {
      _autoSaveTimer?.cancel();
      unawaited(_persistCurrentConfig());
    } else {
      _autoSaveTimer?.cancel();
    }
    _serverUrlController.dispose();
    _usernameController.dispose();
    _passwordController.dispose();
    _syncPathController.dispose();
    super.dispose();
  }

  void _loadConfig() {
    final appProvider = Provider.of<AppProvider>(context, listen: false);
    final config = appProvider.webDavConfig;

    _serverUrlController.text = config.serverUrl;
    _usernameController.text = config.username;
    _passwordController.text = config.password;
    _syncPathController.text = config.syncPath;
    _enabled = config.enabled;
    _syncV2Enabled = config.syncV2Enabled;
    _autoBackup = config.autoSync; // 兼容旧配置
    _backupImages = config.backupImages;
    _backupRecordings = config.backupRecordings;
    // 根据旧的 interval 映射到新的 timing
    _autoBackupTiming = _getTimingFromInterval(config.autoSyncInterval);

    // 检测预设
    _detectPreset(config.serverUrl);

    // 上次备份/恢复结果（持久化在 SharedPreferences，常驻展示）
    unawaited(appProvider.loadLastWebDavResult());
  }

  String _getTimingFromInterval(int interval) {
    if (interval <= 0) {
      return '每次启动';
    }
    if (interval <= 15) {
      return '15分钟';
    }
    if (interval <= 30) {
      return '30分钟';
    }
    return '1小时';
  }

  int _getIntervalFromTiming(String timing) {
    switch (timing) {
      case '每次启动':
        return 0;
      case '15分钟':
        return 15;
      case '30分钟':
        return 30;
      case '1小时':
        return 60;
      default:
        return 0;
    }
  }

  String _getLocalizedTiming(String timing, AppLocalizationsSimple? l10n) {
    switch (timing) {
      case '每次启动':
        return l10n?.everyStartup ?? 'Every Startup';
      case '15分钟':
        return l10n?.every15Minutes ?? '15 Minutes';
      case '30分钟':
        return l10n?.every30Minutes ?? '30 Minutes';
      case '1小时':
        return l10n?.every1Hour ?? '1 Hour';
      default:
        return timing;
    }
  }

  void _detectPreset(String url) {
    for (final entry in WebDavPresets.presets.entries) {
      if (entry.value == url) {
        setState(() => _selectedPreset = entry.key);
        return;
      }
    }
    setState(() => _selectedPreset = '自定义');
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizationsSimple.of(context);
    final provider = Provider.of<AppProvider>(context);

    return Form(
      key: _formKey,
      child: SettingsScaffold(
        title: l10n?.webdavSync ?? 'WebDAV Sync',
        actions: [
          IconButton(
            onPressed: _showFAQDialog,
            tooltip: l10n?.help ?? '使用说明',
            icon: SettingsIcon(
              SettingsGlyph.help,
              size: 21,
              color: SettingsPalette.accent(context),
            ),
          ),
        ],
        children: [
          SettingsSection(
            children: [
              ValueListenableBuilder<TextEditingValue>(
                valueListenable: _serverUrlController,
                builder: (context, address, _) {
                  final uri = Uri.tryParse(address.text.trim());
                  return SettingsSwitchRow(
                    glyph: SettingsGlyph.cloud,
                    title: l10n?.enableWebdavSync ?? '启用 WebDAV 同步',
                    subtitle: uri?.scheme == 'http'
                        ? 'HTTP 不加密，账号和备份内容可能被读取。建议使用 HTTPS。'
                        : '使用 HTTPS 可加密传输账号和备份内容',
                    value: _enabled,
                    onChanged: (value) {
                      setState(() => _enabled = value);
                      unawaited(_persistBackupPolicy());
                    },
                  );
                },
              ),
            ],
          ),
          if (_enabled) ...[
            SettingsSection(
              title: '连接',
              divided: false,
              children: [
                SettingsRow(
                  glyph: SettingsGlyph.server,
                  title: '服务商',
                  subtitle: WebDavPresets.presets[_selectedPreset] ?? '',
                  trailing: DropdownButtonHideUnderline(
                    child: DropdownButton<String>(
                      value: _selectedPreset,
                      isDense: true,
                      borderRadius: BorderRadius.circular(10),
                      icon: SettingsIcon(
                        SettingsGlyph.arrowDown,
                        size: 15,
                        color: SettingsPalette.chevron(context),
                      ),
                      style: TextStyle(
                        fontSize: 13.5,
                        color: SettingsPalette.value(context),
                        fontFamily:
                            Theme.of(context).textTheme.bodyMedium?.fontFamily,
                      ),
                      items: WebDavPresets.presets.keys.map((preset) {
                        return DropdownMenuItem<String>(
                          value: preset,
                          child: Text(
                            preset == '自定义' ? (l10n?.custom ?? '自定义') : preset,
                            overflow: TextOverflow.ellipsis,
                          ),
                        );
                      }).toList(),
                      onChanged: (value) {
                        if (value == null) {
                          return;
                        }
                        setState(() {
                          _selectedPreset = value;
                          final url = WebDavPresets.presets[value] ?? '';
                          if (url.isNotEmpty) {
                            _serverUrlController.text = url;
                          }
                        });
                        unawaited(_persistCurrentConfig());
                      },
                    ),
                  ),
                ),
                if (_selectedPreset == '自定义')
                  SettingsField(
                    label: l10n?.serverAddress ?? '服务器地址',
                    controller: _serverUrlController,
                    hint: 'https://dav.jianguoyun.com/dav/',
                    prefixGlyph: SettingsGlyph.link,
                    keyboardType: TextInputType.url,
                    validator: (value) {
                      if (value == null || value.isEmpty) {
                        return l10n?.pleaseEnterServerAddress ?? '请填写服务器地址';
                      }
                      return _validateServerUrl(value);
                    },
                  )
                else
                  const SizedBox.shrink(),
                SettingsField(
                  label: l10n?.username ?? '用户名',
                  controller: _usernameController,
                  hint: 'your@email.com',
                  prefixGlyph: SettingsGlyph.user,
                  validator: (value) {
                    if (value == null || value.isEmpty) {
                      return l10n?.pleaseEnterUsername ?? '请填写用户名';
                    }
                    return null;
                  },
                ),
                SettingsField(
                  label: l10n?.passwordAppSpecific ?? '密码（应用专用密码）',
                  controller: _passwordController,
                  obscure: _obscurePassword,
                  prefixGlyph: SettingsGlyph.lock,
                  helper: l10n?.clickHelpIcon ?? '不是登录密码，需在服务商处生成；点击右上角 ? 查看步骤',
                  suffix: IconButton(
                    onPressed: () => setState(
                      () => _obscurePassword = !_obscurePassword,
                    ),
                    icon: SettingsIcon(
                      _obscurePassword
                          ? SettingsGlyph.eye
                          : SettingsGlyph.eyeOff,
                      size: 18,
                      color: SettingsPalette.icon(context),
                    ),
                  ),
                  validator: (value) {
                    if (value == null || value.isEmpty) {
                      return l10n?.pleaseEnterPassword ?? '请填写应用专用密码';
                    }
                    return null;
                  },
                ),
                SettingsField(
                  label: l10n?.syncFolder ?? '远程路径',
                  controller: _syncPathController,
                  hint: AppConfig.defaultWebDavPath,
                  prefixGlyph: SettingsGlyph.folder,
                  validator: (value) {
                    if (value == null || value.isEmpty) {
                      return l10n?.pleaseEnterSyncFolderPath ?? '请填写远程路径';
                    }
                    return null;
                  },
                ),
              ],
            ),
            SettingsSection(
              title: '操作',
              children: [
                SettingsRow(
                  glyph: SettingsGlyph.refresh,
                  title: '双向同步',
                  subtitle: (_isSyncing && _syncProgress != null)
                      ? (_syncProgress!.total > 0
                          ? '${_syncProgress!.stage} ${_syncProgress!.processed} / ${_syncProgress!.total}（已上传 ${_syncProgress!.uploaded}，已下载 ${_syncProgress!.downloaded}）'
                          : _syncProgress!.stage)
                      : '与其它设备（Android / Windows）交换新增、修改与删除；两边同时修改会保留两个版本',
                  onTap:
                      (_isSyncing || _isBackingUp || _isRestoring || !_enabled)
                          ? null
                          : _syncNow,
                  enabled: _enabled,
                  trailing: _isSyncing
                      ? const SettingsRowSpinner()
                      : SettingsIcon(
                          SettingsGlyph.chevronRight,
                          size: 16,
                          color: SettingsPalette.chevron(context),
                        ),
                ),
                if (_isSyncing) _buildSyncProgressPanel(),
                if (_lastSyncErrors.isNotEmpty) _buildSyncErrorsPanel(),
                SettingsRow(
                  glyph: SettingsGlyph.trash,
                  title: '远端归档回收站',
                  subtitle: _syncV2Enabled
                      ? '仅适用于 V1 文件级同步；V2 模式下请在「最近删除」中管理'
                      : '查看删除传播到远端时归档的笔记，并恢复到本机',
                  onTap: _enabled
                      ? (_syncV2Enabled
                          ? () => SnackBarUtils.showInfo(
                                context,
                                '远端归档回收站仅适用于 V1 文件级同步，V2 模式下请在「最近删除」中管理。',
                              )
                          : _openRemoteTrash)
                      : null,
                  enabled: _enabled,
                  trailing: SettingsIcon(
                    SettingsGlyph.chevronRight,
                    size: 16,
                    color: SettingsPalette.chevron(context),
                  ),
                ),
                SettingsRow(
                  glyph: SettingsGlyph.link,
                  title: l10n?.testNow ?? '测试连接',
                  subtitle: '验证地址、账号与路径是否可用',
                  onTap: _isTesting ? null : _testConnection,
                  trailing: _isTesting
                      ? const SettingsRowSpinner()
                      : SettingsIcon(
                          SettingsGlyph.chevronRight,
                          size: 16,
                          color: SettingsPalette.chevron(context),
                        ),
                ),
                SettingsRow(
                  glyph: SettingsGlyph.arrowUp,
                  title: l10n?.backupNow ?? '立即备份',
                  subtitle: '单向上传，不删除云端已有文件',
                  onTap:
                      (_isSyncing || _isBackingUp || _isRestoring || !_enabled)
                          ? null
                          : _backupNow,
                  enabled: _enabled,
                  trailing: _isBackingUp
                      ? const SettingsRowSpinner()
                      : SettingsIcon(
                          SettingsGlyph.chevronRight,
                          size: 16,
                          color: SettingsPalette.chevron(context),
                        ),
                ),
                SettingsRow(
                  glyph: SettingsGlyph.arrowDown,
                  title: l10n?.restoreFromWebdav ?? '从 WebDAV 恢复',
                  subtitle: '下载云端备份并与本地合并，本地独有的笔记保留',
                  onTap:
                      (_isSyncing || _isBackingUp || _isRestoring || !_enabled)
                          ? null
                          : _restoreNow,
                  enabled: _enabled,
                  trailing: _isRestoring
                      ? const SettingsRowSpinner()
                      : SettingsIcon(
                          SettingsGlyph.chevronRight,
                          size: 16,
                          color: SettingsPalette.chevron(context),
                        ),
                ),
              ],
            ),
            if (provider.lastWebDavResult != null)
              _buildLastResultCard(
                provider.lastWebDavResult!,
                rateLimitResumeAt: provider.webDavRateLimitResumeAt,
              ),
            SettingsSection(
              title: l10n?.timedBackupSettings ?? '定时同步',
              children: [
                ValueListenableBuilder<TextEditingValue>(
                  valueListenable: _serverUrlController,
                  builder: (context, address, _) {
                    final isJianguoyun =
                        address.text.toLowerCase().contains('jianguoyun.com');
                    return SettingsSwitchRow(
                      glyph: SettingsGlyph.draft,
                      title: '双向同步 V2（实验性）',
                      subtitle: isJianguoyun
                          ? '坚果云建议使用默认 V1 文件级同步；Nextcloud 等支持强 ETag 的服务可启用 V2'
                          : '默认关闭。需服务端支持 ETag，坚果云请保持关闭；开启后使用条件请求进行多端双向同步，切完立即生效。',
                      value: _syncV2Enabled,
                      onChanged: (value) {
                        setState(() => _syncV2Enabled = value);
                        unawaited(_persistBackupPolicy());
                      },
                    );
                  },
                ),
                SettingsSwitchRow(
                  glyph: SettingsGlyph.draft,
                  title: l10n?.backupImageAttachments ?? '备份图片附件',
                  subtitle: l10n?.backupImageAttachmentsDesc ??
                      '开启后会把笔记里的本地图片和视频一起备份到 WebDAV',
                  value: _backupImages,
                  onChanged: (value) {
                    setState(() => _backupImages = value);
                    unawaited(_persistBackupPolicy());
                  },
                ),
                SettingsSwitchRow(
                  glyph: SettingsGlyph.draft,
                  title: l10n?.backupRecordings ?? '包含录音',
                  subtitle: l10n?.backupRecordingsDesc ??
                      '把笔记里的录音一起备份到 WebDAV（默认关）；开启后会上传录音文件到云端的 recordings 目录',
                  value: _backupRecordings,
                  onChanged: (value) {
                    setState(() => _backupRecordings = value);
                    unawaited(_persistBackupPolicy());
                  },
                ),
                SettingsSwitchRow(
                  glyph: SettingsGlyph.clock,
                  title: l10n?.enableTimedBackup ?? '启用自动同步',
                  subtitle: l10n?.autoBackupToWebdav ?? '按所选时机自动执行双向同步',
                  value: _autoBackup,
                  onChanged: (value) {
                    setState(() => _autoBackup = value);
                    unawaited(_persistBackupPolicy());
                  },
                ),
                if (_autoBackup)
                  SettingsRow(
                    glyph: SettingsGlyph.history,
                    title: l10n?.backupTiming ?? '备份时机',
                    subtitle: _getLocalizedTiming(_autoBackupTiming, l10n),
                    trailing: DropdownButtonHideUnderline(
                      child: DropdownButton<String>(
                        value: _autoBackupTiming,
                        isDense: true,
                        borderRadius: BorderRadius.circular(10),
                        icon: SettingsIcon(
                          SettingsGlyph.arrowDown,
                          size: 15,
                          color: SettingsPalette.chevron(context),
                        ),
                        style: TextStyle(
                          fontSize: 13.5,
                          fontFamily: Theme.of(context)
                              .textTheme
                              .bodyMedium
                              ?.fontFamily,
                          color: SettingsPalette.value(context),
                        ),
                        items: [
                          DropdownMenuItem(
                            value: '每次启动',
                            child: Text(l10n?.everyStartup ?? '每次启动'),
                          ),
                          DropdownMenuItem(
                            value: '15分钟',
                            child: Text(l10n?.every15Minutes ?? '15 分钟'),
                          ),
                          DropdownMenuItem(
                            value: '30分钟',
                            child: Text(l10n?.every30Minutes ?? '30 分钟'),
                          ),
                          DropdownMenuItem(
                            value: '1小时',
                            child: Text(l10n?.every1Hour ?? '1 小时'),
                          ),
                        ],
                        onChanged: (value) {
                          if (value == null) {
                            return;
                          }
                          setState(() => _autoBackupTiming = value);
                          unawaited(_persistBackupPolicy());
                        },
                      ),
                    ),
                  ),
              ],
            ),
            SettingsInfo(
              l10n?.webdavHelpText ??
                  '推荐使用坚果云等专业 WebDAV 服务\n'
                      '密码栏必须填「应用专用密码」，不是登录密码\n'
                      '点击右上角 ? 查看各服务商的配置步骤\n'
                      '恢复采用合并策略：只补云端有、本地没有的笔记',
            ),
          ],
        ],
      ),
    );
  }

  void _openRemoteTrash() {
    showDialog<void>(
      context: context,
      builder: (dialogContext) {
        final theme = Theme.of(dialogContext);
        return Dialog(
          backgroundColor: theme.colorScheme.surface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
            side: BorderSide(
              color: theme.colorScheme.onSurface.withValues(alpha: 0.14),
            ),
          ),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 820, maxHeight: 580),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Align(
                  alignment: Alignment.centerRight,
                  child: IconButton(
                    tooltip: '关闭',
                    onPressed: () => Navigator.of(dialogContext).pop(),
                    icon: SettingsIcon(
                      SettingsGlyph.close,
                      size: 18,
                      color: SettingsPalette.icon(dialogContext),
                    ),
                  ),
                ),
                Expanded(
                  child: DesktopRemoteTrashSection(
                    onChanged: () {
                      unawaited(_appProvider.loadNotesFromLocal(reset: true));
                    },
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildSyncProgressPanel() {
    final theme = Theme.of(context);
    final progress = _syncProgress;
    final hasDeterminate = progress != null && progress.total > 0;
    final stageText = progress == null
        ? '正在连接 WebDAV...'
        : (hasDeterminate
            ? '${progress.stage} ${progress.processed} / ${progress.total}'
            : progress.stage);
    final ratio = hasDeterminate
        ? (progress.processed / progress.total).clamp(0.0, 1.0)
        : null;
    final showCounts =
        progress != null && (progress.uploaded > 0 || progress.downloaded > 0);

    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 0, 14, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  stageText,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    color: SettingsPalette.subtitle(context),
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ),
              if (showCounts) ...[
                const SizedBox(width: 8),
                Text(
                  '已上传 ${progress.uploaded} · 已下载 ${progress.downloaded}',
                  style: TextStyle(
                    fontSize: 11.5,
                    color: SettingsPalette.value(context),
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: 6),
          ClipRRect(
            borderRadius: BorderRadius.circular(3),
            child: LinearProgressIndicator(
              value: ratio,
              minHeight: 4,
              backgroundColor:
                  theme.colorScheme.onSurface.withValues(alpha: 0.08),
              valueColor: AlwaysStoppedAnimation<Color>(
                theme.colorScheme.primary,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSyncErrorsPanel() {
    final theme = Theme.of(context);
    final dangerColor = SettingsPalette.danger(context);
    final isBusy = _isSyncing || _isBackingUp || _isRestoring || !_enabled;

    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
      child: Container(
        padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
        decoration: BoxDecoration(
          color: dangerColor.withValues(alpha: 0.05),
          borderRadius: BorderRadius.circular(4),
          border: Border.all(
            color: dangerColor.withValues(alpha: 0.25),
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                SettingsIcon(
                  SettingsGlyph.warning,
                  size: 14,
                  color: dangerColor,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    '最近同步异常（${_lastSyncErrors.length} 条）',
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: theme.colorScheme.onSurface,
                    ),
                  ),
                ),
                TextButton.icon(
                  onPressed: isBusy ? null : _syncNow,
                  style: TextButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 4,
                    ),
                    minimumSize: Size.zero,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  icon: SettingsIcon(
                    SettingsGlyph.refresh,
                    size: 13,
                    color: isBusy
                        ? SettingsPalette.subtitle(context)
                        : SettingsPalette.accent(context),
                  ),
                  label: Text(
                    '重试同步',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w500,
                      color: isBusy
                          ? SettingsPalette.subtitle(context)
                          : SettingsPalette.accent(context),
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            ..._lastSyncErrors.map(
              (err) => Padding(
                padding: const EdgeInsets.only(bottom: 3),
                child: SelectableText(
                  '· $err',
                  style: TextStyle(
                    fontSize: 11.5,
                    height: 1.45,
                    color: SettingsPalette.value(context),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildLastResultCard(
    WebDavTransferResult result, {
    DateTime? rateLimitResumeAt,
  }) {
    final failed = !result.success;
    final theme = Theme.of(context);
    final statusColor = failed
        ? SettingsPalette.danger(context)
        : ((result.rateLimited || result.errors > 0)
            ? const Color(0xFFB07A2A)
            : SettingsPalette.accent(context));
    final statusText = failed
        ? '失败'
        : (result.rateLimited ? '限流暂停' : (result.errors > 0 ? '部分完成' : '成功'));
    final title =
        result.isSync ? '上次双向同步' : (result.isBackup ? '上次备份' : '上次恢复');

    final detail = StringBuffer();
    if (result.isSync) {
      detail.write('上传 ${result.notes} · 下载 ${result.downloaded}');
      if (result.deleted > 0) {
        detail.write(' · 删除 ${result.deleted}');
      }
      if (result.conflicts > 0) {
        detail.write(' · 冲突 ${result.conflicts}');
      }
      if (result.resources > 0) {
        detail.write(' · 附件 ${result.resources}');
      }
    } else {
      final imagePart = result.isBackup
          ? (result.resources > result.videos
              ? result.resources - result.videos
              : 0)
          : result.resources;
      detail
        ..write('${result.isBackup ? '笔记' : '恢复'} ${result.notes}')
        ..write(' · ${result.isBackup ? '图片新增' : '附件'} $imagePart');
      if (result.videos > 0) {
        detail.write(' · 视频${result.isBackup ? '新增' : ''} ${result.videos}');
      }
      if (result.videosDeferred > 0) {
        detail.write(' · 视频未恢复 ${result.videosDeferred}');
      }
      if (result.resourcesSkipped > 0) {
        detail.write(' · 已存在 ${result.resourcesSkipped}');
      }
      if (result.resourcesUnavailable > 0) {
        detail.write(' · 未缓存 ${result.resourcesUnavailable}');
      }
    }
    if (result.errors > 0) {
      detail.write(' · 错误 ${result.errors}');
    }

    final isGlass = DesktopPaperSkinScope.isLiquidGlass(context);
    return Padding(
      padding: const EdgeInsets.only(top: SettingsMetrics.sectionGap),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4),
        child: Container(
          padding: const EdgeInsets.fromLTRB(13, 11, 12, 12),
          decoration: BoxDecoration(
            color: statusColor.withValues(alpha: isGlass ? 0.08 : 0.05),
            borderRadius: BorderRadius.circular(isGlass ? 12 : 2),
            border: isGlass
                ? Border.all(color: statusColor.withValues(alpha: 0.18))
                : null,
          ),
          child: IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Container(
                  width: 2,
                  color: statusColor.withValues(alpha: 0.5),
                ),
                const SizedBox(width: 11),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          SettingsIcon(
                            failed
                                ? SettingsGlyph.warning
                                : SettingsGlyph.check,
                            size: 15,
                            color: statusColor,
                          ),
                          const SizedBox(width: 6),
                          Expanded(
                            child: Text(
                              '$title · ${_formatResultTime(result.finishedAt)}',
                              style: TextStyle(
                                fontSize: 13,
                                fontWeight: FontWeight.w600,
                                color: theme.colorScheme.onSurface,
                              ),
                            ),
                          ),
                          Text(
                            statusText,
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                              color: statusColor,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 5),
                      Text(
                        detail.toString(),
                        style: TextStyle(
                          fontSize: 12.5,
                          height: 1.5,
                          color: SettingsPalette.subtitle(context),
                        ),
                      ),
                      if (!result.success && result.message.isNotEmpty) ...[
                        const SizedBox(height: 5),
                        SelectableText(
                          result.message,
                          maxLines: 4,
                          style: TextStyle(
                            fontSize: 11.5,
                            height: 1.5,
                            color: statusColor,
                          ),
                        ),
                      ],
                      if (result.rateLimited &&
                          rateLimitResumeAt != null &&
                          rateLimitResumeAt.isAfter(DateTime.now())) ...[
                        const SizedBox(height: 5),
                        Text(
                          '预计 ${rateLimitResumeAt.hour.toString().padLeft(2, '0')}:${rateLimitResumeAt.minute.toString().padLeft(2, '0')} 自动静默续传（也可稍后手动点击重试）',
                          style: TextStyle(
                            fontSize: 11.5,
                            height: 1.5,
                            color: SettingsPalette.value(context),
                          ),
                        ),
                      ],
                      if (result.resourcesUnavailable > 0) ...[
                        const SizedBox(height: 5),
                        Text(
                          '这 ${result.resourcesUnavailable} 张附件本机从来没有缓存过，'
                          '也没有可取回的来源，本次只备份了笔记正文里的引用。'
                          '需要这些文件时，请从原来的服务器另行导出。',
                          style: TextStyle(
                            fontSize: 11.5,
                            height: 1.5,
                            color: SettingsPalette.value(context),
                          ),
                        ),
                      ],
                      if (result.errorSamples.isNotEmpty) ...[
                        const SizedBox(height: 5),
                        ...result.errorSamples.take(3).map(
                              (sample) => Padding(
                                padding: const EdgeInsets.only(bottom: 2),
                                child: SelectableText(
                                  '· $sample',
                                  maxLines: 2,
                                  style: TextStyle(
                                    fontSize: 11.5,
                                    height: 1.5,
                                    color: SettingsPalette.value(context),
                                  ),
                                ),
                              ),
                            ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  String _formatResultTime(DateTime time) {
    String two(int value) => value.toString().padLeft(2, '0');
    return '${two(time.month)}-${two(time.day)} '
        '${two(time.hour)}:${two(time.minute)}';
  }

  String? _validateServerUrl(String value) {
    final trimmed = value.trim();
    final uri = Uri.tryParse(trimmed);
    if (uri == null || uri.host.isEmpty) {
      return AppLocalizationsSimple.of(context)?.invalidServerAddress ??
          'Invalid server address';
    }
    final config = WebDavConfig(serverUrl: trimmed);
    if (!config.usesSecureTransport) {
      return AppLocalizationsSimple.of(context)?.webdavHttpsRequired ??
          'Use https://. http:// is allowed only for localhost and private LAN addresses';
    }
    return null;
  }

  bool _validateCurrentConfig() {
    if (!_formKey.currentState!.validate()) {
      return false;
    }
    final error = _validateServerUrl(_serverUrlController.text);
    if (error != null) {
      SnackBarUtils.showError(context, error);
      return false;
    }
    if (!_syncPathController.text.trim().startsWith('/')) {
      SnackBarUtils.showError(
        context,
        AppLocalizationsSimple.of(context)?.syncPathMustStartWithSlash ??
            'Sync path must start with /',
      );
      return false;
    }
    return true;
  }

  Future<void> _testConnection() async {
    if (!_validateCurrentConfig()) {
      return;
    }

    setState(() => _isTesting = true);

    try {
      final appProvider = Provider.of<AppProvider>(context, listen: false);
      final config = WebDavConfig(
        serverUrl: _serverUrlController.text.trim(),
        username: _usernameController.text.trim(),
        password: _passwordController.text,
        syncPath: _syncPathController.text.trim(),
        enabled: _enabled,
        syncV2Enabled: _syncV2Enabled,
        autoSync: _autoBackup,
        backupImages: _backupImages,
        backupRecordings: _backupRecordings,
        autoSyncInterval: _getIntervalFromTiming(_autoBackupTiming),
      );

      final success = await appProvider.testWebDavConnection(config);

      if (mounted) {
        if (success) {
          SnackBarUtils.showSuccess(
            context,
            AppLocalizationsSimple.of(context)?.connectionTestSuccess ??
                'Connection test succeeded',
          );
        } else {
          SnackBarUtils.showError(
            context,
            AppLocalizationsSimple.of(context)?.connectionTestFailed ??
                'Connection test failed. Check your settings.',
          );
        }
      }
    } on Object catch (e) {
      if (mounted) {
        SnackBarUtils.showError(
          context,
          '${AppLocalizationsSimple.of(context)?.testFailed ?? 'Test failed'}: $e',
        );
      }
    } finally {
      if (mounted) {
        setState(() => _isTesting = false);
      }
    }
  }

  /// WebDAV 各开关及备份时机变化后立即落盘。
  ///
  /// 开关不再依赖底部「保存」按钮，避免用户切完直接返回导致设置丢失。
  Future<void> _persistBackupPolicy() async {
    final appProvider = Provider.of<AppProvider>(context, listen: false);
    try {
      await appProvider.updateWebDavBackupPolicy(
        enabled: _enabled,
        syncV2Enabled: _syncV2Enabled,
        backupImages: _backupImages,
        backupRecordings: _backupRecordings,
        autoSync: _autoBackup,
        autoSyncInterval: _getIntervalFromTiming(_autoBackupTiming),
      );
    } on Object catch (e) {
      if (!mounted) {
        return;
      }
      SnackBarUtils.showError(
        context,
        '${AppLocalizationsSimple.of(context)?.saveFailed ?? 'Save failed'}: $e',
      );
    }
  }

  void _scheduleAutoSave() {
    _autoSaveTimer?.cancel();
    _autoSaveTimer = Timer(
      const Duration(milliseconds: 400),
      () => unawaited(_persistCurrentConfig()),
    );
  }

  /// 静默自动保存 WebDAV 表单与开关配置（无需「保存」按钮）
  Future<void> _persistCurrentConfig() async {
    final current = _appProvider.webDavConfig;
    final nextServerUrl = _serverUrlController.text.trim();
    final nextUsername = _usernameController.text.trim();
    final nextPassword = _passwordController.text;
    final nextSyncPath = _syncPathController.text.trim();
    final nextInterval = _getIntervalFromTiming(_autoBackupTiming);

    if (current.serverUrl == nextServerUrl &&
        current.username == nextUsername &&
        current.password == nextPassword &&
        current.syncPath == nextSyncPath &&
        current.enabled == _enabled &&
        current.syncV2Enabled == _syncV2Enabled &&
        current.autoSync == _autoBackup &&
        current.backupImages == _backupImages &&
        current.backupRecordings == _backupRecordings &&
        current.autoSyncInterval == nextInterval) {
      return;
    }

    final config = WebDavConfig(
      serverUrl: nextServerUrl,
      username: nextUsername,
      password: nextPassword,
      syncPath: nextSyncPath,
      enabled: _enabled,
      syncV2Enabled: _syncV2Enabled,
      autoSync: _autoBackup,
      backupImages: _backupImages,
      backupRecordings: _backupRecordings,
      autoSyncInterval: nextInterval,
      // 自动保存不应清掉上次备份时间，否则下次启动会立刻重复备份
      lastSyncTime: current.lastSyncTime,
    );

    await _appProvider.updateWebDavConfig(config, skipInitialize: true);
  }

  Future<void> _backupNow() async {
    final l10n = AppLocalizationsSimple.of(context);
    if (!_enabled) {
      SnackBarUtils.showWarning(
        context,
        l10n?.pleaseEnableWebdavFirst ?? '请先启用 WebDAV 同步',
      );
      return;
    }
    if (!_validateCurrentConfig()) {
      return;
    }

    setState(() => _isBackingUp = true);

    try {
      final appProvider = Provider.of<AppProvider>(context, listen: false);
      if (!mounted) {
        return;
      }

      // 确保配置已保存
      final config = WebDavConfig(
        serverUrl: _serverUrlController.text.trim(),
        username: _usernameController.text.trim(),
        password: _passwordController.text,
        syncPath: _syncPathController.text.trim(),
        enabled: _enabled,
        syncV2Enabled: _syncV2Enabled,
        autoSync: _autoBackup,
        backupImages: _backupImages,
        backupRecordings: _backupRecordings,
        autoSyncInterval: _getIntervalFromTiming(_autoBackupTiming),
      );

      // 保存配置（跳过初始化，备份操作会自动初始化）
      await appProvider.updateWebDavConfig(config, skipInitialize: true);

      // 🎯 大厂标准：显示真实进度对话框
      if (!mounted) {
        return;
      }
      final progressError = await showDialog<Object>(
        context: context,
        barrierDismissible: false,
        builder: (context) => _ProgressDialog(
          title: l10n?.backingUp ?? 'Backing up...',
          onProgress: (callback) async {
            // 执行备份，传入进度回调
            final stats = await appProvider.backupWithWebDav(
              onProgress: callback,
            );

            // 延迟一下让用户看到100%
            await Future.delayed(const Duration(milliseconds: 500));

            // 关闭对话框
            if (mounted && context.mounted) {
              Navigator.of(context).pop();
            }

            // 显示结果
            if (mounted && context.mounted) {
              if (stats != null) {
                final imageInfo = _backupImages
                    ? '\n${l10n?.webdavResourcesUploaded(stats.resourceUploaded) ?? 'Resources: ${stats.resourceUploaded}'}'
                    : '';
                final videoInfo = stats.videoUploaded > 0
                    ? '\n${l10n?.webdavVideosUploaded(stats.videoUploaded) ?? 'Videos: ${stats.videoUploaded}'}'
                    : '';
                final recordingInfo = stats.recordingUploaded > 0
                    ? '\n${l10n?.webdavRecordingsUploaded(stats.recordingUploaded) ?? 'Recordings: ${stats.recordingUploaded}'}'
                    : '';
                final errorInfo = stats.errors > 0
                    ? '\n${l10n?.errorsCount(stats.errors) ?? 'Errors: ${stats.errors}'}'
                    : '';
                final message =
                    '${l10n?.backupCompleted ?? 'Backup completed'}\n'
                    '${l10n?.webdavBackupNotesCount(stats.uploaded) ?? 'Notes: ${stats.uploaded}'}'
                    '$imageInfo$videoInfo$recordingInfo$errorInfo';
                // 结果已常驻显示在下方卡片里，成功时不再弹 SnackBar；
                // 有错误时仍然提醒一次，避免「部分图片没传上去」被忽略。
                if (stats.errors > 0) {
                  SnackBarUtils.showWarning(
                    context,
                    message,
                    duration: const Duration(seconds: 6),
                  );
                }
              } else {
                SnackBarUtils.showWarning(
                  context,
                  l10n?.backupServiceUnavailable ??
                      'Backup service is not ready',
                );
              }
            }
          },
        ),
      );
      if (progressError != null) {
        throw Exception(progressError);
      }
    } on Object catch (e) {
      if (mounted) {
        // 失败原因往往较长，1.5 秒根本看不清，放宽到 8 秒并允许多行。
        SnackBarUtils.showError(
          context,
          '${l10n?.backupFailed ?? 'Backup failed'}: $e',
          duration: const Duration(seconds: 8),
          maxLines: 8,
        );
      }
    } finally {
      if (mounted) {
        setState(() => _isBackingUp = false);
      }
    }
  }

  Future<bool> _confirmV2Setup() async {
    if (!mounted) {
      return false;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('初始化双向同步 V2'),
        content: const Text(
          '首次启用 V2 会在远端初始化/绑定独立同步命名空间，并在本机生成同步前备份。\n\n'
          '注意：V2 需要服务端完整支持强 ETag 与条件写入请求，坚果云请保持关闭（建议改用 V1 文件级同步）。\n\n'
          '确定继续启用并初始化 V2 同步吗？',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('确认并同步'),
          ),
        ],
      ),
    );
    return confirmed ?? false;
  }

  /// 文件级/V2 双向同步：复用当前表单里的配置。
  Future<void> _syncNow() async {
    if (!_enabled) {
      SnackBarUtils.showWarning(context, '请先启用 WebDAV 同步');
      return;
    }
    final appProvider = Provider.of<AppProvider>(context, listen: false);
    final config = appProvider.webDavConfig.copyWith(
      serverUrl: _serverUrlController.text.trim(),
      username: _usernameController.text.trim(),
      password: _passwordController.text,
      syncPath: _syncPathController.text.trim(),
      enabled: _enabled,
      syncV2Enabled: _syncV2Enabled,
      autoSync: _autoBackup,
      backupImages: _backupImages,
      backupRecordings: _backupRecordings,
      autoSyncInterval: _getIntervalFromTiming(_autoBackupTiming),
    );
    if (!config.isValid) {
      SnackBarUtils.showWarning(context, '请先填写完整的 WebDAV 地址、账号和密码');
      return;
    }

    WebDavFolderSyncEngine.clearMissingAssetCooldown();
    var v2SetupCancelled = false;
    setState(() {
      _isSyncing = true;
      _syncProgress = null;
    });
    try {
      final stats = await appProvider.syncWithWebDav(
        candidate: config,
        confirmV2Setup: () async {
          final ok = await _confirmV2Setup();
          if (!ok) {
            v2SetupCancelled = true;
          }
          return ok;
        },
        onProgress: (progress) {
          if (mounted) {
            setState(() => _syncProgress = progress);
          }
        },
      );
      if (!mounted) {
        return;
      }
      if (stats == null) {
        if (!v2SetupCancelled) {
          SnackBarUtils.showWarning(context, 'WebDAV 同步未启用或配置不完整');
        }
        return;
      }
      setState(() {
        _lastSyncErrors = stats.errors > 0
            ? List<String>.unmodifiable(stats.errorSamples)
            : const <String>[];
      });
      final detail = stats.errors > 0 && stats.errorSamples.isNotEmpty
          ? '\n详情：${stats.errorSamples.take(2).join('；')}'
          : '';
      final summary = '双向同步完成：上传 ${stats.uploaded}，下载 ${stats.downloaded}，'
          '删除 ${stats.deleted}，冲突 ${stats.conflicts}'
          '${stats.errors > 0 ? '，错误 ${stats.errors}' : ''}'
          '$detail';
      if (stats.rateLimited) {
        SnackBarUtils.showWarning(
          context,
          'WebDAV 已触发限流并安全暂停：已保存上传 ${stats.uploaded}，下载 ${stats.downloaded}，冷却后可继续续传',
          duration: const Duration(seconds: 8),
          maxLines: 5,
        );
      } else if (stats.errors > 0) {
        SnackBarUtils.showWarning(
          context,
          summary,
          duration: const Duration(seconds: 8),
          maxLines: 5,
        );
      } else {
        SnackBarUtils.showSuccess(
          context,
          summary,
          duration: const Duration(seconds: 5),
        );
      }
    } on Object catch (e) {
      if (mounted) {
        setState(() {
          _lastSyncErrors = <String>[e.toString()];
        });
        SnackBarUtils.showError(
          context,
          '同步失败: $e',
          duration: const Duration(seconds: 8),
          maxLines: 6,
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _isSyncing = false;
          _syncProgress = null;
        });
      }
    }
  }

  // 显示常见问题对话框
  void _showFAQDialog() {
    final isDarkMode = Theme.of(context).brightness == Brightness.dark;
    final backgroundColor = isDarkMode ? AppTheme.darkCardColor : Colors.white;
    final textColor =
        isDarkMode ? AppTheme.darkTextPrimaryColor : AppTheme.textPrimaryColor;
    final secondaryColor = isDarkMode
        ? AppTheme.darkTextSecondaryColor
        : AppTheme.textSecondaryColor;
    final primaryColor = SettingsPalette.accent(context);

    showDialog(
      context: context,
      builder: (context) => Dialog(
        backgroundColor: backgroundColor,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
        ),
        child: Container(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.of(context).size.height * 0.8,
            maxWidth: MediaQuery.of(context).size.width * 0.9,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              // 标题栏
              Container(
                padding: const EdgeInsets.all(20),
                decoration: BoxDecoration(
                  color: primaryColor.withValues(alpha: 0.1),
                  borderRadius:
                      const BorderRadius.vertical(top: Radius.circular(20)),
                ),
                child: Row(
                  children: [
                    Icon(Icons.help_outline, color: primaryColor, size: 28),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        'WebDAV 使用指南',
                        style: TextStyle(
                          fontSize: 20,
                          fontWeight: FontWeight.bold,
                          color: textColor,
                        ),
                      ),
                    ),
                    IconButton(
                      icon: Icon(Icons.close, color: secondaryColor),
                      onPressed: () => Navigator.pop(context),
                    ),
                  ],
                ),
              ),

              // 内容
              Flexible(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(20),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _buildFAQItem(
                        context,
                        question: '🤔 什么是 WebDAV？',
                        answer:
                            'WebDAV 是一种网络协议，可以让你将笔记备份到云端服务器。本应用支持使用 WebDAV 进行笔记备份和恢复。',
                      ),
                      _buildFAQItem(
                        context,
                        question: '🔑 推荐的 WebDAV 服务？',
                        answer: '• 坚果云（推荐）：国内访问速度快，每月免费1GB流量\n'
                            '• Nextcloud：开源自建方案\n'
                            '• Synology NAS：自建私有云',
                      ),
                      _buildFAQItem(
                        context,
                        question: '🔑 密码不是登录密码！如何获取？',
                        answer: '⚠️ 重要：这里需要填写的是"应用专用密码"，不是账号的登录密码！\n\n'
                            '为什么不能用登录密码？\n'
                            '• 出于安全考虑，WebDAV 服务需要单独的授权密码\n'
                            '• 应用专用密码可以随时删除，不影响账号安全\n'
                            '• 即使密码泄露，也只影响这个应用\n\n'
                            '如何生成应用专用密码（以坚果云为例）：\n'
                            '1. 登录坚果云网页版\n'
                            '2. 右上角头像 → "账户信息"\n'
                            '3. 找到"安全选项"部分\n'
                            '4. 点击"添加应用密码"\n'
                            '5. 应用名称填"IntRoot"或其他名称\n'
                            '6. 点击"生成密码"\n'
                            '7. ✅ 复制生成的密码，粘贴到这里的"密码"栏\n\n'
                            '💡 提示：生成后的密码只显示一次，请立即复制保存！',
                      ),
                      _buildFAQItem(
                        context,
                        question: '🌐 服务器地址和用户名怎么填？',
                        answer: '以坚果云为例：\n\n'
                            '📍 服务器地址（固定的）：\n'
                            'https://dav.jianguoyun.com/dav/\n'
                            '⚠️ 注意：必须以 / 结尾！\n\n'
                            '👤 用户名：\n'
                            '你的坚果云账号邮箱地址（完整邮箱）\n'
                            '例如：zhangsan@example.com\n\n'
                            '🔐 密码：\n'
                            '应用专用密码（参考上一条问题）\n\n'
                            '📁 同步文件夹：\n'
                            '${AppConfig.defaultWebDavPath}（推荐）\n'
                            '或自定义任意路径，如 /备份/笔记/\n'
                            '⚠️ 必须以 / 开头和结尾！',
                      ),
                      _buildFAQItem(
                        context,
                        question: '🌰 其他 WebDAV 服务如何配置？',
                        answer: '各服务商配置方法类似：\n\n'
                            '1️⃣ Nextcloud（自建）：\n'
                            '• 服务器：https://你的域名/remote.php/dav/files/用户名/\n'
                            '• 用户名：Nextcloud 用户名\n'
                            '• 密码：在 Nextcloud 设置中生成应用密码\n\n'
                            '2️⃣ Synology NAS：\n'
                            '• 服务器：https://你的NAS地址:5006/（推荐HTTPS）\n'
                            '• 用户名：NAS 账号\n'
                            '• 密码：建议在 DSM 中创建专用账号\n\n'
                            '💡 通用原则：大多数服务都需要"应用专用密码"而非登录密码！',
                      ),
                      _buildFAQItem(
                        context,
                        question: '📤 "立即备份"是什么意思？',
                        answer:
                            '立即备份会将所有本地笔记上传到 WebDAV 服务器。这是单向上传操作，不会下载或删除任何本地数据。开启“备份图片附件”后，会同时备份本机上的图片和视频；只剩服务器一份的旧附件已无法取回。',
                      ),
                      _buildFAQItem(
                        context,
                        question: '📥 "从 WebDAV 恢复"会怎样？',
                        answer: '从 WebDAV 恢复会下载云备份并与本地合并。\n\n合并规则：\n'
                            '• 本地独有的笔记会保留，不会被删除\n'
                            '• 两边都有的笔记取更新时间较新的版本\n'
                            '• 恢复前会先把本地数据应急备份到 WebDAV emergency 目录\n'
                            '• 适合找回数据或在新旧两台设备间合拢笔记',
                      ),
                      _buildFAQItem(
                        context,
                        question: '⏰ 定时同步如何工作？',
                        answer:
                            '启用自动同步后，应用会在 Android 和 Windows 上按所选时机自动执行双向同步：\n'
                            '• 每次启动：每次打开应用时自动执行双向同步\n'
                            '• 15/30/60分钟：后台定期自动执行双向同步\n\n'
                            '「立即备份 / 从 WebDAV 恢复」仍为手动单向全量备份通道，不会受定时同步设置影响。建议选择"每次启动"，既保证数据同步又节省流量。',
                      ),
                      _buildFAQItem(
                        context,
                        question: '❌ 常见错误排查',
                        answer: '1. ⚠️ 认证失败 / 401 错误（最常见）\n'
                            '   原因：使用了登录密码而非应用专用密码！\n'
                            '   解决：\n'
                            '   • 坚果云：在网页版生成"应用密码"\n'
                            '   • iCloud：在 Apple ID 网站生成"应用专用密码"\n'
                            '   • Nextcloud：在设置中生成"应用密码"\n'
                            '   ❗ 绝对不要填写登录密码！\n\n'
                            '2. 🔌 连接失败 / 网络错误\n'
                            '   • 检查手机网络连接\n'
                            '   • 确认服务器地址正确且以 / 结尾\n'
                            '   • 检查服务器是否可访问（浏览器打开试试）\n'
                            '   • 如果是自建服务，确认端口和防火墙设置\n\n'
                            '3. 📁 路径错误\n'
                            '   • 同步路径必须以 / 开头和结尾\n'
                            '   • 正确：${AppConfig.defaultWebDavPath} 或 /备份/笔记/\n'
                            '   • 错误：InkPaper 或 /InkPaper\n\n'
                            '4. 👤 用户名错误\n'
                            '   • 坚果云：必须填写完整邮箱\n'
                            '   • 其他服务：填写实际的登录用户名',
                      ),
                      _buildFAQItem(
                        context,
                        question: '🔒 数据安全吗？',
                        answer: '• HTTPS 加密传输，局域网或本机 HTTP 连接不加密\n'
                            '• 密码仅存储在本地设备\n'
                            '• 数据存储在你选择的服务器上\n'
                            '• 应用不会收集或上传你的任何数据',
                      ),
                      _buildFAQItem(
                        context,
                        question: '💾 备份包含哪些内容？',
                        answer: '备份会包含：\n'
                            '• 所有笔记内容\n'
                            '• 笔记的创建和修改时间\n'
                            '• 笔记的可见性设置\n'
                            '• 笔记的标签\n'
                            '• 可选：笔记内图片附件\n\n不包含：\n'
                            '• 应用设置\n'
                            '• 视频和无法访问的远程图片',
                      ),
                      _buildFAQItem(
                        context,
                        question: '📊 流量消耗如何？',
                        answer: '• 纯文本笔记流量消耗很小\n'
                            '• 坚果云免费用户：每月1GB上传流量，3GB下载流量\n'
                            '• 一般用户足够使用\n'
                            '• 建议使用"每次启动"而非高频定时备份',
                      ),
                      const SizedBox(height: 20),
                      Container(
                        padding: const EdgeInsets.all(16),
                        decoration: BoxDecoration(
                          color: primaryColor.withValues(alpha: 0.1),
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Row(
                          children: [
                            Icon(
                              Icons.lightbulb_outline,
                              color: primaryColor,
                              size: 24,
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Text(
                                '提示：建议先使用"测试连接"确保配置正确，再进行备份操作。',
                                style: TextStyle(
                                  fontSize: 13,
                                  color: textColor,
                                  height: 1.4,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  // 构建FAQ项目
  Widget _buildFAQItem(
    BuildContext context, {
    required String question,
    required String answer,
  }) {
    final isDarkMode = Theme.of(context).brightness == Brightness.dark;
    final textColor =
        isDarkMode ? AppTheme.darkTextPrimaryColor : AppTheme.textPrimaryColor;
    final secondaryColor = isDarkMode
        ? AppTheme.darkTextSecondaryColor
        : AppTheme.textSecondaryColor;

    return Container(
      margin: const EdgeInsets.only(bottom: 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            question,
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w600,
              color: textColor,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            answer,
            style: TextStyle(
              fontSize: 14,
              color: secondaryColor,
              height: 1.5,
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _restoreNow() async {
    final l10n = AppLocalizationsSimple.of(context);
    if (!_enabled) {
      SnackBarUtils.showWarning(
        context,
        l10n?.pleaseEnableWebdavFirst ?? '请先启用 WebDAV 同步',
      );
      return;
    }

    if (!_validateCurrentConfig()) {
      return;
    }

    // 显示确认对话框。视频体积大，默认恢复但允许当场关掉：
    // 换机时先拿回笔记和图片、视频再说的用法很常见。
    var restoreVideos = true;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: Text(l10n?.confirmRestore ?? '确认恢复'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                l10n?.confirmRestoreMessage ??
                    '此操作将从 WebDAV 下载所有笔记到本地。\n\n如果本地和远程有相同的笔记，将保留远程版本（覆盖本地）。\n\n是否继续？',
              ),
              const SizedBox(height: 8),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                value: restoreVideos,
                onChanged: (value) =>
                    setDialogState(() => restoreVideos = value),
                title: Text(l10n?.restoreVideosTitle ?? '同时恢复视频'),
                subtitle: Text(
                  l10n?.restoreVideosSubtitle ?? '视频体积较大；关闭后本次只恢复笔记与图片',
                ),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: Text(l10n?.cancel ?? '取消'),
            ),
            ElevatedButton(
              onPressed: () => Navigator.of(context).pop(true),
              style: ElevatedButton.styleFrom(
                backgroundColor: SettingsPalette.danger(context),
              ),
              child: Text(
                l10n?.confirmRestore ?? '确认恢复',
                style: const TextStyle(color: Colors.white),
              ),
            ),
          ],
        ),
      ),
    );

    if (confirmed != true) {
      return;
    }

    setState(() => _isRestoring = true);

    try {
      if (!mounted) {
        return;
      }
      final appProvider = Provider.of<AppProvider>(context, listen: false);

      // 先使用表单里的临时连接，完整恢复成功后才保存。
      final config = WebDavConfig(
        serverUrl: _serverUrlController.text.trim(),
        username: _usernameController.text.trim(),
        password: _passwordController.text,
        syncPath: _syncPathController.text.trim(),
        enabled: _enabled,
        syncV2Enabled: _syncV2Enabled,
        autoSync: _autoBackup,
        backupImages: _backupImages,
        backupRecordings: _backupRecordings,
        autoSyncInterval: _getIntervalFromTiming(_autoBackupTiming),
      );

      final progressError = await showDialog<Object>(
        context: context,
        barrierDismissible: false,
        builder: (context) => _ProgressDialog(
          title: l10n?.restoring ?? 'Restoring...',
          isRestore: true,
          onProgress: (callback) async {
            // 执行恢复，传入进度回调
            final stats = await appProvider.restoreFromWebDav(
              candidate: config,
              onProgress: callback,
              includeVideos: restoreVideos,
            );

            // 延迟一下让用户看到100%
            await Future.delayed(const Duration(milliseconds: 500));

            // 关闭对话框
            if (mounted && context.mounted) {
              Navigator.of(context).pop();
            }

            // 显示结果
            if (mounted && context.mounted) {
              if (stats != null) {
                final videoInfo = stats.videoRestored > 0
                    ? '\n${l10n?.webdavVideosRestored(stats.videoRestored) ?? 'Videos: ${stats.videoRestored}'}'
                    : '';
                final deferredInfo = stats.videoDeferred > 0
                    ? '\n${l10n?.webdavVideosDeferred(stats.videoDeferred) ?? 'Videos skipped: ${stats.videoDeferred}'}'
                    : '';
                final recordingInfo = stats.recordingRestored > 0
                    ? '\n${l10n?.webdavRecordingsRestored(stats.recordingRestored) ?? 'Recordings restored: ${stats.recordingRestored}'}'
                    : '';
                final errorInfo = stats.errors > 0
                    ? '\n${l10n?.errorsCount(stats.errors) ?? 'Errors: ${stats.errors}'}'
                    : '';
                final rateLimitInfo = stats.rateLimited
                    ? '\nWebDAV 服务端触发限流（如坚果云 503），已保留已下载内容；请等待片刻后再次点击恢复，已落盘附件会自动跳过。'
                    : '';
                final message =
                    '${l10n?.restoreCompleted ?? 'Restore completed'}\n'
                    '${l10n?.restoredNotesCount(stats.downloaded) ?? 'Restored: ${stats.downloaded} notes'}'
                    '$videoInfo$deferredInfo$recordingInfo$errorInfo$rateLimitInfo';
                // 恢复结果同样常驻显示在下方卡片里
                if (stats.errors > 0) {
                  SnackBarUtils.showWarning(
                    context,
                    message,
                    duration: const Duration(seconds: 6),
                  );
                }
              } else {
                SnackBarUtils.showWarning(
                  context,
                  l10n?.restoreServiceUnavailable ??
                      'Restore service is not ready',
                );
              }
            }
          },
        ),
      );
      if (progressError != null) {
        throw Exception(progressError);
      }
    } on Object catch (e) {
      if (mounted) {
        SnackBarUtils.showError(
          context,
          '${l10n?.restoreFailed ?? 'Restore failed'}: $e',
          duration: const Duration(seconds: 8),
          maxLines: 8,
        );
      }
    } finally {
      if (mounted) {
        setState(() => _isRestoring = false);
      }
    }
  }
}

// 🎯 大厂标准：真实进度对话框（线性进度条 + 百分比）
class _ProgressDialog extends StatefulWidget {
  const _ProgressDialog({
    required this.title,
    required this.onProgress,
    this.isRestore = false,
  });

  final String title; // '正在备份' 或 '正在恢复'
  final Future<void> Function(Function(double, String) callback) onProgress;
  final bool isRestore; // 是否为恢复操作（用于显示不同图标）

  @override
  State<_ProgressDialog> createState() => _ProgressDialogState();
}

class _ProgressDialogState extends State<_ProgressDialog> {
  double _progress = 0;
  String _message = '';
  bool _isCompleted = false;
  Object? _error;

  @override
  void initState() {
    super.initState();
    _startProgress();
  }

  Future<void> _startProgress() async {
    try {
      await widget.onProgress((progress, message) {
        if (mounted) {
          setState(() {
            _progress = progress;
            _message = message;
            _isCompleted = progress >= 1.0;
          });
        }
      });
    } on Object catch (e) {
      if (!mounted) {
        return;
      }
      setState(() {
        _error = e;
        _message = e.toString();
      });
      await Future.delayed(const Duration(milliseconds: 300));
      if (mounted) {
        Navigator.of(context).pop(e);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final isDarkMode = Theme.of(context).brightness == Brightness.dark;
    final backgroundColor = isDarkMode ? AppTheme.darkCardColor : Colors.white;
    final textColor =
        isDarkMode ? AppTheme.darkTextPrimaryColor : AppTheme.textPrimaryColor;
    final primaryColor = SettingsPalette.accent(context);
    final secondaryColor = isDarkMode
        ? AppTheme.darkTextSecondaryColor
        : AppTheme.textSecondaryColor;
    final hasError = _error != null;
    final statusColor =
        hasError ? SettingsPalette.danger(context) : primaryColor;

    return PopScope(
      canPop: hasError,
      child: Dialog(
        backgroundColor: backgroundColor,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
        ),
        child: Padding(
          padding: const EdgeInsets.all(28),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              // 图标
              Container(
                width: 60,
                height: 60,
                decoration: BoxDecoration(
                  color: statusColor.withValues(alpha: 0.1),
                  shape: BoxShape.circle,
                ),
                child: Icon(
                  hasError
                      ? Icons.error_outline
                      : (_isCompleted
                          ? Icons.check_circle_outline
                          : (widget.isRestore
                              ? Icons.cloud_download_outlined
                              : Icons.cloud_upload_outlined)),
                  size: 32,
                  color: statusColor,
                ),
              ),
              const SizedBox(height: 24),

              // 标题
              Text(
                hasError
                    ? (AppLocalizationsSimple.of(context)?.failed ?? '失败')
                    : widget.title,
                style: TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.w600,
                  color: textColor,
                ),
              ),
              const SizedBox(height: 20),

              // 进度条
              if (!hasError)
                ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: LinearProgressIndicator(
                    value: _progress,
                    minHeight: 8,
                    backgroundColor: isDarkMode
                        ? Colors.white.withValues(alpha: 0.1)
                        : Colors.black.withValues(alpha: 0.05),
                    valueColor: AlwaysStoppedAnimation<Color>(primaryColor),
                  ),
                ),
              const SizedBox(height: 16),

              // 百分比
              if (!hasError)
                Text(
                  '${(_progress * 100).toStringAsFixed(0)}%',
                  style: TextStyle(
                    fontSize: 32,
                    fontWeight: FontWeight.w700,
                    color: primaryColor,
                    height: 1,
                  ),
                ),
              const SizedBox(height: 12),

              // 当前操作描述
              Text(
                hasError ? _message : (_message.isEmpty ? '准备中...' : _message),
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 14,
                  color: secondaryColor,
                  height: 1.4,
                ),
              ),
              if (!hasError) const SizedBox(height: 16),

              // 提示文本
              if (!hasError)
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                  decoration: BoxDecoration(
                    color: isDarkMode
                        ? Colors.white.withValues(alpha: 0.05)
                        : Colors.black.withValues(alpha: 0.03),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    '请勿关闭此页面',
                    style: TextStyle(
                      fontSize: 12,
                      color: secondaryColor.withValues(alpha: 0.8),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
