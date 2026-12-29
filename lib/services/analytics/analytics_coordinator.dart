import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:inkpaper/config/app_config.dart';
import 'package:inkpaper/services/analytics/analytics_api_client.dart';
import 'package:inkpaper/services/analytics/analytics_clock.dart';
import 'package:inkpaper/services/analytics/analytics_config.dart';
import 'package:inkpaper/services/analytics/analytics_consent.dart';
import 'package:inkpaper/services/analytics/analytics_event.dart';
import 'package:inkpaper/services/analytics/analytics_event_repository.dart';
import 'package:inkpaper/services/analytics/analytics_lifecycle_observer.dart';
import 'package:inkpaper/services/analytics/analytics_upload_gate.dart';
import 'package:inkpaper/services/analytics/analytics_upload_worker.dart';
import 'package:inkpaper/services/analytics/analytics_uploader.dart';
import 'package:inkpaper/services/analytics/install_identity_manager.dart';
import 'package:inkpaper/utils/logger.dart';

/// 一次「清理上一轮授权痕迹」的结果。
///
/// 每个失败项对应一个独立步骤（worker / queue / reported-dates / identity /
/// consent-marker），便于日志排查，也便于界面区分「已停发但没清干净」。
class AnalyticsCleanupReport {
  const AnalyticsCleanupReport([this.failures = const <String>[]]);

  final List<String> failures;

  bool get complete => failures.isEmpty;

  @override
  String toString() => complete
      ? 'AnalyticsCleanupReport(complete)'
      : 'AnalyticsCleanupReport(failed: ${failures.join(',')})';
}

/// 撤回授权的最终结果。
///
/// 三个状态必须能区分：`consentPersisted` 说明「这次退出记住没有」，
/// `cleanup.complete` 说明「旧数据隔离做完没有」。界面不能把「没记住」或
/// 「没清干净」说成「已退出」。
class AnalyticsExitReport {
  const AnalyticsExitReport({
    required this.consentPersisted,
    required this.cleanup,
  });

  /// 拒绝状态是否已经写进磁盘（写失败 = 下次启动还会读到旧的 accepted）。
  final bool consentPersisted;

  /// 本地数据清理的结果。
  final AnalyticsCleanupReport cleanup;

  /// 授权已落盘 **且** 旧数据已经隔离。
  bool get fullyComplete => consentPersisted && cleanup.complete;

  /// 本次运行已经停发（授权文件失效或内存降级），但可能还有残留数据。
  bool get stoppedCollection => consentPersisted || cleanup.complete;

  @override
  String toString() => 'AnalyticsExitReport(persisted=$consentPersisted, '
      '$cleanup)';
}

/// 开启授权的三种结果。
enum AnalyticsGrantStatus {
  /// 已开启。
  granted,

  /// 上一轮的数据清理没做完，本次拒绝开启（可以重试）。
  blockedByPendingCleanup,

  /// 其它失败（编译期关闭、写盘失败等）。
  failed,
}

/// 开启授权的结果。
class AnalyticsGrantReport {
  const AnalyticsGrantReport({
    required this.status,
    this.cleanup = const AnalyticsCleanupReport(),
  });

  final AnalyticsGrantStatus status;

  /// 被挡住时，是哪些清理步骤失败。
  final AnalyticsCleanupReport cleanup;

  bool get granted => status == AnalyticsGrantStatus.granted;

  @override
  String toString() => 'AnalyticsGrantReport(${status.name}, $cleanup)';
}

