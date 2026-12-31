import 'dart:convert'; // Added for jsonEncode and jsonDecode
import 'package:flutter/foundation.dart';
import 'package:inkpaper/config/app_config.dart';
import 'package:inkpaper/models/cognitive_map_models.dart';
import 'package:inkpaper/models/note_media_filter.dart';
import 'package:inkpaper/models/note_model.dart';
import 'package:inkpaper/models/sort_order.dart';
import 'package:inkpaper/models/widget_stat_note.dart';
import 'package:inkpaper/platform/database_platform.dart';
import 'package:inkpaper/platform/platform_capabilities.dart';
import 'package:inkpaper/utils/note_sorting_helper.dart';
import 'package:path/path.dart';
import 'package:sqflite/sqflite.dart';
import 'package:uuid/uuid.dart';

/// 解析备份 JSON 的 `notes` 数组（`ARCH-LAYER-002 / A-07`）。
///
/// 必须是顶层函数才能交给 `compute` 在后台 isolate 执行；只做解码与结构校验，
/// 不构造 `Note`，保证跨 isolate 传输的都是 Map / List / 基本类型。
///
/// 结构非法时抛出 `Exception('Invalid backup file format')`，由调用方包装成
/// 「导入JSON笔记失败」。
List<Map<String, dynamic>> decodeBackupNotesJson(String rawJson) {
  final data = jsonDecode(rawJson) as Map<String, dynamic>;
  if (!data.containsKey('notes') || data['notes'] is! List) {
    throw Exception('Invalid backup file format'); // 无效的备份文件格式
  }

  final notes = <Map<String, dynamic>>[];
  for (final item in data['notes'] as List) {
    if (item is Map<String, dynamic>) {
      notes.add(item);
    } else if (item is Map) {
      notes.add(Map<String, dynamic>.from(item));
    }
  }
  return notes;
}

class DatabaseService {
  factory DatabaseService() => _instance;

  DatabaseService._internal();
  static final DatabaseService _instance = DatabaseService._internal();
  static Database? _database;
  static Future<Database>? _databaseInitFuture;

  /// 笔记语料版本号：每写一次 note 行就自增。
  ///
  /// 随机漫步 / 相关笔记的索引是从全库笔记派生出来的，只在语料变化时才需要
  /// 重建。以前靠「任何 `notifyListeners()` 都清空索引」来保证新鲜，代价是
  /// 切排序、翻页、切筛选也会让下一次探索重查全库并重跑后台 isolate。改成
  /// 版本号后，派生数据的缓存只需比较这一个数。
  ///
  /// 只在「确实改变了笔记行」的方法里自增；读路径（分页、搜索、按媒体筛选）
  /// 一律不动它。宁可多重建一次，也不要漏一次让探索结果过期，所以元数据写入
  /// （`remote_id`、`is_synced`）也算在内。
  static int _notesRevision = 0;

  static int get notesRevision => _notesRevision;

  static void _bumpNotesRevision() {
    _notesRevision++;
  }

  Future<Database> get database async {
    final existing = _database;
    if (existing != null) {
      return existing;
    }
    final pending = _databaseInitFuture;
    if (pending != null) {
      return pending;
    }
    final future = _initDatabase();
    _databaseInitFuture = future;
    try {
      final opened = await future;
      _database = opened;
      return opened;
    } finally {
      if (identical(_databaseInitFuture, future)) {
        _databaseInitFuture = null;
      }
    }
  }

  /// 通知 SQLite 尽量释放未使用的页缓存内存（退后台 / 系统内存告警时调用）。
  Future<void> shrinkMemory() async {
    final db = _database;
    if (db == null || !db.isOpen) {
      return;
    }
    try {
      await db.execute('PRAGMA shrink_memory');
    } on Object {
      // 忽略不支持的底层实现
    }
  }

  /// 侧边栏热力图用的极轻量投影查询：
  /// 仅读取 `id`、`createdAt` 与 `length(content)`，只在 [todayDatePrefixes]
  /// 覆盖的日期窗口内附带 `content` 和 `tags`。避免全库反序列化 `Note` /
  /// `resourceList` / `relations` 与大量历史正文常驻内存。
  Future<List<Map<String, Object?>>> getHeatmapStatRows({
    required List<String> todayDatePrefixes,
  }) async {
    final db = await database;
    if (todayDatePrefixes.isEmpty) {
      return db.rawQuery(
        'SELECT id, createdAt, length(content) AS contentLen '
        'FROM $viewActiveNotes',
      );
    }
    final placeholders =
        List<String>.filled(todayDatePrefixes.length, '?').join(', ');
    return db.rawQuery(
      'SELECT id, createdAt, length(content) AS contentLen, '
      "CASE WHEN substr(createdAt, 1, 10) IN ($placeholders) THEN content ELSE '' END AS todayContent, "
      "CASE WHEN substr(createdAt, 1, 10) IN ($placeholders) THEN tags ELSE '' END AS todayTags "
      'FROM $viewActiveNotes',
      <Object?>[...todayDatePrefixes, ...todayDatePrefixes],
    );
  }

  /// 标签页用的极轻量投影查询：仅读 `id` 与非空 `tags`，不读正文/附件/关系/时间。
  Future<List<({String id, List<String> tags})>> getActiveNoteTagsRows() async {
    final db = await database;
    final rows = await db.rawQuery(
      "SELECT id, tags FROM $viewActiveNotes WHERE tags IS NOT NULL AND tags <> ''",
    );
    final result = <({String id, List<String> tags})>[];
    for (final row in rows) {
      final id = row['id'] as String?;
      final rawTags = row['tags'] as String?;
      if (id == null || rawTags == null || rawTags.isEmpty) {
        continue;
      }
      result.add((id: id, tags: rawTags.split(',')));
    }
    return result;
  }

  /// 仅测试用：把单例指向内存库（传 `null` 复位）。
  ///
  /// 引用管理器这类「自己持有 `DatabaseService()`」的服务没法逐方法注入
  /// `executor`，只能整库替换。
  @visibleForTesting
  static void debugOverrideDatabase(Database? db) {
    _database = db;
    _databaseInitFuture = null;
  }

  /// 仅测试用：统计 [getNotes] 这种整表读取被调用的次数。
  ///
  /// 用来证明「保存一条带引用的笔记不再读全库」，生产路径只做一次自增。
  @visibleForTesting
  static int debugFullTableReadCount = 0;

  // 初始化数据库
  Future<Database> _initDatabase() async {
    final dbPath = await resolvePlatformDatabaseDirectory();
    final path = join(dbPath, AppConfig.databaseName);

    return openDatabase(
      path,
      version: schemaVersion,
      onConfigure: (db) async {
        await db.execute('PRAGMA foreign_keys = ON');
        // 性能与并发参数：WAL + NORMAL 同步在 Windows FFI 下将写事务提速 2-5x，
        // 16MB 页缓存 + 内存临时表减少大库排序落盘；返回行的 PRAGMA 须用 rawQuery。
        try {
          await db.rawQuery('PRAGMA journal_mode = WAL');
        } on Object {
          // 内存库或只读环境不支持 WAL 时静默跳过
        }
        try {
          await db.rawQuery('PRAGMA busy_timeout = 5000');
        } on Object {
          // 忽略不支持 busy_timeout 的底层实现
        }
        try {
          await db.execute('PRAGMA synchronous = NORMAL');
          await db.execute('PRAGMA temp_store = MEMORY');
          // 移动端收紧到 8MB 页缓存以控制 RSS，桌面端保留 16MB
          final cacheKb = PlatformCapabilities.isMobile ? -8000 : -16000;
          await db.execute('PRAGMA cache_size = $cacheKb');
        } on Object {
          // 忽略不支持的调优参数
        }
      },
      onCreate: (Database db, int version) => createSchema(db),
      onUpgrade: (db, oldVersion, newVersion) =>
          upgradeSchema(db, oldVersion: oldVersion, newVersion: newVersion),
      onOpen: _ensureRuntimeIndexes,
    );
  }

  static const String createNotesRemoteIdIndexSql =
      'CREATE INDEX IF NOT EXISTS idx_notes_remote_id ON notes(remote_id)';

  static const String createNotesReminderIndexSql =
      'CREATE INDEX IF NOT EXISTS idx_notes_reminder_time '
      'ON notes(reminder_time) WHERE reminder_time IS NOT NULL';

  static const String createNotesActiveCreatedIdIndexSql =
      'CREATE INDEX IF NOT EXISTS idx_notes_active_created_id '
      'ON notes(createdAt DESC, id DESC) '
      "WHERE IFNULL(rowStatus, 'NORMAL') <> 'DELETED'";

  static const String createNotesDeletedAtIndexSql =
      'CREATE INDEX IF NOT EXISTS idx_notes_deleted_at '
      'ON notes(deleted_at DESC) '
      "WHERE IFNULL(rowStatus, 'NORMAL') = 'DELETED'";

  static const String createNotesActiveFeedCreatedIndexSql =
      'CREATE INDEX IF NOT EXISTS idx_notes_active_feed_created '
      "ON notes(IFNULL(isPinned, 0) DESC, substr(replace(createdAt, ' ', 'T'), 1, 23) DESC, id DESC) "
      "WHERE IFNULL(rowStatus, 'NORMAL') <> 'DELETED'";

  static const String createNotesActiveFeedUpdatedIndexSql =
      'CREATE INDEX IF NOT EXISTS idx_notes_active_feed_updated '
      "ON notes(IFNULL(isPinned, 0) DESC, substr(replace(updatedAt, ' ', 'T'), 1, 23) DESC, id DESC) "
      "WHERE IFNULL(rowStatus, 'NORMAL') <> 'DELETED'";

  static const String createNotesActiveMonthDayIndexSql =
      'CREATE INDEX IF NOT EXISTS idx_notes_active_month_day '
      'ON notes(substr(createdAt, 6, 5), createdAt DESC) '
      "WHERE IFNULL(rowStatus, 'NORMAL') <> 'DELETED'";

  /// 补齐新装漏建或运行期新增的二级索引（幂等，已存在时为毫秒级无操作）。
  static Future<void> _ensureRuntimeIndexes(Database db) async {
    await db.execute(createNotesRemoteIdIndexSql);
    await db.execute(createNotesReminderIndexSql);
    await db.execute(createEditHistoryIndexSql);
    // 表达式/部分索引需 SQLite >= 3.9（Android API 24+ 与 Windows 均支持），低版本安全降级。
    for (final sql in const <String>[
      createNotesActiveCreatedIdIndexSql,
      createNotesDeletedAtIndexSql,
      createNotesActiveFeedCreatedIndexSql,
      createNotesActiveFeedUpdatedIndexSql,
      createNotesActiveMonthDayIndexSql,
    ]) {
      try {
        await db.execute(sql);
      } on Object {
        // 兼容极老版本 SQLite，不阻塞开库
      }
    }
  }

  static const int schemaVersion = AppConfig.databaseVersion;

  /// 待同步的远端操作队列（目前只有删除）。
  static const String tablePendingOperations = 'pending_note_operations';

  /// 仅包含「未软删」笔记的视图。
  ///
  /// 软删（`rowStatus = 'DELETED'`）的行仍留在 `notes` 表里以便撤销与同步，
  /// 所有列表、分页、搜索、统计查询都必须走这个视图，避免漏加过滤条件。
  static const String viewActiveNotes = 'active_notes';

  static const String createActiveNotesViewSql =
      'CREATE VIEW IF NOT EXISTS $viewActiveNotes AS '
      "SELECT * FROM notes WHERE IFNULL(rowStatus, 'NORMAL') <> 'DELETED'";

