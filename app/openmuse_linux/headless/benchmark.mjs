// Real-service capacity characterization. Credentials and synthetic fixtures are
// provided outside the repository; no model or sandbox is mocked by this runner.
import { readFile, writeFile, appendFile, readdir, mkdir } from 'node:fs/promises';
import { execFile } from 'node:child_process';
import { promisify } from 'node:util';
import { createHash } from 'node:crypto';
import { performance } from 'node:perf_hooks';

const exec = promisify(execFile);
const [accountsFile, outputDirectory, levels = '1,2,4,6,8'] = process.argv.slice(2);
if (!accountsFile || !outputDirectory) throw Error('Usage: node benchmark.mjs ACCOUNTS OUTPUT [LEVELS]');
const input = JSON.parse(await readFile(accountsFile, 'utf8'));
const origin = input.origin;
const apiPrefix = '/api/openmuse/remote-agent/v1';
const accounts = Object.entries(input.accounts).map(([label, value]) => ({ label, ...value }));
const warmRounds = Number(process.env.WARM_ROUNDS ?? 5);
if (!Number.isInteger(warmRounds) || warmRounds < 1 || warmRounds > 20) throw Error('INVALID_WARM_ROUNDS');
await mkdir(outputDirectory, { recursive: true, mode: 0o700 });
const results = [], stages = [], phases = [], allocations = new Map();
const sleep = ms => new Promise(resolve => setTimeout(resolve, ms));
const timestamp = () => new Date().toISOString();
let currentStage = 'baseline', sampling = true;

async function api(account, path, body, method = body === undefined ? 'GET' : 'POST') {
  const response = await fetch(origin + path, {
    method, redirect: 'error', signal: AbortSignal.timeout(100000),
    headers: { 'content-type': 'application/json', ...(account?.token ? { authorization: `Bearer ${account.token}` } : {}) },
    ...(body === undefined ? {} : { body: JSON.stringify(body) }),
  });
  const value = await response.json();
  if (!response.ok) throw Object.assign(Error(`HTTP_${response.status}:${value.error ?? 'request'}`), { status: response.status });
  return value;
}

async function sample() {
  const memory = Object.fromEntries([...((await readFile('/proc/meminfo', 'utf8')).matchAll(/^(\w+):\s+(\d+)/gm))].map(m => [m[1], Number(m[2])]));
  const cpu = (await readFile('/proc/stat', 'utf8')).split('\n')[0].trim().split(/\s+/).slice(1).map(Number);
  let rssKiB = 0, pssKiB = 0, processCount = 0;
  for (const pid of await readdir('/proc')) {
    if (!/^\d+$/.test(pid) || Number(pid) === process.pid) continue;
    try {
      const comm = (await readFile(`/proc/${pid}/comm`, 'utf8')).trim();
      if (!/^(node|runsc|python|opensandbox)/.test(comm)) continue;
      const m = await readFile(`/proc/${pid}/smaps_rollup`, 'utf8');
      rssKiB += Number(/^Rss:\s+(\d+)/m.exec(m)?.[1] ?? 0);
      pssKiB += Number(/^Pss:\s+(\d+)/m.exec(m)?.[1] ?? 0);
      processCount++;
    } catch { /* A process can exit between directory and smaps reads. */ }
  }
  const containers = [];
  const { stdout } = await exec('docker', ['ps', '-q'], { timeout: 10000 });
  for (const id of stdout.trim().split('\n').filter(Boolean)) {
    const { stdout: inspected } = await exec('docker', ['inspect', id], { timeout: 10000 });
    const d = JSON.parse(inspected)[0];
    const paths = [`/sys/fs/cgroup/system.slice/docker-${d.Id}.scope`, `/sys/fs/cgroup/docker/${d.Id}`];
    const c = { id: d.Id.slice(0, 12), name: d.Name, runtime: d.HostConfig.Runtime, memoryLimitBytes: d.HostConfig.Memory, cpuLimit: d.HostConfig.NanoCpus / 1e9 };
    for (const path of paths) {
      try {
        c.memoryCurrentBytes = Number((await readFile(path + '/memory.current', 'utf8')).trim());
        try { c.memoryPeakBytes = Number((await readFile(path + '/memory.peak', 'utf8')).trim()); } catch {}
        c.cpuStat = (await readFile(path + '/cpu.stat', 'utf8')).trim();
        c.memoryEvents = (await readFile(path + '/memory.events', 'utf8')).trim();
        break;
      } catch {}
    }
    containers.push(c);
  }
  return { at: timestamp(), stage: currentStage, memAvailableKiB: memory.MemAvailable, swapFreeKiB: memory.SwapFree,
    cpuTicks: cpu, selectedProcessRssKiB: rssKiB, selectedProcessPssKiB: pssKiB, selectedProcessCount: processCount, containers };
}
const sampler = (async () => {
  while (sampling) {
    try { await appendFile(outputDirectory + '/resources.jsonl', JSON.stringify(await sample()) + '\n'); }
    catch (error) { await appendFile(outputDirectory + '/sampling-errors.jsonl', JSON.stringify({ at: timestamp(), error: error.message }) + '\n'); }
    await sleep(2000);
  }
})();

