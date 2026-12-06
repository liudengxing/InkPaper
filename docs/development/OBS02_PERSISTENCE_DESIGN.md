# OBS-02 持久化与来源注册 · 最小设计方案

状态：已按 A 的最终契约（`b2e1b03 → f6598c4 → 4a00848`）落地实现，见
`lib/services/obsidian_import_service.dart`、`obsidian_source_registry_store.dart`、
`obsidian_local_id.dart`。真实 Markdown 解析器仍由 OBS-04 集成，本窗口用注入的
假解析回调测试。

落地时与本草案的两处偏差（以实际代码为准）：

* 本地 ID 用 `ObsidianLocalIdScheme`（`lib/services/obsidian_local_id.dart`）承载，
  不再单独定义来源模型：身份类型统一用 A 契约里的 `ObsidianImportSource` /
  `ObsidianNoteIdentity`，避免同名两份实现（原 `lib/models/obsidian_import_source.dart`
  已删除，对应旧测试改名为 `obsidian_local_id_test.dart`）。
* 来源表与映射表的列名按契约字段命名（`source_id` / `source_key` /
  `file_fingerprint` / `content_fingerprint`），库版本 16 → 17，纯增量建表。

A 的 `obsidian_import_models.dart` / `obsidian_import_contract.dart` 一行不改。

---

## 1. 本地 ID 派生（验收 3、11）

对齐 `MemosImportSource` 的既有做法，不发明新规则：

```
sourceKey  = "<sourceUuid>"                      // 用户显式选择的来源身份，稳定
fingerprint = sha1(utf8(sourceKey)).hex.substring(0, 10)
localId     = "local_obsidian_" + fingerprint + "_" + base64UrlNoPad(normalizedRelPath)
```

* **来源身份稳定**：`sourceKey` 是来源注册表的主键（见 §2），**绝不是**目录显示名，
  也不是本次 SAF 快照的临时路径。重新授权同一 vault 时用户勾选「已有来源」，
  复用同一 `sourceKey` → 全部本地 ID 不变 → 同源重导零新增（验收 §同源重导零新增）。
* **不同来源同路径不误合并**：两台 vault 都有 `日记/2026-01-01.md`，`sourceKey` 不同 →
  `fingerprint` 不同 → ID 不同。
* **路由安全**：`base64UrlNoPad` 只产 `A-Za-z0-9-_`，全 Unescape 无关字符；ID 拼进
  `/note/$id` 后 GoRouter 解码不改变它（与 `MemosImportSource._encodeSegment` 同一论证）。
* **规范化相对路径**：用 A 给出的规范化结果（`/` 分隔、去掉 `./`、`../` 在 vault 内归一、
  UTF-8/百分号只解码一次、**不做大小写折叠**）。B 只消费，不再解析。
* `Note.isLocalId('local_')` 仍成立（前缀兼容），本地笔记软删不会被当远端补交。

## 2. 来源注册表（验收 1、2、4）

### 2.1 schema 迁移（最小设计）

新增一表，**不改任何现有表**：

```sql
-- 来源身份：source_id 由用户显式选择/确认，稳定且不随显示名、目录、授权 URI 变化
CREATE TABLE obsidian_import_sources (
  source_id    TEXT PRIMARY KEY,
  display_name TEXT NOT NULL DEFAULT '',   -- 仅展示，不参与任何身份判定
  created_at   TEXT NOT NULL,
  last_used_at TEXT                        -- 最近一次成功登记映射的时间
);

-- 来源路径 → 本地笔记的映射，用于区分「内容变了」与「本地改过」
CREATE TABLE obsidian_import_bindings (
  source_key      TEXT PRIMARY KEY,        -- "<source_id>|<规范化相对路径>"
  source_id       TEXT NOT NULL,
  relative_path   TEXT NOT NULL,
  local_note_id   TEXT NOT NULL,
  file_fingerprint TEXT NOT NULL,          -- 源文件字节指纹，判源文变没变
  content_fingerprint TEXT NOT NULL DEFAULT '', -- 写库正文指纹，判本地改没改
  imported_at     TEXT NOT NULL
);
CREATE INDEX idx_obsidian_bindings_source ON obsidian_import_bindings(source_id);
```

* 语义：`source_id` = 来源身份；`display_name` 只是 UI 提示，**任何身份判定都不读它**
  （保证「目录改名不换身份」）。不存目录显示路径：重新授权后的路径由快照提供，
  换根走 `rebindPlan`。
* 升级路径：`AppConfig.databaseVersion` 16 → **17**；`upgradeSchema` 追加
  `if (oldVersion < 17) { await db.execute(createTableSql); }`，`createSchema` 里同步
  建该表（新装直接到 17）。**这是纯增量建表，无数据回填，事务边界是单条 DDL**。
  （若 A/C 认为不需持久化来源，§2 可整体退化为内存 Map——见 §2.3 备选。）
* 迁移本身用 `DatabaseService` 的既有 upgrade 通道，不引入新事务范式。

### 2.2 「不偷偷产生来源身份」（验收 §4）

