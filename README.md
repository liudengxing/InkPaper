# <img src="github%20pages/assets/icon.png" width="36" height="36" alt=""> 小纸 InkPaper

> **随手记下，偶然重逢。**
> 本地优先的 **Android 与 Windows 桌面端**笔记应用（纯 Markdown 存储），笔记留在自己手里，把想法记下来，也能在以后重新遇见。

小纸是一款面向个人知识记录的 **Android 与 Windows** 双端本地优先笔记应用，采用纯 Markdown 存储。笔记保存在本机，日常记笔记可以离线使用。曾经用过 Memos 的用户可以在「备份与导入」里用「从 Memos 导入」把旧笔记一次性读到本机；导入时下载下来的附件可以离线使用，正文里的普通外链仍需联网。应用提供 Markdown 实时渲染、图片动态排版、标签、提醒、搜索、WebDAV 跨设备双向同步与手动备份、导入导出、系统分享、小组件和可选 AI 辅助等能力。

<p>
  <a href="https://github.com/liudengxing/InkPaper/releases/latest"><picture><source media="(prefers-color-scheme: dark)" srcset="marketing/readme-buttons/zh-download-dark.svg"><img alt="下载最新版本" src="marketing/readme-buttons/zh-download-light.svg" height="28"></picture></a>&nbsp;
  <a href="https://github.com/liudengxing/InkPaper/releases/latest"><picture><source media="(prefers-color-scheme: dark)" srcset="marketing/readme-buttons/zh-windows-dark.svg"><img alt="Windows 桌面版" src="marketing/readme-buttons/zh-windows-light.svg" height="28"></picture></a>&nbsp;
  <a href="https://liudengxing.github.io/InkPaper/#features"><picture><source media="(prefers-color-scheme: dark)" srcset="marketing/readme-buttons/zh-demo-dark.svg"><img alt="体验在线演示" src="marketing/readme-buttons/zh-demo-light.svg" height="28"></picture></a>&nbsp;
  <a href="https://liudengxing.github.io/InkPaper/"><picture><source media="(prefers-color-scheme: dark)" srcset="marketing/readme-buttons/zh-landing-dark.svg"><img alt="发布页" src="marketing/readme-buttons/zh-landing-light.svg" height="28"></picture></a>&nbsp;
  <a href="https://github.com/liudengxing/InkPaper/issues"><picture><source media="(prefers-color-scheme: dark)" srcset="marketing/readme-buttons/zh-issues-dark.svg"><img alt="问题反馈" src="marketing/readme-buttons/zh-issues-light.svg" height="28"></picture></a>&nbsp;
  <a href="README.en.md"><picture><source media="(prefers-color-scheme: dark)" srcset="marketing/readme-buttons/lang-en-dark.svg"><img alt="English" src="marketing/readme-buttons/lang-en-light.svg" height="28"></picture></a>
</p>

<p align="center">
  <img src="marketing/readme-cover.webp" alt="小纸 InkPaper 官网首页：写下来的，都还在你手里。">
</p>

## 当前版本

`1.2.0`

已发布的 Android 与 Windows 安装包以发行页为准。历史交付见[更新日志](CHANGELOG.md)。

## 当前版本开发进度

更新于 2026-12-29。`1.2.0`（Android + Windows 双端）已正式发布，安装包以发行页为准；下表同步汇总**近期已上线能力**与 **`main` 分支待随下版发布的优化进展**。

### 已完成并发布（`1.1.157` – `1.2.0`）

