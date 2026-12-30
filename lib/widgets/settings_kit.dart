/// 设置页 / 各级菜单页的统一骨架。
///
/// 设计取向是「纸本目录」：不画卡片、不叠阴影，靠**发丝分割线 + 留白 + 组标题**
/// 建立层级。理由是首页已经占了「纸 + 液态玻璃」这套材质，设置页再上卡片就是
/// 第五种表面语言；设置页是目录页，用户来这里是找东西的，越少装饰越好扫读。
///
/// 规格（改样式请只改这里，不要在页面里写魔法数字）：
///
/// | 元素 | 值 |
/// |---|---|
/// | 页面背景 | `colorScheme.surface` |
/// | 内容宽度 | 640，左右 16 |
/// | 组标题 | 12.5 / w600 / 字距 0.06em / onSurface 55% |
/// | 组间距 | 上 26，标题到首行 6 |
/// | 行高 | 单行 52，双行 68 |
/// | 分割线 | 1px / onSurface 8.5% / 左缩进 40（从文字左缘起，不切图标） |
/// | 图标 | 20 × 20，线宽 1.5，onSurface 78% |
/// | 标题 | 15.5 / w500 |
/// | 副标题 | 12.5 / onSurface 55% |
/// | 尾部值 | 13.5 / onSurface 52% |
///
/// 分割线左缩进 40 = 行内边距 4 + 图标 20 + 间距 16，正好从文字左缘起笔，
/// 这是整套版式里最关键的一条：线不切断图标，视觉上像目录的引导线。
library;

import 'package:flutter/material.dart';
import 'package:inkpaper/screens/desktop/desktop_liquid_glass.dart';
import 'package:inkpaper/widgets/settings_desktop_scope.dart';
import 'package:inkpaper/widgets/settings_icons.dart';

/// 排版常量。页面里不要再硬编码这些数字。
class SettingsMetrics {
  const SettingsMetrics._();

  static const double contentMaxWidth = 640;
  static const double pageHorizontalPadding = 16;
  static const double rowHorizontalPadding = 4;
  static const double iconSize = 20;
  static const double iconGap = 16;
  static const double chevronSize = 16;
  static const double singleRowHeight = 52;
  static const double doubleRowHeight = 68;
  static const double sectionGap = 26;
  static const double titleToFirstRow = 6;
  static const double dialogMaxWidth = 440;
  static const double dialogInset = 24;
  static const double dialogPadding = 16;
  static const double dialogRadius = 14;
  static const double dialogHeaderHeight = 48;
  static const double controlGap = 8;
  static const double choicePreviewHeight = 88;
  static const double textSubtitleSize = 12.5;

  /// 分割线左缩进，必须等于 行内边距 + 图标 + 间距。
  static const double dividerIndent = rowHorizontalPadding + iconSize + iconGap;

  static const double rowRadius = 10;
}

/// 统一取值：分割线、图标、副标题等的颜色都从这里出。
class SettingsPalette {
  const SettingsPalette._();

  static Color divider(BuildContext context) =>
      Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.085);

  static Color sectionTitle(BuildContext context) =>
      Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.55);

  static Color icon(BuildContext context) =>
      Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.78);

  static Color surface(BuildContext context) =>
      Theme.of(context).colorScheme.surface;

  static const TextStyle rowTitle = TextStyle(fontSize: 15, height: 1.3);

  static Color subtitle(BuildContext context) =>
      Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.55);

  static Color value(BuildContext context) =>
      Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.52);

  static Color chevron(BuildContext context) =>
      Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.38);

  static Color accent(BuildContext context) =>
      Theme.of(context).brightness == Brightness.dark
          ? Theme.of(context).colorScheme.secondary
          : Theme.of(context).colorScheme.primary;

  static Color onAccent(BuildContext context) {
    if (DesktopPaperSkinScope.isLiquidGlass(context)) {
      return Colors.white;
    }
    return Theme.of(context).brightness == Brightness.dark
        ? const Color(0xFF0E1512)
        : Colors.white;
  }

  /// 全应用唯一危险语义色（删除、卸载、不可逆操作）。
  static Color danger(BuildContext context) =>
      Theme.of(context).brightness == Brightness.dark
          ? const Color(0xFFE08A78)
          : const Color(0xFFB4533F);
}

/// 全应用统一的 AppBar 左上角导航按钮（返回 / 侧栏菜单 / 模态关闭）。
///
/// 统一使用 1.5px 线框 [SettingsIcon] 与 `colorScheme.onSurface`（绝不用主题绿，
/// 避免各页面左上角图标粗细、形态、颜色不统一）。
class AppBarNavButton extends StatelessWidget {
  const AppBarNavButton._({
    required this.glyph,
    required this.onPressed,
    this.tooltip,
    this.size = 21,
    super.key,
  });

  factory AppBarNavButton.back(
    BuildContext context, {
    VoidCallback? onPressed,
    String? tooltip,
    Key? key,
  }) =>
      AppBarNavButton._(
        key: key,
        glyph: SettingsGlyph.chevronLeft,
        tooltip: tooltip ?? MaterialLocalizations.of(context).backButtonTooltip,
        onPressed: onPressed ?? () => Navigator.of(context).maybePop(),
      );

  factory AppBarNavButton.menu(
    BuildContext context, {
    required VoidCallback onPressed,
    String? tooltip,
    Key? key,
  }) =>
      AppBarNavButton._(
        key: key,
        glyph: SettingsGlyph.menu,
        tooltip:
            tooltip ?? MaterialLocalizations.of(context).openAppDrawerTooltip,
        onPressed: onPressed,
      );

  factory AppBarNavButton.close(
    BuildContext context, {
    VoidCallback? onPressed,
    String? tooltip,
    Key? key,
  }) =>
      AppBarNavButton._(
        key: key,
        glyph: SettingsGlyph.close,
        size: 20,
        tooltip:
            tooltip ?? MaterialLocalizations.of(context).closeButtonTooltip,
        onPressed: onPressed ?? () => Navigator.of(context).maybePop(),
      );

  final SettingsGlyph glyph;
  final VoidCallback onPressed;
  final String? tooltip;
  final double size;

