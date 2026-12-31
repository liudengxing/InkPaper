import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:inkpaper/models/cognitive_map_models.dart';
import 'package:inkpaper/models/insight_lens.dart';
import 'package:inkpaper/models/mcp_config.dart';
import 'package:inkpaper/models/note_model.dart';
import 'package:inkpaper/services/insight_history_service.dart';
import 'package:inkpaper/services/mcp/mcp_audit_log.dart';
import 'package:inkpaper/services/mcp/mcp_cognitive_map_handler.dart';
import 'package:inkpaper/services/mcp/mcp_insight_handler.dart';
import 'package:inkpaper/services/mcp/mcp_note_handlers.dart';
import 'package:inkpaper/services/mcp/mcp_privacy_filter.dart';
import 'package:inkpaper/services/mcp/mcp_protocol.dart';
import 'package:inkpaper/services/mcp/mcp_server_service.dart';
import 'package:inkpaper/services/mcp/mcp_tool_registry.dart';

class _FakeNoteDataSource extends McpNoteDataSource {
  _FakeNoteDataSource(this._notes);

  final List<Note> _notes;
  int _nextId = 1;
  McpActiveContext? activeContext;

  @override
  Future<List<Note>> listNotes() async => List<Note>.from(_notes);

  @override
  Future<Note?> getNoteById(String id) async {
    for (final note in _notes) {
      if (note.id == id) {
        return note;
      }
    }
    return null;
  }

  @override
  Future<McpActiveContext?> getActiveContext() async => activeContext;

  @override
  Future<Note> createNote({
    required String content,
    bool isPinned = false,
    DateTime? reminderTime,
    List<String> relatedNoteIds = const <String>[],
  }) async {
    final now = DateTime(2026, 12, 31, 10);
    final note = Note(
      id: 'created-${_nextId++}',
      content: content,
      createdAt: now,
      updatedAt: now,
      isPinned: isPinned,
      reminderTime: reminderTime,
      tags: Note.extractTagsFromContent(content),
      relations: relatedNoteIds
          .map((id) => <String, dynamic>{'relatedMemoId': id})
          .toList(growable: false),
    );
    _notes.add(note);
    return note;
  }

  @override
  Future<Note> updateNoteContent(Note note, String newContent) async {
    final updated = Note(
      id: note.id,
      content: newContent,
      createdAt: note.createdAt,
      updatedAt: note.updatedAt.add(const Duration(seconds: 1)),
      tags: Note.extractTagsFromContent(newContent),
      isPinned: note.isPinned,
      rowStatus: note.rowStatus,
      relations: note.relations,
      resourceList: note.resourceList,
      reminderTime: note.reminderTime,
    );
    final idx = _notes.indexWhere((item) => item.id == note.id);
    if (idx >= 0) {
      _notes[idx] = updated;
    }
    return updated;
  }
}

class _FakeCognitiveMapDataSource extends McpCognitiveMapDataSource {
  _FakeCognitiveMapDataSource(this._mapData, this._notes);

  final CognitiveMapData _mapData;
  final List<Note> _notes;

  @override
  Future<CognitiveMapData?> loadMapData({bool rebuildIfMissing = true}) async =>
      _mapData;

  @override
  Future<Map<String, Note>> loadNotesByIds(Iterable<String> ids) async {
    final idSet = ids.toSet();
    return <String, Note>{
      for (final note in _notes)
        if (idSet.contains(note.id)) note.id: note,
    };
  }

  @override
  Future<List<Note>> listAllNotes() async => List<Note>.from(_notes);
}

class _FakeInsightDataSource extends McpInsightDataSource {
  _FakeInsightDataSource(this._lenses, this._notes);

  final List<InsightLens> _lenses;
  final List<Note> _notes;
  final List<InsightReportEntry> savedReports = <InsightReportEntry>[];
  int _nextReportId = 1;

  @override
  Future<List<InsightLens>> listLenses() async =>
      List<InsightLens>.from(_lenses);

  @override
  Future<List<Note>> listAllNotes() async => List<Note>.from(_notes);

  @override
  Future<Set<String>?> getThemeNoteIds(String themeId) async =>
      themeId == 'theme-1' ? <String>{'n1'} : null;

  @override
  Future<List<InsightReportEntry>> listHistory({
    String? lensId,
    int limit = 10,
  }) async {
    final filtered = lensId == null
        ? savedReports
        : savedReports.where((r) => r.lensId == lensId).toList();
    return filtered.take(limit).toList(growable: false);
  }

