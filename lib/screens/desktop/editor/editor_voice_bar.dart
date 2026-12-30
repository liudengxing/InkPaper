/// WP-13 编辑区语音速记浮条（纸本轻量浮层）。
///
/// 对外接口：
/// - [EditorVoiceBar]：纯参数 / 回调注入的浮条组件，不依赖全局 Provider 或
///   服务单例；状态、时长、预览文本、电平全部由宿主从 [DesktopSpeechService]
///   取值后传入，Widget 测试可直接构造。
/// - 状态映射：录音中显示波形 + `mm:ss` 时长 + partial 预览，提供「完成 /
///   取消」；定稿后提供「插入光标」；不可用 / 错误态显示中文提示与「关闭」，
///   模型缺失时可引导前往下载模型。
///
/// 审美口径：`elevatedSurface` + 1px `hairline` + 轻投影 + 12px 圆角；
/// 线框图标走 [SettingsGlyph]；可点元素 `MouseRegion.click` + hover +
/// Tooltip / Semantics；不使用 `Icons.*` 与 SnackBar。
library;

import 'package:flutter/material.dart';
import 'package:inkpaper/platform/desktop_speech_service.dart';
import 'package:inkpaper/screens/desktop/desktop_liquid_glass.dart';
import 'package:inkpaper/screens/desktop/desktop_style.dart';
import 'package:inkpaper/widgets/settings_icons.dart';

/// 语音浮条展示状态（由服务状态 + 可用性推导）。
enum _VoiceBarKind {
  /// 录音 / 收尾中：波形 + 时长 + 预览。
  active,

  /// 定稿完成：展示全文，提供插入光标。
  done,

  /// 不可用 / 错误：提示文案 + 关闭。
  unavailable,
}

/// 语音速记纸本浮条。
class EditorVoiceBar extends StatelessWidget {
  const EditorVoiceBar({
    required this.state,
    required this.elapsed,
    required this.partialText,
    required this.finalText,
    required this.amplitude,
    this.availability,
    this.errorMessage,
    this.onStop,
    this.onInsert,
    this.onCancel,
    this.onClose,
    this.onRequestOpenModelSettings,
    this.width = 380,
    super.key,
  });

  /// 服务会话状态（idle / preparing / recording / transcribing / completed / error）。
  final DesktopSpeechState state;

  /// 本次会话已采集时长。
  final Duration elapsed;

  /// 当前未定稿预览文本（实时 partial）。
  final String partialText;

  /// 已确认定稿文本。
  final String finalText;

  /// 当前音频电平（0~1），驱动波形高度。
  final double amplitude;

  /// 不可用原因；null 表示当前按正常会话展示。
  final DesktopSpeechAvailability? availability;

  /// 自定义错误文案（覆盖默认可用性文案）。
  final String? errorMessage;

  /// 录音中：完成并停止采集（取最终文本）。
  final VoidCallback? onStop;

  /// 定稿后：把文本插入编辑器光标处。
  final ValueChanged<String>? onInsert;

  /// 取消本次会话（丢弃文本）。
  final VoidCallback? onCancel;

  /// 关闭浮条（错误 / 不可用态）。
  final VoidCallback? onClose;

  /// 模型缺失：引导前往模型下载 / 设置。
  final VoidCallback? onRequestOpenModelSettings;

  /// 浮条克制宽度（窄宽不溢出）。
  final double width;

  bool get _isUnavailable =>
      availability != null &&
      availability != DesktopSpeechAvailability.available;

  _VoiceBarKind get _kind {
    if (_isUnavailable || state == DesktopSpeechState.error) {
      return _VoiceBarKind.unavailable;
    }
    if (state == DesktopSpeechState.completed) {
      return _VoiceBarKind.done;
    }
    return _VoiceBarKind.active;
  }

  String get _previewText {
    if (state == DesktopSpeechState.completed) {
      return finalText;
    }
    final partial = partialText.trim();
    return partial.isNotEmpty ? partial : finalText;
  }

  String _availabilityMessage(BuildContext context) {
    if (errorMessage != null && errorMessage!.isNotEmpty) {
      return errorMessage!;
    }
    return switch (availability) {
      DesktopSpeechAvailability.unsupportedPlatform => '当前平台不支持离线语音输入',
      DesktopSpeechAvailability.microphoneUnavailable => '未检测到可用麦克风',
      DesktopSpeechAvailability.permissionDenied => '麦克风权限被拒绝，请在系统设置中开启',
      DesktopSpeechAvailability.modelMissing => '尚未下载离线语音模型',
      DesktopSpeechAvailability.available => '',
      null => '',
    };
  }

