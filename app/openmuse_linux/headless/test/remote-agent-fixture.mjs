// Local acceptance harness. The lifecycle dependency uses the same real gVisor
// and execd binaries as the resource benchmark. This does not emulate egress policy.
import http from 'node:http';
import { execFile } from 'node:child_process';
import { promisify } from 'node:util';
import { once } from 'node:events';
import { randomBytes } from 'node:crypto';
import { readFile } from 'node:fs/promises';
import { Readable } from 'node:stream';
import { pipeline } from 'node:stream/promises';
import { fileURLToPath } from 'node:url';
import { createGateway } from '../gateway.mjs';
import { modelEnvironment } from '../provider.mjs';
const run = promisify(execFile);
const { GVISOR_DIR, EXECD, SHARED_ORIGIN, ISSUER_TOKEN, FIXTURE_CONFIG } = process.env;
const config = JSON.parse(await readFile(FIXTURE_CONFIG, 'utf8'));
const poolToken = randomBytes(32).toString('hex');
const issuedRuns = new Map();
const modelRecipients = 'Local E2E model fixture';
const quote = { modelId:'fixture-catalog-alias', priceVersion:1, policyVersion:'fixture-notice', maxMicropoints:'10000000' };
const image = config.image ?? 'openmuse-agent:1.0.4-local';
const allocations = new Map();
const modelCalls = [];
const deviceChecks = { desktopDirectoryReads: { a: 0, b: 0 }, pairedOpenAttempts: 0 };
const office = config.officeDocumentBase64;
const json = (res, data, status = 200) => {
  res.writeHead(status, { 'content-type': 'application/json' });
  res.end(JSON.stringify(data));
};
const all = async req => {
  const chunks = [];
  for await (const chunk of req) chunks.push(chunk);
  return JSON.parse(Buffer.concat(chunks));
};
const statusPrefix = '/api/openmuse/remote-agent/v1';
const publicModel = '/api/muse/model-platform/v1';
const internalModel = '/internal/model-platform/v1';
const tokenFor = key => config.accounts[key]?.token;
const subjectFor = key => config.accounts[key]?.subject;
const workspaceFor = key => config.accounts[key]?.workspace;
const goTrue = config.goTrueOrigin && new URL(config.goTrueOrigin);
if (goTrue && (goTrue.origin !== 'http://127.0.0.1:9999' || goTrue.href !== goTrue.origin + '/')) {
  throw Error('LOCAL_GOTRUE_REQUIRED');
}

async function authenticatedAccount(authorization) {
  if (!authorization) return;
  if (!goTrue) return ['a', 'b'].find(key => authorization === 'Bearer ' + tokenFor(key));
  const response = await fetch(new URL('/user', goTrue), {
    headers: { authorization }, redirect: 'error', signal: AbortSignal.timeout(5000),
  });
  if (!response.ok) {
    await response.body?.cancel();
    return;
  }
  const { id } = await response.json();
  return ['a', 'b'].find(key => id === subjectFor(key));
}

async function proxyAuth(req, res, url) {
  const path = url.pathname.slice('/gotrue'.length);
  if (!['/settings', '/token', '/user', '/logout'].includes(path)) return json(res, { error: 'not found' }, 404);
  const { authorization } = req.headers;
  const response = await fetch(new URL(path + url.search, goTrue), {
    method: req.method, redirect: 'error', signal: AbortSignal.timeout(10000),
    headers: { 'content-type': 'application/json', ...(authorization && { authorization }) },
    body: req.method === 'POST' && path === '/token' ? JSON.stringify(await all(req)) : undefined,
  });
  res.writeHead(response.status, { 'content-type': 'application/json', 'cache-control': 'no-store' });
  res.end(await response.text());
}