  /// Creates all tables/indexes for the latest schema.
  static Future<void> createSchema(Database db) async {
    // notes
    await db.execute('''
      CREATE TABLE notes(
        id TEXT PRIMARY KEY,
        content TEXT NOT NULL,
        createdAt TEXT NOT NULL,
        updatedAt TEXT NOT NULL,
        displayTime TEXT,
        tags TEXT,
        creator TEXT,
        is_synced INTEGER DEFAULT 0,
        isPinned INTEGER DEFAULT 0,
        visibility TEXT DEFAULT 'PRIVATE',
        rowStatus TEXT DEFAULT 'NORMAL',
        resourceList TEXT DEFAULT '[]',
        relations TEXT DEFAULT '[]',
        reminder_time TEXT,
        last_sync_time TEXT,
        deleted_at TEXT,
        remote_id TEXT
      )
    ''');

    // reminder_notifications
    await db.execute('''
      CREATE TABLE reminder_notifications(
        id TEXT PRIMARY KEY,
        note_id TEXT NOT NULL,
        note_title TEXT NOT NULL,
        note_content TEXT NOT NULL,
        reminder_time TEXT NOT NULL,
        triggered_at TEXT NOT NULL,
        is_read INTEGER DEFAULT 0,
        is_clicked INTEGER DEFAULT 0,
        FOREIGN KEY (note_id) REFERENCES notes (id) ON DELETE CASCADE
      )
    ''');

    await db.execute('''
      CREATE INDEX idx_reminder_triggered_at ON reminder_notifications(triggered_at)
    ''');
    await db.execute('''
      CREATE INDEX idx_reminder_note_id ON reminder_notifications(note_id)
    ''');

    // notes 查询索引（v9）：列表按 createdAt 倒序分页、同步按 is_synced 过滤
    await db.execute('''
      CREATE INDEX idx_notes_created_at ON notes(createdAt DESC)
    ''');
    await db.execute('''
      CREATE INDEX idx_notes_is_synced ON notes(is_synced)
    ''');
    await db.execute(createNotesRemoteIdIndexSql);
    await db.execute(createNotesReminderIndexSql);
    for (final sql in const <String>[
      createNotesActiveCreatedIdIndexSql,
      createNotesDeletedAtIndexSql,
      createNotesActiveFeedCreatedIndexSql,
      createNotesActiveFeedUpdatedIndexSql,
      createNotesActiveMonthDayIndexSql,
    ]) {
      try {
        await db.execute(sql);
      } on Object {
        // 兼容极老版本 SQLite
      }
    }

    // 软删过滤视图（v10）
    await db.execute(createActiveNotesViewSql);

    // 待同步的远端操作队列（v11）
    await db.execute(createPendingOperationsSql);

    // 编辑历史版本（v13）
    await db.execute(createEditHistorySql);
    await db.execute(createEditHistoryIndexSql);

    // 洞察历史（v14）
    await db.execute(createInsightReportsSql);
    await db.execute(createInsightReportsIndexSql);

    // Obsidian 导入来源与已导入映射（v17）
    await db.execute(createObsidianSourcesSql);
    await db.execute(createObsidianBindingsSql);
    await db.execute(createObsidianBindingsIndexSql);

    // 笔记录音关联表（v18）
    await db.execute(createNoteRecordingsSql);
    await db.execute(createNoteRecordingsIndexSql);
  }

  /// 笔记录音（v18）。一条笔记对应零到多段录音（方案 6.1）。
  static const String tableNoteRecordings = 'note_recordings';

  static const String createNoteRecordingsSql = '''
    CREATE TABLE IF NOT EXISTS $tableNoteRecordings(
      recording_id TEXT PRIMARY KEY,
      note_id TEXT NOT NULL,
      relative_path TEXT NOT NULL,
      mime_type TEXT NOT NULL DEFAULT 'audio/wav',
      duration_ms INTEGER NOT NULL DEFAULT 0,
      byte_length INTEGER NOT NULL DEFAULT 0,
      sha256 TEXT NOT NULL DEFAULT '',
      created_at TEXT,
      sort_order INTEGER NOT NULL DEFAULT 0,
      transcription_status TEXT NOT NULL DEFAULT 'done',
      model_version TEXT
    )
  ''';

  static const String createNoteRecordingsIndexSql = '''
    CREATE INDEX IF NOT EXISTS idx_note_recordings_note
    ON $tableNoteRecordings(note_id)
  ''';

  /// Obsidian 导入的来源注册表（v17）。
  ///
  /// `source_id` 是**用户显式确认**的来源身份，不是 vault 目录名、也不是某次
  /// 目录授权的临时路径：目录改名、重新授权都不改变它。`display_name` 只用于
  /// 展示，任何身份判定都不读它。
  static const String tableObsidianSources = 'obsidian_import_sources';

  static const String createObsidianSourcesSql = '''
    CREATE TABLE IF NOT EXISTS $tableObsidianSources(
      source_id TEXT PRIMARY KEY,
      display_name TEXT NOT NULL DEFAULT '',
      created_at TEXT NOT NULL,
      last_used_at TEXT
    )
  ''';

  /// 已导入记录与本地笔记的映射（v17）。
  ///
  /// `source_key` = `<source_id>|<相对路径>`，与 `ObsidianNoteIdentity.sourceKey`
  /// 同口径。它既要支持「同一来源重导判重复」，也要靠两个指纹区分
  /// 「源文变了」与「本地被编辑过」——两者都不自动覆盖。
  static const String tableObsidianBindings = 'obsidian_import_bindings';

  static const String createObsidianBindingsSql = '''
    CREATE TABLE IF NOT EXISTS $tableObsidianBindings(
      source_key TEXT PRIMARY KEY,
      source_id TEXT NOT NULL,
      relative_path TEXT NOT NULL,
      local_note_id TEXT NOT NULL,
      file_fingerprint TEXT NOT NULL,
      content_fingerprint TEXT NOT NULL DEFAULT '',
      imported_at TEXT NOT NULL
    )
  ''';

  static const String createObsidianBindingsIndexSql = '''
    CREATE INDEX IF NOT EXISTS idx_obsidian_bindings_source
    ON $tableObsidianBindings(source_id)
  ''';

  static const String createPendingOperationsSql = '''
    CREATE TABLE IF NOT EXISTS $tablePendingOperations(
      note_id TEXT NOT NULL,
      operation TEXT NOT NULL,
      created_at TEXT NOT NULL,
      attempts INTEGER DEFAULT 0,
      last_error TEXT,
      PRIMARY KEY (note_id, operation)
    )
  ''';

  /// 编辑历史版本（v13）：编辑过程中自动快照，供「历史版本」回看与恢复。
  /// 只存正文 markdown（图片在快照里是路径，原图还在即可恢复）；
  /// 不进同步，纯本地。
  static const String tableEditHistory = 'note_edit_history';

  static const String createEditHistorySql = '''
    CREATE TABLE IF NOT EXISTS $tableEditHistory(
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      note_id TEXT NOT NULL,
      content TEXT NOT NULL,
      created_at TEXT NOT NULL
    )
  ''';

  static const String createEditHistoryIndexSql = '''
    CREATE INDEX IF NOT EXISTS idx_edit_history_note
    ON $tableEditHistory(note_id, created_at DESC)
  ''';

  /// 洞察历史（v14）：每生成一份洞察存一条，供「历史」里回看。
  ///
  /// v15 起补三列：标题（模型从正文里提炼的那句）、思考过程、来源笔记 id。
  /// 思考过程本来没打算存（动辄上万字），但没有它回看时就只剩结论、看不到
  /// 论证过程，而报告本身最值钱的部分恰恰在那条推理链上。全文纯本地，不
  /// 进同步，体积不是问题。
  static const String tableInsightReports = 'insight_reports';

  static const String createInsightReportsSql = '''
    CREATE TABLE IF NOT EXISTS $tableInsightReports(
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      lens_id TEXT NOT NULL,
      lens_name TEXT NOT NULL,
      scope_label TEXT NOT NULL,
      note_count INTEGER DEFAULT 0,
      content TEXT NOT NULL,
      title TEXT DEFAULT '',
      summary TEXT DEFAULT '',
      reasoning TEXT DEFAULT '',
      source_ids TEXT DEFAULT '',
      created_at TEXT NOT NULL
    )
  ''';

  static const String createInsightReportsIndexSql = '''
    CREATE INDEX IF NOT EXISTS idx_insight_reports_created
    ON $tableInsightReports(created_at DESC)
  ''';

  /// 按标签精确匹配的 SQL 片段：tags 列存成逗号拼接串，
  /// 用前后补逗号的方式做整词匹配，避免 `LIKE '%tag%'` 命中同前缀标签。
  static const String tagMatchWhereClause =
      r"',' || IFNULL(tags, '') || ',' LIKE ? ESCAPE '\'";

  /// 构造 [tagMatchWhereClause] 所需的 LIKE 模式。
  static String tagMatchPattern(String tag) =>
      '%,${_escapeLikeValue(tag.trim())},%';

  static String _escapeLikeValue(String value) => value
      .replaceAll(r'\', r'\\')
      .replaceAll('%', r'\%')
      .replaceAll('_', r'\_');

  /// Upgrades an existing DB to the latest schema.
  static Future<void> upgradeSchema(
    Database db, {
    required int oldVersion,
    required int newVersion,
  }) async {
    if (oldVersion < 1) {
      await db.execute(
        'ALTER TABLE notes ADD COLUMN is_synced INTEGER DEFAULT 0',
      );
      await db.execute(
        'ALTER TABLE notes ADD COLUMN isPinned INTEGER DEFAULT 0',
      );
      await db.execute(
        'ALTER TABLE notes ADD COLUMN visibility TEXT DEFAULT "PRIVATE"',
      );
    }
    if (oldVersion < 2) {
      await db.execute(
        'ALTER TABLE notes ADD COLUMN resourceList TEXT DEFAULT "[]"',
      );
    }
    if (oldVersion < 3) {
      await db.execute(
        'ALTER TABLE notes ADD COLUMN relations TEXT DEFAULT "[]"',
      );
    }
    if (oldVersion < 4) {
      await db.execute('ALTER TABLE notes ADD COLUMN reminder_time TEXT');
    }
    if (oldVersion < 5) {
      // v5: reminder_notifications
      await db.execute('''
        CREATE TABLE IF NOT EXISTS reminder_notifications(
          id TEXT PRIMARY KEY,
          note_id TEXT NOT NULL,
          note_title TEXT NOT NULL,
          note_content TEXT NOT NULL,
          reminder_time TEXT NOT NULL,
          triggered_at TEXT NOT NULL,
          is_read INTEGER DEFAULT 0,
          is_clicked INTEGER DEFAULT 0,
          FOREIGN KEY (note_id) REFERENCES notes (id) ON DELETE CASCADE
        )
      ''');

      await db.execute('''
        CREATE INDEX IF NOT EXISTS idx_reminder_triggered_at ON reminder_notifications(triggered_at)
      ''');
      await db.execute('''
        CREATE INDEX IF NOT EXISTS idx_reminder_note_id ON reminder_notifications(note_id)
      ''');
    }
    if (oldVersion < 6) {
      // v6: rowStatus
      await db.execute(
        'ALTER TABLE notes ADD COLUMN rowStatus TEXT DEFAULT "NORMAL"',
      );
    }
    if (oldVersion < 7) {
      // v7: WebDAV last sync time
      await db.execute('ALTER TABLE notes ADD COLUMN last_sync_time TEXT');
    }
    if (oldVersion < 9) {
      // v9: notes 查询索引
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_notes_created_at ON notes(createdAt DESC)',
      );
      // is_synced 由 v1 迁移补列；对缺列的历史库做防御性判断，避免升级直接失败
      final columns = await db.rawQuery('PRAGMA table_info(notes)');
      final hasIsSynced = columns.any((row) => row['name'] == 'is_synced');
      if (hasIsSynced) {
        await db.execute(
          'CREATE INDEX IF NOT EXISTS idx_notes_is_synced ON notes(is_synced)',
        );
      }
    }
    if (oldVersion < 10) {
      // v10: 软删除
      if (!await _hasColumn(db, 'notes', 'deleted_at')) {
        await db.execute('ALTER TABLE notes ADD COLUMN deleted_at TEXT');
      }
      await db.execute(createActiveNotesViewSql);
    }
    if (oldVersion < 11) {
      // v11: 待同步的远端操作队列
      await db.execute(createPendingOperationsSql);
    }
    if (oldVersion < 12) {
      // v12: 服务端 uid 独立成列，与本地 uuid 主键解耦
      if (!await _hasColumn(db, 'notes', 'remote_id')) {
        await db.execute('ALTER TABLE notes ADD COLUMN remote_id TEXT');
      }
      await db.execute(
        'CREATE INDEX IF NOT EXISTS idx_notes_remote_id ON notes(remote_id)',
      );
    }
    if (oldVersion < 13) {
      // v13: 编辑历史版本
      await db.execute(createEditHistorySql);
      await db.execute(createEditHistoryIndexSql);
    }
    if (oldVersion < 14) {
      // v14: 洞察历史
      await db.execute(createInsightReportsSql);
      await db.execute(createInsightReportsIndexSql);
    }
    if (oldVersion < 15) {
      // v15: 洞察历史补标题、思考过程与来源笔记 id。
      // 老库的表里没有这三列，必须逐列补；_hasColumn 兜一下，重复升级不报错。
      const additions = <String, String>{
        'title': "TEXT DEFAULT ''",
        'reasoning': "TEXT DEFAULT ''",
        'source_ids': "TEXT DEFAULT ''",
      };
      for (final entry in additions.entries) {
        if (!await _hasColumn(db, tableInsightReports, entry.key)) {
          await db.execute(
            'ALTER TABLE $tableInsightReports '
            'ADD COLUMN ${entry.key} ${entry.value}',
          );
        }
      }
    }
    if (oldVersion < 16) {
      // v16: 洞察历史补「分析摘要」列。必须排在 v14 建表、v15 补列之后，
      // 老库才能一路升上来。老记录没有摘要，读出来是空串，界面不挂卡片。
      if (!await _hasColumn(db, tableInsightReports, 'summary')) {
        await db.execute(
          'ALTER TABLE $tableInsightReports '
          "ADD COLUMN summary TEXT DEFAULT ''",
        );
      }
    }
    if (oldVersion < 17) {
      // v17: Obsidian 导入的来源注册表与已导入映射。纯增量建表，无数据回填，
      // 不动任何既有表；老库一路升上来后与新建库结构一致。
      await db.execute(createObsidianSourcesSql);
      await db.execute(createObsidianBindingsSql);
      await db.execute(createObsidianBindingsIndexSql);
    }
    if (oldVersion < 18) {
      // v18: 笔记录音关联表（note_recordings）。纯增量建表，无数据回填。
      await db.execute(createNoteRecordingsSql);
      await db.execute(createNoteRecordingsIndexSql);
    }
  }

