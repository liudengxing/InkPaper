# InkPaper Windows 桌面版交付文档

> 分支：`feature/windows-desktop`（由 `main@8a8d7cc` 检出；纸本审美改造轮已将 `main@de20c1b` cherry-pick 为 `3a3b9a3`）
> Worktree：`F:\VibeCoding Project\InkPaper-Windows`（与原仓库同一 Git 仓库，未 push、未合并到 `main`）
> 版本：`1.1.158+10261`
> 最后更新：2026-12-20

## 1. Windows 平台架构

保持**单 Flutter 项目、单 Git 仓库**。共享代码全部留在 `lib/` 原位置，平台差异集中到 `lib/platform/` 与 `lib/screens/desktop/`。

```
InkPaper-Windows/
├── android/                         Android 原生适配（未修改）
├── windows/                         Windows Runner（新增，flutter create 生成后定制）
│   ├── runner/main.cpp              窗口标题「InkPaper 小纸笔记」、初始 1360×860
│   ├── runner/win32_window.cpp      最小窗口 960×600（随 DPI 缩放）
│   └── runner/resources/app_icon.ico 由 assets/images/logo.png 生成（8108 字节）
├── lib/
│   ├── main.dart                    启动最早期 initializePlatformDatabase()；桌面直接进入主界面（跳过欢迎/隐私同意页）
│   ├── platform/                    ★新增：平台能力与适配
│   │   ├── platform_capabilities.dart   PlatformCapabilities.isDesktop/isWindows/hasSystemNotifications/hasNativeAlarmChannel...
│   │   ├── database_platform.dart / _io.dart / _stub.dart  initializePlatformDatabase() + resolvePlatformDatabaseDirectory()
│   │   └── app_storage.dart         应用数据目录/子目录解析
│   ├── screens/desktop/             ★新增：三栏桌面 UI（仅桌面路由使用）
│   │   ├── desktop_style.dart       DesktopTokens（尺寸/断点）、颜色、文字样式（纸本 token）
│   │   ├── desktop_paper.dart       ★纸本改造新增：纸本小菜单（showDesktopPaperMenu）、图标按钮、标签胶囊、空态
│   │   ├── desktop_settings_panel.dart ★纸本改造新增：从左缘抽出的设置目录面板（与设置首页同分组/行走纸本样式）
│   │   ├── desktop_shell.dart       三栏壳：导航 + 列表 + 编辑区、快捷键、同步状态条、设置工作区入口
│   │   ├── desktop_nav_panel.dart   左侧导航（全部/最近/收藏/标签树/待办/随机漫步/设置 + 同步卡片）
│   │   ├── desktop_note_list.dart   中间列表（标题/摘要/标签/时间/搜索结果/排序/多选删除）
│   │   ├── desktop_editor_pane.dart 右侧编辑器（标题、正文、格式工具、插入图片/附件、保存状态、元信息）
│   │   ├── desktop_note_text.dart   纯文本/Markdown 文本工具
│   │   ├── desktop_tag_tree.dart    标签树构建与渲染
│   │   └── desktop_tag_actions.dart 标签重命名/删除等操作
│   ├── services/
│   │   ├── webdav_folder_sync.dart  ★新增：WebDAV 文件级双向同步引擎（见 WEBDAV_SYNC_DESIGN.md）
│   │   └── （19 个文件小改，均为路径/平台适配，见 §2）
│   └── routes/app_router.dart       forStartup(provider)：桌面直接返回应用路由，不经过 AnalyticsConsent 欢迎页
├── test/
│   ├── unit/webdav_folder_sync_test.dart         ★新增 9 条（内存 fake 服务）
│   ├── unit/webdav_http_integration_test.dart    ★新增 5 条（回环 HTTP 假 WebDAV + 真实 WebDavService）
│   ├── unit/load_notes_from_local_paging_test.dart ★新增 2 条（分页收尾 / 删除后总数通知）
│   └── widget_tests/desktop_shell_test.dart      ★新增 10 条
└── docs/                            ★新增三份文档
```

### 1.1 共享代码范围

以下与 Android **完全共享同一份实现**，没有任何平台分支：

数据模型（`Note`、`Tag`、`Todo`、`Reminder` 等 `lib/models/`）、`AppProvider` 及全部 ChangeNotifier 状态、笔记 CRUD / 标签 / 搜索 / Markdown 处理 / 待办 / 回顾、AI 请求（HTTP，`lib/services/ai_*`）、导入导出服务（JSON/ZIP/Obsidian/Flomo/Memos 的解析与落库部分）、数据库业务逻辑与全部迁移（`DatabaseService`，schema 版本不变）、WebDAV 通信层（`WebDavService`）、WebDAV 同步引擎（`WebDavFolderSyncEngine`）、备份恢复、短语/设置等。

### 1.2 平台差异（全部经接口/适配器/集中判断）

