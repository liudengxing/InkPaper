// WP-05 桌面内联图片灯箱。
//
// 对外接口摘要：
//
// - [showDesktopImageLightbox]：入口函数；给定本地绝对路径或 `file://` URI 即可打开。
// - [DesktopImageLightbox]：灯箱本体（StatefulWidget），可被 Widget 测试直接泵入。
// - [LightboxPlatformAdapters]：平台 IO 注入（读字节 / 资源管理器定位 / 另存为 /
//   复制图片）；默认实现走 dart:io 与 pasteboard，异常安全失败，不抛到 UI 层。
//
// 交互：滚轮缩放（25%–800%）、1:1、适应窗口、顺时针旋转 90°、Esc 关闭、
// 点击遮罩关闭；底部轻量工具条含「在资源管理器中显示 / 另存为 / 复制图片」。
// 图标全部使用 [SettingsGlyph] 线框图标，色彩与字号取自 DesktopTokens /
// DesktopText / SettingsPalette。

import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:inkpaper/platform/app_storage.dart';
import 'package:inkpaper/platform/desktop_clipboard_service.dart';
import 'package:inkpaper/screens/desktop/desktop_style.dart';
import 'package:inkpaper/screens/desktop/editor/desktop_live_editor.dart';
import 'package:inkpaper/utils/attachment_cache.dart';
import 'package:inkpaper/utils/local_file_uri.dart';
import 'package:inkpaper/widgets/settings_icons.dart';
import 'package:inkpaper/widgets/settings_kit.dart';
import 'package:path/path.dart' as p;

/// 缩放上下限：25% – 800%。
const double _minScale = 0.25;
const double _maxScale = 8.0;

/// 灯箱平台 IO 注入。所有回调可空；未提供时走默认实现。
class LightboxPlatformAdapters {
  const LightboxPlatformAdapters({
    this.readBytes,
    this.revealInExplorer,
    this.saveAs,
    this.copyImage,
  });

  /// 读取本地图片字节；返回 `null` 表示读取失败。
  final Future<Uint8List?> Function(String localPath)? readBytes;

  /// 在系统资源管理器中定位该文件。
  final Future<void> Function(String localPath)? revealInExplorer;

  /// 另存为到用户可访问的位置；默认落到应用数据目录的 `lightbox_exports/`。
  final Future<void> Function(String localPath)? saveAs;

  /// 复制图片字节到系统剪贴板；返回是否成功。
  final Future<bool> Function(Uint8List bytes)? copyImage;
}

/// 打开桌面纸本灯箱。[imagePathOrUri] 支持普通绝对路径与 `file://` URI。
Future<void> showDesktopImageLightbox(
  BuildContext context, {
  required String imagePathOrUri,
  String? title,
  LightboxPlatformAdapters? adapters,
}) {
  return Navigator.of(context).push<void>(
    PageRouteBuilder<void>(
      opaque: false,
      barrierColor: Colors.transparent,
      pageBuilder: (_, __, ___) => DesktopImageLightbox(
        imagePathOrUri: imagePathOrUri,
        title: title,
        adapters: adapters,
      ),
    ),
  );
}

/// 灯箱本体。
class DesktopImageLightbox extends StatefulWidget {
  const DesktopImageLightbox({
    required this.imagePathOrUri,
    this.title,
    this.adapters,
    super.key,
  });

  final String imagePathOrUri;
  final String? title;
  final LightboxPlatformAdapters? adapters;

  @override
  State<DesktopImageLightbox> createState() => DesktopImageLightboxState();
}

/// 公开状态便于 Widget 测试断言缩放 / 旋转结果。
class DesktopImageLightboxState extends State<DesktopImageLightbox> {
  late String _localPath;
  Uint8List? _bytes;
  bool _loading = true;
  double _scale = 1;
  int _rotationTurns = 0;

  /// 当前缩放比例。
  double get scale => _scale;

  /// 当前顺时针旋转圈数（0–3，每圈 90°）。
  int get rotationTurns => _rotationTurns;

  /// 图片字节是否已加载成功。
  bool get hasImage => _bytes != null;

  @override
  void initState() {
    super.initState();
    _localPath = resolveDesktopLocalImageFile(widget.imagePathOrUri)?.path ??
        localPathFromFileUri(widget.imagePathOrUri);
    unawaited(_load());
    ServicesBinding.instance.keyboard.addHandler(_onKeyEvent);
  }

  @override
  void dispose() {
    ServicesBinding.instance.keyboard.removeHandler(_onKeyEvent);
    super.dispose();
  }

