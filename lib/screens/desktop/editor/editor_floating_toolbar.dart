// ============================================================================
// 编辑区底部居中悬浮格式条（EditorFloatingToolbar）
//
// 视觉规范（WINDOWS_UI_AESTHETIC_SPEC v2.0）：
// - 宽自适应、高 40px、12px 圆角，elevatedSurface 底 + 1px noteCardBorder
//   描边 + 极柔和扩散投影（elevatedShadow）；
// - 分组：标题/行内格式 | 代码/链接/插图 | 语音/AI | 更多（块级格式与附件）；
// - 全站线框图标（SettingsGlyph）+ 清晰排版标签（H1/H2/B/I/U/S），
//   禁止 Material `Icons.*`；
// - 外层 SingleChildScrollView(horizontal) 防窄窗 RenderFlex 溢出；
// - 「更多」菜单相对锚点向上弹出，不遮挡光标或被窗口底边裁切。
// ============================================================================

import 'package:flutter/material.dart';
import 'package:inkpaper/screens/desktop/desktop_liquid_glass.dart';
import 'package:inkpaper/screens/desktop/desktop_paper.dart';
import 'package:inkpaper/screens/desktop/desktop_style.dart';
import 'package:inkpaper/widgets/settings_icons.dart';
import 'package:inkpaper/widgets/settings_kit.dart';

/// 悬浮格式条「更多」菜单中的低频块级 / 附件操作。
enum EditorFloatingMoreAction {
  quote,
  list,
  checklist,
  codeBlock,
  rule,
  attachment,
}

/// 编辑区底部居中悬浮格式条。
class EditorFloatingToolbar extends StatelessWidget {
  const EditorFloatingToolbar({
    required this.onH1,
    required this.onH2,
    required this.onBold,
    required this.onItalic,
    required this.onUnderline,
    required this.onStrikethrough,
    required this.onInlineCode,
    required this.onLink,
    required this.onImage,
    required this.onVoice,
    required this.onAi,
    required this.onMoreAction,
    this.voiceActive = false,
    super.key,
  });

  final VoidCallback onH1;
  final VoidCallback onH2;
  final VoidCallback onBold;
  final VoidCallback onItalic;
  final VoidCallback onUnderline;
  final VoidCallback onStrikethrough;
  final VoidCallback onInlineCode;
  final VoidCallback onLink;
  final VoidCallback onImage;
  final VoidCallback onVoice;
  final VoidCallback onAi;
  final ValueChanged<EditorFloatingMoreAction> onMoreAction;
  final bool voiceActive;

