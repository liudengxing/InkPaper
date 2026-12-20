# InkPaper WebDAV 跨设备同步设计（InkPaper Sync Protocol v1）

> 适用版本：`feature/windows-desktop`（InkPaper 1.1.158+10261）
> 实现文件：`lib/services/webdav_folder_sync.dart`（新引擎）、`lib/services/webdav_service.dart`（复用通信层）
> 测试文件：`test/unit/webdav_folder_sync_test.dart`（9 个用例，全部通过）

## 1. 背景与目标

- Android 与 Windows 两端都需要读写同一份笔记库，两端都可能离线修改。
- 第一阶段统一用**用户自己的 WebDAV 服务**做数据交换空间，不引入 CloudBase / 自建服务器 / S3 / 独立账号。
- 硬约束：不允许静默丢数据；不能把 SQLite 数据库文件或整包 ZIP 直接互相覆盖。

## 2. 备份与同步的区别

| 能力 | 旧实现（备份/恢复） | 新实现（双向同步） |
| --- | --- | --- |
| 入口 | `WebDavSyncEngine.backup()/restore()`（`AppProvider.backupWithWebDav()/restoreFromWebDav()`） | `WebDavFolderSyncEngine.sync()`（`AppProvider.syncWithWebDav()`） |
| 形态 | 单文件 `${fullSyncPath}notes.json`（gzip JSON 整包）+ `resources/` 内容寻址附件；另有整库 ZIP 备份 | `${fullSyncPath}sync/` 目录：一条笔记一个文件 + `manifest.json` 提交点 + `assets/` + `trash/` |
| 方向 | 单向上传 / 从远端合并恢复 | 三方合并的双向同步（上传 + 下载 + 传播删除） |
| 冲突 | 按 `updatedAt` 覆盖，只计数不保留 | 两边都改时保留两个版本（本机原笔记 + 对方版本另存「冲突副本」） |
| 删除 | 不传播删除 | 传播删除：manifest 记墓碑、远端文件移入 `trash/` 归档、对端进「最近删除」可恢复 |
| 设备标识 | 无 | 每个安装实例生成 UUID v4 设备 ID（首次同步时创建） |

旧引擎**保留不动**：Android 端设置页的「立即备份」「从 WebDAV 恢复」与旧 `notes.json` 备份完全兼容；旧备份文件（`notes.json`、ZIP）不会被新同步触碰。桌面端自动同步任务（启动时 / 定时）改走新引擎（`AppProvider._performWebDavBackup()` 在桌面分支调用 `syncWithWebDav()`），移动端自动备份行为不变。

## 3. 远端目录结构

```
<fullSyncPath>/                       例：/InkPaper/
├── notes.json                        （旧备份，新同步不读不写）
├── resources/                        （旧备份附件，新同步不读不写）
└── sync/
    ├── manifest.json                 （提交点：远端当前所有笔记的指纹与状态）
    ├── devices/<deviceId>.json       （设备信息：名称、平台、最后同步时间、版本）
    ├── notes/<noteId>.json           （活动笔记的完整内容）
    ├── trash/<noteId>.json           （被删除笔记的最后一份内容归档，可人工恢复）
    └── assets/<sha1前24位><扩展名>    （图片/附件的按内容寻址副本）
```

所有文本文件为 UTF-8 JSON；写文本统一走现有 `WebDavService.uploadFile()`（gzip 后上传，下载自动识别；远端文件是合法 HTTP 资源，任何 WebDAV 客户端都可访问）。附件走 `uploadFileFromPath()`（流式上传，不整文件进内存）。

## 4. 数据格式

### 4.1 `manifest.json`

```json
{
  "protocol": 1,
  "updatedAt": "2026-12-20T02:00:00.000Z",
  "updatedBy": "<deviceId>",
  "devices": {
    "<deviceId>": { "name": "PC-A", "platform": "windows", "lastSyncAt": "...", "appVersion": "1.1.158" }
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
  "assets": [{ "ref": "file://C:\\Users\\...\\images\\a.png", "name": "<24位sha1>.png", "size": 12345 }]
}
```

