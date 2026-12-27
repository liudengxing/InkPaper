import 'package:flutter/foundation.dart';
import 'package:inkpaper/platform/database_platform.dart';
import 'package:inkpaper/services/analytics/analytics_clock.dart';
import 'package:inkpaper/services/analytics/analytics_config.dart';
import 'package:inkpaper/services/analytics/analytics_event.dart';
import 'package:inkpaper/utils/logger.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

/// 本地统计事件队列（SQLite）。
///
/// 独立库文件 `analytics.db`，与笔记库 `notes.db` 完全分开：
/// - 不进入 `notes.db` 的 17 段升级链，不改动任何笔记表结构；
/// - 本地「清除数据」、备份、导出等路径都不会碰到它；
/// - Android 自动备份可以按**文件级**规则排除（`databases/analytics.db*`）。
///
/// 可靠性约定（任务书 §5.2 / §5.3）：事件先落库再尝试上传；上传确认成功才删；
/// 网络失败、超时、进程被杀都不删。服务端写入是幂等的，所以重发安全。
class AnalyticsEventRepository {
  AnalyticsEventRepository({
    Future<Database> Function()? databaseProvider,
    AnalyticsClock? clock,
    Future<bool> Function()? databaseExistsProvider,
    this.maxQueueSize = AnalyticsConfig.maxQueueSize,
    this.maxEventAge = AnalyticsConfig.maxEventAge,
  })  : _databaseProvider = databaseProvider ?? _openDefaultDatabase,
        _databaseExistsProvider =
            databaseExistsProvider ?? _defaultDatabaseExists,
        _clock = clock ?? const AnalyticsClock();

  static const int schemaVersion = 1;
  static const String _table = AnalyticsConfig.tableEvents;
  static const String _metaTable = 'analytics_meta';

  /// 已上报 active 日期的持久化键。
  static const String _reportedDatesKey = 'reported_active_dates';

  final Future<Database> Function() _databaseProvider;
  final Future<bool> Function() _databaseExistsProvider;
  final AnalyticsClock _clock;
  final int maxQueueSize;
  final Duration maxEventAge;
  final Logger _log = Log.analytics;

  Future<Database>? _database;

  Future<Database> get _db => _database ??= _databaseProvider();

  /// 本地是否可能已经有统计库文件（有连接、或默认路径上文件存在）。
  ///
  /// 用来把「用户第一次就说不要」和「撤回已经开启过的统计」分开：后者要清库，
  /// 前者连库都不该存在，更不该为了清空把它建出来。
  Future<bool> get hasLocalDatabase async {
    if (_database != null) {
      return true;
    }
    return _databaseExistsProvider();
  }

  /// 测试用：丢弃当前连接（下次访问重新打开）。
  void debugReset() {
    _database = null;
  }

  static Future<Database> _openDefaultDatabase() async {
    final base = await resolvePlatformDatabaseDirectory();
    final path = p.join(base, AnalyticsConfig.databaseName);
    return openDatabase(
      path,
      version: schemaVersion,
      onCreate: (db, version) => _createSchema(db),
    );
  }

  /// 默认路径上是否已经有 `analytics.db`。
  ///
  /// 只做存在性探测，绝不打开数据库：`openDatabase` 会顺手新建一个空库文件，
  /// 而这里恰恰是「用户拒绝了统计、本机一个统计文件都不该有」的那条路径。
  static Future<bool> _defaultDatabaseExists() async {
    try {
      final base = await resolvePlatformDatabaseDirectory();
      return await databaseFactory.databaseExists(
        p.join(base, AnalyticsConfig.databaseName),
      );
    } on Object {
      // 探测不出来就按「存在」处理：宁可多走一次清理，也不能留下用户以为
      // 已经删掉的数据。
      return true;
    }
  }

  static Future<void> _createSchema(Database db) => debugCreateSchema(db);

