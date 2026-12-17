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
  });

  /// 组标题；为 null 时只渲染行，不带标题（用于承接上一组的补充说明）。
  final String? title;
  final List<Widget> children;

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
    return Padding(
      padding: const EdgeInsets.only(top: SettingsMetrics.sectionGap),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (title != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(
                4,
                0,
                4,
                SettingsMetrics.titleToFirstRow,
              ),
              child: Text(
                title,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  letterSpacing: 0.75,
                  color: SettingsPalette.sectionTitle(context),
                ),
              ),
            ),
          ...rows,
        ],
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
    return Transform.scale(
      scale: 0.8,
      alignment: AlignmentDirectional.centerEnd,
      transformHitTests: false,
      child: Switch(
        value: value,
        onChanged: onChanged,
        materialTapTargetSize: MaterialTapTargetSize.padded,
        thumbColor: const WidgetStatePropertyAll(Color(0xFFFFFDF8)),
        thumbIcon: const WidgetStatePropertyAll(Icon(null)),
        trackColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.selected)) {
            return isDark ? const Color(0xFF4FB394) : colors.primary;
          }
          return colors.onSurface.withValues(alpha: 0.14);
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

    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 14, 4, 0),
      child: Container(
        padding: const EdgeInsets.fromLTRB(13, 10, 12, 10),
        decoration: BoxDecoration(
          color: accent.withValues(alpha: 0.05),
          borderRadius: BorderRadius.circular(2),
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
    final borderColor = colors.onSurface.withValues(alpha: 0.12);
    final accent = SettingsPalette.accent(context);

    OutlineInputBorder border(Color color, [double width = 1]) =>
        OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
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
                fillColor: colors.onSurface.withValues(alpha: 0.022),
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
class SettingsPrimaryButton extends StatelessWidget {
  const SettingsPrimaryButton({
    required this.label,
    required this.onPressed,
    super.key,
    this.busy = false,
    this.glyph,
  });

  final String label;
  final VoidCallback? onPressed;
  final bool busy;
  final SettingsGlyph? glyph;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final accent = SettingsPalette.accent(context);
    final onAccent = theme.brightness == Brightness.dark
        ? const Color(0xFF0E1512)
        : Colors.white;
    final disabled = onPressed == null || busy;

    return SizedBox(
      height: 48,
      child: Material(
        color: disabled ? accent.withValues(alpha: 0.35) : accent,
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          onTap: disabled ? null : onPressed,
          borderRadius: BorderRadius.circular(10),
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
                  SettingsIcon(glyph!, size: 18, color: onAccent),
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

/// 次操作按钮：1px 描边，用在主按钮上方（测试连接、立即备份等）。
class SettingsSecondaryButton extends StatelessWidget {
  const SettingsSecondaryButton({
    required this.label,
    required this.onPressed,
    super.key,
    this.busy = false,
    this.glyph,
    this.danger = false,
  });

  final String label;
  final VoidCallback? onPressed;
  final bool busy;
  final SettingsGlyph? glyph;
  final bool danger;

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

    return SizedBox(
      height: 44,
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          onTap: disabled ? null : onPressed,
          borderRadius: BorderRadius.circular(10),
          child: DecoratedBox(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(10),
              border: Border.all(
                color: colors.onSurface.withValues(alpha: 0.14),
              ),
            ),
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
                    SettingsIcon(glyph!, size: 17, color: accent),
                  if (busy || glyph != null) const SizedBox(width: 8),
                  Text(
                    label,
                    style: TextStyle(
                      fontSize: 14.5,
                      color: disabled ? accent.withValues(alpha: 0.38) : accent,
                    ),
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
