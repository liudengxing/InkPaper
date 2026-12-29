import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/models/note_model.dart';
import 'package:inkpaper/widgets/heatmap.dart';

void main() {
  testWidgets('Heatmap 今日字数保留英文字母 s 并正确剔除空白与标点', (tester) async {
    final now = DateTime.now();
    final notes = <Note>[
      Note(
        id: 'n1',
        content: 'sessions status, 123',
        createdAt: now,
        updatedAt: now,
        tags: const <String>['work'],
      ),
    ];

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 320,
            child: Heatmap(notes: notes),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 'sessionsstatus123' = 17 chars (spaces and comma removed, 's' preserved)
    expect(find.text('17'), findsOneWidget);
    // totalNotes = 1, totalDays = 1, todayNotes = 1, todayTags = 1
    expect(find.text('1'), findsAtLeastNWidgets(4));
  });
}