  static Future<bool> _hasColumn(
    Database db,
    String table,
    String column,
  ) async {
    final columns = await db.rawQuery('PRAGMA table_info($table)');
    return columns.any((row) => row['name'] == column);
  }

  // 保存笔记到数据库
  Future<void> saveNote(Note note) async {
    final db = await database;
    await upsertNote(db, note);
  }

  /// 查本地笔记绑定的服务端 uid（Memos memo uid）。
  ///
  /// 未绑定（本地新建尚未上传 / 旧数据）返回 null，调用方回退用本地 id。
  /// 故意不过滤软删行：删除补交时要靠它拿到远端 uid。
  Future<String?> getRemoteIdForNote(String noteId) async {
    final db = await database;
    final rows = await db.query(
      'notes',
      columns: ['remote_id'],
      where: 'id = ?',
      whereArgs: [noteId],
      limit: 1,
    );
    if (rows.isEmpty) {
      return null;
    }
    final value = rows.first['remote_id'] as String?;
    return (value == null || value.isEmpty) ? null : value;
  }

  /// 写入单条笔记。
  ///
  /// 不用 `ConflictAlgorithm.replace`：SQLite 的 REPLACE 是「删旧行 + 插新行」，
  /// 会把 `deleted_at` 一起丢掉，导致软删的笔记被任意一次保存"复活"。
  /// 这里先 UPDATE（已软删的行不命中），再 INSERT（行已存在时忽略），
  /// 因此删除状态是黏性的，只能通过 [restoreDeletedNote] 解除。
  static Future<void> upsertNote(DatabaseExecutor db, Note note) async {
    final map = note.toMap();
    final updated = await db.update(
      'notes',
      map,
      where: "id = ? AND IFNULL(rowStatus, 'NORMAL') <> 'DELETED'",
      whereArgs: [note.id],
    );
    if (updated > 0) {
      _bumpNotesRevision();
      return;
    }
    await db.insert(
      'notes',
      map,
      conflictAlgorithm: ConflictAlgorithm.ignore,
    );
    _bumpNotesRevision();
  }

  // 更新笔记
  Future<void> updateNote(Note note) async {
    final db = await database;
    await db.update(
      'notes',
      note.toMap(),
      where: "id = ? AND IFNULL(rowStatus, 'NORMAL') <> 'DELETED'",
      whereArgs: [note.id],
    );
    _bumpNotesRevision();
  }

  /// 只把某条笔记的提醒时间清空，不碰其它任何字段。
  ///
  /// 通知点击后要清提醒：这时内存里那份可能是旧版（首页缓存没跟上库里的
  /// 最新正文），整行 [updateNote] 会把库里的新正文、新 `updatedAt` 覆盖回
  /// 旧值。这里只写 `reminder_time` 一列。返回是否真的更新到一行（笔记已
  /// 被软删、不存在、或本来就没有提醒时返回 false）。
  ///
  /// `WHERE` 里带 `reminder_time IS NOT NULL`：SQLite 的 UPDATE 即使新值与
  /// 旧值相同也会算作改动了行，重复取消就会白写一次、白推进修订号。加上这个
  /// 条件后，没有提醒的行根本不进匹配集，修订号也不会动。
  Future<bool> clearNoteReminderTime(String id) async {
    final db = await database;
    final updated = await db.update(
      'notes',
      {'reminder_time': null},
      where: 'id = ? AND reminder_time IS NOT NULL '
          "AND IFNULL(rowStatus, 'NORMAL') <> 'DELETED'",
      whereArgs: [id],
    );
    if (updated > 0) {
      _bumpNotesRevision();
    }
    return updated > 0;
  }

  /// 为现有笔记写入提醒时间，保留数据库里的其它字段。
  Future<bool> setNoteReminderTime(String id, DateTime time) async {
    final db = await database;
    final updated = await db.update(
      'notes',
      {'reminder_time': time.toIso8601String()},
      where: "id = ? AND IFNULL(rowStatus, 'NORMAL') <> 'DELETED'",
      whereArgs: [id],
    );
    if (updated > 0) {
      _bumpNotesRevision();
    }
    return updated > 0;
  }

  /// 修正历史数据里「updatedAt 早于 createdAt」的行（时区错位一天等）。
  ///
  /// 读路径已经在 [Note] 构造函数里做过钳制，这里把库里的原始值也写正，
  /// 否则导出的备份、SQL 侧排序仍会带着错误时间。返回修正条数。
  Future<int> fixInvalidNoteTimestamps() async {
    final db = await database;
    final rows = await db.query(
      'notes',
      columns: ['id', 'createdAt', 'updatedAt'],
    );
    final toFix = <(String, String)>[];
    for (final row in rows) {
      final created = DateTime.tryParse(row['createdAt']?.toString() ?? '');
      final updated = DateTime.tryParse(row['updatedAt']?.toString() ?? '');
      if (created == null || updated == null || !updated.isBefore(created)) {
        continue;
      }
      final id = row['id']?.toString();
      if (id != null && id.isNotEmpty) {
        toFix.add((id, created.toIso8601String()));
      }
    }
    if (toFix.isEmpty) {
      return 0;
    }
    await db.transaction((txn) async {
      final batch = txn.batch();
      for (final (id, iso) in toFix) {
        batch.update(
          'notes',
          {'updatedAt': iso},
          where: 'id = ?',
          whereArgs: [id],
        );
      }
      await batch.commit(noResult: true);
    });
    _bumpNotesRevision();
    debugPrint(
      'DatabaseService: 修正 ${toFix.length} 条笔记的 updatedAt（早于 createdAt）',
    );
    return toFix.length;
  }

  /// 按 ID 批量查询笔记（包含已软删行），供同步一致性校验避免全表扫描。
  Future<List<Note>> getNotesByIdsIncludingDeleted(
    Iterable<String> ids, {
    DatabaseExecutor? executor,
  }) async {
    final uniqueIds = ids.where((id) => id.isNotEmpty).toSet().toList();
    if (uniqueIds.isEmpty) {
      return const <Note>[];
    }
    final db = executor ?? await database;
    const chunkSize = 900;
    final results = <Note>[];
    for (var start = 0; start < uniqueIds.length; start += chunkSize) {
      final end = (start + chunkSize > uniqueIds.length)
          ? uniqueIds.length
          : start + chunkSize;
      final chunk = uniqueIds.sublist(start, end);
      final placeholders = List<String>.filled(chunk.length, '?').join(',');
      final rows = await db.query(
        'notes',
        where: 'id IN ($placeholders)',
        whereArgs: chunk,
      );
      results.addAll(rows.map(Note.fromMap));
    }
    return results;
  }

  // 物理删除笔记（彻底删除，不可恢复）
  Future<void> deleteNote(String id) async {
    final db = await database;
    await db.delete(
      'notes',
      where: 'id = ?',
      whereArgs: [id],
    );
    _bumpNotesRevision();
  }

  // ── 软删除 / 最近删除 ─────────────────────────────────────────────────

  /// 软删除：保留行以便撤销与「最近删除」，只打删除标记。
  Future<void> softDeleteNote(
    String id, {
    DatabaseExecutor? executor,
    DateTime? deletedAt,
  }) async {
    final db = executor ?? await database;
    await db.update(
      'notes',
      {
        'rowStatus': 'DELETED',
        'deleted_at': (deletedAt ?? DateTime.now()).toIso8601String(),
        'is_synced': 0,
      },
      where: 'id = ?',
      whereArgs: [id],
    );
    _bumpNotesRevision();

    // 服务端笔记需要删除远端数据：先入队，删除失败时由同步补交
    if (!Note.isLocalId(id)) {
      await enqueuePendingDelete(id, executor: db);
    }
  }

  /// 从「最近删除」恢复为正常笔记。
  Future<void> restoreDeletedNote(
    String id, {
    DatabaseExecutor? executor,
  }) async {
    final db = executor ?? await database;
    await db.update(
      'notes',
      {
        'rowStatus': 'NORMAL',
        'deleted_at': null,
        'is_synced': 0,
      },
      where: 'id = ?',
      whereArgs: [id],
    );
    _bumpNotesRevision();
  }

  /// 「最近删除」列表，按删除时间倒序。
  Future<List<Note>> getDeletedNotes({DatabaseExecutor? executor}) async {
    final db = executor ?? await database;
    final maps = await db.query(
      'notes',
      where: "IFNULL(rowStatus, 'NORMAL') = 'DELETED'",
      orderBy: 'deleted_at DESC',
    );
    return maps.map(Note.fromMap).toList();
  }

  /// 「最近删除」中的笔记数量。
  Future<int> getDeletedNotesCount({DatabaseExecutor? executor}) async {
    final db = executor ?? await database;
    final result = await db.rawQuery(
      'SELECT COUNT(*) as count FROM notes '
      "WHERE IFNULL(rowStatus, 'NORMAL') = 'DELETED'",
    );
    return result.isNotEmpty ? (result.first['count'] as int? ?? 0) : 0;
  }

