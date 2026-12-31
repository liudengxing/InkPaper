import 'dart:convert';

import 'package:inkpaper/models/mcp_config.dart';
import 'package:inkpaper/services/mcp/mcp_audit_log.dart';
import 'package:inkpaper/services/mcp/mcp_cognitive_map_handler.dart';
import 'package:inkpaper/services/mcp/mcp_insight_handler.dart';
import 'package:inkpaper/services/mcp/mcp_note_handlers.dart';
import 'package:inkpaper/services/mcp/mcp_protocol.dart';

/// MCP 工具、资源与提示词注册中心及 JSON-RPC 2.0 请求分发器。
class McpToolRegistry {
  McpToolRegistry({
    required this.noteHandlers,
    required this.cognitiveMapHandler,
    required this.insightHandler,
    required this.configProvider,
    required this.auditLog,
    this.serverVersion = '1.2.0',
  });

  final McpNoteHandlers noteHandlers;
  final McpCognitiveMapHandler cognitiveMapHandler;
  final McpInsightHandler insightHandler;
  final McpConfig Function() configProvider;
  final McpAuditLog auditLog;
  final String serverVersion;

  static const String _writeDisabledMessage = 'MCP 当前为只读模式，请在「实验室 → MCP」开启写权限';

  static final List<McpToolDefinition> _tools = <McpToolDefinition>[
    // ---- 只读工具（12 个）----
    const McpToolDefinition(
      name: 'search_notes',
      description: '多条件检索笔记并返回精简摘要与分页游标（支持关键词、标签、日期、待办与置顶筛选）。',
      annotations: McpToolAnnotations(
        readOnlyHint: true,
        idempotentHint: true,
      ),
      inputSchema: <String, dynamic>{
        'type': 'object',
        'properties': <String, dynamic>{
          'query': <String, dynamic>{
            'type': 'string',
            'description': '搜索关键词（支持中文分词）',
          },
          'tags': <String, dynamic>{
            'type': 'array',
            'items': <String, dynamic>{'type': 'string'},
            'description': '按标签过滤，支持层级前缀如 工作/项目A',
          },
          'date_from': <String, dynamic>{
            'type': 'string',
            'description': 'ISO-8601 起始日期，如 2026-01-01',
          },
          'date_to': <String, dynamic>{
            'type': 'string',
            'description': 'ISO-8601 结束日期',
          },
          'has_todo': <String, dynamic>{
            'type': 'boolean',
            'description': '仅返回包含待办事项的笔记',
          },
          'only_pinned': <String, dynamic>{
            'type': 'boolean',
            'description': '仅返回置顶笔记',
          },
          'include_archived': <String, dynamic>{
            'type': 'boolean',
            'default': false,
          },
          'exclude_weread': <String, dynamic>{
            'type': 'boolean',
            'default': false,
            'description': '排除微信读书同步笔记',
          },
          'limit': <String, dynamic>{
            'type': 'integer',
            'default': 20,
            'minimum': 1,
            'maximum': 50,
          },
          'cursor': <String, dynamic>{
            'type': 'string',
            'description': '分页游标',
          },
        },
      },
    ),
    const McpToolDefinition(
      name: 'get_notes',
      description: '批量拉取 1–10 条完整笔记正文、标签、关联关系与离线语音转写文本。',
      annotations: McpToolAnnotations(
        readOnlyHint: true,
        idempotentHint: true,
      ),
      inputSchema: <String, dynamic>{
        'type': 'object',
        'required': <String>['ids'],
        'properties': <String, dynamic>{
          'ids': <String, dynamic>{
            'type': 'array',
            'items': <String, dynamic>{'type': 'string'},
            'minItems': 1,
            'maxItems': 10,
            'description': '笔记 ID 列表（1 到 10 条）',
          },
          'include_relations': <String, dynamic>{
            'type': 'boolean',
            'default': true,
          },
          'include_recording_transcript': <String, dynamic>{
            'type': 'boolean',
            'default': true,
          },
        },
      },
    ),
    const McpToolDefinition(
      name: 'get_active_context',
      description: '读取桌面端当前激活标签页正在查看或编辑的笔记与筛选上下文。',
      annotations: McpToolAnnotations(
        readOnlyHint: true,
        idempotentHint: true,
      ),
      inputSchema: <String, dynamic>{
        'type': 'object',
        'properties': <String, dynamic>{},
      },
    ),
    const McpToolDefinition(
      name: 'find_related_notes',
      description: '沿显式双链、共现标签与词项重叠查找相关笔记，并附带关联理由。',
      annotations: McpToolAnnotations(
        readOnlyHint: true,
        idempotentHint: true,
      ),
      inputSchema: <String, dynamic>{
        'type': 'object',
        'properties': <String, dynamic>{
          'note_id': <String, dynamic>{
            'type': 'string',
            'description': '源笔记 ID（与 text 二选一）',
          },
          'text': <String, dynamic>{
            'type': 'string',
            'description': '任意文本片段或问题（与 note_id 二选一）',
          },
          'limit': <String, dynamic>{
            'type': 'integer',
            'default': 10,
            'minimum': 1,
            'maximum': 20,
          },
        },
      },
    ),
    const McpToolDefinition(
      name: 'get_knowledge_overview',
      description: '获取知识库全局统计概览：笔记总数、归档数、层级标签树、待办数与近期活跃度。',
      annotations: McpToolAnnotations(
        readOnlyHint: true,
        idempotentHint: true,
      ),
      inputSchema: <String, dynamic>{
        'type': 'object',
        'properties': <String, dynamic>{},
      },
    ),
    const McpToolDefinition(
      name: 'list_todos',
      description: '列出笔记中的 Markdown 待办事项，支持按状态、标签与日期筛选。',
      annotations: McpToolAnnotations(
        readOnlyHint: true,
        idempotentHint: true,
      ),
      inputSchema: <String, dynamic>{
        'type': 'object',
        'properties': <String, dynamic>{
          'status': <String, dynamic>{
            'type': 'string',
            'enum': <String>['open', 'done', 'all'],
            'default': 'open',
          },
          'tag': <String, dynamic>{
            'type': 'string',
            'description': '按标签筛选',
          },
          'date_from': <String, dynamic>{
            'type': 'string',
            'description': 'ISO-8601 起始日期',
          },
          'limit': <String, dynamic>{
            'type': 'integer',
            'default': 30,
            'minimum': 1,
            'maximum': 100,
          },
        },
      },
    ),
    const McpToolDefinition(
      name: 'get_cognitive_map',
      description: '获取认知地图全局主题星图摘要、月度分布与主题邻接拓扑关系。',
      annotations: McpToolAnnotations(
        readOnlyHint: true,
        idempotentHint: true,
      ),
      inputSchema: <String, dynamic>{
        'type': 'object',
        'properties': <String, dynamic>{
          'month_from': <String, dynamic>{
            'type': 'string',
            'description': '按月筛选起始 yyyy-MM',
          },
          'month_to': <String, dynamic>{
            'type': 'string',
            'description': '按月筛选结束 yyyy-MM',
          },
          'tag': <String, dynamic>{
            'type': 'string',
            'description': '按标签过滤地图点',
          },
          'rebuild_if_missing': <String, dynamic>{
            'type': 'boolean',
            'default': true,
            'description': '无快照时是否触发一次本地建图',
          },
        },
      },
    ),
    const McpToolDefinition(
      name: 'get_cognitive_theme_notes',
      description: '钻取认知地图中的某个具体主题（或 __ungrouped__ 孤立笔记池）下的笔记摘要。',
      annotations: McpToolAnnotations(
        readOnlyHint: true,
        idempotentHint: true,
      ),
      inputSchema: <String, dynamic>{
        'type': 'object',
        'required': <String>['theme_id'],
        'properties': <String, dynamic>{
          'theme_id': <String, dynamic>{
            'type': 'string',
            'description': '主题 ID，未归组孤立笔记池使用 __ungrouped__',
          },
          'month': <String, dynamic>{
            'type': 'string',
            'description': '可选按月筛选 yyyy-MM',
          },
          'limit': <String, dynamic>{
            'type': 'integer',
            'default': 25,
            'minimum': 1,
            'maximum': 50,
          },
          'cursor': <String, dynamic>{
            'type': 'string',
            'description': '分页游标',
          },
        },
      },
    ),
    const McpToolDefinition(
      name: 'list_insight_lenses',
      description: '列出当前全部可用的洞察视角（内置六视角与用户自定义视角）。',
      annotations: McpToolAnnotations(
        readOnlyHint: true,
        idempotentHint: true,
      ),
      inputSchema: <String, dynamic>{
        'type': 'object',
        'properties': <String, dynamic>{},
      },
    ),
    const McpToolDefinition(
      name: 'prepare_insight_context',
      description: '按选定视角与语料范围打包编号笔记、系统证据规则与视角方法论提示词。',
      annotations: McpToolAnnotations(
        readOnlyHint: true,
        idempotentHint: true,
      ),
      inputSchema: <String, dynamic>{
        'type': 'object',
        'required': <String>['lens_id'],
        'properties': <String, dynamic>{
          'lens_id': <String, dynamic>{
            'type': 'string',
            'description':
                '视角 ID，如 default / values / inversion / second_order / cbt / mbti 或自定义 ID',
          },
          'scope': <String, dynamic>{
            'type': 'object',
            'description': '语料筛选范围（可选）',
            'properties': <String, dynamic>{
              'tags': <String, dynamic>{
                'type': 'array',
                'items': <String, dynamic>{'type': 'string'},
              },
              'theme_id': <String, dynamic>{'type': 'string'},
              'note_ids': <String, dynamic>{
                'type': 'array',
                'items': <String, dynamic>{'type': 'string'},
              },
              'date_from': <String, dynamic>{'type': 'string'},
              'date_to': <String, dynamic>{'type': 'string'},
              'exclude_weread': <String, dynamic>{
                'type': 'boolean',
                'default': true,
              },
            },
          },
          'max_notes': <String, dynamic>{
            'type': 'integer',
            'default': 60,
            'minimum': 1,
            'maximum': 150,
          },
          'max_chars_per_note': <String, dynamic>{
            'type': 'integer',
            'default': 500,
            'minimum': 100,
            'maximum': 2000,
          },
        },
      },
    ),
    const McpToolDefinition(
      name: 'list_insight_history',
      description: '读取历史洞察报告列表，可按视角筛选并可选返回完整正文。',
      annotations: McpToolAnnotations(
        readOnlyHint: true,
        idempotentHint: true,
      ),
      inputSchema: <String, dynamic>{
        'type': 'object',
        'properties': <String, dynamic>{
          'lens_id': <String, dynamic>{'type': 'string'},
          'limit': <String, dynamic>{
            'type': 'integer',
            'default': 10,
            'minimum': 1,
            'maximum': 30,
          },
          'include_content': <String, dynamic>{
            'type': 'boolean',
            'default': false,
          },
        },
      },
    ),
    const McpToolDefinition(
      name: 'get_note_image',
      description: '读取指定笔记的图片附件并返回标准 MCP 图片内容块。',
      annotations: McpToolAnnotations(
        readOnlyHint: true,
        idempotentHint: true,
      ),
      inputSchema: <String, dynamic>{
        'type': 'object',
        'required': <String>['note_id'],
        'properties': <String, dynamic>{
          'note_id': <String, dynamic>{
            'type': 'string',
            'description': '笔记 ID',
          },
          'attachment_index': <String, dynamic>{
            'type': 'integer',
            'default': 0,
            'minimum': 0,
            'description': '图片附件序号（从 0 开始）',
          },
        },
      },
    ),

    // ---- 写入工具（6 个）----
    const McpToolDefinition(
      name: 'create_note',
      description: '创建一条新笔记（自动补全缺失的 #标签）。',
      requiresWrite: true,
      inputSchema: <String, dynamic>{
        'type': 'object',
        'required': <String>['content'],
        'properties': <String, dynamic>{
          'content': <String, dynamic>{
            'type': 'string',
            'description': '笔记 Markdown 正文',
          },
          'tags': <String, dynamic>{
            'type': 'array',
            'items': <String, dynamic>{'type': 'string'},
          },
          'is_pinned': <String, dynamic>{
            'type': 'boolean',
            'default': false,
          },
          'reminder_time': <String, dynamic>{
            'type': 'string',
            'description': '可选提醒时间（ISO-8601）',
          },
          'related_note_ids': <String, dynamic>{
            'type': 'array',
            'items': <String, dynamic>{'type': 'string'},
          },
        },
      },
    ),
    const McpToolDefinition(
      name: 'append_to_note',
      description: '向指定笔记末尾追加内容（修改前自动保存历史快照）。',
      requiresWrite: true,
      inputSchema: <String, dynamic>{
        'type': 'object',
        'required': <String>['note_id', 'content'],
        'properties': <String, dynamic>{
          'note_id': <String, dynamic>{'type': 'string'},
          'content': <String, dynamic>{'type': 'string'},
          'separator': <String, dynamic>{
            'type': 'string',
            'default': '\n\n',
          },
        },
      },
    ),
    const McpToolDefinition(
      name: 'edit_note',
      description: '对指定笔记执行精确局部替换（未命中或多处命中时拒绝覆盖并报错）。',
      requiresWrite: true,
      inputSchema: <String, dynamic>{
        'type': 'object',
        'required': <String>['note_id', 'old_text', 'new_text'],
        'properties': <String, dynamic>{
          'note_id': <String, dynamic>{'type': 'string'},
          'old_text': <String, dynamic>{'type': 'string'},
          'new_text': <String, dynamic>{'type': 'string'},
          'replace_all': <String, dynamic>{
            'type': 'boolean',
            'default': false,
          },
        },
      },
    ),
    const McpToolDefinition(
      name: 'toggle_todo',
      description: '按行号或待办文本切换指定笔记中 Markdown 待办事项的完成状态。',
      requiresWrite: true,
      annotations: McpToolAnnotations(
        idempotentHint: true,
      ),
      inputSchema: <String, dynamic>{
        'type': 'object',
        'required': <String>['note_id'],
        'properties': <String, dynamic>{
          'note_id': <String, dynamic>{'type': 'string'},
          'line_index': <String, dynamic>{'type': 'integer'},
          'todo_text': <String, dynamic>{'type': 'string'},
          'completed': <String, dynamic>{'type': 'boolean'},
        },
      },
    ),
    const McpToolDefinition(
      name: 'save_insight_report',
      description: '将外部 AI 生成的洞察报告保存回小纸的「洞察历史」，保留 source_ids 角标跳转。',
      requiresWrite: true,
      inputSchema: <String, dynamic>{
        'type': 'object',
        'required': <String>['lens_id', 'content'],
        'properties': <String, dynamic>{
          'lens_id': <String, dynamic>{'type': 'string'},
          'lens_name': <String, dynamic>{'type': 'string'},
          'scope_label': <String, dynamic>{'type': 'string'},
          'title': <String, dynamic>{'type': 'string'},
          'summary': <String, dynamic>{'type': 'string'},
          'reasoning': <String, dynamic>{'type': 'string'},
          'content': <String, dynamic>{'type': 'string'},
          'source_ids': <String, dynamic>{
            'type': 'array',
            'items': <String, dynamic>{'type': 'string'},
          },
          'note_count': <String, dynamic>{'type': 'integer'},
        },
      },
    ),
    const McpToolDefinition(
      name: 'link_notes',
      description: '在两条笔记之间建立双向关联。',
      requiresWrite: true,
      annotations: McpToolAnnotations(
        idempotentHint: true,
      ),
      inputSchema: <String, dynamic>{
        'type': 'object',
        'required': <String>['from_note_id', 'to_note_id'],
        'properties': <String, dynamic>{
          'from_note_id': <String, dynamic>{
            'type': 'string',
            'description': '源笔记 ID',
          },
          'to_note_id': <String, dynamic>{
            'type': 'string',
            'description': '目标笔记 ID',
          },
        },
      },
    ),
  ];

