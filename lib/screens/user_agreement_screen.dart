import 'package:flutter/material.dart';
import 'package:inkpaper/config/app_config.dart';
import 'package:inkpaper/screens/settings_navigation.dart';
import 'package:inkpaper/utils/support_email.dart';
import 'package:inkpaper/widgets/settings_icons.dart';
import 'package:inkpaper/widgets/settings_kit.dart';

/// 设置 → 支持 → 用户协议（也是首次启动「用户服务协议和隐私政策」页里
/// 《用户协议》链接的目标）。
///
/// 内容与官网 `docs/site/agreement.html` 的 2026-06-22 版一致。⚠️ 与隐私政策
/// 同样，本页是与客户端同步维护的实现口径文本，不是法务审核稿；正式文本以
/// 官网公示版本为准。
class UserAgreementScreen extends StatelessWidget {
  const UserAgreementScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return SettingsScaffold(
      title: '用户协议',
      showBack: false,
      actions: [
        CloseButton(onPressed: () => closeSettingsDestination(context)),
      ],
      children: [
        const SettingsInfo(
          '使用 InkPaper 即表示你已阅读并同意本协议和《隐私政策》。如果你不同意，请停止使用并卸载应用。',
        ),
        const _Section(
          title: '服务说明',
          paragraphs: [
            'InkPaper 是面向个人记录的本地优先 Android 笔记应用，提供笔记创建、编辑、标签、图片、离线记录、备份、导入导出、提醒和可选 AI 辅助功能。笔记保存在本机，不进行服务器同步。此前使用过 Memos 的用户，可以主动发起一次只读导入，把旧笔记取回本机。',
          ],
        ),
        const _Section(
          title: '用户责任',
          paragraphs: [
            '你应确保 Memos 访问令牌、AI API Key 和 WebDAV 备份密码安全；对通过应用创建、导入和备份的内容负责；不得使用本应用从事违法、有害或侵犯他人权益的活动。',
          ],
        ),
        const _Section(
          title: '数据所有权',
          paragraphs: [
            '你的笔记和附件归你所有。应用不会声明对你的内容拥有权利。你应自行备份重要数据；Memos 服务、WebDAV、AI 或其他第三方服务中的数据安全和可用性，分别由对应服务规则、服务提供方或你本人负责。',
          ],
        ),
        const _Section(
          title: '账号与数据删除',
          paragraphs: [
            '本机数据可以直接在应用内删除，卸载应用也会清空本机数据。早期注册过 InkPaper 官方服务器账号的用户，账号体系已下线、不再同步，如需删除账号数据可通过「关于 → 账号与数据删除」页面发起申请并完成身份确认。Memos 服务、WebDAV、AI 或其他第三方服务中的账号和数据，应在对应服务中处理。',
          ],
        ),
        const _Section(
          title: '免责声明',
          paragraphs: [
            '本应用按现状提供。我们会尽力提升稳定性，但不保证服务不中断、无错误或完全满足你的特定需求。因网络、服务器、第三方服务、误操作或未备份造成的数据损失，由用户自行承担。',
          ],
        ),
        const _Section(
          title: '协议更新',
          paragraphs: [
            '我们可能更新本协议或隐私政策。重大变更会在应用内提示，并可能要求你重新同意后继续使用。',
          ],
        ),
        SettingsSection(
          children: [
            SettingsRow(
              glyph: SettingsGlyph.email,
              title: '电子邮件',
              subtitle: AppConfig.supportEmail,
              onTap: () => openSupportEmail(context),
            ),
          ],
        ),
        const SettingsInfo(
          '本页面说明与客户端实现保持一致，随功能变更同步更新。正式发布文本以应用商店与官网公示版本为准。',
        ),
      ],
    );
  }
}

/// 带标题的说明段落，沿用纸本目录的分组标题 + 正文排版（与隐私政策页同款）。
class _Section extends StatelessWidget {
  const _Section({
    required this.title,
    required this.paragraphs,
  });

  final String title;
  final List<String> paragraphs;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final bodyStyle = TextStyle(
      fontSize: 14,
      height: 1.75,
      color: colors.onSurface.withValues(alpha: 0.72),
    );
    return SettingsSection(
      title: title,
      divided: false,
      children: [
        for (final text in paragraphs)
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 12, 4, 0),
            child: Text(text, style: bodyStyle),
          ),
      ],
    );
  }
}