- 时间统一写 UTC ISO8601（`toUtc().toIso8601String()`），避免跨时区比较漂移。
- `id` 直接沿用本地笔记主键（uuid 或 `local_...`），两端对同一篇笔记用同一个 id，不需要额外映射表。

### 4.3 本机状态文件 `%APPDATA%/com.didichou/InkPaper/sync/state.json`（Android 为应用文档目录下 `sync/state.json`）

```json
{
  "protocol": 1, "deviceId": "<uuid v4>", "deviceName": "PC-A", "platform": "windows",
  "appVersion": "1.1.158", "lastSyncAt": "...",
  "notes": { "<noteId>": { "baseHash": "<本机指纹>", "remoteHash": "<远端指纹>", "syncedAt": "..." } },
  "conflicts": [ { "noteId": "...", "conflictCopyId": "...", "kind": "both_edited", "deviceId": "...", "at": "...", "message": "..." } ]
}
```

- `deviceId` 首次同步时用 `uuid v4` 生成并持久化，每台设备唯一。
- `baseHash` 是**上次同步完成后本机笔记的指纹**（图片引用本地化后本机指纹可能与远端不同，所以基线与远端清单分开记）。
- `conflicts` 只保留最近 30 条，可通过 `readSyncConflictLog()` 读取。

## 5. 指纹（哈希）算法

- 活动笔记：`sha1(jsonEncode({ "c": content, "p": isPinned, "t": 排序后的标签, "r": reminderTime?.toUtc().toIso8601String() }))`。
  - 标签一律用 `Note.extractTagsFromContent(content)` 从正文重新提取，不依赖可能未回填的 `note.tags` 字段。
  - 不含时间戳：两端内容语义一致就得到相同指纹。
- 已删除笔记（墓碑）：`sha1("DELETED|" + noteId)`，只与 id 有关，避免删除时间字符串在各设备间解析出不同时区偏移导致指纹漂移。
- 附件文件：`sha1(文件字节)` 前 24 位 + 原扩展名（扩展名非法时回退 `.bin`），按内容寻址，内容相同即跳过上传。

## 6. 变更追踪与合并决策

每次 `sync()` 的完整流程：

1. 校验 WebDAV 配置有效；读取（或创建）本机 `state.json`。
2. **首次同步前**把整库 `exportNotesToJson()` 写到 `<数据目录>/sync/backups/pre_sync_<时间戳>.json`（本地备份失败只记错误不阻断，且错误会进入结果）。
3. 尝试创建 `sync/notes|devices|trash|assets/` 目录（已存在会被服务端拒绝，忽略）。
4. 下载 `sync/manifest.json`（不存在视为首次同步；协议版本过高直接中止）。
5. 读本地全部活动笔记 + 软删笔记（`getNotes()` + `getDeletedNotes()`）建立本地快照。
6. 列出远端 `assets/` 已有文件（决定附件是否还需要上传）。
7. 对「本地 ∪ 远端 manifest ∪ 本机状态」的所有 noteId 逐条处理（单条异常只计错误并继续下一条）：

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

8. 清理超过保留期（180 天）且本地不存在、本轮未改动的墓碑条目。
9. 写 `devices/<deviceId>.json`，最后写 `manifest.json` —— **manifest 是提交点**：所有笔记文件先落盘，manifest 最后写；单条笔记上传失败时其 manifest 条目不会被推进，基线也不推进，下次同步自动重试。
10. 保存本机 `state.json`（基线 + 冲突日志，原子写：先写 `.tmp` 再 rename）。
11. **一致性检查**：本轮 touched 的笔记重新从数据库读回，比对指纹与 manifest / 基线；不一致计入 `errors` 与 `errorSamples`。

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
- **自动同步**：沿用原有「自动备份」定时器与「每次启动 / 15 分钟 / 30 分钟 / 1 小时」策略（`AppProvider._startWebDavAutoBackup()`）；`_performWebDavBackup()` 在桌面端改为调用 `syncWithWebDav()`（文件级双向同步），在 Android 上保持原有 `backupWithWebDav()` 自动备份。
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