  @override
  Widget build(BuildContext context) {
    final accent = DesktopTokens.accent(context);
    final isGlass = DesktopTokens.isLiquidGlass(context);
    final content = SizedBox(
      height: 40,
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        padding: EdgeInsets.symmetric(horizontal: isGlass ? 10 : 6),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            _FloatingFormatButton(
              label: 'H1',
              tooltip: '一级标题',
              onTap: onH1,
            ),
            _FloatingFormatButton(
              label: 'H2',
              tooltip: '二级标题',
              onTap: onH2,
            ),
            const _FloatingDivider(),
            _FloatingFormatButton(
              label: 'B',
              labelStyle: const TextStyle(fontWeight: FontWeight.w800),
              tooltip: '加粗 (Ctrl+B)',
              onTap: onBold,
            ),
            _FloatingFormatButton(
              label: 'I',
              labelStyle: const TextStyle(
                fontStyle: FontStyle.italic,
                fontWeight: FontWeight.w600,
              ),
              tooltip: '斜体 (Ctrl+I)',
              onTap: onItalic,
            ),
            _FloatingFormatButton(
              label: 'U',
              labelStyle: const TextStyle(
                decoration: TextDecoration.underline,
                fontWeight: FontWeight.w600,
              ),
              tooltip: '下划线',
              onTap: onUnderline,
            ),
            _FloatingFormatButton(
              label: 'S',
              labelStyle: const TextStyle(
                decoration: TextDecoration.lineThrough,
                fontWeight: FontWeight.w600,
              ),
              tooltip: '删除线 (Ctrl+Shift+X)',
              onTap: onStrikethrough,
            ),
            const _FloatingDivider(),
            _FloatingFormatButton(
              glyph: SettingsGlyph.code,
              tooltip: '行内代码 (Ctrl+`)',
              onTap: onInlineCode,
            ),
            _FloatingFormatButton(
              glyph: SettingsGlyph.link,
              tooltip: '插入链接 (Ctrl+K)',
              onTap: onLink,
            ),
            _FloatingFormatButton(
              glyph: SettingsGlyph.image,
              tooltip: '插入图片',
              onTap: onImage,
            ),
            const _FloatingDivider(),
            _FloatingFormatButton(
              glyph: SettingsGlyph.mic,
              tooltip: voiceActive ? '语音速记（进行中）' : '语音速记（离线）',
              color: voiceActive ? accent : null,
              onTap: onVoice,
            ),
            _FloatingFormatButton(
              glyph: SettingsGlyph.sparkle,
              tooltip: 'AI 写作 (Ctrl+J)',
              onTap: onAi,
            ),
            const _FloatingDivider(),
            _FloatingMoreMenuButton(onSelected: onMoreAction),
          ],
        ),
      ),
    );
    if (isGlass) {
      // 流体液滴融合双胶囊：主格式胶囊 + 语音/AI/更多水滴胶囊共享单次 Backdrop 采样，
      // 在 6px 间距处通过 LiquidGlassBlendGroup 呈现 iOS 26 风格的液滴有机融合。
      final formatPill = SizedBox(
        height: 40,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              _FloatingFormatButton(
                label: 'H1',
                tooltip: '一级标题',
                onTap: onH1,
              ),
              _FloatingFormatButton(
                label: 'H2',
                tooltip: '二级标题',
                onTap: onH2,
              ),
              const _FloatingDivider(),
              _FloatingFormatButton(
                label: 'B',
                labelStyle: const TextStyle(fontWeight: FontWeight.w800),
                tooltip: '加粗 (Ctrl+B)',
                onTap: onBold,
              ),
              _FloatingFormatButton(
                label: 'I',
                labelStyle: const TextStyle(
                  fontStyle: FontStyle.italic,
                  fontWeight: FontWeight.w600,
                ),
                tooltip: '斜体 (Ctrl+I)',
                onTap: onItalic,
              ),
              _FloatingFormatButton(
                label: 'U',
                labelStyle: const TextStyle(
                  decoration: TextDecoration.underline,
                  fontWeight: FontWeight.w600,
                ),
                tooltip: '下划线',
                onTap: onUnderline,
              ),
              _FloatingFormatButton(
                label: 'S',
                labelStyle: const TextStyle(
                  decoration: TextDecoration.lineThrough,
                  fontWeight: FontWeight.w600,
                ),
                tooltip: '删除线 (Ctrl+Shift+X)',
                onTap: onStrikethrough,
              ),
              const _FloatingDivider(),
              _FloatingFormatButton(
                glyph: SettingsGlyph.code,
                tooltip: '行内代码 (Ctrl+`)',
                onTap: onInlineCode,
              ),
              _FloatingFormatButton(
                glyph: SettingsGlyph.link,
                tooltip: '插入链接 (Ctrl+K)',
                onTap: onLink,
              ),
              _FloatingFormatButton(
                glyph: SettingsGlyph.image,
                tooltip: '插入图片',
                onTap: onImage,
              ),
            ],
          ),
        ),
      );
      final smartPill = SizedBox(
        height: 40,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              _FloatingFormatButton(
                glyph: SettingsGlyph.mic,
                tooltip: voiceActive ? '语音速记（进行中）' : '语音速记（离线）',
                color: voiceActive ? accent : null,
                onTap: onVoice,
              ),
              _FloatingFormatButton(
                glyph: SettingsGlyph.sparkle,
                tooltip: 'AI 写作 (Ctrl+J)',
                onTap: onAi,
              ),
              const _FloatingDivider(),
              _FloatingMoreMenuButton(onSelected: onMoreAction),
            ],
          ),
        ),
      );
      return SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: LiquidGlassBlendCluster(
          children: <Widget>[
            formatPill,
            smartPill,
          ],
        ),
      );
    }
    return DecoratedBox(
      decoration: BoxDecoration(
        color: DesktopTokens.elevatedSurface(context),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: DesktopTokens.noteCardBorder(context)),
        boxShadow: DesktopTokens.elevatedShadow(context),
      ),
      child: content,
    );
  }
}

class _FloatingFormatButton extends StatelessWidget {
  const _FloatingFormatButton({
    required this.tooltip,
    required this.onTap,
    this.glyph,
    this.label,
    this.labelStyle,
    this.color,
  });

