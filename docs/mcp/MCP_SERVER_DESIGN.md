# 小纸 InkPaper MCP Server 技术设计文档

> **版本**：v1.0（设计草案）  
> **状态**：待评审  
> **适用平台**：Windows 桌面端（主载体）；Android 端通过现有 WebDAV 双向同步共享数据  
> **配套生态**：MCP Server（能力执行层）+ Agent Skill `SKILL.md`（工作流编排层）

---

## 1. 背景与定位

### 1.1 目标
为小纸 InkPaper 提供本地优先的 **MCP Server（Model Context Protocol）**，让外部 AI 客户端（Claude Desktop、Cursor、Antigravity、Cherry Studio 等）能够在用户显式授权下，安全、低 Token 消耗地：

1. 检索、阅读、关联探索本机小纸笔记与待办；
2. 消费小纸独有的高层知识资产——**认知地图（主题聚类星图）**、**本地关联网络（随机漫步/相关笔记）**与**六视角洞察体系**；
3. 在用户开启写权限后，向小纸安全写入新笔记、追加内容、局部编辑、勾选待办，甚至把外部强模型跑出的洞察报告回存进小纸的「洞察历史」；
4. 配套提供可移植的 `SKILL.md`，教会外部 AI 按小纸的标签习惯、两段式阅读策略和防误改守则高效协作。

### 1.2 非目标（v1 明确不做）
- **不做 MCP Client**：不在小纸内置「问笔记」里接入外部 MCP Server，保持小纸轻量笔记的产品边界。
- **不在 Android 端常驻 MCP Server**：移动端缺乏本地 MCP Host 生态；手机与电脑通过现有 `WebDavSyncEngine` 保持双向同步。
- **不暴露物理删除与裸 SQL**：不提供 `delete_note` 或 `execute_sql`，避免 AI 误删或绕过状态层破坏 WAL / WebDAV 同步状态。

---

## 2. 总体架构

### 2.1 为什么采用「桌面端进程内服务」？
参考 Obsidian（Local REST API vs 直接读文件）、Memos、SiYuan、Joplin 等开源实现，小纸采用 **SQLite + WAL + 内存态 `NotesStore` + WebDAV 增量队列** 架构。若用独立进程直连 SQLite，会产生写锁竞争、内存缓存失效和同步队列脱节问题。

因此采用 **双层传输架构**：
- **核心层（Phase 1）**：内置于 Windows 桌面端进程内的本地 **Streamable HTTP** MCP Server（基于 `dart:io` `HttpServer`，监听 `127.0.0.1:<port>/mcp`），直接复用内存态与服务层；桌面端已有 `DesktopTrayService`（系统托盘）与 `launch_at_startup`（开机自启），天然支持后台常驻。
- **桥接层（Phase 2）**：随 Windows 安装包附带极薄的 `inkpaper-mcp.exe`（`dart compile exe`），将 `stdio` JSON-RPC 透明转发至本机 `127.0.0.1:<port>/mcp`，兼容仅支持 `stdio` 的旧客户端，零业务逻辑重复。

```mermaid
flowchart LR
  subgraph Clients["外部 AI 客户端 (MCP Host)"]
    C1["Antigravity / Cursor / Cherry Studio<br/>(Streamable HTTP)"]
    C2["Claude Desktop 等<br/>(stdio)"]
  end

  subgraph Bridge["Phase 2 轻量桥接"]
    B["inkpaper-mcp.exe<br/>(stdio ↔ HTTP 转发)"]
  end

  subgraph InkPaper["小纸 Windows 桌面端进程"]
    HTTP["McpServerService<br/>127.0.0.1:27123/mcp<br/>Bearer Token + 启动锁拦截"]
    REG["McpToolRegistry<br/>Tools / Resources / Prompts<br/>脱敏 & 隐私标签过滤 & 审计日志"]

    subgraph Existing["复用现有核心服务"]
      NS["NotesStore / NoteActionsService<br/>+ NoteEditHistoryService"]
      SEG["ChineseWordSegmenter<br/>(dart_jieba)"]
      REL["LocalReferenceService<br/>+ RandomWalkIndex"]
      CM["CognitiveMapRepository<br/>+ CognitiveMapSnapshotStore"]
      INS["AiInsightService / InsightLens<br/>+ InsightHistoryService"]
      SYNC["WebDavSyncEngine<br/>(自动增量同步)"]
    end
  end

  C1 -->|"HTTP + Bearer Token"| HTTP
  C2 -->|"stdin/stdout"| B -->|"HTTP + Bearer Token"| HTTP
  HTTP --> REG
  REG --> NS
  REG --> SEG
  REG --> REL
  REG --> CM
  REG --> INS
  NS -->|"写入/修改触发"| SYNC
```

