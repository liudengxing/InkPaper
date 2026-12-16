import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:inkpaper/services/analytics/analytics_coordinator.dart';
import 'package:inkpaper/themes/app_theme.dart';

/// 「InkPaper 用户体验改善计划」的首次告知页（任务书 V1.1 §3.2 / §3.3）。
///
/// 设计要点：
/// - **不默认勾选、不默认同意**：页面没有任何预选状态，用户必须显式点按钮。
/// - **不作为使用前置条件**：两个按钮视觉层级区分主次，但都能正常离开本页；
///   关闭/返回同样离开，且不阻断任何笔记功能。
/// - **不反复弹窗**：无论用户选了哪个，离开后都会落一个终态（accepted/declined），
///   之后由 `AnalyticsCoordinator.start()` 的授权检查决定是否还要展示本页。
/// - 复用现有视觉体系（[AppTheme] 主色 + 卡片式圆角），不引入新的设计语言。
///
/// 页面本身不写任何统计逻辑，只调用 [AnalyticsCoordinator] 的两个方法。
class AnalyticsConsentScreen extends StatefulWidget {
  const AnalyticsConsentScreen({super.key});

  @override
  State<AnalyticsConsentScreen> createState() => _AnalyticsConsentScreenState();
}

class _AnalyticsConsentScreenState extends State<AnalyticsConsentScreen> {
  bool _busy = false;

  Future<void> _accept() async {
    if (_busy) {
      return;
    }
    setState(() => _busy = true);
    await AnalyticsCoordinator.instance.grantConsent();
    if (!mounted) {
      return;
    }
    context.go('/');
  }

