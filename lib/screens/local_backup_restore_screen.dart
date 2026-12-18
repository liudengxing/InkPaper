import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:inkpaper/l10n/app_localizations_simple.dart';
import 'package:inkpaper/models/note_model.dart';
import 'package:inkpaper/models/note_recording.dart';
import 'package:inkpaper/models/obsidian_import_models.dart';
import 'package:inkpaper/providers/app_provider.dart';
import 'package:inkpaper/services/attachment_maintenance_service.dart';
import 'package:inkpaper/services/backup_archive_service.dart';
import 'package:inkpaper/services/backup_encryption_service.dart';
import 'package:inkpaper/services/database_service.dart';
import 'package:inkpaper/services/note_recording_repository.dart';
import 'package:inkpaper/services/obsidian_source_registry_store.dart';
import 'package:inkpaper/services/preferences_service.dart';
import 'package:inkpaper/services/recording_backup_restore_service.dart';
import 'package:inkpaper/themes/app_theme.dart';
import 'package:inkpaper/utils/snackbar_utils.dart';
import 'package:inkpaper/widgets/settings_icons.dart';
import 'package:inkpaper/widgets/settings_kit.dart';
import 'package:intl/intl.dart';
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:provider/provider.dart';
import 'package:share_plus/share_plus.dart';

class LocalBackupRestoreScreen extends StatefulWidget {
  const LocalBackupRestoreScreen({super.key});

  @override
  State<LocalBackupRestoreScreen> createState() =>
      _LocalBackupRestoreScreenState();
}

class _DecodedBackupContent {
  const _DecodedBackupContent({
    required this.bytes,
    required this.originalFormat,
    required this.encrypted,
  });

  final Uint8List bytes;
  final String? originalFormat;
  final bool encrypted;

  String get text => utf8.decode(bytes);
}

Future<BackupArchiveFileResult> _buildBackupOnDisk({
  required File target,
  required Directory images,
  required Directory recordingsDirectory,
  required List<Note> notes,
  required BackupContentFormat format,
  required bool includeImages,
  required bool includeVideos,
  bool includeRecordings = false,
  List<NoteRecording> recordings = const [],
  BackupObsidianRegistry? obsidianRegistry,
}) =>
    Isolate.run(
      () => BackupArchiveService(
        imagesDirectoryProvider: () async => images,
        recordingsDirectoryProvider: () async => recordingsDirectory,
      ).buildArchiveToFile(
        target: target,
        notes: notes,
        format: format,
        includeImages: includeImages,
        includeVideos: includeVideos,
        includeRecordings: includeRecordings,
        recordings: recordings,
        obsidianRegistry: obsidianRegistry,
        markdownExporter: DatabaseService().exportNoteToMarkdown,
      ),
    );