  /// 建表逻辑暴露给测试（测试用内存库复用同一份 SQL，结构漂移会立刻暴露）。
  static Future<void> debugCreateSchema(Database db) async {
    await db.execute('''
      CREATE TABLE IF NOT EXISTS $_table(
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        event_type TEXT NOT NULL,
        install_id TEXT NOT NULL,
        app_version TEXT NOT NULL,
        occurred_at INTEGER NOT NULL,
        created_at INTEGER NOT NULL,
        stat_date TEXT,
        retry_count INTEGER NOT NULL DEFAULT 0,
        next_retry_at INTEGER,
        last_error TEXT
      )
    ''');
    // 同一安装实例只允许一条 install（任务书 §5.2）。用部分唯一索引表达，
    // 而不是靠调用方自觉：并发（启动初始化 + 前台 10 秒计时）也不会重复。
    await db.execute('''
      CREATE UNIQUE INDEX IF NOT EXISTS idx_${_table}_install_once
      ON $_table(install_id) WHERE event_type = 'install'
    ''');
    // 同一安装实例每个北京自然日只允许一条 active。
    await db.execute('''
      CREATE UNIQUE INDEX IF NOT EXISTS idx_${_table}_active_daily
      ON $_table(install_id, stat_date) WHERE event_type = 'active'
    ''');
    // 取批按「install 优先 + 发生时间」排序。
    await db.execute('''
      CREATE INDEX IF NOT EXISTS idx_${_table}_dispatch
      ON $_table(event_type, occurred_at)
    ''');
    await db.execute('''
      CREATE TABLE IF NOT EXISTS $_metaTable(
        key TEXT PRIMARY KEY,
        value TEXT
      )
    ''');
  }

  // ---------------------------------------------------------------------------
  // 写入
  // ---------------------------------------------------------------------------

  /// 入队一条 install 事件。
  ///
  /// 已存在同安装实例的 install 时返回 null（不会重复入队，也不会改动已有事件的
  /// occurred_at，满足「长期离线也不能因为重试改变首次启动时间」）。
  Future<AnalyticsEvent?> enqueueInstall({
    required String installId,
    required String appVersion,
    required DateTime occurredAt,
  }) =>
      _insert(
        AnalyticsEvent(
          localId: 0,
          type: AnalyticsEventType.install,
          installId: installId,
          appVersion: appVersion,
          occurredAt: occurredAt.toUtc(),
          createdAt: _clock.now().toUtc(),
        ),
      );

  /// 入队某北京自然日的 active 事件。
  ///
  /// 同一天已有 active（无论是否已上传）时返回 null，保证「当天多次打开只产生一次」。
  /// 日期由调用方按 [AnalyticsClock.statDateOf] 给出，便于测试跨天与跨零点。
  Future<AnalyticsEvent?> enqueueActive({
    required String installId,
    required String appVersion,
    required DateTime occurredAt,
    required String statDate,
  }) =>
      _insert(
        AnalyticsEvent(
          localId: 0,
          type: AnalyticsEventType.active,
          installId: installId,
          appVersion: appVersion,
          occurredAt: occurredAt.toUtc(),
          createdAt: _clock.now().toUtc(),
          statDate: statDate,
        ),
      );

  Future<AnalyticsEvent?> _insert(AnalyticsEvent event) async {
    final db = await _db;
    final id = await db.insert(
      _table,
      <String, Object?>{
        'event_type': event.type.wireName,
        'install_id': event.installId,
        'app_version': event.appVersion,
        'occurred_at': event.occurredAt.millisecondsSinceEpoch,
        'created_at': event.createdAt.millisecondsSinceEpoch,
        'stat_date': event.statDate,
        'retry_count': event.retryCount,
        'next_retry_at': event.nextRetryAt?.millisecondsSinceEpoch,
        'last_error': event.lastError,
      },
      // 冲突 = 已有同类事件：不覆盖、不报错，视为已存在。
      conflictAlgorithm: ConflictAlgorithm.ignore,
    );
    if (id <= 0) {
      _log.debug('Analytics event already present: ${event.type.wireName}');
      return null;
    }
    _log.debug(
      'Enqueued analytics event #$id',
      data: {
        'type': event.type.wireName,
        'stat_date': event.statDate,
        'occurred_at': AnalyticsClock.isoUtc(event.occurredAt),
      },
    );
    return AnalyticsEvent(
      localId: id,
      type: event.type,
      installId: event.installId,
      appVersion: event.appVersion,
      occurredAt: event.occurredAt,
      createdAt: event.createdAt,
      statDate: event.statDate,
    );
  }

  // ---------------------------------------------------------------------------
  // 读取
  // ---------------------------------------------------------------------------

  /// 队列中的事件总数。
  Future<int> count() async {
    final db = await _db;
    final rows = await db.rawQuery('SELECT COUNT(*) AS c FROM $_table');
    return Sqflite.firstIntValue(rows) ?? 0;
  }

