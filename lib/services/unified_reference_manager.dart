// 统一引用管理器 - 一体化双向引用系统
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:inkpaper/models/note_model.dart';
import 'package:inkpaper/services/database_service.dart';
import 'package:inkpaper/utils/note_reference.dart';

/// 统一引用管理器
///
/// 核心设计原则：
/// 1. 原子性：引用操作要么全部成功，要么全部失败
/// 2. 一致性：源笔记和目标笔记的关系始终保持同步
/// 3. 实时性：UI立即反映数据变化
/// 4. 可靠性：后台同步确保数据持久化
class UnifiedReferenceManager {
  factory UnifiedReferenceManager() => _instance;
  UnifiedReferenceManager._internal();
  static final UnifiedReferenceManager _instance =
      UnifiedReferenceManager._internal();

  /// 关系类型：源侧（正文里写了 `[[目标]]` 的那条笔记）。
  static const String _relationReference = 'REFERENCE';

  /// 关系类型：目标侧（被别的笔记正文引用）。
  static const String _relationReferencedBy = 'REFERENCED_BY';

  DatabaseService? _databaseService;

  /// 本次受影响的笔记（只有源/目标，不是全库）。
  ///
  /// 以前这里传的是 `getNotes()` 的整表结果，调用方也就顺势整表替换列表；
  /// 分页之后那样既浪费又容易把深页状态冲掉。现在统一成「改到哪条给哪条」。
  Function(List<Note>)? _onNotesChanged;
  Function(String)? _onError;
  Future<void> Function(String, String, String)? _syncReferenceToServerUnified;

  /// 初始化管理器
  void initialize({
    required DatabaseService databaseService,
    Function(List<Note>)? onNotesChanged,
    Function(String)? onError,
    Future<void> Function(String, String, String)? syncReferenceToServerUnified,
  }) {
    _databaseService = databaseService;
    _onNotesChanged = onNotesChanged;
    _onError = onError;
    _syncReferenceToServerUnified = syncReferenceToServerUnified;
  }

  static final RegExp _legacyStripRegex = RegExp(r'[*_#`\[\]\(\)]');
  static final RegExp _referenceTagRegex = RegExp(r'\[\[([^\]]+)\]\]');

  /// 通知 UI 关系变化（单次即时通知，移除历史 10ms 人为延迟与重复刷新）。
  Future<void> _notifyNotesChanged(List<Note> notes) async {
    if (notes.isEmpty || _onNotesChanged == null) {
      return;
    }
    _onNotesChanged!(notes);
  }

