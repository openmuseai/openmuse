# `@muse/plugin-appflowy-workspace` 技术说明

**路径：** `packages/plugins/appflowy-workspace`  
**逻辑 Plugin：** `muse.appflowy.workspace`  
**合同族：** `muse.workspace`

## 定位

AppFlowy **工作区** Plugin。不是 DSH 文件树，也不是嵌入 Attachment SM 的胶水。
cwd 由 Host 发布的绑定决定：本地 Mount 就是用户真实目录（`glob/ls` 可见真实文件），无本地执行域的 Mount 则是只读投影目录（只有 README）。页面真源仍是 Host 侧栏 catalog（P0）与 Cloud folder collab（P1）。

| 面 | 模块 | 职责 |
|---|---|---|
| Binding | `binding.ts` | `muse.workspace/binding/v1` 解析与校验：拒绝任何设备路径键、未知字段、重复 `mountRef`、未声明的 `activeMountRef` |
| Materialization | `materialize.ts` | `host-path` 只读 Host 写的 locator 文件（`bindings/materialized/<mountRef>.path`）；无本地执行域的 Mount 生成托管只读投影 |
| Identity | `identity.ts` | 逐 Mount 绑定 DSH workspace、标题去重、active Mount 置顶 + 其余按 `order`、防删除、换工作区清 catalog |
| Receipt | `receipt.ts` | 原子写 `bindings/workspace-binding-receipt.json`：每个 Mount 的 `dshWorkspaceId`/状态/失败码，供 Host 回填映射表 |
| Prune | `prune.ts` | 只清理"旧 DSH home 的 `appflowy-workspaces` 托管记录且非当前绑定"；带会话默认只上报不删 |
| Prompt | `prompt.ts` | 按已应用绑定分叉：真实目录 Mount 与 scratch 目录给模型不同事实 |
| Catalog | `catalog.ts` | Host `workspace.catalog` 有界投影（id/title/layout，≤64） |
| Domain 适配 | `cloud.ts` / `host.ts` | `workspace.current.query`、`workspace.tree.query`：Cloud 优先，未接线则 catalog |
| Agent Facet | `dsh.ts` | Tool `muse_workspace_list_views` + Prompt（禁止 glob/ls） |
| Panel 数据面 | `panel-api.ts` / `events.ts` | 面板快照（无路径）、SSE 事件总线、切挂载校验与意图写盘；HTTP 入口由 `@muse/dsh-appflowy/src/panel-routes.ts` 在桌面（`webview`）与 Web（`parent-bridge`）两侧共用注册 |
| 打开解析（RLO 绑定侧） | `resolve.ts` | `resolveWithinBinding`：`resourceRef` 不透明校验、Mount 根包含判定（最长根优先）、兼容期相对/绝对路径解析、`mode=edit` × 只读 Mount 拒绝；错误码 `NO_BINDING`/`PATH_REQUIRED`/`RESOURCE_REF_INVALID`/`MOUNT_NOT_IN_BINDING`/`MOUNT_READ_ONLY`/`OPEN_DENIED`；返回值不含设备路径，`entryPath` 仅供内部调用 |
| 引用词汇（RLO 绑定侧） | `ref.ts` | `isOpaqueResourceRef`（与 Host presentation 契约同一套字符集，拒绝路径形状）、`mountRelativePath`（设备路径 → Mount 相对 POSIX 路径）、`MOUNT_RELATIVE_ANCHOR_PROVIDER`/`mountRelativeAnchor`（把定位符放进 `anchorHint`，值里没有设备路径）。Host 负责铸 `resourceRef`，DSH 只提供 `{mountRef, relativePath}` 坐标 |
| 只读 Mount 写保护 | `readonly.ts` / `readonly-tools.ts` | `readonly.ts`：只读 Mount 判定 + 会话沙箱降级（`setSandboxMode("read-only")`）；`readonly-tools.ts`：`tools/pre-execute` 守卫，按工具参数（`write`/`edit`/`str_replace_editor` + bash 启发式）解析写入目标，命中只读 Mount 时 `deny` 且理由指向 Mount 显示名（不触发沙箱升级提示）。引擎无 per-path deny-list，故 shell 内任意写入不在覆盖范围 |
| Web 列表 | `views.ts` | `GET /muse/v1/workspace/views`（Web/Remote 入口由 parent-bridge 注册；Desktop 不暴露） |

## Host ↔ DSH

1. **绑定（Binding）**：Host 发布 `$DSH_HOME/bindings/workspace-binding.json`。文档本身**不含任何设备路径**；`host-path` Mount 的目录写在 `bindings/materialized/<mountRef>.path`（`sanitizeMountRef` 两侧同名规则）。优先级：v1 文档 > v0.5 hint 文件 > 默认 scratch 目录。文档校验失败整份拒绝并写入 receipt 的 `documentErrors`，随后回落到 hint/scratch，不部分应用。
2. **多 Mount**：每个 Mount 一个 DSH workspace（`workspaceRef` 记录归属）；`activeMountRef` 置顶，其余按 `order`；同 Project 内重名标题变 `<Project> · <Mount>`。
3. **目录（Catalog Facet）**：HybridLive 之后 Host 投递 `workspace.catalog`。parent-bridge 在 inbox 之前 `rememberWorkspaceCatalogFromEnvelope`。
4. **工具（Domain）**：`muse_workspace_list_views` → `workspace.tree.query` → Cloud `POST /api/muse/workspace/tree`；`UNAVAILABLE: CLOUD_COLLAB_ADAPTER_NOT_WIRED` / `NOT_FOUND` 时投影 catalog。`SCOPE_MISMATCH` 不回退。
5. **`workspace.tree.ui` 不是目录**：那是侧栏展开 id 列表，不能拿来列页面。
6. **面板数据面（P1-A）**：`GET /muse/v1/workspace/binding` 给面板一份不含路径的绑定快照；`GET /muse/v1/workspace/binding/events` 是 SSE（连上先发 `snapshot`，随后 `binding.applied` / `binding.rejected` / `mount.unavailable` / `mount.activated`，15s 心跳，订阅上限 32）；`POST /muse/v1/workspace/active` 切 active Mount：重排 DSH workspace、更新内存绑定、写 `$DSH_HOME/bindings/workspace-active-intent.json`，由 Host 在下次发布时采纳（Host 仍是真源）。桌面入口是 `@muse/dsh-appflowy/webview`（parent-bridge 在 Desktop 直接 return），两侧共用 `dsh-appflowy/src/panel-routes.ts`。

## 与装配袋

`@muse/dsh-appflowy/connector` 只把 `e2eWorkspaceProvider` / `createCloudWorkspaceProvider` 插进 InProcess Host。Desktop UDS 走 Rust Host，不经过这些 provider。

## 验证

```bash
cd packages/plugins/appflowy-workspace && pnpm check
```

绑定相关的设计、测试矩阵与端到端记录见 `doc/agent-native-knowledge-platform/workspace-platform/{09,10,11}-*.md`。

模块测试（`pnpm exec vitest run`，9 文件 68 项）：`tests/resolve.test.ts`（打开解析的越界/最长根/只读/不透明 ref 用例）、`tests/readonly-tools.test.ts`（只读 Mount 写入拦截与放行边界）；客户端半部由 `@muse/dsh-client-ui-workspace-binding` 的 `node --test test/client-half.test.mjs`（4 项）覆盖。
