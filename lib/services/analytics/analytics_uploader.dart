import 'dart:async';
import 'dart:math';

import 'package:inkpaper/services/analytics/analytics_api_client.dart';
import 'package:inkpaper/services/analytics/analytics_clock.dart';
import 'package:inkpaper/services/analytics/analytics_config.dart';
import 'package:inkpaper/services/analytics/analytics_event.dart';
import 'package:inkpaper/services/analytics/analytics_event_repository.dart';
import 'package:inkpaper/services/analytics/analytics_upload_gate.dart';
import 'package:inkpaper/services/analytics/install_identity_manager.dart';
import 'package:inkpaper/utils/logger.dart';

/// 一次上传循环的统计结果（供测试与诊断使用，不影响业务）。
class AnalyticsUploadReport {
  const AnalyticsUploadReport({
    this.batches = 0,
    this.sent = 0,
    this.accepted = 0,
    this.retried = 0,
    this.dropped = 0,
    this.stoppedByGate = false,
    this.lastError,
  });

  final int batches;
  final int sent;
  final int accepted;
  final int retried;
  final int dropped;

  /// 是否因为限流闸门关闭而提前结束（事件仍留在队列里，等窗口滑动）。
  final bool stoppedByGate;
  final String? lastError;

  bool get isEmpty => batches == 0 && sent == 0;

  @override
  String toString() => 'AnalyticsUploadReport(batches=$batches, sent=$sent, '
      'accepted=$accepted, retried=$retried, dropped=$dropped, '
      'gate=$stoppedByGate${lastError == null ? '' : ', error=$lastError'})';
}

/// 串行上传器：取批 → 过闸门 → POST → 按 accepted / rejected 逐条处理。
///
/// 设计要点（对应任务书 §8）：
/// - **串行**：同一时间只有一个上传循环，多次触发会合并到正在跑的那次之后；
/// - **部分成功**：HTTP 200 时只删 `accepted` 与「永久失败」的条目，
///   `rejected` 里可重试的条目按 `index` 单独退避，**绝不整批删除**；
/// - **失败不丢**：网络异常 / 超时 / 503 / 4xx / 坏响应一律整批保留；
/// - **退避**：30s 起翻倍，名义值上限 32min，±20% 抖动，避免同时唤醒打爆服务端。
class AnalyticsUploader {
  AnalyticsUploader({
    required AnalyticsEventRepository repository,
    required AnalyticsApiClient apiClient,
    required AnalyticsUploadGate gate,
    AnalyticsClock? clock,
    this.batchSize = AnalyticsConfig.maxBatchSize,
    this.batchInterval = AnalyticsConfig.batchInterval,
    Random? random,
    Future<bool> Function()? isAllowed,
    Future<String?> Function()? currentRoundId,
    Future<AnalyticsRoundIdentity?> Function()? currentIdentity,
    Future<T?> Function<T>(
      AnalyticsRoundIdentity identity,
      Future<T> Function() operation,
    )? withIdentity,
  })  : _repository = repository,
        _apiClient = apiClient,
        _gate = gate,
        _clock = clock ?? const AnalyticsClock(),
        _random = random ?? Random(),
        _isAllowed = isAllowed,
        _currentRoundId = currentRoundId,
        _currentIdentity = currentIdentity,
        _withIdentity = withIdentity;

  final AnalyticsEventRepository _repository;
  final AnalyticsApiClient _apiClient;
  final AnalyticsUploadGate _gate;
  final AnalyticsClock _clock;
  final int batchSize;
  final Duration batchInterval;
  final Random _random;
  final Future<bool> Function()? _isAllowed;

  /// 当前这一轮同意的标识（未授权时返回 null）。
  ///
  /// 批次归属靠它判断：前后台两个实例共享队列，后台取出的批次在「撤回 → 重新
  /// 同意」之后已经属于上一轮，不能再发出去，迟到的回包也不能改新一轮的已报日期。
  final Future<String?> Function()? _currentRoundId;

  final Future<AnalyticsRoundIdentity?> Function()? _currentIdentity;
  final Future<T?> Function<T>(
    AnalyticsRoundIdentity identity,
    Future<T> Function() operation,
  )? _withIdentity;

  int _generation = 0;
  final Logger _log = Log.analytics;

  /// 进程内互斥：null 表示空闲，否则是正在执行的循环。
  Future<AnalyticsUploadReport>? _running;

  /// 是否正在上传。
  bool get isRunning => _running != null;