/// 匿名统计的装配与对外唯一入口。
///
/// **V1.1 核心约束**（任务书 §4.2 / 最终验收标准）：
/// 统计系统只有在「编译期总开关打开」**且**「用户明确同意参与」时才允许工作。
/// 未满足时，不得生成安装标识、不得产生事件、不得创建待上传队列、不得访问网络。
///
/// 这条约束的实现方式是：**所有会产生副作用的入口都先检查授权**。包括
/// 前台计时、事件入队、上传、后台唤醒——任何一个入口漏检，未授权用户就会被
/// 统计，所以判断只在这里写一次。
///
/// 与 App 的接触面仍然只有三处（任务书要求统计逻辑不得散落到笔记业务里）：
/// 1. `main.dart` 首帧后调用 [start]；
/// 2. 既有 `AppLifecycleListener` 转发 [onAppResumed] / [onAppPaused]；
/// 3. 设置页与首次告知页调用 [grantConsent] / [withdrawConsent]。
///
/// 所有内部失败都在这里被吞掉并记日志：统计故障绝不能影响笔记的打开、编辑与
/// 离线使用。
class AnalyticsCoordinator {
  AnalyticsCoordinator({
    InstallIdentityManager? identityManager,
    AnalyticsEventRepository? repository,
    AnalyticsConsentManager? consentManager,
    AnalyticsApiClient? apiClient,
    AnalyticsUploadGate? gate,
    AnalyticsClock? clock,
    AnalyticsUploader? uploader,
    AnalyticsLifecycleObserver? observer,
    AnalyticsUploadWorker? worker,
    bool? uploadEnabled,
    String? appVersion,
    Timer Function(Duration, Future<void> Function())? timerFactory,
  })  : _identityManager = identityManager ?? InstallIdentityManager(),
        _repository = repository ?? AnalyticsEventRepository(),
        _consent = consentManager ?? AnalyticsConsentManager(),
        _clock = clock ?? const AnalyticsClock(),
        _worker = worker ?? AnalyticsUploadWorker(),
        _buildEnabled = uploadEnabled ?? AnalyticsConfig.uploadEnabled,
        _appVersion = appVersion {
    final api = apiClient ?? AnalyticsApiClient();
    _apiClient = api;
    _gate = gate ?? AnalyticsUploadGate();
    _uploader = uploader ??
        AnalyticsUploader(
          repository: _repository,
          apiClient: api,
          gate: _gate,
          clock: _clock,
          currentIdentity: _readAuthorizedIdentity,
          withIdentity: _withIdentity,
        );
    _observer = observer ??
        AnalyticsLifecycleObserver(
          repository: _repository,
          installIdResolver: currentInstallId,
          appVersionResolver: _resolveAppVersion,
          clock: _clock,
          onActiveRecorded: () => requestUpload(reason: 'active-recorded'),
          // 前台计时到点时的二次授权检查：用户可能在 App 停留期间退出了计划。
          isAllowed: () => _cachedAllowsWork,
          timerFactory: timerFactory,
        );
  }

  static final AnalyticsCoordinator instance = AnalyticsCoordinator();

  final InstallIdentityManager _identityManager;
  final AnalyticsEventRepository _repository;
  final AnalyticsConsentManager _consent;
  final AnalyticsClock _clock;
  final AnalyticsUploadWorker _worker;

  /// 编译期总开关（开发者控制）。**不等于**用户授权。
  final bool _buildEnabled;
  final String? _appVersion;

  late final AnalyticsApiClient _apiClient;
  late final AnalyticsUploadGate _gate;
  late final AnalyticsUploader _uploader;
  late final AnalyticsLifecycleObserver _observer;
  final Logger _log = Log.analytics;

  bool _started = false;
  bool _disposed = false;
  bool _withdrawn = false;
  int _consentGeneration = 0;
  int _lifecycleGeneration = 0;
  Future<void> _consentChanges = Future<void>.value();

  // 身份生成、授权写入及退出清理按顺序执行，退出开关则在排队前同步关闭。
  Future<T> _serializeConsent<T>(Future<T> Function() operation) {
    final result = Completer<T>();
    _consentChanges = _consentChanges.then((_) async {
      try {
        result.complete(await operation());
      } on Object catch (error, stack) {
        result.completeError(error, stack);
      }
    });
    return result.future;
  }

  bool _isCurrent(int generation) =>
      !_disposed && !_withdrawn && generation == _consentGeneration;

