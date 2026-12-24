import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:uuid/uuid.dart';

abstract class WebDavV2Transport {
  Future<WebDavV2Response> get(String path);

  Future<WebDavV2Response> put(
    String path,
    List<int> body, {
    String? ifMatch,
    String? ifNoneMatch,
  });
}

class WebDavV2Response {
  const WebDavV2Response({
    required this.statusCode,
    this.body = const [],
    this.etag,
  });

  final int statusCode;
  final List<int> body;
  final String? etag;
}

enum WebDavV2Failure {
  missingManifest,
  unsupportedProtocol,
  libraryMismatch,
  invalidEtag,
  corruptData,
  unexpectedStatus,
  contention,
}

class WebDavV2Exception implements Exception {
  const WebDavV2Exception(this.failure, {this.statusCode});

  final WebDavV2Failure failure;
  final int? statusCode;

  @override
  String toString() => 'WebDavV2Exception(${failure.name}, $statusCode)';
}

/// A queued snapshot. Keep the operation ID and its payload stable on retry.
class WebDavV2Edit {
  WebDavV2Edit({
    required this.noteId,
    required this.operationId,
    required this.baseRevisionId,
    required this.body,
    this.deleted = false,
    Map<String, Object?> fields = const {},
  }) : fields = _jsonFields(fields) {
    _requireId(noteId);
    _requireId(operationId);
    if (baseRevisionId != null) {
      _requireId(baseRevisionId!);
      if (baseRevisionId == operationId) {
        throw ArgumentError('An edit cannot be based on its own operation ID.');
      }
    }
  }

  final String noteId;
  final String operationId;
  final String? baseRevisionId;
  final String body;
  final bool deleted;
  final Map<String, Object?> fields;
}

class WebDavV2Head {
  factory WebDavV2Head._decode(Object? raw) {
    final json = _object(raw);
    return WebDavV2Head._(
      _readId(json['head']),
      _readDigest(json['sha256']),
      _readBool(json['deleted']),
    );
  }
  const WebDavV2Head._(this.revisionId, this.sha256, this.deleted);

  final String revisionId;
  final String sha256;
  final bool deleted;

  Map<String, Object?> _encode() => {
        'head': revisionId,
        'sha256': sha256,
        'deleted': deleted,
      };
}

class WebDavV2Conflict {
  factory WebDavV2Conflict._create(
    String noteId,
    WebDavV2Head a,
    WebDavV2Head b,
  ) {
    return a.revisionId.compareTo(b.revisionId) < 0
        ? WebDavV2Conflict._(noteId, a, b)
        : WebDavV2Conflict._(noteId, b, a);
  }
  const WebDavV2Conflict._(this.noteId, this.first, this.second);

  final String noteId;
  final WebDavV2Head first;
  final WebDavV2Head second;

  String _key(String libraryId) => _hash(
        _encodeJson([libraryId, noteId, first.revisionId, second.revisionId]),
      );

  Map<String, Object?> _encode() => {
        'noteId': noteId,
        'versions': [first._encode(), second._encode()],
      };
}