  /// 触发一次上传。若已有循环在跑，返回同一个 Future（不会并发发送）。
  Future<AnalyticsUploadReport> run({AnalyticsRoundIdentity? identity}) {
    final running = _running;
    if (running != null) {
      return running;
    }
    final future = _runOnce(_generation, identity).whenComplete(() {
      _running = null;
    });
    _running = future;
    return future;
  }

  /// 立即使当前循环失效；已经发送的请求返回后也不能再修改队列。
  void cancel() {
    _generation++;
  }

  Future<bool> _canContinue(int generation) async {
    if (generation != _generation) {
      return false;
    }
    final allowed = _isAllowed;
    if (allowed != null && !await allowed()) {
      return false;
    }
    return generation == _generation;
  }

  /// 授权轮次是否还是取批时的那一轮。没有轮次标识（老版本状态）时不做判断。
  Future<bool> _sameRound(String? round) async {
    final provider = _currentRoundId;
    if (provider == null || round == null) {
      return true;
    }
    return await provider() == round;
  }

  /// 这一批还能不能继续：既没被取消，也还属于当前这一轮授权。
  Future<bool> _stillOurs(int generation, String? round) async {
    if (!await _canContinue(generation)) {
      return false;
    }
    return _sameRound(round);
  }

  Future<T?> _forIdentity<T>(
    AnalyticsRoundIdentity? identity,
    Future<T> Function() operation,
  ) {
    final withIdentity = _withIdentity;
    if (identity != null && withIdentity != null) {
      return withIdentity(identity, operation);
    }
    return operation();
  }

  Future<AnalyticsUploadReport> _runOnce(
    int generation,
    AnalyticsRoundIdentity? identity,
  ) async {
    final currentIdentity = _currentIdentity;
    Future<bool> canContinue() async =>
        await _canContinue(generation) &&
        (currentIdentity == null ||
            (identity != null && await currentIdentity() == identity)) &&
        generation == _generation;
    var batches = 0;
    var sent = 0;
    var acceptedTotal = 0;
    var retriedTotal = 0;
    var droppedTotal = 0;
    String? lastError;

    if (!await canContinue()) {
      return const AnalyticsUploadReport();
    }

    // 先做本地维护：清理过期事件、裁剪超限队列。
    try {
      await _forIdentity(identity, () async {
        final purged = await _repository.purgeExpired();
        final trimmed = await _repository.trimToLimit();
        if (purged > 0 || trimmed > 0) {
          _log.info(
            'Analytics queue maintenance',
            data: {'purged': purged, 'trimmed': trimmed},
          );
        }
      });
    } on Object catch (error) {
      _log.warning(
        'Analytics queue maintenance failed',
        data: {'error': '$error'},
      );
    }

    final installId = identity?.installId;
    while (await canContinue()) {
      List<AnalyticsEvent>? batch;
      // 取批之前记下「这批属于哪一轮授权」，发送前后各比一次。
      final round = await _currentRoundId?.call();
      try {
        batch = await _forIdentity(
          identity,
          () => _repository.fetchBatch(limit: batchSize, installId: installId),
        );
      } on Object catch (error) {
        _log.warning(
          'Reading analytics queue failed',
          data: {'error': '$error'},
        );
        lastError = 'QUEUE_READ_FAILED';
        break;
      }
      if (batch == null || batch.isEmpty || !await canContinue()) {
        break;
      }

      // 限流闸门：只能放行剩余额度，超出部分留在队列里等下一轮。
      final granted = await _gate.reserve(batch.length);
      if (!await canContinue()) {
        if (granted > 0) {
          await _gate.release(granted);
        }
        break;
      }
      if (granted <= 0) {
        _log.info('Analytics upload throttled; waiting for window to slide');
        return AnalyticsUploadReport(
          batches: batches,
          sent: sent,
          accepted: acceptedTotal,
          retried: retriedTotal,
          dropped: droppedTotal,
          stoppedByGate: true,
          lastError: lastError,
        );
      }
      final toSend =
          granted >= batch.length ? batch : batch.sublist(0, granted);

      final dispatched = await _forIdentity(identity, () async {
        if (!await _stillOurs(generation, round)) {
          return null;
        }
        // 发起 POST 与授权变更互斥。等待网络响应时释放本地状态锁。
        return (response: _apiClient.send(toSend),);
      });
      if (dispatched == null) {
        await _gate.release(granted);
        _log.info('Analytics consent round changed; fetched batch abandoned');
        break;
      }
      batches++;
      sent += toSend.length;

      final outcome = await dispatched.response;
      if (!await canContinue() || !await _sameRound(round)) {
        // 回包迟到，期间用户已经重新同意：不删条目、不记已报日期、不排重试。
        _log.info('Analytics consent round changed while waiting for response');
        break;
      }
      switch (outcome.status) {
        case AnalyticsUploadStatus.ok:
          final result = await _forIdentity(identity, () async {
            if (identity != null) {
              await _repository.loadReportedDates();
            }
            return _applyOutcome(toSend, outcome, generation, round);
          });
          if (result == null) {
            break;
          }
          acceptedTotal += result.accepted;
          retriedTotal += result.retried;
          droppedTotal += result.dropped;
        case AnalyticsUploadStatus.networkError:
        case AnalyticsUploadStatus.serverUnavailable:
        case AnalyticsUploadStatus.requestRejected:
        case AnalyticsUploadStatus.invalidResponse:
          final errorCode = outcome.errorCode ?? outcome.status.name;
          lastError = errorCode;
          final scheduled = await _forIdentity(
            identity,
            () => _scheduleBatchRetry(toSend, errorCode, generation),
          );
          retriedTotal += scheduled ?? 0;
          _log.warning(
            'Analytics upload failed; batch kept for retry',
            data: {
              'status': outcome.status.name,
              'code': lastError,
              'http': outcome.httpStatus,
              'count': toSend.length,
            },
          );
          // 失败后不再继续下一批：网络或服务端已经不可用，继续打只会更快触发限流。
          break;
      }

      if (outcome.status != AnalyticsUploadStatus.ok || !await canContinue()) {
        break;
      }

      // 只有真的还有下一批时才等待，避免空等拖慢启动路径。
      if (granted >= batch.length) {
        final more = await _forIdentity(
          identity,
          () => _repository.fetchBatch(limit: 1, installId: installId),
        );
        if (more == null || more.isEmpty) {
          break;
        }
        await Future<void>.delayed(batchInterval);
      }
    }

    if (batches > 0) {
      _log.info(
        'Analytics upload cycle finished',
        data: {
          'batches': batches,
          'sent': sent,
          'accepted': acceptedTotal,
          'retried': retriedTotal,
          'dropped': droppedTotal,
        },
      );
    }

    return AnalyticsUploadReport(
      batches: batches,
      sent: sent,
      accepted: acceptedTotal,
      retried: retriedTotal,
      dropped: droppedTotal,
      lastError: lastError,
    );
  }

