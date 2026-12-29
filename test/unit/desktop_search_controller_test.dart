import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/models/note_model.dart';
import 'package:inkpaper/screens/desktop/state/desktop_search_controller.dart';
import 'package:inkpaper/services/note_search_pager.dart';

Note _note(String id, String content) {
  final time = DateTime(2026);
  return Note(id: id, content: content, createdAt: time, updatedAt: time);
}

NoteSearchPage _page(List<Note> notes) =>
    NoteSearchPage(notes: notes, hasMore: false);

void main() {
  group('DesktopSearchController 防抖', () {
    testWidgets('输入后等待防抖窗口才触发查询，窗口内不调用 fetcher', (tester) async {
      final controller = DesktopSearchController(
        debounceDuration: const Duration(milliseconds: 1),
      );
      addTearDown(controller.dispose);
      var calls = 0;
      Future<NoteSearchPage> fetcher(
        String query, {
        String? afterCreatedAt,
        String? afterId,
      }) async {
        calls++;
        return _page(const []);
      }

      controller.onChanged('hello', fetcher: fetcher);
      // 还没到防抖窗口：不应取数。
      expect(calls, 0);
      await tester.pump(const Duration(milliseconds: 1));
      expect(calls, 1);
    });

    testWidgets('连续输入只在最后一次停顿后触发一次查询', (tester) async {
      final controller = DesktopSearchController(
        debounceDuration: const Duration(milliseconds: 1),
      );
      addTearDown(controller.dispose);
      var calls = 0;
      Future<NoteSearchPage> fetcher(
        String query, {
        String? afterCreatedAt,
        String? afterId,
      }) async {
        calls++;
        return _page(const []);
      }

      controller.onChanged('a', fetcher: fetcher);
      controller.onChanged('ab', fetcher: fetcher);
      controller.onChanged('abc', fetcher: fetcher);
      await tester.pump(const Duration(milliseconds: 1));
      expect(calls, 1);
      expect(controller.trimmedQuery, 'abc');
    });

    testWidgets('输入新关键词立即通知，loading=true，结果仍为旧值直到防抖触发', (tester) async {
      final controller = DesktopSearchController(
        debounceDuration: const Duration(milliseconds: 1),
      );
      addTearDown(controller.dispose);
      final completer = Completer<NoteSearchPage>();
      var notifications = 0;
      controller.addListener(() => notifications++);
      Future<NoteSearchPage> fetcher(
        String query, {
        String? afterCreatedAt,
        String? afterId,
      }) =>
          completer.future;

      controller.onChanged('hello', fetcher: fetcher);

      // 防抖窗口内：关键词与 loading 态已即时反映，结果还没回来。
      expect(controller.trimmedQuery, 'hello');
      expect(controller.loading, isTrue);
      expect(controller.results, isEmpty);
      expect(notifications, greaterThan(0));

      // 防抖窗口结束后才真正取数。
      await tester.pump(const Duration(milliseconds: 1));
      completer.complete(_page([_note('x', '命中')]));
      await tester.pump();
      expect(controller.results.map((n) => n.id), ['x']);
    });
  });

  group('DesktopSearchController 竞态保护', () {
    testWidgets('旧关键词迟到的结果不会覆盖新关键词的结果', (tester) async {
      final controller = DesktopSearchController(
        debounceDuration: const Duration(milliseconds: 1),
      );
      addTearDown(controller.dispose);

      final oldCompleter = Completer<NoteSearchPage>();
      final newCompleter = Completer<NoteSearchPage>();
      final oldNote = _note('old', '旧关键词命中的旧');
      final newNote = _note('new', '新关键词命中的新');

      Future<NoteSearchPage> oldFetcher(
        String query, {
        String? afterCreatedAt,
        String? afterId,
      }) =>
          oldCompleter.future;
      Future<NoteSearchPage> newFetcher(
        String query, {
        String? afterCreatedAt,
        String? afterId,
      }) =>
          newCompleter.future;

      controller.onChanged('old', fetcher: oldFetcher);
      await tester.pump(const Duration(milliseconds: 1));

      controller.onChanged('new', fetcher: newFetcher);
      await tester.pump(const Duration(milliseconds: 1));

      // 新关键词先回来：结果应只有新笔记。
      newCompleter.complete(_page([newNote]));
      await tester.pump();
      expect(controller.results.map((n) => n.id), ['new']);

      // 旧关键词的迟到结果再回来：必须被丢弃，不能写进新结果。
      oldCompleter.complete(_page([oldNote]));
      await tester.pump();
      expect(controller.results.map((n) => n.id), ['new']);
      expect(controller.results.length, 1);
    });
  });

  group('DesktopSearchController 清空', () {
    testWidgets('clear 重置关键词、结果、分页游标并推进序号', (tester) async {
      final controller = DesktopSearchController(
        debounceDuration: const Duration(milliseconds: 1),
      );
      addTearDown(controller.dispose);
      Future<NoteSearchPage> fetcher(
        String query, {
        String? afterCreatedAt,
        String? afterId,
      }) async =>
          _page([_note('x', '命中')]);

      controller.onChanged('kw', fetcher: fetcher);
      await tester.pump(const Duration(milliseconds: 1));
      await tester.pump();
      expect(controller.results.length, 1);
      final seqBefore = controller.searchSeq;

      controller.clear();
      expect(controller.query, '');
      expect(controller.trimmedQuery, '');
      expect(controller.results, isEmpty);
      expect(controller.hasMore, isFalse);
      expect(controller.loading, isFalse);
      expect(controller.searchSeq, greaterThan(seqBefore));
    });

    testWidgets('results 返回稳定快照引用，尾随空格不触发重复搜索', (tester) async {
      final controller = DesktopSearchController(
        debounceDuration: const Duration(milliseconds: 1),
      );
      addTearDown(controller.dispose);
      var calls = 0;
      Future<NoteSearchPage> fetcher(
        String query, {
        String? afterCreatedAt,
        String? afterId,
      }) async {
        calls++;
        return _page([_note('x', '命中')]);
      }

      controller.onChanged('kw', fetcher: fetcher);
      await tester.pump(const Duration(milliseconds: 1));
      await tester.pump();
      expect(calls, 1);

      final snap1 = controller.results;
      final snap2 = controller.results;
      expect(identical(snap1, snap2), isTrue);

      controller.onChanged('kw   ', fetcher: fetcher);
      await tester.pump(const Duration(milliseconds: 5));
      expect(calls, 1);
      expect(identical(controller.results, snap1), isTrue);
    });
  });
}
