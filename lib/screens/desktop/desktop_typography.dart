// ============================================================================
// WP-14 · Windows 桌面端字体栈 / 主题排版配置 / 纸本悬浮 Toast
//
// 本文件只提供可装配到桌面主题的纯函数组件与入口，不修改既有
// `desktop_style.dart`；由主控装配期在 `main.dart` / `MaterialApp.theme` 调用：
//
//   final theme = applyDesktopTypography(
//     baseTheme,
//     fontFamily: activeFontFamily,
//   );
//
// Toast 最小接法（主控在 `MaterialApp.builder` 挂根层）：
//
//   final toastController = DesktopToastController();
//   MaterialApp(
//     builder: (context, child) => DesktopToastScope(
//       controller: toastController,
//       child: DesktopToastOverlay(
//         controller: toastController,
//         child: child!,
//       ),
//     ),
//     ...
//   );
//
// 业务侧触发：`DesktopToast.show(context, title: '已保存', ...)`。
// ============================================================================

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:inkpaper/models/app_config_model.dart';
import 'package:inkpaper/models/imported_interface_font.dart';
import 'package:inkpaper/screens/desktop/desktop_liquid_glass.dart';
import 'package:inkpaper/screens/desktop/desktop_style.dart';
import 'package:inkpaper/widgets/settings_icons.dart';
import 'package:inkpaper/widgets/settings_kit.dart';

// ───────────────────────────────────────────────────────────────────────────
// 字体回退栈（Windows ClearType 中英混排）
// ───────────────────────────────────────────────────────────────────────────

/// 界面与正文回退栈：优先用户已下载的思源 / 霞鹜文楷，其次西文界面字体，
/// 最后中文兜底。项目运行时导入的字体由 `interface_font_service` 注册，
/// 装配层可在 [applyDesktopTypography] 传入活动字体名作为首选。
const List<String> kDesktopFontFallback = <String>[
  'Source Han Sans SC',
  'Segoe UI',
  'Microsoft YaHei UI',
  'LXGW WenKai',
  'Source Han Serif SC',
];

/// 衬线 / 宋体回退栈（Windows ClearType 中英混排）。
const List<String> kDesktopSerifFontFallback = <String>[
  'Source Han Serif SC',
  'SimSun',
  'NSimSun',
  'Georgia',
  'Times New Roman',
  'Microsoft YaHei UI',
];

/// 等宽 / 代码回退栈。
const List<String> kDesktopMonoFontFallback = <String>[
  'JetBrains Mono',
  'Cascadia Mono',
  'Consolas',
  'Microsoft YaHei UI',
];

/// 将配置里的字体 ID 解析为桌面端可用的首选字体名与回退栈。
({String? fontFamily, List<String> fallback}) resolveDesktopFontConfig(
  String rawFontFamily,
) {
  final normalized = rawFontFamily.trim();
  if (normalized.isEmpty || normalized == AppConfig.FONT_FAMILY_DEFAULT) {
    return (fontFamily: null, fallback: kDesktopFontFallback);
  }
  if (normalized == AppConfig.FONT_FAMILY_NOTO_SANS) {
    return (
      fontFamily: 'Source Han Sans SC',
      fallback: kDesktopFontFallback,
    );
  }
  if (normalized == AppConfig.FONT_FAMILY_NOTO_SERIF) {
    return (
      fontFamily: 'Source Han Serif SC',
      fallback: kDesktopSerifFontFallback,
    );
  }
  if (normalized.startsWith('imported:')) {
    final candidate = normalized.substring('imported:'.length);
    return (
      fontFamily: ImportedInterfaceFont.parse(candidate)?.family,
      fallback: kDesktopFontFallback,
    );
  }
  final parsed = ImportedInterfaceFont.parse(normalized);
  if (parsed != null) {
    return (
      fontFamily: parsed.family,
      fallback: kDesktopFontFallback,
    );
  }
  return (fontFamily: normalized, fallback: kDesktopFontFallback);
}

