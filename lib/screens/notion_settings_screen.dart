import 'dart:async';

import 'package:flutter/material.dart';
import 'package:inkpaper/l10n/app_localizations_simple.dart';
import 'package:inkpaper/models/notion_field_mapping.dart';
import 'package:inkpaper/providers/app_provider.dart';
import 'package:inkpaper/services/notion_api_service.dart';
import 'package:inkpaper/services/notion_sync_service.dart';
import 'package:inkpaper/themes/app_theme.dart';
import 'package:inkpaper/utils/logger.dart';
import 'package:inkpaper/utils/snackbar_utils.dart';
import 'package:inkpaper/widgets/settings_icons.dart';
import 'package:inkpaper/widgets/settings_kit.dart';
import 'package:provider/provider.dart';

/// Notion 设置页面
/// 参考滴答清单的 Notion 集成 UI
class NotionSettingsScreen extends StatefulWidget {
  const NotionSettingsScreen({super.key});

  @override
  State<NotionSettingsScreen> createState() => _NotionSettingsScreenState();
}

class _NotionSettingsScreenState extends State<NotionSettingsScreen> {
  final NotionSyncService _syncService = NotionSyncService();
  final TextEditingController _tokenController = TextEditingController();

  bool _isEnabled = false;
  bool _isAutoSync = false;
  bool _isLoading = true;
  bool _isTesting = false;
  bool _isSyncing = false;

  String? _selectedDatabaseId;
  List<NotionDatabase> _databases = [];
  NotionDatabase? _selectedDatabase;

  String _syncDirection = 'to_notion';
  DateTime? _lastSyncTime;

  NotionFieldMapping? _fieldMapping;
  int _syncProgress = 0;
  int _syncTotal = 0;
  bool _showFieldMapping = false;

  // 进度对话框的状态更新函数
  void Function(void Function())? _dialogSetState;
  Timer? _tokenSaveTimer;
  bool _isHydrating = false;

  @override
  void initState() {
    super.initState();
    _tokenController.addListener(_scheduleTokenSave);
    _loadSettings();
  }

  @override
  void dispose() {
    if (_tokenSaveTimer?.isActive ?? false) {
      _tokenSaveTimer?.cancel();
      unawaited(_persistToken());
    } else {
      _tokenSaveTimer?.cancel();
    }
    _tokenController.dispose();
    super.dispose();
  }

  void _scheduleTokenSave() {
    if (_isHydrating) {
      return;
    }
    _tokenSaveTimer?.cancel();
    _tokenSaveTimer = Timer(
      const Duration(milliseconds: 400),
      () => unawaited(_persistToken()),
    );
  }

  Future<void> _persistToken() async {
    await _syncService.setAccessToken(_tokenController.text.trim());
  }

  Future<void> _updateFieldMapping(NotionFieldMapping mapping) async {
    setState(() => _fieldMapping = mapping);
    try {
      await _syncService.setFieldMapping(mapping);
    } on Object catch (e) {
      if (mounted) {
        final l10n = AppLocalizationsSimple.of(context);
        SnackBarUtils.showError(
          context,
          '${l10n?.notionSaveSettingsFailed ?? '保存设置失败'}: $e',
        );
      }
    }
  }

  Future<void> _loadSettings() async {
    setState(() => _isLoading = true);
    _isHydrating = true;

    try {
      _isEnabled = await _syncService.isEnabled();
      _isAutoSync = await _syncService.isAutoSyncEnabled();
      _syncDirection = await _syncService.getSyncDirection();
      _selectedDatabaseId = await _syncService.getDatabaseId();
      _lastSyncTime = await _syncService.getLastSyncTime();
      _fieldMapping = await _syncService.getFieldMapping();

      final token = await _syncService.getAccessToken();
      if (token != null) {
        _tokenController.text = token;
      }

      // 如果已配置，加载数据库列表
      if (token != null && token.isNotEmpty) {
        await _loadDatabases();
      }
    } on Object catch (e) {
      if (mounted) {
        SnackBarUtils.showError(context, '加载设置失败: $e');
      }
    } finally {
      _isHydrating = false;
      if (mounted) {
        setState(() => _isLoading = false);
      }
    }
  }

