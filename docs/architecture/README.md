# InkPaper 架构

本文说明当前仓库的主要边界，不将旧审计快照当作现行设计。InkPaper目前维护Android工程，Flutter负责界面与业务，Android原生层提供系统能力。

## 主链路

`main.dart → AppRouter → Screens/Widgets → Providers/Stores → Services → 本地数据库/文件或用户选择的外部服务`

- [启动与生命周期](../../lib/main.dart)、[路由](../../lib/routes/app_router.dart)、[应用状态](../../lib/providers/app_provider.dart) 分别负责装配、导航和状态入口。
- 本地笔记模型与服务位于 `lib/models/`、`lib/services/`。导入、备份、AI和媒体处理分别通过服务边界进入。
- Android原生代码在 `android/app/src/main/kotlin/com/didichou/inkpaper/`；系统授权和后台执行需要平台侧验证。
- Memos是用户触发的只读导入来源；Obsidian是本地单向导入。当前文档不将它们描述成已实现的双向同步。
- WebDAV备份和AI调用属于可选联网能力，数据范围按对应功能说明处理。

## 设计与维护入口

- [工程结构](../development/PROJECT_STRUCTURE_AND_BUILD.md)
- [导入服务接口](../api/README.md)
- [Obsidian持久化契约](OBSIDIAN_PERSISTENCE.md)
- [架构决策记录](adr/README.md)
- [认知地图历史算法测量](benchmarks/COGNITIVE_MAP_MEASUREMENTS.md)：仅对应记录时的语料、算法与运行环境，不作为当前手机性能承诺。

已删除平台和服务的旧图、逐文件规模表、审计过程与执行队列已退出当前公开入口；未来架构调整需由源码、决策记录和对应验证共同说明。
