import 'package:inkpaper/services/analytics/analytics_config.dart';

/// 统计模块唯一的时间源。
///
/// 全部时间都经过它，测试里换一个可推进的时钟就能精确覆盖「前台 5 秒 / 10 秒」、
/// 「跨北京时间零点」、「指数退避」这些和真实时间强相关的分支，不必 `sleep`。
class AnalyticsClock {
  const AnalyticsClock();

  DateTime now() => DateTime.now();

  /// 当前时刻的北京时间。
  ///
  /// 用固定 +8 偏移换算：`Asia/Shanghai` 自 1991 年后没有夏令时，等价于
  /// 时区数据库查询，但不依赖设备时区、也不依赖 `timezone` 包的初始化。
  DateTime nowShanghai() => now().toUtc().add(AnalyticsConfig.shanghaiOffset);

  /// 当前时刻的统计日期（北京时间自然日）。
  String todayStatDate() => statDateOf(now());

  /// 把任意时刻换算成北京时间的统计日期，格式 `yyyy-MM-dd`。
  ///
  /// 服务端 `analytics_daily_active.stat_date` 用的是
  /// `(occurred_at AT TIME ZONE 'Asia/Shanghai')::date`，这里必须同口径，
  /// 否则「同一自然日只产生一条 active」在跨零点时会错位。
  static String statDateOf(DateTime instant) {
    final shanghai = instant.toUtc().add(AnalyticsConfig.shanghaiOffset);
    final month = shanghai.month.toString().padLeft(2, '0');
    final day = shanghai.day.toString().padLeft(2, '0');
    return '${shanghai.year}-$month-$day';
  }

  /// 带时区的 ISO8601（UTC，毫秒精度），即 `occurred_at` 的线上格式。
  static String isoUtc(DateTime instant) => instant.toUtc().toIso8601String();
}

/// 可手动推进的时钟，只在测试里使用。
class FakeAnalyticsClock extends AnalyticsClock {
  FakeAnalyticsClock(this._now);

  DateTime _now;

  @override
  DateTime now() => _now;

  /// 推进时间。
  void advance(Duration delta) {
    _now = _now.add(delta);
  }

  /// 跳到指定时刻。
  void set(DateTime value) {
    _now = value;
  }
}