  Future<void> _loadDatabases() async {
    try {
      Log.service.debug('Loading Notion databases');
      _databases = await _syncService.getDatabases();
      Log.service.info(
        'Loaded Notion databases',
        data: {'count': _databases.length},
      );

      // 打印数据库信息
      for (final db in _databases) {
        Log.service.debug(
          'Notion database',
          data: {'title': db.title, 'id': db.id},
        );
      }

      // 查找选中的数据库
      if (_selectedDatabaseId != null) {
        try {
          _selectedDatabase =
              _databases.firstWhere((db) => db.id == _selectedDatabaseId);

          // 如果还没有字段映射，创建默认映射
          if (_fieldMapping == null && _selectedDatabase != null) {
            _fieldMapping = NotionFieldMapping.createDefault(
              _selectedDatabase!.propertyList,
            );
            Log.service.debug(
              'Created default Notion field mapping',
              data: {
                'title': _fieldMapping!.titleProperty,
                'tags': _fieldMapping!.tagsProperty,
                'created': _fieldMapping!.createdProperty,
                'updated': _fieldMapping!.updatedProperty,
              },
            );
          }
        } on Object {
          debugPrint('⚠️ 已保存的 Notion 数据库不存在: $_selectedDatabaseId');
        }
      }

      if (mounted) {
        setState(() {});
        if (_databases.isEmpty) {
          SnackBarUtils.showError(context, '未找到任何数据库，请确保已在 Notion 中分享数据库给集成');
        }
      }
    } on Object catch (e, stackTrace) {
      Log.service.error(
        'Failed to load Notion databases',
        error: e,
        stackTrace: stackTrace,
      );
      if (mounted) {
        SnackBarUtils.showError(context, '加载数据库列表失败: $e');
      }
    }
  }

  Future<void> _testConnection() async {
    if (_tokenController.text.trim().isEmpty) {
      SnackBarUtils.showError(context, '请输入访问令牌');
      return;
    }

    setState(() => _isTesting = true);

    try {
      await _syncService.setAccessToken(_tokenController.text.trim());
      final success = await _syncService.testConnection();

      if (mounted) {
        if (success) {
          SnackBarUtils.showSuccess(context, '✅ 连接成功！');
          await _loadDatabases();
        } else {
          SnackBarUtils.showError(context, '❌ 连接失败，请检查令牌是否正确');
        }
      }
    } on Object catch (e) {
      if (mounted) {
        SnackBarUtils.showError(context, '连接测试失败: $e');
      }
    } finally {
      if (mounted) {
        setState(() => _isTesting = false);
      }
    }
  }

  Future<void> _setEnabled(bool value) async {
    setState(() => _isEnabled = value);
    try {
      await _syncService.setEnabled(value);
    } on Object catch (e) {
      if (mounted) {
        final l10n = AppLocalizationsSimple.of(context);
        SnackBarUtils.showError(
          context,
          '${l10n?.notionSaveSettingsFailed ?? '保存设置失败'}: $e',
        );
      }
    }
  }

  Future<void> _setAutoSync(bool value) async {
    setState(() => _isAutoSync = value);
    try {
      await _syncService.setAutoSync(value);
    } on Object catch (e) {
      if (mounted) {
        final l10n = AppLocalizationsSimple.of(context);
        SnackBarUtils.showError(
          context,
          '${l10n?.notionSaveSettingsFailed ?? '保存设置失败'}: $e',
        );
      }
    }
  }

  Future<void> _setDatabaseId(String? value) async {
    setState(() {
      _selectedDatabaseId = value;
    });
    if (value == null) {
      return;
    }
    try {
      await _syncService.setDatabaseId(value);
    } on Object catch (e) {
      if (mounted) {
        final l10n = AppLocalizationsSimple.of(context);
        SnackBarUtils.showError(
          context,
          '${l10n?.notionSaveSettingsFailed ?? '保存设置失败'}: $e',
        );
      }
    }
  }