class _LocalBackupRestoreScreenState extends State<LocalBackupRestoreScreen>
    with SingleTickerProviderStateMixin {
  late TabController _tabController;
  final _encryptionService = BackupEncryptionService();
  bool _isExporting = false;
  bool _isImporting = false;
  String? _lastBackupTime;
  int _notesCount = 0;
  double _backupSize = 0;
  final List<String> _exportFormats = ['JSON', 'Markdown', 'TXT', 'HTML'];
  String _selectedExportFormat = 'JSON';
  bool _includeImages = true;
  bool _includeVideos = true;
  bool _includeRecordings = true;
  bool _includeTags = true;
  bool _encryptBackup = false;
  final TextEditingController _passwordController = TextEditingController();
  final TextEditingController _confirmPasswordController =
      TextEditingController();
  final DatabaseService _databaseService = DatabaseService();
  final BackupArchiveService _backupArchiveService = BackupArchiveService();
  late final SqliteObsidianSourceRegistry _obsidianRegistry =
      SqliteObsidianSourceRegistry(database: _databaseService);
  final PreferencesService _preferencesService = PreferencesService();
  List<Map<String, dynamic>> _importHistory = [];

  // 重复笔记检测（数据维护页）
  bool _isScanningDuplicates = false;
  bool _hasScannedDuplicates = false;
  bool _matchContentOnly = false;
  int _duplicateRemovable = 0;
  int _duplicateGroupCount = 0;

  // 附件本地化

  // 未引用附件清理
  bool _isScanningOrphans = false;
  OrphanAttachmentReport? _orphanReport;

  // 导入选项
  bool _overwriteExisting = false;
  bool _importAsNew = false;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 3, vsync: this);
    _loadBackupInfo();
    _loadImportHistory();
  }

  @override
  void dispose() {
    _tabController.dispose();
    _passwordController.dispose();
    _confirmPasswordController.dispose();
    super.dispose();
  }

  // 加载导入历史
  Future<void> _loadImportHistory() async {
    final history = await _preferencesService.getImportHistory();
    if (mounted) {
      setState(() {
        _importHistory = history;
      });
    }
  }

  // 加载备份信息
  Future<void> _loadBackupInfo() async {
    try {
      // 获取上次备份时间
      final lastBackup = await _preferencesService.getLastBackupTime();
      if (!mounted) {
        return;
      }
      final l10n = AppLocalizationsSimple.of(context);
      var lastBackupStr = l10n?.neverBackedUp ?? '从未备份';
      if (lastBackup != null) {
        final now = DateTime.now();
        final diff = now.difference(lastBackup);

        // minutesAgo / hoursAgo / daysAgo 是带参数的方法，
        // 直接拼进字符串会打印成 "Closure: (int) => String"
        if (diff.inMinutes < 1) {
          lastBackupStr = l10n?.justNow ?? '刚刚';
        } else if (diff.inMinutes < 60) {
          lastBackupStr =
              l10n?.minutesAgo(diff.inMinutes) ?? '${diff.inMinutes} 分钟前';
        } else if (diff.inHours < 24) {
          lastBackupStr = l10n?.hoursAgo(diff.inHours) ?? '${diff.inHours} 小时前';
        } else if (diff.inDays < 30) {
          lastBackupStr = l10n?.daysAgo(diff.inDays) ?? '${diff.inDays} 天前';
        } else {
          final formatter = DateFormat('yyyy-MM-dd HH:mm');
          lastBackupStr = formatter.format(lastBackup);
        }
      }

      // 获取笔记数量
      final count = await _databaseService.getNotesCount();

      // 获取数据库大小
      final size = await _databaseService.getDatabaseSize();
      final sizeInMB = size / (1024 * 1024);

      if (mounted) {
        setState(() {
          _lastBackupTime = lastBackupStr;
          _notesCount = count;
          _backupSize = sizeInMB;
        });
      }
    } on Object catch (e) {
      debugPrint('加载备份信息失败: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizationsSimple.of(context);
    final accent = SettingsPalette.accent(context);

    return SettingsScaffold(
      title: '本地备份/恢复',
      // 三页共用一条 TabBar，内容区自己按标签页滚动。
      scrollable: false,
      padding: EdgeInsets.zero,
      children: [
        TabBar(
          controller: _tabController,
          labelColor: accent,
          unselectedLabelColor: SettingsPalette.subtitle(context),
          indicatorColor: accent,
          dividerColor: SettingsPalette.divider(context),
          tabs: [
            Tab(text: l10n?.exportTab ?? '导出备份'),
            Tab(text: l10n?.importTab ?? '导入恢复'),
            const Tab(text: '数据维护'),
          ],
        ),
        Expanded(
          child: TabBarView(
            controller: _tabController,
            children: [
              // 导出备份标签页
              _buildExportTab(),

              // 导入恢复标签页
              _buildImportTab(),

              // 数据维护标签页
              _buildMaintenanceTab(),
            ],
          ),
        ),
      ],
    );
  }

  // 构建数据维护标签页
  Widget _buildMaintenanceTab() => ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
        children: [
          // 合并重复、清理孤儿都是纯本地维护，不需要服务器地址。
          // 旧版这里还有「图片离线缓存」卡片，靠 Memos 地址 + 令牌拉附件；
          // 账号退役后该能力随 MI-03B 的导入附件持久化一起重做。
          _buildDuplicateCard(),
          _buildOrphanCard(),
        ],
      );

  /// 扫描/清理孤儿只用本地文件系统，服务器参数留空（已无账号可下载）。
  AttachmentMaintenanceService get _maintenanceService =>
      AttachmentMaintenanceService(baseUrl: '');

  // 扫描未被引用的本地图片
  Future<void> _scanOrphans() async {
    setState(() {
      _isScanningOrphans = true;
    });
    try {
      final notes = await _databaseService.getNotes();
      final report = await _maintenanceService.scanOrphans(notes);
      if (!mounted) {
        return;
      }
      setState(() {
        _orphanReport = report;
      });
    } on Object catch (e) {
      if (mounted) {
        SnackBarUtils.showError(context, '扫描失败: $e');
      }
    } finally {
      if (mounted) {
        setState(() {
          _isScanningOrphans = false;
        });
      }
    }
  }

  Future<void> _confirmDeleteOrphans() async {
    final report = _orphanReport;
    if (report == null || report.isEmpty) {
      return;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: const Text('删除未引用附件'),
        content: Text(
          '将删除 ${report.fileNames.length} 个没有被任何笔记引用的图片文件，'
          '释放约 ${report.totalMB.toStringAsFixed(1)} MB。\n\n'
          '这个操作不可撤销。如果还没做「附件本地化」，请先做完再清理。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) {
      return;
    }

    try {
      final notes = await _databaseService.getNotes();
      final deleted = await _maintenanceService.deleteOrphans(notes);
      if (!mounted) {
        return;
      }
      SnackBarUtils.showSuccess(context, '已删除 $deleted 个未引用文件');
      await _scanOrphans();
    } on Object catch (e) {
      if (mounted) {
        SnackBarUtils.showError(context, '删除失败: $e');
      }
    }
  }

  // 检测重复笔记，只统计不写库
  Future<void> _scanDuplicates() async {
    final provider = Provider.of<AppProvider>(context, listen: false);
    setState(() {
      _isScanningDuplicates = true;
    });
    try {
      final preview = await provider.previewDuplicateNotes(
        matchContentOnly: _matchContentOnly,
      );
      if (!mounted) {
        return;
      }
      setState(() {
        _duplicateGroupCount = preview.groupCount;
        _duplicateRemovable = preview.result.removedIds.length;
        _hasScannedDuplicates = true;
      });
    } on Object catch (e) {
      if (mounted) {
        SnackBarUtils.showError(context, '检测失败: $e');
      }
    } finally {
      if (mounted) {
        setState(() {
          _isScanningDuplicates = false;
        });
      }
    }
  }

  Future<void> _confirmAndMergeDuplicates() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
        title: const Text('合并重复笔记'),
        content: Text(
          '将删除 $_duplicateRemovable 条重复副本，每组保留创建时间最早的那条，'
          '标签 / 置顶 / 引用取并集，时间沿用保留条。\n\n'
          '这个操作不可撤销，建议先导出一份备份。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('确定合并'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) {
      return;
    }

    final provider = Provider.of<AppProvider>(context, listen: false);
    try {
      final report = await provider.mergeDuplicateNotes(
        matchContentOnly: _matchContentOnly,
      );
      if (!mounted) {
        return;
      }
      setState(() {
        _duplicateRemovable = 0;
        _duplicateGroupCount = 0;
        _hasScannedDuplicates = true;
      });
      await _loadBackupInfo();
      if (!mounted) {
        return;
      }
      SnackBarUtils.showSuccess(
        context,
        '已合并 ${report.removed} 条重复笔记',
      );
    } on Object catch (e) {
      if (mounted) {
        SnackBarUtils.showError(context, '合并失败: $e');
      }
    }
  }

  // 未引用附件清理
  Widget _buildOrphanCard() {
    final report = _orphanReport;
    return SettingsSection(
      title: '清理未引用附件',
      divided: false,
      children: [
        const SettingsInfo(
          '本机 images 目录里存在没有被任何笔记引用的图片（编辑或恢复留下的残留）。'
          '这里把它们找出来并删除，释放存储空间。',
        ),
        if (report != null)
          SettingsInfo(
            report.isEmpty
                ? '没有发现未引用的附件'
                : '发现 ${report.fileNames.length} 个未引用文件，'
                    '共 ${report.totalMB.toStringAsFixed(1)} MB',
            danger: !report.isEmpty,
          ),
        Padding(
          padding: const EdgeInsets.only(top: 14, left: 4, right: 4),
          child: Row(
            children: [
              Expanded(
                child: SettingsSecondaryButton(
                  label: _isScanningOrphans ? '扫描中…' : '扫描',
                  glyph: SettingsGlyph.refresh,
                  busy: _isScanningOrphans,
                  onPressed: _isScanningOrphans ? null : _scanOrphans,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: SettingsSecondaryButton(
                  label: '清理',
                  glyph: SettingsGlyph.trash,
                  danger: true,
                  onPressed:
                      (_isScanningOrphans || report == null || report.isEmpty)
                          ? null
                          : _confirmDeleteOrphans,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  // 重复笔记清理
  Widget _buildDuplicateCard() => SettingsSection(
        title: '清理重复笔记',
        divided: false,
        children: [
          const SettingsInfo(
            '同时开启多个同步通道时，同一条笔记可能被存成两份。'
            '判定规则：正文完全一致、创建时间相差 5 分钟以内视为同一条，'
            '保留最早的那条，标签 / 置顶 / 引用取并集。',
          ),
          SettingsSwitchRow(
            glyph: SettingsGlyph.filter,
            title: '忽略创建时间差',
            subtitle: '只按正文逐字相同判定。用于清理「同一篇被导入两次」的残留 —— '
                '这类副本的创建时间可能相隔好几天，默认规则会放过它们。',
            value: _matchContentOnly,
            onChanged: _isScanningDuplicates
                ? null
                : (value) {
                    // 规则变了，必须重新检测，不能拿旧结果去合并
                    setState(() {
                      _matchContentOnly = value;
                      _hasScannedDuplicates = false;
                      _duplicateRemovable = 0;
                      _duplicateGroupCount = 0;
                    });
                  },
          ),
          if (_hasScannedDuplicates)
            SettingsInfo(
              _duplicateRemovable > 0
                  ? '检测到 $_duplicateGroupCount 组重复，可合并 $_duplicateRemovable 条'
                  : '没有发现可自动合并的重复笔记',
              danger: _duplicateRemovable > 0,
            ),
          Padding(
            padding: const EdgeInsets.only(top: 14, left: 4, right: 4),
            child: Row(
              children: [
                Expanded(
                  child: SettingsSecondaryButton(
                    label: _isScanningDuplicates ? '检测中…' : '检测重复',
                    glyph: SettingsGlyph.refresh,
                    busy: _isScanningDuplicates,
                    onPressed: _isScanningDuplicates ? null : _scanDuplicates,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: SettingsSecondaryButton(
                    label: '合并',
                    glyph: SettingsGlyph.check,
                    danger: true,
                    onPressed:
                        (_isScanningDuplicates || _duplicateRemovable == 0)
                            ? null
                            : _confirmAndMergeDuplicates,
                  ),
                ),
              ],
            ),
          ),
        ],
      );

  // 构建导出标签页
  Widget _buildExportTab() => ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
        children: [
          // 备份信息
          _buildInfoCard(),

          // 导出选项
          _buildExportOptionsCard(),

          // 加密选项
          _buildEncryptionCard(),

          const SizedBox(height: 22),

          // 导出按钮
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: _buildExportButton(),
          ),
        ],
      );

  // 构建导入标签页
  Widget _buildImportTab() => ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
        children: [
          // 导入说明
          _buildImportInfoCard(),

          // 导入选项
          _buildImportOptionsCard(),

          // 导入历史
          _buildImportHistoryCard(),

          const SizedBox(height: 24),

          // 导入按钮
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4),
            child: _buildImportButton(),
          ),
        ],
      );

  // 备份信息
  Widget _buildInfoCard() {
    final l10n = AppLocalizationsSimple.of(context);
    return SettingsSection(
      title: l10n?.backupInfoTitle ?? '备份信息',
      children: [
        SettingsRow(
          glyph: SettingsGlyph.clock,
          title: l10n?.lastBackupTime ?? '上次备份',
          value: _lastBackupTime ?? (l10n?.neverBackedUp ?? '从未备份'),
        ),
        SettingsRow(
          glyph: SettingsGlyph.draft,
          title: l10n?.notesCount ?? '笔记数量',
          value: '$_notesCount ${l10n?.notesItem ?? '条笔记'}',
        ),
        SettingsRow(
          glyph: SettingsGlyph.gauge,
          title: l10n?.backupSizeLabel ?? '备份大小',
          value: '${_backupSize.toStringAsFixed(1)} MB',
        ),
      ],
    );
  }

  // 导出选项
  Widget _buildExportOptionsCard() {
    final l10n = AppLocalizationsSimple.of(context);
    final colors = Theme.of(context).colorScheme;
    final accent = SettingsPalette.accent(context);
    return SettingsSection(
      title: l10n?.exportOptionsTitle ?? '导出选项',
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 6, bottom: 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // 导出格式选择
              Row(
                children: [
                  SettingsIcon(
                    SettingsGlyph.typeface,
                    color: SettingsPalette.icon(context),
                  ),
                  const SizedBox(width: SettingsMetrics.iconGap),
                  Expanded(
                    child: Text(
                      l10n?.exportFormatLabel ?? '导出格式',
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
              const SizedBox(height: 10),
              Padding(
                padding: const EdgeInsets.only(
                  left: SettingsMetrics.iconSize + SettingsMetrics.iconGap,
                ),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: _exportFormats.map((format) {
                    final isSelected = _selectedExportFormat == format;
                    return ChoiceChip(
                      label: Text(format),
                      selected: isSelected,
                      onSelected: (selected) {
                        if (selected) {
                          setState(() {
                            _selectedExportFormat = format;
                          });
                        }
                      },
                      showCheckmark: false,
                      backgroundColor: Colors.transparent,
                      selectedColor: accent.withValues(alpha: 0.14),
                      surfaceTintColor: Colors.transparent,
                      side: BorderSide(
                        color: isSelected
                            ? accent.withValues(alpha: 0.5)
                            : colors.onSurface.withValues(alpha: 0.14),
                      ),
                      labelStyle: TextStyle(
                        // 未选中态不能用写死的黑色：暗夜模式下的暗底 chip 会看不清
                        fontSize: 13.5,
                        color: isSelected
                            ? accent
                            : colors.onSurface.withValues(alpha: 0.72),
                        fontWeight:
                            isSelected ? FontWeight.w600 : FontWeight.w400,
                      ),
                    );
                  }).toList(),
                ),
              ),
            ],
          ),
        ),
        // 包含图片选项
        SettingsSwitchRow(
          glyph: SettingsGlyph.image,
          title: l10n?.includeImagesLabel ?? '包含图片',
          subtitle: l10n?.includeImagesDescription ?? '将笔记中的图片一同导出',
          value: _includeImages,
          onChanged: (value) {
            setState(() {
              _includeImages = value;
            });
          },
        ),
        // 包含视频选项
        SettingsSwitchRow(
          glyph: SettingsGlyph.video,
          title: l10n?.includeVideosLabel ?? '包含视频',
          subtitle: l10n?.includeVideosDescription ??
              '视频也一并打包；备份包会明显变大，单段超过 200MB 会跳过',
          value: _includeVideos,
          onChanged: (value) {
            setState(() {
              _includeVideos = value;
            });
          },
        ),
        // 包含录音选项（方案 6.3：完整本地 ZIP 默认包含保留的录音）
        SettingsSwitchRow(
          glyph: SettingsGlyph.mic,
          title: l10n?.includeRecordingsLabel ?? '包含录音',
          subtitle: l10n?.includeRecordingsDescription ??
              '把笔记里的录音一并打包；纯文字/Markdown 导出不含音频，请用完整 ZIP',
          value: _includeRecordings,
          onChanged: (value) {
            setState(() {
              _includeRecordings = value;
            });
          },
        ),
        // 包含标签选项
        SettingsSwitchRow(
          glyph: SettingsGlyph.tag,
          title: l10n?.includeTagsLabel ?? '包含标签',
          subtitle: l10n?.includeTagsDescription ?? '保留笔记的标签信息',
          value: _includeTags,
          onChanged: (value) {
            setState(() {
              _includeTags = value;
            });
          },
        ),
      ],
    );
  }

  // 加密选项
  Widget _buildEncryptionCard() {
    final l10n = AppLocalizationsSimple.of(context);
    return SettingsSection(
      title: l10n?.encryptionOptionsTitle ?? '加密选项',
      children: [
        // 加密备份选项
        SettingsSwitchRow(
          glyph: SettingsGlyph.lock,
          title: l10n?.encryptBackupLabel ?? '加密备份',
          subtitle: l10n?.encryptBackupDescription ?? '使用密码保护您的备份文件',
          value: _encryptBackup,
          onChanged: (value) {
            setState(() {
              _encryptBackup = value;
            });
          },
        ),
        if (_encryptBackup)
          Padding(
            padding: const EdgeInsets.only(top: 14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // 密码输入框
                SettingsField(
                  label: l10n?.setPassword ?? '设置密码',
                  controller: _passwordController,
                  obscure: true,
                  prefixGlyph: SettingsGlyph.lock,
                ),
                // 确认密码输入框
                SettingsField(
                  label: l10n?.confirmPassword ?? '确认密码',
                  controller: _confirmPasswordController,
                  obscure: true,
                  prefixGlyph: SettingsGlyph.lock,
                ),
                const SizedBox(height: 2),
                // 密码提示
                SettingsInfo(
                  l10n?.rememberPasswordWarning ?? '请记住您的密码，如果忘记将无法恢复备份数据',
                  danger: true,
                ),
                // 加密 + 视频是最容易吃满内存的组合，提前说清楚
                if (_includeVideos) ...[
                  const SizedBox(height: 4),
                  SettingsInfo(
                    l10n?.encryptVideosWarning ??
                        '加密会把整个备份包再转一次 Base64，视频较大时容易失败；'
                            '大视频建议改用 WebDAV 备份',
                    danger: true,
                  ),
                ],
              ],
            ),
          ),
      ],
    );
  }

  // 导出按钮
  Widget _buildExportButton() {
    final l10n = AppLocalizationsSimple.of(context);
    return SettingsPrimaryButton(
      label: _isExporting
          ? (l10n?.exporting ?? '导出中...')
          : (l10n?.startExportButton ?? '导出备份'),
      glyph: SettingsGlyph.arrowUp,
      busy: _isExporting,
      onPressed: _isExporting ? null : _exportData,
    );
  }

  // 导入说明
  Widget _buildImportInfoCard() {
    final l10n = AppLocalizationsSimple.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SettingsSection(
          title: l10n?.importDescription ?? '导入说明',
          children: [
            SettingsInfo(
              l10n?.supportedFormatsDescription ?? '支持导入以下格式的备份文件：',
            ),
            _buildSupportedFormatItem(
              'JSON',
              l10n?.jsonBackupDescription ?? '标准备份格式，原始 ID 一并保留',
            ),
            _buildSupportedFormatItem(
              'ZIP',
              l10n?.zipBackupDescription ?? '四种格式的导出都是 ZIP 包，正文和图片在一起',
            ),
            _buildSupportedFormatItem(
              'Markdown',
              l10n?.markdownBatchImport ?? '支持批量导入Markdown文件',
            ),
            _buildSupportedFormatItem(
              'TXT',
              l10n?.txtImportDescription ?? '纯文本文件将作为单独笔记导入',
            ),
          ],
        ),
        SettingsInfo(
          l10n?.importWarning ?? '导入操作可能会影响现有数据，建议先备份当前数据',
          danger: true,
        ),
      ],
    );
  }

  // 导入选项
  Widget _buildImportOptionsCard() {
    final l10n = AppLocalizationsSimple.of(context);
    return SettingsSection(
      title: l10n?.importOptions ?? '导入选项',
      children: [
        // 覆盖现有笔记选项
        SettingsSwitchRow(
          glyph: SettingsGlyph.refresh,
          title: l10n?.overwriteExistingNotes ?? '覆盖现有笔记',
          subtitle: l10n?.overwriteDescription ?? '如果导入的笔记与现有笔记ID相同，则覆盖现有笔记',
          value: _overwriteExisting,
          onChanged: (value) {
            setState(() {
              _overwriteExisting = value;
              if (value) {
                _importAsNew = false;
              }
            });
          },
        ),
        // 作为新笔记导入选项
        SettingsSwitchRow(
          glyph: SettingsGlyph.plus,
          title: l10n?.importAsNewNotes ?? '作为新笔记导入',
          subtitle: l10n?.importAsNewDescription ?? '所有导入的笔记将作为新笔记添加，不会影响现有笔记',
          value: _importAsNew,
          onChanged: (value) {
            setState(() {
              _importAsNew = value;
              if (value) {
                _overwriteExisting = false;
              }
            });
          },
        ),
      ],
    );
  }

  // 导入历史
  Widget _buildImportHistoryCard() {
    final l10n = AppLocalizationsSimple.of(context);
    return SettingsSection(
      title: l10n?.importHistory ?? '导入历史',
      children: [
        if (_importHistory.isEmpty)
          SettingsRow(
            glyph: SettingsGlyph.history,
            title: l10n?.noImportHistory ?? '暂无导入历史记录',
            showChevron: false,
          )
        else ...[
          // A-11：最多展示 20 条历史，直接排 Column（不再用嵌套 shrinkWrap 列表）
          ..._importHistory.take(20).map(_buildHistoryTile),
          SettingsRow(
            glyph: SettingsGlyph.refresh,
            title: l10n?.refreshImportHistory ?? '刷新导入历史',
            onTap: _loadImportHistory,
            showChevron: false,
          ),
        ],
      ],
    );
  }

  // 单条导入历史（A-11：从 ListView.builder 的 itemBuilder 抽出，供 Column 复用）
  Widget _buildHistoryTile(Map<String, dynamic> history) {
    final importDate = DateTime.parse(history['date'] as String);
    final formattedDate = DateFormat('yyyy-MM-dd HH:mm').format(importDate);
    final format = history['format'] as String? ??
        (AppLocalizationsSimple.of(context)?.unknown ?? '未知');

    return SettingsRow(
      glyph: _formatGlyph(format),
      title: history['source'] as String,
      subtitle: '$formattedDate · 导入 ${history['count']} 条笔记 · $format',
    );
  }

  // 导入按钮
  Widget _buildImportButton() {
    final l10n = AppLocalizationsSimple.of(context);
    return SettingsPrimaryButton(
      label: _isImporting
          ? (l10n?.importing ?? '导入中...')
          : (l10n?.selectImportMethod ?? '选择导入方式'),
      glyph: SettingsGlyph.arrowDown,
      busy: _isImporting,
      onPressed: _isImporting ? null : _showImportOptions,
    );
  }

  // 支持的格式项
  Widget _buildSupportedFormatItem(String format, String description) =>
      SettingsRow(
        glyph: _formatGlyph(format),
        title: format,
        subtitle: description,
      );

  SettingsGlyph _formatGlyph(String format) {
    switch (format.toLowerCase()) {
      case 'json':
        return SettingsGlyph.code;
      case 'zip':
        return SettingsGlyph.folder;
      case 'markdown':
        return SettingsGlyph.draft;
      case 'txt':
        return SettingsGlyph.editNote;
      case 'html':
        return SettingsGlyph.book;
      default:
        return SettingsGlyph.book;
    }
  }

  Future<BackupObsidianRegistry> _loadObsidianBackupRegistry() async {
    final sources = await _obsidianRegistry.list();
    final bindings = <ObsidianImportBinding>[];
    for (final source in sources) {
      bindings.addAll(
        await _obsidianRegistry.bindingsForSource(source.sourceId),
      );
    }
    return BackupObsidianRegistry(sources: sources, bindings: bindings);
  }

  // 导出数据
  Future<void> _exportData() async {
    if (_encryptBackup) {
      final password = _passwordController.text;
      final confirmPassword = _confirmPasswordController.text;

      if (password.isEmpty) {
        _showErrorDialog(
          AppLocalizationsSimple.of(context)?.pleaseEnterPassword ?? '请输入密码',
        );
        return;
      }

      if (password != confirmPassword) {
        _showErrorDialog(
          AppLocalizationsSimple.of(context)?.passwordMismatch ?? '两次输入的密码不一致',
        );
        return;
      }
    }

    setState(() {
      _isExporting = true;
    });

    Directory? exportDirectory;
    try {
      // 生成备份文件名
      final now = DateTime.now();
      final formatter = DateFormat('yyyyMMdd_HHmmss');
      var fileName = 'momingbiji_backup_${formatter.format(now)}.zip';

      final sourceNotes = await _databaseService.getNotes();
      final exportNotes = _includeTags
          ? sourceNotes
          : sourceNotes.map((note) => note.copyWith(tags: const [])).toList();

      // 所有格式统一打包成 ZIP：图片随包一起走，换设备或服务器失效也不丢
      final temp = await getTemporaryDirectory();
      exportDirectory = await temp.createTemp('inkpaper_export_');
      var backupFile = File('${exportDirectory.path}/$fileName');
      final notesCount = exportNotes.length;
      var missingImages = 0;
      var missingVideos = 0;
      var skippedVideos = 0;
      final exportFormat =
          BackupContentFormat.fromLabel(_selectedExportFormat) ??
              BackupContentFormat.json;
      final obsidianRegistry = exportFormat == BackupContentFormat.json
          ? await _loadObsidianBackupRegistry()
          : null;

      try {
        final docs = await getApplicationDocumentsDirectory();
        // 录音一律走 note_recordings 关联表读；已删除的录音不在表里，天然不进包
        final recordings = _includeRecordings
            ? await NoteRecordingRepository().listAll()
            : const <NoteRecording>[];
        final built = await _buildBackupOnDisk(
          target: backupFile,
          images: Directory('${docs.path}/images'),
          recordingsDirectory: Directory('${docs.path}/recordings'),
          notes: exportNotes,
          format: exportFormat,
          includeImages: _includeImages,
          includeVideos: _includeVideos,
          includeRecordings: _includeRecordings,
          recordings: recordings,
          obsidianRegistry: obsidianRegistry,
        );
        missingImages = built.missingImageCount;
        missingVideos = built.missingVideoCount;
        skippedVideos = built.skippedVideoCount;
      } on Object catch (e) {
        throw Exception('生成备份文件失败: $e');
      }

      if (_encryptBackup) {
        final encrypted = await _encryptionService.encryptToBytes(
          await backupFile.readAsBytes(),
          _passwordController.text,
          originalFormat: 'ZIP',
        );
        fileName = '$fileName.enc';
        backupFile = await File('${exportDirectory.path}/$fileName')
            .writeAsBytes(encrypted);
      }

      // 显示导出选项对话框
      final exportChoice = await _showExportChoiceDialog();
      if (exportChoice == null) {
        return; // 用户取消
      }

      if (exportChoice == 'local') {
        // 保存到本地
        if (!await _saveFileWithPlatformPicker(fileName, backupFile)) {
          return;
        }
      } else if (exportChoice == 'share') {
        // 分享文件
        await _shareToFilesApp(fileName, backupFile);
      }

      // 保存导出历史记录
      await _preferencesService.saveExportHistory(
        fileName,
        notesCount,
        _selectedExportFormat,
      );

      // 更新上次备份时间
      await _preferencesService.saveLastBackupTime();

      // 重新加载备份信息
      await _loadBackupInfo();

      if (mounted) {
        final warnings = <String>[
          if (missingImages > 0 || missingVideos > 0)
            '有 ${[
              if (missingImages > 0) '$missingImages 张图片',
              if (missingVideos > 0) '$missingVideos 段视频',
            ].join('、')}没有可打包的本地文件，已跳过',
          if (skippedVideos > 0)
            '有 $skippedVideos 段视频超过备份包体积上限（单段 150MB / 合计 200MB）未打包，这类大文件建议用 WebDAV 备份',
        ];
        if (warnings.isNotEmpty) {
          SnackBarUtils.showWarning(
            context,
            warnings.join('\n'),
            duration: const Duration(seconds: 5),
          );
        }
      }
    } on Object catch (e) {
      _showErrorDialog('导出失败: $e');
    } finally {
      if (exportDirectory != null) {
        try {
          await exportDirectory.delete(recursive: true);
        } on FileSystemException catch (error) {
          debugPrint('清理临时备份失败: ${error.message}');
        }
      }
      if (mounted) {
        setState(() {
          _isExporting = false;
        });
      }
    }
  }

  /// 加密备份解包：信封交给 [BackupEncryptionService]，密码仍在这里问。
  Future<_DecodedBackupContent> _decryptContentIfNeededBytes(
    Uint8List inputBytes,
  ) async {
    if (!_encryptionService.looksEncrypted(inputBytes)) {
      return _DecodedBackupContent(
        bytes: inputBytes,
        originalFormat: null,
        encrypted: false,
      );
    }

    final password = await _askBackupPassword();
    if (password == null || password.isEmpty) {
      throw Exception('已取消导入加密备份');
    }

    final payload = await _encryptionService.decrypt(inputBytes, password);
    return _DecodedBackupContent(
      bytes: payload.bytes,
      originalFormat: payload.originalFormat,
      encrypted: true,
    );
  }

  Future<String?> _askBackupPassword() async {
    final controller = TextEditingController();
    try {
      return await showDialog<String>(
        context: context,
        barrierDismissible: false,
        builder: (dialogContext) => AlertDialog(
          title: Text(
            AppLocalizationsSimple.of(context)?.enterBackupPassword ?? '输入备份密码',
          ),
          content: TextField(
            controller: controller,
            obscureText: true,
            autofocus: true,
            decoration: InputDecoration(
              labelText:
                  AppLocalizationsSimple.of(context)?.backupPassword ?? '备份密码',
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: Text(AppLocalizationsSimple.of(context)?.cancel ?? '取消'),
            ),
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(controller.text),
              child: Text(AppLocalizationsSimple.of(context)?.confirm ?? '确定'),
            ),
          ],
        ),
      );
    } finally {
      controller.dispose();
    }
  }

  // 显示导入选项
  void _showImportOptions() {
    showModalBottomSheet(
      context: context,
      backgroundColor: Theme.of(context).colorScheme.surface,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (context) {
        final l10n = AppLocalizationsSimple.of(context);
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 18, 16, 16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  '选择导入方式',
                  style: TextStyle(
                    fontSize: 15.5,
                    fontWeight: FontWeight.w600,
                    color: Theme.of(context).colorScheme.onSurface,
                  ),
                ),
                const SizedBox(height: 6),
                SettingsRow(
                  glyph: SettingsGlyph.draft,
                  title: l10n?.importFromLocalFile ?? '从本地文件导入',
                  subtitle: l10n?.selectBackupFile ?? '选择设备上的备份文件',
                  onTap: () {
                    Navigator.pop(context);
                    _importFromLocalFile();
                  },
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  // 从本地文件导入
  Future<void> _importFromLocalFile() async {
    setState(() {
      _isImporting = true;
    });

    try {
      // 仅取文件路径。Android 文件选择器加载字节时会分配整个备份的内存。
      final result = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['json', 'md', 'txt', 'zip', 'markdown', 'enc'],
      );

      if (result == null || result.files.isEmpty) {
        setState(() {
          _isImporting = false;
        });
        return;
      }

      final pickedFile = result.files.first;
      final fileName = pickedFile.name.toLowerCase();
      final filePath = pickedFile.path;
      final file = filePath == null ? null : File(filePath);
      final pickedBytes = pickedFile.bytes;
      if (file == null && pickedBytes == null) {
        throw Exception('文件不存在');
      }

      final isZipFile = fileName.endsWith('.zip');
      final decodedContent = isZipFile
          ? null
          : await _decryptContentIfNeededBytes(
              pickedBytes ?? await file!.readAsBytes(),
            );
      final originalFormat = decodedContent?.originalFormat?.toUpperCase();

      var importedCount = 0;
      var restoredImages = 0;
      var restoredVideos = 0;
      var format = 'JSON';
      var discardedRestoredCount = 0;

      if (isZipFile || originalFormat == 'ZIP') {
        final decodedArchive = isZipFile && file != null
            ? await _backupArchiveService.decodeArchiveFile(file)
            : await _backupArchiveService.decodeArchive(
                decodedContent?.bytes ?? pickedBytes!,
              );
        format = decodedArchive.format.label;
        final int imported;
        try {
          imported = await _importDecodedArchive(decodedArchive);
        } on Object {
          // 笔记没写进去，本次解出来的图片/视频没有任何引用
          await _backupArchiveService.discardRestoredResources(decodedArchive);
          rethrow;
        }
        importedCount = imported;
        // 一条都没落库时同样整批清掉，别在图片目录里留一堆没人引用的副本
        discardedRestoredCount = await _backupArchiveService.finalizeRestore(
          decodedArchive,
          importedCount: imported,
        );
        if (discardedRestoredCount == 0) {
          restoredImages = decodedArchive.restoredImageCount;
          restoredVideos = decodedArchive.restoredVideoCount;
        }
        if (imported > 0 && decodedArchive.restoredRecordings.isNotEmpty) {
          await RecordingBackupRestoreService().bindRestored(
            restored: decodedArchive.restoredRecordings,
            idMap: _databaseService.lastImportIdMap,
          );
        }
        final obsidianRegistry = decodedArchive.obsidianRegistry;
        if (obsidianRegistry != null) {
          await _obsidianRegistry.restoreBackup(
            sources: obsidianRegistry.sources,
            bindings: obsidianRegistry.bindings,
            asNewNotes: _importAsNew,
          );
        }
      } else if (originalFormat == 'JSON' ||
          (originalFormat == null && fileName.endsWith('.json'))) {
        // 导入JSON格式
        format = 'JSON';
        importedCount = await _databaseService.importNotesFromJson(
          decodedContent!.text,
          overwriteExisting: _overwriteExisting,
          asNewNotes: _importAsNew,
        );
      } else if (originalFormat == 'MARKDOWN' ||
          (originalFormat == null &&
              (fileName.endsWith('.md') || fileName.endsWith('.markdown')))) {
        // 导入Markdown格式
        format = 'Markdown';
        importedCount = await _databaseService.importNotesFromMarkdown(
          [fileName],
          [decodedContent!.text],
          overwriteExisting: _overwriteExisting,
          asNewNotes: _importAsNew,
        );
      } else if (originalFormat == 'TXT' ||
          (originalFormat == null && fileName.endsWith('.txt'))) {
        // 导入TXT格式
        format = 'TXT';
        importedCount = await _databaseService.importNotesFromText(
          [fileName],
          [decodedContent!.text],
          overwriteExisting: _overwriteExisting,
          asNewNotes: _importAsNew,
        );
      } else if ((decodedContent?.encrypted ?? false) &&
          originalFormat == 'HTML') {
        throw Exception('HTML备份仅用于阅读，不能恢复为笔记');
      } else {
        // 不支持的格式
        throw Exception('不支持的文件格式');
      }

      // 保存导入历史
      await _preferencesService.saveImportHistory(
        fileName,
        importedCount,
        format,
      );

      // 重新加载导入历史
      await _loadImportHistory();
      if (mounted) {
        // 导入的是「增量」：只把用户已经浏览到的那一段重读一遍，
        // 不动分页边界，否则下一次滚动会把已加载的笔记再追加一遍
        await Provider.of<AppProvider>(context, listen: false)
            .refreshLoadedNotesWindow();
      }

      // 显示导入成功对话框
      if (mounted) {
        if (importedCount > 0) {
          _showImportSuccessDialog(importedCount);
        } else {
          SnackBarUtils.showInfo(context, '没有笔记被导入');
        }
        if (discardedRestoredCount > 0) {
          SnackBarUtils.showInfo(
            context,
            '已清理本次还原的 $discardedRestoredCount 个文件',
          );
        } else if (restoredImages > 0 || restoredVideos > 0) {
          final parts = <String>[
            if (restoredImages > 0) '$restoredImages 张图片',
            if (restoredVideos > 0) '$restoredVideos 段视频',
          ];
          SnackBarUtils.showInfo(context, '同时恢复了 ${parts.join('、')}');
        }
      }
    } on Object catch (e) {
      _showErrorDialog('导入失败: $e');
    } finally {
      if (mounted) {
        setState(() {
          _isImporting = false;
        });
      }
    }
  }

  Future<int> _importDecodedArchive(DecodedBackupArchive decoded) async {
    switch (decoded.format) {
      case BackupContentFormat.json:
        return _databaseService.importNotesFromJson(
          decoded.entries.first.content,
          overwriteExisting: _overwriteExisting,
          asNewNotes: _importAsNew,
        );
      case BackupContentFormat.markdown:
        return _databaseService.importNotesFromMarkdown(
          decoded.entries.map((entry) => entry.name).toList(),
          decoded.entries.map((entry) => entry.content).toList(),
          overwriteExisting: _overwriteExisting,
          asNewNotes: _importAsNew,
        );
      case BackupContentFormat.txt:
        return _databaseService.importNotesFromText(
          decoded.entries.map((entry) => entry.name).toList(),
          decoded.entries.map((entry) => entry.content).toList(),
          overwriteExisting: _overwriteExisting,
          asNewNotes: _importAsNew,
        );
      case BackupContentFormat.html:
        throw Exception('HTML 备份仅用于阅读，不能恢复为笔记');
    }
  }

  // 显示错误对话框
  void _showErrorDialog(String message) {
    final l10n = AppLocalizationsSimple.of(context);
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(l10n?.errorTitle ?? '错误'),
        content: Text(message),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(l10n?.confirm ?? '确定'),
          ),
          if (message.contains('所有文件访问权限'))
            TextButton(
              onPressed: () async {
                Navigator.pop(context);
                await openAppSettings();
              },
              child: Text(l10n?.openSettings ?? '打开设置'),
            ),
        ],
      ),
    );
  }

  // 显示导入成功对话框
  void _showImportSuccessDialog(int count) {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title:
            Text(AppLocalizationsSimple.of(context)?.importSuccess ?? '导入成功'),
        content: Text(
          '${AppLocalizationsSimple.of(context)?.dataImported ?? '成功导入'} $count ${AppLocalizationsSimple.of(context)?.itemsNote ?? '条笔记'}',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(AppLocalizationsSimple.of(context)?.confirm ?? '确定'),
          ),
        ],
      ),
    );
  }

  // 显示成功对话框
  // 显示导出选择对话框
  Future<String?> _showExportChoiceDialog() async => showDialog<String>(
        context: context,
        barrierDismissible: false,
        builder: (context) => AlertDialog(
          title: Text(
            AppLocalizationsSimple.of(context)?.selectExportMethod ?? '选择导出方式',
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                AppLocalizationsSimple.of(context)
                        ?.selectHowToSaveExportedFile ??
                    '请选择要如何保存导出的文件：',
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(AppLocalizationsSimple.of(context)?.cancel ?? '取消'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(context, 'share'),
              child: Text(
                AppLocalizationsSimple.of(context)?.shareBackupFile ?? '分享文件',
              ),
            ),
            ElevatedButton(
              onPressed: () => Navigator.pop(context, 'local'),
              style: ElevatedButton.styleFrom(
                backgroundColor: AppTheme.primaryColor,
              ),
              child: Text(
                AppLocalizationsSimple.of(context)?.saveToDevice ?? '保存到本地',
              ),
            ),
          ],
        ),
      );

  Future<bool> _saveFileWithPlatformPicker(
    String fileName,
    File backupFile,
  ) async {
    final l10n = AppLocalizationsSimple.of(context);
    final chooseSaveLocation = l10n?.chooseSaveLocation ?? '选择保存位置';
    try {
      final result = Platform.isAndroid
          ? await const MethodChannel('com.didichou.inkpaper/native_alarm')
              .invokeMethod<String>('saveBackupFile', {'path': backupFile.path})
          : await FilePicker.platform.saveFile(
              dialogTitle: chooseSaveLocation,
              fileName: fileName,
              bytes: await backupFile.readAsBytes(),
            );
      if (result == null) {
        return false;
      }
      if (mounted) {
        _showLocalSaveSuccessDialog(fileName, result);
      }
      return true;
    } on Object catch (_) {
      try {
        await _saveToAppPrivateDirectory(fileName, backupFile);
        return true;
      } on Object {
        // Fall through to share fallback.
      }

      final shouldShare = await _showSaveFailedDialog();
      if (shouldShare ?? false) {
        await _shareToFilesApp(fileName, backupFile);
        return true;
      }
      return false;
    }
  }

  // 保存到应用私有目录
  Future<void> _saveToAppPrivateDirectory(
    String fileName,
    File backupFile,
  ) async {
    final l10n = AppLocalizationsSimple.of(context);
    final fileSaveFailed = l10n?.fileSaveFailed ?? '文件保存失败';
    final saveToAppDirectoryFailed =
        l10n?.saveToAppDirectoryFailed ?? '保存到应用目录失败';
    try {
      // 获取应用文档目录
      final directory = await getApplicationDocumentsDirectory();
      final filePath = '${directory.path}/$fileName';
      final file = File(filePath);

      await backupFile.copy(filePath);

      // 验证文件保存成功
      if (!file.existsSync()) {
        throw Exception(fileSaveFailed);
      }

      // 显示Android保存替代方案对话框
      _showAndroidSaveAlternativeDialog(fileName, filePath);
    } on Object catch (e) {
      throw Exception('$saveToAppDirectoryFailed: $e');
    }
  }

  // 分享文件到系统文件应用
  Future<void> _shareToFilesApp(String fileName, File backupFile) async {
    final l10n = AppLocalizationsSimple.of(context);
    final backupShareSubject = l10n?.backupShareSubject ?? 'InkPaper 备份';
    final backupShareText =
        l10n?.backupShareText(fileName) ?? 'InkPaper 导出备份：$fileName';
    final fileSharedToSave =
        l10n?.fileSharedToSave ?? '文件已通过分享发送，您可以选择保存到文件管理器';
    final shareFailed = l10n?.shareFailed ?? '分享失败';
    try {
      await Share.shareXFiles(
        [XFile(backupFile.path)],
        subject: backupShareSubject,
        text: backupShareText,
      );

      if (mounted) {
        SnackBarUtils.showSuccess(
          context,
          fileSharedToSave,
        );
      }
    } on Object catch (e) {
      if (mounted) {
        SnackBarUtils.showError(
          context,
          '$shareFailed: $e',
        );
      }
    }
  }

  // 显示本地保存成功对话框
  void _showLocalSaveSuccessDialog(String fileName, String filePath) {
    final l10n = AppLocalizationsSimple.of(context);
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(l10n?.localSaveSuccessTitle ?? '保存成功'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(l10n?.fileSavedTo ?? '文件已成功保存到：'),
            const SizedBox(height: 8),
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: Colors.grey.shade100,
                borderRadius: BorderRadius.circular(4),
              ),
              child: Text(
                filePath,
                style: const TextStyle(
                  fontSize: 12,
                  fontFamily: 'monospace',
                ),
              ),
            ),
            const SizedBox(height: 16),
            Text(l10n?.findFileInManager ?? '您可以在文件管理器中找到该文件。'),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(l10n?.confirm ?? '确定'),
          ),
        ],
      ),
    );
  }

  // 显示Android保存替代方案对话框
  void _showAndroidSaveAlternativeDialog(String fileName, String filePath) {
    final l10n = AppLocalizationsSimple.of(context);
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(l10n?.fileSavedTitle ?? '文件已保存'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              l10n?.fileSavedToPrivateDirectory(fileName) ??
                  '文件已保存到应用私有目录：$fileName',
            ),
            const SizedBox(height: 16),
            Text(
              l10n?.androidSaveLimitHint ??
                  '由于Android系统限制，建议您通过分享将文件保存到可访问的位置。',
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(l10n?.iKnow ?? '知道了'),
          ),
          ElevatedButton(
            onPressed: () async {
              Navigator.pop(context);
              // 读取文件并分享
              try {
                final file = File(filePath);
                await _shareToFilesApp(fileName, file);
              } on Object catch (e) {
                if (context.mounted) {
                  SnackBarUtils.showError(
                    context,
                    '${AppLocalizationsSimple.of(context)?.shareFailed ?? '分享失败'}: $e',
                  );
                }
              }
            },
            style: ElevatedButton.styleFrom(
              backgroundColor: AppTheme.primaryColor,
            ),
            child: Text(l10n?.shareNow ?? '立即分享'),
          ),
        ],
      ),
    );
  }

  // 显示保存失败对话框
  Future<bool?> _showSaveFailedDialog() async => showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(
            AppLocalizationsSimple.of(context)?.localSaveFailedTitle ??
                '本地保存失败',
          ),
          content: Text(
            AppLocalizationsSimple.of(context)?.localSaveFailedMessage ??
                '无法将文件保存到本地存储。是否改用分享方式，您可以通过分享选择保存位置？',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(AppLocalizationsSimple.of(context)?.cancel ?? '取消'),
            ),
            ElevatedButton(
              onPressed: () => Navigator.pop(context, true),
              style: ElevatedButton.styleFrom(
                backgroundColor: AppTheme.primaryColor,
              ),
              child:
                  Text(AppLocalizationsSimple.of(context)?.shareSave ?? '分享保存'),
            ),
          ],
        ),
      );
}
