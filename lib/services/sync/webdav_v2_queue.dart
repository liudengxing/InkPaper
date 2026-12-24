import 'dart:convert';

import 'package:inkpaper/services/sync/webdav_v2.dart';
import 'package:sqflite/sqflite.dart';
import 'package:uuid/uuid.dart';

class WebDavV2QueuedEdit {
  const WebDavV2QueuedEdit._(
    this.libraryId,
    this.sequence,
    this.edit,
    this.inFlight,
  );

  final String libraryId;
  final int sequence;
  final WebDavV2Edit edit;
  final bool inFlight;
}

class WebDavV2StoredConflict {
  const WebDavV2StoredConflict._(this.conflictId, this.first, this.second);

  final String conflictId;
  final WebDavV2Revision first;
  final WebDavV2Revision second;

  String get noteId => first.noteId;
}

/// Persists edits and their baselines in the same SQLite database as notes.
///
/// Pass the note transaction when changing a note and this queue together.
/// The sync caller serializes network rounds for each library.
class WebDavV2Queue {
  const WebDavV2Queue(this._executor);

  static const _edits = 'webdav_v2_edits';
  static const _baselines = 'webdav_v2_baselines';
  static const _conflicts = 'webdav_v2_conflicts';
  static const _note = 'library_id = ? AND note_id = ?';

  final DatabaseExecutor _executor;

  static Future<void> createSchema(DatabaseExecutor executor) async {
    await executor.execute('''
      CREATE TABLE IF NOT EXISTS $_edits (
        sequence INTEGER PRIMARY KEY AUTOINCREMENT,
        library_id TEXT NOT NULL,
        note_id TEXT NOT NULL,
        operation_id TEXT NOT NULL,
        base_revision_id TEXT,
        body TEXT NOT NULL,
        deleted INTEGER NOT NULL CHECK (deleted IN (0, 1)),
        fields TEXT NOT NULL,
        in_flight INTEGER NOT NULL CHECK (in_flight IN (0, 1)),
        UNIQUE (library_id, note_id, in_flight),
        UNIQUE (library_id, operation_id)
      )
    ''');
    await executor.execute('''
      CREATE TABLE IF NOT EXISTS $_baselines (
        library_id TEXT NOT NULL,
        note_id TEXT NOT NULL,
        revision_id TEXT NOT NULL,
        revision TEXT NOT NULL,
        PRIMARY KEY (library_id, note_id)
      )
    ''');
    await executor.execute('''
      CREATE TABLE IF NOT EXISTS $_conflicts (
        library_id TEXT NOT NULL,
        conflict_id TEXT NOT NULL,
        first_revision TEXT NOT NULL,
        second_revision TEXT NOT NULL,
        PRIMARY KEY (library_id, conflict_id)
      )
    ''');
  }