| 事项 | 状态 | 说明 |
|---|---|---|
| Windows 桌面端 | ✅ 已发布（`1.2.0`） | 已正式发布 Setup EXE 与 Portable ZIP：含三态皮肤（素白 / 暖纸 / 墨夜）、三栏工作台、单画布 Live Preview、块手柄拖拽/`Alt+↑/↓` 移动、多标签页、命令面板、待办中心、回收站、系统托盘与全局热键、编辑历史快照与字体自定义。 |
| WebDAV 双向同步 | ✅ 已发布（`1.2.0`） | Android 与 Windows 双端共享引擎：16 分片 gzip 快照、增量同步、小附件批量 zip、冲突双版本保留与对比视图、远端归档回收站、坚果云低请求模式与 25 分钟限流静默续传；持续跟进第三方 WebDAV 真实大规模联调。 |
| 年终来信 | ✅ 已发布（`1.2.0`） | 每年 12 月 15 日至次年 1 月 15 日自动开放（实验室可自由开关），默认读取 500 条/每条 400 字并排除微信读书同步笔记，支持导出文件交给其他 AI。 |
| 图片动态排版 | ✅ 已发布（`1.2.0`） | 双端统一微信朋友圈风格排版（1 图自适应、2/4 图双列、3 图三列、5 图及以上九宫格）。 |
| 本地离线语音笔记 | ✅ 已发布（`1.1.159`） | 内置/按需下载本地语音模型，支持离线流式与后台转写、暂停继续、录音回放/重转写/单段删除，以及本地与 WebDAV 备份随包保存录音；桌面端同步接入离线语音速记。 |
| 发版脚本化与双端 CI | ✅ 已发布（`1.1.159` – `1.2.0`） | 已落地 `dart tool/inkpaper.dart` 4 阶段 CLI（`release-prepare` / `release-check` / `release` / `release-publish`），覆盖版本同步、双语日志校验、GitHub Actions Android + Windows 双端自动构建与本机 Gitee 同步补传。 |
| Obsidian / Flomo 导入 | ✅ 已发布（`1.1.156` – `1.1.157`） | 支持 Obsidian 本地目录单向导入（Markdown、图片、双链与诊断）与 Flomo 富文本/纯图片导入及缺图补齐重试。 |
| 启动锁、反馈、捐赠与隐私收敛 | ✅ 已发布（`1.1.158`） | 已上线 PIN/图案/指纹启动锁、意见反馈、捐赠支持、关闭启动自动后台请求、错误日志留存本机、按需下载字体，以及 vivo 玻璃效果与问笔记角色对齐修复。 |
| 匿名统计 V1.1 | ✅ 已发布（`1.1.158`） | 授权、撤回、重启离线补传、午夜日活重置与 32 分钟退避上限均已落地并通过隔离验证；云端定时清理目前保持演练模式，按需再切正式清理。 |

### `main` 分支已完成（待随下个版本发布）

| 事项 | 进展 | 说明 |
|---|---|---|
| 安卓编辑器待办体验重构 | ✅ 已合入 `main` | 待办手感对齐 flomo：支持直接点击复选框切换完成态、回车自动续写待办/空待办回车退出、行首退格干净清除待办标记不留多余空格。 |
| 问笔记与年终来信打磨 | ✅ 已合入 `main` | 对话列表同步更换新版小鲸鱼头像；问笔记提示与年终来信统一展示实际提交条数与笔记总量。 |
| 本地 MCP Server（Windows 桌面端） | ✅ 已合入 `main` | 内置 18 个工具（12 只读 + 6 写入，含按需读图 `get_note_image`、双向引用 `link_notes`）与 `annual_letter` 等 Prompt；支持标签白名单 `includedTags`、一键测试连接、自动写入 Claude Desktop / Cursor 配置、系统托盘快捷状态与 2 MB 请求体上限，配套 [skills/inkpaper/SKILL.md](skills/inkpaper/SKILL.md)。 |
| 双端全链路性能与稳定性优化 | ✅ 已合入 `main` | 完成两轮 9 批深度优化（SQLite WAL/索引与批处理、冷启动并行化、备份与导入内存/速度优化、Windows 桌面缓存/编辑器/标签/视图缺陷修复、移动端录音/看图/侧边栏/回顾页提速），全量 3,682 项自动化测试通过。 |

## 后续版本开发计划

以下方向已列入后续候选，优先级、版本归属和发布日期待确认。

| 候选 | 拟做范围与待定项 |
|---|---|
| **项目主页与 Pages 焕新** | 补充反映 `1.2.0` 移动端与 Windows 桌面端的最新实机截图，并同步更新中英文官网与发布页。 |
| **WebDAV 真实多端长稳打磨** | 持续收集坚果云 / Nextcloud / 自建 WebDAV 大库跨端同步反馈，优化异常恢复与冲突体验。 |
| **认知地图与笔记拆卡增强** | 在实验室首版基础上继续优化大图布局、交互引导与拆卡回链体验。 |
| **更多同步与生态探索（远期候选）** | 评估 Obsidian 双向同步、S3 兼容存储、云同步与微信小程序等独立方向。 |

