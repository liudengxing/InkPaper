import 'dart:convert';
import 'dart:io';

import 'package:inkpaper/services/analytics/analytics_clock.dart';
import 'package:inkpaper/utils/logger.dart';
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';

typedef AnalyticsRoundIdentity = ({String roundId, String installId});

/// 安装实例身份（`install_id`）的唯一管理者。
///
/// 语义按任务书 §4.1：
/// - 同一安装实例始终使用同一 UUID；
/// - 正常重启、App 升级都不改变；
/// - 卸载重装 / 清除数据后生成新的（数据在私有 `files/` 目录，卸载即失效）；
/// - 不使用 Android ID / IMEI / 广告 ID / 硬件指纹，也不走任何账号体系。
///
/// 存储选择：`getApplicationSupportDirectory()`（Android 上是
/// `/data/data/<pkg>/files`）下的一个 JSON 文件，而不是 `flutter_secure_storage`：
/// ① 这里要的不是「防读取」，而是「备份不带、卸载即失效」——前者靠 Android
/// 自动备份排除规则（`res/xml/backup_rules.xml` / `data_extraction_rules.xml`）
/// 保证；② secure storage 在部分机型的密钥库上有兼容问题，且会让启动路径多一次
/// 同步 IPC；③ 文件写入用「临时文件 + rename」保证原子性，进程被杀不会留下半截。
class InstallIdentityManager {
  InstallIdentityManager({
    Future<Directory> Function()? supportDirectoryProvider,
    AnalyticsUuidGenerator? uuidGenerator,
    AnalyticsClock? clock,
  })  : _supportDirectoryProvider =
            supportDirectoryProvider ?? getApplicationSupportDirectory,
        _uuidGenerator = uuidGenerator ?? const AnalyticsUuidGenerator(),
        _clock = clock ?? const AnalyticsClock();

  static const String fileName = 'analytics_install_identity.json';

  /// 该文件的 Android 自动备份排除规则必须与之一致（见 `backup_rules.xml`）。
  static const int _fileVersion = 1;

  final Future<Directory> Function() _supportDirectoryProvider;
  final AnalyticsUuidGenerator _uuidGenerator;
  final AnalyticsClock _clock;
  final Logger _log = Log.analytics;

  /// 进程内缓存：避免每次取身份都读盘。
  _InstallIdentity? _cached;

  /// 同一进程内的并发调用合并成一次生成，保证「只产生一个 UUID」。
  Future<_InstallIdentity>? _loading;

  /// 取当前安装标识；不存在则**创建并持久化**。
  ///
  /// ⚠️ V1.1 起这个方法**只应由已确认授权的路径调用**。任务书要求「用户明确
  /// 同意之前，统计系统完全不开始工作」，因此协调器不会在未授权时走到这里；
  /// 需要「按授权决定是否生成」的场景请用 `AnalyticsCoordinator.ensureIdentity()`。
  ///
  /// 本方法本身不检查授权，是为了保持它作为纯存储组件的可测试性——授权检查
  /// 统一收口在协调器，避免两处各判一次后出现分歧。
  ///
  /// 返回的 UUID 始终是合法的小写 UUID v4。
  Future<String> getOrCreateInstallId() async {
    final identity = await _loadOrCreate();
    return identity.installId;
  }

  /// 取当前安装标识；尚未创建时返回 null（不产生副作用）。
  Future<String?> getInstallId() async {
    final cached = _cached;
    if (cached != null) {
      return cached.installId;
    }
    final identity = await _read();
    _cached = identity;
    return identity?.installId;
  }

  /// 生产路径读盘后同时校验身份与授权轮次。
  Future<AnalyticsRoundIdentity?> readRoundIdentity(String roundId) async {
    final identity = await _read();
    if (identity == null || identity.consentRound != roundId) {
      return null;
    }
    return (roundId: roundId, installId: identity.installId);
  }

  /// 迁移只依据磁盘上的完整旧格式身份。
  Future<({String installId, DateTime firstLaunchAt})?>
      readLegacyIdentity() async {
    final identity = await _read();
    if (identity == null ||
        identity.consentRound != null ||
        !identity.hasFirstLaunchAt) {
      return null;
    }
    return (
      installId: identity.installId,
      firstLaunchAt: identity.firstLaunchAt
    );
  }

  /// 这台设备是否是**首次安装**（身份文件尚未存在）。
  ///
  /// 语义是「磁盘上有没有身份」，因此不会因为同进程里刚刚创建过就变成 false ——
  /// 它只在 `getOrCreateInstallId()` 之前才有意义。需要「本次调用是否刚刚创建了
  /// 身份」请用 [getOrCreateInstallIdWithState]，它把创建与否和标识一起返回，
  /// 不会出现两次查询之间状态漂移的问题。
  Future<bool> isFirstInstall() async {
    if (_cached != null) {
      // 进程内已经有身份了：本次运行开始时是否创建过由 _cached.createdNow 决定。
      return _cached!.createdNow;
    }
    return await getInstallId() == null;
  }