| 差异点 | Android | Windows | 实现位置 |
| --- | --- | --- | --- |
| 数据库底层驱动 | 原生 `sqflite`（Android 插件） | `sqflite_common_ffi` + `sqlite3` FFI | `lib/platform/database_platform_io.dart`：仅在非 Android/iOS 时 `sqfliteFfiInit(); databaseFactory = databaseFactoryFfi;` |
| 数据库目录 | sqflite 默认（旧版本位置不变） | `%APPDATA%\com.didichou\InkPaper\database\notes.db` | `resolvePlatformDatabaseDirectory()` |
| 文件存储路径 | 应用文档目录下 `images/`、`attachments/` 等 | 同一套 `AppStorage` 基于 `getApplicationSupportDirectory()` 的 `images/`、`attachments/`、`sync/`、`backups/` | `lib/platform/app_storage.dart`；共享服务里的路径拼接改走它 |
| 系统提醒 / 通知 | AlarmManager + AlarmReceiver + native_alarm MethodChannel + flutter_local_notifications | **无系统级通知**；提醒数据照常保存，到点状态仅在应用内体现。`initializeNotificationService()` 整体 try/catch，失败不影响启动 | `PlatformCapabilities.hasSystemNotifications/hasNativeAlarmChannel`；相关服务懒加载 |
| 启动锁生物识别 | 指纹/人脸 | 退化为应用内密码（`hasBiometricLock=false`） | `lib/services/app_lock/biometric_auth.dart` |
| 应用内更新（下载 APK） | 支持 | 关闭（`hasInAppApkUpdate=false`，`startup_update_service.dart` 判断） | `PlatformCapabilities` |
| 系统分享 / 保存到相册 | 支持 | 不支持；用「打开所在文件夹 / 导出」替代 | `PlatformCapabilities` |
| 后台上报（analytics 上传 worker） | 支持 | 默认关闭 | `analytics_upload_worker.dart:23` |
| 文件/文件夹选择器 | `FilePicker` 移动端路径 | `FilePicker.platform` 桌面路径、`saveFile(bytes:)`；Flomo 桌面选单文件（不走目录会话），本地备份恢复在桌面走 `saveFile` | `local_backup_restore_screen.dart`、`flomo_import_screen.dart` |
| 打开本地 `file://` 附件 | 系统 Intent | `explorer.exe` / 默认程序 | `desktop_editor_pane.dart` |
| 主界面 | 原底部导航 + 各移动页面 | 桌面三栏 `DesktopShell`（宽 ≥1120 三栏，820–1120 收起导航为窄栏，<820 折叠为「列表 ⇄ 编辑」两栏） | `lib/screens/desktop/` |
| 启动流程 | 欢迎 / 隐私同意 → 主界面 | 直接进主界面（`AppRouter.forStartup` 桌面分支） | `lib/routes/app_router.dart` |
| 编辑区 | 原 `NoteEditor` 等移动组件 | `DesktopEditorPane`（标题 + Markdown 正文 + 格式工具 + 插入图片/附件 + 保存状态 + 元信息），输入 900ms 防抖落库 | `lib/screens/desktop/desktop_editor_pane.dart` |

`lib/` 中直接使用 `dart:io Platform.is*` 的代码共 14 处，均集中在上述适配点与桌面壳内；业务层统一问 `PlatformCapabilities`。

## 2. 主要修改文件

新增：

- `windows/`（Runner 工程 + `app_icon.ico`）
- `lib/platform/platform_capabilities.dart`、`database_platform.dart`、`database_platform_io.dart`、`database_platform_stub.dart`、`app_storage.dart`
- `lib/screens/desktop/desktop_style.dart`、`desktop_shell.dart`、`desktop_nav_panel.dart`、`desktop_note_list.dart`、`desktop_editor_pane.dart`、`desktop_note_text.dart`、`desktop_tag_tree.dart`、`desktop_tag_actions.dart`
- `lib/services/webdav_folder_sync.dart`
- `test/unit/webdav_folder_sync_test.dart`、`test/unit/webdav_http_integration_test.dart`、`test/unit/load_notes_from_local_paging_test.dart`、`test/widget_tests/desktop_shell_test.dart`
- `docs/windows/PROGRESS.md`、`docs/windows/WINDOWS_DESKTOP_DELIVERY.md`、`docs/sync/WEBDAV_SYNC_DESIGN.md`

修改（全部在 worktree 内，原工作区未动）：

| 文件 | 改动要点 |
| --- | --- |
| `lib/main.dart` | 启动最早期 `initializePlatformDatabase()`；桌面分支直接 `AppRouter.forStartup(provider)` |
| `lib/routes/app_router.dart` | `forStartup` 桌面直接进主界面；桌面路由指向 `DesktopShell` |
| `lib/providers/app_provider.dart` | 新增 `syncWithWebDav()`（新引擎）；`_performWebDavBackup()` 桌面走双向同步；同步并发保护；WebDAV 结果字段兼容；二轮修复：`loadNotesFromLocal(reset: true)` 整库读入后用 `applyInitialPageResult` 结束分页（`hasMoreData=false`），`_afterDeleteMaintenance` 更新总数后 `notifyListeners()` |
| `lib/services/database_service.dart` | 数据库路径改由 `resolvePlatformDatabaseDirectory()` 提供（Android 走原 `getDatabasesPath()`） |
| `lib/services/webdav_sync_engine.dart` | 兼容共享路径/平台能力判断的小调整（旧备份格式与逻辑不变） |
| `lib/screens/webdav_settings_screen.dart` | 新增「双向同步」操作行与 `_syncNow()`、`_isSyncing` 防重入 |
| `lib/screens/local_backup_restore_screen.dart`、`data_cleanup_screen.dart` | 桌面文件选择/保存与路径适配偶 |
| `lib/services/attachment_maintenance_service.dart`、`backup_archive_service.dart`、`flomo_import_service.dart`、`memos_attachment_persister.dart`、`obsidian_import_service.dart`、`startup_update_service.dart`、`lib/utils/attachment_cache.dart`、`thumb_cache.dart`、`lib/widgets/note_editor.dart`、`simple_memo_content.dart` | 路径改走 `AppStorage`、桌面平台能力守卫、图片引用路径处理；均为小改动（每文件 3–9 行） |
| `analysis_options.yaml` | 增加 1 行规则配置（保持 Windows 下 analyze 干净） |

