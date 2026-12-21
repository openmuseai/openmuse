import test from 'node:test';
import assert from 'node:assert/strict';
import http from 'node:http';
import { once } from 'node:events';
import { createHash, randomBytes } from 'node:crypto';
import { mkdtemp, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { createGateway } from '../gateway.mjs';
import { TaskStore } from '../task-store.mjs';

test('artifact download preserves bytes, confines ownership, validates content and revokes delegated reads', async () => {
  const home = await mkdtemp(join(tmpdir(), 'openmuse-download-'));
  const subject = '00000000-0000-0000-0000-000000000001';
  const workspace = '10000000-0000-0000-0000-000000000001';
  const foreign = '00000000-0000-0000-0000-000000000002';
  const resourceRef = 'c'.repeat(64), bytes = Buffer.from('PK\u0003\u0004test-artifact-bytes');
  const resource = { resourceRef, tenantId: createHash('sha256').update('openmuse-agent:' + subject).digest('hex'),
    workspaceId: workspace, revision: createHash('sha256').update(bytes).digest('hex'), size: bytes.length,
    mediaType: 'application/vnd.openxmlformats-officedocument.wordprocessingml.document' };
  const path = join(home, 'tasks.sqlite'), store = new TaskStore(path);
  const task = store.create(subject, workspace);
  store.append(task.id, { method: 'artifact.ready', params: { resourceRef, mediaType: resource.mediaType } });
  const stale = store.create(subject, workspace);
  store.append(stale.id, { method: 'artifact.ready', params: {
    resourceRef, mediaType: resource.mediaType, revision: 'f'.repeat(64),
  } });
  store.close();
  let member = true, mode = 'good', minted = 0, revoked = 0;
  const held = [];
  const upstream = http.createServer((req, res) => {
    const json = value => { res.setHeader('content-type', 'application/json'); res.end(JSON.stringify(value)); };
    if (req.url === '/gotrue/user') return json({ role: 'authenticated', id: req.headers.authorization === 'Bearer ' + 'a'.repeat(32) ? subject : foreign });
    if (req.url.startsWith('/api/workspace')) return json({ code: 0, data: member ? [{ workspace_id: workspace, workspace_name: 'work', role: 'Owner' }] : [] });
    if (req.url === '/internal/v1/leases') { minted++; return json({ leaseRef: randomBytes(32).toString('hex'), capability: 'e'.repeat(64) }); }
    if (req.url.endsWith('/release')) { revoked++; return json({ state: 'released' }); }
    if (req.url === '/v1/resources/' + resourceRef) {
      if (mode === 'hold') { held.push(() => json({ resource, contentBase64: bytes.toString('base64') })); return; }
      if (mode === 'missing') { res.statusCode = 404; return json({ error: 'RESOURCE_NOT_FOUND' }); }
      if (mode === 'oversized-wire') {
        res.setHeader('content-type', 'application/json');
        return res.end(Buffer.alloc(12 * 1024 * 1024 + 1, 32));
      }
      if (mode === 'max-size') {
        const large = Buffer.alloc(8 * 1024 * 1024, 1);
        return json({ resource: { ...resource, size: large.length,
          revision: createHash('sha256').update(large).digest('hex') }, contentBase64: large.toString('base64') });
      }
      return json({ resource: { ...resource, ...(mode === 'foreign' ? { tenantId: 'f'.repeat(64) } : {}),
        ...(mode === 'html' ? { mediaType: 'text/html' } : {}),
        ...(mode === 'oversize' ? { size: 8 * 1024 * 1024 + 1 } : {}),
        ...(mode === 'digest' ? { revision: '0'.repeat(64) } : {}) },
        contentBase64: mode === 'invalid-base64' ? '!'.repeat(bytes.toString('base64').length) : bytes.toString('base64') });
    }
    res.writeHead(404); res.end();
  });
  upstream.listen(0, '127.0.0.1'); await once(upstream, 'listening');
  const origin = 'http://127.0.0.1:' + upstream.address().port;
  const service = createGateway({ cloudOrigin: origin, sharedOrigin: origin, brokerOrigin: origin, modelPlatformOrigin: origin,
    modelPlatformPoolToken: 'p'.repeat(64), issuerToken: 'i'.repeat(64), endpointOrigins: [origin], taskDatabase: path }, {});
  service.gateway.listen(0, '127.0.0.1'); await once(service.gateway, 'listening');
  const base = 'http://127.0.0.1:' + service.gateway.address().port + '/api/openmuse/remote-agent/v1';
  const download = '/tasks/' + task.id + '/resources/' + resourceRef + '/download';
  const request = (who = 'a', route = download) => fetch(base + route, { headers: who ? { authorization: 'Bearer ' + who.repeat(32) } : {} });
  async function waitRevoked() {
    for (let i = 0; revoked < minted && i < 100; i++) await new Promise(resolve => setTimeout(resolve, 5));
    assert.equal(revoked, minted);
  }
  try {
    const response = await request();
    assert.equal(response.status, 200); assert.deepEqual(Buffer.from(await response.arrayBuffer()), bytes);
    assert.equal(response.headers.get('content-type'), resource.mediaType);
    assert.match(response.headers.get('content-disposition'), /^attachment; filename="OpenMuse-[a-f0-9]+\.docx"$/);
    assert.equal(response.headers.get('etag'), '"' + resource.revision + '"');
    assert.equal(response.headers.get('cache-control'), 'no-store'); assert.equal(response.headers.get('x-content-type-options'), 'nosniff');
    await waitRevoked();
    const conflict = await request('a', download.replace(task.id, stale.id));
    assert.equal(conflict.status, 409);
    assert.equal((await conflict.json()).error, 'ARTIFACT_CHANGED');
    await waitRevoked(); const before = minted;
    assert.equal((await request(null)).status, 401); assert.equal((await request('b')).status, 404);
    assert.equal((await request('a', download.replace(resourceRef, 'd'.repeat(64)))).status, 404);
    member = false; assert.equal((await request()).status, 404); member = true;
    assert.equal(minted, before, 'denied requests cannot mint read capabilities');
    for (mode of ['foreign', 'oversize', 'oversized-wire', 'digest', 'invalid-base64']) {
      const r = await request(); assert.equal(r.status, 502, mode); assert.equal((await r.json()).error, 'ARTIFACT_INVALID');
      await waitRevoked();
    }
    mode = 'max-size';
    const large = await request(); assert.equal(large.status, 200);
    const largeBytes = Buffer.from(await large.arrayBuffer()); assert.equal(largeBytes.length, 8 * 1024 * 1024);
    assert.equal(largeBytes[0], 1); assert.equal(largeBytes.at(-1), 1);
    assert.equal(large.headers.get('etag'), '"' + createHash('sha256').update(largeBytes).digest('hex') + '"');
    await waitRevoked();
    mode = 'html';
    const html = await request(); assert.equal(html.status, 200); await html.arrayBuffer();
    assert.equal(html.headers.get('content-type'), 'application/octet-stream');
    assert.match(html.headers.get('content-disposition'), /\.bin"$/); await waitRevoked();
    mode = 'missing'; assert.equal((await request()).status, 404); await waitRevoked();
    mode = 'hold'; const first = request(), second = request();
    for (let i = 0; held.length < 2 && i < 100; i++) await new Promise(resolve => setTimeout(resolve, 5));
    assert.equal(held.length, 2);
    assert.equal((await request()).status, 429);
    held.splice(0).forEach(send => send());
    for (const r of await Promise.all([first, second])) { assert.equal(r.status, 200); await r.arrayBuffer(); }
    await waitRevoked(); mode = 'good'; const recovered = await request(); assert.equal(recovered.status, 200); await recovered.arrayBuffer();
    await waitRevoked();
  } finally {
    held.splice(0).forEach(send => send());
    await service.close(); service.gateway.closeAllConnections(); upstream.closeAllConnections(); upstream.close();
    await rm(home, { recursive: true });
  }
});