  Future<void> _enqueueV2TombstonesForPurge(
    DatabaseExecutor executor,
    List<String> noteIds,
  ) async {
    if (noteIds.isEmpty) {
      return;
    }
    final tables = await executor.rawQuery(
      "SELECT name FROM sqlite_master WHERE type = 'table' AND name IN ("
      "'webdav_v2_binding', 'webdav_v2_baselines', 'webdav_v2_edits')",
    );
    if (tables.length < 3) {
      return;
    }
    final bindings = await executor.query(
      'webdav_v2_binding',
      columns: ['library'],
      where: 'active = 1',
    );
    if (bindings.isEmpty) {
      return;
    }
    const uuid = Uuid();
    final nowIso = DateTime.now().toUtc().toIso8601String();
    const chunkSize = 400;
    for (final binding in bindings) {
      final libraryId = binding['library'] as String?;
      if (libraryId == null || libraryId.isEmpty) {
        continue;
      }
      for (var i = 0; i < noteIds.length; i += chunkSize) {
        final end =
            (i + chunkSize < noteIds.length) ? i + chunkSize : noteIds.length;
        final chunk = noteIds.sublist(i, end);
        final placeholders = List.filled(chunk.length, '?').join(',');
        final baselines = await executor.query(
          'webdav_v2_baselines',
          columns: ['note_id', 'revision_id', 'revision'],
          where: 'library_id = ? AND note_id IN ($placeholders)',
          whereArgs: [libraryId, ...chunk],
        );
        for (final row in baselines) {
          final rawRevision = row['revision'];
          if (rawRevision is! String) {
            continue;
          }
          final Object? decoded;
          try {
            decoded = jsonDecode(rawRevision);
          } on Object {
            continue;
          }
          if (decoded is! Map) {
            continue;
          }
          if (decoded['deleted'] == true) {
            continue;
          }
          final noteId = row['note_id']! as String;
          final baseRevisionId = row['revision_id'] as String?;
          final rawFields = decoded['fields'];
          final fields = rawFields is Map
              ? Map<String, Object?>.from(rawFields)
              : <String, Object?>{};
          fields['rowStatus'] = 'DELETED';
          fields['deletedAt'] = nowIso;
          await executor.insert(
            'webdav_v2_edits',
            {
              'library_id': libraryId,
              'note_id': noteId,
              'operation_id': uuid.v4(),
              'base_revision_id': baseRevisionId,
              'body': '',
              'deleted': 1,
              'fields': jsonEncode(fields),
              'in_flight': 0,
            },
            conflictAlgorithm: ConflictAlgorithm.replace,
          );
        }
      }
    }
  }

  /// 彻底删除一条已软删的笔记（不可恢复）。
  Future<void> purgeDeletedNote(
    String id, {
    DatabaseExecutor? executor,
  }) async {
    final db = executor ?? await database;
    Future<void> run(DatabaseExecutor txn) async {
      final rows = await txn.query(
        'notes',
        columns: ['id'],
        where: "id = ? AND IFNULL(rowStatus, 'NORMAL') = 'DELETED'",
        whereArgs: [id],
      );
      if (rows.isEmpty) {
        return;
      }
      await _enqueueV2TombstonesForPurge(txn, [id]);
      await txn.delete(
        'notes',
        where: "id = ? AND IFNULL(rowStatus, 'NORMAL') = 'DELETED'",
        whereArgs: [id],
      );
    }

    if (db is Database) {
      await db.transaction(run);
    } else {
      await run(db);
    }
    _bumpNotesRevision();
  }

  /// 清空「最近删除」，返回被彻底删除的条数。
  Future<int> purgeAllDeletedNotes({DatabaseExecutor? executor}) async {
    final db = executor ?? await database;
    Future<int> run(DatabaseExecutor txn) async {
      final rows = await txn.query(
        'notes',
        columns: ['id'],
        where: "IFNULL(rowStatus, 'NORMAL') = 'DELETED'",
      );
      final ids = rows.map((row) => row['id']! as String).toList();
      if (ids.isEmpty) {
        return 0;
      }
      await _enqueueV2TombstonesForPurge(txn, ids);
      return txn.delete(
        'notes',
        where: "IFNULL(rowStatus, 'NORMAL') = 'DELETED'",
      );
    }

    final removed = db is Database ? await db.transaction(run) : await run(db);
    if (removed > 0) {
      _bumpNotesRevision();
    }
    return removed;
  }

  // ── 待同步的远端操作（删除补交） ─────────────────────────────────────

  /// 记录一条「服务端还没删成功」的删除操作，供下次同步补交。
  Future<void> enqueuePendingDelete(
    String noteId, {
    DatabaseExecutor? executor,
  }) async {
    final db = executor ?? await database;
    await db.insert(
      tablePendingOperations,
      {
        'note_id': noteId,
        'operation': 'delete',
        'created_at': DateTime.now().toIso8601String(),
      },
      conflictAlgorithm: ConflictAlgorithm.ignore,
    );
  }

  /// 待补交的删除操作（按加入顺序）。
  Future<List<String>> getPendingDeleteNoteIds({
    DatabaseExecutor? executor,
  }) async {
    final db = executor ?? await database;
    final rows = await db.query(
      tablePendingOperations,
      columns: ['note_id'],
      where: 'operation = ?',
      whereArgs: ['delete'],
      orderBy: 'created_at ASC',
    );
    return rows.map((row) => row['note_id']! as String).toList();
  }

  /// 待补交的删除条数。
  Future<int> getPendingDeleteCount({DatabaseExecutor? executor}) async {
    final db = executor ?? await database;
    final result = await db.rawQuery(
      'SELECT COUNT(*) as count FROM $tablePendingOperations '
      'WHERE operation = ?',
      ['delete'],
    );
    return result.isNotEmpty ? (result.first['count'] as int? ?? 0) : 0;
  }

  /// 服务端删除成功后移除该条待补交记录。
  Future<void> clearPendingDelete(
    String noteId, {
    DatabaseExecutor? executor,
  }) async {
    final db = executor ?? await database;
    await db.delete(
      tablePendingOperations,
      where: 'note_id = ? AND operation = ?',
      whereArgs: [noteId, 'delete'],
    );
  }

  /// 补交失败时累加重试次数并记录原因（不阻塞后续同步）。
  Future<void> markPendingDeleteAttempt(
    String noteId, {
    String? error,
    DatabaseExecutor? executor,
  }) async {
    final db = executor ?? await database;
    await db.rawUpdate(
      'UPDATE $tablePendingOperations '
      'SET attempts = IFNULL(attempts, 0) + 1, last_error = ? '
      'WHERE note_id = ? AND operation = ?',
      [error, noteId, 'delete'],
    );
  }

  // ── 待同步的远端操作（上传失败重试） ─────────────────────────────────

  /// 记录一条「上传失败、待重试」的笔记。
  ///
  /// 与删除补交共用 `pending_note_operations`，用 `operation = 'upsert'` 区分。
  /// 表里已有 `attempts` / `last_error`，不需要再改 schema。
  Future<void> enqueuePendingUpsert(
    String noteId, {
    DatabaseExecutor? executor,
  }) async {
    final db = executor ?? await database;
    await db.insert(
      tablePendingOperations,
      {
        'note_id': noteId,
        'operation': 'upsert',
        'created_at': DateTime.now().toIso8601String(),
      },
      conflictAlgorithm: ConflictAlgorithm.ignore,
    );
  }

  /// 各笔记已累计的上传失败次数。
  Future<Map<String, int>> getPendingUpsertAttempts({
    DatabaseExecutor? executor,
  }) async {
    final db = executor ?? await database;
    final rows = await db.query(
      tablePendingOperations,
      columns: ['note_id', 'attempts'],
      where: 'operation = ?',
      whereArgs: ['upsert'],
    );
    return {
      for (final row in rows)
        row['note_id']! as String: (row['attempts'] as int?) ?? 0,
    };
  }

  /// 累加一次上传失败，并记录原因。
  Future<void> markPendingUpsertAttempt(
    String noteId, {
    String? error,
    DatabaseExecutor? executor,
  }) async {
    final db = executor ?? await database;
    await enqueuePendingUpsert(noteId, executor: db);
    await db.rawUpdate(
      'UPDATE $tablePendingOperations '
      'SET attempts = IFNULL(attempts, 0) + 1, last_error = ? '
      'WHERE note_id = ? AND operation = ?',
      [error, noteId, 'upsert'],
    );
  }

  /// 上传成功后清除失败记录（同时把 attempts 归零）。
  Future<void> clearPendingUpsert(
    String noteId, {
    DatabaseExecutor? executor,
  }) async {
    final db = executor ?? await database;
    await db.delete(
      tablePendingOperations,
      where: 'note_id = ? AND operation = ?',
      whereArgs: [noteId, 'upsert'],
    );
  }

  /// 清理软删超过 [age] 的笔记（回收站保留期）。返回清理条数。
  Future<int> purgeDeletedNotesOlderThan(
    Duration age, {
    DatabaseExecutor? executor,
  }) async {
    final db = executor ?? await database;
    final threshold = DateTime.now().subtract(age).toIso8601String();
    Future<int> run(DatabaseExecutor txn) async {
      final rows = await txn.query(
        'notes',
        columns: ['id'],
        where: "IFNULL(rowStatus, 'NORMAL') = 'DELETED' "
            'AND IFNULL(deleted_at, ?) < ?',
        whereArgs: [threshold, threshold],
      );
      final ids = rows.map((row) => row['id']! as String).toList();
      if (ids.isEmpty) {
        return 0;
      }
      await _enqueueV2TombstonesForPurge(txn, ids);
      return txn.delete(
        'notes',
        where: "IFNULL(rowStatus, 'NORMAL') = 'DELETED' "
            'AND IFNULL(deleted_at, ?) < ?',
        whereArgs: [threshold, threshold],
      );
    }

    return db is Database ? await db.transaction(run) : await run(db);
  }

  /// 软删超过 [age] 的笔记 id（到期清理前用来先找出要连带清理的录音）。
  Future<List<String>> getDeletedNoteIdsOlderThan(
    Duration age, {
    DatabaseExecutor? executor,
  }) async {
    final db = executor ?? await database;
    final threshold = DateTime.now().subtract(age).toIso8601String();
    final rows = await db.query(
      'notes',
      columns: ['id'],
      where: "IFNULL(rowStatus, 'NORMAL') = 'DELETED' "
          'AND IFNULL(deleted_at, ?) < ?',
      whereArgs: [threshold, threshold],
    );
    return rows.map((r) => r['id']! as String).toList();
  }

  // 获取所有笔记
  /// 获取所有笔记（兼容旧代码）
  Future<List<Note>> getNotes() async {
    debugFullTableReadCount++;
    final db = await database;
    final List<Map<String, dynamic>> maps =
        await db.query(viewActiveNotes, orderBy: 'createdAt DESC');

    return List.generate(maps.length, (i) => Note.fromMap(maps[i]));
  }

  /// 分块读取全部笔记（含软删行），按 `id ASC` 稳定分页，供同步引擎低内存扫描。
  Future<List<Note>> getNotesPage({
    required int limit,
    required int offset,
  }) async {
    final db = await database;
    final maps = await db.query(
      'notes',
      orderBy: 'id ASC',
      limit: limit,
      offset: offset,
    );
    return maps.map(Note.fromMap).toList();
  }

  /// 按 ID 读取单条笔记（含软删行），供同步引擎按需水合。
  Future<Note?> getNoteByIdIncludingDeleted(String id) async {
    final db = await database;
    final rows = await db.query(
      'notes',
      where: 'id = ?',
      whereArgs: [id],
      limit: 1,
    );
    return rows.isEmpty ? null : Note.fromMap(rows.first);
  }

