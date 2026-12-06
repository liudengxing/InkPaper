// OBS-02 · Obsidian 导入的持久化服务
//
// 职责边界（见 `obsidian_import_contract.dart`）：
// * `prepare`：读快照里的 Markdown、交给注入的解析回调、按**全库**（含归档与
//   软删行）查重，产出计划。它只读，不写库、不落附件、不登记来源。
// * `commit`：把附件复制进正式 `images/`，改写真名引用，一次事务写入笔记与
//   双向关系，成功后登记「已导入映射」。失败整批回滚并清掉本次新建、且没有
//   任何已写入笔记引用的附件。
//
// 刻意不做的事：
// * 不解析 Markdown（A 的解析器由调用方注入，测试里用假实现）；
// * 不覆盖已有笔记（首版默认跳过重复，源文变了或本地被改过都只提示）；
// * 不自行生成来源身份：sourceId 由用户在「新来源 / 已有来源」里确认。
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:inkpaper/models/note_model.dart';
import 'package:inkpaper/models/obsidian_import_models.dart';
import 'package:inkpaper/services/database_service.dart';
import 'package:inkpaper/services/obsidian_attachment_persister.dart';
import 'package:inkpaper/services/obsidian_import_contract.dart';
import 'package:inkpaper/services/obsidian_local_id.dart';
import 'package:inkpaper/utils/note_reference.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart' show DatabaseExecutor;

/// prepare 扫描到的 Markdown 条数超过上限。
///
/// 明确抛错而不是「扫到上限就当扫完了」：静默截断会让预览少几条、用户以为
/// 已经全量导入。上限默认足够大（2 万条），触发时说明 vault 规模需要另作处理。
class ObsidianImportLimitExceeded implements Exception {
  const ObsidianImportLimitExceeded({required this.count, required this.limit});

  final int count;
  final int limit;

  @override
  String toString() => 'Markdown 条数 $count 超过单次导入上限 $limit，未做截断，请分批导入';
}

/// 基于本地库与文件系统的 [ObsidianImportService] 实现。
class LocalObsidianImportService implements ObsidianImportService {
  LocalObsidianImportService({
    required DatabaseService database,
    required ObsidianSourceRegistry registry,
    required ObsidianMarkdownParseCallback parseMarkdown,
    ObsidianLocalIdResolver resolveLocalId = _defaultResolveLocalId,
    Future<Directory> Function()? imagesDirectoryProvider,
    DateTime Function()? now,
    this.maxNotesPerPlan = 20000,
  })  : _database = database,
        _registry = registry,
        _parseMarkdown = parseMarkdown,
        _resolveLocalId = resolveLocalId,
        _imagesDirectory = imagesDirectoryProvider ?? _defaultImagesDirectory,
        _now = now ?? DateTime.now;

  final DatabaseService _database;
  final ObsidianSourceRegistry _registry;
  final ObsidianMarkdownParseCallback _parseMarkdown;
  final ObsidianLocalIdResolver _resolveLocalId;
  final Future<Directory> Function() _imagesDirectory;
  final DateTime Function() _now;

  /// 单次 prepare 的 Markdown 上限；超过直接抛 [ObsidianImportLimitExceeded]。
  final int maxNotesPerPlan;

  static String _defaultResolveLocalId(ObsidianNoteIdentity identity) =>
      ObsidianLocalIdScheme.resolve(identity);

  static Future<Directory> _defaultImagesDirectory() async {
    final docs = await getApplicationDocumentsDirectory();
    return Directory(p.join(docs.path, 'images'));
  }

  static const String _relationReference = 'REFERENCE';
  static const String _relationReferencedBy = 'REFERENCED_BY';

  // ── prepare ───────────────────────────────────────────────────────────

