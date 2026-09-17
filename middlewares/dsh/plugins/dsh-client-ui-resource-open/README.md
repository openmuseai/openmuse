# @muse/dsh-client-ui-resource-open

Deliverable、inline mention 与 card 的统一 UI Consumer。三个入口只产生格式无关
Presentation intent，随后调用同一个 durable request 函数；本包不读取扩展名、MIME
后缀映射或 engine ID。`recover()` 只折叠 session log，不重复打开副作用。
