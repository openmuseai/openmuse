import assert from 'node:assert/strict';
import { once } from 'node:events';
import { mkdtemp, rm } from 'node:fs/promises';
import http from 'node:http';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';
import { createGateway } from '../gateway.mjs';
import { TaskStore } from '../task-store.mjs';

const workspaceId = '10000000-0000-0000-0000-000000000001';
const ref = 'e'.repeat(64);
const quote = { modelId: 'fixture', policyVersion: 'v1', priceVersion: 2, maxMicropoints: '5000000' };
const pool = 'p'.repeat(64);
const listen = async server => {
  server.listen(0, '127.0.0.1');
  await once(server, 'listening');
  return 'http://127.0.0.1:' + server.address().port;
};
async function until(predicate) {
  for (let n = 0; n < 200 && !predicate(); n++) await new Promise(resolve => setTimeout(resolve, 10));
  assert.ok(predicate(), 'Timed out waiting for gateway cleanup');
}

async function fixture(t, { failCreate = false, failClose = 0, dropFirst = false } = {}) {
  const dir = await mkdtemp(join(tmpdir(), 'lease-recovery-'));
  const taskDatabase = join(dir, 'tasks.sqlite');
  const state = { issued: 0, requests: [], shared: 0, deleted: 0, attempts: [], failClose };
  const upstream = http.createServer(async (req, res) => {
    const json = (data, status = 200) => {
      res.writeHead(status, { 'content-type': 'application/json' });
      res.end(JSON.stringify(data));
    };
    if (req.url === '/gotrue/user') return json({ role: 'authenticated', id: workspaceId });
    if (req.url.startsWith('/api/workspace')) return json({ code: 0, data: [
      { workspace_id: workspaceId, workspace_name: 'test', role: 'Owner' },
    ] });
    if (req.url.endsWith('/bootstrap')) return json({
      capability: 'pilot', defaultModelId: quote.modelId, defaultRunMaxMicropoints: quote.maxMicropoints,
      policy: { version: quote.policyVersion, noticeUrl: 'https://notice.example/policy' },
    });
    if (req.url.endsWith('/models')) return json({ items: [{
      id: quote.modelId, displayName: 'Test', status: 'available', priceVersion: quote.priceVersion,
      limits: { maxOutputTokens: 256, maxContextTokens: 2048 },
    }] });
    if (req.url.endsWith('/consents') || req.url.endsWith('/wallet/activate')) return json({});
    if (req.url === '/internal/v1/leases') return json({
      leaseRef: ref, capability: 'c'.repeat(64), expiresAtMs: Date.now() + 60000,
    });
    if (req.url.endsWith('/release')) { state.shared++; res.writeHead(204); return res.end(); }
    if (req.url.endsWith('/cloud/runs')) {
      let body = '';
      for await (const part of req) body += part;
      state.requests.push([req.headers['idempotency-key'], JSON.parse(body).quote.clientTaskId]);
      if (state.requests.length === 1) state.issued++;
      if (state.requests.length === 1 && dropFirst) return res.destroy();
      return json({ run: { id: 'run-1' }, grant: { token: 'g'.repeat(64), expiresAt: new Date(Date.now() + 60000) } });
    }
    if (req.url.startsWith('/internal/model-platform/v1/runs/')) {
      assert.equal(req.headers.authorization, 'Bearer ' + pool);
      let body = '';
      for await (const part of req) body += part;
      assert.deepEqual(JSON.parse(body), { leaseId: ref });
      state.attempts.push(req.url.split('/').slice(-2).join('/'));
      if (state.attempts.length <= state.failClose) return json({}, 503);
      res.writeHead(204);
      return res.end();
    }
    if (req.url === '/health') return json({ ready: true });
    return json({}, 404);
  });
  const origin = await listen(upstream);
  const config = { taskDatabase, cloudOrigin: origin, sharedOrigin: origin, brokerOrigin: origin,
    modelPlatformOrigin: origin, modelPlatformPoolToken: pool, issuerToken: 'i'.repeat(64),
    endpointOrigins: [origin] };
  const provider = {
    async create() {
      if (failCreate) throw Error('Provisioning failed');
      return { sandboxId: 'sandbox', endpoint: origin, headers: {} };
    },
    async delete() { state.deleted++; },
  };
  let service;
  async function restart() {
    if (service) await service.close();
    service = createGateway(config, provider);
    const endpoint = await listen(service.gateway);
    return options => fetch(endpoint + '/api/openmuse/remote-agent/v1/leases' + (options?.close ? '/' + ref : ''), {
      method: options?.close ? 'DELETE' : 'POST',
      headers: { authorization: 'Bearer ' + 'a'.repeat(32), 'content-type': 'application/json' },
      body: options?.close ? undefined : JSON.stringify({ workspaceId, recipient: 'Test', managedQuote: options?.quote ?? quote }),
    });
  }
  t.after(async () => {
    if (service) await service.close();
    upstream.closeAllConnections();
    upstream.close();
    await rm(dir, { recursive: true, force: true });
  });
  return { state, restart, taskDatabase };
}

