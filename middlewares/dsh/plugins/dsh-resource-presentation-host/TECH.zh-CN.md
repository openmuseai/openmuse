# dsh-resource-presentation-host 技术说明

## 数据流

`OpenResourceService` → Host Bridge discover → exact schema digest 检查 → scoped bind →
`resource.presentation.request/status/cancel` invoke。

## 权限边界

- DSH 只发送 session/workspace/actor scope hint 与 correlation；非 opaque 本地标识先做 namespace + SHA-256 投影。
- Provider API 不存在 `canRead/canWrite` 字段。
- scope hint 不授予权限；Host 从 authenticated connection、binding 与 policy 构造
  `ResourceAuthority`。
- requestRef 同时作为 Presentation 语义幂等键；Host Bridge transport requestId 仍由
  transport 独立生成。

## 生命周期

binding 以 session/actor/workspace key 缓存，过期前刷新。Host generation、descriptor
change 或 binding invalidation 清除缓存。dispose abort 全部 active invoke、清空 binding，
等待操作收敛。terminal receipt 使用默认 1024 项有界 LRU 缓存；并发相同 requestRef 合并为
一个 Host invoke，不同 payload 复用相同 requestRef 会以 `IDEMPOTENCY_CONFLICT` 失败。

## F0.2 接缝

vertical slice 使用 `ResourceHost + FakeResourceProvider` 验证 Host 内部 describe 授权；
没有接入任何真实 Viewer、Word 或 Helix vendor。
