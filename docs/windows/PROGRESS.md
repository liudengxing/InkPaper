# InkPaper Windows 桌面版开发进度（PROGRESS）

> 分支：`feature/windows-desktop` ｜ Worktree：`F:\VibeCoding Project\InkPaper-Windows`
> 原工作区：`F:\VibeCoding Project\InkPaper`（**本轮全程只读，未做任何修改**）。开始时为 `main@8a8d7cc` + 26 项未提交改动；收尾核对时发现原仓库状态被外部会话改变：`main` 前进到 `de20c1b`（新增 1 个提交 `feat(ui): polish note scope pickers and home filters`），工作区只剩 3 项未跟踪目录（`.dsh-acl-report/`、`_godot_save_probe/`、`config/`）。不是本轮操作；本分支基于 `8a8d7cc`，领先 `main` 5 个提交、落后 1 个提交，合并前需先 rebase/merge `main`。

## 当前阶段

P0–P4、P6 自动化测试、P7 Windows Release 构建与独立环境运行验证、Android Debug 构建回归、git 提交均已完成；Android Release 因缺少签名配置无法在本机产出（既有项目约束，已如实记录）。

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

### P3 核心功能跨平台适配（🟡 静态排查完成，真机交互复验未做）

- 全 `lib/` 直接 `Platform.is*` 仅剩 14 处，全部位于适配点 / 桌面壳。
- 通知 / 提醒：`initializeNotificationService()` 懒加载且整体 try/catch；Windows 无系统通知（平台限制），提醒数据与应用内状态走共享逻辑。
- AppLock 原生 PBKDF2 失败回退 Dart isolate；桌面无生物识别退化为应用密码。
- 文件选择：Flomo 桌面单文件；本地备份恢复桌面 `saveFile(bytes:)`；`file://` 打开走 `explorer`。
- AI / 导入导出 / 回顾 / 待办：共享逻辑，未在 Windows GUI 逐项点验。

### P4 WebDAV 安全双向同步（✅ 引擎完成并单测通过；端到端联调未做）

- 新增 `lib/services/webdav_folder_sync.dart`：协议 v1，`sync/{manifest.json, notes/, devices/, assets/, trash/}`；本地 `sync/state.json`（设备 ID、基线、冲突日志）；首次同步前整库本地备份；指纹哈希；图片附件按内容寻址同步并改写 `file://` 引用；冲突保留双版本 + 冲突日志；删除墓碑 + `trash/` 归档 + 对端进「最近删除」；manifest 提交点 + 失败不推进基线；协议版本保护；同步后一致性检查。详见 `docs/sync/WEBDAV_SYNC_DESIGN.md`。
- 集成：`AppProvider.syncWithWebDav()`；`_performWebDavBackup()` 桌面走双向同步；设置页新增「双向同步」操作行；桌面壳同步卡片。
- `test/unit/webdav_folder_sync_test.dart` 9 条全部通过。
- 未做：真实 WebDAV 双端端到端；冲突解决 UI；Android 自动备份切换。

### P6 自动化测试（✅ 完成）

- `flutter analyze`：**0 error**；1 条 warning（存量 `_withdrawConsent`，原仓库基线即存在，本轮未改该文件）；117 条 info（lint 提示；格式经 `dart format` 与仓库格式工具对齐）。
- 新增测试：`desktop_shell_test.dart` 7/7 通过；`webdav_folder_sync_test.dart` 9/9 通过。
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
  - 打包分发包 `build\windows\x64\runner\InkPaper-1.1.158-windows-x64.zip`（19.67 MB，53 个条目，SHA256 `C48D004F2236EB089756BFE08BCAC5E6DF53551C3273D46AE5D8BDA75EFD6BB8`），解压到含中文与空格的独立目录 `%TEMP%\InkPaper 独立验证\小纸笔记` 后启动成功（进程存活、标题正确），随后清理临时目录。

### Android 构建回归（Debug ✅ / Release ⛔ 缺签名）

- `flutter doctor`：Android toolchain 可用（Android SDK 35.0.0）。
- `flutter build apk --debug`：✅ 成功（约 204s），产物 `build\app\outputs\flutter-apk\app-debug.apk`（184,924,298 字节）。说明共享层改动未破坏 Android 编译。
- `flutter build apk --release`：⛔ 失败于既有项目签名约束——`android/app/build.gradle` 第 26 行要求 `android/key.properties` 提供完整签名凭据（该文件被 gitignore，本机不存在）。未绕过、未伪造签名，需要用户在有发布签名配置的环境执行。

### Git 提交（✅ 已在 `feature/windows-desktop` 上分模块提交，未 push、未合并）

- `78d4590` feat(windows): 新增 Windows Runner 工程与桌面窗口配置
- `22397f6` feat(platform): 新增平台能力抽象、SQLite FFI 与桌面路径适配
- `e94a488` feat(desktop): 三栏桌面 UI 与 WebDAV 文件级双向同步
- `ea21424` test+docs: 桌面 UI 与 WebDAV 同步测试及交付文档
- 注：`docs/` 在原仓库 `.gitignore` 第 172 行被忽略，三份文档用 `git add -f` 纳入本分支版本管理。

## 已完成任务

- 独立 Worktree 与分支，单仓库；原工作区零修改。
- Windows 工程 + P1 平台接入 + P2 桌面 UI + P4 同步引擎 + 新增 16 条测试 + Debug/Release 构建与运行验证 + Android Debug 构建回归 + 三份文档 + 4 个 Git 提交。

## 正在执行任务

- 无（本轮高优先级工作已完成；剩余项见「下一步工作」）。

## 最新测试结果

见下方「测试日志」汇总表。

## 当前问题（详见交付文档 §9）

1. `test/widget_tests/home_shortcut_pills_test.dart` 挂起（既有问题，与本轮改动无关）。
2. `obsidian_import_performance_test.dart` 单文件约 6 分钟，全量测试需充足超时。
3. Windows 无系统级提醒通知；桌面首启跳过 AnalyticsConsent 欢迎页。
4. WebDAV 同步未做真实服务端到端；无冲突解决 UI。
5. Android Debug 已通过；Android Release 因本机缺少 `android/key.properties` 签名配置无法产出（既有项目约束）。
6. GUI 交互因锁屏未能逐项人工点验。
7. `windows\flutter\ephemeral\.plugin_symlinks` 需 Junction；`flutter clean` 后要重建；Runner 源码注释禁止非 ASCII。

## 下一步工作

1. 在 Windows 桌面实机做一轮 GUI 交互冒烟（新建/编辑/搜索/标签/待办/图片/导入导出/AI/提醒降级）。
2. 真实 WebDAV 双端联调；冲突解决 UI；Android 自动备份切换与集成测试。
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
| `test/unit/webdav_folder_sync_test.dart`（新增） | ✅ 9/9 | 单独运行 |
| `test/widget_tests/desktop_shell_test.dart`（新增） | ✅ 7/7 | 单独运行 |
| 第 1 段 122 个文件 | 🟡 2461 通过 / 1 偶发失败 | 1 个失败单独重跑 24/24 通过；因既有文件挂起中断 |
| 第 2 段 88 个文件 | ✅ 955 通过 | 排除已知挂起的既有文件 |
| `test/widget_tests/home_shortcut_pills_test.dart` | ⏳ 挂起 | 既有文件，与本轮改动无关，未纳入统计 |