  /// 🎯 核心方法：创建引用关系
  ///
  /// 这是一个原子性操作，会同时：
  /// 1. 在源笔记创建REFERENCE关系
  /// 2. 在目标笔记创建REFERENCED_BY关系
  /// 3. 更新数据库
  /// 4. 刷新UI
  /// 5. 后台同步到服务器
  Future<bool> createReference(String sourceNoteId, String targetNoteId) async {
    if (_databaseService == null) {
      _handleError('引用管理器未初始化');
      return false;
    }

    try {
      // 只取源和目标两行：这里以前是 `getNotes()` 全表加载，建一条引用
      // 就把整库（含 resourceList / relations 反序列化）过一遍。
      final sourceNote = await _databaseService!.getNoteById(sourceNoteId);
      if (sourceNote == null) {
        _handleError('源笔记不存在: $sourceNoteId');
        return false;
      }

      final targetNote = await _databaseService!.getNoteById(targetNoteId);
      if (targetNote == null) {
        _handleError('目标笔记不存在: $targetNoteId');
        return false;
      }

      // 检查是否已存在完整的双向关系
      final existingSourceRelation = sourceNote.relations.any(
        (rel) =>
            rel['type'] == 'REFERENCE' &&
            rel['memoId']?.toString() == sourceNoteId &&
            rel['relatedMemoId']?.toString() == targetNoteId,
      );

      final existingTargetRelation = targetNote.relations.any(
        (rel) =>
            rel['type'] == 'REFERENCED_BY' &&
            rel['memoId']?.toString() == sourceNoteId &&
            rel['relatedMemoId']?.toString() == targetNoteId,
      );

      if (existingSourceRelation && existingTargetRelation) {
        return true;
      }

      // 检查现有关系状态

      // 创建时间戳
      final timestamp = DateTime.now().toIso8601String();

      // 准备更新的笔记
      var updatedSourceNote = sourceNote;
      var updatedTargetNote = targetNote;

      // 1. 如果源笔记缺少REFERENCE关系，则添加
      if (!existingSourceRelation) {
        final sourceRelation = {
          'memoId': sourceNoteId,
          'relatedMemoId': targetNoteId,
          'type': 'REFERENCE',
          'synced': false,
          'createdAt': timestamp,
        };
        final updatedSourceRelations =
            List<Map<String, dynamic>>.from(sourceNote.relations);
        updatedSourceRelations.add(sourceRelation);
        updatedSourceNote =
            sourceNote.copyWith(relations: updatedSourceRelations);

        // 为源笔记添加REFERENCE关系
      }

      // 2. 如果目标笔记缺少REFERENCED_BY关系，则添加
      if (!existingTargetRelation) {
        final targetRelation = {
          'memoId': sourceNoteId,
          'relatedMemoId': targetNoteId,
          'type': 'REFERENCED_BY',
          'synced': false,
          'createdAt': timestamp,
        };
        final updatedTargetRelations =
            List<Map<String, dynamic>>.from(targetNote.relations);
        updatedTargetRelations.add(targetRelation);
        updatedTargetNote =
            targetNote.copyWith(relations: updatedTargetRelations);

        debugPrint(
          '✅ 为目标笔记添加REFERENCED_BY关系: sourceId=$sourceNoteId, targetId=$targetNoteId',
        );
        debugPrint('   关系数据: $targetRelation');
      }

      // 3. 原子性数据库更新（只更新有变化的笔记）
      final changedNotes = <Note>[];
      if (!existingSourceRelation) {
        await _databaseService!.updateNote(updatedSourceNote);
        changedNotes.add(updatedSourceNote);
      }
      if (!existingTargetRelation) {
        await _databaseService!.updateNote(updatedTargetNote);
        changedNotes.add(updatedTargetNote);
      }

      // 6. 立即刷新UI
      await _notifyNotesChanged(changedNotes);

      // 引用关系创建成功

      // 8. 后台同步到服务器（不阻塞UI）
      unawaited(
        _syncToServerInBackground(sourceNoteId, targetNoteId, 'CREATE'),
      );

      return true;
    } on Object catch (e) {
      _handleError('创建引用关系失败: $e');
      return false;
    }
  }