  @override
  Future<ObsidianImportPlan> prepare(ObsidianPrepareRequest request) async {
    final source = request.source;
    final snapshot = request.snapshot;
    if (snapshot.sourceId != source.sourceId) {
      // 换来源等于换身份，靠换快照掩盖会让 Stable ID 与已导入记录全部错位。
      throw ArgumentError.value(
        snapshot.sourceId,
        'snapshot',
        '快照来源与 prepare 的来源不一致',
      );
    }

    final only = request.onlySourceKeys;
    final selected = <ObsidianVaultFile>[];
    for (final file in snapshot.files) {
      if (file.kind != ObsidianFileKind.markdown) {
        continue;
      }
      if (only != null && !only.contains(_sourceKeyOf(source.sourceId, file))) {
        continue;
      }
      selected.add(file);
    }
    if (selected.length > maxNotesPerPlan) {
      throw ObsidianImportLimitExceeded(
        count: selected.length,
        limit: maxNotesPerPlan,
      );
    }

    final index = snapshot.index;
    final root = Directory(snapshot.rootPath);
    final drafts = <ObsidianNoteDraft>[];
    final diagnostics = <ObsidianImportDiagnostic>[];
    final importTime = _now();

    for (final file in selected) {
      final identity = ObsidianNoteIdentity(
        sourceId: source.sourceId,
        relativePath: file.relativePath,
      );
      final String markdown;
      try {
        markdown = await File(
          p.join(root.path, file.relativePath.value),
        ).readAsString();
      } on Object catch (error) {
        // 单条读不出来不连坐整批：记诊断，其余照常进计划。
        diagnostics.add(
          ObsidianImportDiagnostic(
            code: ObsidianDiagnosticCode.fileUnreadable,
            message: '源文件读取失败：$error',
            severity: ObsidianDiagnosticSeverity.error,
            sourceKey: identity.sourceKey,
            relativePath: identity.relativePath,
          ),
        );
        continue;
      }

      final result = await _parseMarkdown(
        ObsidianParseRequest(
          markdown: markdown,
          identity: identity,
          fileFingerprint: file.fingerprint,
          index: index,
          options: request.options,
          importTime: importTime,
        ),
      );
      final draft = result.draft;
      if (draft == null) {
        // 解析器判成不可导入：把原因整批带给页面，不自己编一条空笔记。
        diagnostics.addAll(result.diagnostics);
        continue;
      }
      if (!draft.hasImportableContent) {
        diagnostics.add(
          ObsidianImportDiagnostic(
            code: ObsidianDiagnosticCode.emptyNote,
            message: '去掉 frontmatter 后没有正文，也没有可用图片',
            sourceKey: draft.sourceKey,
            relativePath: draft.relativePath,
          ),
        );
        continue;
      }
      drafts.add(draft);
    }

    final duplicates = await _detectDuplicates(source, drafts);
    return ObsidianImportPlan(
      planId: request.planId ??
          _planIdFor(source.sourceId, snapshot.rootPath, snapshot.capturedAt),
      source: source,
      snapshotRoot: snapshot.rootPath,
      drafts: drafts,
      duplicates: duplicates,
      diagnostics: diagnostics,
      options: request.options,
    );
  }

  String _sourceKeyOf(String sourceId, ObsidianVaultFile file) =>
      '$sourceId|${file.relativePath.value}';

  /// 计划 ID：同一来源、同一暂存根、同一次快照恒定，便于 `rebindPlan` 与重试
  /// 校验「是不是同一次 prepare 的产物」。
  String _planIdFor(String sourceId, String rootPath, DateTime capturedAt) {
    final digest = sha1
        .convert(
          utf8.encode('$sourceId|$rootPath|${capturedAt.toIso8601String()}'),
        )
        .toString();
    return 'obs_${digest.substring(0, 16)}';
  }

