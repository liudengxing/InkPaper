// 认知地图（MAP-03）的交付截图：同一份数据分别用浅色 / 深色主题渲染。
//
//   flutter test tool/marketing/cognitive_map_screenshots_test.dart
//
// 产物落在 marketing/real/raw/cognitive-map-*.png（该目录已被 .gitignore 忽略，
// 不污染仓库）。截图里用的是示例数据，只用于看版式与配色。
// ignore_for_file: invalid_use_of_visible_for_testing_member

import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/l10n/app_localizations_simple.dart';
import 'package:inkpaper/models/cognitive_map_models.dart';
import 'package:inkpaper/models/note_model.dart';
import 'package:inkpaper/screens/cognitive_map_screen.dart';
import 'package:inkpaper/themes/app_theme.dart';
import 'package:path/path.dart' as p;

const double _width = 402;
const double _height = 874;
const String _fontFamily = 'InkPaperSourceHanSans';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    await _loadFonts();
  });

  for (final dark in <bool>[false, true]) {
    testWidgets('capture cognitive map (${dark ? 'dark' : 'light'})', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(_width, _height));
      tester.view.devicePixelRatio = 1;
      addTearDown(() async {
        await tester.binding.setSurfaceSize(null);
        tester.view.resetDevicePixelRatio();
      });

      final source = _FakeSource(
        CognitiveMapState(status: CognitiveMapStatus.ready, data: _demoData()),
      );
      addTearDown(source.close);

      await _capture(
        tester,
        dark ? 'cognitive-map-dark' : 'cognitive-map-light',
        _shell(dark: dark, source: source),
      );
    });
  }

  // 主题列表是这一屏最主要的读法，单独留一张（浅色）。
  testWidgets('capture cognitive map theme sheet', (tester) async {
    await tester.binding.setSurfaceSize(const Size(_width, _height));
    tester.view.devicePixelRatio = 1;
    addTearDown(() async {
      await tester.binding.setSurfaceSize(null);
      tester.view.resetDevicePixelRatio();
    });

    final source = _FakeSource(
      CognitiveMapState(status: CognitiveMapStatus.ready, data: _demoData()),
    );
    addTearDown(source.close);

    await _capture(
      tester,
      'cognitive-map-themes',
      _shell(dark: false, source: source),
      beforeShot: () async {
        await tester.tap(find.byTooltip('主题列表'));
        await tester.pumpAndSettle();
      },
    );
  });
}

Future<void> _loadFonts() async {
  Future<void> load(String family, List<String> assets) async {
    final loader = FontLoader(family);
    var loaded = 0;
    for (final asset in assets) {
      final file = File(asset);
      if (!file.existsSync()) {
        continue;
      }
      loader.addFont(
        file.readAsBytes().then(
              (bytes) => ByteData.view(bytes.buffer),
            ),
      );
      loaded++;
    }
    if (loaded > 0) {
      await loader.load();
    }
  }

  // 界面字（标题、计数）与正文衬线/手写体（主题名、笔记摘录）都要喂进去，
  // 否则中文会渲染成一排豆腐块。
  await load(_fontFamily, [
    'fonts/sourceHanSans/SourceHanSansCN-Regular.otf',
    'fonts/sourceHanSans/SourceHanSansCN-Bold.otf',
  ]);
  await load('InkPaperSourceHanSerif', [
    'fonts/sourceHanSerif/SourceHanSerifCN-Regular.otf',
    'fonts/sourceHanSerif/SourceHanSerifCN-Bold.otf',
  ]);
  await load('InkPaperLxgwWenKai', [
    'fonts/lxgwWenKai/LXGWWenKaiLite-Regular.ttf',
    'fonts/lxgwWenKai/LXGWWenKaiLite-Medium.ttf',
  ]);
  // 图标字体不在 rootBundle 里，只能从 Flutter SDK 的缓存目录取。
  final iconFont = _materialIconsFont();
  if (iconFont != null) {
    await load('MaterialIcons', [iconFont]);
  }
}