  /// 🎯 核心方法：删除引用关系
  ///
  /// 原子性删除操作：
  /// 1. 从源笔记删除REFERENCE关系
  /// 2. 从目标笔记删除REFERENCED_BY关系
  /// 3. 更新数据库
  /// 4. 刷新UI
  /// 5. 同步到服务器
  Future<bool> removeReference(String sourceNoteId, String targetNoteId) async {
    if (_databaseService == null) {
      _handleError('引用管理器未初始化');
      return false;
    }

    try {
      final sourceNote = await _databaseService!.getNoteById(sourceNoteId);
      if (sourceNote == null) {
        return true;
      }

      final targetNote = await _databaseService!.getNoteById(targetNoteId);

      // 🔧 修复：如果目标笔记不存在，仍需要清理源笔记中的无效引用
      if (targetNote == null) {
        // 清理源笔记中指向不存在笔记的引用关系
        final updatedSourceRelations = sourceNote.relations
            .where(
              (rel) => !(rel['type'] == 'REFERENCE' &&
                  rel['memoId']?.toString() == sourceNoteId &&
                  rel['relatedMemoId']?.toString() == targetNoteId),
            )
            .toList();

        if (updatedSourceRelations.length != sourceNote.relations.length) {
          final updatedSourceNote =
              sourceNote.copyWith(relations: updatedSourceRelations);
          await _databaseService!.updateNote(updatedSourceNote);
          await _notifyNotesChanged(<Note>[updatedSourceNote]);
        }

        return true;
      }

      // 1. 从源笔记删除REFERENCE关系
      final updatedSourceRelations = sourceNote.relations
          .where(
            (rel) => !(rel['type'] == 'REFERENCE' &&
                rel['memoId']?.toString() == sourceNoteId &&
                rel['relatedMemoId']?.toString() == targetNoteId),
          )
          .toList();

      // 2. 从目标笔记删除REFERENCED_BY关系
      final updatedTargetRelations = targetNote.relations
          .where(
            (rel) => !(rel['type'] == 'REFERENCED_BY' &&
                rel['memoId']?.toString() == sourceNoteId &&
                rel['relatedMemoId']?.toString() == targetNoteId),
          )
          .toList();

      // 3. 更新笔记
      final updatedSourceNote =
          sourceNote.copyWith(relations: updatedSourceRelations);
      final updatedTargetNote =
          targetNote.copyWith(relations: updatedTargetRelations);

      // 4. 原子性数据库更新
      await _databaseService!.updateNote(updatedSourceNote);
      await _databaseService!.updateNote(updatedTargetNote);

      // 6. 立即刷新UI
      await _notifyNotesChanged(<Note>[updatedSourceNote, updatedTargetNote]);

      // 7. 后台同步到服务器
      unawaited(
        _syncToServerInBackground(sourceNoteId, targetNoteId, 'DELETE'),
      );

      return true;
    } on Object catch (e) {
      _handleError('删除引用关系失败: $e');
      return false;
    }
  }

  /// 🎯 智能引用更新
  ///
  /// 根据笔记内容自动管理引用关系：
  /// 1. 解析新的引用
  /// 2. 对比现有引用
  /// 3. 批量创建/删除关系
  Future<bool> updateReferencesFromContent(
    String noteId,
    String content,
  ) async {
    if (_databaseService == null) {
      return false;
    }

    if (kDebugMode) {
      // 🚀 智能更新引用关系（静默处理）
    }

    try {
      // 1. 解析文本中的引用
      final newReferences = _parseReferencesFromText(content);

      // 2. 取当前笔记的现有引用关系（只读一行）
      final currentNote = await _databaseService!.getNoteById(noteId);
      if (currentNote == null) {
        return false;
      }

      final existingReferences = currentNote.relations
          .where(
            (rel) =>
                rel['type'] == 'REFERENCE' &&
                rel['memoId']?.toString() == noteId,
          )
          .map((rel) => rel['relatedMemoId']?.toString() ?? '')
          .where((id) => id.isNotEmpty)
          .toSet();

      // 3. 解析引用目标。
      //
      // 编辑器插入的就是 `[[<id>]]`（见 `note_editor.dart` 的
      // `[[${referencedNote.id}]]`），所以先按 id 一次批量查完；只有查不到
      // 的引用才回落到历史兼容路径（正文 / 正文前缀匹配），那条路才需要
      // 读全库。改造前是无条件 `getNotes()`，之后每个引用再各自 `getNotes()`
      // 一遍（createReference / removeReference 内部），一条正文引用三个
      // 笔记就是四次全表读取。
      final validNewReferences = <String>[];
      final resolved = <String>{};

      final byId = await _databaseService!.getNotesByIds(newReferences);
      final existingIds = byId.map((note) => note.id).toSet();
      final unresolved = <String>[];
      for (final refId in newReferences) {
        if (existingIds.contains(refId)) {
          if (resolved.add(refId)) {
            validNewReferences.add(refId);
          }
        } else {
          unresolved.add(refId);
        }
      }

      if (unresolved.isNotEmpty) {
        final notes = await _databaseService!.getNotes();
        for (final refId in unresolved) {
          final actualTargetId = _resolveLegacyReference(refId, notes);
          if (actualTargetId != null && resolved.add(actualTargetId)) {
            validNewReferences.add(actualTargetId);
          }
        }
      }

      // 4. 计算差异（只基于有效引用）
      final toAdd = validNewReferences
          .where((id) => !existingReferences.contains(id))
          .toList();
      final toRemove = existingReferences
          .where((id) => !validNewReferences.contains(id))
          .toList();

      if (kDebugMode) {
        // 🚀 静默处理引用变更
        if (kDebugMode && (toAdd.isNotEmpty || toRemove.isNotEmpty)) {
          debugPrint(
            'UnifiedReferenceManager: 引用变更 - 添加:${toAdd.length} 删除:${toRemove.length}',
          );
        }
      }

      // 5. 批量执行操作
      var success = true;

      // 删除旧关系
      for (final targetId in toRemove) {
        final result = await removeReference(noteId, targetId);
        if (!result) {
          success = false;
        }
      }

      // 创建新关系
      for (final targetId in toAdd) {
        final result = await createReference(noteId, targetId);
        if (!result) {
          success = false;
        }
      }

      if (kDebugMode) {
        // 🚀 仅在失败或调试模式下打印
        if (kDebugMode && !success) {
          debugPrint('UnifiedReferenceManager: ❌ 智能更新失败');
        }
      }

      return success;
    } on Object catch (e) {
      _handleError('智能更新引用失败: $e');
      return false;
    }
  }

