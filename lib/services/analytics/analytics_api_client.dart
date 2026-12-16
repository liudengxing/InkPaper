import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:inkpaper/services/analytics/analytics_config.dart';
import 'package:inkpaper/services/analytics/analytics_event.dart';

/// 单条事件的拒绝原因。
class AnalyticsRejectedItem {
  const AnalyticsRejectedItem({required this.index, required this.code});

  /// 该条目在**本次请求 events 数组**中的下标（服务端口径）。
  final int index;

  /// 服务端错误码，例如 `RATE_LIMITED_INSTALL`、`INVALID_EVENT_TYPE`。
  final String code;
}

/// 一次上传的结果分类。
///
/// 只有 [ok] 允许删除本地事件；其余一律保留（任务书 §8.4）。
enum AnalyticsUploadStatus {
  /// HTTP 200 且响应体可解析：按 accepted / rejected 逐条处理。
  ok,

  /// HTTP 503 或服务端 `TEMPORARILY_UNAVAILABLE`：整批保留，延迟重试。
  serverUnavailable,

  /// 网络异常 / 超时：整批保留。
  networkError,

  /// HTTP 4xx（请求本身不合法）：整批保留并按退避重试，便于观察与修复。
  requestRejected,

  /// 响应格式无法解析：整批保留。
  invalidResponse,
}

/// 一次上传的完整结果。
class AnalyticsUploadOutcome {
  const AnalyticsUploadOutcome({
    required this.status,
    this.accepted = 0,
    this.rejected = const <AnalyticsRejectedItem>[],
    this.httpStatus,
    this.errorCode,
  });

  final AnalyticsUploadStatus status;
  final int accepted;
  final List<AnalyticsRejectedItem> rejected;
  final int? httpStatus;
  final String? errorCode;

  /// 只有这个状态下才允许按 accepted / rejected 逐条处理。
  bool get isSuccess => status == AnalyticsUploadStatus.ok;

  @override
  String toString() => 'AnalyticsUploadOutcome(${status.name}, '
      'accepted=$accepted, rejected=${rejected.length}, http=$httpStatus)';
}

/// CloudBase 统计接口客户端。
///
/// 协议见 `docs/CloudBase/STATS_PHASE1.md` §4：
/// `POST /api/stat`，请求体 `{"events":[...]}`，响应 `{ok, accepted, rejected[]}`。
/// **HTTP 200 不代表全部成功**，必须解析 `rejected[].index`。
class AnalyticsApiClient {
  AnalyticsApiClient({
    http.Client? client,
    Uri? endpoint,
    Duration timeout = AnalyticsConfig.requestTimeout,
  })  : _client = client ?? http.Client(),
        _ownsClient = client == null,
        _endpoint = endpoint ?? Uri.parse(AnalyticsConfig.endpoint),
        _timeout = timeout;

  final http.Client _client;
  final bool _ownsClient;
  final Uri _endpoint;
  final Duration _timeout;

  /// 发送一批事件（调用方保证不超过 [AnalyticsConfig.maxBatchSize]）。
  Future<AnalyticsUploadOutcome> send(List<AnalyticsEvent> events) async {
    if (events.isEmpty) {
      return const AnalyticsUploadOutcome(status: AnalyticsUploadStatus.ok);
    }
    final body = jsonEncode(<String, Object?>{
      'events': events.map((event) => event.toWireJson()).toList(),
    });

    http.Response response;
    try {
      response = await _client
          .post(
            _endpoint,
            headers: const <String, String>{
              'Content-Type': 'application/json',
            },
            body: body,
          )
          .timeout(_timeout);
    } on TimeoutException {
      return const AnalyticsUploadOutcome(
        status: AnalyticsUploadStatus.networkError,
        errorCode: 'TIMEOUT',
      );
    } on Object catch (error) {
      return AnalyticsUploadOutcome(
        status: AnalyticsUploadStatus.networkError,
        errorCode: error.runtimeType.toString(),
      );
    }

    return parseResponse(response.statusCode, response.body);
  }

