// One lease, one sdk-minimal child, one session. Run ONLY inside an isolated sandbox.
import http from 'node:http';
import { spawn } from 'node:child_process';
import { createInterface } from 'node:readline';
import { mkdir, mkdtemp, rm, writeFile } from 'node:fs/promises';
import { rmSync } from 'node:fs';
import { timingSafeEqual, randomUUID } from 'node:crypto';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
const contextModule = fileURLToPath(new URL(import.meta.url.startsWith('file:///opt/openmuse/')
  ? './turn_inputs.mjs' : '../../../third_party/dsh/plugins/openmuse-dsh-bridge/lib/turn_inputs.mjs', import.meta.url));
const { TurnInputs } = await import(contextModule);
const inbox = new TurnInputs();
const token = process.env.AGENT_ACCESS_TOKEN;
if (!token || token.length < 32 || !process.env.DSH_BIN) throw Error('AGENT_CONFIG_REQUIRED');
const workspace = process.env.AGENT_WORKSPACE || '/workspace';
await mkdir(workspace, { recursive: true, mode: 0o700 });
const dshHome = `${workspace}/.dsh`;
const model = process.env.OPENMUSE_MODEL_ALIAS;
const contextWindow = Number(process.env.OPENMUSE_MODEL_CONTEXT);
const maxTokens = Number(process.env.OPENMUSE_MODEL_OUTPUT);
const provider = 'openmuse-managed';
const broker = new URL(process.env.OPENMUSE_MODEL_BROKER);
if (!['http:', 'https:'].includes(broker.protocol) || broker.username || broker.password ||
    broker.search || broker.hash || !/^[a-f0-9]{64}$/.test(process.env.OPENMUSE_MODEL_TOKEN ?? '') ||
    !/^[a-zA-Z0-9][a-zA-Z0-9_.-]{0,95}$/.test(model ?? '') ||
    !Number.isSafeInteger(contextWindow) || !Number.isSafeInteger(maxTokens) ||
    maxTokens < 1 || contextWindow <= maxTokens) throw Error('MODEL_BROKER_CONFIG_INVALID');
