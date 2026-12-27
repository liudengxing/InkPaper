# InkPaper WebDAV 跨设备同步设计（InkPaper Sync Protocol v1）

> 适用分支：`main`（Android + Windows 双端共享引擎）
> 实现文件：`lib/services/webdav_folder_sync.dart`（同步引擎）、`lib/services/webdav_service.dart`（复用通信层）
> 测试覆盖：4 组 WebDAV 测试套件（**70/70 通过**），含 `webdav_folder_sync_test.dart`、`webdav_http_integration_test.dart`、`webdav_sync_optimizations_test.dart`、`webdav_auto_sync_scheduler_test.dart` 等
> 最后更新：`2026-12-27`

## 1. 背景与目标

- Android 与 Windows 两端都需要读写同一份笔记库，两端都可能离线修改。
- 第一阶段统一用**用户自己的 WebDAV 服务**做数据交换空间，不引入 CloudBase / 自建服务器 / S3 / 独立账号。
- 硬约束：不允许静默丢数据；不能把 SQLite 数据库文件或整包 ZIP 直接互相覆盖。

## 2. 备份与同步的区别

| 能力 | 旧实现（备份/恢复） | 新实现（双向同步） |
| --- | --- | --- |
| 入口 | `WebDavSyncEngine.backup()/restore()`（`AppProvider.backupWithWebDav()/restoreFromWebDav()`） | `WebDavFolderSyncEngine.sync()`（`AppProvider.syncWithWebDav()`） |
| 形态 | 单文件 `${fullSyncPath}notes.json`（gzip JSON 整包）+ `resources/` 内容寻址附件；另有整库 ZIP 备份 | `${fullSyncPath}sync/` 目录：`manifest.json` 提交点 + 16 分片 gzip 快照 + 单条增量 `notes/` + `asset_bundles/` / `assets/` + `trash/`（含 `versions/`） |
| 方向 | 单向上传 / 从远端合并恢复 | 三方合并的双向同步（上传 + 下载 + 传播删除） |
| 冲突 | 按 `updatedAt` 覆盖，只计数不保留 | 两边都改时保留两个版本（本机原笔记 + 对方版本另存「冲突副本」） |
| 删除 | 不传播删除 | 传播删除：manifest 记墓碑、远端文件移入 `trash/` 归档、对端进「最近删除」可恢复 |
| 设备标识 | 无 | 每个安装实例生成 UUID v4 设备 ID（首次同步时创建） |

旧引擎**保留不动**：设置页的手动「立即备份」「从 WebDAV 恢复」与旧 `notes.json` 备份完全兼容；旧备份文件（`notes.json`、ZIP）不会被新同步触碰。定时自动同步（启动时 / 定时，`AppProvider._performWebDavBackup()`）在 **Android 与 Windows 双端**已统一走双向 `syncWithWebDav()`。

## 3. 远端目录结构

```
<fullSyncPath>/                       例：/InkPaper/
├── notes.json                        （旧备份，新同步不读不写）
├── resources/                        （旧备份附件，新同步不读不写）
└── sync/
    ├── manifest.json                 （提交点：远端当前所有笔记的指纹与状态）
    ├── snapshots/
    │   └── <0-f>.json.gz             （16 路哈希分片 gzip 快照，按 sha1(noteId)[0] 分片）
    ├── snapshot.json.gz              （历史遗留整包快照，仅保留只读兼容回退）
    ├── devices/<deviceId>.json       （设备信息：名称、平台、最后同步时间、版本）
    ├── notes/<noteId>.json           （日常增量：活动笔记的完整内容）
    ├── trash/
    │   ├── <noteId>.json             （被删除笔记的最后一份内容归档，可人工恢复）
    │   └── versions/<noteId>/
    │       └── <rev>-<hash>.json     （覆盖前历史版本归档，7 天低频 GC 清理 >180 天记录）
    ├── asset_bundles/
    │   └── bundle_*.zip              （批量打包的小附件 zip：≥10 个且单文件 ≤2 MB，单包 ≤16 MB）
    └── assets/<sha1前24位><扩展名>    （大文件或增量单文件附件，按内容寻址）
```

所有文本文件为 UTF-8 JSON；写文本统一走现有 `WebDavService.uploadFile()`（gzip 后上传，下载自动识别；远端文件是合法 HTTP 资源，任何 WebDAV 客户端都可访问）。快照与附件走流式传输，避免整库或大附件常驻内存。

