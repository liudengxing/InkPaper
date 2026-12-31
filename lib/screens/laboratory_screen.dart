import 'dart:async';

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:inkpaper/l10n/app_localizations_simple.dart';
import 'package:inkpaper/models/note_model.dart';
import 'package:inkpaper/providers/app_provider.dart';
import 'package:inkpaper/screens/settings_navigation.dart';
import 'package:inkpaper/services/notes_qa_service.dart';
import 'package:inkpaper/widgets/settings_icons.dart';
import 'package:inkpaper/widgets/settings_kit.dart';
import 'package:provider/provider.dart';

/// 实验室
/// 收纳实验性或面向进阶用户的功能入口
class LaboratoryScreen extends StatelessWidget {
  const LaboratoryScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizationsSimple.of(context);

    return SettingsScaffold(
      title: l10n?.laboratory ?? '实验室',
      children: [
        SettingsInfo(
          l10n?.featureInDevelopment ?? '实验室功能正在重新整理，稳定后会在这里开放。',
        ),
        SettingsSection(
          title: '功能',
          children: [
            SettingsSwitchRow(
              key: const ValueKey('lab_annual_letter_switch'),
              glyph: SettingsGlyph.email,
              title: l10n?.annualLetterEntryLabel(
                    NotesQaService.resolveAnnualLetterYear(),
                  ) ??
                  '${NotesQaService.resolveAnnualLetterYear()} 年终来信',
              subtitle: l10n?.annualLetterLabSubtitle ??
                  '每年 12 月 15 日至次年 1 月 15 日自动展示，手动开关后不受日期限制（长按首页礼盒可隐藏）',
              value: context.select<AppProvider, bool>(
                (p) => p.appConfig.isAnnualLetterEntryVisible(),
              ),
              onChanged: (enabled) {
                final provider = context.read<AppProvider>();
                unawaited(
                  provider.updateConfig(
                    provider.appConfig.copyWith(
                      annualLetterEntryOverride: enabled,
                    ),
                  ),
                );
              },
            ),
            SettingsRow(
              glyph: SettingsGlyph.nodes,
              title: l10n?.cognitiveMap ?? '认知地图',
              subtitle: l10n?.cognitiveMapDescription ?? '在本机按主题整理笔记，查看笔记之间的联系',
              onTap: () => context.pushNamed('cognitiveMap'),
            ),
            SettingsRow(
              glyph: SettingsGlyph.server,
              title: l10n?.mcpService ?? 'MCP 服务',
              subtitle: l10n?.mcpServiceSubtitle ??
                  '在本机提供 MCP 接口，让外部 AI 检索笔记、认知地图与六视角洞察',
              onTap: () => pushSettingsDestination(context, '/settings/mcp'),
            ),
            SettingsRow(
              glyph: SettingsGlyph.split,
              title: l10n?.noteCardSplit ?? '拆成卡片',
              subtitle:
                  l10n?.noteCardSplitDescription ?? '将一条笔记整理成可编辑的卡片，保存后可回到原笔记',
              onTap: () => _openNoteCardSplit(context),
            ),
            SettingsRow(
              glyph: SettingsGlyph.book,
              title: l10n?.wereadSync ?? '微信读书笔记同步',
              subtitle:
                  l10n?.wereadSyncDescription ?? '把微信读书的划线与想法增量导入本地，一条划线一条笔记',
              onTap: () =>
                  pushSettingsDestination(context, '/settings/weread-sync'),
            ),
            SettingsRow(
              glyph: SettingsGlyph.refresh,
              title: l10n?.notionSync ?? 'Notion 同步',
              subtitle:
                  l10n?.notionSyncDescription ?? '将笔记同步到 Notion，支持双向同步和自动同步',
              onTap: () => pushSettingsDestination(
                context,
                '/settings/notion-settings',
              ),
            ),
          ],
        ),
        SettingsSection(
          title: '安全',
          children: [
            // 启动锁：测试阶段，先从「设置 → 通用」挪到实验室。
            SettingsRow(
              glyph: SettingsGlyph.lock,
              title: l10n?.appLock ?? '启动锁',
              subtitle: l10n?.appLockEntrySubtitle ?? '密码、图案或指纹',
              onTap: () =>
                  pushSettingsDestination(context, '/settings/security'),
            ),
          ],
        ),
      ],
    );
  }

  Future<void> _openNoteCardSplit(BuildContext context) async {
    final source = await context.pushNamed<Note>('noteCardSplitSource');
    if (!context.mounted || source == null) {
      return;
    }
    await context.pushNamed<void>('noteCardSplitPreview', extra: source);
  }
}