String? _materialIconsFont() {
  var dir = p.dirname(Platform.resolvedExecutable);
  for (var i = 0; i < 6; i++) {
    final candidate = p.join(
      dir,
      'cache',
      'artifacts',
      'material_fonts',
      'MaterialIcons-Regular.otf',
    );
    if (File(candidate).existsSync()) {
      return candidate;
    }
    dir = p.dirname(dir);
  }
  return null;
}

Widget _shell({required bool dark, required CognitiveMapSource source}) {
  return MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: AppTheme.getTheme('default', dark, fontFamily: _fontFamily),
    locale: const Locale('zh', 'CN'),
    supportedLocales: const [Locale('zh', 'CN'), Locale('en', 'US')],
    localizationsDelegates: const [
      AppLocalizationsSimple.delegate,
      GlobalMaterialLocalizations.delegate,
      GlobalWidgetsLocalizations.delegate,
      GlobalCupertinoLocalizations.delegate,
    ],
    home: Builder(
      builder: (context) => MediaQuery(
        data: const MediaQueryData(
          size: Size(_width, _height),
          devicePixelRatio: 3,
          padding: EdgeInsets.only(top: 48, bottom: 34),
          textScaler: TextScaler.linear(1),
        ),
        child: CognitiveMapScreen(
          source: source,
          loadNotes: (ids) async => [
            for (final id in ids)
              if (_notes[id] case final note?) note,
          ],
          onOpenNote: (_) {},
          onClose: () {},
        ),
      ),
    ),
  );
}

Future<void> _capture(
  WidgetTester tester,
  String name,
  Widget child, {
  Future<void> Function()? beforeShot,
}) async {
  final repaintKey = GlobalKey();
  await tester.pumpWidget(
    RepaintBoundary(
      key: repaintKey,
      child: SizedBox(width: _width, height: _height, child: child),
    ),
  );
  await tester.pump();
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 120));
  }
  if (beforeShot != null) {
    await beforeShot();
  }

  final boundary =
      repaintKey.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  // toImage 等的是真实的 GPU 回调，必须跳出 fake async，否则会一直挂着。
  final bytes = await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 3);
    final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
    return byteData!.buffer.asUint8List();
  });
  final dir = Directory(p.join('marketing', 'real', 'raw'));
  if (!dir.existsSync()) {
    dir.createSync(recursive: true);
  }
  File(p.join(dir.path, '$name.png')).writeAsBytesSync(bytes!);
}

class _FakeSource implements CognitiveMapSource {
  _FakeSource(this._current);

  final _controller = StreamController<CognitiveMapState>.broadcast();
  final CognitiveMapState _current;

  @override
  Stream<CognitiveMapState> watch() async* {
    yield _current;
    yield* _controller.stream;
  }

  @override
  Future<void> refresh() async {}

  Future<void> close() => _controller.close();
}

/// 五个主题、二十四条笔记，跨三个月 —— 用来检查色块大小差异、点的疏密、
/// 月份条与筛选条在真实数据量下的样子。
const _themeSeeds = <_ThemeSeed>[
  _ThemeSeed('t-writing', '写作与表达', ['写作', '表达', '习惯'], 0.30, 0.26, 6),
  _ThemeSeed('t-reading', '阅读笔记', ['阅读', '摘录', '书'], 0.70, 0.24, 5),
  _ThemeSeed('t-product', '产品与判断', ['产品', '判断', '取舍'], 0.24, 0.62, 5),
  _ThemeSeed('t-design', '设计细节', ['设计', '排版', '字体'], 0.66, 0.60, 4),
  _ThemeSeed('t-life', '生活观察', ['生活', '观察'], 0.48, 0.86, 4),
];

