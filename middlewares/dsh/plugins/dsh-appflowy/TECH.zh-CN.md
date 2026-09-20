# `@muse/dsh-appflowy` 技术说明

**路径：** `packages/plugins/dsh-appflowy`  
**角色：** DSH **装配包**，不是逻辑 Plugin。

职责与 Desktop vs Web：[docs/ROLE.zh-CN.md](docs/ROLE.zh-CN.md)。

## 留下的模块

| 模块 | 职责 |
|---|---|
| `cordis.patch.yml` | 插入清单 |
| `connector.ts` | 打开 UDS（Desktop）或把 **Plugin 提供的** InProcess provider 装进假 Host（Cloud/E2E） |
| `composition-host.ts` | 通用 hello/discover/bind/invoke 多路复用，无文档/树 fixture |
| `parent-bridge.ts` | **仅 Web Tx**。Desktop `apply()` 直接返回（无 `MUSE_DOCUMENT_CLOUD_URL`） |
| `webview.ts` | WKWebView `@scope` URL 补丁 |
| `approval.ts` | 部署方 HMAC |
| `session.ts` | Web device token / document focus 内存（Desktop 不用） |
| `open-intent.ts` | 唯一实现：解析 binding → Host 铸 ref → 终态回执（面板与 opener 共用；`planOpenIntent`/`presentationRequestOf`/`recordOpenDiscovery`） |
| `locator.ts` | `muse.resource-locator@1` 客户端：`{mountRef, relativePath}` → 不透明 `resourceRef`；无 provider 时报 `HOST_LOCATOR_UNAVAILABLE` |
| `opener.ts` | 接管 `sessionController.openPath/canOpenPath`：面板点击 → Muse 资源路径（patch 行 `muse-appflowy-opener`） |
| `panel-routes.ts` | 绑定面板路由（binding/SSE/active/target.open），桌面与 Web 共用 |

点击链路、失败码表与「patch 行不能改名覆盖既有行」的限制见 [README.md](README.md#panel-click--muse-open-chain-1) 与 [docs/web-workspace-ingress.md](docs/web-workspace-ingress.md) §16.2.2。

业务已迁出：`@muse/plugin-appflowy-workspace`、`@muse/plugin-appflowy-markdown` 的 `host`/`cloud`。

## 验证

```bash
cd packages/plugins/dsh-appflowy && pnpm check
```
