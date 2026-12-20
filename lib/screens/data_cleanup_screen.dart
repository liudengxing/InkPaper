import 'dart:io';

import 'package:flutter/material.dart';
import 'package:inkpaper/l10n/app_localizations_simple.dart';
import 'package:inkpaper/models/app_config_model.dart';
import 'package:inkpaper/platform/app_storage.dart';
import 'package:inkpaper/providers/app_provider.dart';
import 'package:inkpaper/screens/recently_deleted_screen.dart';
import 'package:inkpaper/screens/settings_navigation.dart';
import 'package:inkpaper/services/database_service.dart';
import 'package:inkpaper/services/preferences_service.dart';
import 'package:inkpaper/utils/attachment_maintenance.dart';
import 'package:inkpaper/utils/live_photo_utils.dart';
import 'package:inkpaper/utils/snackbar_utils.dart';
import 'package:inkpaper/utils/thumb_cache.dart';
import 'package:inkpaper/widgets/settings_icons.dart';
import 'package:inkpaper/widgets/settings_kit.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:provider/provider.dart';

class DataCleanupScreen extends StatefulWidget {
  const DataCleanupScreen({super.key});

  @override
  State<DataCleanupScreen> createState() => _DataCleanupScreenState();
}

class _DataCleanupScreenState extends State<DataCleanupScreen> {
  final DatabaseService _databaseService = DatabaseService();
  final PreferencesService _preferencesService = PreferencesService();

  bool _isLoading = false;
  int _notesCount = 0;
  int _deletedNotesCount = 0;
  double _databaseSize = 0;
  double _cacheSize = 0;
  int _imagesCount = 0;
  double _imagesSize = 0;
  double _thumbsSize = 0;
  int _thumbsCount = 0;

  /// 目录里各类特殊图片的张数，用来解释「缩略图数 < 图片数」。
  ///
  /// 动图与 HEIC 现在都能出缩略图（首帧 / 原生解码），分开计数是为了
  /// 一眼看出缺口落在哪一类 —— 比如「HEIC 0 个」就说明那批老图全是 GIF。
  int _gifCount = 0;
  int _heicCount = 0;
  int _videoCount = 0;

  @override
  void initState() {
    super.initState();
    _loadDataInfo();
  }

  // 加载数据信息
  Future<void> _loadDataInfo() async {
    setState(() {
      _isLoading = true;
    });

    try {
      // 获取笔记数量
      final notesCount = await _databaseService.getNotesCount();
      final deletedNotesCount = await _databaseService.getDeletedNotesCount();

      // 获取数据库大小
      final dbSize = await _databaseService.getDatabaseSize();
      final dbSizeInMB = dbSize / (1024 * 1024);

      // 获取缓存大小
      final cacheSize = await _calculateCacheSize();

      // 获取图片数量与占用（原图目录 + 缩略图目录）
      final imagesCount = await _getImagesCount();
      final appDocDir = await getAppDataDirectory();
      final imagesSize = await _directorySizeMb(
        Directory('${appDocDir.path}/images'),
      );
      final thumbsDir = await getTemporaryDirectory();
      final thumbsSize = await _directorySizeMb(
        Directory('${thumbsDir.path}/thumbs'),
      );
      final thumbsCount = await _countFiles(
        Directory('${thumbsDir.path}/thumbs'),
      );
      final specialImages = await _countSpecialImages(
        Directory('${appDocDir.path}/images'),
      );

      if (mounted) {
        setState(() {
          _notesCount = notesCount;
          _deletedNotesCount = deletedNotesCount;
          _databaseSize = dbSizeInMB;
          _cacheSize = cacheSize;
          _imagesCount = imagesCount;
          _imagesSize = imagesSize;
          _thumbsSize = thumbsSize;
          _thumbsCount = thumbsCount;
          _gifCount = specialImages.gifs;
          _heicCount = specialImages.heics;
          _videoCount = specialImages.videos;
        });
      }
    } on Object catch (e) {
      debugPrint('加载数据信息失败: $e');
    } finally {
      if (mounted) {
        setState(() {
          _isLoading = false;
        });
      }
    }
  }