  /// 维护入口：按库重建全部引用关系。
  ///
  /// 与旧实现的差别：
  /// 1. 只写 `relations` 一列，正文、时间戳、标签、置顶等字段保持库里的当前值；
  /// 2. 清理缺失端点和自引用。两端仍有效的历史关系会保留，无论正文是否含有引用；
  /// 3. 仍然有效的关系保留原来的 `createdAt` 与 `synced` 等元数据；
  /// 4. 在同一事务内读取活动笔记、重建关系并写回；
  /// 5. 结果没变就不写库，也不自增语料版本号。
  ///
  /// 返回正文里带引用的笔记数（自引用不算）。
  Future<int> rebuildAllFromDatabase() async {
    if (_databaseService == null) {
      return 0;
    }

    // 测试可在事务读取笔记前插入一次本地编辑。
    final hook = debugAfterScanBeforeCommit;
    if (hook != null) {
      await hook();
    }

    var notesWithReferences = 0;
    final changedIds = <String>[];
    await _databaseService!.runRelationRebuildTransaction((txn) async {
      final current = await _databaseService!.getActiveNotesInExecutor(txn);
      if (current.isEmpty) {
        return;
      }
      final plan = _planRelations(current);
      notesWithReferences = plan.notesWithReferences;
      final byId = <String, Note>{for (final note in current) note.id: note};
      for (final entry in plan.relations.entries) {
        final note = byId[entry.key];
        if (note == null || _sameRelations(note.relations, entry.value)) {
          continue;
        }
        final affected = await _databaseService!.updateNoteRelations(
          txn,
          entry.key,
          entry.value,
        );
        if (affected > 0) {
          changedIds.add(entry.key);
        }
      }
    });

    if (changedIds.isNotEmpty) {
      // 整批只让语料版本号前进一格，且只在事务真的提交成功之后。
      _databaseService!.bumpNotesRevisionOnce();
      // 写库之后按 id 重读，通知出去的是当前正文，不是扫描时的快照。
      final refreshed = await _databaseService!.getNotesByIds(changedIds);
      await _notifyNotesChanged(refreshed);
    }
    return notesWithReferences;
  }

  /// 启动重建后、读取事务快照前插入本地编辑的测试回调。
  @visibleForTesting
  static Future<void> Function()? debugAfterScanBeforeCommit;

