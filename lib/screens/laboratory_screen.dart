import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:inkpaper/l10n/app_localizations_simple.dart';
import 'package:inkpaper/models/note_model.dart';
import 'package:inkpaper/utils/text_style_helper.dart';
import 'package:inkpaper/widgets/menu_list.dart';

/// 实验室
/// 收纳实验性或面向进阶用户的功能入口
class LaboratoryScreen extends StatelessWidget {
  const LaboratoryScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final backgroundColor = colors.surface;
    final l10n = AppLocalizationsSimple.of(context);

    return Scaffold(
      backgroundColor: backgroundColor,
      appBar: AppBar(
        automaticallyImplyLeading: false,
        leading: IconButton(
          icon: const Icon(Icons.arrow_back),
          onPressed: () => context.pop(),
        ),
        title: Text(
          l10n?.laboratory ?? '实验室',
          style: AppTextStyles.custom(
            context,
            17,
            fontWeight: FontWeight.w600,
          ),
        ),
        centerTitle: true,
        elevation: 0,
        backgroundColor: backgroundColor,
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text(
            l10n?.featureInDevelopment ?? '实验室功能正在重新整理，稳定后会在这里开放。',
            style: AppTextStyles.bodyMedium(
              context,
              color: colors.onSurfaceVariant,
            ).copyWith(height: 1.5),
          ),

          MenuRow(
            icon: Icons.bubble_chart_outlined,
            title: l10n?.cognitiveMap ?? '认知地图',
            subtitle: l10n?.cognitiveMapDescription ?? '在本机按主题整理笔记，查看笔记之间的联系',
            onTap: () => context.pushNamed('cognitiveMap'),
          ),

          MenuRow(
            icon: Icons.dashboard_customize_outlined,
            title: l10n?.noteCardSplit ?? '拆成卡片',
            subtitle:
                l10n?.noteCardSplitDescription ?? '将一条笔记整理成可编辑的卡片，保存后可回到原笔记',
            onTap: () => _openNoteCardSplit(context),
          ),

          // 微信读书笔记同步

          MenuRow(
            icon: Icons.auto_stories_rounded,
            title: l10n?.wereadSync ?? '微信读书笔记同步',
            subtitle:
                l10n?.wereadSyncDescription ?? '把微信读书的划线与想法增量导入本地，一条划线一条笔记',
            onTap: () {
              context.push('/settings/weread-sync');
            },
          ),

          // Notion 同步

          MenuRow(
            icon: Icons.sync_rounded,
            title: l10n?.notionSync ?? 'Notion 同步',
            subtitle:
                l10n?.notionSyncDescription ?? '将笔记同步到 Notion，支持双向同步和自动同步',
            onTap: () {
              context.push('/settings/notion-settings');
            },
          ),

          // 启动锁：测试阶段，先从「设置 → 通用」挪到实验室。
          MenuRow(
            icon: Icons.lock_outline_rounded,
            title: l10n?.appLock ?? '启动锁',
            subtitle: l10n?.appLockEntrySubtitle ?? '密码、图案或指纹',
            onTap: () => context.push('/settings/security'),
          ),
        ],
      ),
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
