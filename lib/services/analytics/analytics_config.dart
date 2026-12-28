/// 匿名统计的常量与开关。
///
/// 这里是第二阶段（客户端接入）所有阈值、端点与协议细节的**单一真源**：
/// 任务书里出现的数字（20 条 / 25 条 / 5 分钟 / 30 天 / 500 条）只在这里写一次，
/// 测试也读同一份常量，避免「实现改了、文档和测试没跟上」。
///
/// 与云端第一阶段的约定见 `docs/云开发/匿名统计/匿名统计云端基线.md`，
/// 接口字段与错误码见 `docs/云开发/匿名统计/匿名统计产品契约.md`。
library;

import 'package:flutter/foundation.dart' show kDebugMode;

/// 统计接口与队列的配置。
class AnalyticsConfig {
  const AnalyticsConfig._();

  // ---------------------------------------------------------------------------
  // 接口
  // ---------------------------------------------------------------------------

  /// CloudBase 网关上的统计上报端点（第一阶段已上线，本阶段不改动服务端）。
  static const String productionEndpoint =
      'https://central-barracuda-d5daen37f78d46-1300216280.ap-shanghai.app.tcloudbase.com/api/stat';

  /// 统计上报端点。
  ///
  /// 仅 Debug 构建允许通过 `--dart-define=ANALYTICS_TEST_ENDPOINT=...` 覆盖到隔离的
  /// QA 应用；Release/Profile 恒定使用 [productionEndpoint]，避免误把测试流量发到别处。
  static const String endpoint = kDebugMode
      ? String.fromEnvironment(
          'ANALYTICS_TEST_ENDPOINT',
          defaultValue: productionEndpoint,
        )
      : productionEndpoint;

  /// 平台标识。当前只支持 `android`：服务端会拒绝其他取值（`INVALID_PLATFORM`），
  /// 开发期的 Mock（`tool/mock_stat_server.dart`）也已收窄为 `^android$`，
  /// 避免测试用 `ios` 之类能过、上线却被打回。
  static const String platform = 'android';

  /// 单次请求的超时。统计请求不该占用启动窗口，比项目默认的 20s 更短。
  static const Duration requestTimeout = Duration(seconds: 15);

  // ---------------------------------------------------------------------------
  // 批量与限流
  // ---------------------------------------------------------------------------

  /// 服务端单批上限 50；客户端按任务书建议压到 20。
  static const int maxBatchSize = 20;

  /// 服务端单安装实例 5 分钟最多接受 30 条；客户端留余量，控制在 25 条以内。
  static const int maxEventsPerWindow = 25;

  /// 限流窗口长度（与服务端一致的滑动窗口）。
  static const Duration rateLimitWindow = Duration(minutes: 5);

  /// 同一轮上传里，两批之间的最小间隔，避免把服务端限流打满。
  static const Duration batchInterval = Duration(seconds: 1);

  // ---------------------------------------------------------------------------
  // 队列
  // ---------------------------------------------------------------------------

  /// 本地队列最多保留的条数，超出时从最旧的开始丢。
  static const int maxQueueSize = 500;

  /// 超过该天数的历史事件允许直接清理（服务端也只接受 30 天内的补报）。
  static const Duration maxEventAge = Duration(days: 30);

  /// 统计队列所在的独立 SQLite 文件。
  ///
  /// 故意不放进 `notes.db`：那个库有 17 个版本的升级链，且会被本地「清除数据」、
  /// 备份、导出等路径触碰。独立文件还能让 Android 自动备份按**文件级**规则排除。
  static const String databaseName = 'analytics.db';

  static const String tableEvents = 'analytics_events';

  // ---------------------------------------------------------------------------
  // 退避
  // ---------------------------------------------------------------------------

  static const Duration retryBaseDelay = Duration(seconds: 30);

  /// 最大名义等待时间：30s × 2^6 = 32min，抖动另算（±20%）。
  static const Duration retryMaxDelay = Duration(minutes: 32);

  /// 连续失败到该次数后按 [retryMaxDelay] 封顶，不再继续翻倍。
  static const int retryMaxExponent = 6;

  /// 抖动比例（±20%），避免所有安装实例在同一秒重试。
  static const double retryJitterRatio = 0.2;

  // ---------------------------------------------------------------------------
  // 活跃检测
  // ---------------------------------------------------------------------------

  /// 前台连续停留达到该时长才算一次有效活跃。
  static const Duration activeThreshold = Duration(seconds: 10);

  /// 北京时间的固定偏移。
  ///
  /// 中国自 1991 年起不再使用夏令时，`Asia/Shanghai` 恒为 UTC+8，所以用固定
  /// 偏移计算统计日期是精确的；这样也避免依赖 `timezone` 包的数据库初始化，
  /// 更不会受设备当前时区影响。
  static const Duration shanghaiOffset = Duration(hours: 8);

  /// 统计日期的时区名（写日志与文档时用）。
  static const String statTimeZone = 'Asia/Shanghai';

  // ---------------------------------------------------------------------------
  // 上传开关（隐私）
  // ---------------------------------------------------------------------------

  /// 是否真正向 CloudBase 发送请求。
  ///
  /// **当前版本默认开启**（仍受用户授权控制）。这是**开发者总开关**，不是用户授权：
  /// 它决定「这个构建是否允许统计功能存在」，用户是否真的参与由
  /// `AnalyticsConsentManager` 另行决定。两者必须**同时**满足才会工作。
  ///
  /// 可通过 `--dart-define=ANALYTICS_UPLOAD_ENABLED=false` 在构建期关闭：
  /// - **关闭时**：不生成安装 UUID、不创建本地统计库、不入队、不做 10 秒活跃检测、
  ///   不发网络请求。告知页也不会弹出（不打扰用户）。
  /// - **开启时**：仍需用户明确同意才会真正开始收集。
  static const bool uploadEnabled = bool.fromEnvironment(
    'ANALYTICS_UPLOAD_ENABLED',
    defaultValue: true,
  );
}
