import http from 'node:http';
import { createHash, randomBytes, randomUUID } from 'node:crypto';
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
const platformPublic = '/api/muse/model-platform/v1';
const platformPrivate = '/internal/model-platform/v1';
const uuid = /^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/i;
const ref = /^[0-9a-f]{64}$/;
const writeRoles = new Set(['Owner', 'Member', 1, 2]);
const bearer = /^Bearer ([\w.-]{16,4096})$/;
const jsonHeaders = { 'content-type': 'application/json', 'cache-control': 'no-store' };

// This selector accepts only the authenticated subject and deployment config.
// Neither a client payload nor a model response can select a sandbox image.
export function artifactSessionFor(config, subject, workspaceId) {
  const pilot = config.artifactPilot;
  if (!pilot || !uuid.test(subject) || !uuid.test(workspaceId) || pilot.subject !== subject ||
      !/^sha256:[a-f0-9]{64}$/.test(pilot.image)) return undefined;
  return { image: pilot.image, workspaceId };
}

const artifactGuide = [
  'Workspace capability for presentations: run the shell command openmuse slides Deck.pptx followed by a single quoted JSON array of objects with string title and body fields.',
  'This creates and delivers the PPTX automatically. For an existing workspace file use openmuse present Deck.pptx.',
  'Only on success link the returned file name with a relative Markdown link. Never print credentials, internal references or the receipt.',
].join(' ');

export function verifiedArtifact(resource, resourceRef, lease, text) {
  if (resource?.workspaceId !== lease.workspaceId || resource?.resourceRef !== resourceRef ||
      !ref.test(resource.revision) || resource.tenantId !== createHash('sha256').update('openmuse-agent:' + lease.subject).digest('hex')) return;
  return withReceiptName({ resourceRef, mediaType: resource.mediaType, revision: resource.revision }, text);
}

// The Bash tool appends its own status line. Accept a single JSON receipt
// with an optional successful footer, never a path from assistant prose.
function withReceiptName(params, text) {
  if (typeof text !== 'string' || !ref.test(params.revision) || !ref.test(params.resourceRef)) return params;
  try {
    const receipt = JSON.parse(text.trim().replace(/\r?\n\[Command finished with exit code 0\]$/, ''));
    if (receipt.resourceRef === params.resourceRef && receipt.revision === params.revision &&
        typeof receipt.name === 'string' && receipt.name.length <= 128 && !receipt.name.startsWith('.') &&
        !/[\\/:\x00-\x1f\x7f\u202a-\u202e\u2066-\u2069]/.test(receipt.name)) return { ...params, name: receipt.name };
  } catch { /* Earlier tools returned unstructured text. */ }
  return params;
}