  // 计算目录占用（MB），目录不存在返回 0
  Future<double> _directorySizeMb(Directory dir) async {
    try {
      if (!await dir.exists()) {
        return 0;
      }
      var totalSize = 0;
      await for (final entity in dir.list(recursive: true)) {
        if (entity is File) {
          totalSize += await entity.length();
        }
      }
      return totalSize / (1024 * 1024);
    } on Object catch (e) {
      debugPrint('计算目录占用失败: $e');
      return 0;
    }
  }

  // 数目录里的文件个数（缩略图覆盖率：和图片数量对照着看就知道补没补全）
  Future<int> _countFiles(Directory dir) async {
    try {
      if (!await dir.exists()) {
        return 0;
      }
      var count = 0;
      await for (final entity in dir.list()) {
        if (entity is File) {
          count++;
        }
      }
      return count;
    } on Object catch (e) {
      debugPrint('统计文件数失败: $e');
      return 0;
    }
  }

  /// 按类别数出目录里的特殊媒体：动图、HEIC/HEIF、视频。
  ///
  /// 三者现在都会生成缩略图（GIF 首帧、HEIC 原生解码、视频首帧），所以
  /// 缩略图数应该等于文件数；这里分行列出只是让「目录里都是些什么」一眼可见。
  Future<({int gifs, int heics, int videos})> _countSpecialImages(
    Directory dir,
  ) async {
    const empty = (gifs: 0, heics: 0, videos: 0);
    try {
      if (!await dir.exists()) {
        return empty;
      }
      var gifs = 0;
      var heics = 0;
      var videos = 0;
      await for (final entity in dir.list()) {
        if (entity is! File) {
          continue;
        }
        final ext = p.extension(entity.path).toLowerCase();
        if (ThumbCache.animatedExtensions.contains(ext)) {
          gifs++;
        } else if (ThumbCache.nativeDecodeExtensions.contains(ext)) {
          heics++;
        } else if (ThumbCache.nativeVideoExtensions.contains(ext)) {
          videos++;
        }
      }
      return (gifs: gifs, heics: heics, videos: videos);
    } on Object catch (e) {
      debugPrint('统计特殊图片数失败: $e');
      return empty;
    }
  }

  // 计算缓存大小
  Future<double> _calculateCacheSize() async {
    try {
      final cacheDir = await getTemporaryDirectory();
      return await _directorySizeMb(cacheDir);
    } on Object catch (e) {
      debugPrint('计算缓存大小失败: $e');
      return 0;
    }
  }

  // 获取图片数量
  Future<int> _getImagesCount() async {
    try {
      final appDocDir = await getAppDataDirectory();
      final imagesDir = Directory('${appDocDir.path}/images');

      if (!await imagesDir.exists()) {
        return 0;
      }

      var count = 0;
      await for (final entity in imagesDir.list()) {
        if (entity is File) {
          count++;
        }
      }

      return count;
    } on Object catch (e) {
      debugPrint('获取图片数量失败: $e');
      return 0;
    }
  }