class _ThemeSeed {
  const _ThemeSeed(
    this.id,
    this.title,
    this.keywords,
    this.x,
    this.y,
    this.count,
  );

  final String id;
  final String title;
  final List<String> keywords;
  final double x;
  final double y;
  final int count;
}

const _content = <String>[
  '写作不是等灵感来了才动笔，是每天坐下来先写三句。',
  '把一件事讲清楚，比讲得漂亮更难，也更值钱。',
  '改稿的时候删掉一半，剩下的才像自己写的。',
  '好句子是从坏句子里改出来的，不是一次成型的。',
  '写下来才算想明白，脑子里想的那套常常是空的。',
  '每天写一点，习惯就长出来了，不用靠意志力。',
  '读到一句好的，先抄下来，再问它为什么好。',
  '读书笔记别只摘句子，要写一句自己的反应。',
  '一本书能带走一个能用的想法，就已经值了。',
  '读得慢一点，跳着读反而记不住。',
  '重读比新读有用，第二遍才看得出结构。',
  '做产品是先决定不做什么，再决定做什么。',
  '需求不稀缺，能落地的判断才稀缺。',
  '用户说的和他真正要的，中间隔着一层体验。',
  '功能加上去容易，拿掉要有人担责任。',
  '取舍的标准要写在前面，否则每次都要吵一遍。',
  '排版的第一原则是让读者不用思考下一步看哪。',
  '留白不是没内容，是把注意力留给内容。',
  '字体选错了，再好的结构也像没收拾过。',
  '细节不是堆出来的，是删到只剩必要的那几个。',
  '散步的时候想通的事，坐着想不通。',
  '生活的质感藏在重复的小事里，不在旅行照片里。',
  '把注意力从屏幕挪开十分钟，世界还在。',
  '慢一点不是效率低，是不把时间浪费在返工上。',
];

const _tags = <String>[
  'writing',
  'reading',
  'product',
  'design',
  'life',
];

final Map<String, Note> _notes = {};

CognitiveMapData _demoData() {
  _notes.clear();
  final random = math.Random(20260301);
  final points = <CognitiveMapPoint>[];
  final themes = <CognitiveMapTheme>[];
  var seed = 0;

  for (final theme in _themeSeeds) {
    final ids = <String>[];
    for (var i = 0; i < theme.count; i++) {
      final id = 'note-${seed.toString().padLeft(2, '0')}';
      final day = 3 + (seed * 5) % 24;
      final month = 11 + (seed ~/ 9);
      final createdAt = DateTime(2025, month, day, 21, 12);
      final monthKey =
          '${createdAt.year}-${createdAt.month.toString().padLeft(2, '0')}';
      final tag = _tags[seed % _tags.length];

      _notes[id] = Note(
        id: id,
        content: _content[seed % _content.length],
        createdAt: createdAt,
        updatedAt: createdAt,
      );
      ids.add(id);

      // 围绕主题中心散开：角度均分 + 半径抖动，避免看起来像随机噪点。
      final angle = (i / theme.count) * math.pi * 2 + random.nextDouble() * 0.6;
      final radius = 0.05 + random.nextDouble() * 0.075;
      final x =
          math.min(math.max(theme.x + math.cos(angle) * radius, 0.04), 0.96);
      final y = math.min(
        math.max(theme.y + math.sin(angle) * radius * 0.8, 0.04),
        0.96,
      );

      points.add(
        CognitiveMapPoint(
          noteId: id,
          x: x,
          y: y,
          themeId: theme.id,
          monthKey: monthKey,
          tags: [tag, ...theme.keywords.take(1)],
        ),
      );
      seed++;
    }

    themes.add(
      CognitiveMapTheme(
        id: theme.id,
        title: theme.title,
        x: theme.x,
        y: theme.y,
        keywords: theme.keywords,
        representativeNoteIds: ids.take(2).toList(),
      ),
    );
  }

  return CognitiveMapData(points: points, themes: themes);
}
