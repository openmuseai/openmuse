# 远程 Agent 分地区部署

浏览器或 Mobile 登录其已配置的 GoTrue 地区，使用云 Workspace 的 Owner 或 Member 权限访问网关。每个账号最多一个活跃租约。网关签发只覆盖该账号、该 Workspace 的共享能力凭据。Agent 只获得该租约有效期内的模型代理凭据。首次发送需确认接收方，消息和工具结果可能送往该接收方。租约目录临时保存 Bash 产物，现有 AppFlowy 文件不自动挂载或导入。

## 准备与激活

1. 双租户最低预留由两份 512 MiB 租约、256 MiB 共享服务、384 MiB 生命周期与网络代理以及 640 MiB 主机余量组成。执行 `sh deploy/preflight.sh` 验证现有主机余量和 runsc。8 GiB 总内存节点也要测实际可用量。预留至少 8 GiB 当前磁盘空闲用于镜像和回滚。
2. 按 1.0.4 固定方案启动 OpenSandbox 生命周期服务、ingress 与 egress，Docker runtime 明确配置 runsc。生命周期与签名 ingress 只能从网关访问。镜像用 Linux amd64 OCI digest，验证 `docker inspect --format '{{.HostConfig.Runtime}}'` 为 runsc，显式禁止未列出的网络与宿主服务。生产前验证沙箱进程无宿主机权限及 Docker Socket、横向访问被拒绝，模型和共享入口各自的端口可达。
3. 私有部署共享服务，生成独立的 `adminToken` 和 `leaseIssuerToken`。共享服务配置 `leaseIssuerToken`、`workerConcurrency: 1`、`queueLimit: 16`；远程租约专用实例可用 `tenants: []`。数据目录限制权限。共享服务和模型代理通过沙箱专用地址发布，限制对内网、元数据及其余宿主服务的访问。
4. 复制 `gateway.example.json` 为 `/etc/openmuse-remote-agent/gateway.json`，换入已审核的地址、OCI digest、模型、密钥、试点账号 UUID。密钥只从机密文件读取。以 Node.js 22+ 非特权服务身份运行 `node gateway.mjs /etc/openmuse-remote-agent/gateway.json`，先走 loopback。模型接收方文案须与实际接收方一致。
5. 在国内 TLS Cloud ingress 和目标 Web ingress 添加 `nginx.location.conf`，先验证配置再平滑重载。重新用两组试点账号测试 Workspace、并发隔离、SSE、退出回收和模型请求，再构建 Web / Mobile 的 `--dart-define=OPENMUSE_REMOTE_AGENT=true` 候选。默认关闭入口。
6. 回滚时先撤回 ingress 路由、结束租约，再停网关。OpenSandbox 租约也有独立 TTL。恢复此前已审核的 ingress 配置和客户端入口开关。

`gateway.example.json` 中 192.0.2.10 为说明地址。国内现网 staging 只安装候选代码和文档，未达到预检时仍保持入口关闭。

## OpenSandbox 1.3 与 gVisor 网络

OpenSandbox 1.3 的 nftables egress sidecar 不兼容 gVisor；携带 `networkPolicy` 的创建请求会被拒绝。不得遇错后改用 runc 或自动删除策略重试。已有支持 sidecar 的部署继续使用默认 `networkPolicyMode: "sidecar"`；本次国外试点采用明确配置的 `host-firewall` 模式。

在宿主机以 root 执行 `python3 deploy/configure-host-network.py`，建立专用 `openmuse-agent104` bridge（172.30.104.0/24），禁止 IPv6 与容器互访。来源为该网段的 INPUT 仅允许已建立连接以及网关 172.30.104.1 的模型代理 18752、共享 Office 18753；DOCKER-USER 拒绝其余转发。脚本检查 bridge netfilter、网段冲突及现有规则，保留其他业务链，配置不符时失败。OpenSandbox 的 `docker.network_mode` 必须指定此网络，OCI runtime 必须为 `runsc`。激活前分别验证允许的入口及宿主 SSH、元数据、外网和同网段其他容器访问失败；仅有 JSON 配置不能证明隔离生效。

