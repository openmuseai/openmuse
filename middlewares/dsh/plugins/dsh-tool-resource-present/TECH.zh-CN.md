# dsh-tool-resource-present 技术说明

## 模型合同

工具名：`present_resource`。输入仅为 opaque resourceRef、mode、placement、anchorHint。
输出仅为 requestRef、receiptRef、result、placement、effectiveMode 或安全错误字段。

模型永远看不到：path、URL bearer、Adapter/EngineSession/Surface 内部引用、数据面 handle、
credential。引擎选择属于 Host/Orchestrator。

## 来源校验

调用必须具有 Agent-owned Session，并且相同 session 的 durable
`muse/resource-discovered` 证据同时满足默认 30 分钟与 256 events 的窗口。没有证据、
跨 session ref、过期 ref 都在 Provider 调用前失败。

## 可重放性

公共 journal 写 request/terminal；Tool Runtime 在真实 Agent loop 中把返回投影写为
model-visible `tool/result`。测试同时验证 Session seed replay 的 derived messages 一致。
