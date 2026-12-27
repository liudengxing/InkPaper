// ============================================================
// OPT-09B · 卡片媒体提取合并成一次扫描后的行为回归
//
// 卡片原来分别调 extractNoteImagePaths / extractNoteVideoPaths，等于把
// resourceList 遍历两遍、正文正则扫两遍。合并成 extractNoteMediaPaths 之后，
// 「视频优先于图片」这条渲染口径必须原样保留 —— 这里从组件层咬住它，
// 免得以后为了实现方便把两段分支调换顺序。
// ============================================================

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/models/note_model.dart';
import 'package:inkpaper/providers/app_provider.dart';
import 'package:inkpaper/widgets/note_card.dart';
import 'package:inkpaper/widgets/note_video_card.dart';
import 'package:provider/provider.dart';

Widget _wrap(Widget child) => ChangeNotifierProvider(
      create: (_) => AppProvider(),
      child: MaterialApp(
        home: Scaffold(
          body: SizedBox(width: 390, child: child),
        ),
      ),
    );

Note _note({
  required String content,
  List<Map<String, dynamic>> resources = const <Map<String, dynamic>>[],
}) =>
    Note(
      id: 'media-card',
      content: content,
      createdAt: DateTime(2026, 11, 20, 9),
      updatedAt: DateTime(2026, 11, 20, 9),
      resourceList: resources,
    );

void main() {
  group('NoteCard 媒体互斥', () {
    testWidgets('NCM-01 正文有视频时只渲染视频，资源里的图片不抢位置', (tester) async {
      final note = _note(
        content: '今天的日落\n![视频](file:///tmp/sunset.mp4)',
        resources: <Map<String, dynamic>>[
          {'uid': 'res-1', 'type': 'image/png', 'filename': 'cover.png'},
        ],
      );

      await tester.pumpWidget(
        _wrap(
          NoteCard(
            note: note,
            onEdit: () {},
            onDelete: () {},
            onPin: () {},
          ),
        ),
      );
      await tester.pump();

      expect(
        find.byType(NoteVideoCard),
        findsOneWidget,
        reason: '视频分支优先，合并提取不能把顺序弄反',
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('NCM-02 视频来自 resourceList 时同样走视频分支', (tester) async {
      final note = _note(
        content: '没有正文媒体',
        resources: <Map<String, dynamic>>[
          {'uid': 'vid-1', 'type': 'video/mp4', 'filename': 'clip.mp4'},
          {'uid': 'img-1', 'type': 'image/png', 'filename': 'shot.png'},
        ],
      );

      await tester.pumpWidget(
        _wrap(
          NoteCard(
            note: note,
            onEdit: () {},
            onDelete: () {},
            onPin: () {},
          ),
        ),
      );
      await tester.pump();

      expect(
        find.byType(NoteVideoCard),
        findsOneWidget,
        reason: '资源分类仍按 type/filename 判视频',
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('NCM-03 纯图片笔记不出现视频卡片', (tester) async {
      final note = _note(
        content: '两张截图',
        resources: <Map<String, dynamic>>[
          {'uid': 'img-1', 'type': 'image/png', 'filename': 'a.png'},
          {'uid': 'img-2', 'type': 'image/png', 'filename': 'b.png'},
        ],
      );

      await tester.pumpWidget(
        _wrap(
          NoteCard(
            note: note,
            onEdit: () {},
            onDelete: () {},
            onPin: () {},
          ),
        ),
      );
      await tester.pump();

      expect(find.byType(NoteVideoCard), findsNothing);
    });
  });

  group('NoteCard 动态图片网格', () {
    Future<List<Rect>> pumpImagesAndMeasureTiles(
      WidgetTester tester,
      int count,
    ) async {
      final resources = List.generate(
        count,
        (i) => <String, dynamic>{
          'uid': 'img-$i',
          'type': 'image/png',
          'filename': 'img_$i.png',
        },
      );
      final note = _note(content: '测试图片', resources: resources);

      await tester.pumpWidget(
        _wrap(
          NoteCard(
            note: note,
            onEdit: () {},
            onDelete: () {},
            onPin: () {},
          ),
        ),
      );
      await tester.pump();

      final tileFinder = find.byWidgetPredicate(
        (w) => w is ClipRRect && w.borderRadius == BorderRadius.circular(8),
      );
      final rects = <Rect>[];
      for (var i = 0; i < count; i++) {
        final topLeft = tester.getTopLeft(tileFinder.at(i));
        final size = tester.getSize(tileFinder.at(i));
        rects.add(topLeft & size);
      }
      return rects;
    }

    List<List<Rect>> groupByRow(List<Rect> rects) {
      final rows = <List<Rect>>[];
      for (final rect in rects) {
        final existing = rows.where((r) => (r.first.top - rect.top).abs() < 1);
        if (existing.isEmpty) {
          rows.add([rect]);
        } else {
          existing.first.add(rect);
        }
      }
      return rows;
    }

    testWidgets('2 张图渲染 1x2 方形网格且宽度大于三列宽度', (tester) async {
      final rects = await pumpImagesAndMeasureTiles(tester, 2);
      final rows = groupByRow(rects);

      expect(rects.length, 2);
      expect(rows.length, 1);
      expect(rows[0].length, 2);

      // 卡片外宽 390，左右 margin 各 12，padding 各 16，border 0.5*2 → availableWidth 约 333
      const expectedThreeColWidth = (333.0 - 6.0 * 2) / 3;
      for (final rect in rects) {
        expect(rect.width, closeTo(rect.height, 0.5));
        expect(rect.width, greaterThan(expectedThreeColWidth));
      }
      expect(tester.takeException(), isNull);
    });

    testWidgets('3 张图渲染 1x3 方形网格', (tester) async {
      final rects = await pumpImagesAndMeasureTiles(tester, 3);
      final rows = groupByRow(rects);

      expect(rects.length, 3);
      expect(rows.length, 1);
      expect(rows[0].length, 3);
      for (final rect in rects) {
        expect(rect.width, closeTo(rect.height, 0.5));
      }
      expect(tester.takeException(), isNull);
    });

    testWidgets('4 张图渲染 2x2 方形网格', (tester) async {
      final rects = await pumpImagesAndMeasureTiles(tester, 4);
      final rows = groupByRow(rects);

      expect(rects.length, 4);
      expect(rows.length, 2);
      expect(rows[0].length, 2);
      expect(rows[1].length, 2);
      for (final rect in rects) {
        expect(rect.width, closeTo(rect.height, 0.5));
      }
      expect(tester.takeException(), isNull);
    });

    testWidgets('5 张图渲染 2 行（首行 3 张、次行 2 张）', (tester) async {
      final rects = await pumpImagesAndMeasureTiles(tester, 5);
      final rows = groupByRow(rects);

      expect(rects.length, 5);
      expect(rows.length, 2);
      expect(rows[0].length, 3);
      expect(rows[1].length, 2);
      for (final rect in rects) {
        expect(rect.width, closeTo(rect.height, 0.5));
      }
      expect(tester.takeException(), isNull);
    });
  });
}