## 4. 数据格式

### 4.1 `manifest.json`

```json
{
  "protocol": 1,
  "updatedAt": "2026-12-20T02:00:00.000Z",
  "updatedBy": "<deviceId>",
  "devices": {
    "<deviceId>": { "name": "PC-A", "platform": "windows", "lastSyncAt": "...", "appVersion": "1.1.159" }
  },
  "notes": {
    "<noteId>": {
      "hash": "<sha1>", "updatedAt": "...", "deleted": false,
      "deletedAt": null, "deviceId": "<最后修改设备>", "rev": 3
    }
  }
}
```

- `protocol` 为协议版本。若远端 `protocol` 大于本端支持的版本，同步直接抛 `WebDavSyncProtocolException` 并**放弃写入**，避免旧客户端写坏新数据。
- `notes` 的键按字典序输出，内容确定性，便于 diff。

### 4.2 `notes/<noteId>.json`

```json
{
  "protocol": 1, "id": "<noteId>",
  "content": "正文 Markdown（含 ![图片](file://...) 与 [📎](file://...) 引用）",
  "createdAt": "...", "updatedAt": "...",
  "tags": ["工作"], "isPinned": false, "reminderTime": null,
  "deleted": false, "deletedAt": null,
  "hash": "<sha1>", "deviceId": "<写入设备>", "rev": 3,
  "assets": [{ "ref": "file://C:\\Users\\...\\images\\a.png", "name": "<24位sha1>.png", "size": 12345, "bundle": "bundle_xxx.zip" }]
}
```

- `SyncAssetRef.bundle` 为可选字段：若附件已被打入 `sync/asset_bundles/bundle_*.zip`，则优先从对应 zip 解包；缺省或解包失败时回退读取 `sync/assets/<name>`。
- **打包隔离**：仅存在于 `asset_bundles/` 的附件（`bundledAssets`）**不会**被混入独立 `remoteAssets` 集合；日常增量编辑含已打包附件的笔记时，直接复用已有 `bundle` 引用，避免重复上传。
- 时间统一写 UTC ISO8601（`toUtc().toIso8601String()`），避免跨时区比较漂移。
- `id` 直接沿用本地笔记主键（uuid 或 `local_...`），两端对同一篇笔记用同一个 id，不需要额外映射表。

### 4.3 本机状态文件 `%APPDATA%/com.didichou/InkPaper/sync/state.json`（Android 为应用文档目录下 `sync/state.json`）

```json
{
  "protocol": 1, "deviceId": "<uuid v4>", "deviceName": "PC-A", "platform": "windows",
  "appVersion": "1.1.159", "lastSyncAt": "...",
  "lastManifestEtag": "\"etag-value\"",
  "lastManifestMtime": "2026-12-27T07:00:00.000Z",
  "lastGcAt": "2026-12-25T00:00:00.000Z",
  "notes": { "<noteId>": { "baseHash": "<本机指纹>", "remoteHash": "<远端指纹>", "syncedAt": "..." } },
  "conflicts": [ { "noteId": "...", "conflictCopyId": "...", "kind": "both_edited", "deviceId": "...", "at": "...", "message": "..." } ]
}
```

- `lastManifestEtag` / `lastManifestMtime`（可选）：用于 0 字节 `manifest.json` 变更检测短路。
- `lastGcAt`（可选）：记录上次远端 `trash/versions/` 清理时间，确保按 7 天低频窗口触发。
- 同目录下维护 `.pending/` 本地写意图目录：在远端写入或断点恢复前落盘待处理意图，同步中断或限流暂停后下次自动按节奏恢复，并在HTTP `503`/`429` 时优雅暂停。
- `deviceId` 首次同步时用 `uuid v4` 生成并持久化，每台设备唯一。
- `baseHash` 是**上次同步完成后本机笔记的指纹**（图片引用本地化后本机指纹可能与远端不同，所以基线与远端清单分开记）。
- `conflicts` 只保留最近 30 条，可通过 `readSyncConflictLog()` 读取。

## 5. 指纹（哈希）算法

- 活动笔记：`sha1(jsonEncode({ "c": content, "p": isPinned, "t": 排序后的标签, "r": reminderTime?.toUtc().toIso8601String() }))`。
  - 标签一律用 `Note.extractTagsFromContent(content)` 从正文重新提取，不依赖可能未回填的 `note.tags` 字段。
  - 不含时间戳：两端内容语义一致就得到相同指纹。