  /// 是否存在尚未上传的 install 事件。
  Future<bool> hasPendingInstall() async {
    final db = await _db;
    final rows = await db.query(
      _table,
      columns: const ['id'],
      where: "event_type = 'install'",
      limit: 1,
    );
    return rows.isNotEmpty;
  }

  /// 是否已存在某安装实例的 install 事件（无论是否已上传）。
  Future<bool> hasInstallEvent(String installId) async {
    final db = await _db;
    final rows = await db.query(
      _table,
      columns: const ['id'],
      where: "event_type = 'install' AND install_id = ?",
      whereArgs: [installId],
      limit: 1,
    );
    return rows.isNotEmpty;
  }

  Future<bool> hasInstallEventAt(String installId, DateTime consentedAt) async {
    if (!await hasLocalDatabase) {
      return false;
    }
    final db = await _db;
    final rows = await db.query(
      _table,
      columns: const ['id'],
      where: "event_type = 'install' AND install_id = ? AND occurred_at = ?",
      whereArgs: [installId, consentedAt.millisecondsSinceEpoch],
      limit: 1,
    );
    return rows.isNotEmpty;
  }

  /// 某个北京自然日是否已经产生过 active。
  ///
  /// 两个来源：队列里还有这条 active（未上传），或已上报记录里记过这个日期
  /// （上传成功后行被删除，靠记录兜住）。服务端主键幂等，即便这里判断漏了也
  /// 不会重复计数，但会白跑一次请求。
  Future<bool> hasActiveForDate(String installId, String statDate) async {
    final db = await _db;
    final rows = await db.query(
      _table,
      columns: const ['id'],
      where: "event_type = 'active' AND install_id = ? AND stat_date = ?",
      whereArgs: [installId, statDate],
      limit: 1,
    );
    if (rows.isNotEmpty) {
      return true;
    }
    return _reportedActiveDates.contains(statDate);
  }

  /// 取下一批待上传事件：install 优先，其次按发生时间升序，跳过未到重试时间的。
  ///
  /// [installId] 非空时只取这个身份的事件：撤回并重新同意之后，上一轮残留的
  /// 事件（哪怕因为清理失败还躺在表里）不会被新一轮当成自己的数据发出去。
  Future<List<AnalyticsEvent>> fetchBatch({
    required int limit,
    String? installId,
  }) async {
    final db = await _db;
    final nowMs = _clock.now().millisecondsSinceEpoch;
    final where = StringBuffer(
      'WHERE (next_retry_at IS NULL OR next_retry_at <= ?)',
    );
    final args = <Object?>[nowMs];
    if (installId != null) {
      where.write(' AND install_id = ?');
      args.add(installId);
    }
    args.add(limit);
    final rows = await db.rawQuery(
      '''
      SELECT * FROM $_table
      $where
      ORDER BY CASE event_type WHEN 'install' THEN 0 ELSE 1 END, occurred_at ASC
      LIMIT ?
      ''',
      args,
    );
    return rows.map(_fromRow).toList(growable: false);
  }

  /// 某个身份在队列里还剩多少条（清理后校验用）。
  Future<int> pendingCountForInstall(String installId) async {
    final db = await _db;
    final rows = await db.rawQuery(
      'SELECT COUNT(*) AS c FROM $_table WHERE install_id = ?',
      <Object?>[installId],
    );
    return Sqflite.firstIntValue(rows) ?? 0;
  }

  /// 最早一条「尚未到重试时间」的事件的可重试时刻（用于安排下一次唤醒）。
  Future<DateTime?> nextRetryAt() async {
    final db = await _db;
    final rows = await db.rawQuery(
      'SELECT MIN(next_retry_at) AS t FROM $_table '
      'WHERE next_retry_at IS NOT NULL',
    );
    final value = rows.isEmpty ? null : rows.first['t'];
    if (value is! int) {
      return null;
    }
    return DateTime.fromMillisecondsSinceEpoch(value, isUtc: true);
  }

  /// 当前队列的完整快照（测试与诊断用）。
  Future<List<AnalyticsEvent>> all() async {
    final db = await _db;
    final rows = await db.query(
      _table,
      orderBy: "CASE event_type WHEN 'install' THEN 0 ELSE 1 END, occurred_at",
    );
    return rows.map(_fromRow).toList(growable: false);
  }

  // ---------------------------------------------------------------------------
  // 上传结果处理
  // ---------------------------------------------------------------------------

