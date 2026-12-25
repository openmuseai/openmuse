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
  const quote = { modelId: 'fixture', policyVersion: 'fixture-policy', priceVersion: 27, tokenPricing: { priceVersion: 27,
    inputMicropointsPerToken: 400, outputMicropointsPerToken: 1600,
    freeDailyMicropoints: 20000000, freeConcurrency: 1, memberConcurrency: 2, welcomeMicropoints: 0 } };
  const poolCredential = 'p'.repeat(64);
  const runGrant = 'g'.repeat(64);
  let consents = 0;
  const consentScope = 'a'.repeat(64);
  let issued = 0, revoked = 0;
  let role, confirmed = true, anonymous = false, noModels = false;
  let member = true, removed = 0, stream, availableMiB = 2048, delegated = 0;
  const upstream = http.createServer((req, res) => {
    const account = req.headers.authorization === 'Bearer ' + 'a'.repeat(32) ? 'a' : 'b';
    const json = value => { res.setHeader('content-type', 'application/json'); res.end(JSON.stringify(value)); };
    if (noModels && req.url === '/api/muse/model-platform/v1/bootstrap') {
      res.writeHead(503); return res.end();
    }
    if (req.url === '/api/muse/model-platform/v1/bootstrap') return json({
      capability: 'enabled', defaultModelId: quote.modelId, tokenPricing: quote.tokenPricing,
      policy: { accepted: consents > 0 && account === 'a', consentScope, version: quote.policyVersion, noticeUrl: 'https://notice.example/policy' },
    });
    if (req.url === '/api/muse/model-platform/v1/models') return json({ items: [{
      id: quote.modelId, displayName: 'Test', pricing: { inputMicropointsPerToken: '400', outputMicropointsPerToken: '1600' }, status: 'available', priceVersion: quote.priceVersion,
      limits: { maxOutputTokens: 256, maxContextTokens: 2048 },
    }] });
    if (req.url.endsWith('/consents')) { consents++; return json({}); }
    if (req.url.endsWith('/wallet/activate')) return json({});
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
    if (req.url === '/gotrue/user') return json({ id: ids[account], role, email_confirmed_at: confirmed ? new Date().toISOString() : null, is_anonymous: anonymous });
    if (req.url.startsWith('/api/workspace')) return json({ code: 0, data: member ? [{ workspace_id: workspaces[account], workspace_name: account, role: 'Owner' }] : [] });
    if (req.url === '/internal/v1/leases') { delegated++; return json({ leaseRef: randomBytes(32).toString('hex'), capability: 'e'.repeat(64), expiresAtMs: Date.now() + 60000 }); }
    if (req.url.endsWith('/release')) return json({ state: 'released' });
    if (req.url === '/v1/attachments/capabilities') return json({version:1});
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
  const service = createGateway({ allowedSubjects: [], cloudOrigin: origin, sharedOrigin: origin, brokerOrigin: origin,
    modelPlatformOrigin: origin, modelPlatformPoolToken: poolCredential, issuerToken: 'i'.repeat(64),
    endpointOrigins: [origin], hostMemoryReserveMiB: 256 }, { create: async () => ({ sandboxId: 'sandbox', endpoint: origin, headers: {} }),
    delete: async () => { removed++; stream?.end(); } }, async () => availableMiB);
  service.gateway.listen(0, '127.0.0.1'); await once(service.gateway, 'listening');
  const endpoint = 'http://127.0.0.1:' + service.gateway.address().port + '/api/openmuse/remote-agent/v1';
  const request = (account, path, data) => fetch(endpoint + path, { method: data ? 'POST' : 'GET',
    headers: { authorization: 'Bearer ' + account.repeat(32), 'content-type': 'application/json' },
    body: data && JSON.stringify(data) });
  try {
    assert.equal((await request('a', '/workspaces')).status, 403, 'missing role');
    role = '';
    confirmed = false;
    assert.equal((await request('a', '/workspaces')).status, 403);
    assert.equal((await request('a', '/tasks')).status, 403);
    confirmed = true;
    anonymous = true;
    assert.equal((await request('a', '/workspaces')).status, 403);
    assert.equal((await request('a', '/tasks')).status, 403);
    anonymous = false;
    noModels = true;
    const degraded = await (await request('a', '/workspaces?includeTasks=true')).json();
    assert.equal(degraded.workspaces[0].id, workspaces.a);
    assert.equal(degraded.managedQuote, null);
    noModels = false;
    const created = await request('a', '/tasks', { workspaceId: workspaces.a });
    assert.equal(created.status, 201); const task = await created.json();
    const catalog = await (await request('a', '/workspaces?includeTasks=true')).json();
    assert.equal(catalog.managedQuote.modelId, quote.modelId);
    assert.deepEqual(catalog.tasks.map(t => t.id), [task.id]);
    assert.deepEqual((await (await request('b', '/workspaces?includeTasks=true')).json()).tasks, []);
    assert.equal('tasks' in await (await request('a', '/workspaces')).json(), false);
    assert.equal((await request('b', '/tasks/' + task.id)).status, 404);
    assert.deepEqual((await (await request('b', '/tasks')).json()).tasks, []);
    assert.equal((await request('b', '/tasks', { workspaceId: workspaces.a })).status, 404);
    assert.equal((await request('a', '/tasks/' + task.id + '/resources/' + 'a'.repeat(64))).status, 404);
    assert.equal((await request('b', '/leases', { workspaceId: workspaces.b, recipient: 'Test', managedQuote: quote, taskId: task.id })).status, 404);
    assert.equal((await request('a', '/leases', { workspaceId: workspaces.a, recipient: 'Test',
      managedQuote: { ...quote, priceVersion: quote.priceVersion - 1 }, taskId: task.id })).status, 409);
    assert.equal(issued, 0);
    assert.deepEqual(catalog.managedQuote.tokenPricing, quote.tokenPricing);
    assert.equal(catalog.managedQuote.maxMicropoints, undefined);
    for (const tokenPricing of [undefined, { ...quote.tokenPricing, outputMicropointsPerToken: 1 }]) {
      assert.equal((await request('a', '/leases', { workspaceId: workspaces.a, recipient: 'Test',
        managedQuote: { ...quote, tokenPricing }, taskId: task.id })).status, 409);
    }
    assert.equal(catalog.managedQuote.accepted, false);
    const renew = managedQuote => request('a', '/leases', { workspaceId: workspaces.a, recipient: 'Test', managedQuote, taskId: task.id });
    assert.equal((await renew({ ...catalog.managedQuote, accepted: true })).status, 409);
    assert.equal((await renew({ ...catalog.managedQuote, consentScope: 'stale' })).status, 409);
    assert.equal(consents, 0);
    const lease = await (await renew(catalog.managedQuote)).json();
    assert.equal(consents, 1);
    const inbox = '/leases/' + lease.leaseRef + '/attachments/';
    assert.equal((await request('b', inbox + 'capabilities')).status, 404);
    assert.equal((await request('a', inbox + 'invalid')).status, 404);
    assert.deepEqual(await (await request('a', inbox + 'capabilities')).json(), {version:1});
    assert.equal((await request('a', inbox + 'c'.repeat(32), {data:'a'.repeat(262145)})).status,413);
    const current = (await (await request('a', '/workspaces')).json()).managedQuote;
    assert.equal(current.accepted, true);
    assert.equal((await (await request('b', '/workspaces')).json()).managedQuote.accepted, false);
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
    // Reconnect at the last persisted event. The first message must arrive
    // while the agent is still open and the terminal event must arrive once.
    const history = await (await request('a', '/tasks/' + task.id)).json();
    const cursor = history.events.at(-1).seq;
    const events = await fetch(endpoint + '/leases/' + lease.leaseRef + '/events?after=' + cursor, {
      headers: { authorization: 'Bearer ' + 'a'.repeat(32) }, signal: AbortSignal.timeout(2500),
    });
    assert.equal(events.status, 200);
    assert.equal(events.headers.get('x-accel-buffering'), 'no');
    assert.match(events.headers.get('cache-control'), /no-transform/);
    const message = { type: 'assistant/message', data: { message: { content: [{ type: 'text', text: 'OK104' }] } } };
    stream.write('data: ' + JSON.stringify({ seq: 1, method: 'session.event', params: { event: message } }) + '\n\n');
    let frames = '', closing = false;
    for await (const chunk of events.body.pipeThrough(new TextDecoderStream())) {
      frames += chunk;
      if (!closing && frames.includes('data: ') && frames.endsWith('\n\n')) {
        stream.write('data: {"seq":2,"method":"lease.closed"}\n\n');
        closing = true;
      }
    }
    assert.ok(frames.startsWith(': connected\n\n'));
    const delivered = frames.split('\n').filter(line => line.startsWith('data: ')).map(line => JSON.parse(line.slice(6)));
    assert.deepEqual(delivered.map(e => e.method), ['assistant.text', 'lease.closed']);
    assert.equal(delivered[0].params.text, 'OK104');
    assert.ok(delivered[0].seq > cursor && delivered[1].seq > delivered[0].seq);
    for (let i = 0; (!removed || !revoked) && i < 40; i++) await new Promise(resolve => setTimeout(resolve, 10));
    assert.equal(removed, 1);
    assert.equal(revoked, 1);
    assert.equal(issued, 1);
    const restored = await (await request('a', '/tasks/' + task.id)).json();
    assert.equal(restored.activeLeaseRef, undefined);
    assert.equal(restored.events.at(-1).method, 'lease.closed');
    const next = await renew(current);
    assert.equal(consents, 1);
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

test('task stream wakes all observers only after commit and resumes by sequence', async () => {
  const db = new TaskStore();
  const controller = new AbortController();
  try {
    const { id } = db.create('actor', 'ws');
    const other = db.create('actor', 'ws');
    const watch = task => db.waitForChange(task, controller.signal, 1000);
    const first = watch(id), second = watch(id), unrelated = watch(other.id);
    db.append(id, {method:'user.text',params:{text:'first'}});
    assert.deepEqual(await Promise.all([first,second]),[true,true]);
    const events = db.events(id);
    assert.equal(events.length, 1);
    db.append(id, {method:'lease.closed'});
    assert.deepEqual(db.events(id, events[0].seq).map(e => e.method), ['lease.closed']);
    controller.abort();
    assert.equal(await unrelated, false);
    assert.equal(await watch(id), false);
    assert.equal(await db.waitForChange(id,new AbortController().signal,5), false);
  } finally {
    controller.abort();
    db.close();
  }
});
