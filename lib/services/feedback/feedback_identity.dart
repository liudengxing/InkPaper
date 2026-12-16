import 'package:inkpaper/services/analytics/analytics_coordinator.dart';
import 'package:inkpaper/services/feedback/feedback_config.dart';
import 'package:inkpaper/utils/logger.dart';

/// 一次反馈提交将采用的身份。
class FeedbackIdentity {
  const FeedbackIdentity._({
    required this.mode,
    this.installId,
  });

  /// 匿名：不带任何标识。
  const FeedbackIdentity.anonymous()
      : this._(mode: FeedbackIdentityMode.anonymous);

  /// 参与者：带上当前安装标识。
  const FeedbackIdentity.participant(String installId)
      : this._(mode: FeedbackIdentityMode.participant, installId: installId);

  final FeedbackIdentityMode mode;

  /// 仅在 [mode] 为 participant 时非空。
  ///
  /// anonymous 时**恒为 null**，这是「匿名请求绝对不能包含 install_id」在
  /// 类型层面的保证：构造不出一个「匿名 + 有标识」的对象。
  final String? installId;

  bool get isParticipant => mode == FeedbackIdentityMode.participant;

  /// 界面上给用户看的身份说明。
  String get description => isParticipant
      ? '当前为参与者身份：反馈会附带你的匿名安装标识，便于我们定位相关问题。'
      : '当前为匿名身份：反馈不附带任何安装标识，也不与统计系统关联。';

  @override
  String toString() => 'FeedbackIdentity(${mode.wireName}, '
      'installId=${installId == null ? 'null' : '${installId!.substring(0, 8)}…'})';
}

/// 身份解析器：把「统计授权状态」翻译成「反馈用哪种身份」。
///
/// 三条硬规则（任务书 §3）：
/// 1. participant 用**现有** install_id，**不生成新的 UUID**；
/// 2. anonymous **不生成 UUID**，请求里完全省略 install_id；
/// 3. 提交反馈**不能触发或修改**统计授权状态。
///
/// 实现上靠两点保证第 3 条：
/// - 只调用 [AnalyticsCoordinator.currentInstallId] 与
///   [AnalyticsCoordinator.isParticipationActive]，这两个方法都是**只读**的
///   （前者内部走 `getInstallId()` 而非 `getOrCreateInstallId()`，不会创建文件）；
/// - 本类**不持有** [AnalyticsCoordinator] 的任何写方法引用，也不 import
///   `analytics_consent.dart`，从结构上就没有改动授权的路径。
///
/// 失败降级：任何异常都退到 anonymous——**宁可少一份关联信息，也不能因为
/// 读授权出错就阻止用户反馈**，更不能反过来误判成 participant。
class FeedbackIdentityResolver {
  FeedbackIdentityResolver({AnalyticsCoordinator? coordinator})
      : _coordinator = coordinator ?? AnalyticsCoordinator.instance;

  final AnalyticsCoordinator _coordinator;

  static const _log = Log.feedback;

  /// 解析当前应该使用的身份。
  Future<FeedbackIdentity> resolve() async {
    try {
      // 顺序很重要：先确认「现在真的在参与统计」，再去取标识。
      // 反过来会出现「已退出但文件还没删干净」时误判成 participant。
      final active = await _coordinator.isParticipationActive();
      if (!active) {
        return const FeedbackIdentity.anonymous();
      }

      // `currentInstallId()` 本身也做了一次授权检查，且**只读**：
      // 没有标识文件时返回 null，不会像 `getOrCreateInstallId()` 那样新建一个。
      final installId = await _coordinator.currentInstallId();
      if (installId == null || installId.isEmpty) {
        // 授权状态说在参与、但拿不到标识：说明处于某个中间态。
        // 这种情况按 anonymous 处理，不生成新 UUID。
        _log.info('Participant without install id; falling back to anonymous');
        return const FeedbackIdentity.anonymous();
      }

      return FeedbackIdentity.participant(installId);
    } on Object catch (error) {
      _log.warning(
        'Resolving feedback identity failed; using anonymous',
        data: {'error': error.runtimeType.toString()},
      );
      return const FeedbackIdentity.anonymous();
    }
  }
}

/// 构造请求体。
///
/// 单独抽出来的理由：**这是隐私要求的最后一道闸门**。anonymous 分支里根本
/// 没有 `install_id` 这个键（不是置 null，是整条不写），任何调用方都无法通过
/// 传参绕开它。
class FeedbackRequestPayload {
  const FeedbackRequestPayload._();

  /// 构造请求体。
  ///
  /// [content] 必须是已经 trim 过的正文（空正文在界面层就被拦下了）。
  /// [contact] 为 null 或空串时，请求里 `contact` 字段写 null——服务端对 null
  /// 和空串都接受，但 null 语义更明确。
  static Map<String, Object?> build({
    required FeedbackIdentity identity,
    required FeedbackCategory category,
    required String content,
    required String? contact,
    required String? appVersion,
  }) {
    final payload = <String, Object?>{
      'identity_mode': identity.mode.wireName,
      'category': category.wireName,
      'content': content,
      'contact': (contact == null || contact.isEmpty) ? null : contact,
      'platform': FeedbackConfig.platform,
      'app_version': appVersion,
    };

    // participant 才带 install_id。这里用 identity 而不是外部传参，
    // 保证「有标识」与「身份是 participant」永远同时成立。
    final installId = identity.installId;
    if (identity.isParticipant && installId != null && installId.isNotEmpty) {
      payload['install_id'] = installId;
    }

    return payload;
  }
}
