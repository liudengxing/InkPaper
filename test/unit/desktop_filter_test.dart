// ============================================================================
// WP-09 · 高级筛选模型与纯函数测试
// 覆盖：hasImage / hasTodo / pinnedOnly / 时间范围 AND 组合、applyNoteFilter
// 边界、activeFilterCount、注入 now 的时间口径。
// ============================================================================

import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/models/note_model.dart';
import 'package:inkpaper/screens/desktop/list/desktop_filter_bar.dart';

Note _note(
  String id,
  String content, {
  bool pinned = false,
  DateTime? updatedAt,
  List<String> tags = const [],
}) {
  final time = updatedAt ?? DateTime(2026, 6, 15, 12);
  return Note(
    id: id,
    content: content,
    createdAt: time,
    updatedAt: time,
    tags: tags,
    isPinned: pinned,
  );
}

void main() {
  final now = DateTime(2026, 6, 15, 12);

  group('DesktopNoteFilter 条件计数', () {
    test('空筛选 activeFilterCount = 0 且 isEmpty', () {
      const filter = DesktopNoteFilter();
      expect(filter.isEmpty, isTrue);
      expect(filter.activeFilterCount, 0);
    });

    test('三个布尔条件 + 非全时间范围各计 1', () {
      const filter = DesktopNoteFilter(
        hasImage: true,
        hasTodo: true,
        pinnedOnly: true,
        dateRange: DesktopDateRange.last7Days(),
      );
      expect(filter.isEmpty, isFalse);
      expect(filter.activeFilterCount, 4);
    });

    test('copyWith 局部覆盖且保留其余条件', () {
      const filter = DesktopNoteFilter(hasImage: true, pinnedOnly: true);
      final next = filter.copyWith(hasTodo: true);
      expect(next.hasImage, isTrue);
      expect(next.pinnedOnly, isTrue);
      expect(next.hasTodo, isTrue);
      expect(next.activeFilterCount, 3);
    });
  });

  group('单条件命中', () {
    test('pinnedOnly 只命中已置顶笔记', () {
      final pinned = _note('p', '正文', pinned: true);
      final plain = _note('n', '正文');
      const filter = DesktopNoteFilter(pinnedOnly: true);

      expect(matchesFilter(pinned, filter, now: now), isTrue);
      expect(matchesFilter(plain, filter, now: now), isFalse);
    });

    test('hasImage 命中正文 markdown 图片', () {
      final withImage = _note('i', '![](images/a.png) 看图');
      final plain = _note('n', '纯文字');
      const filter = DesktopNoteFilter(hasImage: true);

      expect(matchesFilter(withImage, filter, now: now), isTrue);
      expect(matchesFilter(plain, filter, now: now), isFalse);
    });

    test('hasTodo 命中待办行（含已完成）', () {
      final todo = _note('t', '- [ ] 买牛奶\n- [x] 记账');
      final plain = _note('n', '普通段落');
      const filter = DesktopNoteFilter(hasTodo: true);

      expect(matchesFilter(todo, filter, now: now), isTrue);
      expect(matchesFilter(plain, filter, now: now), isFalse);
    });
  });

  group('时间范围（基于 updatedAt，注入 now）', () {
    test('today 仅命中同一天', () {
      final today = _note('t', 'x', updatedAt: DateTime(2026, 6, 15, 8));
      final yesterday = _note('y', 'x', updatedAt: DateTime(2026, 6, 14, 23));
      const filter = DesktopNoteFilter(dateRange: DesktopDateRange.today());

      expect(matchesFilter(today, filter, now: now), isTrue);
      expect(matchesFilter(yesterday, filter, now: now), isFalse);
    });

    test('last7Days 命中近 7 天，更早的排除', () {
      final recent = _note('r', 'x', updatedAt: DateTime(2026, 6, 10));
      final old = _note('o', 'x', updatedAt: DateTime(2026, 5, 20));
      const filter = DesktopNoteFilter(dateRange: DesktopDateRange.last7Days());

      expect(matchesFilter(recent, filter, now: now), isTrue);
      expect(matchesFilter(old, filter, now: now), isFalse);
    });

    test('last30Days 命中近 30 天', () {
      final within = _note('w', 'x', updatedAt: DateTime(2026, 5, 20));
      final old = _note('o', 'x', updatedAt: DateTime(2026));
      const filter =
          DesktopNoteFilter(dateRange: DesktopDateRange.last30Days());

      expect(matchesFilter(within, filter, now: now), isTrue);
      expect(matchesFilter(old, filter, now: now), isFalse);
    });

    test('custom 区间闭区间（含结束日当天）', () {
      final range = DesktopDateRange.custom(
        DateTime(2026, 6),
        DateTime(2026, 6, 10),
      );
      final inside = _note('i', 'x', updatedAt: DateTime(2026, 6, 10, 18));
      final outside = _note('o', 'x', updatedAt: DateTime(2026, 6, 11));
      final filter = DesktopNoteFilter(dateRange: range);

      expect(matchesFilter(inside, filter, now: now), isTrue);
      expect(matchesFilter(outside, filter, now: now), isFalse);
    });
  });

  group('AND 组合与 applyNoteFilter', () {
    test('多条件 AND：同时满足才保留', () {
      final good = _note(
        'g',
        '![](images/a.png)\n- [ ] 待办',
        pinned: true,
        updatedAt: DateTime(2026, 6, 12),
      );
      final noPin = _note(
        'p',
        '![](images/a.png)\n- [ ] 待办',
        updatedAt: DateTime(2026, 6, 12),
      );
      final noImage = _note(
        'i',
        '- [ ] 待办',
        pinned: true,
        updatedAt: DateTime(2026, 6, 12),
      );
      const filter = DesktopNoteFilter(
        hasImage: true,
        hasTodo: true,
        pinnedOnly: true,
        dateRange: DesktopDateRange.last7Days(),
      );

      expect(matchesFilter(good, filter, now: now), isTrue);
      expect(matchesFilter(noPin, filter, now: now), isFalse);
      expect(matchesFilter(noImage, filter, now: now), isFalse);
    });

    test('空筛选原样返回新列表，不改入参', () {
      final notes = <Note>[_note('a', 'x'), _note('b', 'y')];
      final result = applyNoteFilter(notes, const DesktopNoteFilter());
      expect(result, hasLength(2));
      expect(identical(result, notes), isFalse);
    });

    test('applyNoteFilter 只保留命中项', () {
      final notes = <Note>[
        _note('a', '纯文字'),
        _note('b', '![](images/b.png) 图'),
      ];
      final result = applyNoteFilter(
        notes,
        const DesktopNoteFilter(hasImage: true),
        now: now,
      );
      expect(result.map((n) => n.id), <String>['b']);
    });

    test('全部条件都不命中时返回空列表', () {
      final notes = <Note>[_note('a', '纯文字')];
      final result = applyNoteFilter(
        notes,
        const DesktopNoteFilter(hasImage: true, pinnedOnly: true),
        now: now,
      );
      expect(result, isEmpty);
    });
  });
}