* `prepare` **绝不写** `obsidian_import_sources`，也绝不写映射表。
* 来源行只在用户**明确确认**「这是新来源 / 复用已有来源」后由 UI 调
  `ObsidianSourceRegistry.register(sourceId: ...)` 建立；服务本身不造来源身份。
* `commit` 只登记映射（`saveBinding`），且**必须在笔记事务成功之后**：
  先写映射再写笔记，失败会留下「已导入」的假记录，重导直接被判成重复。
  映射登记失败只记 warning 诊断（笔记已入库，同 ID 重导仍会被判重复，不会产生副本）。
* 首次导入前 UI 需返回用户选择（新来源 or 选已有来源）；服务不提供 `needsSourceDecision`
  这种隐式信号——没有显式来源就没有可用的 `sourceId`，`prepare` 无从开始。

### 2.3 备选（若审查否掉建表）

来源身份放在用户显式选择后由调用方传入的 `sourceKey`（内存态、随会话存在），
不做持久化来源表。缺点：换设备/清缓存后无法自动认回同一来源，但**功能语义仍正确**
（用户每次选来源或新建）。默认走 §2.1，除非审查要求最小化。

## 3. 持久化服务职责（验收 5、6、7、8、9、10、12）

`ObsidianImportService`（B 独占）：

* **prepare 只读**：吃 A 的解析结果（`ParsedObsidianVault`：笔记列表 + 每条的
  `imagePaths` + frontmatter tags/aliases + 链接清单），**不碰 Markdown 正则**（验收 6）。
  产出 `plan`：每条 `PlannedNote(localId, title, content, imagePaths, relations,
  targetState)`。
  - 查重**全库**：`getExistingNoteIds(allIds)` 查**裸 notes 表**（含归档与稳定 ID 软删行），
    不依赖首页已加载列表（验收 5）。软删命中 → 记 `skippedDeleted`，**不复活**（验收 3）。
* **附件阶段在事务外**（同 Memos 范式）：复制到正式 `images/` 目录，正文保持图片出现
  位置，路径改写为 `images/<内容寻址名>`（复用 `contentAddressedAttachmentName`）。
  - 共享附件：同一源文件按**规范化源路径 / 实际字节**去重，**禁止按 basename 合并**
    （验收 §共享图片）；同名不同字节 → 内容寻址名不同 → 不会互相覆盖。
  - `createdFiles` 才可回滚；已存在的同名（复用）不删不重写。
  - 任一附件失败 → 该条 `imagePaths` 非空但缺图 → **默认不提交**该条，记入
    `failedSourceKeys`/缺图清单，其他合格记录继续（验收 8）。
* **提交（事务）**：
  - 一条 `runNoteWriteTransaction((txn) async {...}, shouldBumpRevision: (r) => r.inserted > 0)`。
  - 新笔记：`if (await _exists(txn, id)) { skipped++; } else { insert; insertedIds.add(id); }`
    （事务内复核，验收 9）。
  - 已有目标**只改 relations 列**，不整行覆盖正文（验收 9，用 `_appendIncomingRelations`
    同款：只 update `relations`，软删不补）。
  - 源端同路径改文**不自动覆盖**（验收 3）：目标已存在且正文不同 → 记 `skippedModified`，
    不写。
  - 失败整批回滚：`catch` 里 `discard(createdFiles 中未被 prepared 引用者)`，不碰旧文件
    与原 vault（验收 10）。
  - 修订号：`shouldBumpRevision = (r) => r.inserted > 0` → 零新增/失败不虚增（验收 10）。
* **返回 summary**：`inserted / skipped(duplicate|deleted|modified) / failed / missingImages /
  unresolvedLinks / unsupported / failedSourceKeys`，**半成功绝不报 completed**（验收 12）。
  字段名以 A 的 contract 为准，缺字段先报 A。

## 4. 事务边界与原子性（验收 §引用两侧原子性）

* 笔记行与其出边/入边关系在**同一事务**写：新笔记整列 `relations`，已存在目标仅追加入边。
* 只认本批真正插入的来源笔记发出的出边（`insertedIds.contains(...)`），避免对旧笔记
  造脏边（沿用 Memos 逻辑）。
* 磁盘失败 → 事务未开或已回滚；SQL 失败 → 不留半截笔记、不回填关系。

## 5. 重试与刷新（验收 11）

* `repair(failedKeys)`：只处理失败范围、稳定 ID 不变；补图重试只重跑缺图/失败的条。
* 刷新快照后支持重新绑定路径；源文变化要求**重新预览**（prepare 重新出 plan）。

## 6. 待 A 确认后才动手的项

1. A 的 contract 方法签名（prepare / commit / repair 的入参与返回类型）。
2. `ParsedObsidianVault` 字段名（尤其 `imagePaths`、`relations` 目标解析结果）。
3. 时间字段名单（created/updated）。
4. 是否需要 `pubspec.yaml` 提升 `yaml` 为直接依赖（A 独占，B 不碰）。

以上就绪前，本窗口只做：合成 vault 测试样本、附件复制/去重工具函数与其单测、
来源注册表的纯数据模型（不含 schema 落地）。

---

