# InkPaper 文档目录

本目录是项目文档的统一入口。产品介绍、使用说明、工程维护和发布记录分别维护；同一流程只保留一个当前说明。

## 使用与下载

- [中文项目介绍](overview/README.zh-CN.md) · [English overview](overview/README.en.md)
- [快速开始](user-guide/getting-started.md)
- [中文更新日志](releases/CHANGELOG.md) · [English changelog](releases/CHANGELOG.en.md)

## 开发与维护

- [工程结构与构建入口](development/PROJECT_STRUCTURE_AND_BUILD.md)
- [版本、检查与发布](development/MAINTENANCE.md)
- [调试指南](development/debugging.md)
- [架构说明](architecture/README.md) · [ADR](architecture/adr/README.md)
- [导入接口与源码入口](api/README.md)
- [Obsidian 持久化契约](architecture/OBSIDIAN_PERSISTENCE.md)
- [官网与发布页维护](development/WEBSITE.md)
- [代码审查检查表](development/flutter-audit-checklist.md)
- [商店提交检查](releases/STORE_COMPLIANCE.md)
- [宣传素材说明](marketing/README.md)

## 社区与安全

- [贡献指南](CONTRIBUTING.md)
- [安全问题报告](SECURITY.md)
- [行为准则](CODE_OF_CONDUCT.md)

## 文档分区与维护规则

| 目录 | 内容 |
|---|---|
| `overview/` | 面向使用者的双语项目介绍 |
| `user-guide/` | 当前使用说明 |
| `development/` | 工程维护文档；部分内部计划只在本地存在 |
| `architecture/`、`api/` | 当前架构、决策与接口入口 |
| `releases/` | 双语更新日志和发布检查 |
| `marketing/` | 宣传素材制作说明，素材仍在仓库 `marketing/` |
| `site/` | 旧官网源码，保留现有页面入口，区别于当前 Pages 发布页 |
| `local/` | 本机环境、内部讨论稿与本地索引，Git忽略 |
| `CloudBase/` | 内部云端计划与验收材料，Git忽略 |
| `archive/internal/` | 历史审计、旧任务、原稿与过程记录，Git忽略 |

公开文档不得依赖只在本机存在的文件。公开指南只写可验证的当前行为；历史版本数字和未验证结果留在归档，不作为当前完成证据。隐私草稿与产品决策不等于云端配置已经生效。原始截图、构建日志和临时验证结果放在被忽略的 `build/`，不混入公开文档。