  /// 处理 HTTP 200 的部分成功：按 `index` 区分「接受 / 可重试 / 永久失败」。
  ///
  /// 判定规则：
  /// 1. 出现在 `rejected` 里的条目，按 code 分成「可重试」与「永久失败」；
  /// 2. 没出现在 `rejected` 里的条目，只有在 `accepted` 计数范围内才算确认接受；
  /// 3. `accepted + rejected` 与批大小对不上（响应被截断 / 来自别的服务）时，
  ///    超出的部分一律**按可重试处理**——宁可重发（服务端幂等）也不能丢。
  Future<_ApplyResult> _applyOutcome(
    List<AnalyticsEvent> batch,
    AnalyticsUploadOutcome outcome,
    int generation,
    String? round,
  ) async {
    final rejectedByIndex = <int, String>{};
    for (final item in outcome.rejected) {
      if (item.index >= 0 && item.index < batch.length) {
        rejectedByIndex[item.index] = item.code;
      }
    }

    final declaredAccepted = outcome.accepted.clamp(0, batch.length);
    final countsConsistent =
        declaredAccepted + rejectedByIndex.length == batch.length;
    if (!countsConsistent) {
      _log.warning(
        'Analytics response counts inconsistent; unconfirmed events kept',
        data: {
          'batch': batch.length,
          'accepted': outcome.accepted,
          'rejected': rejectedByIndex.length,
        },
      );
    }

    final confirmedIds = <int>[];
    final retryCodes = <int, String>{};
    final dropIds = <int>[];
    var confirmed = 0;

    for (var i = 0; i < batch.length; i++) {
      final event = batch[i];
      final code = rejectedByIndex[i];
      if (code != null) {
        if (isRetryableCode(code)) {
          retryCodes[event.localId] = code;
        } else {
          dropIds.add(event.localId);
        }
        continue;
      }
      if (confirmed < declaredAccepted) {
        confirmedIds.add(event.localId);
        confirmed++;
      } else {
        retryCodes[event.localId] = 'UNCONFIRMED';
      }
    }

    if (!await _stillOurs(generation, round)) {
      return const _ApplyResult(accepted: 0, retried: 0, dropped: 0);
    }
    final deleted = await _repository.deleteByIds(confirmedIds);
    await _markReportedDates(batch, confirmedIds, generation, round);
    final retried = await _scheduleWithCodes(retryCodes, batch, generation);
    final dropped =
        await _stillOurs(generation, round) ? await _dropCodes(dropIds) : 0;
    return _ApplyResult(
      accepted: deleted,
      retried: retried,
      dropped: dropped,
    );
  }