  /// 全库查重。
  ///
  /// 「全库」是字面意思：直接查 `notes` 裸表，**软删行也算存在**（重导不能把
  /// 用户在回收站里删掉的记录复活），也不依赖首页是否加载过这些行。
  Future<List<ObsidianDuplicateCandidate>> _detectDuplicates(
    ObsidianImportSource source,
    List<ObsidianNoteDraft> drafts,
  ) async {
    if (drafts.isEmpty) {
      return const <ObsidianDuplicateCandidate>[];
    }
    final idByKey = <String, String>{
      for (final draft in drafts)
        draft.sourceKey: _resolveLocalId(draft.identity),
    };
    final rows = await _noteRows(idByKey.values.toSet());
    final bindings = <String, ObsidianImportBinding>{
      for (final binding in await _registry.bindingsForSource(source.sourceId))
        binding.sourceKey: binding,
    };

    final duplicates = <ObsidianDuplicateCandidate>[];
    for (final draft in drafts) {
      final localId = idByKey[draft.sourceKey]!;
      final row = rows[localId];
      final binding = bindings[draft.sourceKey];
      if (row == null && binding == null) {
        continue;
      }
      final ObsidianDuplicateKind kind;
      if (row == null) {
        // 有映射、行却没了：说明行被彻底清掉（或库被换过），旧映射不可信。
        kind = ObsidianDuplicateKind.contentChanged;
      } else if (row.isDeleted) {
        // 软删：绝不复活，按「同一条记录已存在」跳过。
        kind = ObsidianDuplicateKind.exact;
      } else if (binding == null) {
        // 同 ID 已有行但没有映射（旧数据 / 注册表被清）：无从判断，按源文可能
        // 已变处理，默认跳过，不覆盖用户可能改过的正文。
        kind = ObsidianDuplicateKind.contentChanged;
      } else if (binding.contentFingerprint.isNotEmpty &&
          _contentFingerprint(row.content) != binding.contentFingerprint) {
        // 本地正文与导入时写进去的不一致 → 用户编辑过，优先级高于「源文变了」。
        kind = ObsidianDuplicateKind.localEdited;
      } else if (binding.fileFingerprint == draft.fileFingerprint) {
        kind = ObsidianDuplicateKind.exact;
      } else {
        kind = ObsidianDuplicateKind.contentChanged;
      }
      duplicates.add(
        ObsidianDuplicateCandidate(
          sourceKey: draft.sourceKey,
          existingNoteId: localId,
          kind: kind,
        ),
      );
    }
    return duplicates;
  }

  // ── commit ────────────────────────────────────────────────────────────

