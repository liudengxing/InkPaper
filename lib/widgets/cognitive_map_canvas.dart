import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' show PointMode;

import 'package:flutter/material.dart';
import 'package:inkpaper/models/cognitive_map_models.dart';
import 'package:inkpaper/widgets/cognitive_map_terrain.dart';

/// 认知地图画布的视图控制。
///
/// 画布自己持有 [TransformationController]，页面只通过这里下指令（回到全览、
/// 放大缩小），不直接碰矩阵，避免两处同时改相机。
class CognitiveMapController {
  _CognitiveMapCanvasState? _state;

  /// 当前缩放倍数，1 表示全览。
  double get scale => _state?._scale ?? 1;

  /// 是否还在全览位置（没有放大也没有拖走）。
  bool get isOverview => _state?._scale == null || scale <= 1.01;

  /// 回到全览：视口复位到初始位置与比例。
  void resetViewport() => _state?._fit();

  /// 以视口中心为焦点缩放，[factor] 大于 1 放大。
  void zoomBy(double factor) => _state?._zoomBy(factor);
}

/// 认知地图画布。
///
/// 只负责「把快照画出来 + 接手势」，不读库、不算主题：
/// - 主题区域用灰阶地形表示，笔记密集处颜色更深；
/// - 缩到全览时优先显示主题名与计数，放大后单条笔记点才可点；
/// - 切月份、切标签只显示符合条件的笔记，笔记坐标沿用快照；
/// - 绘制前先按视口裁剪，再按屏幕密度合并，避免大库逐点铺满。
class CognitiveMapCanvas extends StatefulWidget {
  const CognitiveMapCanvas({
    required this.data,
    required this.selectedThemeId,
    required this.onSelectTheme,
    required this.onSelectNote,
    required this.semanticsLabel,
    this.monthKey,
    this.tag,
    this.hiddenNoteIds = const <String>{},
    this.controller,
    super.key,
  });

  final CognitiveMapData data;

  /// 当前月份范围，null 表示全部时间。
  final String? monthKey;

  /// 当前标签范围，null 表示不限标签。
  final String? tag;

  /// 高亮的主题。
  final String? selectedThemeId;

  /// 已被删除、不该再出现在图上的笔记。
  final Set<String> hiddenNoteIds;

  final ValueChanged<String> onSelectTheme;
  final ValueChanged<String> onSelectNote;
  final String semanticsLabel;
  final CognitiveMapController? controller;

  /// 浅色纸面与深色纸面，和随机漫步保持同一套纸色。
  static Color paperColor(ThemeData theme) =>
      theme.brightness == Brightness.dark
          ? const Color(0xFF191D1C)
          : const Color(0xFFF7F6F1);

  @override
  State<CognitiveMapCanvas> createState() => _CognitiveMapCanvasState();
}