---

## 3. 协议与传输规范

### 3.1 协议版本与选型
- 遵循 **MCP 2025-03-26 Streamable HTTP** 规范（单端点 `POST /mcp` 处理 JSON-RPC 2.0 请求，按需支持 `GET /mcp` SSE 通知或无状态 JSON 响应）。
- **纯 Dart 轻量自研协议层**：`pubspec.yaml` 对 SDK（`>=3.0.0 <4.0.0`）与传递依赖控制严格，MCP 服务端核心 JSON-RPC 方法仅 8 个（`initialize`、`notifications/initialized`、`ping`、`tools/list`、`tools/call`、`resources/list`、`resources/read`、`prompts/list`、`prompts/get`），使用 `dart:io` + `dart:convert` 自研 `lib/services/mcp/` 零第三方依赖、可控且易于接入 `dart tool/inkpaper.dart verify` 自动化测试。

### 3.2 端点与鉴权
- **监听地址**：固定绑定 `InternetAddress.loopbackIPv4`（`127.0.0.1`），默认端口 `27123`（冲突时可自定义）。**禁止监听 `0.0.0.0`**。
- **鉴权头**：`Authorization: Bearer <token>`（首次开启自动生成 32 字节安全随机 hex，存 `flutter_secure_storage`）。
- **Origin 校验与请求体上限**：拒绝非本机浏览器来源的跨站请求（防御 DNS Rebinding / CSRF）；单次 HTTP 请求体上限设为 **2 MB**，超出时直接拒绝以防异常大包占用内存。
- **健康检查**：`GET /health`（仅返回 `{"status":"ok","locked":bool,"version":"..."}`，不泄露任何笔记数据）。

### 3.3 统一错误口径
| 场景 | HTTP / JSON-RPC 返回 | 说明 |
|---|---|---|
| Token 缺失或错误 | HTTP `401 Unauthorized` | 不返回内部堆栈 |
| 小纸处于启动锁锁定状态 | JSON-RPC Error `-32001` (`APP_LOCKED`) | 提示用户先解锁小纸桌面端 |
| 写工具在只读模式下被调用 | JSON-RPC Error `-32002` (`WRITE_DISABLED`) | 提示用户在「实验室 → MCP」开启写权限 |
| 访问被排除隐私标签的笔记 | JSON-RPC Error `-32003` (`NOTE_RESTRICTED`) | 与不存在统一口径或明确提示受隐私过滤保护 |
| 局部编辑 `old_text` 未命中/多处命中 | Tool Result `isError: true` | 返回具体冲突原因，引导模型先重读再改 |

---

## 4. MCP 能力全景设计

整体遵循 **「两段式读取（先摘要再全文）+ 意图导向 + 差异化能力优先」** 原则，共设计 **18 个工具（12 只读 + 6 写入）**、**5 类 Resources** 和 **9+ 个 Prompts**（含 `annual_letter` 年终来信与动态自定义视角），全部标注 MCP `annotations`（`readOnlyHint`、`destructiveHint`、`idempotentHint`）。

### 4.1 基础检索与阅读工具（7 个，只读）

