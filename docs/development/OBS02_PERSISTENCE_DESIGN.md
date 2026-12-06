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
CREATE TABLE obsidian_import_sources (
  source_key   TEXT PRIMARY KEY,   -- 来源身份（稳定，非显示名）
  display_name TEXT,               -- 用户可改的展示名，仅展示，不参与 ID
  vault_path   TEXT,               -- 最近一次授权的目录显示路径，仅提示用
  created_at   INTEGER NOT NULL,
  last_used_at INTEGER
);
```

* 语义：`source_key` = 来源身份；`display_name`/`vault_path` 只是 UI 提示，
  **任何身份判定都不读它们**（保证「目录改名不换身份」）。
* 升级路径：`AppConfig.databaseVersion` 16 → **17**；`upgradeSchema` 追加
  `if (oldVersion < 17) { await db.execute(createTableSql); }`，`createSchema` 里同步
  建该表（新装直接到 17）。**这是纯增量建表，无数据回填，事务边界是单条 DDL**。
  （若 A/C 认为不需持久化来源，§2 可整体退化为内存 Map——见 §2.3 备选。）
* 迁移本身用 `DatabaseService` 的既有 upgrade 通道，不引入新事务范式。

### 2.2 「不偷偷产生来源身份」（验收 §4）

* `prepare` **绝不写** `obsidian_import_sources`。
* 仅在用户**明确确认**「这是新来源 / 复用已有来源」后，`commit` 成功路径内才 `upsert`
  该来源行；且该 upsert 与笔记事务**同一事务**提交（要么都成功、要么都不写）。
* 首次导入前 UI 需返回用户选择（新来源 or 选已有来源）；若缺该选择，`prepare` 报
  `needsSourceDecision`，不自行造 key。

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