  static final Map<String, McpToolDefinition> _toolsByName =
      <String, McpToolDefinition>{
    for (final tool in _tools) tool.name: tool,
  };

  static const List<McpResourceDefinition> _resources = <McpResourceDefinition>[
    McpResourceDefinition(
      uri: 'inkpaper://overview',
      name: '知识库概览',
      description: '笔记总数、归档数、层级标签树与未完成待办数',
      mimeType: 'application/json',
    ),
    McpResourceDefinition(
      uri: 'inkpaper://notes/recent',
      name: '近期笔记摘要',
      description: '最近 20 条笔记的 Markdown 摘要流',
      mimeType: 'text/markdown',
    ),
    McpResourceDefinition(
      uri: 'inkpaper://todos/open',
      name: '未完成待办',
      description: '当前所有未完成待办清单（Markdown）',
      mimeType: 'text/markdown',
    ),
    McpResourceDefinition(
      uri: 'inkpaper://cognitive-map',
      name: '认知地图快照',
      description: '认知地图全局主题星图快照与拓扑邻居关系',
      mimeType: 'application/json',
    ),
    McpResourceDefinition(
      uri: 'inkpaper://note/{id}',
      name: '单条笔记正文',
      description: '按 ID 读取单条笔记完整 Markdown 正文与元信息（受隐私过滤保护）',
      mimeType: 'text/markdown',
    ),
  ];

