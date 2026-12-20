import 'package:flutter/material.dart';
import 'package:inkpaper/l10n/app_localizations_simple.dart';
import 'package:inkpaper/screens/settings_navigation.dart';
import 'package:inkpaper/widgets/settings_icons.dart';
import 'package:inkpaper/widgets/settings_kit.dart';

/// 导入导出主页面
/// 提供各种导入导出功能的入口
class ImportExportMainScreen extends StatelessWidget {
  const ImportExportMainScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizationsSimple.of(context);

    return SettingsScaffold(
      title: l10n?.importExport ?? '备份与导入',
      children: [
        SettingsSection(
          title: '备份',
          children: [
            // 本地备份与恢复
            SettingsRow(
              glyph: SettingsGlyph.backup,
              title: l10n?.localBackupRestore ?? '本地备份与恢复',
              subtitle: l10n?.localBackupDescription ?? '备份数据到本地文件，或从本地文件恢复数据',
              onTap: () => pushSettingsDestination(
                context,
                '/settings/local-backup-restore',
              ),
            ),
            // WebDAV 备份与恢复
            SettingsRow(
              glyph: SettingsGlyph.cloud,
              title: l10n?.webdavSync ?? 'WebDAV 备份与恢复',
              subtitle: '通过 WebDAV 服务（如坚果云）在多台设备间备份与恢复数据',
              onTap: () => pushSettingsDestination(context, '/webdav-settings'),
            ),
          ],
        ),
        SettingsSection(
          title: '导入',
          children: [
            // Flomo 导入
            SettingsRow(
              glyph: SettingsGlyph.download,
              title: l10n?.flomoImport ?? 'Flomo 笔记导入',
              subtitle:
                  l10n?.flomoImportDescription ?? '从 Flomo 导出的 HTML 文件导入笔记',
              onTap: () =>
                  pushSettingsDestination(context, '/settings/flomo-import'),
            ),
            // 从 Memos 导入
            SettingsRow(
              glyph: SettingsGlyph.arrowDown,
              title: l10n?.memosImport ?? '从 Memos 导入',
              subtitle: l10n?.memosImportDescription ??
                  '填写服务器地址和访问令牌，把 Memos 里的笔记读到本机',
              onTap: () =>
                  pushSettingsDestination(context, '/settings/memos-import'),
            ),
            // 从 Obsidian 导入
            SettingsRow(
              glyph: SettingsGlyph.folder,
              title: l10n?.obsidianImport ?? '从 Obsidian 导入',
              subtitle: l10n?.obsidianImportDescription ??
                  '读取 Obsidian vault 里的 Markdown 和图片，导入为本地笔记',
              onTap: () =>
                  pushSettingsDestination(context, '/settings/obsidian-import'),
            ),
          ],
        ),
        const SizedBox(height: 20),
        SettingsInfo(
          l10n?.backupTip ?? '💡 提示：建议定期备份数据，以防数据丢失。导入数据前请仔细检查文件格式。',
        ),
      ],
    );
  }
}