  @override
  Future<ObsidianImportSummary> commit(ObsidianCommitRequest request) async {
    final plan = request.plan;
    final source = plan.source;
    final importTime = _now();
    final skippedByUser = <String>{...request.skippedSourceKeys};
    final candidates = plan.pendingDrafts
        .where((draft) => !skippedByUser.contains(draft.sourceKey))
        .toList(growable: false);

    final imagesDir = await _imagesDirectory();
    final snapshotRoot = Directory(plan.snapshotRoot);
    final createdFiles = <String>[];
    final prepared = <_PreparedObsidianNote>[];
    final failedKeys = <String>[];
    final diagnostics = <ObsidianImportDiagnostic>[];
    var missingImages = 0;
    var unresolvedLinks = 0;
    var unsupportedItems = 0;

    // 关系与链接改写都要「相对路径 → 本地 ID」。范围外的记录不查库也能算出来：
    // 派生规则是纯函数，同一身份恒定同 ID。
    final idByPath = <String, String>{
      for (final draft in plan.drafts)
        draft.relativePath.value: _resolveLocalId(draft.identity),
    };

    for (final draft in candidates) {
      unresolvedLinks += draft.unresolvedLinks.length;
      unsupportedItems += draft.diagnostics
          .where(
            (diagnostic) =>
                diagnostic.code == ObsidianDiagnosticCode.unsupportedSyntax ||
                diagnostic.code == ObsidianDiagnosticCode.unsupportedAttachment,
          )
          .length;

      final mediaLinks = draft.media
          .where((link) => link.isResolved && link.resolvedRelativePath != null)
          .toList(growable: false);
      final mediaPaths = <String>{
        for (final link in mediaLinks) link.resolvedRelativePath!.value,
      };
      final rewrite = <String, String>{};
      var savedImagesForNote = 0;

      if (plan.options.importImages && mediaPaths.isNotEmpty) {
        final result = await persistObsidianAttachments(
          sourceRoot: snapshotRoot,
          imagesDir: imagesDir,
          sourceRelativePaths: mediaPaths,
        );
        createdFiles.addAll(result.createdFiles);
        for (final copy in result.copies) {
          rewrite[copy.sourceRelativePath] = copy.localRelativePath;
        }
        if (result.failures.isNotEmpty) {
          // 附件不齐就整条不写：宁可少一条，也不落一篇图全是半截的笔记。
          missingImages += result.failures.length;
          failedKeys.add(draft.sourceKey);
          diagnostics.add(
            ObsidianImportDiagnostic(
              code: ObsidianDiagnosticCode.imageMissing,
              message:
                  '缺图未提交：${result.failures.map((f) => f.sourceRelativePath).join('、')}',
              severity: ObsidianDiagnosticSeverity.error,
              sourceKey: draft.sourceKey,
              relativePath: draft.relativePath,
            ),
          );
          continue;
        }
        savedImagesForNote = rewrite.length;
      }

      final content = _renderContent(
        draft,
        rewrite: rewrite,
        idByPath: idByPath,
        sourceId: source.sourceId,
      );
      prepared.add(
        _PreparedObsidianNote(
          id: _resolveLocalId(draft.identity),
          sourceKey: draft.sourceKey,
          relativePath: draft.relativePath,
          content: content,
          tags: draft.tags,
          createdAt: draft.createdAt ?? importTime,
          fileFingerprint: draft.fileFingerprint,
          savedImages: savedImagesForNote,
        ),
      );
    }

    if (prepared.isEmpty) {
      // 没有任何一条能写：本次新建的附件没人引用，清掉。
      await _discardUnreferenced(
        createdFiles: createdFiles,
        referenced: const <String>{},
        imagesDir: imagesDir,
      );
      return ObsidianImportSummary(
        outcome: failedKeys.isEmpty
            ? ObsidianImportOutcome.allDuplicates
            : ObsidianImportOutcome.failed,
        skippedDuplicates: plan.duplicates.length + skippedByUser.length,
        failedNotes: failedKeys.length,
        missingImages: missingImages,
        unresolvedLinks: unresolvedLinks,
        unsupportedItems: unsupportedItems,
        failedSourceKeys: failedKeys,
        diagnostics: diagnostics,
      );
    }

    final relations = _buildRelations(
      prepared,
      plan,
      idByPath,
      sourceId: source.sourceId,
    );
    final insertedIds = <String>{};
    var skippedExisting = 0;
    try {
      final inserted = await _database.runNoteWriteTransaction(
        (txn) async {
          final ids = <String>{};
          // 事务内复核：prepare 到 commit 之间库可能变了（同一批被点两次、
          // 别的窗口刚写完）。软删也算存在，不复活。
          final existing = await _existingIdsIn(
            txn,
            prepared.map((note) => note.id),
          );
          for (final note in prepared) {
            if (existing.contains(note.id)) {
              skippedExisting++;
              continue;
            }
            await txn.insert('notes', note.toNote().toMap());
            ids.add(note.id);
          }

          // 第二遍：关系。只认本批真正插进去的来源笔记发出的边——关系由来源
          // 那一侧正文决定。已存在目标只补入边，不碰它原有的关系与正文。
          for (final entry in relations.entries) {
            final ownerId = entry.key;
            final effective = entry.value
                .where((item) => ids.contains(item['memoId']))
                .toList(growable: false);
            if (effective.isEmpty) {
              continue;
            }
            if (ids.contains(ownerId)) {
              await txn.update(
                'notes',
                <String, Object?>{'relations': jsonEncode(effective)},
                where: 'id = ?',
                whereArgs: <Object?>[ownerId],
              );
              continue;
            }
            final incoming = effective
                .where((item) => item['type'] == _relationReferencedBy)
                .toList(growable: false);
            if (incoming.isEmpty) {
              continue;
            }
            await _appendIncomingRelations(txn, ownerId, incoming);
          }
          return ids;
        },
        // 一行都没插进去时语料没变，别推进修订号（零新增不刷新已浏览窗口）。
        shouldBumpRevision: (ids) => ids.isNotEmpty,
      );
      insertedIds.addAll(inserted);
    } on Object catch (error) {
      // 事务已回滚：本次新建的附件没有任何行引用它们。
      await _discardUnreferenced(
        createdFiles: createdFiles,
        referenced: const <String>{},
        imagesDir: imagesDir,
      );
      debugPrint('Obsidian 导入写入数据库失败，已回滚：$error');
      return ObsidianImportSummary.failed(
        failedSourceKeys: <String>[
          ...failedKeys,
          ...prepared
              .where((note) => !insertedIds.contains(note.id))
              .map((note) => note.sourceKey),
        ],
        diagnostics: diagnostics,
      );
    }

    // 写库成功。清掉「本次新建、但没有任何已写入笔记引用」的附件——典型来源
    // 是复制成功后这条被事务判成已存在而跳过。
    final referenced = <String>{
      for (final note in prepared)
        if (insertedIds.contains(note.id)) ..._referencedImages(note.content),
    };
    await _discardUnreferenced(
      createdFiles: createdFiles,
      referenced: referenced,
      imagesDir: imagesDir,
    );

    // 映射必须在事务成功之后登记：先写映射再写笔记，失败会留下「已导入」的
    // 假记录，重导直接被判成重复。
    for (final note in prepared) {
      if (!insertedIds.contains(note.id)) {
        continue;
      }
      try {
        await _registry.saveBinding(
          ObsidianImportBinding(
            sourceId: source.sourceId,
            relativePath: note.relativePath,
            localNoteId: note.id,
            fileFingerprint: note.fileFingerprint,
            contentFingerprint: _contentFingerprint(note.content),
            importedAt: importTime,
          ),
        );
      } on Object catch (error) {
        // 笔记已经写进去了，这里失败不能让调用方以为「没导入」：重导时同 ID
        // 行仍会被判重复，不会产生副本。
        diagnostics.add(
          ObsidianImportDiagnostic(
            code: ObsidianDiagnosticCode.duplicatePath,
            message: '已导入映射登记失败：$error',
            sourceKey: note.sourceKey,
            relativePath: note.relativePath,
          ),
        );
      }
    }

    final imported = insertedIds.length;
    final skippedDuplicates =
        plan.duplicates.length + skippedByUser.length + skippedExisting;
    final ObsidianImportOutcome outcome;
    if (failedKeys.isNotEmpty) {
      outcome = imported == 0
          ? ObsidianImportOutcome.failed
          : ObsidianImportOutcome.partial;
    } else if (imported == 0) {
      outcome = ObsidianImportOutcome.allDuplicates;
    } else {
      outcome = ObsidianImportOutcome.completed;
    }

    return ObsidianImportSummary(
      outcome: outcome,
      importedNotes: imported,
      skippedDuplicates: skippedDuplicates,
      failedNotes: failedKeys.length,
      savedImages: prepared
          .where((note) => insertedIds.contains(note.id))
          .fold<int>(0, (sum, note) => sum + note.savedImages),
      missingImages: missingImages,
      unresolvedLinks: unresolvedLinks,
      unsupportedItems: unsupportedItems,
      failedSourceKeys: failedKeys,
      diagnostics: diagnostics,
    );
  }