async function handleUpstream(req, res) {
  const url = new URL(req.url, 'http://fixture');
  if (goTrue && url.pathname.startsWith('/gotrue/')) return proxyAuth(req, res, url);
  const key = await authenticatedAccount(req.headers.authorization);
  const profile = key => ({ id: subjectFor(key), email: config.accounts[key].email ?? key + '@example.test', aud: 'authenticated', role: 'authenticated' });
  if (url.pathname === '/gotrue/token' && req.method === 'POST') {
    const input = await all(req);
    const accountKey = ['a', 'b'].find(name => input.email === name + '@example.test' && input.password === config.accounts[name].password ||
      input.refresh_token === config.accounts[name].refresh);
    if (!accountKey) return json(res, { error: 'denied' }, 401);
    return json(res, { access_token: tokenFor(accountKey), refresh_token: config.accounts[accountKey].refresh,
      expires_in: 3600, token_type: 'bearer', user: profile(accountKey) });
  }
  if (url.pathname === '/gotrue/settings') return json(res, { disable_signup: true, mailer_autoconfirm: true });
  if (url.pathname === '/gotrue/user') return key ? json(res, profile(key)) : json(res, { error: 'denied' }, 401);
  if (url.pathname === '/api/workspace') return key
    ? json(res, { code: 0, data: [{ workspace_id: workspaceFor(key), workspace_name: 'Remote Workspace ' + key.toUpperCase(), role: 'Owner' }] })
    : json(res, { code: 401 }, 401);
  if (url.pathname.startsWith('/api/user/verify/') || url.pathname === '/api/user/profile') {
    const pathToken = url.pathname.startsWith('/api/user/verify/') ? url.pathname.slice('/api/user/verify/'.length) : null;
    const verified = key ?? (pathToken && await authenticatedAccount('Bearer ' + decodeURIComponent(pathToken)));
    return verified ? json(res, { code: 0, data: { uuid: subjectFor(verified), email: profile(verified).email, name: verified } }) : json(res, { code: 401 }, 401);
  }
  if (url.pathname === '/api/muse/dsh/sessions') return json(res, { code: 0, data: { items: [] } });
  if (url.pathname === '/api/muse/devices' && req.method === 'GET') {
    if (!key) return json(res, { code: 401 }, 401);
    deviceChecks.desktopDirectoryReads[key]++;
    return json(res, { code: 0, data: [] });
  }
  if (['/v1/account/open', '/v1/pair/open'].includes(url.pathname)) {
    deviceChecks.pairedOpenAttempts++;
    return json(res, { code: 404 }, 404);
  }
  if (url.pathname === '/api/v1/pairing/devices') return json(res, { items: [] });
  if (url.pathname.startsWith(publicModel + '/')) {
    if (!key) return json(res, { code:'UNAUTHENTICATED' }, 401);
    const path=url.pathname.slice(publicModel.length);
    if (path==='/bootstrap') return json(res, { capability:'pilot', defaultModelId:quote.modelId,
      defaultRunMaxMicropoints:quote.maxMicropoints, policy:{version:quote.policyVersion, noticeUrl:'https://notice.example/policy'} });
    if (path==='/models') return json(res, { items:[{ id:quote.modelId, displayName:modelRecipients, status:'available',
      priceVersion:quote.priceVersion, limits:{maxOutputTokens:1024,maxContextTokens:8192} }] });
    if (path==='/wallet/activate'||path==='/consents') return json(res,{});
  }
  if (url.pathname===internalModel+'/cloud/runs') {
    if (!key || req.headers['x-model-platform-pool']!==poolToken) return json(res,{code:'UNAUTHENTICATED'},401);
    const id=randomBytes(16).toString('hex'), token=randomBytes(32).toString('hex');
    const info={run:{id},grant:{token,expiresAt:new Date(Date.now()+900000)}};
    issuedRuns.set(id,info);
    return json(res,info);
  }
  if (url.pathname.startsWith(internalModel+'/runs/') && /\/(finish|revoke)$/.test(url.pathname)) {
    if (req.headers.authorization!=='Bearer '+poolToken) return json(res,{code:'UNAUTHENTICATED'},401);
    issuedRuns.delete(url.pathname.split('/')[5]);
    res.writeHead(204);
    return res.end();
  }
  if (url.pathname === internalModel + '/inference/openai/v1/chat/completions' && req.method === 'POST') {
    if (![...issuedRuns.values()].some(run=>req.headers.authorization==='Bearer '+run.grant.token)) {
      return json(res,{code:'UNAUTHENTICATED'},401);
    }
    const input = await all(req);
    const result = input.messages.at(-1).content;
    const toolResults = input.messages.filter(block => block.role === 'tool');
    let start, delta, reason;
    if (toolResults?.length) {
      const output = JSON.stringify(toolResults);
      const marker = /REMOTE_AGENT_[A-Z]+_OK/.exec(output)?.[0] ?? 'BASH_OUTPUT_MISSING';
      modelCalls.push(marker);
      start = { type: 'text', text: '' };
      delta = { type: 'text_delta', text: marker };
      reason = 'end_turn';
    } else if (JSON.stringify(result).includes('follow-up connectivity check')) {
      start = { type: 'text', text: '' };
      delta = { type: 'text_delta', text: 'REMOTE_AGENT_FOLLOWUP_OK' };
      reason = 'end_turn';
    } else {
      const tool = input.tools.find(tool => tool.function?.name === 'bash' || tool.function?.name.endsWith('__bash')).function;
      const text = JSON.stringify(result);
      const marker = text.includes('tenant-b') ? 'BETA' : 'ALPHA';
      const isolation = marker === 'ALPHA'
        ? 'printf "private-alpha" > sentinel.txt && test -f sentinel.txt'
        : 'test ! -e sentinel.txt';
      const officeCalls = office ? [
        'openmuse inspect "$OPENMUSE_RESOURCE_REF" "$OPENMUSE_REVISION" > /tmp/initial.json',
        `node -e 'const v=require("/tmp/initial.json").value; if(v?.paragraphs?.[0]!=="OpenMuse tenant document")process.exit(1)'`,
        `openmuse replace "$OPENMUSE_RESOURCE_REF" "$OPENMUSE_REVISION" '{"paragraphs":["OFFICE_${marker}_WRITTEN"]}' > /tmp/update.json`,
        `revision="$(node -p 'require("/tmp/update.json").resource.revision')"`,
        'openmuse inspect "$OPENMUSE_RESOURCE_REF" "$revision" > /tmp/updated.json',
        `node -e 'const v=require("/tmp/updated.json").value; if(v?.paragraphs?.[0]!=="OFFICE_${marker}_WRITTEN")process.exit(1)'`,
      ] : [];
      const command = [isolation, ...officeCalls, `printf "REMOTE_AGENT_${marker}_OK\\n"`].join(' && ');
      start = { type: 'tool_use', id: 'tool-' + randomBytes(5).toString('hex'), name: tool.name, input: {} };
      delta = { type: 'input_json_delta', partial_json: JSON.stringify({ command }) };
      reason = 'tool_use';
    }
    const frame = { id:'chatcmpl-'+randomBytes(6).toString('hex'), object:'chat.completion.chunk',
      model:quote.modelId, created:1 };
    const choice = reason==='tool_use' ? { tool_calls:[{
      index:0, id:start.id, type:'function', function:{name:start.name, arguments:delta.partial_json},
    }] } : { content:delta.text };
    const events = [
      {...frame, choices:[{index:0,delta:choice,finish_reason:null}]},
      {...frame, choices:[{index:0,delta:{},finish_reason:reason==='tool_use'?'tool_calls':'stop'}]},
      {...frame, choices:[], usage:{prompt_tokens:30,completion_tokens:16,total_tokens:46}},
      '[DONE]',
    ];
    res.writeHead(200, { 'content-type': 'text/event-stream' });
    return res.end(events.map(event => 'data: ' + (typeof event==='string'?event:JSON.stringify(event)) + '\n\n').join(''));
  }
  if (url.pathname === '/fixture/results') {
    return json(res, { modelCalls, activeContainers: allocations.size, ...deviceChecks });
  }
  if (url.pathname === '/fixture/office-proof' && office) {
    try { return json(res, await verifyOffice()); }
    catch { return json(res, { error: 'OFFICE_PROOF_UNAVAILABLE' }, 409); }
  }
  return json(res, { error: 'not found' }, 404);
}
const upstream = http.createServer((req, res) => {
  handleUpstream(req, res).catch(() => {
    if (!res.headersSent) json(res, { error: 'fixture unavailable' }, 502);
    else res.end();
  });
});
upstream.listen(0, '127.0.0.1');
await once(upstream, 'listening');
const origin = 'http://127.0.0.1:' + upstream.address().port;
const upstreamProxy = http.createServer(async (req, res) => {
  try {
    const match = /^\/s\/([0-9a-f]{64})(\/.*)$/.exec(req.url);
    const allocation = match && allocations.get(match[1]);
    if (!allocation) return json(res, { error: 'gone' }, 404);
    const controller = new AbortController();
    res.on('close', () => controller.abort());
    const response = await fetch(allocation.endpoint + match[2], {
      method: req.method, signal: controller.signal,
      headers: { 'x-execd-access-token': allocation.execdToken,
        authorization: req.headers.authorization, 'content-type': 'application/json' },
      body: req.method === 'POST' ? JSON.stringify(await all(req)) : undefined,
    });
    res.writeHead(response.status, Object.fromEntries(response.headers.entries()));
    if (response.headers.get('content-type')?.startsWith('text/event-stream')) res.flushHeaders();
    await pipeline(Readable.fromWeb(response.body), res);
  } catch {
    if (!res.headersSent) json(res, { error: 'unavailable' }, 502);
    else res.end();
  }
});
upstreamProxy.listen(0, '127.0.0.1');
await once(upstreamProxy, 'listening');
const ingress = 'http://127.0.0.1:' + upstreamProxy.address().port;

