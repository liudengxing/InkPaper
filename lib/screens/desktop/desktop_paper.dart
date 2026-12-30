/// 桌面壳里的纸本组件：菜单、图标按钮、标签胶囊、空态。
///
/// 规范与 `docs/开发维护/UI设计规范.md` 及首页「排序 / 筛选」小菜单元件一致：
/// 弹层是贴着锚点的一张纸卡（surface 底、12 圆角、10% 发丝描边、极轻阴影），
/// 分组标题 12.5/w600/字距 0.75，选中项只把文字与图标换成强调色并在末尾打勾，
/// 不铺整行底色；条目图标一律走 [SettingsGlyph] 线框图标。
library;

import 'package:flutter/material.dart';
import 'package:inkpaper/screens/desktop/desktop_liquid_glass.dart';
import 'package:inkpaper/screens/desktop/desktop_style.dart';
import 'package:inkpaper/widgets/settings_icons.dart';
import 'package:inkpaper/widgets/settings_kit.dart';

// ── 菜单数据模型 ─────────────────────────────────────────────────────────────

sealed class DesktopPaperMenuEntry<T> {
  const DesktopPaperMenuEntry();
}

class DesktopPaperMenuHeader<T> extends DesktopPaperMenuEntry<T> {
  const DesktopPaperMenuHeader(this.title);

  final String title;
}

class DesktopPaperMenuDivider<T> extends DesktopPaperMenuEntry<T> {
  const DesktopPaperMenuDivider();
}

class DesktopPaperMenuItem<T> extends DesktopPaperMenuEntry<T> {
  const DesktopPaperMenuItem({
    required this.value,
    required this.label,
    this.glyph,
    this.selected = false,
    this.destructive = false,
  });

  final T value;
  final String label;
  final SettingsGlyph? glyph;
  final bool selected;
  final bool destructive;
}

// ── 菜单定位 ─────────────────────────────────────────────────────────────────

/// 鼠标右键菜单：把窗口全局坐标换算成 overlay 局部坐标。
RelativeRect desktopMenuPositionAt(
  BuildContext context,
  Offset globalPosition,
) {
  final overlay = Overlay.of(context).context.findRenderObject()! as RenderBox;
  final local = overlay.globalToLocal(globalPosition);
  return RelativeRect.fromLTRB(
    local.dx,
    local.dy,
    overlay.size.width - local.dx,
    overlay.size.height - local.dy,
  );
}

// ── 菜单本体 ─────────────────────────────────────────────────────────────────