  /// 当前是否允许统计工作。由 [_readAuthorizedConsent] 维护，供热路径同步判断。
  ///
  /// 初值 false：**在读到授权状态之前，一律视为不允许**。
  bool _allowed = false;

  AnalyticsRoundIdentity? _foregroundIdentity;

  /// 供同步回调（前台计时到点）使用的只读视图。
  bool get _cachedAllowsWork => _allowed && !_disposed && !_withdrawn;

  /// 是否已经启动过（幂等）。
  bool get isStarted => _started;

  /// 编译期总开关是否打开（不含用户授权）。
  bool get buildEnabled => _buildEnabled;

  /// 只读共识，不做磁盘初始化或身份创建。
  bool get isConsentLoaded => _consent.hasLoaded;

  /// 当前安装标识（尚未创建或已退出时为 null）。**不产生副作用**。
  Future<String?> currentInstallId() async =>
      (await _readAuthorizedIdentity())?.installId;

  /// 队列里的事件数（诊断用）。
  Future<int> pendingEventCount() => _repository.count();

  // ---------------------------------------------------------------------------
  // 授权状态
  // ---------------------------------------------------------------------------

  /// 读取当前授权状态。
  Future<ConsentState> consentState() => _consent.read();

  /// 欢迎页已经展示过（按过「进入 InkPaper」）时调用，持久记录以免下次启动再弹。
  ///
  /// 即使编译期总开关关闭也要记：没开放统计的构建同样只该弹一次欢迎页。
  Future<void> markWelcomeSeen() async {
    if (_disposed) {
      return;
    }
    try {
      await _consent.markWelcomeSeen();
      _notify();
    } on Object catch (error) {
      _log.warning(
        'Marking welcome seen failed',
        data: {'error': '$error'},
      );
    }
  }

  /// 用户**现在**是否真正参与统计（总开关 + 授权都满足）。
  Future<bool> isParticipationActive() async {
    try {
      return await _isAuthorized();
    } on Object catch (error) {
      _log.warning(
        'Reading participation state failed',
        data: {'error': '$error'},
      );
      return false;
    }
  }

  /// 隐私页展示用的参与偏好。只读状态，不建或读取统计安装身份。
  /// 未开放统计的构建只保存选择，不会开启数据收集。
  Future<bool> isOptedInForDisplay({
    required ConsentState consent,
  }) async {
    if (_disposed) {
      return false;
    }
    if (consent.allowsCollection) {
      return true;
    }
    return consent.status == ConsentStatus.declined &&
        consent.welcomeSeen &&
        consent.declinedAt != null;
  }

  Future<bool> _isAuthorized() async {
    final state = await _readAuthorizedConsent();
    return state?.roundId?.isNotEmpty ?? false;
  }

  Future<ConsentState?> _readAuthorizedConsent() async {
    final generation = _consentGeneration;
    if (!_buildEnabled || !_isCurrent(generation)) {
      return null;
    }
    final state = await _consent.read(refresh: true);
    if (!_isCurrent(generation)) {
      return null;
    }
    _allowed = state.allowsCollection;
    return _allowed ? state : null;
  }

  Future<AnalyticsRoundIdentity?> _readAuthorizedIdentity() async {
    final generation = _consentGeneration;
    final state = await _readAuthorizedConsent();
    final round = state?.roundId;
    if (round == null || round.isEmpty) {
      return null;
    }
    final identity = await _identityManager.readRoundIdentity(round);
    // 身份读盘期间授权可能已经变化。把一对轮次和 UUID 当作同一个快照。
    final current = await _readAuthorizedConsent();
    return _isCurrent(generation) && current?.roundId == round
        ? identity
        : null;
  }

  Future<T?> _withIdentity<T>(
    AnalyticsRoundIdentity expected,
    Future<T?> Function() operation,
  ) =>
      _consent.withLocalState(() async {
        if (await _readAuthorizedIdentity() != expected) {
          return null;
        }
        return operation();
      });