  /// 分发 JSON-RPC 2.0 请求。Notification 返回 `null`。
  Future<McpJsonRpcResponse?> handleRequest(McpJsonRpcRequest request) async {
    if (request.isNotification || request.method.startsWith('notifications/')) {
      return null;
    }

    try {
      switch (request.method) {
        case 'initialize':
          return McpJsonRpcResponse.success(
            request.id,
            <String, dynamic>{
              'protocolVersion': mcpProtocolVersion,
              'capabilities': <String, dynamic>{
                'tools': <String, dynamic>{},
                'resources': <String, dynamic>{},
                'prompts': <String, dynamic>{},
              },
              'serverInfo': <String, dynamic>{
                'name': 'inkpaper',
                'version': serverVersion,
              },
            },
          );

        case 'ping':
          return McpJsonRpcResponse.success(
            request.id,
            const <String, dynamic>{},
          );

        case 'tools/list':
          return McpJsonRpcResponse.success(
            request.id,
            _handleToolsList(),
          );

        case 'tools/call':
          return McpJsonRpcResponse.success(
            request.id,
            await _handleToolsCall(request.params),
          );

        case 'resources/list':
          return McpJsonRpcResponse.success(
            request.id,
            _handleResourcesList(),
          );

        case 'resources/read':
          return McpJsonRpcResponse.success(
            request.id,
            await _handleResourcesRead(request.params),
          );

        case 'prompts/list':
          return McpJsonRpcResponse.success(
            request.id,
            await _handlePromptsList(),
          );

        case 'prompts/get':
          return McpJsonRpcResponse.success(
            request.id,
            await _handlePromptsGet(request.params),
          );

        default:
          return McpJsonRpcResponse.error(
            request.id,
            McpErrorCodes.methodNotFound,
            'Method not found: ${request.method}',
          );
      }
    } on McpException catch (error) {
      return McpJsonRpcResponse.error(
        request.id,
        error.code,
        error.message,
        data: error.data,
      );
    } on Object catch (error) {
      return McpJsonRpcResponse.error(
        request.id,
        McpErrorCodes.internalError,
        'Internal error: $error',
      );
    }
  }