/// 纸本小菜单：与首页排序/筛选菜单同一套表皮，返回选中值。
Future<T?> showDesktopPaperMenu<T>({
  required BuildContext context,
  required RelativeRect position,
  required List<DesktopPaperMenuEntry<T>> entries,
  double minWidth = 204,
  double maxWidth = 256,
}) {
  final theme = Theme.of(context);
  final colors = theme.colorScheme;
  final accent = DesktopTokens.accent(context);
  final danger = DesktopTokens.danger(context);

  PopupMenuItem<T> header(String title) {
    return PopupMenuItem<T>(
      enabled: false,
      height: 32,
      padding: const EdgeInsets.fromLTRB(14, 8, 14, 2),
      child: Align(
        alignment: Alignment.centerLeft,
        child: Text(
          title,
          style: TextStyle(
            fontSize: 12,
            height: 1.2,
            fontWeight: FontWeight.w600,
            letterSpacing: 0.75,
            color: SettingsPalette.sectionTitle(context),
          ),
        ),
      ),
    );
  }

  PopupMenuItem<T> divider() {
    return PopupMenuItem<T>(
      enabled: false,
      height: 9,
      padding: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14),
        child: Container(height: 1, color: SettingsPalette.divider(context)),
      ),
    );
  }

  PopupMenuItem<T> row(DesktopPaperMenuItem<T> item) {
    final foreground = item.destructive
        ? danger
        : item.selected
            ? accent
            : colors.onSurface.withValues(alpha: 0.86);
    return PopupMenuItem<T>(
      value: item.value,
      height: 44,
      padding: const EdgeInsets.symmetric(horizontal: 6),
      child: Container(
        key: ValueKey('desktop-paper-menu-item-${item.label}'),
        height: 36,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        child: Row(
          children: [
            if (item.glyph != null) ...[
              SettingsIcon(
                item.glyph!,
                size: 17,
                color: item.destructive
                    ? danger
                    : item.selected
                        ? accent
                        : SettingsPalette.icon(context),
              ),
              const SizedBox(width: 10),
            ],
            Expanded(
              child: Text(
                item.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 14,
                  height: 1.25,
                  fontWeight: item.selected ? FontWeight.w600 : FontWeight.w400,
                  color: foreground,
                ),
              ),
            ),
            if (item.selected)
              Padding(
                padding: const EdgeInsets.only(left: 4),
                child: SettingsIcon(
                  SettingsGlyph.check,
                  size: 14,
                  color: accent,
                ),
              ),
          ],
        ),
      ),
    );
  }

  final isGlass = DesktopTokens.isLiquidGlass(context);
  if (isGlass) {
    return Navigator.of(context).push<T>(
      _DesktopGlassMenuRoute<T>(
        position: position,
        entries: entries,
        minWidth: minWidth,
        maxWidth: maxWidth,
        accent: accent,
        danger: danger,
        sectionTitleColor: SettingsPalette.sectionTitle(context),
        dividerColor: SettingsPalette.divider(context),
        iconColor: SettingsPalette.icon(context),
        onSurfaceColor: colors.onSurface,
        hoverColor: DesktopTokens.hover(context),
      ),
    );
  }

  return showMenu<T>(
    context: context,
    position: position,
    color: DesktopTokens.elevatedSurface(context),
    surfaceTintColor: Colors.transparent,
    shadowColor: Theme.of(context).colorScheme.shadow.withValues(alpha: 0.08),
    elevation: 6,
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(10),
      side: BorderSide(color: DesktopTokens.noteCardBorder(context)),
    ),
    constraints: BoxConstraints(minWidth: minWidth, maxWidth: maxWidth),
    items: [
      for (final entry in entries)
        switch (entry) {
          DesktopPaperMenuHeader<T>() => header(entry.title),
          DesktopPaperMenuDivider<T>() => divider(),
          DesktopPaperMenuItem<T>() => row(entry),
        },
    ],
  );
}

/// 液态玻璃真模糊弹出菜单路由（`BackdropFilter` + 连续超椭圆 + 镜面高光描边）。
class _DesktopGlassMenuRoute<T> extends PopupRoute<T> {
  _DesktopGlassMenuRoute({
    required this.position,
    required this.entries,
    required this.minWidth,
    required this.maxWidth,
    required this.accent,
    required this.danger,
    required this.sectionTitleColor,
    required this.dividerColor,
    required this.iconColor,
    required this.onSurfaceColor,
    required this.hoverColor,
  });

  final RelativeRect position;
  final List<DesktopPaperMenuEntry<T>> entries;
  final double minWidth;
  final double maxWidth;
  final Color accent;
  final Color danger;
  final Color sectionTitleColor;
  final Color dividerColor;
  final Color iconColor;
  final Color onSurfaceColor;
  final Color hoverColor;

  @override
  Color? get barrierColor => null;

  @override
  bool get barrierDismissible => true;

  @override
  String? get barrierLabel => '关闭菜单';

  @override
  Duration get transitionDuration => const Duration(milliseconds: 160);

  @override
  Duration get reverseTransitionDuration => const Duration(milliseconds: 110);

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final tint = isDark ? const Color(0x6E161820) : const Color(0x66FFFFFF);
    final shadows = isDark
        ? DesktopDarkLiquidGlassTokens.floatingPillShadow
        : DesktopLiquidGlassTokens.floatingPillShadow;