  Future<void> _setSyncDirection(String value) async {
    setState(() => _syncDirection = value);
    try {
      await _syncService.setSyncDirection(value);
    } on Object catch (e) {
      if (mounted) {
        final l10n = AppLocalizationsSimple.of(context);
        SnackBarUtils.showError(
          context,
          '${l10n?.notionSaveSettingsFailed ?? '保存设置失败'}: $e',
        );
      }
    }
  }

  Future<void> _saveSettings({bool showSuccessMessage = true}) async {
    final l10n = AppLocalizationsSimple.of(context);

    if (_tokenController.text.trim().isEmpty) {
      SnackBarUtils.showError(
        context,
        l10n?.notionPleaseEnterToken ?? '请输入访问令牌',
      );
      return;
    }

    if (_selectedDatabaseId == null) {
      SnackBarUtils.showError(
        context,
        l10n?.notionPleaseSelectDatabase ?? '请选择数据库',
      );
      return;
    }

    try {
      await _syncService.setAccessToken(_tokenController.text.trim());
      await _syncService.setDatabaseId(_selectedDatabaseId!);
      await _syncService.setEnabled(_isEnabled);
      await _syncService.setAutoSync(_isAutoSync);
      await _syncService.setSyncDirection(_syncDirection);

      // 保存字段映射
      if (_fieldMapping != null) {
        await _syncService.setFieldMapping(_fieldMapping!);
        Log.service.debug('Saved Notion field mapping');
      }

      if (mounted && showSuccessMessage) {
        SnackBarUtils.showSuccess(
          context,
          l10n?.notionSettingsSaved ?? '✅ 设置已保存',
        );
      }
    } on Object catch (e) {
      if (mounted) {
        SnackBarUtils.showError(
          context,
          '${l10n?.notionSaveSettingsFailed ?? '保存设置失败'}: $e',
        );
      }
    }
  }