  @override
  Future<int?> saveReport({
    required String lensId,
    required String lensName,
    required String scopeLabel,
    required int noteCount,
    required String content,
    String title = '',
    String summary = '',
    String reasoning = '',
    List<String> sourceIds = const <String>[],
  }) async {
    final id = _nextReportId++;
    savedReports.add(
      InsightReportEntry(
        id: id,
        lensId: lensId,
        lensName: lensName,
        scopeLabel: scopeLabel,
        noteCount: noteCount,
        content: content,
        title: title,
        summary: summary,
        reasoning: reasoning,
        sourceIds: sourceIds,
        createdAt: DateTime(2026, 12, 31, 12),
      ),
    );
    return id;
  }
}

Future<({int statusCode, String body})> _sendRequest(
  HttpClient client, {
  required String method,
  required Uri uri,
  Map<String, String>? headers,
  String? body,
}) async {
  final req = await client.openUrl(method, uri);
  headers?.forEach(req.headers.set);
  if (body != null) {
    req.headers.set(
      HttpHeaders.contentTypeHeader,
      'application/json; charset=utf-8',
    );
    req.add(utf8.encode(body));
  }
  final res = await req.close();
  final responseBody = await utf8.decoder.bind(res).join();
  return (statusCode: res.statusCode, body: responseBody);
}