function resourceRequest(capability, path, data) {
  return fetch(SHARED_ORIGIN + path, {
    method: data ? 'POST' : 'GET',
    headers: { authorization: 'Bearer ' + capability, 'content-type': 'application/json' },
    body: data ? JSON.stringify(data) : undefined,
    signal: AbortSignal.timeout(5000),
  });
}

async function seedOffice(capability) {
  for (const [account, { workspace }] of Object.entries(config.accounts)) {
    const response = await resourceRequest(capability, '/v1/resources', {
      workspaceId: workspace,
      mediaType: 'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
      contentBase64: office,
    });
    if (response.status === 403) {
      await response.body?.cancel();
      continue;
    }
    if (!response.ok) throw Error('DOCX_FIXTURE_UPLOAD_FAILED');
    return { account, capability, ...((await response.json()).resource) };
  }
  throw Error('DOCX_FIXTURE_WORKSPACE_NOT_FOUND');
}

async function verifyOffice() {
  const records = [...allocations.values()].map(allocation => allocation.document);
  if (records.length !== 2) throw Error('TWO_ACTIVE_LEASES_REQUIRED');
  const evidence = [];
  for (const record of records) {
    const other = records.find(item => item.account !== record.account);
    const path = '/v1/resources/' + record.resourceRef;
    const foreign = await resourceRequest(other.capability, path);
    await foreign.body?.cancel();
    const own = await resourceRequest(record.capability, path);
    if (!own.ok) throw Error('DOCX_FIXTURE_READ_FAILED');
    const { resource, contentBase64 } = await own.json();
    evidence.push({
      account: record.account, revisionChanged: resource.revision !== record.revision,
      crossTenantReadStatus: foreign.status, contentBase64,
    });
  }
  return evidence;
}

