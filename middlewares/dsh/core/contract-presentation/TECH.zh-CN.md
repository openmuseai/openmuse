# Presentation v2 技术约束

- 请求表达资源、意图和 placement 偏好，不允许调用方直接指定 engine。
- `requestedMode` 是偏好；`effectiveMode` 是 policy、probe 与路由后的事实。
- fallback 必须产生成功 receipt，并记录最终 Adapter，不能伪装成原 Adapter 成功。
- 一个 root `requestRef` 只能有一个 terminal receipt；重复投递返回同一结果，不重复打开 Surface。
- Anchor hint 是可选 provider/value，不创建 Ontology Anchor 实例。

## Rust 投影（Host 侧）

`rust/` 是同一值合同的 Rust 投影，供 AppFlowy `flowy-core` 的 Host Provider 使用：

- `PresentationRequestV2` / `PresentationReceiptV2`：类型化读写；
- `PresentationSchemaKind::{Request, RouteDecision, Receipt}` 与 `schema_digest()`：`request`/`receipt` 文档及其 digest；
- `PresentationOperationSchema::{StatusInput, StatusOutput, CancelOutput}`：`status`/`cancel` 的 operation 文档，
  通过 `include_str!` 引用 `@muse/dsh-resource-presentation` 已发布的
  `schemas/v2-ops/*.json`，因此两端 digest 必然一致；`status` 与 `cancel` 共用同一份输入文档；
- `validate()` / `validate_operation()`：用 jsonschema 校验值；内嵌 receipt 子 schema 自带 `$id`，
  `#/$defs/...` 在自身资源内解析，无需外部 retriever；
- `OPERATION_DIGEST_FIXTURE`：与 Rust 测试共享的六个 digest 固定值（`fixtures/v2-ops/schema-digests.json`）。