## 3. 数据库实现

- `DatabaseService` 仍为单例 + 共享业务逻辑，**schema 版本与迁移完全未改**（Android 旧库可直接沿用）。
- 启动最早期调用 `initializePlatformDatabase()`：Android/iOS 直接返回，保持原生 `sqflite`；Windows 上 `sqfliteFfiInit()` 并把全局 `databaseFactory` 设为 `databaseFactoryFfi`。
- Windows 数据库路径：`getApplicationSupportDirectory()/database/notes.db`，实测为
  `C:\Users\<用户>\AppData\Roaming\com.didichou\InkPaper\database\notes.db`（Debug 运行已生成并完成读写的表结构初始化）。
- 每台设备只有一个库；不会因平台切换重复建库。跨设备同步**不使用** SQLite 文件本身。

## 4. 文件存储策略

- 所有可变数据都放在 `getApplicationSupportDirectory()` 下（Windows 为 `%APPDATA%\com.didichou\InkPaper\`）：`database/`、`images/`、`attachments/`、`sync/state.json`、`sync/backups/` 等。
- 路径拼接统一用 `package:path`，不手工拼 `\` 或 `/`；中文路径、空格、长文件名、用户目录由 Windows API 原样支持，同步中所有 `file://` 引用用 `Uri.file()/File.fromUri()` 双向转换。
- 附件缓存 / 缩略图缓存 / 备份归档服务改为按 `AppStorage` 解析目录，不再依赖 Android 外部存储路径。

## 5. UI 设计

- 布局：左导航（展开 224 / 折叠 64）+ 中列表（316）+ 右编辑区（自适应剩余宽度）。断点：宽度 < 1000 时列表收窄（260）；< 860 时导航折叠成 64 图标栏；窄屏选中笔记后列表让位给编辑区（DESK-06 覆盖 800×600 两栏形态）。
- 视觉（纸本审美改造，2026-12-20 傍晚）：遵循 `docs/开发维护/UI设计规范.md`「纸本目录」——三栏统一 `colorScheme.surface` 纯色纸面 + 1px 发丝线分隔，不画卡片、不叠阴影；图标一律 `SettingsGlyph` 线框图标（无 `Icons.*`）；强调色取 `SettingsPalette.accent`（浅色 primary / 深色 secondary）；文字层级用 `DesktopText`。
  - 导航：选中项行首 2px 强调色竖线 + 图标/文字变强调色，去掉整行圆角底色。
  - 列表：发丝分隔 + 选中项左侧 2px 强调竖线 + 极浅强调底；标签用描边胶囊 `DesktopTagPill`。
  - 编辑区：保存状态为线框图标 + 文字；格式栏 H1/H2/B/I 为文字按钮，其余（引用/无序列表/待办/行内代码/代码块/链接/分割线/图片/附件）为线框图标；编辑区聚焦保留强调色描边、不铺灰底、鼠标悬停不叠灰。
  - 菜单/弹层：笔记/标签右键菜单、编辑区更多操作、列表排序统一走 `showDesktopPaperMenu`（圆角 12、浅描边、分组标题、线框图标、选中只变强调色 + 末尾打勾、不铺整行底色）；添加标签/删除笔记/重命名标签/删除标签弹层统一用 `SettingsDialog` + `SettingsField` + `SettingsPrimaryButton` / `SettingsSecondaryButton`。
  - 设置入口：桌面端不再整页跳进移动端设置页，而是点左侧「设置」从窗口左缘滑出 `DesktopSettingsPanel`（宽 376，纸面 + 右侧发丝线，标题「设置」+ 关闭按钮；分组与条目同设置首页：通用[偏好设置 / AI 设置]、数据管理[备份与导入 / 草稿箱 / 数据清理]、高级设置[实验室]、产品体验[意见反馈]、支持[帮助 / 关于 / 隐私政策 / 赞助捐赠]；`SettingsRow` 行 + `SettingsGlyph` 线框图标；30% 遮罩、点击遮罩或 Esc 收起，点条目先收起面板再进入对应纸本设置子页）。