## 功能

- 本地笔记，默认不联网；支持从 **Obsidian、Flomo、微信读书** 与 **Memos** 导入旧笔记。
- 导入时已下载的附件可离线使用；正文里的普通外链仍需联网。
- Markdown 渲染、待办事项、链接、图片、视频、录音和层级标签（例如 `#工作/项目A`）。
- **本地离线语音笔记**：一键录音、暂停继续、离线流式转写、多语音模型按需切换、原声回放与随备份打包，音频不上传云端。
- 全文搜索、置顶、提醒、启动锁（PIN / 图案 / 生物识别）和随机回顾。
- 随机漫步可在本机沿笔记关联向前探索、返回上一步并查看本次路径小结。
- 首页卡片左滑可在本机查找全库相关笔记，查看引用、正文片段等推荐依据。
- 图片上传、预览、保存、Live 图播放与多图浏览，支持微信朋友圈风格**图片动态排版**（4 图 `2×2`、3 图 `1×3`、5 图及以上九宫格，Android 与 Windows 双端统一）。
- **WebDAV 跨设备双向同步**：采用 16 分片 gzip 快照初始化、单条增量同步、附件批量 zip 打包、冲突保留双版本与对比解决、删除传播与远端归档回收站、坚果云低请求模式与 25 分钟限流静默续传；Android 与 Windows 双端共享引擎并支持定时双向同步，同时保留手动单向备份/恢复（`notes.json`）。详见 [WebDAV 双向同步设计（实现、优势与局限）](docs/sync/WEBDAV_SYNC_DESIGN.md)。
- **Windows 桌面端**：提供素白 / 暖纸 / 墨夜三态皮肤、三栏轻卡片工作台、单画布实时渲染（Live Preview）编辑器、纸本左侧块手柄与拖拽/`Alt+↑/↓` 移动、多标签页、命令面板、系统托盘与全局热键、编辑历史快照与字体自定义。
- **本地 MCP Server（Windows 桌面端）**：内置进程内 Streamable HTTP 服务（默认仅监听 `127.0.0.1`），提供 18 个工具（12 只读 + 6 写入）、认知地图、六视角洞察、`annual_letter` Prompt、标签白名单与托盘快捷状态，详见 [MCP Server 设计文档](docs/mcp/MCP_SERVER_DESIGN.md)。
- Android 系统分享入口，以及快速记录、统计趋势和随机回顾桌面小组件。
- AI 辅助写作、问笔记、限定入口**年终来信**（支持导出文件）、自定义提示词和六视角 AI 洞察（分析摘要可在 AI 设置中关闭）。
- 中文和英文界面。
- Android 发布 APK 与 AAB；Windows 桌面端正式发布安装版（Setup EXE）与便携版（Portable ZIP）。

在首页列表顶部下拉，即可打开 **AI 洞察、随机漫步、随机回顾**。随机漫步也可以从侧边栏进入。每张候选卡片预留五行正文，点进后可在卡片内查看跳转原因和展开全文。

### 连接外部 AI（MCP + Skill）

在 Windows 桌面端通过 3 步即可将小纸接入外部 AI 客户端：

1. 在「实验室 → MCP 服务」中开启本地服务（默认只读，按需开启写权限或配置标签白名单）。
2. 一键写入或复制 Claude Desktop / Cursor / Antigravity 配置，并可点击测试连接确认状态。
3. 导入配套 [skills/inkpaper/SKILL.md](skills/inkpaper/SKILL.md)，让 AI 遵循两段式阅读、按需读图与证据角标规范协作。

## 下载