  void _startForegroundTimer(AnalyticsRoundIdentity identity) {
    if (_foregroundIdentity != identity) {
      _observer.onPaused();
      _foregroundIdentity = identity;
    }
    _observer.onResumed(
      withInstallId: (record) =>
          _withIdentity<AnalyticsEvent>(identity, () async {
        await _repository.loadReportedDates();
        return record(identity.installId);
      }),
    );
  }

  // ---------------------------------------------------------------------------
  // 用户操作：参与 / 退出
  // ---------------------------------------------------------------------------

  /// 用户同意参与（首次告知页的「参与体验改善计划」或设置页开关打开）。
  ///
  /// 按任务书 §3.4 的顺序执行：保存授权 → 生成 UUID → 产生 install → 启动
  /// 活跃检测 → 排期上传。**同意时间就是 install 事件时间**，不回填到实际安装日。
  ///
  /// 返回是否成功开启（编译期总开关关闭时返回 false，且不写任何授权状态——
  /// 不开放统计的构建里，用户的选择不应该被记成「已同意」）。
  Future<bool> grantConsent() async => (await grantConsentDetailed()).granted;

  /// 同 [grantConsent]，但把「被上一轮的清理挡住」与「真的失败」分开。
  ///
  /// 顺序是硬要求：**先**补完上一轮的隔离，**再**写 accepted、**再**建身份。
  /// 反过来写会让「accepted 已落盘、旧数据还没清」这个中间态出现在磁盘上，一旦
  /// 此时进程被杀，下次启动就会拿着旧身份重新开始统计。
  Future<AnalyticsGrantReport> grantConsentDetailed() async {
    if (_disposed || !_buildEnabled) {
      return const AnalyticsGrantReport(status: AnalyticsGrantStatus.failed);
    }
    final generation = ++_consentGeneration;
    final AnalyticsGrantReport report;
    AnalyticsRoundIdentity? grantedIdentity;
    try {
      report = await _serializeConsent(() async {
        if (_disposed || generation != _consentGeneration) {
          return const AnalyticsGrantReport(
            status: AnalyticsGrantStatus.failed,
          );
        }
        _withdrawn = false;
        final recovery = await _recoverPendingCleanup();
        if (!recovery.complete) {
          _log.warning(
            'Granting consent blocked by unfinished cleanup',
            data: {'failures': recovery.failures.join(',')},
          );
          return AnalyticsGrantReport(
            status: AnalyticsGrantStatus.blockedByPendingCleanup,
            cleanup: recovery,
          );
        }
        return _consent.withLocalState(() async {
          final previous = await _consent.read(refresh: true);
          if (previous.pendingCleanup) {
            return const AnalyticsGrantReport(
              status: AnalyticsGrantStatus.blockedByPendingCleanup,
            );
          }
          final identity = await _prepareIdentity(
            previous,
            generation,
            explicitGrant: true,
          );
          if (identity == null) {
            return const AnalyticsGrantReport(
              status: AnalyticsGrantStatus.failed,
            );
          }
          grantedIdentity = identity;
          // 授权刚写入 accepted：供前台计时热路径同步判断的 `_allowed` 要立刻
          // 反映新状态，否则 `isAllowed` 仍为 false，观察者不会挂起 10 秒计时器。
          _allowed = true;
          _startForegroundTimer(identity);
          return const AnalyticsGrantReport(
            status: AnalyticsGrantStatus.granted,
          );
        });
      });
    } on Object catch (error) {
      _log.warning('Granting consent failed', data: {'error': '$error'});
      return const AnalyticsGrantReport(status: AnalyticsGrantStatus.failed);
    }
    if (!report.granted) {
      return report;
    }
    if (!_isCurrent(generation)) {
      return const AnalyticsGrantReport(status: AnalyticsGrantStatus.failed);
    }
    await _worker.ensureScheduled();
    try {
      await _uploader.run(identity: grantedIdentity);
    } on Object catch (error) {
      _log.warning(
        'Analytics upload failed (consent-granted)',
        data: {'error': '$error'},
      );
    }
    if (!_isCurrent(generation)) {
      return const AnalyticsGrantReport(status: AnalyticsGrantStatus.failed);
    }
    _notify();
    return report;
  }