  // 清理全部笔记
  Future<void> _clearAllNotes() async {
    final confirmed = await _showConfirmDialog(
      AppLocalizationsSimple.of(context)?.cleanupConfirm ?? '确认清理',
      AppLocalizationsSimple.of(context)?.cleanupAllDataMessage ??
          '此操作将删除所有本地笔记数据，且不可恢复。是否继续？',
    );
    if (!mounted) {
      return;
    }

    if (confirmed != true) {
      return;
    }

    setState(() {
      _isLoading = true;
    });

    try {
      await _databaseService.clearAllNotes();
      if (!mounted) {
        return;
      }

      final appProvider = Provider.of<AppProvider>(context, listen: false);
      await appProvider.loadNotesFromLocal(); // 刷新应用中的笔记列表
      if (!mounted) {
        return;
      }

      // 重新加载数据信息
      await _loadDataInfo();
      if (!mounted) {
        return;
      }

      _showSuccessToast(
        AppLocalizationsSimple.of(context)?.allNotesCleanedSuccess ?? '所有笔记已清理',
      );
    } on Object catch (e) {
      _showErrorToast(
        '${AppLocalizationsSimple.of(context)?.cleanupFailed ?? '清理失败'}: $e',
      );
    } finally {
      if (mounted) {
        setState(() {
          _isLoading = false;
        });
      }
    }
  }

  // 清理缓存
  Future<void> _clearCache() async {
    final confirmed = await _showConfirmDialog(
      AppLocalizationsSimple.of(context)?.cleanupConfirm ?? '确认清理',
      AppLocalizationsSimple.of(context)?.cleanCacheConfirm ??
          '此操作将清除应用缓存，可能会影响短期使用体验。是否继续？',
    );
    if (!mounted) {
      return;
    }

    if (confirmed != true) {
      return;
    }

    setState(() {
      _isLoading = true;
    });

    try {
      final cacheDir = await getTemporaryDirectory();
      if (!mounted) {
        return;
      }

      final thumbs = ThumbCache.instance;
      await thumbs.clear();
      if (await cacheDir.exists()) {
        await for (final entity in cacheDir.list()) {
          if (entity.path == thumbs.directoryPath) {
            continue;
          }
          try {
            await entity.delete(recursive: true);
          } on Object catch (e) {
            debugPrint('删除缓存文件失败: $e');
          }
        }
      }

      // 重新加载数据信息
      await _loadDataInfo();
      if (!mounted) {
        return;
      }

      _showSuccessToast(
        AppLocalizationsSimple.of(context)?.cacheCleanedSuccess ?? '缓存已清理',
      );
    } on Object catch (e) {
      _showErrorToast(
        '${AppLocalizationsSimple.of(context)?.cleanCacheFailed ?? '清理缓存失败'}: $e',
      );
    } finally {
      if (mounted) {
        setState(() {
          _isLoading = false;
        });
      }
    }
  }

  // 清理图片
  Future<void> _clearImages() async {
    final confirmed = await _showConfirmDialog(
      AppLocalizationsSimple.of(context)?.cleanupConfirm ?? '确认清理',
      AppLocalizationsSimple.of(context)?.cleanupImagesMessage ??
          '此操作将删除所有未使用的图片文件。是否继续？',
    );
    if (!mounted) {
      return;
    }

    if (confirmed != true) {
      return;
    }

    setState(() {
      _isLoading = true;
    });

    try {
      final appDocDir = await getAppDataDirectory();
      if (!mounted) {
        return;
      }
      final imagesDir = Directory('${appDocDir.path}/images');

      if (await imagesDir.exists()) {
        final referencedPaths = await _collectReferencedImagePaths();
        await for (final entity in imagesDir.list(recursive: true)) {
          if (entity is! File) {
            continue;
          }
          final normalizedPath = entity.absolute.path;
          if (referencedPaths.contains(normalizedPath)) {
            continue;
          }
          try {
            await entity.delete();
          } on Object catch (e) {
            debugPrint('删除未使用图片失败: $e');
          }
        }
      }

      // 重新加载数据信息
      await _loadDataInfo();
      if (!mounted) {
        return;
      }

      _showSuccessToast(
        AppLocalizationsSimple.of(context)?.imagesCleanedSuccess ?? '图片已清理',
      );
    } on Object catch (e) {
      _showErrorToast(
        '${AppLocalizationsSimple.of(context)?.cleanImagesFailed ?? '清理图片失败'}: $e',
      );
    } finally {
      if (mounted) {
        setState(() {
          _isLoading = false;
        });
      }
    }
  }