  Future<void> _decline() async {
    if (_busy) {
      return;
    }
    setState(() => _busy = true);
    // 用户明确点「暂不参与」：记录为 declined。此时本机还没有统计库，清理会先
    // 看文件在不在——不能为了「清空」把 analytics.db 打开并建出来。
    // 首次提示时本机通常还没有身份与队列，真正要确认的只是「选择记住了没有」；
    // 清理失败不该被说成「选择没保存」。
    final report =
        await AnalyticsCoordinator.instance.withdrawConsentDetailed();
    if (!mounted) {
      return;
    }
    if (!report.consentPersisted) {
      // 没记住这次选择就离开，等于什么都没答应过：留在页面上让用户重试。
      setState(() => _busy = false);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('未能保存你的选择，请重试')),
      );
      return;
    }
    context.go('/');
  }

  /// 返回键 / 手势退出：视为未同意，同样记下「问过了」，避免下次重复弹窗。
  Future<void> _dismiss() async {
    await AnalyticsCoordinator.instance.dismissConsentPrompt();
    if (!mounted) {
      return;
    }
    if (context.canPop()) {
      context.pop();
    } else {
      context.go('/');
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final surface = isDark ? AppTheme.darkBackgroundColor : Colors.white;

    return PopScope(
      // 允许返回，但必须先落「已问过」的状态，否则下次启动会再弹一次。
      onPopInvokedWithResult: (didPop, result) {
        if (didPop) {
          return;
        }
        _dismiss();
      },
      child: Scaffold(
        backgroundColor: surface,
        body: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 640),
              child: Column(
                children: [
                  Expanded(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.fromLTRB(24, 32, 24, 16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          _buildHeader(context, isDark),
                          const SizedBox(height: 28),
                          _buildIntro(context),
                          const SizedBox(height: 24),
                          _buildCollectedSection(context),
                          const SizedBox(height: 20),
                          _buildNotCollectedSection(context),
                          const SizedBox(height: 20),
                          _buildFooter(context),
                        ],
                      ),
                    ),
                  ),
                  _buildActions(context),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildHeader(BuildContext context, bool isDark) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          width: 44,
          height: 44,
          decoration: BoxDecoration(
            color: AppTheme.primaryColor.withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(12),
          ),
          child: const Icon(
            Icons.auto_awesome_outlined,
            color: AppTheme.primaryColor,
            size: 24,
          ),
        ),
        const SizedBox(width: 14),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '让小纸变得更好',
                style: TextStyle(
                  fontSize: 22,
                  height: 1.3,
                  fontWeight: FontWeight.w700,
                  color: isDark ? Colors.white : AppTheme.textPrimaryColor,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                'InkPaper 用户体验改善计划',
                style: TextStyle(
                  fontSize: 13,
                  height: 1.4,
                  color: isDark
                      ? AppTheme.darkTimestampColor
                      : AppTheme.textSecondaryColor,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildIntro(BuildContext context) {
    const paragraphs = <String>[
      '感谢你使用小纸笔记。',
      '作为一款持续维护的个人开发者产品，我希望能够了解大家的整体使用情况，让后续的功能改进更加有方向。',
      '如果你愿意参与，我们会收集少量基础使用统计，帮助我们了解产品的整体使用情况。',
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final text in paragraphs)
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: _bodyText(context, text),
          ),
      ],
    );
  }

  Widget _buildCollectedSection(BuildContext context) {
    return _card(
      context,
      title: '参与计划后，我们会收集：',
      icon: Icons.check_circle_outline_rounded,
      accent: AppTheme.primaryColor,
      items: const <String>[
        '随机生成的安装实例标识',
        '安装及每日活跃统计事件',
        'APP 版本、平台和事件时间',
      ],
    );
  }

  Widget _buildNotCollectedSection(BuildContext context) {
    return _card(
      context,
      title: '我们不会通过统计接口主动上传：',
      icon: Icons.block_rounded,
      accent: AppTheme.textTertiaryColor,
      items: const <String>[
        '笔记标题、正文和图片',
        '标签名称、搜索关键词和待办内容',
        '设备硬件标识',
        '用户账号信息',
      ],
    );
  }

  Widget _buildFooter(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _bodyText(
          context,
          '这些数据仅用于统计整体安装量和每日活跃情况，不用于分析你的具体笔记或操作轨迹。',
        ),
        const SizedBox(height: 12),
        _bodyText(
          context,
          '统计数据由腾讯云 CloudBase 提供云端处理服务，当前部署地域为上海。',
        ),
        const SizedBox(height: 12),
        _bodyText(
          context,
          '参与完全自愿，不参与不影响任何功能。你可以随时在设置中退出。',
        ),
        const SizedBox(height: 16),
        // 隐私政策入口：复用现有关于页里的隐私说明位置，不新建独立页面。
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton.icon(
            onPressed: () => context.push('/settings/about'),
            icon: const Icon(Icons.privacy_tip_outlined, size: 16),
            label: const Text('详细信息请查看《隐私政策》'),
            style: TextButton.styleFrom(
              padding: EdgeInsets.zero,
              minimumSize: const Size(0, 32),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
              foregroundColor: AppTheme.primaryColor,
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildActions(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      padding: const EdgeInsets.fromLTRB(24, 8, 24, 20),
      decoration: BoxDecoration(
        color: isDark ? AppTheme.darkBackgroundColor : Colors.white,
        border: Border(
          top: BorderSide(
            color: isDark ? Colors.white10 : AppTheme.dividerColor,
          ),
        ),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SizedBox(
            width: double.infinity,
            height: 48,
            child: FilledButton(
              onPressed: _busy ? null : _accept,
              style: FilledButton.styleFrom(
                backgroundColor: AppTheme.primaryColor,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
              child: _busy
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: Colors.white,
                      ),
                    )
                  : const Text(
                      '参与体验改善计划',
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
            ),
          ),
          const SizedBox(height: 8),
          SizedBox(
            width: double.infinity,
            height: 44,
            child: TextButton(
              onPressed: _busy ? null : _decline,
              style: TextButton.styleFrom(
                foregroundColor: isDark
                    ? AppTheme.darkTimestampColor
                    : AppTheme.textSecondaryColor,
              ),
              child: const Text('暂不参与', style: TextStyle(fontSize: 15)),
            ),
          ),
        ],
      ),
    );
  }

  Widget _bodyText(BuildContext context, String text) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Text(
      text,
      style: TextStyle(
        fontSize: 14,
        height: 1.65,
        color:
            isDark ? AppTheme.darkTimestampColor : AppTheme.textSecondaryColor,
      ),
    );
  }

  Widget _card(
    BuildContext context, {
    required String title,
    required IconData icon,
    required Color accent,
    required List<String> items,
  }) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
      decoration: BoxDecoration(
        color: isDark
            ? Colors.white.withValues(alpha: 0.04)
            : AppTheme.backgroundColor,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 16, color: accent),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  title,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: isDark ? Colors.white : AppTheme.textPrimaryColor,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          for (final item in items)
            Padding(
              padding: const EdgeInsets.only(left: 22, top: 4),
              child: Text(
                '· $item',
                style: TextStyle(
                  fontSize: 13,
                  height: 1.5,
                  color: isDark
                      ? AppTheme.darkTimestampColor
                      : AppTheme.textSecondaryColor,
                ),
              ),
            ),
        ],
      ),
    );
  }
}