- 左侧导航：全部笔记、最近笔记、置顶笔记、待办事项、标签树（可展开、点击筛选）、随机漫步、AI 洞察、问笔记、设置；底部同步状态卡片（上次同步 / 状态 / 手动同步按钮）。
- 中间列表：标题、摘要、标签、更新时间、搜索结果；排序切换（纸本小菜单）；搜索 / 刷新 / 新建图标按钮。
- 右侧编辑区：标题栏（保存状态、预览切换、置顶、更多操作）、标签胶囊行、Markdown 格式工具栏、正文、预览模式（点击待办勾选）、草稿态「取消 / 保存」。
- 桌面交互：鼠标 + 键盘快捷键（`CallbackShortcuts`：Ctrl/⌘+N 新建、Ctrl/⌘+F 聚焦搜索、Ctrl/⌘+S 立即保存、Ctrl+1~4 切换 全部/最近/收藏/待办 分区、F5 刷新、Esc 清空搜索）、右键 / 更多操作菜单（置顶、删除等）、滚动、焦点管理。
- 自适应验证：1280×720、1366×768、1920×1080 在 widget 测试中无溢出；800×600 折叠两栏。

## 6. 功能完成情况

状态图例：✅ 完成并验证（有自动化测试或实机运行证据） ｜ 🟡 完成但未完全验证 ｜ ⚠️ 部分实现 ｜ ⏳ 未开始

### Windows 平台基础（P1）

| 项 | 状态 | 说明 |
| --- | --- | --- |
| Windows 工程接入 / Runner 配置 | ✅ | `windows/` 完整可构建；标题、尺寸、最小窗口、图标已定制 |
| 应用入口 & 启动 | ✅ | Debug 构建实际启动成功，进入三栏主界面；跳过 AnalyticsConsent 欢迎页 |
| SQLite FFI | ✅ | 首次启动生成 `notes.db`，建表、读写正常（实机验证） |
| 文件系统适配 / 应用数据目录 | ✅ | `AppStorage`；路径相关服务已迁移，analyze 0 error |
| 平台能力判断 | ✅ | `PlatformCapabilities`，业务层不再散落 `Platform.is*` |
| 应用图标 | ✅ | `app_icon.ico` 由 logo 生成并已嵌入 exe 资源 |
| 窗口配置 | ✅ | 初始 1360×860，最小 960×600 |
| Debug 构建 | ✅ | `flutter build windows --debug` 成功；`inkpaper.exe` 启动验证 |

### 核心功能（P3）

| 模块 | 状态 | 说明 |
| --- | --- | --- |
| 笔记 创建/编辑/保存/读取/删除 | ✅ | Widget 测试（DESK-01/02/05/09）覆盖；共享业务逻辑；二轮 Release 实机 GUI 冒烟验证新建/输入/保存/重启持久化/删除（含删除后标签树与计数自动刷新） |
| Markdown 编辑与显示工具 | 🟡 | 编辑区、格式工具栏、标签 chip、字数/时间元信息在实机可见并保存；未逐项点击每个格式按钮 |
| 标签 创建/编辑/删除/多级/筛选 | ✅（创建/筛选/删除后刷新）/ 🟡（重命名、删除单标签） | 标签树筛选有 widget 测试（DESK-04）；输入 `#标签` 即出现在左侧标签树、删除笔记后自动消失（DESK-09 + 实机）；重命名/删除走 `desktop_tag_actions.dart`，未在 GUI 逐项点验 |
| 搜索（全文/结果/跳转/中文） | ✅（桌面搜索过滤与竞态保护）/ 🟡（跳转） | DESK-03 覆盖 220ms 防抖过滤，DESK-10 覆盖换关键词后旧结果不覆盖新结果；实机做过关键词搜索；跳转与中文分词依赖共享搜索逻辑 |
| 待办 | 🟡 | 导航入口 + 共享业务逻辑；桌面待办视图未做专门真机交互验证 |
| 提醒 | ⚠️ | Windows 无系统级通知（未接 `flutter_local_notifications` 的 Windows 实现）；提醒数据与到点状态走共享逻辑，达到「提醒数据与应用内状态正常」的最低要求 |
| 回顾（随机漫步 / 随机回顾 / 相关笔记） | 🟡 | 二轮实机打开「随机漫步」页（卡片、展开、漫步小结、缩放）；共享逻辑；随机回顾/待办等其余入口未逐项真机验证 |
| 导入导出（JSON / ZIP / Obsidian / Flomo） | 🟡 | 解析/落库共享；桌面文件选择/保存已适配；实机打开了设置「备份与导入」页并确认本地备份恢复 / Flomo / Memos / Obsidian 入口存在，未实跑文件对话框 |
| AI 功能（写作 / 自定义 Prompt / 六视角 / 问笔记） | 🟡 | 复用共享 HTTP 逻辑，无 Android 专属依赖；实机打开了设置「AI 设置」与「问笔记」页（活动记录热力图 + 输入框 + 示例问题）；未配真实 API Key 实跑对话 |
| 图片插入 / 附件 | ✅（编辑区按钮与预览逻辑）/ 🟡 | 附件路径查找与 `file://` 打开已适配；未做 GUI 逐项点验 |

### WebDAV 双向同步（P4）

详见 `docs/sync/WEBDAV_SYNC_DESIGN.md`。摘要：复用 `WebDavService`；实现设备标识、变更基线、墓碑与归档、冲突保留双版本、按内容寻址同步图片附件、manifest 提交点、协议版本保护、首次同步前本地备份；9 条单元测试全部通过；桌面端手动同步入口 + 定时/启动自动同步路径已接通；**未连接真实 WebDAV 服务做双端端到端实跑**；冲突解决图形界面未做。

