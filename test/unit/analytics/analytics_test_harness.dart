import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/services/analytics/analytics_clock.dart';
import 'package:inkpaper/services/analytics/analytics_event_repository.dart';
import 'package:inkpaper/services/analytics/analytics_upload_gate.dart';
import 'package:inkpaper/services/analytics/install_identity_manager.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// 统计模块测试的公共脚手架。
///
/// 全部测试只连内存 SQLite 与本地 Mock 服务，**不会**向生产 `/api/stat` 发请求。
class AnalyticsTestHarness {
  AnalyticsTestHarness({DateTime? startAt})
      : clock = FakeAnalyticsClock(
          startAt ?? DateTime.utc(2026, 12, 9, 2),
        );

  final FakeAnalyticsClock clock;

  /// 每次生成 UUID 都记录一次，用来断言「只生成一次」。
  final List<String> generatedUuids = <String>[];

  late final AnalyticsEventRepository repository;
  late final Directory supportDirectory;

  /// 初始化 ffi 工厂并准备一个临时「私有 files 目录」。
  Future<void> setUp() async {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    supportDirectory =
        await Directory.systemTemp.createTemp('inkpaper_analytics_test_');
    repository = AnalyticsEventRepository(
      clock: clock,
      databaseProvider: _openInMemory,
    );
  }

  Future<void> tearDown() async {
    await repository.clear();
    repository.debugReset();
    if (await supportDirectory.exists()) {
      await supportDirectory.delete(recursive: true);
    }
  }

  Future<Database> _openInMemory() => databaseFactory.openDatabase(
        inMemoryDatabasePath,
        options: OpenDatabaseOptions(
          version: AnalyticsEventRepository.schemaVersion,
          singleInstance: false,
          onCreate: (db, version) async {
            // 复用生产建表逻辑：结构漂移会在这里立刻暴露。
            await AnalyticsEventRepository.debugCreateSchema(db);
          },
        ),
      );

  /// 一个绑定到临时目录的身份管理器（每次调用都重新读盘，模拟真实语义）。
  InstallIdentityManager identityManager({bool resetCache = false}) {
    final manager = InstallIdentityManager(
      supportDirectoryProvider: () async => supportDirectory,
      uuidGenerator: _SequentialUuid(generatedUuids),
      clock: clock,
    );
    if (resetCache) {
      manager.debugResetCache();
    }
    return manager;
  }

  AnalyticsUploadGate gate({bool fresh = true}) => AnalyticsUploadGate(
        clock: clock,
        preferences: _InMemoryPreferences(),
      );

  /// 一份**独立**的内存偏好，供自定义闸门子类注入。
  ///
  /// `AnalyticsUploadGate.gate()` 已经把偏好封装在内部；测试里若要继承闸门并
  /// 记录放行量，必须自己带一份偏好，否则会落回真实的 SharedPreferences，
  /// 多个用例之间共享同一份窗口计数。
  SharedPreferences newPreferences() => _InMemoryPreferences();

  /// 一个**不参与限流**的闸门。
  ///
  /// 用来把「单批上限 20 条」这条规则与「5 分钟窗口 25 条」拆开验证：两者是
  /// 独立的约束，混在一个用例里会互相掩盖，例如 45 条事件在真实闸门下
  /// 只可能是 [20, 5]（25 条被窗口截断），永远不会出现 [20, 20, 5]。
  AnalyticsUploadGate unlimitedGate() => _UnlimitedGate(clock: clock);
}

/// 永远放行的闸门：只用于验证批次切分，不验证限流。
///
/// 刻意**不**继承 `AnalyticsUploadGate` 的行为，而是覆盖 `reserve` 等入口，
/// 这样即使将来闸门内部改了窗口算法，这个替身也不会跟着变。
class _UnlimitedGate implements AnalyticsUploadGate {
  _UnlimitedGate({required this.clock});

  final FakeAnalyticsClock clock;
  int _used = 0;

  @override
  Future<int> reserve(int requested) async {
    if (requested <= 0) {
      return 0;
    }
    _used += requested;
    return requested;
  }

  @override
  Future<void> release(int count) async {
    if (count > 0) {
      _used = (_used - count).clamp(0, 1 << 30);
    }
  }

  @override
  Future<int> usedInWindow() async => _used;

  @override
  Future<int> remaining() async => 1 << 30;

  @override
  Future<Duration> timeUntilNextSlot() async => Duration.zero;

  @override
  Future<void> reset() async {
    _used = 0;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnimplementedError('${invocation.memberName} not used in tests');
}

/// 递增但合法的 UUID v4 生成器，便于断言「生成了几次、生成的是哪个」。
class _SequentialUuid extends AnalyticsUuidGenerator {
  _SequentialUuid(this.log);

  final List<String> log;

  @override
  String generate() {
    final index = log.length + 1;
    final value = '11111111-1111-4111-8111-'
        '${index.toString().padLeft(12, '0')}';
    log.add(value);
    return value;
  }
}

/// 极简内存版 SharedPreferences，只为闸门测试使用。
class _InMemoryPreferences extends Fake implements SharedPreferences {
  final Map<String, Object?> _values = <String, Object?>{};

  @override
  String? getString(String key) => _values[key] as String?;

  @override
  int? getInt(String key) => _values[key] as int?;

  @override
  Future<bool> setString(String key, String value) async {
    _values[key] = value;
    return true;
  }

  @override
  Future<bool> setInt(String key, int value) async {
    _values[key] = value;
    return true;
  }

  @override
  Future<bool> remove(String key) async {
    _values.remove(key);
    return true;
  }
}