  Future<void> _syncNow() async {
    final l10n = AppLocalizationsSimple.of(context);

    if (!_isEnabled) {
      SnackBarUtils.showError(
        context,
        l10n?.notionPleaseEnableSync ?? '请先启用 Notion 同步',
      );
      return;
    }

    // 先自动保存配置（不显示成功提示）
    await _saveSettings(showSuccessMessage: false);
    if (!mounted) {
      return;
    }

    final appProvider = Provider.of<AppProvider>(context, listen: false);
    final notes = appProvider.notes;

    setState(() {
      _isSyncing = true;
      _syncProgress = 0;
      _syncTotal = _syncDirection == 'to_notion' ? notes.length : 0;
    });

    // 显示进度对话框
    if (mounted) {
      unawaited(
        showDialog(
          context: context,
          barrierDismissible: false,
          builder: (context) => _buildSyncProgressDialog(),
        ),
      );
    }

    try {
      Map<String, dynamic> result;

      switch (_syncDirection) {
        case 'to_notion':
          result = await _syncService.syncNotesToNotion(
            notes,
            onProgress: (current, total) {
              if (mounted) {
                setState(() {
                  _syncProgress = current;
                  _syncTotal = total;
                });
                // 同时更新对话框
                _dialogSetState?.call(() {});
              }
            },
          );
          break;
        case 'from_notion':
          result = await _syncService.syncNotesFromNotion(
            onProgress: (current, total) {
              if (mounted) {
                setState(() {
                  _syncProgress = current;
                  _syncTotal = total;
                });
                // 同时更新对话框
                _dialogSetState?.call(() {});
              }
            },
          );
          break;
        default:
          result = await _syncService.syncNotesToNotion(
            notes,
            onProgress: (current, total) {
              if (mounted) {
                setState(() {
                  _syncProgress = current;
                  _syncTotal = total;
                });
                // 同时更新对话框
                _dialogSetState?.call(() {});
              }
            },
          );
      }

      // 关闭进度对话框（对话框挂在根导航上，桌面嵌入时不能用内层 Navigator）
      if (mounted) {
        Navigator.of(context, rootNavigator: true).pop();
      }

      if (mounted) {
        final successCount = result['success'] as int? ?? 0;
        final failCount = result['failed'] as int? ?? 0;

        if (failCount > 0) {
          SnackBarUtils.showError(
            context,
            l10n?.notionSyncComplete(successCount, failCount) ??
                '同步完成: 成功 $successCount 条，失败 $failCount 条',
          );
        } else {
          SnackBarUtils.showSuccess(
            context,
            l10n?.notionSyncSuccess(successCount) ??
                '同步成功！已同步 $successCount 条笔记',
          );
        }

        // 重新加载设置以更新最后同步时间
        await _loadSettings();
      }
    } on Object catch (e) {
      // 关闭进度对话框（对话框挂在根导航上，桌面嵌入时不能用内层 Navigator）
      if (mounted) {
        Navigator.of(context, rootNavigator: true).pop();
      }
      if (mounted) {
        SnackBarUtils.showError(
          context,
          '${l10n?.notionSyncFailed ?? '同步失败'}: $e',
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _isSyncing = false;
          _syncProgress = 0;
          _syncTotal = 0;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizationsSimple.of(context);
    final theme = Theme.of(context);
    final accent = SettingsPalette.accent(context);
    final textColor = theme.colorScheme.onSurface;
    final secondaryTextColor = SettingsPalette.subtitle(context);
    final iconColor = accent;

    if (_isLoading) {
      return SettingsScaffold(
        title: l10n?.notionSync ?? 'Notion 同步',
        children: const [
          Padding(
            padding: EdgeInsets.only(top: 120),
            child: Center(child: CircularProgressIndicator()),
          ),
        ],
      );
    }

    return SettingsScaffold(
      title: l10n?.notionSync ?? 'Notion 同步',
      actions: [
        IconButton(
          icon: SettingsIcon(SettingsGlyph.help, size: 21, color: accent),
          onPressed: () => _showHelpDialog(
            context,
            textColor,
            secondaryTextColor,
            iconColor,
          ),
          tooltip: l10n?.commonQuestions ?? '常见问题',
        ),
      ],
      children: [
        SettingsSection(
          children: [
            SettingsSwitchRow(
              glyph: SettingsGlyph.refresh,
              title: l10n?.notionEnableSync ?? '启用 Notion 同步',
              subtitle: l10n?.notionAutoSyncDesc ?? '自动同步笔记到 Notion',
              value: _isEnabled,
              onChanged: (value) => unawaited(_setEnabled(value)),
            ),
          ],
        ),
        if (_isEnabled) ...[
          SettingsSection(
            title: l10n?.notionHowToGetToken ?? '如何获取 Notion 访问令牌？',
            divided: false,
            children: [
              SettingsInfo(
                l10n?.notionTokenInstructions ??
                    '1. 访问 https://www.notion.so/my-integrations\n'
                        '2. 点击"New integration"创建集成\n'
                        '3. 复制"Internal Integration Token"\n'
                        '4. 在 Notion 中分享数据库给该集成',
              ),
            ],
          ),
          SettingsSection(
            title: '连接',
            children: [
              SettingsField(
                label: l10n?.notionAccessToken ?? '访问令牌',
                controller: _tokenController,
                obscure: true,
                hint: l10n?.notionTokenHint ?? '输入 Notion Integration Token',
                prefixGlyph: SettingsGlyph.key,
              ),
              SettingsRow(
                glyph: SettingsGlyph.link,
                title: l10n?.notionTest ?? '测试',
                subtitle: '验证访问令牌能否访问 Notion',
                onTap: _isTesting ? null : _testConnection,
                trailing: _isTesting
                    ? const SettingsRowSpinner()
                    : SettingsIcon(
                        SettingsGlyph.chevronRight,
                        size: SettingsMetrics.chevronSize,
                        color: SettingsPalette.chevron(context),
                      ),
              ),
            ],
          ),
          SettingsSection(
            children: [
              SettingsRow(
                glyph: SettingsGlyph.book,
                title: l10n?.notionSelectDatabase ?? '选择数据库',
                showChevron: false,
                trailing: SizedBox(
                  width: 170,
                  child: DropdownButtonHideUnderline(
                    child: DropdownButton<String>(
                      value: _selectedDatabaseId,
                      isExpanded: true,
                      isDense: true,
                      alignment: Alignment.centerRight,
                      borderRadius: BorderRadius.circular(10),
                      icon: SettingsIcon(
                        SettingsGlyph.arrowDown,
                        size: 15,
                        color: SettingsPalette.chevron(context),
                      ),
                      hint: Text(
                        l10n?.notionSelectDatabaseHint ?? '选择一个 Notion 数据库',
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 13.5,
                          color: SettingsPalette.value(context),
                        ),
                      ),
                      style: TextStyle(
                        fontSize: 13.5,
                        color: SettingsPalette.value(context),
                        fontFamily: theme.textTheme.bodyMedium?.fontFamily,
                      ),
                      items: _databases
                          .map(
                            (db) => DropdownMenuItem(
                              value: db.id,
                              child: Text(
                                db.title,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 13.5,
                                  color: textColor,
                                ),
                              ),
                            ),
                          )
                          .toList(),
                      onChanged: (value) => unawaited(_setDatabaseId(value)),
                    ),
                  ),
                ),
              ),
            ],
          ),
          SettingsSection(
            title: l10n?.notionSyncDirection ?? '同步方向',
            children: [
              RadioGroup<String>(
                groupValue: _syncDirection,
                onChanged: (value) {
                  if (value == null) {
                    return;
                  }
                  unawaited(_setSyncDirection(value));
                },
                child: Column(
                  children: [
                    _buildDirectionRow(
                      glyph: SettingsGlyph.arrowUp,
                      title: l10n?.notionSyncToNotion ?? '仅同步到 Notion',
                      subtitle: l10n?.notionSyncToNotionDesc ?? '本地笔记 → Notion',
                      value: 'to_notion',
                    ),
                    Padding(
                      padding: const EdgeInsets.only(
                        left: SettingsMetrics.dividerIndent,
                      ),
                      child: Container(
                        height: 1,
                        color: SettingsPalette.divider(context),
                      ),
                    ),
                    _buildDirectionRow(
                      glyph: SettingsGlyph.arrowDown,
                      title: l10n?.notionSyncFromNotion ?? '仅从 Notion 同步',
                      subtitle:
                          l10n?.notionSyncFromNotionDesc ?? 'Notion → 本地笔记',
                      value: 'from_notion',
                    ),
                    Padding(
                      padding: const EdgeInsets.only(
                        left: SettingsMetrics.dividerIndent,
                      ),
                      child: Container(
                        height: 1,
                        color: SettingsPalette.divider(context),
                      ),
                    ),
                    _buildDirectionRow(
                      glyph: SettingsGlyph.shuffle,
                      title: l10n?.notionSyncBoth ?? '双向同步',
                      subtitle: l10n?.notionSyncBothDesc ?? '本地笔记 ↔ Notion',
                      value: 'both',
                    ),
                  ],
                ),
              ),
            ],
          ),
          _buildFieldMappingSection(),
          SettingsSection(
            children: [
              SettingsSwitchRow(
                glyph: SettingsGlyph.refresh,
                title: l10n?.notionAutoSync ?? '自动同步',
                subtitle: l10n?.notionAutoSyncWhen ?? '创建或修改笔记时自动同步',
                value: _isAutoSync,
                onChanged: (value) => unawaited(_setAutoSync(value)),
              ),
            ],
          ),
          Padding(
            padding: const EdgeInsets.only(top: SettingsMetrics.sectionGap),
            child: SettingsPrimaryButton(
              label: l10n?.notionSyncNowButton ?? '立即同步',
              glyph: SettingsGlyph.download,
              busy: _isSyncing,
              onPressed: _isSyncing ? null : _syncNow,
            ),
          ),
          if (_lastSyncTime != null)
            Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Center(
                child: Text(
                  l10n?.notionLastSyncTime(_formatDateTime(_lastSyncTime!)) ??
                      '最后同步: ${_formatDateTime(_lastSyncTime!)}',
                  style: TextStyle(
                    color: SettingsPalette.subtitle(context),
                    fontSize: 12,
                  ),
                ),
              ),
            ),
        ],
      ],
    );
  }

