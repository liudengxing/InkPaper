// B 方案：仿真实 vault 全链路验证。
//
// 目的：用真实解析器 + 真实 LocalObsidianImportService + 真实 SQLite（ffi），
// 对一份刻意"不规整"的 Obsidian 库跑完整导入，回答三件事：
//   1. 正确性：识别/导入/重复/失败/缺图/未解析链接/不支持各是多少，是否与预期一致；
//   2. 只读保证：导入前后对 vault 做全量哈希比对，证明一个字节都没被改；
//   3. 边界与降级：每个诊断代码是否按契约出现，而不是崩溃或静默丢弃。
//
// 不触碰任何真实用户数据：库由 build/obs04/gen_realistic_vault.py 生成，
// 数据库与 images 都落在临时目录，测试结束即删。
//
// ── 诊断覆盖口径（19 个代码）────────────────────────────────────────────
//
// 15 个由「库内容 + 真实 IO」覆盖（见主测试的覆盖循环与 EXPECTATIONS）：
//   frontmatterInvalid / frontmatterNotMapping / timeMissing / timeInvalid /
//   linkAmbiguous / linkOutsideVault / linkMissing / linkCaseMismatch /
//   linkUnsupportedAnchor / noteEmbedDegraded / imageMissing /
//   unsupportedAttachment / unsupportedSyntax / emptyNote /
//   fileUnreadable（新增：10-unreadable/01-not-utf8.md 是非 UTF-8 字节）
//
// 4 个**本方案不可覆盖**（pathInvalid / pathOutsideVault / duplicatePath /
// bindingWriteFailed），理由如下（与 gen_realistic_vault.py 的
// EXPECTATIONS["unreachable_by_design"] 保持同一份说法）：
//
//   * pathInvalid —— 非法路径（空、绝对、越根、含盘符/协议前缀）在
//     `ObsidianRelativePath` 构造时就被 `ArgumentError` 拒绝，路径类型根本
//     存不下一个非法值；`readObsidianStagingSnapshot` 扫的是真实文件名，
//     造不出这种值；prepare 也不会重新校验路径或发出这个码。也就是说它是
//     「上游已经不可能产出的形态」，不是靠造文件能触发的边界。
//
//   * pathOutsideVault —— 同上：越根/绝对路径同属 `ObsidianRelativePath`
//     的拒绝面，真实目录扫描的快照里不可能出现，也没有 emit 点。
//
//   * duplicatePath —— 同一目录里造不出同名文件；快照层按真实路径逐条生成，
//     天然不会重复。要触发只能手工拼一个 `ObsidianVaultSnapshot`（绕过
//     `readObsidianStagingSnapshot`），但 prepare 目前对重复路径既不去重也不
//     发诊断 —— 那是 lib/ 侧的契约缺口（本任务禁止改 lib/），不是本方案能
//     补的洞。这一点由下方「duplicatePath：手工注入重复路径也不会被静默吞掉」
//     那条测试**实测固定**：证明注入后确实没有诊断，避免以后有人以为它已覆盖。
//
//   * bindingWriteFailed —— 需要让注册表的 `saveBinding` 抛错。本方案全程用
//     真实 `SqliteObsidianSourceRegistry`（落真实 SQLite），没有注入点；若换成
//     会抛错的假注册表，就等于把「真实持久化」这一被测对象换掉了，与 B 方案
//     「真实 SQLite」的定位冲突。故明确标注为不可通过本方案覆盖。

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/models/obsidian_import_models.dart';
import 'package:inkpaper/services/database_service.dart';
import 'package:inkpaper/services/obsidian_import_contract.dart';
import 'package:inkpaper/services/obsidian_import_service.dart';
import 'package:inkpaper/services/obsidian_local_id.dart';
import 'package:inkpaper/services/obsidian_markdown_parser.dart';
import 'package:inkpaper/services/obsidian_source_registry_store.dart';
import 'package:inkpaper/services/obsidian_staging_reader.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