  /// Replaces the latest unsent snapshot. A claimed snapshot is immutable.
  Future<WebDavV2QueuedEdit> enqueue({
    required String libraryId,
    required String noteId,
    required String body,
    bool deleted = false,
    Map<String, Object?> fields = const {},
  }) =>
      _write((executor) async {
        final baselines = await executor.query(
          _baselines,
          columns: ['revision_id'],
          where: _note,
          whereArgs: [libraryId, noteId],
        );
        final edit = WebDavV2Edit(
          noteId: noteId,
          operationId: const Uuid().v4(),
          baseRevisionId: baselines.isEmpty
              ? null
              : baselines.single['revision_id']! as String,
          body: body,
          deleted: deleted,
          fields: fields,
        );
        final sequence = await executor.insert(
          _edits,
          {
            'library_id': libraryId,
            'note_id': noteId,
            'operation_id': edit.operationId,
            'base_revision_id': edit.baseRevisionId,
            'body': edit.body,
            'deleted': edit.deleted ? 1 : 0,
            'fields': jsonEncode(edit.fields),
            'in_flight': 0,
          },
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
        return WebDavV2QueuedEdit._(libraryId, sequence, edit, false);
      });

  /// Selects one immutable snapshot per note, including any interrupted upload.
  Future<List<WebDavV2QueuedEdit>> claim(String libraryId) =>
      _write((executor) async {
        await executor.rawUpdate(
          '''
          UPDATE $_edits SET in_flight = 1
          WHERE library_id = ? AND in_flight = 0 AND note_id NOT IN (
            SELECT note_id FROM $_edits WHERE library_id = ? AND in_flight = 1
          )
          ''',
          [libraryId, libraryId],
        );
        return _readEdits(executor, libraryId, inFlightOnly: true);
      });

  Future<List<WebDavV2QueuedEdit>> pending(String libraryId) =>
      _readEdits(_executor, libraryId);

  Future<bool> hasPending(String libraryId, String noteId) async {
    final rows = await _executor.query(
      _edits,
      columns: ['sequence'],
      where: _note,
      whereArgs: [libraryId, noteId],
      limit: 1,
    );
    return rows.isNotEmpty;
  }

  /// Uses the operation's acknowledged revision as the base of its successor.
  /// A successful operation may be represented by an existing remote revision.
  Future<bool> acknowledge(
    WebDavV2QueuedEdit snapshot,
    WebDavV2Revision appliedRevision,
  ) =>
      _write((executor) async {
        if (!snapshot.inFlight) {
          return false;
        }
        final noteId = snapshot.edit.noteId;
        if (appliedRevision.noteId != noteId) {
          throw ArgumentError(
            'The acknowledged revision belongs to another note.',
          );
        }
        final deleted = await executor.delete(
          _edits,
          where:
              '$_note AND sequence = ? AND operation_id = ? AND in_flight = 1',
          whereArgs: [
            snapshot.libraryId,
            noteId,
            snapshot.sequence,
            snapshot.edit.operationId,
          ],
        );
        if (deleted == 0) {
          return false;
        }

        await _saveBaseline(executor, snapshot.libraryId, appliedRevision);
        await executor.update(
          _edits,
          {'base_revision_id': appliedRevision.revisionId},
          where: '$_note AND in_flight = 0',
          whereArgs: [snapshot.libraryId, noteId],
        );
        return true;
      });

  Future<WebDavV2Revision?> readBaseline(
    String libraryId,
    String noteId,
  ) async {
    final rows = await _executor.query(
      _baselines,
      columns: ['revision'],
      where: _note,
      whereArgs: [libraryId, noteId],
    );
    return rows.isEmpty ? null : _decodeRevision(rows.single['revision']);
  }

  Future<List<WebDavV2Revision>> readBaselines(String libraryId) async {
    final rows = await _executor.query(
      _baselines,
      columns: ['revision'],
      where: 'library_id = ?',
      whereArgs: [libraryId],
      orderBy: 'note_id',
    );
    return List.unmodifiable(
      rows.map((row) => _decodeRevision(row['revision'])),
    );
  }

  /// Records a pulled head when there are no local edits for this note.
  Future<bool> saveBaselineIfIdle(
    String libraryId,
    WebDavV2Revision revision,
  ) =>
      _write((executor) async {
        final queue = WebDavV2Queue(executor);
        if (await queue.hasPending(libraryId, revision.noteId)) {
          return false;
        }
        await _saveBaseline(executor, libraryId, revision);
        return true;
      });

  /// Replaces the library's conflict set with the verified manifest snapshot.
  Future<void> replaceConflicts(WebDavV2Result result) =>
      _write((executor) async {
        final libraryId = result.manifest.libraryId;
        final batch = executor.batch();
        batch.delete(
          _conflicts,
          where: 'library_id = ?',
          whereArgs: [libraryId],
        );
        for (final entry in result.manifest.conflicts.entries) {
          final conflict = entry.value;
          final firstKey = (conflict.noteId, conflict.first.revisionId);
          final secondKey = (conflict.noteId, conflict.second.revisionId);
          final first = result.conflictRevisions[firstKey]!;
          final second = result.conflictRevisions[secondKey]!;
          batch.insert(_conflicts, {
            'library_id': libraryId,
            'conflict_id': entry.key,
            'first_revision': jsonEncode(first.toJson()),
            'second_revision': jsonEncode(second.toJson()),
          });
        }
        await batch.commit(noResult: true);
      });

  Future<List<WebDavV2StoredConflict>> readConflicts(String libraryId) async {
    final rows = await _executor.query(
      _conflicts,
      where: 'library_id = ?',
      whereArgs: [libraryId],
      orderBy: 'conflict_id',
    );
    return List.unmodifiable([
      for (final row in rows)
        WebDavV2StoredConflict._(
          row['conflict_id']! as String,
          _decodeRevision(row['first_revision']),
          _decodeRevision(row['second_revision']),
        ),
    ]);
  }

  Future<T> _write<T>(Future<T> Function(DatabaseExecutor) action) {
    final executor = _executor;
    if (executor is Database) {
      return executor.transaction(action);
    }
    return action(executor);
  }

  static Future<void> _saveBaseline(
    DatabaseExecutor executor,
    String libraryId,
    WebDavV2Revision revision,
  ) async {
    await executor.insert(
      _baselines,
      {
        'library_id': libraryId,
        'note_id': revision.noteId,
        'revision_id': revision.revisionId,
        'revision': jsonEncode(revision.toJson()),
      },
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  static WebDavV2Revision _decodeRevision(Object? raw) =>
      WebDavV2Revision.fromJson(
        jsonDecode(raw! as String) as Map<String, Object?>,
      );

  static Future<List<WebDavV2QueuedEdit>> _readEdits(
    DatabaseExecutor executor,
    String libraryId, {
    bool inFlightOnly = false,
  }) async {
    final rows = await executor.query(
      _edits,
      where:
          inFlightOnly ? 'library_id = ? AND in_flight = 1' : 'library_id = ?',
      whereArgs: [libraryId],
      orderBy: 'sequence',
    );
    return List.unmodifiable([
      for (final row in rows)
        WebDavV2QueuedEdit._(
          libraryId,
          row['sequence']! as int,
          WebDavV2Edit(
            noteId: row['note_id']! as String,
            operationId: row['operation_id']! as String,
            baseRevisionId: row['base_revision_id'] as String?,
            body: row['body']! as String,
            deleted: row['deleted'] == 1,
            fields:
                jsonDecode(row['fields']! as String) as Map<String, Object?>,
          ),
          row['in_flight'] == 1,
        ),
    ]);
  }
}
