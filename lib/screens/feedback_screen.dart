import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';
import 'package:inkpaper/config/app_config.dart';
import 'package:inkpaper/services/feedback/feedback_api_client.dart';
import 'package:inkpaper/services/feedback/feedback_config.dart';
import 'package:inkpaper/services/feedback/feedback_identity.dart';
import 'package:inkpaper/services/feedback/feedback_submitter.dart';
import 'package:inkpaper/utils/snackbar_utils.dart';
import 'package:inkpaper/widgets/settings_icons.dart';
import 'package:inkpaper/widgets/settings_kit.dart';

/// 意见反馈页（Phase 3B）。
///
/// 相对旧版的根本变化：旧版 `_submitFeedback()` 拼一条 `mailto:` 丢给邮件客户端，
/// 依赖用户自己配好邮件 App，实际转化极低。新版直接 POST 到 CloudBase 的
/// `/api/feedback`。
///
/// 本页只做三件事：收集输入、展示身份、把结果翻译成人话。所有网络与隐私判断都在
/// `lib/services/feedback/` 里，界面层不承担这些职责。
class FeedbackScreen extends StatefulWidget {
  const FeedbackScreen({
    super.key,
    this.submitterOverride,
    this.identityOverride,
  });

  /// 供测试注入替身。生产环境走默认构造（两者均为 null，由 initState 装配）。
  final FeedbackSubmitter? submitterOverride;
  final Future<FeedbackIdentity> Function()? identityOverride;

  @override
  State<FeedbackScreen> createState() => _FeedbackScreenState();
}

class _FeedbackScreenState extends State<FeedbackScreen> {
  final _contentController = TextEditingController();
  final _contactController = TextEditingController();

  FeedbackApiClient? _ownedClient;
  late final FeedbackSubmitter _submitter;
  late final Future<FeedbackIdentity> Function() _resolveIdentity;

  FeedbackCategory _category = FeedbackCategory.bug;
  FeedbackIdentity? _identity;
  bool _identityLoading = true;
  bool _submitting = false;

  /// 429 限流后，在这个时间点之前不允许再提交。
  DateTime? _rateLimitedUntil;

  /// 每秒刷新一次倒计时文案。
  Timer? _countdownTimer;

  @override
  void initState() {
    super.initState();

    if (widget.submitterOverride != null) {
      _submitter = widget.submitterOverride!;
    } else {
      final client = _ownedClient = FeedbackApiClient();
      _submitter = FeedbackSubmitter(
        apiClient: client,
        identityResolver: FeedbackIdentityResolver(),
      );
    }
    _resolveIdentity =
        widget.identityOverride ?? FeedbackIdentityResolver().resolve;

    _contentController.addListener(_onContentChanged);
    _loadIdentity();
  }

  @override
  void dispose() {
    _countdownTimer?.cancel();
    _ownedClient?.dispose();
    _contentController.removeListener(_onContentChanged);
    _contentController.dispose();
    _contactController.dispose();
    super.dispose();
  }

  void _onContentChanged() {
    // 只为了让字数统计与按钮可用状态跟着变。
    if (mounted) {
      setState(() {});
    }
  }

  /// 读取身份。**只读**——不触发授权、不生成 UUID。
  Future<void> _loadIdentity() async {
    try {
      final identity = await _resolveIdentity();
      if (!mounted) {
        return;
      }
      setState(() {
        _identity = identity;
        _identityLoading = false;
      });
    } on Object {
      if (!mounted) {
        return;
      }
      // 读身份失败不该阻止用户反馈：降级为匿名并继续。
      setState(() {
        _identity = const FeedbackIdentity.anonymous();
        _identityLoading = false;
      });
    }
  }

  // ---------------------------------------------------------------------------
  // 提交
  // ---------------------------------------------------------------------------

  Future<void> _submit() async {
    if (_identityLoading || _submitting || _isRateLimited) {
      return;
    }

    final content = _contentController.text;
    final contact = _contactController.text;

    final validation = FeedbackSubmitter.validate(
      content: content,
      contact: contact,
    );
    if (!validation.valid) {
      SnackBarUtils.showWarning(context, validation.message ?? '请检查输入内容');
      return;
    }

    setState(() => _submitting = true);

    final result = await _submitter.submit(
      acceptIdentity: (current) {
        if (!mounted) {
          return false;
        }
        if (current.mode == _identity?.mode &&
            current.installId == _identity?.installId) {
          return true;
        }
        setState(() => _identity = current);
        SnackBarUtils.showWarning(context, '反馈身份已变更，请核对后重新提交');
        return false;
      },
      category: _category,
      content: content,
      contact: contact,
      appVersion: AppConfig.appVersion,
    );

    if (!mounted) {
      return;
    }
    setState(() => _submitting = false);

    // null = 身份变化或重复提交，什么都没发，界面保持原样。
    if (result == null) {
      return;
    }

    if (result.isSuccess) {
      _handleSuccess(result);
    } else {
      _handleFailure(result);
    }
  }