  // ── 正文渲染 ──────────────────────────────────────────────────────────

  /// 把草稿正文渲染成最终写库的 Markdown。
  ///
  /// * 图片嵌入 → `![图片](images/<内容寻址名>)`；复制失败的嵌入保持原文（该条
  ///   本来就不会提交）；
  /// * 笔记链接 → `[[<本地 ID>?text=<标题>]]`，指向同一批或早先导入的稳定 ID；
  /// * 未解析 / 外部 / 自锚点链接一律保持原文，不做猜测；
  /// * 需要时在最前面补 `# 文件名`，最后附回原始 frontmatter（可读 YAML 块）。
  ///
  /// 区间替换从后往前做，避免前面的替换让后面区间的偏移失效。
  String _renderContent(
    ObsidianNoteDraft draft, {
    required Map<String, String> rewrite,
    required Map<String, String> idByPath,
    required String sourceId,
  }) {
    final links = draft.links.toList()
      ..sort((left, right) => right.span.start.compareTo(left.span.start));
    var body = draft.content;
    for (final link in links) {
      final replacement = _replacementFor(
        link,
        rewrite: rewrite,
        idByPath: idByPath,
        sourceId: sourceId,
      );
      if (replacement == null) {
        continue;
      }
      final start = link.span.start;
      final end = link.span.end;
      if (start < 0 || end > body.length || end <= start) {
        continue;
      }
      body = body.replaceRange(start, end, replacement);
    }

    final buffer = StringBuffer();
    if (draft.needsTitleHeading) {
      buffer
        ..write('# ')
        ..write(draft.title)
        ..write('\n\n');
    }
    buffer.write(body);

    final preserved = draft.frontmatter.preservedBlock;
    if (preserved != null && preserved.trim().isNotEmpty) {
      // 用可靠围栏包成可读 YAML 代码块：既保留用户手写的属性，也不让 YAML
      // 被当成正文渲染。原文里若已有 ``` 则加长围栏，避免提前闭合。
      final fence = _fenceFor(preserved);
      buffer
        ..write('\n\n')
        ..write(fence)
        ..write('yaml\n')
        ..write(preserved.trimRight())
        ..write('\n')
        ..write(fence)
        ..write('\n');
    }
    return buffer.toString();
  }

