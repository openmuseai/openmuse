import test from 'node:test';
import assert from 'node:assert/strict';
import http from 'node:http';
import { once } from 'node:events';
import { randomBytes } from 'node:crypto';
import { createGateway } from '../gateway.mjs';
import { TaskStore } from '../task-store.mjs';

test('task API denies another account and revoked workspace; restores a live lease and reclaims a closed agent', async () => {
  const ids = { a: '00000000-0000-0000-0000-000000000001', b: '00000000-0000-0000-0000-000000000002' };
  const workspaces = { a: '10000000-0000-0000-0000-000000000001', b: '10000000-0000-0000-0000-000000000002' };
  const quote = { modelId: 'fixture', policyVersion: 'fixture-policy', priceVersion: 27, maxMicropoints: '5000000' };
  const poolCredential = 'p'.repeat(64);
  const runGrant = 'g'.repeat(64);
  let issued = 0, revoked = 0;
  let member = true, removed = 0, stream, availableMiB = 2048, delegated = 0;
  const upstream = http.createServer((req, res) => {
    const account = req.headers.authorization === 'Bearer ' + 'a'.repeat(32) ? 'a' : 'b';
    const json = value => { res.setHeader('content-type', 'application/json'); res.end(JSON.stringify(value)); };
    if (req.url === '/api/muse/model-platform/v1/bootstrap') return json({
      capability: 'pilot', defaultModelId: quote.modelId, defaultRunMaxMicropoints: quote.maxMicropoints,
      policy: { version: quote.policyVersion, noticeUrl: 'https://notice.example/policy' },
    });
    if (req.url === '/api/muse/model-platform/v1/models') return json({ items: [{
      id: quote.modelId, displayName: 'Test', status: 'available', priceVersion: quote.priceVersion,
      limits: { maxOutputTokens: 256, maxContextTokens: 2048 },
    }] });
    if (req.url.endsWith('/consents') || req.url.endsWith('/wallet/activate')) return json({});
    if (req.url === '/internal/model-platform/v1/cloud/runs') {
      assert.equal(req.headers['x-model-platform-pool'], poolCredential);
      assert.equal(req.headers.authorization, 'Bearer ' + 'a'.repeat(32));
      issued++;
      return json({ run: { id: 'test-run' }, grant: { token: runGrant, expiresAt: new Date(Date.now()+80000) } });
    }
    if (req.url.endsWith('/revoke')) {
      assert.equal(req.headers.authorization, 'Bearer ' + poolCredential);
      revoked++;
      res.writeHead(204);
      return res.end();
    }
    if (req.url === '/gotrue/user') return json({ id: ids[account] });
    if (req.url.startsWith('/api/workspace')) return json({ code: 0, data: member ? [{ workspace_id: workspaces[account], workspace_name: account, role: 'Owner' }] : [] });
    if (req.url === '/internal/v1/leases') { delegated++; return json({ leaseRef: randomBytes(32).toString('hex'), capability: 'e'.repeat(64), expiresAtMs: Date.now() + 60000 }); }
    if (req.url.endsWith('/release')) return json({ state: 'released' });
    if (req.url === '/health') return json({ ready: true });
    if (req.url === '/v1/prompt') { res.statusCode = 401; return json({ error: 'INTERNAL_AGENT_AUTH' }); }
    if (req.url.startsWith('/v1/events')) {
      res.writeHead(200, { 'content-type': 'text/event-stream' }); res.flushHeaders(); stream = res;
      return;
    }
    res.writeHead(404); res.end();
  });
  upstream.listen(0, '127.0.0.1'); await once(upstream, 'listening');
  const origin = 'http://127.0.0.1:' + upstream.address().port;
  const service = createGateway({ cloudOrigin: origin, sharedOrigin: origin, brokerOrigin: origin,
    modelPlatformOrigin: origin, modelPlatformPoolToken: poolCredential, issuerToken: 'i'.repeat(64),
    endpointOrigins: [origin], hostMemoryReserveMiB: 256 }, { create: async () => ({ sandboxId: 'sandbox', endpoint: origin, headers: {} }),
    delete: async () => { removed++; stream?.end(); } }, async () => availableMiB);
  service.gateway.listen(0, '127.0.0.1'); await once(service.gateway, 'listening');
  const endpoint = 'http://127.0.0.1:' + service.gateway.address().port + '/api/openmuse/remote-agent/v1';
  const request = (account, path, data) => fetch(endpoint + path, { method: data ? 'POST' : 'GET',
    headers: { authorization: 'Bearer ' + account.repeat(32), 'content-type': 'application/json' },
    body: data && JSON.stringify(data) });
  try {
    const created = await request('a', '/tasks', { workspaceId: workspaces.a });
    assert.equal(created.status, 201); const task = await created.json();
    assert.equal((await request('b', '/tasks/' + task.id)).status, 404);
    assert.deepEqual((await (await request('b', '/tasks')).json()).tasks, []);
    assert.equal((await request('b', '/tasks', { workspaceId: workspaces.a })).status, 404);
    assert.equal((await request('a', '/tasks/' + task.id + '/resources/' + 'a'.repeat(64))).status, 404);
    assert.equal((await request('b', '/leases', { workspaceId: workspaces.b, recipient: 'Test', managedQuote: quote, taskId: task.id })).status, 404);
    assert.equal((await request('a', '/leases', { workspaceId: workspaces.a, recipient: 'Test',
      managedQuote: { ...quote, priceVersion: quote.priceVersion - 1 }, taskId: task.id })).status, 409);
    assert.equal(issued, 0);
    const lease = await (await request('a', '/leases', { workspaceId: workspaces.a, recipient: 'Test', managedQuote: quote, taskId: task.id })).json();
    assert.equal((await (await request('a', '/tasks/' + task.id)).json()).activeLeaseRef, lease.leaseRef);
    assert.equal((await (await request('a', '/tasks')).json()).tasks[0].active, true);
    availableMiB = 200;
    assert.equal((await request('b', '/leases', { workspaceId: workspaces.b, recipient: 'Test' })).status, 429);
    assert.equal(delegated, 1, 'capacity rejection must not mint a capability or allocate another sandbox');
    availableMiB = 2048;
    assert.equal((await request('a', '/leases/' + lease.leaseRef + '/prompt', { text: 'Internal auth failure must not sign out the valid account.' })).status, 502);
    member = false;
    assert.equal((await request('a', '/tasks/' + task.id)).status, 404);
    assert.deepEqual((await (await request('a', '/tasks')).json()).tasks, []);
    member = true;
    for (let i = 0; !stream && i < 40; i++) await new Promise(resolve => setTimeout(resolve, 10));
    assert.ok(stream);
    stream.write('data: {"seq":1,"method":"lease.closed"}\n\n');
    for (let i = 0; !removed && i < 40; i++) await new Promise(resolve => setTimeout(resolve, 10));
    assert.equal(removed, 1);
    assert.equal(revoked, 1);
    assert.equal(issued, 1);
    const restored = await (await request('a', '/tasks/' + task.id)).json();
    assert.equal(restored.activeLeaseRef, undefined);
    assert.equal(restored.events.at(-1).method, 'lease.closed');
    const next = await request('a', '/leases', { workspaceId: workspaces.a, recipient: 'Test', managedQuote: quote, taskId: task.id });
    assert.equal(next.status, 201);
    const resumed = await next.json();
    assert.equal((await request('a', '/leases/' + resumed.leaseRef + '/prompt', {text:'Close this attempt explicitly'})).status, 502);
    const released = await fetch(endpoint + '/leases/' + resumed.leaseRef, {
      method:'DELETE',headers:{authorization:'Bearer '+ 'a'.repeat(32)} });
    assert.equal(released.status, 200);await released.body?.cancel();
    const cancelled = await (await request('a', '/tasks/' + task.id)).json();
    assert.equal(cancelled.events.at(-1).method, 'lease.closed');
    assert.equal(cancelled.events.filter(e=>e.method==='lease.closed').length, 2);
    assert.equal(cancelled.activeLeaseRef, undefined);
    assert.equal(removed, 2);
    const third = await (await request('a', '/leases', {workspaceId:workspaces.a,recipient:'Test',managedQuote: quote,taskId:task.id})).json();
    await request('a', '/leases/' + third.leaseRef + '/prompt', {text:'Persistence failure must not keep the runtime alive'});
    const append = TaskStore.prototype.append;
    TaskStore.prototype.append = function(id,event) {
      if(event.method==='lease.closed')throw Error('FIXTURE_JOURNAL_FULL');
      return append.call(this,id,event);
    };
    try {
      const failed = await fetch(endpoint + '/leases/' + third.leaseRef, {
        method:'DELETE',headers:{authorization:'Bearer '+ 'a'.repeat(32)} });
      assert.equal(failed.status,502);assert.equal((await failed.json()).error,'LEASE_CLEANUP_PENDING');
      assert.equal(removed,3,'sandbox cleanup must proceed even when the task journal is full');
    } finally {TaskStore.prototype.append=append;}


  } finally {
    await service.close(); upstream.closeAllConnections(); upstream.close();
  }
});
