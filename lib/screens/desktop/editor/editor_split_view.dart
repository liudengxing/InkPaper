/// WP-06 三模式分栏实时预览（Split View）纯组件。
///
/// 对外接口：
/// - EditorViewMode：`edit` 纯编辑 / `split` 左右分栏 / `preview` 纯阅读；
///   persistenceName 与 EditorViewModeX.fromPersistenceName 供主控写入 / 读取
///   SharedPreferences（本 WP 不改 `DesktopLayoutController`）。
/// - EditorSplitView：纯组件，接收正文 TextEditingController 与可选预览构建器；
///   - `edit` / `preview` 正文水平居中、最大宽度 740px；
///   - `split` 左右 50%/50%，中间 1px 发丝线分隔，右侧预览防抖 120ms 刷新；
///   - 左右滚动按比例同步（防循环）；
///   - 预览构建器可外部注入（previewBuilder）；点击图片回调 onImageTap 是
///     留给 WP-05 灯箱的挂载点；组件不依赖 AppProvider 或 Shell 私有状态。
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:inkpaper/screens/desktop/desktop_style.dart';
import 'package:inkpaper/screens/desktop/editor/desktop_live_editor.dart';

/// 编辑器视图模式。
enum EditorViewMode {
  /// 纯编辑。
  edit,

  /// 左右分栏实时预览。
  split,

  /// 纯阅读预览。
  preview,
}

/// EditorViewMode 持久化辅助：字符串化名便于写入 SharedPreferences。
extension EditorViewModeX on EditorViewMode {
  /// 持久化名：`edit` / `split` / `preview`。
  String get persistenceName => switch (this) {
        EditorViewMode.edit => 'edit',
        EditorViewMode.split => 'split',
        EditorViewMode.preview => 'preview',
      };

  /// 从持久化名还原枚举；未知 / 空值返回 `null`。
  static EditorViewMode? fromPersistenceName(String? name) {
    switch (name) {
      case 'edit':
        return EditorViewMode.edit;
      case 'split':
        return EditorViewMode.split;
      case 'preview':
        return EditorViewMode.preview;
      default:
        return null;
    }
  }
}

/// Ctrl+V 粘贴意图：先交给宿主检查剪贴板图片，无图再回退纯文本粘贴。
class _DesktopPasteIntent extends Intent {
  const _DesktopPasteIntent();
}

/// 分栏视图组件。
class EditorSplitView extends StatefulWidget {
  const EditorSplitView({
    required this.controller,
    required this.mode,
    this.livePreviewEnabled = true,
    this.zoom = 1.0,
    this.noteFontFamily,
    this.previewBuilder,
    this.onImageTap,
    this.focusNode,
    this.hintText,
    this.fieldKey,
    this.inputFormatters,
    this.onPasteImage,
    this.headerWidget,
    this.topPadding = 16,
    super.key,
  });

  /// 正文控制器。
  final TextEditingController controller;

  /// 当前视图模式。
  final EditorViewMode mode;

  /// 编辑模式下是否启用单画布 Live Preview（false 为纯源码模式）。
  final bool livePreviewEnabled;

  /// 正文缩放 0.9–1.4（由状态栏夹取后传入）。
  final double zoom;

  /// 正文字体族（为空时跟随界面主题字体）。
  final String? noteFontFamily;

  /// 预览构建器；不传时预览区显示占位。宿主可在此挂载 Markdown 渲染器。
  final Widget Function(BuildContext context, String text)? previewBuilder;

  /// 预览区图片点击回调（WP-05 灯箱挂载点）。
  final ValueChanged<String>? onImageTap;

  /// 编辑器焦点节点（宿主传入以便全局快捷键聚焦）。
  final FocusNode? focusNode;

  /// 编辑器占位提示文案。
  final String? hintText;

  /// 正文输入框的 Key（宿主测试用 `Key('desktop-editor-field')` 定位）。
  final Key? fieldKey;

  /// 正文输入框的 `TextInputFormatter` 列表（如成对符号自动闭合）。
  final List<TextInputFormatter>? inputFormatters;

  /// Ctrl/⌘+V 粘贴拦截：返回 `true` 表示已处理（如剪贴板是图片已落盘插入），
  /// 返回 `false` 则回退为纯文本粘贴。
  final Future<bool> Function()? onPasteImage;

  /// 可选的文档头部组件（如标签胶囊与创建/更新时间），渲染在 740px 居中文档列顶部，
  /// 随正文一起滚动。
  final Widget? headerWidget;