#### 1) `search_notes`
- **Annotations**：`readOnlyHint: true`, `idempotentHint: true`
- **底层复用**：`DatabaseService` + `ChineseWordSegmenter`（`dart_jieba`）+ 隐私过滤层
- **入参 Schema**：
  ```json
  {
    "type": "object",
    "properties": {
      "query": { "type": "string", "description": "搜索关键词（支持中文分词）" },
      "tags": { "type": "array", "items": { "type": "string" }, "description": "按标签过滤，支持层级前缀如 工作/项目A" },
      "date_from": { "type": "string", "description": "ISO-8601 起始日期，如 2026-01-01" },
      "date_to": { "type": "string", "description": "ISO-8601 结束日期" },
      "has_todo": { "type": "boolean", "description": "仅返回包含待办事项的笔记" },
      "only_pinned": { "type": "boolean", "description": "仅返回置顶笔记" },
      "include_archived": { "type": "boolean", "default": false },
      "exclude_weread": { "type": "boolean", "default": false, "description": "排除微信读书同步笔记" },
      "limit": { "type": "integer", "default": 20, "minimum": 1, "maximum": 50 },
      "cursor": { "type": "string", "description": "分页游标" }
    }
  }
  ```
- **返回结构（精简摘要，严禁吐全文）**：
  ```json
  {
    "total_matched": 42,
    "next_cursor": "eyJjcmVhdGVkQXQiOi4uLn0=",
    "items": [
      {
        "id": "note-uuid-1",
        "created_at": "2026-12-20T09:15:00+08:00",
        "updated_at": "2026-12-20T09:20:00+08:00",
        "tags": ["工作/架构", "思考"],
        "is_pinned": false,
        "snippet": "……命中上下文或前 160 字摘要……",
        "char_count": 486,
        "todo_open": 2,
        "todo_done": 1,
        "attachment_count": 1,
        "has_recording": true
      }
    ]
  }
  ```

#### 2) `get_notes`
- **Annotations**：`readOnlyHint: true`, `idempotentHint: true`
- **作用**：批量拉取完整笔记正文，减少 AI 多次往返。
- **入参**：`ids: string[]`（1–10 条）、`include_relations: bool`（默认 `true`）、`include_recording_transcript: bool`（默认 `true`）。
- **返回**：完整 Markdown `content`、`tags`、`created_at`、`updated_at`、`reminder_time`、`relations`（引用/被引用 ID 列表）、`attachments`（仅文件名、MIME 类型与离线语音转写文本，**不返回图片/音频二进制**）。

#### 3) `get_active_context`
- **Annotations**：`readOnlyHint: true`
- **作用**：读取 Windows 桌面端当前激活标签页正在查看或编辑的笔记（含草稿态未保存内容可选标志）以及当前侧栏筛选状态，支撑「润色我现在打开的这篇」「把刚聊的内容追加到当前笔记」等高频场景。

#### 4) `find_related_notes`
- **Annotations**：`readOnlyHint: true`, `idempotentHint: true`
- **底层复用**：`LocalReferenceService` + `RandomWalkIndex`
- **入参**：`note_id`（与 `text` 二选一）、`text`（任意一段想法/问题）、`limit`（默认 10，上限 20）。
- **返回**：相关笔记列表，每条附带 `id`、`snippet`、`tags`、`score` 以及**关联理由**（显式双链引用 / 共现标签 / 正文语义片段）。

#### 5) `get_knowledge_overview`
- **Annotations**：`readOnlyHint: true`, `idempotentHint: true`
- **底层复用**：`TagStatsService` + `DatabaseService`
- **返回**：总笔记数（正常/归档）、层级标签树与计数、未完成待办总数、最近 7/30 天记录数与高频标签。

#### 6) `list_todos`
- **Annotations**：`readOnlyHint: true`, `idempotentHint: true`
- **入参**：`status`（`open` / `done` / `all`，默认 `open`）、`tag`、`date_from`、`limit`（默认 30，上限 100）。
- **返回**：结构化待办项（`note_id`、`line_index`、`text`、`completed`、`tags`、`note_created_at`）。

#### 7) `get_note_image`
- **Annotations**：`readOnlyHint: true`, `idempotentHint: true`
- **作用**：当用户询问笔记中的截图/照片内容时，**按需读取单张图片**（返回 MCP image content 供多模态模型查看，严禁批量拉图）。
- **入参**：`note_id`（必填）、图片索引或文件名标识。
- **返回**：单张图片的 MIME 类型与内容（受隐私过滤规则约束）。

---

### 4.2 认知地图工具（2 个，只读，核心差异化）