想先看看界面和功能说明，可以打开[小纸发布页](https://liudengxing.github.io/InkPaper/)，里面有截图与各渠道下载入口。

发布包在 [Gitee 发行版](https://gitee.com/liudengxing233/ink-paper/releases)（国内推荐）与 [GitHub Releases](https://github.com/liudengxing/InkPaper/releases) 同步提供，夸克网盘亦提供 Android APK 与 Windows 桌面端下载。

国内网络直连 GitHub 较慢，Gitee 镜像仓的代码、标签、发行说明与 Android APK 统一通过本机发布脚本同步补传，GitHub Releases 同步提供 Android APK/AAB 与 Windows 安装版（Setup EXE）/ 便携版（Portable ZIP）。应用优先从 Gitee 检查更新，失败时查询 GitHub。更新弹窗提供夸克网盘、Gitee 和 GitHub 下载入口。可用以下地址克隆镜像仓库。

```bash
git clone https://gitee.com/liudengxing233/ink-paper.git
```

GitHub Releases 的 Android APK 用于手动安装和测试分发；Google Play 上架使用发布流程生成的签名 AAB；Windows 桌面端可直接下载 Setup EXE 安装或解压 Portable ZIP 运行。

## 开发

安装 Flutter 后运行：

```bash
flutter pub get
scripts/install-hooks.sh   # 启用提交前格式门禁（等同 CI 的 dart format 检查）
dart tool/inkpaper.dart verify
```

> **提交前务必先跑格式门禁**：`dart format` 不通过会让 CI 的 format 步骤失败，
> 后续 analyze 和 test 都会被跳过。`scripts/install-hooks.sh` 会安装 git pre-commit
> hook 自动拦截未格式化的提交；手动检查用 `dart tool/inkpaper.dart verify`（含 `deps → 格式 → analyze → test`）或 `dart format --set-exit-if-changed lib test tool`。

常用命令：

```bash
dart tool/inkpaper.dart doctor
dart tool/inkpaper.dart analyze
dart tool/inkpaper.dart test
dart tool/inkpaper.dart store-check
python scripts/build_android.py debug
python scripts/build_android.py release --plan
```

[Android 标准构建流程](scripts/BUILD_ANDROID.md)使用 Python 3、Android SDK 与 JDK 17。

### Android 环境

1. 安装 [Android command-line tools](https://developer.android.com/studio#command-tools)，解压后设置 `ANDROID_HOME` 指向 SDK 目录。
2. 通过 `sdkmanager` 安装：

```bash
sdkmanager "platform-tools" "platforms;android-36" "build-tools;35.0.0"
sdkmanager --licenses
```

3. 确保 `adb`（位于 `$ANDROID_HOME/platform-tools`）可用，连接设备或启动模拟器后即可 `flutter run`。

## 发布

版本号统一维护在 `pubspec.yaml`，`x.y.z` 是语义版本，`+N` 是构建号：

```yaml
version: 1.2.0+10263
```

构建新版本时同步增加版本号和 `+N`，并更新中英文 README 的当前版本。`dart tool/inkpaper.dart store-check` 会核对版本一致性。

发布入口（4 阶段自动化 CLI）：

```bash
# 1. 升版并联动更新 pubspec.yaml 与中英文 README
dart tool/inkpaper.dart release-prepare X.Y.Z

# 2. 发版前总检（store-check + verify + 双语日志校验）
dart tool/inkpaper.dart release-check

# 3. 前置校验后打 tag 推送 origin，触发 GitHub Actions 构建并发布 Android + Windows 资产
dart tool/inkpaper.dart release vX.Y.Z

# 4. 本机多渠道补齐与归档（夸克网盘 + Gitee 同步与 APK 补传）
dart tool/inkpaper.dart release-publish vX.Y.Z
```

GitHub Actions 收到 tag 后会自动执行检查、构建并发布 Android APK/AAB 与 Windows Setup EXE / Portable ZIP；Gitee 镜像仓的代码、tag、发行说明与 APK 统一由本机发布脚本同步补传（需要 Python 3，令牌取 `GITEE_TOKEN` 环境变量或 `.git/gitee_token`）。

## 项目资料

[WebDAV 双向同步设计](docs/sync/WEBDAV_SYNC_DESIGN.md) · [中文更新日志](CHANGELOG.md) · [English changelog](CHANGELOG.en.md) · [商店合规检查](.github/STORE_COMPLIANCE.md) · [贡献指南](.github/CONTRIBUTING.md) · [社区行为准则](.github/CODE_OF_CONDUCT.md)

## 法律与隐私

隐私、用户协议和账号或数据删除请参阅[隐私政策](https://inkpaper.cn/privacy.html)、[用户协议](https://inkpaper.cn/agreement.html)及[数据删除说明](https://inkpaper.cn/account-deletion.html)。安全问题的反馈方式见[安全政策](.github/SECURITY.md)。

## 许可证

小纸沿用 MIT License。详见 [LICENSE](LICENSE)。
