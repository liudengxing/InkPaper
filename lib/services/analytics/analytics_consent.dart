import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:inkpaper/services/analytics/analytics_clock.dart';
import 'package:inkpaper/utils/logger.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';

/// 用户对「InkPaper 用户体验改善计划」的授权状态。
///
/// 三种状态互斥，且**只有 [accepted] 允许统计系统工作**（任务书 V1.1 §4.1）：
/// - [unknown]：用户还没作出选择（首次启动、或数据被清除）。
/// - [accepted]：明确同意参与。
/// - [declined]：明确拒绝、主动退出，或关掉了告知页。
///
/// 「关闭告知页 / 返回键」按任务书 §3.2 视为**未同意**，落成 declined 但
/// 不写 `declined_at`——见 [AnalyticsConsentManager.recordImplicitDecline]。
enum ConsentStatus {
  unknown('unknown'),
  accepted('accepted'),
  declined('declined');

  const ConsentStatus(this.wireName);

  /// 落盘用字符串。**不要**用 `name`，避免以后改枚举名导致存量状态读不出来。
  final String wireName;

  static ConsentStatus fromWireName(String? value) {
    for (final status in ConsentStatus.values) {
      if (status.wireName == value) {
        return status;
      }
    }
    return ConsentStatus.unknown;
  }
}

/// 一次读取到的完整授权快照。
class ConsentState {
  const ConsentState({
    required this.status,
    this.version,
    this.consentedAt,
    this.declinedAt,
    this.roundId,
    this.pendingCleanup = false,
    this.cleanupId,
    this.welcomeSeen = false,
  });

  /// 尚未作出任何选择时的初始快照。
  static const ConsentState unknown = ConsentState(
    status: ConsentStatus.unknown,
  );

  final ConsentStatus status;

  /// 用户同意时看到的告知文案版本（[AnalyticsConsentManager.currentVersion]）。
  final int? version;

  /// 同意时刻（UTC）。重新参与时会刷新成新的同意时刻。
  final DateTime? consentedAt;

  /// 明确拒绝/退出时刻（UTC）。关掉告知页时为空。
  final DateTime? declinedAt;

  /// 本轮同意的标识。**每次「重新同意」都会换一个新的**。
  ///
  /// 用来判断「手上这批待发数据属于哪一轮授权」：后台实例取出批次后，用户可能
  /// 已经撤回又重新同意，此时旧的批次不能再发出去，迟到的回包也不能去改新一轮的
  /// 「已上报日期」。老版本需要先补写轮次。
  final String? roundId;

  /// 上一轮授权留下的数据是否还没清干净。
  ///
  /// 撤回授权与「删掉旧身份/旧事件」不是一次原子操作：授权文件先落盘、清理随后
  /// 执行。只要清理没有确认完成，这个标记就一直留在文件里，**进程被杀也不会丢**，
  /// 下次启动能接着清，而且在清完之前不允许开始新一轮统计。
  final bool pendingCleanup;

  /// 区分不同次撤回。旧格式的待清理标记没有此字段。
  final String? cleanupId;

  /// 欢迎页是否已经展示过（1.1.158 的首次欢迎只弹一次）。
  ///
  /// 单独记在授权快照里，而不是复用 [status]：用户可能还在欢迎页上就被杀进程，
  /// 此时 status 仍是 unknown，不能因此再弹一次。旧文件没有这个字段时默认 false。
  final bool welcomeSeen;

  bool get canMigrateLegacyConsent =>
      allowsCollection &&
      roundId == null &&
      version == AnalyticsConsentManager.currentVersion &&
      consentedAt != null &&
      declinedAt == null;

  bool sameSnapshot(ConsentState other) =>
      status == other.status &&
      version == other.version &&
      consentedAt == other.consentedAt &&
      declinedAt == other.declinedAt &&
      roundId == other.roundId &&
      pendingCleanup == other.pendingCleanup &&
      cleanupId == other.cleanupId &&
      welcomeSeen == other.welcomeSeen;

  /// 用户是否已同意参与。**只回答授权这一半**，完整判断见
  /// [AnalyticsConsentManager.isEnabled]。
  bool get isAccepted => status == ConsentStatus.accepted;