  final String tooltip;
  final VoidCallback onTap;
  final SettingsGlyph? glyph;
  final String? label;
  final TextStyle? labelStyle;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final resolved = color ?? SettingsPalette.icon(context);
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
                height: 30,
                child: Center(
                  child: glyph != null
                      ? SettingsIcon(glyph!, size: 17, color: resolved)
                      : Text(
                          label ?? '',
                          style: TextStyle(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w700,
                            height: 1.0,
                            color: resolved,
                          ).merge(labelStyle),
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

class _FloatingDivider extends StatelessWidget {
  const _FloatingDivider();

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 1,
      height: 16,
      margin: const EdgeInsets.symmetric(horizontal: 4),
      color: DesktopTokens.hairline(context),
    );
  }
}

/// 向上弹出的「更多格式」按钮：避免在编辑器底部弹出时被窗口底边裁切。
class _FloatingMoreMenuButton extends StatefulWidget {
  const _FloatingMoreMenuButton({required this.onSelected});

  final ValueChanged<EditorFloatingMoreAction> onSelected;

  @override
  State<_FloatingMoreMenuButton> createState() =>
      _FloatingMoreMenuButtonState();
}

class _FloatingMoreMenuButtonState extends State<_FloatingMoreMenuButton> {
  final GlobalKey _anchorKey = GlobalKey();

  Future<void> _open() async {
    final anchorContext = _anchorKey.currentContext;
    if (anchorContext == null) {
      return;
    }
    final anchorBox = anchorContext.findRenderObject();
    if (anchorBox is! RenderBox) {
      return;
    }
    final overlay = Overlay.of(context);
    final overlayBox = overlay.context.findRenderObject();
    if (overlayBox is! RenderBox) {
      return;
    }
    final topLeft = anchorBox.localToGlobal(Offset.zero, ancestor: overlayBox);
    final bottomRight = anchorBox.localToGlobal(
      anchorBox.size.bottomRight(Offset.zero),
      ancestor: overlayBox,
    );
    const estimatedMenuHeight = 290.0;
    final top = (topLeft.dy - estimatedMenuHeight - 8)
        .clamp(8.0, overlayBox.size.height);
    final left = (bottomRight.dx - 204).clamp(8.0, overlayBox.size.width);
    final position = RelativeRect.fromLTRB(
      left,
      top,
      (overlayBox.size.width - bottomRight.dx).clamp(0.0, double.infinity),
      (overlayBox.size.height - topLeft.dy + 8).clamp(0.0, double.infinity),
    );

    final selected = await showDesktopPaperMenu<EditorFloatingMoreAction>(
      context: context,
      position: position,
      entries: const <DesktopPaperMenuEntry<EditorFloatingMoreAction>>[
        DesktopPaperMenuHeader<EditorFloatingMoreAction>('更多格式'),
        DesktopPaperMenuDivider<EditorFloatingMoreAction>(),
        DesktopPaperMenuItem<EditorFloatingMoreAction>(
          value: EditorFloatingMoreAction.quote,
          label: '引用',
          glyph: SettingsGlyph.quote,
        ),
        DesktopPaperMenuItem<EditorFloatingMoreAction>(
          value: EditorFloatingMoreAction.list,
          label: '无序列表',
          glyph: SettingsGlyph.list,
        ),
        DesktopPaperMenuItem<EditorFloatingMoreAction>(
          value: EditorFloatingMoreAction.checklist,
          label: '待办',
          glyph: SettingsGlyph.checklist,
        ),
        DesktopPaperMenuItem<EditorFloatingMoreAction>(
          value: EditorFloatingMoreAction.codeBlock,
          label: '代码块',
          glyph: SettingsGlyph.codeBlock,
        ),
        DesktopPaperMenuItem<EditorFloatingMoreAction>(
          value: EditorFloatingMoreAction.rule,
          label: '分割线',
          glyph: SettingsGlyph.rule,
        ),
        DesktopPaperMenuDivider<EditorFloatingMoreAction>(),
        DesktopPaperMenuItem<EditorFloatingMoreAction>(
          value: EditorFloatingMoreAction.attachment,
          label: '插入附件',
          glyph: SettingsGlyph.attachment,
        ),
      ],
    );
    if (selected != null && mounted) {
      widget.onSelected(selected);
    }
  }

  @override
  Widget build(BuildContext context) {
    return KeyedSubtree(
      key: _anchorKey,
      child: _FloatingFormatButton(
        glyph: SettingsGlyph.more,
        tooltip: '更多格式',
        onTap: _open,
      ),
    );
  }
}