  Widget _buildDirectionRow({
    required SettingsGlyph glyph,
    required String title,
    required String subtitle,
    required String value,
  }) {
    return SettingsRow(
      glyph: glyph,
      title: title,
      subtitle: subtitle,
      showChevron: false,
      onTap: () => unawaited(_setSyncDirection(value)),
      trailing: Radio<String>(
        value: value,
        activeColor: SettingsPalette.accent(context),
      ),
    );
  }

  /// 构建字段映射配置 UI
  Widget _buildFieldMappingSection() {
    final l10n = AppLocalizationsSimple.of(context);

    if (_selectedDatabase == null || _fieldMapping == null) {
      return const SizedBox.shrink();
    }

    return SettingsSection(
      children: [
        SettingsRow(
          glyph: SettingsGlyph.tune,
          title: l10n?.notionFieldMapping ?? '字段映射',
          subtitle:
              l10n?.notionFieldMappingDescription ?? '配置笔记字段如何映射到 Notion 属性',
          showChevron: false,
          onTap: () => setState(() => _showFieldMapping = !_showFieldMapping),
          trailing: SettingsIcon(
            _showFieldMapping
                ? SettingsGlyph.chevronDown
                : SettingsGlyph.chevronRight,
            size: SettingsMetrics.chevronSize,
            color: SettingsPalette.chevron(context),
          ),
        ),
        if (_showFieldMapping) ...[
          _buildMappingRow(
            label: l10n?.notionNoteTitle ?? '笔记标题',
            required: true,
            currentValue: _fieldMapping!.titleProperty,
            availableProperties:
                _selectedDatabase!.getPropertiesByType('title'),
            onChanged: (value) => unawaited(
              _updateFieldMapping(
                _fieldMapping!.copyWith(titleProperty: value),
              ),
            ),
          ),
          _buildMappingRow(
            label: l10n?.notionNoteContent ?? '笔记内容',
            required: false,
            currentValue: _fieldMapping!.contentProperty,
            availableProperties:
                _selectedDatabase!.getPropertiesByType('rich_text'),
            onChanged: (value) => unawaited(
              _updateFieldMapping(
                _fieldMapping!.copyWith(contentProperty: value),
              ),
            ),
            hint: l10n?.notionContentMappingHint ?? '不映射则写入页面正文',
          ),
          _buildMappingRow(
            label: l10n?.notionNoteTags ?? '笔记标签',
            required: false,
            currentValue: _fieldMapping!.tagsProperty,
            availableProperties: _getUniqueProperties([
              ..._selectedDatabase!.getPropertiesByType('multi_select'),
              ..._selectedDatabase!.getPropertiesByType('select'),
            ]),
            onChanged: (value) => unawaited(
              _updateFieldMapping(
                _fieldMapping!.copyWith(tagsProperty: value),
              ),
            ),
          ),
          _buildMappingRow(
            label: l10n?.notionNoteCreated ?? '创建时间',
            required: false,
            currentValue: _fieldMapping!.createdProperty,
            availableProperties: _getUniqueProperties([
              ..._selectedDatabase!.getPropertiesByType('date'),
              ..._selectedDatabase!.getPropertiesByType('created_time'),
            ]),
            onChanged: (value) => unawaited(
              _updateFieldMapping(
                _fieldMapping!.copyWith(createdProperty: value),
              ),
            ),
          ),
          _buildMappingRow(
            label: l10n?.notionNoteUpdated ?? '更新时间',
            required: false,
            currentValue: _fieldMapping!.updatedProperty,
            availableProperties: _getUniqueProperties([
              ..._selectedDatabase!.getPropertiesByType('date'),
              ..._selectedDatabase!.getPropertiesByType('last_edited_time'),
            ]),
            onChanged: (value) => unawaited(
              _updateFieldMapping(
                _fieldMapping!.copyWith(updatedProperty: value),
              ),
            ),
          ),
          SettingsRow(
            glyph: SettingsGlyph.refresh,
            title: l10n?.notionUseDefaultMapping ?? '使用默认映射',
            onTap: () {
              unawaited(
                _updateFieldMapping(
                  NotionFieldMapping.createDefault(
                    _selectedDatabase!.propertyList,
                  ),
                ),
              );
              SnackBarUtils.showSuccess(context, '已重置为智能默认映射');
            },
          ),
        ],
      ],
    );
  }