- 已删除笔记（墓碑）：`sha1("DELETED|" + noteId)`，只与 id 有关，避免删除时间字符串在各设备间解析出不同时区偏移导致指纹漂移。
- 附件文件：`sha1(文件字节)` 前 24 位 + 原扩展名（扩展名非法时回退 `.bin`），按内容寻址，内容相同即跳过上传。

## 6. 同步流程与性能优化机制

每次 `sync()` 的完整流程：

1. 校验 WebDAV 配置有效；读取（或创建）本机 `state.json`。
2. **0 字节 `manifest.json` 快速无变更短路**：先通过 `getFileInfo()` 检查远端 `manifest.json` 的 `eTag` / `mTime`；若与 `state.json` 记录一致且本地无未提交变更/无 `.pending` 写意图，直接跳过拉取与遍历。
3. **`.pending` 写意图恢复**：检查本地 `.pending/` 目录中未完成的上传意图，按节奏补传；若遇到 HTTP `503`/`429`，立即优雅暂停并保留意图等待下次续传。
4. **首次同步前**把整库 `exportNotesToJson()` 写到 `<数据目录>/sync/backups/pre_sync_<时间戳>.json`（本地备份失败只记错误不阻断，且错误会进入结果）。
5. 尝试创建 `sync/notes|devices|trash|assets|snapshots|asset_bundles/` 目录（已存在会被服务端拒绝，忽略）。
6. 下载 `sync/manifest.json`（不存在视为首次同步；协议版本过高直接中止）。
7. **分片低内存扫描**：通过 `DatabaseService.getNotesPage` 以 **500 行/页** 分块扫描本地笔记摘要，按需懒加载完整 `Note`（`getNoteByIdIncludingDeleted`），**零 SQLite Schema 改动**，避免大库启动同步时内存飙升。
8. **批量分片快照上传/下载**（`snapshotThreshold = 20`）：当待传/待拉笔记数达到阈值时，按 `sha1(noteId)[0]` 归入 16 个分片 `sync/snapshots/<0-f>.json.gz`（读取时兼容旧版 `sync/snapshot.json.gz`）。标准 WebDAV 并行度 **3**，坚果云串行 **1**。
   - 配套**容错附件打包**（`assetBundleThreshold = 10`）：对 `>= 10` 个且单文件 `<= 2 MB` 的小附件打包为 `sync/asset_bundles/bundle_*.zip`（单包 `<= 16 MB`）；单个附件发生非 `503` 错误时跳过该附件而不中止整批快照上传。
9. **日常增量同步与坚果云低请求模式**：小批量改动直接写 `sync/notes/<id>.json`。
   - `manifestDirty` 标记：批量快照上传完成后若无额外增量改动，跳过重复写 `manifest.json`。
   - **检查点批处理**：每处理 **30** 条（坚果云）/ **40** 条（标准 WebDAV）保存一次检查点状态与 `manifest.json`。
   - **坚果云低请求模式**：自动跳过上传前冗余 `GET` 探测与 `verifyBodies` 回读校验，最大限度节省请求配额。
10. 对「本地 ∪ 远端 manifest ∪ 本机状态」的所有 noteId 逐条执行三方合并（单条异常只计错误并继续下一条）：

| 本地 | 远端 | 条件 | 动作 |
| --- | --- | --- | --- |
| 无 | 有（活动） | — | 下载并在本地新建（含附件本地化） |
| 无 | 有（墓碑） | — | 忽略，只记录基线 |
| 有（删除） | 无 | 状态里曾有基线 | 补写墓碑（防止对端复活） |
| 有（活动） | 无 | — | 上传 |
| 任一方 | 任一方 | 指纹相同 | 对齐基线 |
| 活动 | 活动 | 都没变（`!changedLocal && !changedRemote`） | 跳过（含图片引用本地化导致的「指纹天然不同但未修改」） |
| 活动 | 活动 | 只有本地变 | 上传 |
| 活动 | 活动 | 只有远端变 | 下载应用 |
| 活动 | 活动 | 两边都变 / 无基线且不同 | **冲突**：本地版本继续作为原笔记上传；远端版本另存为冲突副本并立即上传 |
| 删除 | 活动 | 远端未变且已有基线 | 传播墓碑（归档到 `trash/` → 删 `notes/` 文件 → manifest 标删除） |
| 删除 | 活动 | 远端有修改 / 无基线 | **冲突**：保留对方修改，恢复本地并应用远端版本 |
| 活动 | 删除 | 本地未变且已有基线 | 本地 `softDeleteNote`（进入「最近删除」可恢复） |
| 活动 | 删除 | 本地有修改 / 无基线 | **冲突**：保留本机修改并重新上传（覆盖墓碑） |
| 删除 | 删除 | — | 对齐基线 |

