import 'package:inkpaper/services/feedback/feedback_api_client.dart';
import 'package:inkpaper/services/feedback/feedback_config.dart';
import 'package:inkpaper/services/feedback/feedback_identity.dart';
import 'package:inkpaper/utils/logger.dart';

/// 表单校验结果。
class FeedbackValidation {
  const FeedbackValidation({required this.valid, this.message});

  const FeedbackValidation.ok() : this(valid: true);

  const FeedbackValidation.invalid(String this.message) : valid = false;

  final bool valid;
  final String? message;
}

/// 提交编排层：把「解析身份 → 构造请求 → 发送」串起来，并守住防重复提交。
///
/// 放在独立类里而不是写在 Widget 里，有三个理由：
/// 1. 防重复逻辑需要跨 widget 生命周期保持一致（用户快速进出页面也不该连发）；
/// 2. 可以在单测里直接验证「连点两次只发一次请求」，不用搭 widget 树；
/// 3. 界面层只负责展示，不承担任何隐私判断。
class FeedbackSubmitter {
  FeedbackSubmitter({
    required FeedbackApiClient apiClient,
    required FeedbackIdentityResolver identityResolver,
    DateTime Function()? clock,
  })  : _apiClient = apiClient,
        _identityResolver = identityResolver,
        _clock = clock ?? DateTime.now;

  final FeedbackApiClient _apiClient;
  final FeedbackIdentityResolver _identityResolver;
  final DateTime Function() _clock;

  static const _log = Log.feedback;

  /// 上一次提交的时间，用于防连点。null 表示还没提交过。
  DateTime? _lastSubmitAt;

  /// 是否有请求正在飞行中。
  bool _inFlight = false;

  /// 当前是否有请求正在处理（界面据此禁用按钮）。
  bool get isSubmitting => _inFlight;

  /// 校验表单内容。**只校验，不发请求**。
  ///
  /// 与服务端规则保持一致（Phase 3A §4.1），避免明知会被拒还发出去：
  /// - 正文 trim 后不能为空；
  /// - 正文不超过 2000 个码点（用 [String.runes]，与服务端 `char_length` 一致，
  ///   不能用 `String.length`——那是 UTF-16 码元数，emoji 会被算成 2 个）；
  /// - 正文不允许控制字符（保留 `\t\n\r`）；
  /// - 联系方式不超过 128 字符且不含任何控制字符（含换行）。
  static FeedbackValidation validate({
    required String content,
    required String contact,
  }) {
    final trimmed = content.trim();
    if (trimmed.isEmpty) {
      return const FeedbackValidation.invalid('请填写反馈内容');
    }

    final contentLength = trimmed.runes.length;
    if (contentLength > FeedbackConfig.maxContentLength) {
      return const FeedbackValidation.invalid(
        '反馈内容不能超过 ${FeedbackConfig.maxContentLength} 个字符',
      );
    }

    if (_hasForbiddenControlChar(trimmed, allowNewline: true)) {
      return const FeedbackValidation.invalid('反馈内容包含不支持的字符');
    }

    final trimmedContact = contact.trim();
    if (trimmedContact.isNotEmpty) {
      if (trimmedContact.runes.length > FeedbackConfig.maxContactLength) {
        return const FeedbackValidation.invalid(
          '联系方式不能超过 ${FeedbackConfig.maxContactLength} 个字符',
        );
      }
      // 联系方式是单行输入框，但粘贴可能带入换行——服务端会直接拒。
      if (_hasForbiddenControlChar(trimmedContact, allowNewline: false)) {
        return const FeedbackValidation.invalid('联系方式不能包含换行或特殊字符');
      }
    }

    return const FeedbackValidation.ok();
  }

  /// 是否检测到不允许的控制字符。
  ///
  /// 服务端拒绝 `\u0000`–`\u001F`，但保留 `\t\n\r`（正文）——联系方式则连这三个
  /// 也不允许。`\u007F`（DEL）服务端没拒，这里也不拒，保持一致。
  static bool _hasForbiddenControlChar(
    String text, {
    required bool allowNewline,
  }) {
    for (final rune in text.runes) {
      if (rune > 0x1F) {
        continue;
      }
      if (allowNewline && (rune == 0x09 || rune == 0x0A || rune == 0x0D)) {
        continue;
      }
      return true;
    }
    return false;
  }

  /// 提交一条反馈。
  ///
  /// **防重复提交的三层保护**（任务书 §5）：
  /// 1. [_inFlight]：请求未返回前，第二次调用直接返回 `null`，不发请求；
  /// 2. [_lastSubmitAt]：请求返回后的 [FeedbackConfig.duplicateGuardWindow] 内
  ///    再次调用也返回 `null`，覆盖「界面还没重建就被连点」的间隙；
  /// 3. **不做任何自动重试**：本类里没有重试循环，失败就是失败，把结果原样交给
  ///    界面，由用户决定是否再点一次。服务端没有幂等键，自动重发会产生重复反馈。
  ///
  /// 返回 null 表示「身份变动或重复提交，未发请求」。
  Future<FeedbackSubmitResult?> submit({
    required FeedbackCategory category,
    required String content,
    required String contact,
    required String? appVersion,
    bool Function(FeedbackIdentity)? acceptIdentity,
  }) async {
    if (_inFlight) {
      _log.debug('Submit ignored: request already in flight');
      return null;
    }
    final last = _lastSubmitAt;
    if (last != null &&
        _clock().difference(last) < FeedbackConfig.duplicateGuardWindow) {
      _log.debug('Submit ignored: within duplicate guard window');
      return null;
    }

    _inFlight = true;
    var sent = false;
    try {
      final identity = await _identityResolver.resolve();
      if (acceptIdentity != null && !acceptIdentity(identity)) {
        return null;
      }
      final payload = FeedbackRequestPayload.build(
        identity: identity,
        category: category,
        content: content.trim(),
        contact: contact.trim().isEmpty ? null : contact.trim(),
        appVersion: appVersion,
      );

      // 只记录身份模式与字段名，**绝不记录正文或联系方式**。
      _log.info(
        'Submitting feedback',
        data: {
          'identity_mode': identity.mode.wireName,
          'category': category.wireName,
          'has_contact': payload['contact'] != null,
          'content_length': content.trim().runes.length,
        },
      );

      sent = true;
      final result = await _apiClient.submit(payload);
      _log.info(
        'Feedback submit finished',
        data: {'status': result.status.name},
      );
      return result;
    } on Object catch (error) {
      // 兜底：任何意外都归为网络错误，不让异常冒到界面。
      _log.warning(
        'Feedback submit threw',
        data: {'error': error.runtimeType.toString()},
      );
      return const FeedbackSubmitResult(
        status: FeedbackSubmitStatus.networkError,
        errorCode: 'UNEXPECTED',
      );
    } finally {
      _inFlight = false;
      if (sent) {
        _lastSubmitAt = _clock();
      }
    }
  }

  /// 重置防连点窗口。
  ///
  /// 仅在「上一次提交明确成功、表单已清空」后调用：此时用户马上要写第二条反馈，
  /// 不该被 800ms 窗口挡住。失败场景**不调用**——那正是需要防重复的时候。
  void resetDuplicateGuard() {
    _lastSubmitAt = null;
  }
}
