import http from 'node:http';
import { createHash, randomBytes } from 'node:crypto';
import { once } from 'node:events';
import { readFile } from 'node:fs/promises';
import { createInterface } from 'node:readline';
import { Readable } from 'node:stream';
import { pipeline } from 'node:stream/promises';
import { pathToFileURL } from 'node:url';
import { TaskStore } from './task-store.mjs';
import { projectAgentFrame, artifactRefs } from './task-events.mjs';
import { OpenSandboxProvider } from './provider.mjs';

const prefix = '/api/openmuse/remote-agent/v1';
const uuid = /^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i;
const ref = /^[0-9a-f]{64}$/;
const writeRoles = new Set(['Owner', 'Member', 1, 2]);
const bearer = /^Bearer ([\w.-]{16,4096})$/;
const jsonHeaders = { 'content-type': 'application/json', 'cache-control': 'no-store' };

class HttpError extends Error {
  constructor(status, code) { super(code); this.status = status; }
}
function send(res, status, body) {
  res.writeHead(status, jsonHeaders);
  res.end(JSON.stringify(body));
}
async function body(req, limit) {
  const chunks = [];
  let bytes = 0;
  for await (const chunk of req.iterator({ destroyOnReturn: false })) {
    bytes += chunk.length;
    if (bytes > limit) {
      req.resume();
      throw new HttpError(413, 'INPUT_TOO_LARGE');
    }
    chunks.push(chunk);
  }
  try { return JSON.parse(Buffer.concat(chunks)); }
  catch { throw new HttpError(400, 'INVALID_INPUT'); }
}
function auth(req) {
  const token = bearer.exec(req.headers.authorization ?? '')?.[1];
  if (!token) throw new HttpError(401, 'UNAUTHENTICATED');
  return token;
}
function forward(url, options, timeout = 8000) {
  return fetch(url, { redirect: 'error', signal: AbortSignal.timeout(timeout), ...options });
}
function target(base, path) { return new URL(base.replace(/\/$/, '') + path); }

async function hostAvailableMiB() {
  const value = /^MemAvailable:\s+(\d+)\s+kB$/m.exec(await readFile('/proc/meminfo', 'utf8'));
  if (!value) throw Error('HOST_MEMORY_UNAVAILABLE');
  return Number(value[1]) / 1024;
}

