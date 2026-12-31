---
name: inkpaper
description: Collaborate with the user's local InkPaper (小纸) note vault via MCP. Use when searching past notes, exploring the cognitive map, running six-lens insights, managing todos, or capturing/splitting notes in InkPaper.
---

# InkPaper 知识库协作指南

通过本地 MCP Server 协作操作小纸（InkPaper）笔记库。遵循「先轻后重、证据可溯、局部安全修改」原则。

## 一、检索与探索原则

1. **先全局再下钻**：不熟悉库结构时，先调 `get_knowledge_overview`（查看层级标签树与统计）或 `get_cognitive_map`（查看主题星图）。
2. **两段式阅读（节省上下文）**：先用 `search_notes`、`list_todos` 或 `get_cognitive_theme_notes` 拉取摘要列表，筛选出最相关的 3–10 条后，再用 `get_notes` 一次性批量读取全文。
3. **标签对齐**：检索或新建笔记时，优先沿用既有层级标签（如 `#工作/项目A`），不要随意发明含义重叠的新标签。
4. **善用关联网络**：做发散思考、寻找隐性联系时，调用 `find_related_notes` 沿小纸本地关联网络（双链、共现标签、语义片段）探索，不只依赖字面关键词。
5. **当前上下文优先**：用户提到「这篇笔记 / 当前打开的 / 刚才写的」时，优先调用 `get_active_context`。
6. **按需读图**：当用户询问笔记中的截图/照片内容时，按需调用 `get_note_image` 读取单张图片，**不要批量拉图**。

## 二、认知地图协作流程

梳理「最近关注什么」「哪些主题在演化」「哪些想法分散未成体系」时：

1. 调用 `get_cognitive_map`（可按 `month_from` / `month_to` / `tag` 过滤），关注高频主题、月度分布 `month_distribution`、相邻主题 `neighbor_theme_ids` 与 `ungrouped_notes`（未归组孤立笔记池）。
2. 对目标主题调用 `get_cognitive_theme_notes` 下钻（查看未归组笔记时传 `theme_id: "__ungrouped__"`），再按需用 `get_notes` 读代表性全文。

## 三、六视角洞察标准流程

1. 调用 `list_insight_lenses` 确认可用视角（6 个内置视角：`default` 深度挖掘、`values` 价值澄清、`inversion` 逆向思考、`second_order` 二阶思考、`cbt` CBT 自我观察、`mbti` MBTI 探索，以及用户自定义视角）。
2. 调用 `prepare_insight_context`，按需绑定 `tags`、`date_from/to`、`note_ids` 或认知地图 `theme_id`，获取 `system_rules`、`lens_prompt`、`source_ids` 与编号语料 `numbered_notes_markdown`。
3. **严格遵守 `system_rules` 与证据角标**：
   - 明确区分事实、推断与未知，不编造语料之外的事实；
   - 关键判断必须附带对应的 `[序号]` 证据角标（如 `[1]`、`[3]`）。
4. 若用户希望沉淀结果，调用 `save_insight_report`，并**原样传回 `source_ids`**，确保在小纸 App 内点击角标可直接跳转回原笔记。

## 四、写入与修改护栏

仅在 MCP 开启写权限时执行写入工具；否则向用户提示在「实验室 → MCP」开启写权限。

- **局部修改优先**：修改旧笔记优先用 `append_to_note` 或 `edit_note`（精确局部替换）；不要用全文覆盖替代局部调整。
- **不破坏既有语法**：严禁误删或改动原有的图片 Markdown、附件引用、双链与待办语法（`- [ ]` / `- [x]`）；保留原有结构。
- **批量改前先确认**：涉及多条笔记修改、长文拆卡、大段重写或覆盖性改动时，先向用户展示改动摘要（目标笔记、标签、变更点），确认后再执行写入。
- **双向关联**：为相关笔记建立双向引用关系时，优先调用 `link_notes`（而非手工拼写引用文本）。
- **冲突先重读**：若 `edit_note` 报错（`old_text` 未命中或多处命中），先重新调用 `get_notes` 核对最新内容再重试。

## 五、常用工作流示例

- **对话沉淀**：先 `get_knowledge_overview` 或 `search_notes` 对齐标签与相关旧笔记 → 若已有对应主题笔记则 `append_to_note`，否则 `create_note`（附带既有层级标签与 `related_note_ids`）。
- **周期复盘 / 年终来信**：年度复盘可直接使用 `annual_letter` Prompt；常规周期复盘用 `search_notes`（按 `date_from/to` 筛选，按需 `exclude_weread: true`）配合 `get_cognitive_map` 看月度主题变化 → 如需深度反思，走六视角洞察流程并可选 `save_insight_report`。
- **长文拆卡**：`get_active_context` 或 `get_notes` 读取长笔记 → 规划原子卡片草稿、标题/标签与双链关系 → **向用户展示拆卡方案并确认** → 批量 `create_note` 并在原笔记按需追加引用索引。
- **待办梳理**：`list_todos`（`status: "open"`）汇总未完成事项 → 按项目标签/优先级整理建议 → 用户确认后，用 `toggle_todo` 更新完成状态或用 `edit_note` / `create_note` 调整行动项。