  String? _replacementFor(
    ObsidianLinkTarget link, {
    required Map<String, String> rewrite,
    required Map<String, String> idByPath,
    required String sourceId,
  }) {
    if (link.isMedia) {
      final relativePath = link.resolvedRelativePath?.value;
      if (relativePath == null || !link.isResolved) {
        return null;
      }
      final local = rewrite[relativePath];
      if (local == null) {
        // 没复制（选项关闭或复制失败）：保留原文，该条由 summary 计数说明。
        return null;
      }
      return '![图片]($local)';
    }
    if (!link.isNoteLink || !link.isResolved) {
      return null;
    }
    final relativePath = link.resolvedRelativePath?.value;
    if (relativePath == null) {
      return null;
    }
    final targetId =
        idByPath[relativePath] ?? _resolvePathId(relativePath, sourceId);
    final title = link.alias.trim().isNotEmpty
        ? link.alias.trim()
        : _stemOf(relativePath);
    return '[[${NoteReference(targetId, title: title).payload}]]';
  }

  /// 目标不在本次计划范围内（例如只重试失败集合）时，按同一派生规则算 ID。
  String _resolvePathId(String relativePath, String sourceId) {
    final path = ObsidianRelativePath.tryParseScanned(relativePath);
    if (path == null) {
      return relativePath;
    }
    return _resolveLocalId(
      ObsidianNoteIdentity(sourceId: sourceId, relativePath: path),
    );
  }

  static String _stemOf(String relativePath) {
    final name = p.basenameWithoutExtension(relativePath);
    return name.isEmpty ? relativePath : name;
  }

  static String _fenceFor(String block) {
    var fence = '```';
    while (block.contains(fence)) {
      fence = '$fence`';
    }
    return fence;
  }

  // ── 关系 ──────────────────────────────────────────────────────────────