  /// 只有持续授权的旧格式，且身份时间与同意时间或原 install 事件吻合，才迁移 UUID。
  Future<String?> _verifiedLegacyInstallId(ConsentState previous) async {
    if (!previous.canMigrateLegacyConsent) {
      return null;
    }
    final legacy = await _identityManager.readLegacyIdentity();
    final consentedAt = previous.consentedAt!;
    if (legacy == null || legacy.firstLaunchAt.isBefore(consentedAt)) {
      return null;
    }
    if (legacy.firstLaunchAt == consentedAt ||
        await _repository.hasInstallEventAt(legacy.installId, consentedAt)) {
      return legacy.installId;
    }
    return null;
  }

  // 在本地状态锁内执行。授权先落盘，身份必须成功绑定后才允许入队。
  Future<AnalyticsRoundIdentity?> _prepareIdentity(
    ConsentState previous,
    int generation, {
    bool explicitGrant = false,
  }) async {
    final legacyId = await _verifiedLegacyInstallId(previous);
    if (!_isCurrent(generation)) {
      return null;
    }
    // 启动时保留现有授权（包括旧告知文案版本）。
    final state = previous.allowsCollection &&
            (previous.roundId?.isNotEmpty ?? false) &&
            !explicitGrant
        ? previous
        : await _consent.accept();
    final round = state.roundId;
    if (round == null || round.isEmpty || !_isCurrent(generation)) {
      return null;
    }
    final identity = await _identityManager.getOrCreateInstallIdWithState(
      consentRound: round,
      verifiedLegacyInstallId: legacyId,
    );
    if (!_isCurrent(generation)) {
      return null;
    }
    if (identity.createdNow) {
      // 已上报日期只属于原 UUID。旧队列行也会按 UUID 隔离。
      await _repository.resetReportedDatesIfPresent();
      await _repository.enqueueInstall(
        installId: identity.installId,
        appVersion: _resolveAppVersion(),
        occurredAt: state.consentedAt ?? identity.firstLaunchAt,
      );
    }
    return _isCurrent(generation)
        ? (roundId: round, installId: identity.installId)
        : null;
  }

  /// 用户退出参与（设置页关闭开关）。
  ///
  /// 先停前台计时和本轮上传，再持久化拒绝。后台任务取消后，只有匹配这次
  /// 撤回快照的清理才能删除队列、日期快照和安装身份。
  Future<bool> withdrawConsent() async =>
      (await withdrawConsentDetailed()).fullyComplete;

  /// 同 [withdrawConsent]，但把三种结果分开返回：
  /// - 授权已落盘 + 本地数据已隔离（`fullyComplete`）；
  /// - 授权已落盘，但清理没做完（下次启动会继续，界面不能报「已清理」）；
  /// - 授权没落盘（界面必须提示重试）。
  Future<AnalyticsExitReport> withdrawConsentDetailed() {
    if (_disposed) {
      return Future<AnalyticsExitReport>.value(
        const AnalyticsExitReport(
          consentPersisted: false,
          cleanup: AnalyticsCleanupReport(<String>['disposed']),
        ),
      );
    }
    _consentGeneration++;
    _withdrawn = true;
    _allowed = false;
    _observer.dispose();
    _uploader.cancel();
    return _serializeConsent(
      () => _withdrawConsentBody(
        clearIdentityOnlyIfBuildEnabled: false,
      ),
    );
  }

  /// 用户在首次提示里选择「暂不参与」。
  ///
  /// 行为上和 [withdrawConsent] 一致（写入拒绝状态、停掉所有上报），区别只在
  /// 本地数据这一步：首次拒绝时本机通常还没有 `analytics.db`，清理会先看文件在
  /// 不在，不会为了「清空」把这个库打开并建出来。
  Future<bool> declineConsent() => withdrawConsent();

