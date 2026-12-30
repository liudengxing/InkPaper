/// WP-07 `Ctrl+J` 行内 AI 写作条。
///
/// 对外接口：
/// - [InlineAiAction]：AI 动作（润色 / 总结 / 扩写 / 提取待办）；[InlineAiAction.continueWrite]
///   仅供斜杠菜单「AI 续写」入口复用。
/// - [InlineAiRequest]：AI 调用抽象回调，由主控把真实 `lib/services/ai_*` 服务适配进来；
///   组件自身不依赖全局单例 / Provider，Widget 测试可注入 fake。
/// - [InlineAiState]：面板状态机 idle → loading → result / error。
/// - [EditorInlineAiBar]：浮层组件，结果态提供 替换 / 插入下方 / 丢弃；
///   [EditorInlineAiBar.continueWrite] 为 true 时结果仅保留 插入下方 / 丢弃。
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:inkpaper/screens/desktop/desktop_liquid_glass.dart';
import 'package:inkpaper/screens/desktop/desktop_style.dart';
import 'package:inkpaper/widgets/settings_icons.dart';

/// 行内 AI 动作。
enum InlineAiAction {
  /// 润色：改善表达与措辞。
  polish,

  /// 总结：提炼要点。
  summarize,

  /// 扩写：补充内容细节。
  expand,

  /// 提取待办：从文本中抽出待办事项。
  extractTodos,

  /// AI 续写：斜杠菜单入口复用，基于当前正文继续生成。
  continueWrite,
}

/// AI 调用抽象：返回生成文本；失败抛异常，由面板进入错误态。
///
/// [context] 可选，供主控适配真实服务时读取主题 / 路由；组件不强制使用。
typedef InlineAiRequest = Future<String> Function(
  InlineAiAction action,
  String selectedText, {
  BuildContext? context,
});

/// 面板状态机。
enum InlineAiState {
  /// 待选择动作。
  idle,

  /// 正在调用 AI（克制骨架占位，不转圈）。
  loading,

  /// 已拿到生成结果。
  result,

  /// 调用失败，可重试 / 关闭。
  error,
}

extension InlineAiActionMeta on InlineAiAction {
  String get label => switch (this) {
        InlineAiAction.polish => '润色',
        InlineAiAction.summarize => '总结',
        InlineAiAction.expand => '扩写',
        InlineAiAction.extractTodos => '提取待办',
        InlineAiAction.continueWrite => 'AI 续写',
      };

  String get hint => switch (this) {
        InlineAiAction.polish => '改善表达与措辞',
        InlineAiAction.summarize => '提炼要点',
        InlineAiAction.expand => '补充内容细节',
        InlineAiAction.extractTodos => '抽出待办事项',
        InlineAiAction.continueWrite => '基于当前正文继续生成',
      };

  SettingsGlyph get glyph => switch (this) {
        InlineAiAction.polish => SettingsGlyph.editNote,
        InlineAiAction.summarize => SettingsGlyph.list,
        InlineAiAction.expand => SettingsGlyph.plus,
        InlineAiAction.extractTodos => SettingsGlyph.checklist,
        InlineAiAction.continueWrite => SettingsGlyph.sparkle,
      };
}

/// 行内 AI 写作条浮层。
class EditorInlineAiBar extends StatefulWidget {
  const EditorInlineAiBar({
    required this.selectedText,
    required this.onReplace,
    required this.onInsertBelow,
    required this.onDiscard,
    required this.onClose,
    required this.aiRequest,
    this.continueWrite = false,
    this.width = 360,
    super.key,
  });

  /// 当前编辑器选中的原文（续写入口可为空串）。
  final String selectedText;

  /// 结果态：用生成结果替换原选区。
  final ValueChanged<String> onReplace;

  /// 结果态：把生成结果插到原文下方。
  final ValueChanged<String> onInsertBelow;

  /// 结果态：丢弃当前结果（Esc 同义）。
  final VoidCallback onDiscard;

  /// 关闭面板（无结果 / 错误态的 Esc）。
  final VoidCallback onClose;

  /// AI 调用回调（注入真实服务或测试 fake）。
  final InlineAiRequest aiRequest;

  /// 续写模式：不展示四动作，结果仅 插入下方 / 丢弃。
  final bool continueWrite;

  /// 浮层宽度（320~420）。
  final double width;

  @override
  State<EditorInlineAiBar> createState() => _EditorInlineAiBarState();
}