async function record(value) {
  results.push(value);
  await appendFile(outputDirectory + '/requests.jsonl', JSON.stringify(value) + '\n');
  console.log(JSON.stringify(value));
}
async function allocate(account, concurrency) {
  const started = performance.now();
  try {
    const task = await api(account, apiPrefix + '/tasks', { workspaceId: account.workspace });
    const created = await api(account, apiPrefix + '/leases', { workspaceId: account.workspace, taskId: task.id, recipient: account.recipient, managedQuote: account.managedQuote });
    const lease = { account, taskId: task.id, leaseRef: created.leaseRef, cursor: 0 };
    allocations.set(account.label, lease);
    await record({ at: timestamp(), concurrency, workload: 'cold-allocation', account: account.label, ok: true, milliseconds: performance.now() - started });
    return lease;
  } catch (error) {
    await record({ at: timestamp(), concurrency, workload: 'cold-allocation', account: account.label, ok: false, status: error.status, error: error.message, milliseconds: performance.now() - started });
    return null;
  }
}
async function turn(lease, concurrency, workload, text, expected, requireTool = false) {
  const started = performance.now(), events = [], calls = new Map();
  let firstTextMs, done = false, output = '', toolFailures = 0;
  try {
    await api(lease.account, `${apiPrefix}/leases/${lease.leaseRef}/prompt`, { text });
    const deadline = performance.now() + 240000;
    while (!done && performance.now() < deadline) {
      const controller = new AbortController();
      const response = await fetch(`${origin}${apiPrefix}/leases/${lease.leaseRef}/events?after=${lease.cursor}`, {
        headers: { authorization: `Bearer ${lease.account.token}` }, signal: AbortSignal.any([controller.signal, AbortSignal.timeout(35000)]),
      });
      if (!response.ok) throw Error('EVENT_HTTP_' + response.status);
      let pending = '';
      const decoder = new TextDecoder();
      try {
        for await (const chunk of response.body) {
          pending += decoder.decode(chunk, { stream: true });
          const lines = pending.split('\n'); pending = lines.pop();
          for (const line of lines) {
            if (!line.startsWith('data: ')) continue;
            const event = JSON.parse(line.slice(6));
            if (event.seq <= lease.cursor) continue;
            lease.cursor = event.seq;
            const elapsed = performance.now() - started;
            events.push({ milliseconds: elapsed, ...event });
            if (event.method === 'assistant.text') { firstTextMs ??= elapsed; output += event.params.text; }
            if (event.method === 'tool.call') calls.set(event.params.callId, { name: event.params.name, startedMs: elapsed });
            if (event.method === 'tool.result') { const call = calls.get(event.params.callId); if (call) call.durationMs = elapsed - call.startedMs; if (event.params.failed) toolFailures++; }
            if (event.method === 'session.idle') done = true;
            if (['turn.failed', 'lease.closed'].includes(event.method)) throw Error(event.method);
          }
          if (done) break;
        }
      } finally {
        // Finish the async iterator before aborting its transport. Aborting
        // inside the loop would turn a successful idle event into AbortError.
        await response.body?.cancel().catch(() => {});
        controller.abort();
      }
    }
    if (!done) throw Error('TURN_TIMEOUT');
    if (!output.includes(expected)) throw Error('EXPECTED_REPLY_MISSING');
    if (requireTool && (!calls.size || toolFailures)) throw Error('TOOL_MISSING_OR_FAILED');
    if (workload === 'bash-cpu') {
      const commands = events.filter(e => e.method === 'tool.call').map(e => e.params.text).join('\n');
      const outputs = events.filter(e => e.method === 'tool.result').map(e => e.params.text).join('\n');
      const digest = createHash('sha256').update(Buffer.alloc(1048576, 7)).digest('hex');
      if (!commands.includes('12000') || !commands.includes('Buffer.alloc') || !outputs.includes(digest) ||
          !outputs.includes(`CN_PRIVATE_${lease.account.label}_${concurrency}`)) throw Error('CPU_WORKLOAD_NOT_VERIFIED');
    }
    await appendFile(outputDirectory + '/events.jsonl', JSON.stringify({ concurrency, workload, account: lease.account.label, taskId: lease.taskId, events }) + '\n');
    await record({ at: timestamp(), concurrency, workload, account: lease.account.label, ok: true, milliseconds: performance.now() - started, firstTextMs, tools: [...calls.values()] });
  } catch (error) {
    await appendFile(outputDirectory + '/events.jsonl', JSON.stringify({ concurrency, workload, account: lease.account.label, taskId: lease.taskId, events }) + '\n');
    await record({ at: timestamp(), concurrency, workload, account: lease.account.label, ok: false, error: error.message, milliseconds: performance.now() - started, firstTextMs, tools: [...calls.values()] });
  }
}
async function release(lease) {
  try { await api(lease.account, `${apiPrefix}/leases/${lease.leaseRef}`, undefined, 'DELETE'); }
  catch (error) { if (![404, 410].includes(error.status)) throw error; }
  allocations.delete(lease.account.label);
}
async function batch(concurrency, workload, jobs) {
  const start = performance.now(), before = results.length;
  await Promise.all(jobs);
  const durationMs = performance.now() - start;
  const completed = results.slice(before).filter(r => r.ok).length;
  phases.push({ concurrency, workload, requests: jobs.length, completed, durationMs, completedPerMinute: completed * 60000 / durationMs });
}
async function officeFixture(account) {
  if (!input.fixtureSharedConfig || !input.fixtureDocumentBase64) return;
  const config = JSON.parse(await readFile(input.fixtureSharedConfig, 'utf8'));
  const root = 'http://' + config.listen;
  async function call(path, token, body) {
    const response = await fetch(root + path, { method: 'POST', signal: AbortSignal.timeout(15000),
      headers: { authorization: `Bearer ${token}`, 'content-type': 'application/json' }, body: JSON.stringify(body) });
    if (!response.ok) throw Error('FIXTURE_HTTP_' + response.status);
    return response.json();
  }
  const lease = await call('/internal/v1/leases', config.leaseIssuerToken, {
    tenantId: createHash('sha256').update('openmuse-agent:' + account.subject).digest('hex'), workspaceId: account.workspace, ttlMs: 60000,
  });
  try {
    account.office = (await call('/v1/resources', lease.capability, { workspaceId: account.workspace,
      mediaType: 'application/vnd.openxmlformats-officedocument.wordprocessingml.document', contentBase64: input.fixtureDocumentBase64 })).resource;
  } finally { await call('/internal/v1/leases/' + lease.leaseRef + '/release', config.leaseIssuerToken, {}); }
}