  /// 构建单个映射行
  Widget _buildMappingRow({
    required String label,
    required bool required,
    required String? currentValue,
    required List<NotionProperty> availableProperties,
    required Function(String?) onChanged,
    String? hint,
  }) {
    final l10n = AppLocalizationsSimple.of(context);
    final theme = Theme.of(context);
    final accent = SettingsPalette.accent(context);

    final badge = required
        ? (l10n?.notionMappingRequired ?? '必需')
        : (l10n?.notionMappingOptional ?? '可选');
    final subtitle = hint == null ? badge : '$badge · $hint';

    return SettingsRow(
      glyph: SettingsGlyph.tune,
      title: label,
      subtitle: subtitle,
      showChevron: false,
      trailing: SizedBox(
        width: 150,
        child: DropdownButtonHideUnderline(
          child: DropdownButton<String>(
            isExpanded: true,
            isDense: true,
            alignment: Alignment.centerRight,
            value: currentValue,
            borderRadius: BorderRadius.circular(10),
            icon: SettingsIcon(
              SettingsGlyph.arrowDown,
              size: 15,
              color: SettingsPalette.chevron(context),
            ),
            hint: Text(
              l10n?.notionNoProperty ?? '不映射',
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 13.5,
                color: SettingsPalette.value(context),
              ),
            ),
            style: TextStyle(
              fontSize: 13.5,
              color: SettingsPalette.value(context),
              fontFamily: theme.textTheme.bodyMedium?.fontFamily,
            ),
            items: [
              DropdownMenuItem<String>(
                child: Text(
                  l10n?.notionNoProperty ?? '不映射',
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13.5,
                    color: SettingsPalette.subtitle(context),
                  ),
                ),
              ),
              ...availableProperties.map(
                (prop) => DropdownMenuItem<String>(
                  value: prop.name,
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          prop.name,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 13.5,
                            color: theme.colorScheme.onSurface,
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 5,
                          vertical: 1,
                        ),
                        decoration: BoxDecoration(
                          color: accent.withValues(alpha: 0.1),
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: Text(
                          prop.typeDisplayName,
                          style: TextStyle(color: accent, fontSize: 10),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
            onChanged: onChanged,
          ),
        ),
      ),
    );
  }

  /// 去重属性列表（按属性名）
  List<NotionProperty> _getUniqueProperties(List<NotionProperty> properties) {
    final seen = <String>{};
    return properties.where((prop) => seen.add(prop.name)).toList();
  }

  /// 构建同步进度对话框
  Widget _buildSyncProgressDialog() {
    final l10n = AppLocalizationsSimple.of(context);

    return StatefulBuilder(
      builder: (context, setDialogState) {
        // 保存对话框的 setState 引用
        _dialogSetState = setDialogState;

        final progress = _syncTotal > 0 ? _syncProgress / _syncTotal : 0.0;

        return AlertDialog(
          title: Row(
            children: [
              const SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
              const SizedBox(width: 12),
              Text(
                _syncDirection == 'to_notion'
                    ? (l10n?.notionSyncingToNotion ?? '同步到 Notion')
                    : (l10n?.notionSyncingFromNotion ?? '从 Notion 同步'),
              ),
            ],
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                height: 8,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(4),
                  child: LinearProgressIndicator(
                    value: progress,
                    backgroundColor: Colors.grey[300],
                    valueColor: const AlwaysStoppedAnimation<Color>(
                      AppTheme.primaryColor,
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 16),
              Center(
                child: Text(
                  '${l10n?.notionSyncingProgress ?? '正在同步'}: $_syncProgress / $_syncTotal',
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Center(
                child: Text(
                  '${(progress * 100).toStringAsFixed(1)}%',
                  style: TextStyle(fontSize: 14, color: Colors.grey[600]),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  /// 显示帮助对话框
  void _showHelpDialog(
    BuildContext context,
    Color textColor,
    Color secondaryTextColor,
    Color iconColor,
  ) {
    final l10n = AppLocalizationsSimple.of(context);

    showDialog<void>(
      context: context,
      builder: (context) => SettingsDialog(
        title: l10n?.notionHelpTitle ?? '常见问题',
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.sizeOf(context).height * 0.55,
              ),
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(4, 4, 4, 16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _buildFAQItem(
                      l10n?.notionFaqSyncFailTitle ?? '❓ 同步失败怎么办？',
                      l10n?.notionFaqSyncFailContent ??
                          '1. 检查字段映射是否完整（标题必须映射）\n2. 确认已在 Notion 中分享数据库给集成\n3. 查看控制台日志了解具体错误\n4. 尝试完全重启应用',
                      textColor,
                      secondaryTextColor,
                    ),
                    const SizedBox(height: 16),
                    _buildFAQItem(
                      l10n?.notionFaqSelectTagTitle ?? '❓ 标签属性是单选怎么办？',
                      l10n?.notionFaqSelectTagContent ??
                          '如果你的 Notion 数据库中标签属性是"单选"类型：\n• 只会同步第一个标签\n• 建议在 Notion 中改为"多选"类型',
                      textColor,
                      secondaryTextColor,
                    ),
                    const SizedBox(height: 16),
                    _buildFAQItem(
                      l10n?.notionFaqSystemTimeTitle ?? '❓ 创建时间/更新时间无法写入？',
                      l10n?.notionFaqSystemTimeContent ??
                          '如果映射到系统属性（created_time、last_edited_time）：\n• 这些是只读属性，由 Notion 自动管理\n• 建议映射到普通的"日期"类型属性',
                      textColor,
                      secondaryTextColor,
                    ),
                    const SizedBox(height: 16),
                    _buildFAQItem(
                      l10n?.notionFaqGlobalKeyTitle ?? '❓ GlobalKey 错误怎么办？',
                      l10n?.notionFaqGlobalKeyContent ??
                          '这是 Flutter 热重载的已知问题：\n• 完全停止应用（按 q）\n• 重新运行 flutter run',
                      textColor,
                      secondaryTextColor,
                    ),
                    const SizedBox(height: 16),
                    _buildFAQItem(
                      l10n?.notionFaqViewLogsTitle ?? '❓ 如何查看详细日志？',
                      l10n?.notionFaqViewLogsContent ??
                          '在终端中查看以下标记的日志：\n• 📊 数据库信息\n• 🔍 字段映射\n• 📤 同步过程\n• ✅/❌ 成功/失败',
                      textColor,
                      secondaryTextColor,
                    ),
                  ],
                ),
              ),
            ),
            SettingsPrimaryButton(
              label: l10n?.notionHelpKnowIt ?? '知道了',
              onPressed: () => Navigator.pop(context),
            ),
          ],
        ),
      ),
    );
  }

  /// 构建FAQ项
  Widget _buildFAQItem(
    String question,
    String answer,
    Color textColor,
    Color secondaryTextColor,
  ) =>
      Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            question,
            style: TextStyle(
              color: textColor,
              fontSize: 14,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            answer,
            style: TextStyle(
              color: secondaryTextColor,
              fontSize: 13,
              height: 1.5,
            ),
          ),
        ],
      );

  String _formatDateTime(DateTime dateTime) {
    final now = DateTime.now();
    final difference = now.difference(dateTime);

    if (difference.inMinutes < 1) {
      return '刚刚';
    } else if (difference.inHours < 1) {
      return '${difference.inMinutes} 分钟前';
    } else if (difference.inDays < 1) {
      return '${difference.inHours} 小时前';
    } else {
      return '${dateTime.year}-${dateTime.month.toString().padLeft(2, '0')}-${dateTime.day.toString().padLeft(2, '0')} ${dateTime.hour.toString().padLeft(2, '0')}:${dateTime.minute.toString().padLeft(2, '0')}';
    }
  }
}