  @override
  Widget build(BuildContext context) {
    final kind = _kind;
    final scheme = Theme.of(context).colorScheme;
    final isGlass = DesktopTokens.isLiquidGlass(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final content = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        _buildTopRow(context, kind),
        if (_previewText.trim().isNotEmpty) ...<Widget>[
          const SizedBox(height: 8),
          _buildPreview(context),
        ],
        const SizedBox(height: 8),
        _buildActions(context, kind),
      ],
    );

    if (isGlass) {
      return ConstrainedBox(
        constraints: BoxConstraints(maxWidth: width),
        child: LiquidGlassSurface(
          borderRadius: 16,
          tintColor: isDark ? const Color(0xC4181E27) : const Color(0xCCFFFFFF),
          shadows: isDark
              ? DesktopDarkLiquidGlassTokens.floatingPillShadow
              : DesktopLiquidGlassTokens.floatingPillShadow,
          padding: const EdgeInsets.fromLTRB(14, 11, 14, 11),
          child: Material(
            type: MaterialType.transparency,
            child: content,
          ),
        ),
      );
    }

    return Container(
      constraints: BoxConstraints(maxWidth: width),
      decoration: BoxDecoration(
        color: DesktopTokens.elevatedSurface(context),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: DesktopTokens.hairline(context)),
        boxShadow: <BoxShadow>[
          BoxShadow(
            color: scheme.onSurface.withValues(alpha: 0.10),
            blurRadius: 20,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      child: content,
    );
  }

  Widget _buildTopRow(BuildContext context, _VoiceBarKind kind) {
    switch (kind) {
      case _VoiceBarKind.unavailable:
        return Row(
          children: <Widget>[
            Expanded(
              child: Text(
                _availabilityMessage(context),
                style: DesktopText.meta(context).copyWith(
                  color: DesktopTokens.muted(context),
                ),
              ),
            ),
          ],
        );
      case _VoiceBarKind.done:
        return Row(
          children: <Widget>[
            SettingsIcon(
              SettingsGlyph.checkCircle,
              size: 16,
              color: DesktopTokens.accent(context),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                '转写完成',
                style: DesktopText.meta(context).copyWith(
                  fontWeight: FontWeight.w600,
                  color: Theme.of(context).colorScheme.onSurface,
                ),
              ),
            ),
            _ElapsedText(elapsed: elapsed),
          ],
        );
      case _VoiceBarKind.active:
        final loading = state == DesktopSpeechState.preparing;
        return Row(
          children: <Widget>[
            Expanded(
              child: loading
                  ? Text(
                      '正在加载模型…',
                      style: DesktopText.meta(context).copyWith(
                        color: DesktopTokens.muted(context),
                      ),
                    )
                  : _Waveform(amplitude: amplitude),
            ),
            const SizedBox(width: 8),
            _ElapsedText(elapsed: elapsed),
          ],
        );
    }
  }

  Widget _buildPreview(BuildContext context) {
    return Text(
      _previewText,
      style: DesktopText.body(context),
      maxLines: 3,
      overflow: TextOverflow.ellipsis,
    );
  }

  Widget _buildActions(BuildContext context, _VoiceBarKind kind) {
    switch (kind) {
      case _VoiceBarKind.unavailable:
        return Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: <Widget>[
            if (availability == DesktopSpeechAvailability.modelMissing &&
                onRequestOpenModelSettings != null) ...<Widget>[
              _BarTextButton(
                label: '下载模型',
                tooltip: '前往语音模型下载',
                onTap: onRequestOpenModelSettings,
              ),
              const SizedBox(width: 4),
            ],
            _BarIconButton(
              tooltip: '关闭',
              glyph: SettingsGlyph.close,
              onTap: onClose,
            ),
          ],
        );
      case _VoiceBarKind.done:
        return Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: <Widget>[
            _BarTextButton(
              label: '插入',
              tooltip: '把转写文本插入光标处',
              onTap: () => onInsert?.call(finalText),
            ),
            const SizedBox(width: 4),
            _BarIconButton(
              tooltip: '关闭',
              glyph: SettingsGlyph.close,
              onTap: onClose,
            ),
          ],
        );
      case _VoiceBarKind.active:
        final loading = state == DesktopSpeechState.preparing;
        return Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: <Widget>[
            if (!loading) ...<Widget>[
              _BarTextButton(
                label: '取消',
                tooltip: '取消本次语音输入',
                onTap: onCancel,
              ),
              const SizedBox(width: 4),
              _BarIconButton(
                tooltip: '完成并停止',
                glyph: SettingsGlyph.check,
                onTap: onStop,
              ),
            ] else
              _BarIconButton(
                tooltip: '取消',
                glyph: SettingsGlyph.close,
                onTap: onCancel,
              ),
          ],
        );
    }
  }
}

