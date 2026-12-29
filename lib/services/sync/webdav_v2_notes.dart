import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:inkpaper/models/note_model.dart';
import 'package:inkpaper/services/database_service.dart';
import 'package:inkpaper/services/sync/webdav_v2.dart';
import 'package:inkpaper/services/sync/webdav_v2_assets.dart';
import 'package:inkpaper/services/sync/webdav_v2_queue.dart';
import 'package:inkpaper/services/sync/webdav_v2_session.dart';
import 'package:inkpaper/services/webdav_sync_engine.dart' show SyncStats;
import 'package:inkpaper/utils/logger.dart';
import 'package:sqflite/sqflite.dart';

/// Bridges the revision protocol and the application's SQLite notes table.
class WebDavV2Notes {
  WebDavV2Notes(
    this._service,
    WebDavV2Transport transport, {
    required this.deviceId,
    required this.libraryId,
  })  : _engine = WebDavV2(transport, deviceId: deviceId),
        _assets = WebDavV2Assets(transport);

  static const _snapshots = 'webdav_v2_note_snapshots';
  static const _copies = 'webdav_v2_note_conflict_copies';
  static final _active = <(Object, String)>{};

  final DatabaseService _service;
  final String deviceId;
  final String libraryId;
  final WebDavV2 _engine;
  final WebDavV2Assets _assets;

  Future<SyncStats> run() async {
    final db = await _service.database;
    final scope = (db.path == inMemoryDatabasePath ? db : db.path, libraryId);
    if (!_active.add(scope)) {
      throw StateError('已有同步任务运行中');
    }
    try {
      await db.transaction(_createSchema);
      var stats = const SyncStats();
      // An interrupted batch can have a successor waiting behind it. A few
      // passes also let us pick up changes made while the network was busy.
      for (var pass = 0; pass < 3; pass++) {
        try {
          final (scanned, baselines) = await _stage(db);
          final decoded = <String, Note>{};
          final unchangedLocal = <String>{};
          final localBranches = <(String, String), Note>{};
          var downloaded = 0;
          var deleted = 0;
          final result = await WebDavV2Session(
            db,
            _engine,
            libraryId: libraryId,
          ).run(
            prepare: (result) async {
              final edited = result.operationRevisions.values
                  .map((revision) => revision.noteId)
                  .toSet();
              final queue = await WebDavV2Queue(db).pending(libraryId);
              final successors = queue
                  .where((item) => !item.inFlight)
                  .map((item) => item.edit.noteId)
                  .toSet();
              final claimed = {
                for (final item in queue)
                  if (item.inFlight) item.edit.noteId: item.edit,
              };
              for (final branch in result.conflictRevisions.entries) {
                final id = branch.value.noteId;
                final local = scanned[id];
                if (local != null &&
                    !successors.contains(id) &&
                    _matches(claimed[id], branch.value)) {
                  localBranches[branch.key] = local;
                }
              }
              for (final revision in result.revisions.values) {
                final id = revision.noteId;
                final old = baselines[id];
                if (successors.contains(id) ||
                    (!edited.contains(id) &&
                        old != null &&
                        jsonEncode(old.toJson()) ==
                            jsonEncode(revision.toJson()))) {
                  continue;
                }
                // Purging a local recycle-bin row must not bring it back.
                if (scanned[id] == null &&
                    revision.deleted &&
                    scanned.containsKey(id)) {
                  continue;
                }
                if (scanned[id] != null && _matches(claimed[id], revision)) {
                  // An acknowledged upload keeps its original local attachment
                  // paths instead of replacing them with newly downloaded files.
                  unchangedLocal.add(id);
                  continue;
                }
                decoded[id] = await _decode(revision, current: scanned[id]);
              }
            },
            apply: (txn, revision) async {
              final id = revision.noteId;
              final current = await _readNote(txn, id);
              if (_fingerprint(current) != _fingerprint(scanned[id])) {
                // Rolling back the acknowledgement keeps the original operation
                // and base available for rebasing the user's newer edit.
                throw const _LocalNotesChanged();
              }
              if (current == null &&
                  revision.deleted &&
                  scanned.containsKey(id)) {
                await _saveSnapshot(txn, id, null);
                return;
              }
              if (unchangedLocal.contains(id)) {
                await _saveSnapshot(txn, id, _fingerprint(current));
                return;
              }
              final note = decoded[id]!;
              if (_fingerprint(note) != _fingerprint(current)) {
                await _writeNote(txn, note, current: current);
                if (revision.deviceId != deviceId) {
                  if (revision.deleted) {
                    deleted++;
                  } else {
                    downloaded++;
                  }
                }
              }
              await _saveSnapshot(txn, id, _fingerprint(note));
            },
          );
          final conflicts =
              await _saveConflictCopies(db, result, localBranches);
          stats = stats.copyWith(
            uploaded: stats.uploaded + result.operationRevisions.length,
            downloaded: stats.downloaded + downloaded,
            deleted: stats.deleted + deleted,
            conflicts: stats.conflicts + conflicts,
          );
          if ((await WebDavV2Queue(db).pending(libraryId)).isEmpty) {
            return stats;
          }
        } on _LocalNotesChanged {
          if (pass == 2) {
            throw StateError('同步期间笔记持续变化，请重试');
          }
        }
      }
      throw StateError('同步期间笔记持续变化，请重试');
    } finally {
      _active.remove(scope);
    }
  }

