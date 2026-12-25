import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:inkpaper/config/app_config.dart';
import 'package:inkpaper/screens/settings_navigation.dart';
import 'package:inkpaper/services/analytics/analytics_consent.dart';
import 'package:inkpaper/services/analytics/analytics_coordinator.dart';
import 'package:inkpaper/utils/support_email.dart';
import 'package:inkpaper/widgets/settings_icons.dart';
import 'package:inkpaper/widgets/settings_kit.dart';

/// 设置 → 支持 → 隐私政策。
///
/// 内容与「用户体验计划」的收集范围**逐条对应**（任务书 V1.1 §10）：
/// 目的、字段、自愿参与与退出、CloudBase 服务提供方与上海地域、保存期限、
/// 退出后的数据处理。
///
/// ⚠️ 本文本是与代码同步维护的**实现口径说明**，不是经过法务审核的正式隐私
/// 政策。正式文本以发布渠道为准，二者不一致时以发布文本为准（见
/// `docs/云开发/匿名统计/统计隐私政策草稿.md` 的定稿清单）。
/// 首次启动的同意页里，《隐私政策》链接到这里；设置 → 支持 → 隐私政策也到这里。
///
/// 「参与设置」里的「加入用户体验计划」开关就在本页顶部（默认打开）：
/// 用户点「进入 InkPaper」就按当前选择写授权（见 analytics_consent_screen.dart 的
/// `AnalyticsConsentScreen`）。授权后在这里关闭开关 = 退出体验计划。
class PrivacyPolicyScreen extends StatefulWidget {
  const PrivacyPolicyScreen({super.key, this.coordinator});

  final AnalyticsCoordinator? coordinator;

  @override
  State<PrivacyPolicyScreen> createState() => _PrivacyPolicyScreenState();
}

class _PrivacyPolicyScreenState extends State<PrivacyPolicyScreen> {
  // 退出写盘失败后，重新进入页面时也要允许重试，即使暂时读不到旧授权。
  static final _unsavedWithdrawals = Expando<bool>();

  late final AnalyticsCoordinator _coordinator =
      widget.coordinator ?? AnalyticsCoordinator.instance;
  String? _reference;
  bool _copying = false;
  int _loadVersion = 0;
  bool _enabled = false;
  bool _optedIn = false;
  bool _preferOptedIn = false;
  bool _optOutSaved = false;
  bool _busy = true;
  bool _loadFailed = false;
  ConsentState _consent = ConsentState.unknown;

  bool get _needsExitRetry =>
      (_unsavedWithdrawals[_coordinator] ?? false) ||
      (_coordinator.buildEnabled &&
          !_loadFailed &&
          _consent.isAccepted &&
          !_enabled);

  /// 还没作出选择的首次启动用户：欢迎页的开关「默认打开」。
  ///
  /// 尚未落盘任何授权时（unknown）开关按候选默认显示为开；用户在这里把它关掉
  /// 就是明确拒绝（after [ConsentState.hasDecided] 之后 [_enabled] 才是真值）。
  bool get _defaultOnForUndecided =>
      _coordinator.buildEnabled &&
      !_busy &&
      !_loadFailed &&
      !_consent.hasDecided;

  bool get _switchValue => _coordinator.buildEnabled
      ? _defaultOnForUndecided || _enabled
      : (_busy && !_coordinator.isConsentLoaded) ||
          _optedIn ||
          (!_busy && !_loadFailed && _preferOptedIn);

  @override
  void initState() {
    super.initState();
    _coordinator.consentRevision.addListener(_refresh);
    _load();
  }

  @override
  void dispose() {
    _coordinator.consentRevision.removeListener(_refresh);
    super.dispose();
  }

  void _refresh() {
    if (!_busy) {
      setState(() {
        _reference = null;
        _busy = true;
      });
      _load();
    }
  }

