import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/widgets/note_image_grid.dart';

void main() {
  group('NoteImageGrid.columnsForCount', () {
    test('uses WeChat-style dynamic columns for default maxColumns=3', () {
      expect(NoteImageGrid.columnsForCount(0), 1);
      expect(NoteImageGrid.columnsForCount(1), 1);
      expect(NoteImageGrid.columnsForCount(2), 2);
      expect(NoteImageGrid.columnsForCount(3), 3);
      expect(NoteImageGrid.columnsForCount(4), 2);
      expect(NoteImageGrid.columnsForCount(5), 3);
      expect(NoteImageGrid.columnsForCount(6), 3);
      expect(NoteImageGrid.columnsForCount(9), 3);
    });

    test('respects custom maxColumns and clamps values below 1', () {
      expect(NoteImageGrid.columnsForCount(3, maxColumns: 2), 2);
      expect(NoteImageGrid.columnsForCount(4, maxColumns: 2), 2);
      expect(NoteImageGrid.columnsForCount(5, maxColumns: 2), 2);
      expect(NoteImageGrid.columnsForCount(5, maxColumns: 4), 4);
      expect(NoteImageGrid.columnsForCount(1, maxColumns: 0), 1);
      expect(NoteImageGrid.columnsForCount(4, maxColumns: 0), 1);
    });
  });

  group('NoteImageGrid layout', () {
    Future<void> pumpGrid(WidgetTester tester, int count) async {
      final paths = List.generate(count, (i) => '/nonexistent/img_$i.png');
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 360,
              child: NoteImageGrid(imagePaths: paths),
            ),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));
    }

    int squareAspectCount(WidgetTester tester, Finder rowFinder) {
      final aspects = tester.widgetList<AspectRatio>(
        find.descendant(of: rowFinder, matching: find.byType(AspectRatio)),
      );
      return aspects.where((a) => a.aspectRatio == 1).length;
    }

    testWidgets('1 image uses single layout without Rows', (tester) async {
      await pumpGrid(tester, 1);

      expect(find.byType(Row), findsNothing);
      expect(find.byType(ClipRRect), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('2 images render 1 Row with 2 square tiles', (tester) async {
      await pumpGrid(tester, 2);

      final rows = find.byType(Row);
      expect(rows, findsOneWidget);
      expect(squareAspectCount(tester, rows.at(0)), 2);
      expect(tester.takeException(), isNull);
    });

    testWidgets('3 images render 1 Row with 3 square tiles', (tester) async {
      await pumpGrid(tester, 3);

      final rows = find.byType(Row);
      expect(rows, findsOneWidget);
      expect(squareAspectCount(tester, rows.at(0)), 3);
      expect(tester.takeException(), isNull);
    });

    testWidgets('4 images render 2x2 grid (2 Rows x 2 square tiles)',
        (tester) async {
      await pumpGrid(tester, 4);

      final rows = find.byType(Row);
      expect(rows, findsNWidgets(2));
      expect(squareAspectCount(tester, rows.at(0)), 2);
      expect(squareAspectCount(tester, rows.at(1)), 2);
      expect(tester.takeException(), isNull);
    });

    testWidgets('5 images render 2 Rows (3 + 2 square tiles)', (tester) async {
      await pumpGrid(tester, 5);

      final rows = find.byType(Row);
      expect(rows, findsNWidgets(2));
      expect(squareAspectCount(tester, rows.at(0)), 3);
      expect(squareAspectCount(tester, rows.at(1)), 2);
      expect(tester.takeException(), isNull);
    });

    testWidgets('9 images render 3 Rows x 3 square tiles', (tester) async {
      await pumpGrid(tester, 9);

      final rows = find.byType(Row);
      expect(rows, findsNWidgets(3));
      expect(squareAspectCount(tester, rows.at(0)), 3);
      expect(squareAspectCount(tester, rows.at(1)), 3);
      expect(squareAspectCount(tester, rows.at(2)), 3);
      expect(tester.takeException(), isNull);
    });
  });
}