  @override
  Widget build(BuildContext context) => IconButton(
        onPressed: onPressed,
        tooltip: tooltip,
        icon: SettingsIcon(
          glyph,
          size: size,
          color: Theme.of(context).colorScheme.onSurface,
        ),
      );
}

/// 统一纸本确认弹层：替代各页面分散的裸 `AlertDialog`。
///
/// 返回 `true` = 用户点了确认按钮；`false` / `null` = 取消或关闭。
Future<bool?> showSettingsConfirmDialog(
  BuildContext context, {
  required String title,
  required String message,
  String? confirmLabel,
  String? cancelLabel,
  bool destructive = false,
  bool showCancel = true,
}) {
  final isZh = Localizations.localeOf(context).languageCode == 'zh';
  final okText = confirmLabel ?? (isZh ? '确定' : 'Confirm');
  final cancelText = cancelLabel ?? (isZh ? '取消' : 'Cancel');
  final inheritedSkin = DesktopPaperSkinScope.of(context);
  final inheritedGlass = inheritedSkin == DesktopPaperSkin.liquidGlass;
  return showDialog<bool>(
    context: context,
    builder: (dialogContext) {
      final accent = destructive
          ? SettingsPalette.danger(dialogContext)
          : SettingsPalette.accent(dialogContext);
      final onButton =
          destructive ? Colors.white : SettingsPalette.onAccent(dialogContext);
      final dialog = SettingsDialog(
        title: title,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 4, 4, 18),
              child: Text(
                message,
                style: TextStyle(
                  fontSize: 14,
                  height: 1.55,
                  color: Theme.of(dialogContext)
                      .colorScheme
                      .onSurface
                      .withValues(alpha: 0.78),
                ),
              ),
            ),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                if (showCancel) ...[
                  TextButton(
                    onPressed: () => Navigator.of(dialogContext).pop(false),
                    style: TextButton.styleFrom(
                      foregroundColor: SettingsPalette.subtitle(dialogContext),
                    ),
                    child: Text(cancelText),
                  ),
                  const SizedBox(width: 8),
                ],
                FilledButton(
                  onPressed: () => Navigator.of(dialogContext).pop(true),
                  style: FilledButton.styleFrom(
                    backgroundColor: accent,
                    foregroundColor: onButton,
                    elevation: 0,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(
                        inheritedGlass ? 999 : 10,
                      ),
                    ),
                  ),
                  child: Text(okText),
                ),
              ],
            ),
          ],
        ),
      );
      if (DesktopPaperSkinScope.of(dialogContext) == inheritedSkin) {
        return dialog;
      }
      final baseTheme = Theme.of(dialogContext);
      return DesktopPaperSkinScope(
        skin: inheritedSkin,
        child: Theme(
          data: inheritedGlass
              ? DesktopLiquidGlassTheme.apply(baseTheme)
              : baseTheme,
          child: dialog,
        ),
      );
    },
  );
}

/// 目录弹层。由设置页打开、需要沿用「纸本目录」语言时使用；
/// 返回键和焦点行为交给 PopScope / Navigator，不在这里拦截。
class _SettingsDialogFirstChild extends InheritedWidget {
  const _SettingsDialogFirstChild({required super.child});

  static bool of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_SettingsDialogFirstChild>() !=
      null;

  @override
  bool updateShouldNotify(covariant _SettingsDialogFirstChild oldWidget) =>
      false;
}

class _InSettingsDialogScope extends InheritedWidget {
  const _InSettingsDialogScope({required super.child});

  static bool of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_InSettingsDialogScope>() !=
      null;

  @override
  bool updateShouldNotify(covariant _InSettingsDialogScope oldWidget) => false;
}

class SettingsDialog extends StatelessWidget {
  const SettingsDialog({
    required this.title,
    this.children = const <Widget>[],
    this.content,
    this.leading,
    super.key,
  }) : assert(content != null || children.length > 0, 'Provide dialog content');

  final String title;
  final List<Widget> children;
  final Widget? content;
  final Widget? leading;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isGlass = DesktopPaperSkinScope.isLiquidGlass(context);
    final isDark = theme.brightness == Brightness.dark;
    final body = _InSettingsDialogScope(
      child: ConstrainedBox(
        constraints: const BoxConstraints(
          maxWidth: SettingsMetrics.dialogMaxWidth,
        ),
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(SettingsMetrics.dialogPadding),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: Row(
                  children: [
                    Expanded(
                      child: Semantics(
                        header: true,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 4,
                            vertical: 4,
                          ),
                          child: Text(
                            title,
                            style: TextStyle(
                              fontSize: 17,
                              fontWeight: FontWeight.w600,
                              height: 1.3,
                              letterSpacing: 0.2,
                              color: colors.onSurface,
                            ),
                          ),
                        ),
                      ),
                    ),
                    if (leading != null)
                      Padding(
                        padding: const EdgeInsets.fromLTRB(8, 0, 0, 4),
                        child: IconTheme.merge(
                          data: IconThemeData(color: colors.onSurface),
                          child: leading!,
                        ),
                      ),
                  ],
                ),
              ),
              if (children.isNotEmpty) ...[
                _SettingsDialogFirstChild(child: children.first),
                ...children.sublist(1),
              ],
              if (content case final content?) content,
            ],
          ),
        ),
      ),
    );
    if (isGlass) {
      return Dialog(
        backgroundColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        insetPadding: const EdgeInsets.all(SettingsMetrics.dialogInset),
        child: LiquidGlassSurface(
          tintColor: isDark ? const Color(0xD2181B24) : const Color(0xD6FFFFFF),
          shadows: isDark
              ? DesktopDarkLiquidGlassTokens.floatingPillShadow
              : DesktopLiquidGlassTokens.floatingPillShadow,
          child: body,
        ),
      );
    }
    return Dialog(
      backgroundColor: colors.surface,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      insetPadding: const EdgeInsets.all(SettingsMetrics.dialogInset),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(SettingsMetrics.dialogRadius),
        side: BorderSide(color: colors.onSurface.withValues(alpha: 0.08)),
      ),
      child: body,
    );
  }
}