### P5 平台一致性矩阵

| 能力 | Android | Windows | 备注 |
| --- | --- | --- | --- |
| 数据模型 / 数据库 schema / 迁移 | ✅ | ✅ | 完全共享 |
| 笔记 / 标签 / 搜索 / 待办 业务 | ✅ | ✅ | 完全共享 |
| Markdown 内容格式 | ✅ | ✅ | 完全共享 |
| 同步协议 v1 & 远端目录格式 | ✅（代码共享） | ✅ | 完全共享 |
| 旧 WebDAV 备份格式（notes.json） | ✅ | ✅ | 完全共享 |
| SQLite 驱动 | sqflite 原生 | sqflite_common_ffi | 仅驱动层不同 |
| 系统提醒 | AlarmManager + 通知 | 仅应用内状态 | 平台限制 |
| 生物识别 / 相册 / 分享 / APK 更新 | ✅ | ❌ | 桌面无对应能力，已由 `PlatformCapabilities` 统一判断 |
| 桌面三栏 UI | — | ✅ | 平台专属 |

## 7. 测试结果

### 7.1 静态检查

- 基线（worktree 创建时）：`flutter analyze` 60 issues（0 error / 1 warning `_withdrawConsent`）。
- 当前（纸本审美改造 + 设置工作区后）：`flutter analyze` 全工程 **0 error**；1 条 warning（存量 `_withdrawConsent`，与基线同一处）；**107 条 info**（共 108 issues）。桌面改动范围（`lib/screens/desktop`、`settings_kit.dart`、`settings_desktop_scope.dart`、`settings_navigation.dart` 及本轮改动的设置页）**0 error / 0 warning**（仅少量既有 info）。

### 7.2 自动化测试

- 新增 `test/widget_tests/desktop_shell_test.dart`：**10/10 通过**
  - DESK-01 1280×720 三栏布局，选中笔记进入编辑、900ms 防抖自动保存、状态显示「已保存」
  - DESK-02 Ctrl+N 新建草稿 → 保存生成新笔记
  - DESK-03 搜索 220ms 防抖过滤
  - DESK-04 点击标签筛选
  - DESK-05 更多操作 → 删除笔记 → 确认
  - DESK-06 800×600 折叠两栏
  - DESK-07 1366×768 / 1920×1080 无溢出
  - DESK-08 编辑区有焦点时 Ctrl+F 仍能把焦点移到搜索框
  - DESK-09 删除笔记后左侧标签计数自动刷新（fake provider 按真实 Provider 行为实现乐观删除：先通知、隔一段时间再返回，复现编辑区被卸载导致 `onDeleted` 不触发）
  - DESK-10 换关键词后旧搜索的迟到结果不会写进新结果
- 新增 `test/unit/webdav_folder_sync_test.dart`：**9/9 通过**（用例见同步设计文档 §12）
- 新增 `test/unit/webdav_http_integration_test.dart`：**5/5 通过**（HTTP-01~05，用例见同步设计文档 §12）
- 新增 `test/unit/load_notes_from_local_paging_test.dart`：**2/2 通过**（PAGE-DESK-01 全量刷新后 `hasMoreData=false` 且不在加载中；PAGE-DESK-02 删除后总数变为 1 并通知监听者）
- 二轮回归：desktop_shell + home_search_delete_refresh + mi01_local_runtime + load_notes_from_local_paging 共 22/22 通过；首批修复共享 `loadNotesFromLocal` 时另跑 8 个相关文件 58 条全部通过。
- 纸本审美改造回归：`desktop_shell_test` + `home_feed_options_test` + `note_chat_scope_test` + `random_review_ui_test` + `home_search_paging_test` 5 个文件合跑 **35/35 通过**（其中 `desktop_shell_test` **11/11**，含新增 DESK-11 设置抽屉：左缘抽出、宽 376、关闭按钮收起回到三栏壳、Esc 收起）；`home_feed_options_test` 与 `random_review_ui_test` 来自 cherry-pick 的 `3a3b9a3`。
- 设置工作区回归（2026-12-20 下午）：DESK-11 重写为「设置进入左侧常驻目录 + 右侧内容页工作区，二级页在右侧栈内打开」，5 文件合跑仍 **35/35 通过**（`desktop_shell_test` 11/11）。
- 原有测试：未删除、未屏蔽任何测试。全量 `flutter test` 分段运行结果见 `docs/windows/PROGRESS.md` 记录（含 1 个与本次改动无关的挂起文件 `home_shortcut_pills_test.dart` 说明）。

### 7.3 构建验证

