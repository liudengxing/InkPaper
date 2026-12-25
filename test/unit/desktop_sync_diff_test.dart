// ============================================================================
// WP-11 · 冲突行级 Diff（LCS 编辑脚本）单测
// 覆盖：未变行、远端新增、本机删除、双方修改配对、多增多删配对、空文本。
// ============================================================================

import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/screens/desktop/views/desktop_sync_conflict_view.dart';

void main() {
  test('两侧完全相同：全部 unchanged', () {
    final rows = computeLineDiff('a\nb\nc', 'a\nb\nc');
    expect(rows, hasLength(3));
    expect(rows.every((r) => r.kind == DiffLineKind.unchanged), isTrue);
    expect(rows.first.localLineNo, 1);
    expect(rows.first.remoteLineNo, 1);
  });

  test('远端新增一行：末尾 added', () {
    final rows = computeLineDiff('a\nb', 'a\nb\nc');
    expect(rows.map((r) => r.kind), <DiffLineKind>[
      DiffLineKind.unchanged,
      DiffLineKind.unchanged,
      DiffLineKind.added,
    ]);
    expect(rows.last.remoteText, 'c');
    expect(rows.last.hasLocal, isFalse);
  });

  test('本机删除一行：中间 removed', () {
    final rows = computeLineDiff('a\nb\nc', 'a\nc');
    expect(rows.map((r) => r.kind), <DiffLineKind>[
      DiffLineKind.unchanged,
      DiffLineKind.removed,
      DiffLineKind.unchanged,
    ]);
    expect(rows[1].localText, 'b');
    expect(rows[1].hasRemote, isFalse);
  });

  test('一行被修改：配对为 modified，两侧文本都保留', () {
    final rows = computeLineDiff('a\nb\nc', 'a\nx\nc');
    expect(rows.map((r) => r.kind), <DiffLineKind>[
      DiffLineKind.unchanged,
      DiffLineKind.modified,
      DiffLineKind.unchanged,
    ]);
    final modified = rows[1];
    expect(modified.localText, 'b');
    expect(modified.remoteText, 'x');
    expect(modified.localLineNo, 2);
    expect(modified.remoteLineNo, 2);
  });

  test('多行增删：相邻 removed/added 按最短长度配对为 modified', () {
    final rows = computeLineDiff('one\ntwo\nthree', 'one\ntwo\nthree\nfour');
    expect(rows.last.kind, DiffLineKind.added);

    final mixed = computeLineDiff('a\nb\nc', 'a\nB\nC\nD');
    final kinds = mixed.map((r) => r.kind).toList();
    expect(kinds.first, DiffLineKind.unchanged);
    expect(mixed.where((r) => r.kind == DiffLineKind.modified), hasLength(2));
    expect(mixed.where((r) => r.kind == DiffLineKind.added), hasLength(1));
  });

  test('空文本：不产生异常行', () {
    final left = computeLineDiff('', 'hello');
    expect(left.single.kind, DiffLineKind.added);
    expect(left.single.remoteText, 'hello');

    final right = computeLineDiff('hello', '');
    expect(right.single.kind, DiffLineKind.removed);
    expect(right.single.localText, 'hello');

    expect(computeLineDiff('', ''), isEmpty);
  });
}
