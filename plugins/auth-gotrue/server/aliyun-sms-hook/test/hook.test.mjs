import test from 'node:test';
import assert from 'node:assert/strict';
import { randomBytes } from 'node:crypto';
import { mkdtempSync, rmSync, readFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { Webhook } from 'standardwebhooks';
import { Ledger, createHook } from '../src/hook.mjs';
import { createAliyunSender } from '../src/aliyun.mjs';
import { createHookServer } from '../src/http.mjs';

const phone = '8613800000000'; // Synthetic fixture; no network sender in tests.
function fixture(t, send = async () => {}) {
  const directory = mkdtempSync(join(tmpdir(), 'muse-sms-'));
  const path = join(directory, 'ledger.sqlite');
  const key = randomBytes(32).toString('base64');
  const verifier = new Webhook(randomBytes(32).toString('base64'));
  let now = Date.now();
  const ledger = new Ledger(path, key, () => now);
  const hook = createHook({ verifier, ledger, send, recipients: [phone] });
  const request = (otp = '234567', recipient = phone, time = new Date(), id = 'event-1') => {
    const body = JSON.stringify({ user: { phone: recipient }, sms: { otp } });
    return [body, { 'webhook-id': id, 'webhook-timestamp': String(Math.floor(time.getTime() / 1000)), 'webhook-signature': verifier.sign(id, time, body) }];
  };
  t.after(() => { ledger.close(); rmSync(directory, { recursive: true }); });
  return { hook, ledger, key, verifier, request, path, advance: ms => { now += ms; } };
}

test('valid signed OTP forwards exact code; same OTP with new event ID never sends again', async t => {
  const calls = [];
  const f = fixture(t, async (...args) => { calls.push(args); });
  assert.deepEqual(await f.hook(...f.request()), {});
  assert.deepEqual(await f.hook(...f.request('234567', phone, new Date(), 'retry-new-id')), {});
  assert.deepEqual(calls, [['13800000000', '234567']]);
});

test('tampered, expired, future, and missing signatures never send', async t => {
  let calls = 0;
  const f = fixture(t, async () => { calls++; });
  const [body, headers] = f.request();
  for (const args of [[body.replace('234567', '234568'), headers], f.request('234567', phone, new Date(Date.now() - 600_000)), f.request('234567', phone, new Date(Date.now() + 600_000)), [body, {}]]) {
    await assert.rejects(f.hook(...args), { status: 401 });
  }
  assert.equal(calls, 0);
});

test('non-China, unlisted, invalid phone and invalid OTP never send', async t => {
  let calls = 0;
  const f = fixture(t, async () => { calls++; });
  for (const recipient of ['13800000000', '12025550123', '8613900000000', null]) await assert.rejects(f.hook(...f.request('234567', recipient)), { status: 400 });
  for (const otp of ['1234', 'abcdef', 234567, null]) await assert.rejects(f.hook(...f.request(otp)), { status: 400 });
  assert.equal(calls, 0);
  assert.throws(() => createHook({ recipients: [] }));
});

test('public domestic delivery is opt-in and still requires a signed +86 mobile OTP', async t => {
  const f = fixture(t);
  const calls = [];
  const options = { ledger: f.ledger, verifier: f.verifier, send: async (...args) => calls.push(args) };
  assert.throws(() => createHook(options));
  assert.throws(() => createHook({ ...options, recipientPolicy: 'all' }));
  assert.throws(() => createHook({ ...options, recipientPolicy: 'cn-mobile', recipients: [phone] }));
  const hook = createHook({ ...options, recipientPolicy: 'cn-mobile' });
  for (const invalid of ['13800000000', '+12025550123', '+85251234567', '8612000000000', '+86138000000000']) {
    await assert.rejects(hook(...f.request('234567', invalid)), { status: 400 });
  }
  await assert.rejects(hook(f.request()[0], {}), { status: 401 });
  await assert.rejects(hook(...f.request('12345')), { status: 400 });
  await hook(...f.request('002345', '+8613900000000'));
  assert.deepEqual(calls, [['13900000000', '002345']]);
});

test('same mobile cannot resend before 60s across concurrent requests, formats and restarts', async t => {
  const f = fixture(t);
  let calls = 0;
  const options = { verifier: f.verifier, recipientPolicy: 'cn-mobile', send: async () => { calls++; } };
  const hook = createHook({ ...options, ledger: f.ledger });
  const first = hook(...f.request());
  await assert.rejects(hook(...f.request('234568', '+' + phone)), { status: 429 });
  await first;
  const reopened = new Ledger(f.path, f.key, () => f.ledger.clock());
  t.after(() => reopened.close());
  const restarted = createHook({ ...options, ledger: reopened });
  f.advance(59_999);
  await assert.rejects(restarted(...f.request('234569')), { status: 429 });
  assert.equal(calls, 1);
  f.advance(1);
  await restarted(...f.request('234570'));
  assert.equal(calls, 2);
});

test('switching from QA to public delivery retains the global 20 per rolling 24 hours', async t => {
  const f = fixture(t);
  await f.hook(...f.request());
  let calls = 0;
  const hook = createHook({ verifier: f.verifier, ledger: f.ledger, recipientPolicy: 'cn-mobile', send: async () => { calls++; } });
  f.advance(1);
  for (let i = 1; i < 20; i++) await hook(...f.request('234567', String(Number(phone) + i)));
  f.advance(86_399_998);
  await assert.rejects(hook(...f.request('234567', '8613900000000')), { status: 429 });
  assert.equal(calls, 19);
  f.advance(1);
  await hook(...f.request('234567', '8613900000000'));
  await assert.rejects(hook(...f.request('234567', '8613900000001')), { status: 429 });
  assert.equal(calls, 20);
});

test('inflight concurrent duplicate and vendor timeout cannot duplicate a send', async t => {
  let calls = 0;
  let release;
  const f = fixture(t, () => { calls++; return new Promise(resolve => { release = resolve; }); });
  const first = f.hook(...f.request());
  await assert.rejects(f.hook(...f.request()), { status: 503 });
  release(); await first;
  assert.equal(calls, 1);
  f.advance(60_001);
  const failed = createHook({ verifier: f.verifier, ledger: f.ledger, recipients: [phone], send: async () => { calls++; throw new Error('private vendor details'); } });
  await assert.rejects(failed(...f.request('234568')), { status: 502 });
  await assert.rejects(failed(...f.request('234568')), { status: 503 });
  assert.equal(calls, 2);
});

test('durable dedupe survives restart and database stores no phone or OTP', async t => {
  const f = fixture(t);
  await f.hook(...f.request());
  const reopened = new Ledger(f.path, f.key);
  try { assert.equal(reopened.reserve(phone, '234567').sent, true); } finally { reopened.close(); }
  const bytes = readFileSync(f.path);
  assert.equal(bytes.includes(Buffer.from(phone)), false);
  assert.equal(bytes.includes(Buffer.from('234567')), false);
});

test('durable pending reservation rejects a resend after process restart', t => {
  const f = fixture(t);
  f.ledger.reserve(phone, '234567');
  const reopened = new Ledger(f.path, f.key);
  try { assert.throws(() => reopened.reserve(phone, '234567'), { status: 503 }); } finally { reopened.close(); }
});

test('recipient resend and rolling hourly quota are enforced', async t => {
  const f = fixture(t);
  await f.hook(...f.request());
  await assert.rejects(f.hook(...f.request('234568')), { status: 429 });
  for (let i = 1; i < 5; i++) { f.advance(60_001); await f.hook(...f.request(String(234567 + i))); }
  f.advance(60_001);
  await assert.rejects(f.hook(...f.request('234580')), { status: 429 });
});

test('global rolling daily quota also limits distinct allowlisted recipients', async t => {
  const f = fixture(t);
  const recipients = Array.from({ length: 21 }, (_, i) => String(8613800000000 + i));
  const hook = createHook({ verifier: f.verifier, ledger: f.ledger, recipients, send: async () => {} });
  for (const recipient of recipients.slice(0, 20)) await hook(...f.request('234567', recipient));
  await assert.rejects(hook(...f.request('234567', recipients[20])), { status: 429 });
});

test('official SDK mapping enforces HTTPS, exact template variable and no retry', async () => {
  let count = 0;
  const sender = createAliyunSender({ signName: 'Test company', templateCode: 'SMS_123456', client: { async sendSmsWithOptions(request, options) {
    count++;
    assert.equal(request.phoneNumbers, '13800000000');
    assert.equal(request.templateParam, '{"code":"234567"}');
    assert.equal(request.templateCode, 'SMS_123456');
    assert.equal(options.autoretry, false);
    assert.equal(options.maxAttempts, 1);
    assert.equal(options.readTimeout, 3500);
    return { statusCode: 200, body: { code: 'OK', bizId: 'synthetic-receipt' } };
  } } });
  await sender('13800000000', '234567');
  assert.equal(count, 1);
  const rejected = createAliyunSender({ signName: 'Test', templateCode: 'SMS_123456', client: { async sendSmsWithOptions() { return { statusCode: 200, body: { code: 'isv.BUSINESS_LIMIT_CONTROL' } }; } } });
  await assert.rejects(rejected('13800000000', '234567'));
});

test('HTTP boundary rejects unsigned/oversized/wrong methods and redacts vendor exceptions', async t => {
  const f = fixture(t, async () => { throw new Error('private OTP and access key'); });
  const server = createHookServer(f.hook);
  await new Promise(resolve => server.listen(0, '127.0.0.1', resolve));
  t.after(() => new Promise(resolve => server.close(resolve)));
  const url = `http://127.0.0.1:${server.address().port}`;
  assert.equal((await fetch(url + '/health')).status, 200);
  assert.equal((await fetch(url + '/send-sms')).status, 404);
  const [body, headers] = f.request();
  const post = (text, extra = {}) => fetch(url + '/send-sms', { method: 'POST', headers: { 'content-type': 'application/json', ...extra }, body: text });
  assert.equal((await post(body)).status, 401);
  assert.equal((await post('x'.repeat(33 * 1024))).status, 413);
  const response = await post(body, headers);
  assert.equal(response.status, 502);
  assert.equal(await response.text(), '{"error":{"http_code":502,"message":"SMS temporarily unavailable"}}');
});
