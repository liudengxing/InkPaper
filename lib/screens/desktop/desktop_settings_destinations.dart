import 'package:flutter/material.dart';
import 'package:inkpaper/l10n/app_localizations_simple.dart';
import 'package:inkpaper/screens/about_screen.dart';
import 'package:inkpaper/screens/ai_settings_screen.dart';
import 'package:inkpaper/screens/data_cleanup_screen.dart';
import 'package:inkpaper/screens/donation_screen.dart';
import 'package:inkpaper/screens/draft_box_screen.dart';
import 'package:inkpaper/screens/feedback_screen.dart';
import 'package:inkpaper/screens/flomo_import_screen.dart';
import 'package:inkpaper/screens/help_screen.dart';
import 'package:inkpaper/screens/home_tag_filter_screen.dart';
import 'package:inkpaper/screens/import_export_main_screen.dart';
import 'package:inkpaper/screens/laboratory_screen.dart';
import 'package:inkpaper/screens/local_backup_restore_screen.dart';
import 'package:inkpaper/screens/mcp_settings_screen.dart';
import 'package:inkpaper/screens/memos_import_screen.dart';
import 'package:inkpaper/screens/notion_settings_screen.dart';
import 'package:inkpaper/screens/obsidian_import_screen.dart';
import 'package:inkpaper/screens/preferences_screen.dart';
import 'package:inkpaper/screens/privacy_policy_screen.dart';
import 'package:inkpaper/screens/recently_deleted_screen.dart';
import 'package:inkpaper/screens/security_settings_screen.dart';
import 'package:inkpaper/screens/sidebar_customization_screen.dart';
import 'package:inkpaper/screens/user_agreement_screen.dart';
import 'package:inkpaper/screens/voice_model_settings_screen.dart';
import 'package:inkpaper/screens/webdav_settings_screen.dart';
import 'package:inkpaper/screens/weread_sync_screen.dart';
import 'package:inkpaper/services/database_service.dart';
import 'package:inkpaper/services/obsidian_import_service.dart';
import 'package:inkpaper/services/obsidian_markdown_parser.dart';
import 'package:inkpaper/services/obsidian_source_registry_store.dart';
import 'package:inkpaper/widgets/settings_icons.dart';

/// 桌面端设置工作区：左侧目录条目（分组 + 线框图标 + location）。
class DesktopSettingsEntry {
  const DesktopSettingsEntry({
    required this.location,
    required this.label,
    required this.glyph,
  });

  final String location;
  final String label;
  final SettingsGlyph glyph;
}

class DesktopSettingsGroup {
  const DesktopSettingsGroup({required this.title, required this.entries});

  final String title;
  final List<DesktopSettingsEntry> entries;
}

/// 左侧目录与旧设置首页（`SettingsScreen`）同一套分组，额外把从同步卡片
/// 进入的 WebDAV 也收进「数据管理」，这样所有设置子页都在同一工作区里。
List<DesktopSettingsGroup> buildDesktopSettingsGroups(BuildContext context) {
  final l10n = AppLocalizationsSimple.of(context);
  return [
    DesktopSettingsGroup(
      title: l10n?.settingsGeneral ?? '通用',
      entries: [
        DesktopSettingsEntry(
          location: '/preferences',
          label: l10n?.preferences ?? '偏好设置',
          glyph: SettingsGlyph.tune,
        ),
        DesktopSettingsEntry(
          location: '/ai-settings',
          label: l10n?.aiSettings ?? 'AI 设置',
          glyph: SettingsGlyph.sparkle,
        ),
        const DesktopSettingsEntry(
          location: '/voice-model-settings',
          label: '离线语音模型',
          glyph: SettingsGlyph.mic,
        ),
      ],
    ),
    DesktopSettingsGroup(
      title: l10n?.settingsDataManagement ?? '数据管理',
      entries: [
        DesktopSettingsEntry(
          location: '/settings/import-export',
          label: l10n?.importExport ?? '备份与导入',
          glyph: SettingsGlyph.backup,
        ),
        const DesktopSettingsEntry(
          location: '/draft-box',
          label: '草稿箱',
          glyph: SettingsGlyph.draft,
        ),
        DesktopSettingsEntry(
          location: '/data-cleanup',
          label: l10n?.dataCleanup ?? '数据清理',
          glyph: SettingsGlyph.eraser,
        ),
        DesktopSettingsEntry(
          location: '/webdav-settings',
          label: l10n?.webdavSync ?? 'WebDAV 同步',
          glyph: SettingsGlyph.cloud,
        ),
      ],
    ),
    DesktopSettingsGroup(
      title: l10n?.advancedSettings ?? '高级设置',
      entries: [
        DesktopSettingsEntry(
          location: '/laboratory',
          label: l10n?.laboratory ?? '实验室',
          glyph: SettingsGlyph.flask,
        ),
      ],
    ),
    const DesktopSettingsGroup(
      title: '产品体验',
      entries: [
        DesktopSettingsEntry(
          location: '/feedback',
          label: '意见反馈',
          glyph: SettingsGlyph.editNote,
        ),
      ],
    ),
    DesktopSettingsGroup(
      title: l10n?.settingsSupport ?? '支持',
      entries: [
        DesktopSettingsEntry(
          location: '/settings/help',
          label: l10n?.help ?? '帮助',
          glyph: SettingsGlyph.help,
        ),
        DesktopSettingsEntry(
          location: '/settings/about',
          label: l10n?.about ?? '关于',
          glyph: SettingsGlyph.info,
        ),
        const DesktopSettingsEntry(
          location: '/settings/privacy',
          label: '隐私政策',
          glyph: SettingsGlyph.shield,
        ),
        const DesktopSettingsEntry(
          location: '/settings/donate',
          label: '赞助捐赠',
          glyph: SettingsGlyph.heart,
        ),
      ],
    ),
  ];
}