- Windows Debug：✅ `flutter build windows --debug` 成功，`build\windows\x64\runner\Debug\inkpaper.exe` 在独立进程启动成功。
- Windows Release：✅ `flutter build windows --release` 成功，输出 `build\windows\x64\runner\Release\`（45 个文件、约 44.3 MB）。已核查目录完整性：
  - `inkpaper.exe`
  - `flutter_windows.dll`
  - `dartjni.dll` + 8 个插件 DLL（audioplayers_windows / file_selector_windows / flutter_secure_storage_windows / local_auth_windows / permission_handler_windows / record_windows / share_plus / url_launcher_windows）
  - `data\app.so`、`data\icudtl.dat`、`data\flutter_assets\`（字体、图标、资源、shaders、`NativeAssetsManifest.json`）
  - SQLite：`sqflite_common_ffi` 使用的 `sqlite3` 库经 Dart Native Assets 编入 `data\app.so`，Release 目录无需单独 `sqlite3.dll`（已通过首次启动建库实测验证）
- Release 运行验证：
  - ✅ 直接运行 `Release\inkpaper.exe`：进程存活，窗口标题「InkPaper 小纸笔记」。
  - ✅ 移走现有库后首次启动：自动创建全新的 `notes.db`（81920 字节），随后恢复原库。
  - ✅ 分发包首次构建：`build\windows\x64\runner\InkPaper-1.1.158-windows-x64.zip`（19.67 MB，53 条目，SHA256 `C48D004F2236EB089756BFE08BCAC5E6DF53551C3273D46AE5D8BDA75EFD6BB8`）；解压到含中文与空格的独立路径 `%TEMP%\InkPaper 独立验证\小纸笔记` 后启动成功。
  - ✅ **二轮补强重构建（含 3 个修复）**：`flutter build windows --release` 成功（143.4s，日志 `F:\VibeCoding_Setup_BuildTools\win_build_release_fix3.log`），`data\app.so` 19,579,784 字节（2026-12-20 11:39）。重打分发包 `build\windows\x64\runner\InkPaper-1.1.158-windows-x64.zip`：**20,631,329 字节（19.68 MB）、54 条目、SHA256 `8A8A813DEFAB18DDB87DAAE8B7BCB98D1578084A1948941C33896FA34B541B82`**（替换旧包）。
  - ✅ **纸本审美改造重构建（含设置抽屉）**：`flutter build windows --release` 成功（129.2s，日志 `F:\VibeCoding_Setup_BuildTools\win_build_release_settings_drawer.log`），`data\app.so` 19,481,480 字节（2026-12-20 12:48），Release 目录 46 个文件、约 44.15 MB。重打分发包 `build\windows\x64\runner\InkPaper-1.1.158-windows-x64.zip`：**20,579,736 字节（19.63 MB）、54 条目、SHA256 `DE6F9D9F6B2F12CC02279019CBB771060DAA47CBB5032649F8A31C6A6C3AF630`**（替换旧包；版本号仍为 `1.1.158+10261`）。
  - ✅ **设置工作区重构建（最终交付包）**：`flutter build windows --release` 成功（152.0s，日志 `F:\VibeCoding_Setup_BuildTools\win_build_release_settings_workspace.log`），`data\app.so` 19,481,480 字节（2026-12-20 13:20），Release 目录 46 个文件、46,297,609 字节（约 44.15 MB）。重打分发包 `build\windows\x64\runner\InkPaper-1.1.158-windows-x64.zip`：**20,591,308 字节（19.64 MB）、54 条目、SHA256 `C5D8AC2C4164BC4564C3956AF776E0A84CBA7FC670F3E29145A1558A0556CA5E`**（替换旧包；版本号仍为 `1.1.158+10261`；设置为左侧常驻目录 + 右侧内容栈工作区）。
  - 前一次纸本改造首包（不含设置抽屉）：137.4s，日志 `F:\VibeCoding_Setup_BuildTools\win_build_release_aesthetic2.log`，`data\app.so` 19,465,096 字节（2026-12-20 12:35），ZIP 20,578,446 字节（19.62 MB）、54 条目、SHA256 `44B35C67C46F034EF3DBD11ADDD8C3B467357F9402B0A0C97E9BBCA49AE5F419`。
- Android Debug：✅ `flutter build apk --debug` 成功（约 204s），产物 `build\app\outputs\flutter-apk\app-debug.apk`（184,924,298 字节），共享层改动未破坏 Android 编译。
- Android Release：⛔ `flutter build apk --release` 失败于既有签名要求（`android/app/build.gradle` 第 26 行要求 `android/key.properties`，本机无此文件）；未绕过、未伪造签名，需在有发布签名配置的环境执行。

### 7.4 实机 / 运行态验证

- ✅ Debug exe 启动、首屏打开、SQLite 初始化建库（`notes.db`）并读取笔记列表。
- ✅ Windows Release：`inkpaper.exe` 直接运行存活（标题「InkPaper 小纸笔记」）；移走数据库后首次启动自动新建 `notes.db`（81920 字节）；分发 ZIP 解压到含中文与空格的独立目录后启动成功。
- ✅ 桌面 UI 逻辑：widget 测试覆盖三栏、新建、防抖保存、搜索、标签筛选、删除、窗口尺寸（见 §7.2）。
- ✅ **二轮补强：Release 版 `inkpaper.exe` 真实 GUI 冒烟**（自动化工具向真实窗口注入鼠标/键盘事件，Release 三栏壳）：
  - 笔记：新建/输入中文/保存 → 重启应用后仍在；列表搜索；编辑区「更多操作」菜单（在独立页面打开、复制 Markdown、历史版本、删除笔记带确认框「删除这篇笔记？」）；列表右键菜单（打开/置顶/复制 Markdown/删除）；删除后列表、标签树（「还没有标签，在笔记里输入 #标签」）与计数（「全部笔记 N 篇」/侧栏数字）同步更新；点「刷新列表」后底部无常驻加载圈。三次修复均经新构建实机复测确认。
  - 页面：随机漫步（卡片、展开、漫步小结、缩放、「这条路走到头了」）；问笔记（活动记录热力图抽屉、输入框、示例问题）；设置页分组（偏好设置、AI 设置、备份与导入、草稿箱、数据清理、实验室、意见反馈、帮助、关于、隐私政策）；备份与导入页（本地备份与恢复、WebDAV 同步、Flomo / Memos / Obsidian 导入）；WebDAV 同步配置页（启用开关展开服务器地址/用户名/密码/同步文件夹与「双向同步 / 立即测试 / 立即备份」）。
  - 快捷键：单键 F5、Esc 实机生效；自动化注入工具的 Ctrl 组合键不可靠（在标准输入框中 Ctrl+A 未全选），Ctrl+F 移焦由 DESK-08 覆盖。
  - 冒烟留下的测试数据已清理（删除 `%APPDATA%\com.didichou\InkPaper`，应用回到全新首启状态）。
- ✅ **纸本审美改造：新版 Release `inkpaper.exe` 真实 GUI 验收（2026-12-20 傍晚）**：
  - 首启空态（三栏纸面 + 发丝线、侧栏选中项强调竖线 + 强调色文字/图标、两个空态线框图标 + 标题 + 提示）；新建草稿（「新建笔记」头部、取消 / 保存按钮、纸本格式工具栏）；输入并保存带 `#标签` 内容 → 列表出现笔记、标签胶囊（描边 + ×）、侧栏标签计数 +1、顶部计数 +1。
  - 排序纸本小菜单（标题「排序方式」、分组线、线框图标、当前项强调色 + 末尾勾、点选后生效并收起）；编辑区「更多操作」纸本菜单（标题「笔记操作」、在独立页面打开 / 复制 Markdown / 历史版本 / 删除笔记红色危险项）。
  - 笔记右键菜单（打开 / 置顶 / 复制 Markdown / 删除）、标签右键菜单（重命名标签 / 删除标签红色 / 复制标签名）；删除笔记确认弹层（「删除这篇笔记？」、取消+危险主按钮、取消关闭）；添加标签弹层（标题、标签输入框自动聚焦带前缀图标、已有标签胶囊、取消/添加；输入「审美」添加成功并同步到列表与侧栏标签树）；重命名标签弹层（预填当前标签名、辅助说明、取消/重命名，取消关闭）；预览模式切换（提示条 + 渲染正文 + 高亮状态按钮）。
  - **验收中发现并修复 1 个审美问题**：编辑区未聚焦时鼠标悬停，主题 `InputDecoration` 会给整块编辑区叠浅灰底（像一块灰面板，违背纸面规范）；给编辑器显式设 `filled: false` + `hoverColor: Colors.transparent`，重建 Release 后复验悬停时保持白纸面、聚焦时仍有强调色细描边。
  - 重启新版 Release：笔记、标签保留在本地库；验收结束后关闭应用并清理 `%APPDATA%\com.didichou\InkPaper` 测试数据（回到全新首启状态）。
