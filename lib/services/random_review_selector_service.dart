import 'dart:math';

import 'package:inkpaper/models/note_model.dart';
import 'package:inkpaper/utils/memos_content_helper.dart';
import 'package:inkpaper/utils/note_sorting_helper.dart';
import 'package:inkpaper/utils/tag_utils.dart' as tag_utils;

abstract final class RandomReviewSelectorService {
  static const int allDays = 999999;

  /// [customStart] / [customEnd] 非空时优先用自定义区间（左闭右开），
  /// 忽略 [reviewDays]——设置页的「自定义」走这条。
  static List<Note> select({
    required List<Note> notes,
    int reviewDays = allDays,
    DateTime? customStart,
    DateTime? customEnd,
    int reviewCount = 1,
    Set<String> selectedTags = const {},
    Set<String> excludeIds = const {},
    Random? random,
    bool requireVisibleText = false,
  }) {
    if (notes.isEmpty || reviewCount <= 0) {
      return <Note>[];
    }

    final rng = random ?? Random();
    final normalizedDays = reviewDays <= 0 ? allDays : reviewDays;
    final cutoffDate = DateTime.now().subtract(Duration(days: normalizedDays));
    final hasCustomWindow = customStart != null && customEnd != null;

    var filteredNotes = notes.where((note) {
      if (hasCustomWindow) {
        return !note.displayTime.isBefore(customStart) &&
            note.displayTime.isBefore(customEnd);
      }
      if (normalizedDays >= allDays) {
        return true;
      }
      return note.displayTime.isAfter(cutoffDate);
    }).toList();

    if (selectedTags.isNotEmpty) {
      filteredNotes = filteredNotes.where((note) {
        // 先检查已结构化的 note.tags，全部命中时直接短路，避免正文正则提取。
        if (note.tags.isNotEmpty && selectedTags.every(note.tags.contains)) {
          return true;
        }
        final noteTags = <String>{
          ...note.tags,
          ...tag_utils.extractTagsFromContent(note.content),
        };
        return selectedTags.every(noteTags.contains);
      }).toList();
    }

    List<Note> applyExclude(List<Note> list) {
      if (excludeIds.isEmpty) {
        return list;
      }
      final remaining =
          list.where((note) => !excludeIds.contains(note.id)).toList();
      return remaining.isNotEmpty ? remaining : list;
    }

    if (!requireVisibleText) {
      final pool = applyExclude(filteredNotes.isEmpty ? notes : filteredNotes);
      return _samplePartial(pool, reviewCount, rng);
    }

    // 与 selectWidgetCandidates 一致：先在过滤池里边抽边判可见文字，
    // 命中率高时只解析极少数笔记；过滤池全部无可见文字再回退全库。
    if (filteredNotes.isNotEmpty) {
      final primaryPool = applyExclude(filteredNotes);
      final picked = _takeWithVisibleText<Note>(
        primaryPool,
        reviewCount,
        rng,
        (note) => note.content,
      );
      if (picked.isNotEmpty) {
        return picked;
      }
      if (primaryPool.length < filteredNotes.length) {
        final fallbackPrimary = _takeWithVisibleText<Note>(
          filteredNotes,
          reviewCount,
          rng,
          (note) => note.content,
        );
        if (fallbackPrimary.isNotEmpty) {
          return fallbackPrimary;
        }
      }
    }

    final widePool = applyExclude(notes);
    final widePicked = _takeWithVisibleText<Note>(
      widePool,
      reviewCount,
      rng,
      (note) => note.content,
    );
    if (widePicked.isNotEmpty || widePool.length == notes.length) {
      return widePicked;
    }
    return _takeWithVisibleText<Note>(
      notes,
      reviewCount,
      rng,
      (note) => note.content,
    );
  }

  /// 部分 Fisher-Yates 抽样：只需 O(k) 次交换即可等概率抽出 k 条，无需打乱整库。
  static List<T> _samplePartial<T>(List<T> source, int count, Random rng) {
    final list = List<T>.from(source);
    final take = count < list.length ? count : list.length;
    for (var i = 0; i < take; i++) {
      final j = i + rng.nextInt(list.length - i);
      final tmp = list[i];
      list[i] = list[j];
      list[j] = tmp;
    }
    return list.sublist(0, take);
  }

