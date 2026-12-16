# Obsidian导入持久化契约

当前能力是本地单向导入。用户授权目录后读取快照，预览，再确认写入；不会将InkPaper中的修改回写到源vault。

## 身份与去重

来源以稳定 `sourceId` 标识；记录身份为 `sourceKey = sourceId + "|" + 规范化相对路径`。正文或时间改变不改变记录身份。本地已存在或软删除的记录不会因重导而复活或被源文静默覆盖。移动或改名按新路径处理，来源之间相同路径相互独立。

## 写入与失败恢复

`prepare`用于解析、查重与预览；用户确认后由`commit`写入笔记和关系。事务与附件清理边界保护已存在数据，失败只清理本次新建且未被已提交记录使用的文件，不删除源文件或已有附件。

重试由明确的 `failedSourceKeys` 驱动。在刷新快照后重新准备失败子集，不能把所有警告推断成失败记录，也不能直接使用过期预览覆盖已编辑数据。

## 源码

- [导入编排](../../lib/services/obsidian_import_service.dart)
- [来源注册](../../lib/services/obsidian_source_registry_store.dart)
- [本地ID派生](../../lib/services/obsidian_local_id.dart)
- [模型](../../lib/models/obsidian_import_models.dart)

旧OBS-02任务分工与返修过程已作为内部历史保存。本页维护持久化边界，当前方法签名和实现细节以源码与回归测试为准。