// Obsidian 导入页需要与路由里同一套服务实例（静态复用，保持提交队列一致）。
final DatabaseService _obsidianDatabase = DatabaseService();
final SqliteObsidianSourceRegistry _obsidianRegistry =
    SqliteObsidianSourceRegistry(database: _obsidianDatabase);
final LocalObsidianImportService _obsidianImportService =
    LocalObsidianImportService(
  database: _obsidianDatabase,
  registry: _obsidianRegistry,
  parseMarkdown: const ObsidianMarkdownParserImpl().parse,
);

/// 把设置相关的 location 映射成右侧内容区要显示的页面。
/// 与 `app_router.dart` 中对应路由使用同一个页面组件，保证功能完全一致，
/// 只是不再套移动端的 AppBar / 整页跳转。
Widget buildDesktopSettingsDestination(String location) {
  switch (location) {
    case '/preferences':
      return const PreferencesScreen();
    case '/preferences/home-tag-filter':
      return const HomeTagFilterScreen();
    case '/preferences/sidebar-customization':
      return const SidebarCustomizationScreen();
    case '/ai-settings':
      return const AiSettingsScreen();
    case '/voice-model-settings':
      return const VoiceModelSettingsScreen();
    case '/settings/import-export':
      return const ImportExportMainScreen();
    case '/settings/local-backup-restore':
      return const LocalBackupRestoreScreen();
    case '/webdav-settings':
      return const WebDavSettingsScreen();
    case '/settings/flomo-import':
      return const FlomoImportScreen();
    case '/settings/memos-import':
      return const MemosImportScreen();
    case '/settings/obsidian-import':
      return ObsidianImportScreen(
        importService: _obsidianImportService,
        sourceRegistry: _obsidianRegistry,
      );
    case '/draft-box':
      return const DraftBoxScreen();
    case '/data-cleanup':
      return const DataCleanupScreen();
    case '/recently-deleted':
      return const RecentlyDeletedScreen();
    case '/laboratory':
      return const LaboratoryScreen();
    case '/settings/notion-settings':
      return const NotionSettingsScreen();
    case '/settings/weread-sync':
      return const WeReadSyncScreen();
    case '/settings/mcp':
      return const McpSettingsScreen();
    case '/settings/security':
      return const SecuritySettingsScreen();
    case '/feedback':
      return const FeedbackScreen();
    case '/settings/help':
      return const HelpScreen(showBackButton: true);
    case '/settings/about':
      return const AboutScreen();
    case '/settings/privacy':
      return const PrivacyPolicyScreen();
    case '/settings/agreement':
      return const UserAgreementScreen();
    case '/settings/donate':
      return const DonationScreen();
    default:
      return _MissingSettingsDestination(location: location);
  }
}

class _MissingSettingsDestination extends StatelessWidget {
  const _MissingSettingsDestination({required this.location});

  final String location;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SettingsIcon(
              SettingsGlyph.info,
              size: 34,
              color: colors.onSurface.withValues(alpha: 0.4),
            ),
            const SizedBox(height: 12),
            Text(
              '没有找到这个设置页面',
              style: TextStyle(
                fontSize: 15.5,
                fontWeight: FontWeight.w500,
                color: colors.onSurface,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              location,
              style: TextStyle(
                fontSize: 12.5,
                color: colors.onSurface.withValues(alpha: 0.55),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