  Future<void> _load() async {
    final version = ++_loadVersion;
    final revision = _coordinator.consentRevision.value;
    var consent = ConsentState.unknown;
    var enabled = false;
    var optedIn = false;
    var loadFailed = false;
    try {
      consent = await _coordinator.consentState();
      if (_coordinator.buildEnabled) {
        enabled = await _coordinator.isParticipationActive();
      }
      optedIn =
          enabled || (await _coordinator.isOptedInForDisplay(consent: consent));
    } on Object {
      loadFailed = true;
    }
    String? reference;
    if (enabled) {
      try {
        reference = await _coordinator.currentInstallId();
      } on Object {
        // 编号读取失败仍允许退出。
      }
    }
    if (!mounted || version != _loadVersion) {
      return;
    }
    if (revision != _coordinator.consentRevision.value) {
      await _load();
      return;
    }
    setState(() {
      _consent = consent;
      _enabled = enabled;
      _optedIn = _coordinator.buildEnabled ? optedIn : !_optOutSaved && optedIn;
      _preferOptedIn = !_coordinator.buildEnabled && !_optOutSaved;
      _loadFailed = loadFailed;
      _reference = reference;
      _busy = false;
    });
  }

  Future<void> _copyReference() async {
    final shown = _reference;
    if (_busy || _copying || shown == null) {
      return;
    }
    final revision = _coordinator.consentRevision.value;
    setState(() => _copying = true);
    String message;
    try {
      final current = await _coordinator.currentInstallId();
      if (!mounted) {
        return;
      }
      if (_busy ||
          current != shown ||
          revision != _coordinator.consentRevision.value) {
        message = '参与状态或编号已变化，未复制。';
        _refresh();
      } else {
        await Clipboard.setData(ClipboardData(text: shown));
        message = '统计参考编号已复制，请妥善保管。';
      }
    } on Object {
      message = '暂时无法复制编号，请稍后重试。';
    } finally {
      if (mounted) {
        setState(() => _copying = false);
      }
    }
    if (mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(message)));
    }
  }

  Future<void> _toggle(bool next) async {
    if (_busy ||
        (next &&
            _coordinator.buildEnabled &&
            (_needsExitRetry || _loadFailed))) {
      return;
    }
    final coordinator = _coordinator;
    final persistOnly = !coordinator.buildEnabled;
    setState(() {
      _busy = true;
      if (!next) {
        _optOutSaved = false;
      }
    });

    String? message;
    try {
      if (persistOnly) {
        if (next) {
          _optOutSaved = false;
          await coordinator.dismissConsentPrompt();
        } else {
          _optOutSaved = false;
          final report = await coordinator.withdrawConsentDetailed();
          if (!report.consentPersisted) {
            message = '未能保存退出选择，请重试';
          } else if (report.fullyComplete) {
            _optOutSaved = true;
          }
        }
        if (!mounted) {
          return;
        }
        if (message != null) {
          ScaffoldMessenger.of(context)
              .showSnackBar(SnackBar(content: Text(message)));
        }
        await _load();
        return;
      } else if (next) {
        final report = await coordinator.grantConsentDetailed();
        if (!report.granted) {
          message =
              report.status == AnalyticsGrantStatus.blockedByPendingCleanup
                  ? '上一次退出的数据还没清理完，请稍后重试'
                  : '未能确认参与状态，请稍后重试';
        }
      } else {
        final report = await coordinator.withdrawConsentDetailed();
        _unsavedWithdrawals[coordinator] =
            report.consentPersisted ? null : true;
        if (!report.fullyComplete) {
          message = report.consentPersisted
              ? '已停止统计；本地数据清理未完成，下次启动会自动重试'
              : '未能保存退出状态，请重试退出';
        }
      }
    } on Object {
      if (!next && !persistOnly) {
        _unsavedWithdrawals[coordinator] = true;
      }
      message = next ? '未能确认参与状态，请稍后重试' : '未能确认退出结果，请重试退出';
    }

    if (!mounted) {
      return;
    }
    if (message != null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(message)),
      );
    }
    if (mounted) {
      await _load();
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final bodyStyle = TextStyle(
      fontSize: 14,
      height: 1.75,
      color: colors.onSurface.withValues(alpha: 0.72),
    );

    return SettingsScaffold(
      title: '隐私政策',
      showBack: false,
      actions: [
        AppBarNavButton.close(
          context,
          onPressed: () => closeSettingsDestination(context),
        ),
      ],
      children: [
        if (_loadFailed)
          SettingsSection(
            children: [
              SettingsRow(
                glyph: SettingsGlyph.warning,
                title: '暂时无法读取参与状态',
                trailing: TextButton(
                  onPressed: _busy ? null : _refresh,
                  child: const Text('重新读取'),
                ),
              ),
            ],
          )
        else if (_needsExitRetry)
          SettingsSection(
            children: [
              SettingsRow(
                glyph: SettingsGlyph.warning,
                title: '退出状态尚未确认',
                subtitle: '请重试退出，以保存你的选择。',
                trailing: TextButton(
                  onPressed: _busy ? null : () => _toggle(false),
                  child: const Text('重试退出'),
                ),
              ),
            ],
          )
        else
          SettingsSection(
            title: '参与设置',
            children: [
              SettingsSwitchRow(
                glyph: SettingsGlyph.activity,
                title: '加入用户体验计划',
                subtitle: _statusText(),
                value: _switchValue,
                onChanged: _busy ? null : _toggle,
              ),
            ],
          ),
        if (_enabled && !_busy && !_needsExitRetry) ...[
          SettingsSection(
            title: '统计参考编号',
            divided: false,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(4, 8, 4, 0),
                child: Text(
                  _reference ?? '暂时无法读取统计参考编号，你仍可退出计划。',
                  style: bodyStyle,
                ),
              ),
              if (_reference != null)
                Padding(
                  padding: const EdgeInsets.fromLTRB(4, 12, 4, 0),
                  child: SettingsSecondaryButton(
                    label: '复制编号',
                    glyph: SettingsGlyph.copy,
                    onPressed: _copying ? null : _copyReference,
                  ),
                ),
            ],
          ),
          const SettingsInfo(
            '退出会停止统计，已上传的记录仍会保留。需要查阅或删除时，可在退出前保存编号。',
          ),
        ],
        const _Section(
          title: '1. 收集目的',
          paragraphs: [
            'InkPaper 是一款本地优先的笔记应用，笔记数据默认保存在你的设备上。为了解产品的整体使用情况、判断后续功能改进方向，我们提供了「InkPaper 用户体验计划」（User Experience Improvement Program）。',
            '该计划用于统计累计参与安装数量、每日新增安装数量与每日活跃安装数量，并作为后续留存分析的数据基础。',
            '我们按安装编号计数。同一编号在北京时间同一天只计一次活跃。退出后重新参与会生成新编号，因此安装数不等于实际人数。',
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
            'install_id 是客户端随机生成的 UUID v4，不使用任何设备硬件标识或指纹。这个编号可以关联同一次参与期间的多条统计记录。',
            '标识保存在应用私有目录。我们已在 Android 的备份和换机规则中排除安装标识、授权状态和待上传事件。',
            '清除应用数据或重新安装后，只有再次参与才会生成新标识。',
          ],
        ),
        const _Section(
          title: '5. 自愿参与与退出',
          paragraphs: [
            '首次启动的同意页只说明我们会为改进产品而收集统计信息，并默认勾选「加入用户体验计划」；在你点击「进入 InkPaper」之前，什么都不上报。点击即表示同意加入。',
            '你也可以随时在本页顶部的「加入用户体验计划」开关里关闭它。关闭后仍可正常使用全部笔记功能。',
            '在你明确同意之前，客户端不会生成安装标识、不会产生统计事件、不会创建待上传队列，也不会向统计接口发起任何请求。',
          ],
        ),
        const _Section(
          title: '6. 退出后会发生什么',
          paragraphs: [
            '关闭后，应用会停止新的统计上报，并尝试取消后台任务、清空本地队列、删除安装标识。已经发出的请求可能仍会到达服务器。',
            '如果退出状态未保存，请按提示重试。如果本地数据未清理完，应用会在下次启动或重新参与前重试清理。',
            '退出不会自动删除已上传的历史数据。需要查询或删除时，请尽量在退出前保存统计参考编号。',
          ],
        ),
        const _Section(
          title: '7. 云端服务与部署地域',
          paragraphs: [
            '统计数据由腾讯云 CloudBase 提供云端处理服务，当前部署地域为中国上海。数据传输使用 HTTPS 加密。',
            '服务端记录接收时间并汇总每日安装量与活跃量。网关访问日志还会记录来源 IP、请求头、请求时间和状态码，用于限流、安全与故障排查。统计业务表不保存 IP。',
          ],
        ),
        const _Section(
          title: '8. 数据保存期限',
          paragraphs: [
            '本地待上传队列上限为 500 条，应用在维护队列时清理超过 30 天的事件。',
            '含安装编号的云端明细计划从服务端收到时起保留 90 天。自动清理仍在演练，明细可能保留更久。无法识别个人的每日汇总计划长期保留。',
            '普通排错日志的保存目标为 30 天。我们仍在核实实际日志覆盖范围、安全日志及备份的保存期限。',
          ],
        ),
        const _Section(
          title: '9. 数据安全与意见反馈',
          paragraphs: [
            '统计队列使用独立的本地数据库，不读取笔记内容。',
            '提交意见反馈时，我们会收到你填写的内容、可选联系方式、反馈类型、应用版本和平台。参与计划时，反馈可能附带已有的安装标识用于限制提交频率。匿名反馈不会自动附带该标识。',
          ],
        ),
        const _Section(
          title: '10. 查阅或删除历史统计数据',
          paragraphs: [
            '可通过下方邮箱或意见反馈提出请求。请说明要查阅还是删除、参与的大致时间，并留下回复方式。我们会在 15 个工作日内答复。',
            '如有统计参考编号，可一并提供以帮助定位。它不是身份证明。没有编号也可以联系我们，但可能无法定位记录。请勿提供密码、验证码或笔记内容。',
            '目前没有云端自助删除入口。服务端的请求核验和处理流程仍需验证。',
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
            SettingsRow(
              glyph: SettingsGlyph.editNote,
              title: '意见反馈',
              subtitle: '问题和建议直达',
              onTap: () => pushSettingsDestination(context, '/feedback'),
            ),
          ],
        ),
        const SettingsInfo(
          '本页面说明与客户端实现保持一致，随功能变更同步更新。正式发布文本以应用商店与官网公示版本为准。',
        ),
      ],
    );
  }

  String _statusText() {
    if (!_coordinator.buildEnabled) {
      return _switchValue ? '当前版本仅展示计划说明，不会收集或上报数据。' : '当前版本仅保存参与选择，不会收集或上报数据。';
    }
    if (_busy) {
      return '正在读取当前状态…';
    }
    if (_consent.pendingCleanup) {
      return '已停止统计，本地清理尚未完成。';
    }
    if (_defaultOnForUndecided) {
      return '默认开启，点击「进入 InkPaper」即表示同意加入。';
    }
    return _enabled ? '已参与，可随时关闭。' : '开启后会上报安装和每日活跃情况。';
  }
}

/// 带标题的说明段落，沿用纸本目录的分组标题 + 正文排版。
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
        for (final item in bullets)
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 6, 4, 0),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('· ', style: bodyStyle),
                Expanded(child: Text(item, style: bodyStyle)),
              ],
            ),
          ),
      ],
    );
  }
}