  /// 是否真的可以开始统计：已同意 **且** 上一轮的数据清理已经完成。
  bool get allowsCollection => isAccepted && !pendingCleanup;

  /// 用户是否已经作出过明确选择（用于决定要不要弹首次告知）。
  bool get hasDecided => status != ConsentStatus.unknown;

  /// 用户同意时看到的告知版本是否落后于当前版本。
  ///
  /// 文案或收集范围变化时应递增 [AnalyticsConsentManager.currentVersion]，
  /// 届时老用户会命中这里。本阶段不强制重新弹窗（任务书未要求），仅留作判断依据。
  bool get isOutdated =>
      isAccepted &&
      version != null &&
      version! < AnalyticsConsentManager.currentVersion;

  Map<String, Object?> toJson() => <String, Object?>{
        'status': status.wireName,
        'version': version,
        'consented_at': consentedAt?.toIso8601String(),
        'declined_at': declinedAt?.toIso8601String(),
        'round_id': roundId,
        if (pendingCleanup) 'pending_cleanup': true,
        if (cleanupId != null) 'cleanup_id': cleanupId,
        if (welcomeSeen) 'welcome_seen': true,
      };

  @override
  String toString() =>
      'ConsentState(${status.wireName}, v=$version, round=$roundId'
      '${pendingCleanup ? ', cleanup-pending' : ''})';
}

/// 用户体验改善计划的授权状态管理。
///
/// 这是整个统计模块的**唯一前置条件**：任务书 V1.1 要求「授权状态必须成为所有
/// 统计行为的统一前置条件」，因此所有会写统计数据的入口（身份生成、事件入队、
/// 上传、后台任务）都必须先问过这里。
///
/// **为什么单独落文件而不是 SharedPreferences**：
/// Android 的备份规则只能按文件粒度排除，不能排除单个键。授权状态必须做到
/// 「不随系统备份/换机迁移」（任务书 §4.3），放进 FlutterSharedPreferences.xml
/// 就只有两种坏选择：排除整个偏好文件（连带丢掉用户的全部设置），或者被一起
/// 迁移到新设备（新设备直接继承「已同意」，违反 §4.3）。所以独立成
/// `analytics_consent.json`，按文件排除即可。
///
/// 文件内容不含任何设备标识，只有状态、版本号与两个时间戳。
class AnalyticsConsentManager {
  AnalyticsConsentManager({
    Future<Directory> Function()? supportDirectoryProvider,
    AnalyticsClock? clock,
  })  : _supportDirectoryProvider =
            supportDirectoryProvider ?? getApplicationSupportDirectory,
        _clock = clock ?? const AnalyticsClock();

  /// 与 `backup_rules.xml` / `data_extraction_rules.xml` 的排除项必须一致。
  static const String fileName = 'analytics_consent.json';

  /// 当前告知文案版本。
  ///
  /// 文案或收集范围发生变化时**必须**加一：老用户状态仍是 accepted，但
  /// `version < currentVersion`，[ConsentState.isOutdated] 会为 true。
  static const int currentVersion = 1;

  static const int _fileVersion = 1;

  /// 用户已经在欢迎页按过「进入 InkPaper」（或者用户已作出过授权选择）时，
  /// 持久记录欢迎页已展示过，避免下次启动再弹。
  Future<ConsentState> markWelcomeSeen() async {
    final current = await read(refresh: true);
    if (current.welcomeSeen) {
      return current;
    }
    final next = ConsentState(
      status: current.status,
      version: current.version,
      consentedAt: current.consentedAt,
      declinedAt: current.declinedAt,
      roundId: current.roundId,
      pendingCleanup: current.pendingCleanup,
      cleanupId: current.cleanupId,
      welcomeSeen: true,
    );
    try {
      await _persist(next);
    } on Object catch (error) {
      _log.warning(
        'Marking welcome seen failed',
        data: {'error': '$error'},
      );
      return current;
    }
    return next;
  }

  final Future<Directory> Function() _supportDirectoryProvider;
  final AnalyticsClock _clock;
  final Logger _log = Log.analytics;