/// 把回退栈附加到单个 [TextStyle]；保留原有字族与其余字段。
TextStyle applyDesktopFonts(
  TextStyle? style, {
  String? fontFamily,
  List<String> fallback = kDesktopFontFallback,
}) {
  final base = style ?? const TextStyle();
  return base.copyWith(
    fontFamily: fontFamily ?? base.fontFamily,
    fontFamilyFallback: fallback,
  );
}

/// 为整组 [TextTheme] 附加桌面回退栈；[base] 为空时使用 Material 默认文本主题。
TextTheme buildDesktopTextTheme(
  TextTheme? base, {
  String? fontFamily,
  List<String> fallback = kDesktopFontFallback,
}) {
  TextStyle? apply(TextStyle? style) => applyDesktopFonts(
        style,
        fontFamily: fontFamily,
        fallback: fallback,
      );
  final source = base ?? const TextTheme();
  return TextTheme(
    displayLarge: apply(source.displayLarge),
    displayMedium: apply(source.displayMedium),
    displaySmall: apply(source.displaySmall),
    headlineLarge: apply(source.headlineLarge),
    headlineMedium: apply(source.headlineMedium),
    headlineSmall: apply(source.headlineSmall),
    titleLarge: apply(source.titleLarge),
    titleMedium: apply(source.titleMedium),
    titleSmall: apply(source.titleSmall),
    bodyLarge: apply(source.bodyLarge),
    bodyMedium: apply(source.bodyMedium),
    bodySmall: apply(source.bodySmall),
    labelLarge: apply(source.labelLarge),
    labelMedium: apply(source.labelMedium),
    labelSmall: apply(source.labelSmall),
  );
}

/// 6px 细纸本滚动条：无轨道底色，拇指 onSurface 18%，拖拽 32%，圆角 3px。
ScrollbarThemeData desktopPaperScrollbarTheme(ColorScheme scheme) {
  Color thumb(bool dragging) =>
      scheme.onSurface.withValues(alpha: dragging ? 0.32 : 0.18);
  return ScrollbarThemeData(
    thickness: WidgetStateProperty.all<double>(6),
    radius: const Radius.circular(3),
    thumbColor: WidgetStateProperty.resolveWith<Color?>(
      (states) => thumb(states.contains(WidgetState.dragged)),
    ),
    trackColor: WidgetStateProperty.all<Color?>(Colors.transparent),
    trackBorderColor: WidgetStateProperty.all<Color?>(Colors.transparent),
    minThumbLength: 40,
    crossAxisMargin: 0,
    mainAxisMargin: 0,
  );
}

/// 把桌面排版 / 滚动条 / 纸本克制取向装配到既有主题：
/// * 附加中英混排回退栈；
/// * 6px 细纸本滚动条（可由 [scrollbarTheme] 覆盖）；
/// * 禁用 Material 水波纹（[NoSplash.splashFactory]）；
/// * 标准桌面视觉密度。
ThemeData applyDesktopTypography(
  ThemeData base, {
  String? fontFamily,
  List<String> fallback = kDesktopFontFallback,
  ScrollbarThemeData? scrollbarTheme,
}) {
  final textTheme = buildDesktopTextTheme(
    base.textTheme,
    fontFamily: fontFamily,
    fallback: fallback,
  );
  final primaryTextTheme = buildDesktopTextTheme(
    base.primaryTextTheme,
    fontFamily: fontFamily,
    fallback: fallback,
  );
  return base.copyWith(
    textTheme: textTheme,
    primaryTextTheme: primaryTextTheme,
    scrollbarTheme:
        scrollbarTheme ?? desktopPaperScrollbarTheme(base.colorScheme),
    visualDensity: VisualDensity.standard,
    splashFactory: NoSplash.splashFactory,
    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
  );
}

// ───────────────────────────────────────────────────────────────────────────
// 纸本悬浮 Toast（右下角，替代底部全宽黑 SnackBar）
// ───────────────────────────────────────────────────────────────────────────

/// Toast 语义类型。
enum DesktopToastLevel {
  info,
  success,
  warning,
  error,
}

