import { createHash, createHmac } from 'node:crypto';
import { request } from 'node:https';

const host = 'sms.volcengineapi.com';
const query = 'Action=SendSms&Version=2020-01-01';
const region = 'cn-north-1';
const service = 'volcSMS';
const sha256 = value => createHash('sha256').update(value).digest('hex');
const hmac = (key, value) => createHmac('sha256', key).update(value).digest();
const publicCodes = new Set([
  'RE:0000', 'RE:0002', 'RE:0003', 'RE:0007', 'RE:0009', 'RE:0010',
  'RE:0011', 'RE:0012', 'RE:0013', 'RE:0500', 'VE:0001', 'VE:0003', 'VE:0004',
  'AccessDenied', 'SignatureDoesNotMatch', 'InvalidAccessKeyId',
]);

// Fixed SendSms wire protocol. Verified against the official Apache-2.0
// @volcengine/openapi 1.36.2 Signer; no SDK global credentials or HTTP retries.
export function signVolcengineSms({ accessKeyId, secretKey, body, now = new Date() }) {
  const date = now.toISOString().replace(/[:-]|\.\d{3}/g, '');
  const day = date.slice(0, 8);
  const hash = sha256(body);
  const scope = `${day}/${region}/${service}/request`;
  const signedHeaders = 'host;x-content-sha256;x-date';
  const canonicalHeaders = `host:${host}\nx-content-sha256:${hash}\nx-date:${date}\n`;
  const canonical = ['POST', '/', query, canonicalHeaders, signedHeaders, hash].join('\n');
  const signingKey = hmac(hmac(hmac(hmac(secretKey, day), region), service), 'request');
  const signature = hmac(signingKey, ['HMAC-SHA256', date, scope, sha256(canonical)].join('\n')).toString('hex');
  return {
    url: `https://${host}/?${query}`,
    body,
    headers: {
      Host: host,
      'Content-Type': 'application/json',
      'Content-Length': Buffer.byteLength(body),
      'X-Date': date,
      'X-Content-Sha256': hash,
      Authorization: `HMAC-SHA256 Credential=${accessKeyId}/${scope}, SignedHeaders=${signedHeaders}, Signature=${signature}`,
    },
  };
}

export function postVolcengineSms(signed, requestFn = request) {
  return new Promise((resolve, reject) => {
    // One absolute deadline includes DNS, connect, TLS, and body consumption.
    // HTTPS certificate verification remains enabled; redirects are rejected.
    const req = requestFn(signed.url, {
      method: 'POST', headers: signed.headers, signal: AbortSignal.timeout(3500),
    }, res => {
      const chunks = [];
      let size = 0;
      res.on('data', chunk => {
        size += chunk.length;
        if (size > 32 * 1024) {
          reject(new Error('SMS response too large'));
          res.destroy();
          req.destroy();
          return;
        }
        chunks.push(chunk);
      });
      res.on('error', reject);
      res.on('aborted', () => reject(new Error('SMS response incomplete')));
      res.on('end', () => {
        try { resolve({ status: res.statusCode, body: JSON.parse(Buffer.concat(chunks).toString('utf8')) }); }
        catch { reject(new Error('Invalid SMS response')); }
      });
    });
    req.on('error', reject);
    req.end(signed.body);
  });
}

export function createVolcengineSender({ accessKeyId, secretKey, smsAccount, signName, templateId,
  variableName = 'code', transport = postVolcengineSms, clock = () => new Date(), onFailure = () => {} }) {
  if (typeof accessKeyId !== 'string' || !accessKeyId || typeof secretKey !== 'string' || !secretKey ||
      !/^[A-Za-z0-9_-]{1,128}$/.test(smsAccount ?? '') || typeof signName !== 'string' ||
      !signName.trim() || signName.length > 128 || !/^[A-Za-z0-9_-]{1,128}$/.test(templateId ?? '') ||
      !/^[A-Za-z][A-Za-z0-9_]{0,63}$/.test(variableName)) throw new Error('Approved Volcengine SMS configuration required');
  return async (phone, otp) => {
    if (!/^1[3-9]\d{9}$/.test(phone) || !/^\d{6}$/.test(otp)) throw new Error('Invalid domestic OTP payload');
    try {
      const body = JSON.stringify({ SmsAccount: smsAccount, Sign: signName, TemplateID: templateId,
        TemplateParam: JSON.stringify({ [variableName]: otp }), PhoneNumbers: phone });
      const response = await transport(signVolcengineSms({ accessKeyId, secretKey, body, now: clock() }));
      const metadata = response.body?.ResponseMetadata;
      const ids = response.body?.Result?.MessageID;
      // The API can return HTTP 200 and MessageID alongside a business Error.
      // Even an error-free response proves acceptance, not delivery or login.
      if (response.status !== 200 || !metadata || metadata.Error || metadata.Code ||
          !Array.isArray(ids) || ids.length !== 1 || typeof ids[0] !== 'string' || !ids[0]) {
        const error = new Error('SMS vendor rejected request');
        error.code = metadata?.Error?.Code ?? metadata?.Code;
        error.status = response.status;
        throw error;
      }
    } catch (error) {
      const diagnostic = { code: publicCodes.has(error?.code) ? error.code : 'unknown',
        kind: error?.name === 'AbortError' ? 'transport_timeout' : 'vendor_error',
        status: Number.isInteger(error?.status) && error.status >= 100 && error.status <= 599 ? error.status : 0 };
      try { onFailure(diagnostic); } catch { /* Preserve delivery semantics. */ }
      throw new Error('SMS vendor request failed');
    }
  };
}