  /// 桌面提醒轮询专用窄查询：只查未删除且 `reminder_time` 非空的笔记，
  /// 避免每 30 秒把整张笔记表扫进内存再过滤提醒字段。
  Future<List<Note>> getNotesWithReminders() async {
    final db = await database;
    final List<Map<String, dynamic>> maps = await db.query(
      viewActiveNotes,
      where: 'reminder_time IS NOT NULL',
      orderBy: 'reminder_time ASC',
    );
    return maps.map(Note.fromMap).toList();
  }

  /// 桌面小组件统计用的窄列读取（整库）。
  ///
  /// 快照只用到正文、三个时间字段、标签和几个状态位。关系列表是同步写进来的
  /// 一段 JSON，`Note.fromMap` 会对每行 `jsonDecode` 一次，但它不参与任何
  /// 统计；千条级的库上一次快照构建就白解几万条关系。附件列表要留着，
  /// 回顾/置顶卡片的「这是一条含图片的笔记」靠它判断。
  ///
  /// 另外这里不再构造 `Note`：每构造一个 `Note` 要解析 3 个**本地** `DateTime`，
  /// 而 `DateTime(y, m, d, …)` 每次都要向系统查时区偏移（本机约 45µs），
  /// 1500 行就是 200ms 级、且全是白花——统计只需要「哪一天」和「谁更新得晚」。
  /// 返回的 [WidgetStatNote] 只存 ISO 字符串，真要格式化时才解析。
  ///
  /// 首屏快照需要完整笔记（落盘要 `toMap`），走 [getRecentActiveNotes]。
  Future<List<WidgetStatNote>> getWidgetStatNotes() async {
    debugFullTableReadCount++;
    final db = await database;
    final rows = await db.rawQuery(
      'SELECT id, content, createdAt, updatedAt, displayTime, tags, '
      'is_synced, isPinned, resourceList, rowStatus '
      'FROM $viewActiveNotes ORDER BY createdAt DESC',
    );
    return List.generate(rows.length, (i) => WidgetStatNote.fromRow(rows[i]));
  }

  /// 最近 [limit] 条笔记的完整行（含关系与附件列表）。
  ///
  /// 首屏快照只缓存最新的一屏，没必要为了它把整库构造成完整笔记。
  Future<List<Note>> getRecentActiveNotes(
    int limit, {
    DatabaseExecutor? executor,
  }) async {
    if (limit <= 0) {
      return const <Note>[];
    }
    final db = executor ?? await database;
    final maps = await db.query(
      viewActiveNotes,
      orderBy: 'createdAt DESC',
      limit: limit,
    );
    return List.generate(maps.length, (i) => Note.fromMap(maps[i]));
  }

  /// 分页获取笔记（性能优化）
  ///
  /// 排序完全由 [sortOrder] 决定（置顶优先 → 时间字段 → id 兜底），与首页
  /// 内存里的 [noteComparator] 同一套规则。以前这里写死 `createdAt DESC`、
  /// 再由首页对已加载的部分重排，切到「最近编辑」时深页里那条刚编辑过的
  /// 老笔记要翻到底才会出现。
  Future<List<Note>> getNotesPaged({
    int page = 0,
    int pageSize = 50,
    SortOrder sortOrder = SortOrder.newest,
    DatabaseExecutor? executor,
  }) async {
    final db = executor ?? await database;
    final offset = page * pageSize;

    final List<Map<String, dynamic>> maps = await db.query(
      viewActiveNotes,
      orderBy: noteOrderBySql(sortOrder),
      limit: pageSize,
      offset: offset,
    );

    return List.generate(maps.length, (i) => Note.fromMap(maps[i]));
  }

  /// 按媒体类型筛选笔记（「有图片」/「有视频」）。
  ///
  /// 首页是 50 条一页的分页缓存，没滑到的笔记根本不在内存里，所以画廊那套
  /// 「扫 appProvider.notes」的做法天然只覆盖已加载的部分。这里直接查库：
  ///
  /// 1. 先用 `content LIKE '%!['`（图片和视频共用 markdown 写法）加
  ///    resourceList 非空做粗筛，把候选压到「可能带媒体」的那部分；
  /// 2. 再用 [NoteMediaFilter.matches] 精确判定，口径与卡片九宫格、详情页
  ///    完全一致（视频在那边已经和图片互斥）。
  ///
  /// SQL 不做精确判定是有意的：视频扩展名、alt 约定、服务端无扩展名资源
  /// 这几条规则散在 `MediaPaths` 里，抄一份到 SQL 里迟早和 Dart 侧对不上。
  Future<List<Note>> getNotesByMedia(
    NoteMediaFilter filter, {
    SortOrder sortOrder = SortOrder.newest,
    DatabaseExecutor? executor,
  }) async {
    final db = executor ?? await database;
    final orderBy = noteOrderBySql(sortOrder);
    final List<Map<String, dynamic>> maps;
    if (filter == NoteMediaFilter.all) {
      maps = await db.query(viewActiveNotes, orderBy: orderBy);
    } else {
      maps = await db.query(
        viewActiveNotes,
        where: "(content LIKE '%![%' "
            "OR (IFNULL(resourceList, '') <> '' "
            "AND IFNULL(resourceList, '') <> '[]'))",
        orderBy: orderBy,
      );
    }

    final notes = maps.map(Note.fromMap);
    return notes.where(filter.matches).toList();
  }

  /// 查询「往年同月同日」的笔记，按创建时间倒序（最近的年份在前）。
  ///
  /// createdAt 在库里存的是 ISO8601 文本（yyyy-MM-dd...），用 substr 配合
  /// `idx_notes_active_month_day` 走索引检索，避免全表扫描 + 逐行 strftime 解析。
  Future<List<Note>> getNotesOnMonthDay({
    required int month,
    required int day,
    required int excludeYear,
    DatabaseExecutor? executor,
  }) async {
    final db = executor ?? await database;
    String two(int value) => value.toString().padLeft(2, '0');
    final yearStr = excludeYear.toString().padLeft(4, '0');
    final maps = await db.rawQuery(
      'SELECT * FROM $viewActiveNotes '
      'WHERE substr(createdAt, 6, 5) = ? '
      'AND substr(createdAt, 1, 4) <> ? '
      'ORDER BY createdAt DESC',
      ['${two(month)}-${two(day)}', yearStr],
    );
    return maps.map(Note.fromMap).toList();
  }

  /// 获取笔记总数
  Future<int> getNotesCount() async {
    final db = await database;
    final result =
        await db.rawQuery('SELECT COUNT(*) as count FROM $viewActiveNotes');
    return result.isNotEmpty ? (result.first['count'] as int? ?? 0) : 0;
  }

  // 根据ID获取笔记
  Future<Note?> getNoteById(String id) async {
    final db = await database;
    final List<Map<String, dynamic>> maps = await db.query(
      viewActiveNotes,
      where: 'id = ?',
      whereArgs: [id],
    );

    if (maps.isEmpty) {
      return null;
    }

    return Note.fromMap(maps[0]);
  }

  /// 批量取笔记（只含未软删的，口径与 [getNoteById] 一致）。
  ///
  /// 引用保存以前对每个 `[[id]]` 都调一次 `getNotes()` 全表加载，一条正文
  /// 引用三个笔记就要把整库读四遍。这里按 id 一次查完，SQLite 的变量上限是
  /// 999，超过就分批。
  Future<List<Note>> getNotesByIds(
    Iterable<String> ids, {
    DatabaseExecutor? executor,
  }) async {
    final unique = ids.toSet().toList();
    if (unique.isEmpty) {
      return const <Note>[];
    }
    final db = executor ?? await database;
    final notes = <Note>[];
    const batchSize = 900;
    for (var start = 0; start < unique.length; start += batchSize) {
      final slice = unique.sublist(
        start,
        (start + batchSize).clamp(0, unique.length),
      );
      final placeholders = List.filled(slice.length, '?').join(',');
      final rows = await db.rawQuery(
        'SELECT * FROM $viewActiveNotes WHERE id IN ($placeholders)',
        slice,
      );
      for (final row in rows) {
        notes.add(Note.fromMap(row));
      }
    }
    return notes;
  }

  /// 批量查这些 id 里哪些已经存在。
  ///
  /// 刻意查 `notes` 表而不是 `viewActiveNotes`：**软删行也算存在**。导入类
  /// 功能（微信读书同步）用它做幂等，若把回收站里的笔记当成不存在，用户删
  /// 掉的记录会在下一轮同步被重新写回来。
  Future<Set<String>> getExistingNoteIds(Set<String> ids) async {
    if (ids.isEmpty) {
      return <String>{};
    }
    final db = await database;
    final result = <String>{};
    // SQLite 的变量上限是 999，分批查避免超限。
    final all = ids.toList();
    const batchSize = 900;
    for (var start = 0; start < all.length; start += batchSize) {
      final slice = all.sublist(
        start,
        (start + batchSize).clamp(0, all.length),
      );
      final placeholders = List.filled(slice.length, '?').join(',');
      final rows = await db.rawQuery(
        'SELECT id FROM notes WHERE id IN ($placeholders)',
        slice,
      );
      for (final row in rows) {
        final id = row['id'];
        if (id is String) {
          result.add(id);
        }
      }
    }
    return result;
  }

  // 获取未同步的笔记
  Future<List<Note>> getUnsyncedNotes() async {
    final db = await database;
    final List<Map<String, dynamic>> maps = await db.query(
      viewActiveNotes,
      where: 'is_synced = ?',
      whereArgs: [0],
    );

    return List.generate(maps.length, (i) => Note.fromMap(maps[i]));
  }

  /// 回填本地笔记对应的服务端 uid。
  ///
  /// 只写 `remote_id`，主键永远是本地 uuid —— 旧实现会把主键改成服务端 uid，
  /// 导致 WebDAV 快照、引用关系全部跟着漂移。
  Future<void> setRemoteId(String localId, String remoteUid) async {
    final db = await database;
    await db.update(
      'notes',
      {'remote_id': remoteUid},
      where: 'id = ?',
      whereArgs: [localId],
    );
    _bumpNotesRevision();
  }

  // 标记笔记为已同步
  Future<void> markNoteSynced(String id) async {
    final db = await database;
    await db.update(
      'notes',
      {'is_synced': 1},
      where: 'id = ?',
      whereArgs: [id],
    );
    _bumpNotesRevision();
  }

  // 清空所有笔记
  Future<void> clearAllNotes() async {
    final db = await database;
    await db.transaction((txn) async {
      await txn.delete('reminder_notifications');
      await txn.delete('notes');
    });
    _bumpNotesRevision();
  }

  // 批量保存笔记（upsert：存在则更新，不存在则插入，已软删的行不会被复活）
  Future<void> saveNotes(List<Note> notes) async {
    if (notes.isEmpty) {
      return;
    }
    final db = await database;
    await db.transaction((txn) async {
      final existingStatus = <String, String>{};
      final uniqueIds = notes.map((n) => n.id).toSet().toList();
      const chunkSize = 900;
      for (var start = 0; start < uniqueIds.length; start += chunkSize) {
        final end = (start + chunkSize > uniqueIds.length)
            ? uniqueIds.length
            : start + chunkSize;
        final chunk = uniqueIds.sublist(start, end);
        final placeholders = List<String>.filled(chunk.length, '?').join(',');
        final rows = await txn.query(
          'notes',
          columns: ['id', 'rowStatus'],
          where: 'id IN ($placeholders)',
          whereArgs: chunk,
        );
        for (final row in rows) {
          final id = row['id']?.toString();
          if (id != null && id.isNotEmpty) {
            existingStatus[id] = row['rowStatus']?.toString() ?? 'NORMAL';
          }
        }
      }
      final batch = txn.batch();
      var queued = 0;
      for (final note in notes) {
        final status = existingStatus[note.id];
        if (status == null) {
          batch.insert('notes', note.toMap());
          existingStatus[note.id] = note.rowStatus;
          queued++;
        } else if (status != 'DELETED') {
          batch.update(
            'notes',
            note.toMap(),
            where: "id = ? AND IFNULL(rowStatus, 'NORMAL') <> 'DELETED'",
            whereArgs: [note.id],
          );
          queued++;
        }
      }
      if (queued > 0) {
        await batch.commit(noResult: true);
      }
    });
    _bumpNotesRevision();
  }