  Map<String, dynamic> _handleToolsList() {
    final allowWrite = configProvider().allowWrite;
    final visibleTools = allowWrite
        ? _tools
        : _tools.where((tool) => !tool.requiresWrite).toList(growable: false);
    return <String, dynamic>{
      'tools':
          visibleTools.map((tool) => tool.toJson()).toList(growable: false),
    };
  }

  Future<Map<String, dynamic>> _handleToolsCall(
    Map<String, dynamic> params,
  ) async {
    final rawName = params['name'];
    if (rawName is! String || rawName.trim().isEmpty) {
      throw const McpException(
        code: McpErrorCodes.invalidParams,
        message: '缺少必填参数或参数为空: name',
      );
    }
    final toolName = rawName.trim();
    final tool = _toolsByName[toolName];
    if (tool == null) {
      throw McpException(
        code: McpErrorCodes.methodNotFound,
        message: '未知工具: $toolName',
      );
    }

    final rawArgs = params['arguments'];
    final Map<String, dynamic> args;
    if (rawArgs == null) {
      args = const <String, dynamic>{};
    } else if (rawArgs is Map) {
      args = Map<String, dynamic>.from(rawArgs);
    } else {
      throw const McpException(
        code: McpErrorCodes.invalidParams,
        message: 'arguments 参数必须是对象',
      );
    }

    final summary = _summarizeArgs(args);
    final argNoteIds = _extractNoteIdsFromArgs(args);
    final stopwatch = Stopwatch()..start();

    if (tool.requiresWrite && !configProvider().allowWrite) {
      stopwatch.stop();
      auditLog.record(
        method: 'tools/call',
        toolName: toolName,
        summary: summary,
        affectedNoteIds: argNoteIds,
        durationMs: stopwatch.elapsedMilliseconds,
        success: false,
        errorMessage: _writeDisabledMessage,
      );
      throw const McpException(
        code: McpErrorCodes.writeDisabled,
        message: _writeDisabledMessage,
      );
    }

    try {
      final result = await _dispatchTool(toolName, args);
      stopwatch.stop();
      final affectedNoteIds = <String>{
        ...argNoteIds,
        ..._extractNoteIdsFromResult(result),
      }.toList(growable: false);
      final errorMessage = result.isError ? _firstText(result) : null;

      auditLog.record(
        method: 'tools/call',
        toolName: toolName,
        summary: summary,
        affectedNoteIds: affectedNoteIds,
        durationMs: stopwatch.elapsedMilliseconds,
        success: !result.isError,
        errorMessage: errorMessage,
      );
      return result.toJson();
    } on McpException catch (error) {
      stopwatch.stop();
      auditLog.record(
        method: 'tools/call',
        toolName: toolName,
        summary: summary,
        affectedNoteIds: argNoteIds,
        durationMs: stopwatch.elapsedMilliseconds,
        success: false,
        errorMessage: error.message,
      );
      rethrow;
    } on Object catch (error) {
      stopwatch.stop();
      auditLog.record(
        method: 'tools/call',
        toolName: toolName,
        summary: summary,
        affectedNoteIds: argNoteIds,
        durationMs: stopwatch.elapsedMilliseconds,
        success: false,
        errorMessage: error.toString(),
      );
      rethrow;
    }
  }

