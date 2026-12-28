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

更新于 2026-12-27。当前源码在 `main` 分支已集成 Windows 桌面端工作台与新版 WebDAV 双向同步引擎；已发布版本以发行页为准。

| 事项 | 进展 | 待验收 |
|---|---|---|
| Windows 桌面端 | 已落地三态皮肤（素白 / 暖纸 / 墨夜）、三栏轻卡片工作台、单画布 Live Preview 实时渲染编辑器、块手柄与拖拽/`Alt+↑/↓` 移动、编辑历史快照、字体自定义，以及标题栏品牌 Logo 与任务栏图标修复。 | 持续完善桌面端构建发布与跨分辨率回归。 |
| WebDAV 双向同步 | 已在 Android 与 Windows 双端共享同步引擎（`main`）：16 分片 gzip 快照、单条增量同步、小附件批量 zip 打包、冲突双版本保留、远端归档回收站、坚果云低请求模式与 25 分钟限流静默续传；4 组 WebDAV 测试套件 70/70 通过。 | 持续跟踪真实第三方 WebDAV（坚果云 / Nextcloud）大规模双端联调。 |
| 应用锁 | 已实现 PIN、图案和系统生物识别，二次复核修复已并入本地 main。 | 最终候选包上的生物识别变更、凭据回退和锁定恢复。 |
| 捐赠 | 设置与关于页已接入捐赠。模拟器验证了微信、支付宝切换及二维码保存。 | 真机相册行为和扫码结果。 |
| 用户反馈 | 已实现反馈页面、匿名提交和邮件入口，已有相关定向测试记录。 | 最终候选包的真机提交、失败反馈和服务端接收。 |
| 匿名统计 V1.1 | 已实现授权、撤回和补传。隔离验证已通过，保存策略数据库迁移已完成。候选包开启邀请，用户同意后才上传。定时清理处于演练模式。 | 生产接口、授权与撤回、清理及恢复流程、隐私说明。 |
| 界面修复 | vivo X200 Pro mini 的玻璃效果已真机确认。问笔记角色对齐已在小米 14 的普通态和键盘态实测。 | 最终候选包回归及其他设备覆盖。 |
| 联网与错误记录 | 待发布日志记录了关闭启动自动请求和将错误记录保留在本机的变更。 | 按最终候选包核对冷启动、用户主动联网、授权任务和错误日志行为。 |

## 后续版本开发计划

以下方向已列入候选，优先级、版本归属和发布日期待确认。

| 候选 | 拟做范围与待定项 |
|---|---|
| **本地语音识别** | 内置轻量中文模型，支持离线口述、转写预览，并保存可编辑文字和可回放录音。模型选型、分发许可、包体增量及真机表现待验证。 |
| **图片动态排版** | ✅ 已完成并落地双端（微信朋友圈风格：4 图 `2×2`、3 图 `1×3`、5 图及以上九宫格）。 |
| **发版脚本化** | 串联版本同步、双语日志、检查、构建和验收归档。自动化范围与续跑方式待定。 |
| **项目主页与 Pages** | 补充能反映当前版本的界面截图。素材、语言覆盖和更新频率待定。 |

## 功能

- 本地笔记，默认不联网；需要迁移时可「从 Memos 导入」旧笔记。
- 导入时已下载的附件可离线使用；正文里的普通外链仍需联网。
- Markdown 渲染、待办事项、链接、图片和标签。
- 多层级标签，例如 `#工作/项目A`。
- 全文搜索、置顶、提醒和随机回顾。
- 随机漫步可在本机沿笔记关联向前探索、返回上一步并查看本次路径小结。
- 首页卡片左滑可在本机查找全库相关笔记，查看引用、正文片段等推荐依据。
- 图片上传、预览、保存和多图浏览，支持微信朋友圈风格**图片动态排版**（4 图 `2×2`、3 图 `1×3`、5 图及以上九宫格，Android 与 Windows 双端统一）。
- **WebDAV 跨设备双向同步**：采用 16 分片 gzip 快照初始化、单条增量同步、附件批量 zip 打包、冲突保留双版本、删除传播与远端归档回收站、坚果云低请求模式与 25 分钟限流静默续传；Android 与 Windows 双端共享引擎并支持定时双向同步，同时保留手动单向备份/恢复（`notes.json`）。详见 [WebDAV 双向同步设计（实现、优势与局限）](docs/sync/WEBDAV_SYNC_DESIGN.md)。
- **Windows 桌面端**：提供素白 / 暖纸 / 墨夜三态皮肤、三栏轻卡片工作台、单画布实时渲染（Live Preview）编辑器、纸本左侧块手柄与拖拽/`Alt+↑/↓` 移动、编辑历史快照与字体自定义，并修复标题栏品牌 Logo 与任务栏图标显示。
- Flomo、微信读书等数据导入，以及「从 Memos 导入」。
- Android 系统分享入口。
- 快速记录和随机回顾桌面小组件。
- AI 辅助写作、自定义提示词和六视角 AI 洞察，分析摘要可在 AI 设置中关闭。
- 中文和英文界面。
- Android 发布 APK 与 AAB；Windows 桌面端源码已落地并支持本地构建。