  /// 按当前这批笔记算出每条笔记应有的关系列表（正文派生 + 保守保留的历史关系）。
  _RelationPlan _planRelations(List<Note> notes) {
    final byId = <String, Note>{for (final note in notes) note.id: note};
    final timestamp = DateTime.now().toIso8601String();

    // 第一遍：正文里解析出来的出边，同时按目标归集入边。
    final contentTargets = <String, Set<String>>{};
    final inboundSources = <String, Set<String>>{};
    var notesWithReferences = 0;
    for (final note in notes) {
      final references = _parseReferencesFromText(note.content);
      if (references.isEmpty) {
        continue;
      }
      final resolved = <String>{};
      final unresolved = <String>[];
      for (final refId in references) {
        if (byId.containsKey(refId)) {
          resolved.add(refId);
        } else {
          unresolved.add(refId);
        }
      }
      for (final refId in unresolved) {
        final targetId = _resolveLegacyReference(refId, notes);
        if (targetId != null) {
          resolved.add(targetId);
        }
      }
      resolved.remove(note.id);
      if (resolved.isEmpty) {
        continue;
      }
      notesWithReferences++;
      contentTargets[note.id] = resolved;
      for (final targetId in resolved) {
        (inboundSources[targetId] ??= <String>{}).add(note.id);
      }
    }

    final relations = <String, List<Map<String, dynamic>>>{};
    for (final note in notes) {
      final existing = note.relations;
      final hasOutbound = contentTargets.containsKey(note.id);
      final hasInbound = inboundSources.containsKey(note.id);
      if (existing.isEmpty && !hasOutbound && !hasInbound) {
        continue;
      }
      final kept = <Map<String, dynamic>>[];
      final keptKeys = <String>{};
      for (final relation in existing) {
        final key = _relationKey(relation);
        if (key == null) {
          continue;
        }
        if (!keptKeys.add(key)) {
          continue;
        }
        final memoId = relation['memoId']?.toString();
        final relatedId = relation['relatedMemoId']?.toString();
        if (memoId == null || relatedId == null) {
          continue;
        }
        if (memoId == relatedId) {
          // 自己引自己不是关系，重建从来不生成它。
          continue;
        }
        if (!byId.containsKey(memoId) || !byId.containsKey(relatedId)) {
          // 端点已经不在活动笔记里：这是能确认的无效关系。
          continue;
        }
        // 其余一律保守保留：两端都在、来源不明的关系可能是导入或其它写入方
        // 写进来的，单侧和成对一样，正文派生不出来不足以判它无效。
        kept.add(relation);
      }

      final additions = <Map<String, dynamic>>[];
      final outboundTargets =
          (contentTargets[note.id] ?? const <String>{}).toList()..sort();
      for (final targetId in outboundTargets) {
        final key = '$_relationReference|${note.id}|$targetId';
        if (keptKeys.contains(key)) {
          continue;
        }
        keptKeys.add(key);
        additions.add(<String, dynamic>{
          'memoId': note.id,
          'relatedMemoId': targetId,
          'type': _relationReference,
          'synced': false,
          'createdAt': timestamp,
        });
      }
      // 入边：别的笔记正文引用了本条。
      final sources = (inboundSources[note.id] ?? const <String>{}).toList()
        ..sort();
      for (final sourceId in sources) {
        final key = '$_relationReferencedBy|$sourceId|${note.id}';
        if (keptKeys.contains(key)) {
          continue;
        }
        keptKeys.add(key);
        additions.add(<String, dynamic>{
          'memoId': sourceId,
          'relatedMemoId': note.id,
          'type': _relationReferencedBy,
          'synced': false,
          'createdAt': timestamp,
        });
      }
      if (kept.isEmpty && additions.isEmpty && existing.isEmpty) {
        continue;
      }
      // 旧关系全被判无效时也要落一条空列表，否则清不掉的残骸会一直留在库里。
      relations[note.id] = <Map<String, dynamic>>[...kept, ...additions];
    }
    return _RelationPlan(
      relations: relations,
      notesWithReferences: notesWithReferences,
    );
  }

