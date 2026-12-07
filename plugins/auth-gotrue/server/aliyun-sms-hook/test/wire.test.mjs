import test from 'node:test';
import assert from 'node:assert/strict';
import { createServer } from 'node:http';
import Dysms from '@alicloud/dysmsapi20170525';
import OpenApi from '@alicloud/openapi-client';
import { accessKeyCredential, createAliyunSender } from '../src/aliyun.mjs';

test('real SDK signs and parses RPC wire responses without retrying a rejected send', async t => {
  let requests = 0;
  let rejected = false;
  const server = createServer((req, res) => {
    requests++;
    assert.equal(req.headers['x-acs-action'], 'SendSms');
    assert.match(req.headers.authorization, /^ACS3-HMAC-SHA256 /);
    res.writeHead(rejected ? 503 : 200, { 'content-type': 'application/json' });
    res.end(JSON.stringify(rejected
      ? { Code: 'isp.SYSTEM_ERROR', Message: 'synthetic private vendor details', RequestId: 'fixture' }
      : { Code: 'OK', BizId: 'fixture-receipt', RequestId: 'fixture' }));
  });
  await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
  t.after(() => new Promise(resolve => server.close(resolve)));
  const api = new Dysms.default(new OpenApi.Config({
    credential: accessKeyCredential('LTAIabcdefghijklmnopqrst', 'synthetic'.repeat(4)),
    endpoint: `127.0.0.1:${server.address().port}`,
    protocol: 'HTTP', // Loopback only; production factory enforces HTTPS.
  }));
  const diagnostics = [];
  const send = createAliyunSender({ signName: 'Test', templateCode: 'SMS_123456', client: api, onFailure: d => diagnostics.push(d) });
  await send('13800000000', '234567');
  rejected = true;
  await assert.rejects(send('13800000000', '234568'), { message: 'SMS vendor request failed' });
  assert.equal(requests, 2);
  assert.deepEqual(diagnostics, [{ code: 'isp.SYSTEM_ERROR', kind: 'vendor_error', status: 503 }]);
});

test('diagnostics discard arbitrary vendor codes, messages and credential-like data', async () => {
  const sensitive = 'synthetic-private-value-234567';
  const diagnostics = [];
  const send = createAliyunSender({ signName: 'Test', templateCode: 'SMS_123456', client: {
    async sendSmsWithOptions() { const error = new TypeError(sensitive); error.code = sensitive; error.statusCode = 999999; throw error; },
  }, onFailure: d => { diagnostics.push(d); throw new Error('logger unavailable'); } });
  await assert.rejects(send('13800000000', '234567'), { message: 'SMS vendor request failed' });
  assert.deepEqual(diagnostics, [{ code: 'unknown', kind: 'sdk_type_error', status: 0 }]);
  assert.equal(JSON.stringify(diagnostics).includes(sensitive), false);
});

test('SDK transport timeout is distinguishable without recording its private request URL', async () => {
  const diagnostics = [];
  const send = createAliyunSender({ signName: 'Test', templateCode: 'SMS_123456', client: {
    async sendSmsWithOptions() { const error = new Error('private request URL'); error.name = 'RequestTimeoutError'; throw error; },
  }, onFailure: d => diagnostics.push(d) });
  await assert.rejects(send('13800000000', '234567'));
  assert.deepEqual(diagnostics, [{ code: 'unknown', kind: 'transport_timeout', status: 0 }]);
});

test('vendor response after two seconds completes once within the GoTrue hook budget', async t => {
  let requests = 0;
  const server = createServer((req, res) => {
    requests++;
    req.resume();
    setTimeout(() => { res.writeHead(200, { 'content-type': 'application/json' }); res.end(JSON.stringify({ Code: 'OK', BizId: 'delayed-fixture' })); }, 2200);
  });
  await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
  t.after(() => new Promise(resolve => server.close(resolve)));
  const api = new Dysms.default(new OpenApi.Config({ credential: accessKeyCredential('LTAIabcdefghijklmnopqrst', 'synthetic'.repeat(4)), endpoint: `127.0.0.1:${server.address().port}`, protocol: 'HTTP' }));
  await createAliyunSender({ signName: 'Test', templateCode: 'SMS_123456', client: api })('13800000000', '234567');
  assert.equal(requests, 1);
});
