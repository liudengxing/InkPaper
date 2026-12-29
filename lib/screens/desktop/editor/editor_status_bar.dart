/// WP-06 纸本底部状态栏（高 28px，顶 1px 发丝线，等宽数字）。
///
/// 对外接口：
/// - EditorSaveStatus：保存状态枚举（已保存 / 保存中 / 未保存）。
/// - EditorStatusBar：纯展示组件，接收正文、保存状态、当前模式与缩放比例；
///   模式切换走 onModeChanged，缩放 ± 走 onZoomChanged；不依赖 AppProvider。
/// - 纯函数：EditorStatusBar.countWords 字数统计、EditorStatusBar.readingMinutes
///   预计阅读时长（按 charsPerMinute 字 / 分钟，向上取整）。
library;

import 'package:flutter/material.dart';
import 'package:inkpaper/screens/desktop/desktop_note_text.dart';
import 'package:inkpaper/screens/desktop/desktop_style.dart';
import 'package:inkpaper/screens/desktop/editor/editor_split_view.dart';
import 'package:inkpaper/widgets/settings_icons.dart';
import 'package:inkpaper/widgets/settings_kit.dart';

/// 保存状态。
enum EditorSaveStatus {
  /// 已落库。
  saved,

  /// 正在保存。
  saving,

  /// 有未保存修改。
  dirty,
}

/// 编辑区底部纸本状态栏。
class EditorStatusBar extends StatelessWidget {
  const EditorStatusBar({
    required this.text,
    required this.saveStatus,
    required this.mode,
    required this.zoom,
    this.onModeChanged,
    this.onZoomChanged,
    super.key,
  });

  /// 正文内容（用于字数 / 阅读时长统计）。
  final String text;

  /// 当前保存状态。
  final EditorSaveStatus saveStatus;

  /// 当前视图模式。
  final EditorViewMode mode;

  /// 当前缩放比例 0.9–1.4。
  final double zoom;

  /// 模式切换回调；不传则模式按钮禁用。
  final ValueChanged<EditorViewMode>? onModeChanged;

  /// 缩放回调；不传则缩放按钮禁用。
  final ValueChanged<double>? onZoomChanged;

  static const double minZoom = 0.9;
  static const double maxZoom = 1.4;
  static const double zoomStep = 0.1;

  /// 字数统计：去除全部空白后的字符数（零分配循环计数，口径与桌面既有口径一致）。
  static int countWords(String content) =>
      DesktopNoteText.characterCount(content);

  /// 预计阅读时长（分钟，向上取整）；空正文返回 0。
  static int readingMinutes(String content, {int charsPerMinute = 350}) =>
      readingMinutesForCount(
        countWords(content),
        charsPerMinute: charsPerMinute,
      );

  /// 已知非空白字符数时直接计算预计阅读时长，避免重复扫描全文。
  static int readingMinutesForCount(int chars, {int charsPerMinute = 350}) {
    if (chars <= 0) {
      return 0;
    }
    return (chars / charsPerMinute).ceil();
  }

  /// 夹取缩放比例到 0.9–1.4，步进 0.1，避免浮点漂移。
  static double clampZoom(double value) {
    final stepped = (value / zoomStep).round() * zoomStep;
    if (stepped < minZoom) {
      return minZoom;
    }
    if (stepped > maxZoom) {
      return maxZoom;
    }
    return stepped;
  }

  Color _statusColor(BuildContext context) {
    switch (saveStatus) {
      case EditorSaveStatus.saved:
      case EditorSaveStatus.saving:
        return SettingsPalette.subtitle(context);
      case EditorSaveStatus.dirty:
        return DesktopTokens.warning(context);
    }
  }

  String get _statusText {
    switch (saveStatus) {
      case EditorSaveStatus.saved:
        return '已保存';
      case EditorSaveStatus.saving:
        return '保存中…';
      case EditorSaveStatus.dirty:
        return '未保存';
    }
  }

