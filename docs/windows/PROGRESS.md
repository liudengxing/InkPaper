# InkPaper Windows 桌面版开发进度（PROGRESS）

> 分支：`feature/windows-desktop` ｜ Worktree：`F:\VibeCoding Project\InkPaper-Windows`
> 原工作区：`F:\VibeCoding Project\InkPaper`（**本轮全程只读，未做任何修改**）。开始时为 `main@8a8d7cc` + 26 项未提交改动；收尾核对时发现原仓库状态被外部会话改变：`main` 前进到 `de20c1b`（新增 1 个提交 `feat(ui): polish note scope pickers and home filters`），工作区只剩 3 项未跟踪目录（`.dsh-acl-report/`、`_godot_save_probe/`、`config/`）。不是本轮操作；本分支基于 `8a8d7cc`。纸本审美改造轮已将 `de20c1b` cherry-pick 为本分支的 `3a3b9a3`（内容相同、哈希不同），合并前仍建议与 `main` 做一次 rebase/merge 对齐历史。

## 当前阶段

P0–P4、P6 自动化测试、P7 Windows Release 构建与独立环境运行验证、Android Debug 构建回归、git 提交均已完成；Android Release 因缺少签名配置无法在本机产出（既有项目约束，已如实记录）。

**二轮补强（2026-12-20 同日下午）**：对 Release 版做了真实 GUI 实机冒烟（逐页打开验证），修复冒烟中发现的 3 个真实缺陷并补回归测试；新增基于本机回环 HTTP 假 WebDAV 服务 + 真实 `WebDavService`/`dio`/`webdav_client` 的协议级集成测试；重新构建 Release、重打 ZIP、回填三份文档。详见下文「二轮补强」小节。

**纸本审美改造（2026-12-20 傍晚）**：按 `docs/开发维护/UI设计规范.md`（纸本目录规范）与架构决策 002，把 Windows 桌面端三栏壳、导航、笔记列表、编辑区、格式工具栏、全部弹层与右键/更多/排序小菜单整体改造成纸本目录语言；设置入口也由整页跳转（原移动端设置页样式）改为贴着窗口左缘滑出的纸本设置面板 `DesktopSettingsPanel`（分组/`SettingsRow`/`SettingsGlyph` 与设置首页一致，Esc/遮罩/关闭按钮收起，点条目收起后进入对应子页）。同时把 `main` 上领先的 1 个提交 `de20c1b`（纸本菜单/弹层组件与首页筛选）cherry-pick 为 `3a3b9a3` 带入本分支。重新构建 Release、重打分发包并做新版 GUI 实机验收（发现并修复了编辑区悬停整块灰底的问题）。详见下文「纸本审美改造」小节。

**Wave 4 收官（2026-12-24）**：WP-13 / WP-14 / WP-15 / WP-16 四路并发产出与主控统一装配完成——补齐 `SettingsGlyph` 遗留线框图标，接入 Windows 离线语音速记、ClearType 字体栈 / 6px 纸本滚动条 / `Ctrl+/` 快捷键速查 / 右下角纸本 Toast、桌面更新检查与安装弹窗、诊断日志导出，修复 `home_shortcut_pills_test.dart` 历史挂起；`flutter analyze` 维持基线 101 issues（0 error + 1 预存 warning），全量测试首跑 3211 过（唯一本波失败 DESK-11 修复后复跑 16/16，其余 7 条为既有失败或环境偶发），`flutter build windows --release` 成功且含 `local_notifier_plugin.dll` / `record_windows_plugin.dll` / `sherpa-onnx-c-api.dll`，**M0–M5 首批开发全部收官**，进入人工真机全量 QA 与视觉走查轮。

## 阶段记录

### P0 架构分析与 Worktree（✅ 完成）

- 检查原仓库：有效 Git 仓库，当前分支 `main`，HEAD `8a8d7cc`，原工作区有 26 项未提交改动（未触碰、未切分支）。
- `git worktree add -b feature/windows-desktop 'F:\VibeCoding Project\InkPaper-Windows'` 成功；单仓库、独立分支、未 push、未合并。
- 只读梳理：`pubspec.yaml`（1.1.158+10261）、`lib/` 结构、`DatabaseService`（单例 + 迁移，schema 版本不变）、WebDAV 旧备份实现（`webdav_service.dart` + `webdav_sync_engine.dart`，单文件 `notes.json` + `resources/`）、Android 原生通道（`native_alarm`、AlarmManager、AppWidgetProvider、生物识别、分享、相册、APK 更新）、导入导出、测试结构（210 个 `*_test.dart`）。
- 基线 `flutter analyze`：60 issues（0 error / 1 warning `_withdrawConsent`）。

### P1 Windows 平台基础接入（✅ 完成，Debug 实机验证）

- `windows/` 工程（Runner 标题「InkPaper 小纸笔记」、初始 1360×860、最小 960×600、`app_icon.ico` 由 logo 生成）。
- `lib/platform/`：`PlatformCapabilities`（基于 `defaultTargetPlatform`，测试环境默认 Android 不受影响）、`initializePlatformDatabase()`（Android/iOS 保持原生 sqflite，Windows 切 `sqflite_common_ffi`）、`resolvePlatformDatabaseDirectory()`（Windows `%APPDATA%\com.didichou\InkPaper\database`）、`AppStorage`。
- 路径/平台相关 19 个共享文件小改（详见 `WINDOWS_DESKTOP_DELIVERY.md` §2）。
- 工具链：安装 VS2022 Build Tools（`F:\VS2022\BuildTools`，含 ATL/MFC）；插件 symlink 权限问题用 NTFS Junction 解决。
- `flutter build windows --debug` 成功；实际启动 `inkpaper.exe`，跳过欢迎页进入主界面，生成 `C:\Users\StarStorm\AppData\Roaming\com.didichou\InkPaper\database\notes.db` 并建表成功。

### P2 Windows 桌面三栏 UI（✅ 完成，widget 测试覆盖）

- `lib/screens/desktop/` 8 个文件：三栏壳（导航 224 / 列表 316 / 编辑区自适应；断点 1120 收窄、820 折叠两栏）、导航（全部/最近/收藏/标签树/待办/随机漫步/设置 + 同步卡片）、列表（标题/摘要/标签/时间/搜索/排序/多选删除）、编辑区（标题、Markdown 正文、格式工具、插入图片/附件、保存状态、元信息）、标签操作。
- 快捷键 Ctrl/⌘+N、Ctrl/⌘+F、Ctrl/⌘+S、Ctrl+1~4、F5、Esc；更多操作菜单。
- 编辑 900ms 防抖自动落库；搜索 220ms 防抖。
- `test/widget_tests/desktop_shell_test.dart` 7 条全部通过（1280×720 三栏与保存、Ctrl+N 新建、搜索、标签筛选、删除、800×600 折叠、1366×768/1920×1080 无溢出）。
- 二轮补强后增至 **10 条**：DESK-08（编辑区有焦点时 Ctrl+F 仍能移焦搜索框）、DESK-09（删除笔记后左侧标签计数自动刷新）、DESK-10（换关键词后旧搜索的迟到结果不覆盖新结果）。

### P3 核心功能跨平台适配（🟡 静态排查完成 + 二轮 Release 实机 GUI 冒烟）

- 全 `lib/` 直接 `Platform.is*` 仅剩 14 处，全部位于适配点 / 桌面壳。
- 通知 / 提醒：`initializeNotificationService()` 懒加载且整体 try/catch；Windows 无系统通知（平台限制），提醒数据与应用内状态走共享逻辑。
- AppLock 原生 PBKDF2 失败回退 Dart isolate；桌面无生物识别退化为应用密码。
- 文件选择：Flomo 桌面单文件；本地备份恢复桌面 `saveFile(bytes:)`；`file://` 打开走 `explorer`。
- AI / 导入导出 / 回顾 / 待办：共享逻辑；二轮已在 Release 版逐页打开「随机漫步」「问笔记」「设置各分组」「备份与导入」「WebDAV 同步配置页」，未配置真实 AI Key 实跑对话，也未点开桌面待办视图与导入文件对话框。

### 二轮补强（2026-12-20）：Release 实机 GUI 冒烟与缺陷修复

- **GUI 实机冒烟（Release 版 `inkpaper.exe`，自动化注入真实鼠标/键盘事件）**：新建/输入/保存/重启后持久化/编辑搜索/「更多操作」菜单（在独立页面打开、复制 Markdown、历史版本、删除笔记带确认框）/列表右键菜单/删除、随机漫步页（卡片、展开、漫步小结）、设置页（偏好设置、AI 设置、备份与导入、草稿箱、数据清理、实验室、意见反馈、帮助、关于、隐私政策）、备份与导入页（本地备份与恢复、WebDAV 同步、Flomo/Memos/Obsidian 导入）、WebDAV 同步配置页（启用开关展开服务器地址/用户名/密码/同步文件夹与「双向同步/立即测试/立即备份」操作区）、问笔记页（活动记录热力图 + 输入框 + 示例问题）。均能打开并交互，无崩溃。
- 快捷键：单键 `F5`（刷新并保存）、`Esc`（清空搜索）在实机生效；自动化工具的 `Ctrl+组合键` 注入不可靠（实测在标准输入框中 `Ctrl+A` 未全选），不能据此判定应用快捷键失效，Ctrl+F 移焦由 widget 测试 DESK-08 覆盖。
- **实机发现并修复的 3 个真实缺陷**（均已加回归测试、重新构建后实机复测通过）：
  1. 刷新/全量重载后列表底部常驻加载圈：`AppProvider.loadNotesFromLocal(reset: true)` 把分页状态重置为 `hasMoreData: true`，整库已读入却不结束分页。修复：读取后改用 `applyInitialPageResult(loadedCount: notes.length, totalCount: notes.length)` 收尾，`hasMoreData=false / noMore`。回归：`test/unit/load_notes_from_local_paging_test.dart` PAGE-DESK-01。
  2. 删除笔记后左侧标签树与「全部笔记 N 篇」不刷新：①删除是乐观更新——`notifyListeners` 先于落库，桌面壳清空选中态使编辑区被卸载，编辑区 `await deleteNote` 后的 `onDeleted` 回调不再触发；②标签重建若正等数据库，新请求被直接丢弃；③删除后总数是后台查出来的，改完不通知。修复：桌面壳在 `_onProviderChanged` 发现选中笔记进入 `pendingDeletedNoteIds` 时主动排 `_reloadTagIndex()`，并给 `_reloadTagIndex` 加 `_tagIndexReloadPending` 重入排队；`AppProvider._afterDeleteMaintenance` 更新总数后 `notifyListeners()`。回归：DESK-09（fake provider 模拟乐观删除 + 延迟返回）、PAGE-DESK-02。
  3. 搜索竞态：220ms 防抖窗口内换了关键词时，旧关键词迟到的结果会写入新结果。修复：`_onSearchChanged` 在 `query != _query` 分支立即 `_searchSeq++`。回归：DESK-10。

### 纸本审美改造（2026-12-20）：Windows 桌面端整体迁入「纸本目录」规范

- **规范与前置**：以 `F:\VibeCoding Project\InkPaper\docs\开发维护\UI设计规范.md`（纸本目录）与架构决策 002 为准；先把 `main` 领先的 1 个提交 `de20c1b`（纸本筛选/菜单组件与首页筛选打磨）`git cherry-pick -x` 为 `3a3b9a3`，带入新版 `settings_kit.dart`（`SettingsFilterChip` / `SettingsOutlineChip` / `SettingsTextAction` 等）、`settings_date_range_dialog.dart`、`search_notebook_illustration.dart` 及对应测试；无冲突。
- **桌面端改造内容**（不改动版本号，仍为 `1.1.158+10261`）：
  - 新增 `lib/screens/desktop/desktop_paper.dart`：`showDesktopPaperMenu` 纸本小菜单（圆角 12、浅描边、分组标题、线框图标、选中只变强调色并在末尾打勾、不铺整行底色）、`DesktopPaperIconButton`、`DesktopPaperMenuButton`、`DesktopTagPill`、`DesktopEmptyState`。
  - `desktop_style.dart` 整体重写为纸本 token（发丝线、强调色/深色强调色、行标题/摘要/元信息文字样式、hover/selectedWash 等），三栏统一 `surface` 纸面 + 1px 发丝竖线分隔。
  - `lib/widgets/settings_icons.dart` 新增 10 个线框图标：`more` / `chat` / `checklist` / `quote` / `list` / `codeBlock` / `rule` / `attachment` / `sort` / `openExternal`（仍用现有路径解析器支持的 `M/L/H/V/C/A/Z` 与圆点表）；桌面端全部改用 `SettingsGlyph`，不再使用 `Icons.*`。
  - `desktop_nav_panel.dart`：导航选中态去掉整行圆角底色，改为行首 2px 强调色竖线 + 图标/文字变强调色；标签节标题与计数、WebDAV 同步卡、底部快捷入口全部线框图标化。
  - `desktop_note_list.dart`：去掉圆角选中卡片，改为发丝分隔 + 行首 2px 强调竖线 + 极浅强调底；排序/刷新/新建图标按钮、搜索框、空态统一纸本。
  - `desktop_editor_pane.dart`：保存状态改为线框小图标 + 文字；标签改描边胶囊；格式栏 H1/H2/B/I 保留文字按钮、其余全部线框图标（引用/无序列表/待办/行内代码/代码块/链接/分割线/图片/附件）；「添加标签 / 删除笔记 / 重命名标签 / 删除标签」弹层改用 `SettingsDialog` + `SettingsField`（新增 `autofocus` 可选参数）+ `SettingsPrimaryButton` / `SettingsSecondaryButton`；编辑区去掉灰底并在 focus 时保留强调色描边。
  - `desktop_shell.dart`：右键笔记/标签菜单、分栏发丝线、空编辑器态统一纸本。
  - **设置入口改为左侧抽出面板**：新增 `lib/screens/desktop/desktop_settings_panel.dart`（`DesktopSettingsPanel.panelWidth = 376`，`DecoratedBox` 纸面 + 右侧 1px 发丝线，标题 `设置` 17/w600 + `DesktopPaperIconButton` 关闭按钮；分组与条目和 `SettingsScreen` 一致：通用[偏好设置/AI 设置]、数据管理[备份与导入/草稿箱/数据清理]、高级设置[实验室]、产品体验[意见反馈]、支持[帮助/关于/隐私政策/赞助捐赠]，页脚「小 纸 / 本地优先 · 数据只属于你」）。`desktop_shell.dart` 的 `_openSettingsDrawer()` 用 `showGeneralDialog` 从左侧滑入（`Transform.translate` 按面板宽度位移 + `Curves.easeOutCubic`，200ms，遮罩 `Colors.black 30%`；窄窗口面板宽按窗口 90% 收窄），`onClose`/点击遮罩/Esc 收起后把焦点还给 `_shellFocusNode`；点条目先把路由名 pop 回来，再由 `_openRoute(routeName)` 进入对应纸本设置子页；`desktop_nav_panel.dart` 的设置项改调 `onOpenSettings`，不再 `pushNamed('settings')`。
  - `test/widget_tests/desktop_shell_test.dart`：删除确认按钮由 `find.widgetWithText(FilledButton, '删除')` 改为 `find.text('删除')`，保存按钮同理改为 `find.text('保存')`（适配纸本按钮）；新增 **DESK-11**（点设置 → 面板贴着左缘 `left == 0`、宽 376、高 720，含偏好设置/备份与导入/实验室/关于；点关闭按钮收起并回到三栏壳；再次打开后 Esc 收起）。