  Future<AnalyticsExitReport> _withdrawConsentBody({
    required bool clearIdentityOnlyIfBuildEnabled,
  }) async {
    if (_disposed) {
      return const AnalyticsExitReport(
        consentPersisted: false,
        cleanup: AnalyticsCleanupReport(<String>['disposed']),
      );
    }
    var persisted = false;
    AnalyticsCleanupReport cleanup;
    try {
      final failures = <String>[];
      final target = await _consent.withLocalState<ConsentState?>(() async {
        try {
          final state = await _consent.decline();
          persisted = true;
          return state;
        } on Object catch (error) {
          _log.error(
            'Persisting consent decline failed',
            data: {'error': '$error'},
          );
          // 写盘失败可能留下 unknown，它不能标识一次撤回。仍持有锁时完成
          // 本地清理，避免 cancel 返回后用一个无归属的快照再做删除。
          if ((await _consent.read(refresh: true)).allowsCollection) {
            failures.add('consent-marker');
          } else {
            await _clearLocalData(
              failures,
              readIdentity: !clearIdentityOnlyIfBuildEnabled,
            );
          }
          return null;
        }
      });
      if (target == null) {
        await _cancelWorker(failures);
        cleanup = AnalyticsCleanupReport(failures);
      } else {
        cleanup = await _cleanupLocalRoundData(
          target,
          readIdentity: !clearIdentityOnlyIfBuildEnabled,
        );
      }
    } on Object catch (error) {
      _log.warning(
        'Serializing analytics cleanup failed',
        data: {'error': '$error'},
      );
      cleanup = const AnalyticsCleanupReport(<String>['local-state']);
    }
    _notify();
    if (cleanup.complete) {
      _log.info('Consent withdrawn; local analytics data cleared');
    } else {
      _log.warning(
        'Consent withdrawn; local analytics cleanup incomplete',
        data: {'failures': cleanup.failures.join(',')},
      );
    }
    return AnalyticsExitReport(consentPersisted: persisted, cleanup: cleanup);
  }

  Future<void> _cancelWorker(List<String> failures) async {
    try {
      await _worker.cancel();
    } on Object catch (error) {
      // 取消失败不代表还会上传：所有上传入口都先查授权，此时已是 declined。
      failures.add('worker');
      _log.warning(
        'Cancelling analytics worker failed',
        data: {'error': '$error'},
      );
    }
  }

  Future<AnalyticsCleanupReport> _cleanupLocalRoundData(
    ConsentState target, {
    bool readIdentity = true,
  }) async {
    final failures = <String>[];
    // 系统 cancel 可能很慢。返回后在跨实例锁内重新验证清理对象。
    await _cancelWorker(failures);
    return _consent.withLocalState(() async {
      final current = await _consent.read(refresh: true);
      if (!target.sameSnapshot(current) || current.allowsCollection) {
        return const AnalyticsCleanupReport();
      }
      await _clearLocalData(failures, readIdentity: readIdentity);
      return AnalyticsCleanupReport(failures);
    });
  }

  // 调用方持有本地状态锁。每一步独立容错，全部成功才撤掉待清理标记。
  Future<void> _clearLocalData(
    List<String> failures, {
    bool readIdentity = true,
  }) async {
    try {
      await _repository.clearQueueIfPresent();
    } on Object catch (error) {
      failures.add('queue');
      _log.warning(
        'Clearing analytics queue failed',
        data: {'error': '$error'},
      );
    }

    try {
      await _repository.resetReportedDatesIfPresent();
    } on Object catch (error) {
      failures.add('reported-dates');
      _log.warning(
        'Clearing reported analytics dates failed',
        data: {'error': '$error'},
      );
    }

    try {
      await _identityManager.clearInstallId();
      // clearInstallId 失败时只返回 false，不抛异常：回读一次才知道到底删没删。
      if (readIdentity && await _identityManager.getInstallId() != null) {
        failures.add('identity');
      }
    } on Object catch (error) {
      failures.add('identity');
      _log.warning(
        'Clearing install identity failed',
        data: {'error': '$error'},
      );
    }

    if (failures.isEmpty) {
      try {
        if (!await _consent.markCleanupComplete()) {
          failures.add('consent-marker');
        }
      } on Object catch (error) {
        failures.add('consent-marker');
        _log.warning(
          'Clearing pending-cleanup marker failed',
          data: {'error': '$error'},
        );
      }
    }
  }