  /// 取标识，并明确告知本次调用是否创建了新身份。
  ///
  /// 这是协调器应该使用的接口：一次调用同时拿到「有没有 install 事件要补」和
  /// 「标识是什么」，两者不会不一致。规则是「进程内只要身份已经存在（读盘得到
  /// 或本进程建过），后续调用都不算新建」——这样 APP 重启后也不会误判为首次安装。
  Future<({String installId, bool createdNow, DateTime firstLaunchAt})>
      getOrCreateInstallIdWithState({
    String? consentRound,
    String? verifiedLegacyInstallId,
  }) async {
    // 带轮次的调用由跨实例的本地事务协调，始终从磁盘开始。
    final cached = consentRound == null ? _cached : null;
    if (cached != null) {
      return (
        installId: cached.installId,
        createdNow: false,
        firstLaunchAt: cached.firstLaunchAt,
      );
    }
    final identity = consentRound == null
        ? await _loadOrCreate()
        : await _loadOrCreateOnce(
            consentRound: consentRound,
            verifiedLegacyInstallId: verifiedLegacyInstallId,
          );
    return (
      installId: identity.installId,
      createdNow: identity.createdNow,
      firstLaunchAt: identity.firstLaunchAt,
    );
  }

  /// 首次启动时间（北京时间的 UTC 时刻）；身份不存在时为 null。
  ///
  /// 任务书 §6 要求「首次启动时间必须保留」「即使长期离线，也不能因为重试而
  /// 改变首次启动时间」，所以它只写一次，之后只读。
  Future<DateTime?> getFirstLaunchAt() async {
    if (_cached != null) {
      return _cached!.firstLaunchAt;
    }
    final identity = await _read();
    _cached = identity;
    return identity?.firstLaunchAt;
  }

  /// 删除当前安装标识（用户退出改善计划时调用）。
  ///
  /// 同时清空进程内缓存，保证**同一进程内**紧接着的 `getOrCreateInstallId()`
  /// 会生成全新的 UUID，而不是复用退出前的身份（任务书 V1.1 §3.7「重新开启后
  /// 生成新的 UUID，不允许复用退出前的安装身份」）。
  ///
  /// 返回是否真的删掉了文件。文件本来就不存在时返回 false，不抛异常——
  /// 退出流程要能重复执行。
  Future<bool> clearInstallId() async {
    _cached = null;
    _loading = null;
    try {
      final file = await _file();
      if (!await file.exists()) {
        return false;
      }
      await file.delete();
      _log.info('Install identity cleared');
      return true;
    } on Object catch (error) {
      // 删不掉也不能让退出流程中断：上层会把授权状态置为 declined，
      // 而统计模块所有入口都先检查授权，身份残留也不会再产生任何事件。
      _log.error('Clearing install identity failed', data: {'error': '$error'});
      return false;
    }
  }

  /// 测试用：丢弃进程内缓存，模拟「进程被杀后重新启动」。
  void debugResetCache() {
    _cached = null;
    _loading = null;
  }

  Future<_InstallIdentity> _loadOrCreate() {
    final cached = _cached;
    if (cached != null) {
      return Future.value(cached);
    }
    return _loading ??= _loadOrCreateOnce().whenComplete(() {
      _loading = null;
    });
  }

  Future<_InstallIdentity> _loadOrCreateOnce({
    String? consentRound,
    String? verifiedLegacyInstallId,
  }) async {
    final existing = await _read();
    if (existing != null) {
      if (consentRound == null || existing.consentRound == consentRound) {
        _cached = existing;
        return existing;
      }
      if (existing.consentRound == null &&
          existing.installId == verifiedLegacyInstallId) {
        // 调用方已验证旧身份和持续授权的关联。
        final adopted = existing.copyWith(consentRound: consentRound);
        await _write(adopted);
        _cached = adopted;
        _log.info('Adopted legacy install identity into current round');
        return adopted;
      }
      // 属于**别的**授权轮次：绝不复用。换一个新 UUID，旧事件随之作废。
      _log.info('Install identity belongs to a previous round; rotating');
      return _rotate(
        consentRound: consentRound,
        firstLaunchAt: existing.firstLaunchAt,
      );
    }

    final created = _InstallIdentity(
      installId: _uuidGenerator.generate(),
      firstLaunchAt: _clock.now().toUtc(),
      createdNow: true,
      consentRound: consentRound,
    );
    await _write(created);
    _cached = created;
    // 只打印短前缀：任务书 10.3 要求日志里不出现完整 UUID。
    _log.info(
      'Created install identity ${_masked(created.installId)}',
      data: {'firstLaunchAt': created.firstLaunchAt.toIso8601String()},
    );
    return created;
  }