try {
  for (const account of accounts) {
    const session = await api(null, '/gotrue/token?grant_type=password', { email: account.email, password: account.password });
    account.token = session.access_token;
    const info = await api(account, apiPrefix + '/workspaces');
    account.recipient = info.recipient;
    account.managedQuote = info.managedQuote;
  }
  await sleep(5000);
  for (const concurrency of levels.split(',').map(Number)) {
    if (!Number.isInteger(concurrency) || concurrency < 1 || concurrency > accounts.length) throw Error('INVALID_LEVEL');
    currentStage = `${concurrency}:fixture-setup`;
    for (const account of accounts.slice(0, concurrency)) await officeFixture(account);
    const stageStart = performance.now(); currentStage = `${concurrency}:cold`;
    const leases = (await Promise.all(accounts.slice(0, concurrency).map(a => allocate(a, concurrency)))).filter(Boolean);
    if (concurrency === 8 && accounts.length > 8 && leases.length === 8) {
      const extra = accounts[8]; let status, overflow;
      const task = await api(extra, apiPrefix + '/tasks', { workspaceId: extra.workspace });
      try { overflow = await api(extra, apiPrefix + '/leases', { workspaceId: extra.workspace, taskId: task.id, recipient: extra.recipient, managedQuote: extra.managedQuote }); status = 201; }
      catch (error) { status = error.status; }
      if (overflow) await api(extra, `${apiPrefix}/leases/${overflow.leaseRef}`, undefined, 'DELETE');
      await record({ at: timestamp(), concurrency, workload: 'ninth-tenant-capacity', status, ok: status === 429 });
    }
    for (let round = 0; round < warmRounds; round++) {
      currentStage = `${concurrency}:warm-${round}`;
      await batch(concurrency, 'warm-chat', leases.map(l => turn(l, concurrency, 'warm-chat', `Reply exactly CN_CHAT_${concurrency}_${round}. Do not call tools.`, `CN_CHAT_${concurrency}_${round}`)));
    }
    currentStage = `${concurrency}:bash`;
    await batch(concurrency, 'bash-cpu', leases.map(l => {
      const marker = `CN_PRIVATE_${l.account.label}_${concurrency}`;
      const js = `const c=require('crypto'),f=require('fs'),b=Buffer.alloc(1048576,7);let h;for(let i=0;i<12000;i++)h=c.createHash('sha256').update(b).digest('hex');f.writeFileSync('sentinel.txt','${marker}');console.log(h);console.log(f.readFileSync('sentinel.txt','utf8'))`;
      return turn(l, concurrency, 'bash-cpu', `Use Bash to run this exact command: node -e ${JSON.stringify(js)} . Check it prints ${marker}, then reply CN_BASH_OK.`, 'CN_BASH_OK', true);
    }));
    currentStage = `${concurrency}:office`;
    await batch(concurrency, 'office-docx', leases.filter(l => l.account.office).map(l => {
      const a = l.account;
      return turn(l, concurrency, 'office-docx', `Use Bash: openmuse inspect ${a.office.resourceRef} ${a.office.revision}; openmuse replace ${a.office.resourceRef} ${a.office.revision} '{"paragraphs":["CN_OFFICE_VERIFIED"]}'. Inspect the new revision returned by replace. Reply CN_OFFICE_OK.`, 'CN_OFFICE_OK', true);
    }));
    for (const l of leases) {
      if (!l.account.office) continue;
      try {
        const preview = await api(l.account, `${apiPrefix}/tasks/${l.taskId}/resources/${l.account.office.resourceRef}`);
        if (!JSON.stringify(preview.paragraphs).includes('CN_OFFICE_VERIFIED')) throw Error('PREVIEW_CONTENT_MISMATCH');
        await record({ at: timestamp(), concurrency, workload: 'office-preview', account: l.account.label, ok: true });
      } catch (error) { await record({ at: timestamp(), concurrency, workload: 'office-preview', account: l.account.label, ok: false, error: error.message }); }
    }
    if (leases.length > 1) {
      for (const [caller, owner] of [[leases[0], leases[1]], [leases[1], leases[0]]]) {
        let status;
        try { await api(caller.account, `${apiPrefix}/tasks/${owner.taskId}`); status = 200; } catch (error) { status = error.status; }
        await record({ at: timestamp(), concurrency, workload: 'cross-tenant-task', account: caller.account.label, status, ok: status === 404 });
      }
    }
    if (concurrency === 1) {
      const l = leases[0];
      currentStage = '1:idle-recycle';
      const idleStart = performance.now();
      let expired = false;
      while (performance.now() - idleStart < 125000 && l) {
        await sleep(3000);
        const t = await api(l.account, `${apiPrefix}/tasks/${l.taskId}`);
        if (!t.activeLeaseRef) { expired = true; break; }
      }
      await record({ at: timestamp(), concurrency, workload: 'idle-recycle', ok: expired, milliseconds: performance.now() - idleStart });
    }
    currentStage = `${concurrency}:cleanup`;
    await Promise.all(leases.map(release));
    await sleep(4000);
    const stageResults = results.filter(r => r.concurrency === concurrency);
    stages.push({ concurrency, allocated: leases.length, durationMs: performance.now() - stageStart, completedTurns: stageResults.filter(r => r.ok && ['warm-chat','bash-cpu','office-docx'].includes(r.workload)).length });
    await writeFile(outputDirectory + '/progress.json', JSON.stringify({ stages, phases, results }, null, 2));
  }
} finally {
  currentStage = 'final-cleanup';
  await Promise.allSettled([...allocations.values()].map(release));
  await sleep(4000); sampling = false; await sampler;
  await writeFile(outputDirectory + '/result.json', JSON.stringify({ schema: 'openmuse.real-capacity/1', capturedAt: timestamp(), origin,
    scope: 'Domestic HTTPS ingress over VPC from benchmark host; excludes Mobile/Web rendering and WAN latency. Actual account authorization, model, runsc and tools. No mock.',
    sourceHash: createHash('sha256').update(await readFile(new URL(import.meta.url))).digest('hex'), stages, phases, results }, null, 2));
}