  /// 服务端确认写入的事件：删除。
  Future<int> deleteByIds(Iterable<int> ids) async {
    final list = ids.toList(growable: false);
    if (list.isEmpty) {
      return 0;
    }
    final db = await _db;
    final placeholders = List.filled(list.length, '?').join(',');
    return db.delete(
      _table,
      where: 'id IN ($placeholders)',
      whereArgs: list,
    );
  }

  /// 可重试失败：累加 retry_count 并推迟到 [nextRetryAt]。
  Future<void> scheduleRetry({
    required Iterable<int> ids,
    required DateTime nextRetryAt,
    required String errorCode,
  }) async {
    final list = ids.toList(growable: false);
    if (list.isEmpty) {
      return;
    }
    final db = await _db;
    final placeholders = List.filled(list.length, '?').join(',');
    await db.rawUpdate(
      '''
      UPDATE $_table
      SET retry_count = retry_count + 1,
          next_retry_at = ?,
          last_error = ?
      WHERE id IN ($placeholders)
      ''',
      [nextRetryAt.millisecondsSinceEpoch, errorCode, ...list],
    );
  }

  /// 永久失败（服务端参数错误）：记诊断信息后清理，避免无法修复的事件卡住队列。
  Future<int> dropPermanently({
    required Iterable<int> ids,
    required String errorCode,
  }) async {
    final list = ids.toList(growable: false);
    if (list.isEmpty) {
      return 0;
    }
    final db = await _db;
    final placeholders = List.filled(list.length, '?').join(',');
    final rows = await db.query(
      _table,
      where: 'id IN ($placeholders)',
      whereArgs: list,
    );
    for (final row in rows) {
      _log.warning(
        'Dropping unrecoverable analytics event',
        data: {
          'id': row['id'],
          'type': row['event_type'],
          'stat_date': row['stat_date'],
          'code': errorCode,
        },
      );
    }
    return deleteByIds(list);
  }

  /// 清理超过保留期的历史事件（服务端也只接受 30 天内的补报）。
  Future<int> purgeExpired() async {
    final db = await _db;
    final cutoff =
        _clock.now().toUtc().subtract(maxEventAge).millisecondsSinceEpoch;
    return db.delete(_table, where: 'occurred_at < ?', whereArgs: [cutoff]);
  }

  /// 队列超过上限时从最旧的开始裁剪。
  ///
  /// 只裁 active：install 一条而已，丢了就再也补不回来（服务端虽然会用 active
  /// 补建安装记录，但 first_seen_at 会失真）。
  Future<int> trimToLimit() async {
    final db = await _db;
    final total = await count();
    if (total <= maxQueueSize) {
      return 0;
    }
    final overflow = total - maxQueueSize;
    final rows = await db.query(
      _table,
      columns: const ['id'],
      where: "event_type = 'active'",
      orderBy: 'occurred_at ASC',
      limit: overflow,
    );
    final ids = rows.map((row) => row['id']! as int).toList(growable: false);
    if (ids.isNotEmpty) {
      _log.warning('Trimming analytics queue', data: {'dropped': ids.length});
    }
    return deleteByIds(ids);
  }

  /// 清空队列（仅测试使用）。
  Future<int> clear() async {
    final db = await _db;
    return db.delete(_table);
  }

  /// 拒绝 / 撤回授权时清空本地数据；没有库文件就什么都不做。
  ///
  /// 不能直接调 [clear]：它会经过 `_db` 打开数据库，SQLite 一打开就建文件，
  /// 等于给一个拒绝过统计的用户凭空留下一个 `analytics.db`。
  Future<void> clearLocalDataIfPresent() async {
    await clearQueueIfPresent();
    await resetReportedDatesIfPresent();
  }

  /// 清空队列；没有库文件就什么都不做（绝不打开数据库建文件）。
  ///
  /// 与 [resetReportedDatesIfPresent] 分开，是为了让撤回流程能把「清队列」和
  /// 「清已上报日期」当两个独立步骤执行：任意一步失败都不影响另一步。
  Future<int> clearQueueIfPresent() async {
    if (_debugFailQueueCleanup) {
      throw StateError('debug: queue cleanup interrupted');
    }
    if (!await hasLocalDatabase) {
      return 0;
    }
    return clear();
  }

  bool _debugFailQueueCleanup = false;

  /// 测试用：让队列清理抛异常，用来验证「单步失败不拖垮其它清理步骤」。
  @visibleForTesting
  void debugFailQueueCleanup([bool fail = true]) =>
      _debugFailQueueCleanup = fail;