  /// 在事务里执行一段「自己拼 SQL 写 notes 表」的操作，提交后让语料版本号自增。
  ///
  /// 导入这种路径需要按 id 逐条判断「已存在就跳过」，`upsertNote` 的语义
  /// （存在则更新）正好相反，所以只能自己写 SQL；但**不能直接用
  /// `db.transaction`**：那样会绕过 [_bumpNotesRevision]，随机漫步 / 相关笔记
  /// 的派生索引就不知道语料变了，会一直返回导入前的旧结果。
  ///
  /// 失败时原样抛出（事务已回滚），版本号不动。
  ///
  /// [shouldBumpRevision] 用于「事务成功但一行都没写」的情形：稳定 ID 重复
  /// 提交时全部被复核跳过，语料其实没变，推进版本号只会让随机漫步之类的派生
  /// 索引白重建一遍。省略时保持旧行为（成功即推进）。
  Future<T> runNoteWriteTransaction<T>(
    Future<T> Function(DatabaseExecutor txn) action, {
    bool Function(T result)? shouldBumpRevision,
  }) async {
    final db = await database;
    final result = await db.transaction(action);
    if (shouldBumpRevision == null || shouldBumpRevision(result)) {
      _bumpNotesRevision();
    }
    return result;
  }

  /// 原子替换全部笔记。用于恢复备份，避免先清空后逐条写入导致半恢复状态。
  ///
  /// 同时清空 `pending_note_operations`：待补交的删除/上传都是针对「恢复前」
  /// 那批笔记的，恢复后旧的操作会对不上新数据 —— 若是删除补交，还会把备份里
  /// 仍然存在的服务端 memo 删掉。
  Future<void> replaceAllNotes(List<Note> notes) async {
    final db = await database;
    await db.transaction((txn) async {
      await txn.delete('reminder_notifications');
      await txn.delete(tablePendingOperations);
      await txn.delete('notes');
      if (notes.isNotEmpty) {
        final batch = txn.batch();
        for (final note in notes) {
          batch.insert('notes', note.toMap());
        }
        await batch.commit(noResult: true);
      }
    });
    _bumpNotesRevision();
  }

  /// 把云备份的笔记合并进本地库（不清空现有数据）。
  ///
  /// WebDAV 备份本身就是本地库的快照，id 与本地同源，所以按 id 直接对齐：
  /// - 本地没有这条 → 插入；
  /// - 两边都有 → `updatedAt` 较新的赢，时间相同保留本地（本地编辑不丢）；
  /// - 本地这条已软删、且删除动作（updatedAt）不早于备份版本 → 不复活。
  ///
  /// 与 [replaceAllNotes] 不同：提醒表与待同步队列原样保留——合并场景里
  /// 本地的删除/改动仍然有效，清掉队列反而会把未补交的同步动作弄丢。
  /// 返回 (新增数, 更新数, 保留本地数)。
  Future<(int, int, int)> mergeNotes(
    List<Note> notes, {
    DatabaseExecutor? executor,
  }) async {
    Future<(int, int, int)> runMerge(DatabaseExecutor txn) async {
      if (notes.isEmpty) {
        return (0, 0, 0);
      }
      final existingMeta = <String, ({String rowStatus, DateTime updatedAt})>{};
      final uniqueIds = notes.map((n) => n.id).toSet().toList();
      const chunkSize = 900;
      for (var start = 0; start < uniqueIds.length; start += chunkSize) {
        final end = (start + chunkSize > uniqueIds.length)
            ? uniqueIds.length
            : start + chunkSize;
        final chunk = uniqueIds.sublist(start, end);
        final placeholders = List<String>.filled(chunk.length, '?').join(',');
        final rows = await txn.query(
          'notes',
          columns: ['id', 'rowStatus', 'createdAt', 'updatedAt'],
          where: 'id IN ($placeholders)',
          whereArgs: chunk,
        );
        for (final row in rows) {
          final id = row['id']?.toString();
          if (id == null || id.isEmpty) {
            continue;
          }
          final created =
              DateTime.tryParse(row['createdAt']?.toString() ?? '') ??
                  DateTime.fromMillisecondsSinceEpoch(0);
          final rawUpdated =
              DateTime.tryParse(row['updatedAt']?.toString() ?? '') ?? created;
          final clampedUpdated =
              rawUpdated.isBefore(created) ? created : rawUpdated;
          existingMeta[id] = (
            rowStatus: row['rowStatus']?.toString() ?? 'NORMAL',
            updatedAt: clampedUpdated,
          );
        }
      }

      var inserted = 0;
      var updated = 0;
      var keptLocal = 0;
      final batch = txn.batch();
      for (final note in notes) {
        final local = existingMeta[note.id];
        if (local == null) {
          batch.insert('notes', note.toMap());
          existingMeta[note.id] = (
            rowStatus: note.rowStatus,
            updatedAt: note.updatedAt,
          );
          inserted++;
          continue;
        }
        final isLocalDeleted = local.rowStatus == 'DELETED';
        if (isLocalDeleted && !local.updatedAt.isBefore(note.updatedAt)) {
          // 本地删过、且删除发生在备份之后 → 尊重删除，不复活
          keptLocal++;
          continue;
        }
        if (note.updatedAt.isAfter(local.updatedAt)) {
          batch.update(
            'notes',
            note.toMap(),
            where: 'id = ?',
            whereArgs: [note.id],
          );
          existingMeta[note.id] = (
            rowStatus: note.rowStatus,
            updatedAt: note.updatedAt,
          );
          updated++;
        } else {
          keptLocal++;
        }
      }
      if (inserted > 0 || updated > 0) {
        await batch.commit(noResult: true);
      }
      return (inserted, updated, keptLocal);
    }

    final db = executor ?? await database;
    if (executor != null) {
      // 调用方已在事务里（测试场景），不再嵌套
      final result = await runMerge(db);
      _bumpNotesRevision();
      return result;
    }
    final result = await (await database).transaction(runMerge);
    _bumpNotesRevision();
    return result;
  }

  /// 删除服务器已不存在的本地已同步笔记（安全清理，不影响未同步数据）
  Future<void> deleteSyncedNotesNotIn(List<String> serverIds) async {
    if (serverIds.isEmpty) {
      return;
    }
    final db = await database;
    final serverIdSet = serverIds.toSet();
    // 先查本地已同步活跃 ID 再分块删除，避免 serverIds 超过 999 时触发 SQLite 变量上限异常。
    final localRows = await db.query(
      'notes',
      columns: ['id'],
      where: "is_synced = 1 AND IFNULL(rowStatus, 'NORMAL') <> 'DELETED'",
    );
    final toDelete = <String>[
      for (final row in localRows)
        if (row['id'] case final String id when !serverIdSet.contains(id)) id,
    ];
    if (toDelete.isEmpty) {
      return;
    }
    var removed = 0;
    const chunkSize = 900;
    await db.transaction((txn) async {
      for (var start = 0; start < toDelete.length; start += chunkSize) {
        final end = (start + chunkSize > toDelete.length)
            ? toDelete.length
            : start + chunkSize;
        final chunk = toDelete.sublist(start, end);
        final placeholders = List<String>.filled(chunk.length, '?').join(',');
        removed += await txn.delete(
          'notes',
          where: "is_synced = 1 AND IFNULL(rowStatus, 'NORMAL') <> 'DELETED' "
              'AND id IN ($placeholders)',
          whereArgs: chunk,
        );
      }
    });
    if (removed > 0) {
      _bumpNotesRevision();
    }
  }

  // 按标签获取笔记（整词精确匹配，不会把“工作”匹配到“工作会议”）
  Future<List<Note>> getNotesByTag(String tag) async {
    final normalized = tag.trim();
    if (normalized.isEmpty) {
      return const [];
    }

    final db = await database;
    final List<Map<String, dynamic>> maps = await db.rawQuery(
      'SELECT * FROM $viewActiveNotes WHERE $tagMatchWhereClause '
      'ORDER BY createdAt DESC',
      [tagMatchPattern(normalized)],
    );

    return maps.map(Note.fromMap).toList();
  }

  // 搜索笔记
  Future<List<Note>> searchNotes(String query) async {
    final normalizedQuery = query.trim();
    if (normalizedQuery.isEmpty) {
      return const [];
    }

    final db = await database;
    final pattern = '%$normalizedQuery%';
    final List<Map<String, dynamic>> maps = await db.query(
      viewActiveNotes,
      where: 'content LIKE ? OR tags LIKE ?',
      whereArgs: [pattern, pattern],
      orderBy: 'createdAt DESC',
    );

    return maps.map(Note.fromMap).toList();
  }

  // 按 `(createdAt, id)` 游标取一段可见笔记，不带任何匹配条件。
  //
  // 「拆成卡片」选源页要能翻到首页还没加载的老笔记（CARD-01），而首页的
  // `getNotesPaged` 用的是 OFFSET：中途有笔记被删，后面的行整体前移，翻页
  // 会跳过一条。这里与 [searchNoteRowsAfter] 用同一套游标，只是不带 LIKE。
  Future<List<Map<String, dynamic>>> noteRowsAfter({
    required int limit,
    String? afterCreatedAt,
    String? afterId,
  }) async {
    if (limit <= 0) {
      return const [];
    }

    final db = await database;
    final hasCursor = afterCreatedAt != null && afterId != null;
    final where =
        hasCursor ? '(createdAt < ? OR (createdAt = ? AND id < ?))' : null;
    final whereArgs =
        hasCursor ? <Object?>[afterCreatedAt, afterCreatedAt, afterId] : null;

    return db.query(
      viewActiveNotes,
      where: where,
      whereArgs: whereArgs,
      orderBy: 'createdAt DESC, id DESC',
      limit: limit,
    );
  }

  // 搜索笔记：只取数据库中的一段行，供首页分批呈现。
  //
  // 匹配语义与 [searchNotes] 完全一致（正文或标签子串、>LIKE<、% 与 _ 不转义），
  // 差别只是把「一次取全部」换成「按游标取一段」。排序在 createdAt 之外补
  // id DESC，游标也按同一个 `(createdAt, id)` 组合推进：并列时间有确定的次序，
  // 中途有笔记被删导致行整体前移时也不会跳过下一条（OFFSET 会）。
  Future<List<Map<String, dynamic>>> searchNoteRowsAfter(
    String query, {
    required int limit,
    String? afterCreatedAt,
    String? afterId,
  }) async {
    final normalizedQuery = query.trim();
    if (normalizedQuery.isEmpty || limit <= 0) {
      return const [];
    }

    final db = await database;
    final pattern = '%$normalizedQuery%';
    final hasCursor = afterCreatedAt != null && afterId != null;
    final where = hasCursor
        ? '(content LIKE ? OR tags LIKE ?) AND '
            '(createdAt < ? OR (createdAt = ? AND id < ?))'
        : '(content LIKE ? OR tags LIKE ?)';
    final whereArgs = hasCursor
        ? <Object?>[pattern, pattern, afterCreatedAt, afterCreatedAt, afterId]
        : <Object?>[pattern, pattern];

    return db.query(
      viewActiveNotes,
      where: where,
      whereArgs: whereArgs,
      orderBy: 'createdAt DESC, id DESC',
      limit: limit,
    );
  }

