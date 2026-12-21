import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import { once } from 'node:events';
import { mkdtemp, readFile, rm, symlink, writeFile } from 'node:fs/promises';
import http from 'node:http';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';
import { publish } from '../tools/office/publish.mjs';

test('slide delivery validates and pins the exact workspace file without overwriting it', async t => {
  const root = await mkdtemp(join(tmpdir(), 'office-test-'));
  t.after(() => rm(root, { recursive: true, force: true }));
  let delivered, corrupt = false;
  const server = http.createServer(async (req, res) => {
    assert.equal(req.url, '/v1/resources');
    assert.equal(req.headers.authorization, 'Bearer fixture');
    let input = '';
    for await (const chunk of req) input += chunk;
    const { contentBase64, workspaceId, mediaType } = JSON.parse(input);
    assert.equal(workspaceId,'demo');
    assert.equal(mediaType, 'application/vnd.openxmlformats-officedocument.presentationml.presentation');
    delivered = Buffer.from(contentBase64,'base64');
    const revision = createHash('sha256').update(delivered).digest('hex');
    res.end(JSON.stringify({ resource: { workspaceId, mediaType, resourceRef:'1'.repeat(64),
      size: delivered.length, revision: corrupt ? '0'.repeat(64) : revision } }));
  });
  server.listen(0, '127.0.0.1');
  await once(server, 'listening');
  t.after(() => server.close());
  const env = { AGENT_WORKSPACE: root, OPENMUSE_ENDPOINT: 'http://127.0.0.1:' + server.address().port,
    OPENMUSE_CAPABILITY: 'fixture', OPENMUSE_WORKSPACE_ID: 'demo' };
  const source = JSON.stringify([{ title: '湖畔', body: '出发' }, { title: '返程' }]);
  await assert.rejects(publish('slides', 'Spring.pptx', source, {}), /NO_LEASE/);
  await assert.rejects(publish('slides', 'Spring.docx', source, env), /INVALID_NAME/);
  await assert.rejects(publish('slides', 'Spring.xlsx', source, env), /INVALID_NAME/);
  const receipt = await publish('slides','Lake.pptx', source, env);
  assert.deepEqual(delivered, await readFile(join(root, receipt.name)));
  assert.deepEqual(Object.keys(receipt).sort(), ['name','resourceRef','revision']);
  await assert.rejects(publish('slides',receipt.name, source, env), { code: 'EEXIST' });
  await symlink('Lake.pptx', join(root,'Alias.pptx'));
  await writeFile(join(root,'Big.pptx'), Buffer.alloc(8 * 1024 * 1024 + 1));
  for (const name of ['Alias.pptx', '../Lake.pptx', 'Big.pptx', '.hidden.pptx', 'script.js']) {
    await assert.rejects(publish('present', name, null, env));
  }
  corrupt = true;
  await assert.rejects(publish('present',receipt.name,null,env), /INVALID_RECEIPT/);
});
