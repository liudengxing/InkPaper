import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:inkpaper/config/app_config.dart';
import 'package:inkpaper/services/analytics/analytics_api_client.dart';
import 'package:inkpaper/services/analytics/analytics_clock.dart';
import 'package:inkpaper/services/analytics/analytics_config.dart';
import 'package:inkpaper/services/analytics/analytics_consent.dart';
import 'package:inkpaper/services/analytics/analytics_event_repository.dart';
import 'package:inkpaper/services/analytics/analytics_lifecycle_observer.dart';
import 'package:inkpaper/services/analytics/analytics_upload_gate.dart';
import 'package:inkpaper/services/analytics/analytics_upload_worker.dart';
import 'package:inkpaper/services/analytics/analytics_uploader.dart';
import 'package:inkpaper/services/analytics/install_identity_manager.dart';
import 'package:inkpaper/utils/logger.dart';

/// 匿名统计的装配与对外唯一入口。
///
/// **V1.1 核心约束**（任务书 §4.2 / 最终验收标准）：
/// 统计系统只有在「编译期总开关打开」**且**「用户明确同意参与」时才允许工作。
/// 未满足时，不得生成安装标识、不得产生事件、不得创建待上传队列、不得访问网络。
///
/// 这条约束的实现方式是：**所有会产生副作用的入口都先过 [_guard]**。包括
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
    Timer Function(Duration, void Function())? timerFactory,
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
          isAllowed: _isAuthorized,
          currentRoundId: _currentConsentRound,
        );
    _observer = observer ??
        AnalyticsLifecycleObserver(
          repository: _repository,
          installIdResolver: _authorizedInstallId,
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

  /// 当前是否允许统计工作。由 [_guard] 维护，供热路径同步判断。
  ///
  /// 初值 false：**在读到授权状态之前，一律视为不允许**。
  bool _allowed = false;

  /// 最近一次授权检查读到的那一轮同意标识（见 [ConsentState.roundId]）。
  String? _consentRound;

  /// 供同步回调（前台计时到点）使用的只读视图。
  bool get _cachedAllowsWork => _allowed && !_disposed && !_withdrawn;

  /// 是否已经启动过（幂等）。
  bool get isStarted => _started;

  /// 编译期总开关是否打开（不含用户授权）。
  bool get buildEnabled => _buildEnabled;

  /// 当前安装标识（尚未创建或已退出时为 null）。**不产生副作用**。
  Future<String?> currentInstallId() async {
    if (!await _isAuthorized()) {
      return null;
    }
    return _identityManager.getInstallId();
  }

  /// 队列里的事件数（诊断用）。
  Future<int> pendingEventCount() => _repository.count();

  // ---------------------------------------------------------------------------
  // 授权状态
  // ---------------------------------------------------------------------------

  /// 读取当前授权状态。
  Future<ConsentState> consentState() => _consent.read();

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

  /// 统一授权闸门：刷新 [_allowed] 并返回「现在能不能工作」。
  ///
  /// 所有产生统计副作用的路径都必须先调用它。
  Future<bool> _guard() => _isAuthorized();

  Future<bool> _isAuthorized() async {
    final generation = _consentGeneration;
    if (!_isCurrent(generation)) {
      return false;
    }
    final allowed = await _consent.isEnabled(buildEnabled: _buildEnabled);
    if (!_isCurrent(generation)) {
      return false;
    }
    _allowed = allowed;
    // `isEnabled` 每次都会读盘并把快照写进缓存，这里顺手取走「第几轮同意」，
    // 不额外做一次 IO：上传器要在取批前后各比一次轮次归属。
    final state = _consent.cachedState;
    _consentRound = allowed && state != null ? state.roundId : null;
    return allowed;
  }

  /// 当前这一轮同意的标识（每次重新同意都会变）。未授权时为 null。
  ///
  /// 不单独读盘：值总是跟着最近一次 [_isAuthorized] 的结果走，而上传循环在取批
  /// 前后都会调用它。多读一次盘只会让热路径多出一次 IO。
  Future<String?> _currentConsentRound() async => _consentRound;

  /// 生命周期观察者取 install_id 的唯一入口。
  ///
  /// 返回 null 时观察者会跳过本次 active —— 这同时覆盖了「身份还没建好」和
  /// 「用户已经退出计划」两种情况，两者都**不应该**产生事件。
  Future<String?> _authorizedInstallId() async {
    if (!await _isAuthorized()) {
      return null;
    }
    final generation = _consentGeneration;
    final id = await _identityManager.getInstallId();
    return _isCurrent(generation) ? id : null;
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
  Future<bool> grantConsent() async {
    if (_disposed || !_buildEnabled) {
      return false;
    }
    final generation = ++_consentGeneration;
    final granted = await _serializeConsent(() async {
      if (_disposed || generation != _consentGeneration) {
        return false;
      }
      _withdrawn = false;
      return _grantConsent(generation);
    });
    if (!granted || !_isCurrent(generation)) {
      return false;
    }
    await requestUpload(reason: 'consent-granted');
    if (!_isCurrent(generation)) {
      return false;
    }
    _notify();
    return true;
  }

  Future<bool> _grantConsent(int generation) async {
    if (_disposed) {
      return false;
    }
    if (!_buildEnabled) {
      _log.info('Consent ignored: analytics disabled in this build');
      return false;
    }
    try {
      final state = await _consent.accept();
      if (!_isCurrent(generation) || !await _guard()) {
        return false;
      }
      _allowed = true;
      final consentedAt = state.consentedAt ?? _clock.now().toUtc();

      // 身份：退出过的话这里会是全新 UUID（clearInstallId 已清缓存）。
      final identity = await _identityManager.getOrCreateInstallIdWithState();
      if (!_isCurrent(generation)) {
        return false;
      }
      await _repository.loadReportedDates();
      if (!_isCurrent(generation)) {
        return false;
      }

      // install：只在「身份刚被创建」时入队。重新参与必然是新身份 → 必然新建
      // → 必然产生一条 install，且时间戳取的是本次同意时间，不是旧的首次启动时间。
      if (identity.createdNow) {
        final event = await _repository.enqueueInstall(
          installId: identity.installId,
          appVersion: _resolveAppVersion(),
          // 用同意时刻，而不是 identity.firstLaunchAt：身份文件和同意是同一
          // 次操作里创建的，两者本该相等；显式传同意时间可以避免「先建身份后
          // 落授权」的极端时序把 install 时间推到授权之前。
          occurredAt: consentedAt,
        );
        if (event != null) {
          _log.info('Recorded install event after consent');
        }
      }

      if (!_isCurrent(generation)) {
        return false;
      }
      // 开始前台计时（当前就在前台，直接起表）。
      _observer.onResumed();
      await _worker.ensureScheduled();
      return _isCurrent(generation);
    } on Object catch (error) {
      _log.warning('Granting consent failed', data: {'error': '$error'});
      return false;
    }
  }

  /// 用户退出参与（设置页关闭开关）。
  ///
  /// 按任务书 §3.7 的顺序执行：
  /// 1. 停止活跃检测（先停，避免清理过程中又冒出事件）；
  /// 2. 取消待执行的后台任务；
  /// 3. 清空本地待上传队列（含「已上报日期」快照，否则重新开启后当天不会再报）；
  /// 4. 删除安装 UUID；
  /// 5. 最后落授权状态为 declined。
  ///
  /// **顺序很关键**：先把「不再产生新数据」的开关关掉，再清理已有数据。
  /// 反过来会在清理与计时器之间留下竞态窗口。
  /// 返回「拒绝状态是否已经落盘」。落盘失败时本次运行已经停发（授权层把内存降级
  /// 为 unknown 并删掉旧文件），但界面必须让用户知道这次退出没有记住。
  Future<bool> withdrawConsent() {
    if (_disposed) {
      return Future<bool>.value(false);
    }
    _consentGeneration++;
    _withdrawn = true;
    _allowed = false;
    _observer.dispose();
    _uploader.cancel();
    return _serializeConsent(_withdrawConsent);
  }

  /// 用户在首次提示里选择「暂不参与」。
  ///
  /// 行为上和 [withdrawConsent] 一致（写入拒绝状态、停掉所有上报），区别只在
  /// 本地数据这一步：首次拒绝时本机通常还没有 `analytics.db`，清理会先看文件在
  /// 不在，不会为了「清空」把这个库打开并建出来。
  Future<bool> declineConsent() => withdrawConsent();

  Future<bool> _withdrawConsent() async {
    if (_disposed) {
      return false;
    }
    var persisted = false;
    try {
      // 在等待系统取消任务之前先持久化拒绝，让独立后台引擎也能读到。
      await _consent.decline();
      persisted = true;
    } on Object catch (error) {
      // 写盘失败的现场已经由 AnalyticsConsentManager 处理：旧文件被删掉，下次
      // 启动读不到授权 = 重新询问。这里继续往下清理，只把「没记住」带回给界面。
      _log.error(
        'Persisting consent decline failed',
        data: {'error': '$error'},
      );
    }

    try {
      // 2. 取消后台任务（周期 + 单次）。即使系统已经把 Worker 拉起，
      //    headless 入口也会因为授权检查而直接返回——见 runBackgroundUpload。
      await _worker.cancel();

      // 3. 清队列与已上报日期快照。没有库文件就什么都不建（见
      //    AnalyticsEventRepository.clearLocalDataIfPresent）。
      await _repository.clearLocalDataIfPresent();

      // 4. 删除安装身份。
      await _identityManager.clearInstallId();

      _log.info('Consent withdrawn; local analytics data cleared');
    } on Object catch (error) {
      // 清理失败不能让设置页崩掉：授权状态仍是最终依据（内存已停发 + 文件已失效），
      // 残留的队列数据下次撤回时还会再清一遍。
      _log.warning(
        'Clearing analytics data after withdrawal failed',
        data: {'error': '$error'},
      );
    } finally {
      _notify();
    }
    return persisted;
  }

  /// 用户关掉首次告知页（未作出选择）。
  ///
  /// 不开始统计、不生成任何数据，只记下「问过了」，避免下次启动重复弹窗。
  Future<void> dismissConsentPrompt() async {
    try {
      await _consent.recordImplicitDecline();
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
      if (!await _guard()) {
        // 未参与：直接返回。**这里刻意不建身份、不建库、不排任务**，
        // 保证「不参与的用户」与「从没装过统计的版本」在磁盘上完全一致。
        _log.debug('Analytics inactive: build disabled or consent not granted');
        return;
      }
      await _bootstrapAuthorized();
    } on Object catch (error) {
      _log.warning('Analytics startup failed', data: {'error': '$error'});
    }
  }

  /// 已授权时的启动流程。授权在运行中被打开时也走这里。
  Future<void> _bootstrapAuthorized() async {
    final generation = _consentGeneration;
    await _serializeConsent(() async {
      if (!_isCurrent(generation) || !await _guard()) {
        return;
      }
      await _bootstrapAuthorizedState(generation);
    });
    if (_isCurrent(generation)) {
      await requestUpload(reason: 'startup');
    }
  }

  Future<void> _bootstrapAuthorizedState(int generation) async {
    final identity = await _identityManager.getOrCreateInstallIdWithState();
    if (!_isCurrent(generation)) {
      return;
    }
    await _repository.loadReportedDates();
    if (!_isCurrent(generation)) {
      return;
    }

    // install：只在身份刚被创建时入队。库里的唯一索引再兜一层。
    if (identity.createdNow) {
      final event = await _repository.enqueueInstall(
        installId: identity.installId,
        appVersion: _resolveAppVersion(),
        occurredAt: identity.firstLaunchAt,
      );
      if (event != null) {
        _log.info('Recorded install event');
      }
    }

    if (!_isCurrent(generation)) {
      return;
    }
    _observer.onResumed();

    if (_buildEnabled) {
      await _worker.ensureScheduled();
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
      if (!await _guard() ||
          generation != _lifecycleGeneration ||
          !_cachedAllowsWork) {
        return;
      }
      _observer.onResumed();
      await requestUpload(reason: 'resume');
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
      unawaited(_worker.expedite());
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
      if (!await _guard()) {
        _log.debug('Analytics inactive; skipping upload ($reason)');
        return const AnalyticsUploadReport();
      }
      return await _uploader.run();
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
      if (!await _guard()) {
        _log.info('Background upload skipped: consent not granted');
        return const AnalyticsUploadReport();
      }
      await _repository.loadReportedDates();
      return await requestUpload(reason: 'background');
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
