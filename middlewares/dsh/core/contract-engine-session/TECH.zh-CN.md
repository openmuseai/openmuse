# EngineSession v1 技术约束

- Manifest 描述静态能力；当前机器是否可用必须由有 TTL、可取消、无副作用的 probe 判断。
- Open request 只携带 materialization handle，不携带 path、URL、bytes 或 PTY 帧。
- generation 防止 plugin reload/重开后的 late event 复活旧 Surface。
- read-only session 禁止进入 `dirty`、`committing`、`conflict`。
- `closed` 与 `forced-terminated` 是终态；资源由 owner/disposer 逆序释放。
- `details.ontologyProjectionEligible` 只是可选事实标签，本阶段无 Ontology Runtime consumer。
