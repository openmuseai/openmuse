import { DatabaseSync } from 'node:sqlite';
import { randomBytes } from 'node:crypto';

// The gateway is the only writer. SQLite transactions preserve task/event ordering.
export class TaskStore {
  #watchers = new Map();
  // Notifications carry no content. Each reader resumes from its own cursor.
  waitForChange(id, signal, timeoutMs) {
    return new Promise(resolve => {
      if (signal.aborted) return resolve(false);
      const listeners = this.#watchers.get(id) ?? new Set();
      this.#watchers.set(id, listeners);
      const wake = () => finish(true);
      const stop = () => finish(false);
      const timer = setTimeout(stop, timeoutMs);
      const finish = changed => {
        clearTimeout(timer);
        signal.removeEventListener('abort', stop);
        listeners.delete(wake);
        if (!listeners.size) this.#watchers.delete(id);
        resolve(changed);
      };
      listeners.add(wake);
      signal.addEventListener('abort', stop, { once: true });
    });
  }
  constructor(path = ':memory:') {
    this.db = new DatabaseSync(path);
    this.db.exec(`PRAGMA journal_mode=WAL;
      CREATE TABLE IF NOT EXISTS tasks (
        id TEXT PRIMARY KEY, subject TEXT NOT NULL, workspace TEXT NOT NULL,
        title TEXT NOT NULL, updated INTEGER NOT NULL);
      CREATE TABLE IF NOT EXISTS managed_runs (
        lease TEXT PRIMARY KEY, run TEXT NOT NULL,
        intent TEXT NOT NULL CHECK(intent IN ('finish', 'revoke')));
      CREATE TABLE IF NOT EXISTS task_events (
        task TEXT NOT NULL REFERENCES tasks(id), seq INTEGER NOT NULL,
        body TEXT NOT NULL, PRIMARY KEY(task, seq));`);
  }
  // A new process cannot recover a live model capability. Only persist the
  // identifiers needed to release the reservation, never account/grant tokens.
  recordRun(lease, run, intent) {
    this.db.prepare(`INSERT INTO managed_runs VALUES(?,?,?)
      ON CONFLICT(lease) DO UPDATE SET intent=excluded.intent WHERE run=excluded.run`)
      .run(lease, run, intent);
  }
  interruptedRuns() {
    return this.db.prepare('SELECT lease AS ref, run AS runId, intent FROM managed_runs').all();
  }
  forgetRun(lease, run) {
    this.db.prepare('DELETE FROM managed_runs WHERE lease=? AND run=?').run(lease, run);
  }
  list(subject, workspaces) {
    return this.db.prepare('SELECT id, workspace AS workspaceId, title, updated FROM tasks WHERE subject=? ORDER BY updated DESC LIMIT 100')
      .all(subject).filter(task => workspaces.includes(task.workspaceId));
  }
  create(subject, workspace) {
    if (this.db.prepare('SELECT count(*) AS n FROM tasks WHERE subject=?').get(subject).n >= 100) throw Error('TASK_LIMIT');
    const id = randomBytes(32).toString('hex');
    this.db.prepare('INSERT INTO tasks VALUES(?,?,?,?,?)').run(id, subject, workspace, '', Date.now());
    return { id, workspaceId: workspace, title: '' };
  }
  get(id, subject) {
    return this.db.prepare('SELECT id, workspace AS workspaceId, title, updated FROM tasks WHERE id=? AND subject=?').get(id, subject);
  }
  events(id, after = 0) {
    return this.db.prepare('SELECT body FROM task_events WHERE task=? AND seq>? ORDER BY seq').all(id, after).map(row => JSON.parse(row.body));
  }
  append(id, event) {
    this.db.exec('BEGIN IMMEDIATE');
    try {
      const { n } = this.db.prepare('SELECT count(*) AS n FROM task_events WHERE task=?').get(id);
      if (n >= 2048) throw Error('TASK_EVENT_LIMIT');
      const record = { ...event, seq: n + 1, time: Date.now() };
      this.db.prepare('INSERT INTO task_events VALUES(?,?,?)').run(id, n + 1, JSON.stringify(record));
      this.db.prepare('UPDATE tasks SET updated=? WHERE id=?').run(Date.now(), id);
      if (event.method === 'user.text') this.db.prepare("UPDATE tasks SET title=? WHERE id=? AND title=''").run(event.params.text.slice(0, 80), id);
      this.db.exec('COMMIT');
      for (const wake of this.#watchers.get(id) ?? []) wake();
      return record;
    } catch (error) { this.db.exec('ROLLBACK'); throw error; }
  }
  close() { this.db.close(); }
}
