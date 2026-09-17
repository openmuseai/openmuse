# @muse/dsh-tool-resource-present

模型侧窄工具 `present_resource`。输入只允许当前 Agent session 中近期由受信 Consumer/Tool
记录过的 opaque `resourceRef`；拒绝任意 path、URL、engine ID、materialization handle 或
credential。请求和终态进入 durable session events，返回给模型的投影不包含 EngineSession、
Surface 或 Adapter 内部句柄。
