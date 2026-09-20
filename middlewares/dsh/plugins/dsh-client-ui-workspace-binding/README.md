# @muse/dsh-client-ui-workspace-binding

DSH 面板客户端插件：Project Workspace 绑定 chip + Mount 切换器（PRD `PBU-01` / `PBU-02`）。

## 组成

| 半边 | 文件 | 职责 |
|---|---|---|
| Host | `lib/index.js` | 空实现。它是**必须存在的挂载行**：DSH 客户端模块图只扫描已挂载行里的 `dsh.client` 声明。 |
| Client | `lib/client.js` | 注册到 Session 头部工具槽 `conversation.session.header.utilities` 的 chip + 下拉切换器。 |

客户端半边没有构建步骤（与 `dsh-model-capabilities` 一致）：`lib/client.js` 是手写的 lazy-CJS 工厂包，通过
`window.__ModuleLoader__.load({ id, factory })` 自注册，由 DSH 的 client-modules 以
`/plugins/??@muse/dsh-client-ui-workspace-binding/client.js&rev=<rev>` 提供。

## 数据面

只读取/写入已经存在的面板端点（由 `@muse/dsh-appflowy/webview` 在桌面、`parent-bridge` 在 Web 注册）：

| 端点 | 用途 |
|---|---|
| `GET /muse/v1/workspace/binding` | 绑定快照（标题、active Mount、每个 Mount 的状态/只读/`dshWorkspaceId`），不含设备路径 |
| `GET /muse/v1/workspace/binding/events` | SSE：`snapshot` / `binding.applied` / `binding.rejected` / `mount.unavailable` / `mount.activated`，任一事件都触发一次快照刷新 |
| `POST /muse/v1/workspace/active` | `{mountRef}` 切换 active Mount（DSH 侧重排 + 写 Host 意图文件） |

同源 `fetch(..., { credentials: 'same-origin' })`：面板页面本身已持有 `dsh-auth-*` HttpOnly cookie，客户端不读 token。

## 切换语义

1. `POST /muse/v1/workspace/active`（失败按 `error` 码原样展示，例如 `MOUNT_UNAVAILABLE`）；
2. 刷新快照，取该 Mount 的 `dshWorkspaceId`（它就是客户端 `WorkspaceId`，无需经路径换算）；
3. 先检查 `workspaces.list` 已包含该 id（`uiWorkspace.connectWorkspace` 对未知 id 会抛错并被 `startSession` 吞掉），再调用
   `uiWorkspace.startSession(dshWorkspaceId)`——复用该工作区已有的空白会话，没有则新建。

Host 侧仍是绑定真源：切换只写意图文件（`muse.workspace/active-intent/v1`），Host 下次发布时采纳。

## 未包含

- 只读 Mount 的切换仍可点：按钮只反映 Host 发布的 `readOnly`，实际写保护由 `@muse/plugin-appflowy-workspace`
  的会话沙箱模式守卫（见该包 `src/readonly.ts` / `src/readonly-tools.ts`）负责。
- 文案为中文常量（与 OpenMuse 其他插件一致），未接 `ctx.locale` 字典。

## 客户端半部测试

`lib/client.js` 是交给 DSH web 客户端的 lazy-CJS 工厂包，无法直接 import，因此用最小 DOM + 最小 React hook 运行时把
它装起来，再驱动真实组件（初始快照 → 切换器 → 切换动作 → 外部点击）：

```
pnpm test        # node --test test/client-half.test.mjs（4 项）
```

这些用例锁定过两个真实回归：① 重构 POPOVER 锚点时残留 `rootRef` 引用，副作用抛错使 React 卸载整个 chip；
② 外部点击判定用 chip 按钮而不是外层容器，导致按 Mount 行时先关面板、`click` 永远不触发。两者在线上都表现为
"chip 消失 / 点了没反应"，只有把组件跑起来才能复现，故保留为常驻回归。