  /// 关系的唯一键，结构不合法时返回 null。
  String? _relationKey(Map<String, dynamic> relation) {
    final type = relation['type']?.toString();
    final memoId = relation['memoId']?.toString();
    final relatedId = relation['relatedMemoId']?.toString();
    if (type == null || memoId == null || relatedId == null) {
      return null;
    }
    return '$type|$memoId|$relatedId';
  }

  /// 两份关系列表是否完全一致（含 `createdAt`、`synced` 等元数据与顺序）。
  bool _sameRelations(
    List<Map<String, dynamic>> current,
    List<Map<String, dynamic>> next,
  ) {
    if (current.length != next.length) {
      return false;
    }
    for (var i = 0; i < current.length; i++) {
      if (!_sameRelationMap(current[i], next[i])) {
        return false;
      }
    }
    return true;
  }

  bool _sameRelationMap(Map<String, dynamic> a, Map<String, dynamic> b) {
    if (a.length != b.length) {
      return false;
    }
    for (final entry in a.entries) {
      if (!b.containsKey(entry.key) || b[entry.key] != entry.value) {
        return false;
      }
    }
    return true;
  }

  /// 历史兼容：`[[正文]]` / `[[正文前缀]]` 形式的引用解析到笔记 id。
  ///
  /// 只在「按 id 查不到」时调用，语义与原实现一致：先精确比较 `content.trim()`，
  /// 再比去掉 Markdown 标记后的前缀（或前 50 字符包含）。命中多条时取
  /// [notes]（`getNotes()` 的 createdAt DESC 顺序）里的第一条。
  String? _resolveLegacyReference(String refId, List<Note> notes) {
    final cleanRef = refId.replaceAll(_legacyStripRegex, '').trim();
    for (final note in notes) {
      if (_legacyReferenceMatches(note, refId, cleanRef)) {
        return note.id;
      }
    }
    return null;
  }

  bool _legacyReferenceMatches(Note note, String refId, String cleanRef) {
    final content = note.content.trim();
    if (content == refId) {
      return true;
    }
    // 移除Markdown标记和特殊字符，只比较纯文本
    final cleanContent = content.replaceAll(_legacyStripRegex, '').trim();
    return cleanContent.startsWith(cleanRef) ||
        cleanContent == cleanRef ||
        (cleanContent.length > 50 &&
            cleanContent.substring(0, 50).contains(cleanRef));
  }

  /// 解析文本中的引用
  List<String> _parseReferencesFromText(String content) {
    if (!content.contains('[[')) {
      return const <String>[];
    }
    final matches = _referenceTagRegex.allMatches(content);
    final references = <String>[];

    for (final match in matches) {
      final refContent = match.group(1);
      if (refContent != null && refContent.isNotEmpty) {
        // 🔧 修复：不仅仅处理数字ID，而是处理所有引用内容
        // 这样可以支持按内容匹配笔记
        final id = NoteReference.parse(refContent).noteId;
        if (id.isNotEmpty) {
          references.add(id);
        }
      }
    }

    // 从文本中解析出引用

    return references;
  }

  /// 后台同步到服务器
  Future<void> _syncToServerInBackground(
    String sourceId,
    String targetId,
    String action,
  ) async {
    // 这里实现服务器同步逻辑
    // 不阻塞主线程，在后台执行
    unawaited(
      Future.microtask(() async {
        try {
          // 调用实际的服务器同步逻辑
          if (_syncReferenceToServerUnified != null) {
            await _syncReferenceToServerUnified!(sourceId, targetId, action);
          }
        } on Object catch (_) {
          // Server sync is retried by later sync flows; local relation stays valid.
        }
      }),
    );
  }

  /// 错误处理
  void _handleError(String message) {
    _onError?.call(message);
  }