  /// 正文滚动区顶部留白（液态玻璃悬浮顶栏时留出穿透余量，让正文从玻璃底下滚过）。
  final double topPadding;

  @override
  State<EditorSplitView> createState() => _EditorSplitViewState();
}

class _EditorSplitViewState extends State<EditorSplitView> {
  static const Duration _previewDebounce = Duration(milliseconds: 120);
  static const double _maxContentWidth = 740;

  late final ScrollController _editorScroll;
  late final ScrollController _previewScroll;
  Timer? _previewDebounceTimer;
  late String _previewText;
  bool _syncing = false;

  @override
  void initState() {
    super.initState();
    _editorScroll = ScrollController();
    _previewScroll = ScrollController();
    _previewText = widget.controller.text;
    widget.controller.addListener(_onControllerChanged);
    _editorScroll.addListener(_syncPreviewFromEditor);
    _previewScroll.addListener(_syncEditorFromPreview);
  }

  @override
  void didUpdateWidget(covariant EditorSplitView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_onControllerChanged);
      widget.controller.addListener(_onControllerChanged);
      _previewDebounceTimer?.cancel();
      _previewText = widget.controller.text;
    } else if (widget.mode != EditorViewMode.edit &&
        widget.controller.text != _previewText) {
      _previewDebounceTimer?.cancel();
      _previewText = widget.controller.text;
    } else if (oldWidget.mode != EditorViewMode.edit &&
        widget.mode == EditorViewMode.edit) {
      _previewDebounceTimer?.cancel();
    }
  }

  @override
  void dispose() {
    _previewDebounceTimer?.cancel();
    widget.controller.removeListener(_onControllerChanged);
    _editorScroll.removeListener(_syncPreviewFromEditor);
    _previewScroll.removeListener(_syncEditorFromPreview);
    _editorScroll.dispose();
    _previewScroll.dispose();
    super.dispose();
  }

  void _onControllerChanged() {
    // 纯编辑模式不展示右侧预览，跳过防抖定时器与无效 setState。
    if (widget.mode == EditorViewMode.edit) {
      return;
    }
    final nextText = widget.controller.text;
    if (nextText == _previewText) {
      return;
    }
    _previewDebounceTimer?.cancel();
    _previewDebounceTimer = Timer(_previewDebounce, () {
      if (mounted &&
          widget.mode != EditorViewMode.edit &&
          widget.controller.text != _previewText) {
        setState(() => _previewText = widget.controller.text);
      }
    });
  }

  void _syncPreviewFromEditor() {
    if (_syncing || !_previewScroll.hasClients || !_editorScroll.hasClients) {
      return;
    }
    final maxEditor = _editorScroll.position.maxScrollExtent;
    final maxPreview = _previewScroll.position.maxScrollExtent;
    if (maxEditor <= 0 || maxPreview <= 0) {
      return;
    }
    _syncing = true;
    _previewScroll.jumpTo(
      _editorScroll.position.pixels / maxEditor * maxPreview,
    );
    _syncing = false;
  }

  void _syncEditorFromPreview() {
    if (_syncing || !_previewScroll.hasClients || !_editorScroll.hasClients) {
      return;
    }
    final maxEditor = _editorScroll.position.maxScrollExtent;
    final maxPreview = _previewScroll.position.maxScrollExtent;
    if (maxEditor <= 0 || maxPreview <= 0) {
      return;
    }
    _syncing = true;
    _editorScroll.jumpTo(
      _previewScroll.position.pixels / maxPreview * maxEditor,
    );
    _syncing = false;
  }

  TextStyle _editorStyle(BuildContext context) {
    return TextStyle(
      fontFamily: widget.noteFontFamily,
      fontSize: 15 * widget.zoom,
      height: 1.75,
      color: DesktopTokens.inkPrimary(context),
    );
  }

  @override
  Widget build(BuildContext context) {
    switch (widget.mode) {
      case EditorViewMode.edit:
        if (widget.livePreviewEnabled) {
          return DesktopLiveEditor(
            controller: widget.controller,
            scrollController: _editorScroll,
            zoom: widget.zoom,
            noteFontFamily: widget.noteFontFamily,
            focusNode: widget.focusNode,
            hintText: widget.hintText,
            fieldKey: widget.fieldKey,
            inputFormatters: widget.inputFormatters,
            onPasteImage: widget.onPasteImage,
            onImageTap: widget.onImageTap,
            headerWidget: widget.headerWidget,
            topPadding: widget.topPadding,
          );
        }
        return _buildEditor(context);
      case EditorViewMode.preview:
        return _buildPreview(context);
      case EditorViewMode.split:
        return Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Expanded(child: _buildEditor(context)),
            Container(width: 1, color: DesktopTokens.hairline(context)),
            Expanded(child: _buildPreview(context)),
          ],
        );
    }
  }

  Future<void> _handlePasteIntent() async {
    final onImage = widget.onPasteImage;
    if (onImage != null) {
      try {
        if (await onImage()) {
          return;
        }
      } on Object {
        // 读取剪贴板失败时回退纯文本粘贴。
      }
    }
    String? text;
    try {
      final data = await Clipboard.getData(Clipboard.kTextPlain);
      text = data?.text;
    } on Object {
      text = null;
    }
    if (!mounted || text == null || text.isEmpty) {
      return;
    }
    final value = widget.controller.value;
    final selection = value.selection;
    final start = selection.isValid ? selection.start : value.text.length;
    final end = selection.isValid ? selection.end : value.text.length;
    final newText = value.text.replaceRange(start, end, text);
    widget.controller.value = TextEditingValue(
      text: newText,
      selection: TextSelection.collapsed(offset: start + text.length),
    );
  }

  Widget _buildEditor(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final field = TextField(
      key: widget.fieldKey,
      controller: widget.controller,
      focusNode: widget.focusNode,
      maxLines: null,
      keyboardType: TextInputType.multiline,
      textAlignVertical: TextAlignVertical.top,
      style: _editorStyle(context),
      cursorColor: DesktopTokens.accent(context),
      inputFormatters: widget.inputFormatters,
      decoration: InputDecoration(
        filled: false,
        hoverColor: Colors.transparent,
        // 仅设 border 不足以覆盖主题里的 focusedBorder（全局主题为聚焦态配置了
        // 1.5px 圆角描边），聚焦后会多出描边框而光标紧贴左上角外突，这里全部置空。
        border: InputBorder.none,
        enabledBorder: InputBorder.none,
        focusedBorder: InputBorder.none,
        disabledBorder: InputBorder.none,
        errorBorder: InputBorder.none,
        focusedErrorBorder: InputBorder.none,
        hintText: widget.hintText ?? '开始记录…',
        hintStyle: TextStyle(
          fontFamily: widget.noteFontFamily,
          fontSize: 15 * widget.zoom,
          height: 1.75,
          color: scheme.onSurface.withValues(alpha: 0.35),
        ),
        contentPadding: const EdgeInsets.only(bottom: 32),
      ),
    );
    // 仅当宿主提供贴图拦截时才接管 Ctrl/⌘+V；否则完全走 EditableText 默认粘贴。
    final onImage = widget.onPasteImage;
    final editorField = onImage == null
        ? field
        : Shortcuts(
            shortcuts: const <ShortcutActivator, Intent>{
              SingleActivator(LogicalKeyboardKey.keyV, control: true):
                  _DesktopPasteIntent(),
              SingleActivator(LogicalKeyboardKey.keyV, meta: true):
                  _DesktopPasteIntent(),
            },
            child: Actions(
              actions: <Type, Action<Intent>>{
                _DesktopPasteIntent: CallbackAction<_DesktopPasteIntent>(
                  onInvoke: (_) {
                    unawaited(_handlePasteIntent());
                    return null;
                  },
                ),
              },
              child: field,
            ),
          );
    return Scrollbar(
      controller: _editorScroll,
      child: SingleChildScrollView(
        controller: _editorScroll,
        padding: EdgeInsets.fromLTRB(22, widget.topPadding, 22, 92),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: _maxContentWidth),
            child: widget.headerWidget == null
                ? editorField
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      widget.headerWidget!,
                      editorField,
                    ],
                  ),
          ),
        ),
      ),
    );
  }

  Widget _buildPreview(BuildContext context) {
    final builder = widget.previewBuilder;
    final previewContent = builder != null
        ? builder(context, _previewText)
        : _buildPlaceholder(context);
    return Scrollbar(
      controller: _previewScroll,
      child: SingleChildScrollView(
        controller: _previewScroll,
        padding: EdgeInsets.fromLTRB(22, widget.topPadding, 22, 92),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: _maxContentWidth),
            child: widget.headerWidget == null
                ? previewContent
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      widget.headerWidget!,
                      previewContent,
                    ],
                  ),
          ),
        ),
      ),
    );
  }

  Widget _buildPlaceholder(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 24),
      child: Text(
        '预览未挂载',
        style: DesktopText.meta(context),
      ),
    );
  }
}
