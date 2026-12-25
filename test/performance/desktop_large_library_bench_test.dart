// ============================================================================
// WP-14 · 5,000 篇大库性能压测（真实 DatabaseService · SQLite FFI 内存库）
//
// 测量项：
//   1. 冷启动全量加载：打开服务后一次性读取 5,000 篇并构造完整 Note；
//   2. 全文搜索：常见关键词 / 稀有关键词单次查询耗时；
//   3. 标签索引聚合：全库标签计数 + 多级标签树构建。
//
// 每项先预热 1–2 次，再迭代 8 次取中位数 / 均值 / 最大值；阈值按计划指标
// 留 2–3 倍宽松防抖余量。输出统一带 `[BENCH]` 前缀，不依赖网络与平台通道。
// ============================================================================

import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/models/note_model.dart';
import 'package:inkpaper/screens/desktop/desktop_tag_tree.dart';
import 'package:inkpaper/services/database_service.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const int _noteCount = 5000;
const int _warmupRuns = 2;
const int _measureRuns = 8;

const List<String> _tagPool = <String>[
  '工作/项目A',
  '工作/会议',
  '读书',
  '生活/健身',
  '旅行',
  'AI/模型',
  '随笔',
  '购物',
];

const String _commonKeyword = '笔记';
const String _rareKeyword = '量子纠缠';

Future<Database> _openBenchDb() async {
  sqfliteFfiInit();
  databaseFactory = databaseFactoryFfi;
  return databaseFactory.openDatabase(
    inMemoryDatabasePath,
    options: OpenDatabaseOptions(
      version: DatabaseService.schemaVersion,
      singleInstance: false,
      onCreate: (db, version) async {
        await DatabaseService.createSchema(db);
      },
    ),
  );
}

Note _benchNote(int index) {
  final stamp = DateTime(2026).add(Duration(minutes: index));
  final tags = <String>[
    _tagPool[index % _tagPool.length],
    _tagPool[(index + 3) % _tagPool.length],
  ];
  final rare = index % 250 == 0;
  final content = StringBuffer()
    ..writeln('# 笔记 $index')
    ..writeln(
      '今天记录一条关于 Flutter 渲染管线与状态管理的笔记 $index，'
      '讨论列表滚动与重建细节。${rare ? _rareKeyword : ''}',
    )
    ..writeln(
      '![图片](file:///local/img_${index.toString().padLeft(6, '0')}.png)',
    )
    ..writeln('- [ ] 跟进后续事项')
    ..writeln('#${tags[0].replaceAll('/', '/')} #${tags[1]}');
  return Note(
    id: 'note_${index.toString().padLeft(6, '0')}',
    content: content.toString(),
    createdAt: stamp,
    updatedAt: stamp,
    tags: tags,
    isSynced: true,
  );
}

/// 单次计时结果统计。
class _Stats {
  _Stats(this.samples);

  final List<Duration> samples;

  int get count => samples.length;

  List<int> get _sortedMicros =>
      samples.map((d) => d.inMicroseconds).toList()..sort();

  Duration get median {
    final sorted = _sortedMicros;
    return Duration(microseconds: sorted[sorted.length ~/ 2]);
  }

  Duration get mean => Duration(
        microseconds:
            samples.map((d) => d.inMicroseconds).reduce((a, b) => a + b) ~/
                count,
      );

  Duration get max => samples.reduce((a, b) => a > b ? a : b);

  String report(String label) {
    final p50 = median.inMicroseconds / 1000;
    final avg = mean.inMicroseconds / 1000;
    final maxMs = max.inMicroseconds / 1000;
    return '[BENCH] $label: n=$count p50=${p50.toStringAsFixed(1)}ms '
        'avg=${avg.toStringAsFixed(1)}ms max=${maxMs.toStringAsFixed(1)}ms';
  }
}

Future<Duration> _measure(Future<void> Function() action) async {
  final sw = Stopwatch()..start();
  await action();
  sw.stop();
  return sw.elapsed;
}