  Future<McpToolResult> _dispatchTool(
    String toolName,
    Map<String, dynamic> args,
  ) {
    switch (toolName) {
      case 'search_notes':
        return noteHandlers.searchNotes(args);
      case 'get_notes':
        return noteHandlers.getNotes(args);
      case 'get_active_context':
        return noteHandlers.getActiveContext(args);
      case 'find_related_notes':
        return noteHandlers.findRelatedNotes(args);
      case 'get_knowledge_overview':
        return noteHandlers.getKnowledgeOverview(args);
      case 'list_todos':
        return noteHandlers.listTodos(args);
      case 'get_cognitive_map':
        return cognitiveMapHandler.getCognitiveMap(args);
      case 'get_cognitive_theme_notes':
        return cognitiveMapHandler.getCognitiveThemeNotes(args);
      case 'list_insight_lenses':
        return insightHandler.listInsightLenses(args);
      case 'prepare_insight_context':
        return insightHandler.prepareInsightContext(args);
      case 'list_insight_history':
        return insightHandler.listInsightHistory(args);
      case 'get_note_image':
        return noteHandlers.getNoteImage(args);
      case 'create_note':
        return noteHandlers.createNote(args);
      case 'append_to_note':
        return noteHandlers.appendToNote(args);
      case 'edit_note':
        return noteHandlers.editNote(args);
      case 'toggle_todo':
        return noteHandlers.toggleTodo(args);
      case 'save_insight_report':
        return insightHandler.saveInsightReport(args);
      case 'link_notes':
        return noteHandlers.linkNotes(args);
      default:
        throw McpException(
          code: McpErrorCodes.methodNotFound,
          message: '未知工具: $toolName',
        );
    }
  }

  Map<String, dynamic> _handleResourcesList() => <String, dynamic>{
        'resources': _resources
            .map((resource) => resource.toJson())
            .toList(growable: false),
      };

  Future<Map<String, dynamic>> _handleResourcesRead(
    Map<String, dynamic> params,
  ) async {
    final rawUri = params['uri'];
    if (rawUri is! String || rawUri.trim().isEmpty) {
      throw const McpException(
        code: McpErrorCodes.invalidParams,
        message: '缺少必填参数或参数为空: uri',
      );
    }
    final uri = rawUri.trim();

    if (uri == 'inkpaper://overview') {
      final result =
          await noteHandlers.getKnowledgeOverview(const <String, dynamic>{});
      return _buildResourceContent(
        uri: uri,
        mimeType: 'application/json',
        text: _firstText(result),
      );
    }

    if (uri == 'inkpaper://notes/recent') {
      final result =
          await noteHandlers.searchNotes(const <String, dynamic>{'limit': 20});
      final decoded = _decodeJsonMap(_firstText(result));
      final items = (decoded['items'] as List?) ?? const <dynamic>[];
      final buffer = StringBuffer('# 近期笔记（${items.length} 条）\n');
      for (final rawItem in items) {
        if (rawItem is! Map) {
          continue;
        }
        final id = rawItem['id'] ?? '';
        final createdAt = rawItem['created_at'] ?? '';
        final tags = (rawItem['tags'] as List?)?.join(', ') ?? '';
        final snippet = rawItem['snippet'] ?? '';
        buffer
          ..writeln()
          ..writeln('## $id ($createdAt)')
          ..writeln(tags.isEmpty ? snippet : '标签: $tags\n\n$snippet');
      }
      return _buildResourceContent(
        uri: uri,
        mimeType: 'text/markdown',
        text: buffer.toString().trimRight(),
      );
    }

    if (uri == 'inkpaper://todos/open') {
      final result = await noteHandlers.listTodos(
        const <String, dynamic>{'status': 'open', 'limit': 100},
      );
      final decoded = _decodeJsonMap(_firstText(result));
      final items = (decoded['items'] as List?) ?? const <dynamic>[];
      final buffer = StringBuffer('# 未完成待办（${items.length} 项）\n');
      for (final rawItem in items) {
        if (rawItem is! Map) {
          continue;
        }
        final text = rawItem['text'] ?? '';
        final noteId = rawItem['note_id'] ?? '';
        buffer.writeln('- [ ] $text  _(note: $noteId)_');
      }
      return _buildResourceContent(
        uri: uri,
        mimeType: 'text/markdown',
        text: buffer.toString().trimRight(),
      );
    }

    if (uri == 'inkpaper://cognitive-map') {
      final result =
          await cognitiveMapHandler.getCognitiveMap(const <String, dynamic>{});
      return _buildResourceContent(
        uri: uri,
        mimeType: 'application/json',
        text: _firstText(result),
      );
    }

    const notePrefix = 'inkpaper://note/';
    if (uri.startsWith(notePrefix)) {
      final rawId = uri.substring(notePrefix.length);
      final noteId = Uri.decodeComponent(rawId).trim();
      if (noteId.isEmpty) {
        throw const McpException(
          code: McpErrorCodes.invalidParams,
          message: '笔记 URI 缺少有效的 ID',
        );
      }

      final result = await noteHandlers.getNotes(<String, dynamic>{
        'ids': <String>[noteId],
      });
      final decoded = _decodeJsonMap(_firstText(result));
      final restrictedIds =
          (decoded['restricted_ids'] as List?)?.cast<String>() ??
              const <String>[];
      if (restrictedIds.contains(noteId)) {
        throw McpException(
          code: McpErrorCodes.noteRestricted,
          message: '该笔记受隐私过滤保护: $noteId',
        );
      }
      final notes = (decoded['notes'] as List?) ?? const <dynamic>[];
      if (notes.isEmpty || notes.first is! Map) {
        throw McpException(
          code: McpErrorCodes.notFound,
          message: '未找到笔记: $noteId',
        );
      }
      final note = Map<String, dynamic>.from(notes.first as Map);
      final tags = (note['tags'] as List?)?.join(', ') ?? '';
      final content = note['content']?.toString() ?? '';
      final markdown = StringBuffer()
        ..writeln('# 笔记 ${note['id']}')
        ..writeln('- 创建时间: ${note['created_at'] ?? ''}')
        ..writeln('- 更新时间: ${note['updated_at'] ?? ''}')
        ..writeln('- 标签: ${tags.isEmpty ? '无' : tags}')
        ..writeln()
        ..writeln(content);

      return _buildResourceContent(
        uri: uri,
        mimeType: 'text/markdown',
        text: markdown.toString().trimRight(),
      );
    }

    throw McpException(
      code: McpErrorCodes.notFound,
      message: '未知资源 URI: $uri',
    );
  }

