# ClipFlow MCP（v2.17.139）

`clipflow-mcp` 是独立的 stdio MCP 可执行文件，直接使用 ClipSlotsKit 数据层和原生画布事务。它不启动 `clipflow` 业务 CLI。

## 独立槽位连接

设置 → 命令行工具 → MCP 提供统一入口，显示独立服务是否已内置，并可一键复制全局槽位配置。“已内置”表示应用中存在可执行的服务文件，不代表客户端已经连接。连接详情显示完整配置和当前画布的授权入口。复制配置会使用当前应用所在的实际路径，无需先安装 CLI。

在支持 stdio 的 MCP 客户端中添加（以下为默认安装位置）：

```json
{
  "mcpServers": {
    "clipflow-slots": {
      "command": "/Applications/ClipFlow.app/Contents/MacOS/clipflow-mcp",
      "args": ["--slots"]
    }
  }
}
```

只读连接使用 `["--slots", "--read-only"]`。槽位连接无需 GUI 运行。写入由调用方客户端按用户授权发起。

提供 17 个数据工具：页面与组列表、槽位列表/读取/搜索/写入/清空/复制、创建页面与组、组重命名与软删除、页面软删除、附件摄取、设置/移除缩略图、索引健康检查。保留存储锁、附件快照和软删除保护。写入可携带 `read_slot` 返回的 `revision` 作为 `expected_revision`，冲突时返回 `REVISION_CONFLICT`。

## 当前画布连接

从应用的外接 Agent 入口复制当前项目的 MCP 配置。配置指向同一独立 MCP 文件，并带有当前项目、画布、会话和临时连接信息。连接有效期为 30 分钟；项目或会话切换、停止和关闭会撤销连接。临时配置包含连接令牌，应只交给选定客户端。

先调用 `clipslots_context`，再通过 `canvas_current` / `canvas_get_node` 读取实时状态和版本。`canvas_*` 操作支持新建、正文修改、参数设置、移动、布局、连线/断线、编组、删除以及撤销/重做。修改前读取实际 revision；原生审批通过后再应用，返回真实节点身份和历史回执。之后回读结果。

Full Access 连接声明 46 个工具，其中包含项目产物读取、画布分页读取、17 个槽位工具以及原生画布操作。此数量是工具目录规模，不是完成度或性能评分。访问模式会缩减目录；显式 `--read-only` 不可扩展原连接权限。

分页画布读取在实际内容不变时复用快照身份，内容或运行记录变化后刷新。资料中只有媒体名称或索引时不代表模型已经看过画面。应用未运行时，项目模式只能读取已保存快照，不能修改画布；独立槽位模式仍可直接操作数据。

## Cinemap 三维世界连接

打开 ClipFlow 的 Cinemap 工作区，在外部 Agent 配置：

```json
{
  "mcpServers": {
    "cinemap": {
      "command": "/Applications/ClipFlow.app/Contents/MacOS/clipflow-mcp",
      "args": ["--cinemap"]
    }
  }
}
```

提供 10 项工具：`cinemap_context`、`cinemap_projects`、`cinemap_assets`、
`cinemap_tools`、`cinemap_operation`、`cinemap_create`、`cinemap_open`、
`cinemap_execute`、`cinemap_save`、`cinemap_frame`。
`["--cinemap", "--read-only"]` 仅提供前五项查询工具。

外部 Agent 使用自己的模型理解需求，无需再为 Cinemap 配置模型 Key。先检查连接、打开目标世界，
再读取 `cinemap_tools` 的实际参数规范，按 `cinemap_assets` 返回的真实资源引用创建对象。
修改时沿用执行回执里的对象 ID；查询构件使用 `kinds` 数组，`query_objects.ref` 只接受编辑器
选择语义，不能传对象 ID。命令交给当前编辑器的原版 `__agent.runTool` 执行，
随后走原版保存路径并核对修订号。最后可调用 `cinemap_frame` 将相机对准对象。

写入必须串行，每项使用唯一 `operation_id`；同一操作重试保留原编号和参数。
超时或断线先用 `cinemap_operation` 查询，禁止换编号盲目重放。只有真实执行回执、
`status=succeeded` 及保存修订号齐备时才报告成功。场景切换、编辑器不活动或内置助手忙碌时会明确报错。

该连接开放经过本机核对的 9 项场景工具，具体可用项取决于编辑器加载状态。
它连接本地复刻的 Cinemap，不扩展 TapNow 官方媒体 MCP；不提供任意脚本执行，
也不代表原版全部云端规划、语音或新网格生成已恢复。
内置输入框的复杂自由描述仍依赖支持工具调用的默认文本模型及既有模型用途限制。

## 与生成服务的边界

`canvas_list_models` 和 `canvas_generate` 是生成服务适配工具，仍依赖 Crate/ByteArtist 的目录、认证、网络和额度。设置新的 Crate 模型 ID 也需要服务目录校验。这些服务能力应单独评价，不能算作 MCP 独立于 CLI 的本地数据能力。创建图片/视频节点本身不会提交生成。

本地 MCP 使用 stdio JSON-RPC，支持 initialize、ping、tools/list、tools/call 和通知；不提供远端 HTTP MCP、OAuth 服务，也没有对外实现标准 MCP Apps 的 `ui://` 资源协议。应用内 HTML 产物交互属于另一条原生预览链。

## 打包

构建 `ClipSlotsMCP`，将产物放到 `Contents/MacOS/clipflow-mcp` 并独立签名，再签名整个应用。GUI 内部仍为 `ClipSlots`，业务 CLI 使用 `clipflow-cli`，可执行文件名不会发生大小写冲突。

## 旧入口兼容

新版使用 `ClipFlow.app`；安装时保留 `/Applications/ClipSlots.app` 指向新包的软链接。包内 `clipslots-cli`、`clipslots-mcp` 分别指向 `clipflow-cli`、`clipflow-mcp`。设置中的工具安装器同步管理 `/usr/local/bin/clipflow`、`clipslots`、`clipflow-mcp` 与 `clipslots-mcp`。

已有 `clipslots-slots` 或 `clipslots-project` 客户端配置仍可使用。修改已有服务的路径或名称即可，无需同时添加等价服务。协议工具名（如 `clipslots_context`）、参数、响应结构、数据目录及 Keychain 服务标识保持兼容。