  /// 清空已上报日期快照；没有库文件时只清内存缓存。
  Future<void> resetReportedDatesIfPresent() async {
    if (!await hasLocalDatabase) {
      _reportedActiveDates.clear();
      return;
    }
    await resetReportedDates();
  }

  /// 清空「已上报日期」快照（用户退出改善计划时调用）。
  ///
  /// 为什么必须清：这张快照的语义是「这台安装实例今天已经报过 active」。退出后
  /// 安装身份被删除、重新参与时换的是新 UUID，旧快照对新身份毫无意义，留着只会
  /// 让新身份在当天被误判为「已上报」而少一条 active。
  ///
  /// 与 [clear] 分开，是因为 [clear] 只在测试里用；退出流程必须同时清两张表，
  /// 语义不同不该混成一个方法。
  Future<void> resetReportedDates() async {
    _reportedActiveDates.clear();
    final db = await _db;
    await db.delete(
      _metaTable,
      where: 'key = ?',
      whereArgs: <Object?>[_reportedDatesKey],
    );
  }

  // ---------------------------------------------------------------------------
  // 已上报日期记录
  // ---------------------------------------------------------------------------

  /// 已成功上报的 active 日期（北京自然日）。
  ///
  /// 为什么需要它：active 上传成功后行会从队列删除，如果只靠「队列里有没有」判断
  /// 「今天是否已产生」，同一天再次打开 App 会重新入队、白跑一次请求。服务端是
  /// 幂等的，结果不会错，但违背「当天只产生一次」的字面要求，也浪费请求。
  Set<String> get reportedActiveDates =>
      Set<String>.unmodifiable(_reportedActiveDates);

  final Set<String> _reportedActiveDates = <String>{};

  /// 记一条「已上报」的日期并落盘。返回是否为新记录。
  Future<bool> markActiveReported(String statDate) async {
    final added = _reportedActiveDates.add(statDate);
    if (added) {
      await _persistReportedDates();
    }
    return added;
  }

  /// 只保留最近 40 天，避免无限增长（服务端也只收 30 天内的补报）。
  static const int _reportedDatesRetentionDays = 40;

  Future<void> _persistReportedDates() async {
    try {
      final db = await _db;
      final sorted = _reportedActiveDates.toList()..sort();
      await db.insert(
        _metaTable,
        <String, Object?>{'key': _reportedDatesKey, 'value': sorted.join('|')},
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    } on Object catch (error) {
      // 本地记录只是优化，落盘失败不影响正确性（服务端幂等）。
      _log.debug('Persisting reported dates failed: $error');
    }
  }

  /// 从本地库加载已上报日期，并裁掉过旧的记录。
  Future<void> loadReportedDates() async {
    try {
      final db = await _db;
      final rows = await db.query(
        _metaTable,
        where: 'key = ?',
        whereArgs: [_reportedDatesKey],
        limit: 1,
      );
      final raw = rows.isEmpty ? '' : rows.first['value']?.toString() ?? '';
      final cutoff = _clock
          .nowShanghai()
          .subtract(const Duration(days: _reportedDatesRetentionDays));
      final cutoffDate = AnalyticsClock.statDateOf(cutoff);
      _reportedActiveDates
        ..clear()
        ..addAll(raw.split('|').where((d) => d.compareTo(cutoffDate) >= 0));
    } on Object catch (error) {
      _log.debug('Loading reported dates failed: $error');
    }
  }

  static AnalyticsEvent _fromRow(Map<String, Object?> row) {
    final nextRetryMs = row['next_retry_at'] as int?;
    return AnalyticsEvent(
      localId: row['id']! as int,
      type: AnalyticsEventType.fromWireName(row['event_type']! as String) ??
          AnalyticsEventType.active,
      installId: row['install_id']! as String,
      appVersion: row['app_version']! as String,
      occurredAt: DateTime.fromMillisecondsSinceEpoch(
        row['occurred_at']! as int,
        isUtc: true,
      ),
      createdAt: DateTime.fromMillisecondsSinceEpoch(
        row['created_at']! as int,
        isUtc: true,
      ),
      statDate: row['stat_date'] as String?,
      retryCount: (row['retry_count'] as int?) ?? 0,
      nextRetryAt: nextRetryMs == null
          ? null
          : DateTime.fromMillisecondsSinceEpoch(nextRetryMs, isUtc: true),
      lastError: row['last_error'] as String?,
    );
  }
}