  /// 全局键盘回调：不依赖控件焦点，Esc 关闭灯箱（仅当灯箱本身位于栈顶）。
  bool _onKeyEvent(KeyEvent event) {
    if (mounted &&
        (ModalRoute.of(context)?.isCurrent ?? true) &&
        event is KeyDownEvent &&
        event.logicalKey == LogicalKeyboardKey.escape) {
      _close();
      return true;
    }
    return false;
  }

  Future<void> _load() async {
    final reader = widget.adapters?.readBytes ?? _defaultReadBytes;
    if (widget.adapters?.readBytes == null) {
      await AttachmentCache.instance.prepare();
      final resolved = resolveDesktopLocalImageFile(widget.imagePathOrUri);
      if (resolved != null) {
        _localPath = resolved.path;
      }
    }
    final bytes = await reader(_localPath);
    if (!mounted) {
      return;
    }
    setState(() {
      _bytes = bytes;
      _loading = false;
    });
  }

  void _close() {
    Navigator.of(context).maybePop();
  }

  void _zoomActual() {
    setState(() {
      _scale = 1;
    });
  }

  void _fitWindow() {
    setState(() {
      _scale = 1;
      _rotationTurns = 0;
    });
  }

  void _rotate() {
    setState(() {
      _rotationTurns = (_rotationTurns + 1) % 4;
    });
  }

  void _zoomBy(double factor) {
    final next = (_scale * factor).clamp(_minScale, _maxScale);
    setState(() {
      _scale = next;
    });
  }

  Future<void> _reveal() async {
    final action = widget.adapters?.revealInExplorer ?? _defaultReveal;
    await action(_localPath);
  }

  Future<void> _saveAs() async {
    final action = widget.adapters?.saveAs ?? _defaultSaveAs;
    await action(_localPath);
  }