  /// 组装双向关系：来源笔记记 REFERENCE，目标记 REFERENCED_BY。
  ///
  /// 只处理「解析成功且目标是笔记」的链接；自引用不算关系。
  Map<String, List<Map<String, dynamic>>> _buildRelations(
    List<_PreparedObsidianNote> prepared,
    ObsidianImportPlan plan,
    Map<String, String> idByPath, {
    required String sourceId,
  }) {
    final timestamp = _now().toIso8601String();
    final result = <String, List<Map<String, dynamic>>>{};
    for (final note in prepared) {
      final draft = plan.draftFor(note.sourceKey);
      if (draft == null) {
        continue;
      }
      for (final link in draft.noteLinks) {
        if (!link.isResolved) {
          continue;
        }
        final relativePath = link.resolvedRelativePath?.value;
        if (relativePath == null) {
          continue;
        }
        final targetId =
            idByPath[relativePath] ?? _resolvePathId(relativePath, sourceId);
        if (targetId == note.id) {
          // 自己引自己不是关系（与 UnifiedReferenceManager 的重建口径一致）。
          continue;
        }
        (result[note.id] ??= <Map<String, dynamic>>[]).add(
          _relation(
            memoId: note.id,
            relatedMemoId: targetId,
            type: _relationReference,
            createdAt: timestamp,
          ),
        );
        (result[targetId] ??= <Map<String, dynamic>>[]).add(
          _relation(
            memoId: note.id,
            relatedMemoId: targetId,
            type: _relationReferencedBy,
            createdAt: timestamp,
          ),
        );
      }
    }
    return result;
  }

  static Map<String, dynamic> _relation({
    required String memoId,
    required String relatedMemoId,
    required String type,
    required String createdAt,
  }) =>
      <String, dynamic>{
        'memoId': memoId,
        'relatedMemoId': relatedMemoId,
        'type': type,
        'synced': false,
        'createdAt': createdAt,
      };

  /// 给已经存在的行补「被引用」关系：只追加缺失项，不动它原有关系。
  ///
  /// 已软删的行不补——它在回收站里，补上去也看不见，恢复后会带着过期入边。
  Future<void> _appendIncomingRelations(
    DatabaseExecutor txn,
    String ownerId,
    List<Map<String, dynamic>> incoming,
  ) async {
    final rows = await txn.query(
      'notes',
      columns: const <String>['relations', 'rowStatus'],
      where: 'id = ?',
      whereArgs: <Object?>[ownerId],
      limit: 1,
    );
    if (rows.isEmpty) {
      return;
    }
    if (rows.first['rowStatus']?.toString() == 'DELETED') {
      return;
    }
    final existing = _decodeRelations(rows.first['relations']);
    final existingKeys = existing.map(_relationKey).toSet();
    final additions = incoming
        .where((item) => !existingKeys.contains(_relationKey(item)))
        .toList(growable: false);
    if (additions.isEmpty) {
      return;
    }
    await txn.update(
      'notes',
      <String, Object?>{
        'relations': jsonEncode(<Map<String, dynamic>>[
          ...existing,
          ...additions,
        ]),
      },
      where: 'id = ?',
      whereArgs: <Object?>[ownerId],
    );
  }