- ✅ **设置抽屉（纸本，左侧抽出）二次实机验收（2026-12-20 傍晚，Release `win_build_release_settings_drawer.log`）**：
  - 首启点左栏底部「设置」：面板自窗口左缘滑出（宽 376、纯 `surface` 纸面、右侧 1px 发丝线、30% 遮罩；标题「设置」+ 右上关闭 ×；分组标题「通用 / 数据管理 / 高级设置 / 产品体验 / 支持」与 `SettingsRow` 行、`SettingsGlyph` 线框图标、尾部箭头），内容与移动端设置首页一致但保持纸本桌面形态。
  - 点「偏好设置」：抽屉收起并进入 `PreferencesScreen`（纸本子页）；点左上「返回」回到三栏壳，抽屉保持收起；再次点「设置」，列表可滚动（11 项 + 页脚），点「关于」正常进入关于页。
  - 自动化覆盖：DESK-11 验证面板左缘贴合、宽度 376、高度铺满、关闭按钮与 Esc 均可收起、关闭后仍为三栏壳。实机验收后已关闭应用并清理测试数据目录。
- ✅ **设置工作区（左侧常驻目录 + 右侧内容栈）实机验收（2026-12-20 下午，Release `win_build_release_settings_workspace.log`）**：
  - 点左栏「设置」：直接进入应用内设置工作区（不再弹抽屉）——左侧 272 宽纸本目录常驻（顶部返回箭头 +「设置」标题、通用/数据管理/高级设置/产品体验/支持五组目录，当前项行首 2px 强调竖线 + 强调色文字/图标），右侧内容区显示偏好设置根页（左对齐 22px 桌面页头「偏好设置」，无返回箭头）。
  - 偏好设置 →「侧边栏」：右侧内容栈打开「自定义侧边栏」，桌面页头前出现返回箭头，左侧目录保持常驻；点返回箭头回到偏好设置根页且箭头消失。
  - 左目录切换「草稿箱」「备份与导入」「关于」：右侧根页即时切换（草稿箱空态、备份与导入分组列表、关于页左对齐内容），不再整页跳到移动端页面；备份与导入 →「本地备份与恢复」同样在右侧内容栈打开（TabBar + 导出/导入/维护），点返回回到备份与导入。
  - 左上「返回笔记」退出设置工作区，回到三栏笔记壳；测试数据目录已清理。
