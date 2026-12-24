import { readFileSync, mkdirSync } from 'node:fs';
import { dirname } from 'node:path';
import { Webhook } from 'standardwebhooks';
import { Ledger, createHook } from './hook.mjs';
import { accessKeyCredential, createAliyunSender } from './aliyun.mjs';
import { createHookServer } from './http.mjs';
import { createVolcengineSender } from './volcengine.mjs';

function secret(name) {
  const path = process.env[`${name}_FILE`];
  if (!path) throw new Error(`Required mounted secret: ${name}_FILE`);
  const value = readFileSync(path, 'utf8').trim();
  if (!value) throw new Error(`Empty mounted secret: ${name}_FILE`);
  return value;
}

// Explicit mounted secrets prevent accidentally picking up an administrator's
// global CLI credentials. Never pass these values to the client runtime config.
const webhookSecret = secret('SMS_HOOK_SECRET').replace(/^v1,whsec_/, '');
if (Buffer.from(webhookSecret.replace(/^whsec_/, ''), 'base64').length < 32) throw new Error('Webhook secret too short');
const path = process.env.SMS_LEDGER_PATH ?? '/data/attempts.sqlite';
mkdirSync(dirname(path), { recursive: true, mode: 0o700 });
const ledger = new Ledger(path, secret('SMS_LEDGER_KEY'));
const provider = process.env.SMS_PROVIDER ?? 'aliyun';
const onFailure = diagnostic => console.error(JSON.stringify({ event: 'sms_vendor_failure', provider, ...diagnostic }));
// Explicit selection, no cross-provider fallback after a failure or timeout.
let send;
if (provider === 'volcengine') {
  send = createVolcengineSender({
    accessKeyId: secret('VOLCENGINE_ACCESS_KEY_ID'),
    secretKey: secret('VOLCENGINE_SECRET_ACCESS_KEY'),
    smsAccount: process.env.SMS_ACCOUNT,
    signName: process.env.SMS_SIGN_NAME,
    templateId: process.env.SMS_TEMPLATE_ID,
    variableName: process.env.SMS_TEMPLATE_VARIABLE ?? 'code',
    onFailure,
  });
} else if (provider === 'aliyun') {
  send = createAliyunSender({
    credential: accessKeyCredential(secret('ALIBABA_CLOUD_ACCESS_KEY_ID'), secret('ALIBABA_CLOUD_ACCESS_KEY_SECRET')),
    signName: process.env.SMS_SIGN_NAME,
    templateCode: process.env.SMS_TEMPLATE_CODE,
    onFailure,
  });
} else {
  throw new Error('Unsupported SMS provider');
}
const recipientPolicy = process.env.SMS_RECIPIENT_POLICY ?? 'allowlist';
if (recipientPolicy === 'cn-mobile' && (provider !== 'volcengine' || process.env.SMS_QA_RECIPIENTS_FILE)) {
  throw new Error('Domestic public delivery requires Volcengine and no QA allowlist');
}
const hook = createHook({
  verifier: new Webhook(webhookSecret),
  ledger,
  recipientPolicy,
  recipients: recipientPolicy === 'allowlist'
    ? secret('SMS_QA_RECIPIENTS').split(',').map(v => v.trim())
    : undefined,
  send,
});
const server = createHookServer(hook);
server.listen(8080, '127.0.0.1');
for (const signal of ['SIGTERM', 'SIGINT']) process.once(signal, () => {
  server.close(() => { ledger.close(); process.exit(0); });
});