  /// 启动 / 重新同意 / 后台唤醒时调用：把上次没做完的撤回清理补完。
  ///
  /// 只有授权文件里带着 [ConsentState.pendingCleanup] 标记才会动手；没有标记时零副作用
  /// （不会建库、不会生成身份）。
  Future<AnalyticsCleanupReport> _recoverPendingCleanup() async {
    ConsentState state;
    try {
      state = await _consent.read(refresh: true);
    } on Object catch (error) {
      _log.warning(
        'Reading consent before cleanup recovery failed',
        data: {'error': '$error'},
      );
      return const AnalyticsCleanupReport(<String>['consent-read']);
    }
    if (!state.pendingCleanup) {
      return const AnalyticsCleanupReport();
    }
    _log.info('Recovering interrupted analytics cleanup');
    // 先让本次运行的闸门关闭：即使系统刚把 Worker 拉起来，也只能看到「待清理」。
    _allowed = false;
    return _cleanupLocalRoundData(state);
  }

  /// 用户关掉首次告知页（未作出选择）。
  ///
  /// 不开始统计、不生成任何数据，只记下「问过了」，避免下次启动重复弹窗。
  Future<void> dismissConsentPrompt() async {
    try {
      await _consent.withLocalState(_consent.recordImplicitDecline);
      _allowed = false;
      _notify();
    } on Object catch (error) {
      _log.warning(
        'Dismissing consent prompt failed',
        data: {'error': '$error'},
      );
    }
  }

  /// 授权状态变化时通知界面刷新（设置页开关、首页告知入口）。
  final ValueNotifier<int> consentRevision = ValueNotifier<int>(0);

  void _notify() {
    consentRevision.value = consentRevision.value + 1;
  }

  // ---------------------------------------------------------------------------
  // 生命周期
  // ---------------------------------------------------------------------------

  /// 启动统计。**未授权时本方法什么都不做**（不生成 UUID、不建队列、不排期）。
  ///
  /// 必须在首帧之后调用，且不能 await：任何异常都只记录。
  Future<void> start() async {
    if (_started || _disposed) {
      return;
    }
    _started = true;
    try {
      // 上次撤回没清完就退出了：先把旧数据隔离掉，再判断能不能开始工作。
      // 没有待清理标记时这一步零副作用（不建库、不建身份）。
      await _recoverPendingCleanup();
      final previous = await _readAuthorizedConsent();
      if (previous == null) {
        return;
      }
      final generation = _consentGeneration;
      final identity = await _serializeConsent(
        () => _consent.withLocalState(() async {
          final current = await _readAuthorizedConsent();
          if (!_isCurrent(generation) ||
              current == null ||
              !previous.sameSnapshot(current)) {
            return null;
          }
          final identity = await _prepareIdentity(current, generation);
          if (identity != null) {
            _startForegroundTimer(identity);
          }
          return identity;
        }),
      );
      if (identity != null && _isCurrent(generation)) {
        await _worker.ensureScheduled();
        await _uploader.run(identity: identity);
      }
    } on Object catch (error) {
      _log.warning('Analytics startup failed', data: {'error': '$error'});
    }
  }

  /// App 回到前台。
  void onAppResumed() {
    if (_disposed) {
      return;
    }
    // 前台是重新检查授权的好时机：用户可能在后台期间从系统设置里清过数据。
    unawaited(_onResumedChecked(++_lifecycleGeneration));
  }