## 12. 当前实现状态

| 项目 | 状态 | 说明 |
| --- | --- | --- |
| 复用 `WebDavService` 通信层 | ✅ 已完成并验证 | 未新增 HTTP / WebDAV 依赖 |
| 统一同步数据格式（协议 v1） | ✅ 已完成并验证 | `webdav_folder_sync_test.dart` SYNC-01 |
| 设备标识 | ✅ 已完成并验证 | `state.json.deviceId`，`devices/<id>.json` |
| 变更追踪（基线指纹） | ✅ 已完成并验证 | SYNC-01/02/09 |
| 冲突检测 + 双版本保留 | ✅ 已完成并验证 | SYNC-03（同一笔记两边离线修改） |
| 删除墓碑 + 归档 + 最近删除 | ✅ 已完成并验证 | SYNC-04、SYNC-05 |
| 图片 / 附件同步（内容寻址） | ✅ 已完成并验证 | SYNC-06（单测覆盖上传、下载、改写、去重） |
| 安全上传 / 下载 / 提交点 | ✅ 已完成并验证 | SYNC-07（坏文件隔离）、SYNC-08（协议版本拒绝）、SYNC-09（上传失败重试） |
| 手动同步入口（桌面 + 设置页） | ✅ 已完成 | 桌面壳 `_syncNow()`；`webdav_settings_screen.dart`「双向同步」行 |
| 桌面端启动 / 定时自动同步 | ✅ 已完成（代码路径） | `_performWebDavBackup()` 桌面分支走 `syncWithWebDav()`；真实 HTTP 协议层由本机回环假 WebDAV 集成测试覆盖（HTTP-01~05）；**未连接真实第三方 WebDAV 服务做端到端实跑** |
| Android 端接入双向同步 | ⚠️ 设置页已有「双向同步」入口 | 自动备份仍走旧行为；Android 与 Windows 之间的真实 WebDAV 端到端联调**未做**（本轮无可用 WebDAV 测试账号/服务） |
| 冲突解决 UI（对比 / 合并 / 选择保留） | ⏳ 下一阶段 | 当前已有冲突副本 + 冲突日志；无图形化对比合并界面 |
| 远端 `trash/` 恢复 UI | ⏳ 下一阶段 | 归档文件已在远端，需手工下载或用 WebDAV 客户端还原 |
| 笔记内附件引用跨设备「图片在副本中重复」问题 | ⚠️ 已知限制 | 冲突副本正文保留了对方原始 `file://` 引用列表中的 `assets`，下载时同样本地化；但若同一段内容在两台设备都带图，附件按内容寻址只存一份，不会膨胀 |

### 测试覆盖（`test/unit/webdav_folder_sync_test.dart`，9/9 通过）

- SYNC-01 首次同步：本地备份、设备标识、双向新增、幂等。
- SYNC-02 修改双向传播。
- SYNC-03 离线并发修改：冲突保留双版本，两端最终都有 A 版与 B 版，冲突日志落盘。
- SYNC-04 删除传播：墓碑、`trash/` 归档、对端进入最近删除且可恢复。
- SYNC-05 删除 vs 修改：不吞掉更晚的修改。
- SYNC-06 图片附件：内容寻址上传、对端下载改写本机路径、二次同步不重复上传。
- SYNC-07 笔记文件被篡改（指纹不一致）计错误但不影响其它笔记。
- SYNC-08 远端协议版本更高时拒绝写入，本地与远端保持原样。
- SYNC-09 单条上传失败：计错误、基线不推进、manifest 不包含新内容，重试后恢复。

说明：单测用内存版 `_FakeWebDavService`（与旧 `webdav_roundtrip_test.dart` 同构）+ 两套内存 SQLite 库模拟两台设备；HTTP 协议层由现有 `webdav_payload_test.dart` 与真实客户端覆盖。