- **验证**：
  - `flutter analyze lib/screens/desktop lib/widgets/settings_icons.dart lib/widgets/settings_kit.dart`：**0 issue**；全量 `flutter analyze` 109 issues（0 error / 1 既有 warning `_withdrawConsent`）。
  - 相关 widget 测试 5 个文件合跑 **35/35 通过**：`desktop_shell_test.dart`（**11/11**，含 DESK-11 设置抽屉）+ `home_feed_options_test.dart` + `note_chat_scope_test.dart` + `random_review_ui_test.dart` + `home_search_paging_test.dart`。
  - 第一次 Release 重构建（`win_build_release_aesthetic2.log`，137.4s）后用真实 GUI 实机验收：空态首屏、新建草稿/保存、笔记列表与标签胶囊、排序小菜单（选中强调色 + 末尾勾）、编辑区更多操作菜单、笔记/标签右键菜单、删除确认弹层（取消）、添加标签弹层（成功新增 `#审美`）、重命名标签弹层（取消）、预览模式切换、重启后数据保留。均符合纸本规范、无崩溃。
  - **实机发现并修复 1 个审美问题**：未聚焦时鼠标悬停在编辑区上会被主题 `InputDecoration` 叠一层整块浅灰底；给编辑器显式设置 `filled: false` + `hoverColor: Colors.transparent` 后复验悬停仍为白色纸面（保留聚焦时的强调色描边）。
  - **设置抽屉二次改造实机验收**（Release `win_build_release_settings_drawer.log`，129.2s）：点左栏「设置」→ 面板自左缘滑出（宽 376，纯白纸面 + 右侧发丝线 + 30% 遮罩，标题「设置」+ 关闭 ×，分组与行沿用 `SettingsRow` 纸本样式）；点「偏好设置」→ 抽屉收起并进入 `PreferencesScreen` 纸本页；点「返回」回到三栏壳且抽屉保持收起；重新点「设置」→ 列表可滚动，点「关于」→ 正常进入关于页。测试数据目录已再次清理。
  - 验收后已关闭应用并清理测试数据目录 `%APPDATA%\com.didichou\InkPaper`；最终重打 ZIP（见 P7）。

### 桌面设置工作区（2026-12-20 下午）：设置二级页统一收进左侧常驻目录

- 用户反馈：设置里的二级页面（偏好设置、关于等）仍会整页跳成旧的移动端样式。本轮把设置改为 Windows 标准的应用内工作区，不再使用上一轮的滑出抽屉 `DesktopSettingsPanel`。
- **左侧常驻目录 + 右侧内容栈**：新增 `DesktopSettingsPage`（左侧 272 宽纸本目录、窄窗口 220；顶部「返回笔记」退出按钮 + 分组目录；当前项行首 2px 强调竖线，与三栏导航一致），右侧是带独立 `Navigator` 的内容区。点左目录任一项只切换右侧根页；子页内部再进入二级设置（偏好设置 → 侧边栏/首页标签屏蔽、备份与导入 → 本地备份/恢复/WebDAV/各导入、实验室 → 微信读书/Notion/安全设置、关于 → 意见反馈/赞助/隐私政策、数据清理 → 最近删除等）通过 `pushSettingsDestination` 推进到右侧内容栈，左目录保持常驻，旧的手动整页 `context.push` 全部替换。
- **纸本嵌入态骨架**：新增 `SettingsDesktopScope`、`settings_navigation.dart`、`desktop_settings_destinations.dart`；`SettingsScaffold` 位于设置工作区时走 `_buildDesktopEmbedded`——不生成 Scaffold/AppBar，改为左对齐 22/w600 桌面页头（仅右侧栈可返回时在标题前显示返回箭头）、内容最大宽 920、保留 `padding`/`scrollable`/`bottomBar` 语义；`DesktopShell` 用 `_settingsOpen` 在设置工作区与三栏壳间切换，进入前先 flush 编辑器，退出后焦点还给壳。
- **保存/关闭/弹层适配**：AI 设置与 WebDAV 设置保存成功后在桌面嵌入态留在当前页（移动端仍返回）；隐私政策/用户协议/意见反馈关闭统一走 `closeSettingsDestination`；Notion 同步进度对话框改为 `rootNavigator: true` 关闭（避免误关右侧内容栈页面）；草稿箱与本地备份的底部弹层改为根导航弹出，保证覆盖整窗。
- **测试与验收**：`desktop_shell_test.dart` 的 DESK-11 重写为设置工作区测试（点设置 → 左目录+右内容、右侧偏好设置根页无返回箭头；切左目录「关于」→ `AboutScreen`；回偏好设置点「侧边栏」→ 右侧栈内 `SidebarCustomizationScreen` 且出现返回箭头、左目录常驻；点返回回根页且箭头消失；点「返回笔记」退出回三栏壳），11/11 通过；相关 5 文件合跑 **35/35**。Release 构建（152s，日志 `win_build_release_settings_workspace.log`，exit 0）后真实 GUI 验收：设置工作区左目录常驻、右侧偏好设置/草稿箱/备份与导入/关于左对齐显示正常；偏好设置→侧边栏、备份与导入→本地备份与恢复均在右侧内容栈打开并显示返回箭头，返回后左目录仍常驻；左上「返回笔记」退出回三栏壳。验收后已关闭应用并清理测试数据目录。

### P4 WebDAV 安全双向同步（✅ 引擎完成 + 单测 + 本地回环 HTTP 协议级集成测试；真实第三方服务联调未做）

- 新增 `lib/services/webdav_folder_sync.dart`：协议 v1，`sync/{manifest.json, notes/, devices/, assets/, trash/}`；本地 `sync/state.json`（设备 ID、基线、冲突日志）；首次同步前整库本地备份；指纹哈希；图片附件按内容寻址同步并改写 `file://` 引用；冲突保留双版本 + 冲突日志；删除墓碑 + `trash/` 归档 + 对端进「最近删除」；manifest 提交点 + 失败不推进基线；协议版本保护；同步后一致性检查。详见 `docs/sync/WEBDAV_SYNC_DESIGN.md`。
- 集成：`AppProvider.syncWithWebDav()`；`_performWebDavBackup()` 桌面走双向同步；设置页新增「双向同步」操作行；桌面壳同步卡片。
- `test/unit/webdav_folder_sync_test.dart` 9 条全部通过。
- 二轮补强新增 `test/unit/webdav_http_integration_test.dart`（5 条，HTTP-01~05 全部通过）：进程内回环 `HttpServer` 实现最小 WebDAV（OPTIONS/PROPFIND/MKCOL/PUT/GET/HEAD/DELETE/COPY/MOVE + Basic 401 握手），经真实 `WebDavService` → `dio`/`webdav_client` 跑通真实 HTTP 往返、并发冲突双版本、图片附件流式上传、删除传播与墓碑、认证握手；不使用 `_FakeWebDavService` 替身。详见 `docs/sync/WEBDAV_SYNC_DESIGN.md`。
- 未做：真实第三方 WebDAV 服务双端联调；冲突解决 UI；远端 trash 恢复 UI；Android 自动备份切换。

### P6 自动化测试（✅ 完成）

- `flutter analyze`：**0 error**；1 条 warning（存量 `_withdrawConsent`，原仓库基线即存在，本轮未改该文件）；**118 条 info**（与二轮补强开始时基线一致，含既有 lint；二轮改动文件未新增 error/warning/info）。
- 新增测试（二轮补强后）：`desktop_shell_test.dart` 10/10；`load_notes_from_local_paging_test.dart` 2/2；`webdav_http_integration_test.dart` 5/5；`webdav_folder_sync_test.dart` 9/9。二轮涉及删除/分页/搜索相关回归（desktop_shell、home_search_delete_refresh、mi01_local_runtime、load_notes_from_local_paging）22/22 通过；首次修复共享 Provider `loadNotesFromLocal` 分页收尾时另跑 mi01/mi05/reference_rebuild_paging/feed_refresh_window/home_sort_switch/notes_pagination_helper/webdav_folder_sync/home_search_delete_refresh 共 58 条全部通过。
- 全量 `flutter test` 分段执行（210 个测试文件中 209 个已跑完，1 个既有文件挂起）：
  - 第 1 段（原全量命令）：跑到 `+2461 -1` 时因 `test/widget_tests/home_shortcut_pills_test.dart` 挂起（既有文件，单独重跑也挂起不退出，已终止进程）。
  - 唯一失败 `test/unit/analytics/analytics_round_isolation_test.dart` 用例「旧后台清理解除 cancel 后保留新轮身份、队列和已上报日期」在全量并行下偶发失败，单独重跑该文件 24/24 全部通过（与本轮改动无关，本轮未改 analytics）。
  - 第 2 段（剩余 88 个文件，排除已知挂起的 `home_shortcut_pills_test.dart` 与已单独通过的 `desktop_shell_test.dart`）：**+955 全部通过**（`All tests passed!`，exit 0，约 5 分钟）。
- 合计：209/210 个测试文件运行完毕、无失败（其中 1 个既有无关注入偶发失败需单独通过；1 个既有文件挂起无法完成）。

### P7 Windows Release 构建（✅ 完成）