  void _handleSuccess(FeedbackSubmitResult result) {
    // 成功才清空表单。失败路径绝不触碰输入内容。
    _contentController.clear();
    _contactController.clear();
    // 表单已清空，用户可以立刻写第二条，不该被 800ms 防连点窗口挡住。
    _submitter.resetDuplicateGuard();

    _showSuccessDialog(result.feedbackId);
  }

  void _handleFailure(FeedbackSubmitResult result) {
    // 限流：记下解禁时间，按钮进入倒计时。
    if (result.status == FeedbackSubmitStatus.rateLimited ||
        result.status == FeedbackSubmitStatus.rateLimitedGlobal) {
      final seconds = result.retryAfterSeconds ?? 60;
      setState(() {
        _rateLimitedUntil = DateTime.now().add(Duration(seconds: seconds));
      });
      _startCountdown();
      SnackBarUtils.showWarning(
        context,
        '提交太频繁了，请 ${_formatDuration(seconds)} 后再试',
      );
      return;
    }

    SnackBarUtils.showError(context, _messageFor(result));
  }

  void _startCountdown() {
    _countdownTimer?.cancel();
    _countdownTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted) {
        timer.cancel();
        return;
      }
      if (!_isRateLimited) {
        timer.cancel();
      }
      setState(() {});
    });
  }

  /// 把失败结果翻译成用户能理解的话。
  String _messageFor(FeedbackSubmitResult result) {
    switch (result.status) {
      case FeedbackSubmitStatus.success:
        return '提交成功';
      case FeedbackSubmitStatus.invalidResponse:
        return '无法确认是否已收到反馈，内容已保留，请勿重复提交';
      case FeedbackSubmitStatus.rateLimited:
      case FeedbackSubmitStatus.rateLimitedGlobal:
        return '提交太频繁了，请稍后再试';
      case FeedbackSubmitStatus.badRequest:
        return '内容不符合要求，请检查后重试';
      case FeedbackSubmitStatus.tooLarge:
        return '反馈内容过长，请精简后再试';
      case FeedbackSubmitStatus.serviceUnavailable:
        return '服务暂时不可用，请稍后再试';
      case FeedbackSubmitStatus.timeout:
        return '请求超时，无法确认是否已收到反馈，内容已保留';
      case FeedbackSubmitStatus.networkError:
        return '网络异常，无法确认是否已收到反馈，内容已保留';
      case FeedbackSubmitStatus.unexpected:
        return '提交失败，请稍后重试';
    }
  }

  bool get _isRateLimited {
    final until = _rateLimitedUntil;
    return until != null && DateTime.now().isBefore(until);
  }

  int get _remainingRateLimitSeconds {
    final until = _rateLimitedUntil;
    if (until == null) {
      return 0;
    }
    final diff = until.difference(DateTime.now()).inSeconds;
    return diff < 0 ? 0 : diff;
  }

  static String _formatDuration(int seconds) {
    if (seconds < 60) {
      return '$seconds 秒';
    }
    final minutes = (seconds / 60).ceil();
    return '$minutes 分钟';
  }

  void _showSuccessDialog(String? feedbackId) {
    final colors = Theme.of(context).colorScheme;
    final accent = SettingsPalette.accent(context);
    final secondary = colors.onSurface.withValues(alpha: 0.62);
    final tertiary = colors.onSurface.withValues(alpha: 0.42);

    showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        backgroundColor: colors.surface,
        surfaceTintColor: Colors.transparent,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.all(Radius.circular(16)),
        ),
        title: Row(
          children: [
            SettingsIcon(
              SettingsGlyph.checkCircle,
              color: accent,
              size: 22,
            ),
            const SizedBox(width: 8),
            const Text('反馈已收到', style: TextStyle(fontSize: 17)),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '感谢你的反馈，我们会认真阅读。',
              style: TextStyle(
                fontSize: 14,
                height: 1.6,
                color: secondary,
              ),
            ),
            if (feedbackId != null) ...[
              const SizedBox(height: 12),
              Text(
                '编号：${feedbackId.substring(0, feedbackId.length > 8 ? 8 : feedbackId.length)}…',
                style: TextStyle(
                  fontSize: 12,
                  color: tertiary,
                ),
              ),
            ],
          ],
        ),
        actions: [
          TextButton(
            onPressed: () {
              Navigator.of(dialogContext).pop();
              // 提交完成后回到上一页，避免用户对着空表单再点一次。
              // 用 `canPop()` 先判断：本页也可能作为首屏被直接打开（例如测试
              // 环境、或将来嵌入别的导航容器），那种情况下没有可返回的栈，
              // 直接 pop 会抛异常。
              if (!mounted) {
                return;
              }
              final router = GoRouter.maybeOf(context);
              if (router != null && router.canPop()) {
                context.pop();
              }
            },
            child: const Text('好的'),
          ),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // 界面
  // ---------------------------------------------------------------------------

  void _close() {
    // 与成功弹窗同理：没有可返回的栈时用 Navigator 兜底。
    final router = GoRouter.maybeOf(context);
    if (router != null && router.canPop()) {
      context.pop();
    } else {
      Navigator.of(context).maybePop();
    }
  }

  @override
  Widget build(BuildContext context) {
    final keyboardInset = MediaQuery.viewInsetsOf(context).bottom;
    final availableHeight = MediaQuery.sizeOf(context).height -
        MediaQuery.paddingOf(context).top -
        keyboardInset;
    final scrollSubmit = keyboardInset > 0 && availableHeight < 260;
    final submitButton = _buildSubmitButton(context);

    return SettingsScaffold(
      title: '意见反馈',
      showBack: false,
      actions: [
        IconButton(
          tooltip: '关闭',
          onPressed: _close,
          icon: SettingsIcon(
            SettingsGlyph.close,
            size: 21,
            color: SettingsPalette.icon(context),
          ),
        ),
      ],
      // 键盘上方高度有限时，把剩余空间留给可滚动的表单。
      bottomBar: scrollSubmit
          ? null
          : Padding(
              padding: EdgeInsets.only(bottom: keyboardInset),
              child: submitButton,
            ),
      children: [
        _buildIdentity(context),
        _buildCategorySection(context),
        _buildContentSection(context),
        _buildContactSection(context),
        _buildPrivacyNote(),
        if (scrollSubmit) submitButton,
      ],
    );
  }

  Widget _buildIdentity(BuildContext context) {
    final identity = _identity;

    final String title;
    final String body;
    final SettingsGlyph glyph;
    if (_identityLoading) {
      title = '正在确认身份…';
      body = '';
      glyph = SettingsGlyph.clock;
    } else if (identity != null && identity.isParticipant) {
      title = '参与者身份';
      body = identity.description;
      glyph = SettingsGlyph.shield;
    } else {
      title = '匿名身份';
      body = identity?.description ?? '当前为匿名身份：反馈不附带任何安装标识，也不与统计系统关联。';
      glyph = SettingsGlyph.eyeOff;
    }

    return SettingsSection(
      children: [
        SettingsRow(
          glyph: glyph,
          title: title,
          subtitle: body.isEmpty ? null : body,
          showChevron: false,
        ),
      ],
    );
  }

  SettingsGlyph _categoryGlyph(FeedbackCategory category) {
    switch (category) {
      case FeedbackCategory.bug:
        return SettingsGlyph.warning;
      case FeedbackCategory.suggestion:
        return SettingsGlyph.sparkle;
      case FeedbackCategory.question:
        return SettingsGlyph.help;
      case FeedbackCategory.other:
        return SettingsGlyph.info;
    }
  }

  Widget _buildCategorySection(BuildContext context) {
    final accent = SettingsPalette.accent(context);
    return SettingsSection(
      title: '反馈类型',
      children: [
        for (final category in FeedbackCategory.values)
          SettingsRow(
            glyph: _categoryGlyph(category),
            title: category.label,
            enabled: !_submitting,
            showChevron: false,
            trailing: _category == category
                ? SettingsIcon(
                    SettingsGlyph.check,
                    size: 18,
                    color: accent,
                  )
                : null,
            onTap:
                _submitting ? null : () => setState(() => _category = category),
          ),
      ],
    );
  }

  Widget _buildContentSection(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final length = _contentController.text.runes.length;
    final overLimit = length > FeedbackConfig.maxContentLength;
    final borderColor = colors.onSurface.withValues(alpha: 0.12);
    final accent = SettingsPalette.accent(context);

    OutlineInputBorder border(Color color, [double width = 1]) =>
        OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: BorderSide(color: color, width: width),
        );

    return Padding(
      padding: const EdgeInsets.only(top: 14, bottom: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(2, 0, 2, 7),
            child: Row(
              children: [
                Expanded(
                  child: ExcludeSemantics(
                    child: Text(
                      '反馈内容',
                      style: TextStyle(
                        fontSize: 12,
                        letterSpacing: 0.2,
                        color: SettingsPalette.subtitle(context),
                      ),
                    ),
                  ),
                ),
                Text(
                  '$length/${FeedbackConfig.maxContentLength}',
                  style: TextStyle(
                    fontSize: 12,
                    color: overLimit
                        ? colors.error
                        : colors.onSurface.withValues(alpha: 0.42),
                  ),
                ),
              ],
            ),
          ),
          // SettingsField 只支持单行输入；反馈正文需要多行，这里按同一套纸本
          // 字段样式手写，边框 / 填充 / 字号与 SettingsField 保持一致。
          Semantics(
            container: true,
            label: '反馈内容',
            child: TextField(
              controller: _contentController,
              enabled: !_submitting,
              maxLines: 8,
              minLines: 6,
              // 不设 maxLength：让用户能继续输入并看到超限计数，而不是被硬截断。
              // 超限时提交按钮不可用，并在下方给出提示。
              textInputAction: TextInputAction.newline,
              style: TextStyle(
                fontSize: 14.5,
                height: 1.6,
                color: colors.onSurface,
              ),
              decoration: InputDecoration(
                hintText: '请描述你遇到的问题或建议…',
                hintStyle: TextStyle(
                  fontSize: 14,
                  color: colors.onSurface.withValues(alpha: 0.35),
                ),
                filled: true,
                fillColor: colors.onSurface.withValues(alpha: 0.022),
                border: border(borderColor),
                enabledBorder: border(borderColor),
                disabledBorder: border(borderColor),
                focusedBorder: border(accent, 1.2),
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 13,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// 联系方式必须是单行。SettingsField 不透传 inputFormatters，所以在这里把
  /// 输入值过一遍 [SingleLineFormatter]，保持「换行与制表符变成空格」的行为。
  void _onContactChanged(String value) {
    final sanitized = const SingleLineFormatter().formatEditUpdate(
      TextEditingValue.empty,
      TextEditingValue(
        text: value,
        selection: TextSelection.collapsed(offset: value.length),
      ),
    );
    if (sanitized.text != value) {
      _contactController.value = sanitized;
    }
  }

  Widget _buildContactSection(BuildContext context) {
    return SettingsField(
      label: '联系方式（选填）',
      controller: _contactController,
      enabled: !_submitting,
      // 输入框层面就挡掉换行，避免用户粘贴多行内容后被服务端拒。
      keyboardType: TextInputType.emailAddress,
      textInputAction: TextInputAction.done,
      hint: '邮箱或其他联系方式，方便我们回复你',
      onChanged: _onContactChanged,
    );
  }

  Widget _buildPrivacyNote() {
    return const SettingsInfo(
      '将发送反馈类型、正文、你填写的联系方式、应用版本和 Android 平台信息。不会自动附带笔记、图片或日志。'
      '提交反馈不需要参与用户体验计划，也不会改变你的统计设置。',
    );
  }

  Widget _buildSubmitButton(BuildContext context) {
    final length = _contentController.text.runes.length;
    final overLimit = length > FeedbackConfig.maxContentLength;
    final rateLimited = _isRateLimited;

    final String label;
    if (_submitting) {
      label = '提交中…';
    } else if (rateLimited) {
      label = '请等待 $_remainingRateLimitSeconds 秒';
    } else {
      label = '提交反馈';
    }

    final enabled =
        !_identityLoading && !_submitting && !overLimit && !rateLimited;

    return SettingsPrimaryButton(
      label: label,
      glyph: SettingsGlyph.arrowUp,
      busy: _submitting,
      onPressed: enabled ? _submit : null,
    );
  }
}

/// 把换行与制表符过滤掉，保证联系方式是单行。
class SingleLineFormatter extends TextInputFormatter {
  const SingleLineFormatter();

  @override
  TextEditingValue formatEditUpdate(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) {
    final sanitized = newValue.text.replaceAll(RegExp(r'[\r\n\t]'), ' ');
    if (sanitized == newValue.text) {
      return newValue;
    }
    return newValue.copyWith(
      text: sanitized,
      selection: TextSelection.collapsed(offset: sanitized.length),
    );
  }
}