class _EditorInlineAiBarState extends State<EditorInlineAiBar> {
  final FocusNode _focusNode = FocusNode();

  InlineAiState _state = InlineAiState.idle;
  InlineAiAction? _activeAction;
  String? _result;
  String? _error;
  int _requestSeq = 0;

  @override
  void didUpdateWidget(covariant EditorInlineAiBar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.selectedText != oldWidget.selectedText ||
        widget.continueWrite != oldWidget.continueWrite) {
      _requestSeq++;
      _state = InlineAiState.idle;
      _activeAction = null;
      _result = null;
      _error = null;
    }
  }

  @override
  void dispose() {
    _requestSeq++;
    _focusNode.dispose();
    super.dispose();
  }

  Future<void> _run(InlineAiAction action) async {
    if (_state == InlineAiState.loading) {
      return;
    }
    final seq = ++_requestSeq;
    setState(() {
      _state = InlineAiState.loading;
      _activeAction = action;
      _error = null;
      _result = null;
    });
    try {
      final result = await widget.aiRequest(
        action,
        widget.selectedText,
        context: context,
      );
      if (!mounted || seq != _requestSeq) {
        return;
      }
      if (result.trim().isEmpty) {
        setState(() {
          _state = InlineAiState.error;
          _error = 'AI 未返回有效内容，请重试';
        });
        return;
      }
      setState(() {
        _result = result.trim();
        _state = InlineAiState.result;
      });
    } on Object catch (error) {
      if (!mounted || seq != _requestSeq) {
        return;
      }
      setState(() {
        _state = InlineAiState.error;
        _error = '生成失败：$error';
      });
    }
  }

  void _retry() {
    final action = _activeAction;
    if (action != null) {
      unawaited(_run(action));
    }
  }

  KeyEventResult _handleKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    if (event.logicalKey == LogicalKeyboardKey.escape) {
      if (_state == InlineAiState.result) {
        widget.onDiscard();
      } else {
        widget.onClose();
      }
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final surface = DesktopTokens.elevatedSurface(context);
    final hairline = DesktopTokens.hairline(context);
    final isGlass = DesktopTokens.isLiquidGlass(context);
    final shadow =
        Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.12);
    final content = Padding(
      padding: const EdgeInsets.all(12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _Header(
            onClose: widget.onClose,
            title: widget.continueWrite ? 'AI 续写' : 'AI 写作',
          ),
          const SizedBox(height: 10),
          switch (_state) {
            InlineAiState.idle => _buildIdle(),
            InlineAiState.loading => _buildLoading(),
            InlineAiState.result => _buildResult(),
            InlineAiState.error => _buildError(),
          },
        ],
      ),
    );
    return Focus(
      autofocus: true,
      focusNode: _focusNode,
      onKeyEvent: _handleKey,
      child: Material(
        color: Colors.transparent,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            minWidth: widget.width,
            maxWidth: widget.width,
            maxHeight: 320,
          ),
          child: isGlass
              ? LiquidGlassSurface(
                  borderRadius: DesktopLiquidGlassTokens.menuRadius,
                  enableBevelLensing: true,
                  tintColor: DesktopTokens.elevatedSurface(context),
                  shadows: DesktopTokens.elevatedShadow(context),
                  child: content,
                )
              : DecoratedBox(
                  decoration: BoxDecoration(
                    color: surface,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: hairline),
                    boxShadow: <BoxShadow>[
                      BoxShadow(
                        color: shadow,
                        blurRadius: 18,
                        offset: const Offset(0, 6),
                      ),
                    ],
                  ),
                  child: content,
                ),
        ),
      ),
    );
  }

  Widget _buildIdle() {
    final actions = widget.continueWrite
        ? const <InlineAiAction>[InlineAiAction.continueWrite]
        : const <InlineAiAction>[
            InlineAiAction.polish,
            InlineAiAction.summarize,
            InlineAiAction.expand,
            InlineAiAction.extractTodos,
          ];
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: <Widget>[
        for (final action in actions)
          _ActionChip(
            action: action,
            onTap: () => unawaited(_run(action)),
          ),
      ],
    );
  }

  Widget _buildLoading() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text('AI 生成中…', style: DesktopText.meta(context)),
        const SizedBox(height: 10),
        const _SkeletonBar(alpha: 0.12, width: double.infinity),
        const SizedBox(height: 8),
        const _SkeletonBar(alpha: 0.09, width: 220),
        const SizedBox(height: 8),
        const _SkeletonBar(alpha: 0.07, width: 160),
      ],
    );
  }

  Widget _buildResult() {
    final result = _result ?? '';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 120),
          child: SingleChildScrollView(
            child: SelectableText(
              result,
              style: DesktopText.body(context),
            ),
          ),
        ),
        const SizedBox(height: 10),
        Row(
          children: <Widget>[
            if (!widget.continueWrite)
              Expanded(
                child: _BarButton(
                  label: '替换',
                  primary: true,
                  onTap: () => widget.onReplace(result),
                ),
              ),
            if (!widget.continueWrite) const SizedBox(width: 8),
            Expanded(
              child: _BarButton(
                label: '插入下方',
                onTap: () => widget.onInsertBelow(result),
              ),
            ),
            const SizedBox(width: 8),
            _BarButton(
              label: '丢弃',
              onTap: widget.onDiscard,
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildError() {
    final danger = DesktopTokens.danger(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 120),
          child: SingleChildScrollView(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                SettingsIcon(SettingsGlyph.warning, size: 15, color: danger),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    _error ?? '生成失败，请重试',
                    style: DesktopText.meta(context).copyWith(color: danger),
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 10),
        Row(
          children: <Widget>[
            Expanded(
              child: _BarButton(
                label: '重试',
                primary: true,
                onTap: _retry,
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: _BarButton(
                label: '关闭',
                onTap: widget.onClose,
              ),
            ),
          ],
        ),
      ],
    );
  }
}

class _Header extends StatelessWidget {
  const _Header({required this.title, required this.onClose});

  final String title;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: <Widget>[
        Expanded(
          child: Text(title, style: DesktopText.sectionLabel(context)),
        ),
        Tooltip(
          message: '关闭 (Esc)',
          waitDuration: const Duration(milliseconds: 450),
          child: Semantics(
            button: true,
            label: '关闭',
            child: Material(
              color: Colors.transparent,
              borderRadius: BorderRadius.circular(6),
              child: InkWell(
                onTap: onClose,
                hoverColor: DesktopTokens.hover(context),
                borderRadius: BorderRadius.circular(6),
                child: const SizedBox(
                  width: 26,
                  height: 26,
                  child: Center(
                    child: SettingsIcon(SettingsGlyph.close, size: 15),
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _ActionChip extends StatelessWidget {
  const _ActionChip({required this.action, required this.onTap});

  final InlineAiAction action;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final hover = DesktopTokens.hover(context);
    final hairline = DesktopTokens.hairline(context);
    return Tooltip(
      message: action.hint,
      waitDuration: const Duration(milliseconds: 450),
      child: Semantics(
        button: true,
        label: action.label,
        child: Material(
          color: Colors.transparent,
          borderRadius: BorderRadius.circular(8),
          child: InkWell(
            onTap: onTap,
            hoverColor: hover,
            borderRadius: BorderRadius.circular(8),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: hairline),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  SettingsIcon(
                    action.glyph,
                    size: 15,
                    color: DesktopTokens.icon(context),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    action.label,
                    style: DesktopText.navItem(context, selected: false),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _SkeletonBar extends StatelessWidget {
  const _SkeletonBar({required this.alpha, required this.width});

  final double alpha;
  final double width;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 10,
      width: width,
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.onSurface.withValues(alpha: alpha),
        borderRadius: BorderRadius.circular(5),
      ),
    );
  }
}

class _BarButton extends StatelessWidget {
  const _BarButton({
    required this.label,
    required this.onTap,
    this.primary = false,
  });

  final String label;
  final VoidCallback onTap;
  final bool primary;

  @override
  Widget build(BuildContext context) {
    final accent = DesktopTokens.accent(context);
    final onAccent = DesktopTokens.onAccent(context);
    final hairline = DesktopTokens.hairline(context);
    final onSurface = Theme.of(context).colorScheme.onSurface;
    return Semantics(
      button: true,
      label: label,
      child: Material(
        color: primary ? accent : Colors.transparent,
        borderRadius: BorderRadius.circular(8),
        child: InkWell(
          onTap: onTap,
          hoverColor: primary
              ? onAccent.withValues(alpha: 0.08)
              : DesktopTokens.hover(context),
          borderRadius: BorderRadius.circular(8),
          child: Container(
            height: 32,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(8),
              border: primary ? null : Border.all(color: hairline),
            ),
            child: Center(
              child: Text(
                label,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: primary ? onAccent : onSurface.withValues(alpha: 0.82),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