class WebDavV2Manifest {
  factory WebDavV2Manifest._decode(List<int> bytes) {
    final json = _decodeObject(bytes);
    final protocol = json['protocol'];
    if (protocol is! int) {
      _corrupt();
    }
    if (protocol != 2) {
      throw const WebDavV2Exception(WebDavV2Failure.unsupportedProtocol);
    }
    final libraryId = _readId(json['libraryId']);
    final generation = json['generation'];
    if (generation is! int || generation < 1 || generation > _maxGeneration) {
      _corrupt();
    }
    final notes = _object(json['notes']).map(
      (id, value) => MapEntry(_readId(id), WebDavV2Head._decode(value)),
    );
    final conflicts = _object(json['conflicts']).map((key, value) {
      final entry = _object(value);
      final noteId = _readId(entry['noteId']);
      final versions = entry['versions'];
      if (versions is! List ||
          versions.length != 2 ||
          !notes.containsKey(noteId)) {
        _corrupt();
      }
      final first = WebDavV2Head._decode(versions[0]);
      final second = WebDavV2Head._decode(versions[1]);
      final conflict = WebDavV2Conflict._(noteId, first, second);
      if (first.revisionId.compareTo(second.revisionId) >= 0 ||
          conflict._key(libraryId) != key) {
        _corrupt();
      }
      return MapEntry(key, conflict);
    });
    return WebDavV2Manifest._(
      libraryId: libraryId,
      generation: generation,
      commitId: _readId(json['commitId']),
      notes: notes,
      conflicts: conflicts,
    );
  }
  WebDavV2Manifest._({
    required this.libraryId,
    required this.generation,
    required this.commitId,
    required Map<String, WebDavV2Head> notes,
    required Map<String, WebDavV2Conflict> conflicts,
  })  : notes = Map.unmodifiable(notes),
        conflicts = Map.unmodifiable(conflicts);

  final String libraryId;
  final int generation;
  final String? commitId;
  final Map<String, WebDavV2Head> notes;
  final Map<String, WebDavV2Conflict> conflicts;

  List<int> _encode() => _encodeJson({
        'protocol': 2,
        'libraryId': libraryId,
        'generation': generation,
        'commitId': commitId,
        'notes': notes.map((id, head) => MapEntry(id, head._encode())),
        'conflicts':
            conflicts.map((id, conflict) => MapEntry(id, conflict._encode())),
      });
}

class WebDavV2Revision {
  factory WebDavV2Revision.fromJson(Map<String, Object?> json) {
    final revisionId = _readId(json['revisionId']);
    final rawParents = json['parents'];
    final body = json['body'];
    if (rawParents is! List || rawParents.length > 2 || body is! String) {
      _corrupt();
    }
    final parents = rawParents.map(_readId).toList();
    if (parents.toSet().length != parents.length ||
        parents.contains(revisionId)) {
      _corrupt();
    }
    return WebDavV2Revision._(
      noteId: _readId(json['noteId']),
      revisionId: revisionId,
      parents: parents,
      deviceId: _readId(json['deviceId']),
      body: body,
      deleted: _readBool(json['deleted']),
      fields: _readFields(json['fields']),
    );
  }
  WebDavV2Revision._({
    required this.noteId,
    required this.revisionId,
    required List<String> parents,
    required this.deviceId,
    required this.body,
    required this.deleted,
    required this.fields,
  }) : parents = List.unmodifiable(parents);

  final String noteId;
  final String revisionId;
  final List<String> parents;
  final String deviceId;
  final String body;
  final bool deleted;
  final Map<String, Object?> fields;

  Map<String, Object?> toJson() => {
        'noteId': noteId,
        'revisionId': revisionId,
        'parents': parents,
        'deviceId': deviceId,
        'body': body,
        'deleted': deleted,
        'fields': fields,
      };

  List<int> _encode() => _encodeJson(toJson());

  bool _sameContent(WebDavV2Revision other) {
    return deleted == other.deleted &&
        (deleted ||
            (body == other.body &&
                jsonEncode(fields) == jsonEncode(other.fields)));
  }
}

class WebDavV2Result {
  WebDavV2Result._(
    this.manifest,
    Map<String, WebDavV2Revision> revisions,
    Map<String, WebDavV2Revision> operationRevisions,
    Map<(String, String), WebDavV2Revision> conflictRevisions,
  )   : revisions = Map.unmodifiable(revisions),
        operationRevisions = Map.unmodifiable(operationRevisions),
        conflictRevisions = Map.unmodifiable(conflictRevisions);

  final WebDavV2Manifest manifest;
  final Map<String, WebDavV2Revision> revisions;
  final Map<String, WebDavV2Revision> operationRevisions;
  final Map<(String, String), WebDavV2Revision> conflictRevisions;
}

