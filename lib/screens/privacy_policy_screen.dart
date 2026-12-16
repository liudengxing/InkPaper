import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:inkpaper/config/app_config.dart';
import 'package:inkpaper/services/analytics/analytics_consent.dart';
import 'package:inkpaper/services/analytics/analytics_coordinator.dart';
import 'package:inkpaper/themes/app_theme.dart';
import 'package:inkpaper/utils/support_email.dart';
import 'package:inkpaper/widgets/menu_list.dart';

/// 设置 → 支持 → 隐私政策。
///
/// 内容与「用户体验改善计划」的收集范围**逐条对应**（任务书 V1.1 §10）：
/// 目的、字段、自愿参与与退出、CloudBase 服务提供方与上海地域、保存期限、
/// 退出后的数据处理。
///
/// ⚠️ 本文本是与代码同步维护的**实现口径说明**，不是经过法务审核的正式隐私
/// 政策。正式文本以发布渠道为准，二者不一致时以发布文本为准（见
/// `docs/云开发/匿名统计/统计隐私政策草稿.md` 的定稿清单）。
class PrivacyPolicyScreen extends StatelessWidget {
  const PrivacyPolicyScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final surface = isDark ? AppTheme.darkBackgroundColor : Colors.white;

    return Scaffold(
      backgroundColor: surface,
      appBar: AppBar(
        leading: CloseButton(onPressed: () => context.pop()),
        title: const Text('隐私政策'),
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
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
              children: [
                MenuSection(
                  title: '我们收集什么',
                  children: [
                    MenuRow(
                      icon: Icons.insights_outlined,
                      title: '用户体验改善计划',
                      subtitle: '仅在你主动参与后收集匿名使用统计',
                      onTap: () => context.push('/settings/experience-program'),
                    ),
                  ],
                ),
                const _Section(
                  title: '1. 收集目的',
                  paragraphs: [
                    'InkPaper 是一款本地优先的笔记应用，笔记数据默认保存在你的设备上。为了解产品的整体使用情况、判断后续功能改进方向，我们提供了「InkPaper 用户体验改善计划」（User Experience Improvement Program）。',
                    '该计划用于统计累计参与安装数量、每日新增安装数量与每日活跃安装数量，并作为后续留存分析的数据基础。',
                    '统计对象是安装实例，不是真实自然人数。我们不会把统计结果与你的身份、笔记内容或具体操作轨迹关联。',
                  ],
                ),
                const _Section(
                  title: '2. 收集字段',
                  paragraphs: [
                    '只有在你主动参与后，客户端才会生成并上传以下字段：',
                  ],
                  bullets: [
                    'event_type：事件类型，取值仅为 install（安装）或 active（每日活跃）',
                    'install_id：随机生成的安装实例标识（UUID v4）',
                    'platform：平台标识，当前固定为 android',
                    'app_version：APP 版本号',
                    'occurred_at：事件发生的真实时间',
                  ],
                ),
                const _Section(
                  title: '3. 我们不收集什么',
                  paragraphs: [
                    '以下内容不会通过统计接口上传：',
                  ],
                  bullets: [
                    '笔记标题、正文、图片与附件',
                    '标签名称、搜索关键词与待办内容',
                    '设备硬件标识（IMEI、Android ID、广告 ID 等）',
                    '用户账号信息（本应用没有注册和登录系统）',
                    '地理位置、通讯录、通话记录等系统隐私数据',
                  ],
                ),
                const _Section(
                  title: '4. 安装标识如何生成',
                  paragraphs: [
                    'install_id 是客户端随机生成的 UUID v4，不使用任何设备硬件标识或指纹，也不与任何账号绑定。',
                    '该标识保存在应用私有目录，并已排除在系统备份与换机迁移之外——恢复笔记到新设备后需要重新选择是否参与，新设备会获得全新的标识。',
                    '卸载重装或清除应用数据后，标识会被重新生成，旧标识不再可用。',
                  ],
                ),
                const _Section(
                  title: '5. 自愿参与与退出',
                  paragraphs: [
                    '参与完全自愿。不参与不影响任何功能，包括笔记的记录、搜索、导出与同步。',
                    '你可以随时在「设置 → 支持 → 隐私政策 → 用户体验改善计划」中关闭开关退出。',
                    '在你明确同意之前，客户端不会生成安装标识、不会产生统计事件、不会创建待上传队列，也不会向统计接口发起任何请求。',
                  ],
                ),
                const _Section(
                  title: '6. 退出后会发生什么',
                  paragraphs: [
                    '关闭开关后，客户端会立即：',
                  ],
                  bullets: [
                    '停止产生新的安装与活跃事件',
                    '取消已排期的后台上传任务',
                    '清空本地全部待上传的统计事件',
                    '删除当前安装标识',
                    '记录退出状态，之后不再统计',
                  ],
                ),
                const _Section(
                  title: '7. 云端服务与部署地域',
                  paragraphs: [
                    '统计数据由腾讯云 CloudBase 提供云端处理服务，当前部署地域为中国上海。数据传输使用 HTTPS 加密。',
                    '接口不需要用户认证，客户端不包含任何服务端密钥。',
                    '注意：退出计划后，已经上传到云端的历史统计记录不会自动删除。如需删除，请通过下方反馈渠道联系我们。',
                  ],
                ),
                const _Section(
                  title: '8. 数据保存期限',
                  paragraphs: [
                    '服务端统计数据的保存期限正在确认中。在正式期限确定前，我们不会作出具体年限承诺；确定后会更新本页。',
                    '本地待上传事件最多保留 30 天，队列上限 500 条，超出部分会被清理。',
                  ],
                ),
                const _Section(
                  title: '9. 数据安全',
                  paragraphs: [
                    '统计功能与笔记数据在物理上隔离：统计使用独立的本地数据库，不读写笔记主库，也不读取笔记内容。',
                    '统计功能出现任何故障都不会影响 APP 的核心功能与离线使用。',
                    '安装标识在日志中只记录前 8 位，不足以还原完整标识。',
                  ],
                ),
                const _Section(
                  title: '10. 问题反馈与数据删除请求',
                  paragraphs: [
                    '提交意见反馈时，我们会收到你填写的内容、可选联系方式、反馈类型、应用版本和平台。匿名反馈不附带安装标识。参与体验改善计划时会附带已有的安装标识，用于限制提交频率。',
                    '如对本政策有任何疑问，或希望删除已上传的统计数据，可通过下方渠道联系我们。',
                  ],
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                  child: Column(
                    children: [
                      MenuRow(
                        icon: Icons.email_outlined,
                        title: '电子邮件',
                        subtitle: AppConfig.supportEmail,
                        onTap: () => openSupportEmail(context),
                      ),
                      MenuRow(
                        icon: Icons.feedback_outlined,
                        title: '意见反馈',
                        subtitle: '问题和建议直达',
                        onTap: () => context.push('/feedback'),
                      ),
                    ],
                  ),
                ),
                const Padding(
                  padding: EdgeInsets.fromLTRB(20, 24, 20, 0),
                  child: Text(
                    '本页面说明与客户端实现保持一致，随功能变更同步更新。正式发布文本以应用商店与官网公示版本为准。',
                    style: TextStyle(
                      fontSize: 12,
                      height: 1.6,
                      color: AppTheme.textTertiaryColor,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 带标题的说明段落。
class _Section extends StatelessWidget {
  const _Section({
    required this.title,
    required this.paragraphs,
    this.bullets = const <String>[],
  });

  final String title;
  final List<String> paragraphs;
  final List<String> bullets;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final bodyColor =
        isDark ? AppTheme.darkTimestampColor : AppTheme.textSecondaryColor;
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 20, 20, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w600,
              color: isDark ? Colors.white : AppTheme.textPrimaryColor,
            ),
          ),
          const SizedBox(height: 8),
          for (final text in paragraphs)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(
                text,
                style: TextStyle(fontSize: 13.5, height: 1.7, color: bodyColor),
              ),
            ),
          for (final item in bullets)
            Padding(
              padding: const EdgeInsets.only(left: 4, bottom: 6),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(top: 1),
                    child: Text(
                      '· ',
                      style: TextStyle(fontSize: 13.5, color: bodyColor),
                    ),
                  ),
                  Expanded(
                    child: Text(
                      item,
                      style: TextStyle(
                        fontSize: 13.5,
                        height: 1.7,
                        color: bodyColor,
                      ),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

/// 设置里的「用户体验改善计划」页面（任务书 V1.1 §3.6）。
///
/// 开关状态必须与真实授权状态一致：开关的 value 来自
/// [AnalyticsCoordinator.isParticipationActive]，而不是本地 UI 状态；
/// 用户拨动后走协调器的授权流程，再重新读一次状态回填——不假设操作一定成功。
class ExperienceProgramScreen extends StatefulWidget {
  const ExperienceProgramScreen({super.key});

  @override
  State<ExperienceProgramScreen> createState() =>
      _ExperienceProgramScreenState();
}

class _ExperienceProgramScreenState extends State<ExperienceProgramScreen> {
  bool _enabled = false;
  bool _busy = true;
  ConsentState _consent = ConsentState.unknown;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final coordinator = AnalyticsCoordinator.instance;
    final consent = await coordinator.consentState();
    final enabled = await coordinator.isParticipationActive();
    if (!mounted) {
      return;
    }
    setState(() {
      _consent = consent;
      _enabled = enabled;
      _busy = false;
    });
  }

  Future<void> _toggle(bool next) async {
    if (_busy) {
      return;
    }
    final coordinator = AnalyticsCoordinator.instance;
    setState(() => _busy = true);

    if (next) {
      final report = await coordinator.grantConsentDetailed();
      if (mounted && !report.granted) {
        // 编译期总开关关闭 / 上一轮清理没做完：如实告知，不改 UI 状态。
        final blocked =
            report.status == AnalyticsGrantStatus.blockedByPendingCleanup;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              blocked ? '上一次退出的数据还没清理完，请稍后重试' : '当前版本未开放统计功能',
            ),
          ),
        );
      }
    } else {
      final report = await coordinator.withdrawConsentDetailed();
      if (mounted && !report.fullyComplete) {
        // 两种「没完全成功」必须分开说：授权没记住，和清理没做完，用户看到
        // 的后果不一样（前者下次启动还会被问一次，后者已经停发但本地还有残留）。
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              report.consentPersisted
                  ? '已停止统计；本地数据清理未完成，下次启动会自动重试'
                  : '未能保存退出状态，请稍后重试',
            ),
          ),
        );
      }
    }

    if (!mounted) {
      return;
    }
    // 不假设操作成功：重新读一次真实状态回填开关。
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final surface = isDark ? AppTheme.darkBackgroundColor : Colors.white;
    final bodyColor =
        isDark ? AppTheme.darkTimestampColor : AppTheme.textSecondaryColor;

    return Scaffold(
      backgroundColor: surface,
      appBar: AppBar(
        leading: CloseButton(onPressed: () => context.pop()),
        title: const Text('用户体验改善计划'),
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
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
              children: [
                MenuSection(
                  title: 'InkPaper 用户体验改善计划',
                  children: [
                    MenuSwitch(
                      icon: Icons.auto_awesome_outlined,
                      title: '参与用户体验改善计划',
                      subtitle: '帮助我们了解产品整体使用情况，让小纸变得更好。',
                      value: _enabled,
                      onChanged: _busy ? (_) {} : _toggle,
                    ),
                  ],
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 8, 20, 0),
                  child: Text(
                    _statusText(),
                    style:
                        TextStyle(fontSize: 13, height: 1.7, color: bodyColor),
                  ),
                ),
                const _Section(
                  title: '参与后会收集',
                  paragraphs: [],
                  bullets: [
                    '随机生成的安装实例标识',
                    '安装及每日活跃统计事件',
                    'APP 版本、平台和事件时间',
                  ],
                ),
                const _Section(
                  title: '不会上传',
                  paragraphs: [],
                  bullets: [
                    '笔记标题、正文和图片',
                    '标签名称、搜索关键词和待办内容',
                    '设备硬件标识与账号信息',
                  ],
                ),
                const _Section(
                  title: '关闭后',
                  paragraphs: [
                    '关闭开关会立即停止统计，并清空本地待上传的统计事件、删除当前安装标识。以后重新开启会生成新的安装标识，不会补传退出期间的数据。',
                    '已经上传到云端的历史记录不会自动删除，如需删除请通过「隐私政策」页的联系方式联系我们。',
                  ],
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                  child: MenuRow(
                    icon: Icons.privacy_tip_outlined,
                    title: '隐私政策',
                    subtitle: '查看完整说明',
                    onTap: () => context.push('/settings/privacy'),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  String _statusText() {
    if (_busy) {
      return '正在读取当前状态…';
    }
    if (!AnalyticsCoordinator.instance.buildEnabled) {
      return '当前版本未开放统计功能，开关暂时无法生效。';
    }
    switch (_consent.status) {
      case ConsentStatus.accepted:
        final at = _consent.consentedAt;
        final suffix = at == null ? '' : '（${_formatLocal(at)} 开始）';
        return '当前状态：已参与$suffix。你可以随时关闭。';
      case ConsentStatus.declined:
        return '当前状态：未参与。开启后才会开始统计。';
      case ConsentStatus.unknown:
        return '当前状态：尚未选择。开启后才会开始统计。';
    }
  }

  static String _formatLocal(DateTime utc) {
    final local = utc.toLocal();
    String two(int value) => value.toString().padLeft(2, '0');
    return '${local.year}-${two(local.month)}-${two(local.day)} ${two(local.hour)}:${two(local.minute)}';
  }
}
