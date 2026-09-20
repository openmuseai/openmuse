# `@muse/host-bridge` 技术说明

**路径：** `packages/core/protocol/host-bridge`  
**角色：** 两端共用的 **元协议**。Everything is Plugin 图里的「底层协议」就是它。

## 定位

负责 `hello / discover / bind / invoke / subscribe / event / policy / cancel / status` 的 wire 合同、codec、admission、有界 framing，以及参考运输（UDS、InProcess）。

**认：** envelope 动词、bindingId、schemaDigest、deadline、Host/Plugin 身份。  
**不认：** Markdown、viewId、iframe、WKWebView、Tool 名、AppFlowy workspace、parent-hello。

协议真源：`schemas/v1/`。TS 与 Rust 只是投影；改语义必须改 schema + golden fixture。

## 为何必须保留

没有它，Desktop UDS 与 Web Cloud invoke 会再次分叉，Plugin 也无法 discover/bind。可改的是 **用法**（入站也走同一套动词），不是删包。详见 [PLUGIN_PEER §5.1](../../../../docs/platforms/PLUGIN_PEER_ARCHITECTURE.zh-CN.md)。

## 公共表面

| 导出 | 用途 |
|---|---|
| `@muse/host-bridge` | 类型、codec、digest、limits、InProcess / Desktop 运输 |
| `@muse/host-bridge/dsh` | Cordis `MuseHostService`（`ctx.museHost`），依赖先注入的 `museHostConnector` |
| `@muse/host-bridge/testing` | 测试夹具 |
| `schemas/*` | JSON Schema |
| `cordis.patch.yml` | 只挂 Bridge Service，不注册领域 Tool |

Rust workspace：`rust/`（contract）、`host-registry`、`host-runtime`、`host-transport`、`host-policy`、`host-events`。AppFlowy `flowy-core` 以 path 依赖这些 crate，作为本机 Domain Host 的服务端。

## 关键模块

| 路径 | 职责 |
|---|---|
| `src/contract/` | envelope 类型与错误码 |
| `src/codec/` | JCS、SHA-256、schema digest |
| `src/dsh/service.ts` | Cordis 客户端：hello、事件泵、invoke、断线 |
| `src/dsh/connector.ts` | `MuseHostConnectorService` 抽象；具体打开 UDS 的是装配包 connector |
| `src/transport/` | InProcess、Node desktop UDS 客户端 |

## 边界

- 不 import `@muse/plugin-*`、不 import AppFlowy、不读任意文件路径解析外部 schema（调用方注入 `SchemaResolver`）。
- `scripts/check-boundaries.mjs` 禁止产品/领域词与 harness 私有路径。
- 运输实现留在本包是实用选择：协议包带 reference transport。业务 HTTP 门面（parent-bridge）**不许**并进来。

## `cancel.request` 与 `status.request`

`host-runtime` 用一个有界的 Host 私有 command table 提供这两个动词
（`command.<n>`，按 `cancellationId` 与 `(bindingId, idempotencyKey)` 建索引，
终态保留 300s、最多 4096 条）：

- `invoke.request` 在调用 Provider **之前**登记命令与 bridge receipt，因此执行中的
  命令也可被查询与取消；
- `cancel.request` 把 `cancellationId` 映射到该命令的 cancellation token，并返回
  `accepted` / `already_terminal` / `not_found`；已批准的取消永远优先，Provider
  即使忽略 cancellation 也不会被记为成功；
- `status.request` 支持 `commandId` 或 `(bindingId, idempotencyKey)` 两种查找，
  返回 `commandStatus`、`revision.N` 与 bridge receipt；查不到时返回
  `INPUT_INVALID`（协议错误码枚举内）；
- 表内只保存 binding/operation/trace 身份与 receipt，**不保存调用输入**，避免状态
  查询泄漏 Plugin 载荷；`status` 的响应形状由 `schemas/v1/status.schema.json` 固定。

AppFlowy `flowy-core` 的 `muse.resource-presentation` Provider 是第一个使用该命令表的族。

## Host 侧的 `muse.resource-locator`

DSH 不能自己编造 `resourceRef`，只能给出「Mount 自己坐标系里的一次定位」
（`mountRef` + Mount 内相对 POSIX 路径）。`flowy-core/src/muse_presentation.rs`
里的 `LocatorProvider` 提供 `muse.resource-locator@1` 的
`resource.locator.resolve`（`read`，`optional`）：

- 输入只接受相对路径：非绝对、无盘符、无反斜杠、无控制字符、无空段、
  无 `.`/`..`；空串表示 Mount 根。声明 schema 与 Provider 各拒一次；
- 输出 `resource.<24 hex>` 是「授权（actor/scope/epoch）+ 当前 workspace + 定位」
  的 SHA-256，因此同一授权世代内稳定，且一个 actor 无法解析另一个 actor 的 ref；
- Host 侧有界记录（30 分钟、每 actor 配额）；记录失败时定位直接失败，
  绝不返回一个之后无法解析的 ref；
- 之后的 `resource.presentation.request` 既可用该记录解析，也可用 DSH 附带的
  `muse.mount-relative-path/v1` anchor hint 重新推导（记录过期后仍然可解析）。

命令表与 locator 一样只保存身份与状态，不保存调用输入。


## 验证

```bash
cd packages/core/protocol/host-bridge && pnpm check
```