  // ── 认知地图（MAP-02）───────────────────────────────────────────────
  //
  // 建图只用到「正文 + 创建时间 + 标签」三列。`SELECT *` 会把 resourceList /
  // relations 这些用不上的 JSON 一起读出来再解析，整库上万条时纯属白花时间。
  // 这里单独开一条窄列 + `(createdAt, id)` 游标的读取路径：
  //
  // - 可见口径与首页一致：只取 `rowStatus = 'NORMAL'`。归档（ARCHIVED）与回收站
  //   （DELETED）都不进地图；「刚点了删除、还在撤销窗口里」是内存状态，由调用方
  //   按 id 过滤。
  // - 游标与 [noteRowsAfter] 同一套：中途删笔记不会像 OFFSET 那样跳行。
  Future<List<CognitiveMapNote>> cognitiveMapNotesAfter({
    required int limit,
    String? afterCreatedAt,
    String? afterId,
  }) async {
    if (limit <= 0) {
      return const <CognitiveMapNote>[];
    }

    final db = await database;
    final hasCursor = afterCreatedAt != null && afterId != null;
    final where = "IFNULL(rowStatus, 'NORMAL') = 'NORMAL'"
        "${hasCursor ? ' AND (createdAt < ? OR (createdAt = ? AND id < ?))' : ''}";
    final whereArgs =
        hasCursor ? <Object?>[afterCreatedAt, afterCreatedAt, afterId] : null;

    final rows = await db.query(
      viewActiveNotes,
      columns: const <String>['id', 'content', 'createdAt', 'tags'],
      where: where,
      whereArgs: whereArgs,
      orderBy: 'createdAt DESC, id DESC',
      limit: limit,
    );

    return <CognitiveMapNote>[
      for (final row in rows)
        CognitiveMapNote(
          id: row['id']?.toString() ?? '',
          content: row['content']?.toString() ?? '',
          createdAtIso: row['createdAt']?.toString() ?? '',
          tags: _splitNoteTags(row['tags']?.toString()),
        ),
    ];
  }

  /// 认知地图可读的笔记条数。与 [cognitiveMapNotesAfter] 同一套过滤，用来算进度。
  Future<int> getCognitiveMapNoteCount() async {
    final db = await database;
    final rows = await db.rawQuery(
      'SELECT COUNT(*) AS count FROM $viewActiveNotes '
      "WHERE IFNULL(rowStatus, 'NORMAL') = 'NORMAL'",
    );
    return Sqflite.firstIntValue(rows) ?? 0;
  }

  /// 当前可见（可进地图）的笔记 id 集合。
  ///
  /// 跨重启复用快照时先拿它核对：快照里那些已被删除或归档的笔记要先从地图上
  /// 摘掉，不能等重建完成才消失。
  Future<Set<String>> getCognitiveMapVisibleNoteIds() async {
    final db = await database;
    final rows = await db.rawQuery(
      'SELECT id FROM $viewActiveNotes '
      "WHERE IFNULL(rowStatus, 'NORMAL') = 'NORMAL'",
    );
    final ids = <String>{};
    for (final row in rows) {
      final id = row['id']?.toString();
      if (id != null && id.isNotEmpty) {
        ids.add(id);
      }
    }
    return ids;
  }

  /// 列表只读 ID 和创建时间，分批后统一排序，保持跨页顺序一致。
  Future<List<String>> orderCognitiveMapNoteIds(List<String> ids) async {
    if (ids.isEmpty) {
      return const [];
    }
    final db = await database;
    final unique = ids.toSet().toList();
    final timestamps = <String, String>{};
    const batchSize = 900;
    for (var start = 0; start < unique.length; start += batchSize) {
      final remaining = unique.length - start;
      final batch = unique.sublist(
        start,
        start + (remaining < batchSize ? remaining : batchSize),
      );
      final placeholders = List.filled(batch.length, '?').join(', ');
      final rows = await db.query(
        viewActiveNotes,
        columns: const ['id', 'createdAt'],
        where:
            "IFNULL(rowStatus, 'NORMAL') = 'NORMAL' AND id IN ($placeholders)",
        whereArgs: batch,
      );
      for (final row in rows) {
        if (row['id'] case final String id) {
          timestamps[id] = row['createdAt'] as String? ?? '';
        }
      }
    }
    return timestamps.keys.toList()
      ..sort((a, b) {
        final byTime = timestamps[b]!.compareTo(timestamps[a]!);
        return byTime == 0 ? b.compareTo(a) : byTime;
      });
  }

  /// 库里的标签是逗号拼起来的字符串；空段与首尾空白都丢掉。
  static List<String> _splitNoteTags(String? raw) {
    if (raw == null || raw.isEmpty) {
      return const <String>[];
    }
    final tags = <String>[];
    for (final part in raw.split(',')) {
      final trimmed = part.trim();
      if (trimmed.isNotEmpty) {
        tags.add(trimmed);
      }
    }
    return tags;
  }

  // 获取数据库大小（估算值，单位：字节）
  Future<int> getDatabaseSize() async {
    final db = await database;
    final result = await db.rawQuery('SELECT SUM(LENGTH(content)) FROM notes');
    return (Sqflite.firstIntValue(result) ?? 0) + 1024; // 添加一些额外的元数据大小
  }

  // 将笔记导出为JSON
  Future<String> exportNotesToJson() async {
    final notes = await getNotes();
    final jsonList = notes.map((note) => note.toJson()).toList();
    return jsonEncode({
      'version': '1.0',
      'exportTime': DateTime.now().toIso8601String(),
      'notes': jsonList,
    });
  }

  /// 将单条笔记导出为带元数据的 Markdown。
  ///
  /// 正文仍是用户可读的 Markdown；顶部 front matter 让本应用重新导入时能恢复
  /// 创建时间、更新时间、标签、提醒等本地字段。
  String exportNoteToMarkdown(Note note) {
    final metadata = <String, dynamic>{
      'InkPaperNote': true,
      'id': note.id,
      'createdAt': note.createdAt.toIso8601String(),
      'updatedAt': note.updatedAt.toIso8601String(),
      'displayTime': note.displayTime.toIso8601String(),
      'tags': note.tags,
      'creator': note.creator,
      'isSynced': note.isSynced,
      'isPinned': note.isPinned,
      'visibility': note.visibility,
      'rowStatus': note.rowStatus,
      'resourceList': note.resourceList,
      'relations': note.relations,
      'reminderTime': note.reminderTime?.toIso8601String(),
      'lastSyncTime': note.lastSyncTime?.toIso8601String(),
    };

    final buffer = StringBuffer('---\n');
    metadata.forEach((key, value) {
      buffer.writeln('$key: ${jsonEncode(value)}');
    });
    buffer.writeln('---');
    buffer.write(note.content);
    return buffer.toString();
  }

  // 导入JSON格式的笔记
  Future<int> importNotesFromJson(
    String jsonData, {
    bool overwriteExisting = false,
    bool asNewNotes = true,
  }) async {
    try {
      // 大备份文件动辄几十 MB，jsonDecode 放到后台 isolate，避免卡住 UI。
      final jsonNotes = await compute(decodeBackupNotesJson, jsonData);

      final notes = <Note>[];
      for (final item in jsonNotes) {
        try {
          final note = Note.fromJson(item);
          notes.add(note);
        } on Object catch (e) {
          debugPrint('解析笔记失败: $e');
        }
      }

      return await _importNotes(
        notes,
        overwriteExisting: overwriteExisting,
        asNewNotes: asNewNotes,
      );
    } on Object catch (e) {
      debugPrint('导入JSON笔记失败: $e');
      throw Exception('导入JSON笔记失败: $e');
    }
  }

  // 导入Markdown格式的笔记
  Future<int> importNotesFromMarkdown(
    List<String> markdownFiles,
    List<String> contents, {
    bool overwriteExisting = false,
    bool asNewNotes = true,
  }) async {
    if (markdownFiles.length != contents.length) {
      throw Exception('File name and content count mismatch'); // 文件名和内容数量不匹配
    }

    final notes = <Note>[];
    for (var i = 0; i < markdownFiles.length; i++) {
      final content = contents[i];
      final backupNote = _tryParseMarkdownBackupNote(content, index: i);
      if (backupNote != null) {
        notes.add(backupNote);
        continue;
      }

      final importedAt = DateTime.now().add(Duration(milliseconds: i));
      final tags = Note.extractTagsFromContent(content);

      notes.add(
        Note(
          id: 'local_${DateTime.now().millisecondsSinceEpoch}_$i',
          content: content,
          createdAt: importedAt,
          updatedAt: importedAt,
          tags: tags,
        ),
      );
    }

    return _importNotes(
      notes,
      overwriteExisting: overwriteExisting,
      asNewNotes: asNewNotes,
    );
  }

  // 导入纯文本格式的笔记
  Future<int> importNotesFromText(
    List<String> textFiles,
    List<String> contents, {
    bool overwriteExisting = false,
    bool asNewNotes = true,
  }) async {
    if (textFiles.length != contents.length) {
      throw Exception('File name and content count mismatch'); // 文件名和内容数量不匹配
    }

    final notes = <Note>[];

    for (var i = 0; i < textFiles.length; i++) {
      final content = contents[i];
      final backupNotes = _tryParseTextBackupNotes(content);
      if (backupNotes.isNotEmpty) {
        notes.addAll(backupNotes);
        continue;
      }

      final importedAt = DateTime.now().add(Duration(milliseconds: i));
      final tags = Note.extractTagsFromContent(content);

      notes.add(
        Note(
          id: 'local_${DateTime.now().millisecondsSinceEpoch}_$i',
          content: content,
          createdAt: importedAt,
          updatedAt: importedAt,
          tags: tags,
        ),
      );
    }

    return _importNotes(
      notes,
      overwriteExisting: overwriteExisting,
      asNewNotes: asNewNotes,
    );
  }

  Note? _tryParseMarkdownBackupNote(String content, {required int index}) {
    final match = RegExp(
      r'^---\r?\n(.*?)\r?\n---\r?\n?',
      dotAll: true,
    ).firstMatch(content);
    if (match == null) {
      return null;
    }

    final metadata = <String, dynamic>{};
    for (final line in const LineSplitter().convert(match.group(1) ?? '')) {
      final separator = line.indexOf(':');
      if (separator <= 0) {
        continue;
      }
      final key = line.substring(0, separator).trim();
      final rawValue = line.substring(separator + 1).trim();
      if (key.isEmpty) {
        continue;
      }
      try {
        metadata[key] = jsonDecode(rawValue);
      } on Object {
        metadata[key] = rawValue;
      }
    }

    if (metadata['InkPaperNote'] != true) {
      return null;
    }

    final body = content.substring(match.end);
    final json = <String, dynamic>{
      ...metadata,
      'id': metadata['id']?.toString().isNotEmpty ?? false
          ? metadata['id']
          : 'local_${DateTime.now().millisecondsSinceEpoch}_$index',
      'content': body,
    };

    return Note.fromJson(json);
  }

  List<Note> _tryParseTextBackupNotes(String content) {
    final notes = <Note>[];
    final blockRegex = RegExp(
      r'--- 笔记 (.*?) ---\r?\n'
      r'创建时间: (.*?)\r?\n'
      r'更新时间: (.*?)\r?\n'
      r'标签: (.*?)\r?\n'
      r'内容:\r?\n'
      r'(.*?)(?:\r?\n-{20,}\r?\n|$)',
      dotAll: true,
    );

    for (final match in blockRegex.allMatches(content)) {
      final id = match.group(1)?.trim();
      final createdAt = _parseBackupDate(match.group(2));
      final updatedAt = _parseBackupDate(match.group(3));
      final rawTags = match.group(4)?.trim() ?? '';
      final body = match.group(5) ?? '';
      if (createdAt == null || updatedAt == null || id == null || id.isEmpty) {
        continue;
      }

      final tags = rawTags.isEmpty
          ? Note.extractTagsFromContent(body)
          : rawTags
              .split(',')
              .map((tag) => tag.trim())
              .where((tag) => tag.isNotEmpty)
              .toList();
      notes.add(
        Note(
          id: id,
          content: body.trimRight(),
          createdAt: createdAt,
          updatedAt: updatedAt,
          tags: tags,
        ),
      );
    }

    return notes;
  }