  Future<Set<String>> _collectReferencedImagePaths() async {
    final appDocDir = await getAppDataDirectory();
    final appDocPath = appDocDir.path;
    final notes = await _databaseService.getNotes();
    final referencedPaths = <String>{};
    final markdownImageRegex = RegExp(r'!\[[^\]]*\]\(([^)]+)\)');

    void addPath(String? rawPath) {
      if (rawPath == null || rawPath.trim().isEmpty) {
        return;
      }
      final value = rawPath.trim();
      if (value.startsWith('http://') || value.startsWith('https://')) {
        return;
      }

      final withoutFileScheme = value.startsWith('file://')
          ? value.replaceFirst('file://', '')
          : value;
      final pathWithoutQuery =
          withoutFileScheme.split('?').first.split('#').first;
      if (pathWithoutQuery.isEmpty) {
        return;
      }

      // 服务端附件在本机的离线缓存（正文仍是服务器路径，按 sha1 命名查本地）
      if (isRemoteAttachmentPath(value)) {
        referencedPaths.add(
          File(
            '$appDocPath/images/${localFileNameForAttachment(value)}',
          ).absolute.path,
        );
        return;
      }

      final normalizedPath = pathWithoutQuery.startsWith('/')
          ? File(pathWithoutQuery).absolute.path
          : File('$appDocPath/$pathWithoutQuery').absolute.path;
      referencedPaths.add(normalizedPath);
      // Live 图（Motion Photo）的伴生视频不写在正文里，靠这个约定一起保住，
      // 否则「清理未使用图片」会把它们当孤儿删掉，图片就失去动态效果。
      referencedPaths.add(LivePhotoUtils.videoPathFor(normalizedPath));
    }

    for (final note in notes) {
      for (final match in markdownImageRegex.allMatches(note.content)) {
        addPath(match.group(1));
      }

      for (final resource in note.resourceList) {
        addPath(resource['externalLink']?.toString());
        addPath(resource['path']?.toString());
        addPath(resource['filePath']?.toString());
        addPath(resource['url']?.toString());
      }
    }

    return referencedPaths;
  }

  // 重置应用设置
  Future<void> _resetAppSettings() async {
    final confirmed = await _showConfirmDialog(
      AppLocalizationsSimple.of(context)?.confirmReset ?? '确认重置',
      AppLocalizationsSimple.of(context)?.resetSettingsConfirm ??
          '此操作将重置所有应用设置到默认状态，但不会删除笔记数据。是否继续？',
    );
    if (!mounted) {
      return;
    }

    if (confirmed != true) {
      return;
    }

    setState(() {
      _isLoading = true;
    });

    try {
      // 重置导入导出历史
      await _preferencesService.clearImportExportHistory();
      if (!mounted) {
        return;
      }

      // 重置应用配置。账号体系退役后配置里不再有登录信息要保留，
      // 直接回到默认值（主题、字体、AI 等偏好都会一起复位）。
      final appProvider = Provider.of<AppProvider>(context, listen: false);
      final newConfig = AppConfig();

      // 更新配置
      await _preferencesService.saveAppConfig(newConfig);
      await appProvider.updateConfig(newConfig);
      if (!mounted) {
        return;
      }

      _showSuccessToast(
        AppLocalizationsSimple.of(context)?.settingsResetSuccess ?? '应用设置已重置',
      );
    } on Object catch (e) {
      _showErrorToast(
        '${AppLocalizationsSimple.of(context)?.resetSettingsFailed ?? '重置设置失败'}: $e',
      );
    } finally {
      if (mounted) {
        setState(() {
          _isLoading = false;
        });
      }
    }
  }