export function createGateway(config, provider = new OpenSandboxProvider(config.provider), availableMemory = hostAvailableMiB) {
  const { cloudOrigin, sharedOrigin, issuerToken, brokerOrigin, modelOrigin, modelKey, modelProtocol,
    endpointOrigins = [], allowedOrigins = [], allowedSubjects, modelRecipient,
    maxLeases = 2, ttlSeconds = 900 } = config;
  for (const value of [cloudOrigin, sharedOrigin, brokerOrigin, modelOrigin, ...endpointOrigins, ...allowedOrigins]) {
    const url = new URL(value);
    if (!['http:', 'https:'].includes(url.protocol) || url.username || url.password || url.hash || url.search) throw Error('GATEWAY_URL_INVALID');
  }
  const opencodeGo = modelProtocol === 'opencode-go';
  const goOrigin = 'https://opencode.ai/zen/go/v1';
  if (modelProtocol !== undefined && (!opencodeGo || modelOrigin !== goOrigin || !config.modelId)) {
    throw Error('GATEWAY_MODEL_PROTOCOL_INVALID');
  }
  if (typeof modelRecipient !== 'string' || !modelRecipient.trim() || modelRecipient.length > 100 ||
      !modelKey || issuerToken?.length < 32 || !issuerToken || !endpointOrigins.length ||
      (config.modelId && !/^[a-z0-9][a-z0-9.-]{0,63}$/.test(config.modelId)) ||
      !Number.isInteger(maxLeases) || maxLeases < 1 || maxLeases > 8 ||
      !Number.isInteger(ttlSeconds) || ttlSeconds < 60 || ttlSeconds > 900 ||
      (config.hostMemoryReserveMiB !== undefined && (!Number.isInteger(config.hostMemoryReserveMiB) ||
        config.hostMemoryReserveMiB < 64 || config.hostMemoryReserveMiB > 16384)) ||
      (allowedSubjects && !allowedSubjects.every(id => uuid.test(id)))) throw Error('GATEWAY_CONFIG_INVALID');

  const tasks = new TaskStore(config.taskDatabase);
  const leases = new Map();
  const allocating = new Set();
  const modelLeases = new Map();
  let artifactDownloads = 0;

  async function account(req) {
    const headers = { authorization: 'Bearer ' + auth(req) };
    const userResponse = await forward(target(cloudOrigin, '/gotrue/user'), { headers });
    if ([401, 403].includes(userResponse.status)) throw new HttpError(401, 'UNAUTHENTICATED');
    if (!userResponse.ok) throw new HttpError(502, 'ACCOUNT_UNAVAILABLE');
    const { id } = await userResponse.json();
    if (!uuid.test(id)) throw new HttpError(502, 'ACCOUNT_INVALID');
    const subject = id.toLowerCase();
    if (allowedSubjects && !allowedSubjects.includes(subject)) throw new HttpError(403, 'PILOT_ACCESS_REQUIRED');
    const response = await forward(target(cloudOrigin, '/api/workspace?include_role=true'), { headers });
    if (response.status === 401) throw new HttpError(401, 'UNAUTHENTICATED');
    if (!response.ok) throw new HttpError(502, 'WORKSPACE_UNAVAILABLE');
    const envelope = await response.json();
    if (envelope.code !== 0 || !Array.isArray(envelope.data)) throw new HttpError(502, 'WORKSPACE_UNAVAILABLE');
    const workspaces = envelope.data.filter(item => uuid.test(item?.workspace_id) && writeRoles.has(item.role) &&
      typeof item.workspace_name === 'string').map(item => ({ id: item.workspace_id.toLowerCase(), title: item.workspace_name }));
    return { subject, workspaces };
  }

  async function shared(path, input, release = false) {
    const response = await forward(target(sharedOrigin, path), {
      method: 'POST', headers: { authorization: 'Bearer ' + issuerToken, ...jsonHeaders },
      body: JSON.stringify(input),
    });
    if (release && response.status === 404) return;
    if (!response.ok) throw new HttpError(502, 'SHARED_RUNTIME_UNAVAILABLE');
    return response.json();
  }

  function agentUrl(endpoint, path) {
    const url = target(endpoint, path);
    if (!endpointOrigins.some(origin => {
      const allowed = new URL(origin);
      return allowed.protocol === url.protocol && allowed.hostname === url.hostname &&
        (allowed.port ? allowed.port === url.port : !url.port);
    }) || url.username || url.password) throw Error('AGENT_ENDPOINT_INVALID');
    return url;
  }

  function release(lease) {
    if (lease.cleanup) return lease.cleanup;
    lease.closed = true;
    // Cancellation/expiry closes the durable task too. Other devices and the
    // native conversation must not retain an unfinished turn after the runtime
    // has been released. The collector may already have recorded this frame.
    lease.streams.abort();
    modelLeases.delete(lease.modelToken);
    lease.cleanup = Promise.allSettled([
      shared('/internal/v1/leases/' + lease.ref + '/release', {}, true),
      provider.delete(lease.allocation.sandboxId),
      Promise.resolve().then(() => {
        if (lease.taskId && tasks.events(lease.taskId).at(-1)?.method !== 'lease.closed') {
          tasks.append(lease.taskId, { method: 'lease.closed' });
        }
      }),
    ]).then(results => {
      if (results.some(result => result.status === 'rejected')) {
        process.stderr.write(JSON.stringify({ event: 'lease.cleanup.pending',
          failedComponents: results.flatMap((result, index) => result.status === 'rejected' ? [['shared-revocation', 'sandbox-removal', 'task-journal'][index]] : []) }) + '\n');
        lease.cleanup = undefined;
        throw new HttpError(502, 'LEASE_CLEANUP_PENDING');
      }
      leases.delete(lease.ref);
    });
    return lease.cleanup;
  }

  async function start(identity, input) {
    if (!input || Object.keys(input).some(key => !['workspaceId', 'recipient', 'taskId'].includes(key)) ||
        !uuid.test(input.workspaceId) || input.recipient !== modelRecipient) throw new HttpError(400, 'INVALID_CONSENT_OR_WORKSPACE');
    const workspaceId = input.workspaceId.toLowerCase();
    const task = input.taskId && tasks.get(input.taskId, identity.subject);
    if (input.taskId && (!task || task.workspaceId !== workspaceId)) throw new HttpError(404, 'TASK_NOT_FOUND');
    if (!identity.workspaces.some(workspace => workspace.id === workspaceId)) throw new HttpError(404, 'WORKSPACE_NOT_FOUND');
    for (const lease of leases.values()) {
      if (lease.subject !== identity.subject) continue;
      if (!lease.closed && lease.expiresAtMs > Date.now() && lease.workspaceId === workspaceId && lease.taskId === input.taskId) return lease;
      if (!lease.closed && lease.expiresAtMs > Date.now()) throw new HttpError(409, 'ACCOUNT_LEASE_LIMIT');
    }
    if (allocating.has(identity.subject)) throw new HttpError(409, 'AGENT_STARTING');
    if (allocating.size + leases.size >= maxLeases) throw new HttpError(429, 'CAPACITY_EXCEEDED');
    allocating.add(identity.subject);
    let delegated, allocation;
    const modelToken = randomBytes(32).toString('hex');
    const lifetime = new AbortController();
    try {
      if (config.hostMemoryReserveMiB !== undefined) {
        let available;
        try { available = await availableMemory(); } catch { throw new HttpError(503, 'CAPACITY_CHECK_UNAVAILABLE'); }
        if (!Number.isFinite(available) || available < 0) throw new HttpError(503, 'CAPACITY_CHECK_UNAVAILABLE');
        // Reserve each active/in-flight lease's full 512 MiB limit, not its
        // small idle RSS. Count in-flight starts after the asynchronous sample.
        if (available < config.hostMemoryReserveMiB + 512 * (leases.size + allocating.size)) {
          throw new HttpError(429, 'CAPACITY_EXCEEDED');
        }
      }
      const tenantId = createHash('sha256').update('openmuse-agent:' + identity.subject).digest('hex');
      delegated = await shared('/internal/v1/leases', { tenantId, workspaceId, ttlMs: ttlSeconds * 1000 });
      if (!ref.test(delegated.leaseRef) || !ref.test(delegated.capability) || !Number.isSafeInteger(delegated.expiresAtMs)) throw Error('INVALID_DELEGATION');
      modelLeases.set(modelToken, { expiresAtMs: delegated.expiresAtMs, lifetime, requests: 0,
        active: false, session: randomBytes(16).toString('hex') });
      allocation = await provider.create({
        leaseRef: delegated.leaseRef, capability: delegated.capability,
        sharedEndpoint: config.agentSharedOrigin ?? sharedOrigin, modelEndpoint: brokerOrigin,
        modelKey: modelToken, modelId: config.modelId, modelProtocol, ttlSeconds,
      });
      const deadline = Math.min(delegated.expiresAtMs, Date.now() + 65000);
      const url = agentUrl(allocation.endpoint, '/health');
      let ready = false;
      while (!ready && Date.now() < deadline) {
        ready = await forward(url, { headers: allocation.headers }, 1500)
          .then(response => response.ok).catch(() => false);
        if (!ready) await new Promise(resolve => setTimeout(resolve, 250));
      }
      if (!ready) throw new HttpError(503, 'AGENT_START_TIMEOUT');
      const lease = { ref: delegated.leaseRef, workspaceId, expiresAtMs: delegated.expiresAtMs,
        subject: identity.subject, modelToken, allocation, streams: lifetime,
        capability: delegated.capability, taskId: input.taskId, collectorCursor: 0 };
      leases.set(lease.ref, lease);
      if (lease.taskId) lease.collector = collectTask(lease);
      return lease;
    } catch (error) {
      lifetime.abort();
      modelLeases.delete(modelToken);
      if (allocation) {
        const orphan = { ref: delegated.leaseRef, workspaceId, expiresAtMs: delegated.expiresAtMs,
          subject: identity.subject, modelToken, allocation, streams: new AbortController() };
        leases.set(orphan.ref, orphan);
        await release(orphan).catch(() => {});
      } else if (ref.test(delegated?.leaseRef)) {
        await shared('/internal/v1/leases/' + delegated.leaseRef + '/release', {}, true).catch(() => {});
      }
      throw error;
    } finally {
      allocating.delete(identity.subject);
    }
  }

  async function collectTask(lease) {
    let retries = 0;
    while (!lease.closed && retries < 4) {
      try {
        const response = await forward(agentUrl(lease.allocation.endpoint, '/v1/events?after=' + lease.collectorCursor), {
          headers: lease.allocation.headers, signal: lease.streams.signal,
        });
        if (!response.ok || !response.body) throw Error('AGENT_EVENTS_UNAVAILABLE');
        for await (const line of Readable.fromWeb(response.body).setEncoding('utf8').compose(async function* (chunks) {
          let partial = '';
          for await (const chunk of chunks) {
            partial += chunk;
            if (partial.length > 2 * 1024 * 1024) throw Error('EVENT_TOO_LARGE');
            const parts = partial.split('\n'); partial = parts.pop();
            for (const value of parts) yield value;
          }
        })) {
          if (!line.startsWith('data: ')) continue;
          const frame = JSON.parse(line.slice(6));
          if (frame.seq <= lease.collectorCursor) continue;
          lease.collectorCursor = frame.seq;
          const event = projectAgentFrame(frame);
          if (event) {
            if (event.params?.text) for (const secret of [lease.capability, lease.modelToken]) event.params.text = event.params.text.replaceAll(secret, '[redacted]');
            tasks.append(lease.taskId, event);
            if (event.method === 'lease.closed') {
              await release(lease).catch(() => {});
              return;
            }
            if (event.method === 'tool.result') for (const resourceRef of artifactRefs(event.params.text)) {
              const verified = await fetch(target(sharedOrigin, '/v1/resources/' + resourceRef), {
                headers: { authorization: 'Bearer ' + lease.capability }, signal: AbortSignal.timeout(5000), redirect: 'error',
              });
              if (verified.ok) {
                const { resource } = await verified.json();
                if (resource?.workspaceId === lease.workspaceId) tasks.append(lease.taskId, { method: 'artifact.ready', params: { resourceRef, mediaType: resource.mediaType } });
              } else await verified.body?.cancel();
            }
          }
          retries = 0;
        }
      } catch {
        if (lease.closed || lease.streams.signal.aborted) return;
        retries++;
        await new Promise(resolve => setTimeout(resolve, 300 * retries));
      }
    }
    if (!lease.closed) tasks.append(lease.taskId, { method: 'turn.failed' });
  }

  function requireTask(id, identity) {
    const task = tasks.get(id, identity.subject);
    if (!task || !identity.workspaces.some(workspace => workspace.id === task.workspaceId)) throw new HttpError(404, 'TASK_NOT_FOUND');
    return task;
  }

  function activeTaskLease(taskId, subject) {
    return [...leases.values()].find(lease => lease.taskId === taskId && lease.subject === subject &&
      !lease.closed && lease.expiresAtMs > Date.now());
  }

  async function downloadArtifact(identity, task, resourceRef, res) {
    // Bound the extra base64/decoded buffers independently of resident agents.
    if (artifactDownloads >= 2) throw new HttpError(429, 'ARTIFACT_DOWNLOAD_LIMIT');
    artifactDownloads++;
    let capability;
    try {
      const tenantId = createHash('sha256').update('openmuse-agent:' + identity.subject).digest('hex');
      capability = await shared('/internal/v1/leases', { tenantId, workspaceId: task.workspaceId, ttlMs: 30000 });
      const response = await forward(target(sharedOrigin, '/v1/resources/' + resourceRef), {
        headers: { authorization: 'Bearer ' + capability.capability },
      });
      if (response.status === 404) { await response.body?.cancel(); throw new HttpError(404, 'RESOURCE_NOT_FOUND'); }
      if (!response.ok || !response.body) { await response.body?.cancel(); throw new HttpError(502, 'ARTIFACT_UNAVAILABLE'); }
      const chunks = [];
      let size = 0;
      for await (const chunk of response.body) {
        size += chunk.length;
        if (size > 12 * 1024 * 1024) throw new HttpError(502, 'ARTIFACT_INVALID');
        chunks.push(chunk);
      }
      const { resource, contentBase64 } = JSON.parse(Buffer.concat(chunks).toString('utf8'));
      if (resource?.resourceRef !== resourceRef || resource.tenantId !== tenantId || resource.workspaceId !== task.workspaceId ||
          !ref.test(resource.revision ?? '') || !Number.isSafeInteger(resource.size) || resource.size < 0 || resource.size > 8 * 1024 * 1024 ||
          typeof contentBase64 !== 'string' || contentBase64.length !== 4 * Math.ceil(resource.size / 3)) {
        throw new HttpError(502, 'ARTIFACT_INVALID');
      }
      const bytes = Buffer.from(contentBase64, 'base64');
      if (bytes.length !== resource.size || bytes.toString('base64') !== contentBase64 ||
          createHash('sha256').update(bytes).digest('hex') !== resource.revision) {
        throw new HttpError(502, 'ARTIFACT_INVALID');
      }
      const docx = resource.mediaType === 'application/vnd.openxmlformats-officedocument.wordprocessingml.document';
      res.writeHead(200, {
        'content-type': docx ? resource.mediaType : 'application/octet-stream',
        'content-disposition': `attachment; filename="OpenMuse-${resourceRef.slice(0, 12)}.${docx ? 'docx' : 'bin'}"`,
        'content-length': bytes.length, 'cache-control': 'no-store', 'x-content-type-options': 'nosniff',
        etag: '"' + resource.revision + '"',
      });
      res.end(bytes);
    } finally {
      try {
        if (capability) await shared('/internal/v1/leases/' + capability.leaseRef + '/release', {}, true);
      } finally { artifactDownloads--; }
    }
  }

  const originAllowlist = new Set(allowedOrigins);
  async function handle(req, res) {
    const { pathname, searchParams } = new URL(req.url, 'http://localhost');
    if (req.method === 'GET' && pathname === '/health') return send(res, 200, { service: 'openmuse-remote-agent', version: '1.0.4' });
    if (!pathname.startsWith(prefix + '/')) throw new HttpError(404, 'NOT_FOUND');
    const origin = req.headers.origin;
    if (origin) {
      if (!originAllowlist.has(origin)) throw new HttpError(403, 'ORIGIN_DENIED');
      res.setHeader('access-control-allow-origin', origin);
      res.setHeader('vary', 'Origin');
    }
    if (req.method === 'OPTIONS') {
      res.writeHead(204, { 'access-control-allow-methods': 'GET, POST, DELETE, OPTIONS',
        'access-control-allow-headers': 'Authorization, Content-Type', 'access-control-max-age': '600' });
      return res.end();
    }
    const relative = pathname.slice(prefix.length);
    const identity = await account(req);
    if (req.method === 'GET' && relative === '/workspaces') return send(res, 200, { workspaces: identity.workspaces, recipient: modelRecipient });
    if (relative === '/tasks' && req.method === 'GET') return send(res, 200, { tasks: tasks.list(identity.subject, identity.workspaces.map(workspace => workspace.id))
      .map(task => ({ ...task, active: !!activeTaskLease(task.id, identity.subject) })) });
    if (relative === '/tasks' && req.method === 'POST') {
      const input = await body(req, 4096);
      if (!input || Object.keys(input).length !== 1 || !identity.workspaces.some(workspace => workspace.id === input.workspaceId)) throw new HttpError(404, 'WORKSPACE_NOT_FOUND');
      return send(res, 201, tasks.create(identity.subject, input.workspaceId));
    }
    const taskMatch = /^\/tasks\/([a-f0-9]{64})(?:\/resources\/([a-f0-9]{64})(?:\/(download))?)?$/.exec(relative);
    if (taskMatch && req.method === 'GET') {
      const task = requireTask(taskMatch[1], identity);
      const events = tasks.events(task.id);
      if (!taskMatch[2]) return send(res, 200, { ...task, events, activeLeaseRef: activeTaskLease(task.id, identity.subject)?.ref });
      if (!events.some(event => event.method === 'artifact.ready' && event.params.resourceRef === taskMatch[2])) throw new HttpError(404, 'RESOURCE_NOT_FOUND');
      if (taskMatch[3] === 'download') return downloadArtifact(identity, task, taskMatch[2], res);
      const tenantId = createHash('sha256').update('openmuse-agent:' + identity.subject).digest('hex');
      const capability = await shared('/internal/v1/leases', { tenantId, workspaceId: task.workspaceId, ttlMs: 30000 });
      try {
        const response = await forward(target(sharedOrigin, '/v1/calls'), {
          method: 'POST', headers: { ...jsonHeaders, authorization: 'Bearer ' + capability.capability },
          body: JSON.stringify({ protocolMajor: 1, requestId: randomBytes(16).toString('hex'), idempotencyKey: randomBytes(16).toString('hex'),
            pluginId: 'com.openmuse.office-docx', method: 'inspect', resourceRef: taskMatch[2],
            expectedRevision: (await (await forward(target(sharedOrigin, '/v1/resources/' + taskMatch[2]), { headers: { authorization: 'Bearer ' + capability.capability } })).json()).resource.revision,
            arguments: {} }),
        });
        if (!response.ok) { await response.body?.cancel(); throw new HttpError(502, 'PREVIEW_UNAVAILABLE'); }
        const value = await response.json();
        return send(res, 200, { paragraphs: value.value.paragraphs, mediaType: 'application/vnd.openxmlformats-officedocument.wordprocessingml.document' });
      } finally { await shared('/internal/v1/leases/' + capability.leaseRef + '/release', {}, true); }
    }
    if (req.method === 'POST' && relative === '/leases') {
      const lease = await start(identity, await body(req, 4096));
      return send(res, 201, { leaseRef: lease.ref, workspaceId: lease.workspaceId, expiresAtMs: lease.expiresAtMs });
    }

    const match = /^\/leases\/([0-9a-f]{64})(?:\/(prompt|events))?$/.exec(relative);
    const lease = match && leases.get(match[1]);
    if (!lease || lease.closed || lease.expiresAtMs <= Date.now() || lease.subject !== identity.subject) throw new HttpError(404, 'LEASE_NOT_FOUND');
    if (!identity.workspaces.some(workspace => workspace.id === lease.workspaceId)) {
      await release(lease).catch(() => {});
      throw new HttpError(404, 'LEASE_NOT_FOUND');
    }
    if (req.method === 'DELETE' && !match[2]) {
      await release(lease);
      return send(res, 200, { state: 'released' });
    }
    const headers = lease.allocation.headers;
    if (req.method === 'POST' && match[2] === 'prompt') {
      const input = await body(req, 64 * 1024);
      if (!input || typeof input.text !== 'string' || !input.text.trim() || Object.keys(input).length !== 1) throw new HttpError(400, 'INVALID_INPUT');
      let prompt = input.text;
      if (lease.taskId) {
        const previous = tasks.events(lease.taskId).filter(event => ['user.text', 'assistant.text'].includes(event.method));
        if (!lease.prompted && previous.length) prompt = 'Previous conversation context (tools must be run again to verify current state):\n' + JSON.stringify(previous.slice(-12)).slice(-24000) + '\nCurrent user request:\n' + input.text;
        tasks.append(lease.taskId, { method: 'user.text', params: { text: input.text } });
        lease.prompted = true;
      }
      const response = await forward(agentUrl(lease.allocation.endpoint, '/v1/prompt'), { method: 'POST', headers: { ...headers, ...jsonHeaders }, body: JSON.stringify({ text: prompt }) }, 17000);
      if (!response.ok && lease.taskId) tasks.append(lease.taskId, { method: 'turn.failed' });
      await response.body?.cancel();
      // Account authorization already passed. An internal agent/proxy auth
      // failure must not trigger client account refresh or a sign-in prompt.
      const status = [401, 403].includes(response.status) ? 502 : response.status;
      return send(res, status, response.ok ? { state: 'accepted' } : { error: 'PROMPT_REJECTED' });
    }
    if (req.method === 'GET' && match[2] === 'events') {
      const after = searchParams.get('after') ?? '0';
      if (!/^\d{1,15}$/.test(after)) throw new HttpError(400, 'INVALID_CURSOR');
      if (lease.taskId) {
        res.writeHead(200, { 'content-type': 'text/event-stream', 'cache-control': 'no-store', 'x-accel-buffering': 'no' });
        res.flushHeaders();
        let cursor = Number(after), connected = true;
        res.on('close', () => { connected = false; });
        const until = Date.now() + 24000;
        while (connected && !lease.closed && Date.now() < until) {
          for (const event of tasks.events(lease.taskId)) if (event.seq > cursor) {
            if (!res.write('id: ' + event.seq + '\ndata: ' + JSON.stringify(event) + '\n\n')) { res.end(); return; }
            cursor = event.seq;
          }
          await new Promise(resolve => setTimeout(resolve, 250));
        }
        return res.end();
      }
      const disconnected = new AbortController();
      res.on('close', () => disconnected.abort());
      const signal = AbortSignal.any([disconnected.signal, lease.streams.signal, AbortSignal.timeout(25000)]);
      const response = await forward(agentUrl(lease.allocation.endpoint, '/v1/events?after=' + after), { headers, signal });
      if (!response.ok || !response.body || !response.headers.get('content-type')?.startsWith('text/event-stream')) {
        await response.body?.cancel();
        throw new HttpError(response.status === 409 ? 409 : 502, 'EVENT_STREAM_UNAVAILABLE');
      }
      res.writeHead(200, { 'content-type': 'text/event-stream', 'cache-control': 'no-store', 'x-accel-buffering': 'no' });
      res.flushHeaders();
      const input = Readable.fromWeb(response.body);
      const lines = createInterface({ input, crlfDelay: Infinity });
      let streamError;
      const closeOnError = error => {
        streamError ??= error;
        lines.close();
      };
      input.on('error', closeOnError);
      lines.on('error', closeOnError);
      try {
        for await (const line of lines) {
          if (!line.startsWith('data: ')) continue;
          const frame = JSON.parse(line.slice(6));
          let output;
          if (frame.method === 'session.event') {
            const event = frame.params?.event;
            if (event?.type === 'assistant/message') {
              const text = event.data?.message?.content?.filter(block => block.type === 'text')
                .map(block => block.text).join('');
              if (text) output = { method: 'assistant.text', params: { text } };
            } else if (event?.type === 'turn/end' && event.data?.reason?.kind === 'error') {
              output = { method: 'turn.failed' };
            }
          } else if (frame.method === 'session.status') {
            const status = frame.params?.status;
            if (status === 'idle' || status?.type === 'idle' || status?.status === 'idle') output = { method: 'session.idle' };
          } else if (frame.method === 'lease.closed') {
            output = { method: 'lease.closed' };
          }
          if (output && !res.write(`id: ${frame.seq}\ndata: ${JSON.stringify({ seq: frame.seq, ...output })}\n\n`)) {
            await once(res, 'drain', { signal });
          }
          if (frame.method === 'lease.closed') {
            res.end();
            release(lease).catch(() => {});
            break;
          }
        }
        if (streamError) throw streamError;
      } catch (error) {
        if (!signal.aborted) throw error;
      } finally {
        lines.close();
        input.destroy();
        res.end();
      }
      return;
    }
    throw new HttpError(404, 'NOT_FOUND');
  }

  async function model(req, res) {
    const credential = req.headers['x-api-key'] ?? bearer.exec(req.headers.authorization ?? '')?.[1];
    const permit = modelLeases.get(credential);
    if (!permit || Date.now() >= permit.expiresAtMs) throw new HttpError(401, 'MODEL_LEASE_EXPIRED');
    const paths = opencodeGo ? ['/v1/chat/completions'] : ['/v1/messages', '/v1/messages/count_tokens'];
    if (req.method !== 'POST' || !paths.includes(req.url)) throw new HttpError(404, 'NOT_FOUND');
    if (permit.active || permit.requests >= 128) throw new HttpError(429, 'MODEL_QUOTA_EXCEEDED');
    permit.active = true;
    permit.requests++;
    try {
      const input = await body(req, 2 * 1024 * 1024);
      if (!input || typeof input !== 'object' || Array.isArray(input)) throw new HttpError(400, 'INVALID_INPUT');
      const maxTokens = input.max_completion_tokens ?? input.max_tokens;
      if (!req.url.endsWith('/count_tokens') && (!Number.isInteger(maxTokens) || maxTokens < 1 || maxTokens > 4096)) {
        throw new HttpError(400, 'MODEL_OUTPUT_LIMIT');
      }
      if (config.modelId && input.model !== config.modelId) throw new HttpError(400, 'MODEL_ID_DENIED');
      const client = new AbortController();
      res.on('close', () => client.abort());
      const upstream = opencodeGo ? '/chat/completions' : req.url;
      const upstreamAuth = opencodeGo
        ? { authorization: 'Bearer ' + modelKey, 'x-opencode-session': permit.session, 'user-agent': 'OpenMuse-DSH/1.0.4' }
        : { 'x-api-key': modelKey, 'anthropic-version': '2023-06-01' };
      const response = await forward(target(modelOrigin, upstream), { method: 'POST',
        signal: AbortSignal.any([permit.lifetime.signal, client.signal, AbortSignal.timeout(Math.min(120000, Math.max(1, permit.expiresAtMs - Date.now())))]),
        headers: { 'content-type': 'application/json', ...upstreamAuth },
        body: JSON.stringify(input) });
      if (!response.ok || !response.body) {
        await response.body?.cancel();
        throw new HttpError(502, 'MODEL_UNAVAILABLE');
      }
      res.writeHead(200, { 'content-type': response.headers.get('content-type') ?? 'application/json', 'cache-control': 'no-store' });
      await pipeline(Readable.fromWeb(response.body), res);
    } finally {
      permit.active = false;
    }
  }

  function server(handler) {
    return http.createServer({ requestTimeout: 15000, headersTimeout: 10000 }, (req, res) => {
      handler(req, res).catch(error => {
        if (res.headersSent) return res.end();
        send(res, error instanceof HttpError ? error.status : 502,
          { error: error instanceof HttpError ? error.message : 'REMOTE_RUNTIME_UNAVAILABLE' });
      });
    });
  }
  const gateway = server(handle);
  const broker = server(model);
  const sweeper = setInterval(() => {
    for (const lease of leases.values()) {
      if (lease.closed || lease.expiresAtMs <= Date.now()) release(lease).catch(() => {});
    }
  }, 5000);
  sweeper.unref();
  return { gateway, broker, async close() {
    clearInterval(sweeper);
    gateway.close();
    broker.close();
    const active = [...leases.values()];
    await Promise.allSettled(active.map(release));
    await Promise.allSettled(active.map(lease => lease.collector));
    tasks.close();
  } };
}

if (process.argv[1] && pathToFileURL(process.argv[1]).href === import.meta.url) {
  const cfg = JSON.parse(await readFile(process.argv[2], 'utf8'));
  const service = createGateway(cfg);
  service.gateway.listen(cfg.port, cfg.host ?? '127.0.0.1');
  service.broker.listen(cfg.brokerPort, cfg.brokerHost ?? '127.0.0.1');
  for (const signal of ['SIGINT', 'SIGTERM']) process.once(signal, () => service.close());
}
