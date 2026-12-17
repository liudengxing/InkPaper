import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:inkpaper/l10n/app_localizations_simple.dart';
import 'package:inkpaper/widgets/settings_icons.dart';
import 'package:inkpaper/widgets/settings_kit.dart';

/// 设置首页。
///
/// 这一页是「纸本目录」版式的样板：没有卡片、没有阴影，分组靠组标题 + 留白，
/// 行与行之间只有一条从文字左缘起笔的发丝线。具体规格见
/// `lib/widgets/settings_kit.dart` 顶部的表格。
class SettingsScreen extends StatelessWidget {
  const SettingsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizationsSimple.of(context);
    return SettingsScaffold(
      title: l10n?.settings ?? '设置',
      children: [
        SettingsSection(
          title: l10n?.settingsGeneral ?? '通用',
          children: [
            SettingsRow(
              glyph: SettingsGlyph.tune,
              title: l10n?.preferences ?? '偏好设置',
              onTap: () => context.push('/preferences'),
            ),
            SettingsRow(
              glyph: SettingsGlyph.sparkle,
              title: l10n?.aiSettings ?? 'AI 助手',
              onTap: () => context.push('/ai-settings'),
            ),
          ],
        ),
        SettingsSection(
          title: l10n?.settingsDataManagement ?? '数据管理',
          children: [
            SettingsRow(
              glyph: SettingsGlyph.backup,
              title: l10n?.importExport ?? '备份与导入',
              onTap: () => context.push('/settings/import-export'),
            ),
            SettingsRow(
              glyph: SettingsGlyph.draft,
              title: '草稿箱',
              onTap: () => context.push('/draft-box'),
            ),
            SettingsRow(
              glyph: SettingsGlyph.eraser,
              title: l10n?.dataCleanup ?? '数据清理',
              onTap: () => context.push('/data-cleanup'),
            ),
          ],
        ),
        SettingsSection(
          title: l10n?.advancedSettings ?? '高级',
          children: [
            SettingsRow(
              glyph: SettingsGlyph.flask,
              title: l10n?.laboratory ?? '实验室',
              onTap: () => context.push('/laboratory'),
            ),
          ],
        ),
        // 产品体验（Phase 3B）：意见反馈的独立入口。
        // 与「支持」组里的帮助/关于分开，是因为反馈是用户主动表达、
        // 需要独立文案引导的入口，混在帮助里容易被当成「先看文档」。
        SettingsSection(
          title: '产品体验',
          children: [
            SettingsRow(
              glyph: SettingsGlyph.editNote,
              title: '意见反馈',
              subtitle: '告诉我们问题或建议，不需要参与统计',
              onTap: () => context.push('/feedback'),
            ),
          ],
        ),
        SettingsSection(
          title: l10n?.settingsSupport ?? '支持',
          children: [
            SettingsRow(
              glyph: SettingsGlyph.help,
              title: l10n?.help ?? '帮助',
              onTap: () => context.push('/settings/help'),
            ),
            SettingsRow(
              glyph: SettingsGlyph.info,
              title: l10n?.about ?? '关于',
              onTap: () => context.push('/settings/about'),
            ),
            SettingsRow(
              glyph: SettingsGlyph.shield,
              title: '隐私政策',
              subtitle: '了解我们收集什么、如何使用',
              onTap: () => context.push('/settings/privacy'),
            ),
            SettingsRow(
              glyph: SettingsGlyph.heart,
              title: '赞助捐赠',
              subtitle: '支持 InkPaper 持续开发',
              onTap: () => context.push('/settings/donate'),
            ),
          ],
        ),
        const SizedBox(height: 18),
        // 页脚：只用最低对比度的两行字收尾，不做卡片。
        Center(
          child: Column(
            children: [
              Text(
                '小 纸',
                style: TextStyle(
                  fontSize: 12,
                  letterSpacing: 4,
                  color: Theme.of(context).colorScheme.onSurface.withValues(
                        alpha: 0.42,
                      ),
                ),
              ),
              const SizedBox(height: 4),
              Text(
                '本地优先 · 数据只属于你',
                style: TextStyle(
                  fontSize: 11.5,
                  letterSpacing: 0.3,
                  color: Theme.of(context).colorScheme.onSurface.withValues(
                        alpha: 0.34,
                      ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