  @override
  Widget build(BuildContext context) {
    final chars = countWords(text);
    final minutes = readingMinutesForCount(chars);
    final zoomPercent = (zoom * 100).round();
    return Container(
      height: 28,
      decoration: BoxDecoration(
        border: Border(
          top: BorderSide(color: DesktopTokens.hairline(context)),
        ),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: Row(
        children: <Widget>[
          Text(
            '$chars 字',
            style: _metaStyle(context),
          ),
          const SizedBox(width: 12),
          Text(
            minutes <= 0 ? '不足 1 分钟' : '约 $minutes 分钟',
            style: _metaStyle(context),
          ),
          const SizedBox(width: 12),
          Text(
            _statusText,
            style: _metaStyle(context).copyWith(color: _statusColor(context)),
          ),
          const Spacer(),
          _ModeButton(
            tooltip: '纯编辑 (Ctrl+E)',
            glyph: SettingsGlyph.editNote,
            selected: mode == EditorViewMode.edit,
            onTap: onModeChanged == null
                ? null
                : () => onModeChanged!(EditorViewMode.edit),
          ),
          _ModeButton(
            tooltip: '分栏预览 (Ctrl+E)',
            glyph: SettingsGlyph.split,
            selected: mode == EditorViewMode.split,
            onTap: onModeChanged == null
                ? null
                : () => onModeChanged!(EditorViewMode.split),
          ),
          _ModeButton(
            tooltip: '阅读预览 (Ctrl+E)',
            glyph: SettingsGlyph.eye,
            selected: mode == EditorViewMode.preview,
            onTap: onModeChanged == null
                ? null
                : () => onModeChanged!(EditorViewMode.preview),
          ),
          const SizedBox(width: 8),
          _ZoomButton(
            tooltip: '缩小字号',
            glyph: SettingsGlyph.zoomOut,
            onTap: onZoomChanged == null
                ? null
                : () => onZoomChanged!(clampZoom(zoom - zoomStep)),
          ),
          Tooltip(
            message: '重置字号 (Ctrl+0)',
            waitDuration: const Duration(milliseconds: 450),
            child: MouseRegion(
              cursor: onZoomChanged == null
                  ? SystemMouseCursors.basic
                  : SystemMouseCursors.click,
              child: Material(
                color: Colors.transparent,
                borderRadius: BorderRadius.circular(6),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  onTap:
                      onZoomChanged == null ? null : () => onZoomChanged!(1.0),
                  hoverColor: DesktopTokens.hover(context),
                  borderRadius: BorderRadius.circular(6),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 3,
                    ),
                    child: Text(
                      '$zoomPercent%',
                      style: _metaStyle(context).copyWith(
                        fontFeatures: const <FontFeature>[
                          FontFeature.tabularFigures(),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
          _ZoomButton(
            tooltip: '放大字号',
            glyph: SettingsGlyph.zoomIn,
            onTap: onZoomChanged == null
                ? null
                : () => onZoomChanged!(clampZoom(zoom + zoomStep)),
          ),
        ],
      ),
    );
  }

  TextStyle _metaStyle(BuildContext context) =>
      DesktopText.rowMeta(context).copyWith(
        color: SettingsPalette.subtitle(context),
        fontFeatures: const <FontFeature>[FontFeature.tabularFigures()],
      );
}

/// 状态栏模式切换线框按钮。
class _ModeButton extends StatelessWidget {
  const _ModeButton({
    required this.tooltip,
    required this.glyph,
    required this.selected,
    required this.onTap,
  });

  final String tooltip;
  final SettingsGlyph glyph;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final accent = SettingsPalette.accent(context);
    return Tooltip(
      message: tooltip,
      waitDuration: const Duration(milliseconds: 450),
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: Semantics(
          button: true,
          label: tooltip,
          selected: selected,
          child: Material(
            color: Colors.transparent,
            borderRadius: BorderRadius.circular(6),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: onTap,
              hoverColor: DesktopTokens.hover(context),
              borderRadius: BorderRadius.circular(6),
              child: SizedBox(
                width: 28,
                height: 28,
                child: Center(
                  child: SettingsIcon(
                    glyph,
                    size: 16,
                    color: selected ? accent : SettingsPalette.icon(context),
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

/// 状态栏缩放线框按钮。
class _ZoomButton extends StatelessWidget {
  const _ZoomButton({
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
                width: 28,
                height: 28,
                child: Center(
                  child: SettingsIcon(
                    glyph,
                    size: 16,
                    color: SettingsPalette.icon(context),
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