    final menuBody = LiquidGlassSurface(
      borderRadius: DesktopLiquidGlassTokens.menuRadius,
      enableBevelLensing: true,
      tintColor: tint,
      specularIntensity: 1.15,
      shadows: shadows,
      child: Material(
        type: MaterialType.transparency,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            minWidth: minWidth,
            maxWidth: maxWidth,
          ),
          child: IntrinsicWidth(
            child: SingleChildScrollView(
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  for (final entry in entries)
                    switch (entry) {
                      DesktopPaperMenuHeader<T>() => Padding(
                          padding: const EdgeInsets.fromLTRB(14, 8, 14, 4),
                          child: Text(
                            entry.title,
                            style: TextStyle(
                              fontSize: 12,
                              height: 1.2,
                              fontWeight: FontWeight.w600,
                              letterSpacing: 0.75,
                              color: sectionTitleColor,
                            ),
                          ),
                        ),
                      DesktopPaperMenuDivider<T>() => Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 4,
                          ),
                          child: Container(height: 1, color: dividerColor),
                        ),
                      DesktopPaperMenuItem<T>() => Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 2,
                          ),
                          child: InkWell(
                            key: ValueKey(
                              'desktop-paper-menu-item-${entry.label}',
                            ),
                            onTap: () => Navigator.of(context).pop(entry.value),
                            hoverColor: hoverColor,
                            focusColor: accent.withValues(alpha: 0.12),
                            borderRadius: BorderRadius.circular(10),
                            child: SizedBox(
                              height: 36,
                              child: Padding(
                                padding:
                                    const EdgeInsets.symmetric(horizontal: 8),
                                child: Row(
                                  children: <Widget>[
                                    if (entry.glyph != null) ...<Widget>[
                                      SettingsIcon(
                                        entry.glyph!,
                                        size: 17,
                                        color: entry.destructive
                                            ? danger
                                            : entry.selected
                                                ? accent
                                                : iconColor,
                                      ),
                                      const SizedBox(width: 10),
                                    ],
                                    Expanded(
                                      child: Text(
                                        entry.label,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontSize: 14,
                                          height: 1.25,
                                          fontWeight: entry.selected
                                              ? FontWeight.w600
                                              : FontWeight.w400,
                                          color: entry.destructive
                                              ? danger
                                              : entry.selected
                                                  ? accent
                                                  : onSurfaceColor.withValues(
                                                      alpha: 0.88,
                                                    ),
                                        ),
                                      ),
                                    ),
                                    if (entry.selected)
                                      Padding(
                                        padding: const EdgeInsets.only(left: 4),
                                        child: SettingsIcon(
                                          SettingsGlyph.check,
                                          size: 14,
                                          color: accent,
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                    },
                ],
              ),
            ),
          ),
        ),
      ),
    );

    final curved = CurvedAnimation(
      parent: animation,
      curve: Curves.easeOutCubic,
      reverseCurve: Curves.easeInCubic,
    );

    return SafeArea(
      child: CustomSingleChildLayout(
        delegate: _DesktopGlassMenuLayoutDelegate(position: position),
        child: FadeTransition(
          opacity: curved,
          child: ScaleTransition(
            scale: Tween<double>(begin: 0.96, end: 1.0).animate(curved),
            alignment: Alignment.topCenter,
            child: menuBody,
          ),
        ),
      ),
    );
  }
}

class _DesktopGlassMenuLayoutDelegate extends SingleChildLayoutDelegate {
  const _DesktopGlassMenuLayoutDelegate({required this.position});

  final RelativeRect position;