  /// 解析响应（独立成方法便于单测直接覆盖各种畸形输入）。
  AnalyticsUploadOutcome parseResponse(int statusCode, String body) {
    if (statusCode == 503) {
      // 503 的响应体里通常带着服务端的原始错误码（例如 TEMPORARILY_UNAVAILABLE）。
      // 把**传输层状态与上游错误码都记下来**（`HTTP_503:<上游码>`）：既有 HTTP_503
      // 这个稳定前缀可判定，又不丢失服务端给出的具体原因，比只记一个 HTTP_503 更利于排查；
      // 响应体不可解析时退回纯 HTTP_503。
      String? bodyCode;
      try {
        final raw = jsonDecode(body);
        if (raw is Map) {
          final code = raw['error']?.toString() ?? raw['code']?.toString();
          if (code != null && code.isNotEmpty) {
            bodyCode = code;
          }
        }
      } on Object {
        bodyCode = null;
      }
      return AnalyticsUploadOutcome(
        status: AnalyticsUploadStatus.serverUnavailable,
        httpStatus: statusCode,
        errorCode: bodyCode == null ? 'HTTP_503' : 'HTTP_503:$bodyCode',
      );
    }

    Map<String, dynamic>? decoded;
    try {
      final raw = jsonDecode(body);
      if (raw is Map<String, dynamic>) {
        decoded = raw;
      } else if (raw is Map) {
        decoded = Map<String, dynamic>.from(raw);
      }
    } on Object {
      decoded = null;
    }

    if (decoded == null) {
      // 平台层在非法 JSON 时返回 FUNCTIONS_PARAM_INVALID（非 200），这里一并兜住。
      return AnalyticsUploadOutcome(
        status: statusCode == 200
            ? AnalyticsUploadStatus.invalidResponse
            : AnalyticsUploadStatus.requestRejected,
        httpStatus: statusCode,
        errorCode: statusCode == 200 ? 'INVALID_RESPONSE' : 'HTTP_$statusCode',
      );
    }

    // 服务端可能用 **HTTP 200 + ok:false** 表达整体不可用（限流降级、内部降级等）。
    // 这种响应里没有 accepted / rejected，必须当成可重试的临时故障；若直接落到
    // 下面的计数校验，会被误判成 invalidResponse，而调用方对两种状态的处理都是
    // 「整批保留 + 退避」，但语义和日志会失真，且无法区分「服务端在忙」与「响应坏了」。
    // 只对 200 做这个特判：非 200 的响应由下面的分支处理（4xx 属于请求本身的问题，
    // 若在这里拦截会把它们误判成「服务端不可用」）。
    if (statusCode == 200) {
      final okFlag = decoded['ok'];
      if (okFlag == false ||
          okFlag is String && okFlag.toLowerCase() == 'false') {
        final code = decoded['error']?.toString() ??
            decoded['code']?.toString() ??
            'OK_FALSE';
        return AnalyticsUploadOutcome(
          status: AnalyticsUploadStatus.serverUnavailable,
          httpStatus: statusCode,
          errorCode: code,
        );
      }
    }

    if (statusCode != 200) {
      final code = decoded['error']?.toString() ??
          decoded['code']?.toString() ??
          'HTTP_$statusCode';
      // 全量不可用是暂时性的；其它 4xx 属于请求本身的问题，同样保留重试。
      final status = code == 'TEMPORARILY_UNAVAILABLE'
          ? AnalyticsUploadStatus.serverUnavailable
          : AnalyticsUploadStatus.requestRejected;
      return AnalyticsUploadOutcome(
        status: status,
        httpStatus: statusCode,
        errorCode: code,
      );
    }

    final rejectedRaw = decoded['rejected'];
    if (rejectedRaw != null && rejectedRaw is! List) {
      return AnalyticsUploadOutcome(
        status: AnalyticsUploadStatus.invalidResponse,
        httpStatus: statusCode,
        errorCode: 'INVALID_REJECTED',
      );
    }

    final acceptedRaw = decoded['accepted'];
    final accepted = acceptedRaw is int ? acceptedRaw : null;
    final rejected = <AnalyticsRejectedItem>[];
    if (rejectedRaw is List) {
      for (final item in rejectedRaw) {
        if (item is! Map) {
          continue;
        }
        final index = item['index'];
        final code = item['code']?.toString();
        if (index is int && code != null && code.isNotEmpty) {
          rejected.add(AnalyticsRejectedItem(index: index, code: code));
        }
      }
    }

    // 响应结构必须自洽：accepted + rejected 不能超过本批条数，下标必须合法。
    // 不满足说明响应被截断或来自别的服务，整批保留更安全。
    if (accepted == null && rejectedRaw == null) {
      return AnalyticsUploadOutcome(
        status: AnalyticsUploadStatus.invalidResponse,
        httpStatus: statusCode,
        errorCode: 'MISSING_COUNTS',
      );
    }

    return AnalyticsUploadOutcome(
      status: AnalyticsUploadStatus.ok,
      accepted: accepted ?? 0,
      rejected: rejected,
      httpStatus: statusCode,
    );
  }

  /// 释放内部创建的 HTTP 客户端（外部注入的由调用方负责）。
  void close() {
    if (_ownsClient) {
      _client.close();
    }
  }
}
