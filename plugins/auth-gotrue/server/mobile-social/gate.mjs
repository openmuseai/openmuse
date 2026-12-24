import { randomBytes } from 'node:crypto';

export class Failure extends Error {
  constructor(status) { super('Mobile sign-in unavailable'); this.status = status; }
}
function check(ok, status = 400) { if (!ok) throw new Failure(status); }
function requireSession(s) {
  check(typeof s?.user?.id === 'string' && s.user.id.length > 0 &&
    typeof s.access_token === 'string' && s.access_token &&
    typeof s.refresh_token === 'string' && s.refresh_token, 502);
}
function phoneOf(s) { return s.user.phone?.replace(/^\+/, ''); }

// Never expose the social session before both proofs are present. A restart
// discards uncompleted attempts. Completed links live in GoTrue, not a cache.
export function gate({ exchange, requestCode, verify, link, logout, now = Date.now }) {
  const pending = new Map();
  const release = session => Promise.resolve().then(() => logout(session)).catch(() => {});
  function drop(ticket) {
    const entry = pending.get(ticket);
    if (!entry) return;
    pending.delete(ticket);
    void release(entry.session);
  }
  function expire() {
    for (const [key, entry] of pending) if (entry.until <= now()) drop(key);
  }
  async function start({ provider, code, verifier }) {
    check(provider === 'douyin' || provider === 'wechat');
    check(typeof code === 'string' && /^[a-zA-Z0-9._~-]{1,2048}$/.test(code));
    if (verifier !== undefined) check(provider === 'wechat' && typeof verifier === 'string' &&
      /^[a-zA-Z0-9._~-]{43,128}$/.test(verifier));
    check(pending.size < 256, 429);
    const session = await exchange(provider, code, verifier);
    requireSession(session);
    try {
      const info = session.user.app_metadata;
      check(info?.provider === provider || (Array.isArray(info?.providers) && info.providers.includes(provider)), 403);
      if (session.user.phone) {
        check(/^861[3-9]\d{9}$/.test(phoneOf(session)) && session.user.phone_confirmed_at, 409);
        return { ...session, linked: true };
      }
      const ticket = randomBytes(32).toString('base64url');
      pending.set(ticket, { session, provider, until: now() + 600000, failures: 0 });
      return { ticket };
    } catch (e) { void release(session); throw e; }
  }

  async function handle(path, body) {
    expire();
    check(body && typeof body === 'object');
    if (path === 'start') return start(body);
    const {ticket, phone, code} = body;
    const entry = pending.get(ticket);
    if (path === 'cancel') {
      check(!entry?.committing, 409);
      drop(ticket);
      return {};
    }
    check(entry, 410);
    check(!entry.busy, 429);
    check(typeof phone === 'string' && /^\+861[3-9]\d{9}$/.test(phone));
    entry.busy = true;
    try {
      if (path === 'send') {
        check(!entry.next || entry.next <= now(), 429);
        entry.phone = null;
        await requestCode(phone);
        check(pending.has(ticket) && entry.until > now(), 410);
        entry.phone = phone;
        entry.next = now() + 60000;
        entry.validUntil = Math.min(entry.until, now() + 300000);
        return {};
      }
      check(path === 'verify' && entry.phone === phone && now() < entry.validUntil &&
        typeof code === 'string' && /^\d{6}$/.test(code));
      let target;
      try {
        target = await verify(phone, code);
        requireSession(target);
      } catch (e) {
        if (++entry.failures >= 5) drop(ticket);
        throw e;
      }
      try {
        check(phoneOf(target) === phone.slice(1) && target.user.phone_confirmed_at, 403);
        check(pending.has(ticket) && now() < entry.validUntil, 410);
        entry.committing = true;
        await link(entry.provider, entry.session, target);
        return { ...target, linked: true };
      } catch (e) {
        void release(target);
        throw e;
      } finally { drop(ticket); }
    } finally { entry.busy = false; }
  }
  return {handle, expire};
}
