import 'dart:convert';

import 'package:inkpaper/services/analytics/analytics_clock.dart';
import 'package:inkpaper/services/analytics/analytics_config.dart';
import 'package:inkpaper/utils/logger.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 客户端限流闸门：滚动 5 分钟窗口内最多放行 25 条事件。
///
/// 服务端对单个安装实例限制「5 分钟 30 条」（任务书 §2.4），客户端留 5 条余量
/// 压到 25 条，**既包括本进程的批次，也包括后台补报的批次**——所以状态必须
/// 持久化，不能只放在内存里。
///
/// 存储选的是原生 `SharedPreferences` 的 `FlutterSharedPreferences` 文件：
/// - WorkManager 在 Dart 进程已死时也可能起一个新的引擎，但它仍读同一个文件；
/// - 键名 `flutter.analytics_throttle_*` 由 `shared_preferences` 插件自动加前缀；
/// - 该文件在 Android 自动备份排除列表里（见 `data_extraction_rules.xml`），
///   不会跟着系统备份搬到别的设备。
class AnalyticsUploadGate {
  AnalyticsUploadGate({AnalyticsClock? clock, SharedPreferences? preferences})
      : _clock = clock ?? const AnalyticsClock(),
        _injected = preferences;

  /// 已放行时间戳（毫秒）列表的存储键。`shared_preferences` 会加 `flutter.` 前缀。
  static const String timestampsKey = 'analytics_throttle_timestamps';

  /// 闸门状态的 schema 版本，便于以后改结构。
  static const String versionKey = 'analytics_throttle_version';

  static const int _stateVersion = 1;

  final AnalyticsClock _clock;
  final SharedPreferences? _injected;
  final Logger _log = Log.analytics;

  Future<SharedPreferences> get _prefs async =>
      _injected ?? await SharedPreferences.getInstance();

  /// 窗口内已放行的条数。
  Future<int> usedInWindow() async {
    final entries = await _load();
    return entries.length;
  }

  /// 当前还能放行多少条（0 表示需要等窗口滑动）。
  Future<int> remaining() async {
    final entries = await _load();
    return (AnalyticsConfig.maxEventsPerWindow - entries.length)
        .clamp(0, AnalyticsConfig.maxEventsPerWindow);
  }

  /// 申请放行 [requested] 条，返回**实际放行**的条数。
  ///
  /// 返回值是本次批量的真实上限：调用方必须按它截断批次，而不是假设整批放行。
  Future<int> reserve(int requested) async {
    if (requested <= 0) {
      return 0;
    }
    final entries = await _load();
    final available = AnalyticsConfig.maxEventsPerWindow - entries.length;
    if (available <= 0) {
      _log.debug(
        'Upload gate closed for this window',
        data: {'used': entries.length},
      );
      return 0;
    }
    final granted = requested < available ? requested : available;
    final nowMs = _clock.now().millisecondsSinceEpoch;
    for (var i = 0; i < granted; i++) {
      entries.add(nowMs);
    }
    await _save(entries);
    return granted;
  }

  /// 归还 [count] 条额度（请求根本没发出去时使用，例如序列化前就失败）。
  ///
  /// 只回收最近放行的同批时间戳，不会误伤别的批次。
  Future<void> release(int count) async {
    if (count <= 0) {
      return;
    }
    final entries = await _load();
    for (var i = 0; i < count && entries.isNotEmpty; i++) {
      entries.removeLast();
    }
    await _save(entries);
  }

  /// 距离窗口腾出至少一条空位还要等多久；已空位时返回 [Duration.zero]。
  Future<Duration> timeUntilNextSlot() async {
    final entries = await _load();
    if (entries.length < AnalyticsConfig.maxEventsPerWindow) {
      return Duration.zero;
    }
    final windowMs = AnalyticsConfig.rateLimitWindow.inMilliseconds;
    final nowMs = _clock.now().millisecondsSinceEpoch;
    // 最早那条滑出窗口时才会腾出一个位置。
    final oldest = entries.first;
    final freeAt = oldest + windowMs;
    final waitMs = freeAt - nowMs;
    return waitMs <= 0 ? Duration.zero : Duration(milliseconds: waitMs);
  }

  /// 清空闸门（测试用）。
  Future<void> reset() async {
    final prefs = await _prefs;
    await prefs.remove(timestampsKey);
    await prefs.remove(versionKey);
  }

  /// 读取并顺带滑动窗口：只保留最近 [AnalyticsConfig.rateLimitWindow] 内的记录。
  Future<List<int>> _load() async {
    try {
      final prefs = await _prefs;
      final raw = prefs.getString(timestampsKey);
      if (raw == null || raw.isEmpty) {
        return <int>[];
      }
      final decoded = jsonDecode(raw);
      if (decoded is! List) {
        return <int>[];
      }
      final nowMs = _clock.now().millisecondsSinceEpoch;
      final cutoff = nowMs - AnalyticsConfig.rateLimitWindow.inMilliseconds;
      final entries = <int>[
        for (final item in decoded)
          if (item is int && item > cutoff && item <= nowMs + 1000) item,
      ]..sort();
      return entries;
    } on Object catch (error) {
      _log.warning(
        'Upload gate state unreadable; resetting',
        data: {'error': '$error'},
      );
      return <int>[];
    }
  }

  Future<void> _save(List<int> entries) async {
    try {
      final prefs = await _prefs;
      await prefs.setString(timestampsKey, jsonEncode(entries));
      await prefs.setInt(versionKey, _stateVersion);
    } on Object catch (error) {
      _log.warning(
        'Upload gate state not persisted',
        data: {'error': '$error'},
      );
    }
  }
}