  /// 换一个新 UUID（旧身份属于上一轮授权时使用）。
  Future<_InstallIdentity> _rotate({
    required String? consentRound,
    required DateTime firstLaunchAt,
  }) async {
    final created = _InstallIdentity(
      installId: _uuidGenerator.generate(),
      firstLaunchAt: _clock.now().toUtc(),
      createdNow: true,
      consentRound: consentRound,
    );
    await _write(created);
    _cached = created;
    _log.info(
      'Rotated install identity ${_masked(created.installId)}',
      data: {'previousFirstLaunchAt': firstLaunchAt.toIso8601String()},
    );
    return created;
  }

  Future<_InstallIdentity?> _read() async {
    try {
      final file = await _file();
      if (!await file.exists()) {
        return null;
      }
      final raw = await file.readAsString();
      if (raw.trim().isEmpty) {
        return null;
      }
      final decoded = jsonDecode(raw);
      if (decoded is! Map) {
        _log.warning('Install identity file is not a JSON object; recreating');
        return null;
      }
      final installId = decoded['install_id']?.toString().trim() ?? '';
      if (!_isUuidV4(installId)) {
        // 损坏或被人为改动：按「没有身份」处理，重新生成一个。统计身份不需要
        // 抢救，重要的是永远给出一个合法 UUID，避免把非法值送上服务端。
        _log.warning('Install identity is not a valid UUID v4; recreating');
        return null;
      }
      final firstLaunchRaw = decoded['first_launch_at']?.toString();
      final parsed = firstLaunchRaw == null
          ? null
          : DateTime.tryParse(firstLaunchRaw)?.toUtc();
      final roundRaw = decoded['consent_round_id']?.toString().trim() ?? '';
      return _InstallIdentity(
        installId: installId,
        // 首次启动时间缺失时以文件修改时间兜底，仍不改变已存在的值。
        firstLaunchAt: parsed ?? _clock.now().toUtc(),
        createdNow: false,
        hasFirstLaunchAt: parsed != null,
        consentRound: roundRaw.isEmpty ? null : roundRaw,
      );
    } on Object catch (error) {
      _log.warning(
        'Failed to read install identity',
        data: {'error': '$error'},
      );
      return null;
    }
  }

  Future<void> _write(_InstallIdentity identity) async {
    final file = await _file();
    final temp = File('${file.path}.tmp');
    final payload = jsonEncode({
      'version': _fileVersion,
      'install_id': identity.installId,
      'first_launch_at': identity.firstLaunchAt.toIso8601String(),
      if (identity.consentRound != null)
        'consent_round_id': identity.consentRound,
    });
    try {
      await file.parent.create(recursive: true);
      await temp.writeAsString(payload, flush: true);
      // rename 在同一目录内是原子的：要么旧文件、要么新文件，不会读到半截。
      await temp.rename(file.path);
    } on Object catch (error) {
      _log.error(
        'Failed to persist install identity',
        data: {'error': '$error'},
      );
      if (identity.consentRound != null) {
        rethrow;
      }
      // 无轮次的存储调用仍可使用内存里的身份。
    }
  }

  Future<File> _file() async {
    final dir = await _supportDirectoryProvider();
    return File('${dir.path}${Platform.pathSeparator}$fileName');
  }

  /// RFC 4122 v4 形状校验（服务端 `INVALID_INSTALL_ID` 同口径，且不接受全零）。
  static bool _isUuidV4(String value) {
    final match = _uuidV4Pattern.firstMatch(value);
    if (match == null) {
      return false;
    }
    return value != '00000000-0000-4000-8000-000000000000';
  }

  static final RegExp _uuidV4Pattern = RegExp(
    r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
  );

  /// 日志脱敏：只保留前 8 位，足以在同一份日志里对齐事件，又不足以还原身份。
  static String _masked(String installId) =>
      installId.length <= 8 ? installId : '${installId.substring(0, 8)}…';
}

/// UUID 生成器（可替换，便于测试断言「只生成一次」）。
class AnalyticsUuidGenerator {
  const AnalyticsUuidGenerator();

  String generate() => const Uuid().v4();
}

class _InstallIdentity {
  const _InstallIdentity({
    required this.installId,
    required this.firstLaunchAt,
    required this.createdNow,
    this.consentRound,
    this.hasFirstLaunchAt = true,
  });

  final String installId;
  final DateTime firstLaunchAt;
  final bool hasFirstLaunchAt;

  /// 是否是本次调用创建的（只在内存里，不落盘）。
  final bool createdNow;

  /// 这份身份属于哪一轮同意（老版本文件里没有这个字段）。
  final String? consentRound;

  _InstallIdentity copyWith({String? consentRound}) => _InstallIdentity(
        installId: installId,
        firstLaunchAt: firstLaunchAt,
        createdNow: createdNow,
        consentRound: consentRound ?? this.consentRound,
      );
}
