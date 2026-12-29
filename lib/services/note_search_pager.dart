import 'package:flutter/foundation.dart';
import 'package:inkpaper/models/note_model.dart';

/// 搜索结果的一页（`OPT-05`）。
///
/// 首页搜索改为「先拿首批、再按需续页」：一次只构造一页的 [Note]，避免上万条
/// 命中时把整库都从 map 转成对象（单条 3 次 `DateTime.parse`，实测 20k 库
/// 一万条命中要 600ms 以上）。
@immutable
class NoteSearchPage {
  const NoteSearchPage({
    required this.notes,
    required this.hasMore,
    this.nextCreatedAt,
    this.nextId,
  });

  /// 本页最终可见的笔记（已经按调用方的可见性规则过滤过）。
  final List<Note> notes;

  /// 数据库是否还有没读到的行。
  ///
  /// 判定只认最后一次查询的结果：刚好凑满一页时这里是 true，等下一段读回来
  /// 是空（或不足一页）才翻成 false，所以「到底了」永远由数据库说了算。
  final bool hasMore;

  /// 续页游标：本页最后一条**已消费数据库行**的 `createdAt` 原样字符串。
  ///
  /// 用「最后一条已消费的行」而不是「第几行」当边界，翻页才不会因为中途有
  /// 笔记被删（行整体前移）而漏掉下一条。这里刻意保留数据库里的原字符串，
  /// 不经过 [Note] 的 `DateTime` 再格式化，避免任何精度或时区差异让比较对不上。
  final String? nextCreatedAt;

  /// 续页游标的次级键，与 [nextCreatedAt] 一起构成 `(createdAt, id)` 边界。
  final String? nextId;

  /// 是否拿到了可以继续往下查的游标。
  bool get hasCursor => nextCreatedAt != null && nextId != null;

  static const NoteSearchPage empty = NoteSearchPage(
    notes: <Note>[],
    hasMore: false,
  );
}

/// 从数据库按顺序收一段搜索结果（`OPT-05`）。
///
/// 数据库只负责「按稳定顺序给一段行」，「哪些行算命中、要不要继续凑」是业务
/// 过滤，放在这里可以用假的取数函数直接覆盖「整批被过滤」「末端到底」这些分支，
/// 不必摆一个大库来触发。
///
/// - [fetchRows] 按 `(createdAt, id)` 游标返回该边界之后的至多 `limit` 行，
///   不构造 [Note]；
/// - [isVisible] 与首页原来的过滤口径一致（可见性 + 有正文或有附件）；
/// - [inMemoryById] 是首页缓存里按 id 建好的索引，用来保留「内存里更新过的
///   同一条笔记优先生效」这个既有行为；传 null 表示内存里没有可替代的版本。
///
/// 单页可见结果不足 [limit] 时会继续向数据库要下一段，直到凑满或数据库给不出
/// 更多行。游标每看过一行就前进一步（含被过滤掉的行），所以被过滤的记录不会
/// 让后面的可见结果被跳过。
Future<NoteSearchPage> collectNoteSearchPage({
  required Future<List<Map<String, dynamic>>> Function(
    int limit,
    String? afterCreatedAt,
    String? afterId,
  ) fetchRows,
  required bool Function(Note note) isVisible,
  required int limit,
  String? afterCreatedAt,
  String? afterId,
  Set<String> pendingDeletedIds = const <String>{},
  Map<String, Note>? inMemoryById,
}) async {
  if (limit <= 0) {
    return NoteSearchPage.empty;
  }

  // 两个键要么都有、要么都不用：只给一个时无法构成边界，退回从头查。
  var cursorCreatedAt =
      afterCreatedAt != null && afterId != null ? afterCreatedAt : null;
  var cursorId = cursorCreatedAt == null ? null : afterId;
  var consumedAny = false;

  final visible = <Note>[];
  var drained = false;

  while (visible.length < limit) {
    // 每次都按整批要：被过滤的行多时，按缺口逐行要会把一次扫描拆成一串
    // 往返查询（一行一次），比多读几行贵得多。
    final rows = await fetchRows(limit, cursorCreatedAt, cursorId);
    if (rows.isEmpty) {
      drained = true;
      break;
    }

    var consumedInBatch = 0;
    for (final row in rows) {
      final rowCreatedAt = row['createdAt'];
      final rowId = row['id'];
      if (rowCreatedAt is! String || rowId is! String) {
        // 排序键缺失就没法继续推进游标，宁可停下也不再重复读同一批。
        debugPrint('搜索结果缺少排序键，停在当前页: createdAt=$rowCreatedAt id=$rowId');
        drained = true;
        break;
      }

      // 每看过一行游标就前进一步：续页必须接着原来的扫描位置往下走。
      // 提前凑满时这一批里没看的行不算消费，下一次会重新读到。
      cursorCreatedAt = rowCreatedAt;
      cursorId = rowId;
      consumedInBatch++;
      consumedAny = true;

      // 点了删除、还在撤销窗口里的行不必构造 Note，按 id 就能判掉
      if (pendingDeletedIds.contains(rowId)) {
        continue;
      }
      // 命中内存缓存时直接复用，跳过冗余的 Note.fromMap 与 DateTime.parse
      final current = inMemoryById?[rowId] ?? Note.fromMap(row);
      if (!isVisible(current)) {
        continue;
      }
      visible.add(current);
      if (visible.length == limit) {
        break;
      }
    }

    if (drained) {
      break;
    }
    // 先看这一批有没有剩下没消费的行：凑满一页就提前收工时，哪怕这一批本身
    // 不满 limit（比如末尾只剩两行、第一行就凑满了），剩下的行也必须留给下一次，
    // 不能因为「短批」就认定数据库到底了——否则那些行永远到不了界面。
    if (consumedInBatch < rows.length) {
      break;
    }
    // 整批都消费完了，而且这一段本来就没取满，说明数据库后面已经没有了；
    // 正好取满一页时这里不成立，「还有没有下一页」留给下一次查询去确认。
    if (rows.length < limit) {
      drained = true;
      break;
    }
  }

  return NoteSearchPage(
    notes: visible,
    hasMore: !drained,
    nextCreatedAt: consumedAny ? cursorCreatedAt : null,
    nextId: consumedAny ? cursorId : null,
  );
}