/// 单条 Toast 条目（不可变）。
class DesktopToastEntry {
  const DesktopToastEntry({
    required this.id,
    required this.title,
    this.description,
    this.level = DesktopToastLevel.info,
    this.actionLabel,
    this.onAction,
    this.duration = const Duration(milliseconds: 2500),
  });

  final String id;
  final String title;
  final String? description;
  final DesktopToastLevel level;
  final String? actionLabel;
  final VoidCallback? onAction;
  final Duration duration;
}

/// Toast 控制器：持有条目队列，负责堆叠上限与手动关闭。
///
/// 自动消失由条目卡片按 [DesktopToastEntry.duration] 自行计时（悬停暂停），
/// 到时回调 [dismiss]；控制器不依赖平台通道 / SharedPreferences。
class DesktopToastController extends ChangeNotifier {
  DesktopToastController({this.maxEntries = 3});

  /// 同时保留的最大条目数；超出时移除最旧一条。
  final int maxEntries;

  final List<DesktopToastEntry> _entries = <DesktopToastEntry>[];

  /// 当前条目（不可变视图，最新在末尾）。
  List<DesktopToastEntry> get entries =>
      List<DesktopToastEntry>.unmodifiable(_entries);

  /// 弹出一条 Toast，返回条目 id。
  String show({
    required String title,
    String? description,
    DesktopToastLevel level = DesktopToastLevel.info,
    String? actionLabel,
    VoidCallback? onAction,
    Duration? duration,
  }) {
    final id = _nextId();
    _entries.add(
      DesktopToastEntry(
        id: id,
        title: title,
        description: description,
        level: level,
        actionLabel: actionLabel,
        onAction: onAction,
        duration: duration ?? const Duration(milliseconds: 2500),
      ),
    );
    while (_entries.length > maxEntries) {
      _entries.removeAt(0);
    }
    notifyListeners();
    return id;
  }

  /// 手动关闭指定条目。
  void dismiss(String id) {
    final before = _entries.length;
    _entries.removeWhere((entry) => entry.id == id);
    if (_entries.length != before) {
      notifyListeners();
    }
  }

  /// 关闭全部条目。
  void dismissAll() {
    if (_entries.isEmpty) {
      return;
    }
    _entries.clear();
    notifyListeners();
  }

  int _sequence = 0;

  String _nextId() {
    _sequence++;
    return 'desktop-toast-$_sequence';
  }
}

/// 向子树提供 [DesktopToastController]，供 `DesktopToast.show` 静态入口查找。
class DesktopToastScope extends InheritedWidget {
  const DesktopToastScope({
    required this.controller,
    required super.child,
    super.key,
  });

  final DesktopToastController controller;

  static DesktopToastController? of(BuildContext context) => context
      .dependOnInheritedWidgetOfExactType<DesktopToastScope>()
      ?.controller;

  @override
  bool updateShouldNotify(DesktopToastScope oldWidget) =>
      oldWidget.controller != controller;
}

/// 纸本右下角悬浮 Toast 宿主：用 [Stack] 包裹应用主体，条目浮于右下。
class DesktopToastOverlay extends StatelessWidget {
  const DesktopToastOverlay({
    required this.controller,
    required this.child,
    super.key,
  });

  final DesktopToastController controller;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    // 常规场景（页面内 / MaterialApp.home）已有 Navigator 提供的 Overlay；
    // 挂在 MaterialApp.builder 时位于 Navigator 之上，Toast 内的 Tooltip 会
    // 找不到 Overlay 祖先，因此这里补一层本地 Overlay 承载宿主与提示层。
    if (Overlay.maybeOf(context) != null) {
      return _buildStack();
    }
    return _DesktopToastOverlayHost(controller: controller, child: child);
  }

  Widget _buildStack() {
    return Stack(
      children: <Widget>[
        child,
        Positioned(
          right: 20,
          bottom: 20,
          child: ListenableBuilder(
            listenable: controller,
            builder: (context, _) => _buildEntries(),
          ),
        ),
      ],
    );
  }

  Widget _buildEntries() {
    final entries = controller.entries;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.end,
      children: <Widget>[
        for (final entry in entries)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: _DesktopToastCard(
              key: ValueKey<String>(entry.id),
              entry: entry,
              onDismiss: () => controller.dismiss(entry.id),
            ),
          ),
      ],
    );
  }
}