/// 目录弹层的选项行：整行可点，右侧用轮廓勾标明当前项。
/// 用普通目录行而非带圆角底色的 ListTile，不把选择状态变成一块色卡。
class SettingsChoiceRow extends StatelessWidget {
  const SettingsChoiceRow({
    required this.label,
    required this.selected,
    required this.onTap,
    super.key,
    this.leading,
    this.preview,
    this.busy = false,
  });

  final String label;
  final bool selected;
  final VoidCallback? onTap;
  final Widget? leading;
  final Widget? preview;

  /// 正在准备这个选项，避免重复触发；不锁定其他选项。
  final bool busy;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final foreground = onTap == null
        ? colors.onSurface.withValues(alpha: 0.38)
        : colors.onSurface;
    return Semantics(
      key: ValueKey<String>('settings-choice-$label'),
      container: true,
      button: true,
      selected: selected,
      enabled: onTap != null,
      label: label,
      excludeSemantics: true,
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          onTap: onTap,
          focusColor: SettingsPalette.accent(context).withValues(alpha: 0.1),
          hoverColor: colors.onSurface.withValues(alpha: 0.03),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              minHeight: preview != null
                  ? SettingsMetrics.choicePreviewHeight
                  : SettingsMetrics.singleRowHeight,
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: SettingsMetrics.rowHorizontalPadding,
                vertical: 4,
              ),
              child: Row(
                children: [
                  if (leading != null) ...[
                    IconTheme.merge(
                      data: IconThemeData(
                        color: selected
                            ? SettingsPalette.accent(context)
                            : SettingsPalette.icon(context),
                      ),
                      child: leading!,
                    ),
                    const SizedBox(width: SettingsMetrics.iconGap),
                  ],
                  Expanded(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          label,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            fontSize: 15.5,
                            color: selected
                                ? SettingsPalette.accent(context)
                                : foreground,
                            fontWeight:
                                selected ? FontWeight.w600 : FontWeight.w500,
                            height: 1.3,
                            leadingDistribution: TextLeadingDistribution.even,
                          ),
                        ),
                        if (preview case final preview?) ...[
                          const SizedBox(height: 4),
                          DefaultTextStyle.merge(
                            style: TextStyle(
                              color: foreground,
                              fontFamily:
                                  theme.textTheme.bodyMedium?.fontFamily,
                            ),
                            child: preview,
                          ),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(width: SettingsMetrics.controlGap),
                  SizedBox(
                    width: SettingsMetrics.iconSize,
                    height: SettingsMetrics.iconSize,
                    child: busy
                        ? const Center(child: SettingsRowSpinner())
                        : selected
                            ? SettingsIcon(
                                SettingsGlyph.check,
                                color: SettingsPalette.accent(context),
                              )
                            : null,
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

/// 弹层的尾操作：取消在左、确认在右，两个动作等宽。
class SettingsDialogActions extends StatelessWidget {
  const SettingsDialogActions({
    required this.cancelLabel,
    required this.confirmLabel,
    required this.onCancel,
    required this.onConfirm,
    super.key,
    this.cancelGlyph,
    this.confirmGlyph,
  });

  final String cancelLabel;
  final String confirmLabel;
  final VoidCallback? onCancel;
  final VoidCallback? onConfirm;
  final SettingsGlyph? cancelGlyph;
  final SettingsGlyph? confirmGlyph;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 20),
      child: Row(
        children: [
          Expanded(
            child: SettingsSecondaryButton(
              label: cancelLabel,
              glyph: cancelGlyph,
              onPressed: onCancel,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: SettingsPrimaryButton(
              label: confirmLabel,
              glyph: confirmGlyph,
              onPressed: onConfirm,
            ),
          ),
        ],
      ),
    );
  }
}

/// 设置页外壳：背景、返回、标题、内容宽度、底部固定操作条。
class SettingsScaffold extends StatelessWidget {
  const SettingsScaffold({
    required this.title,
    required this.children,
    super.key,
    this.actions,
    this.leading,
    this.bottomBar,
    this.maxWidth = SettingsMetrics.contentMaxWidth,
    this.padding = const EdgeInsets.fromLTRB(
      SettingsMetrics.pageHorizontalPadding,
      8,
      SettingsMetrics.pageHorizontalPadding,
      32,
    ),
    this.scrollable = true,
    this.showBack,
  });

  final String title;
  final List<Widget> children;
  final List<Widget>? actions;
  final Widget? leading;
  final Widget? bottomBar;
  final double maxWidth;
  final EdgeInsets padding;

  /// false 时内容按可用高度铺满（用于表单页需要自己控制滚动的场景）。
  final bool scrollable;

  /// 没有自定义 leading 时，默认在路由可返回的情况下显示返回键。
  final bool? showBack;

  @override
  Widget build(BuildContext context) {
    if (SettingsDesktopScope.maybeOf(context) != null) {
      return _buildDesktopEmbedded(context);
    }
    final theme = Theme.of(context);
    final surface = theme.colorScheme.surface;
    final canPop = Navigator.of(context).canPop();
    final wantsBack = showBack ?? canPop;

    final content = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: children,
    );

    return Scaffold(
      backgroundColor: surface,
      appBar: AppBar(
        automaticallyImplyLeading: false,
        leading: leading ??
            (wantsBack
                ? IconButton(
                    onPressed: () => Navigator.of(context).maybePop(),
                    tooltip:
                        MaterialLocalizations.of(context).backButtonTooltip,
                    icon: SettingsIcon(
                      SettingsGlyph.chevronLeft,
                      size: 21,
                      color: theme.colorScheme.onSurface,
                    ),
                  )
                : null),
        title: Text(
          title,
          style: TextStyle(
            fontSize: 17,
            fontWeight: FontWeight.w600,
            letterSpacing: 0.2,
            color: theme.colorScheme.onSurface,
          ),
        ),
        centerTitle: true,
        elevation: 0,
        scrolledUnderElevation: 0,
        surfaceTintColor: Colors.transparent,
        backgroundColor: surface,
        actions: actions,
      ),
      body: SafeArea(
        top: false,
        child: Center(
          child: ConstrainedBox(
            constraints: BoxConstraints(maxWidth: maxWidth),
            child: scrollable
                ? ListView(padding: padding, children: children)
                : Padding(padding: padding, child: content),
          ),
        ),
      ),
      bottomNavigationBar:
          bottomBar == null ? null : _SettingsBottomBar(child: bottomBar!),
    );
  }

  /// 桌面设置工作区（左目录 + 右内容）里的嵌入版骨架：
  /// 不生成 Scaffold / AppBar；标题左对齐成桌面页头，返回箭头只在右侧内容栈
  /// 能返回时出现；内容区左对齐、最大 920，保留原 [padding]/[scrollable]
  /// 语义与 bottomBar（底部操作右对齐）。
  Widget _buildDesktopEmbedded(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final transparentBg =
        SettingsDesktopScope.maybeOf(context)?.transparentBackground ?? false;
    final isGlass = DesktopPaperSkinScope.isLiquidGlass(context);
    final surface =
        (transparentBg || isGlass) ? Colors.transparent : colors.surface;
    final canPop = Navigator.of(context).canPop();
    final wantsBack = showBack ?? canPop;
    final bodyPadding = EdgeInsets.fromLTRB(
      padding.left + 12,
      padding.top,
      padding.right + 12,
      padding.bottom,
    );
    final content = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: children,
    );

    final header = Padding(
      padding: EdgeInsets.fromLTRB(28, isGlass ? 18 : 20, 20, isGlass ? 12 : 8),
      child: Row(
        children: [
          if (wantsBack)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: isGlass
                  ? LiquidGlassRefractionPill(
                      borderRadius: 999,
                      enableStretch: false,
                      child: IconButton(
                        key: const ValueKey('desktop-settings-back'),
                        tooltip: MaterialLocalizations.of(
                          context,
                        ).backButtonTooltip,
                        onPressed: () => Navigator.of(context).maybePop(),
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints.tightFor(
                          width: 32,
                          height: 32,
                        ),
                        visualDensity: VisualDensity.compact,
                        icon: SettingsIcon(
                          SettingsGlyph.chevronLeft,
                          size: 18,
                          color: colors.onSurface,
                        ),
                      ),
                    )
                  : IconButton(
                      key: const ValueKey('desktop-settings-back'),
                      tooltip: MaterialLocalizations.of(
                        context,
                      ).backButtonTooltip,
                      onPressed: () => Navigator.of(context).maybePop(),
                      padding: EdgeInsets.zero,
                      constraints: const BoxConstraints.tightFor(
                        width: 36,
                        height: 36,
                      ),
                      visualDensity: VisualDensity.compact,
                      icon: SettingsIcon(
                        SettingsGlyph.chevronLeft,
                        color: colors.onSurface,
                      ),
                    ),
            ),
          if (leading != null) leading!,
          Expanded(
            child: Semantics(
              header: true,
              child: Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 22,
                  fontWeight: FontWeight.w600,
                  height: 1.25,
                  letterSpacing: 0.2,
                  color: colors.onSurface,
                ),
              ),
            ),
          ),
          ...?actions,
        ],
      ),
    );

    return ColoredBox(
      color: surface,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (isGlass)
            DecoratedBox(
              decoration: BoxDecoration(
                border: Border(
                  bottom: BorderSide(color: SettingsPalette.divider(context)),
                ),
              ),
              child: header,
            )
          else
            header,
          Expanded(
            child: Align(
              alignment: Alignment.topLeft,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 920),
                child: SizedBox.expand(
                  child: scrollable
                      ? ListView(padding: bodyPadding, children: children)
                      : Padding(padding: bodyPadding, child: content),
                ),
              ),
            ),
          ),
          if (bottomBar != null)
            DecoratedBox(
              decoration: BoxDecoration(
                color: surface,
                border: Border(
                  top: BorderSide(color: SettingsPalette.divider(context)),
                ),
              ),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(28, 10, 28, 12),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    SizedBox(width: 240, child: bottomBar),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _SettingsBottomBar extends StatelessWidget {
  const _SettingsBottomBar({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final surface = Theme.of(context).colorScheme.surface;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: surface,
        border: Border(
          top: BorderSide(color: SettingsPalette.divider(context)),
        ),
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
          // 这里必须是 Align + heightFactor:1 而不是 Center：Center 在
          // bottomNavigationBar 里会吃掉整屏高度，把 body 挤成 0。
          child: Align(
            heightFactor: 1,
            child: ConstrainedBox(
              constraints: const BoxConstraints(
                maxWidth: SettingsMetrics.contentMaxWidth,
              ),
              child: SizedBox(width: double.infinity, child: child),
            ),
          ),
        ),
      ),
    );
  }
}