  /// 小组件回顾候选：优先挑有可见文字的笔记，挑不到再退回任意笔记。
  ///
  /// 口径与 [select] 的 `requireVisibleText` 一致：先按可见文字过滤、再按
  /// 时间范围取，范围内一条都没有时退回全库。区别只在判定顺序——这里先
  /// 洗牌、再边取边判，取满 [reviewCount] 就停。
  ///
  /// 以前是先对全库每条跑一次 `previewVisibleText`（完整 Markdown 解析）再
  /// 洗牌，1500 条的库上一次快照构建就是 600ms 级的开销。而「洗牌后取前 N 个
  /// 满足条件的」和「先筛出满足条件的再洗牌取前 N 个」分布相同，所以只要
  /// 抽到的前几条带文字，解析量就从整库降到十几条。
  static List<Note> selectWidgetCandidates({
    required List<Note> notes,
    int reviewDays = allDays,
    int reviewCount = 8,
    Random? random,
    DateTime? now,
  }) =>
      selectWidgetCandidatesFrom<Note>(
        notes: notes,
        reviewDays: reviewDays,
        reviewCount: reviewCount,
        random: random,
        now: now,
        displayTimeKey: (note) => noteWallClockKey(note.displayTime),
        contentOf: (note) => note.content,
      );

  /// [selectWidgetCandidates] 的通用版本：不关心调用方拿的是完整 [Note] 还是
  /// 只带 ISO 字符串的统计行（`WidgetStatNote`），日期比较与可见文字判定都
  /// 由回调提供。
  ///
  /// 时间范围按**精确时刻**比较（`reviewDays = 7` = 此刻往前 168 小时），
  /// 但比较的是挂钟时间键而不是 `DateTime`：18:00 请求「最近 7 天」时，
  /// 7 天前 09:00 必须在范围外。
  ///
  /// 早先这里退化成「按自然日比较」（只比 `yyyy-MM-dd`），窗口最多宽出
  /// 一整天，会把昨天同一时刻之前、但仍在 7 个日历日内的笔记收进来。
  /// 让统计行不必为了过滤去解析 1500 个本地 `DateTime`（每次都要查时区，
  /// 约 45µs）的代价，靠 ISO 串前 23 位比较就能拿到——见
  /// [noteWallClockKey]，与列表排序 `noteTimeKeySql` 同一口径。
  /// [now] 只给测试固定「此刻」用，生产不传。
  static List<T> selectWidgetCandidatesFrom<T>({
    required List<T> notes,
    required String Function(T note) displayTimeKey,
    required String Function(T note) contentOf,
    int reviewDays = allDays,
    int reviewCount = 8,
    Random? random,
    DateTime? now,
  }) {
    if (notes.isEmpty || reviewCount <= 0) {
      return <T>[];
    }

    final rng = random ?? Random();
    final inRange = _withinDays<T>(
      notes,
      reviewDays,
      displayTimeKey,
      now ?? DateTime.now(),
    );
    final primary = inRange.isEmpty ? notes : inRange;

    final picked = _takeWithVisibleText<T>(
      primary,
      reviewCount,
      rng,
      contentOf,
    );
    if (picked.isNotEmpty) {
      return picked;
    }

    // 范围内的笔记全是没有可见文字的（图片型日记）：回到全库找带文字的，
    // 和旧口径「范围内筛不到就退回全库文本笔记」一致。
    if (primary.length < notes.length) {
      final wider = _takeWithVisibleText<T>(notes, reviewCount, rng, contentOf);
      if (wider.isNotEmpty) {
        return wider;
      }
    }

    // 全库都没有可见文字：退回任意笔记，别让回顾卡片空着。
    return (List<T>.from(primary)..shuffle(rng)).take(reviewCount).toList();
  }

  static List<T> _withinDays<T>(
    List<T> notes,
    int reviewDays,
    String Function(T note) displayTimeKey,
    DateTime now,
  ) {
    final normalizedDays = reviewDays <= 0 ? allDays : reviewDays;
    // 999999 天 ≈ 2738 年，等于「不限」；顺带避开把 cutoff 算到公元前之后
    // 时间键比较失效的问题。
    if (normalizedDays >= allDays) {
      return notes;
    }
    // 区间下界取到毫秒，和排序键同精度：只比较 `yyyy-MM-dd` 会让窗口宽出
    // 将近一天（18:00 请求时，7 天前 09:00 也会被算进「最近 7 天」）。
    final cutoff = noteWallClockKey(
      now.subtract(Duration(days: normalizedDays)),
    );
    return notes
        .where((note) => displayTimeKey(note).compareTo(cutoff) >= 0)
        .toList();
  }

  static List<T> _takeWithVisibleText<T>(
    List<T> notes,
    int reviewCount,
    Random random,
    String Function(T note) contentOf,
  ) {
    final order = List<T>.from(notes)..shuffle(random);
    final picked = <T>[];
    for (final note in order) {
      if (MemosContentHelper.previewVisibleText(contentOf(note))
          .trim()
          .isEmpty) {
        continue;
      }
      picked.add(note);
      if (picked.length >= reviewCount) {
        break;
      }
    }
    return picked;
  }
}
