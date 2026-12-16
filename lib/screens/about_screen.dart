import 'dart:async';

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:inkpaper/config/app_config.dart';
import 'package:inkpaper/l10n/app_localizations_simple.dart';
import 'package:inkpaper/services/app_info_service.dart';
import 'package:inkpaper/services/update_check_diagnostics.dart';
import 'package:inkpaper/services/update_check_service.dart';
import 'package:inkpaper/themes/app_theme.dart';
import 'package:inkpaper/utils/support_email.dart';
import 'package:inkpaper/widgets/menu_list.dart';
import 'package:inkpaper/widgets/update_dialog.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

class AboutScreen extends StatelessWidget {
  const AboutScreen({super.key});

  Future<void> _launchURL(String url) async {
    final uri = Uri.parse(url);
    if (await canLaunchUrl(uri)) {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDarkMode = theme.brightness == Brightness.dark;
    final secondaryTextColor = isDarkMode
        ? AppTheme.darkTextSecondaryColor
        : AppTheme.textSecondaryColor;
    return Scaffold(
      backgroundColor: theme.colorScheme.surface,
      appBar: AppBar(
        backgroundColor: theme.colorScheme.surface,
        automaticallyImplyLeading: false,
        leading: IconButton(
          icon: const Icon(Icons.arrow_back),
          onPressed: () => context.pop(),
        ),
        title: Text(
          AppLocalizationsSimple.of(context)?.aboutUs ?? '关于 InkPaper',
          style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w500),
        ),
        centerTitle: true,
      ),
      body: SingleChildScrollView(
        child: Column(
          children: [
            // 应用介绍
            Container(
              margin: const EdgeInsets.fromLTRB(16, 16, 16, 24),
              padding: const EdgeInsets.all(24),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(
                        Icons.info_outline,
                        color: secondaryTextColor,
                        size: 20,
                      ),
                      const SizedBox(width: 10),
                      Text(
                        AppLocalizationsSimple.of(context)?.aboutInkPaper ??
                            '关于InkPaper',
                        style: TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w600,
                          color: secondaryTextColor,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  Text(
                    AppLocalizationsSimple.of(context)?.appIntroduction ??
                        'InkPaper 是一款本地优先的 Android 笔记应用。笔记、标签和附件都保存在你自己的手机上，不需要账号，也不会自己联网；需要备份或换设备时，可以导出加密 ZIP 或同步到 WebDAV。',
                    style: const TextStyle(
                      fontSize: 15,
                      height: 1.6,
                      color: Color(0xFF666666),
                    ),
                  ),
                  const SizedBox(height: 16),
                  Text(
                    AppLocalizationsSimple.of(context)?.technicalDetails ??
                        '当前只发布 Android 版本。应用提供富文本式编辑、Markdown 渲染、图片、标签、搜索、提醒、随机回顾、WebDAV 备份、导入导出和可选 AI 功能。',
                    style: const TextStyle(
                      fontSize: 15,
                      height: 1.6,
                      color: Color(0xFF666666),
                    ),
                  ),
                  const SizedBox(height: 16),
                  Text(
                    AppLocalizationsSimple.of(context)?.securityCommitment ??
                        '笔记、标签和附件都保存在这台手机上，卸载或清除数据会一并删除；WebDAV 备份与 AI 相关配置由你主动设置，只有你自己打开的联网功能才会发请求。',
                    style: const TextStyle(
                      fontSize: 15,
                      height: 1.6,
                      color: Color(0xFF666666),
                    ),
                  ),
                ],
              ),
            ),

            // 核心功能
            Container(
              margin: const EdgeInsets.fromLTRB(16, 0, 16, 24),
              padding: const EdgeInsets.all(24),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(
                        Icons.star_outline,
                        color: secondaryTextColor,
                        size: 20,
                      ),
                      const SizedBox(width: 10),
                      Text(
                        AppLocalizationsSimple.of(context)?.coreFeaturesTitle ??
                            '核心功能',
                        style: TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w600,
                          color: secondaryTextColor,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  Text(
                    AppLocalizationsSimple.of(context)?.appTechDescription ??
                        '这些是当前版本已经开放的主要能力。全部数据都在本机数据库里，备份与恢复通过本地 ZIP 或 WebDAV 完成。',
                    style: const TextStyle(
                      fontSize: 15,
                      height: 1.6,
                      color: Color(0xFF666666),
                    ),
                  ),
                  const SizedBox(height: 16),
                  Wrap(
                    spacing: 12,
                    runSpacing: 12,
                    children: [
                      _buildFeatureTag(
                        context,
                        '本地优先存储',
                        Icons.verified_outlined,
                      ),
                      _buildFeatureTag(
                        context,
                        'WebDAV 备份',
                        Icons.cloud_queue_outlined,
                      ),
                      _buildFeatureTag(
                        context,
                        AppLocalizationsSimple.of(context)?.markdownSupport ??
                            'Markdown支持',
                        Icons.code,
                      ),
                      _buildFeatureTag(
                        context,
                        AppLocalizationsSimple.of(context)
                                ?.intelligentTagSystem ??
                            '层级标签',
                        Icons.local_offer_outlined,
                      ),
                      _buildFeatureTag(
                        context,
                        AppLocalizationsSimple.of(context)?.fullTextSearch ??
                            '全文搜索',
                        Icons.search_outlined,
                      ),
                      _buildFeatureTag(
                        context,
                        AppLocalizationsSimple.of(context)
                                ?.randomReviewFeature ??
                            '随机回顾',
                        Icons.shuffle_outlined,
                      ),
                      _buildFeatureTag(
                        context,
                        AppLocalizationsSimple.of(context)?.dataStatistics ??
                            '数据统计',
                        Icons.analytics_outlined,
                      ),
                      _buildFeatureTag(
                        context,
                        AppLocalizationsSimple.of(context)?.realtimeSync ??
                            '本地优先',
                        Icons.sync_outlined,
                      ),
                      _buildFeatureTag(
                        context,
                        AppLocalizationsSimple.of(context)?.localEncryption ??
                            '本地加密',
                        Icons.security_outlined,
                      ),
                      _buildFeatureTag(
                        context,
                        AppLocalizationsSimple.of(context)?.multiTheme ??
                            '多主题切换',
                        Icons.palette_outlined,
                      ),
                      _buildFeatureTag(
                        context,
                        '移动端和桌面端',
                        Icons.devices_outlined,
                      ),
                      _buildFeatureTag(
                        context,
                        AppLocalizationsSimple.of(context)?.offlineUse ??
                            '离线使用',
                        Icons.offline_bolt_outlined,
                      ),
                      _buildFeatureTag(
                        context,
                        AppLocalizationsSimple.of(context)?.dataExport ??
                            '数据导出',
                        Icons.download_outlined,
                      ),
                      _buildFeatureTag(
                        context,
                        AppLocalizationsSimple.of(context)?.imageManagement ??
                            '图片管理',
                        Icons.image_outlined,
                      ),
                      _buildFeatureTag(
                        context,
                        AppLocalizationsSimple.of(context)?.privateDeployment ??
                            '私有化部署',
                        Icons.cloud_outlined,
                      ),
                    ],
                  ),
                ],
              ),
            ),

            // 联系方式
            Container(
              margin: const EdgeInsets.fromLTRB(16, 0, 16, 24),
              padding: const EdgeInsets.all(24),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(
                        Icons.phone_outlined,
                        color: secondaryTextColor,
                        size: 20,
                      ),
                      const SizedBox(width: 10),
                      Text(
                        AppLocalizationsSimple.of(context)?.contactUs ?? '联系我们',
                        style: TextStyle(
                          fontSize: 18,
                          fontWeight: FontWeight.w600,
                          color: secondaryTextColor,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  Text(
                    AppLocalizationsSimple.of(context)?.contactMessage ??
                        '我们非常重视用户的反馈和建议。如果您有任何问题、意见或合作意向，请随时与我们联系。',
                    style: const TextStyle(
                      fontSize: 15,
                      height: 1.6,
                      color: Color(0xFF666666),
                    ),
                  ),
                  const SizedBox(height: 16),
                  _buildContactItem(
                    icon: Icons.email_outlined,
                    label: AppLocalizationsSimple.of(context)?.emailAddress ??
                        '电子邮件',
                    value: AppConfig.supportEmail,
                    onTap: () => openSupportEmail(context),
                  ),
                  const SizedBox(height: 8),
                  _buildContactItem(
                    icon: Icons.code_outlined,
                    label: AppLocalizationsSimple.of(context)?.openSourceRepo ??
                        '开源仓库',
                    value: AppConfig.githubRepo,
                    onTap: () => _launchURL(AppConfig.githubRepo),
                  ),
                  const SizedBox(height: 8),
                  _buildContactItem(
                    icon: Icons.feedback_outlined,
                    label:
                        AppLocalizationsSimple.of(context)?.feedback ?? '意见反馈',
                    value: '问题和建议直达',
                    onTap: () => context.push('/feedback'),
                  ),
                  const SizedBox(height: 8),
                  _buildContactItem(
                    icon: Icons.favorite_border_rounded,
                    label: '赞助捐赠',
                    value: '支持 InkPaper 持续开发',
                    onTap: () => context.push('/settings/donate'),
                  ),
                  const SizedBox(height: 8),
                  // 隐私政策入口（V1.1 新增）：用户体验改善计划的告知页会链接到
                  // 这里。放在「关于」里而不是新建页面，是为了不改变现有导航结构。
                  _buildContactItem(
                    icon: Icons.privacy_tip_outlined,
                    label: '隐私政策',
                    value: '了解我们收集什么、如何使用',
                    onTap: () => context.push('/settings/privacy'),
                  ),
                ],
              ),
            ),

            // 底部：版本号 + 检查更新（数据源是 GitHub Release）
            const _UpdateCheckFooter(),
          ],
        ),
      ),
    );
  }

  Widget _buildFeatureTag(BuildContext context, String label, IconData icon) {
    final isDarkMode = Theme.of(context).brightness == Brightness.dark;
    final fill = isDarkMode
        ? Colors.white.withValues(alpha: 0.06)
        : Colors.black.withValues(alpha: 0.04);
    final textColor = isDarkMode
        ? AppTheme.darkTextSecondaryColor
        : AppTheme.textSecondaryColor;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: fill,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            icon,
            size: 14,
            color: textColor,
          ),
          const SizedBox(width: 8),
          Text(
            label,
            style: TextStyle(
              fontSize: 14,
              fontWeight: FontWeight.w500,
              color: textColor,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildContactItem({
    required IconData icon,
    required String label,
    required String value,
    required VoidCallback onTap,
  }) =>
      MenuRow(
        icon: icon,
        title: label,
        subtitle: value,
        trailingIcon: Icons.open_in_new_rounded,
        onTap: onTap,
      );
}

/// 关于页底部：本地版本号 + 「检查更新」+ 上次检查结论。
///
/// 检查走 Gitee 优先、GitHub 兜底的 `releases/latest`，拿到 tag 与本机版本比
/// 大小；有新版本时弹出统一的更新弹窗 —— 下载进度、取消、重试、拉起系统安装
/// 器都在那个弹窗里完成，不再把用户丢给浏览器。
///
/// 最下面那行是诊断：开屏检查有五道闸（首启、节流、网络失败、版本没变、
/// 点过稍后再说），命中任何一道都静默跳过，用户只会觉得「怎么不提示我」。
/// 把上次结论摆出来，这类问题就不用再靠猜。
class _UpdateCheckFooter extends StatefulWidget {
  const _UpdateCheckFooter();

  @override
  State<_UpdateCheckFooter> createState() => _UpdateCheckFooterState();
}

class _UpdateCheckFooterState extends State<_UpdateCheckFooter> {
  final UpdateCheckService _service = UpdateCheckService();
  bool _checking = false;
  int _versionTaps = 0;
  UpdateCheckDiagnostics _diagnostics = const UpdateCheckDiagnostics();

  @override
  void initState() {
    super.initState();
    unawaited(_refreshDiagnostics());
  }

  @override
  void dispose() {
    _service.dispose();
    super.dispose();
  }

  Future<void> _refreshDiagnostics() async {
    final snapshot = await UpdateCheckDiagnostics.load();
    if (!mounted) {
      return;
    }
    setState(() => _diagnostics = snapshot);
  }

  void _showMessage(String text) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _tapVersion() async {
    if (++_versionTaps != 5) {
      return;
    }
    try {
      final prefs = await SharedPreferences.getInstance();
      if (prefs.getBool(AppConfig.prefKeyGiteeDownloads) != true) {
        await prefs.setBool(AppConfig.prefKeyGiteeDownloads, true);
      }
      if (mounted) {
        _showMessage('已启用 Gitee 下载源');
      }
    } finally {
      _versionTaps = 0;
    }
  }

  Future<void> _checkForUpdates() async {
    if (_checking) {
      return;
    }
    setState(() => _checking = true);
    try {
      final result = await _service.check();
      // 手动点的这一轮也要留痕，否则诊断里会一直显示上一条旧结论。
      await UpdateCheckDiagnostics.recordSuccess(result, auto: false);
      await _refreshDiagnostics();
      if (!mounted) {
        return;
      }
      if (result.hasUpdate) {
        Future<void>? postpone;
        await showUpdateDialog(
          context,
          result,
          onPostpone: () {
            postpone =
                UpdateCheckDiagnostics.recordSkipped(result.latestVersion);
          },
        );
        if (postpone != null) {
          await postpone;
          await _refreshDiagnostics();
        }
      } else {
        _showMessage('已是最新版本 v${result.currentVersion}');
      }
    } on UpdateCheckException catch (e) {
      await UpdateCheckDiagnostics.recordFailure(
        e.message,
        auto: false,
        currentVersion: AppInfoService.version,
      );
      await _refreshDiagnostics();
      if (!mounted) {
        return;
      }
      _showMessage('检查更新失败：${e.message}');
    } finally {
      if (mounted) {
        setState(() => _checking = false);
      }
    }
  }

  Future<void> _clearSkipped() async {
    await UpdateCheckDiagnostics.clearSkipped();
    await _refreshDiagnostics();
    if (!mounted) {
      return;
    }
    _showMessage('已恢复提醒，下次检查会重新提示这个版本');
  }

  @override
  Widget build(BuildContext context) {
    final accentColor = Theme.of(context).brightness == Brightness.dark
        ? AppTheme.darkTextSecondaryColor
        : AppTheme.textSecondaryColor;
    final skippedHint = _diagnostics.skippedHint;
    return Container(
      margin: const EdgeInsets.only(bottom: 32),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          InkWell(
            onTap: _tapVersion,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: Text(
                '版本 ${AppConfig.getFullVersionInfo()}',
                style: const TextStyle(fontSize: 13, color: Color(0xFF999999)),
              ),
            ),
          ),
          TextButton.icon(
            onPressed: _checking ? null : _checkForUpdates,
            style: TextButton.styleFrom(foregroundColor: accentColor),
            icon: _checking
                ? SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: accentColor,
                    ),
                  )
                : const Icon(Icons.system_update_alt, size: 16),
            label: Text(
              _checking ? '检查中…' : '检查更新',
              style: TextStyle(fontSize: 13, color: accentColor),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24),
            child: Text(
              _diagnostics.describe(currentVersion: AppInfoService.version),
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 11, color: Color(0xFF9E9E9E)),
            ),
          ),
          if (skippedHint != null)
            TextButton(
              onPressed: _clearSkipped,
              style: TextButton.styleFrom(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
                minimumSize: Size.zero,
                tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              ),
              child: Text(
                '$skippedHint · 恢复提醒',
                style: const TextStyle(fontSize: 11, color: Color(0xFF9E9E9E)),
              ),
            ),
        ],
      ),
    );
  }
}