void main() {
  const testToken = 'test-secret-token-123456';

  late McpConfig config;
  late bool isLocked;
  late McpAuditLog auditLog;
  late _FakeNoteDataSource noteDs;
  late _FakeInsightDataSource insightDs;
  late McpToolRegistry registry;
  late McpServerService server;
  late HttpClient client;
  late Uri baseUri;

  setUp(() async {
    config = const McpConfig(enabled: true);
    isLocked = false;
    auditLog = McpAuditLog();

    final notes = <Note>[
      Note(
        id: 'n1',
        content: '今天整理了 InkPaper MCP 架构设计 #工作/架构\n- [ ] 完成测试',
        createdAt: DateTime(2026, 12, 20, 9),
        updatedAt: DateTime(2026, 12, 20, 9, 30),
        tags: <String>['工作/架构'],
      ),
      Note(
        id: 'n2',
        content: '这是一条私密日记 #私密',
        createdAt: DateTime(2026, 12, 21, 9),
        updatedAt: DateTime(2026, 12, 21, 9),
        tags: <String>['私密'],
      ),
    ];

    final mapData = CognitiveMapData(
      points: <CognitiveMapPoint>[
        const CognitiveMapPoint(
          noteId: 'n1',
          x: 0.2,
          y: 0.3,
          themeId: 'theme-1',
          monthKey: '2026-12',
          tags: <String>['工作/架构'],
        ),
      ],
      themes: <CognitiveMapTheme>[
        const CognitiveMapTheme(
          id: 'theme-1',
          title: '架构设计',
          keywords: <String>['MCP', '架构'],
          x: 0.2,
          y: 0.3,
          representativeNoteIds: <String>['n1'],
        ),
      ],
    );

    final lenses = <InsightLens>[
      const InsightLens(
        id: 'default',
        name: '深度挖掘',
        description: '挖掘隐藏模式与关键转折',
        prompt: '请从证据出发提炼深层模式。',
        icon: InsightLensIcon.pattern,
        builtIn: true,
      ),
      const InsightLens(
        id: 'inversion',
        name: '逆向思考',
        description: '从反面推演风险与盲点',
        prompt: '请列出最可能导致失败的假设。',
        icon: InsightLensIcon.inversion,
        builtIn: true,
      ),
    ];

    noteDs = _FakeNoteDataSource(notes);
    final mapDs = _FakeCognitiveMapDataSource(mapData, notes);
    insightDs = _FakeInsightDataSource(lenses, notes);

    McpPrivacyFilter filterProvider() => McpPrivacyFilter(config);

    registry = McpToolRegistry(
      noteHandlers: McpNoteHandlers(
        dataSource: noteDs,
        privacyFilterProvider: filterProvider,
      ),
      cognitiveMapHandler: McpCognitiveMapHandler(
        dataSource: mapDs,
        privacyFilterProvider: filterProvider,
      ),
      insightHandler: McpInsightHandler(
        dataSource: insightDs,
        privacyFilterProvider: filterProvider,
      ),
      configProvider: () => config,
      auditLog: auditLog,
    );

    server = McpServerService(
      registry: registry,
      configProvider: () => config,
      tokenProvider: () => testToken,
      isAppLockedProvider: () => isLocked,
    );
    await server.start(portOverride: 0);

    baseUri = Uri.parse('http://127.0.0.1:${server.boundPort}');
    client = HttpClient();
  });

  tearDown(() async {
    client.close(force: true);
    await server.stop();
  });

  Future<Map<String, dynamic>> postMcp(
    Map<String, dynamic> payload, {
    String? token = testToken,
    String? origin,
  }) async {
    final headers = <String, String>{};
    if (token != null) {
      headers['Authorization'] = 'Bearer $token';
    }
    if (origin != null) {
      headers['Origin'] = origin;
    }
    final res = await _sendRequest(
      client,
      method: 'POST',
      uri: baseUri.resolve('/mcp'),
      headers: headers,
      body: jsonEncode(payload),
    );
    expect(res.statusCode, HttpStatus.ok);
    return jsonDecode(res.body) as Map<String, dynamic>;
  }

  test('GET /health works without token and does not leak notes', () async {
    final res = await _sendRequest(
      client,
      method: 'GET',
      uri: baseUri.resolve('/health'),
    );
    expect(res.statusCode, HttpStatus.ok);
    final json = jsonDecode(res.body) as Map<String, dynamic>;
    expect(json['status'], 'ok');
    expect(json['locked'], false);
    expect(json['version'], '1.2.0');
  });

  test('rejects missing/wrong token with 401 and malicious origin with 403',
      () async {
    final noToken = await _sendRequest(
      client,
      method: 'POST',
      uri: baseUri.resolve('/mcp'),
      body: jsonEncode(<String, dynamic>{
        'jsonrpc': '2.0',
        'id': 1,
        'method': 'ping',
      }),
    );
    expect(noToken.statusCode, HttpStatus.unauthorized);

    final wrongToken = await _sendRequest(
      client,
      method: 'POST',
      uri: baseUri.resolve('/mcp'),
      headers: const <String, String>{'Authorization': 'Bearer wrong-token'},
      body: jsonEncode(<String, dynamic>{
        'jsonrpc': '2.0',
        'id': 1,
        'method': 'ping',
      }),
    );
    expect(wrongToken.statusCode, HttpStatus.unauthorized);

    final evilOrigin = await _sendRequest(
      client,
      method: 'POST',
      uri: baseUri.resolve('/mcp'),
      headers: const <String, String>{
        'Authorization': 'Bearer $testToken',
        'Origin': 'https://evil.example',
      },
      body: jsonEncode(<String, dynamic>{
        'jsonrpc': '2.0',
        'id': 1,
        'method': 'ping',
      }),
    );
    expect(evilOrigin.statusCode, HttpStatus.forbidden);

    final spoofedLocalhost = await _sendRequest(
      client,
      method: 'POST',
      uri: baseUri.resolve('/mcp'),
      headers: const <String, String>{
        'Authorization': 'Bearer $testToken',
        'Origin': 'http://localhost.evil.example',
      },
      body: jsonEncode(<String, dynamic>{
        'jsonrpc': '2.0',
        'id': 1,
        'method': 'ping',
      }),
    );
    expect(spoofedLocalhost.statusCode, HttpStatus.forbidden);
  });

  test('returns APP_LOCKED (-32001) when app is locked', () async {
    isLocked = true;
    final json = await postMcp(<String, dynamic>{
      'jsonrpc': '2.0',
      'id': 42,
      'method': 'ping',
    });
    expect(json['id'], 42);
    expect((json['error'] as Map)['code'], McpErrorCodes.appLocked);
  });

  test('initialize, notifications/initialized (202), and ping', () async {
    final initJson = await postMcp(
      <String, dynamic>{
        'jsonrpc': '2.0',
        'id': 1,
        'method': 'initialize',
        'params': const <String, dynamic>{},
      },
      origin: 'http://127.0.0.1:3000',
    );

    final result = initJson['result'] as Map<String, dynamic>;
    expect(result['protocolVersion'], mcpProtocolVersion);
    expect((result['serverInfo'] as Map)['name'], 'inkpaper');

    final notifyRes = await _sendRequest(
      client,
      method: 'POST',
      uri: baseUri.resolve('/mcp'),
      headers: const <String, String>{'Authorization': 'Bearer $testToken'},
      body: jsonEncode(<String, dynamic>{
        'jsonrpc': '2.0',
        'method': 'notifications/initialized',
      }),
    );
    expect(notifyRes.statusCode, HttpStatus.accepted);
    expect(notifyRes.body, isEmpty);

    final pingJson = await postMcp(<String, dynamic>{
      'jsonrpc': '2.0',
      'id': 2,
      'method': 'ping',
    });
    expect(pingJson['result'], isEmpty);
  });

  test('read-only mode exposes 12 tools and blocks create_note with -32002',
      () async {
    final listJson = await postMcp(<String, dynamic>{
      'jsonrpc': '2.0',
      'id': 3,
      'method': 'tools/list',
    });
    final tools = (listJson['result'] as Map)['tools'] as List;
    expect(tools.length, 12);

    final callJson = await postMcp(<String, dynamic>{
      'jsonrpc': '2.0',
      'id': 4,
      'method': 'tools/call',
      'params': <String, dynamic>{
        'name': 'create_note',
        'arguments': <String, dynamic>{'content': 'should fail'},
      },
    });
    expect((callJson['error'] as Map)['code'], McpErrorCodes.writeDisabled);
    expect(auditLog.entries, isNotEmpty);
    expect(auditLog.entries.first.success, false);
  });

  test('write mode exposes 18 tools and supports create, edit, save_insight',
      () async {
    config = config.copyWith(allowWrite: true);

    final listJson = await postMcp(<String, dynamic>{
      'jsonrpc': '2.0',
      'id': 10,
      'method': 'tools/list',
    });
    final tools = (listJson['result'] as Map)['tools'] as List;
    expect(tools.length, 18);

    final createJson = await postMcp(<String, dynamic>{
      'jsonrpc': '2.0',
      'id': 11,
      'method': 'tools/call',
      'params': <String, dynamic>{
        'name': 'create_note',
        'arguments': <String, dynamic>{
          'content': '新创建的 MCP 测试笔记',
          'tags': <String>['测试'],
        },
      },
    });
    final createResult = jsonDecode(
      (((createJson['result'] as Map)['content'] as List).first as Map)['text']
          as String,
    ) as Map<String, dynamic>;
    final createdId = createResult['id'] as String;
    expect(createdId, isNotEmpty);

    final editJson = await postMcp(<String, dynamic>{
      'jsonrpc': '2.0',
      'id': 12,
      'method': 'tools/call',
      'params': <String, dynamic>{
        'name': 'edit_note',
        'arguments': <String, dynamic>{
          'note_id': createdId,
          'old_text': '新创建的',
          'new_text': '已编辑的',
        },
      },
    });
    expect((editJson['result'] as Map)['isError'], false);
    final updatedNote = await noteDs.getNoteById(createdId);
    expect(updatedNote!.content, contains('已编辑的 MCP 测试笔记'));

    final saveJson = await postMcp(<String, dynamic>{
      'jsonrpc': '2.0',
      'id': 13,
      'method': 'tools/call',
      'params': <String, dynamic>{
        'name': 'save_insight_report',
        'arguments': <String, dynamic>{
          'lens_id': 'default',
          'title': '架构洞察',
          'content': '结论：架构清晰 [1]',
          'source_ids': <String>['n1'],
        },
      },
    });
    expect((saveJson['result'] as Map)['isError'], false);
    expect(insightDs.savedReports.length, 1);
    expect(auditLog.entries.length, 3);
    expect(auditLog.entries.first.toolName, 'save_insight_report');
    expect(auditLog.entries.first.success, true);
  });

  test('resources/list and resources/read work and enforce privacy filter',
      () async {
    final listJson = await postMcp(<String, dynamic>{
      'jsonrpc': '2.0',
      'id': 20,
      'method': 'resources/list',
    });
    final resources = (listJson['result'] as Map)['resources'] as List;
    expect(resources.length, 5);

    final overviewJson = await postMcp(<String, dynamic>{
      'jsonrpc': '2.0',
      'id': 21,
      'method': 'resources/read',
      'params': const <String, dynamic>{'uri': 'inkpaper://overview'},
    });
    final overviewText = (((overviewJson['result'] as Map)['contents'] as List)
        .first as Map)['text'] as String;
    final overviewData = jsonDecode(overviewText) as Map<String, dynamic>;
    expect(overviewData['total_notes'], 1);

    final mapJson = await postMcp(<String, dynamic>{
      'jsonrpc': '2.0',
      'id': 22,
      'method': 'resources/read',
      'params': const <String, dynamic>{'uri': 'inkpaper://cognitive-map'},
    });
    final mapText = (((mapJson['result'] as Map)['contents'] as List).first
        as Map)['text'] as String;
    final mapData = jsonDecode(mapText) as Map<String, dynamic>;
    expect(mapData['status'], 'ok');

    final noteJson = await postMcp(<String, dynamic>{
      'jsonrpc': '2.0',
      'id': 23,
      'method': 'resources/read',
      'params': const <String, dynamic>{'uri': 'inkpaper://note/n1'},
    });
    final noteText = (((noteJson['result'] as Map)['contents'] as List).first
        as Map)['text'] as String;
    expect(noteText, contains('InkPaper MCP 架构设计'));

    final restrictedJson = await postMcp(<String, dynamic>{
      'jsonrpc': '2.0',
      'id': 24,
      'method': 'resources/read',
      'params': const <String, dynamic>{'uri': 'inkpaper://note/n2'},
    });
    expect(
      (restrictedJson['error'] as Map)['code'],
      McpErrorCodes.noteRestricted,
    );
  });

  test(
      'prompts/list and prompts/get support insight_default and periodic_review',
      () async {
    final listJson = await postMcp(<String, dynamic>{
      'jsonrpc': '2.0',
      'id': 30,
      'method': 'prompts/list',
    });
    final prompts = (listJson['result'] as Map)['prompts'] as List;
    final names = prompts.map((p) => (p as Map)['name']).toList();
    expect(
      names,
      containsAll(<String>[
        'insight_default',
        'insight_inversion',
        'periodic_review',
        'split_note_cards',
        'annual_letter',
      ]),
    );

    final insightPrompt = await postMcp(<String, dynamic>{
      'jsonrpc': '2.0',
      'id': 31,
      'method': 'prompts/get',
      'params': const <String, dynamic>{
        'name': 'insight_default',
        'arguments': <String, dynamic>{'tags': '工作'},
      },
    });
    final insightMessages =
        (insightPrompt['result'] as Map)['messages'] as List;
    final insightText =
        ((insightMessages.first as Map)['content'] as Map)['text'] as String;
    expect(insightText, contains('InkPaper MCP 架构设计'));

    final reviewPrompt = await postMcp(<String, dynamic>{
      'jsonrpc': '2.0',
      'id': 32,
      'method': 'prompts/get',
      'params': const <String, dynamic>{
        'name': 'periodic_review',
        'arguments': <String, dynamic>{
          'date_from': '2026-12-01',
          'date_to': '2026-12-31',
          'exclude_weread': true,
        },
      },
    });
    final reviewMessages = (reviewPrompt['result'] as Map)['messages'] as List;
    final reviewText =
        ((reviewMessages.first as Map)['content'] as Map)['text'] as String;
    expect(reviewText, contains('周期复盘'));
    expect(reviewText, contains('InkPaper MCP 架构设计'));

    final annualPrompt = await postMcp(<String, dynamic>{
      'jsonrpc': '2.0',
      'id': 33,
      'method': 'prompts/get',
      'params': const <String, dynamic>{
        'name': 'annual_letter',
        'arguments': <String, dynamic>{
          'year': 2026,
          'exclude_weread': true,
        },
      },
    });
    final annualMessages = (annualPrompt['result'] as Map)['messages'] as List;
    final annualText =
        ((annualMessages.first as Map)['content'] as Map)['text'] as String;
    expect(annualText, contains('2026 年的笔记'));
    expect(annualText, contains('年终来信'));
    expect(annualText, contains('InkPaper MCP 架构设计'));
  });

  test('rejects request body exceeding maxRequestBodyBytes with 413', () async {
    expect(McpServerService.maxRequestBodyBytes, 2 * 1024 * 1024);

    final smallLimitServer = McpServerService(
      registry: registry,
      configProvider: () => config,
      tokenProvider: () => testToken,
      isAppLockedProvider: () => isLocked,
      maxRequestBodyBytes: 128,
    );
    await smallLimitServer.start(portOverride: 0);
    addTearDown(smallLimitServer.stop);

    final smallUri =
        Uri.parse('http://127.0.0.1:${smallLimitServer.boundPort}');
    final oversizedBody = jsonEncode(<String, dynamic>{
      'jsonrpc': '2.0',
      'id': 99,
      'method': 'ping',
      'params': <String, dynamic>{'padding': 'x' * 256},
    });
    expect(utf8.encode(oversizedBody).length, greaterThan(128));

    final res = await _sendRequest(
      client,
      method: 'POST',
      uri: smallUri.resolve('/mcp'),
      headers: const <String, String>{'Authorization': 'Bearer $testToken'},
      body: oversizedBody,
    );
    expect(res.statusCode, HttpStatus.requestEntityTooLarge);
    expect(res.body, contains('Payload Too Large'));
  });

  test('DELETE /mcp returns 204 with valid token and 401 without token',
      () async {
    final unauthRes = await _sendRequest(
      client,
      method: 'DELETE',
      uri: baseUri.resolve('/mcp'),
    );
    expect(unauthRes.statusCode, HttpStatus.unauthorized);

    final okRes = await _sendRequest(
      client,
      method: 'DELETE',
      uri: baseUri.resolve('/mcp'),
      headers: const <String, String>{'Authorization': 'Bearer $testToken'},
    );
    expect(okRes.statusCode, HttpStatus.noContent);
    expect(okRes.body, isEmpty);
  });

  test('notifications/cancelled returns 202 without error', () async {
    final res = await _sendRequest(
      client,
      method: 'POST',
      uri: baseUri.resolve('/mcp'),
      headers: const <String, String>{'Authorization': 'Bearer $testToken'},
      body: jsonEncode(<String, dynamic>{
        'jsonrpc': '2.0',
        'method': 'notifications/cancelled',
        'params': const <String, dynamic>{'requestId': 1, 'reason': 'timeout'},
      }),
    );
    expect(res.statusCode, HttpStatus.accepted);
    expect(res.body, isEmpty);
  });

  test('stdio bridge forwards initialize and ping over HTTP', () async {
    final Process process;
    try {
      process = await Process.start(
        'dart',
        <String>[
          'run',
          'tool/inkpaper_mcp_bridge.dart',
          '--url',
          'http://127.0.0.1:${server.boundPort}/mcp',
          '--token',
          testToken,
        ],
        runInShell: Platform.isWindows,
      );
    } on ProcessException catch (e) {
      markTestSkipped('dart executable not available in test environment: $e');
      return;
    }

    final stdoutLinesFuture = process.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .where((line) => line.trim().isNotEmpty)
        .toList();
    final stderrFuture = process.stderr.transform(utf8.decoder).join();

    process.stdin.writeln(
      jsonEncode(<String, dynamic>{
        'jsonrpc': '2.0',
        'id': 1,
        'method': 'initialize',
        'params': const <String, dynamic>{},
      }),
    );
    process.stdin.writeln(
      jsonEncode(<String, dynamic>{
        'jsonrpc': '2.0',
        'id': 2,
        'method': 'ping',
      }),
    );
    await process.stdin.close();

    final exitCode =
        await process.exitCode.timeout(const Duration(seconds: 30));
    final stdoutLines =
        await stdoutLinesFuture.timeout(const Duration(seconds: 30));
    final stderrText = await stderrFuture.timeout(const Duration(seconds: 30));

    expect(exitCode, 0, reason: 'Bridge stderr: $stderrText');
    expect(stdoutLines.length, 2, reason: 'Bridge stdout: $stdoutLines');

    final initResponse = jsonDecode(stdoutLines[0]) as Map<String, dynamic>;
    expect(initResponse['jsonrpc'], '2.0');
    expect(initResponse['id'], 1);
    expect(initResponse['error'], isNull);
    final initResult = initResponse['result'] as Map<String, dynamic>;
    expect(initResult['protocolVersion'], mcpProtocolVersion);
    expect((initResult['serverInfo'] as Map)['name'], 'inkpaper');

    final pingResponse = jsonDecode(stdoutLines[1]) as Map<String, dynamic>;
    expect(pingResponse['jsonrpc'], '2.0');
    expect(pingResponse['id'], 2);
    expect(pingResponse['error'], isNull);
    expect(pingResponse['result'], isEmpty);
  });
}