  static Future<void> _createSchema(Transaction txn) async {
    await WebDavV2Queue.createSchema(txn);
    await txn.execute('''
      CREATE TABLE IF NOT EXISTS $_snapshots (
        library_id TEXT NOT NULL,
        note_id TEXT NOT NULL,
        fingerprint TEXT,
        PRIMARY KEY (library_id, note_id)
      )
    ''');
    await txn.execute('''
      CREATE TABLE IF NOT EXISTS $_copies (
        library_id TEXT NOT NULL,
        conflict_id TEXT NOT NULL,
        note_id TEXT NOT NULL PRIMARY KEY
      )
    ''');
  }

  Future<(Map<String, Note?>, Map<String, WebDavV2Revision>)> _stage(
    Database db,
  ) async {
    final (notes, baselines, pending, fingerprints) =
        await db.transaction((txn) async {
      final queue = WebDavV2Queue(txn);
      final notes = <String, Note?>{
        for (final row in await txn.rawQuery('''
          SELECT notes.* FROM notes
          WHERE NOT EXISTS (SELECT 1 FROM $_copies WHERE note_id = notes.id)
        ''')) row['id']! as String: Note.fromMap(row),
      };
      return (
        notes,
        {
          for (final value in await queue.readBaselines(libraryId))
            value.noteId: value,
        },
        {
          for (final value in await queue.pending(libraryId))
            value.edit.noteId: value.edit,
        },
        {
          for (final row in await txn.query(
            _snapshots,
            where: 'library_id = ?',
            whereArgs: [libraryId],
          ))
            row['note_id']! as String: row['fingerprint'] as String?,
        },
      );
    });

    final ids = {...notes.keys, ...baselines.keys, ...pending.keys};
    final edits = <String, _Snapshot>{};
    for (final id in ids) {
      final note = notes[id];
      final fingerprint = _fingerprint(note);
      final queued = pending[id];
      final base = baselines[id];
      if (note == null) {
        notes[id] = null;
        // Missing rows may also be the result of restoring or rebuilding a
        // local database. Only explicit soft deletions can publish tombstones.
        if (!(queued?.deleted ?? base?.deleted ?? true)) {
          throw StateError('本地缺少已同步笔记，请确认本地数据库后重试');
        }
        continue;
      }
      if (fingerprints.containsKey(id) && fingerprints[id] == fingerprint) {
        continue;
      }
      void warnAsset(String reference, WebDavV2AssetException error) {
        Log.custom('WebDavV2').warning(
          'Skipping asset "$reference" for note $id: ${error.failure.name}',
        );
      }

      if (note.isDeleted) {
        edits[id] = _Snapshot(
          fingerprint: fingerprint,
          deleted: true,
          body: note.content,
          fields: _fields(note),
        );
      } else {
        edits[id] = _Snapshot(
          fingerprint: fingerprint,
          deleted: false,
          body: await _assets.encode(note.content, onError: warnAsset),
          fields: {
            ..._fields(note),
            'resourceList': await _rewriteResources(
              note.resourceList,
              (path) => _assets.encodePath(path, onError: warnAsset),
            ),
          },
        );
      }
    }

    if (edits.isEmpty) {
      return (notes, baselines);
    }
    await db.transaction((txn) async {
      final queue = WebDavV2Queue(txn);
      for (final entry in edits.entries) {
        final id = entry.key;
        final edit = entry.value;
        if (_fingerprint(await _readNote(txn, id)) != edit.fingerprint) {
          throw const _LocalNotesChanged();
        }
        await queue.enqueue(
          libraryId: libraryId,
          noteId: id,
          body: edit.body,
          deleted: edit.deleted,
          fields: edit.fields,
        );
        await _saveSnapshot(txn, id, edit.fingerprint);
      }
    });
    return (notes, baselines);
  }