  Future<Map<String, dynamic>> _handlePromptsList() async {
    final lenses = await insightHandler.dataSource.listLenses();
    final prompts = <McpPromptDefinition>[
      for (final lens in lenses)
        McpPromptDefinition(
          name: 'insight_${lens.id}',
          description: '${lens.name}：${lens.description}',
          arguments: const <McpPromptArgument>[
            McpPromptArgument(
              name: 'tags',
              description: '可选标签过滤（逗号分隔）',
            ),
            McpPromptArgument(
              name: 'theme_id',
              description: '可选认知地图主题 ID',
            ),
            McpPromptArgument(
              name: 'date_from',
              description: '可选起始日期（ISO-8601）',
            ),
            McpPromptArgument(
              name: 'date_to',
              description: '可选结束日期（ISO-8601）',
            ),
          ],
        ),
      const McpPromptDefinition(
        name: 'periodic_review',
        description: '周期复盘 / 阶段回顾：基于指定时间范围的笔记生成结构化复盘',
        arguments: <McpPromptArgument>[
          McpPromptArgument(
            name: 'date_from',
            description: '起始日期（ISO-8601）',
          ),
          McpPromptArgument(
            name: 'date_to',
            description: '结束日期（ISO-8601）',
          ),
          McpPromptArgument(
            name: 'exclude_weread',
            description: '是否排除微信读书笔记（true / false，默认 true）',
          ),
        ],
      ),
      const McpPromptDefinition(
        name: 'split_note_cards',
        description: '长笔记拆卡：将指定笔记（或当前打开的笔记）拆分为原子化卡片建议',
        arguments: <McpPromptArgument>[
          McpPromptArgument(
            name: 'note_id',
            description: '要拆分的笔记 ID（留空则自动读取当前打开的笔记）',
          ),
        ],
      ),
      const McpPromptDefinition(
        name: 'annual_letter',
        description: '年终来信：基于指定年份的笔记撰写温暖而诚实的年度来信',
        arguments: <McpPromptArgument>[
          McpPromptArgument(
            name: 'year',
            description: '年份（四位数字，默认当前年份）',
          ),
          McpPromptArgument(
            name: 'exclude_weread',
            description: '是否排除微信读书笔记（true / false，默认 true）',
          ),
        ],
      ),
    ];

    return <String, dynamic>{
      'prompts':
          prompts.map((prompt) => prompt.toJson()).toList(growable: false),
    };
  }

