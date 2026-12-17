# 签名清理候选方案

本目录未部署。禁止用这里的 index.js 替换 stat-ingest。它是独立定时器的候选入口。既有生产任务保留 dry，数据库清理签名路径未启用。文件放在 migrations 之外，避免自动应用。

## 两端职责

- 定时 SCF 使用 index.js 和 protocol.js，入口 index.main_handler。只持有专用签名密钥，不能配置数据库 API Key。接受固定定时器名和环境。dry 不连接网络，probe 只验证服务端签名通道，live 请求固定的清理动作。
- 统计服务使用 maintenance.js 和 protocol.js。在原有请求大小限制和 JSON 解析之后、统计事件归一化之前处理。普通安装、活跃和批量事件返回 null，继续原有流程。维护请求必须直接返回处理结果，失败不能落到统计写入逻辑。沿用现有服务端的数据库客户端，禁止从请求读取 SQL、RPC 名、表名、批量、截止日期或目标环境。
- 原始部署代码在本地缺失。接入前，导出 stat-ingest 完整源码并核对 index.js 的 SHA-256 与上一轮记录 60353AA4ADF25EF53A00F8263C1286982C33A77EE857A39C4378E1D1D5A4396E。如不同则先复核差异。保留回退版本与原依赖文件。按已部署的网关响应格式封装返回值，确认调用方实际收到单层 JSON。

接入示意，变量名需按原函数调整。

```js
const { maintenance } = require('./maintenance');
const result = await maintenance(body, process.env, (name, params) => db.rpc(name, params));
if (result !== null) return result;
// 继续原统计事件处理
```

## 限制与验收

1. 两端配置相同的 TARGET_ENV 和独立随机 32 字节密钥 RETENTION_SIGNING_KEY（64 位小写十六进制）。仅在受控配置中生成和保存，禁止输出请求正文、签名、密钥或令牌。服务端 RETENTION_MODE 默认不设，拒绝维护请求。调度端 PURGE_MODE 默认配置 dry。两端分别明确设置为相同的 probe 或 live 才能联通。仅接受 HTTPS POST /api/stat，路径和方法由网关固定，签名绑定该用途。核实网关路由及别名，不把签名当作 IP 限流。
2. 先在本地合批运行 node --test cloudbase/retention/retention.test.js。该文件只用模拟传输，无外部请求。隔离环境的 SCF 使用 RETENTION_STAGE=qa、独立 TARGET_ENV、RETENTION_QA_HOST（仅填该环境的腾讯云默认网关主机名，不带协议或路径）和独立密钥。生产域名在 QA 下拒绝。正式联通需要 RETENTION_STAGE=production 和匹配的固定生产环境，旧生产配置仅允许无网络 dry。签名跨北京时间午夜时拒绝复用昨日请求，当天重新签发。
3. 在隔离库已有保存策略迁移之上，由有权调用原函数且能看见全部目标行的受信任所有者执行 candidate.sql。确认 RLS、函数所有者、默认授权、REST schema 刷新和数据库时间。匿名与普通用户不能执行维护函数或读写回执，已有 service_role 可以执行包装函数。此方案隔离调度器权限，**无法限制已经持有 service_role 的其他服务**。原 RPC 授权保持原样，未增加登录角色。
4. 复核 90 天边界、汇总不变、重复请求、并发和事务回滚。一个北京时间自然日只允许一轮成功的维护事务，每轮每表最多 5000 条。签名限时 60 秒，重复提交返回当日回执。失败事务不保留回执，也不会提交任何清理。probe 不写去重表。超时后不得依据客户端超时判定数据库已回滚。当日 backlog 为真时触发失败提醒，复核积压后人工决定，不能以重试放开当日上限。每日运行无法保证恰好在第 90 天的同一秒删除。
5. 检查采集原接口与正常客户端兼容、跨实例限流、超过调用预算和无人上报时正常运行。除平台错误监控外，需确认当日回执，缺失或有积压需处置。核实备份与恢复条件后再申请生产变更。回退先把 SCF 调回 dry，停用服务端维护模式，再回退代码。已提交的删除不能靠回退代码恢复。