void main() {
  late Database db;
  late DatabaseService service;

  setUp(() async {
    db = await _openBenchDb();
    DatabaseService.debugOverrideDatabase(db);
    service = DatabaseService();

    final batch = <Note>[];
    for (var i = 0; i < _noteCount; i++) {
      batch.add(_benchNote(i));
    }
    // 分事务批量写入，避免 5,000 次单行 upsert 拖慢装配。
    for (var i = 0; i < batch.length; i += 500) {
      final end = math.min(i + 500, batch.length);
      await service.insertNotesBatch(batch.sublist(i, end));
    }
  });

  tearDown(() async {
    DatabaseService.debugOverrideDatabase(null);
    await db.close();
  });

  test(
    '5,000 篇大库：冷启动加载 / 全文搜索 / 标签聚合性能达标',
    () async {
      // ── 1. 冷启动全量加载 ──────────────────────────────────────────────
      final loadSamples = <Duration>[];
      for (var i = 0; i < _warmupRuns + _measureRuns; i++) {
        final elapsed = await _measure(service.getNotes);
        if (i >= _warmupRuns) {
          loadSamples.add(elapsed);
        }
      }
      final loaded = await service.getNotes();
      expect(loaded.length, _noteCount, reason: '内存库应完整加载 5,000 篇');
      final loadStats = _Stats(loadSamples);
      // 计划指标：冷启动 < 1.5s；宽松余量后硬阈值 1.5s。
      debugPrint(loadStats.report('冷启动全量加载 5,000 篇'));
      expect(loadStats.max, lessThan(const Duration(milliseconds: 1500)));

      // ── 2. 全文搜索 ────────────────────────────────────────────────────
      // 口径 A：SQL 行查询（searchNoteRowsAfter，仅取原始行，不构造 Note），
      //        对应「查询响应」指标；计划要求全文搜索 < 150ms。
      Future<List<Map<String, Object?>>> rowsCommon() =>
          service.searchNoteRowsAfter(_commonKeyword, limit: _noteCount);
      Future<List<Map<String, Object?>>> rowsRare() =>
          service.searchNoteRowsAfter(_rareKeyword, limit: _noteCount);

      final rowsCommonSamples = <Duration>[];
      for (var i = 0; i < _warmupRuns + _measureRuns; i++) {
        final elapsed = await _measure(rowsCommon);
        if (i >= _warmupRuns) {
          rowsCommonSamples.add(elapsed);
        }
      }
      final rowsRareSamples = <Duration>[];
      for (var i = 0; i < _warmupRuns + _measureRuns; i++) {
        final elapsed = await _measure(rowsRare);
        if (i >= _warmupRuns) {
          rowsRareSamples.add(elapsed);
        }
      }

      // 口径 B：端到端 searchNotes（含命中行完整 Note 构造）。常见关键词命中
      // 全库，耗时主要是 5,000 个 Note 的构造（与冷加载同一成本项），单列
      // 宽松阈值；稀有关键词命中极少，端到端接近 SQL 口径。
      Future<List<Note>> searchCommon() => service.searchNotes(_commonKeyword);
      Future<List<Note>> searchRare() => service.searchNotes(_rareKeyword);

      final commonSamples = <Duration>[];
      for (var i = 0; i < _warmupRuns + _measureRuns; i++) {
        final elapsed = await _measure(searchCommon);
        if (i >= _warmupRuns) {
          commonSamples.add(elapsed);
        }
      }
      final rareSamples = <Duration>[];
      for (var i = 0; i < _warmupRuns + _measureRuns; i++) {
        final elapsed = await _measure(searchRare);
        if (i >= _warmupRuns) {
          rareSamples.add(elapsed);
        }
      }

      final commonHits = await searchCommon();
      final rareHits = await searchRare();
      expect(commonHits.length, _noteCount);
      expect(rareHits.length, (_noteCount / 250).round());
      expect((await rowsCommon()).length, _noteCount);
      expect((await rowsRare()).length, (_noteCount / 250).round());

      final rowsCommonStats = _Stats(rowsCommonSamples);
      final rowsRareStats = _Stats(rowsRareSamples);
      final commonStats = _Stats(commonSamples);
      final rareStats = _Stats(rareSamples);
      // 计划指标：SQL 查询响应 < 150ms；硬阈值 150ms。
      debugPrint(rowsCommonStats.report('SQL 行查询 · 常见关键词「$_commonKeyword」'));
      debugPrint(rowsRareStats.report('SQL 行查询 · 稀有关键词「$_rareKeyword」'));
      debugPrint(commonStats.report('端到端搜索 · 常见关键词「$_commonKeyword」'));
      debugPrint(rareStats.report('端到端搜索 · 稀有关键词「$_rareKeyword」'));
      expect(rowsCommonStats.max, lessThan(const Duration(milliseconds: 150)));
      expect(rowsRareStats.max, lessThan(const Duration(milliseconds: 150)));
      // 端到端常见命中（全库 Note 构造）宽松上限 600ms。
      expect(commonStats.max, lessThan(const Duration(milliseconds: 600)));
      expect(rareStats.max, lessThan(const Duration(milliseconds: 150)));

      // ── 3. 标签索引聚合（计数 + 多级树）─────────────────────────────────
      // 口径 A：全量读取 + 计数 + 建树（接近桌面 TagIndexController.reload）。
      final tagCombinedSamples = <Duration>[];
      for (var i = 0; i < _warmupRuns + _measureRuns; i++) {
        final elapsed = await _measure(() async {
          final notes = await service.getNotes();
          final counts = countNoteTags(notes);
          final tree = buildDesktopTagTree(counts);
          expect(tree, isNotEmpty);
        });
        if (i >= _warmupRuns) {
          tagCombinedSamples.add(elapsed);
        }
      }

      // 口径 B：纯内存聚合（已加载笔记 → 计数 + 多级树）。
      final allNotes = await service.getNotes();
      final tagMemorySamples = <Duration>[];
      for (var i = 0; i < _warmupRuns + _measureRuns; i++) {
        final elapsed = await _measure(() async {
          final counts = countNoteTags(allNotes);
          final tree = buildDesktopTagTree(counts);
          expect(tree, isNotEmpty);
        });
        if (i >= _warmupRuns) {
          tagMemorySamples.add(elapsed);
        }
      }
      final tagCounts = countNoteTags(allNotes);
      final tagTree = buildDesktopTagTree(tagCounts);
      expect(tagCounts.length, _tagPool.length);
      expect(tagTree, isNotEmpty);

      final tagCombinedStats = _Stats(tagCombinedSamples);
      final tagMemoryStats = _Stats(tagMemorySamples);
      // 宽松阈值：全量读取 + 聚合 < 1000ms；纯内存聚合 < 100ms。
      debugPrint(tagCombinedStats.report('标签索引聚合（全量读取 + 计数 + 建树）'));
      debugPrint(tagMemoryStats.report('标签索引聚合（纯内存计数 + 建树）'));
      expect(
        tagCombinedStats.max,
        lessThan(const Duration(milliseconds: 1000)),
      );
      expect(tagMemoryStats.max, lessThan(const Duration(milliseconds: 100)));

      debugPrint('[BENCH] 标签数=${tagCounts.length} '
          '根标签节点=${tagTree.length}');
    },
    timeout: const Timeout(Duration(minutes: 5)),
  );
}