其中 `changedLocal = 本地指纹 != 状态.baseHash`，`changedRemote = manifest 指纹 != 状态.baseHash`。

11. **自动快照压缩与低频 GC**：
    - 当增量散落文件积累达到 `compactionThreshold = 300` 时自动触发快照压缩合并（单轮按节奏上限控制：坚果云 **60** / 标准 WebDAV **300**）。
    - 每 **7 天** 低频执行一次 `trash/versions/` 过期归档清理（删除 > **180 天** 的历史版本，单轮上限坚果云 **20** / 标准 WebDAV **100**）。
12. 清理超过保留期（180 天）且本地不存在、本轮未改动的墓碑条目。
13. 写 `devices/<deviceId>.json`，最后按 `manifestDirty` 写 `manifest.json` —— **manifest 是提交点**：所有笔记文件先落盘，manifest 最后写；单条笔记上传失败时其 manifest 条目不会被推进，基线也不推进，下次同步自动重试。
14. 保存本机 `state.json`（基线 + 冲突日志，原子写：先写 `.tmp` 再 rename）。
15. **限流重试与静默续传**：
    - `runWebDavWithRetry` 对 HTTP `503`/`429` 执行指数退避重试（最多 **5 次**，`1s -> 16s`）。
    - 重试耗尽后以 `rateLimited: true` 优雅暂停，前端展示可见内联进度条与持久化 `WebDavTransferResult` 结果卡片（含 `operation: 'sync'`、`downloaded`、`deleted`、`conflicts`、`rateLimited` 字段）。
    - 进入 **25 分钟静默后台冷却自动续传**（Android 与 Windows 共享调度；冷却期内 `DesktopShell` 不会高频发起短周期重试）。
16. **一致性检查**：本轮 touched 的笔记重新从数据库读回，比对指纹与 manifest / 基线；不一致计入 `errors` 与 `errorSamples`。

## 7. 冲突处理

- 不做「按时间戳无条件覆盖」。两边都修改同一篇笔记时：
  - 本机版本保留原 noteId，并作为该 noteId 的远端新版本上传；
  - 对方（远端）版本在本机新建一条笔记（新 uuid），正文开头加引用块
    `> ⚠️ 同步冲突副本：本机与「<对方设备名>」的修改发生冲突，这里保留的是对方的版本（<时间>）。`；
  - 冲突副本立即上传，随后同步到其它设备；
  - 在 `state.json` 的 `conflicts` 里记一条 `{noteId, conflictCopyId, kind: both_edited, deviceId, at, message}`。
- 「删除 vs 修改」按「保留修改」原则处理并记录冲突（`delete_vs_edit` / `edit_vs_delete`），不会静默丢修改。
- 冲突副本无法落盘时（例如磁盘错误）仍会保留本机版本上传，并在冲突日志的 `message` 中注明原因，同时计入错误。

## 8. 删除机制

- 本地删除本来就是软删（`rowStatus='DELETED'` + `deletedAt`），同步把软删行当作「墓碑」参与对比。
- 传播删除时：先把最后一份内容归档到 `sync/trash/<noteId>.json`，再删除 `sync/notes/<noteId>.json`，最后在 manifest 里写 `deleted: true, deletedAt, hash=deletedNoteHash(id)`。任何一步失败都不会导致「远端文件没了但也没归档」：归档失败只记错误，文件与墓碑仍按流程处理。
- 对端收到墓碑且本地未改：`softDeleteNote(id, deletedAt: 远端 deletedAt)` → 进入「最近删除」，用户可在「最近删除」恢复。
- 墓碑保留 180 天后在 manifest 中清理（`trash/` 归档不自动删除）。
- 同步过程**不会**物理删除本地任何笔记；也不会在用户不知情的情况下删除远端活动文件（只有传播本地已发生的删除时才会把对应笔记移入 `trash/`）。

## 9. 附件（图片 / 附件）同步

