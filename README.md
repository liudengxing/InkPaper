# <img src="docs/overview/assets/inkpaper-icon.png" width="36" height="36" alt=""> 小纸 InkPaper

> **随手记下，偶然重逢。**
> 本地优先的 Android 笔记，笔记留在手机里，把想法记下来，也能在以后重新遇见。

[<kbd>下载 Android 版</kbd>](https://github.com/liudengxing/InkPaper/releases/latest) ·
[体验在线演示](https://liudengxing.github.io/InkPaper/#features) ·
[发布页](https://liudengxing.github.io/InkPaper/)

小纸是一款面向个人知识记录的 Android 笔记应用。笔记保存在本机，日常记笔记可以离线使用。曾经用过 Memos 的用户可以在「备份与导入」里用「从 Memos 导入」把旧笔记一次性读到本机；导入时下载下来的附件可以离线使用，正文里的普通外链仍需联网。应用提供 Markdown、图片、标签、提醒、搜索、WebDAV 备份、导入导出、系统分享、小组件和可选 AI 辅助等能力。

[下载最新版本](https://gitee.com/liudengxing233/ink-paper/releases/latest) · [发布页](https://liudengxing.github.io/InkPaper/) · [GitHub 仓库](https://github.com/liudengxing/InkPaper) · [问题反馈](https://github.com/liudengxing/InkPaper/issues) · [English](docs/overview/README.en.md)

<p align="center">
  <img src="docs/overview/assets/cover.webp" alt="小纸 InkPaper 官网首页：写下来的，都还在你手里。">
</p>

## 当前版本

`1.1.157`

当前源码已通过 Android 真机安装验收。公开安装包以发行页为准。

## 功能

- 本地笔记，默认不联网；需要迁移时可「从 Memos 导入」旧笔记。
- 导入时已下载的附件可离线使用；正文里的普通外链仍需联网。
- Markdown 渲染、待办事项、链接、图片和标签。
- 多层级标签，例如 `#工作/项目A`。
- 全文搜索、置顶、提醒和随机回顾。
- 随机漫步可在本机沿笔记关联向前探索、返回上一步并查看本次路径小结。
- 首页卡片左滑可在本机查找全库相关笔记，查看引用、正文片段等推荐依据。
- 图片上传、预览、保存和多图浏览。
- WebDAV 备份和恢复，可按配置自动备份。附件需要先启用附件备份选项，并且本机存在可用副本、能成功打包进备份，恢复后才能离线使用。
- Flomo、微信读书等数据导入，以及「从 Memos 导入」。
- Android 系统分享入口。
- 快速记录和随机回顾桌面小组件。
- AI 辅助写作、自定义提示词和六视角 AI 洞察，分析摘要可在 AI 设置中关闭。
- 中文和英文界面。
- 仅维护 Android 单平台，发布 APK 与 AAB。

在首页列表顶部下拉，即可打开 **AI 洞察、随机漫步、随机回顾**。随机漫步也可以从侧边栏进入。每张候选卡片预留五行正文，点进后可在卡片内查看跳转原因和展开全文。

## 下载

想先看看界面和功能说明，可以打开[小纸发布页](https://liudengxing.github.io/InkPaper/)，里面有截图与各渠道下载入口。

发布包在 [Gitee 发行版](https://gitee.com/liudengxing233/ink-paper/releases)（国内推荐）与 [GitHub Releases](https://github.com/liudengxing/InkPaper/releases) 同步提供，两边内容一致。

国内网络直连 GitHub 较慢，代码、标签与发行版说明会由 CI 自动同步到 Gitee，APK 由发版机器补传，AAB 在 GitHub 提供。应用优先从 Gitee 检查更新，失败时查询 GitHub。更新弹窗提供夸克网盘、Gitee 和 GitHub 下载入口。可用以下地址克隆镜像仓库。

```bash
git clone https://gitee.com/liudengxing233/ink-paper.git
```

GitHub Releases 的 Android APK 用于手动安装和测试分发；Google Play 上架使用发布流程生成的签名 AAB。仓库只保留 Android 平台，没有其他平台的构建目标。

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
dart tool/inkpaper.dart build android-debug
dart tool/inkpaper.dart build android-release
```

构建需要 Android SDK（见下方"Android 环境"）与 JDK 17。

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
version: 1.1.157+10260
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

## 文档

- [项目结构与构建指南](docs/development/PROJECT_STRUCTURE_AND_BUILD.md)
- [维护指南](docs/development/MAINTENANCE.md)
- [商店合规清单](docs/releases/STORE_COMPLIANCE.md)
- [更新日志](docs/releases/CHANGELOG.md)
- [安全政策](docs/SECURITY.md)
- [贡献指南](docs/CONTRIBUTING.md)

## 法律与隐私

本项目隐私、用户协议与账号数据删除等法律条款以仓库内 [SECURITY.md](docs/SECURITY.md) 与 [CONTRIBUTING.md](docs/CONTRIBUTING.md) 为准。

## 许可证

小纸沿用 MIT License。详见 [LICENSE](LICENSE)。