  /// 🧹 清理孤立的引用关系
  Future<int> cleanupOrphanedReferences() async {
    if (_databaseService == null) {
      return 0;
    }

    try {
      final notes = await _databaseService!.getNotes();
      final notesById = <String, Note>{for (final n in notes) n.id: n};
      var cleanedCount = 0;
      final changedNotes = <Note>[];

      for (var i = 0; i < notes.length; i++) {
        final note = notes[i];
        final originalRelationCount = note.relations.length;

        // 清理孤立的REFERENCED_BY关系
        final cleanedRelations = note.relations.where((rel) {
          if (rel['type'] != 'REFERENCED_BY') {
            return true;
          }

          final sourceNoteId = rel['memoId']?.toString();
          if (sourceNoteId == null) {
            return false;
          }

          // O(1) 哈希查找源笔记，消除 O(N^2) firstWhere
          final sourceNote = notesById[sourceNoteId];
          if (sourceNote == null) {
            return false;
          }

          // 检查源笔记是否有对应的REFERENCE关系
          return sourceNote.relations.any(
            (sourceRel) =>
                sourceRel['type'] == 'REFERENCE' &&
                sourceRel['memoId']?.toString() == sourceNoteId &&
                sourceRel['relatedMemoId']?.toString() == note.id,
          );
        }).toList();

        if (cleanedRelations.length != originalRelationCount) {
          final updatedNote = note.copyWith(relations: cleanedRelations);
          notes[i] = updatedNote;
          notesById[updatedNote.id] = updatedNote;
          changedNotes.add(updatedNote);
          cleanedCount += originalRelationCount - cleanedRelations.length;
        }
      }

      if (changedNotes.isNotEmpty) {
        final db = await _databaseService!.database;
        await db.transaction((txn) async {
          for (final updated in changedNotes) {
            await _databaseService!.updateNoteRelations(
              txn,
              updated.id,
              updated.relations,
            );
          }
        });
        _databaseService!.bumpNotesRevisionOnce();
        await _notifyNotesChanged(changedNotes);
      }

      return cleanedCount;
    } on Object catch (e) {
      _handleError('清理孤立引用失败: $e');
      return 0;
    }
  }

  /// 🧹 清理所有无效的引用关系
  ///
  /// 删除所有指向不存在笔记的引用关系
  Future<bool> cleanupInvalidReferences() async {
    if (_databaseService == null) {
      _handleError('引用管理器未初始化');
      return false;
    }

    try {
      final notes = await _databaseService!.getNotes();
      final noteIds = notes.map((n) => n.id).toSet();
      final changedNotes = <Note>[];

      for (var i = 0; i < notes.length; i++) {
        final note = notes[i];
        final validRelations = <Map<String, dynamic>>[];
        var removedCount = 0;

        for (final relation in note.relations) {
          final relatedId = relation['relatedMemoId']?.toString();

          if (relatedId != null && noteIds.contains(relatedId)) {
            validRelations.add(relation);
          } else {
            removedCount++;
          }
        }

        if (removedCount > 0) {
          final updatedNote = note.copyWith(relations: validRelations);
          notes[i] = updatedNote;
          changedNotes.add(updatedNote);
        }
      }

      if (changedNotes.isNotEmpty) {
        final db = await _databaseService!.database;
        await db.transaction((txn) async {
          for (final updated in changedNotes) {
            await _databaseService!.updateNoteRelations(
              txn,
              updated.id,
              updated.relations,
            );
          }
        });
        _databaseService!.bumpNotesRevisionOnce();
        await _notifyNotesChanged(changedNotes);
      }

      return true;
    } on Object catch (e) {
      _handleError('清理无效引用失败: $e');
      return false;
    }
  }
}

/// 一次重建算出来的结果：每条笔记应有的关系列表，以及正文里带引用的笔记数。
class _RelationPlan {
  const _RelationPlan({
    required this.relations,
    required this.notesWithReferences,
  });

  final Map<String, List<Map<String, dynamic>>> relations;
  final int notesWithReferences;
}