  Future<int> _saveConflictCopies(
    Database db,
    WebDavV2Result result,
    Map<(String, String), Note> localBranches,
  ) async {
    var added = 0;
    for (final entry in result.manifest.conflicts.entries) {
      final saved = await db.query(
        _copies,
        columns: ['note_id'],
        where: 'library_id = ? AND conflict_id = ?',
        whereArgs: [libraryId, entry.key],
        limit: 1,
      );
      if (saved.isNotEmpty) {
        continue;
      }
      final conflict = entry.value;
      final current = result.revisions[conflict.noteId]?.revisionId;
      final copies = <Note>[];
      for (final side in [conflict.first, conflict.second]) {
        if (side.revisionId == current || side.deleted) {
          continue;
        }
        final key = (conflict.noteId, side.revisionId);
        final revision = result.conflictRevisions[key]!;
        final digest = _hash([libraryId, entry.key, side.revisionId]);
        final copy = await _decode(
          revision,
          conflictCopyId: 'local_webdav_conflict_$digest',
          localVersion: localBranches[key],
        );
        copies.add(copy);
      }
      if (copies.isEmpty) {
        continue;
      }
      await db.transaction((txn) async {
        for (final copy in copies) {
          if (await _readNote(txn, copy.id) != null) {
            throw StateError('无法保存 WebDAV 冲突副本，笔记 ID 已存在');
          }
          await _writeNote(txn, copy);
          await txn.insert(_copies, {
            'library_id': libraryId,
            'conflict_id': entry.key,
            'note_id': copy.id,
          });
        }
      });
      added++;
    }
    return added;
  }

  static Future<Note?> _readNote(DatabaseExecutor db, String id) async {
    final rows = await db.query('notes', where: 'id = ?', whereArgs: [id]);
    return rows.isEmpty ? null : Note.fromMap(rows.single);
  }

  static Future<void> _writeNote(
    Transaction txn,
    Note note, {
    Note? current,
  }) async {
    // The regular writer deliberately ignores soft-deleted rows. Revisions
    // can update and restore them explicitly, without any Memos queue effects.
    if (current?.isDeleted ?? false) {
      await txn.update(
        'notes',
        {'rowStatus': 'NORMAL'},
        where: 'id = ?',
        whereArgs: [note.id],
      );
    }
    // Keep linkage and bookkeeping that may have changed while downloading.
    await DatabaseService.upsertNote(
      txn,
      note.copyWith(
        isSynced: current?.isSynced,
        lastSyncTime: current?.lastSyncTime,
        clearLastSyncTime: current?.lastSyncTime == null,
        remoteId: current?.remoteId,
        clearRemoteId: current?.remoteId == null,
      ),
    );
    if (note.deletedAt != current?.deletedAt) {
      await txn.update(
        'notes',
        {'deleted_at': note.deletedAt?.toIso8601String()},
        where: 'id = ?',
        whereArgs: [note.id],
      );
    }
  }