/// Runs the CAS protocol for a capability-checked WebDAV namespace.
/// The caller serializes calls for a local library and applies results
/// transactionally against the local sequence numbers used to create edits.
class WebDavV2 {
  WebDavV2(this.transport, {required this.deviceId, this.maxRebases = 3}) {
    _requireId(deviceId);
    if (maxRebases < 0) {
      throw ArgumentError.value(maxRebases, 'maxRebases');
    }
  }

  static const manifestPath = 'manifest.json';

  final WebDavV2Transport transport;
  final String deviceId;
  final int maxRebases;

  Future<WebDavV2Result> synchronize({
    required String libraryId,
    required Iterable<WebDavV2Edit> edits,
    bool confirmedEmptyForCreation = false,
    Iterable<WebDavV2Revision> cachedRevisions = const [],
  }) async {
    _requireId(libraryId);
    final batch = List<WebDavV2Edit>.of(edits);
    if (batch.map((edit) => edit.noteId).toSet().length != batch.length) {
      throw ArgumentError(
        'Only one queued snapshot per note can be committed.',
      );
    }

    if (batch.map((edit) => edit.operationId).toSet().length != batch.length) {
      throw ArgumentError('Operation IDs must be unique in a batch.');
    }

    // Only positive lookups are cached. Another writer may create any missing
    // revision while this operation is rebasing.
    final revisions = <(String, String), _StoredRevision>{};
    final cached = {
      for (final revision in cachedRevisions)
        (revision.noteId, revision.revisionId): revision,
    };
    var snapshot = await _readManifest(libraryId, confirmedEmptyForCreation);
    for (var rebase = 0;; rebase++) {
      final manifest = snapshot.manifest;
      await _verifyReferences(manifest, revisions, cached);
      final notes = Map.of(manifest.notes);
      final conflicts = Map.of(manifest.conflicts);
      final pending = <_StoredRevision>[];
      final acknowledged = <String, WebDavV2Revision>{};
      for (final edit in batch) {
        final revision = WebDavV2Revision._(
          noteId: edit.noteId,
          revisionId: edit.operationId,
          parents: [if (edit.baseRevisionId != null) edit.baseRevisionId!],
          deviceId: deviceId,
          body: edit.body,
          deleted: edit.deleted,
          fields: edit.fields,
        );
        final candidate = _StoredRevision(revision, revision._encode());
        final existing =
            await _findRevision(edit.noteId, edit.operationId, revisions);
        if (existing != null) {
          _requireSameObject(candidate, existing);
          if (await _isPublished(
            manifest,
            edit.noteId,
            edit.operationId,
            revisions,
          )) {
            acknowledged[edit.operationId] = existing.revision;
            continue;
          }
        }

        final head = notes[edit.noteId];
        final current = head == null
            ? null
            : revisions[(edit.noteId, head.revisionId)]!.revision;
        if (current != null && revision._sameContent(current)) {
          acknowledged[edit.operationId] = current;
          continue;
        }

        final baseId = edit.baseRevisionId;
        if (baseId != null) {
          if (current == null) {
            _corrupt();
          }
          final base = await _findRevision(edit.noteId, baseId, revisions);
          if (base == null) {
            _corrupt();
          }
          if (revision._sameContent(base.revision)) {
            // The caller may already have a newer local edit derived from
            // this base. It has not applied the current remote head yet.
            acknowledged[edit.operationId] = base.revision;
            continue;
          }
        }

        acknowledged[edit.operationId] = revision;
        pending.add(candidate);
        if (head == null || head.revisionId == baseId) {
          notes[edit.noteId] = candidate.head;
        } else {
          final conflict =
              WebDavV2Conflict._create(edit.noteId, head, candidate.head);
          conflicts[conflict._key(libraryId)] = conflict;
          if (head.deleted && !candidate.head.deleted) {
            notes[edit.noteId] = candidate.head;
          }
        }
      }
      if (pending.isEmpty) {
        return _result(manifest, revisions, acknowledged);
      }
      if (manifest.generation >= _maxGeneration) {
        _corrupt();
      }

      for (final object in pending) {
        await _writeRevision(object, revisions);
      }
      final candidate = WebDavV2Manifest._(
        libraryId: libraryId,
        generation: manifest.generation + 1,
        commitId: const Uuid().v4(),
        notes: notes,
        conflicts: conflicts,
      );

      final status = await _publish(candidate, snapshot.etag);
      if (status != null && _writeSucceeded(status)) {
        return _result(candidate, revisions, acknowledged);
      }
      if (status != 412 && !_uncertainStatus(status)) {
        _unexpectedStatus(status!);
      }

      // A lost response can instead mean the manifest is already live. Read
      // before retrying, including on the last attempt, to resolve that case.
      final refreshed = await _readManifest(
        libraryId,
        snapshot.etag == null && confirmedEmptyForCreation && status != 412,
      );
      _verifyProgress(snapshot, refreshed);
      if (_uncertainStatus(status)) {
        await _verifyReferences(refreshed.manifest, revisions, cached);
        if (refreshed.manifest.commitId == candidate.commitId) {
          if (_hash(refreshed.manifest._encode()) !=
              _hash(candidate._encode())) {
            _corrupt();
          }
          return _result(refreshed.manifest, revisions, acknowledged);
        }
        var allPublished = true;
        for (final object in pending) {
          final revision = object.revision;
          if (!await _isPublished(
            refreshed.manifest,
            revision.noteId,
            revision.revisionId,
            revisions,
          )) {
            allPublished = false;
            break;
          }
        }
        if (allPublished) {
          return _result(refreshed.manifest, revisions, acknowledged);
        }
      }
      if (rebase >= maxRebases) {
        throw const WebDavV2Exception(WebDavV2Failure.contention);
      }
      snapshot = refreshed;
    }
  }