## 7. 首轮审查返修（BR-01…BR-05）

审查材料：`build/review/obs02_independent_review_test.dart`（plain-name
`Codex independent review`）。5 条样本已转成正式回归，落在
`test/unit/obsidian_import_service_test.dart` 的 `返修回归：独立审查样本` 组。

| 编号 | 缺陷 | 落地修复 |
| --- | --- | --- |
| BR-01 | 明确缺图（`missing` / 无落点）只在 commit 里被当作「不可复制」过滤，笔记仍写库并报 completed | prepare 阶段就拦截：`importImages` 开启时，`draft.media` 里非外链、非 unsupported、且 `resolvedRelativePath == null` 的引用记为 `imageMissing`（error），该条不进 drafts。外链与首版不支持的附件**不算缺图**，保留原文继续导入；`missingImages` 由 plan 诊断计数带进 summary。 |
| BR-02 | prepare 的 `fileUnreadable` 有了诊断却没有草稿，commit 只遍历草稿，失败范围凭空消失 | `_prepareFailedKeys(plan)` 只按 error 级 `fileUnreadable` / `imageMissing` 且带 `relativePath` 的诊断还原身份（不解析文案、不把空笔记与用户跳过当失败）；这些 key 无条件进 summary。它们没有草稿，重试要按 key 重新 `prepare`（测试覆盖「补文件后按 key 重读」）。 |
| BR-03 | 目标条失败时，来源条仍把链接改写成目标的本地 ID 并存 REFERENCES，形成悬空引用 | 正文改写与关系写入都移进事务内，并以**最终活动目标集合**裁决：本批成功插入的 ID + 事务内复查「存在且未软删」的目标。只有活动目标才改写成 `[[localId?...]]` 与双向关系；失败/跳过且不存在/已软删的目标保留原文并记 `linkMissing` warning。 |
| BR-04 | 清理只认本轮 insertedIds，会删掉已有笔记仍在引用的内容寻址文件 | `_discardUnreferenced` 不再看 insertedIds：它扫描库里所有 `content LIKE '%images/%'` 的行，按 basename 核对实际引用后再交给 `rollbackCreatedAttachments`；成功、全跳过、事务异常三条路径共用同一判断。回收站行也算引用（保守，不删）。同一服务实例的 commit 通过 `_commitQueue` 串行，避免并发导入在「检查—删除」之间互相踩踏。 |
| BR-05 | 复用只看「存在且长度相同」，等长坏文件被静默复用 | `persistObsidianAttachments` 复用前读回字节逐字节比对（`_sameBytes`）；不一致直接记 failure（不覆盖、不复用），让该条走失败路径。 |

可保留口径（本轮未改）：来源由用户显式 `register`、prepare 只读、commit 不生成来源；
笔记事务成功后 `saveBinding`，映射登记失败只告警并保留真实新增计数；`importAll`
首版不覆盖；v17 纯增量建表。

## 8. 第二轮衔接返修（BRR-01…BRR-03）

审查材料：`build/review/obs02_r1_remaining_review_test.dart`，plain-name「Codex second review」。
三条样本已转为正式回归，见 `test/unit/obsidian_import_service_test.dart` 的
「返修回归：第二轮衔接样本」；旧实现（`767ea97`）上该组 8 条全红，修复后全绿。

核心决定：**被拦下的记录不离开 `plan.drafts`。** 读不出来的文件保留一条空草稿占位
（身份、相对路径、`fileFingerprint`，外加 error 级 `fileUnreadable` 诊断）；明确缺图的
记录保留原草稿并加 error 级 `imageMissing` 诊断。commit 用诊断判定 `blockedKeys` 跳过写库，
但计划本身仍能回答「这些身份失败过」，于是 `rebindPlan` 能核对指纹、
`retrySourceKeysAfterRebind` 能算出重试集合、`prepare(onlySourceKeys: ...)` 能重新解析。
公开重试流程因此不用扩展 A 的共享契约。

| 编号 | 缺陷 | 落地修复 |
| --- | --- | --- |
| BRR-01 | prepare 把缺图记录移出 drafts，补图后 rebind/重试集合为空，公开流程断链 | 缺图与读失败都保留草稿（占位或原草稿）+ error 诊断；commit 按 `_blockedKeys(plan)` 跳过并计入 `failedSourceKeys`；占位草稿只有指纹，文件补回后按 key 重读。源文指纹变了 `rebindPlan` 仍要求重新预览。 |
| BRR-02 | `importImages=false` 时 commit 仍收集 failedRefs 跳过记录 | 两端语义统一：prepare 只在 `importImages` 时判缺图；commit 只在 `importImages` 时才收集媒体、复制与计缺图；关闭时正文原样保留图片语法、不落盘、不失败。 |
| BRR-03 | 已存在 / 软删记录因源附件缺失被判失败 | 判重在 prepare 里先按稳定 ID 完成（`duplicates` 不参与缺图判定）；commit 只对本次待导入的记录复制附件与计缺图，重复与用户跳过都不计失败。 |

未改：事务内活动目标裁决、全库实际引用保护、`_commitQueue` 实例内串行、等长坏文件校验。