  /// 界面读取使用进程内缓存；决定是否允许统计时始终重新读盘，
  /// 避免独立后台实例沿用前台退出之前的授权。
  ConsentState? _cached;
  int _revision = 0;

  /// 同一进程内的并发读取合并成一次，避免重复 IO。
  Future<ConsentState>? _loading;

  Future<File> _file() async {
    final dir = await _supportDirectoryProvider();
    return File(p.join(dir.path, fileName));
  }

  /// 跨 FlutterEngine 串行化本地授权、身份和队列变更。
  /// SQLite 的写事务跨连接互斥，进程退出时会释放。这个库不存数据，
  /// 独立于事件库，调用方可在事务内访问事件库。
  Future<T> withLocalState<T>(Future<T> Function() operation) async {
    final file = await _file();
    final db = await openDatabase(
      '${file.path}.coordination',
      singleInstance: false,
      onConfigure: (db) async {
        // Android 的 SQLite 平台线程也要处理持锁方的队列请求。
        // 遇到争用先让出线程，在 Dart 端等下一次尝试。
        await db.rawQuery('PRAGMA busy_timeout = 0');
      },
    );
    try {
      final timer = Stopwatch()..start();
      while (true) {
        var entered = false;
        try {
          return await db.transaction(
            (_) {
              entered = true;
              return operation();
            },
            exclusive: true,
          );
        } on DatabaseException catch (error) {
          final message = error.toString().toLowerCase();
          if (entered ||
              timer.elapsed >= const Duration(seconds: 5) ||
              (!message.contains('locked') && !message.contains('busy'))) {
            rethrow;
          }
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
      }
    } finally {
      await db.close();
    }
  }

  /// 读取当前授权状态。任何读取/解析失败一律按 [ConsentStatus.unknown] 处理——
  /// **失败时宁可少统计，也不能误统计**。
  Future<ConsentState> read({bool refresh = false}) async {
    // Worker 与前台使用不同实例，授权放行不能复用另一个实例撤回前的缓存。
    if (refresh) {
      return _readOnce();
    }
    final cached = _cached;
    if (cached != null) {
      return cached;
    }
    return _loading ??= _readOnce().whenComplete(() {
      _loading = null;
    });
  }

  Future<ConsentState> _readOnce() async {
    final revision = _revision;
    final state = await _readFromDisk();
    // 读取期间发生了本实例的用户操作，旧磁盘结果不能覆盖新意图。
    if (revision != _revision) {
      return _cached ?? ConsentState.unknown;
    }
    _cached = state;
    return state;
  }

  Future<ConsentState> _readFromDisk() async {
    try {
      final file = await _file();
      if (!await file.exists()) {
        return ConsentState.unknown;
      }
      final raw = await file.readAsString();
      if (raw.trim().isEmpty) {
        return ConsentState.unknown;
      }
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, Object?>) {
        return ConsentState.unknown;
      }
      // 写入时是 {"version": <fileVersion>, "consent": {...}} 两层结构：
      // 外层给未来的迁移留版本位，内层才是真正的授权快照。读的时候必须先取出
      // 内层，否则 status 永远是 null，一切都会被当成 unknown。
      final payload = decoded['consent'];
      if (payload is! Map<String, Object?>) {
        return ConsentState.unknown;
      }
      return ConsentState(
        status: ConsentStatus.fromWireName(payload['status'] as String?),
        version: (payload['version'] as num?)?.toInt(),
        consentedAt: _parseUtc(payload['consented_at'] as String?),
        declinedAt: _parseUtc(payload['declined_at'] as String?),
        roundId: payload['round_id'] as String?,
        pendingCleanup: payload['pending_cleanup'] == true,
        cleanupId: payload['cleanup_id'] as String?,
        welcomeSeen: payload['welcome_seen'] == true,
      );
    } on Object catch (error) {
      // 文件损坏 / 权限异常：当作「没同意过」处理，并保留现场供排查。
      _log.warning(
        'Reading consent state failed; treating as unknown',
        data: {'error': '$error'},
      );
      return ConsentState.unknown;
    }
  }

  /// 同步读取**已进缓存**的状态。给热路径用（每次前后台切换的快速判定）；
  /// 缓存未就绪时返回 null，调用方必须把它当成「不允许统计」。
  ConsentState? get cachedState => _cached;

