# `@muse/resource-host` 技术说明

## 定位

本包实现 Resource Authority 的纯逻辑内核，不认识 AppFlowy、Word、Helix、Viewer 或 Ontology。生产端通过 `ResourceProvider` 接口接入实际存储，通过后续 Host Bridge Provider 暴露有界控制面。

## 组成

| 组件 | 责任 |
|---|---|
| `ResourceProviderRegistry` | provider generation、显式 resource binding、逆序 disposer |
| `MaterializationManager` | TTL、actor/workspace/session/adapter/resource/revision/mode 绑定，数据面回收 |
| `ResourceCommitCoordinator` | expected revision、内容 digest、idempotency、closed receipt |
| `ResourceEventLog` | changed/moved/deleted 事实、cursor、retention、过期恢复 |
| `ResourceHost` | authority 编排、生命周期和 leak snapshot |
| `FakeResourceProvider` | 可控 bytes Provider 与 fault injection |

## 安全不变量

- 公共 materialization 只返回 opaque handle；path、URL、bytes、streamRef 只存在于 Host-local `MaterializedData`。
- resolve/write 同时校验 actor、workspace、session、consumer Adapter、resource、revision 和 access mode。
- `ResourceAuthority` 必须由 Host Bridge binding/policy context 构造，绝不能接受 wire input 自报 `canRead/canWrite`。
- read-only handle 不能升级为 read-write；URL/stream/file-read handle 不能成为 writable commit content。
- bytes commit 的声明 digest 必须与 Host-local bytes 一致。
- Provider 返回类型错误、句柄碰撞、schema 失败或 shutdown race 时，已创建的数据面必须回收。
- disposer 失败不能阻止其他资源继续清理；最终以 `AggregateError` 显式报告。

## 生命周期

```text
register provider → bind resource → describe → materialize → resolve/write → commit/event
                                  └→ expire/revoke/owner close/Host shutdown → dispose
```

Host shutdown 顺序为 materializations → providers → transient commit receipts。Resource event 是可重放事实，不计入 lease 泄漏。

## 验证

```bash
cd middlewares/dsh/core/resource-host
pnpm check
```

测试覆盖 registry、ACL、opaque control plane、TTL/revoke、authority/consumer/revision/mode mismatch、commit/no-change/conflict/idempotency、event retention、create/shutdown race 和 disposer fault。

## Ontology

本包只发布 `resource.changed` 等事实；不 import Ontology 包，不创建对象/关系，不执行 Action 或影响传播。
