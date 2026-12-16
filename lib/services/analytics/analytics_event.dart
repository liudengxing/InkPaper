import 'package:inkpaper/services/analytics/analytics_clock.dart';
import 'package:inkpaper/services/analytics/analytics_config.dart';

/// 支持的事件类型。服务端只接受这两个值，多一个都会被 `INVALID_EVENT_TYPE` 拒。
enum AnalyticsEventType {
  install('install'),
  active('active');

  const AnalyticsEventType(this.wireName);

  /// 线上字段值（`event_type`）。
  final String wireName;

  static AnalyticsEventType? fromWireName(String value) {
    for (final type in AnalyticsEventType.values) {
      if (type.wireName == value) {
        return type;
      }
    }
    return null;
  }

  /// install 必须排在同一实例的首次 active 之前（任务书 §5.2）。
  int get priority => this == AnalyticsEventType.install ? 0 : 1;
}

/// 一条待上传的统计事件。
///
/// **字段就是白名单**：任务书 §10.1 只允许上报 `install_id / event_type /
/// platform / app_version / occurred_at`，这个类里没有、也不应该有任何承载
/// 笔记内容的字段。[toWireJson] 是唯一的上线出口，测试会断言键集合与之完全相等。
class AnalyticsEvent {
  const AnalyticsEvent({
    required this.localId,
    required this.type,
    required this.installId,
    required this.appVersion,
    required this.occurredAt,
    required this.createdAt,
    this.statDate,
    this.retryCount = 0,
    this.nextRetryAt,
    this.lastError,
  });

  /// 本地主键（自增整数，只在本地有意义）。
  final int localId;

  final AnalyticsEventType type;
  final String installId;
  final String appVersion;

  /// 事件**真实发生**的时刻（UTC 存储，线上输出 ISO8601）。
  final DateTime occurredAt;

  /// 本地入队时刻。
  final DateTime createdAt;

  /// 该事件归属的北京统计日期（`yyyy-MM-dd`）。
  ///
  /// 只有 active 用得到：它承担「同一自然日只产生一条」的去重键。install 没有
  /// 日期语义，存 null。
  final String? statDate;

  /// 已失败次数，用于指数退避。
  final int retryCount;

  /// 下次允许重试的时刻；null 表示立即可发。
  final DateTime? nextRetryAt;

  /// 最近一次失败原因（服务端 code 或本地异常名），只用于诊断。
  final String? lastError;

  /// 线上 JSON：**只有**这五个字段，键顺序固定，便于测试与抓包比对。
  Map<String, Object?> toWireJson() => <String, Object?>{
        'event_type': type.wireName,
        'install_id': installId,
        'platform': AnalyticsConfig.platform,
        'app_version': appVersion,
        'occurred_at': AnalyticsClock.isoUtc(occurredAt),
      };

  AnalyticsEvent copyWith({
    int? retryCount,
    DateTime? nextRetryAt,
    String? lastError,
    bool clearNextRetryAt = false,
    bool clearLastError = false,
  }) =>
      AnalyticsEvent(
        localId: localId,
        type: type,
        installId: installId,
        appVersion: appVersion,
        occurredAt: occurredAt,
        createdAt: createdAt,
        statDate: statDate,
        retryCount: retryCount ?? this.retryCount,
        nextRetryAt:
            clearNextRetryAt ? null : (nextRetryAt ?? this.nextRetryAt),
        lastError: clearLastError ? null : (lastError ?? this.lastError),
      );

  @override
  String toString() => 'AnalyticsEvent(#$localId ${type.wireName} $statDate)';
}

/// 线上请求体的字段白名单，测试直接引用这一份。
const Set<String> analyticsWireFieldWhitelist = <String>{
  'event_type',
  'install_id',
  'platform',
  'app_version',
  'occurred_at',
};