  static const double _edgePadding = 8;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) {
    return BoxConstraints.loose(
      Size(
        (constraints.maxWidth - _edgePadding * 2).clamp(0, double.infinity),
        (constraints.maxHeight - _edgePadding * 2).clamp(0, double.infinity),
      ),
    );
  }

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    var x = position.left;
    if (position.left > position.right && x + childSize.width > size.width) {
      x = size.width - position.right - childSize.width;
    }
    var y = position.top;
    if (y + childSize.height > size.height - _edgePadding) {
      y = size.height - childSize.height - _edgePadding;
    }
    final maxX = (size.width - childSize.width - _edgePadding)
        .clamp(_edgePadding, double.infinity);
    final maxY = (size.height - childSize.height - _edgePadding)
        .clamp(_edgePadding, double.infinity);
    return Offset(
      x.clamp(_edgePadding, maxX),
      y.clamp(_edgePadding, maxY),
    );
  }

  @override
  bool shouldRelayout(covariant _DesktopGlassMenuLayoutDelegate oldDelegate) =>
      oldDelegate.position != position;
}

// ── 图标按钮 ─────────────────────────────────────────────────────────────────

/// 纸本线框图标按钮：无底色、悬停只有一层极淡的墨色，选中态靠颜色而不是色块。
class DesktopPaperIconButton extends StatelessWidget {
  const DesktopPaperIconButton({
    required this.tooltip,
    required this.glyph,
    required this.onTap,
    super.key,
    this.size = 32,
    this.iconSize = 18,
    this.color,
    this.selected = false,
    this.semanticLabel,
  });