  Future<void> _copy() async {
    final bytes = _bytes;
    if (bytes == null) {
      return;
    }
    final action = widget.adapters?.copyImage ?? _defaultCopy;
    await action(bytes);
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final title = widget.title ?? p.basename(_localPath);

    return Scaffold(
      backgroundColor: scheme.surface.withValues(alpha: 0.97),
      body: Listener(
        onPointerSignal: (event) {
          if (_bytes != null && event is PointerScrollEvent) {
            final factor = math.exp(-event.scrollDelta.dy / 180);
            _zoomBy(factor);
          }
        },
        child: Stack(
          children: [
            // 遮罩层：点击空白处关闭；图片区域自行吞掉点击。
            GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: _close,
              child: const SizedBox.expand(),
            ),
            _buildImageArea(context),
            _buildTopBar(context, title),
            _buildToolbar(context),
          ],
        ),
      ),
    );
  }

  Widget _buildImageArea(BuildContext context) {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }
    final bytes = _bytes;
    if (bytes == null) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SettingsIcon(
              SettingsGlyph.image,
              size: 34,
              color: DesktopTokens.faint(context),
            ),
            const SizedBox(height: 12),
            Text('图片加载失败', style: DesktopText.body(context)),
          ],
        ),
      );
    }

    return Center(
      child: GestureDetector(
        onTap: () {},
        child: Transform.rotate(
          angle: _rotationTurns * math.pi / 2,
          child: Transform.scale(
            scale: _scale,
            child: Image.memory(bytes, fit: BoxFit.contain),
          ),
        ),
      ),
    );
  }

  Widget _buildTopBar(BuildContext context, String title) {
    return Positioned(
      top: 0,
      left: 0,
      right: 0,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 16, 16, 16),
        child: Row(
          children: [
            Expanded(
              child: Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: DesktopText.title(context),
              ),
            ),
            _LightboxToolButton(
              tooltip: '关闭 (Esc)',
              onTap: _close,
              glyph: SettingsGlyph.close,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildToolbar(BuildContext context) {
    return Positioned(
      bottom: 20,
      left: 0,
      right: 0,
      child: Center(
        child: Material(
          color: Theme.of(context).colorScheme.surface,
          borderRadius: BorderRadius.circular(10),
          child: Container(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: DesktopTokens.hairline(context)),
              boxShadow: [
                BoxShadow(
                  color: Theme.of(context)
                      .colorScheme
                      .onSurface
                      .withValues(alpha: 0.12),
                  blurRadius: 20,
                  offset: const Offset(0, 8),
                ),
              ],
            ),
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                _LightboxToolButton(
                  tooltip: '放大',
                  onTap: () => _zoomBy(1.2),
                  glyph: SettingsGlyph.zoomIn,
                ),
                _LightboxToolButton(
                  tooltip: '缩小',
                  onTap: () => _zoomBy(1 / 1.2),
                  glyph: SettingsGlyph.zoomOut,
                ),
                _LightboxToolButton(
                  tooltip: '实际大小',
                  onTap: _zoomActual,
                  label: '1:1',
                ),
                _LightboxToolButton(
                  tooltip: '适应窗口',
                  onTap: _fitWindow,
                  glyph: SettingsGlyph.fitWindow,
                ),
                _LightboxToolButton(
                  tooltip: '顺时针旋转 90°',
                  onTap: _rotate,
                  glyph: SettingsGlyph.rotateCw,
                ),
                const _ToolbarDivider(),
                _LightboxToolButton(
                  tooltip: '在资源管理器中显示',
                  onTap: () => unawaited(_reveal()),
                  glyph: SettingsGlyph.folder,
                ),
                _LightboxToolButton(
                  tooltip: '另存为',
                  onTap: () => unawaited(_saveAs()),
                  glyph: SettingsGlyph.download,
                ),
                _LightboxToolButton(
                  tooltip: '复制图片',
                  onTap: () => unawaited(_copy()),
                  glyph: SettingsGlyph.copy,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 工具条按钮：线框图标（或文字标签）+ hover 微底 + tooltip，点击光标跟随 InkWell。
class _LightboxToolButton extends StatelessWidget {
  const _LightboxToolButton({
    required this.tooltip,
    required this.onTap,
    this.glyph,
    this.label,
  });

  final String tooltip;
  final VoidCallback onTap;
  final SettingsGlyph? glyph;
  final String? label;

  @override
  Widget build(BuildContext context) {
    final iconColor = SettingsPalette.icon(context);
    return Tooltip(
      message: tooltip,
      waitDuration: const Duration(milliseconds: 450),
      child: Semantics(
        button: true,
        label: tooltip,
        child: Material(
          color: Colors.transparent,
          borderRadius: BorderRadius.circular(8),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onTap,
            mouseCursor: SystemMouseCursors.click,
            hoverColor: DesktopTokens.hover(context),
            borderRadius: BorderRadius.circular(8),
            child: SizedBox(
              width: 34,
              height: 32,
              child: Center(
                child: glyph != null
                    ? SettingsIcon(glyph!, size: 18, color: iconColor)
                    : Text(
                        label ?? '',
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          color: iconColor,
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

class _ToolbarDivider extends StatelessWidget {
  const _ToolbarDivider();

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 1,
      height: 16,
      margin: const EdgeInsets.symmetric(horizontal: 6),
      color: DesktopTokens.hairline(context),
    );
  }
}

// ── 默认平台 IO（异常安全失败，不抛到 UI 层）──────────────────────────────────

Future<Uint8List?> _defaultReadBytes(String localPath) async {
  try {
    return await File(localPath).readAsBytes();
  } on Object catch (_) {
    return null;
  }
}

Future<void> _defaultReveal(String localPath) async {
  try {
    if (Platform.isWindows) {
      await Process.run('explorer', ['/select,', localPath]);
    } else if (Platform.isMacOS) {
      await Process.run('open', ['-R', localPath]);
    } else {
      await Process.run('xdg-open', [localPath]);
    }
  } on Object catch (_) {
    // 资源管理器定位失败不阻断灯箱。
  }
}

Future<void> _defaultSaveAs(String localPath) async {
  try {
    final root = await getAppDataDirectory();
    final exportsDir = Directory(p.join(root.path, 'lightbox_exports'));
    if (!await exportsDir.exists()) {
      await exportsDir.create(recursive: true);
    }
    final baseName = p.basenameWithoutExtension(localPath);
    final ext = p.extension(localPath);
    var dest = p.join(exportsDir.path, p.basename(localPath));
    var suffix = 1;
    while (await File(dest).exists()) {
      dest = p.join(exportsDir.path, '${baseName}_$suffix$ext');
      suffix++;
    }
    await File(localPath).copy(dest);
  } on Object catch (_) {
    // 另存为失败由宿主后续接入文件选择器；这里静默兜底。
  }
}

Future<bool> _defaultCopy(Uint8List bytes) async {
  try {
    await const PasteboardClipboardAdapter().writeImageBytes(bytes);
    return true;
  } on Object catch (_) {
    return false;
  }
}