class _CognitiveMapCanvasState extends State<CognitiveMapCanvas>
    with SingleTickerProviderStateMixin {
  /// 全览就是 1 倍：场景与视口等大。
  static const _minScale = 1.0;
  static const _maxScale = 5.0;

  /// 场景四周留白，让最外圈的点不贴着屏幕边。
  static const _padding = 34.0;

  /// 主题名开始变淡 / 完全让位的缩放点。
  static const _labelFadeStart = 1.55;
  static const _labelFadeEnd = 2.45;

  /// 超过这个倍数就认为「已经放大」，点按优先命中单条笔记。
  static const _noteFirstScale = 1.9;

  final _camera = TransformationController();
  late final AnimationController _motion = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 260),
  )..addListener(_step);
  Matrix4Tween? _flight;

  Size _viewport = Size.zero;
  var _dirty = true;

  /// 归一化坐标投影到场景后的位置，按笔记 ID 索引。
  Map<String, Offset> _positions = const <String, Offset>{};

  List<CognitiveMapPoint> _visiblePoints = const <CognitiveMapPoint>[];
  var _hiddenAtLayout = const <String>{};

  List<_Blob> _blobs = const <_Blob>[];
  Map<String, TextPainter> _cachedLabels = const <String, TextPainter>{};
  List<_Blob>? _labelSourceBlobs;
  TextScaler? _labelScaler;
  TextDirection? _labelDirection;
  Color? _labelInk;
  String? _labelFontFamily;

  double? get _scale =>
      _viewport.isEmpty ? null : _camera.value.getMaxScaleOnAxis();

  @override
  void initState() {
    super.initState();
    widget.controller?._state = this;
  }

  @override
  void didUpdateWidget(CognitiveMapCanvas oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.controller, widget.controller)) {
      if (identical(oldWidget.controller?._state, this)) {
        oldWidget.controller?._state = null;
      }
      widget.controller?._state = this;
    }
    if (!identical(oldWidget.data, widget.data) ||
        oldWidget.monthKey != widget.monthKey ||
        oldWidget.tag != widget.tag ||
        !_sameIds(_hiddenAtLayout, widget.hiddenNoteIds)) {
      _dirty = true;
    }
  }

  @override
  void dispose() {
    if (identical(widget.controller?._state, this)) {
      widget.controller?._state = null;
    }
    _disposeLabels();
    _motion.dispose();
    _camera.dispose();
    super.dispose();
  }

  void _disposeLabels() {
    for (final painter in _cachedLabels.values) {
      painter.dispose();
    }
    _cachedLabels = const <String, TextPainter>{};
    _labelSourceBlobs = null;
  }

  static bool _sameIds(Set<String> left, Set<String> right) {
    if (identical(left, right)) {
      return true;
    }
    if (left.length != right.length) {
      return false;
    }
    for (final id in left) {
      if (!right.contains(id)) {
        return false;
      }
    }
    return true;
  }

  void _step() {
    final flight = _flight;
    if (flight == null) {
      return;
    }
    _camera.value = flight.transform(_motion.value);
  }

  void _animateTo(Matrix4 target) {
    _flight = Matrix4Tween(begin: _camera.value.clone(), end: target);
    _motion.forward(from: 0);
  }

  void _fit() {
    if (_viewport.isEmpty) {
      return;
    }
    _animateTo(Matrix4.identity());
  }

  void _zoomBy(double factor) {
    if (_viewport.isEmpty) {
      return;
    }
    final current = _scale ?? _minScale;
    final target = (current * factor).clamp(_minScale, _maxScale);
    if ((target - current).abs() < 0.001) {
      return;
    }
    final center = Offset(_viewport.width / 2, _viewport.height / 2);
    final focus = _camera.toScene(center);
    // 以视口中心为焦点缩放：场景点 focus 缩放后仍落在 center。
    final matrix = Matrix4.diagonal3Values(target, target, 1)
      ..setTranslationRaw(
        center.dx - target * focus.dx,
        center.dy - target * focus.dy,
        0,
      );
    _animateTo(matrix);
  }

  Offset _project(double x, double y, Size size) => Offset(
        _padding + x * math.max(1, size.width - 2 * _padding),
        _padding + y * math.max(1, size.height - 2 * _padding),
      );

  void _computeLayout(Size size) {
    _dirty = false;
    final data = widget.data;
    final hidden = widget.hiddenNoteIds;
    _hiddenAtLayout = Set.of(hidden);
    final positionsById = <String, Offset>{};
    final visiblePoints = <CognitiveMapPoint>[];
    final groupedPositions = <String, List<Offset>>{};
    for (final point in data.points) {
      if (hidden.contains(point.noteId) || !_matches(point)) {
        continue;
      }
      final position = _project(point.x, point.y, size);
      positionsById[point.noteId] = position;
      visiblePoints.add(point);
      if (point.themeId case final themeId?) {
        (groupedPositions[themeId] ??= []).add(position);
      }
    }
    _positions = positionsById;
    _visiblePoints = visiblePoints;

    final minSide = math.min(size.width, size.height);
    var maxCount = 1;
    for (final positions in groupedPositions.values) {
      maxCount = math.max(maxCount, positions.length);
    }

    final blobs = <_Blob>[];
    for (final theme in data.themes) {
      final positions = groupedPositions[theme.id];
      if (positions == null) {
        continue;
      }
      final center = _project(theme.x, theme.y, size);
      final count = positions.length;
      final ratio = count / maxCount;
      final radius = minSide * (0.052 + 0.088 * math.sqrt(ratio));
      blobs.add(
        _Blob(
          theme: theme,
          center: center,
          hitRadius: radius,
          count: count,
          ratio: ratio,
          terrain: CognitiveMapTerrain.build(
            positions,
            (minSide * 0.12).clamp(24.0, 58.0),
          ),
        ),
      );
    }
    _blobs = blobs;
  }

  bool _matches(CognitiveMapPoint point) {
    if (widget.monthKey != null && point.monthKey != widget.monthKey) {
      return false;
    }
    final tag = widget.tag;
    if (tag != null && !point.tags.contains(tag)) {
      return false;
    }
    return true;
  }

  void _handleTap(Offset scene) {
    final scale = _scale ?? _minScale;
    final noteSlop = 24 / scale;
    if (scale >= _noteFirstScale) {
      final note = _nearestNote(scene, noteSlop);
      if (note != null) {
        widget.onSelectNote(note);
        return;
      }
    }
    final theme = _nearestTheme(scene, 34 / scale);
    if (theme != null) {
      widget.onSelectTheme(theme);
      return;
    }
    final note = _nearestNote(scene, noteSlop);
    if (note != null) {
      widget.onSelectNote(note);
    }
  }

  String? _nearestNote(Offset scene, double slop) {
    String? best;
    var bestDistance = slop;
    for (final entry in _positions.entries) {
      final distance = (entry.value - scene).distance;
      if (distance <= bestDistance) {
        bestDistance = distance;
        best = entry.key;
      }
    }
    return best;
  }

  String? _nearestTheme(Offset scene, double slop) {
    String? best;
    var bestScore = 1.0;
    for (final blob in _blobs) {
      final distance = (blob.center - scene).distance;
      final reachable = math.max(blob.hitRadius, slop);
      final terrain = blob.terrain;
      final inTerrain = terrain != null &&
          terrain.bounds.contains(scene) &&
          terrain.bands.first.contains(scene);
      if (distance > reachable && !inTerrain) {
        continue;
      }
      final score = math.min(1.0, distance / reachable);
      if (score <= bestScore) {
        bestScore = score;
        best = blob.theme.id;
      }
    }
    return best;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final paper = CognitiveMapCanvas.paperColor(theme);
    final ink = theme.colorScheme.onSurface;
    final terrainInk = theme.brightness == Brightness.dark
        ? const Color(0xFFE6E6E6)
        : const Color(0xFF222222);
    final scaler = MediaQuery.textScalerOf(context);
    final direction = Directionality.of(context);

    return LayoutBuilder(
      builder: (context, constraints) {
        final size =
            constraints.biggest.isFinite ? constraints.biggest : Size.zero;
        if (size != _viewport) {
          _viewport = size;
          _dirty = true;
        }
        if (_dirty) {
          _computeLayout(size);
        }
        final labels = _ensureLabels(
          scaler,
          direction,
          ink,
          DefaultTextStyle.of(context).style.fontFamily,
        );
        return Semantics(
          label: widget.semanticsLabel,
          container: true,
          child: ClipRect(
            child: Stack(
              fit: StackFit.expand,
              children: [
                CustomPaint(
                  painter: _PaperPainter(
                    paper,
                    ink.withValues(alpha: 0.10),
                  ),
                ),
                InteractiveViewer.builder(
                  minScale: _minScale,
                  maxScale: _maxScale,
                  transformationController: _camera,
                  onInteractionStart: (_) => _motion.stop(),
                  builder: (context, scene) {
                    final scale = _camera.value.getMaxScaleOnAxis();
                    final visible = Rect.fromPoints(
                      Offset(scene.point0.x, scene.point0.y),
                      Offset(scene.point2.x, scene.point2.y),
                    ).inflate(24);
                    return SizedBox.fromSize(
                      size: size,
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTapUp: (details) => _handleTap(details.localPosition),
                        child: CustomPaint(
                          size: size,
                          painter: _MapPainter(
                            blobs: _blobs,
                            labels: labels,
                            points: _visiblePoints,
                            positions: _positions,
                            scale: scale,
                            selectedThemeId: widget.selectedThemeId,
                            terrainInk: terrainInk,
                            inkColor: ink,
                            visible: visible,
                            labelFade: _labelFade(scale),
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  double _labelFade(double scale) {
    if (scale <= _labelFadeStart) {
      return 1;
    }
    final t = (scale - _labelFadeStart) / (_labelFadeEnd - _labelFadeStart);
    return (1 - t).clamp(0.0, 1.0);
  }

  Map<String, TextPainter> _ensureLabels(
    TextScaler scaler,
    TextDirection direction,
    Color ink,
    String? fontFamily,
  ) {
    if (identical(_labelSourceBlobs, _blobs) &&
        _labelScaler == scaler &&
        _labelDirection == direction &&
        _labelInk == ink &&
        _labelFontFamily == fontFamily) {
      return _cachedLabels;
    }
    _disposeLabels();
    final labels = <String, TextPainter>{};
    for (final blob in _blobs) {
      final title = TextSpan(
        text: blob.theme.title,
        style: TextStyle(
          fontFamily: fontFamily,
          fontSize: 13,
          fontWeight: FontWeight.w600,
          height: 1.2,
          color: ink.withValues(alpha: 0.86),
        ),
      );
      final count = TextSpan(
        text: '${blob.count}',
        style: TextStyle(
          fontFamily: fontFamily,
          fontSize: 11,
          height: 1.35,
          color: ink.withValues(alpha: 0.58),
        ),
      );
      labels[blob.theme.id] = TextPainter(
        text: TextSpan(children: [title, const TextSpan(text: '\n'), count]),
        textAlign: TextAlign.center,
        textDirection: direction,
        textScaler: scaler,
        maxLines: 3,
        ellipsis: '…',
      )..layout(maxWidth: 132);
    }
    _cachedLabels = labels;
    _labelSourceBlobs = _blobs;
    _labelScaler = scaler;
    _labelDirection = direction;
    _labelInk = ink;
    _labelFontFamily = fontFamily;
    return labels;
  }
}

class _Blob {
  const _Blob({
    required this.theme,
    required this.center,
    required this.hitRadius,
    required this.count,
    required this.ratio,
    required this.terrain,
  });

  final CognitiveMapTheme theme;
  final Offset center;
  final double hitRadius;
  final CognitiveMapTerrain? terrain;

  /// 当前范围内的条数，画在主题名下面。
  final int count;

  /// count 相对最大主题的比例，0–1，决定色块深浅。
  final double ratio;
}

class _MapPainter extends CustomPainter {
  _MapPainter({
    required this.blobs,
    required this.labels,
    required this.points,
    required this.positions,
    required this.scale,
    required this.selectedThemeId,
    required this.terrainInk,
    required this.inkColor,
    required this.visible,
    required this.labelFade,
  });

  final List<_Blob> blobs;
  final Map<String, TextPainter> labels;
  final List<CognitiveMapPoint> points;
  final Map<String, Offset> positions;
  final double scale;
  final String? selectedThemeId;
  final Color terrainInk;
  final Color inkColor;
  final Rect visible;
  final double labelFade;

  @override
  void paint(Canvas canvas, Size size) {
    _paintTerrain(canvas);
    _paintDots(canvas);
    _paintLabels(canvas);
  }

  void _paintTerrain(Canvas canvas) {
    final fill = Paint();
    final line = Paint()
      ..style = PaintingStyle.stroke
      ..strokeJoin = StrokeJoin.round
      ..strokeWidth = 0.8 / scale;
    for (final blob in blobs) {
      final terrain = blob.terrain;
      if (terrain == null || !visible.overlaps(terrain.bounds)) {
        continue;
      }
      final selected = blob.theme.id == selectedThemeId;
      final strength = (0.75 + 0.25 * blob.ratio) * (selected ? 1.3 : 1.0);
      for (var i = 0; i < terrain.bands.length; i++) {
        fill.color =
            terrainInk.withValues(alpha: (0.056 + i * 0.010) * strength);
        canvas.drawPath(terrain.bands[i], fill);
      }
      if (blob.count >= 3) {
        line.color = terrainInk.withValues(alpha: 0.22 * strength);
        canvas.drawPath(terrain.bands[1], line);
        canvas.drawPath(terrain.bands[2], line);
      }
      if (selected) {
        line.color = terrainInk.withValues(alpha: 0.65);
        canvas.drawPath(terrain.bands.first, line);
      }
    }
  }

  void _paintDots(Canvas canvas) {
    // 屏幕密度合并：屏幕上一格 6px，放大后格子覆盖的场景变小，
    // 原本挤在一起的点会自然散成单条笔记。
    final cell = 6.0 / scale;
    final detail = ((scale - 1.2) / 1.05).clamp(0.0, 1.0);
    final clusters = <int, _Cluster>{};
    for (final point in points) {
      final offset = positions[point.noteId];
      if (offset == null || !visible.contains(offset)) {
        continue;
      }
      final key =
          (offset.dx / cell).floor() * 100003 + (offset.dy / cell).floor();
      final ungrouped = point.themeId == null;
      final alpha = ungrouped ? 0.08 + 0.58 * detail : 0.34 + 0.32 * detail;
      final cluster = clusters[key];
      if (cluster == null) {
        clusters[key] = _Cluster(offset, alpha);
      } else {
        cluster.add(alpha);
      }
    }
    final paint = Paint();
    for (final cluster in clusters.values) {
      final count = cluster.count;
      final single = count == 1;
      final radius = single
          ? (scale >= 1.8 ? 3.2 : 2.0) / scale
          : math.min(2.0 + 1.5 * math.sqrt(count - 1), 7.5) / scale;
      paint.color = inkColor.withValues(alpha: cluster.totalAlpha / count);
      canvas.drawCircle(cluster.offset, radius, paint);
    }
  }

  void _paintLabels(Canvas canvas) {
    final fading = <({TextPainter painter, Offset offset})>[];
    Rect? fadingBounds;

    for (final blob in blobs) {
      final painter = labels[blob.theme.id];
      if (painter == null) {
        continue;
      }
      final selected = blob.theme.id == selectedThemeId;
      final alpha = selected ? 1.0 : labelFade;
      if (alpha <= 0.02) {
        continue;
      }
      final offset =
          blob.center - Offset(painter.width / 2, painter.height / 2);
      final rect = Rect.fromLTWH(
        offset.dx - 4,
        offset.dy - 4,
        painter.width + 8,
        painter.height + 8,
      );
      if (!visible.overlaps(rect)) {
        continue;
      }
      if (alpha >= 0.99) {
        painter.paint(canvas, offset);
      } else {
        fading.add((painter: painter, offset: offset));
        fadingBounds =
            fadingBounds == null ? rect : fadingBounds.expandToInclude(rect);
      }
    }

    if (fading.isNotEmpty && fadingBounds != null) {
      canvas.saveLayer(
        fadingBounds,
        Paint()..color = Color.fromRGBO(0, 0, 0, labelFade),
      );
      for (final item in fading) {
        item.painter.paint(canvas, item.offset);
      }
      canvas.restore();
    }
  }

  @override
  bool shouldRepaint(_MapPainter oldDelegate) =>
      oldDelegate.scale != scale ||
      oldDelegate.visible != visible ||
      oldDelegate.selectedThemeId != selectedThemeId ||
      oldDelegate.terrainInk != terrainInk ||
      oldDelegate.inkColor != inkColor ||
      !identical(oldDelegate.blobs, blobs) ||
      !identical(oldDelegate.points, points) ||
      !identical(oldDelegate.labels, labels) ||
      oldDelegate.labelFade != labelFade;
}

class _Cluster {
  _Cluster(this.offset, this.totalAlpha);

  final Offset offset;
  int count = 1;
  double totalAlpha;

  void add(double alpha) {
    count++;
    totalAlpha += alpha;
  }
}

class _PaperPainter extends CustomPainter {
  const _PaperPainter(this.paper, this.dot);

  final Color paper;
  final Color dot;

  static Size? _cachedSize;
  static Float32List? _cachedPoints;

  static Float32List _pointsFor(Size size) {
    if (_cachedSize == size && _cachedPoints != null) {
      return _cachedPoints!;
    }
    const step = 22.0;
    const start = 11.0;
    final cols = size.width <= start ? 0 : ((size.width - start) / step).ceil();
    final rows =
        size.height <= start ? 0 : ((size.height - start) / step).ceil();
    final coords = Float32List(cols * rows * 2);
    var offset = 0;
    for (var cx = 0; cx < cols; cx++) {
      final x = start + cx * step;
      for (var cy = 0; cy < rows; cy++) {
        coords[offset++] = x;
        coords[offset++] = start + cy * step;
      }
    }
    _cachedSize = size;
    _cachedPoints = coords;
    return coords;
  }

  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = paper);
    final coords = _pointsFor(size);
    if (coords.isEmpty) {
      return;
    }
    final brush = Paint()
      ..color = dot
      ..strokeWidth = 1.4
      ..strokeCap = StrokeCap.round;
    canvas.drawRawPoints(PointMode.points, coords, brush);
  }

  @override
  bool shouldRepaint(_PaperPainter oldDelegate) =>
      oldDelegate.paper != paper || oldDelegate.dot != dot;
}