  /// 记录已上报的 active 日期，供「当天只产生一次」判断使用。
  Future<void> _markReportedDates(
    List<AnalyticsEvent> batch,
    Iterable<int> deletedIds,
    int generation,
    String? round,
  ) async {
    final deleted = deletedIds.toSet();
    for (final event in batch) {
      if (event.type == AnalyticsEventType.active &&
          event.statDate != null &&
          deleted.contains(event.localId)) {
        if (!await _stillOurs(generation, round)) {
          return;
        }
        await _repository.markActiveReported(event.statDate!);
      }
    }
  }

  Future<int> _scheduleWithCodes(
    Map<int, String> codes,
    List<AnalyticsEvent> batch,
    int generation,
  ) async {
    if (codes.isEmpty) {
      return 0;
    }
    // 每个事件按自己的 retry_count 计算退避，避免同批里已失败多次的事件被拉回首档。
    final byId = {for (final event in batch) event.localId: event};
    final grouped = <(int, String), List<int>>{};
    for (final entry in codes.entries) {
      final attempt = byId[entry.key]!.retryCount + 1;
      grouped.putIfAbsent((attempt, entry.value), () => <int>[]).add(entry.key);
    }
    var scheduled = 0;
    for (final entry in grouped.entries) {
      if (!await _canContinue(generation)) {
        break;
      }
      await _repository.scheduleRetry(
        ids: entry.value,
        nextRetryAt: _nextRetryAt(entry.key.$1),
        errorCode: entry.key.$2,
      );
      scheduled += entry.value.length;
    }
    return scheduled;
  }

  Future<int> _dropCodes(List<int> ids) async {
    if (ids.isEmpty) {
      return 0;
    }
    return _repository.dropPermanently(ids: ids, errorCode: 'PERMANENT');
  }

  /// 整批可重试失败：统一推迟。
  Future<int> _scheduleBatchRetry(
    List<AnalyticsEvent> batch,
    String errorCode,
    int generation,
  ) async {
    if (batch.isEmpty || !await _canContinue(generation)) {
      return 0;
    }
    final maxRetry =
        batch.map((event) => event.retryCount).reduce((a, b) => a > b ? a : b);
    final next = _nextRetryAt(maxRetry + 1);
    await _repository.scheduleRetry(
      ids: batch.map((event) => event.localId),
      nextRetryAt: next,
      errorCode: errorCode,
    );
    return batch.length;
  }

  /// 第 [attempt] 次失败后的重试时刻：`30s * 2^(attempt-1)`，名义上限 32min，±20% 抖动。
  DateTime _nextRetryAt(int attempt) {
    final exponent = (attempt - 1).clamp(0, AnalyticsConfig.retryMaxExponent);
    var delayMs = AnalyticsConfig.retryBaseDelay.inMilliseconds *
        pow(2, exponent).toInt();
    if (delayMs > AnalyticsConfig.retryMaxDelay.inMilliseconds) {
      delayMs = AnalyticsConfig.retryMaxDelay.inMilliseconds;
    }
    final jitter = (delayMs *
            AnalyticsConfig.retryJitterRatio *
            (2 * _random.nextDouble() - 1))
        .round();
    final jittered = (delayMs + jitter).clamp(1000, 2 * delayMs);
    return _clock.now().toUtc().add(Duration(milliseconds: jittered));
  }

  /// 哪些服务端错误码值得重试。
  ///
  /// 参考第一阶段接口文档的错误码表：限流与临时不可用是暂时性的；
  /// `INVALID_*` / `OCCURRED_AT_*` 属于事件本身不合规，重试一万次也一样，
  /// 只能记日志后丢弃，否则会永久堵住队列（install 排在最前面）。
  static bool isRetryableCode(String code) {
    switch (code) {
      case 'RATE_LIMITED_INSTALL':
      case 'RATE_LIMITED':
      case 'TEMPORARILY_UNAVAILABLE':
      case 'INTERNAL_ERROR':
      case 'UNCONFIRMED':
        return true;
      default:
        return false;
    }
  }
}

class _ApplyResult {
  const _ApplyResult({
    required this.accepted,
    required this.retried,
    required this.dropped,
  });

  final int accepted;
  final int retried;
  final int dropped;
}
