# 工程结构与构建入口

InkPaper 是面向 Android 的 Flutter 应用。版本与依赖以 [pubspec.yaml](../../pubspec.yaml) 为准。本文维护目录职责；版本、签名、CI和发布步骤统一见 [维护指南](MAINTENANCE.md)。

## 目录职责

| 位置 | 职责 |
|---|---|
| `lib/main.dart` | Flutter 启动和生命周期装配 |
| `lib/routes/`、`lib/screens/`、`lib/widgets/` | 路由、页面与可复用界面 |
| `lib/providers/`、`lib/core/state/` | 应用状态与分域状态 |
| `lib/models/`、`lib/services/` | 数据模型、本地存储、导入、备份和可选网络功能 |
| `lib/l10n/`、`lib/themes/` | 本地化与主题 |
| `android/` | Android 外壳、系统能力和平台通道 |
| `assets/` | 字体、图标和运行资源；随资源分发的许可证保留在原目录 |
| `test/` | 单元、组件和组合回归 |
| `tool/inkpaper.dart` | 本地检查、构建与发布 CLI |
| `.github/workflows/` | 持续集成、发布与 Pages 作业 |
| `scripts/` | 发布说明、发布页数据和渠道辅助脚本 |
| `github pages/` | 当前 GitHub Pages 发布页源码 |
| `docs/` | 项目文档、旧官网源码及被忽略的内部资料 |
| `marketing/` | 宣传素材与生成器 |

源码入口：[启动](../../lib/main.dart)、[路由](../../lib/routes/app_router.dart)、[状态](../../lib/providers/app_provider.dart)、[CLI](../../tool/inkpaper.dart)。目录中各类的当前实现以源码为准，不再维护容易过期的逐文件行数表。

## 本地构建前提

准备 Flutter/Dart、Android SDK、JDK17和项目要求的NDK。先安装依赖，再使用项目CLI。签名文件和本机路径不进入仓库；环境变量示例见 [.env.example](../../.env.example)。

具体命令与产物目录统一见 [维护指南](MAINTENANCE.md)，故障定位见 [调试指南](debugging.md)。
