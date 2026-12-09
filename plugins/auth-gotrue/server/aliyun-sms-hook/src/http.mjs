import { createServer } from 'node:http';
import { HookError } from './hook.mjs';

export function createHookServer(hook) {
  const server = createServer(async (req, res) => {
    const respond = (status, body) => {
      res.writeHead(status, { 'content-type': 'application/json', 'cache-control': 'no-store' });
      res.end(JSON.stringify(body));
    };
    if (req.method === 'GET' && req.url === '/health') return respond(200, { status: 'ok' });
    if (req.method !== 'POST' || req.url !== '/send-sms') return respond(404, {});
    if (req.headers['content-type']?.split(';')[0].trim() !== 'application/json') return respond(415, {});
    try {
      let size = 0;
      const chunks = [];
      for await (const chunk of req) {
        size += chunk.length;
        if (size > 32 * 1024) throw new HookError(413);
        chunks.push(chunk);
      }
      await hook(Buffer.concat(chunks).toString('utf8'), req.headers);
      respond(200, {});
    } catch (error) {
      const status = error instanceof HookError ? error.status : 503;
      // No raw request, exception, phone, OTP, signature, or credential logs.
      respond(status, { error: { http_code: status, message: 'SMS temporarily unavailable' } });
    }
  });
  server.requestTimeout = 4000;
  server.headersTimeout = 4000;
  server.setTimeout(4800, socket => socket.destroy());
  return server;
}
