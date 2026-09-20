# @muse/dsh-resource-presentation

F0.3 的格式无关 DSH Service Definition。它定义 `request/status/cancel`、统一的
Host wire operation schema，以及 UI/Agent 共用的 durable presentation journal。

三类 Muse journal event 都以 `ignorable: true` 写入：它们不会产生模型消息，也不会改变
DSH request fold；缺少 Muse 插件的 DSH 仍可加载 Session，Muse 恢复能力则安全降级为不可用。

本包不解析扩展名、不选择引擎、不解引用路径，也不实现 Ontology Runtime。

`status`/`cancel` 的 operation schema 以 `schemas/v2-ops/*.json` 为单一事实来源，
`src/wire.ts` 直接加载这些文件；`fixtures/v2-ops/schema-digests.json` 固定六个
schema digest，Rust Host provider 用同一份 fixture 校验其描述符。
