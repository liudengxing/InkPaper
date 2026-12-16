import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:inkpaper/l10n/app_localizations_simple.dart';
import 'package:inkpaper/widgets/menu_list.dart';

class SettingsScreen extends StatelessWidget {
  const SettingsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizationsSimple.of(context);
    final theme = Theme.of(context);
    final surface = theme.colorScheme.surface;
    return Scaffold(
      backgroundColor: surface,
      appBar: AppBar(
        leading: CloseButton(onPressed: () => context.pop()),
        title: Text(l10n?.settings ?? '设置'),
        centerTitle: true,
        scrolledUnderElevation: 0,
        backgroundColor: surface,
      ),
      body: SafeArea(
        top: false,
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 640),
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
              children: [
                MenuSection(
                  title: l10n?.settingsGeneral ?? '通用',
                  children: [
                    MenuRow(
                      icon: Icons.tune_rounded,
                      title: l10n?.preferences ?? '偏好设置',
                      onTap: () => context.push('/preferences'),
                    ),
                    MenuRow(
                      icon: Icons.auto_awesome_outlined,
                      title: l10n?.aiSettings ?? 'AI 助手',
                      onTap: () => context.push('/ai-settings'),
                    ),
                  ],
                ),
                MenuSection(
                  title: l10n?.settingsDataManagement ?? '数据管理',
                  children: [
                    MenuRow(
                      icon: Icons.backup_outlined,
                      title: l10n?.importExport ?? '备份与导入',
                      onTap: () => context.push('/settings/import-export'),
                    ),
                    MenuRow(
                      icon: Icons.drafts_outlined,
                      title: '草稿箱',
                      onTap: () => context.push('/draft-box'),
                    ),
                    MenuRow(
                      icon: Icons.cleaning_services_outlined,
                      title: l10n?.dataCleanup ?? '数据清理',
                      onTap: () => context.push('/data-cleanup'),
                    ),
                  ],
                ),
                MenuSection(
                  title: l10n?.advancedSettings ?? '高级',
                  children: [
                    MenuRow(
                      icon: Icons.science_outlined,
                      title: l10n?.laboratory ?? '实验室',
                      onTap: () => context.push('/laboratory'),
                    ),
                  ],
                ),
                // 产品体验（Phase 3B）：意见反馈的独立入口。
                // 与「支持」组里的帮助/关于分开，是因为反馈是用户主动表达、
                // 需要独立文案引导的入口，混在帮助里容易被当成「先看文档」。
                MenuSection(
                  title: '产品体验',
                  children: [
                    MenuRow(
                      icon: Icons.edit_note_rounded,
                      title: '意见反馈',
                      subtitle: '告诉我们问题或建议，不需要参与统计',
                      onTap: () => context.push('/feedback'),
                    ),
                  ],
                ),
                MenuSection(
                  title: l10n?.settingsSupport ?? '支持',
                  children: [
                    MenuRow(
                      icon: Icons.privacy_tip_outlined,
                      title: '隐私政策',
                      subtitle: '了解我们收集什么、如何使用',
                      onTap: () => context.push('/settings/privacy'),
                    ),
                    MenuRow(
                      icon: Icons.auto_awesome_outlined,
                      title: '用户体验改善计划',
                      subtitle: '帮助我们了解产品整体使用情况，让小纸变得更好。',
                      onTap: () => context.push('/settings/experience-program'),
                    ),
                    MenuRow(
                      icon: Icons.help_outline_rounded,
                      title: l10n?.help ?? '帮助',
                      onTap: () => context.push('/settings/help'),
                    ),
                    MenuRow(
                      icon: Icons.info_outline_rounded,
                      title: l10n?.about ?? '关于',
                      onTap: () => context.push('/settings/about'),
                    ),
                    MenuRow(
                      icon: Icons.favorite_border_rounded,
                      title: '赞助捐赠',
                      subtitle: '支持 InkPaper 持续开发',
                      onTap: () => context.push('/settings/donate'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