  static List<Map<String, dynamic>> _decodeRelations(Object? raw) {
    if (raw is! String || raw.isEmpty) {
      return <Map<String, dynamic>>[];
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is List) {
        return decoded
            .whereType<Map<Object?, Object?>>()
            .map(Map<String, dynamic>.from)
            .toList();
      }
    } on Object catch (_) {
      // 坏掉的关系列当成空：补边比整批失败更有价值，且不会删原有内容。
    }
    return <Map<String, dynamic>>[];
  }

  static String _relationKey(Map<String, dynamic> relation) =>
      '${relation['type']}|${relation['memoId']}|${relation['relatedMemoId']}';

  // ── 库查询 ────────────────────────────────────────────────────────────

  /// 查一批 id 在裸 `notes` 表里的行（**含软删**），用于查重与只读判断。
  Future<Map<String, _NoteRow>> _noteRows(Set<String> ids) async {
    if (ids.isEmpty) {
      return <String, _NoteRow>{};
    }
    final db = await _database.database;
    final all = ids.toList(growable: false);
    final result = <String, _NoteRow>{};
    const batchSize = 900;
    for (var start = 0; start < all.length; start += batchSize) {
      final slice = all.sublist(
        start,
        (start + batchSize).clamp(0, all.length),
      );
      final placeholders = List.filled(slice.length, '?').join(',');
      final rows = await db.rawQuery(
        "SELECT id, content, IFNULL(rowStatus, 'NORMAL') AS rowStatus "
        'FROM notes WHERE id IN ($placeholders)',
        slice,
      );
      for (final row in rows) {
        final id = row['id'];
        if (id is String) {
          result[id] = _NoteRow(
            content: (row['content'] as String?) ?? '',
            rowStatus: (row['rowStatus'] as String?) ?? 'NORMAL',
          );
        }
      }
    }
    return result;
  }

  Future<Set<String>> _existingIdsIn(
    DatabaseExecutor txn,
    Iterable<String> ids,
  ) async {
    final all = ids.toSet().toList(growable: false);
    final found = <String>{};
    const batchSize = 900;
    for (var start = 0; start < all.length; start += batchSize) {
      final slice = all.sublist(
        start,
        (start + batchSize).clamp(0, all.length),
      );
      final placeholders = List.filled(slice.length, '?').join(',');
      final rows = await txn.rawQuery(
        'SELECT id FROM notes WHERE id IN ($placeholders)',
        slice,
      );
      for (final row in rows) {
        final id = row['id'];
        if (id is String) {
          found.add(id);
        }
      }
    }
    return found;
  }

  // ── 附件清理 ──────────────────────────────────────────────────────────

  /// 正文里引用到的本地图片名（只认 `images/` 前缀）。
  Set<String> _referencedImages(String content) {
    final result = <String>{};
    for (final match in _markdownImageTarget.allMatches(content)) {
      final target = match.group(1);
      if (target != null && target.startsWith('images/')) {
        result.add(target.substring('images/'.length));
      }
    }
    return result;
  }

  static final RegExp _markdownImageTarget =
      RegExp(r'!\[[^\]]*\]\(([^)\s]+)\)');

  Future<void> _discardUnreferenced({
    required List<String> createdFiles,
    required Set<String> referenced,
    required Directory imagesDir,
  }) async {
    if (createdFiles.isEmpty) {
      return;
    }
    await rollbackCreatedAttachments(
      createdFiles: createdFiles,
      referencedLocalRelativePaths: <String>{
        for (final name in referenced) 'images/$name',
      },
      imagesDir: imagesDir,
    );
  }

  static String _contentFingerprint(String content) =>
      sha1.convert(utf8.encode(content)).toString();
}

/// 一条准备落库的笔记。
class _PreparedObsidianNote {
  const _PreparedObsidianNote({
    required this.id,
    required this.sourceKey,
    required this.relativePath,
    required this.content,
    required this.tags,
    required this.createdAt,
    required this.fileFingerprint,
    required this.savedImages,
  });

  final String id;
  final String sourceKey;
  final ObsidianRelativePath relativePath;
  final String content;
  final List<String> tags;
  final DateTime createdAt;
  final String fileFingerprint;

  /// 这条自己复制/复用成功的附件数；只有真正落库时才计入 summary。
  final int savedImages;

  Note toNote() => Note(
        id: id,
        content: content,
        createdAt: createdAt,
        // 沿用旧导入口径：更新时间取创建时间，时间线保持一致。
        updatedAt: createdAt,
        tags: List<String>.of(tags),
      );
}

class _NoteRow {
  const _NoteRow({required this.content, required this.rowStatus});

  final String content;
  final String rowStatus;

  bool get isDeleted => rowStatus == 'DELETED';
}