  Future<_Snapshot> _readManifest(String libraryId, bool mayCreate) async {
    final response = await transport.get(manifestPath);
    if (response.statusCode == 404) {
      if (!mayCreate) {
        throw const WebDavV2Exception(WebDavV2Failure.missingManifest);
      }
      return _Snapshot(
        WebDavV2Manifest._(
          libraryId: libraryId,
          generation: 0,
          commitId: null,
          notes: {},
          conflicts: {},
        ),
        null,
      );
    }
    if (response.statusCode != 200) {
      _unexpectedStatus(response.statusCode);
    }
    final etag = response.etag;
    if (!isWebDavV2StrongEtag(etag)) {
      throw const WebDavV2Exception(WebDavV2Failure.invalidEtag);
    }
    final manifest = WebDavV2Manifest._decode(response.body);
    if (manifest.libraryId != libraryId) {
      throw const WebDavV2Exception(WebDavV2Failure.libraryMismatch);
    }
    return _Snapshot(manifest, etag);
  }

  void _verifyProgress(_Snapshot previous, _Snapshot current) {
    final old = previous.manifest;
    final next = current.manifest;
    if (next.generation < old.generation ||
        old.notes.keys.any((id) => !next.notes.containsKey(id)) ||
        (next.generation == old.generation &&
            (next.commitId != old.commitId || current.etag != previous.etag)) ||
        (next.generation > old.generation &&
            (next.commitId == old.commitId || current.etag == previous.etag))) {
      _corrupt();
    }
  }

  Future<void> _verifyReferences(
    WebDavV2Manifest manifest,
    Map<(String, String), _StoredRevision> revisions,
    Map<(String, String), WebDavV2Revision> cached,
  ) async {
    for (final entry in manifest.notes.entries) {
      await _verifyHead(entry.key, entry.value, revisions, cached);
    }
    for (final conflict in manifest.conflicts.values) {
      await _verifyHead(conflict.noteId, conflict.first, revisions, cached);
      await _verifyHead(conflict.noteId, conflict.second, revisions, cached);
    }
  }