/// 一组菜单行。组标题 + 自动插入的发丝分割线（首行前、末行后都不画）。
class SettingsSection extends StatelessWidget {
  const SettingsSection({
    required this.children,
    super.key,
    this.title,
    this.divided = true,
    this.trailing,
  });

  /// 组标题；为 null 时只渲染行，不带标题（用于承接上一组的补充说明）。
  final String? title;
  final List<Widget> children;

  /// 组标题右侧的短状态或次级动作；不传时不占位。
  final Widget? trailing;

  /// false 时不插分割线 —— 表单字段组用这个：字段之间靠 16 的间距分隔，
  /// 再画线会显得像表格。
  final bool divided;

  @override
  Widget build(BuildContext context) {
    final rows = <Widget>[];
    for (var i = 0; i < children.length; i++) {
      if (i > 0 && divided) {
        rows.add(
          Padding(
            padding: const EdgeInsets.only(
              left: SettingsMetrics.dividerIndent,
            ),
            child: Container(
              height: 1,
              color: SettingsPalette.divider(context),
            ),
          ),
        );
      }
      rows.add(children[i]);
    }

    final title = this.title;
    final inDialog = _InSettingsDialogScope.of(context);
    final useGlassGroup = DesktopPaperSkinScope.isLiquidGlass(context) &&
        SettingsDesktopScope.maybeOf(context) != null &&
        !inDialog &&
        rows.isNotEmpty;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final topGap = (title == null &&
            trailing == null &&
            _SettingsDialogFirstChild.of(context))
        ? 0.0
        : (useGlassGroup ? 20.0 : SettingsMetrics.sectionGap);
    return Padding(
      padding: EdgeInsets.only(top: topGap),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (title != null || trailing != null)
            Padding(
              padding: EdgeInsets.fromLTRB(
                useGlassGroup ? 12 : 4,
                0,
                useGlassGroup ? 12 : 4,
                useGlassGroup ? 7 : SettingsMetrics.titleToFirstRow,
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      title ?? '',
                      style: TextStyle(
                        fontSize: SettingsMetrics.textSubtitleSize,
                        fontWeight: FontWeight.w600,
                        letterSpacing: 0.75,
                        color: SettingsPalette.sectionTitle(context),
                      ),
                    ),
                  ),
                  if (trailing != null)
                    Padding(
                      padding: const EdgeInsets.only(left: 8),
                      child: DefaultTextStyle.merge(
                        style: TextStyle(
                          fontSize: 12.5,
                          color: SettingsPalette.sectionTitle(context),
                        ),
                        child: trailing!,
                      ),
                    ),
                ],
              ),
            ),
          if (useGlassGroup)
            DecoratedBox(
              decoration: BoxDecoration(
                color: isDark
                    ? DesktopDarkLiquidGlassTokens.contentCardSurface
                    : DesktopLiquidGlassTokens.contentCardSurface,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(
                  color: isDark
                      ? DesktopDarkLiquidGlassTokens.contentCardBorder
                      : DesktopLiquidGlassTokens.contentCardBorder,
                ),
                boxShadow: isDark
                    ? const <BoxShadow>[]
                    : const <BoxShadow>[
                        BoxShadow(
                          color: Color(0x0A0F172A),
                          blurRadius: 10,
                          offset: Offset(0, 2),
                        ),
                      ],
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(14),
                child: Padding(
                  padding: EdgeInsets.symmetric(
                    horizontal: divided ? 10 : 14,
                    vertical: divided ? 2 : 12,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: rows,
                  ),
                ),
              ),
            )
          else
            ...rows,
        ],
      ),
    );
  }
}