test('failed provisioning retries only the unacknowledged revocation without another reservation', async t => {
  t.mock.timers.enable({ apis: ['setInterval'] });
  const { state, restart } = await fixture(t, { failCreate: true, failClose: 1 });
  const start = await restart();
  assert.equal((await start()).status, 502);
  assert.deepEqual(state.attempts, ['run-1/revoke']);
  t.mock.timers.tick(5000);
  await until(() => state.attempts.length === 2);
  t.mock.timers.tick(10000);
  assert.deepEqual(state.attempts, ['run-1/revoke', 'run-1/revoke']);
  assert.equal(state.shared, 1);
  assert.equal(state.deleted, 0);
  assert.equal(state.requests.length, 1);
});

test('retrying a lease does not reserve twice and expiry always retries finish', async t => {
  t.mock.timers.enable({ apis: ['setInterval', 'Date'], now: Date.now() });
  const { state, restart } = await fixture(t, { failClose: 1 });
  const start = await restart();
  for (let i = 0; i < 2; i++) assert.equal((await (await start()).json()).leaseRef, ref);
  assert.equal(state.requests.length, 1);
  t.mock.timers.tick(65000);
  await until(() => state.attempts.length === 1);
  await until(() => {
    t.mock.timers.tick(5000);
    return state.attempts.length === 2;
  });
  assert.deepEqual(state.attempts, ['run-1/finish', 'run-1/finish']);
  assert.equal(state.shared, 1);
  assert.equal(state.deleted, 1);
});

test('restart reclaims an interrupted run without persisting credentials', async t => {
  const { state, restart, taskDatabase } = await fixture(t);
  const store = new TaskStore(taskDatabase);
  store.recordRun(ref, 'run-1', 'revoke');
  assert.deepEqual(store.interruptedRuns().map(row => ({ ...row })), [{ ref, runId: 'run-1', intent: 'revoke' }]);
  await restart();
  await until(() => !store.interruptedRuns().length);
  store.close();
  assert.deepEqual(state.attempts, ['run-1/revoke']);
  assert.equal(state.issued, 0);
});

test('lost reservation response reuses the same keys and stale approvals cannot reuse a lease', async t => {
  const { state, restart } = await fixture(t, { dropFirst: true });
  const start = await restart();
  assert.equal((await (await start()).json()).leaseRef, ref);
  assert.equal((await start({ quote: { ...quote, priceVersion: 1 } })).status, 409);
  assert.equal(state.requests.length, 2);
  assert.ok(state.requests[0].every(Boolean));
  assert.deepEqual(state.requests[0], state.requests[1]);
  assert.equal((await start({ close: true })).status, 200);
  assert.deepEqual(state.attempts, ['run-1/revoke']);
});