  DateTime? _parseBackupDate(String? rawDate) {
    if (rawDate == null) {
      return null;
    }
    final value = rawDate.trim();
    return DateTime.tryParse(value) ??
        DateTime.tryParse(value.replaceFirst(' ', 'T'));
  }

  // 内部方法：导入笔记通用逻辑
  Future<int> _importNotes(
    List<Note> notes, {
    bool overwriteExisting = false,
    bool asNewNotes = true,
  }) async {
    final db = await database;
    var imported = 0;
    // 最近一次导入的「原 id → 当前库里 id」映射。
    // asNewNotes 会换新 id；录音等附加数据靠它找回关联的笔记。
    lastImportIdMap.clear();
    if (notes.isEmpty) {
      return 0;
    }

    await db.transaction((txn) async {
      if (asNewNotes) {
        final batch = txn.batch();
        final baseStamp = DateTime.now().millisecondsSinceEpoch;
        for (final note in notes) {
          try {
            // 作为新笔记导入，使用新ID
            final newNote = note.copyWith(
              id: 'local_${baseStamp}_$imported',
              isSynced: false,
              relations: const [],
              clearLastSyncTime: true,
              // 换了新 id 就必须丢掉 remoteId：否则两条本地记录会指向同一个
              // 服务端 memo，上传时互相覆盖。
              clearRemoteId: true,
            );
            batch.insert('notes', newNote.toMap());
            lastImportIdMap[note.id] = newNote.id;
            imported++;
          } on Object catch (e) {
            debugPrint('导入单条笔记失败: $e');
          }
        }
        if (imported > 0) {
          await batch.commit(noResult: true);
        }
        return;
      }

      // 批量预查已存在 id 与 remote_id 占用，避免每条笔记 2~4 次串行 SQL 往返。
      const chunkSize = 900;
      final existingStatus = <String, String>{};
      final uniqueIds = notes.map((n) => n.id).toSet().toList();
      for (var start = 0; start < uniqueIds.length; start += chunkSize) {
        final end = (start + chunkSize > uniqueIds.length)
            ? uniqueIds.length
            : start + chunkSize;
        final chunk = uniqueIds.sublist(start, end);
        final placeholders = List<String>.filled(chunk.length, '?').join(',');
        final rows = await txn.query(
          'notes',
          columns: ['id', 'rowStatus'],
          where: 'id IN ($placeholders)',
          whereArgs: chunk,
        );
        for (final row in rows) {
          final id = row['id']?.toString();
          if (id != null && id.isNotEmpty) {
            existingStatus[id] = row['rowStatus']?.toString() ?? 'NORMAL';
          }
        }
      }

      final remoteIdOwners = <String, Set<String>>{};
      final uniqueRemoteIds = notes
          .map((n) => n.remoteId)
          .whereType<String>()
          .where((id) => id.isNotEmpty)
          .toSet()
          .toList();
      for (var start = 0; start < uniqueRemoteIds.length; start += chunkSize) {
        final end = (start + chunkSize > uniqueRemoteIds.length)
            ? uniqueRemoteIds.length
            : start + chunkSize;
        final chunk = uniqueRemoteIds.sublist(start, end);
        final placeholders = List<String>.filled(chunk.length, '?').join(',');
        final rows = await txn.query(
          'notes',
          columns: ['id', 'remote_id'],
          where: 'remote_id IN ($placeholders)',
          whereArgs: chunk,
        );
        for (final row in rows) {
          final id = row['id']?.toString();
          final remoteId = row['remote_id']?.toString();
          if (id != null &&
              id.isNotEmpty &&
              remoteId != null &&
              remoteId.isNotEmpty) {
            (remoteIdOwners[remoteId] ??= <String>{}).add(id);
          }
        }
      }

      Note detachConflicting(Note note) {
        final remoteId = note.remoteId;
        if (remoteId == null || remoteId.isEmpty) {
          return note;
        }
        final owners = remoteIdOwners[remoteId];
        final hasConflict =
            owners != null && owners.any((ownerId) => ownerId != note.id);
        if (hasConflict) {
          return note.copyWith(clearRemoteId: true);
        }
        (remoteIdOwners[remoteId] ??= <String>{}).add(note.id);
        return note;
      }

      final batch = txn.batch();
      var queued = 0;
      for (final note in notes) {
        try {
          final status = existingStatus[note.id];
          if (overwriteExisting) {
            // 存在则更新、不存在则插入（已软删的行保持删除状态）
            final sanitized = detachConflicting(note);
            if (status == null) {
              batch.insert('notes', sanitized.toMap());
              existingStatus[note.id] = sanitized.rowStatus;
              queued++;
            } else if (status != 'DELETED') {
              batch.update(
                'notes',
                sanitized.toMap(),
                where: "id = ? AND IFNULL(rowStatus, 'NORMAL') <> 'DELETED'",
                whereArgs: [note.id],
              );
              queued++;
            }
            lastImportIdMap[note.id] = note.id;
            imported++;
          } else if (status == null) {
            // 只有不存在时才插入
            final sanitized = detachConflicting(note);
            batch.insert('notes', sanitized.toMap());
            existingStatus[note.id] = sanitized.rowStatus;
            lastImportIdMap[note.id] = note.id;
            queued++;
            imported++;
          }
        } on Object catch (e) {
          debugPrint('导入单条笔记失败: $e');
        }
      }
      if (queued > 0) {
        await batch.commit(noResult: true);
      }
    });

    if (imported > 0) {
      _bumpNotesRevision();
    }
    return imported;
  }

  /// 最近一次导入：备份包里的 note id → 导入后库里的 note id。
  ///
  /// 只有真正落库的笔记才有条目；`asNewNotes` 会换新 id，调用方据此
  /// 把录音等附加数据的 noteId 改写成新 id 再入库。
  final Map<String, String> lastImportIdMap = {};

  // 批量更新笔记（增量同步专用）
  Future<void> updateNotesBatch(List<Note> notes) async {
    if (notes.isEmpty) {
      return;
    }

    final db = await database;
    await db.transaction((txn) async {
      final batch = txn.batch();
      for (final note in notes) {
        batch.update(
          'notes',
          note.toMap(),
          where: "id = ? AND IFNULL(rowStatus, 'NORMAL') <> 'DELETED'",
          whereArgs: [note.id],
        );
      }
      await batch.commit(noResult: true);
    });
    _bumpNotesRevision();
  }

  // 批量插入笔记（增量同步专用）
  Future<void> insertNotesBatch(List<Note> notes) async {
    if (notes.isEmpty) {
      return;
    }

    final db = await database;
    await db.transaction((txn) async {
      final batch = txn.batch();
      for (final note in notes) {
        batch.insert(
          'notes',
          note.toMap(),
          conflictAlgorithm: ConflictAlgorithm.ignore,
        );
      }
      await batch.commit(noResult: true);
    });
    _bumpNotesRevision();
  }

  /// 在一个事务里跑关系重建：重读、重算、逐条写，全部要么一起成功要么一起回滚。
  Future<T> runRelationRebuildTransaction<T>(
    Future<T> Function(Transaction txn) action,
  ) async {
    final db = await database;
    return db.transaction(action);
  }

  /// 在给定执行器（通常是事务）里读活动笔记，顺序与 [getNotes] 一致。
  ///
  /// 重建要在提交前拿一份「此刻」的快照，用同一个执行器读才能看到事务内的状态。
  Future<List<Note>> getActiveNotesInExecutor(DatabaseExecutor executor) async {
    debugFullTableReadCount++;
    final maps =
        await executor.query(viewActiveNotes, orderBy: 'createdAt DESC');
    return List.generate(maps.length, (i) => Note.fromMap(maps[i]));
  }

  /// 只写 `relations` 一列，正文、时间戳、标签、置顶等字段保持库里的当前值。
  ///
  /// 与 [updateNotesBatch] 的差别：那个方法拿 [Note.toMap] 整行覆写，调用方
  /// 手里的快照一旦过时就会把期间的编辑冲掉。这里只碰一列，且返回真正命中的
  /// 行数——命中 0 行说明行已被软删或不存在，不该算作改动。
  ///
  /// 这个方法**不动**语料版本号：一次重建会写好几十行，逐行自增会让版本号
  /// 跳一大截。调用方在事务提交成功后调一次 [bumpNotesRevisionOnce]。
  Future<int> updateNoteRelations(
    DatabaseExecutor executor,
    String noteId,
    List<Map<String, dynamic>> relations,
  ) async {
    return executor.update(
      'notes',
      <String, Object?>{'relations': jsonEncode(relations)},
      where: "id = ? AND IFNULL(rowStatus, 'NORMAL') <> 'DELETED'",
      whereArgs: <Object?>[noteId],
    );
  }

  /// 查询 `relations` 字段中提及指定笔记 ID 的所有未删除笔记（用于全库清理失效引用）。
  Future<List<Note>> getNotesReferencingNoteId(String targetNoteId) async {
    if (targetNoteId.isEmpty) {
      return const <Note>[];
    }
    final db = await database;
    final escaped = targetNoteId
        .replaceAll(r'\', r'\\')
        .replaceAll('%', r'\%')
        .replaceAll('_', r'\_');
    final maps = await db.query(
      viewActiveNotes,
      where: r"relations LIKE ? ESCAPE '\'",
      whereArgs: <Object?>['%$escaped%'],
    );
    return List<Note>.generate(maps.length, (i) => Note.fromMap(maps[i]));
  }

  /// 让语料版本号前进一格。
  ///
  /// 给「一次操作写多行」的调用方用：它们要么在批量事务提交成功后调一次，
  /// 要么在逐行写入的路径里自己判断命中行数。事务回滚时不该走到这里。
  void bumpNotesRevisionOnce() {
    _bumpNotesRevision();
  }
}

/// 下载期间仍允许编辑。只有本地整行与本轮快照一致时才应用远端决定。
extension WebDavNoteTransaction on DatabaseService {
  Future<void> applyWebDavNoteIfUnchanged({
    required Note? expected,
    required Note incoming,
    DateTime? deleteAt,
  }) async {
    final id = incoming.id;
    if ((expected != null && expected.id != id) ||
        (deleteAt != null && expected == null)) {
      throw ArgumentError('WebDAV 笔记快照不匹配');
    }
    await runNoteWriteTransaction<void>((txn) async {
      // 查原表，避免把用户刚删除的笔记误认为从未存在。
      final rows = await txn.query('notes', where: 'id = ?', whereArgs: [id]);
      final current = rows.isEmpty ? null : Note.fromMap(rows.single);
      if (!mapEquals(current?.toMap(), expected?.toMap()) ||
          current?.deletedAt != expected?.deletedAt) {
        throw StateError('同步期间本地笔记已变化，保留本机修改并等待下次同步');
      }
      if (deleteAt != null) {
        await txn.update(
          'notes',
          {
            'rowStatus': 'DELETED',
            'deleted_at': deleteAt.toIso8601String(),
            'is_synced': 0,
          },
          where: 'id = ?',
          whereArgs: [id],
        );
        if (!Note.isLocalId(id)) {
          await enqueuePendingDelete(id, executor: txn);
        }
      } else if (current == null) {
        await txn.insert('notes', incoming.toMap());
      } else {
        await txn.update(
          'notes',
          {...incoming.toMap(), 'deleted_at': null},
          where: 'id = ?',
          whereArgs: [id],
        );
        if (current.rowStatus == 'DELETED') {
          await clearPendingDelete(id, executor: txn);
        }
      }
    });
  }
}
