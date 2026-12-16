/// 意见反馈（Phase 3B）的常量与协议约定。
///
/// 与统计模块（`analytics_config.dart`）**完全独立**：两套资源、两套限流、
/// 两个端点。反馈模块只在「读取授权状态」这一处依赖统计模块，且是**只读**——
/// 提交反馈永远不会触发或修改统计授权。
///
/// 接口契约见 `docs/CloudBase/FEEDBACK_PHASE3A_PLAN.md` §4。
library;

/// 反馈类型。与服务端 `category` 字段的四个取值一一对应。
enum FeedbackCategory {
  bug('bug', '问题反馈'),
  suggestion('suggestion', '功能建议'),
  question('question', '使用咨询'),
  other('other', '其他');

  const FeedbackCategory(this.wireName, this.label);

  /// 传给服务端的值（**不要**用 `name`，虽然当前两者相同，但显式绑定更安全）。
  final String wireName;

  /// 界面上显示的中文名。
  final String label;
}

/// 身份模式。与服务端 `identity_mode` 一一对应。
enum FeedbackIdentityMode {
  /// 用户参与统计且当前持有安装标识：带上 install_id，服务端会把它 HMAC 后落库。
  participant('participant'),

  /// 未参与统计（或已退出）：不带任何标识，服务端按来源 IP 限流。
  anonymous('anonymous');

  const FeedbackIdentityMode(this.wireName);

  final String wireName;
}

/// 反馈接口的常量。
class FeedbackConfig {
  const FeedbackConfig._();

  /// CloudBase 网关上的反馈端点（Phase 3A 已上线，本阶段只做客户端接入）。
  ///
  /// 与统计端点同域不同路径，互不影响。
  static const String endpoint =
      'https://central-barracuda-d5daen37f78d46-1300216280.ap-shanghai.app.tcloudbase.com/api/feedback';

  /// 平台标识。服务端按 `^[a-z][a-z0-9_]{2,31}$` 校验，**必填**——
  /// 漏传会拿到 `INVALID_PLATFORM`（Phase 3A §13 已知限制 4）。
  static const String platform = 'android';

  /// 正文长度上限（按 Unicode 码点计，与服务端 `char_length` 一致）。
  static const int maxContentLength = 2000;

  /// 联系方式长度上限。
  static const int maxContactLength = 128;

  /// 单次请求超时。
  ///
  /// 反馈是用户主动操作、有等待预期，比统计的 15 秒宽松一些；但也不能无限等，
  /// 否则用户会以为界面卡死。超时后**保留表单**，让用户自己决定是否重试。
  static const Duration requestTimeout = Duration(seconds: 20);

  /// 提交按钮的防连点窗口。
  ///
  /// 请求进行中按钮本来就是禁用的，这个窗口额外覆盖「请求刚返回、界面还没重建」
  /// 的极短间隙，避免同一份内容被连发两次。
  static const Duration duplicateGuardWindow = Duration(milliseconds: 800);
}