在首页列表顶部下拉，即可打开 **AI 洞察、随机漫步、随机回顾**。随机漫步也可以从侧边栏进入。每张候选卡片预留五行正文，点进后可在卡片内查看跳转原因和展开全文。

## 下载

想先看看界面和功能说明，可以打开[小纸发布页](https://liudengxing.github.io/InkPaper/)，里面有截图与各渠道下载入口。

发布包在 [Gitee 发行版](https://gitee.com/liudengxing233/ink-paper/releases)（国内推荐）与 [GitHub Releases](https://github.com/liudengxing/InkPaper/releases) 同步提供，两边内容一致。

国内网络直连 GitHub 较慢，代码、标签与发行版说明会由 CI 自动同步到 Gitee，APK 由发版机器补传，AAB 在 GitHub 提供。应用优先从 Gitee 检查更新，失败时查询 GitHub。更新弹窗提供夸克网盘、Gitee 和 GitHub 下载入口。可用以下地址克隆镜像仓库。

```bash
git clone https://gitee.com/liudengxing233/ink-paper.git
```

GitHub Releases 的 Android APK 用于手动安装和测试分发；Google Play 上架使用发布流程生成的签名 AAB。Windows 桌面端源码已落地于本仓库并支持本地构建。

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
version: 1.1.158+10261
```

构建新版本时同步增加 `x.y.z` 的 patch 和 `+N`，并更新中英文 README 的当前版本。`dart tool/inkpaper.dart store-check` 会核对版本一致性。

发布入口：

```bash
# 打 tag → CI 检查构建并发布 GitHub Release → 等 APK 出来再补传到 Gitee
dart tool/inkpaper.dart release vX.Y.Z --sync-gitee

# 只想先打 tag，稍后（CI 约半小时）再补传
dart tool/inkpaper.dart release vX.Y.Z
dart tool/inkpaper.dart release-gitee vX.Y.Z
```

这个命令先校验 tag 与 `pubspec.yaml` 一致，然后创建并推送 tag（示例版本号按实际替换）。GitHub Actions 收到 tag 后执行检查、构建并发布 Android APK/AAB。

Gitee 镜像仓的代码、tag 和发行说明由 CI 同步；安装包因为 Actions 机房到 Gitee 的上传带宽只有约 10 KB/s，改由本机的 `release-gitee` 补传（需要 Python 3，令牌取 `GITEE_TOKEN` 环境变量或 `.git/gitee_token`）。

## 项目资料

[WebDAV 双向同步设计](docs/sync/WEBDAV_SYNC_DESIGN.md) · [中文更新日志](CHANGELOG.md) · [English changelog](CHANGELOG.en.md) · [商店合规检查](.github/STORE_COMPLIANCE.md) · [贡献指南](.github/CONTRIBUTING.md) · [社区行为准则](.github/CODE_OF_CONDUCT.md)

## 法律与隐私

隐私、用户协议和账号或数据删除请参阅[隐私政策](https://inkpaper.cn/privacy.html)、[用户协议](https://inkpaper.cn/agreement.html)及[数据删除说明](https://inkpaper.cn/account-deletion.html)。安全问题的反馈方式见[安全政策](.github/SECURITY.md)。

## 许可证

小纸沿用 MIT License。详见 [LICENSE](LICENSE)。
