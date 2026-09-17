# dsh-client-ui-resource-open 技术说明

## UI 入口

`openDeliverable`、`openMention`、`openCard` 只区分 cause kind，其余字段经同一个
`open()` 和公共 `requestPresentation()` 发送。输入只有 resourceRef、intent、anchor、
placement 与 DSH scope；不接受 path、扩展名、engineId 或 materialization handle。

## 重放

每次调用在 Session 写入 request/terminal 两个 log-only event。`recover()` 只折叠
durable log，不调用 Provider，因此 reload 不会重复打开或聚焦副作用。

## 端侧范围

本包是 DSH/desktop-web 共用 intent adapter；真实 Flutter Desktop Surface 绑定属于
F0.4，Web/Mobile placement 限制属于 F0.5。