  Future<void> _verifyHead(
    String noteId,
    WebDavV2Head head,
    Map<(String, String), _StoredRevision> revisions,
    Map<(String, String), WebDavV2Revision> cached,
  ) async {
    // A caller snapshot becomes usable only when the current manifest
    // contains the digest of its complete encoded version. Unreferenced cache entries
    // never count as existing objects or evidence of successful publication.
    final key = (noteId, head.revisionId);
    final local = cached[key];
    if (revisions[key] == null &&
        local != null &&
        local.deleted == head.deleted) {
      final object = _StoredRevision(local, local._encode());
      if (object.head.sha256 == head.sha256) {
        revisions[key] = object;
        return;
      }
    }
    final object = await _findRevision(noteId, head.revisionId, revisions);
    if (object == null ||
        object.head.sha256 != head.sha256 ||
        object.head.deleted != head.deleted) {
      _corrupt();
    }
  }

  Future<_StoredRevision?> _findRevision(
    String noteId,
    String revisionId,
    Map<(String, String), _StoredRevision> revisions,
  ) async {
    final key = (noteId, revisionId);
    final cached = revisions[key];
    if (cached != null) {
      return cached;
    }
    final response = await transport.get(_revisionPath(noteId, revisionId));
    if (response.statusCode == 404) {
      return null;
    }
    if (response.statusCode != 200) {
      _unexpectedStatus(response.statusCode);
    }
    final revision = WebDavV2Revision.fromJson(_decodeObject(response.body));
    if (revision.noteId != noteId || revision.revisionId != revisionId) {
      _corrupt();
    }
    return revisions[key] = _StoredRevision(revision, response.body);
  }

  Future<bool> _isPublished(
    WebDavV2Manifest manifest,
    String noteId,
    String revisionId,
    Map<(String, String), _StoredRevision> revisions,
  ) async {
    final head = manifest.notes[noteId];
    if (head == null) {
      return false;
    }
    final todo = <String>[head.revisionId];
    for (final conflict in manifest.conflicts.values) {
      if (conflict.noteId == noteId) {
        todo.addAll([conflict.first.revisionId, conflict.second.revisionId]);
      }
    }
    final visited = <String>{};
    while (todo.isNotEmpty) {
      final next = todo.removeLast();
      if (next == revisionId) {
        return true;
      }
      if (!visited.add(next)) {
        continue;
      }
      final object = await _findRevision(noteId, next, revisions);
      if (object == null) {
        _corrupt();
      }
      todo.addAll(object.revision.parents);
    }
    return false;
  }

  Future<void> _writeRevision(
    _StoredRevision object,
    Map<(String, String), _StoredRevision> revisions,
  ) async {
    final revision = object.revision;
    final key = (revision.noteId, revision.revisionId);
    final existing = revisions[key];
    if (existing != null) {
      _requireSameObject(object, existing);
      return;
    }
    final response = await transport.put(
      _revisionPath(revision.noteId, revision.revisionId),
      object.bytes,
      ifNoneMatch: '*',
    );
    if (_writeSucceeded(response.statusCode)) {
      revisions[key] = object;
      return;
    }
    if (response.statusCode != 412) {
      _unexpectedStatus(response.statusCode);
    }
    final found =
        await _findRevision(revision.noteId, revision.revisionId, revisions);
    if (found == null) {
      _corrupt();
    }
    _requireSameObject(object, found);
  }

  Future<int?> _publish(WebDavV2Manifest candidate, String? etag) async {
    final bytes = candidate._encode();
    try {
      final response = await transport.put(
        manifestPath,
        bytes,
        ifMatch: etag,
        ifNoneMatch: etag == null ? '*' : null,
      );
      return response.statusCode;
    } on Exception {
      return null;
    }
  }
}

class _Snapshot {
  const _Snapshot(this.manifest, this.etag);

  final WebDavV2Manifest manifest;
  final String? etag;
}

class _StoredRevision {
  _StoredRevision(this.revision, List<int> bytes)
      : bytes = List.unmodifiable(bytes),
        head =
            WebDavV2Head._(revision.revisionId, _hash(bytes), revision.deleted);