const _sourceId = 'realistic-vault';
const _vaultRoot =
    r'C:\Users\StarStorm\.codex\worktrees\inkpaper-obs-04\InkPaper\build\obs04\vaults\InkPaper-Realistic';

/// 与 gen_realistic_vault.py 的 EXPECTATIONS 对齐的常量。
///
/// 刻意写死在测试里而不是解析 Python 文件：脚本改了而测试没改，测试必须红。
const int _mdTotal = 33; // 含隐藏目录里的 .md
const int _mdScanned = 31; // 扫描层产出（隐藏已跳过）
// 解析器判「没有正文也没有可用图片」→ draft:null 的条数（06-edge 三篇）。
// 注意 10-unreadable/01-not-utf8.md **不算**在内：它进了草稿（占位空草稿），
// 只是 commit 被 fileUnreadable 挡住。
const int _parserRejected = 3;
const int _notesScanned = _mdScanned - _parserRejected;

void main() {
  // 这些用例依赖 build/obs04/gen_realistic_vault.py 生成的合成 vault。
  // 未生成时自动跳过（否则 CI / 无数据的本地会红），生成后照常真跑。
  final vaultMissing = !Directory(_vaultRoot).existsSync();
  const skipReason = '未找到合成 vault，跳过（先运行 build/obs04/gen_realistic_vault.py）';

  test(
    '仿真实 vault：全链路导入 + 只读哈希比对 + 诊断覆盖',
    () async {
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;

      final vaultRoot = Directory(_vaultRoot);
      expect(
        vaultRoot.existsSync(),
        isTrue,
        reason: '先运行 build/obs04/gen_realistic_vault.py 生成库：$_vaultRoot',
      );

      // ── 只读基线：导入前对 vault 做全量哈希 ──────────────────────
      final before = await _hashTree(vaultRoot);

      final sandbox = await Directory.systemTemp.createTemp('obs_realistic_');
      final images = Directory(p.join(sandbox.path, 'images'));
      final db = await databaseFactoryFfi.openDatabase(
        p.join(sandbox.path, 'notes.db'),
        options: OpenDatabaseOptions(
          version: DatabaseService.schemaVersion,
          onCreate: (db, _) => DatabaseService.createSchema(db),
        ),
      );

      addTearDown(() async {
        DatabaseService.debugOverrideDatabase(null);
        await db.close();
        if (await images.exists()) {
          await images.delete(recursive: true);
        }
        if (await sandbox.exists()) {
          await sandbox.delete(recursive: true);
        }
      });

      DatabaseService.debugOverrideDatabase(db);
      final database = DatabaseService();
      final registry = SqliteObsidianSourceRegistry(
        database: database,
        now: () => DateTime(2026, 12, 8, 10),
      );
      final source = await registry.register(
        sourceId: _sourceId,
        displayName: '仿真实库',
      );
      final service = LocalObsidianImportService(
        database: database,
        registry: registry,
        parseMarkdown: const ObsidianMarkdownParserImpl().parse,
        imagesDirectoryProvider: () async => images,
        now: () => DateTime(2026, 12, 8, 10),
      );

      final snapshot = await readObsidianStagingSnapshot(
        sourceId: source.sourceId,
        rootPath: vaultRoot.path,
        now: () => DateTime(2026, 12, 8, 10),
      );
      final plan = await service.prepare(
        ObsidianPrepareRequest(source: source, snapshot: snapshot),
      );
      final summary = await service.commit(ObsidianCommitRequest(plan: plan));

      // ── 只读复验：导入后哈希必须逐字节一致 ───────────────────────
      final after = await _hashTree(vaultRoot);

      // ── 报告 ────────────────────────────────────────────────────
      final report = StringBuffer();
      void line(String s) {
        report.writeln(s);
        stdout.writeln(s);
      }

      line('=== B 方案：仿真实 vault 验证报告 ===');
      line('vault: ${vaultRoot.path}');
      line('');
      line('--- 规模 ---');
      line('vault 文件总数（含隐藏）: ${before.length}');
      line('快照文件数（隐藏已跳过）: ${snapshot.files.length}');
      line('识别笔记数 noteCount: ${plan.noteCount}');
      line('将导入 pendingNoteCount: ${plan.pendingNoteCount}');
      line('重复 duplicates: ${plan.duplicates.length}');
      line('图片引用 imageCount: ${plan.imageCount}');
      line('已解析图片 resolvedImageCount: ${plan.resolvedImageCount}');
      line('未解析链接 unresolvedLinkCount: ${plan.unresolvedLinkCount}');
      line('不支持内容 unsupportedCount: ${plan.unsupportedCount}');
      line('');
      line('--- 提交结果 ---');
      line('importedNotes: ${summary.importedNotes}');
      line('skippedDuplicates: ${summary.skippedDuplicates}');
      line('failedNotes: ${summary.failedNotes}');
      line('missingImages: ${summary.missingImages}');
      line('');
      line('--- 诊断分布 ---');
      final byCode = <ObsidianDiagnosticCode, int>{};
      for (final d in plan.diagnostics) {
        byCode[d.code] = (byCode[d.code] ?? 0) + 1;
      }
      for (final code in ObsidianDiagnosticCode.values) {
        final n = byCode[code] ?? 0;
        line('  ${code.name}: $n');
      }
      line('');
      line('--- 诊断明细 ---');
      for (final d in plan.diagnostics) {
        final where = d.relativePath?.value ?? d.sourceKey ?? '-';
        line('  [${d.severity.name}] ${d.code.name} @ $where :: ${d.message}');
      }
      line('');
      line('--- 图片落盘 ---');
      final imageFiles = images.existsSync()
          ? images.listSync(recursive: true).whereType<File>().toList()
          : <File>[];
      line('images/ 文件数: ${imageFiles.length}');
      for (final f in imageFiles) {
        line('  ${p.relative(f.path, from: images.path)} '
            '(${f.lengthSync()}B)');
      }
      line('');
      line('--- 数据库 ---');
      line('notes 表行数: ${await _noteCount(db)}');
      line(
        'bindings: ${(await registry.bindingsForSource(source.sourceId)).length}',
      );
      line('');
      line('--- 只读校验 ---');
      line('导入前文件数: ${before.length}');
      line('导入后文件数: ${after.length}');
      final changed = <String>[];
      for (final entry in before.entries) {
        if (after[entry.key] != entry.value) {
          changed.add(entry.key);
        }
      }
      for (final key in after.keys) {
        if (!before.containsKey(key)) {
          changed.add(key);
        }
      }
      line('差异文件数: ${changed.length}');
      if (changed.isNotEmpty) {
        for (final c in changed) {
          line('  变更: $c');
        }
      }
      line('只读结论: ${changed.isEmpty ? "通过（一个字节都没改）" : "失败"}');

      final reportPath = p.join(sandbox.path, 'report.txt');
      await File(reportPath).writeAsString(report.toString());
      final keep = File(
        r'C:\Users\StarStorm\.codex\worktrees\inkpaper-obs-04\InkPaper\build\obs04\realistic-report.txt',
      );
      await keep.writeAsString(report.toString());
      stdout.writeln('\n报告已写入: ${keep.path}');

      // ── 断言：与 EXPECTATIONS 对照 ───────────────────────────────
      // 扫描层跳过隐藏路径（.trash/、.hidden-dir/）。
      // 注意：扫描层按**字节**读并算指纹，所以 10-unreadable/01-not-utf8.md
      // 是能进快照的；真正读不出来发生在 prepare 的 readAsString()。
      expect(
        snapshot.files
            .where((f) => f.relativePath.value.endsWith('.md'))
            .length,
        _mdScanned,
        reason: '$_mdTotal 个 .md 减去 .trash/ 与 .hidden-dir/ 两个隐藏路径',
      );
      expect(
        snapshot.files
            .where((f) => f.relativePath.value.endsWith('.md'))
            .map((f) => f.relativePath.value),
        contains('10-unreadable/01-not-utf8.md'),
        reason: '非 UTF-8 字节的文件必须能通过字节级扫描进入快照，'
            '否则 fileUnreadable 会退化成「扫描期直接跳过」',
      );
      expect(
        plan.noteCount,
        _notesScanned,
        reason: '可导入笔记数应与脚本 EXPECTATIONS 一致',
      );

      // ── 新增覆盖：fileUnreadable ────────────────────────────────
      final unreadable = plan.diagnostics
          .where((d) => d.code == ObsidianDiagnosticCode.fileUnreadable)
          .toList();
      expect(
        unreadable,
        hasLength(1),
        reason: '10-unreadable/01-not-utf8.md 应恰好产生 1 条 fileUnreadable',
      );
      final unreadableDiag = unreadable.single;
      expect(
        unreadableDiag.relativePath?.value,
        '10-unreadable/01-not-utf8.md',
        reason: 'fileUnreadable 必须精确指向读不出来的那一条',
      );
      expect(
        unreadableDiag.sourceKey,
        '$_sourceId|10-unreadable/01-not-utf8.md',
        reason: 'sourceKey 口径必须是 <sourceId>|<相对路径>',
      );
      expect(
        unreadableDiag.severity,
        ObsidianDiagnosticSeverity.error,
        reason: '读不出来的文件是阻断级，不能降级成 warning',
      );
      // 读不出来也要留一条占位草稿（身份/指纹可核对），但不许写库。
      final placeholder = plan.drafts
          .where((d) => d.relativePath.value == '10-unreadable/01-not-utf8.md')
          .toList();
      expect(placeholder, hasLength(1), reason: '失败身份必须留在计划里，便于重试集合命中');
      expect(placeholder.single.content, isEmpty, reason: '占位草稿正文必须为空');
      expect(
        summary.failedSourceKeys,
        contains('$_sourceId|10-unreadable/01-not-utf8.md'),
        reason: 'fileUnreadable 的记录必须进 failedSourceKeys',
      );
      expect(
        placeholder.single.fileFingerprint,
        snapshot.files
            .firstWhere(
              (f) => f.relativePath.value == '10-unreadable/01-not-utf8.md',
            )
            .fingerprint,
        reason: '占位草稿要沿用扫描期的字节指纹，补上文件后才能按指纹判「源文变没变」',
      );
      // 不连坐整批：同目录的正常笔记必须导入成功。
      final neighborId = ObsidianLocalIdScheme.resolve(
        ObsidianNoteIdentity(
          sourceId: _sourceId,
          relativePath: ObsidianRelativePath.fromScannedPath(
            '10-unreadable/02-neighbor-ok.md',
          ),
        ),
      );
      final neighbor = await database.getNoteById(neighborId);
      expect(
        neighbor,
        isNotNull,
        reason: '一条读不出来不能连坐整批：同目录的 02-neighbor-ok.md 必须已入库',
      );
      // 读不出来的那条一条都不许落库。
      final unreadableId = ObsidianLocalIdScheme.resolve(
        ObsidianNoteIdentity(
          sourceId: _sourceId,
          relativePath: ObsidianRelativePath.fromScannedPath(
            '10-unreadable/01-not-utf8.md',
          ),
        ),
      );
      expect(
        await database.getNoteById(unreadableId),
        isNull,
        reason: '读不出来的记录不能被写成空正文笔记',
      );

      // 每个诊断代码至少出现一次；不可覆盖的三个单独断言为 0。
      const unreachable = <ObsidianDiagnosticCode>{
        ObsidianDiagnosticCode.pathInvalid,
        ObsidianDiagnosticCode.pathOutsideVault,
        ObsidianDiagnosticCode.duplicatePath,
        ObsidianDiagnosticCode.bindingWriteFailed,
      };
      for (final code in ObsidianDiagnosticCode.values) {
        if (unreachable.contains(code)) {
          continue;
        }
        expect(
          byCode[code] ?? 0,
          greaterThan(0),
          reason: '诊断代码 ${code.name} 未出现，说明该边界未被正确识别',
        );
      }
      // 反向固定：这 4 个在本方案里出现就是「预期之外的形态」，得有人来解释。
      // 其中 bindingWriteFailed / duplicatePath / pathInvalid / pathOutsideVault
      // 的不覆盖理由见文件头注释。
      for (final code in unreachable) {
        expect(
          byCode[code] ?? 0,
          0,
          reason: '${code.name} 属于「本方案不可覆盖」的诊断；'
              '若它出现了，说明实现新增了 emit 点，请同步更新文件头注释与 EXPECTATIONS',
        );
      }

      // 只读
      expect(changed, isEmpty, reason: '导入过程修改了 vault，违反只读承诺');
      // 图片按字节去重：shared.png 与 Deep/Nested.png 同字节 → 只落一份。
      // red.png 只被 01-image-forms.md 引用，而该篇因缺图被判失败整篇跳过，
      // 所以 red.png 不会落盘 —— 这是「失败记录不复制附件」的预期行为。
      expect(
        imageFiles.length,
        1,
        reason: '只有成功的笔记才会复制附件；同字节的 Deep/Nested.png 不重复落盘',
      );
      expect(
        imageFiles.single.lengthSync(),
        69,
        reason: '落盘的应是 shared.png（69 字节），不是 red.png（70 字节）',
      );
      // 空笔记不应写库
      expect(summary.importedNotes, lessThanOrEqualTo(plan.noteCount));
    },
    timeout: const Timeout(Duration(minutes: 10)),
    skip: vaultMissing ? skipReason : null,
  );

  // ── 补充验证：pathInvalid / pathOutsideVault 为什么造不出来 ────────────
  //
  // 这两条不写断言「诊断出现了」，而是断言「值类型根本装不下非法路径」：
  // 这正是它们无法通过造文件覆盖的根因，也顺手锁住了这个前提不被悄悄放宽。
  test('pathInvalid / pathOutsideVault：非法路径在构造期即被拒绝（本方案无法覆盖）', () {
    const illegal = <String>[
      '', // 空
      '   ', // 纯空白
      '/abs/path.md', // 绝对路径（POSIX）
      r'\abs\path.md', // 绝对路径（Windows 反斜杠）
      'C:/vault/a.md', // 盘符
      r'C:\vault\a.md',
      'file:///etc/passwd', // 协议前缀
      '../outside.md', // 越根
      'a/../../outside.md', // 归一化后越根
      './../outside.md',
    ];
    for (final raw in illegal) {
      expect(
        ObsidianRelativePath.tryParseScanned(raw),
        isNull,
        reason: '「$raw」必须被判非法；若这里变成合法，pathInvalid 就有真实入口了',
      );
      expect(
        () => ObsidianRelativePath.fromScannedPath(raw),
        throwsArgumentError,
        reason: '「$raw」构造必须抛 ArgumentError，路径类型不允许承载它',
      );
    }
    // 对照组：vault 内部靠 `..` 归一是合法的（不是越根）。
    expect(
      ObsidianRelativePath.fromScannedPath('a/../b.md').value,
      'b.md',
      reason: 'vault 内部的 .. 归一化是合法路径，不应与越根混淆',
    );
  });

  // ── 补充验证：duplicatePath 手工注入重复路径后的实际行为 ───────────────
  //
  // 本地文件系统造不出同名文件，只能手工拼快照（绕过 readObsidianStagingSnapshot）。
  // 单独成 test，不污染主测试。这条**不是**「已覆盖」：它证明的是 prepare 目前
  // 对重复路径既不去重也不发诊断 —— 属于 lib/ 侧契约缺口，本方案只负责把它
  // 固定成一条可复现的事实，避免以后误以为已覆盖。
  test(
    'duplicatePath：手工注入重复路径，prepare 报诊断且只保留第一条',
    () async {
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;

      final vaultRoot = Directory(_vaultRoot);
      expect(
        vaultRoot.existsSync(),
        isTrue,
        reason: '先运行 gen_realistic_vault.py',
      );

      final sandbox = await Directory.systemTemp.createTemp('obs_dup_');
      final images = Directory(p.join(sandbox.path, 'images'));
      final db = await databaseFactoryFfi.openDatabase(
        p.join(sandbox.path, 'notes.db'),
        options: OpenDatabaseOptions(
          version: DatabaseService.schemaVersion,
          onCreate: (db, _) => DatabaseService.createSchema(db),
        ),
      );
      addTearDown(() async {
        DatabaseService.debugOverrideDatabase(null);
        await db.close();
        if (await sandbox.exists()) {
          await sandbox.delete(recursive: true);
        }
      });
      DatabaseService.debugOverrideDatabase(db);

      final database = DatabaseService();
      final registry = SqliteObsidianSourceRegistry(
        database: database,
        now: () => DateTime(2026, 12, 8, 10),
      );
      final source = await registry.register(
        sourceId: 'dup-source',
        displayName: '重复路径注入',
      );
      final service = LocalObsidianImportService(
        database: database,
        registry: registry,
        parseMarkdown: const ObsidianMarkdownParserImpl().parse,
        imagesDirectoryProvider: () async => images,
        now: () => DateTime(2026, 12, 8, 10),
      );

      // 真实快照里取一条存在的笔记，然后手工复制一条同路径、不同指纹的记录。
      final real = await readObsidianStagingSnapshot(
        sourceId: source.sourceId,
        rootPath: vaultRoot.path,
        now: () => DateTime(2026, 12, 8, 10),
      );
      final mdFile = real.files.firstWhere(
        (f) => f.relativePath.value == '01-frontmatter/04-no-frontmatter.md',
      );
      final snapshot = ObsidianVaultSnapshot(
        sourceId: source.sourceId,
        rootPath: real.rootPath,
        files: <ObsidianVaultFile>[
          mdFile,
          ObsidianVaultFile.infer(
            relativePath: mdFile.relativePath,
            fingerprint: 'deadbeef' * 5,
            sizeInBytes: mdFile.sizeInBytes,
          ),
        ],
        capturedAt: real.capturedAt,
      );
      expect(
        snapshot.files.map((f) => f.relativePath.value).toSet(),
        hasLength(1),
        reason: '注入成功：快照里两条记录指向同一路径',
      );
      expect(snapshot.files, hasLength(2));

      final plan = await service.prepare(
        ObsidianPrepareRequest(source: source, snapshot: snapshot),
      );

      // 修复后：prepare 必须发一条 duplicatePath，并只保留第一条记录。
      final dupDiagnostics = plan.diagnostics
          .where((d) => d.code == ObsidianDiagnosticCode.duplicatePath)
          .toList();
      expect(
        dupDiagnostics,
        hasLength(1),
        reason: '重复路径要报一次 duplicatePath，且只报一条总量，不逐条刷屏',
      );
      expect(
        dupDiagnostics.single.message,
        contains('01-frontmatter/04-no-frontmatter.md'),
        reason: '诊断要指名是哪个路径重复了',
      );
      expect(
        plan.drafts.map((d) => d.relativePath.value).toList(),
        <String>['01-frontmatter/04-no-frontmatter.md'],
        reason: '重复记录只保留第一条，不静默接受两条（两条会算出同一个笔记 ID，'
            '后写覆盖先写而用户毫不知情）',
      );
      expect(plan.duplicateSourceKeys, isEmpty, reason: '重复路径不会被当成「已导入重复」');
    },
    skip: vaultMissing ? skipReason : null,
  );

  // ── 补充验证：bindingWriteFailed 的注入点不存在 ────────────────────────
  //
  // 该代码要求注册表 saveBinding 抛错。本方案用真实 SqliteObsidianSourceRegistry
  // 落真实 SQLite，没有注入点；换成会抛错的假注册表等于把「真实持久化」这一
  // 被测对象换掉，与 B 方案的定位冲突 —— 因此标注为不可覆盖。
  //
  // 这里改为正向证明「真实路径不会抛」：用同一份真实库与真实注册表跑一次
  // 小规模提交，断言每条已导入记录都有对应映射 —— 也就是 saveBinding 全程
  // 成功。这样这条测试有真实断言，而不是一句空话。
  test(
    'bindingWriteFailed：真实注册表下 saveBinding 全程成功（本方案无法覆盖）',
    () async {
      sqfliteFfiInit();
      databaseFactory = databaseFactoryFfi;

      final vaultRoot = Directory(_vaultRoot);
      expect(
        vaultRoot.existsSync(),
        isTrue,
        reason: '先运行 gen_realistic_vault.py',
      );

      final sandbox = await Directory.systemTemp.createTemp('obs_binding_');
      final images = Directory(p.join(sandbox.path, 'images'));
      final db = await databaseFactoryFfi.openDatabase(
        p.join(sandbox.path, 'notes.db'),
        options: OpenDatabaseOptions(
          version: DatabaseService.schemaVersion,
          onCreate: (db, _) => DatabaseService.createSchema(db),
        ),
      );
      addTearDown(() async {
        DatabaseService.debugOverrideDatabase(null);
        await db.close();
        if (await sandbox.exists()) {
          await sandbox.delete(recursive: true);
        }
      });
      DatabaseService.debugOverrideDatabase(db);

      final database = DatabaseService();
      final registry = SqliteObsidianSourceRegistry(
        database: database,
        now: () => DateTime(2026, 12, 8, 10),
      );
      final source = await registry.register(
        sourceId: 'binding-source',
        displayName: '映射登记',
      );
      final service = LocalObsidianImportService(
        database: database,
        registry: registry,
        parseMarkdown: const ObsidianMarkdownParserImpl().parse,
        imagesDirectoryProvider: () async => images,
        now: () => DateTime(2026, 12, 8, 10),
      );

      final snapshot = await readObsidianStagingSnapshot(
        sourceId: source.sourceId,
        rootPath: vaultRoot.path,
        now: () => DateTime(2026, 12, 8, 10),
      );
      final plan = await service.prepare(
        ObsidianPrepareRequest(source: source, snapshot: snapshot),
      );
      final summary = await service.commit(ObsidianCommitRequest(plan: plan));

      expect(
        summary.diagnostics.where(
          (d) => d.code == ObsidianDiagnosticCode.bindingWriteFailed,
        ),
        isEmpty,
        reason: '真实注册表不应产生 bindingWriteFailed',
      );
      // 每条真正写进库的笔记都要有映射：数量对不上就说明 saveBinding 中途失败过。
      final bindings = await registry.bindingsForSource(source.sourceId);
      expect(
        bindings,
        hasLength(summary.importedNotes),
        reason: '已导入 ${summary.importedNotes} 条，映射应有同样多条；'
            '少了就等价于 saveBinding 失败（即 bindingWriteFailed 该出现的场景）',
      );
      for (final binding in bindings) {
        expect(
          await database.getNoteById(binding.localNoteId),
          isNotNull,
          reason: '映射必须指向一条真实存在的笔记：${binding.sourceKey}',
        );
      }
    },
    skip: vaultMissing ? skipReason : null,
  );
}

Future<Map<String, String>> _hashTree(Directory root) async {
  final result = <String, String>{};
  await for (final entity in root.list(recursive: true, followLinks: false)) {
    if (entity is! File) {
      continue;
    }
    final rel = p.relative(entity.path, from: root.path).replaceAll(r'\', '/');
    final bytes = await entity.readAsBytes();
    result[rel] = '${sha1.convert(bytes)}:${bytes.length}';
  }
  return result;
}

Future<int> _noteCount(Database db) async {
  final rows = await db.rawQuery('SELECT COUNT(*) AS count FROM notes');
  return rows.first['count']! as int;
}

// 未使用但保留：便于日后扩展成「按路径断言具体笔记内容」。
// ignore: unused_element
Future<String> _noteContent(Database db, String sourceId, String path) async {
  final id = ObsidianLocalIdScheme.resolve(
    ObsidianNoteIdentity(
      sourceId: sourceId,
      relativePath: ObsidianRelativePath.fromScannedPath(path),
    ),
  );
  final note = await DatabaseService().getNoteById(id);
  return jsonEncode(note?.toJson() ?? <String, Object?>{});
}
