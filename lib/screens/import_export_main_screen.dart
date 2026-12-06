import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:inkpaper/l10n/app_localizations_simple.dart';
import 'package:inkpaper/widgets/menu_list.dart';

/// 导入导出主页面
/// 提供各种导入导出功能的入口
class ImportExportMainScreen extends StatelessWidget {
  const ImportExportMainScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final backgroundColor = colors.surface;

    return Scaffold(
      backgroundColor: backgroundColor,
      appBar: AppBar(
        title: Text(
          AppLocalizationsSimple.of(context)?.importExport ?? '备份与导入',
        ),
        backgroundColor: backgroundColor,
        centerTitle: true,
        elevation: 0,
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          // 本地备份与恢复

          MenuRow(
            icon: Icons.backup_rounded,
            title: AppLocalizationsSimple.of(context)?.localBackupRestore ??
                '本地备份与恢复',
            subtitle:
                AppLocalizationsSimple.of(context)?.localBackupDescription ??
                    '备份数据到本地文件，或从本地文件恢复数据',
            onTap: () {
              context.push('/settings/local-backup-restore');
            },
          ),

          // WebDAV 备份与恢复

          MenuRow(
            icon: Icons.cloud_sync_rounded,
            title: AppLocalizationsSimple.of(context)?.webdavSync ??
                'WebDAV 备份与恢复',
            subtitle: '通过 WebDAV 服务（如坚果云）在多台设备间备份与恢复数据',
            onTap: () {
              context.push('/webdav-settings');
            },
          ),

          // Flomo 导入

          MenuRow(
            icon: Icons.file_download_rounded,
            title:
                AppLocalizationsSimple.of(context)?.flomoImport ?? 'Flomo 笔记导入',
            subtitle:
                AppLocalizationsSimple.of(context)?.flomoImportDescription ??
                    '从 Flomo 导出的 HTML 文件导入笔记',
            onTap: () {
              context.push('/settings/flomo-import');
            },
          ),

          // 从 Memos 导入

          MenuRow(
            icon: Icons.download_for_offline_rounded,
            title:
                AppLocalizationsSimple.of(context)?.memosImport ?? '从 Memos 导入',
            subtitle:
                AppLocalizationsSimple.of(context)?.memosImportDescription ??
                    '填写服务器地址和访问令牌，把 Memos 里的笔记读到本机',
            onTap: () {
              context.push('/settings/memos-import');
            },
          ),

          // 从 Obsidian 导入

          MenuRow(
            icon: Icons.folder_copy_rounded,
            title: AppLocalizationsSimple.of(context)?.obsidianImport ??
                '从 Obsidian 导入',
            subtitle:
                AppLocalizationsSimple.of(context)?.obsidianImportDescription ??
                    '读取 Obsidian vault 里的 Markdown 和图片，导入为本地笔记',
            onTap: () {
              context.push('/settings/obsidian-import');
            },
          ),

          const SizedBox(height: 24),

          // 提示信息
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: colors.primary.withValues(alpha: 0.1),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  Icons.info_outline_rounded,
                  color: colors.primary,
                  size: 20,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    AppLocalizationsSimple.of(context)?.backupTip ??
                        '💡 提示：建议定期备份数据，以防数据丢失。导入数据前请仔细检查文件格式。',
                    style: TextStyle(
                      color: colors.onSurfaceVariant,
                      fontSize: 14,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