  Future<void> _onResumedChecked(int generation) async {
    try {
      final identity = await _readAuthorizedIdentity();
      if (identity == null ||
          generation != _lifecycleGeneration ||
          !_cachedAllowsWork) {
        return;
      }
      _startForegroundTimer(identity);
      await _uploader.run(identity: identity);
    } on Object catch (error) {
      _log.warning('Analytics resume hook failed', data: {'error': '$error'});
    }
  }

  /// App 进入后台：取消前台计时，并让系统尽快尝试一次补报。
  void onAppPaused() {
    if (_disposed) {
      return;
    }
    _lifecycleGeneration++;
    try {
      _observer.onPaused();
    } on Object catch (error) {
      _log.warning('Analytics pause hook failed', data: {'error': '$error'});
    }
    if (_allowed && _buildEnabled) {
      unawaited(_expediteIfPending());
    }
  }

  Future<void> _expediteIfPending() async {
    try {
      if (_disposed || !_allowed || !_buildEnabled) {
        return;
      }
      if (await _repository.count() > 0) {
        await _worker.expedite();
      }
    } on Object catch (error) {
      _log.warning(
        'Analytics pause expedite check failed',
        data: {'error': '$error'},
      );
    }
  }

  // ---------------------------------------------------------------------------
  // 上传
  // ---------------------------------------------------------------------------

  /// 触发一次上传。多次并发触发会合并到同一次（上传器内部串行）。
  ///
  /// 未授权时**不发请求、也不做任何队列维护**——队列维护会创建数据库文件，
  /// 而未参与的用户磁盘上不应该出现 analytics.db。
  Future<AnalyticsUploadReport> requestUpload({
    String reason = 'manual',
  }) async {
    if (_disposed) {
      return const AnalyticsUploadReport();
    }
    try {
      final identity = await _readAuthorizedIdentity();
      if (identity == null) {
        _log.debug('Analytics inactive; skipping upload ($reason)');
        return const AnalyticsUploadReport();
      }
      return await _uploader.run(identity: identity);
    } on Object catch (error) {
      _log.warning(
        'Analytics upload failed ($reason)',
        data: {'error': '$error'},
      );
      return const AnalyticsUploadReport();
    }
  }

  /// 后台补报入口：WorkManager 唤醒时调用。
  ///
  /// **必须重新检查授权**（任务书 §5「退出计划后，已经调度的任务即使被系统拉起，
  /// 也必须再次检查授权状态」）。用户退出时我们取消了任务，但 WorkManager 可能
  /// 已经在取消前把 Worker 拉起来了；那种情况下这里要能拦住。
  Future<AnalyticsUploadReport> runBackgroundUpload() async {
    try {
      if (!_buildEnabled || _disposed) {
        return const AnalyticsUploadReport();
      }
      final state = await _consent.read(refresh: true);
      if (state.pendingCleanup) {
        _allowed = false;
        await _cleanupLocalRoundData(state);
        return const AnalyticsUploadReport();
      }
      final identity = await _readAuthorizedIdentity();
      if (identity == null || identity.roundId != state.roundId) {
        return const AnalyticsUploadReport();
      }
      return await _uploader.run(identity: identity);
    } on Object catch (error) {
      _log.warning(
        'Background analytics upload failed',
        data: {'error': '$error'},
      );
      return const AnalyticsUploadReport();
    }
  }

  /// 释放资源（测试与热重启用）。
  void dispose() {
    if (_disposed) {
      return;
    }
    _disposed = true;
    _consentGeneration++;
    _uploader.cancel();
    _observer.dispose();
    _apiClient.close();
    _repository.debugReset();
    consentRevision.dispose();
  }

  /// 测试用：重置单例状态。
  static void debugResetInstance() {
    instance.dispose();
  }

  String _resolveAppVersion() {
    final injected = _appVersion;
    if (injected != null && injected.isNotEmpty) {
      return injected;
    }
    final configured = AppConfig.appVersion;
    // 应用信息未初始化时（极早期调用）给一个合法占位，服务端允许 1–32 位字符。
    return configured.isEmpty ? 'unknown' : configured;
  }
}
