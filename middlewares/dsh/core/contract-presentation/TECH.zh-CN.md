# Presentation v2 技术约束

- 请求表达资源、意图和 placement 偏好，不允许调用方直接指定 engine。
- `requestedMode` 是偏好；`effectiveMode` 是 policy、probe 与路由后的事实。
- fallback 必须产生成功 receipt，并记录最终 Adapter，不能伪装成原 Adapter 成功。
- 一个 root `requestRef` 只能有一个 terminal receipt；重复投递返回同一结果，不重复打开 Surface。
- Anchor hint 是可选 provider/value，不创建 Ontology Anchor 实例。