/// 在没有外层 Overlay 的根 builder 场景中，自建一层 Overlay 承载 Toast。
class _DesktopToastOverlayHost extends StatefulWidget {
  const _DesktopToastOverlayHost({
    required this.controller,
    required this.child,
  });

  final DesktopToastController controller;
  final Widget child;

  @override
  State<_DesktopToastOverlayHost> createState() =>
      _DesktopToastOverlayHostState();
}

class _DesktopToastOverlayHostState extends State<_DesktopToastOverlayHost> {
  late final OverlayEntry _entry;

  @override
  void initState() {
    super.initState();
    _entry = OverlayEntry(builder: _buildOverlayEntry);
  }

  @override
  void didUpdateWidget(covariant _DesktopToastOverlayHost oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.controller, widget.controller) ||
        !identical(oldWidget.child, widget.child)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          _entry.markNeedsBuild();
        }
      });
    }
  }

  @override
  void dispose() {
    _entry
      ..remove()
      ..dispose();
    super.dispose();
  }

  Widget _buildOverlayEntry(BuildContext context) {
    final controller = widget.controller;
    return Stack(
      children: <Widget>[
        widget.child,
        Positioned(
          right: 20,
          bottom: 20,
          child: ListenableBuilder(
            listenable: controller,
            builder: (context, _) {
              final entries = controller.entries;
              return Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.end,
                children: <Widget>[
                  for (final entry in entries)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: _DesktopToastCard(
                        key: ValueKey<String>(entry.id),
                        entry: entry,
                        onDismiss: () => controller.dismiss(entry.id),
                      ),
                    ),
                ],
              );
            },
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return Overlay(
      initialEntries: <OverlayEntry>[_entry],
    );
  }
}

class _DesktopToastCard extends StatefulWidget {
  const _DesktopToastCard({
    required this.entry,
    required this.onDismiss,
    super.key,
  });

  final DesktopToastEntry entry;
  final VoidCallback onDismiss;

  @override
  State<_DesktopToastCard> createState() => _DesktopToastCardState();
}

class _DesktopToastCardState extends State<_DesktopToastCard> {
  Timer? _timer;
  late Duration _remaining;
  DateTime? _endsAt;
  bool _opening = false;

  @override
  void initState() {
    super.initState();
    _remaining = widget.entry.duration;
    _schedule(_remaining);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        setState(() => _opening = true);
      }
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  void _schedule(Duration remaining) {
    _timer?.cancel();
    _endsAt = DateTime.now().add(remaining);
    _timer = Timer(remaining, widget.onDismiss);
  }

  void _pause() {
    _timer?.cancel();
    final endsAt = _endsAt;
    if (endsAt != null) {
      _remaining = endsAt.difference(DateTime.now());
      if (_remaining.isNegative) {
        _remaining = Duration.zero;
      }
    }
  }

  void _resume() {
    _schedule(_remaining);
  }

  ({SettingsGlyph glyph, Color color}) _resolveIcon(BuildContext context) {
    switch (widget.entry.level) {
      case DesktopToastLevel.info:
        return (
          glyph: SettingsGlyph.info,
          color: DesktopTokens.accent(context),
        );
      case DesktopToastLevel.success:
        return (
          glyph: SettingsGlyph.checkCircle,
          color: DesktopTokens.accent(context),
        );
      case DesktopToastLevel.warning:
        return (
          glyph: SettingsGlyph.warning,
          color: DesktopTokens.warning(context),
        );
      case DesktopToastLevel.error:
        return (
          glyph: SettingsGlyph.error,
          color: DesktopTokens.danger(context),
        );
    }
  }

  @override
  Widget build(BuildContext context) {
    final icon = _resolveIcon(context);
    final colors = Theme.of(context).colorScheme;
    final isGlass = DesktopTokens.isLiquidGlass(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final hasAction = widget.entry.actionLabel != null &&
        widget.entry.actionLabel!.isNotEmpty;

    final cardContent = Padding(
      padding: const EdgeInsets.fromLTRB(14, 12, 10, 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.only(top: 1),
            child: SettingsIcon(
              icon.glyph,
              size: 17,
              color: icon.color,
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Text(
                  widget.entry.title,
                  style: DesktopText.body(context),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                if (widget.entry.description != null &&
                    widget.entry.description!.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(
                      widget.entry.description!,
                      style: DesktopText.meta(context),
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                if (hasAction)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: _ToastActionButton(
                      label: widget.entry.actionLabel!,
                      onTap: () {
                        widget.entry.onAction?.call();
                        widget.onDismiss();
                      },
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 6),
          Tooltip(
            message: '关闭',
            child: Semantics(
              button: true,
              label: '关闭提示',
              child: Material(
                color: Colors.transparent,
                borderRadius: BorderRadius.circular(8),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  mouseCursor: SystemMouseCursors.click,
                  hoverColor: DesktopTokens.hover(context),
                  onTap: widget.onDismiss,
                  child: const SizedBox(
                    width: 26,
                    height: 26,
                    child: Center(
                      child: SettingsIcon(
                        SettingsGlyph.close,
                        size: 14,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );

    return MouseRegion(
      onEnter: (_) => _pause(),
      onExit: (_) => _resume(),
      child: TweenAnimationBuilder<double>(
        tween: Tween<double>(begin: 0.96, end: 1),
        duration: const Duration(milliseconds: 150),
        curve: Curves.easeOutCubic,
        builder: (context, scale, child) => Opacity(
          opacity: _opening ? 1 : 0,
          child: Transform.translate(
            offset: Offset(0, _opening ? 0 : 6),
            child: Transform.scale(scale: scale, child: child),
          ),
        ),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 340),
          child: isGlass
              ? LiquidGlassSurface(
                  borderRadius: 14,
                  tintColor: isDark
                      ? const Color(0xD2181B24)
                      : const Color(0xD6FFFFFF),
                  shadows: isDark
                      ? DesktopDarkLiquidGlassTokens.floatingPillShadow
                      : DesktopLiquidGlassTokens.floatingPillShadow,
                  enableCursorSpecular: false,
                  child: cardContent,
                )
              : DecoratedBox(
                  decoration: BoxDecoration(
                    color: DesktopTokens.elevatedSurface(context),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: SettingsPalette.divider(context)),
                    boxShadow: <BoxShadow>[
                      BoxShadow(
                        color: colors.onSurface.withValues(alpha: 0.12),
                        blurRadius: 16,
                        offset: const Offset(0, 6),
                      ),
                    ],
                  ),
                  child: cardContent,
                ),
        ),
      ),
    );
  }
}

class _ToastActionButton extends StatelessWidget {
  const _ToastActionButton({required this.label, required this.onTap});

  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.transparent,
      borderRadius: BorderRadius.circular(6),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        mouseCursor: SystemMouseCursors.click,
        hoverColor: DesktopTokens.hover(context),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 3),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
              color: DesktopTokens.accent(context),
            ),
          ),
        ),
      ),
    );
  }
}

/// 静态便捷入口：经 [DesktopToastScope] 查找控制器并弹出 Toast。
///
/// 未挂载 scope 时返回 `null`（装配层可回退到既有通知通道）。
abstract final class DesktopToast {
  static String? show(
    BuildContext context, {
    required String title,
    String? description,
    DesktopToastLevel level = DesktopToastLevel.info,
    String? actionLabel,
    VoidCallback? onAction,
    Duration? duration,
  }) {
    final controller = DesktopToastScope.of(context);
    if (controller == null) {
      return null;
    }
    return controller.show(
      title: title,
      description: description,
      level: level,
      actionLabel: actionLabel,
      onAction: onAction,
      duration: duration,
    );
  }
}
