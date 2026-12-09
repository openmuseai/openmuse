import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { createServer, request as httpRequest } from 'node:http';
import { signVolcengineSms, createVolcengineSender, postVolcengineSms } from '../src/volcengine.mjs';

const fixture = JSON.parse(readFileSync(new URL('./fixtures/volcengine-sdk-signature.json', import.meta.url)));
const config = { accessKeyId: fixture.accessKeyId, secretKey: fixture.secretKey, smsAccount: 'fixture-account',
  signName: '测试企业', templateId: 'S1T_fixture', clock: () => new Date(fixture.now) };
const ok = { status: 200, body: { ResponseMetadata: { Action: 'SendSms' }, Result: { MessageID: ['fixture-id'] } } };

test('Volcengine fixed wire signature matches independently generated official SDK fixture', () => {
  const signed = signVolcengineSms({ ...fixture, now: new Date(fixture.now) });
  assert.equal(signed.url, 'https://sms.volcengineapi.com/?Action=SendSms&Version=2020-01-01');
  assert.deepEqual(signed.headers, fixture.headers);
});

test('Volcengine forwards exactly one domestic recipient and GoTrue OTP with configured variable', async () => {
  let requests = 0;
  await createVolcengineSender({ ...config, variableName: 'verification', transport: async signed => {
    requests++;
    assert.deepEqual(JSON.parse(signed.body), { SmsAccount: 'fixture-account', Sign: '测试企业', TemplateID: 'S1T_fixture',
      TemplateParam: '{"verification":"234567"}', PhoneNumbers: '13800000000' });
    return ok;
  } })('13800000000', '234567');
  assert.equal(requests, 1);
});

test('Volcengine HTTP-200 business errors reject even with MessageID and never retry', async () => {
  let requests = 0;
  const diagnostics = [];
  const send = createVolcengineSender({ ...config, transport: async () => {
    requests++;
    return { ...ok, body: { ...ok.body, ResponseMetadata: { Error: { Code: 'RE:0003', Message: 'synthetic private details' } } } };
  }, onFailure: d => diagnostics.push(d) });
  await assert.rejects(send('13800000000', '234567'), { message: 'SMS vendor request failed' });
  assert.equal(requests, 1);
  assert.deepEqual(diagnostics, [{ code: 'RE:0003', kind: 'vendor_error', status: 200 }]);
});

test('Volcengine rejects malformed payloads before sending and redacts arbitrary vendor data', async () => {
  let requests = 0;
  const diagnostics = [];
  const send = createVolcengineSender({ ...config, transport: async () => {
    requests++;
    const error = new Error('synthetic private request'); error.code = 'synthetic-secret-key'; throw error;
  }, onFailure: d => diagnostics.push(d) });
  for (const phone of ['+8613800000000', '13800000000,13900000000', 'bad']) await assert.rejects(send(phone, '234567'));
  await assert.rejects(send('13800000000', '1234'));
  assert.equal(requests, 0);
  await assert.rejects(send('13800000000', '234567'));
  assert.equal(requests, 1);
  assert.deepEqual(diagnostics, [{ code: 'unknown', kind: 'vendor_error', status: 0 }]);
});

test('Volcengine missing receipt, redirect and server rejection never count as accepted', async () => {
  for (const response of [{ status: 200, body: {} }, { status: 200, body: { ResponseMetadata: {}, Result: { MessageID: [] } } },
    { ...ok, status: 302 }, { ...ok, status: 503 }]) {
    let requests = 0;
    await assert.rejects(createVolcengineSender({ ...config, transport: async () => { requests++; return response; } })('13800000000', '234567'));
    assert.equal(requests, 1);
  }
});

test('Volcengine Node transport writes signed JSON once and bounds malformed response size', async t => {
  let requests = 0;
  const server = createServer((req, res) => {
    requests++;
    assert.equal(req.url, '/?Action=SendSms&Version=2020-01-01');
    assert.equal(req.headers.authorization, fixture.headers.Authorization);
    req.resume();
    res.writeHead(200, { 'content-type': 'application/json' });
    res.end(requests === 1 ? JSON.stringify(ok.body) : 'x'.repeat(33 * 1024));
  });
  await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
  t.after(() => new Promise(resolve => server.close(resolve)));
  const requestFn = (url, options, cb) => httpRequest(`http://127.0.0.1:${server.address().port}/?Action=SendSms&Version=2020-01-01`, options, cb);
  const signed = signVolcengineSms({ ...fixture, now: new Date(fixture.now) });
  assert.deepEqual(await postVolcengineSms(signed, requestFn), ok);
  await assert.rejects(postVolcengineSms(signed, requestFn));
  assert.equal(requests, 2);
});

test('Volcengine transport enforces a total deadline without retrying an uncertain send', async t => {
  let requests = 0;
  const server = createServer((req, res) => { requests++; req.resume(); });
  await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
  t.after(() => new Promise(resolve => server.close(resolve)));
  const requestFn = (url, options, cb) => httpRequest(`http://127.0.0.1:${server.address().port}/`, options, cb);
  const signed = signVolcengineSms({ ...fixture, now: new Date(fixture.now) });
  await assert.rejects(postVolcengineSms(signed, requestFn), { name: 'AbortError' });
  assert.equal(requests, 1);
});