  /// 不访问磁盘或缓存；用于 UI 先展示未决默认值。
  bool get hasLoaded => _cached != null;

  /// 当前是否**真正**允许统计系统工作。
  ///
  /// 两个条件同时满足（任务书 V1.1 §4.2）：
  /// 1. 编译期总开关 [buildEnabled]（开发者控制，默认 false）；
  /// 2. 用户授权 accepted。
  ///
  /// 抽成方法而不是让各模块各写一份判断，是为了避免有人漏掉其中一条后
  /// 统计在未授权时跑起来。
  Future<bool> isEnabled({required bool buildEnabled}) async {
    if (!buildEnabled) {
      return false;
    }
    final state = await read(refresh: true);
    return state.allowsCollection;
  }

  /// 用户点击「参与体验改善计划」或打开设置里的开关。
  ///
  /// 幂等：已经 accepted 且版本一致时**不刷新 consentedAt**，避免每次启动都
  /// 覆盖同意时间（任务书 §3.4「首次参与统计的时间作为 install 事件时间」）。
  Future<ConsentState> accept() async {
    final current = await read(refresh: true);
    if (current.status == ConsentStatus.accepted &&
        current.version == currentVersion &&
        current.consentedAt != null &&
        !current.pendingCleanup &&
        current.roundId != null &&
        current.roundId!.isNotEmpty) {
      return current;
    }
    final now = _clock.now().toUtc();
    final state = ConsentState(
      status: ConsentStatus.accepted,
      version: currentVersion,
      consentedAt: current.canMigrateLegacyConsent ? current.consentedAt : now,
      // 新一轮同意：换一个新标识。后台实例手上属于上一轮的数据据此作废。
      roundId: _newRoundId(),
      // declinedAt 不传：默认 null。明确同意后必须清掉上一次的拒绝时间，
      // 否则「当前已参与，却还有一条拒绝时间」会让隐私说明与状态自相矛盾。
      //
      // pendingCleanup 原样带过来：上一轮的旧数据没清完之前，即使授权写成
      // accepted 也不能开始统计（协调器会先补完清理再重写一次）。
      pendingCleanup: current.pendingCleanup,
      cleanupId: current.cleanupId,
      welcomeSeen: true,
    );
    await _persist(state);
    _log.info('Consent accepted', data: {'version': currentVersion});
    return state;
  }

  /// 用户点击「暂不参与」，或在设置里关闭开关。
  ///
  /// 本方法**只改授权状态**；「清队列 + 删 UUID + 取消任务」由
  /// `AnalyticsCoordinator.withdrawConsent()` 负责，授权层不越权碰统计数据。
  ///
  /// [explicit] 为 false 表示「用户关掉了告知页、没有作出选择」：状态同样是
  /// declined（否则下次启动会反复弹窗），但不写 `declined_at`，便于区分意图。
  Future<ConsentState> decline({bool explicit = true}) async {
    final current = await read(refresh: true);
    // 之前同意过（有轮次）就说明本地可能已经有身份和事件：撤回必须留下「还没清
    // 干净」的持久标记，清理失败或被进程打断时才有人接着做。
    final needsCleanup = current.isAccepted || current.roundId != null;
    final state = ConsentState(
      status: ConsentStatus.declined,
      // 记录「用户面对的是哪一版告知」。首次就拒绝时 current.version 为空，
      // 此时写入当前版本——否则 audit 时无法判断用户拒绝的是哪一版文案。
      version: current.version ?? currentVersion,
      // 明确拒绝时不保留上一次的同意时间——否则「当前未参与，却有一条同意时间」
      // 会让隐私说明与状态矛盾。用户重新同意时会写入新的时间。
      consentedAt: explicit ? null : current.consentedAt,
      declinedAt: explicit ? _clock.now().toUtc() : current.declinedAt,
      pendingCleanup: needsCleanup || current.pendingCleanup,
      cleanupId: _newRoundId(),
      welcomeSeen: true,
    );
    await _persist(state);
    _log.info(
      explicit ? 'Consent declined' : 'Consent dismissed without choosing',
    );
    return state;
  }