- 正文里的 `file://...` 引用由 `extractLocalFileRefs()` 提取；文件存在且大小在 `(0, 64MB]` 内则参与同步：按内容寻址上传到 `sync/assets/<sha1前24位><ext>`（远端已存在同名文件则跳过），并在笔记文件的 `assets` 里记 `{ref, name, size}`。
- 对端下载笔记时逐个下载 `assets/<name>` 到自己的图片目录，文件名为 `sync_<name>`（内容寻址，天然去重），然后把正文里的原始 `ref` 全部替换为 `file://<本机路径>`。
- 资源下载失败不阻断笔记正文同步（该引用保持原样，并计入 `errors`）。
- 超过 64MB 或本地不存在的引用计入 `resourcesUnavailable`，只同步正文。
- 新同步下载的附件落在 `<数据目录>/images/sync_<name>`；Android 端旧备份的 `resources/` 目录与本机制互不影响。

## 10. 同步触发方式

- **手动同步**：
  - 桌面端：左侧导航底部同步卡片按钮（`DesktopShell._syncNow()` → `AppProvider.syncWithWebDav()`）；
  - 设置页（Android / Windows 共用）：`webdav_settings_screen.dart` →「操作」→「双向同步」。
- **自动同步**：沿用原有「自动备份」定时器与「每次启动 / 15 分钟 / 30 分钟 / 1 小时」策略（`AppProvider._startWebDavAutoBackup()`）；`_performWebDavBackup()` 在 **Android 与 Windows 双端**统一调用 `syncWithWebDav()`（文件级双向同步），并受 **25 分钟限流冷却自动续传**保护。
- **结果与进度展示**：同步过程提供可见内联进度条，完成后展示持久化 `WebDavTransferResult` 卡片（`operation: 'sync'`、`downloaded`、`deleted`、`conflicts`、`rateLimited`）。
- **编辑防抖**：桌面编辑器输入停止 900ms 后才把正文落库；同步本身不会在每次输入字符时触发，只在保存后由手动 / 自动策略触发，不会每次字符都上传。
- **并发保护**：`AppProvider._webDavTransferActive` 与 `WebDavFolderSyncEngine._running` 双重防并发；同步进行中再次触发会直接返回/报错，不会交叉写。
- **失败重试**：单条失败不影响其它笔记；失败条目基线未推进，下次同步自动重试；整体网络错误由调用方提示，不会留下「半提交」的 manifest。

## 11. 安全策略

1. **密码存储**：沿用原有 `PreferencesService.saveWebDavPassword()`（`flutter_secure_storage`，Windows 下由系统凭据存储保护）；SharedPreferences 里的 `webdav_config` 不包含密码；同步日志不输出密码、不输出正文。
2. **首次同步前本地备份**：见 §6 第 1 步。
3. **不无声覆盖**：任何下载写入本地前先校验远端笔记文件指纹（内容 + manifest 一致才应用）；不一致计错误跳过该条。
4. **不无声删除**：删除只通过墓碑传播，且有 `trash/` 归档与本地「最近删除」兜底。
5. **提交点语义**：manifest 最后写；单条失败不推进该条基线；全量失败不会出现 manifest 指向不存在内容的情况。
6. **协议版本保护**：远端协议版本更高时拒绝写入。
7. **可观测**：同步过程写 `Log.custom('WebDavSync')` 日志（完成统计、每条错误、首次同步前备份路径）；返回的 `SyncStats` 提供 `uploaded / downloaded / deleted / conflicts / errors / errorSamples / resourceUploaded / resourceSkipped / resourcesUnavailable`。
8. **同步完成后一致性检查**：见 §6 第 11 步。

## 12. 核心优势

1. **零自建后端、通用 WebDAV 兼容**：复用用户自己的坚果云 / Nextcloud / 自建 WebDAV，不绑定专有云或独立账号。
2. **首次同步请求量降低 99%+**：16 路哈希分片 gzip 快照 + 小附件批量 zip 打包（`>= 10` 个且 `<= 2 MB`），把数千篇笔记与小图初始化从数千次 HTTP 请求压缩到数十次。
3. **日常增量与轮询极轻**：`notes/<id>.json` 单条增量 + `getFileInfo()` 的 `eTag`/`mTime` 0 字节 `manifest.json` 短路，无变更轮询几乎零开销。
4. **高数据安全与零数据库侵入**：三方合并 + 冲突双版本保留 + `trash/versions/` 覆盖前归档 + 首次同步前整库备份 + `.pending/` 写意图恢复 + 协议版本门禁；且全程通过 500 行分页扫描与按需懒加载实现，**无需改动 SQLite Schema**。
5. **Android 与 Windows 统一引擎与体验**：双端共用同一套同步内核、限流退避（`503`/`429`）、持久化结果卡片与 25 分钟静默冷却续传调度。