- ⏳ 仍未在 GUI 逐项点验：桌面待办视图、图片插入/附件打开、导入导出文件对话框、配真实 API Key 的 AI 对话；桌面未找到独立「最近删除」导航入口（提示文案称可在最近删除/设置恢复，设置「数据清理」子页未逐项打开确认）。
- ⏳ Windows ↔ Android 真实 WebDAV 服务端到端联调未做（仅本机回环 HTTP 假 WebDAV 协议级集成测试，见 §7.2 与同步设计文档）。

## 8. 构建与运行方式

环境要求：Flutter（含 Windows 桌面支持）、Visual Studio 2022 生成工具（含 Desktop development with C++、ATL/MFC，本轮安装于 `F:\VS2022\BuildTools`）、Windows 10 SDK。

```powershell
cd 'F:\VibeCoding Project\InkPaper-Windows'

# 依赖插件符号链接（新检出后必需；flutter clean 会清掉需重建）
Get-ChildItem pubspec.yaml | Out-Null
flutter pub get
# 若 windows\flutter\ephemeral\.plugin_symlinks 缺失，用 junction 重建（见 PROGRESS.md「已知问题」）

flutter analyze
flutter test test/unit/webdav_folder_sync_test.dart test/widget_tests/desktop_shell_test.dart
flutter build windows --debug      # 产物：build\windows\x64\runner\Debug\inkpaper.exe
flutter build windows --release    # 产物：build\windows\x64\runner\Release\
```

运行：双击 `build\windows\x64\runner\Release\inkpaper.exe`（或解压分发包后的 `inkpaper.exe`）。数据目录 `%APPDATA%\com.didichou\InkPaper\`。

Release 目录：`build\windows\x64\runner\Release\`；分发包：`build\windows\x64\runner\InkPaper-1.1.158-windows-x64.zip`（解压后双击 `inkpaper.exe`）。

## 9. 已知问题

1. **Windows 无系统级提醒通知**：仅保证提醒数据与到点应用内状态；如需系统通知需接入 `flutter_local_notifications` 的 Windows 支持或本地 Toast。
2. **桌面首启跳过 AnalyticsConsent 欢迎/隐私同意页**：`AppRouter.forStartup` 桌面直接返回主路由。若需要合规展示隐私协议，应在桌面首启补一个确认页。
3. **桌面自动同步仅代码路径接通**，未在真实 WebDAV 服务上端到端验证；Android 端自动备份仍走旧的单向上传（Android 手动「双向同步」按钮可用）。
4. **冲突解决无图形界面**：自动保留「原笔记 + 冲突副本」并记冲突日志；无对比合并 UI。
5. **Android Release APK 本机无法产出**：缺少 `android/key.properties` 发布签名配置（既有项目约束）；Android Debug APK 构建通过。
6. **`test/widget_tests/home_shortcut_pills_test.dart` 在本机挂起**（与本次改动无关的既有文件，单独运行也挂起不退出）。
7. **`obsidian_import_performance_test.dart` 极慢**（单文件约 6 分钟，1000 篇笔记），全量测试时注意超时设置。
8. Windows 插件目录 `windows\flutter\ephemeral\.plugin_symlinks` 在无创建符号链接权限时会让构建崩溃，已改用 NTFS Junction；`flutter clean` 后需重建。
9. MSVC 编译 `windows/runner/*.cpp` 不允许非 ASCII 注释（C4819 → C2220），Runner 源码保持纯 ASCII 注释。
10. 桌面待办视图、图片插入/附件打开、AI 对话（需真实 Key）、导入导出文件对话框未在 GUI 逐项点验；桌面未找到独立「最近删除」入口。
11. 全量测试中 `analytics_round_isolation_test.dart` 一条用例在并行运行下偶发失败，单独运行 24/24 通过（既有测试时序问题，本轮未改 analytics）。
12. 桌面壳自动化注入的 Ctrl 组合键不可靠（工具限制），真机键盘快捷键只实测了单键 F5/Esc；Ctrl+F 由 widget 测试 DESK-08 覆盖。

## 10. 下一阶段建议

1. 补齐剩余 GUI 冒烟项：桌面待办视图、图片插入/附件打开、导入导出文件对话框、真实 AI Key 对话；确认/补齐桌面「最近删除」入口。
2. 用真实 WebDAV 服务做 Windows ↔ Android 双向同步端到端联调，并补 Android 端「自动同步」切换与新引擎的集成测试。
3. 补冲突解决 UI 与远端 `trash/` 恢复入口。
4. 在具备 Android 发布签名（`android/key.properties`）的环境跑 `flutter build apk --release`（Debug 已通过）。
5. 排查 `home_shortcut_pills_test.dart` 挂起原因（既有问题）。
6. 评估接入 Windows 系统通知（提醒到点）与桌面首启隐私确认页。