网关 provider 设置 `serverProxy: true`、`networkPolicyMode: "host-firewall"`，删除 `ingressOrigin`，并将 `endpointOrigins` 设为私有生命周期地址（例如 `http://127.0.0.1:18754`）。代理端点仅供后端使用；控制密钥留在网关。该代理会删除 Authorization，因此网关通过独立内部 `X-OpenMuse-Agent-Token` 头传递单租约 Agent 凭据；直连仍支持 Agent bearer。内部 Agent 的认证失败映射为502，不触发 Cloud 账号重新登录。配置 `proxy.resolve_internal: true`，避免开放沙箱端口。模型代理与共享 Office 绑定到 bridge 网关地址，生命周期 API 仅监听 loopback。

镜像可使用 registry@sha256 digest，或已在该节点验证且固定的完整 `sha256:<64 hex>` Docker image ID；不接受 tag。非 root 服务必须拥有自己的系统用户、可搜索的代码父目录及只读源码权限；共享数据和任务库目录各自仅允许所属用户读写，配置中的密钥保持 0400。服务启动后检查实际身份、健康、runtime、挂载、资源限制与网络行为，再开放试点账号。

完整冷启动包括 OpenSandbox bootstrap、Node 与 DSH 初始化。本次2核节点曾实测约34秒才就绪；初始化最多60秒、网关健康等待65秒、客户端创建租约90秒、反向代理读取100秒。其余 RPC 仍15秒、普通客户端 HTTP 仍40秒。这些值是失败上限，不是延迟目标。闲置90秒从一轮完成开始计时，TTL最多900秒，退出立即撤销。性能报告须分别记录容器采样、宿主隔离运行时开销和限额，不能把 Docker stats 样本当作最低内存保证。

Linux 小内存试点配置 `hostMemoryReserveMiB: 256`。创建租约前读取宿主 `/proc/meminfo` 的 MemAvailable，再为每个活跃/正在创建的租约保守预留完整512MiB上限；不足返回429，读取失败拒绝分配。该检查不能代替独立节点、内核限额和持续监控。国外原Desktop恢复后曾仅余约206MiB，实际双租户验证是在用户批准的Desktop暂停窗口完成；服务恢复时应先确认当前容量，不能外推为共存并发可用。

## Cloud 任务持久化

网关新增同一鉴权前缀下的任务列表、创建、历史和 DOCX 预览接口。生产环境显式配置 `taskDatabase` 为服务专属持久卷中的 SQLite 文件并限制文件权限；未配置时仅使用内存，不保证重启恢复。Node.js 最低版本为 22.22.2（使用 `node:sqlite`）。网关目前为单写进程，不支持多个副本共享 SQLite；横向扩容前需迁移任务存储。每个账号最多 100 个任务、每个任务最多 2048 条事件，达到上限会拒绝继续写入；历史删除与保留策略仍需在正式开放前配置。

任务历史按账号及当前 Workspace 成员资格检查。浏览器刷新后可恢复仍活跃的任务租约，过期后仅保留历史；重新发送重新确认接收方并启动临时 runtime。临时 Bash 文件在回收后删除，Office 产物保存在共享资源服务。任务历史包含用户正文与工具输出，备份、清理和访问控制应与文档数据一致。回滚网关前保留数据库备份；新表不修改原有业务库。

## 模型接口

默认使用 DeepSeek Anthropic Messages。OpenCode Go 可设为 `modelProtocol: "opencode-go"`，将 `modelOrigin` 设为 `https://opencode.ai/zen/go/v1`，`modelId` 和 `modelRecipient` 使用经过验证的模型与接收方名称。网关通过 OpenAI Chat Completions 转发，使用独立的随机会话标识，并把真实模型密钥保留在服务端。隔离运行时中的 DSH 只使用租约模型代理。
