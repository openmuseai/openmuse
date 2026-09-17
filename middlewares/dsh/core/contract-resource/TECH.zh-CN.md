# Resource v1 技术约束

- `resourceRef` 与 `revision` 都是 Host 签发的 opaque identifier；协议不解释其内部编码。
- revision 只要求非空安全标识，不强制 sha256，兼容数据库版本、ETag 和内容摘要。
- materialization 是短期、限定 consumer 的能力句柄；真实 path/URL 仅在 Host-local 数据面解析。
- commit 使用 expected revision 与 idempotency key，冲突不得覆盖真源。
- schema `additionalProperties: false` 用于阻止跨边界偷偷加入路径、token 或 vendor 字段。
- Ontology 相关扩展在本阶段只是 JSON 元数据，无 Runtime、对象实例或影响传播。
