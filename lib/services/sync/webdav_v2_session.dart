import 'dart:convert';

import 'package:inkpaper/services/sync/webdav_v2.dart';
import 'package:inkpaper/services/sync/webdav_v2_queue.dart';
import 'package:sqflite/sqflite.dart';

/// A single local queue consumer per library. The caller records every local
/// write through enqueue in the same transaction as the note change.
class WebDavV2Session {
  WebDavV2Session(this.db, this.engine, {required this.libraryId});

  final Database db;
  final WebDavV2 engine;
  final String libraryId;
  static final _active = <(Object, String)>{};

  /// apply must use only the supplied transaction. Throw to roll back the
  /// entire local acknowledgement, e.g. if a required resource is missing.
  Future<WebDavV2Result> run({
    required Future<void> Function(Transaction txn, WebDavV2Revision next)
        apply,
    Future<void> Function(WebDavV2Result result)? prepare,
    bool confirmedEmptyForCreation = false,
  }) async {
    final scope = (db.path == inMemoryDatabasePath ? db : db.path, libraryId);
    if (!_active.add(scope)) {
      throw StateError('已有同步任务运行中');
    }
    try {
      final batch = await db.transaction(
        (txn) => WebDavV2Queue(txn).claim(libraryId),
      );
      final cached = await WebDavV2Queue(db).readBaselines(libraryId);
      final previous = {for (final r in cached) r.noteId: r};
      final edited = batch.map((item) => item.edit.noteId).toSet();
      final result = await engine.synchronize(
        // A writer must verify all objects it is about to reference. Only
        // read-only polls may satisfy unchanged heads from local storage.
        cachedRevisions: batch.isEmpty ? cached : const [],
        libraryId: libraryId,
        edits: batch.map((item) => item.edit),
        confirmedEmptyForCreation: confirmedEmptyForCreation,
      );
      // Download and verify attachments before opening the write transaction.
      await prepare?.call(result);
      await db.transaction((txn) async {
        final queue = WebDavV2Queue(txn);
        await queue.replaceConflicts(result);
        for (final item in batch) {
          final revision = result.operationRevisions[item.edit.operationId];
          if (revision == null || !await queue.acknowledge(item, revision)) {
            throw StateError('同步确认与本地队列不匹配');
          }
        }
        for (final revision in result.revisions.values) {
          final old = previous[revision.noteId];
          if ((identical(old, revision) ||
                  (old != null &&
                      old.revisionId == revision.revisionId &&
                      jsonEncode(old.toJson()) ==
                          jsonEncode(revision.toJson()))) &&
              !edited.contains(revision.noteId)) {
            continue;
          }
          if (await queue.hasPending(libraryId, revision.noteId)) {
            continue;
          }
          await apply(txn, revision);
          if (!await queue.saveBaselineIfIdle(libraryId, revision)) {
            throw StateError('同步应用期间产生新编辑');
          }
        }
      });
      return result;
    } finally {
      _active.remove(scope);
    }
  }
}