  final String tooltip;
  final SettingsGlyph glyph;
  final VoidCallback? onTap;
  final double size;
  final double iconSize;
  final Color? color;
  final bool selected;
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    final accent = DesktopTokens.accent(context);
    final resolved =
        color ?? (selected ? accent : SettingsPalette.icon(context));
    return Tooltip(
      message: tooltip,
      waitDuration: const Duration(milliseconds: 450),
      child: MouseRegion(
        cursor:
            onTap == null ? SystemMouseCursors.basic : SystemMouseCursors.click,
        child: Semantics(
          button: true,
          label: semanticLabel ?? tooltip,
          child: Material(
            color: Colors.transparent,
            borderRadius: BorderRadius.circular(8),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              onTap: onTap,
              hoverColor: DesktopTokens.hover(context),
              focusColor: accent.withValues(alpha: 0.10),
              borderRadius: BorderRadius.circular(8),
              child: SizedBox(
                width: size,
                height: size,
                child: Center(
                  child: SettingsIcon(glyph, size: iconSize, color: resolved),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 带锚点小菜单的图标按钮：点击后紧贴按钮下方展开纸本菜单。
class DesktopPaperMenuButton<T> extends StatefulWidget {
  const DesktopPaperMenuButton({
    required this.tooltip,
    required this.glyph,
    required this.entries,
    required this.onSelected,
    super.key,
    this.size = 32,
    this.iconSize = 18,
    this.color,
  });

  final String tooltip;
  final SettingsGlyph glyph;
  final List<DesktopPaperMenuEntry<T>> entries;
  final ValueChanged<T> onSelected;
  final double size;
  final double iconSize;
  final Color? color;

  @override
  State<DesktopPaperMenuButton<T>> createState() =>
      _DesktopPaperMenuButtonState<T>();
}

class _DesktopPaperMenuButtonState<T> extends State<DesktopPaperMenuButton<T>> {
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
    final rect = Rect.fromPoints(topLeft, bottomRight);
    final position = RelativeRect.fromRect(
      rect.translate(0, rect.height + 6),
      Offset.zero & overlayBox.size,
    );
    final selected = await showDesktopPaperMenu<T>(
      context: context,
      position: position,
      entries: widget.entries,
    );
    if (selected != null && mounted) {
      widget.onSelected(selected);
    }
  }

  @override
  Widget build(BuildContext context) {
    return KeyedSubtree(
      key: _anchorKey,
      child: DesktopPaperIconButton(
        tooltip: widget.tooltip,
        glyph: widget.glyph,
        size: widget.size,
        iconSize: widget.iconSize,
        color: widget.color,
        onTap: _open,
      ),
    );
  }
}

// ── 标签胶囊 / 空态 ──────────────────────────────────────────────────────────

/// 编辑区顶部的标签胶囊：沿用 [SettingsOutlineChip] 的描边胶囊（未选浅描边、
/// 紧凑浅底），尾部加一个移除用的叉号。
class DesktopTagPill extends StatelessWidget {
  const DesktopTagPill({
    required this.label,
    super.key,
    this.onTap,
    this.onRemove,
  });

  final String label;
  final VoidCallback? onTap;
  final VoidCallback? onRemove;

  @override
  Widget build(BuildContext context) {
    final accent = DesktopTokens.accent(context);
    final isGlass = DesktopTokens.isLiquidGlass(context);
    final borderRadius = BorderRadius.circular(
      isGlass ? DesktopLiquidGlassTokens.pillRadius : 6,
    );
    return MouseRegion(
      cursor:
          onTap == null ? SystemMouseCursors.basic : SystemMouseCursors.click,
      child: DecoratedBox(
        decoration: isGlass
            ? BoxDecoration(
                borderRadius: borderRadius,
                border: Border.all(
                  color: Colors.white.withValues(
                    alpha: Theme.of(context).brightness == Brightness.dark
                        ? 0.20
                        : 0.72,
                  ),
                  width: 0.8,
                ),
              )
            : const BoxDecoration(),
        child: Material(
          color: DesktopTokens.tagPillBg(context),
          borderRadius: borderRadius,
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onTap,
            hoverColor: accent.withValues(alpha: 0.10),
            borderRadius: borderRadius,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 24),
              child: Padding(
                padding: EdgeInsets.only(
                  left: isGlass ? 10 : 8,
                  right: onRemove == null ? (isGlass ? 10 : 8) : 3,
                  top: 3,
                  bottom: 3,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      label,
                      style: TextStyle(
                        fontSize: 12,
                        height: 1.3,
                        fontWeight: FontWeight.w500,
                        color: accent,
                      ),
                    ),
                    if (onRemove != null)
                      MouseRegion(
                        cursor: SystemMouseCursors.click,
                        child: Semantics(
                          button: true,
                          label: '移除标签 $label',
                          child: Material(
                            color: Colors.transparent,
                            borderRadius: BorderRadius.circular(4),
                            clipBehavior: Clip.antiAlias,
                            child: InkWell(
                              onTap: onRemove,
                              hoverColor: accent.withValues(alpha: 0.12),
                              borderRadius: BorderRadius.circular(4),
                              child: SizedBox(
                                width: 20,
                                height: 20,
                                child: Center(
                                  child: SettingsIcon(
                                    SettingsGlyph.close,
                                    size: 11,
                                    color: accent.withValues(alpha: 0.72),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 空态：一个线框图标 + 一行正文 + 一行说明，不用任何底板或插画。
class DesktopEmptyState extends StatelessWidget {
  const DesktopEmptyState({
    required this.glyph,
    required this.title,
    super.key,
    this.hint,
    this.iconSize = 34,
  });

  final SettingsGlyph glyph;
  final String title;
  final String? hint;
  final double iconSize;

  @override
  Widget build(BuildContext context) {
    final hint = this.hint;
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SettingsIcon(
              glyph,
              size: iconSize,
              color: Theme.of(context)
                  .colorScheme
                  .onSurface
                  .withValues(alpha: 0.30),
            ),
            const SizedBox(height: 12),
            Text(
              title,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 14,
                height: 1.4,
                color: Theme.of(context)
                    .colorScheme
                    .onSurface
                    .withValues(alpha: 0.62),
              ),
            ),
            if (hint != null && hint.isNotEmpty) ...[
              const SizedBox(height: 6),
              Text(
                hint,
                textAlign: TextAlign.center,
                style: DesktopText.meta(context),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