/// 纸本目录里的索引标签：不选中时只有一条发丝线，选中后加浅底、强调色
/// 下划线和勾，既不像悬浮色卡，也能在换行的标签堆里一眼认出当前选择。
/// 用于多选标签、紧凑枚举（时间范围等）；行式单选仍用 [SettingsChoiceRow]。
class SettingsFilterChip extends StatelessWidget {
  const SettingsFilterChip({
    required this.label,
    required this.selected,
    required this.onTap,
    super.key,
  });

  final String label;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final accent = SettingsPalette.accent(context);
    final foreground =
        selected ? accent : colors.onSurface.withValues(alpha: 0.86);
    final radius = BorderRadius.circular(3);

    return Semantics(
      key: ValueKey('settings-filter-$label'),
      button: true,
      selected: selected,
      enabled: onTap != null,
      label: label,
      excludeSemantics: true,
      child: Material(
        color: selected ? accent.withValues(alpha: 0.055) : Colors.transparent,
        borderRadius: radius,
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: Container(
            constraints: const BoxConstraints(minHeight: 44),
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
            decoration: BoxDecoration(
              border: Border(
                bottom: BorderSide(
                  color: selected
                      ? accent.withValues(alpha: 0.72)
                      : SettingsPalette.divider(context),
                  width: selected ? 1.5 : 1,
                ),
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (selected)
                  Padding(
                    padding: const EdgeInsets.only(right: 4),
                    child: SettingsIcon(
                      SettingsGlyph.check,
                      size: 13,
                      color: accent,
                    ),
                  ),
                Text(
                  label,
                  style: TextStyle(
                    fontSize: 13.5,
                    height: 1.3,
                    fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                    color: foreground,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 带完整外圈的纸本标签胶囊，用于需要成组出现的标签筛选。
///
/// [SettingsFilterChip] 的索引下划线用于时间档位等紧凑枚举；标签名字长短
/// 不一、又常带数量，只有下划线时边界不够清楚。这里给每一枚标签一圈
/// 胶囊轮廓：未选是浅描边，选中加深并填入强调色底和勾选。
class SettingsOutlineChip extends StatelessWidget {
  const SettingsOutlineChip({
    required this.label,
    required this.selected,
    required this.onTap,
    super.key,
  });

  final String label;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final accent = SettingsPalette.accent(context);
    final shape = StadiumBorder(
      side: BorderSide(
        color: selected ? accent : colors.onSurface.withValues(alpha: 0.17),
        width: selected ? 1.25 : 1,
      ),
    );

    return Semantics(
      key: ValueKey('settings-outline-chip-$label'),
      button: true,
      selected: selected,
      enabled: onTap != null,
      label: label,
      excludeSemantics: true,
      child: Material(
        color: Colors.transparent,
        child: Ink(
          decoration: ShapeDecoration(
            shape: shape,
            color: selected
                ? accent.withValues(alpha: 0.08)
                : colors.onSurface.withValues(alpha: 0.028),
          ),
          child: InkWell(
            onTap: onTap,
            customBorder: shape,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 36),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 11,
                  vertical: 7,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (selected)
                      Padding(
                        padding: const EdgeInsets.only(right: 4),
                        child: SettingsIcon(
                          SettingsGlyph.check,
                          size: 13,
                          color: accent,
                        ),
                      ),
                    Text(
                      label,
                      style: TextStyle(
                        fontSize: 13,
                        height: 1.3,
                        fontWeight:
                            selected ? FontWeight.w600 : FontWeight.w400,
                        color: selected
                            ? accent
                            : colors.onSurface.withValues(alpha: 0.86),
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

/// 组标题右侧的轻量文字动作（清空选择等），保留 44 的触达高度但不带按钮底。
class SettingsTextAction extends StatelessWidget {
  const SettingsTextAction({
    required this.label,
    required this.onPressed,
    super.key,
  });

  final String label;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final accent = SettingsPalette.accent(context);
    return Semantics(
      button: true,
      enabled: onPressed != null,
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(3),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onPressed,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6),
              child: Center(
                widthFactor: 1,
                child: Text(
                  label,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w500,
                    color: onPressed == null
                        ? accent.withValues(alpha: 0.38)
                        : accent,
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

/// 页眉的紧凑动作入口；图标与文案沿菜单的圆角、线框和浅底样式。
class SettingsActionButton extends StatelessWidget {
  const SettingsActionButton({
    required this.glyph,
    required this.tooltip,
    required this.onPressed,
    super.key,
    this.label,
    this.leading,
  });

  final SettingsGlyph glyph;
  final String tooltip;
  final String? label;
  final Widget? leading;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final accent = SettingsPalette.accent(context);
    final foreground = SettingsPalette.icon(context);
    final hasLabel = label != null;
    return Tooltip(
      message: tooltip,
      child: Semantics(
        button: true,
        label: hasLabel ? null : tooltip,
        excludeSemantics: hasLabel,
        child: Material(
          color: hasLabel ? accent.withValues(alpha: 0.08) : Colors.transparent,
          borderRadius: BorderRadius.circular(SettingsMetrics.rowRadius),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onPressed,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minWidth: 44, minHeight: 44),
              child: Padding(
                padding: EdgeInsets.symmetric(horizontal: hasLabel ? 12 : 11),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    if (leading != null)
                      leading!
                    else
                      SettingsIcon(glyph, color: foreground),
                    if (hasLabel) ...[
                      const SizedBox(width: 5),
                      Text(
                        label!,
                        maxLines: 1,
                        style: TextStyle(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w500,
                          height: 1.3,
                          color: foreground,
                        ),
                      ),
                    ],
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

/// 单个菜单行。
///
/// 图标优先用 [glyph]（新绘制的线框图标）；[icon] 只是给还没迁移的页面留的
/// 兼容口子，新代码不要用。
class SettingsRow extends StatelessWidget {
  const SettingsRow({
    required this.title,
    super.key,
    this.glyph,
    this.icon,
    this.subtitle,
    this.value,
    this.trailing,
    this.onTap,
    this.destructive = false,
    this.showChevron,
    this.enabled = true,
  });

  final String title;
  final SettingsGlyph? glyph;
  final IconData? icon;
  final String? subtitle;
  final String? value;

  /// 自定义尾部控件；给了就不再画默认的 value / chevron。
  final Widget? trailing;

  final VoidCallback? onTap;

  /// 危险操作：图标与标题用 error 色。
  final bool destructive;

  /// 默认 onTap != null 时显示；显式传 false 可关掉。
  final bool? showChevron;

  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final theme = Theme.of(context);
    final foreground = destructive
        ? (theme.brightness == Brightness.dark
            ? const Color(0xFFE08A78)
            : const Color(0xFFB4533F))
        : colors.onSurface;
    final subtitle = this.subtitle;
    final value = this.value;
    final trailing = this.trailing;
    final chevron = showChevron ?? onTap != null;

    final row = ConstrainedBox(
      constraints: BoxConstraints(
        minHeight: subtitle == null
            ? SettingsMetrics.singleRowHeight
            : SettingsMetrics.doubleRowHeight,
      ),
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: SettingsMetrics.rowHorizontalPadding,
          vertical: subtitle == null ? 8 : 11,
        ),
        child: Row(
          children: [
            if (glyph != null)
              SettingsIcon(
                glyph!,
                color: destructive ? foreground : SettingsPalette.icon(context),
              )
            else if (icon != null)
              Icon(
                icon,
                size: SettingsMetrics.iconSize,
                color: destructive ? foreground : SettingsPalette.icon(context),
              ),
            if (glyph != null || icon != null)
              const SizedBox(width: SettingsMetrics.iconGap),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisAlignment: MainAxisAlignment.center,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    title,
                    style: TextStyle(
                      fontSize: 15.5,
                      fontWeight: FontWeight.w500,
                      height: 1.3,
                      color: enabled
                          ? foreground
                          : foreground.withValues(alpha: 0.38),
                    ),
                  ),
                  if (subtitle != null) ...[
                    const SizedBox(height: 3),
                    Text(
                      subtitle,
                      style: TextStyle(
                        fontSize: 12.5,
                        height: 1.35,
                        color: SettingsPalette.subtitle(context),
                      ),
                    ),
                  ],
                ],
              ),
            ),
            if (trailing != null)
              trailing
            else ...[
              if (value != null) ...[
                const SizedBox(width: 10),
                Text(
                  value,
                  style: TextStyle(
                    fontSize: 13.5,
                    color: SettingsPalette.value(context),
                  ),
                ),
              ],
              if (chevron) ...[
                const SizedBox(width: 6),
                SettingsIcon(
                  SettingsGlyph.chevronRight,
                  size: SettingsMetrics.chevronSize,
                  color: SettingsPalette.chevron(context),
                ),
              ],
            ],
          ],
        ),
      ),
    );

    if (onTap == null) {
      return row;
    }
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: enabled ? onTap : null,
        borderRadius: BorderRadius.circular(SettingsMetrics.rowRadius),
        child: row,
      ),
    );
  }
}

/// 带开关的行。
class SettingsSwitchRow extends StatelessWidget {
  const SettingsSwitchRow({
    required this.title,
    required this.value,
    required this.onChanged,
    super.key,
    this.glyph,
    this.icon,
    this.subtitle,
  });

  final String title;
  final bool value;
  final ValueChanged<bool>? onChanged;
  final SettingsGlyph? glyph;
  final IconData? icon;
  final String? subtitle;

  @override
  Widget build(BuildContext context) {
    return MergeSemantics(
      child: Semantics(
        toggled: value,
        enabled: onChanged != null,
        child: SettingsRow(
          title: title,
          glyph: glyph,
          icon: icon,
          subtitle: subtitle,
          onTap: onChanged == null ? null : () => onChanged!(!value),
          showChevron: false,
          trailing: ExcludeFocus(
            child: ExcludeSemantics(
              child: SettingsSwitch(value: value, onChanged: onChanged),
            ),
          ),
        ),
      ),
    );
  }
}

/// 统一尺寸的开关：Flutter 默认 52×32 对这套 52 行高的版式太大，
/// 整体缩到 0.8，视觉尺寸约 42×26。
class SettingsSwitch extends StatelessWidget {
  const SettingsSwitch({
    required this.value,
    required this.onChanged,
    super.key,
  });

  final bool value;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final isGlass = DesktopPaperSkinScope.isLiquidGlass(context);
    return Transform.scale(
      scale: 0.8,
      alignment: AlignmentDirectional.centerEnd,
      transformHitTests: false,
      child: Switch(
        value: value,
        onChanged: onChanged,
        materialTapTargetSize: MaterialTapTargetSize.padded,
        thumbColor: WidgetStatePropertyAll(
          isGlass ? Colors.white : const Color(0xFFFFFDF8),
        ),
        thumbIcon: const WidgetStatePropertyAll(Icon(null)),
        trackColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) {
            if (isGlass) {
              return SettingsPalette.accent(context);
            }
            return isDark ? const Color(0xFF4FB394) : colors.primary;
          }
          return colors.onSurface.withValues(alpha: isGlass ? 0.16 : 0.14);
        }),
        trackOutlineColor: const WidgetStatePropertyAll(Colors.transparent),
      ),
    );
  }
}

/// 说明块：左侧 2px 主色竖线 + 极淡同色底。
///
/// 白底上不要用灰底 —— 灰色块会让整页显脏；主色竖线已经足够区分层级。
class SettingsInfo extends StatelessWidget {
  const SettingsInfo(
    this.text, {
    super.key,
    this.danger = false,
  });

  final String text;

  /// 危险说明：竖线与底色换成 error 色。
  final bool danger;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final accent = danger
        ? (theme.brightness == Brightness.dark
            ? const Color(0xFFE08A78)
            : const Color(0xFFB4533F))
        : SettingsPalette.accent(context);

    final isGlass = DesktopPaperSkinScope.isLiquidGlass(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 14, 4, 0),
      child: Container(
        padding: const EdgeInsets.fromLTRB(13, 10, 12, 10),
        decoration: BoxDecoration(
          color: accent.withValues(alpha: isGlass ? 0.08 : 0.05),
          borderRadius: BorderRadius.circular(isGlass ? 10 : 2),
          border: isGlass
              ? Border.all(color: accent.withValues(alpha: 0.16))
              : null,
        ),
        child: IntrinsicHeight(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Container(width: 2, color: accent.withValues(alpha: 0.45)),
              const SizedBox(width: 11),
              Expanded(
                child: Text(
                  text,
                  style: TextStyle(
                    fontSize: 12.5,
                    height: 1.7,
                    color: colors.onSurface.withValues(alpha: 0.58),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 表单字段：标签在上（12 / 55%），输入框 44 高、圆角 10、1px 12% 描边。
class SettingsField extends StatelessWidget {
  const SettingsField({
    required this.label,
    super.key,
    this.controller,
    this.hint,
    this.helper,
    this.obscure = false,
    this.keyboardType,
    this.validator,
    this.suffix,
    this.prefixGlyph,
    this.autofocus = false,
    this.enabled = true,
    this.textInputAction,
    this.onChanged,
    this.onFieldSubmitted,
  });

  final String label;
  final TextEditingController? controller;
  final String? hint;
  final String? helper;
  final bool obscure;
  final bool autofocus;
  final TextInputType? keyboardType;
  final String? Function(String?)? validator;
  final Widget? suffix;
  final SettingsGlyph? prefixGlyph;
  final bool enabled;
  final TextInputAction? textInputAction;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onFieldSubmitted;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isGlass = DesktopPaperSkinScope.isLiquidGlass(context);
    final isDark = theme.brightness == Brightness.dark;
    final borderColor = isGlass
        ? (isDark
            ? DesktopDarkLiquidGlassTokens.contentCardBorder
            : DesktopLiquidGlassTokens.contentCardBorder)
        : colors.onSurface.withValues(alpha: 0.12);
    final accent = SettingsPalette.accent(context);

    OutlineInputBorder border(Color color, [double width = 1]) =>
        OutlineInputBorder(
          borderRadius: BorderRadius.circular(isGlass ? 12 : 10),
          borderSide: BorderSide(color: color, width: width),
        );

    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ExcludeSemantics(
            child: Padding(
              padding: const EdgeInsets.only(left: 2, bottom: 7),
              child: Text(
                label,
                style: TextStyle(
                  fontSize: 12,
                  letterSpacing: 0.2,
                  color: SettingsPalette.subtitle(context),
                ),
              ),
            ),
          ),
          Semantics(
            container: true,
            label: label,
            child: TextFormField(
              controller: controller,
              obscureText: obscure,
              autofocus: autofocus,
              keyboardType: keyboardType,
              validator: validator,
              enabled: enabled,
              textInputAction: textInputAction,
              onChanged: onChanged,
              onFieldSubmitted: onFieldSubmitted,
              style: TextStyle(
                fontSize: 14.5,
                color: colors.onSurface,
              ),
              decoration: InputDecoration(
                isDense: true,
                hintText: hint,
                hintStyle: TextStyle(
                  fontSize: 14,
                  color: colors.onSurface.withValues(alpha: 0.35),
                ),
                prefixIcon: prefixGlyph == null
                    ? null
                    : Padding(
                        padding: const EdgeInsets.only(left: 12, right: 10),
                        child: SettingsIcon(
                          prefixGlyph!,
                          size: 18,
                          color: SettingsPalette.icon(context),
                        ),
                      ),
                prefixIconConstraints: const BoxConstraints(
                  minWidth: 40,
                  minHeight: 20,
                ),
                suffixIcon: suffix,
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 13,
                ),
                filled: true,
                fillColor: isGlass
                    ? Colors.white.withValues(alpha: isDark ? 0.08 : 0.72)
                    : colors.onSurface.withValues(alpha: 0.022),
                border: border(borderColor),
                enabledBorder: border(borderColor),
                focusedBorder: border(accent, 1.2),
                errorBorder: border(colors.error),
                focusedErrorBorder: border(colors.error, 1.2),
                errorStyle: TextStyle(fontSize: 11.5, color: colors.error),
              ),
            ),
          ),
          if (helper != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(2, 7, 2, 0),
              child: Text(
                helper!,
                style: TextStyle(
                  fontSize: 11.5,
                  height: 1.55,
                  color: colors.onSurface.withValues(alpha: 0.4),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// 主操作按钮（底部固定条里用）。
/// 主操作按钮：弹窗的「确认」以及带明确结果的主动作。
class SettingsPrimaryButton extends StatelessWidget {
  const SettingsPrimaryButton({
    required this.label,
    required this.onPressed,
    super.key,
    this.busy = false,
    this.glyph,
    this.color,
    this.bordered = false,
  });

  final String label;
  final VoidCallback? onPressed;
  final bool busy;
  final SettingsGlyph? glyph;
  final Color? color;
  final bool bordered;

  @override
  Widget build(BuildContext context) {
    final accent = SettingsPalette.accent(context);
    final onAccent = SettingsPalette.onAccent(context);
    final isGlass = DesktopPaperSkinScope.isLiquidGlass(context);
    final radius = BorderRadius.circular(isGlass ? 12 : 10);
    final disabled = onPressed == null || busy;
    return SizedBox(
      height: 48,
      child: Material(
        color: (color ?? accent).withValues(alpha: disabled ? 0.35 : 1),
        shape: RoundedRectangleBorder(
          borderRadius: radius,
          side: bordered && color == null && !disabled
              ? BorderSide(color: accent.withValues(alpha: 0.12))
              : BorderSide.none,
        ),
        child: InkWell(
          onTap: disabled ? null : onPressed,
          customBorder: RoundedRectangleBorder(
            borderRadius: radius,
          ),
          child: Center(
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (busy)
                  SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: onAccent,
                    ),
                  )
                else if (glyph != null)
                  SettingsIcon(
                    glyph!,
                    key: const ValueKey('settingsButtonGlyph'),
                    size: 18,
                    color: onAccent,
                  ),
                if (busy || glyph != null) const SizedBox(width: 8),
                Text(
                  label,
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                    letterSpacing: 0.3,
                    color: onAccent,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class SettingsSecondaryButton extends StatelessWidget {
  const SettingsSecondaryButton({
    required this.label,
    required this.onPressed,
    super.key,
    this.busy = false,
    this.glyph,
    this.danger = false,
    this.dense = false,
  });

  final String label;
  final VoidCallback? onPressed;
  final bool busy;
  final SettingsGlyph? glyph;
  final bool danger;

  /// 行内次操作：高 40，能和 20px 图标、两行文字共用同一组垂直中心。
  final bool dense;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final accent = danger
        ? (theme.brightness == Brightness.dark
            ? const Color(0xFFE08A78)
            : const Color(0xFFB4533F))
        : colors.onSurface.withValues(alpha: 0.82);
    final disabled = onPressed == null || busy;
    final isGlass = DesktopPaperSkinScope.isLiquidGlass(context);
    final isDark = theme.brightness == Brightness.dark;
    final radius = BorderRadius.circular(isGlass ? 12 : 10);

    return SizedBox(
      height: dense ? 40 : 44,
      child: Material(
        color: Colors.transparent,
        borderRadius: radius,
        child: InkWell(
          onTap: disabled ? null : onPressed,
          borderRadius: radius,
          child: DecoratedBox(
            decoration: BoxDecoration(
              borderRadius: radius,
              color: isGlass && !disabled
                  ? Colors.white.withValues(alpha: isDark ? 0.10 : 0.68)
                  : (dense && !disabled
                      ? colors.onSurface.withValues(alpha: 0.035)
                      : null),
              border: Border.all(
                color: disabled
                    ? colors.onSurface.withValues(alpha: 0.06)
                    : isGlass
                        ? (isDark
                            ? Colors.white.withValues(alpha: 0.18)
                            : const Color(0x1E0F172A))
                        : (dense
                            ? colors.onSurface.withValues(alpha: 0.16)
                            : colors.onSurface.withValues(alpha: 0.14)),
              ),
            ),
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: dense ? 8 : 16),
              child: Center(
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (busy)
                      SizedBox(
                        width: 15,
                        height: 15,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: accent,
                        ),
                      )
                    else if (glyph != null)
                      SettingsIcon(
                        glyph!,
                        size: dense ? 16 : 17,
                        color: accent,
                      ),
                    if (busy || glyph != null)
                      const SizedBox(width: SettingsMetrics.controlGap),
                    Flexible(
                      child: Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: dense ? 13.5 : 14.5,
                          fontWeight: dense ? FontWeight.w500 : FontWeight.w400,
                          height: 1.3,
                          color: disabled
                              ? accent.withValues(alpha: 0.38)
                              : accent,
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

/// 行内小转圈：用在「测试连接 / 立即备份」这类行的尾部等待态。
///
/// 尺寸固定 15，和 16px 的 chevron 视觉重量接近，切换时不跳行高。
class SettingsRowSpinner extends StatelessWidget {
  const SettingsRowSpinner({super.key, this.size = 15});

  final double size;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: size,
      height: size,
      child: CircularProgressIndicator(
        strokeWidth: 1.6,
        color: SettingsPalette.accent(context),
      ),
    );
  }
}

/// 细圆头轨道，跟随页面的 accent，不随明亮/暗色主题另换颜色。
/// 数值为空时转入不确定动画；朗读文字交给外层语义节点。
class SettingsProgressBar extends StatelessWidget {
  const SettingsProgressBar({
    required this.value,
    required this.color,
    required this.trackColor,
    this.width = double.infinity,
    this.barHeight = 5,
    super.key,
  });

  final double? value;
  final Color color;
  final Color trackColor;
  final double width;
  final double barHeight;

  @override
  Widget build(BuildContext context) {
    return RepaintBoundary(
      child: SizedBox(
        width: width,
        height: barHeight,
        child: ClipRRect(
          borderRadius: BorderRadius.circular(barHeight / 2),
          child: ColoredBox(
            color: trackColor,
            child: value == null
                ? LinearProgressIndicator(
                    minHeight: barHeight,
                    color: color,
                    backgroundColor: Colors.transparent,
                  )
                : Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: FractionallySizedBox(
                      widthFactor: value!.clamp(0.0, 1.0),
                      heightFactor: 1,
                      child: ColoredBox(color: color),
                    ),
                  ),
          ),
        ),
      ),
    );
  }
}