  Future<void> _saveSnapshot(
    Transaction txn,
    String id,
    String? fingerprint,
  ) async {
    await txn.insert(
      _snapshots,
      {'library_id': libraryId, 'note_id': id, 'fingerprint': fingerprint},
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<Note> _decode(
    WebDavV2Revision revision, {
    Note? current,
    String? conflictCopyId,
    Note? localVersion,
  }) async {
    final fields = revision.fields;
    final content =
        localVersion?.content ?? await _assets.decode(revision.body);
    final resources = localVersion?.resourceList ??
        await _rewriteResources(
          _maps(fields['resourceList']),
          _assets.decodePath,
        );
    final created = _date(fields['createdAt']) ??
        current?.createdAt ??
        DateTime.fromMillisecondsSinceEpoch(0);
    return Note(
      id: conflictCopyId ?? revision.noteId,
      content: conflictCopyId == null ? content : '> WebDAV 同步冲突副本\n\n$content',
      createdAt: created,
      updatedAt: _date(fields['updatedAt']) ?? created,
      displayTime: _date(fields['displayTime']),
      tags: (fields['tags'] as List?)?.whereType<String>().toList(),
      creator: fields['creator'] as String?,
      isPinned: fields['isPinned'] == true,
      visibility: fields['visibility'] as String? ?? 'PRIVATE',
      rowStatus: revision.deleted
          ? 'DELETED'
          : fields['rowStatus'] == 'ARCHIVED'
              ? 'ARCHIVED'
              : 'NORMAL',
      deletedAt: revision.deleted
          ? _date(fields['deletedAt']) ?? current?.deletedAt ?? DateTime.now()
          : null,
      resourceList: resources,
      relations: _maps(fields['relations']),
      reminderTime: _date(fields['reminderTime']),
      isSynced: current?.isSynced ?? false,
      lastSyncTime: current?.lastSyncTime,
      remoteId: current?.remoteId,
    );
  }

  static DateTime? _date(Object? value) =>
      value is String ? DateTime.tryParse(value)?.toLocal() : null;

  static List<Map<String, dynamic>> _maps(Object? value) => value is List
      ? value.whereType<Map<String, dynamic>>().toList()
      : const [];

  static final RegExp _pathSeparator = RegExp(r'[/\\]');

  static Future<List<Map<String, dynamic>>> _rewriteResources(
    List<Map<String, dynamic>> resources,
    Future<String> Function(String) rewritePath,
  ) async {
    final rewritten = <Map<String, dynamic>>[];
    for (final resource in resources) {
      final values = Map<String, dynamic>.of(resource);
      for (final key in ['externalLink', 'localPath', 'path']) {
        final path = values[key];
        if (path is String && path.isNotEmpty) {
          values[key] = await rewritePath(path);
        }
      }
      final filename = values['filename'];
      if (filename is String) {
        values['filename'] = filename.split(_pathSeparator).last;
      }
      rewritten.add(values);
    }
    return rewritten;
  }

  static String? _fingerprint(Note? note) =>
      note == null ? null : _hash([note.content, _fields(note)]);

  static bool _matches(WebDavV2Edit? edit, WebDavV2Revision revision) =>
      edit != null &&
      edit.deleted == revision.deleted &&
      edit.body == revision.body &&
      jsonEncode(edit.fields) == jsonEncode(revision.fields);

  static String _hash(Object value) =>
      sha256.convert(utf8.encode(jsonEncode(value))).toString();

  static Map<String, Object?> _fields(Note note) => {
        'createdAt': note.createdAt.toUtc().toIso8601String(),
        'updatedAt': note.updatedAt.toUtc().toIso8601String(),
        'displayTime': note.displayTime.toUtc().toIso8601String(),
        'tags': note.tags,
        'creator': note.creator,
        'isPinned': note.isPinned,
        'visibility': note.visibility,
        'rowStatus': note.rowStatus,
        'resourceList': note.resourceList,
        'relations': note.relations,
        'reminderTime': note.reminderTime?.toUtc().toIso8601String(),
        'deletedAt': note.deletedAt?.toUtc().toIso8601String(),
      };
}

class _Snapshot {
  const _Snapshot({
    required this.fingerprint,
    required this.deleted,
    required this.body,
    required this.fields,
  });

  final String? fingerprint;
  final bool deleted;
  final String body;
  final Map<String, Object?> fields;
}

class _LocalNotesChanged implements Exception {
  const _LocalNotesChanged();
}