let service;
const provider = {
  async create({ leaseRef, capability, sharedEndpoint, brokerEndpoint, brokerToken, modelId, contextWindow, outputLimit, ttlSeconds }) {
    const agentToken = randomBytes(32).toString('hex');
    const execdToken = randomBytes(32).toString('hex');
    const document = office && await seedOffice(capability);
    const environment = {
      AGENT_ACCESS_TOKEN: agentToken, OPENMUSE_CAPABILITY: capability,
      OPENMUSE_ENDPOINT: sharedEndpoint, AGENT_TTL_MS: String(ttlSeconds * 1000),
      ...modelEnvironment({ brokerEndpoint, brokerToken, modelId, contextWindow, outputLimit }),
      EXECD_ACCESS_TOKEN: execdToken, OM_PROBE_EXECD: '1',
      ...(document && { OPENMUSE_RESOURCE_REF: document.resourceRef, OPENMUSE_REVISION: document.revision }),
    };
    const lifecycle = [
      'run', '-d', '--name', 'om-remote-' + leaseRef.slice(0, 12),
      '--platform', 'linux/arm64', '--memory', '512m', '--memory-swap', '512m',
      '--cpus', '1', '--pids-limit', '256', '-p', '127.0.0.1::44772', '--privileged',
      '-v', GVISOR_DIR + ':/opt/gvisor:ro', '-v', EXECD + ':/opt/execd:ro',
      '-v', fileURLToPath(new URL('../benchmarks/oci-probe.mjs', import.meta.url)) + ':/opt/oci-probe.mjs:ro',
      ...Object.keys(environment).flatMap(key => ['-e', key]),
      '--user', '0', '--entrypoint', 'node', image, '/opt/oci-probe.mjs',
    ];
    const { stdout: id } = await run('docker', lifecycle, { env: { PATH:process.env.PATH, ...environment } });
    try {
      const { stdout: address } = await run('docker', ['port', id.trim(), '44772/tcp']);
      allocations.set(leaseRef, { id: id.trim(), execdToken, document, endpoint: 'http://' + address.trim() + '/proxy/8080' });
      return { sandboxId: leaseRef, endpoint: ingress + '/s/' + leaseRef, headers: { authorization: 'Bearer ' + agentToken } };
    } catch (error) {
      await run('docker', ['rm', '-f', id.trim()]);
      throw error;
    }
  },
  async delete(ref) {
    const allocation = allocations.get(ref);
    if (allocation) await run('docker', ['rm', '-f', allocation.id]);
    allocations.delete(ref);
  },
};
const gatewayPort = config.port;
const brokerPort = config.brokerPort;
service = createGateway({
  cloudOrigin: origin, sharedOrigin: SHARED_ORIGIN, issuerToken: ISSUER_TOKEN,
  agentSharedOrigin: SHARED_ORIGIN.replace('127.0.0.1', 'host.docker.internal'),
  brokerOrigin: 'http://host.docker.internal:' + brokerPort, modelPlatformOrigin: origin,
  modelPlatformPoolToken: poolToken, endpointOrigins: [ingress],
  allowedOrigins: ['http://localhost:' + gatewayPort, 'http://127.0.0.1:' + gatewayPort],
  taskDatabase: config.taskDatabase,
  ttlSeconds: 900,
}, provider);
service.gateway.listen(0, '127.0.0.1');
service.broker.listen(brokerPort, '127.0.0.1');
await once(service.gateway, 'listening');
const router = http.createServer(async (req, res) => {
  try {
    const url = req.url.startsWith(statusPrefix) ? 'http://127.0.0.1:' + service.gateway.address().port : origin;
    const controller = new AbortController();
    res.on('close', () => controller.abort());
    const headers = { ...req.headers };
    delete headers.host;
    delete headers['content-length'];
    delete headers['transfer-encoding'];
    delete headers.connection;
    const response = await fetch(url + req.url, { method: req.method, headers,
      body: req.method === 'POST' ? JSON.stringify(await all(req)) : undefined, signal: controller.signal });
    res.writeHead(response.status, Object.fromEntries(response.headers.entries()));
    if (response.headers.get('content-type')?.startsWith('text/event-stream')) res.flushHeaders();
    if (response.body) await pipeline(Readable.fromWeb(response.body), res);
    else res.end();
  } catch {
    if (!res.headersSent) json(res, { error: 'unavailable' }, 502);
    else res.end();
  }
});
router.listen(gatewayPort, '127.0.0.1');
await once(router, 'listening');
console.log('fixture listening on ' + gatewayPort);
for (const signal of ['SIGINT', 'SIGTERM']) process.once(signal, async () => {
  await service.close();
  router.closeAllConnections();
  router.close();
  upstream.close();
  upstreamProxy.closeAllConnections();
  upstreamProxy.close();
});
