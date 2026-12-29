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
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:inkpaper/models/note_model.dart';
import 'package:inkpaper/models/obsidian_import_models.dart';
import 'package:inkpaper/platform/app_storage.dart';
import 'package:inkpaper/services/database_service.dart';
import 'package:inkpaper/services/obsidian_attachment_persister.dart';
import 'package:inkpaper/services/obsidian_import_contract.dart';
import 'package:inkpaper/services/obsidian_local_id.dart';
import 'package:inkpaper/services/obsidian_source_registry_store.dart';
import 'package:inkpaper/utils/note_reference.dart';
import 'package:path/path.dart' as p;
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

  /// 一次导入会话的图片目录。
  Future<Directory> get imagesDir => _imagesDirectory();
  final DateTime Function() _now;

  /// 同一个服务实例上的提交串行队列：两批同时复制同一张内容寻址图片时，
  /// 一方失败回滚可能删掉另一方刚写好的文件。串行是最小的可证明边界。
  Future<void> _commitQueue = Future<void>.value();

  /// 单次 prepare 的 Markdown 上限；超过直接抛 [ObsidianImportLimitExceeded]。
  final int maxNotesPerPlan;

  static String _defaultResolveLocalId(ObsidianNoteIdentity identity) =>
      ObsidianLocalIdScheme.resolve(identity);

  static Future<Directory> _defaultImagesDirectory() async {
    final docs = await getAppDataDirectory();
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
    final seenPaths = <String>{};
    for (final file in snapshot.files) {
      if (file.kind != ObsidianFileKind.markdown) {
        continue;
      }
      if (only != null && !only.contains(_sourceKeyOf(source.sourceId, file))) {
        continue;
      }
      selected.add(file);
    }
    // 同一来源的清单里出现重复路径：契约要求「不静默覆盖」。快照来自真实目录
    // 扫描时不可能重复，但手工构造、或将来接入别的清单来源就可能，两条同路径
    // 记录会算出同一个笔记 ID，后写覆盖先写而用户毫不知情。
    final unique = <ObsidianVaultFile>[];
    for (final file in selected) {
      if (!seenPaths.add(file.relativePath.value)) {
        continue;
      }
      unique.add(file);
    }
    final duplicateCount = selected.length - unique.length;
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
    if (duplicateCount > 0) {
      // 报一次总量而不是每条报一遍：重复项本身没有独立的可指认身份
      // （路径与被保留的那条相同），逐条报会让同一句话出现多行。
      final repeated = <String>[
        for (final entry in _countByPath(selected).entries)
          if (entry.value > 1) entry.key,
      ]..sort();
      diagnostics.add(
        ObsidianImportDiagnostic(
          code: ObsidianDiagnosticCode.duplicatePath,
          message: '清单里有 $duplicateCount 条重复路径，只保留第一条：'
              '${repeated.join("、")}',
          sourceKey: '${source.sourceId}|${repeated.first}',
          relativePath: ObsidianRelativePath.fromScannedPath(repeated.first),
        ),
      );
    }

    for (final file in unique) {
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
        // 读不出来也要留一条可核对的占位草稿：失败身份若不进计划，补上文件
        // 后连 rebind / 重试集合都找不到它，范围就静默丢了。commit 会因为
        // 这条 error 诊断跳过它，不会把空正文写进库里。
        drafts.add(_unreadableDraft(identity, file));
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
      // 解析成功也要带上解析器给的诊断：frontmatter 非法、链接歧义、大小写
      // 不匹配、锚点降级等都只在草稿里，不汇总到计划层的话页面与摘要一律
      // 看不到，用户会以为「导入成功且没有任何问题」。
      diagnostics.addAll(result.diagnostics);
      // 缺图不是解析失败，而是「这次还不该写」：草稿仍留在计划里，身份、
      // 路径和原始指纹才能被 rebind 核对；补图后经重试集合重新 prepare 就
      // 走回公开流程。commit 依赖诊断跳过它并计入 failedSourceKeys。
      // 外链与首版不支持的消息不在「本地图片」口径里，不算缺图。
      var blocked = false;
      if (request.options.importImages) {
        final missing = <String>[
          for (final link in draft.media)
            if (!link.isExternal &&
                link.resolution != ObsidianLinkResolution.unsupported &&
                link.resolvedRelativePath == null)
              link.target,
        ];
        if (missing.isNotEmpty) {
          blocked = true;
          for (final target in missing) {
            diagnostics.add(
              ObsidianImportDiagnostic(
                code: ObsidianDiagnosticCode.imageMissing,
                message: '图片在快照里找不到：$target',
                severity: ObsidianDiagnosticSeverity.error,
                sourceKey: draft.sourceKey,
                relativePath: draft.relativePath,
              ),
            );
          }
        }
      }
      // 空笔记只略过「既没有可导入内容、又没被拦下」的记录：被拦下的要在
      // 摘要里如实报失败，不能降级成一句 warning。
      if (!draft.hasImportableContent && !blocked) {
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

  /// 按相对路径计数，用于定位重复项。
  Map<String, int> _countByPath(Iterable<ObsidianVaultFile> files) {
    final counts = <String, int>{};
    for (final file in files) {
      final path = file.relativePath.value;
      counts[path] = (counts[path] ?? 0) + 1;
    }
    return counts;
  }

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
      if (row == null) {
        // 映射残留但行已彻底删除：旧映射失去承载对象，允许按稳定身份重新导入。
        continue;
      }
      final ObsidianDuplicateKind kind;
      if (row.isDeleted) {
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
  Future<ObsidianImportSummary> commit(ObsidianCommitRequest request) {
    // 串行执行，见 [_commitQueue]。
    final answer = _commitQueue.then<ObsidianImportSummary>(
      (_) => _commit(request),
      onError: (Object _) => _commit(request),
    );
    _commitQueue = answer.then<void>((_) {}, onError: (Object _) {});
    return answer;
  }

  Future<ObsidianImportSummary> _commit(
    ObsidianCommitRequest request,
  ) async {
    final plan = request.plan;
    final source = plan.source;
    final skippedByUser = request.skippedSourceKeys;
    final diagnostics = <ObsidianImportDiagnostic>[...plan.diagnostics];
    final importTime = _now();
    final imagesDirectory = await imagesDir;

    // importAll 首版不覆盖已有笔记，plan 已经把重复项排除在外面了。
    final candidates = plan.pendingDrafts
        .where((draft) => !skippedByUser.contains(draft.sourceKey))
        .toList(growable: false);

    // 被拦下的记录（读不出来 / 明确缺图）身份来自计划里的 error 诊断，
    // 不解析文案；缺图数只按本次真正待导入的记录算，重复记录不重复计。
    final blockedKeys = _blockedKeys(plan);
    final failedKeys = <String>{};
    var missingImages = 0;

    final idByPath = <String, String>{
      for (final draft in plan.drafts)
        draft.relativePath.value: _resolveLocalId(draft.identity),
    };

    final prepared = <_PreparedObsidianNote>[];
    final createdFiles = <String>[];
    var unresolvedLinks = 0;
    var unsupportedItems = 0;

    for (final draft in candidates) {
      unresolvedLinks += draft.unresolvedLinks.length;
      unsupportedItems += draft.diagnostics
          .where(
            (diagnostic) =>
                diagnostic.code == ObsidianDiagnosticCode.unsupportedSyntax ||
                diagnostic.code == ObsidianDiagnosticCode.unsupportedAttachment,
          )
          .length;

      // 被拦下的记录不复制附件、不写库，但要如实进 failedSourceKeys。
      if (blockedKeys.contains(draft.sourceKey)) {
        failedKeys.add(draft.sourceKey);
        if (plan.options.importImages) {
          missingImages += draft.media
              .where(
                (link) =>
                    !link.isExternal &&
                    link.resolution != ObsidianLinkResolution.unsupported &&
                    link.resolvedRelativePath == null,
              )
              .length;
        }
        continue;
      }

      final resolvedRefs = <String>{};
      final failedRefs = <String>{};
      // 关闭图片导入时：正文里的图片语法原样保留，不复制、不判缺图。
      for (final link in plan.options.importImages
          ? draft.media
          : const <ObsidianLinkTarget>[]) {
        // 外链不是本地能力；首版不支持的消息（PDF 等）也不是缺图。两者都
        // 保留原文，由解析器给的诊断说明降级范围。
        if (link.isExternal ||
            link.resolution == ObsidianLinkResolution.unsupported) {
          continue;
        }
        final relative = link.resolvedRelativePath;
        if (relative == null) {
          failedRefs.add(link.target);
        } else {
          resolvedRefs.add(relative.value);
        }
      }

      final imageRewrite = <String, String>{};
      if (plan.options.importImages && resolvedRefs.isNotEmpty) {
        final persisted = await persistObsidianAttachments(
          sourceRoot: Directory(plan.snapshotRoot),
          imagesDir: imagesDirectory,
          sourceRelativePaths: resolvedRefs,
        );
        createdFiles.addAll(persisted.createdFiles);
        for (final copy in persisted.copies) {
          imageRewrite[copy.sourceRelativePath] = copy.localRelativePath;
        }
        for (final failure in persisted.failures) {
          failedRefs.add(failure.sourceRelativePath);
        }
      }

      if (failedRefs.isNotEmpty) {
        failedKeys.add(draft.sourceKey);
        missingImages += failedRefs.length;
        diagnostics.add(
          ObsidianImportDiagnostic(
            code: ObsidianDiagnosticCode.imageMissing,
            message: '缺图未提交：${failedRefs.join('、')}',
            severity: ObsidianDiagnosticSeverity.error,
            sourceKey: draft.sourceKey,
            relativePath: draft.relativePath,
          ),
        );
        continue;
      }

      prepared.add(
        _PreparedObsidianNote(
          id: _resolveLocalId(draft.identity),
          identity: draft.identity,
          content: draft.content,
          tags: draft.tags,
          createdAt: draft.createdAt ?? importTime,
          fileFingerprint: draft.fileFingerprint,
          imageRewrite: imageRewrite,
          savedImages: imageRewrite.length,
        ),
      );
    }

    if (prepared.isEmpty) {
      await _discardUnreferenced(
        createdFiles: createdFiles,
        imagesDir: imagesDirectory,
      );
      return _buildSummary(
        plan: plan,
        diagnostics: diagnostics,
        skippedByUser: skippedByUser,
        importedNotes: 0,
        skippedExisting: 0,
        savedImages: 0,
        failedKeys: failedKeys,
        missingImages: missingImages,
        unresolvedLinks: unresolvedLinks,
        unsupportedItems: unsupportedItems,
      );
    }

    final rendered = <String, String>{};
    final skippedIds = <String>{};
    var inserted = const <String>{};
    try {
      inserted = await _database.runNoteWriteTransaction(
        (txn) async {
          final ids = <String>{};
          final activeTargets = <String>{};
          final states = await _noteStatesIn(
            txn,
            <String>{for (final note in prepared) note.id},
          );
          final toInsert = <_PreparedObsidianNote>[];
          for (final note in prepared) {
            if (states.containsKey(note.id)) {
              // 事务内复核：同一份计划重复提交时整条跳过，不覆盖已有内容。
              skippedIds.add(note.id);
              continue;
            }
            toInsert.add(note);
            ids.add(note.id);
          }

          if (toInsert.isEmpty) {
            return ids;
          }

          // 活动目标以事务里的最终状态为准：本批真正写进去的，加上此刻
          // 仍然存在且未进回收站的笔记。prepare 之后被删/被软删的不算。
          activeTargets.addAll(ids);
          final referenced = <String>{};
          for (final note in toInsert) {
            final draft = plan.draftFor(note.sourceKey);
            if (draft == null) {
              continue;
            }
            for (final link in draft.noteLinks) {
              final targetId = _targetIdOf(link, source.sourceId, idByPath);
              if (targetId != null && !ids.contains(targetId)) {
                referenced.add(targetId);
              }
            }
          }
          if (referenced.isNotEmpty) {
            final targetStates = await _noteStatesIn(txn, referenced);
            for (final id in referenced) {
              final row = targetStates[id];
              if (row != null && !row.isDeleted) {
                activeTargets.add(id);
              }
            }
          }

          final relations = <String, List<Map<String, dynamic>>>{};
          final timestamp = importTime.toIso8601String();
          for (final note in toInsert) {
            final draft = plan.draftFor(note.sourceKey);
            if (draft == null) {
              continue;
            }
            for (final link in draft.noteLinks) {
              if (!_rewritable(link)) {
                continue;
              }
              final targetId = _targetIdOf(link, source.sourceId, idByPath);
              if (targetId == null || targetId == note.id) {
                continue;
              }
              if (!activeTargets.contains(targetId)) {
                unresolvedLinks++;
                // 目标不可点：正文保留原引用，关系边一条都不写，避免悬空。
                diagnostics.add(
                  ObsidianImportDiagnostic(
                    code: ObsidianDiagnosticCode.linkMissing,
                    message: '目标笔记不可用，保留原引用：${link.target}',
                    sourceKey: note.sourceKey,
                    relativePath: note.relativePath,
                  ),
                );
                continue;
              }
              relations
                  .putIfAbsent(note.id, () => <Map<String, dynamic>>[])
                  .add(
                    _relation(
                      memoId: note.id,
                      relatedMemoId: targetId,
                      type: _relationReference,
                      createdAt: timestamp,
                    ),
                  );
              relations
                  .putIfAbsent(targetId, () => <Map<String, dynamic>>[])
                  .add(
                    _relation(
                      memoId: note.id,
                      relatedMemoId: targetId,
                      type: _relationReferencedBy,
                      createdAt: timestamp,
                    ),
                  );
            }
          }

          // 正文改写与本批关系合并都在插入前算完，单批一次性落库，免去逐行二次 UPDATE。
          final insertBatch = txn.batch();
          for (final note in toInsert) {
            final draft = plan.draftFor(note.sourceKey);
            final content = draft == null
                ? note.content
                : _renderContent(
                    draft,
                    note,
                    idByPath: idByPath,
                    activeTargets: activeTargets,
                  );
            if (draft != null) {
              rendered[note.id] = content;
            }
            final newRelations = relations[note.id];
            final rowMap = note.toNote(content: content).toMap();
            if (newRelations != null && newRelations.isNotEmpty) {
              final merged = <String, Map<String, dynamic>>{
                for (final relation in newRelations)
                  _relationKey(relation): relation,
              };
              rowMap['relations'] =
                  jsonEncode(merged.values.toList(growable: false));
            }
            insertBatch.insert('notes', rowMap);
          }
          await insertBatch.commit(noResult: true);

          // 已有目标笔记分块批量查出 relations 后单批写回，避免逐行 SELECT/UPDATE。
          final existingTargetIds = <String>[
            for (final key in relations.keys)
              if (!ids.contains(key)) key,
          ];
          if (existingTargetIds.isNotEmpty) {
            final updateBatch = txn.batch();
            var queuedUpdates = 0;
            const chunkSize = 900;
            for (var start = 0;
                start < existingTargetIds.length;
                start += chunkSize) {
              final slice = existingTargetIds.sublist(
                start,
                (start + chunkSize).clamp(0, existingTargetIds.length),
              );
              final placeholders =
                  List<String>.filled(slice.length, '?').join(',');
              final rows = await txn.query(
                'notes',
                columns: <String>['id', 'relations', 'rowStatus'],
                where: 'id IN ($placeholders)',
                whereArgs: slice,
              );
              for (final row in rows) {
                if (row['rowStatus'] == 'DELETED') {
                  continue;
                }
                final id = row['id'] as String?;
                if (id == null) {
                  continue;
                }
                final incoming = relations[id];
                if (incoming == null || incoming.isEmpty) {
                  continue;
                }
                final merged = <String, Map<String, dynamic>>{
                  for (final relation in _decodeRelations(row['relations']))
                    _relationKey(relation): relation,
                };
                for (final relation in incoming) {
                  merged[_relationKey(relation)] = relation;
                }
                updateBatch.update(
                  'notes',
                  <String, Object?>{
                    'relations':
                        jsonEncode(merged.values.toList(growable: false)),
                  },
                  where: 'id = ?',
                  whereArgs: <Object?>[id],
                );
                queuedUpdates++;
              }
            }
            if (queuedUpdates > 0) {
              await updateBatch.commit(noResult: true);
            }
          }
          return ids;
        },
        // 一条都没插入时语料没变，别推进修订号。
        shouldBumpRevision: (result) => result.isNotEmpty,
      );
    } on Object catch (error) {
      // 整批回滚后，本次复制进来的附件要按「库里实际还有没有引用」核对，
      // 不能只看这一批插入的 ID：已有笔记可能还引用着同一张图。
      await _discardUnreferenced(
        createdFiles: createdFiles,
        imagesDir: imagesDirectory,
      );
      debugPrint('Obsidian 导入写入数据库失败，已回滚：$error');
      return _buildSummary(
        plan: plan,
        diagnostics: diagnostics,
        skippedByUser: skippedByUser,
        importedNotes: 0,
        skippedExisting: skippedIds.length,
        savedImages: 0,
        failedKeys: <String>{
          ...failedKeys,
          for (final note in prepared)
            if (!inserted.contains(note.id) && !skippedIds.contains(note.id))
              note.sourceKey,
        },
        missingImages: missingImages,
        unresolvedLinks: unresolvedLinks,
        unsupportedItems: unsupportedItems,
      );
    }

    final insertedNotes = prepared
        .where((note) => inserted.contains(note.id))
        .toList(growable: false);
    final bindingsToSave = <ObsidianImportBinding>[
      for (final note in insertedNotes)
        ObsidianImportBinding(
          sourceId: source.sourceId,
          relativePath: note.relativePath,
          localNoteId: note.id,
          fileFingerprint: note.fileFingerprint,
          contentFingerprint: _contentFingerprint(
            rendered[note.id] ?? note.content,
          ),
          importedAt: importTime,
        ),
    ];
    final registry = _registry;
    if (registry is SqliteObsidianSourceRegistry && bindingsToSave.isNotEmpty) {
      try {
        await registry.saveBindings(bindingsToSave);
      } on Object catch (error) {
        // 批量写失败时记录诊断并保留已提交笔记；重导仍通过稳定 ID 查重。
        for (final note in insertedNotes) {
          diagnostics.add(
            ObsidianImportDiagnostic(
              code: ObsidianDiagnosticCode.bindingWriteFailed,
              message: '已导入映射登记失败：$error',
              sourceKey: note.sourceKey,
              relativePath: note.relativePath,
            ),
          );
        }
      }
    } else {
      for (var i = 0; i < insertedNotes.length; i++) {
        final note = insertedNotes[i];
        try {
          await registry.saveBinding(bindingsToSave[i]);
        } on Object catch (error) {
          // 映射登记失败保留已提交结果；重导仍通过稳定 ID 查重。
          diagnostics.add(
            ObsidianImportDiagnostic(
              code: ObsidianDiagnosticCode.bindingWriteFailed,
              message: '已导入映射登记失败：$error',
              sourceKey: note.sourceKey,
              relativePath: note.relativePath,
            ),
          );
        }
      }
    }

    final savedImages =
        insertedNotes.fold<int>(0, (sum, note) => sum + note.savedImages);

    await _discardUnreferenced(
      createdFiles: createdFiles,
      imagesDir: imagesDirectory,
      knownReferencedContents: rendered.values,
    );

    return _buildSummary(
      plan: plan,
      diagnostics: diagnostics,
      skippedByUser: skippedByUser,
      importedNotes: inserted.length,
      skippedExisting: skippedIds.length,
      savedImages: savedImages,
      failedKeys: failedKeys,
      missingImages: missingImages,
      unresolvedLinks: unresolvedLinks,
      unsupportedItems: unsupportedItems,
    );
  }

  /// 读不出来的文件用一条空草稿占位：只承载身份与指纹，正文为空。
  ///
  /// 它让失败范围留在计划里（预览、rebind、按 key 重试都看得见），commit 会
  /// 因为 error 诊断跳过它；文件补回来之后按 key 重新 prepare 才会读到内容。
  ObsidianNoteDraft _unreadableDraft(
    ObsidianNoteIdentity identity,
    ObsidianVaultFile file,
  ) =>
      ObsidianNoteDraft(
        identity: identity,
        title: identity.relativePath.stem,
        content: '',
        rawMarkdown: '',
        frontmatter: const ObsidianFrontmatter.absent(),
        fileFingerprint: file.fingerprint,
        diagnostics: <ObsidianImportDiagnostic>[
          ObsidianImportDiagnostic(
            code: ObsidianDiagnosticCode.fileUnreadable,
            message: '源文件读取失败，补上文件或重新预览后再导入',
            severity: ObsidianDiagnosticSeverity.error,
            sourceKey: identity.sourceKey,
            relativePath: identity.relativePath,
          ),
        ],
      );

  Set<String> _blockedKeys(ObsidianImportPlan plan) {
    final keys = <String>{};
    for (final diagnostic in plan.diagnostics) {
      if (diagnostic.severity != ObsidianDiagnosticSeverity.error) {
        continue;
      }
      if (diagnostic.code != ObsidianDiagnosticCode.fileUnreadable &&
          diagnostic.code != ObsidianDiagnosticCode.imageMissing) {
        continue;
      }
      final relativePath = diagnostic.relativePath;
      if (relativePath == null) {
        continue;
      }
      keys.add('${plan.source.sourceId}|${relativePath.value}');
    }
    return keys;
  }

  ObsidianImportSummary _buildSummary({
    required ObsidianImportPlan plan,
    required List<ObsidianImportDiagnostic> diagnostics,
    required Set<String> skippedByUser,
    required int importedNotes,
    required int skippedExisting,
    required int savedImages,
    required Set<String> failedKeys,
    required int missingImages,
    required int unresolvedLinks,
    required int unsupportedItems,
  }) {
    final failedNotes = failedKeys.length;
    final ObsidianImportOutcome outcome;
    if (failedNotes > 0) {
      outcome = importedNotes == 0
          ? ObsidianImportOutcome.failed
          : ObsidianImportOutcome.partial;
    } else {
      outcome = importedNotes == 0
          ? ObsidianImportOutcome.allDuplicates
          : ObsidianImportOutcome.completed;
    }
    return ObsidianImportSummary(
      outcome: outcome,
      importedNotes: importedNotes,
      skippedDuplicates:
          plan.duplicates.length + skippedByUser.length + skippedExisting,
      failedNotes: failedNotes,
      savedImages: savedImages,
      missingImages: missingImages,
      unresolvedLinks: unresolvedLinks,
      unsupportedItems: unsupportedItems,
      failedSourceKeys: failedKeys.toList(growable: false),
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
    ObsidianNoteDraft draft,
    _PreparedObsidianNote note, {
    required Map<String, String> idByPath,
    required Set<String> activeTargets,
  }) {
    final buffer = StringBuffer();
    if (draft.needsTitleHeading) {
      buffer.write('# ${draft.title}\n\n');
    }
    var body = draft.content;
    final links = draft.links.toList(growable: false)
      ..sort((a, b) => b.span.start.compareTo(a.span.start));
    for (final link in links) {
      final replacement = _replacementFor(
        link,
        note: note,
        idByPath: idByPath,
        activeTargets: activeTargets,
      );
      if (replacement == null) {
        continue;
      }
      if (link.span.start < 0 ||
          link.span.end > body.length ||
          link.span.end <= link.span.start) {
        continue;
      }
      body = body.replaceRange(link.span.start, link.span.end, replacement);
    }
    buffer.write(body);

    final preserved = draft.frontmatter.preservedBlock;
    if (preserved != null && preserved.isNotEmpty) {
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
    required _PreparedObsidianNote note,
    required Map<String, String> idByPath,
    required Set<String> activeTargets,
  }) {
    if (link.isMedia) {
      // 没复制成功、或者只是外链/不支持的消息，一律保留原文。
      final relative = link.resolvedRelativePath;
      if (relative == null || !link.isResolved) {
        return null;
      }
      final local = note.imageRewrite[relative.value];
      if (local == null) {
        return null;
      }
      return '![图片]($local)';
    }
    if (!_rewritable(link)) {
      return null;
    }
    final targetId = _targetIdOf(link, note.sourceId, idByPath);
    if (targetId == null || targetId == note.id) {
      return null;
    }
    // 目标不在最终活动集合里：保留原引用，不制造点不开的本地 ID。
    if (!activeTargets.contains(targetId)) {
      return null;
    }
    final relative = link.resolvedRelativePath!;
    final alias = link.alias;
    return '[[${NoteReference(targetId, title: alias.isNotEmpty ? alias : _stemOf(relative)).payload}]]';
  }

  bool _rewritable(ObsidianLinkTarget link) =>
      link.isNoteLink && link.isResolved && link.resolvedRelativePath != null;

  String? _targetIdOf(
    ObsidianLinkTarget link,
    String sourceId,
    Map<String, String> idByPath,
  ) {
    if (!_rewritable(link)) {
      return null;
    }
    final relative = link.resolvedRelativePath!;
    return idByPath[relative.value] ?? _resolvePathId(relative, sourceId);
  }

  String _resolvePathId(ObsidianRelativePath relativePath, String sourceId) =>
      _resolveLocalId(
        ObsidianNoteIdentity(
          sourceId: sourceId,
          relativePath: relativePath,
        ),
      );

  static String _stemOf(ObsidianRelativePath relativePath) => relativePath.stem;

  static String _fenceFor(String block) {
    var fence = '```';
    while (block.contains(fence)) {
      fence = '$fence`';
    }
    return fence;
  }

  // ── 关系 ──────────────────────────────────────────────────────────────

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

  static const int _queryBatchSize = 900;

  /// 事务内复核一批笔记的「存在与状态」。
  ///
  /// 一次事务里要同时判断「目标是否已存在」「目标是否被软删」，所以不能只
  /// 查 ID 集合；分批是为了不越过 SQLite 的变量上限。
  Future<Map<String, _NoteRow>> _noteStatesIn(
    DatabaseExecutor txn,
    Set<String> ids,
  ) async {
    final result = <String, _NoteRow>{};
    final all = ids.toList(growable: false);
    for (var index = 0; index < all.length; index += _queryBatchSize) {
      final slice =
          all.skip(index).take(_queryBatchSize).toList(growable: false);
      final placeholders = List<String>.filled(slice.length, '?').join(',');
      final rows = await txn.rawQuery(
        "SELECT id, content, IFNULL(rowStatus, 'NORMAL') AS rowStatus "
        'FROM notes WHERE id IN ($placeholders)',
        slice,
      );
      for (final row in rows) {
        result[row['id']! as String] = _NoteRow(
          content: row['content'] as String? ?? '',
          rowStatus: row['rowStatus'] as String? ?? 'NORMAL',
        );
      }
    }
    return result;
  }

  // ── 附件清理 ──────────────────────────────────────────────────────────

  static final RegExp _imagesRefRegex = RegExp(r'images/([^\s)\]"' "'" ']+)');
  static final RegExp _nonSimpleFilenameChar = RegExp(r'[\s)\]"' "'" ']');

  /// 清理本次新增、但库里已经没有任何笔记引用的附件。
  ///
  /// 不能只看「这一批插入了哪些 ID」：已有笔记可能引用同一张内容寻址图片
  /// （重复导入时本批全部被跳过），按本批 ID 删就会误删。这里按库里实际
  /// 引用核对；回收站里的行也算引用，宁可留文件不误删。
  Future<void> _discardUnreferenced({
    required List<String> createdFiles,
    required Directory imagesDir,
    Iterable<String> knownReferencedContents = const <String>[],
  }) async {
    if (createdFiles.isEmpty) {
      return;
    }
    final names = <String>{for (final path in createdFiles) p.basename(path)};
    final remaining = <String>{...names};
    final referenced = <String>{};
    final allSimple =
        remaining.every((name) => !_nonSimpleFilenameChar.hasMatch(name));

    void scanContent(String content) {
      if (remaining.isEmpty || !content.contains('images/')) {
        return;
      }
      if (allSimple) {
        for (final match in _imagesRefRegex.allMatches(content)) {
          final name = match.group(1);
          if (name != null && remaining.remove(name)) {
            referenced.add(name);
            if (remaining.isEmpty) {
              return;
            }
          }
        }
      } else {
        remaining.removeWhere((name) {
          if (content.contains('images/$name')) {
            referenced.add(name);
            return true;
          }
          return false;
        });
      }
    }

    for (final content in knownReferencedContents) {
      scanContent(content);
      if (remaining.isEmpty) {
        break;
      }
    }

    // 正常提交后新建附件大都被本批正文引用，全部命中后无需全表扫库。
    if (remaining.isNotEmpty) {
      final db = await _database.database;
      final rows = await db.query(
        'notes',
        columns: <String>['content'],
        where: 'content LIKE ?',
        whereArgs: <String>['%images/%'],
      );
      for (final row in rows) {
        scanContent(row['content'] as String? ?? '');
        if (remaining.isEmpty) {
          break;
        }
      }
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
    required this.identity,
    required this.content,
    required this.tags,
    required this.createdAt,
    required this.fileFingerprint,
    required this.imageRewrite,
    required this.savedImages,
  });

  final String id;
  final ObsidianNoteIdentity identity;

  /// 落库前的正文；标题行、图片与链接改写都在事务内按最终活动集合完成。
  final String content;

  final List<String> tags;
  final DateTime createdAt;

  /// 源文指纹，用于「重导时源文变没变」。
  final String fileFingerprint;

  /// 源相对路径 → 本地 `images/xxx` 路径；只含复制成功的。
  final Map<String, String> imageRewrite;

  /// 这条笔记实际复制成功的图片数（落库时按实际提交条数累计）。
  final int savedImages;

  String get sourceKey => identity.sourceKey;

  ObsidianRelativePath get relativePath => identity.relativePath;

  String get sourceId => identity.sourceId;

  Note toNote({String? content}) => Note(
        id: id,
        content: content ?? this.content,
        createdAt: createdAt,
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
