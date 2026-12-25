import 'dart:async';

import 'package:flutter/material.dart';
import 'package:inkpaper/config/app_config.dart';
import 'package:inkpaper/l10n/app_localizations_simple.dart';
import 'package:inkpaper/platform/app_storage.dart';
import 'package:inkpaper/platform/desktop_diagnostics_service.dart';
import 'package:inkpaper/platform/desktop_update_service.dart';
import 'package:inkpaper/platform/platform_capabilities.dart';
import 'package:inkpaper/screens/settings_navigation.dart';
import 'package:inkpaper/services/app_info_service.dart';
import 'package:inkpaper/services/update_check_diagnostics.dart';
import 'package:inkpaper/services/update_check_service.dart';
import 'package:inkpaper/utils/snackbar_utils.dart';
import 'package:inkpaper/utils/support_email.dart';
import 'package:inkpaper/widgets/desktop_update_dialog.dart';
import 'package:inkpaper/widgets/settings_icons.dart';
import 'package:inkpaper/widgets/settings_kit.dart';
import 'package:inkpaper/widgets/update_dialog.dart';
import 'package:path/path.dart' as p;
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
    final l10n = AppLocalizationsSimple.of(context);
    final colors = Theme.of(context).colorScheme;
    final bodyStyle = TextStyle(
      fontSize: 14,
      height: 1.75,
      color: colors.onSurface.withValues(alpha: 0.72),
    );

    return SettingsScaffold(
      title: l10n?.aboutUs ?? '关于 InkPaper',
      // 整页作为单个列表项构建：版本号与检查更新在页面底部，需要屏外也能被找到（读屏与测试都依赖它）。
      children: [
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // 应用介绍：说明文字直接排在分组里，不再套卡片或彩底。
            SettingsSection(
              title: l10n?.aboutInkPaper ?? '关于InkPaper',
              divided: false,
              children: [
                _paragraph(
                  l10n?.appIntroduction ??
                      'InkPaper 是一款本地优先的 Android 笔记应用。笔记、标签和附件都保存在你自己的手机上，不需要账号，也不会自己联网；需要备份或换设备时，可以导出加密 ZIP 或同步到 WebDAV。',
                  bodyStyle,
                ),
                _paragraph(
                  l10n?.technicalDetails ??
                      '当前只发布 Android 版本。应用提供富文本式编辑、Markdown 渲染、图片、标签、搜索、提醒、随机回顾、WebDAV 备份、导入导出和可选 AI 功能。',
                  bodyStyle,
                ),
                _paragraph(
                  l10n?.securityCommitment ??
                      '笔记、标签和附件都保存在这台手机上，卸载或清除数据会一并删除；WebDAV 备份与 AI 相关配置由你主动设置，只有你自己打开的联网功能才会发请求。',
                  bodyStyle,
                ),
              ],
            ),

            // 核心功能：一段说明 + 一组纯文字目录行，行内只留图标与名称。
            SettingsSection(
              title: l10n?.coreFeaturesTitle ?? '核心功能',
              divided: false,
              children: [
                _paragraph(
                  l10n?.appTechDescription ??
                      '这些是当前版本已经开放的主要能力。全部数据都在本机数据库里，备份与恢复通过本地 ZIP 或 WebDAV 完成。',
                  bodyStyle,
                ),
              ],
            ),
            SettingsSection(
              children: [
                _featureRow(SettingsGlyph.checkCircle, '本地优先存储'),
                _featureRow(SettingsGlyph.cloud, 'WebDAV 备份'),
                _featureRow(
                  SettingsGlyph.code,
                  l10n?.markdownSupport ?? 'Markdown支持',
                ),
                _featureRow(
                  SettingsGlyph.tag,
                  l10n?.intelligentTagSystem ?? '层级标签',
                ),
                _featureRow(
                  SettingsGlyph.filter,
                  l10n?.fullTextSearch ?? '全文搜索',
                ),
                _featureRow(
                  SettingsGlyph.shuffle,
                  l10n?.randomReviewFeature ?? '随机回顾',
                ),
                _featureRow(
                  SettingsGlyph.gauge,
                  l10n?.dataStatistics ?? '数据统计',
                ),
                _featureRow(
                  SettingsGlyph.refresh,
                  l10n?.realtimeSync ?? '本地优先',
                ),
                _featureRow(
                  SettingsGlyph.shield,
                  l10n?.localEncryption ?? '本地加密',
                ),
                _featureRow(
                  SettingsGlyph.theme,
                  l10n?.multiTheme ?? '多主题切换',
                ),
                _featureRow(SettingsGlyph.devices, '移动端和桌面端'),
                _featureRow(
                  SettingsGlyph.bolt,
                  l10n?.offlineUse ?? '离线使用',
                ),
                _featureRow(
                  SettingsGlyph.download,
                  l10n?.dataExport ?? '数据导出',
                ),
                _featureRow(
                  SettingsGlyph.image,
                  l10n?.imageManagement ?? '图片管理',
                ),
                _featureRow(
                  SettingsGlyph.server,
                  l10n?.privateDeployment ?? '私有化部署',
                ),
              ],
            ),

            // 联系方式：说明文字 + 目录行（邮件 / 仓库 / 反馈 / 捐赠 / 隐私）。
            SettingsSection(
              title: l10n?.contactUs ?? '联系我们',
              divided: false,
              children: [
                _paragraph(
                  l10n?.contactMessage ??
                      '我们非常重视用户的反馈和建议。如果您有任何问题、意见或合作意向，请随时与我们联系。',
                  bodyStyle,
                ),
              ],
            ),
            SettingsSection(
              children: [
                SettingsRow(
                  glyph: SettingsGlyph.email,
                  title: l10n?.emailAddress ?? '电子邮件',
                  subtitle: AppConfig.supportEmail,
                  onTap: () => openSupportEmail(context),
                ),
                SettingsRow(
                  glyph: SettingsGlyph.code,
                  title: l10n?.openSourceRepo ?? '开源仓库',
                  subtitle: AppConfig.githubRepo,
                  onTap: () => _launchURL(AppConfig.githubRepo),
                ),
                SettingsRow(
                  glyph: SettingsGlyph.editNote,
                  title: l10n?.feedback ?? '意见反馈',
                  subtitle: '问题和建议直达',
                  onTap: () => pushSettingsDestination(context, '/feedback'),
                ),
                SettingsRow(
                  glyph: SettingsGlyph.heart,
                  title: '赞助捐赠',
                  subtitle: '支持 InkPaper 持续开发',
                  onTap: () =>
                      pushSettingsDestination(context, '/settings/donate'),
                ),
                // 隐私政策入口（V1.1 新增）：用户体验改善计划的告知页会链接到
                // 这里。放在「关于」里而不是新建页面，是为了不改变现有导航结构。
                SettingsRow(
                  glyph: SettingsGlyph.shield,
                  title: '隐私政策',
                  subtitle: '了解我们收集什么、如何使用',
                  onTap: () =>
                      pushSettingsDestination(context, '/settings/privacy'),
                ),
              ],
            ),

            // 底部：版本号 + 检查更新（数据源是 GitHub Release）
            const _UpdateCheckFooter(),
          ],
        ),
      ],
    );
  }

  Widget _paragraph(String text, TextStyle style) => Padding(
        padding: const EdgeInsets.fromLTRB(4, 12, 4, 0),
        child: Text(text, style: style),
      );

  Widget _featureRow(SettingsGlyph glyph, String label) => SettingsRow(
        glyph: glyph,
        title: label,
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
  bool _exportingDiagnostics = false;
  int _versionTaps = 0;
  UpdateCheckDiagnostics _diagnostics = const UpdateCheckDiagnostics();

  bool get _isWindowsDesktop => PlatformCapabilities.isWindows;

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
      if (_isWindowsDesktop) {
        await _checkDesktopUpdate();
        return;
      }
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

  Future<void> _checkDesktopUpdate() async {
    final result = await DesktopUpdateService.instance.checkForUpdate();
    if (!mounted) {
      return;
    }
    if (result.ok && result.info != null) {
      final info = result.info!;
      await UpdateCheckDiagnostics.recordSuccess(
        desktopUpdateInfoToCheckResult(info),
        auto: false,
      );
      await _refreshDiagnostics();
      if (!mounted) {
        return;
      }
      if (info.hasUpdate) {
        Future<void>? postpone;
        await showDesktopUpdateDialog(
          context,
          info,
          onPostpone: () {
            postpone = UpdateCheckDiagnostics.recordSkipped(info.latestVersion);
          },
        );
        if (postpone != null) {
          await postpone;
          await _refreshDiagnostics();
        }
      } else {
        _showMessage('已是最新版本 v${info.currentVersion}');
      }
      return;
    }
    if (result.cancelled) {
      _showMessage('已取消检查更新');
      return;
    }
    final message = result.error ?? '检查更新失败';
    await UpdateCheckDiagnostics.recordFailure(
      message,
      auto: false,
      currentVersion: AppInfoService.version,
    );
    await _refreshDiagnostics();
    if (!mounted) {
      return;
    }
    _showMessage('检查更新失败：$message');
  }

  Future<void> _exportDiagnostics() async {
    if (_exportingDiagnostics) {
      return;
    }
    setState(() => _exportingDiagnostics = true);
    try {
      final appData = await getAppDataDirectory();
      final result = await DesktopDiagnosticsService.instance.exportDiagnostics(
        outputDirectory: p.join(appData.path, 'diagnostics'),
      );
      if (!mounted) {
        return;
      }
      if (result.success && result.outputPath != null) {
        SnackBarUtils.showSuccess(
          context,
          '诊断日志已导出：${result.outputPath}',
          duration: const Duration(milliseconds: 4200),
        );
      } else {
        SnackBarUtils.showError(
          context,
          '导出诊断日志失败：${result.error ?? '未知错误'}',
        );
      }
    } on Object catch (e) {
      if (mounted) {
        SnackBarUtils.showError(context, '导出诊断日志失败：$e');
      }
    } finally {
      if (mounted) {
        setState(() => _exportingDiagnostics = false);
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
    final skippedHint = _diagnostics.skippedHint;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SettingsSection(
          title: AppLocalizationsSimple.of(context)?.version ?? '版本',
          children: [
            SettingsRow(
              glyph: SettingsGlyph.info,
              title: '版本 ${AppConfig.getFullVersionInfo()}',
              onTap: _tapVersion,
              showChevron: false,
            ),
            SettingsRow(
              glyph: SettingsGlyph.refresh,
              title: _checking ? '检查中…' : '检查更新',
              onTap: _checking ? null : _checkForUpdates,
              trailing: _checking ? const SettingsRowSpinner() : null,
            ),
          ],
        ),
        SettingsInfo(
          _diagnostics.describe(currentVersion: AppInfoService.version),
        ),
        if (skippedHint != null)
          SettingsSection(
            children: [
              SettingsRow(
                glyph: SettingsGlyph.bell,
                title: '恢复提醒',
                subtitle: skippedHint,
                onTap: _clearSkipped,
              ),
            ],
          ),
        if (_isWindowsDesktop)
          SettingsSection(
            title: '帮助与诊断',
            children: [
              SettingsRow(
                glyph: SettingsGlyph.draft,
                title: _exportingDiagnostics ? '正在打包诊断日志…' : '导出诊断日志',
                subtitle: '打包脱敏环境信息、错误日志与同步冲突日志',
                onTap: _exportingDiagnostics ? null : _exportDiagnostics,
                trailing:
                    _exportingDiagnostics ? const SettingsRowSpinner() : null,
              ),
            ],
          ),
      ],
    );
  }
}