/// `mm:ss` 等宽数字时长。
class _ElapsedText extends StatelessWidget {
  const _ElapsedText({required this.elapsed});

  final Duration elapsed;

  @override
  Widget build(BuildContext context) {
    final minutes = elapsed.inMinutes;
    final seconds = elapsed.inSeconds % 60;
    final text =
        '${minutes.toString().padLeft(2, '0')}:${seconds.toString().padLeft(2, '0')}';
    return Text(
      text,
      style: DesktopText.rowMeta(context).copyWith(
        fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
      ),
    );
  }
}

/// 克制线框波形：固定条数，高度由电平与确定性伪随机系数决定，无状态动画。
class _Waveform extends StatelessWidget {
  const _Waveform({required this.amplitude});

  final double amplitude;

  @override
  Widget build(BuildContext context) {
    return CustomPaint(
      key: const Key('editor-voice-waveform'),
      size: const Size(120, 28),
      painter: _WaveformPainter(
        amplitude: amplitude.clamp(0, 1),
        color: DesktopTokens.accent(context),
      ),
    );
  }
}

class _WaveformPainter extends CustomPainter {
  _WaveformPainter({required this.amplitude, required this.color});

  final double amplitude;
  final Color color;

  static const int _barCount = 20;
  static const double _barGap = 6;
  static const double _barWidth = 3;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color.withValues(alpha: 0.85)
      ..style = PaintingStyle.fill;
    final centerY = size.height / 2;
    final active = amplitude > 0.02;
    for (var i = 0; i < _barCount; i++) {
      final seed = ((i * 37) % 100) / 100;
      final height = active ? 5 + amplitude * (18 * (0.35 + 0.65 * seed)) : 5.0;
      final x = 4 + i * _barGap;
      final rect = RRect.fromRectAndRadius(
        Rect.fromLTWH(x, centerY - height / 2, _barWidth, height),
        const Radius.circular(_barWidth / 2),
      );
      canvas.drawRRect(rect, paint);
    }
  }

  @override
  bool shouldRepaint(_WaveformPainter oldDelegate) =>
      oldDelegate.amplitude != amplitude || oldDelegate.color != color;
}

/// 浮条内的线框图标按钮：点击光标 + 悬停反馈 + tooltip / Semantics。
class _BarIconButton extends StatelessWidget {
  const _BarIconButton({
    required this.tooltip,
    required this.glyph,
    required this.onTap,
  });

  final String tooltip;
  final SettingsGlyph glyph;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      waitDuration: const Duration(milliseconds: 450),
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: Semantics(
          button: true,
          label: tooltip,
          child: Material(
            color: Colors.transparent,
            borderRadius: BorderRadius.circular(6),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: onTap,
              hoverColor: DesktopTokens.hover(context),
              borderRadius: BorderRadius.circular(6),
              child: SizedBox(
                width: 30,
                height: 28,
                child: Center(
                  child: SettingsIcon(
                    glyph,
                    size: 16,
                    color: DesktopTokens.icon(context),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 浮条内的文字动作按钮。
class _BarTextButton extends StatelessWidget {
  const _BarTextButton({
    required this.label,
    required this.tooltip,
    required this.onTap,
  });

  final String label;
  final String tooltip;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      waitDuration: const Duration(milliseconds: 450),
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: Semantics(
          button: true,
          label: tooltip,
          child: Material(
            color: Colors.transparent,
            borderRadius: BorderRadius.circular(6),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: onTap,
              hoverColor: DesktopTokens.hover(context),
              borderRadius: BorderRadius.circular(6),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                child: Text(
                  label,
                  style: DesktopText.meta(context).copyWith(
                    fontWeight: FontWeight.w500,
                    color: DesktopTokens.accent(context),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