  /// 用户直接关闭告知页 / 按返回键：**视为未同意**。
  ///
  /// 任务书 §3.2 对「不选择、关闭页面、返回」给的是同一个结果——不得开始统计；
  /// 对「拒绝后重启」要求不反复弹窗。两条合起来只有一种自洽实现：关页也落成
  /// declined。记录上仍区分意图：`declined_at` **只**在明确拒绝/退出时写入。
  Future<ConsentState> recordImplicitDecline() => decline(explicit: false);

  /// 标记「上一轮的数据已经清干净」。
  ///
  /// 只有清理确实完成时才能调用；写盘失败返回 false，标记会留在文件里，下次启动
  /// 继续清（清理本身是幂等的）。
  Future<bool> markCleanupComplete() async {
    final current = await read(refresh: true);
    if (!current.pendingCleanup) {
      return true;
    }
    final next = ConsentState(
      status: current.status,
      version: current.version,
      consentedAt: current.consentedAt,
      declinedAt: current.declinedAt,
      roundId: current.roundId,
      welcomeSeen: current.welcomeSeen,
    );
    try {
      await _persist(next);
      _log.info('Analytics cleanup completed');
      return true;
    } on Object catch (error) {
      _log.warning(
        'Marking analytics cleanup complete failed',
        data: {'error': '$error'},
      );
      return false;
    }
  }

  /// 彻底清除授权记录（供「重置统计」类路径使用）。
  Future<void> clear() async {
    _revision++;
    _cached = ConsentState.unknown;
    try {
      final file = await _file();
      if (await file.exists()) {
        await file.delete();
      }
      _cached = ConsentState.unknown;
      _log.info('Consent state cleared');
    } on Object catch (error) {
      _log.warning('Clearing consent state failed', data: {'error': '$error'});
    }
  }

  /// 测试用：丢弃进程内缓存，模拟「进程被杀后重新启动」。
  void debugResetCache() {
    _cached = null;
    _loading = null;
  }

  /// 写入授权状态。**写不进去必须抛出去**，否则调用方会把「没落盘」当成「已退出」，
  /// 下次启动又从旧文件读回 accepted。
  Future<void> _persist(ConsentState state) async {
    _revision++;
    _cached = state;
    final file = await _file();
    final temp = File('${file.path}.tmp');
    final payload = jsonEncode(<String, Object?>{
      'version': _fileVersion,
      'consent': state.toJson(),
    });
    try {
      await file.parent.create(recursive: true);
      await temp.writeAsString(payload, flush: true);
      // 同目录 rename 是原子的：要么旧文件、要么新文件，不会读到半截。
      await temp.rename(file.path);
      _revision++;
      _cached = state;
    } on Object catch (error) {
      _log.error('Persisting consent state failed', data: {'error': '$error'});
      // 旧文件还在磁盘上，下次启动会读到它——而那正是用户刚刚否掉的状态。
      // 所以先把授权文件删掉：读不到 = unknown = 重新询问，绝不会复活统计；
      // 同时把内存降级为 unknown，保证本次运行立刻停止上报。
      _cached = ConsentState.unknown;
      _revision++;
      await _discardFiles(<File>[temp, file]);
      rethrow;
    }
  }

  Future<void> _discardFiles(List<File> files) async {
    for (final file in files) {
      try {
        if (await file.exists()) {
          await file.delete();
        }
      } on Object catch (error) {
        _log.error(
          'Discarding consent file failed',
          data: {'path': file.path, 'error': '$error'},
        );
      }
    }
  }

  /// 生成一轮同意的标识：16 字节随机数的十六进制。
  ///
  /// 不需要密码学强度的唯一性，只要「不会与上一轮撞上」，随机源仍用
  /// [Random.secure] 免得多进程同时重新同意时撞号。
  static String _newRoundId() {
    final random = Random.secure();
    final bytes = List<int>.generate(16, (_) => random.nextInt(256));
    return bytes.map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();
  }

  static DateTime? _parseUtc(String? value) {
    if (value == null || value.isEmpty) {
      return null;
    }
    return DateTime.tryParse(value)?.toUtc();
  }
}
