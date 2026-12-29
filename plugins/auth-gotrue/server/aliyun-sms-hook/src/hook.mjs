import { createHmac } from 'node:crypto';
import { DatabaseSync } from 'node:sqlite';

export class HookError extends Error {
  constructor(status) { super('SMS temporarily unavailable'); this.status = status; }
}

// Persist before calling the non-idempotent vendor API. A crash or timeout
// leaves an uncertain attempt, which must never be sent a second time.
export class Ledger {
  constructor(path, key, clock = Date.now) {
    if (Buffer.byteLength(key) < 32) throw new Error('Ledger key must be at least 32 bytes');
    this.key = key;
    this.clock = clock;
    this.db = new DatabaseSync(path);
    this.db.exec(`PRAGMA journal_mode=WAL; PRAGMA synchronous=FULL;
      CREATE TABLE IF NOT EXISTS attempts (
        id TEXT PRIMARY KEY, recipient TEXT NOT NULL, at INTEGER NOT NULL,
        state TEXT NOT NULL CHECK(state IN ('pending','sent','failed')));
      CREATE INDEX IF NOT EXISTS attempts_at ON attempts(at);
      CREATE INDEX IF NOT EXISTS attempts_recipient ON attempts(recipient,at);`);
  }
  hash(value) { return createHmac('sha256', this.key).update(value).digest('hex'); }
  reserve(phone, otp) {
    const id = this.hash(`otp\0${phone}\0${otp}`);
    const recipient = this.hash(`recipient\0${phone}`);
    const now = this.clock();
    this.db.exec('BEGIN IMMEDIATE');
    try {
      this.db.prepare('DELETE FROM attempts WHERE at < ?').run(now - 48 * 3600_000);
      const old = this.db.prepare('SELECT state FROM attempts WHERE id = ?').get(id);
      if (old) {
        if (old.state !== 'sent') throw new HookError(503);
        this.db.exec('COMMIT');
        return { id, sent: true };
      }
      const recent = this.db.prepare('SELECT at FROM attempts WHERE recipient = ? AND at > ? ORDER BY at DESC').all(recipient, now - 3600_000);
      const daily = this.db.prepare('SELECT COUNT(*) AS total FROM attempts WHERE at > ?').get(now - 24 * 3600_000).total;
      if ((recent[0] && now - recent[0].at < 60_000) || recent.length >= 5 || daily >= 20) throw new HookError(429);
      this.db.prepare("INSERT INTO attempts VALUES(?,?,?,'pending')").run(id, recipient, now);
      this.db.exec('COMMIT');
      return { id, sent: false };
    } catch (error) { this.db.exec('ROLLBACK'); throw error; }
  }
  finish(id, state) { this.db.prepare('UPDATE attempts SET state = ? WHERE id = ?').run(state, id); }
  close() { this.db.close(); }
}

const mainlandMobile = /^861[3-9]\d{9}$/;

export function createHook({ verifier, ledger, send, recipients, recipientPolicy = 'allowlist' }) {
  const allowed = new Set(recipients);
  if (recipientPolicy === 'allowlist') {
    if (!allowed.size || [...allowed].some(v => typeof v !== 'string' || !mainlandMobile.test(v))) {
      throw new Error('Explicit mainland China QA recipient allowlist required');
    }
  } else if (recipientPolicy !== 'cn-mobile' || recipients !== undefined) {
    throw new Error('Invalid or conflicting SMS recipient policy');
  }
  return async (body, headers) => {
    if (Buffer.byteLength(body) > 32 * 1024) throw new HookError(413);
    let data;
    try { data = verifier.verify(body, headers); } catch { throw new HookError(401); }
    // GoTrue stores phone in E.164 digits (without '+'). Also accept an
    // explicit E.164 '+' from compatible versions, never infer a country.
    const phone = typeof data?.user?.phone === 'string' ? data.user.phone.replace(/^\+/, '') : '';
    const otp = data?.sms?.otp;
    if (!mainlandMobile.test(phone) || (recipientPolicy === 'allowlist' && !allowed.has(phone)) ||
        typeof otp !== 'string' || !/^\d{6}$/.test(otp)) throw new HookError(400);
    const reservation = ledger.reserve(phone, otp);
    if (reservation.sent) return {};
    try {
      await send(phone.slice(2), otp);
      ledger.finish(reservation.id, 'sent');
      return {};
    } catch {
      ledger.finish(reservation.id, 'failed');
      throw new HookError(502);
    }
  };
}