  Future<Map<String, dynamic>> _handlePromptsGet(
    Map<String, dynamic> params,
  ) async {
    final rawName = params['name'];
    if (rawName is! String || rawName.trim().isEmpty) {
      throw const McpException(
        code: McpErrorCodes.invalidParams,
        message: '缺少必填参数或参数为空: name',
      );
    }
    final name = rawName.trim();
    final rawArgs = params['arguments'];
    final Map<String, dynamic> args;
    if (rawArgs == null) {
      args = const <String, dynamic>{};
    } else if (rawArgs is Map) {
      args = Map<String, dynamic>.from(rawArgs);
    } else {
      throw const McpException(
        code: McpErrorCodes.invalidParams,
        message: 'arguments 参数必须是对象',
      );
    }

    if (name.startsWith('insight_')) {
      final lensId = name.substring('insight_'.length).trim();
      final scope = _buildScopeFromPromptArgs(args);
      final payload = await insightHandler.buildInsightPromptPayload(
        lensId: lensId,
        scope: scope.isEmpty ? null : scope,
      );
      final lens =
          payload['lens'] as Map<String, dynamic>? ?? const <String, dynamic>{};
      final lensName = lens['name']?.toString() ?? lensId;
      final text = _formatInsightPromptText(payload);

      return <String, dynamic>{
        'description': '六视角洞察：$lensName',
        'messages': <Map<String, dynamic>>[
          <String, dynamic>{
            'role': 'user',
            'content': <String, dynamic>{
              'type': 'text',
              'text': text,
            },
          },
        ],
      };
    }

    if (name == 'periodic_review') {
      final scope = _buildScopeFromPromptArgs(args);
      final dateFrom = args['date_from']?.toString().trim() ?? '';
      final dateTo = args['date_to']?.toString().trim() ?? '';
      final lenses = await insightHandler.dataSource.listLenses();
      final hasDefault = lenses.any((lens) => lens.id == 'default');

      var notesSection = '';
      if (hasDefault) {
        final payload = await insightHandler.buildInsightPromptPayload(
          lensId: 'default',
          scope: scope.isEmpty ? null : scope,
        );
        notesSection =
            payload['numbered_notes_markdown']?.toString().trim() ?? '';
      }

      final rangeLabel = (dateFrom.isEmpty && dateTo.isEmpty)
          ? '近期'
          : '${dateFrom.isEmpty ? '不限' : dateFrom} ~ '
              '${dateTo.isEmpty ? '不限' : dateTo}';
      final promptText = StringBuffer()
        ..writeln('请基于以下 InkPaper 笔记（范围：$rangeLabel），为我做一次结构化周期复盘：')
        ..writeln('1. 关键主题与时间分配')
        ..writeln('2. 重要进展与未竟事项')
        ..writeln('3. 反复出现的想法或卡点')
        ..writeln('4. 下个周期的具体行动建议（引用原笔记序号）')
        ..writeln()
        ..writeln(notesSection.isEmpty ? '（当前范围内暂无匹配笔记）' : notesSection);

      return <String, dynamic>{
        'description': '周期复盘：$rangeLabel',
        'messages': <Map<String, dynamic>>[
          <String, dynamic>{
            'role': 'user',
            'content': <String, dynamic>{
              'type': 'text',
              'text': promptText.toString().trimRight(),
            },
          },
        ],
      };
    }

    if (name == 'split_note_cards') {
      var noteId = args['note_id']?.toString().trim() ?? '';
      var noteContent = '';

      if (noteId.isEmpty) {
        final activeResult =
            await noteHandlers.getActiveContext(const <String, dynamic>{});
        final activeDecoded = _decodeJsonMap(_firstText(activeResult));
        final ctx = activeDecoded['context'];
        if (ctx is Map) {
          noteId = ctx['note_id']?.toString().trim() ?? '';
          noteContent = ctx['content']?.toString() ?? '';
        }
      } else {
        final noteResult = await noteHandlers.getNotes(<String, dynamic>{
          'ids': <String>[noteId],
        });
        final decoded = _decodeJsonMap(_firstText(noteResult));
        final restrictedIds =
            (decoded['restricted_ids'] as List?)?.cast<String>() ??
                const <String>[];
        if (restrictedIds.contains(noteId)) {
          throw McpException(
            code: McpErrorCodes.noteRestricted,
            message: '该笔记受隐私过滤保护: $noteId',
          );
        }
        final notes = (decoded['notes'] as List?) ?? const <dynamic>[];
        if (notes.isEmpty || notes.first is! Map) {
          throw McpException(
            code: McpErrorCodes.notFound,
            message: '未找到笔记: $noteId',
          );
        }
        noteContent = (notes.first as Map)['content']?.toString() ?? '';
      }

      final promptText = StringBuffer()
        ..writeln('请将以下长笔记拆解为若干条原子化、可独立检索的卡片笔记草稿：')
        ..writeln('- 每张卡片只表达一个核心观点；')
        ..writeln('- 给出建议的层级标签（优先复用既有标签）；')
        ..writeln('- 保留必要的上下文与双链建议。');
      if (noteId.isNotEmpty) {
        promptText.writeln('\n源笔记 ID: $noteId');
      }
      promptText
        ..writeln()
        ..writeln(
          noteContent.isEmpty ? '（未检测到笔记正文，请先传入 note_id）' : noteContent,
        );

      return <String, dynamic>{
        'description': '长笔记拆卡',
        'messages': <Map<String, dynamic>>[
          <String, dynamic>{
            'role': 'user',
            'content': <String, dynamic>{
              'type': 'text',
              'text': promptText.toString().trimRight(),
            },
          },
        ],
      };
    }

    if (name == 'annual_letter') {
      final rawYear = args['year']?.toString().trim() ?? '';
      final parsedYear =
          rawYear.isEmpty ? DateTime.now().year : int.tryParse(rawYear);
      if (parsedYear == null || parsedYear < 1970 || parsedYear > 9999) {
        throw McpException(
          code: McpErrorCodes.invalidParams,
          message: 'year 参数必须是有效的四位年份: $rawYear',
        );
      }

      final scope = _buildScopeFromPromptArgs(<String, dynamic>{
        'date_from': '$parsedYear-01-01',
        'date_to': '$parsedYear-12-31',
        'exclude_weread': args['exclude_weread'] ?? true,
      });
      final lenses = await insightHandler.dataSource.listLenses();
      final hasDefault = lenses.any((lens) => lens.id == 'default');

      var notesSection = '';
      if (hasDefault) {
        final payload = await insightHandler.buildInsightPromptPayload(
          lensId: 'default',
          scope: scope,
        );
        notesSection =
            payload['numbered_notes_markdown']?.toString().trim() ?? '';
      }

      final promptText = StringBuffer()
        ..writeln('请基于以下 InkPaper 在 $parsedYear 年的笔记，以温暖而克制的语气为我写一封「年终来信」：')
        ..writeln('1. 回顾这一年里反复出现的主题、变化与关键时刻')
        ..writeln('2. 看见那些容易被忽略的微小坚持与成长')
        ..writeln('3. 诚实回应这一年的遗憾、卡点与未竟之事')
        ..writeln('4. 给未来的自己写几句具体的寄语（适度引用原笔记序号）')
        ..writeln()
        ..writeln(
          notesSection.isEmpty ? '（$parsedYear 年暂无匹配笔记）' : notesSection,
        );

      return <String, dynamic>{
        'description': '$parsedYear 年终来信',
        'messages': <Map<String, dynamic>>[
          <String, dynamic>{
            'role': 'user',
            'content': <String, dynamic>{
              'type': 'text',
              'text': promptText.toString().trimRight(),
            },
          },
        ],
      };
    }

    throw McpException(
      code: McpErrorCodes.notFound,
      message: '未知 Prompt: $name',
    );
  }