### 真实 HTTP 链路集成测试（`test/unit/webdav_http_integration_test.dart`，5/5 通过）

为补上「引擎只跑过内存 fake 服务、没走真实 HTTP」的缺口，二轮新增进程内回环 `HttpServer`（绑定 `127.0.0.1:0`，覆盖 `HttpOverrides.global` 使测试里的真实网络请求不被 `flutter_test` 默认 Mock 拦截）实现最小 WebDAV 服务端；客户端侧全部是生产代码：`WebDavFolderSyncEngine` → `WebDavService` → `dio` / `webdav_client 1.2.2`。假服务支持 Basic 401 握手（`WWW-Authenticate: Basic`）、OPTIONS、PROPFIND（Depth 1 的 207 multistatus XML，首条为目录自身以适配 `skipSelf`）、MKCOL（201/405/409）、PUT（201/204/409）、GET/HEAD、DELETE（204/404）、COPY/MOVE（`Destination` 头），并统计各方法调用次数与未授权请求数。两台虚拟设备各自拥有独立的临时目录与内存 SQLite 库，连接同一假服务根地址 `http://127.0.0.1:<port>/`、账号 alice（凭据正确与错误两套）。

- HTTP-01 首次同步与幂等：A 上传 → B 下载 → A 再取回；断言请求覆盖 OPTIONS/MKCOL/PROPFIND/PUT/GET，MKCOL 建出 `/InkPaper/`、`/InkPaper/sync/` 及其 `notes/`、`devices/`、`trash/`、`assets/` 子目录，服务端落盘的 manifest 是 gzip（`1f 8b`）、解压后 protocol/notes/devices 结构正确，静默同步不重复 PUT 笔记文件。
- HTTP-02 并发冲突：两端离线改同一篇 → A 先上传；B 同步时经 HTTP 下载 A 版、计 1 次冲突并把 A 版另存为含「同步冲突副本」的独立笔记（原笔记保留 B 版），`readSyncConflictLog` 记录 `both_edited/noteId/conflictCopyId`；A 再同步后两端均持有 B 版与冲突副本；B 再次同步无新增上传/下载/冲突。
- HTTP-03 图片附件：`uploadFileFromPath` 走流式 PUT，原始 PNG 字节落到对端 `assets/sync_<sha1 前 24 位>.png`，对端下载后落盘到本机 `images/` 并改写正文中的 `file://` 引用。
- HTTP-04 删除传播：DELETE 活动文件、`trash/` 归档存在、manifest 墓碑字段（`deleted/deletedAt/hash`）正确，对端进「最近删除」且可恢复。
- HTTP-05 认证握手：首次 PROPFIND 返回 401 后客户端自动以 Basic 重试并通过 `testConnection`；探测文件被 PUT 后 DELETE 清理；错误密码返回 false。

局限：这是协议级集成测试，服务端是测试内自写的简化 WebDAV，不能替代对坚果云 / Nextcloud 等真实服务（分块上传、中文路径编码、重定向、自签证书等差异）的联调；真实第三方服务双端联调仍未做。

## 13. 下一阶段计划

1. 用真实 WebDAV（坚果云 / Nextcloud / 自建）做 Windows ↔ Android 双端端到端联调：首次同步、双向修改、离线冲突、删除恢复、带图笔记（本机回环假服务的真实 HTTP 链路已由 `webdav_http_integration_test.dart` 覆盖，见 §12）。
2. 冲突解决界面：列出冲突日志，允许用户对比两版并选择保留 / 合并。
3. 远端 `trash/` 的图形化恢复入口。
4. 同步状态展示：上次同步时间、冲突数、待重试条目的持久化提示。
5. 把 Android 端「自动备份」也切换为双向同步（需评估老用户 `notes.json` 备份的迁移与兼容），并补 Android 端集成测试。
6. 大附件策略：当前超过 64MB 的引用只同步正文；后续可做按需直传或分块上传。