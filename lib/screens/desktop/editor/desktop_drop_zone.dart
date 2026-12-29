// WP-05 文件与图片拖拽导入。
//
// 对外接口摘要：
//
// - [DesktopDropCallbacks]：导入结果回调与可注入 IO / 目录解析；宿主只需要关心
//   「图片/附件落盘后的 Markdown」与「.md 文件交由我来询问」两件事。
// - [DesktopDropZone]：包裹编辑区的拖拽接收容器；拖入时显示纸本虚线强调色描边
//   浮层（accent 描边 + 极浅 selectedWash 底，无重灰蒙层），松手后经
//   `desktop_media_import.dart` 的纯逻辑分发落盘。
//
// 本组件不依赖 AppProvider / shell 私有状态；分类、去重、拷贝、文本生成全部走
// `desktop_media_import.dart`，这里只负责接收桌面事件与渲染浮层。

import 'dart:io';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter/material.dart';
import 'package:inkpaper/platform/app_storage.dart';
import 'package:inkpaper/screens/desktop/desktop_style.dart';
import 'package:inkpaper/screens/desktop/editor/desktop_media_import.dart';
import 'package:path/path.dart' as p;

/// 拖拽导入回调集合（全部可空，未提供的分支静默跳过）。
class DesktopDropCallbacks {
  const DesktopDropCallbacks({
    this.onFilesImported,
    this.onMarkdownDropped,
    this.io,
    this.imagesDirResolver,
    this.attachmentsDirResolver,
  });

  /// 图片 / 附件已落盘完成：placed 为逐条结果，insertionMarkdown 为按拖拽
  /// 顺序拼接好的单行 Markdown，宿主在光标处插入即可。
  final void Function(
    List<PlacedMediaFile> placed,
    String insertionMarkdown,
  )? onFilesImported;

  /// 拖入了 `.md` 文件：宿主弹窗询问「插入当前笔记 / 导入为新笔记」，本组件不自动拷入。
  final void Function(List<MediaSourceFile> markdowns)? onMarkdownDropped;

  /// 文件拷贝 IO（默认 dart:io 实现；测试可注入 fake）。
  final MediaImportIO? io;

  /// 图片目录解析（默认 [getAppImagesDirectory]）。
  final Future<Directory> Function()? imagesDirResolver;

  /// 附件目录解析（默认 [defaultAttachmentsDirectory]）。
  final Future<Directory> Function()? attachmentsDirResolver;
}

/// 包裹编辑区的桌面拖拽接收容器。
class DesktopDropZone extends StatefulWidget {
  const DesktopDropZone({
    required this.child,
    required this.callbacks,
    this.enabled = true,
    super.key,
  });

  final Widget child;
  final DesktopDropCallbacks callbacks;
  final bool enabled;

  @override
  State<DesktopDropZone> createState() => _DesktopDropZoneState();
}

class _DesktopDropZoneState extends State<DesktopDropZone> {
  bool _hovering = false;

  Future<void> _onDragDone(DropDoneDetails details) async {
    if (mounted) {
      setState(() => _hovering = false);
    }

    final sources = <MediaSourceFile>[];
    for (final item in details.files) {
      if (item.path.isEmpty) {
        continue;
      }
      try {
        // 拖入的是目录则不参与文件导入。
        if (await FileSystemEntity.isDirectory(item.path)) {
          continue;
        }
        final name = item.name.isEmpty ? p.basename(item.path) : item.name;
        sources.add(MediaSourceFile(path: item.path, name: name));
      } on Object {
        // 忽略无权限、已移动或被占用的文件，避免抛出未捕获异步异常。
      }
    }
    if (sources.isEmpty) {
      return;
    }

    final Directory imagesDir;
    final Directory attachmentsDir;
    final MediaImportPlan plan;
    try {
      imagesDir =
          await (widget.callbacks.imagesDirResolver ?? getAppImagesDirectory)();
      attachmentsDir = await (widget.callbacks.attachmentsDirResolver ??
          defaultAttachmentsDirectory)();

      plan = await planImport(
        sources: sources,
        imagesDir: imagesDir,
        attachmentsDir: attachmentsDir,
        io: widget.callbacks.io ?? const FileSystemMediaImportIO(),
      );
    } on Object {
      return;
    }
    if (!mounted) {
      return;
    }

    if (plan.markdowns.isNotEmpty) {
      widget.callbacks.onMarkdownDropped?.call(plan.markdowns);
    }
    if (plan.placed.isNotEmpty) {
      widget.callbacks.onFilesImported?.call(
        plan.placed,
        plan.insertionMarkdown,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return DropTarget(
      enable: widget.enabled,
      onDragEntered: (_) {
        if (widget.enabled && !_hovering) {
          setState(() => _hovering = true);
        }
      },
      onDragUpdated: (_) {
        if (widget.enabled && !_hovering) {
          setState(() => _hovering = true);
        }
      },
      onDragExited: (_) {
        if (_hovering) {
          setState(() => _hovering = false);
        }
      },
      onDragDone: _onDragDone,
      child: Stack(
        children: [
          widget.child,
          if (_hovering) const _DropOverlay(),
        ],
      ),
    );
  }
}

/// 拖入浮层：12px 内边距 + 圆角 10 的虚线强调色描边，极浅强调色铺底。
class _DropOverlay extends StatelessWidget {
  const _DropOverlay();

  @override
  Widget build(BuildContext context) {
    final accent = DesktopTokens.accent(context);
    final wash = DesktopTokens.selectedWash(context);
    return Positioned.fill(
      child: IgnorePointer(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: CustomPaint(
            painter: _DropOverlayPainter(accent: accent, wash: wash),
          ),
        ),
      ),
    );
  }
}

class _DropOverlayPainter extends CustomPainter {
  _DropOverlayPainter({required this.accent, required this.wash});

  final Color accent;
  final Color wash;

  static const double _dash = 8;
  static const double _gap = 6;
  static const double _strokeWidth = 2;
  static const double _radius = 10;

  @override
  void paint(Canvas canvas, Size size) {
    final rrect = RRect.fromRectAndRadius(
      Offset.zero & size,
      const Radius.circular(_radius),
    );

    canvas.drawRRect(rrect, Paint()..color = wash);

    final border = Paint()
      ..color = accent
      ..style = PaintingStyle.stroke
      ..strokeWidth = _strokeWidth
      ..strokeCap = StrokeCap.round;

    final path = Path()..addRRect(rrect);
    for (final metric in path.computeMetrics()) {
      var distance = 0.0;
      while (distance < metric.length) {
        final end = distance + _dash;
        canvas.drawPath(metric.extractPath(distance, end), border);
        distance = end + _gap;
      }
    }
  }

  @override
  bool shouldRepaint(_DropOverlayPainter oldDelegate) =>
      oldDelegate.accent != accent || oldDelegate.wash != wash;
}