  static Map<String, dynamic> _buildResourceContent({
    required String uri,
    required String mimeType,
    required String text,
  }) =>
      <String, dynamic>{
        'contents': <Map<String, dynamic>>[
          <String, dynamic>{
            'uri': uri,
            'mimeType': mimeType,
            'text': text,
          },
        ],
      };

  static Map<String, dynamic> _buildScopeFromPromptArgs(
    Map<String, dynamic> args,
  ) {
    final scope = <String, dynamic>{};

    final rawTags = args['tags'];
    if (rawTags is List) {
      final tags = rawTags
          .map((item) => item?.toString().trim() ?? '')
          .where((item) => item.isNotEmpty)
          .toList(growable: false);
      if (tags.isNotEmpty) {
        scope['tags'] = tags;
      }
    } else if (rawTags is String && rawTags.trim().isNotEmpty) {
      final tags = rawTags
          .split(',')
          .map((item) => item.trim())
          .where((item) => item.isNotEmpty)
          .toList(growable: false);
      if (tags.isNotEmpty) {
        scope['tags'] = tags;
      }
    }

    final themeId = args['theme_id']?.toString().trim();
    if (themeId != null && themeId.isNotEmpty) {
      scope['theme_id'] = themeId;
    }

    final dateFrom = args['date_from']?.toString().trim();
    if (dateFrom != null && dateFrom.isNotEmpty) {
      scope['date_from'] = dateFrom;
    }

    final dateTo = args['date_to']?.toString().trim();
    if (dateTo != null && dateTo.isNotEmpty) {
      scope['date_to'] = dateTo;
    }

    final excludeWeRead = args['exclude_weread'];
    if (excludeWeRead is bool) {
      scope['exclude_weread'] = excludeWeRead;
    } else if (excludeWeRead is String) {
      final normalized = excludeWeRead.trim().toLowerCase();
      if (normalized == 'true') {
        scope['exclude_weread'] = true;
      } else if (normalized == 'false') {
        scope['exclude_weread'] = false;
      }
    }

    return scope;
  }

  static String _formatInsightPromptText(Map<String, dynamic> payload) {
    final scopeLabel = payload['scope_label']?.toString() ?? '';
    final systemRules = payload['system_rules']?.toString() ?? '';
    final lensPrompt = payload['lens_prompt']?.toString() ?? '';
    final notesMarkdown = payload['numbered_notes_markdown']?.toString() ?? '';

    final buffer = StringBuffer()
      ..writeln('# 系统证据规则')
      ..writeln(systemRules)
      ..writeln()
      ..writeln('# 分析视角方法论')
      ..writeln(lensPrompt)
      ..writeln()
      ..writeln('# 语料范围：$scopeLabel')
      ..writeln(notesMarkdown);
    return buffer.toString().trimRight();
  }

  static String _firstText(McpToolResult result) {
    if (result.content.isEmpty) {
      return '';
    }
    return result.content.first['text']?.toString() ?? '';
  }

  static Map<String, dynamic> _decodeJsonMap(String raw) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        return Map<String, dynamic>.from(decoded);
      }
    } on Object {
      // Ignore parse failures and fall back to empty map.
    }
    return const <String, dynamic>{};
  }

  static String _summarizeArgs(Map<String, dynamic> args) {
    if (args.isEmpty) {
      return '{}';
    }
    final summary = <String, dynamic>{};
    for (final entry in args.entries) {
      final value = entry.value;
      if (value is String && value.length > 60) {
        summary[entry.key] = '${value.substring(0, 60)}…';
      } else if (value is List && value.length > 5) {
        summary[entry.key] = '[${value.length} items]';
      } else {
        summary[entry.key] = value;
      }
    }
    final encoded = jsonEncode(summary);
    return encoded.length > 200 ? '${encoded.substring(0, 200)}…' : encoded;
  }

  static List<String> _extractNoteIdsFromArgs(Map<String, dynamic> args) {
    final ids = <String>{};
    final singleId = args['note_id'];
    if (singleId is String && singleId.trim().isNotEmpty) {
      ids.add(singleId.trim());
    }
    for (final key in const <String>['from_note_id', 'to_note_id']) {
      final value = args[key];
      if (value is String && value.trim().isNotEmpty) {
        ids.add(value.trim());
      }
    }
    for (final key in const <String>['ids', 'source_ids', 'related_note_ids']) {
      final list = args[key];
      if (list is List) {
        for (final item in list) {
          if (item is String && item.trim().isNotEmpty) {
            ids.add(item.trim());
          }
        }
      }
    }
    return ids.toList(growable: false);
  }

  static List<String> _extractNoteIdsFromResult(McpToolResult result) {
    if (result.isError) {
      return const <String>[];
    }
    final decoded = _decodeJsonMap(_firstText(result));
    final ids = <String>{};
    final directId = decoded['id'];
    if (directId is String && directId.trim().isNotEmpty) {
      ids.add(directId.trim());
    }
    final directNoteId = decoded['note_id'];
    if (directNoteId is String && directNoteId.trim().isNotEmpty) {
      ids.add(directNoteId.trim());
    }
    final notes = decoded['notes'];
    if (notes is List) {
      for (final item in notes) {
        if (item is Map && item['id'] is String) {
          final id = (item['id'] as String).trim();
          if (id.isNotEmpty) {
            ids.add(id);
          }
        }
      }
    }
    return ids.toList(growable: false);
  }
}
