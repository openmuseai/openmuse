// Backend-only lifecycle adapter. Never expose the lifecycle key to a tenant.
import { randomBytes } from 'node:crypto';

export function modelEnvironment({ brokerEndpoint, brokerToken, modelId, contextWindow, outputLimit }) {
  if (!brokerEndpoint || !/^[a-f0-9]{64}$/.test(brokerToken ?? '')
      || !/^[a-zA-Z0-9][a-zA-Z0-9_.-]{0,95}$/.test(modelId ?? '')
      || !Number.isSafeInteger(contextWindow) || !Number.isSafeInteger(outputLimit)
      || outputLimit < 1 || contextWindow <= outputLimit) throw Error('MANAGED_MODEL_CONFIG_INVALID');
  return {
    OPENMUSE_MODEL_BROKER: brokerEndpoint,
    OPENMUSE_MODEL_TOKEN: brokerToken,
    OPENMUSE_MODEL_ALIAS: modelId,
    OPENMUSE_MODEL_CONTEXT: String(contextWindow),
    OPENMUSE_MODEL_OUTPUT: String(outputLimit),
  };
}

export class OpenSandboxProvider {
  constructor({ endpoint, apiKey, image, allowedEgress, ingressOrigin, serverProxy = false, networkPolicyMode = 'sidecar', fetchImpl = fetch }) {
    this.endpoint = new URL(endpoint); this.apiKey = apiKey; this.image = image; this.fetch = fetchImpl;
    if (!['http:', 'https:'].includes(this.endpoint.protocol) || !apiKey || !/^(?:[\w./:-]+@)?sha256:[a-f0-9]{64}$/.test(image ?? '') || !Array.isArray(allowedEgress) || !allowedEgress.length) throw Error('PROVIDER_CONFIG_INVALID');
    this.allowedEgress = allowedEgress;
    this.ingressOrigin = ingressOrigin && new URL(ingressOrigin);
    if (typeof serverProxy !== 'boolean' || serverProxy && ingressOrigin) throw Error('PROVIDER_CONFIG_INVALID');
    this.serverProxy = serverProxy;
    if (!['sidecar', 'host-firewall'].includes(networkPolicyMode) || networkPolicyMode === 'host-firewall' && !serverProxy) throw Error('PROVIDER_CONFIG_INVALID');
    this.networkPolicyMode = networkPolicyMode;
  }
  async request(method, path, body) {
    const response = await this.fetch(new URL(path.replace(/^\//, ''), this.endpoint.href.replace(/\/?$/, '/')), { method, redirect: 'error', signal: AbortSignal.timeout(30000), headers: { 'OPEN-SANDBOX-API-KEY': this.apiKey, 'content-type': 'application/json' }, body: body === undefined ? undefined : JSON.stringify(body) });
    if (method === 'DELETE' && response.status === 404) return;
    if (!response.ok) throw Error(`PROVIDER_HTTP_${response.status}`);
    return response.status === 204 ? undefined : response.json();
  }
  async create({ leaseRef, capability, artifactSession, sharedEndpoint, brokerEndpoint, brokerToken, modelId, contextWindow, outputLimit, ttlSeconds = 900, memoryMiB = 512, experimentalLowMemory = false }) {
    if (!/^[a-f0-9]{64}$/.test(leaseRef) || !capability || !Number.isInteger(ttlSeconds) || ttlSeconds < 60 || ttlSeconds > 900 || ![192,256,512,768,1024].includes(memoryMiB) || (memoryMiB < 512 && !experimentalLowMemory)) throw Error('LEASE_CONFIG_INVALID');
    const accessToken = randomBytes(32).toString('hex');
    // Docker direct ingress does not support Kubernetes secureAccess. The backend
    // gateway is the only network caller and adds the per-lease agent bearer.
    // gVisor cannot run OpenSandbox's nftables sidecar. The explicit host mode
    // requires an independently verified dedicated bridge/firewall deployment;
    // it is never an automatic fallback when a sidecar request fails.
    // OpenSandbox metadata follows Kubernetes' 63-character label limit.
    // This diagnostic prefix is never used for authorization or lease lookup.
    const sandbox = await this.request('POST', '/sandboxes', { image: { uri: artifactSession?.image ?? this.image }, timeout: ttlSeconds, resourceLimits: { cpu: '1000m', memory: `${memoryMiB}Mi` }, entrypoint: ['node','/opt/openmuse/agent.mjs'], metadata: { 'openmuse.lease': leaseRef.slice(0, 63), 'openmuse.version': '1.0.4' }, env: { ...(artifactSession ? { OPENMUSE_WORKSPACE_ID: artifactSession.workspaceId } : {}), OPENMUSE_ENDPOINT: sharedEndpoint, OPENMUSE_CAPABILITY: capability, AGENT_ACCESS_TOKEN: accessToken, AGENT_TTL_MS: String(ttlSeconds * 1000), ...modelEnvironment({ brokerEndpoint, brokerToken, modelId, contextWindow, outputLimit }) }, ...(this.networkPolicyMode === 'sidecar' ? {networkPolicy: { defaultAction: 'deny', egress: this.allowedEgress.map(target => ({ action: 'allow', target })) }} : {}) });
    if (!sandbox?.id || !/^[\w-]{1,128}$/.test(sandbox.id)) throw Error('PROVIDER_INVALID_ID');
    try {
      const signed = this.serverProxy ? '?use_server_proxy=true' : this.ingressOrigin ? '?expires=' + (Math.floor(Date.now() / 1000) + ttlSeconds) : '';
      const endpoint = await this.request('GET', `/sandboxes/${sandbox.id}/endpoints/8080${signed}`);
      if (!endpoint.endpoint) throw Error('PROVIDER_ENDPOINT_MISSING');
      // secureAccess endpoint headers MUST be forwarded by the trusted gateway.
      const route = (this.ingressOrigin || this.serverProxy) && !endpoint.endpoint.includes('://')
        ? `${this.ingressOrigin?.protocol ?? this.endpoint.protocol}//${endpoint.endpoint}`
        : endpoint.endpoint;
      // Server proxy is backend-only. Its control credential never reaches the
      // tenant or the sandbox; the per-agent bearer is still required there.
      return { sandboxId: sandbox.id, endpoint: route, headers: { ...(this.serverProxy ? { 'OPEN-SANDBOX-API-KEY': this.apiKey, 'X-OpenMuse-Agent-Token': accessToken } : {}), ...endpoint.headers, authorization: `Bearer ${accessToken}` }, expiresAt: sandbox.expiresAt };
    } catch (error) { await this.delete(sandbox.id).catch(() => {}); throw error; }
  }
  async delete(id) {
    if (!/^[\w-]{1,128}$/.test(id)) throw Error('PROVIDER_INVALID_ID');
    // Closing the agent's long-lived proxy stream can race a reused HTTP
    // connection. DELETE is idempotent, including an already-removed 404;
    // retry only transport failures and transient server errors, never create.
    for (let attempt = 0; ; attempt++) {
      try { return await this.request('DELETE', `/sandboxes/${id}`); }
      catch (error) {
        const transient = error instanceof TypeError || ['TimeoutError', 'AbortError'].includes(error.name) ||
          /^PROVIDER_HTTP_50[0234]$/.test(error.message);
        if (!transient || attempt >= 2) throw error;
        await new Promise(resolve => setTimeout(resolve, 100 * (attempt + 1)));
      }
    }
  }
}

// Owns the delegated capability and provider allocation as a single lifecycle.
export class LeaseCoordinator {
  constructor({ provider, sharedEndpoint, tenantToken, managedSelection }) { Object.assign(this, { provider, sharedEndpoint, tenantToken, managedSelection }); this.leases = new Map(); }
  async shared(path, body) {
    const response = await fetch(new URL(path, this.sharedEndpoint), { method: 'POST', redirect: 'error', signal: AbortSignal.timeout(10000), headers: { authorization: `Bearer ${this.tenantToken}`, 'content-type': 'application/json' }, body: JSON.stringify(body) });
    if (!response.ok) throw Error(`SHARED_HTTP_${response.status}`); return response.json();
  }
  async create(workspaceId, ttlSeconds = 900) {
    const lease = await this.shared('/v1/leases', { workspaceId, ttlMs: ttlSeconds * 1000 });
    try {
      const allocation = await this.provider.create({ leaseRef: lease.leaseRef, capability: lease.capability, sharedEndpoint: this.sharedEndpoint, ...this.managedSelection, ttlSeconds });
      const timer = setTimeout(() => this.release(lease.leaseRef).catch(() => {}), ttlSeconds * 1000); timer.unref();
      this.leases.set(lease.leaseRef, { ...allocation, timer });
      return { leaseRef: lease.leaseRef, expiresAtMs: lease.expiresAtMs, ...allocation };
    } catch (error) { await this.shared(`/v1/leases/${lease.leaseRef}/release`, {}).catch(() => {}); throw error; }
  }
  async release(leaseRef) {
    const allocation = this.leases.get(leaseRef);
    // Revoke before deleting: a failed provider deletion must not retain authority.
    await this.shared(`/v1/leases/${leaseRef}/release`, {});
    if (allocation) { clearTimeout(allocation.timer); await this.provider.delete(allocation.sandboxId); this.leases.delete(leaseRef); }
  }
  async close() { const result = await Promise.allSettled([...this.leases.keys()].map(id => this.release(id))); if (result.some(r => r.status === 'rejected')) throw Error('CLEANUP_INCOMPLETE_RETRY_REQUIRED'); }
}
