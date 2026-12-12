import Dysms from '@alicloud/dysmsapi20170525';
import OpenApi from '@alicloud/openapi-client';
import Tea from '@alicloud/tea-util';
import Credentials from '@alicloud/credentials';

// Only fixed, public error identifiers may enter operational logs. Never log
// vendor messages, arbitrary codes, payloads, phone numbers, or credentials.
const diagnosticCodes = new Set([
  'InvalidAccessKeyId.NotFound', 'InvalidAccessKeyId', 'SignatureDoesNotMatch',
  'Forbidden.RAM', 'Forbidden', 'NoPermission', 'AccessDenied', 'MissingSecurityToken',
  'isv.SMS_SIGN_ILLEGAL', 'isv.SMS_TEMPLATE_ILLEGAL',
  'isv.SMS_SIGNATURE_ILLEGAL', 'isv.MOBILE_NUMBER_ILLEGAL',
  'isv.TEMPLATE_MISSING_PARAMETERS', 'isv.INVALID_PARAMETERS',
  'isv.BUSINESS_LIMIT_CONTROL', 'isv.AMOUNT_NOT_ENOUGH',
  'isv.ACCOUNT_ABNORMAL', 'isv.RAM_PERMISSION_DENY',
  'isv.SMS_CONTENT_ILLEGAL', 'isp.SYSTEM_ERROR', 'isp.RAM_PERMISSION_DENY',
  'SDK.ServerUnreachable', 'Throttling', 'Throttling.User',
  'ETIMEDOUT', 'ECONNRESET', 'ECONNREFUSED', 'ENOTFOUND', 'EAI_AGAIN',
  'CERT_HAS_EXPIRED', 'UNABLE_TO_VERIFY_LEAF_SIGNATURE',
]);

export function createAliyunSender({ credential, signName, templateCode, client, onFailure = () => {} }) {
  if (!signName || !/^SMS_\d+$/.test(templateCode)) throw new Error('Approved sign and template required');
  const api = client ?? new Dysms.default(new OpenApi.Config({
    credential,
    endpoint: 'dysmsapi.aliyuncs.com',
    protocol: 'HTTPS',
  }));
  return async (phone, otp) => {
    try {
      const response = await api.sendSmsWithOptions(new Dysms.SendSmsRequest({
        phoneNumbers: phone,
        signName,
        templateCode,
        templateParam: JSON.stringify({ code: otp }),
      }), new Tea.RuntimeOptions({
        autoretry: false,
        maxAttempts: 1,
        // httpx keeps the socket's connect timeout active while awaiting the
        // first response byte, so it must share the read budget. Leave room
        // for the hook response inside GoTrue's five-second deadline.
        connectTimeout: 3500,
        readTimeout: 3500,
      }));
      // Accepted by vendor, not proof of delivery or a GoTrue session.
      if (response.statusCode !== 200 || response.body?.code !== 'OK' || !response.body?.bizId) {
        const error = new Error('SMS vendor rejected request');
        error.code = response.body?.code;
        error.statusCode = response.statusCode;
        throw error;
      }
    } catch (error) {
      const diagnostic = {
        code: diagnosticCodes.has(error?.code) ? error.code : 'unknown',
        kind: error?.name === 'RequestTimeoutError' ? 'transport_timeout'
          : error instanceof TypeError ? 'sdk_type_error' : 'vendor_error',
        status: Number.isInteger(error?.statusCode) && error.statusCode >= 100 && error.statusCode <= 599 ? error.statusCode : 0,
      };
      try { onFailure(diagnostic); } catch { /* Diagnostics cannot change delivery semantics. */ }
      throw new Error('SMS vendor request failed');
    }
  };
}

export function accessKeyCredential(accessKeyId, accessKeySecret) {
  return new Credentials.default(new Credentials.Config({
    type: 'access_key', accessKeyId, accessKeySecret,
  }));
}