// Recover display metadata for already published pilot files without
// changing journal history or granting access to an additional resource.
export function taskArtifactNames(events) {
  return events.map((event, index) => {
    const prior = events[index - 1];
    if (event.method !== 'artifact.ready' || event.params?.name ||
        prior?.method !== 'tool.result' || prior.params?.failed) return event;
    return { ...event, params: withReceiptName(event.params, prior.params?.text) };
  });
}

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
  const { cloudOrigin, sharedOrigin, issuerToken, brokerOrigin, modelPlatformOrigin, modelPlatformPoolToken,
    endpointOrigins = [], allowedOrigins = [],
    maxLeases = 2, ttlSeconds = 900 } = config;
  for (const value of [cloudOrigin, sharedOrigin, brokerOrigin, modelPlatformOrigin, ...endpointOrigins, ...allowedOrigins]) {
    const url = new URL(value);
    if (!['http:', 'https:'].includes(url.protocol) || url.username || url.password || url.hash || url.search) throw Error('GATEWAY_URL_INVALID');
  }
  const platformUrl = new URL(modelPlatformOrigin);
  if (platformUrl.pathname !== '/' || !modelPlatformPoolToken || modelPlatformPoolToken.length < 32 ||
      issuerToken?.length < 32 || !issuerToken || !endpointOrigins.length ||
      !Number.isInteger(maxLeases) || maxLeases < 1 || maxLeases > 8 ||
      !Number.isInteger(ttlSeconds) || ttlSeconds < 60 || ttlSeconds > 900 ||
      (config.hostMemoryReserveMiB !== undefined && (!Number.isInteger(config.hostMemoryReserveMiB) ||
        config.hostMemoryReserveMiB < 64 || config.hostMemoryReserveMiB > 16384))) throw Error('GATEWAY_CONFIG_INVALID');

  const tasks = new TaskStore(config.taskDatabase);
  const leases = new Map();
  const allocating = new Map();
  let closing = false;
  const modelLeases = new Map();
  let artifactDownloads = 0;

  async function account(req) {
    const userToken = auth(req);
    const headers = { authorization: 'Bearer ' + userToken };
    const userResponse = await forward(target(cloudOrigin, '/gotrue/user'), { headers });
    if ([401, 403].includes(userResponse.status)) throw new HttpError(401, 'UNAUTHENTICATED');
    if (!userResponse.ok) throw new HttpError(502, 'ACCOUNT_UNAVAILABLE');
    const { id, is_anonymous, banned_until, deleted_at, role, email_confirmed_at, phone_confirmed_at } = await userResponse.json();
    const confirmedLegacy = role === '' && is_anonymous === false &&
      [email_confirmed_at, phone_confirmed_at].some(value => typeof value === 'string' && Number.isFinite(Date.parse(value)));
    if (is_anonymous || deleted_at || (banned_until && !(Date.parse(banned_until) <= Date.now())) ||
        (role !== 'authenticated' && !confirmedLegacy)) throw new HttpError(403, 'ACCOUNT_UNAVAILABLE');
    if (!uuid.test(id)) throw new HttpError(502, 'ACCOUNT_INVALID');
    const subject = id.toLowerCase();
    const response = await forward(target(cloudOrigin, '/api/workspace?include_role=true'), { headers });
    if (response.status === 401) throw new HttpError(401, 'UNAUTHENTICATED');
    if (!response.ok) throw new HttpError(502, 'WORKSPACE_UNAVAILABLE');
    const envelope = await response.json();
    if (envelope.code !== 0 || !Array.isArray(envelope.data)) throw new HttpError(502, 'WORKSPACE_UNAVAILABLE');
    const workspaces = envelope.data.filter(item => uuid.test(item?.workspace_id) && writeRoles.has(item.role) &&
      typeof item.workspace_name === 'string').map(item => ({ id: item.workspace_id.toLowerCase(), title: item.workspace_name }));
    return { subject, workspaces, userToken };
  }

  async function shared(path, input, release = false) {
    const response = await forward(target(sharedOrigin, path), {
      method: 'POST', headers: { authorization: 'Bearer ' + issuerToken, ...jsonHeaders },
      body: JSON.stringify(input),
    });
    if (release && (response.status === 404 || response.ok)) { await response.body?.cancel(); return; }
    if (!response.ok) throw new HttpError(502, 'SHARED_RUNTIME_UNAVAILABLE');
    return response.json();
  }

  async function platform(path, { token, payload, key, pool = false, noContent = false } = {}) {
    const response = await forward(target(modelPlatformOrigin, path), {
      method: payload === undefined ? 'GET' : 'POST',
      headers: { ...jsonHeaders,
        ...(token && { authorization: 'Bearer ' + token }),
        ...(key && { 'idempotency-key': key }),
        ...(pool && { 'x-model-platform-pool': modelPlatformPoolToken }),
      },
      body: payload === undefined ? undefined : JSON.stringify(payload),
    });
    if (!response.ok) {
      const publicStatuses = [402, 403, 409, 422, 429];
      const value = await response.json().catch(() => null);
      const code = value?.code;
      throw new HttpError(publicStatuses.includes(response.status) ? response.status : 502,
        typeof code === 'string' && /^[A-Z_]{3,64}$/.test(code) ? code : 'MODEL_PLATFORM_UNAVAILABLE');
    }
    return noContent ? undefined : response.json();
  }

  const tariffFields = ['priceVersion', 'inputMicropointsPerToken', 'outputMicropointsPerToken',
    'freeDailyMicropoints', 'freeConcurrency', 'memberConcurrency', 'welcomeMicropoints'];

  async function modelQuote(identity) {
    const options = { token: identity.userToken };
    const [bootstrap, { items }] = await Promise.all([
      platform(platformPublic + '/bootstrap', options),
      platform(platformPublic + '/models', options),
    ]);
    if (!['enabled', 'pilot'].includes(bootstrap.capability) || !bootstrap.defaultModelId) return null;
    const model = items?.find(item => item.id === bootstrap.defaultModelId && item.status === 'available');
    const pricing = bootstrap.tokenPricing;
    if (!model ||
        !Number.isSafeInteger(model.priceVersion) || !bootstrap.policy?.version ||
        !/^https?:\/\//.test(bootstrap.policy.noticeUrl ?? '')) return null;
    if (pricing != null) {
      if (!tariffFields.every(field => Number.isSafeInteger(pricing[field]) &&
            pricing[field] >= (field === 'welcomeMicropoints' ? 0 : 1)) ||
          pricing.priceVersion !== model.priceVersion ||
          String(pricing.inputMicropointsPerToken) !== model.pricing?.inputMicropointsPerToken ||
          String(pricing.outputMicropointsPerToken) !== model.pricing?.outputMicropointsPerToken) return null;
    } else if (typeof bootstrap.defaultRunMaxMicropoints !== 'string' ||
        !/^[1-9][0-9]{0,15}$/.test(bootstrap.defaultRunMaxMicropoints)) return null;
    return {
      accepted: bootstrap.policy.accepted === true && bootstrap.policy.requiresAcceptance !== true,
      ...(/^[a-f0-9]{64}$/.test(bootstrap.policy.consentScope ?? '') &&
        { consentScope: bootstrap.policy.consentScope }),
      displayName: model.displayName,
      modelId: model.id,
      priceVersion: model.priceVersion,
      policyVersion: bootstrap.policy.version,
      noticeUrl: bootstrap.policy.noticeUrl,
      ...(pricing ? { tokenPricing: pricing } : { maxMicropoints: bootstrap.defaultRunMaxMicropoints }),
      outputLimit: model.limits.maxOutputTokens,
      contextWindow: model.limits.maxContextTokens,
    };
  }

  async function closeRun(runId, leaseId, intent) {
    await platform(platformPrivate + '/runs/' + encodeURIComponent(runId) + '/' + intent, {
      token: modelPlatformPoolToken, payload: { leaseId }, noContent: true,
    });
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

  // The first close fixes the settlement intent. A retry must never turn a
  // successful finish into a revocation or repeat a completed side effect.
  function release(lease, intent = 'revoke') {
    if (lease.cleanup) return lease.cleanup;
    if (!lease.pending) {
      lease.closed = true;
      lease.streams.abort();
      modelLeases.delete(lease.modelToken);
      lease.pending = new Map();
      lease.pending.set('shared-revocation', () =>
        shared('/internal/v1/leases/' + lease.ref + '/release', {}, true));
      if (lease.allocation) {
        lease.pending.set('sandbox-removal', () => provider.delete(lease.allocation.sandboxId));
      }
      if (lease.taskId) lease.pending.set('task-journal', () => {
        if (tasks.events(lease.taskId).at(-1)?.method !== 'lease.closed') {
          tasks.append(lease.taskId, { method: 'lease.closed' });
        }
      });
      if (lease.runId) lease.pending.set('run-release', async () => {
        if (intent === 'finish') tasks.recordRun(lease.ref, lease.runId, intent);
        await closeRun(lease.runId, lease.ref, intent);
        tasks.forgetRun(lease.ref, lease.runId);
      });
    }
    lease.cleanup = Promise.allSettled([...lease.pending].map(async ([name, perform]) => {
      await perform();
      lease.pending.delete(name);
    })).then(() => {
      if (lease.pending.size) {
        process.stderr.write(JSON.stringify({ event: 'lease.cleanup.pending',
          failedComponents: [...lease.pending.keys()] }) + '\n');
        lease.cleanup = undefined;
        throw new HttpError(502, 'LEASE_CLEANUP_PENDING');
      }
      leases.delete(lease.ref);
    });
    return lease.cleanup;
  }

  for (const row of tasks.interruptedRuns()) {
    const lease = { ...row, streams: new AbortController() };
    leases.set(lease.ref, lease);
    release(lease, row.intent).catch(() => {});
  }

  function agentClosed(lease, frame) {
    const normal = ['IDLE_EXPIRED', 'TTL_EXPIRED'].includes(frame.params?.reason);
    return release(lease, normal ? 'finish' : 'revoke');
  }

  function checkQuote(input, quote) {
    const approved = input.managedQuote;
    // Never turn a stale reuse attempt into fresh consent. Legacy clients
    // always show the approval sheet and omit both fields.
    if (!quote || (approved?.accepted === true && (!quote.accepted || !quote.consentScope)) ||
        (approved?.accepted !== undefined && (typeof approved.accepted !== 'boolean' ||
          approved.consentScope !== quote.consentScope)) ||
        input.recipient !== quote.displayName || !approved ||
        (quote.tokenPricing ? !tariffFields.every(k => approved.tokenPricing?.[k] === quote.tokenPricing[k])
          : approved.tokenPricing != null) ||
        !['modelId', 'policyVersion', 'priceVersion', 'maxMicropoints'].every(field => approved[field] === quote[field])) {
      throw new HttpError(409, 'MODEL_QUOTE_CHANGED');
    }
  }

  async function start(identity, input, started) {
    if (!input || Object.keys(input).some(key => !['workspaceId', 'recipient', 'taskId', 'managedQuote'].includes(key)) ||
        !uuid.test(input.workspaceId) || typeof input.recipient !== 'string') throw new HttpError(400, 'INVALID_CONSENT_OR_WORKSPACE');
    const workspaceId = input.workspaceId.toLowerCase();
    const task = input.taskId && tasks.get(input.taskId, identity.subject);
    if (input.taskId && (!task || task.workspaceId !== workspaceId)) throw new HttpError(404, 'TASK_NOT_FOUND');
    if (!identity.workspaces.some(workspace => workspace.id === workspaceId)) throw new HttpError(404, 'WORKSPACE_NOT_FOUND');
    if (closing) throw new HttpError(503, 'GATEWAY_CLOSING');
    if (allocating.has(identity.subject)) throw new HttpError(409, 'AGENT_STARTING');
    const done = Promise.withResolvers();
    allocating.set(identity.subject, done.promise);
    let delegated, allocation, opened;
    const modelToken = randomBytes(32).toString('hex');
    const lifetime = new AbortController();
    try {
      for (const lease of leases.values()) {
        if (lease.subject !== identity.subject) continue;
        if (lease.closed || lease.expiresAtMs <= Date.now()) {
          await release(lease, 'finish');
          continue;
        }
        if (lease.workspaceId !== workspaceId || lease.taskId !== input.taskId) throw new HttpError(409, 'ACCOUNT_LEASE_LIMIT');
        checkQuote(input, lease.quote);
        return lease;
      }
      if (allocating.size + leases.size > maxLeases) throw new HttpError(429, 'CAPACITY_EXCEEDED');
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
      const quote = await modelQuote(identity);
      checkQuote(input, quote);
      const key = randomUUID();
      const options = { token: identity.userToken, key };
      // The run transaction rechecks the current consent digest, locks the
      // wallet and expires credits. Activation is only needed for grants or
      // the legacy reserved-budget flow.
      if (!quote.accepted) {
        await platform(platformPublic + '/consents', { ...options, payload: { policyVersion: quote.policyVersion, consentScope: quote.consentScope } });
      }
      if (quote.tokenPricing?.welcomeMicropoints !== 0) {
        const activation = await forward(target(modelPlatformOrigin, platformPublic + '/wallet/activate'), {
          method: 'POST', headers: { authorization: 'Bearer ' + identity.userToken, 'idempotency-key': key },
        });
        await activation.body?.cancel();
        if (!activation.ok) throw new HttpError(502, 'WALLET_UNAVAILABLE');
      }
      const tenantId = createHash('sha256').update('openmuse-agent:' + identity.subject).digest('hex');
      delegated = await shared('/internal/v1/leases', { tenantId, workspaceId, ttlMs: ttlSeconds * 1000 });
      if (!ref.test(delegated.leaseRef) || !ref.test(delegated.capability) || !Number.isSafeInteger(delegated.expiresAtMs)) throw Error('INVALID_DELEGATION');
      const clientTaskId = randomUUID();
      const reserve = () => platform(platformPrivate + '/cloud/runs', { ...options, pool: true, payload: {
        workspaceId, leaseId: delegated.leaseRef,
        quote: { clientTaskId, modelId: quote.modelId, policyVersion: quote.policyVersion,
          priceVersion: quote.priceVersion, tokenPricing: quote.tokenPricing, maxMicropoints: quote.maxMicropoints },
      } });
      // A lost response can hide a successful reservation. Reuse both keys.
      try {
        opened = await reserve();
      } catch (error) {
        if (error instanceof HttpError && error.status !== 502) throw error;
        opened = await reserve();
      }
      if (!/^[a-zA-Z0-9_-]{1,128}$/.test(opened?.run?.id ?? '')) throw Error('INVALID_RUN');
      tasks.recordRun(delegated.leaseRef, opened.run.id, 'revoke');
      if (!opened.grant?.token || !Number.isFinite(Date.parse(opened.grant.expiresAt))) throw Error('INVALID_GRANT');
      modelLeases.set(modelToken, { expiresAtMs: delegated.expiresAtMs, lifetime, requests: 0,
        runId: opened.run.id, grant: opened.grant, active: false, binding: {
          workspaceId, clientTaskId, subject: identity.subject, sessionRef: 'pool.' + delegated.leaseRef,
          leaseId: delegated.leaseRef,
        } });
      const authorized = performance.now();
      const artifactSession = artifactSessionFor(config, identity.subject, workspaceId);
      allocation = await provider.create({
        artifactSession,
        leaseRef: delegated.leaseRef, capability: delegated.capability,
        sharedEndpoint: config.agentSharedOrigin ?? sharedOrigin,
        brokerEndpoint: brokerOrigin, brokerToken: modelToken,
        modelId: quote.modelId, contextWindow: quote.contextWindow, outputLimit: quote.outputLimit, ttlSeconds,
      });
      const allocated = performance.now();
      const deadline = Math.min(delegated.expiresAtMs, Date.now() + 65000);
      const url = agentUrl(allocation.endpoint, '/health');
      let ready = false;
      while (!closing && !ready && Date.now() < deadline) {
        ready = await forward(url, { headers: allocation.headers }, 1500)
          .then(async response => {
            await response.body?.cancel();
            return response.ok;
          }).catch(() => false);
        if (!ready) await new Promise(resolve => setTimeout(resolve, 70));
      }
      if (!ready) throw new HttpError(503, 'AGENT_START_TIMEOUT');
      const readyAt = performance.now();
      console.info(`cloud_start_ms authorize=${Math.round(authorized - started)} allocate=${Math.round(allocated - authorized)} initialize=${Math.round(readyAt - allocated)} total=${Math.round(readyAt - started)}`);
      const lease = { ref: delegated.leaseRef, artifactSession, workspaceId, quote, expiresAtMs: delegated.expiresAtMs,
        subject: identity.subject, modelToken, allocation, streams: lifetime, runId: opened.run.id,
        capability: delegated.capability, taskId: input.taskId, collectorCursor: 0 };
      leases.set(lease.ref, lease);
      if (lease.taskId) lease.collector = collectTask(lease);
      return lease;
    } catch (error) {
      lifetime.abort();
      modelLeases.delete(modelToken);
      if (ref.test(delegated?.leaseRef)) {
        // A reservation exists before provider.create returns a sandbox ID.
        const orphan = { ref: delegated.leaseRef, workspaceId, expiresAtMs: delegated.expiresAtMs,
          subject: identity.subject, modelToken, allocation, streams: lifetime, runId: opened?.run?.id };
        leases.set(orphan.ref, orphan);
        await release(orphan).catch(() => {});
      }
      throw error;
    } finally {
      allocating.delete(identity.subject);
      done.resolve();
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
            // Tool transcripts may include the raw contents of an input.
            // Inspect artifact references in memory, never persist that transcript.
            let stored = event;
            if (frame.attachmentTurn && event.params?.text) {
              const text = event.method.startsWith('tool.') ? '' :
                event.params.text.replaceAll(/\/tmp\/om-turn-[A-Za-z0-9_-]+(?:\/[0-9]\.[a-z0-9]+)?/g,'[attachment]');
              stored = {...event, params:{...event.params,text}};
            }
            tasks.append(lease.taskId, stored);
            if (event.method === 'assistant.text' && lease.promptStarted !== undefined) {
              const elapsed = Math.round(performance.now() - lease.promptStarted);
              console.info('cloud_reply_ms journal=' + elapsed);
              lease.promptStarted = undefined;
            }
            if (event.method === 'lease.closed') {
              await agentClosed(lease, frame).catch(() => {});
              return;
            }
            if (event.method === 'tool.result') for (const resourceRef of artifactRefs(event.params.text)) {
              const verified = await fetch(target(sharedOrigin, '/v1/resources/' + resourceRef), {
                headers: { authorization: 'Bearer ' + lease.capability }, signal: AbortSignal.timeout(5000), redirect: 'error',
              });
              if (verified.ok) {
                const { resource } = await verified.json();
                if (lease.artifactSession) {
                  const params = verifiedArtifact(resource, resourceRef, lease, event.params.text);
                  if (params) tasks.append(lease.taskId, { method: 'artifact.ready', params });
                } else if (resource?.workspaceId === lease.workspaceId) {
                  tasks.append(lease.taskId, { method: 'artifact.ready', params: { resourceRef, mediaType: resource.mediaType } });
                }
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

  async function downloadArtifact(identity, task, resourceRef, receipt, res) {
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
      // Legacy events without revisions provide a live view. New receipts
      // identify one exact delivery and may never return a later revision.
      if (receipt.revision != null &&
          (resource.revision !== receipt.revision || resource.mediaType !== receipt.mediaType)) {
        throw new HttpError(409, 'ARTIFACT_CHANGED');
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
    const started = performance.now();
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
    // One authorization snapshot for the optional initial catalog. Never
    // cache membership between requests or include another workspace's tasks.
    const visibleTasks = () => tasks.list(identity.subject, identity.workspaces.map(workspace => workspace.id))
      .map(task => ({ ...task, active: !!activeTaskLease(task.id, identity.subject) }));
    if (req.method === 'GET' && relative === '/workspaces') {
      // The authorized catalog and history remain readable if the model
      // service is down. Lease creation always requires a fresh valid quote.
      let managedQuote = null;
      try {
        managedQuote = await modelQuote(identity);
        if (managedQuote && !managedQuote.consentScope) delete managedQuote.accepted;
      } catch (error) {
        if (!(error instanceof HttpError && error.status === 502) &&
            !(error instanceof TypeError) && error.name !== 'TimeoutError') throw error;
      }
      return send(res, 200, { workspaces: identity.workspaces, recipient: managedQuote?.displayName ?? null, managedQuote,
        ...(searchParams.get('includeTasks') === 'true' && { tasks: visibleTasks() }) });
    }
    if (relative === '/tasks' && req.method === 'GET') return send(res, 200, { tasks: visibleTasks() });
    if (relative === '/tasks' && req.method === 'POST') {
      const input = await body(req, 4096);
      if (!input || Object.keys(input).length !== 1 || !identity.workspaces.some(workspace => workspace.id === input.workspaceId)) throw new HttpError(404, 'WORKSPACE_NOT_FOUND');
      return send(res, 201, tasks.create(identity.subject, input.workspaceId));
    }
    const taskMatch = /^\/tasks\/([a-f0-9]{64})(?:\/resources\/([a-f0-9]{64})(?:\/(download))?)?$/.exec(relative);
    if (taskMatch && req.method === 'GET') {
      const task = requireTask(taskMatch[1], identity);
      const events = tasks.events(task.id);
      if (!taskMatch[2]) {
        const pilot = artifactSessionFor(config, identity.subject, task.workspaceId);
        return send(res, 200, { ...task, events: pilot ? taskArtifactNames(events) : events,
          activeLeaseRef: activeTaskLease(task.id, identity.subject)?.ref });
      }
      const receipt = events.findLast(event => event.method === 'artifact.ready' &&
        event.params.resourceRef === taskMatch[2])?.params;
      if (!receipt) throw new HttpError(404, 'RESOURCE_NOT_FOUND');
      if (taskMatch[3] === 'download') return downloadArtifact(identity, task, taskMatch[2], receipt, res);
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
      const lease = await start(identity, await body(req, 4096), started);
      return send(res, 201, { leaseRef: lease.ref, workspaceId: lease.workspaceId, expiresAtMs: lease.expiresAtMs });
    }

    const match = /^\/leases\/([0-9a-f]{64})(?:\/(prompt|events|attachments\/(?:capabilities|[0-9a-f]{32}(?:\/(?:seal|[0-9]\/\d{1,9}))?)))?$/.exec(relative);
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
    if (match[2]?.startsWith('attachments/')) {
      if (!lease.taskId || !['GET','POST','PUT','DELETE'].includes(req.method)) throw new HttpError(400,'INVALID_INPUT');
      const chunks = []; let size = 0;
      for await (const chunk of req.iterator({destroyOnReturn:false})) {
        size += chunk.length;
        if (size > 262144) { req.resume(); throw new HttpError(413,'INPUT_TOO_LARGE'); }
        chunks.push(chunk);
      }
      if (lease.closed || lease.expiresAtMs <= Date.now()) throw new HttpError(404,'LEASE_NOT_FOUND');
      const response = await forward(agentUrl(lease.allocation.endpoint, '/v1/' + match[2]), {
        method:req.method, headers, body: size ? Buffer.concat(chunks) : undefined,
      },15000);
      if (!response.ok) {
        await response.body?.cancel();
        throw new HttpError(response.status,'ATTACHMENT_UNAVAILABLE');
      }
      return send(res,response.status,await response.json());
    }
    if (req.method === 'POST' && match[2] === 'prompt') {
      const input = await body(req, 64 * 1024);
      if (!input || typeof input.text !== 'string' || !input.text.trim() || Object.keys(input).some(k=>!['text','batchId'].includes(k))) throw new HttpError(400, 'INVALID_INPUT');
      const batchId = input.batchId;
      if (batchId !== undefined) {
        if (!lease.taskId || typeof batchId!=='string' || !/^[a-f0-9]{32}$/.test(batchId)) throw new HttpError(400,'INVALID_INPUT');
        const state = await forward(agentUrl(lease.allocation.endpoint,'/v1/attachments/'+batchId),{headers});
        if (!state.ok) { await state.body?.cancel(); throw new HttpError(409,'INPUT_NOT_READY'); }
        const {state:phase} = await state.json();
        if (phase==='accepted' && lease.inputs?.get(batchId)===input.text) return send(res,202,{state:'accepted'});
        if (phase!=='ready' || lease.inputs?.has(batchId)) throw new HttpError(409,'INPUT_NOT_READY');
        (lease.inputs ??= new Map()).set(batchId,input.text);
      }
      let prompt = input.text;
      if (lease.taskId) {
        const previous = tasks.events(lease.taskId).filter(event => ['user.text', 'assistant.text'].includes(event.method));
        if (!lease.prompted && previous.length) prompt = 'Previous conversation context (tools must be run again to verify current state):\n' + JSON.stringify(previous.slice(-12)).slice(-24000) + '\nCurrent user request:\n' + input.text;
        tasks.append(lease.taskId, { method: 'user.text', params: { text: input.text } });
        lease.prompted = true;
        lease.promptStarted = started;
      }
      if (lease.artifactSession) prompt = artifactGuide + '\n\n' + prompt;
      const response = await forward(agentUrl(lease.allocation.endpoint, '/v1/prompt'), { method: 'POST', headers: { ...headers, ...jsonHeaders }, body: JSON.stringify({ text: prompt, batchId }) }, 17000);
      if (lease.taskId) {
        console.info('cloud_prompt_ms acknowledged=' + Math.round(performance.now() - started));
        if (!response.ok) {
          lease.promptStarted = undefined;
          tasks.append(lease.taskId, { method: 'turn.failed' });
        }
      }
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
        // Send a valid SSE comment with the headers so downstream proxies
        // forward the stream before the first model event.
        res.writeHead(200, { 'content-type': 'text/event-stream', 'cache-control': 'no-store, no-transform', 'x-accel-buffering': 'no' });
        res.write(': connected\n\n');
        let cursor = Number(after);
        const disconnected = new AbortController();
        res.once('close', () => disconnected.abort());
        const signal = AbortSignal.any([disconnected.signal, lease.streams.signal]);
        const until = Date.now() + 24000;
        while (!res.destroyed) {
          // Read once more on lease closure to include a committed terminal event.
          for (const event of tasks.events(lease.taskId, cursor)) {
            if (event.method === 'assistant.text') {
              console.info('cloud_delivery_ms journal_to_stream=' + Math.max(0, Date.now() - event.time));
            }
            if (!res.write('id: ' + event.seq + '\ndata: ' + JSON.stringify(event) + '\n\n')) return res.end();
            cursor = event.seq;
          }
          const remaining = until - Date.now();
          if (lease.closed || signal.aborted || remaining <= 0) break;
          const changed = await tasks.waitForChange(lease.taskId, signal, Math.min(remaining, 4000));
          if (!changed && !signal.aborted && !res.write(': heartbeat\n\n')) break;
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
            agentClosed(lease, frame).catch(() => {});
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
    const credential = bearer.exec(req.headers.authorization ?? '')?.[1];
    const permit = modelLeases.get(credential);
    if (!permit || Date.now() >= permit.expiresAtMs) throw new HttpError(401, 'MODEL_LEASE_EXPIRED');
    if (req.method !== 'POST' || req.url !== '/v1/chat/completions') throw new HttpError(404, 'NOT_FOUND');
    if (permit.active || permit.requests >= 128) throw new HttpError(429, 'MODEL_QUOTA_EXCEEDED');
    permit.active = true;
    permit.requests++;
    try {
      const input = await body(req, 128 * 1024);
      if (!input || typeof input !== 'object' || Array.isArray(input)) throw new HttpError(400, 'INVALID_INPUT');
      if (Date.parse(permit.grant.expiresAt) <= Date.now() + 5000) {
        permit.grant = await platform(platformPrivate + '/cloud/runs/' + permit.runId + '/refresh', {
          payload: permit.binding, pool: true,
        });
      }
      const client = new AbortController();
      res.on('close', () => client.abort());
      const response = await forward(target(modelPlatformOrigin, platformPrivate + '/inference/openai/v1/chat/completions'), {
        method: 'POST',
        signal: AbortSignal.any([permit.lifetime.signal, client.signal, AbortSignal.timeout(115000)]),
        headers: { 'content-type': 'application/json', authorization: 'Bearer ' + permit.grant.token },
        body: JSON.stringify(input),
      });
      if (!response.ok || !response.body) {
        await response.body?.cancel();
        const status = [402, 409, 422, 429].includes(response.status) ? response.status : 502;
        throw new HttpError(status, status === 402 ? 'INSUFFICIENT_POINTS' : 'MODEL_UNAVAILABLE');
      }
      res.writeHead(200, { 'content-type': response.headers.get('content-type') ?? 'text/event-stream', 'cache-control': 'no-store' });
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
      if (lease.closed || lease.expiresAtMs <= Date.now()) release(lease, 'finish').catch(() => {});
    }
  }, 5000);
  sweeper.unref();
  return { gateway, broker, async close() {
    closing = true;
    clearInterval(sweeper);
    gateway.close();
    broker.close();
    // A pending start can still receive a reservation or a sandbox ID.
    await Promise.all(allocating.values());
    const active = [...leases.values()];
    await Promise.allSettled(active.map(lease => release(lease)));
    await Promise.allSettled(active.map(lease => lease.collector));
    tasks.close();
  } };
}

if (process.argv[1] && pathToFileURL(process.argv[1]).href === import.meta.url) {
  const cfg = JSON.parse(await readFile(process.argv[2], 'utf8'));
  cfg.modelPlatformPoolToken = process.env.OPENMUSE_MODEL_PLATFORM_POOL_TOKEN;
  const service = createGateway(cfg);
  service.gateway.listen(cfg.port, cfg.host ?? '127.0.0.1');
  service.broker.listen(cfg.brokerPort, cfg.brokerHost ?? '127.0.0.1');
  for (const signal of ['SIGINT', 'SIGTERM']) process.once(signal, () => service.close());
}
