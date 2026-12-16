import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:inkpaper/services/feedback/feedback_config.dart';
import 'package:inkpaper/utils/logger.dart';

/// 一次反馈提交的结果分类。
///
/// 刻意做成「有限枚举 + 少量附加数据」而不是抛异常：界面需要根据类型显示不同
/// 文案，而**任何情况下都不能因为反馈失败影响 APP 其它功能**。所有网络异常都在
/// 客户端内部被吞掉并归类，调用方只需要 switch。
enum FeedbackSubmitStatus {
  /// 200 且拿到 `feedback_id`。
  success,

  /// 200 但没有 `feedback_id`，或响应体不是预期结构。
  invalidResponse,

  /// 429：主体维度超限，`retryAfterSeconds` 给出等待时间。
  rateLimited,

  /// 429 且是全局熔断（`RATE_LIMITED_GLOBAL`）。
  rateLimitedGlobal,

  /// 400：参数不合法（正常情况下不该发生，因为界面已做前置校验）。
  badRequest,

  /// 413：正文或请求体超长。
  tooLarge,

  /// 503：服务暂时不可用。
  serviceUnavailable,

  /// 请求超时。
  timeout,

  /// 网络不可达（无连接、DNS 失败等）。
  networkError,

  /// 其他未预期的 HTTP 状态。
  unexpected,
}

/// 一次提交的完整结果。
class FeedbackSubmitResult {
  const FeedbackSubmitResult({
    required this.status,
    this.feedbackId,
    this.retryAfterSeconds,
    this.errorCode,
    this.httpStatus,
  });

  /// 构造一个成功结果。
  const FeedbackSubmitResult.success({required String this.feedbackId})
      : status = FeedbackSubmitStatus.success,
        retryAfterSeconds = null,
        errorCode = null,
        httpStatus = 200;

  final FeedbackSubmitStatus status;

  /// 成功时服务端返回的反馈编号（可用于用户追问时定位）。
  final String? feedbackId;

  /// 429 时服务端建议的等待秒数。
  final int? retryAfterSeconds;

  /// 服务端错误码（如 `INVALID_CATEGORY`），便于排查。
  final String? errorCode;

  /// HTTP 状态码（网络层失败时为 null）。
  final int? httpStatus;

  bool get isSuccess => status == FeedbackSubmitStatus.success;

  /// 是否值得让用户「等一下再试」。
  bool get isRetryableByUser =>
      status == FeedbackSubmitStatus.rateLimited ||
      status == FeedbackSubmitStatus.rateLimitedGlobal ||
      status == FeedbackSubmitStatus.serviceUnavailable ||
      status == FeedbackSubmitStatus.timeout ||
      status == FeedbackSubmitStatus.networkError;

  @override
  String toString() => 'FeedbackSubmitResult(${status.name}, '
      'id=$feedbackId, retry=$retryAfterSeconds, code=$errorCode, '
      'http=$httpStatus)';
}

/// 反馈接口客户端。
///
/// **只负责一次 HTTP 往返**，不做任何重试：任务书明确要求「不允许后台静默重复
/// 提交」「不要把未确认成功的请求直接当成失败后自动重发，以免生成重复反馈」。
/// 服务端当前也没有幂等键（Phase 3A §11 决策 4），所以客户端必须保守——
/// 一次用户点击 = 至多一次请求。
class FeedbackApiClient {
  FeedbackApiClient({
    http.Client? client,
    Uri? endpoint,
    Duration timeout = FeedbackConfig.requestTimeout,
  })  : _client = client ?? http.Client(),
        _ownsClient = client == null,
        _endpoint = endpoint ?? Uri.parse(FeedbackConfig.endpoint),
        _timeout = timeout;

  final http.Client _client;
  final bool _ownsClient;
  final Uri _endpoint;
  final Duration _timeout;

  static const _log = Log.feedback;

  /// 发送一条反馈。
  ///
  /// [payload] 由 `FeedbackRequestPayload.build()` 生成，保证 anonymous 请求里
  /// **物理上不存在** `install_id` 这个键。
  Future<FeedbackSubmitResult> submit(Map<String, Object?> payload) async {
    final body = jsonEncode(payload);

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
      _log.info('Feedback submit timed out');
      return const FeedbackSubmitResult(
        status: FeedbackSubmitStatus.timeout,
        errorCode: 'TIMEOUT',
      );
    } on Object catch (error) {
      // 不记录正文：日志里出现用户反馈内容属于隐私问题。
      _log.info(
        'Feedback submit network error',
        data: {'error': error.runtimeType.toString()},
      );
      return FeedbackSubmitResult(
        status: FeedbackSubmitStatus.networkError,
        errorCode: error.runtimeType.toString(),
      );
    }

    return parseResponse(response.statusCode, response.body);
  }

  /// 解析响应（独立成方法便于单测直接覆盖各种畸形输入）。
  FeedbackSubmitResult parseResponse(int statusCode, String body) {
    Map<String, Object?>? decoded;
    try {
      final raw = jsonDecode(body);
      if (raw is Map<String, Object?>) {
        decoded = raw;
      } else if (raw is Map) {
        decoded = raw.map((k, v) => MapEntry(k.toString(), v));
      }
    } on Object {
      decoded = null;
    }

    final errorCode = decoded?['error']?.toString();

    switch (statusCode) {
      case 200:
        // 只有拿到非空 feedback_id 才算真正成功。HTTP 200 但结构不对时
        // **不能**当成功——否则界面会清空表单，用户的内容就丢了。
        final id = decoded?['feedback_id'];
        if (decoded?['ok'] != true || id is! String || id.trim().isEmpty) {
          _log.warning('Invalid feedback acknowledgement');
          return const FeedbackSubmitResult(
            status: FeedbackSubmitStatus.invalidResponse,
            httpStatus: 200,
          );
        }
        return FeedbackSubmitResult.success(feedbackId: id);

      case 400:
        return FeedbackSubmitResult(
          status: FeedbackSubmitStatus.badRequest,
          errorCode: errorCode,
          httpStatus: 400,
        );

      case 413:
        return FeedbackSubmitResult(
          status: FeedbackSubmitStatus.tooLarge,
          errorCode: errorCode,
          httpStatus: 413,
        );

      case 429:
        final isGlobal = errorCode == 'RATE_LIMITED_GLOBAL';
        final retry = _parseInt(decoded?['retry_after_seconds']);
        return FeedbackSubmitResult(
          status: isGlobal
              ? FeedbackSubmitStatus.rateLimitedGlobal
              : FeedbackSubmitStatus.rateLimited,
          retryAfterSeconds: retry,
          errorCode: errorCode,
          httpStatus: 429,
        );

      case 503:
        return FeedbackSubmitResult(
          status: FeedbackSubmitStatus.serviceUnavailable,
          errorCode: errorCode,
          httpStatus: 503,
        );

      default:
        return FeedbackSubmitResult(
          status: FeedbackSubmitStatus.unexpected,
          errorCode: errorCode,
          httpStatus: statusCode,
        );
    }
  }

  /// 宽松解析整数：服务端理论上返回 int，但也兼容字符串与 double。
  static int? _parseInt(Object? raw) {
    if (raw is int) {
      return raw;
    }
    if (raw is num) {
      return raw.round();
    }
    if (raw is String) {
      return int.tryParse(raw.trim());
    }
    return null;
  }

  /// 释放内部创建的 HTTP 客户端。
  void dispose() {
    if (_ownsClient) {
      _client.close();
    }
  }
}
