# dsh-resource-presentation 技术说明

## 职责

本包是 F0.3 的 Service Definition，不是路由器。它定义：

- `OpenResourceService.request/status/cancel`；
- Presentation capability 的 operation ID 与 schema digest；
- `muse/resource-discovered`、`muse/presentation-requested`、`muse/presentation-terminal` 会话事件；
- UI/Agent 共用的 `requestPresentation()` journaled 执行函数；
- `replayPresentationState()` 无副作用恢复投影。

三类 Muse 事件属于非 Surface 的信息型记录，通过 DSH `Session.append(...,
{ ignorable: true })` 写入。完整 Muse 组合会重放它们；不含 Muse 插件的读取器可以忽略它们，
且不会改变模型历史、请求头或请求上下文的重建。

## 不变量

1. request event 先于 Host side effect，terminal event 后于结果。
2. Provider 异常转换为安全、可重放的 failed receipt。
3. 同一 requestRef 的不同终态由 `PresentationReceiptLedger` 拒绝。
4. resource discovery 必须同时满足时间和 event distance 两个 recent 条件。
5. 本包不解析文件、不选择 Adapter、不保存 locator。

## 已发布的 operation schema（单一事实来源）

`schemas/v2-ops/` 是 `status`/`cancel` 三个文档的唯一来源，`src/wire.ts` 通过
`import ... with { type: "json" }` 直接加载它们，不再内联在 TypeScript 中：

| 文件 | 用途 |
| --- | --- |
| `presentation-operation-status-input.schema.json` | `status` 与 `cancel` 共用的输入（`requestRef`） |
| `presentation-operation-status-output.schema.json` | `status` 输出（`state` + 终态 `receipt`） |
| `presentation-operation-cancel-output.schema.json` | `cancel` 输出（`disposition` + 可选 `receipt`） |

内嵌的 `receipt` 子 schema 保留自己的 `$id`，因此 `#/$defs/...` 在自身资源内解析，
不需要外部 retriever。`request`/`receipt` 仍由 `@muse/contract-presentation` 提供。

`fixtures/v2-ops/schema-digests.json` 固定全部六个 digest；Rust 侧
`muse-presentation-contract` 通过 `include_str!` 引用同一文件，Host provider 的描述符测试
断言声明的 digest 与之一致。抽取 JSON 未改变任何 digest（见 `tests/wire.test.ts`）。

## Ontology 预埋

`ReservedPresentationExtensionPoint` 仅是类型级 namespace/payload 形状；没有 Cordis
Service、Consumer、存储、关系推导或 workflow。未来实现必须作为独立 Consumer 订阅事实事件。