直接对接 [cognitive_map_models.dart](file:///f:/VibeCoding%20Project/InkPaper/lib/models/cognitive_map_models.dart) 与 [cognitive_map_repository.dart](file:///f:/VibeCoding%20Project/InkPaper/lib/services/cognitive_map_repository.dart)，优先复用本地 `CognitiveMapSnapshotStore` 已有快照，避免重复聚类开销。

#### 8) `get_cognitive_map`
- **Annotations**：`readOnlyHint: true`, `idempotentHint: true`
- **作用**：向外部 AI 暴露用户知识库的**全局主题星图**，让 AI 一眼看清用户的长期关注领域、主题演进与孤立碎片。
- **入参**：
  ```json
  {
    "type": "object",
    "properties": {
      "month_from": { "type": "string", "description": "按月筛选起始 yyyy-MM" },
      "month_to": { "type": "string", "description": "按月筛选结束 yyyy-MM" },
      "tag": { "type": "string", "description": "按标签过滤地图点" },
      "rebuild_if_missing": { "type": "boolean", "default": true, "description": "无快照时是否触发一次本地建图" }
    }
  }
  ```
- **返回**：
  ```json
  {
    "algorithm_version": "map-2",
    "snapshot_updated_at": "2026-12-30T20:00:00+08:00",
    "total_notes": 1240,
    "grouped_notes": 980,
    "ungrouped_notes": 260,
    "themes": [
      {
        "id": "theme-1",
        "title": "本地优先软件与同步架构",
        "note_count": 64,
        "keywords": ["WebDAV", "SQLite", "离线", "冲突解决"],
        "representative_note_ids": ["n1", "n2", "n3"],
        "month_distribution": { "2026-10": 18, "2026-11": 24, "2026-12": 22 },
        "neighbor_theme_ids": ["theme-4", "theme-7"]
      }
    ]
  }
  ```
  > 注：不直接返回全部上千个点的 `(x, y)` 原始坐标（对 LLM 毫无意义且浪费 Token），而是通过坐标欧氏距离在服务端预算出每个主题的 `neighbor_theme_ids`（语义相近的主题邻居），将空间结构转化为 LLM 最擅长理解的拓扑关系。

#### 9) `get_cognitive_theme_notes`
- **Annotations**：`readOnlyHint: true`, `idempotentHint: true`
- **作用**：沿认知地图钻取某一个具体主题（或未归组孤立笔记池 `theme_id: "__ungrouped__"`）下的笔记摘要列表。
- **入参**：`theme_id`（必填）、`month`（可选 `yyyy-MM`）、`limit`（默认 25，上限 50）、`cursor`。
- **返回**：主题元信息（标题、关键词、代表笔记标记）+ 该主题下按时间倒序的笔记摘要列表。

---

### 4.3 六视角洞察工具（4 个：3 只读 + 1 可选写入）

直接对接 [insight_lens.dart](file:///f:/VibeCoding%20Project/InkPaper/lib/models/insight_lens.dart)、[ai_insight_service.dart](file:///f:/VibeCoding%20Project/InkPaper/lib/services/ai_insight_service.dart) 与 [insight_history_service.dart](file:///f:/VibeCoding%20Project/InkPaper/lib/services/insight_history_service.dart)。

核心设计思想：**「本地打包语料与方法论，外部强模型执行推理，结果可选回存小纸」**——无需消耗小纸内置的 API Key，却能完全复用小纸精心打磨的 V4.1 证据规则与 6 大视角提示词（含用户自定义和改写的视角）。

#### 10) `list_insight_lenses`
- **Annotations**：`readOnlyHint: true`, `idempotentHint: true`
- **作用**：列出当前可用的全部洞察视角，包括 6 个内置视角（`default` 深度挖掘、`values` 价值澄清、`inversion` 逆向思考、`second_order` 二阶思考、`cbt` CBT 自我观察、`mbti` MBTI 探索）以及用户在 App 中新增/改写的自定义视角。
- **返回**：`[{ id, name, description, built_in, edited, author }]`。

#### 11) `prepare_insight_context`
- **Annotations**：`readOnlyHint: true`, `idempotentHint: true`
- **作用**：复用 `AiInsightService.systemPrompt` + 选定 `InsightLens.prompt` + `NotesContextBuilder`，按筛选范围自动抽样并编号（从 `1` 开始，按时间倒序），生成可直接交给外部 AI 分析的标准化上下文包。
- **入参**：
  ```json
  {
    "type": "object",
    "required": ["lens_id"],
    "properties": {
      "lens_id": { "type": "string", "description": "视角 ID，如 default / values / inversion / second_order / cbt / mbti 或自定义 ID" },
      "scope": {
        "type": "object",
        "description": "语料筛选范围（可选，默认取近期有效笔记）",
        "properties": {
          "tags": { "type": "array", "items": { "type": "string" } },
          "theme_id": { "type": "string", "description": "可直接指定认知地图中的某个主题 ID" },
          "note_ids": { "type": "array", "items": { "type": "string" } },
          "date_from": { "type": "string" },
          "date_to": { "type": "string" },
          "exclude_weread": { "type": "boolean", "default": true }
        }
      },
      "max_notes": { "type": "integer", "default": 60, "minimum": 1, "maximum": 150 },
      "max_chars_per_note": { "type": "integer", "default": 500, "minimum": 100, "maximum": 2000 }
    }
  }
  ```
- **返回**：
  ```json
  {
    "lens": { "id": "inversion", "name": "逆向思考" },
    "scope_label": "2026-10 ~ 2026-12 · 排除微信读书",
    "system_rules": "（AiInsightService.systemPrompt 证据规则）",
    "lens_prompt": "（所选视角的四层方法论提示词）",
    "metadata": {
      "included_count": 60,
      "total_candidates": 148,
      "truncated": true,
      "time_range": "2026-10-03 ~ 2026-12-30"
    },
    "source_ids": ["id-1", "id-2", "..."],
    "numbered_notes_markdown": "[1] 2026-12-30 #工作\n...\n\n[2] 2026-12-28 #思考\n..."
  }
  ```

#### 12) `list_insight_history`
- **Annotations**：`readOnlyHint: true`, `idempotentHint: true`
- **底层复用**：`InsightHistoryService.instance`
- **入参**：`lens_id`（可选过滤）、`limit`（默认 10，上限 30）、`include_content`（默认 `false`，只返标题与 `preview`，避免拉取大量旧报告）。
- **返回**：历史洞察条目（`id`、`lens_id`、`lens_name`、`title`、`scope_label`、`note_count`、`summary`、`preview`、`created_at`）。

#### 13) `save_insight_report`（需开启写权限）
- **Annotations**：`readOnlyHint: false`, `destructiveHint: false`
- **底层复用**：`InsightHistoryService.instance.save(...)`
- **作用**：将外部 AI 基于 `prepare_insight_context` 生成的高质量洞察报告存回小纸的「洞察历史」。由于入参原样传入 `source_ids`，用户在小纸 App 里点开这份报告时，正文中的 `[1]`、`[2]` 证据角标可**原生点击跳转到对应原笔记**！
- **入参**：`lens_id`、`lens_name`、`scope_label`、`title`、`summary`、`content`、`source_ids: string[]`。

---

### 4.4 笔记写入与待办修改工具（5 个，需开启写权限）

> 注：连同上方的 `save_insight_report`，写工具共 **6 个**；只读工具共 **12 个**（总计 **18 个工具**，但在默认只读模式下客户端仅看到 12 个只读工具，保持极简工具面）。

| 工具名 | Annotations | 入参核心字段 | 底层复用与兜底机制 |
|---|---|---|---|
| `create_note` | `readOnlyHint: false`, `destructiveHint: false` | `content`、`tags`、`is_pinned`、`reminder_time`、`related_note_ids` | 走 `NoteActionsService` / `NotesStore`，写入后桌面端实时刷新并进入 `WebDavSyncEngine` 增量队列 |
| `append_to_note` | `readOnlyHint: false`, `destructiveHint: false` | `note_id`、`content`、`separator`（默认 `\n\n`） | 追加前强制调用 `NoteEditHistoryService` 保存历史快照 |
| `edit_note` | `readOnlyHint: false`, `destructiveHint: false` | `note_id`、`old_text`、`new_text`、`replace_all`（默认 `false`） | 仅做精确局部替换；若 `old_text` 匹配数为 0 或 >1（且 `replace_all=false`）直接拒绝并返回报错；修改前强制保存编辑历史快照 |
| `toggle_todo` | `readOnlyHint: false`, `destructiveHint: false`, `idempotentHint: true` | `note_id`、`line_index`（或 `todo_text`）、`completed: bool` | 仅切换目标行 `- [ ]` / `- [x]` 状态，自动保存编辑历史快照 |
| `link_notes` | `readOnlyHint: false`, `destructiveHint: false`, `idempotentHint: true` | `source_note_id`、`target_note_id` | 为两篇相关笔记建立**双向引用关系**，更新关联网络并进入同步队列 |

---

### 4.5 Resources（URI 规范）

| URI | MIME Type | 内容 |
|---|---|---|
| `inkpaper://overview` | `application/json` | 知识库概览（笔记数、标签树、未完成待办数） |
| `inkpaper://notes/recent` | `text/markdown` | 最近 20 条笔记摘要流 |
| `inkpaper://todos/open` | `text/markdown` | 当前未完成待办清单 |
| `inkpaper://cognitive-map` | `application/json` | 认知地图主题星图快照 |
| `inkpaper://note/{id}` | `text/markdown` | 单条笔记完整 Markdown 正文与元信息 |

---

### 4.6 Prompts（预设提示词模板）

外部客户端（如 Claude Desktop / Cursor）支持直接通过 `/` 命令唤起 MCP Prompts：

1. `insight_default`（深度挖掘）、`insight_values`（价值澄清）、`insight_inversion`（逆向思考）、`insight_second_order`（二阶思考）、`insight_cbt`（CBT 自我观察）、`insight_mbti`（MBTI 探索）+ 动态注册用户自定义视角
   - 参数：`tags`（可选）、`theme_id`（可选）、`date_from`（可选）、`date_to`（可选）
   - 行为：自动调用内部 `prepare_insight_context` 组装系统规则、视角方法论和编号语料，一键启动高质量分析。
2. `periodic_review`（周期复盘）
   - 参数：`date_from`、`date_to`、`exclude_weread`（默认 `true`）
3. `annual_letter`（年终来信 / 年度复盘）
   - 参数：按年份/日期范围汇总年度记录（默认排除微信读书同步笔记），生成温暖且有证据支撑的年度复盘来信
4. `split_note_cards`（长笔记拆卡）
   - 参数：`note_id`（留空时自动取 `get_active_context` 当前打开的笔记）

---

## 5. 配套 Agent Skill（`skills/inkpaper/SKILL.md`）设计

MCP Server 负责「执行与安全底线」，`SKILL.md` 负责「工作流编排与使用习惯」。在仓库中维护 `skills/inkpaper/SKILL.md`，并在桌面端 MCP 设置页提供「一键复制/导出 Skill」按钮。

```markdown
---
name: inkpaper
description: Collaborate with the user's local InkPaper (小纸) note vault via MCP. Use when searching past notes, exploring the cognitive map, running six-lens insights, managing todos, or capturing/splitting notes in InkPaper.
---

# InkPaper 知识库协作指南

## 一、检索与探索原则（先轻后重，节省上下文）
1. **先看全局再下钻**：不了解用户知识库结构时，先调 `get_knowledge_overview`（看标签树）或 `get_cognitive_map`（看主题星图）。
2. **两段式阅读**：先用 `search_notes` 或 `get_cognitive_theme_notes` 拉取摘要列表，筛选出最相关的 3–10 条后，再用 `get_notes` 一次性批量读全文。
3. **善用关联网络**：做发散思考、查隐性联系时，调用 `find_related_notes` 沿小纸本地关联网络探索，不要只靠字面关键词。
4. **当前上下文优先**：用户说“这篇笔记 / 当前打开的 / 刚才写的”时，优先调用 `get_active_context`。

## 二、六视角洞察标准流程
1. 调用 `list_insight_lenses` 确认可用视角（含用户自定义视角）。
2. 调用 `prepare_insight_context` 拉取官方方法论提示词与编号语料（按需绑定 `tags`、`date_from/to` 或认知地图的 `theme_id`）。
3. **严格遵守返回的 `system_rules`**：区分事实、推断与未知；关键判断必须标注 `[序号]` 证据角标；严禁编造语料之外的事实。
4. 若用户希望保存本次分析，调用 `save_insight_report`（原样传回 `source_ids` 以保留角标跳转能力）。

## 三、认知地图协作流程
- 需要帮用户梳理“最近关注什么 / 哪些想法分散未成体系”时：先调 `get_cognitive_map`，重点观察高频主题、月度趋势与 `ungrouped_notes`（未归组孤立笔记）；再按需用 `get_cognitive_theme_notes` 下钻。

## 四、写入与修改护栏
- **标签对齐**：`create_note` 前优先复用既有层级标签（如 `#工作/项目A`），不随意发明碎片新标签。
- **局部修改优先**：改旧笔记优先用 `append_to_note` 或 `edit_note`；**严禁破坏**原有图片 Markdown、附件引用、双链和待办语法。
- **写前确认**：涉及多条笔记修改、长文拆卡或覆盖性改动时，先向用户展示改动摘要，确认后再写。
```

---

## 6. 安全、隐私与可观测性设计

1. **默认关闭，先行进实验室**：入口放在 [laboratory_screen.dart](file:///f:/VibeCoding%20Project/InkPaper/lib/screens/laboratory_screen.dart)，需用户主动开启。
2. **仅本机回环 + Bearer Token**：严格绑定 `127.0.0.1`，Token 存 `flutter_secure_storage`，支持一键重置。
3. **读写分级**：默认「只读模式」，在只读模式下 `tools/list` 根本不向客户端暴露写工具，从源头杜绝误触发。
4. **启动锁联动**：每次请求先检查 `AppLockService` / `AppLockController` 锁定状态；锁定时返回 `APP_LOCKED`，不泄露任何数据。
5. **隐私标签隔离与脱敏**：
   - 支持配置 **标签白名单（`includedTags`）** 与 **排除标签列表（`excludedTags`）**（例如仅允许 `#工作` 或排除 `#私密`、`#日记`）；所有检索、读图、地图、洞察、读取工具统一经过 `McpPrivacyFilter` 过滤。
   - 可选开启「敏感凭据脱敏」（正则遮蔽常见 `sk-...`、`ghp_...`、Bearer Token 等密钥串）。
   - 单次 HTTP 请求体上限 **2 MB**，防止异常大包影响本机稳定性。
6. **编辑历史兜底与审计日志**：
   - 所有改写操作强制先写 `NoteEditHistoryService` 快照。
   - 内存中保留最近 100 条调用审计日志（时间、方法/工具名、参数摘要、涉及笔记 ID、耗时、结果状态），在设置页可随时查看。

---

## 7. Dart 代码模块划分与集成点

建议在 `lib/services/mcp/` 下采用纯 Dart 分层组织，便于单测隔离：

| 文件路径 | 职责 |
|---|---|
| `lib/models/mcp_config.dart` | 配置模型（开关、端口、是否允许写入、标签白名单 `includedTags` / 排除标签列表、是否开启凭据脱敏、是否随桌面端启动） |
| `lib/services/mcp/mcp_protocol.dart` | JSON-RPC 2.0 请求/响应/错误对象与 MCP `Tool`/`Resource`/`Prompt` 数据模型 |
| `lib/services/mcp/mcp_privacy_filter.dart` | 统一隐私过滤（`includedTags` 白名单、排除标签、归档/软删剔除、敏感凭据脱敏、启动锁校验） |
| `lib/services/mcp/mcp_tool_registry.dart` | 18 个工具（12 只读 + 6 写入）、5 类 Resources、9+ Prompts（含 `annual_letter`）的注册、参数校验与分发 |
| `lib/services/mcp/mcp_note_handlers.dart` | 基础检索/读图/读写/双向关联/待办 Handler，对接 `NotesStore`、`NoteActionsService`、`NoteEditHistoryService`、`LocalReferenceService`、`TagStatsService` |
| `lib/services/mcp/mcp_cognitive_map_handler.dart` | 认知地图 Handler，对接 `CognitiveMapRepository` 与 `CognitiveMapSnapshotStore` |
| `lib/services/mcp/mcp_insight_handler.dart` | 六视角洞察 Handler，对接 `InsightLens`、`AiInsightService`、`NotesContextBuilder`、`InsightHistoryService` |
| `lib/services/mcp/mcp_audit_log.dart` | 最近 100 条调用审计日志（环形缓冲区 + `ChangeNotifier`） |
| `lib/services/mcp/mcp_server_service.dart` | `dart:io` `HttpServer` 生命周期管理、Bearer 鉴权、Origin 校验、2 MB 请求体上限、并发限流、托盘状态联动 |
| `lib/screens/mcp_settings_screen.dart` | 实验室内的 MCP 配置页（开关、状态指示、端口、Token、一键测试连接、只读/读写切换、标签白名单 `includedTags` 与排除标签、自动写入 Claude Desktop / Cursor 配置及复制 Antigravity 配置 JSON、导出 `SKILL.md`、调用日志） |
| `tool/inkpaper_mcp_bridge.dart` | （Phase 2）独立编译为 `inkpaper-mcp.exe` 的极薄 `stdio ↔ HTTP` 转发器 |
| `skills/inkpaper/SKILL.md` | 配套 Agent Skill 文件 |

### 与桌面端主生命周期的集成点
- **启动/退出**：桌面端初始化时若 `McpConfig.enabled && McpConfig.autoStart`，启动 `McpServerService`；应用退出时优雅 `close(force: true)` 释放端口。
- **系统托盘 MCP 快捷状态**：通过 `DesktopTrayService` 在托盘菜单中实时展示 MCP 运行状态与端口，支持快捷启停与直达设置页。
- **活动上下文提供者**：在 Windows 桌面端工作台注册一个轻量回调 `ActiveNoteContextProvider` 注入给 `McpServerService`，供 `get_active_context` 读取当前标签页状态。

---

## 8. 测试策略与分阶段落地计划

### 8.1 自动化测试（接入 `dart tool/inkpaper.dart verify`）
- **协议单测**（`test/services/mcp/mcp_protocol_test.dart`）：`initialize`、未知方法、畸形 JSON、参数校验失败。
- **安全与隐私单测**（`test/services/mcp/mcp_security_test.dart`）：无 Token / 错 Token 拦截、`AppLock` 锁定拦截、只读模式禁止写工具、排除标签彻底不可见（覆盖搜索/读取/地图/洞察四条路径）。
- **核心 Handler 单测**（`test/services/mcp/mcp_handlers_test.dart`）：`search_notes` 分页与摘要截断、`get_cognitive_map` 邻居计算、`prepare_insight_context` 编号与 `save_insight_report` 回存闭环、`edit_note` 精确匹配与编辑历史快照生成。
- **端到端回环测试**：起真实 `127.0.0.1:0`（随机空闲端口）`HttpServer`，用 `http` 客户端跑通完整 MCP 会话。

### 8.2 分阶段里程碑

| 阶段 | 范围 | 交付标准 |
|---|---|---|
| **Phase 1（MVP 只读版）** | `McpServerService`（Streamable HTTP）+ 鉴权/启动锁/隐私过滤（含 `includedTags` 白名单）/2 MB 请求体上限 + 7 个基础只读工具（含 `get_note_image`）+ 2 个认知地图工具 + 3 个只读洞察工具 + Resources & Prompts（含 `annual_letter`）+ 实验室配置页（一键测试连接、自动写入 Claude Desktop / Cursor 配置、复制配置）+ 托盘快捷状态 + `skills/inkpaper/SKILL.md` | 在 Antigravity / Cursor 中零手动改代码即可完成「搜笔记、看认知地图、跑六视角洞察」完整链路，全量单测通过 |
| **Phase 2（读写与生态闭环）** | 写权限开关 + `create_note` / `append_to_note` / `edit_note` / `toggle_todo` / `link_notes` / `save_insight_report` + 编辑历史快照兜底 + 审计日志 UI + `inkpaper-mcp.exe` stdio 桥接器（集成进 Windows 打包脚本） | 写入后桌面端即时刷新并触发 WebDAV 同步到手机；兼容 Claude Desktop stdio 接入 |
| **Phase 3（体验增强，按需）** | 写入前桌面端弹窗确认模式（可选）、自定义 Prompt 模板管理、按主题/标签的精细授权范围 | 按社区真实反馈迭代 |