const modelDir = await mkdtemp(join(tmpdir(), 'openmuse-runtime-'));
const patch = join(modelDir, 'runtime.patch.yml');
try {
  await writeFile(patch, JSON.stringify([{ insert: [{
    id: 'llm-pi-ai', name: '@deepseek-ai/dsh-llm-pi-ai', config: { providers: {
      [provider]: {
        api: 'openai-completions', apiKeyEnv: 'OPENMUSE_MODEL_TOKEN',
        baseURL: broker.href.replace(/\/$/, '') + '/v1',
        models: [{ id: model, contextWindow, maxTokens,
          // The managed catalog supplies an alias. The platform also validates
          // the resolved upstream model before accepting any image block.
          ...(['deepseek-v4.1-flash', 'cloud-flash'].includes(model) ? {input:['text','image']} : {}),
        }],
        compat: { maxTokensField: 'max_tokens' },
      },
    } },
  },{id:'openmuse-turn-inputs',name:contextModule}] }]), { mode: 0o600, flag: 'wx' });
} catch (error) {
  await rm(modelDir, { recursive: true, force: true });
  throw error;
}
const args = [process.env.DSH_BIN, '--profile', 'sdk-minimal', '--patch', patch];
const sessionId = randomUUID();
const child = spawn(process.execPath, args, { cwd: workspace, detached: true, stdio: ['pipe', 'pipe', 'pipe', 'ipc'], env: { ...process.env, HOME: workspace, DSH_HOME: dshHome, DSH_TELEMETRY_DISABLED: '1' } });
process.on('exit', () => rmSync(modelDir, { recursive: true, force: true }));
let attachmentTurn = false;
// The SDK process receives only a bounded, ephemeral overlay. Never put file
// text into the persisted user prompt. Require acknowledgement before dispatch.
function setTurnContext(context) {
  return new Promise((resolve,reject)=>{
    const id=randomUUID();
    const timer=setTimeout(()=>done(Error('CONTEXT_TIMEOUT')),3000);
    function done(error) {
      clearTimeout(timer);
      child.off('message',ack);
      if(error) reject(error); else resolve();
    }
    function ack(message) { if(message?.turnContextAck===id) done(); }
    child.on('message',ack);
    child.send({turnContext:{id,sessionId,context}},error=>{if(error) done(error);});
  });
}
let nextId = 0, ready = false, stopped = false, active = false, activity = Date.now(), eventSeq = 0, eventBytes = 0, prompts = 0;
const pending = new Map(), events = [], streams = new Set();
function emit(frame) {
  const event = { seq: ++eventSeq, ...frame }; const text = JSON.stringify(event); const bytes = Buffer.byteLength(text);
  if (bytes > 256 * 1024) { stop('EVENT_TOO_LARGE'); return; }
  events.push({ event, text, bytes }); eventBytes += bytes;
  while (events.length > 256 || eventBytes > 1024 * 1024) eventBytes -= events.shift().bytes;
  for (const stream of streams) if (!stream.write(`id: ${event.seq}\ndata: ${text}\n\n`)) { streams.delete(stream); stream.end(); }
}
function rpc(method, params, timeoutMs = 15000) {
  return new Promise((resolve, reject) => {
    const id = ++nextId;
    const timer = setTimeout(() => { pending.delete(id); reject(Error('DSH_TIMEOUT')); }, timeoutMs);
    pending.set(id, { resolve, reject, timer });
    child.stdin.write(JSON.stringify({ jsonrpc: '2.0', id, method, params }) + '\n', error => { if (error) { clearTimeout(timer); pending.delete(id); reject(error); } });
  });
}
let lineBytes = 0;
child.stdout.on('data', chunk => { lineBytes += chunk.length; if (lineBytes > 2 * 1024 * 1024) stop('PROTOCOL_LIMIT'); if (chunk.includes(10)) lineBytes = 0; });
createInterface({ input: child.stdout }).on('line', line => {
  try {
    const frame = JSON.parse(line);
    if (frame.id !== undefined) { const waiter = pending.get(frame.id); if (waiter) { clearTimeout(waiter.timer); pending.delete(frame.id); frame.error ? waiter.reject(Error('DSH_RPC_ERROR')) : waiter.resolve(frame.result); } }
    else {
      if (frame.method === 'session.status') { const status = frame.params?.status; if (status === 'idle' || status?.type === 'idle' || status?.status === 'idle') { inbox.finish(sessionId); active = false; activity = Date.now(); } }
      if (attachmentTurn) frame.attachmentTurn = true;
      emit(frame);
      if (!active) attachmentTurn = false;
    }
  } catch { stop('PROTOCOL_INVALID'); }
});
// Do not relay stderr: upstream may include user content or credentials.
child.stderr.resume();
function stop(reason) {
  if (stopped) return; stopped = true; ready = false; inbox.close();
  // Fixed lifecycle reason only; never log upstream stderr, prompts or secrets.
  process.stderr.write(JSON.stringify({ event: 'agent.closed', reason }) + '\n');
  try { process.kill(-child.pid, 'SIGKILL'); } catch {}
  for (const waiter of pending.values()) { clearTimeout(waiter.timer); waiter.reject(Error(reason)); } pending.clear();
  emit({ method: 'lease.closed', params: { reason } });
  for (const stream of streams) stream.end(); streams.clear();
  server.close(); setTimeout(() => process.exit(reason === 'DSH_EXIT' ? 1 : 0), 100).unref();
}
child.on('error', () => stop('DSH_START_FAILED')); child.on('exit', () => stop('DSH_EXIT'));
// OpenSandbox's server proxy strips Authorization as a sensitive control header.
// A dedicated internal header carries the same per-agent secret through it.
const authorized = req => { const candidate = Buffer.from(req.headers['x-openmuse-agent-token'] || (req.headers.authorization || '').replace(/^Bearer /, '')); const expected = Buffer.from(token); return candidate.length === expected.length && timingSafeEqual(candidate, expected); };
const send = (res, status, value) => { res.writeHead(status, { 'content-type': 'application/json', 'cache-control': 'no-store' }); res.end(JSON.stringify(value)); };
const server = http.createServer(async (req, res) => {
  if (req.url === '/health' && req.method === 'GET') return send(res, ready ? 200 : 503, { ready, profile: 'sdk-minimal', version: '1.0.4' });
  if (!authorized(req)) return send(res, 401, { error: 'UNAUTHENTICATED' });
  if (stopped) return send(res, 410, { error: 'LEASE_CLOSED' });
  if (req.url?.startsWith('/v1/events') && req.method === 'GET') {
    const since = Number(new URL(req.url, 'http://local').searchParams.get('after') || req.headers['last-event-id'] || 0);
    if (!Number.isSafeInteger(since) || since < 0) return send(res, 400, { error: 'INVALID_CURSOR' });
    if (events.length && since && since < events[0].event.seq - 1) return send(res, 409, { error: 'CURSOR_EXPIRED' });
    if (streams.size >= 4) return send(res, 429, { error: 'STREAM_LIMIT' });
    res.writeHead(200, { 'content-type': 'text/event-stream', 'cache-control': 'no-store' });
    res.flushHeaders();
    for (const entry of events) if (entry.event.seq > since) res.write(`id: ${entry.event.seq}\ndata: ${entry.text}\n\n`);
    streams.add(res); res.on('close', () => streams.delete(res)); return;
  }
  if (req.url === '/v1/cancel' && req.method === 'POST') { send(res, 202, { state: 'closing' }); stop('CANCELLED'); return; }
  if (req.url?.startsWith('/v1/attachments/')) {
    if (active && req.method !== 'GET') return send(res,409,{error:'BUSY'});
    activity = Date.now();
    return inbox.route(sessionId,sessionId,req.url.slice('/v1/attachments'.length),req,(status,value)=>send(res,status,value));
  }
  if (req.url !== '/v1/prompt' || req.method !== 'POST') return send(res, 404, { error: 'NOT_FOUND' });
  if (!ready || active) return send(res, 409, { error: 'AGENT_BUSY_OR_STARTING' });
  if (prompts >= 64) return send(res, 429, { error: 'LEASE_PROMPT_LIMIT' });
  let body = ''; active = true;
  try {
    for await (const chunk of req) { body += chunk; if (Buffer.byteLength(body) > 64 * 1024) { send(res, 413, { error: 'INPUT_TOO_LARGE' }); active = false; return; } }
    const input = JSON.parse(body);
    if (Object.keys(input).some(key => !['text','batchId'].includes(key)) || typeof input.text !== 'string' || !input.text.trim()) throw Error('INVALID_PROMPT');
    activity = Date.now();
    let dispatched = false;
    const dispatch = async (paths,context) => {
      dispatched = true;
      attachmentTurn = paths.length > 0;
      if (attachmentTurn) await setTurnContext(context);
      prompts++;
      return rpc('session/prompt', { sessionId, contentBlocks:[{ type:'text', text:input.text }] });
    };
    const receipt = input.batchId===undefined ? await dispatch([]) :
      await inbox.submit(sessionId,sessionId,input.batchId,input.text,dispatch);
    if (!dispatched) active = false;
    send(res,202,receipt);
  } catch {
    if (attachmentTurn) stop('ATTACHMENT_DISPATCH_FAILED');
    active = false; if (!res.headersSent) send(res, 400, { error: 'INVALID_PROMPT_OR_RPC_FAILURE' }); }
});
server.requestTimeout = 10000; server.headersTimeout = 10000;
const ttl = Math.min(900000, Math.max(1000, Number(process.env.AGENT_TTL_MS || 900000)));
const idle = Math.min(ttl, Math.max(1000, Number(process.env.AGENT_IDLE_MS || 90000)));
setTimeout(() => stop('TTL_EXPIRED'), ttl).unref();
setInterval(() => { if (!active && Date.now() - activity > idle) stop('IDLE_EXPIRED'); }, 1000).unref();
for (const signal of ['SIGINT', 'SIGTERM']) process.on(signal, () => stop('SIGNAL'));
await new Promise(resolve => server.listen(Number(process.env.AGENT_PORT || 8080), '0.0.0.0', resolve));
try {
  // Measured gVisor/systrap cold initialization can exceed 15 seconds on 1 CPU.
  // Keep the startup budget bounded separately from subsequent RPC requests.
  await rpc('initialize', { cwd: workspace, provider, model, maxTokens }, 60000);
  ready = true; emit({ method: 'lease.ready', params: { profile: 'sdk-minimal', sessionId } });
} catch { stop('INITIALIZE_FAILED'); }