- `flutter build windows --release` 成功（构建约 197s），输出 `build\windows\x64\runner\Release\inkpaper.exe`。
- 目录核查：`inkpaper.exe`、`flutter_windows.dll`、`data\app.so`、`data\icudtl.dat`、`data\flutter_assets\`（含字体、图标、资源、shaders）、共 10 个 DLL（`flutter_windows.dll`、`dartjni.dll` + 8 个插件 DLL：audioplayers_windows / file_selector_windows / flutter_secure_storage_windows / local_auth_windows / permission_handler_windows / record_windows / share_plus / url_launcher_windows），整个目录共 45 个文件、约 44.3 MB。SQLite 由 `sqlite3` 包经 Dart Native Assets（`data\flutter_assets\NativeAssetsManifest.json`）编入 `app.so`，无需单独 `sqlite3.dll`。
- 运行验证：
  - 直接运行 Release 目录 `inkpaper.exe`：进程保持运行，窗口标题「InkPaper 小纸笔记」。
  - 临时移走现有数据库再启动 Release：首次启动自动创建全新 `notes.db`（81920 字节，与 Debug 初始化结果一致），随后恢复原库。
  - 分发包首次构建：`build\windows\x64\runner\InkPaper-1.1.158-windows-x64.zip`（19.67 MB，53 个条目，SHA256 `C48D004F2236EB089756BFE08BCAC5E6DF53551C3273D46AE5D8BDA75EFD6BB8`），解压到含中文与空格的独立目录 `%TEMP%\InkPaper 独立验证\小纸笔记` 后启动成功（进程存活、标题正确），随后清理临时目录。
- **二轮补强重构建（含全部 3 个修复）**：`flutter build windows --release` 成功（143.4s，日志 `F:\VibeCoding_Setup_BuildTools\win_build_release_fix3.log`，exit 0），`data\app.so` 19,579,784 字节（2026-12-20 11:39）。重打分发包 `build\windows\x64\runner\InkPaper-1.1.158-windows-x64.zip`：**20,631,329 字节（19.68 MB）、54 个条目、SHA256 `8A8A813DEFAB18DDB87DAAE8B7BCB98D1578084A1948941C33896FA34B541B82`**。实机用新构建复测：新建带标签笔记并保存 →「全部笔记 2 篇 / 标签 1」→ 编辑区更多操作删除并确认 → 3 秒内标签树变「还没有标签，在笔记里输入 #标签」、头部与侧栏计数变为「全部笔记 1 篇 / 1」；点「刷新列表」后列表底部不再出现常驻加载圈。验证后已关闭应用，并清理本次冒烟产生的测试数据目录 `%APPDATA%\com.didichou\InkPaper`（回到全新首启状态）。
- **纸本审美改造重构建（最终交付包）**：`flutter build windows --release` 成功（129.2s，日志 `F:\VibeCoding_Setup_BuildTools\win_build_release_settings_drawer.log`，exit 0），`data\app.so` 19,481,480 字节（2026-12-20 12:48），Release 目录 46 个文件、约 44.15 MB。重打分发包 `build\windows\x64\runner\InkPaper-1.1.158-windows-x64.zip`：**20,579,736 字节（19.63 MB）、54 个条目、SHA256 `DE6F9D9F6B2F12CC02279019CBB771060DAA47CBB5032649F8A31C6A6C3AF630`**（替换旧包；版本号仍为 1.1.158+10261，未升版；含左侧抽出设置面板）。此前一次含纸本改造的首包为 137.4s / app.so 19,465,096 字节 / ZIP 20,578,446 字节 / SHA256 `44B35C67C46F034EF3DBD11ADDD8C3B467357F9402B0A0C97E9BBCA49AE5F419`（不含设置面板）。
- **设置工作区重构建（最终交付包）**：`flutter build windows --release` 成功（152.0s，日志 `F:\VibeCoding_Setup_BuildTools\win_build_release_settings_workspace.log`，exit 0），`data\app.so` 19,481,480 字节（2026-12-20 13:20），Release 目录 46 个文件、46,297,609 字节（约 44.15 MB）。重打分发包 `build\windows\x64\runner\InkPaper-1.1.158-windows-x64.zip`：**20,591,308 字节（19.64 MB）、54 个条目、SHA256 `C5D8AC2C4164BC4564C3956AF776E0A84CBA7FC670F3E29145A1558A0556CA5E`**（替换旧包；版本号仍为 1.1.158+10261，未升版；设置改为左侧常驻目录 + 右侧内容栈工作区，移除旧滑出面板）。

### Android 构建回归（Debug ✅ / Release ⛔ 缺签名）

- `flutter doctor`：Android toolchain 可用（Android SDK 35.0.0）。
- `flutter build apk --debug`：✅ 成功（约 204s），产物 `build\app\outputs\flutter-apk\app-debug.apk`（184,924,298 字节）。说明共享层改动未破坏 Android 编译。
- `flutter build apk --release`：⛔ 失败于既有项目签名约束——`android/app/build.gradle` 第 26 行要求 `android/key.properties` 提供完整签名凭据（该文件被 gitignore，本机不存在）。未绕过、未伪造签名，需要用户在有发布签名配置的环境执行。

### Git 提交（✅ 已在 `feature/windows-desktop` 上分模块提交，未 push、未合并）

- `78d4590` feat(windows): 新增 Windows Runner 工程与桌面窗口配置
- `22397f6` feat(platform): 新增平台能力抽象、SQLite FFI 与桌面路径适配
- `e94a488` feat(desktop): 三栏桌面 UI 与 WebDAV 文件级双向同步
- `ea21424` test+docs: 桌面 UI 与 WebDAV 同步测试及交付文档
- `9f6326e` docs: 回填 Release 运行验证、Android 构建回归与最终测试结果
- `d6e697e` docs: 记录原仓库状态的外部变化（本轮未触碰原工作区）
- `412fe7b` fix(desktop): 修复刷新后列表常驻加载圈、删除后标签与总数不刷新、搜索竞态，并补桌面与 WebDAV HTTP 集成测试
- `055cf1d` docs: 回填二轮补强的实测与校验值（提交号见 `git log`；未 push、未合并）。
- `3a3b9a3` feat(ui): polish note scope pickers and home filters（`git cherry-pick -x` 自 `main@de20c1b`，纸本筛选/菜单组件）
- 纸本审美改造的桌面样式提交：`style(desktop): …`（提交号见 `git log`；未 push、未合并）。
- 设置抽屉补丁提交：`style(desktop): …`（见 `git log`；未 push、未合并）。
- 注：`docs/` 在原仓库 `.gitignore` 第 172 行被忽略，三份文档用 `git add -f` 纳入本分支版本管理；pre-commit 钩子（`.githooks/pre-commit`）跑 `dart format --set-exit-if-changed`，提交前需先对 `.dart` 文件执行 `dart format` 并 `git add`。

## 已完成任务

- 独立 Worktree 与分支，单仓库；原工作区零修改。
- Windows 工程 + P1 平台接入 + P2 桌面 UI + P4 同步引擎 + 新增 16 条测试 + Debug/Release 构建与运行验证 + Android Debug 构建回归 + 三份文档 + 4 个 Git 提交。

## 正在执行任务

- 无（主交付与二轮补强均已完成；剩余项见「下一步工作」）。

## 最新测试结果

见下方「测试日志」汇总表。

## 当前问题（详见交付文档 §9）

1. `test/widget_tests/home_shortcut_pills_test.dart` 挂起（既有问题，与本轮改动无关）。
2. `obsidian_import_performance_test.dart` 单文件约 6 分钟，全量测试需充足超时。
3. Windows 无系统级提醒通知；桌面首启跳过 AnalyticsConsent 欢迎页。
4. WebDAV 同步未做真实服务端到端；无冲突解决 UI。
5. Android Debug 已通过；Android Release 因本机缺少 `android/key.properties` 签名配置无法产出（既有项目约束）。
6. 二轮补强已完成 Release 版真实 GUI 冒烟；仍未在实机逐项点验：桌面待办视图、图片插入/附件打开、导入导出文件对话框、配真实 AI Key 的对话。
7. `windows\flutter\ephemeral\.plugin_symlinks` 需 Junction；`flutter clean` 后要重建；Runner 源码注释禁止非 ASCII。
8. 桌面侧未找到独立的「最近删除」导航入口（删除确认框与 SnackBar 提示可在「最近删除」/设置中恢复；设置页「数据清理」子页未在二轮冒烟中逐项确认其恢复入口）。

## 下一步工作

1. 剩余 GUI 冒烟项：桌面待办视图、图片插入/附件打开、导入导出文件对话框、配真实 API Key 的 AI 对话；顺带确认/补齐桌面「最近删除」入口。
2. 真实第三方 WebDAV 服务双端联调（目前只到本机回环假 WebDAV 的真实 HTTP 协议层）；冲突解决 UI；远端 trash 恢复 UI；Android 自动备份切换与集成测试。
3. 在具备 Android 发布签名（`android/key.properties`）的环境执行 `flutter build apk --release`。
4. 排查既有 `home_shortcut_pills_test.dart` 挂起；评估 Windows 系统通知与桌面首启隐私确认页。

## 测试日志

### 第 1 段（全量首次运行，日志 `F:\VibeCoding_Setup_BuildTools\full_test.log`）

- 已覆盖 122 个测试文件；到达 `+2461 -1` 后因挂起文件终止。
- 1 个失败：`analytics_round_isolation_test.dart`（单独重跑 24/24 通过）。

### 第 2 段（剩余 88 个文件，日志 `F:\VibeCoding_Setup_BuildTools\full_test_2.log`）

- 结果：`05:02 +955: All tests passed!`，exit 0。覆盖了 `test/widget_test.dart`、unit 下 note/serialization/tag/webdav/app_lock 等、`test/widget/settings_*`、`test/widget_tests/*`（除挂起的 `home_shortcut_pills_test.dart`）。

### 汇总

| 测试文件 | 结果 | 备注 |
| --- | --- | --- |
| `test/unit/webdav_folder_sync_test.dart`（新增，内存 fake 服务） | ✅ 9/9 | 单独运行 |
| `test/unit/webdav_http_integration_test.dart`（二轮新增，回环 HTTP 假 WebDAV + 真实 WebDavService） | ✅ 5/5 | 单独运行约 4–16s；HTTP-01~05 |
| `test/unit/load_notes_from_local_paging_test.dart`（二轮新增，内存 sqflite） | ✅ 2/2 | PAGE-DESK-01 / 02 |
| `test/widget_tests/desktop_shell_test.dart`（新增） | ✅ 11/11 | 二轮由 7 条扩至 10 条（DESK-08/09/10）；纸本改造后新增 DESK-11（设置抽屉）；设置工作区轮将 DESK-11 重写为左侧常驻目录 + 右侧内容栈测试，11 条全过 |
| 纸本组件 5 文件合跑（`desktop_shell_test` + `home_feed_options_test` + `note_chat_scope_test` + `random_review_ui_test` + `home_search_paging_test`） | ✅ 35/35 | 纸本审美改造轮 + 设置抽屉轮 + 设置工作区轮（2026-12-20 下午） |
| 第 1 段 122 个文件 | 🟡 2461 通过 / 1 偶发失败 | 1 个失败单独重跑 24/24 通过；因既有文件挂起中断 |
| 第 2 段 88 个文件 | ✅ 955 通过 | 排除已知挂起的既有文件 |
| `test/widget_tests/home_shortcut_pills_test.dart` | ⏳ 挂起 | 既有文件，与本轮改动无关，未纳入统计 |

---

## WP-01 主干合入与 Windows 构建脚手架自动化（✅ 完成 · 2026-12-24）

| 项 | 内容 |
| --- | --- |
| WP 编号 | `WP-01`（Wave 0 第 1 步，串行；本阶段未开启 `WP-02` 或任何并发子代理） |
| 分支 / 提交 | `feature/windows-desktop`；合并提交 `426973a`（`Merge branch 'main' into feature/windows-desktop`，将 `main@392432e` 合入原 `2522ef8`）；脚本与本文档由紧随其后的 `chore(windows): 新增 Windows 构建脚手架脚本并记录 WP-01 进度` 提交落盘 |
| 基线版本 | `1.1.159+10262`（合入 `main` / `feat/release-automation` 领先的 80 个提交，含 `sherpa_onnx ^2.0.4`、本地语音多语言/VAD、设置自动保存、纸本图标与弹层组件等） |
| 测试结果 | `flutter analyze` 0 error（1 条既有 warning `_withdrawConsent`，与 `main` 一致；100 条 info 均为既有）；`flutter test test/widget_tests/desktop_shell_test.dart` 11/11；`test/unit/webdav_folder_sync_test.dart` 9/9（合跑 `+20`）；受冲突影响页面额外回归 58/58；`scripts\windows\build_release.ps1`（Windows PowerShell 5.1，默认参数含 `flutter pub get`；`-SkipPubGet` 与默认调用各跑通一次）全流程成功：analyze 0 error → test 20/20 → `flutter build windows --release` 约 101–102s 成功，无 C4819/C2220 |
| 构建产物 | `build\windows\x64\runner\Release\inkpaper.exe`；Release 目录 48 个文件 / 67.54 MB（新增 `onnxruntime.dll` 17.8 MB、`sherpa-onnx-c-api.dll` 5.86 MB、`dartjni.dll`、`native_assets.json`）；构建日志 `build\windows\logs\build_release_20261224_143314.log` |
| 遗留项 | ① 已核实 `PlatformCapabilities.hasSpeechInput` 仍为 `isAndroid \|\| isIOS`，桌面端不暴露语音输入 UI，`sherpa_onnx` 本轮仅通过编译链接随包携带原生 DLL，真正的桌面离线语音适配留给 `WP-13`；② Release 体积因新增 ONNX 运行时从约 44 MB 增至约 67.5 MB（语音模型权重按主干设计不随包）；③ 既有挂起测试 `home_shortcut_pills_test.dart` 等历史遗留未在本轮处理 |

### 1. 合并与冲突处理（8 个冲突文件）

- `analysis_options.yaml`：同时保留 `windows/**`（桌面端）与 `staging/**`（主干冒烟目录）。
- `lib/screens/ai_settings_screen.dart`：采用主干 1.1.159 的自动保存（`_scheduleAutoSave` / `_persistFields`），移除旧手动保存的 SnackBar / `Navigator.pop`；删除不再使用的 `settings_navigation.dart` 导入。
- `lib/screens/feedback_screen.dart`：保留主干 `SettingsDialog` 按钮结构，成功回调接入 `closeSettingsDestination(context)`（桌面设置工作区内收栈；其他平台回落 `context.pop()`），无需 `go_router` 导入。
- `lib/screens/local_backup_restore_screen.dart`：目录取桌面平台适配 `getAppDataDirectory()`，同时保留主干新增的 `NoteRecordingRepository` 录音打包参数。
- `lib/screens/privacy_policy_screen.dart`：`AppBarNavButton.close(context, onPressed: () => closeSettingsDestination(context))`（主干线框按钮 + 桌面设置收栈语义）。
- `lib/screens/random_review_screen.dart`：采用主干 `AppBarNavButton.menu(context, …)` 并按其签名去掉多余的 `icon:` 参数。
- `lib/screens/webdav_settings_screen.dart`：采用主干自动保存 `_persistCurrentConfig`（`await _appProvider.updateWebDavConfig(config, skipInitialize: true)`），保留桌面端专属「双向同步」入口；删除未使用的 `settings_navigation.dart` 导入。
- `lib/widgets/settings_icons.dart`：合并主干新增 `menu` / `search` 与桌面端 10 个线框图标（`more/chat/checklist/quote/list/codeBlock/rule/attachment/sort/openExternal`），去除两侧重复添加的 `SettingsGlyph.search` 圆形定义。

合并后自动生成项：`windows/flutter/generated_plugins.cmake` 的 `FLUTTER_FFI_PLUGIN_LIST` 新增 `sherpa_onnx_windows`；`pubspec.lock` 随 `pub get` 更新（`sherpa_onnx` 系列 10 条等）。`lib/screens/desktop/`、`lib/platform/`、`lib/services/webdav_folder_sync.dart` 未产生冲突，保持原样。

### 2. 新增 Windows 构建脚手架

- `scripts/windows/setup_symlinks.ps1`：读取 `.flutter-plugins-dependencies` 中 `plugins.windows`（当前 16 个），把缺失/损坏/指向错误的 `windows\flutter\ephemeral\.plugin_symlinks\<插件>` 用 NTFS Junction 重建（`New-Item -ItemType Junction`，失败回退 `mklink /J`，无需管理员权限）；再对照 `windows\flutter\generated_plugins.cmake` 校验 10 个真正参与 CMake 的插件（含 FFI：`jni`、`sherpa_onnx_windows`）。支持 `-VerifyOnly` 只校验不修改、`-ProjectRoot` 指定工程根目录。实测：校验模式先报 15 个缺失 → 实跑新建 15 个 Junction（`audioplayers_windows` 由 `flutter pub get` 建为符号链接）→ 再次校验 16/16 正常。
- `scripts/windows/build_release.ps1`：串联 `flutter pub get`（若因 `.plugin_symlinks` 创建失败，会自动先跑 `setup_symlinks.ps1` 并重试一次）→ `setup_symlinks.ps1` → `flutter analyze`（门禁：0 error；既有 info/warning 打印计数但不阻塞）→ `flutter test`（默认 `test/widget_tests/desktop_shell_test.dart` + `test/unit/webdav_folder_sync_test.dart`，可用 `-TestFiles` 覆盖）→ `flutter build windows --release`（门禁：无 C4819/C2220，产物 `inkpaper.exe` 存在）；输出同步写入 `build\windows\logs\build_release_<时间戳>.log`；支持 `-SkipPubGet` / `-SkipAnalyze` / `-SkipTests`。已在 Windows PowerShell 5.1（`powershell.exe -NoProfile -ExecutionPolicy Bypass`）下验证。

用法：

```powershell
cd 'F:\VibeCoding Project\InkPaper-Windows'
pwsh -NoProfile -File scripts\windows\setup_symlinks.ps1            # 修复缺失/损坏的插件 Junction
pwsh -NoProfile -File scripts\windows\setup_symlinks.ps1 -VerifyOnly # 只校验
pwsh -NoProfile -File scripts\windows\build_release.ps1              # 全流程：pub get → Junction → analyze → 测试 → Release 构建
```

### 3. 验证记录（2026-12-24）

- `flutter analyze`：101 issues，其中 **error 0**、warning 1（`_withdrawConsent` 未引用，`main@392432e` 同样存在）、其余为既有 info。
- `flutter test test/widget_tests/desktop_shell_test.dart test/unit/webdav_folder_sync_test.dart`：`+20: All tests passed!`（11 + 9）。
- 受合并冲突影响页面的额外回归测试（`feedback_screen` / `settings_icons` / `settings_kit` / `ai_settings_screen` / `local_backup_restore_default` / `random_review_ui` / `note_chat_scope` / `home_feed_options` / `home_search_paging` / `welcome_privacy_navigation`）：`+58: All tests passed!`。
- `scripts\windows\build_release.ps1 -SkipPubGet`（Windows PowerShell 5.1）：analyze 0 error → test 20/20 → build 101.2s 成功，无 C4819/C2220，总耗时 02:12。
- `scripts\windows\build_release.ps1` 默认参数（Windows PowerShell 5.1，含 `flutter pub get`）：pub get 退出码 0 → setup_symlinks 16/16 正常 → analyze error=0 / warning=1 放行 → test 20/20 → build 成功（02:11），无 C4819/C2220。
- `dart format --output=none --set-exit-if-changed`（7 个冲突 Dart 文件）：通过；`.githooks/pre-commit` 在合并提交时通过。
- 未触碰原工作区 `F:\VibeCoding Project\InkPaper`；`android/` 仅随 `main` 自身提交带入，未做额外改动；`DatabaseService` 表结构未变更。

---

## WP-02 DesktopShell 状态拆解与性能隔离（✅ 完成 · 2026-12-24）

| 项 | 内容 |
| --- | --- |
| WP 编号 | `WP-02`（Wave 0 第 2 步，串行单子代理；未创建子代理，未开启 WP-03 及之后任务，未预装插件，未 push） |
| 分支 / 基线 | `feature/windows-desktop`，HEAD 基线 `762006f`（已合入 main@392432e，版本 1.1.159+10262）；提交信息前缀 `refactor(desktop)`。首拆提交 `719a33b`（拆分状态层 + 连接器 + 既有 11 条 widget 测试零回归），收尾提交 `a440c6a`（对齐搜索变更即时通知 + 清理 WP-02 单测 lint），均未 push、未 `--no-verify` |
| 目标 | 把 1226 行巨型 `DesktopShell` 拆为清晰状态层 + 视图壳；顶层 `build()` 移除 `context.watch<AppProvider>()`，各栏按需 `Selector` 精准订阅，避免无关状态变化整棵三栏树重建 |
| 结果 | `desktop_shell.dart` 由 1226 行降至 **390 行**；既有 11 条 widget 测试 **11/11 零回归**；新增 Controller 单测 **20/20 通过**；全量 `flutter analyze` **102 issues（0 error / 1 既有 warning `_withdrawConsent` / 101 既有 info）**，WP-02 改动 / 新增文件 0 error / 0 warning / 0 info；`flutter build windows --debug` 成功 |

### 1. 新目录结构

```
lib/screens/desktop/
├── desktop_shell.dart                 # 重构后视图壳（390 行）：组装三栏、全局快捷键、生命周期
├── desktop_nav_panel.dart            # 既有，未改动
├── desktop_note_list.dart            # 既有，未改动
├── desktop_editor_pane.dart           # 既有，未改动
├── desktop_style.dart / desktop_paper.dart / desktop_tag_tree.dart
├── desktop_settings_page.dart / desktop_tag_actions.dart / desktop_note_text.dart
├── state/                            # 新增：4 个轻量 ChangeNotifier
│   ├── desktop_workspace_controller.dart
│   ├── desktop_layout_controller.dart
│   ├── desktop_search_controller.dart
│   └── desktop_tag_index_controller.dart
└── shell/                            # 新增：纯展示连接器 / 组装体 / 交互辅助
    ├── desktop_nav_connector.dart
    ├── desktop_note_list_connector.dart
    ├── desktop_editor_connector.dart
    ├── desktop_shell_body.dart
    ├── desktop_shell_actions.dart
    ├── desktop_shell_shortcuts.dart
    └── desktop_note_visibility.dart

test/unit/
├── desktop_workspace_controller_test.dart
├── desktop_search_controller_test.dart
├── desktop_tag_index_controller_test.dart
└── desktop_layout_controller_test.dart
```

### 2. 4 个 Controller 对外接口摘要

**`DesktopWorkspaceController`**（`state/desktop_workspace_controller.dart`，无注入依赖）
- 构造：`DesktopWorkspaceController()`
- 可读状态：`section`（`DesktopSection`）、`activeTag`、`selectedNoteId`、`cachedSelectedNote`、`creatingDraft`、`draftSeed`、`multiSelectIds`（不可变视图）、`settingsOpen`、`settingsLocation`、`hasSelection`
- 公开方法：`selectSection(DesktopSection)`、`selectTag(String)`、`selectNote(Note)`、`startNewNote({String? seed})`、`cancelDraft()`、`onDraftCreated(Note)`、`onNoteDeleted(Note)`、`clearSelection()`、`openSettings(String location)`、`closeSettings()`、`toggleMultiSelect(String)`、`clearMultiSelect()`、`retagActiveTag(String oldTag, String newTag)`

**`DesktopLayoutController`**（`state/desktop_layout_controller.dart`，存储可注入，可单测）
- 存储接口：`abstract class DesktopLayoutStore { Future<double?> readDouble(String); Future<void> writeDouble(String, double); Future<bool?> readBool(String); Future<void> writeBool(String, bool); }`；生产实现 `SharedPreferencesDesktopLayoutStore`（默认走 `SharedPreferences.getInstance()`）
- 构造：`DesktopLayoutController({DesktopLayoutStore? store})`
- 持久化 key：`desktop.layout.navWidth`、`desktop.layout.listWidth`、`desktop.layout.navCollapsed`、`desktop.layout.zenMode`、`desktop.layout.editorPreview`
- 安全默认 / 钳制：左栏默认 224（180–320）、中栏默认 316（240–460）；折叠 / 禅模式 / 预览模式默认 false；读取或写入异常均回退默认值、不阻塞界面
- 可读状态：`navWidth`、`listWidth`、`navCollapsed`、`zenMode`、`previewMode`、`isLoaded`
- 公开方法：`load()`、`setNavWidth(double)`、`setListWidth(double)`、`setNavCollapsed(bool)`、`setZenMode(bool)`、`setPreviewMode(bool)`

**`DesktopSearchController`**（`state/desktop_search_controller.dart`，取数函数注入）
- 取数类型：`typedef DesktopSearchFetcher = Future<NoteSearchPage> Function(String query, {String? afterCreatedAt, String? afterId})`
- 构造：`DesktopSearchController({Duration debounceDuration = const Duration(milliseconds: 220)})`
- 可读状态：`query`、`trimmedQuery`、`isSearching`、`results`（不可变）、`hasMore`、`loading`、`searchSeq`
- 公开方法：`onChanged(String value, {required DesktopSearchFetcher fetcher})`（220ms 防抖）、`clear()`、`runSearch({required bool reset, required DesktopSearchFetcher fetcher})`（`_searchSeq` 序号竞态保护）、`loadMore({required DesktopSearchFetcher fetcher})`、`dispose()`

**`DesktopTagIndexController`**（`state/desktop_tag_index_controller.dart`，可见笔记取数注入）
- 取数类型：`typedef DesktopVisibleNotesFetcher = Future<List<Note>> Function()`
- 构造：`DesktopTagIndexController({required DesktopVisibleNotesFetcher fetchVisibleNotes})`
- 可读状态：`tagCounts`（不可变）、`expandedTags`（不可变）、`isLoading`、`tagTree`
- 公开方法：`refreshIfRevisionChanged(int currentRevision, {required bool isInitialized})`（监听 `DatabaseService.notesRevision` 后排微任务重建）、`onOptimisticDelete()`（乐观删除后主动重建，刷新标签计数）、`reload()`（带重入排队 `_reloadPending`）、`toggleExpanded(String)`、`expandParents(List<String>)`、`retireTagPrefix(String)`、`tagExists(String)`

### 3. 改动 / 新增文件清单

- 修改：`lib/screens/desktop/desktop_shell.dart`（1226 → 390 行；未改动 `desktop_nav_panel.dart` / `desktop_note_list.dart` / `desktop_editor_pane.dart`，三者仅经既有 props 接线，无最小改动）
- 新增 `state/`：4 个 Controller（见上）
- 新增 `shell/`：
  - `desktop_nav_connector.dart`：`Consumer2<Workspace, TagIndex>` + `Selector<AppProvider, _NavSlice>`（订阅总笔记数 / WebDAV 配置 / 上次结果）
  - `desktop_note_list_connector.dart`：`Consumer2<Workspace, Search>` + `Selector<AppProvider, _ListSlice>`（订阅笔记集合 / 排序 / 加载态 / 续页态）
  - `desktop_editor_connector.dart`：`Consumer2<Workspace, Search>` + `Selector<AppProvider, Note?>`（按选中 id 精准订阅笔记内容）
  - `desktop_shell_body.dart`：窗口断点 + 紧凑 / 三栏组装体；紧凑态用 `Consumer<Workspace>` 判定是否让位给编辑区
  - `desktop_shell_actions.dart`：笔记 / 标签右键菜单、标签重命名 / 删除、刷新、续页、WebDAV 立即同步、分享内容落库
  - `desktop_shell_shortcuts.dart`：全局快捷键映射构建（Ctrl/⌘+N、Ctrl/⌘+F、Ctrl/⌘+S、Ctrl+1~4、F5、Esc）
  - `desktop_note_visibility.dart`：分区 / 标签 / 搜索态可见列表纯函数 + 标题 / 空态文案
- 新增测试：`test/unit/desktop_workspace_controller_test.dart`（6）、`desktop_search_controller_test.dart`（5）、`desktop_tag_index_controller_test.dart`（5）、`desktop_layout_controller_test.dart`（4），合计 **20 条**

### 4. 订阅方式与顶层 build 核验

- 顶层 `desktop_shell.dart` 的 `build()` 已**无** `context.watch<AppProvider>()`、`Provider.of<AppProvider>(context)`（非 listen:false）；唯一 `Provider.of` 已在 `didChangeDependencies` 改为 `context.read<AppProvider>()`（仅用于挂 Provider 监听，不触发重建）。
- Provider 侧切片订阅全部位于 `shell/` 连接器：导航 `_NavSlice`、列表 `_ListSlice`、编辑区 `Note?`；工作区 / 标签索引 / 搜索状态由对应 `Consumer` / `Consumer2` 隔离。
- 壳层仅保留一个到 `DesktopWorkspaceController` 的监听（设置工作区显隐与 location 等壳层分支状态触发重建）；各栏内部状态订阅不受影响。

### 5. 验证记录（2026-12-24）

- `dart format`：改动 / 新增 Dart 文件全部格式化通过（pre-commit 钩子 `dart format --output=none --set-exit-if-changed`）。
- `flutter analyze lib/screens/desktop/ test/unit/`：0 error / 0 warning / 0 info；全量 `flutter analyze`：**102 issues = 0 error + 1 warning + 101 info**。warning 1 为既有基线 `lib/services/analytics/analytics_coordinator.dart:520 _withdrawConsent`（本轮未改该文件）；101 条 info 全部位于既有未改动文件，WP-02 改动 / 新增的 4 个 Controller、7 个 `shell/` 连接器、`desktop_shell.dart` 与 4 个新单测文件均 0 info。
- `flutter test test/widget_tests/desktop_shell_test.dart test/unit/desktop_workspace_controller_test.dart test/unit/desktop_search_controller_test.dart test/unit/desktop_tag_index_controller_test.dart test/unit/desktop_layout_controller_test.dart`：**31/31 全部通过**（既有 widget 测试 **11/11 零回归**，既有测试文件未改动；新增 Controller 单测 **20/20**）。
- 新增 Controller 单测：**20/20 全部通过**——搜索 220ms 防抖（窗口内不取数、连续输入只触发一次）、**输入新关键词立即通知且 loading=true、结果仍为旧值直到防抖触发**、`_searchSeq` 迟到结果丢弃、清空重置；删除笔记后标签计数刷新、重建异常保留旧计数、展开态退役；布局宽度 / 折叠 / 禅模式 / 预览模式经内存 fake 存储持久化并可被新实例读回、越界钳制、读取失败回退默认；工作区选择 / 草稿 / 设置 / 标签跟随。
- `flutter build windows --debug`：成功，产物 `build\windows\x64\runner\Debug\inkpaper.exe`（约 72.3s）。
- 白名单核验：未改 `pubspec.yaml` / `pubspec.lock` / `android/` / `windows/` / `lib/models/` / `lib/providers/` / `lib/services/` / 既有测试文件；未引入新依赖；原仓库 `F:\VibeCoding Project\InkPaper` 全程只读。

### 5.1 收尾对齐（2026-12-24，提交 `a440c6a`）

- **搜索变更即时通知对齐**：基线 `762006f` 的 `_onSearchChanged` 在 `query != _query` 分支里调用 `setState(...)` 立即重建（`_query` 更新、`_searchSeq++`、`_searchLoading = true` 立刻反映到 UI）；首拆版 `DesktopSearchController.onChanged` 的非空分支只改字段并排 Timer，缺 `notifyListeners()`，220ms 防抖窗口内 `isSearching` / `loading` 变化不会通知订阅者，与原行为不一致。收尾在「关键词变化」分支末尾补 `notifyListeners()`（保持窗口内不取数、只通知一次），并补单测「输入非空新关键词后立即通知且 loading=true，结果仍为旧值直到防抖触发」。
- **单测 lint 清理**：首拆版 3 个新单测文件共 15 条 info——`desktop_search_controller_test.dart`（`directives_ordering` ×1、`avoid_redundant_argument_values` ×2、`require_trailing_commas` ×5）、`desktop_tag_index_controller_test.dart`（冗余实参 ×2、尾逗号 ×3）、`desktop_workspace_controller_test.dart`（冗余实参 ×2）。经 `dart format` 后手工补集合字面量尾逗号、去掉与默认值相同的实参（`DateTime(2026, 1, 1)` → `DateTime(2026)`）、import 按 models → screens → services 字母序整理；清理后 4 个新单测文件 0 info。
- **行数复核**：`desktop_shell.dart` 390 行（≤400）；`state/` 155（workspace）/ 180（layout）/ 148（search）/ 116（tag_index）；`shell/` 97（nav）/ 145（note_list）/ 106（editor）/ 136（body）/ 427（actions）/ 36（shortcuts）/ 73（visibility）。

### 6. 遗留项 / 风险

- `DesktopLayoutController` 已持有宽度 / 折叠 / 禅模式 / 预览模式并接入持久化，但左 / 中栏拖拽改宽、左栏折叠 toggle 的 UI 尚未接线（属 WP-08 分栏拖拽）；当前宽度仍按既有断点硬编码计算。
- 编辑器预览模式当前仍由 `DesktopEditorPane` 内部状态持有；Controller 的 `previewMode` 已持久化预留，待 WP-06 编辑区重写时真正接通。
- 多选集合 `multiSelectIds` 为占位状态，批量操作 UI 留给 WP-09。
- 本轮未跑全量 `flutter test`（既有 `home_shortcut_pills_test.dart` 挂起为历史遗留）；仅回归了桌面 widget 测试与新增 Controller 单测。

---

## Wave 1 并发交付与主控装配（WP-03 / WP-05 / WP-06 / WP-08）（2026-12-24）

### 0. 依赖前置

- 提交 `3ee29ab chore(windows): Wave 1 预装桌面插件并重建符号链接`：`pubspec.yaml` 统一新增 `window_manager: ^0.5.2`（经典 C++ 插件版；0.6.0 起为 nativeapi 破坏性重写，不采用）、`desktop_drop: ^0.8.4`（0.9.x 要求 `cross_file ^0.4`，与 dev 依赖 `image_picker_platform_interface 2.11.2` 冲突）、`pasteboard: ^0.6.2`（未用 `super_clipboard`：依赖 Rust/cargokit，本机无 Rust 工具链）。
- `.plugin_symlinks` 20 个 Windows 插件全部重建为 NTFS Junction（含 `window_manager`、`screen_retriever_windows`、`desktop_drop`、`pasteboard`）；`generated_plugins.cmake` / `generated_plugin_registrant.cc` 已重新生成。

### 1. 四路并发产出（各自独占白名单，零越界）

| WP | 新增 / 修改文件 | 行数 | 要点 |
| --- | --- | --- | --- |
| WP-03 1A | `windows/runner/main.cpp`（改，装配后 90 行） | 90 | `CreateMutexW(Global\InkPaper_SingleInstance_Mutex)` 单实例；二次启动 `FindWindowW(类名, 窗口标题)` → `ShowWindow(SW_RESTORE)` + `SetForegroundWindow` 后退出；纯 ASCII 注释 |
| | `lib/platform/desktop_window_service.dart` + `test/unit/desktop_window_service_test.dart` | 587 / 365 | 可注入 `DesktopWindowAdapter` / `DesktopWindowStore`；窗口几何持久化（`desktop.window.*`）、越界 <25% 重叠回退居中 1360×860 / 最小 960×600、关闭拦截（flushSave 2s 超时兜底） |
| WP-05 1B | `lib/platform/desktop_clipboard_service.dart`、`editor/desktop_media_import.dart`、`editor/desktop_drop_zone.dart`、`editor/desktop_image_lightbox.dart` + 3 个测试 | 197 / 244 / 207 / 486 | 剪贴板贴图落盘 `img_<ms>_<6位hash>.png` + `file://` 原生路径 Markdown；拖拽分发（图片 / 附件 / `.md` 交宿主询问）；纸本灯箱（滚轮 25%–800%、1:1、适应窗口、旋转 90°、Esc、工具条） |
| WP-06 1C | `editor/markdown_smart_editing.dart`、`editor_find_replace_bar.dart`、`editor_split_view.dart`（装配后 337 行）、`editor_status_bar.dart` + 3 个测试 | 457 / 519 / 260→337 / 301 | `EditorViewMode { edit, split, preview }` 三态；Enter 续行 / Tab 缩进 / Ctrl+B I K ` Ctrl+Shift+X 格式化 / 成对符号闭合；`FindReplaceEngine` + 查找替换浮条；28px 状态栏（字数 / 阅读时长 / 保存态 / 三态按钮 / 90%–140% 缩放） |
| WP-08 1D | `shell/desktop_resizable_divider.dart`、`shell/desktop_command_palette.dart` + 2 个测试 | 165 / 770 | 1px 发丝线 + 5px 热区拖拽分隔线（双击复位、hover 2px accent）；命令面板（距顶 14%、宽 560、笔记/标签/命令三组、↑↓ Enter Esc、150ms 淡入 + 0.98→1 微缩放、`buildDesktopDefaultCommands` 10 条命令） |

### 2. 主控统一装配（本提交）

- **补丁收口**：
  - `windows/runner/main.cpp`：抽出 `kInkPaperWindowTitle = L"InkPaper \u5C0F\u7EB8\u7B14\u8BB0"`，`FindWindowW(kInkPaperWindowClassName, kInkPaperWindowTitle)` 防止误唤起其他 Flutter Windows 应用；`CloseHandle` 前均补 `!= nullptr` 判断。
  - `lib/screens/desktop/desktop_style.dart`：`DesktopTokens` 新增 `warning(context)`（浅 `#B87D28` / 深 `#E0B05C`）与 `elevatedSurface(context)`（浅 `#FFFFFF` / 深 `#252525`）；状态栏 `dirty` 改用 `warning`，命令面板底色改用 `elevatedSurface`。
  - `DesktopLayoutController`：`previewMode` 升级为 `EditorViewMode viewMode` 三态持久化（字符串键 `desktop.layout.editorView` = `edit/split/preview`）；读取时字符串键缺失或非法回退旧布尔键 `desktop.layout.editorPreview`；写入三态时同步写旧布尔键便于降级；`previewMode` / `setPreviewMode(bool)` 保留为兼容别名；`DesktopLayoutStore` 新增 `readString/writeString`（带默认空实现，旧 fake 无需改动）。
- **`lib/main.dart`**：`initializePlatformDatabase()` 后 `await DesktopWindowService.instance.ensureInitialized()`；`runApp` 后异步 `applyRestoredGeometry()`（失败仅记日志）。
- **`lib/screens/desktop/desktop_shell.dart`**：`initState` 调 `DesktopWindowService.instance.configureCloseHandlers(flushSave: _flushEditor)`（托盘回调待 WP-04）；只监听布局控制器的禅模式切换（拖拽改宽不重建整壳）；新增 `_toggleZenMode`、`_focusGlobalSearch`、`_handleCtrlF`（焦点作用域判定）、`_handleEscape`（文内查找 → 禅模式 → 清空搜索）、`_openCommandPalette`（笔记 = `DesktopNoteText.titleOf` + 首标签；标签 = `tagIndex.tagCounts`；命令 = `buildDesktopDefaultCommands`，接通新建 / 同步 / 主题切换 / 禅模式 / 设置 / 随机漫步 / AI 洞察 / 问笔记 / 最近删除，待办中心暂无对应路由保持占位）。
- **`shell/desktop_shell_body.dart`**：`context.watch<DesktopLayoutController>()` 读取 `navWidth/listWidth/viewMode/zenMode`；宽度 `<1120` 折叠图标栏（64）、`<820` 紧凑两栏（260）保持原断点逻辑；展开态两处分隔线换为 `DesktopResizableDivider`（`onChanged: layout.setNavWidth/listWidth`，双击复位 224 / 316）；禅模式只保留编辑区；注入编辑区 `viewMode / onViewModeChanged / zenMode / onToggleZenMode`。
- **`shell/desktop_shell_shortcuts.dart`**：新增 `Ctrl/⌘+K`、`Ctrl/⌘+P` 命令面板，`Ctrl/⌘+Shift+Z` 禅模式，`Ctrl/⌘+Shift+F` 任意位置聚焦全局搜索；`Ctrl/⌘+F` 改走壳层 `_handleCtrlF` 作用域判定；`Esc` 走 `_handleEscape`。
- **`shell/desktop_editor_connector.dart`**：透传 `viewMode / onViewModeChanged / zenMode / onToggleZenMode`。
- **`lib/screens/desktop/desktop_editor_pane.dart`**：
  - 编辑 / 分栏 / 纯阅读统一走 `EditorSplitView`（保留 `Key('desktop-editor-field')` 与宿主 `FocusNode`）；`previewBuilder` 挂载真实 `MemosMarkdownRenderer`（保留 `onTagTap/onLinkTap/onCheckboxTap`），`onImageTap` 打开纸本灯箱，灯箱「另存为」接 `FilePicker.platform.saveFile(bytes: …)`；
  - `FocusNode.onKeyEvent` 接 Markdown 智能编辑：Enter 续行、Tab/Shift+Tab 缩进、Ctrl+B/I/K/`` ` ``/Ctrl+Shift+X 格式化、Ctrl+E 三态循环、Ctrl+F 打开文内查找、Ctrl+H 打开文内替换；`MarkdownPairCloserFormatter` 接 `inputFormatters`；
  - `EditorFindReplaceBar` 浮于正文右上（增量 key 每次打开重置），`EditorStatusBar` 置底（`ValueListenableBuilder` 随输入逐字刷新字数 / 保存态）；头部预览按钮改为三态循环，新增禅模式线框按钮；头部脏状态改用 `warning`；
  - `DesktopDropZone` 包裹整面板：图片 / 附件落盘后插入 Markdown，`.md` 弹 `SettingsDialog` 询问「插入当前笔记 / 导入为新笔记」；`EditorSplitView.onPasteImage` 接入 `DesktopClipboardService`，Ctrl+V 先查剪贴板图片，无图回退纯文本粘贴。
- **`lib/widgets/memos_markdown_renderer.dart` / `simple_memo_content.dart`**：仅新增可选 `onImageTap` 透传（为空时完全沿用内置图片查看器，不影响移动端）。
- **`EditorSplitView` 增量扩展**：`fieldKey`、`inputFormatters`、`onPasteImage`（内部 `Shortcuts + Actions` 接管 Ctrl/⌘+V，无图时用 `Clipboard.getData` 纯文本粘贴兜底）。
- **装配期修复**：① `DesktopResizableDivider` 拖拽位移改为累计 `_accumulatedDx`（原先 `起始宽度 + 单帧 delta` 会丢位移）；② `DesktopClipboardService` 只在确实读到图片时缓存、落盘后立即清空缓存（原先首次粘贴纯文本会把 `null` 永久缓存，导致后续截图永远识别不到），补 1 条单测。
- **快捷键约定（DESK-08 同步更新）**：焦点在编辑区时 `Ctrl+F` 打开文内查找、`Ctrl+H` 打开文内替换；焦点在编辑区外时 `Ctrl+F` 聚焦全局搜索；`Ctrl+Shift+F` 任意位置聚焦全局搜索；`Ctrl+K / Ctrl+P` 命令面板；`Ctrl+Shift+Z` 禅模式；`Esc` 依次关闭文内查找 → 退出禅模式 → 清空全局搜索。

### 3. 验证记录（2026-12-24）

- `flutter analyze`：**101 issues = 0 error + 1 warning（既有 `analytics_coordinator.dart:520 _withdrawConsent`）+ 100 info**；本波新增 / 改动文件 **0 error / 0 warning / 0 info**。
- `flutter test --concurrency=1 <15 个桌面/同步测试文件>`：**179/179 全绿**（日志 `build\windows\logs\wave1_integration_tests.log`）：`desktop_shell_test.dart` 16 条（既有 11 条 + 新集成 5 条：DESK-08a 文内查找/替换、08b 全局搜索作用域、08c Ctrl+K 命令面板选笔记、08d 禅模式切换与 Esc 退出、08e 拖拽改宽与双击复位、08f Ctrl+E 三态循环与真实渲染）；`desktop_window_service_test` 12、`desktop_media_clipboard_test` 12、`desktop_media_import_test` 11、`desktop_media_lightbox_test` 9、`desktop_markdown_smart_editing_test` 33、`desktop_find_replace_test` 15、`desktop_editor_components_test` 11、`desktop_resizable_divider_test` 11、`desktop_command_palette_test` 17、`desktop_layout_controller_test` 7、`desktop_workspace_controller_test` 6、`desktop_search_controller_test` 5、`desktop_tag_index_controller_test` 5、`webdav_folder_sync_test` 9。
- `flutter build windows --release`：**成功**（111.4s，日志 `build\windows\logs\wave1_integration_release.log`）；**C4819 / C2220 = 0**；Release 目录 52 个文件 / 68.32 MB，已含 `window_manager_plugin.dll`、`pasteboard_plugin.dll`、`desktop_drop_plugin.dll`、`screen_retriever_windows_plugin.dll` 及既有 `onnxruntime.dll` / `sherpa-onnx-c-api.dll` / `dartjni.dll`；`generated_plugin_registrant.cc` 已注册三个新插件。
- `dart format --set-exit-if-changed`：改动 / 新增 Dart 文件全部通过。
- Android Debug 回归构建仍因本机访问 `dl.google.com` 被拒（Gradle 联网下载依赖失败）无法验证，与本波无关，`android/` 零改动。

### 4. 审美红线核对（WINDOWS_UI_AESTHETIC_SPEC 六条）

1. **禁用 `Icons.*` 实心图标**：新文件与本轮新增代码 0 处（全部 `SettingsGlyph` 线框图标；灯箱 1:1 为纯文字按钮）。
2. **禁用 Material 蓝焦点 / 大圆角阴影卡片 / 底部黑条 SnackBar**：新组件焦点 / 选中一律 `DesktopTokens.accent`；命令面板为 12px 圆角 + 1px 描边 + 轻投影 + `elevatedSurface` 底色；剪贴板贴图失败仅记日志，`.md` 导入失败复用既有 `SnackBarUtils`（非新引入）。
3. **编辑区 / 列表区不铺灰底**：`EditorSplitView` 输入框 `filled: false` + `hoverColor: Colors.transparent`；拖入浮层为 accent 虚线 + 极浅 `selectedWash`，无重灰蒙层；灯箱遮罩为 `onSurface` 极低透明度。
4. **不限宽全屏**：正文在 edit / split / preview 三态均居中限宽 740px；禅模式编辑区整体再限宽 1040（正文仍 740）。
5. **可点元素必须有 `MouseCursor.click` / hover / tooltip**：分隔线 `resizeColumn` + hover 2px accent 微线；状态栏模式 / 缩放按钮、灯箱工具条、查找浮条按钮均带 tooltip + `MouseCursor.click` + hover；命令面板行支持鼠标点击。
6. **不得溢出**：`desktop_shell_test` 在 800×600、1280×720、1366×768、1440×900、1920×1080 下 `takeException()` 均为 `null`（含禅模式、三态视图、改宽后的布局）。

### 5. 遗留项 / 风险

- **WP-04 托盘未接通**：`DesktopWindowService` 的 `minimizeToTray` 偏好当前自动回退为直接退出；`onMinimizeToTray` 回调待 WP-04 注入。
- **`SettingsGlyph` 线框图标缺口**：禅模式暂用 `eyeOff` / `eye`，灯箱放大缩小 `plus` / `arrowDown`、适应窗口 `split`、旋转 `refresh`、1:1 用文字；期望后续统一补 `zen / zoomIn / zoomOut / rotateCw / zoomFit / zoomActual / swap`。
- **命令面板模糊匹配**仅中文子串 + 英文忽略大小写子串 + ASCII 子序列，暂不支持拼音首字母；「待办中心」命令暂无对应路由保持占位不执行。
- **灯箱**「适应窗口」为复位缩放 1.0 + 清旋转（未按解码尺寸 contain 拟合）；「另存为」经 `FilePicker.platform.saveFile` 写入选定路径。
- **`.md` 导入为新笔记**走 `provider.createNote` 后回调 `onCreated`，导入后停留在当前笔记，不自动跳转到新笔记。
- **`simple_memo_content.dart` / `memos_markdown_renderer.dart`** 新增可选 `onImageTap`，移动端不传时行为不变；`desktop_editor_pane.dart` 引入 `warning` 后头部「有未保存的修改」由 accent 改为 `#B87D28 / #E0B05C`。
- 真机仍需人工复核：单实例唤起（双开 exe）、窗口坐标记忆与越界回退、关闭拦截落盘、系统剪贴板贴图、文件拖入与 `.md` 弹窗、灯箱另存为对话框、命令面板中文输入法下的方向键行为。
- 本轮未跑全量 `flutter test`（既有 `home_shortcut_pills_test.dart` 挂起为历史遗留）；Android Debug 构建因 Gradle 网络受限未验证。

---

## Wave 2 并发交付与主控装配（WP-04 / WP-07 / WP-09）（2026-12-24）

### 0. 依赖前置（提交 `742bdf2`）

- `chore(windows): Wave 2 预装托盘与全局热键插件`：`pubspec.yaml` 新增 `tray_manager: ^0.5.3`（经典 C++ 插件）与 `hotkey_manager: ^0.2.3`（经典联邦，Windows 实现 `hotkey_manager_windows`）；0.8.x / 0.3.0 起为 nativeapi 重写且要求 `sdk ^3.14 / flutter >=3.50`，与本项目不兼容，不采用。
- `flutter pub get` +9 包；`scripts/windows/setup_symlinks.ps1` 重建 21 个 Junction（失败 0）；`flutter analyze` 101 issues 不变；`flutter build windows --debug` 81.7s 通过，产出 `tray_manager_plugin.dll`、`hotkey_manager_windows_plugin.dll`，无 C4819 / C2220。

### 1. 三路并发子代理产出（文件独占白名单，零越界）

| WP | 新增文件 | 行数 | 测试 | 要点 |
| --- | --- | --- | --- | --- |
| WP-04（2A） | `lib/screens/desktop/shell/desktop_title_bar.dart` | 614 | `desktop_title_bar_test` 13 | 38px 自绘标题栏：`kDesktopTitleBarHeight=38`、`kDesktopCaptionButtonWidth=44`；折叠导航 / 品牌 / 命令框（260–360×26，`Ctrl K`）/ 同步状态点 / 最小化·最大化·关闭（CustomPaint 线框 + `SettingsGlyph.close`）；`DesktopTitleSyncState {idle,syncing,error}` |
| | `lib/platform/desktop_tray_service.dart` | 398 | `desktop_tray_service_test` 11 | `DesktopTrayAction {showWindow,newNote,quickCapture,exit}`；可注入 `DesktopTrayAdapter`；`kDefaultTrayIconAssetPath='assets/images/app_icon.ico'`；`configureCallbacks(...)`、`ensureInitialized / setEnabled / show / hide / updateStatus / dispose` |
| | `lib/platform/desktop_hotkey_service.dart` | 261 | `desktop_hotkey_service_test` 9 | `DesktopHotkeyStatus {idle,active,disabled,failed}`；`SharedPreferences` 偏好键 `desktop.hotkey.quickCaptureEnabled`；默认 `Ctrl+Shift+N`（`HotKeyScope.system`）；注册失败降级 `failed` 不抛异常 |
| WP-07（2B） | `editor/editor_trigger_detector.dart`、`editor/editor_tag_suggestions.dart`、`editor/editor_slash_commands.dart`、`editor/editor_autocomplete_overlay.dart`、`editor/editor_inline_ai_bar.dart` | 检测器 / 建议 / 8 条斜杠命令 / 浮层 / AI 条 | `editor_trigger_detector_test` 15、`editor_tag_suggestions_test` 9、`editor_slash_commands_test` 14、`editor_autocomplete_overlay_test` 5、`editor_inline_ai_bar_test` 5 | `#` 标签与 `/` 斜杠触发检测；子序列匹配标签建议；标题/待办/引用/代码块/分割线/插图/日期/AI 续写 8 条命令；浮层锚点计算（`resolveAutocompleteOffset` / `attachEditorOverlay`）；`EditorInlineAiBar` 支持润色/总结/扩写/提取待办/续写，替换、插入下方、丢弃 |
| WP-09（2C） | `list/desktop_list_keyboard.dart`、`list/desktop_batch_action_bar.dart`、`list/desktop_filter_bar.dart` | 键盘状态机 / 批量条 / 筛选条 | `desktop_list_keyboard_test` 19、`desktop_filter_test` 14、`desktop_filter_highlight_test` 10、`desktop_batch_action_bar_test` 4、`desktop_filter_bar_test` 6 | 纯函数键盘模型（↑↓ Enter Delete Ctrl/Shift Click Ctrl+A）；`DesktopNoteFilter`（含图片 / 含待办 / 已置顶 / 时间范围：全部、今天、近 7 天、近 30 天、自定义）与 `applyNoteFilter`；`highlightSearchTerms` 关键词高亮；底部批量条（加标签 / 置顶 / 导出 Markdown / 删除 / 取消选择） |

合计新增 **23 个未跟踪源码 / 测试文件、134 条新测试**；子代理阶段全部通过（`+134`），主控装配前未提交。

### 2. 主控统一装配与决策拍板

- **决策**：① 复制 `windows/runner/resources/app_icon.ico` → `assets/images/app_icon.ico`（8108 字节，与源 SHA 一致；`pubspec.yaml` 的 `assets:` 已包含 `assets/images/`，无需改动；不动 Android 图标）；② 本轮**不改** `settings_icons.dart` 与 `ai_enhanced_service.dart`：`polish / expand / extractTodos` 在装配层映射到 `continueWriting(customPrompt: ...)`，`summarize` 走 `generateSummary`（<200 字报错时回退 `continueWriting` 要点总结）；③ `DesktopWorkspaceController` 新增 `setMultiSelect(Set<String> ids)` 原子替换多选集合并 `notifyListeners`。
- **标题栏 + 托盘 + 热键**：
  - `lib/main.dart`：在 `DesktopWindowService.ensureInitialized()` 后 try/catch 初始化 `DesktopTrayService`、`DesktopHotkeyService`（失败只记日志）。
  - `lib/platform/desktop_window_service.dart`：`waitUntilReadyToShow` 后调用 `setTitleBarStyle(TitleBarStyle.hidden, windowButtonVisibility: false)`（**未改动 Win32 窗口类名与 `kInkPaperWindowTitle`**）；适配器新增 `unmaximize / minimize / startDragging / setTitleBarStyleHidden`；同步监听 `onWindowMaximize / onWindowUnmaximize` 写入 `isMaximizedNotifier`；新增 `minimizeWindow / toggleMaximizeWindow / startDraggingWindow / showAndFocus / hideWindow / requestClose / refreshMaximized / destroyWindow`（非 Windows `_enabled` 短路 + try/catch）；单测新增「标题栏窗口控制」6 条（共 18 条）。
  - `lib/screens/desktop/desktop_shell.dart`：`configureCloseHandlers(flushSave, onMinimizeToTray, onExit)` 真正接通：最小化到托盘 = 隐藏窗口 + 托盘 `show`；退出前 `tray.dispose()` + `hotkey.dispose()`；托盘 `onShowWindow / onNewNote / onQuickCapture / onExit` 全接通，`onExit` 走 flush → dispose → `destroyWindow`；顶部挂 `DesktopTitleBar`（禅模式隐藏；`navCollapsed` 联动折叠按钮；点击命令框打开 `Ctrl+K` 命令面板；同步点状态由 `_syncState` 驱动；`ListenableBuilder` 监听 `isMaximizedNotifier` 切换最大化/还原图标）；初始化顺序 try/catch。
  - `lib/screens/preferences_screen.dart`：仅 `PlatformCapabilities.isDesktop` 展示「桌面端」分组：关闭窗口时最小化到托盘开关（`DesktopWindowService.closeAction / setCloseAction`）与全局速记热键 `Ctrl+Shift+N` 开关（`DesktopHotkeyService.isEnabled / setEnabled`，注册失败副标题给出原因）。
- **编辑区补全与行内 AI（`desktop_editor_pane.dart`）**：
  - `_refreshAutocomplete()` 挂在文本监听，composing 期间跳过、预览模式不触发；标签候选取 `DesktopTagIndexController.tagCounts.keys`，斜杠走 `filterSlashCommands`；浮层用 `resolveAutocompleteOffset` 锚定光标且 `takeFocus: false` **不抢焦点**（`EditorAutocompleteOverlay` / `SlashCommandMenu` 增加 `takeFocus` 可选参数，默认 `true` 兼容原测试）。
  - `_handleEditorKeyEvent` 在浮层打开时优先截获 ↑↓ / Enter / Tab / Esc（循环选中、提交、关闭）；`Ctrl+J` 呼出 `EditorInlineAiBar`（斜杠「AI 续写」触发 `continueWrite: true`）；接通替换选区 / 插入下方 / 丢弃；补全提交后通过 `setState(_clearAutocompleteState)` 立即收起浮层。
- **列表键盘流 + 多选批量 + 筛选高亮（`desktop_note_list.dart`、`desktop_note_list_connector.dart`）**：
  - 列表接入 `DesktopListKeyboardState`（↑↓ Enter Delete Ctrl+Click Shift+Click Ctrl+A、Esc 清多选）；连接器持有 `_listFocusNode`、`_filter`、`_anchorId`、`_statusMessage`（2.5s 内联提示，替代 SnackBar）；可见列表经 `applyNoteFilter` 过滤，筛选态空态文案区分。
  - 搜索框下方接入 `DesktopFilterBar`（**改为 `Wrap` 以适配窄栏**），列表标题/摘要使用 `highlightSearchTerms` 高亮；底部 `DesktopBatchActionBar` 只在多选非空时渲染：批量加标签（`SettingsDialog` + 逐条 `updateNote` 追加 `#tag`，跳过已有）、批量置顶（逐条 `togglePinStatus` 跳过已置顶）、批量删除（二次确认 → 逐条 `deleteNote` → 清多选 + 状态提示）、批量导出 Markdown（按顺序拼 `.md`，`FilePicker.platform.saveFile` 落盘）。
- **装配期修复**：① `desktop_filter_bar.dart` 由 `Row` 改 `Wrap`——原 `Row` 在 316 宽列表列中溢出 103px（DESK-03/04/05/07/08 回归全部报 RenderFlex overflow），改后窄栏 240px 也不溢出；② 编辑区接受补全后浮层残留——原实现先 `_clearAutocompleteState()` 未触发重建，改 `setState(_clearAutocompleteState)`；③ 清理连接器中未使用的 `provider` 局部变量与 `unawaited(void)` 误用。

### 3. 验证记录（2026-12-24）

- `flutter analyze`：**101 issues = 0 error + 1 预存 warning（`analytics_coordinator.dart:520 _withdrawConsent`，与 `main` 基线一致）+ 100 预存 info**；本波新增 / 改动文件 **0 error / 0 warning / 0 info**。
- `flutter test --concurrency=1`（Wave 2 相关的 16 个测试文件，日志 `build\windows\logs\wave2_test_final.log`）：**172/172 全绿**——`desktop_wave2_assembly_test` 4（新增装配级集成）、`desktop_shell_test` 16、`desktop_title_bar_test` 13、`desktop_batch_action_bar_test` 4、`desktop_filter_bar_test` 6、`editor_autocomplete_overlay_test` 5、`editor_inline_ai_bar_test` 5、`desktop_window_service_test` 18、`desktop_tray_service_test` 11、`desktop_hotkey_service_test` 9、`desktop_list_keyboard_test` 19、`desktop_filter_test` 14、`desktop_filter_highlight_test` 10、`editor_trigger_detector_test` 15、`editor_tag_suggestions_test` 9、`editor_slash_commands_test` 14。
- 新增装配级集成测试 `test/widget_tests/desktop_wave2_assembly_test.dart` 4 条：
  - `W2-INT-01` 标题栏折叠按钮联动 + 命令框打开命令面板；
  - `W2-INT-02` 筛选条过滤 + `Ctrl+Click` 多选唤出批量条 + 删除二次确认（取消不删）+ 取消选择隐藏；
  - `W2-INT-03` 编辑区输入 `#工` 弹出标签补全，焦点仍在正文 `EditableText`，Enter 提交为 `#工作/项目 ` 且浮层收起；
  - `W2-INT-04` 240px 窄栏下筛选条 + 批量条同时展示无溢出。
- 其余 Wave 0/1 桌面回归（find/replace、Markdown 智能编辑、媒体剪贴板/导入、布局/搜索/标签索引/工作区控制器、命令面板、编辑组件、灯箱、分隔线、`webdav_folder_sync`）：单独复跑全部通过（`+223` 与 `+48`）。
- 全量 `flutter test --concurrency=1` 分段实测（日志 `wave2_fulltest_2.log` / `wave2_fulltest_rest.log`）：
  - 前 214 个文件：`+2692`，其中 2 条失败均为 `analytics_contract_test.dart`（夹具写死 2026-11-20 起的日期，客户端按真实当前时间 2026-12-24 判定过期 → 20 条只接受 16 条，**与本波无关、未改 analytics**）；随后在既有 `home_shortcut_pills_test.dart` 第 1 条用例后挂起（历史遗留，已终止进程）。
  - 挂起文件之后的 53 个文件：`+320`，4 条失败均位于未改动的移动端/导入页测试（`note_editor_local_speech_test` 2 条、`obsidian_import_screen_test` 2 条），在本 Windows 宿主机单独重跑同样失败，与本波改动文件无引用关系。
- `flutter build windows --release`：**成功**（126.1s，日志 `build\windows\logs\wave2_release_build.log`），产出 `build\windows\x64\runner\Release\inkpaper.exe`；Release 目录确认含 `tray_manager_plugin.dll`、`hotkey_manager_windows_plugin.dll` 与 `data\flutter_assets\assets\images\app_icon.ico`（8108 字节，与 `windows/runner/resources/app_icon.ico` SHA 一致）。
- `dart format`：本波改动 / 新增 Dart 文件全部格式化通过。

### 4. 审美红线核对（WINDOWS_UI_AESTHETIC_SPEC 六条）

1. **禁用 Material `Icons.*`**：本波新增 / 改动代码 0 处 `Icons.*`（全部 `SettingsGlyph` 线框图标；标题栏 caption 按钮按 1.5px 线框自绘 `CustomPaint`）。
2. **禁 Material 蓝焦点 / 大圆角阴影卡 / 底部全宽黑 SnackBar**：焦点与选中统一 `DesktopTokens.accent`；浮层为纸面 `elevatedSurface` + 1px hairline + 轻投影；批量操作反馈走内联 `statusMessage` 而非新增 SnackBar。
3. **编辑区 / 列表区不铺灰底**：列表面板保持纸面，仅选中行首 2px 竖线 + 极浅 `selectedWash`；标题栏背景 `elevatedSurface` + 底部 1px hairline。
4. **单栏阅读限宽**：编辑区 740 / 禅模式 1040 维持 Wave 1 设置不变；标题栏、筛选条、批量条不加全宽文本块。
5. **可点击元素有 `MouseCursor.click` / hover / tooltip**：标题栏按钮（折叠 / 命令框 / caption）、筛选芯片、批量按钮、补全浮层行均有 `MouseRegion(cursor: click)` + hover 高亮 + Tooltip / Semantics；拖动层非点击元素不设 click 光标。
6. **不得溢出**：`W2-INT-04` 在 240px 窄栏下筛选条（`Wrap` 折行）与批量条（横向滚动）同时展示 `takeException() == null`；`desktop_shell_test` 在 800×600 / 1366×768 / 1920×1080 无溢出。

### 5. 遗留项 / 风险

- 托盘、全局热键、隐藏原生标题栏与最大化/还原同步目前仅经 fake adapter 与 widget 测试验证，**尚未在真实 Windows 桌面做人工实机验收**（托盘菜单点击、关闭到托盘、双击/拖动标题栏、Ctrl+Shift+N 在其他应用前台时唤起）。
- `EditorInlineAiBar` 只做非流式一次性返回；AI 真实接口未联调；中文输入法下组合词与浮层方向键行为未真机验证（composing 期间已跳过刷新）。
- `DesktopDateRange.custom` 目前只有数据模型与筛选逻辑，尚无自定义日期选择 UI。
- 批量导出 Markdown 的 `FilePicker.platform.saveFile` 与批量加标签 / 删除流程仅 widget 测试覆盖到对话框与回调层，未在 Release 真机上点验系统保存对话框。
- 全量测试中的 2 条 `analytics_contract_test`（时间夹具过期）与 4 条移动端既有测试（`note_editor_local_speech_test`、`obsidian_import_screen_test`）在本机为既有失败；`home_shortcut_pills_test` 仍挂起；均未在 Wave 2 范围内修改。

---

## Wave 3 并发交付与主控装配（WP-10 / WP-11 / WP-12）（2026-12-24）

### 0. 依赖前置（提交 `1eb51f1`）

- `chore(windows): Wave 3 预装通知与开机自启插件`：`pubspec.yaml` 新增 `local_notifier: ^0.1.6`（经典 C++ 插件，产出 `local_notifier_plugin.dll`）与 `launch_at_startup: ^0.3.1`（纯 Dart，经 `win32_registry` 写注册表，无 DLL；0.5.x / 0.6.0 与当前 SDK 不兼容）。
- `setup_symlinks.ps1` 重建 23 个 Junction（含 `local_notifier`，失败 0）；`flutter analyze` 101 issues 不变；`flutter build windows --debug` 83.0s 通过，无 C4819 / C2220。

### 1. 三路并发子代理产出（文件独占白名单，零越界；24 个新文件）

| WP | 新增文件 | 要点 |
| --- | --- | --- |
| WP-10（3A） | `views/desktop_trash_view.dart`、`views/desktop_todo_view.dart`、`views/desktop_embedded_workspace.dart`、`editor/desktop_editor_tabs.dart` + 6 个测试 | 本地回收站视图（`DesktopTrashItem` / `trashRemainingDays` / 单选/批量恢复/彻底删除/清空 + 组件内二次确认）；待办中心视图（`DesktopTodoStatusFilter`、`DesktopTodoEntry`、`groupTodosByNote`、`applyTodoFilters`、`DesktopTodoView`）；`DesktopEmbeddedWorkspace` 统一内嵌页页头 + 限宽容器；`DesktopEditorTabs`（中键关闭、右键/更多菜单关闭其他/全部，静态 `closeOthers` / `closeAll`）。 |
| WP-11（3B） | `services/webdav_auto_sync_scheduler.dart`、`views/desktop_sync_conflict_view.dart`、`views/desktop_remote_trash_view.dart` + 5 个测试 | 纯 `dart:async` 调度器：`SyncTrigger {localChange, foreground, manual, retry}`、`SchedulerStatus`、6s 防抖（夹 5–10s）、前台 2 分钟宽限、退避 base 10s / max 5min、同步中触发排队补跑一次；冲突视图（`SyncConflictEntry`、`computeLineDiff`、逐行 Diff、四动作回调、空态）；远端回收站视图（`RemoteTrashEntry.fromArchive`、`remoteTrashNoteIdFromFileName`、只读列表 + 单/批量恢复）。 |
| WP-12（3C） | `platform/desktop_notification_service.dart`、`platform/desktop_autostart_service.dart`、`platform/desktop_biometric_adapter.dart` + 3 个测试 | 通知服务单例 + `LocalNotifierDesktopNotificationAdapter`（唯一 import `local_notifier`）+ 点击 identifier → noteId/reminderId 回传；自启服务单例 + `LaunchAtStartupDesktopAutostartAdapter` + `SharedPreferences` 偏好键 `desktop.autostart.enabled` / `desktop.autostart.silentStart`；Windows Hello 门面（`local_auth_windows 2.0.2` 不支持 `biometricOnly:true`，生产适配器固定不传；无硬件/取消/异常均回明确枚举）。 |

合计新增 **24 个未跟踪源码 / 测试文件（10 lib + 14 test）、116 条新测试**；子代理阶段 `+116` 全绿，`dart format` 0 changed，新文件 analyze 0 issue。主控装配前未提交。

### 2. 主控统一装配与接线

- **装配前小补丁**：
  - `desktop_embedded_workspace.dart` 新增可选 `bool scrollable = true`；`false` 时不套 `SingleChildScrollView`，改 `Expanded` + `Padding` + `Align` + `ConstrainedBox(maxWidth)`，让内嵌自带 `Scaffold` / `Expanded` / `ListView` 的页面（随机漫步 / AI 洞察 / 问笔记）自行滚动，避免 unbounded height 崩溃。
  - `desktop_autostart_service.dart`：`DesktopAutostartAdapter.setup` 新增可选 `args` 参数；`LaunchAtStartupDesktopAutostartAdapter.setup` 透传 `args`（非空时传，空时保持原 2 参数调用）；`_resolveArgs()` 在 `isSilentStart == true` 时返回 `['--minimized']`，`ensureInitialized` / `setEnabled` / `setSilentStart` 均按当前偏好注册；`setSilentStart` 在已开启开机自启时立即以新参数重注册自启项，未开启时复位初始化标记待下次开启生效。同步更新 fake adapter 测试桩签名。
- **WP-10 工作区视图与多标签页**：
  - `desktop_workspace_controller.dart` 新增 `DesktopWorkspaceView {notes, todo, trash, randomWalk, aiInsight, noteChat, syncConflict, remoteTrash}` 与 `view/setView`；新增 `openTabs` 列表与 `openTab / closeTab / closeOtherTabs / closeAllTabs`；`selectSection / selectTag / selectNote` 自动切回 `notes`；关闭激活标签或删除当前笔记时自动切到相邻标签（优先右侧，其次左侧）。
  - `desktop_nav_panel.dart` / `desktop_nav_connector.dart`：新增「最近删除」入口（带数量文字）；「待办事项 / 最近删除 / 随机漫步 / AI 洞察 / 问笔记」点击改走 `onSelectView`，左栏常驻；同步卡片新增 `DesktopTokens.warning` 冲突角标（折叠态 warning 图标 + 展开态「同步冲突 N 项」），点击切入 `syncConflict`。
  - `desktop_shell_body.dart`：当 `workspace.view != notes` 时渲染 `Row[nav, hairline, Expanded(workspacePanel)]`（左栏保留，不再 `pushNamed` 全屏覆盖）；`DesktopWorkspacePanel` 统一按视图装配：待办中心（`getAllVisibleNotes()` + `TodoParser.parseTodos()` 全库聚合，勾选 `TodoParser.toggleTodoAtLine` 写回原笔记并刷新）、最近删除（`loadRecentlyDeletedNotes()` / `restoreRecentlyDeletedNote` / `purgeRecentlyDeletedNote` / `purgeAllRecentlyDeletedNotes`）、随机漫步 / AI 洞察 / 问笔记（`DesktopEmbeddedWorkspace(scrollable:false, maxContentWidth:1040, ...)` 包裹）、同步冲突、远端归档回收站。
  - 多标签页：`desktop_note_list.dart` 新增 `onOpenInNewTab`（中键 `onTertiaryTapDown` 触发），`desktop_shell_actions.dart` 右键菜单新增「在新标签页打开」；`desktop_editor_pane.dart` 暴露 `isDirty` 与 `onDirtyChanged`；`desktop_editor_connector.dart` 在编辑区顶部渲染 `DesktopEditorTabs`（>1 个标签时显示）；壳层 `_selectTab / _closeTab / _closeOtherTabs / _closeAllTabs` 关闭前统一 `flushSave()` 并复位脏标记。装配期修复：`DesktopEditorTabs` 外层补 `SizedBox(height: 36)`，解决放入 `Column` 后 `Row(crossAxisAlignment: stretch)` 收到无限高度崩溃。
- **WP-11 WebDAV 同步闭环**：
  - `desktop_shell.dart` 持有 `WebDavAutoSyncScheduler`：在 `_onProviderChanged` 比对 `DatabaseService.notesRevision`，本地保存 / 删除 / 改标签 / 恢复等触发 `markLocalChange()`；`WidgetsBindingObserver.didChangeAppLifecycleState(resumed)` 触发 `onAppForeground()`；手动同步按钮在调度器启用时走 `manualSync()` 并等待回调（未启用自动同步时保留既有同步流程）；退出与 `dispose` 时 `dispose()` 调度器；同步期间用 `_inScheduledSync` 屏蔽自身写入引起的再次入队，避免循环同步。
  - `AppProvider._startWebDavAutoBackup` 在 `PlatformCapabilities.isDesktop` 时直接返回，桌面自动同步统一由调度器接管，避免旧定时器与调度器并发。
  - `AppProvider` 新增桌面桥接方法：`ensureDesktopWebDavService()`、`readDesktopSyncConflictLog()`、`markDesktopSyncConflictResolved(record)`（从 `sync/state.json` conflicts 移除匹配记录）、`discardSyncConflictCopy(copyId)`（软删 + 立即彻底清理）、`restoreRemoteArchiveNote(note)`（复活软删行 / 覆盖 / 新建并刷新列表）。
  - 左侧同步卡片计数由壳层 `_refreshAuxiliaryCounts()` 读取 `countRecentlyDeletedNotes()` 与 `readDesktopSyncConflictLog()` 维护；`_SyncConflictWorkspace` 读取冲突日志 + 本地笔记 / 冲突副本组装 `SyncConflictEntry`，`remoteContent` 剥掉引擎提示引用块后对比；四动作口径：`onKeepBoth` 仅标记解决保留双份、`onKeepLocal` 删副本并标记解决、`onKeepRemote` 用副本正文覆盖原笔记并删副本、`onMergeAndSave` 写回合并正文并删副本。
  - `webdav_settings_screen.dart`「操作」区新增「远端归档回收站」入口（启用 WebDAV 后可点开纸面对话框），内嵌复用 `DesktopRemoteTrashSection`：`onLoad` 列 `sync/trash/`、下载并解析归档 JSON 为 `RemoteTrashEntry`，`onRestore` 构造 `Note` 经 `restoreRemoteArchiveNote` 写回本地库后删除远端归档；工作区 `remoteTrash` 视图复用同一 Section。
- **WP-12 Windows 系统能力解锁**：
  - `platform_capabilities.dart`：`hasSystemNotifications` 与 `hasBiometricLock` 在 Windows 放开（基于 `defaultTargetPlatform`，测试环境默认 Android 行为零回归）。
  - `main(List<String> args)`：解析 `--minimized`；启动时 try/catch 初始化 `DesktopNotificationService.instance.ensureInitialized()` 与 `DesktopAutostartService.instance.ensureInitialized()`；`runApp` 后恢复窗口几何，若带 `--minimized` 立即 `hideWindow()` 驻留托盘；退出链路在 `_exitApplication` 依次释放托盘、热键、调度器、通知与自启服务。
  - `desktop_shell.dart`：启动配置 `DesktopNotificationService.instance.configureCallbacks(onNotificationTap: ...)`，点击 Toast 走 `DesktopWindowService.showAndFocus()` 唤起窗口并 `_openNoteFromWorkspace(noteId)` 定位选中该笔记；`Timer.periodic(30s)` 扫描当前笔记窗口内 `reminderTime <= now` 且内存去重集合未命中的笔记，调用 `DesktopNotificationService.instance.show(title: 笔记标题, body: 摘要, noteId, reminderId)`，平台不支持/未初始化时也记入去重避免重复重试。
  - `biometric_auth.dart`：`LocalAuthBiometricAuthenticator` 在 `PlatformCapabilities.isWindows` 时 delegated 到 `DesktopBiometricAdapter.instance`：`isAvailable` / `enrolledBiometrics` 走 `checkAvailability()`，`authenticate` 映射 `DesktopBiometricResult` 到 `BiometricOutcome`（`fallbackPassword → fallback`，无硬件/取消/异常平滑回退密码），移动端分支保持原样。
  - `preferences_screen.dart`「桌面端」分组新增「开机自动启动」与「静默启动到托盘」两个 `SettingsSwitchRow`：读取/写入 `DesktopAutostartService`，初始化状态 `idle` 时主动 `ensureInitialized()` 回填，注册失败在副标题给出原因。

### 3. 验证记录（2026-12-24）

- `flutter analyze`（日志 `build\windows\logs\wave3_step3_analyze_final2.log`）：**101 issues = 0 error + 1 预存 warning（`analytics_coordinator.dart:520 _withdrawConsent`，与 `main` 基线一致）+ 100 预存 info**，总数与 Wave 2 基线完全一致；本波新增 / 改动文件 **0 error / 0 warning / 0 新增 info**。
- `flutter test --concurrency=1`（桌面 / WebDAV / 偏好相关 34 个文件，日志 `build\windows\logs\wave3_step3_desktop_tests.log`）：**390/390 全绿**，覆盖 Wave 0/1/2 全部桌面测试 + Wave 3 三路 116 条新测试 + `preferences_menu_test` 4 条 + 新增装配集成测试 4 条。
- 新增 `test/widget_tests/desktop_wave3_assembly_test.dart` 4 条：
  - `W3-INT-01` 左栏常驻：待办中心聚合展示 `买牛奶` → 切「最近删除」展示回收站条目 → 切「全部笔记」恢复三栏；
  - `W3-INT-02` `DesktopEmbeddedWorkspace(scrollable:false)` 内嵌 `Scaffold + Column + Expanded(ListView)` 无 unbounded height 异常；
  - `W3-INT-03` 编辑区多标签：中键点击第二篇打开第二个标签并激活 → 点击首标签切回 → 关闭当前标签自动回退到余下笔记且标签栏隐藏；
  - `W3-INT-04` 同步冲突入口：非空冲突日志在左栏显示「同步冲突 1 项」警告角标，点击切入 `DesktopSyncConflictView`，左栏常驻。
- `flutter build windows --release`（最终代码，日志 `build\windows\logs\wave3_step3_release_build_final.log`）：**成功（94.1s）**，产出 `build\windows\x64\runner\Release\inkpaper.exe`；Release 目录确认含 `local_notifier_plugin.dll`、`tray_manager_plugin.dll`、`hotkey_manager_windows_plugin.dll`；构建日志 **C4819 = 0 / C2220 = 0**。
- `dart format`：本波全部新增 / 改动 Dart 文件格式化通过。
- 全量 `flutter test --concurrency=1`（日志 `build\windows\logs\wave3_step3_full_tests.log`）：跑到 **+2812 -2**；2 条失败均为既有 `analytics_contract_test`（时间夹具过期，与本波无关），随后在既有 `home_shortcut_pills_test.dart` 第一条用例「首页只给 InkPaper 品牌名使用思源宋体」持续无输出超过 2 分钟后手动停止，其后的移动端套件未在本轮全量中执行；既有 `note_editor_local_speech_test` 2 条、`obsidian_import_screen_test` 2 条为 Wave 2 已记录的本机历史失败，与本波无引用关系。
- 提交记录（`feature/windows-desktop`，均为本步主控创建，尚未 push）：`1eb51f1` 插件预装 → `3a1ee62` WP-10 三路产出 → `86d4eab` WP-11 三路产出 → `3761702` WP-12 三路产出 → `0f263b3` Wave 3 主控统一装配（含 WP/集成测试适配与本文档）。

### 4. 审美红线核对（WINDOWS_UI_AESTHETIC_SPEC 六条）

1. **禁用 Material `Icons.*`**：本波新增代码 0 处 `Icons.*`（导航 / 冲突角标 / 远程回收站 / 编辑标签全部 `SettingsGlyph` 线框图标），改动共享文件新增行 0 处 `Icons.*`。
2. **禁 Material 蓝焦点 / 大圆角阴影卡 / 底部全宽黑 SnackBar**：冲突角标用 `DesktopTokens.warning`；设置页开关复用 `SettingsSwitchRow`；清理冲突 / 恢复回收站反馈走视图内联错误条 / 状态，不新增 `SnackBarUtils` 调用（改动共享文件新增行 0 处 `SnackBarUtils`）。
3. **编辑区 / 列表区不铺灰底**：三栏与工作区视图保持 `surface` 纸面；待办 / 回收站 / 冲突 / 远端回收站视图沿用 3A/3B 的 hairline + 轻微 `selectedWash`。
4. **单栏阅读限宽**：编辑区 740 / 禅模式 1040 维持不变；内嵌工作区统一 `maxContentWidth: 1040`。
5. **可点击元素有 `MouseCursor.click` / hover / tooltip**：新增「最近删除」/「同步冲突 N 项」/折叠态 warning 角标走 `_NavItem` / `InkWell` + `Tooltip`；远程回收站入口复用 `SettingsRow`；多标签关闭/切换复用 `DesktopEditorTabs` 既有 `MouseRegion(cursor: click)` + hover + Tooltip。
6. **不得溢出**：`desktop_shell_test` 全分辨率无溢出；`W3-INT-01/02/03/04` 在 1280×720 下 `takeException() == null`；`DesktopEditorTabs` 修复无限高度后窄宽横向滚动保持原有测试通过。

### 5. 遗留项 / 风险

- **真机未验证**：Windows Toast 弹出与点击唤起、Windows Hello 弹窗、开机自启注册表写入 / 带 `--minimized` 静默启动、WebDAV 远端 `sync/trash/` 归档往返、冲突四动作在真实同步引擎下的写回与清理顺序，目前均由 fake / widget / 单测覆盖，尚未在 Release 真机手工点验。
- `--minimized` 目前先 `applyRestoredGeometry()` 再 `hideWindow()`，极端情况下可能有一帧短暂显示；未改动 `DesktopWindowService` 接口，后续可在窗口层支持「恢复几何但不 show」。
- 定时提醒检查仅扫描当前已加载笔记窗口（`provider.notes`），未加载分页中的过期提醒不参与本会话扫描；提醒触发后仅内存去重，不自动清除 `reminder_time`（避免桌面端误调移动端通知通道）。
- 冲突解决写入 `sync/state.json` 为直接读写整个 JSON（无文件锁），多实例并发扫描同一状态文件仍依赖单实例保护；远端回收站批量恢复沿用视图默认逐条 `onRestore` 回调。
- 全量测试中的 `analytics_contract_test`（时间夹具过期）、`home_shortcut_pills_test` 挂起、`note_editor_local_speech_test` / `obsidian_import_screen_test` 在本 Windows 宿主机为历史遗留，本波未改动相关模块。

---

## Wave 4 并发交付与主控收官装配（WP-13 / WP-14 / WP-15 / WP-16）（2026-12-24）

### 0. 依赖与并发白名单

- **未新增 `pubspec.yaml` 依赖**：`sherpa_onnx`、`record_windows`、`http`、`crypto` 等均已在前面波次就位。
- 四路并发期间严格文件独占白名单，共享入口零修改；主控装配期才统一修改 `pubspec.yaml` 之外的共享入口文件（本波实际未改 `pubspec.yaml` / `pubspec.lock`）。`F:\VibeCoding Project\InkPaper` 原工作区全程只读。
- 4 路子代理产出合计 **18 个新文件**（8 lib/脚本 + 10 test）、**9 个测试文件 89/89 通过**（日志 `build\windows\logs\wave4_subagent_tests.log`），主控装配前未提交。

### 1. 四路并发子代理产出

| WP | 新增文件 | 规模 / 用例 | 要点 |
| --- | --- | --- | --- |
| WP-13（4A） | `lib/platform/desktop_speech_service.dart`、`lib/screens/desktop/editor/editor_voice_bar.dart`、`test/unit/desktop_speech_service_test.dart`、`test/widget_tests/editor_voice_bar_test.dart` | 4 文件 1863 行；15 单测 + 7 Widget = 22 | `DesktopSpeechService` 封装 `record` + `sherpa_onnx`（Windows x64 流式/离线采集与转写），可注入 Adapter；模型路径走 `AppStorage`；无麦克风/未下载模型/非 Windows 返回明确枚举；`EditorVoiceBar` 纸本浮条含波形、计时、插入光标、取消，全部 `SettingsGlyph` + Tooltip/Semantics |
| WP-14（4B） | `lib/screens/desktop/desktop_typography.dart`、`lib/screens/desktop/shell/desktop_shortcuts_dialog.dart`、`test/performance/desktop_large_library_bench_test.dart`、`test/widget_tests/desktop_typography_test.dart`、`test/widget_tests/desktop_toast_overlay_test.dart`、`test/widget_tests/desktop_shortcuts_dialog_test.dart` | 6 文件 1990 行；7 + 8 + 8 + 1 = 24 | Windows ClearType 中英混排回退栈 + 6px 细纸本滚动条 + 右下角悬浮纸本 `DesktopToastOverlay`（上限 3 条、2.5s 自动消失、操作按钮、窄宽不溢出）；`Ctrl+/` 唤起的键帽徽章分组速查表；5,000 篇含标签/图片引用内存库压测 |
| WP-15（4C） | `scripts/windows/inkpaper_setup.iss`、`scripts/windows/package_installer.ps1`、`lib/platform/desktop_update_service.dart`、`test/unit/desktop_update_service_test.dart` | 4 文件 1717 行；23 单测 | Inno Setup 当前用户免管理员安装 `%LOCALAPPDATA%\InkPaper`、开始菜单/桌面快捷方式、卸载默认保留 `%APPDATA%\com.didichou\InkPaper` 用户数据、可选 `inkpaper://` URL Scheme；打包脚本串联 `.exe` 安装器 + 便携 `.zip` + `SHA256SUMS.txt`；更新服务查询发布信息、版本比较、下载校验 SHA256、拉起安装器，HTTP/文件 Adapter 可注入 |
| WP-16（4D） | `.github/workflows/windows-desktop.yml`、`lib/platform/desktop_diagnostics_service.dart`、`test/unit/desktop_diagnostics_redaction_test.dart`、`test/unit/desktop_diagnostics_service_test.dart` | 4 文件 1047 行；12 + 8 = 20 | Windows CI：PR 跑 analyze + 桌面/同步测试 + Release 构建，Tag 打安装包 + 便携 ZIP + SHA256 上传 Release；诊断服务一键打包脱敏环境信息、错误日志与同步冲突日志；只读排查定位 `home_shortcut_pills_test.dart` 挂起根因（`_PillProvider` 未覆盖 `setMediaFilter` 触发真实 sqflite 查库）并交给主控在装配期修复 |

**5,000 篇大库压测基线**（日志 `[BENCH]` 行，n=8）：冷启动全量加载 p50 `509.1ms` / max `1252.0ms`（阈值 max < 1500ms）；SQL 行查询常见词「笔记」p50 `27.7ms`、稀有词「量子纠缠」p50 `3.6ms`（口径 A 阈值 < 150ms）；端到端搜索稀有词 p50 `4.5ms`、常见词命中全库 p50 `387.0ms`（含 5,000 个 Note 构造，单列宽松阈值）；标签索引聚合 SQL+建树 p50 `409.5ms`、纯内存计数+建树 p50 `0.7ms`（8 个标签）。

### 2. 主控统一装配接线

- **集中补齐 `SettingsGlyph` 线框图标（`lib/widgets/settings_icons.dart`）**：新增 `captionMinimize` / `captionMaximize` / `captionRestore` / `zen` / `zoomIn` / `zoomOut` / `rotateCw` / `fitWindow` / `error`（24 网格 1.5px 线框，复用现有路径/圆点解析器），替换临时回退：
  - `desktop_title_bar.dart` 最小化/最大化/还原按钮改用 `SettingsIcon`，删除私有 `_CaptionKind` / `_CaptionShape` / `_CaptionShapePainter`；
  - `desktop_editor_pane.dart` 禅模式按钮改用 `SettingsGlyph.zen`；
  - `editor_status_bar.dart` 字号缩放按钮由文字 `- / +` 改为 `zoomOut` / `zoomIn` 线框按钮；
  - `desktop_image_lightbox.dart` 放大 / 缩小 / 适应窗口 / 旋转改用 `zoomIn` / `zoomOut` / `fitWindow` / `rotateCw`（「实际大小 1:1」保留文字）；
  - `desktop_typography.dart` 错误 Toast 用 `SettingsGlyph.error`，警告 Toast 保持 `warning`。
- **WP-13 装配（离线语音速记）**：
  - `platform_capabilities.dart`：`hasSpeechInput` 在 Windows 放开（`isAndroid || isIOS || isWindows`，测试环境默认 Android 零回归）。
  - `desktop_editor_pane.dart`：工具栏附件后新增分隔线 + 麦克风 `_ToolButton`；编辑区底部 Stack 挂 `EditorVoiceBar`；接入 `DesktopSpeechService.instance` 状态/电平监听、120ms ticker 刷新时长与波形；提供 `startVoiceInput()` 给壳层调用，录音完成插入光标或取消关闭浮层；无已安装模型时引导 `context.pushNamed('voiceModelSettings')`；切换笔记 / 打开行内 AI / dispose 清理 ticker、订阅与录音会话。
  - `desktop_shell.dart`：`_handleIncomingPayload` 删除「不支持语音速记」提示，新建/打开速记笔记后自动调用 `_editorKey.currentState?.startVoiceInput()`。
  - `desktop_settings_destinations.dart`：设置工作区「通用」组新增「离线语音模型」入口 `/voice-model-settings`，映射到 `VoiceModelSettingsScreen`；「关于」随目录滚动可见，`desktop_shell_test.dart` DESK-11 增加设置目录 `ensureVisible` / 回滚 `scrollUntilVisible` 适配（16/16 通过）。
- **WP-14 装配（字体 / 快捷键 / 纸本 Toast）**：
  - `main.dart`：`_ThemeCache.getTheme` 在 Windows 套用 `applyDesktopTypography`（主题缓存 key 加入 `_desktop_$desktop`）；`_MyAppState` 持有 `DesktopToastController` 并在 `dispose` 释放；Windows 下 `MaterialApp.builder` 以 `DesktopToastScope` + `DesktopToastOverlay` 包裹原 `MediaQuery` / `AppLockGate` 内容，非 Windows 原样返回。
  - `desktop_typography.dart` 装配修复：`DesktopToastOverlay` 在 `MaterialApp.builder`（位于 Navigator/Overlay 之上）中自建一层 `_DesktopToastOverlayHost` 本地 Overlay 承载宿主与 Toast，使关闭按钮 `Tooltip(message: '关闭')` 可用且生命周期 `_entry..remove()..dispose()` 正常；页面内已有 Overlay 时仍走原 Stack，子代理 `desktop_toast_overlay_test` 8/8 与装配测试均通过。
  - `desktop_shell_shortcuts.dart` / `desktop_shell.dart`：新增 `onShowShortcuts` 并绑定 `Ctrl+/` 与 `Meta+/`，打开 `DesktopShortcutsDialog` 纸本速查表。
  - `snackbar_utils.dart`：新增 `_tryDesktopToast`；`showSuccess / showError / showInfo / showWarning / showNative / showGlass / showAction` 在存在 `DesktopToastScope` 时路由到右下角纸本 Toast，非桌面无 Scope 沿用原 SnackBar 行为。
- **WP-15 & WP-16 装配（更新 / 诊断 / 挂起修复）**：
  - 新建 `lib/widgets/desktop_update_dialog.dart`：`desktopUpdateInfoToCheckResult` 把 `DesktopUpdateInfo` 映射到既有 `UpdateCheckResult`；`showDesktopUpdateDialog` 返回 `Future<bool>`，纸本弹窗展示版本 / 大小 / 来源 / 更新说明，下载并安装走 `downloadAndVerify` → 进度 → `launchInstaller`，失败可重试、可「稍后再说」；下载中不调用会关闭 HTTP client 的 `cancel()`。
  - `about_screen.dart`：Windows 下「检查更新」走 `DesktopUpdateService.instance.checkForUpdate()`，成功 `recordSuccess` 后弹出桌面更新弹窗，失败 `recordFailure`；Windows「帮助与诊断」新增「导出诊断日志」行，打包至 `%APPDATA%` 下 `diagnostics` 目录，反馈经 `SnackBarUtils` 在桌面路由为纸本 Toast。
  - `startup_update_service.dart`：新增 Windows 分支 `_checkDesktopOnLaunch`（沿用首启跳过、诊断节流、`launchDelay`、`shouldPrompt`、`recordSuccess / recordFailure / recordSkipped`），检查与弹窗换为 `DesktopUpdateService.instance` 与 `showDesktopUpdateDialog`；非 Windows 移动逻辑原样保留，其他桌面平台仍直接 return。
  - `test/widget_tests/home_shortcut_pills_test.dart`：`_PillProvider` 覆盖 `mediaFilter` / `isMediaFilterActive` / `setMediaFilter`（仅更新本地字段并 `notifyListeners`，不触发真实 sqflite 查库），修复首个用例 `provider.setMediaFilter(NoteMediaFilter.images)` 挂起；全量运行 7/7 通过。
  - `.github/workflows/windows-desktop.yml`：移除对 `home_shortcut_pills_test.dart` 的排除并加 `Sort-Object`；上传产物拆成 `windows-build` 与仅 Tag 的 `windows-installer`（`dist/**`），Release job 下载 `windows-installer` 到 `dist` 避免 `dist/dist` 嵌套。
- **新增主控装配集成测试** `test/widget_tests/desktop_wave4_assembly_test.dart` **5 条**：
  - Wave 4 新增 `SettingsGlyph` 全量可渲染不抛异常；
  - `DesktopToastScope` 下 `SnackBarUtils` 在 `MaterialApp.builder` 根挂载时路由到右下角纸本 Toast（覆盖本次 Overlay 修复）；
  - `Ctrl+/` 与 `⌘+/` 触发 `onShowShortcuts`；
  - `DesktopUpdateInfo` 映射 `UpdateCheckResult` 字段完整；
  - 桌面更新弹窗展示版本/说明，「稍后再说」触发回调并关闭。

### 3. 验证记录（2026-12-24）

- **`flutter analyze`**（`build\windows\logs\wave4_final_analyze2.log`）：**101 issues = 0 error + 1 预存 warning（`analytics_coordinator.dart:520 _withdrawConsent`，与 `main` 基线一致）+ 100 预存 info**；本波新增 / 改动文件 **0 error / 0 warning / 0 新增 info**。
- **子代理测试**（`build\windows\logs\wave4_subagent_tests.log`）：9 个新测试文件 **89/89 全绿**（含 5,000 篇大库压测）。
- **主控装配测试**（`build\windows\logs\wave4_assembly_test3.log`）：`desktop_wave4_assembly_test.dart` 5/5 + `desktop_toast_overlay_test.dart` 8/8，合计 **13/13**。
- **`flutter test --concurrency=1` 全量**（`build\windows\logs\wave4_full_test.log`）：全仓运行完 **+3211 -8**；`home_shortcut_pills_test.dart` 7/7 通过（历史挂起已消除）；全部 Wave 0–4 桌面 / 同步测试通过，除下列 8 条：
  - **本波导致并已修复 1 条**：`desktop_shell_test.dart` DESK-11 因设置目录新增「离线语音模型」后「关于」在 720 高度首屏下方，原测试直接 `tap` 未滚动；适配为先 `ensureVisible`（回偏好设置用 `scrollUntilVisible` 反向滚回），单文件复跑 **16/16 通过**（`build\windows\logs\wave4_desktop_shell_fix2.log`）。
  - **既有历史 / 环境失败 7 条**（均与本波改动无引用关系）：`analytics_contract_test.dart` 2 条（时间夹具过期，20 条预期仅 16 条通过）、`note_editor_local_speech_test.dart` 2 条与 `obsidian_import_screen_test.dart` 2 条（Wave 2 已记录的本机历史失败）、`mi05_release_readiness_test.dart` MI5-04 全量下临时目录删除被占用偶发失败；单独复跑 `--plain-name "MI5-04"` **1/1 通过**（`build\windows\logs\wave4_mi05_rerun.log`）。
- **`flutter build windows --release`**（`build\windows\logs\wave4_final_release_build.log`）：**成功（93.2s）**，产出 `build\windows\x64\runner\Release\inkpaper.exe`；Release 目录含 `local_notifier_plugin.dll`、`record_windows_plugin.dll`、`sherpa-onnx-c-api.dll`、`onnxruntime.dll`、`tray_manager_plugin.dll`、`hotkey_manager_windows_plugin.dll`、`local_auth_windows_plugin.dll` 等；构建日志 **C4819 = 0 / C2220 = 0**。
- **`dart format`**：本波全部 32 个 Dart 改动 / 新增文件 `--set-exit-if-changed` 通过（0 changed）。
- **提交记录**（`feature/windows-desktop`，均未 push）：`3c970d0` WP-13 子代理产出 → `ca9ae7b` WP-14 子代理产出 → `317e7ec` WP-15 子代理产出 → `a113708` WP-16 子代理产出 → `3051ec9` Wave 4 主控统一装配（含本文档；本补充提交补齐最终哈希与验证记录）。

### 4. 审美红线核对（WINDOWS_UI_AESTHETIC_SPEC 六条）

1. **禁止 Material 默认蓝焦点框、大圆角阴影卡片、底部全宽黑底 SnackBar**：桌面反馈统一走右下角 340px 纸本 Toast（`DesktopToastOverlay`，仅浮层轻阴影 + 描边，2.5s 自动消失）；桌面未新增 Material 蓝焦点或大圆角阴影卡；`SnackBarUtils` 的旧 `Icons.*` 与红底 SnackBar 仅在无 `DesktopToastScope` 的移动端回退路径保留，桌面不触达。
2. **禁止编辑区 / 列表区铺满灰底**：编辑区仍为纯 `surface` 纸面；语音浮条、快捷键速查弹窗、更新弹窗、Toast 均为 `elevatedSurface` 纸面浮层，不改变正文 / 列表底色。
3. **禁止 `Icons.*` 实心图标（缺图标按规范增补 `SettingsGlyph`）**：本波新增 / 改动代码 0 处新增 `Icons.*`；新增 9 个 `SettingsGlyph`（caption 三态 / zen / zoomIn / zoomOut / rotateCw / fitWindow / error），标题栏、状态栏、灯箱、禅模式、语音浮条、速查表、更新弹窗、诊断入口全部走线框图标；`editor_voice_bar.dart` 注释也明确禁用 `Icons.*`。
4. **禁止移动端全屏页直接塞进宽屏而不限宽**：编辑区正文 740 / 禅模式 1040 维持不变；内嵌工作区 `maxContentWidth: 1040`；快捷键速查弹窗、更新弹窗、语音浮条均有最大宽约束（窄宽 360 / 600 测试无溢出）。
5. **禁止可点击元素缺少 `MouseCursor.click`、悬停反馈或 `tooltip`**：语音浮条、快捷键速查、更新弹窗、纸本 Toast 关闭 / 操作按钮、诊断导出行均带 click 光标 + hover 反馈 + Tooltip / Semantics；设置目录新增项复用 `_SettingsRailItem` 既有 hover / 选中竖线 / Semantics。
6. **不得出现文字裁切 / RenderFlex overflow / 像素对齐模糊**：`desktop_toast_overlay_test` 360 窄宽、`desktop_shortcuts_dialog_test` 360 窄宽、`desktop_wave4_assembly_test`、`editor_voice_bar_test` 均无异常 / 无溢出；`desktop_shell_test` 全分辨率（800×600 / 1280×720 / 1366×768 / 1920×1080）通过；Windows ClearType 字体回退栈统一在 `applyDesktopTypography` 配置。

### 5. 遗留项 / 风险（待人工真机 QA 与视觉走查）

- **安装包脚本未实跑**：`scripts/windows/inkpaper_setup.iss` 未用 ISCC 编译、`scripts/windows/package_installer.ps1` 未实际打包 `.exe` / `.zip` / `SHA256SUMS.txt`；`.github/workflows/windows-desktop.yml` 未在 GitHub 实际触发过 PR / Tag 流水线。需在有 Inno Setup 与 GitHub Runner 的环境验证。
- **离线语音仅单测 / Widget 测试**：真实 Windows 麦克风采集、Sherpa-ONNX 模型下载与路径、无麦克风/权限拒绝/模型下载中的端到端行为尚未在 Release 真机点验；模型权重不随包，需要首次启动后在「离线语音模型」下载。
- **更新与诊断 UI 未真机点验**：桌面更新查询真实发布接口、下载 SHA256 校验、拉起安装器、`about_screen.dart` 导出诊断日志按钮尚未在 Release 真机走通；目前由可注入 Adapter 单测 / Widget 测试覆盖。
- **全量测试遗留**：`analytics_contract_test` 2 条时间夹具过期、`note_editor_local_speech_test` 2 条、`obsidian_import_screen_test` 2 条为既有失败；`mi05_release_readiness_test` MI5-04 在全量下偶发临时目录占用，单跑通过。均未在本波修改。
- **真机 QA 清单**：Release 真机验证离线语音浮条、纸本 Toast 对 `SnackBarUtils` 的接管、`Ctrl+/` 速查表、设置目录滚动、更新弹窗、诊断日志导出、安装包安装/卸载保留用户数据、URL Scheme 唤起；并覆盖 100% / 125% / 150% DPI 视觉走查。