  final WebDavV2Revision revision;
  final List<int> bytes;
  final WebDavV2Head head;
}

WebDavV2Result _result(
  WebDavV2Manifest manifest,
  Map<(String, String), _StoredRevision> revisions,
  Map<String, WebDavV2Revision> acknowledged,
) {
  final conflictRevisions = <(String, String), WebDavV2Revision>{};
  for (final conflict in manifest.conflicts.values) {
    for (final edge in [conflict.first, conflict.second]) {
      final key = (conflict.noteId, edge.revisionId);
      conflictRevisions[key] = revisions[key]!.revision;
    }
  }
  return WebDavV2Result._(
    manifest,
    manifest.notes.map(
      (id, head) => MapEntry(id, revisions[(id, head.revisionId)]!.revision),
    ),
    acknowledged,
    conflictRevisions,
  );
}

String _revisionPath(String noteId, String revisionId) =>
    'notes/$noteId/$revisionId.json';

const _maxGeneration = 9007199254740991;
final _id = RegExp(r'^[A-Za-z0-9_-]{1,128}$');
final _digest = RegExp(r'^[a-f0-9]{64}$');
final _strongEtag = RegExp(r'^"[\x21\x23-\x7e\x80-\xff]*"$');

bool isWebDavV2StrongEtag(String? value) =>
    value != null && _matchesEntire(_strongEtag, value);

void _requireId(String value) {
  if (!_matchesEntire(_id, value)) {
    throw ArgumentError('Invalid WebDAV V2 ID.');
  }
}

bool _matchesEntire(RegExp pattern, String value) =>
    pattern.matchAsPrefix(value)?.end == value.length;

String _readId(Object? raw) =>
    raw is String && _matchesEntire(_id, raw) ? raw : _corrupt();

String _readDigest(Object? raw) =>
    raw is String && _matchesEntire(_digest, raw) ? raw : _corrupt();

bool _readBool(Object? raw) => raw is bool ? raw : _corrupt();

Map<String, Object?> _object(Object? raw) =>
    raw is Map<String, Object?> ? raw : _corrupt();

Map<String, Object?> _decodeObject(List<int> bytes) {
  try {
    return _object(jsonDecode(utf8.decode(bytes)));
  } on FormatException {
    _corrupt();
  }
}

Map<String, Object?> _readFields(Object? raw) {
  try {
    return _jsonFields(_object(raw));
  } on FormatException {
    _corrupt();
  }
}

Map<String, Object?> _jsonFields(Map<String, Object?> fields) {
  final keys = fields.keys.toList()..sort();
  return Map.unmodifiable(
    {for (final key in keys) key: _jsonValue(fields[key])},
  );
}

Object? _jsonValue(Object? value) {
  if (value == null || value is String || value is bool || value is int) {
    return value;
  }
  if (value is double && value.isFinite) {
    return value;
  }
  if (value is List) {
    return List<Object?>.unmodifiable(value.map(_jsonValue));
  }
  if (value is Map<String, Object?>) {
    return _jsonFields(value);
  }
  throw const FormatException('WebDAV V2 business fields must be JSON values.');
}

List<int> _encodeJson(Object object) => utf8.encode(jsonEncode(object));

String _hash(List<int> bytes) => sha256.convert(bytes).toString();

void _requireSameObject(_StoredRevision expected, _StoredRevision found) {
  if (expected.head.sha256 != found.head.sha256) {
    _corrupt();
  }
}

bool _writeSucceeded(int status) =>
    status == 200 || status == 201 || status == 204;

bool _uncertainStatus(int? status) =>
    status == null || status == 408 || (status >= 500 && status < 600);

Never _unexpectedStatus(int status) => throw WebDavV2Exception(
      WebDavV2Failure.unexpectedStatus,
      statusCode: status,
    );

Never _corrupt() => throw const WebDavV2Exception(WebDavV2Failure.corruptData);