## 13. 当前局限与权衡

1. **无服务端原子锁**：通用 WebDAV 不提供事务或分布式锁，极端并发写入下依赖乐观并发（`manifest.json` 提交点与下次同步冲突检测），而非强一致锁。
2. **坚果云物理配额上限**：坚果云免费/常规账号约 `600 req / 30 min` 请求配额仍为物理瓶颈；超大规模首次同步需配合 25 分钟冷却分批完成。
3. **`manifest.json` 线性增长**：当笔记库达到 `20,000+` 条时，单文件 `manifest.json` 的体积与解析耗时将随条目数线性上升（目前靠 gzip 压缩缓解）。
4. **附件目录保守无 GC**：为避免误删跨版本引用，`assets/` 与 `asset_bundles/` 当前不做自动垃圾回收；仅对 `trash/versions/` 执行 7 天低频清理（>180 天）。
5. **非实时推送**：基于定时轮询 + 编辑防抖 + 手动触发，不采用 WebSocket / 长连接实时推送。
6. **双端需同步发版**：16 分片快照与 `asset_bundles/` zip 格式要求 Android 与 Windows 客户端协同升级，旧版本仅能识别单文件 `notes/<id>.json` 与遗留 `snapshot.json.gz`。

## 14. 当前实现状态

| 项目 | 状态 | 说明 |
| --- | --- | --- |
| 复用 `WebDavService` 通信层 | ✅ 已完成并验证 | 未新增 HTTP / WebDAV 依赖 |
| 统一同步数据格式（协议 v1 + 16 分片 + zip 打包） | ✅ 已完成并验证 | 4 组 WebDAV 测试套件 **70/70 通过** |
| 设备标识 | ✅ 已完成并验证 | `state.json.deviceId`，`devices/<id>.json` |
| 变更追踪（基线指纹 + eTag/mTime 短路） | ✅ 已完成并验证 | 含 `.pending/` 写意图恢复与检查点批处理 |
| 冲突检测 + 双版本保留 | ✅ 已完成并验证 | 含 `trash/versions/` 覆盖前版本归档 |
| 删除墓碑 + 归档 + 最近删除 | ✅ 已完成并验证 | 含 7 天低频 `trash/versions/` GC（>180 天） |
| 图片 / 附件同步（内容寻址 + 批量 zip） | ✅ 已完成并验证 | `bundledAssets` 隔离，单附件非 503 错误不阻断快照 |
| 坚果云低请求模式 + 限流退避 + 25 分钟静默续传 | ✅ 已完成并验证 | 进度条 + 持久化 `WebDavTransferResult` 卡片 |
| 双端定时自动双向同步 | ✅ 已完成 | Android 与 Windows 统一走 `AppProvider._performWebDavBackup()` → `syncWithWebDav()` |
| 冲突解决 UI（对比 / 合并 / 选择保留） | ⏳ 下一阶段 | 当前已有冲突副本 + 冲突日志；无图形化对比合并界面 |
| 远端 `trash/` 恢复 UI | ⏳ 下一阶段 | 归档文件已在远端，需手工下载或用 WebDAV 客户端还原 |
| 真实第三方 WebDAV 端到端大规模实跑 | ⚠️ 待持续验证 | 本机回环 HTTP 集成与单测已通过，不同服务商（坚果云/Nextcloud）差异持续跟踪 |

## 15. 下一阶段计划

1. 在坚果云 / Nextcloud 等真实第三方 WebDAV 服务上持续验证 Windows ↔ Android 双端大规模联调（首传分片、限流冷却续传、冲突与删除恢复）。
2. 冲突解决界面：列出冲突日志，允许用户对比两版并选择保留 / 合并。
3. 远端 `trash/` 的图形化恢复入口。
4. 评估 `20,000+` 条笔记规模下的 `manifest.json` 分片或增量索引方案。
5. 大附件策略：当前超过 64MB 的引用只同步正文；后续可做按需直传或分块上传。