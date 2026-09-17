# @muse/dsh-resource-presentation-host

F0.3 Host Bridge Provider。它以 DSH session/workspace/actor 坐标请求 Host binding，
但绝不接收或构造 `canRead/canWrite` 权限；最终权限始终由 Host authenticated
binding 与 policy 判定。Provider 不解析格式，也不选择具体引擎。
