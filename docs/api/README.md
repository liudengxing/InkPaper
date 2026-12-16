# 导入接口与源码入口 / Import Interfaces

InkPaper没有在此仓库承诺一套通用公共REST写入接口。旧Memos登录、创建、删除和双向同步示例已退出当前文档；Memos导入使用用户指定服务器的只读会话。

| 范围 | 当前源码入口 |
|---|---|
| Memos只读会话与错误分类 | [memos_read_session.dart](../../lib/services/memos_read_session.dart) |
| Memos附件读取 | [memos_resource_service.dart](../../lib/services/memos_resource_service.dart) |
| Memos远端记录模型 | [memos_remote_note.dart](../../lib/models/memos_remote_note.dart) |
| Obsidian解析 | [obsidian_markdown_parser.dart](../../lib/services/obsidian_markdown_parser.dart) |
| Obsidian导入编排 | [obsidian_import_service.dart](../../lib/services/obsidian_import_service.dart) |
| Obsidian目录快照 | [obsidian_staging_reader.dart](../../lib/services/obsidian_staging_reader.dart) |

导入方应区分完整清单、部分结果与读取失败；访问令牌只在相关会话中使用。接口签名、支持的远端版本和错误分支以源码及测试为准，不依赖不存在的 `openapi.yaml`。

Memos is a user-initiated, read-only import source. The files above describe the current client interfaces; this page does not specify a public write/synchronization API.

[使用说明](../user-guide/getting-started.md) · [Obsidian持久化契约](../architecture/OBSIDIAN_PERSISTENCE.md)