  // 清理导入导出历史
  Future<void> _clearImportExportHistory() async {
    final confirmed = await _showConfirmDialog(
      AppLocalizationsSimple.of(context)?.cleanupConfirm ?? '确认清理',
      AppLocalizationsSimple.of(context)?.cleanupHistoryMessage ??
          '此操作将删除所有导入导出历史记录。是否继续？',
    );
    if (!mounted) {
      return;
    }

    if (confirmed != true) {
      return;
    }

    setState(() {
      _isLoading = true;
    });

    try {
      await _preferencesService.clearImportExportHistory();
      if (!mounted) {
        return;
      }
      _showSuccessToast(
        AppLocalizationsSimple.of(context)?.historyCleanedSuccess ??
            '导入导出历史已清理',
      );
    } on Object catch (e) {
      _showErrorToast(
        '${AppLocalizationsSimple.of(context)?.cleanHistoryFailed ?? '清理历史失败'}: $e',
      );
    } finally {
      if (mounted) {
        setState(() {
          _isLoading = false;
        });
      }
    }
  }

  // 确认对话框
  Future<bool?> _showConfirmDialog(String title, String message) =>
      showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(title),
          content: Text(message),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(AppLocalizationsSimple.of(context)?.cancel ?? '取消'),
            ),
            ElevatedButton(
              onPressed: () => Navigator.pop(context, true),
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.red,
              ),
              child: Text(AppLocalizationsSimple.of(context)?.confirm ?? '确认'),
            ),
          ],
        ),
      );

  // 成功提示 (已升级为SnackBarUtils)
  void _showSuccessToast(String message) {
    SnackBarUtils.showSuccess(context, message);
  }

  // 错误提示 (已升级为SnackBarUtils)
  void _showErrorToast(String message) {
    SnackBarUtils.showError(context, message);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizationsSimple.of(context);

    return SettingsScaffold(
      title: l10n?.dataCleanup ?? '数据清理',
      scrollable: false,
      padding: EdgeInsets.zero,
      children: [
        // 加载/清理期间内容保持可见，只在上面叠加半透明遮罩 + 转圈：
        // 之前是整页换成空转圈页，刷新时整页黑一下再弹回来，观感很差
        Expanded(
          child: Stack(
            children: [
              ListView(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
                children: [
                  _buildStatisticsSection(),
                  _buildCleanupSection(),
                  _buildDangerSection(),
                ],
              ),
              if (_isLoading)
                Positioned.fill(
                  child: AbsorbPointer(
                    child: ColoredBox(
                      color: Colors.black.withValues(alpha: 0.08),
                      child: const Center(
                        child: CircularProgressIndicator(),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }

  /// 打开「最近删除」，返回后刷新计数
  Future<void> _openRecentlyDeleted() async {
    await pushSettingsDestination(context, '/recently-deleted');
    await _loadDataInfo();
  }

  // 数据统计
  Widget _buildStatisticsSection() {
    final l10n = AppLocalizationsSimple.of(context);
    final thumbCache = ThumbCache.instance;
    return SettingsSection(
      title: l10n?.dataStatistics ?? '数据统计',
      children: [
        SettingsRow(
          glyph: SettingsGlyph.draft,
          title: l10n?.notesCount ?? '笔记数量',
          value: '$_notesCount ${l10n?.notesItem ?? '条笔记'}',
        ),
        SettingsRow(
          glyph: SettingsGlyph.server,
          title: l10n?.databaseSize ?? '数据库大小',
          value: '${_databaseSize.toStringAsFixed(2)} MB',
        ),
        SettingsRow(
          glyph: SettingsGlyph.folder,
          title: l10n?.cacheSize ?? '缓存大小',
          value: '${_cacheSize.toStringAsFixed(2)} MB',
        ),
        SettingsRow(
          glyph: SettingsGlyph.image,
          title: l10n?.imagesCount ?? '图片数量',
          value: '$_imagesCount ${l10n?.imagesItem ?? '张图片'}',
        ),
        SettingsRow(
          glyph: SettingsGlyph.gauge,
          title: '图片占用',
          value: '${_imagesSize.toStringAsFixed(2)} MB',
        ),
        SettingsRow(
          glyph: SettingsGlyph.grid,
          title: '缩略图占用',
          value: '${_thumbsSize.toStringAsFixed(2)} MB · $_thumbsCount 个',
        ),
        if (_gifCount > 0)
          SettingsRow(
            glyph: SettingsGlyph.image,
            title: '动图 · 取首帧',
            value: '$_gifCount 个',
          ),
        if (_heicCount > 0)
          SettingsRow(
            glyph: SettingsGlyph.image,
            title: 'HEIC · 原生解码',
            value: '$_heicCount 个',
          ),
        if (_videoCount > 0)
          SettingsRow(
            glyph: SettingsGlyph.video,
            title: '视频 · 首帧封面',
            value: '$_videoCount 个',
          ),
        SettingsRow(
          glyph: SettingsGlyph.bolt,
          title: '缩略图命中',
          value: '${thumbCache.lookupHits} 命中 / ${thumbCache.lookupMisses} 未命中',
        ),
        SettingsRow(
          glyph: SettingsGlyph.refresh,
          title: l10n?.refreshData ?? '刷新数据',
          onTap: _loadDataInfo,
        ),
      ],
    );
  }

  // 清理操作
  Widget _buildCleanupSection() {
    final l10n = AppLocalizationsSimple.of(context);
    final retentionDays = RecentlyDeletedScreen.retention.inDays;
    return SettingsSection(
      title: l10n?.cleanupOperations ?? '清理操作',
      children: [
        SettingsRow(
          glyph: SettingsGlyph.history,
          title: l10n?.recentlyDeleted ?? '最近删除',
          subtitle: _deletedNotesCount == 0
              ? (l10n?.recentlyDeletedNoDeleted ?? '没有已删除的笔记')
              : (l10n?.recentlyDeletedWithCount(
                    _deletedNotesCount,
                    retentionDays,
                  ) ??
                  '$_deletedNotesCount 条已删除笔记，可恢复或彻底删除'
                      '（保留 $retentionDays 天）'),
          onTap: _openRecentlyDeleted,
        ),
        SettingsRow(
          glyph: SettingsGlyph.eraser,
          title: l10n?.cleanCache ?? '清理缓存',
          subtitle: l10n?.cleanCacheDescription ?? '删除临时文件和缓存，不会影响笔记数据',
          onTap: _clearCache,
        ),
        SettingsRow(
          glyph: SettingsGlyph.image,
          title: l10n?.cleanUnusedImages ?? '清理未使用图片',
          subtitle: l10n?.cleanUnusedImagesDescription ?? '删除未被笔记引用的图片文件',
          onTap: _clearImages,
        ),
        SettingsRow(
          glyph: SettingsGlyph.clock,
          title: l10n?.cleanImportExportHistory ?? '清理导入导出历史',
          subtitle: l10n?.deleteAllHistorySubtitle ?? '删除所有导入导出的历史记录',
          onTap: _clearImportExportHistory,
        ),
      ],
    );
  }

  // 危险区
  Widget _buildDangerSection() {
    final l10n = AppLocalizationsSimple.of(context);
    return SettingsSection(
      title: l10n?.advancedOperations ?? '高级操作',
      children: [
        SettingsRow(
          glyph: SettingsGlyph.refresh,
          title: l10n?.resetAppSettings ?? '重置应用设置',
          subtitle: l10n?.resetSettingsDescription ?? '将所有应用设置恢复到默认状态，不会删除笔记数据',
          onTap: _resetAppSettings,
          destructive: true,
        ),
        SettingsRow(
          glyph: SettingsGlyph.trash,
          title: l10n?.deleteAllNotes ?? '清理所有笔记',
          subtitle: l10n?.dangerOperationSubtitle ?? '危险操作：删除所有本地笔记数据，此操作不可恢复',
          onTap: _clearAllNotes,
          destructive: true,
        ),
      ],
    );
  }
}
