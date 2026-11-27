import { performance } from 'node:perf_hooks';
import { randomUUID } from 'node:crypto';

export class NavigationError extends Error {
  constructor(code) { super(code); this.code = code; }
}
export const fail = (code) => { throw new NavigationError(code); };
const operations = new Set(['definition', 'references', 'implementation', 'hover']);
const defaults = Object.freeze({
  maxInstances: 2, maxPending: 8,
  queryTimeoutMs: 5_000, startupTimeoutMs: 15_000,
  maxDocumentBytes: 1_048_576, maxResults: 100,
});

export function checkAbort(signal) {
  if (signal?.aborted) throw signal.reason instanceof NavigationError
    ? signal.reason : new NavigationError('CANCELLED');
}
export function abortable(promise, signal) {
  if (!signal) return promise;
  if (signal.aborted) return Promise.reject(signal.reason instanceof NavigationError
    ? signal.reason : new NavigationError('CANCELLED'));
  return new Promise((resolve, reject) => {
    const abort = () => reject(signal.reason instanceof NavigationError
      ? signal.reason : new NavigationError('CANCELLED'));
    signal.addEventListener('abort', abort, { once: true });
    Promise.resolve(promise).then(resolve, reject).finally(() => signal.removeEventListener('abort', abort));
  });
}

/** No process, timer, filesystem access or network work is performed by construction
 * or enable(). The resource owner and backend factory are installed by a trusted
 * Host adapter, never supplied in a remote navigation request. */
export class CodeNavigationService {
  #enabled = false;
  #epoch = 0;
  #entries = new Map();
  #requests = new Set();
  #stopping;
  constructor({ owner, backendFactory, limits = {}, trace = () => {} }) {
    this.owner = owner;
    this.backendFactory = backendFactory;
    this.trace = trace;
    this.limits = Object.freeze({ ...defaults, ...limits });
    for (const [key, value] of Object.entries(this.limits)) {
      if (!(key in defaults) || !Number.isSafeInteger(value) || value < 1) fail('INVALID_POLICY');
    }
  }
  get status() {
    return { enabled: this.#enabled, stopping: !!this.#stopping,
      instances: this.#entries.size, pending: this.#requests.size };
  }
  enable() {
    if (this.#stopping) fail('STOPPING');
    this.#enabled = true;
  }
  async disable() { this.#enabled = false; await this.stopAll(); }
  async stopAll() {
    if (this.#stopping) return this.#stopping;
    this.#epoch++;
    for (const request of this.#requests) request.abort(new NavigationError('DISABLED'));
    this.#stopping = (async () => {
      const results = await Promise.allSettled([...this.#entries.values()].map(e => this.#stop(e)));
      if (results.some(r => r.status === 'rejected')) fail('STOP_FAILED');
    })();
    try { await this.#stopping; } finally { this.#stopping = undefined; }
  }
  async #stop(entry) {
    if (entry.stopping) return entry.stopping;
    entry.lifecycle.abort(new NavigationError('DOCUMENT_CLOSED'));
    entry.stopping = (async () => {
      await entry.backend?.stop();
      if (this.#entries.get(entry.key) === entry) this.#entries.delete(entry.key);
    })();
    try { await entry.stopping; } catch (error) {
      entry.stopping = undefined; // Keep a failed instance visible and retryable.
      throw error;
    }
  }
  async stopWorkspace(workspaceKey) {
    for (const request of this.#requests) {
      if (request.workspaceKey === workspaceKey) request.abort(new NavigationError('DOCUMENT_CLOSED'));
    }
    const results = await Promise.allSettled([...this.#entries.values()]
      .filter(entry => entry.workspaceKey === workspaceKey).map(entry => this.#stop(entry)));
    if (results.some(result => result.status === 'rejected')) fail('STOP_FAILED');
  }
  #emit(event) {
    try { this.trace({ v: 1, ...event }); } catch { /* Diagnostics cannot break navigation. */ }
  }
  async query(input, { access, signal } = {}) {
    if (!this.#enabled) fail('DISABLED');
    if (this.#stopping) fail('STOPPING');
    if (!input || !operations.has(input.operation) ||
        typeof input.version !== 'string' || !input.version ||
        !Number.isSafeInteger(input.position?.line) || input.position.line < 0 ||
        !Number.isSafeInteger(input.position?.character) || input.position.character < 0) fail('INVALID_QUERY');
    checkAbort(signal);
    if (this.#requests.size >= this.limits.maxPending) fail('BUSY');
    const controller = new AbortController();
    this.#requests.add(controller);
    const abort = () => controller.abort(new NavigationError('CANCELLED'));
    signal?.addEventListener('abort', abort, { once: true });
    const epoch = this.#epoch;
    const traceId = randomUUID();
    const started = performance.now();
    let entry, timer, task, status = 'ok', cold = false;
    const arm = ms => {
      clearTimeout(timer);
      timer = setTimeout(() => controller.abort(new NavigationError('TIMEOUT')), Math.max(1, ms - (performance.now() - started)));
    };
    arm(this.limits.startupTimeoutMs);
    try {
      const document = await abortable(this.owner.authorizeAndRead(input, access, controller.signal), controller.signal);
      checkAbort(controller.signal);
      if (epoch !== this.#epoch || !this.#enabled) fail('DISABLED');
      if (document.version !== input.version) fail('VERSION_MISMATCH');
      if (typeof document.text !== 'string' || Buffer.byteLength(document.text) > this.limits.maxDocumentBytes) fail('DOCUMENT_TOO_LARGE');
      const line = document.text.split('\n')[input.position.line];
      if (line === undefined || input.position.character > line.length) fail('INVALID_POSITION');
      for (const key of ['partition', 'workspaceKey', 'profile', 'rootUri', 'uri', 'languageId']) {
        if (typeof document[key] !== 'string' || !document[key]) fail('INVALID_DOCUMENT');
      }
      controller.workspaceKey = document.workspaceKey;
      const key = JSON.stringify([document.partition, document.workspaceKey, document.profile]);
      entry = this.#entries.get(key);
      if (entry?.stopping) fail('STOPPING');
      if (!entry) {
        // A quiet workspace with open files still owns its LS. Capacity cannot
        // evict it; the user can close its last code preview or stop it manually.
        if (this.#entries.size >= this.limits.maxInstances) fail('BUSY');
        if (epoch !== this.#epoch) fail('DISABLED');
        if (this.#entries.has(key)) fail('BUSY');
        // Factory only creates a handle. start() is the sole process-spawn path.
        entry = { key, lifecycle: new AbortController(), workspaceKey: document.workspaceKey, backend: this.backendFactory(document), tail: Promise.resolve(), users: 0, ready: false };
        this.#entries.set(key, entry);
      }
      cold = !entry.ready;
      arm(cold ? this.limits.startupTimeoutMs : this.limits.queryTimeoutMs);
      entry.users++;
      const queued = performance.now();
      const work = entry.tail.then(async () => {
        checkAbort(controller.signal);
        if (epoch !== this.#epoch || entry.stopping) fail('DISABLED');
        this.#emit({ traceId, stage: 'queue', elapsedMs: performance.now() - queued });
        try {
          if (!entry.ready) {
            const begin = performance.now();
            entry.starting ??= Promise.resolve()
              .then(() => entry.backend.start(document, entry.lifecycle.signal))
              .then(() => { entry.ready = true; })
              .catch(async error => { await this.#stop(entry); throw error; });
            await abortable(entry.starting, controller.signal);
            this.#emit({ traceId, stage: 'initialize', elapsedMs: performance.now() - begin });
          }
          await abortable(this.owner.assertCurrent(document, access, controller.signal), controller.signal);
          const begin = performance.now();
          const result = await abortable(entry.backend.query(document, input, controller.signal), controller.signal);
          this.#emit({ traceId, stage: 'query', elapsedMs: performance.now() - begin });
          await abortable(this.owner.assertCurrent(document, access, controller.signal), controller.signal);
          checkAbort(controller.signal);
          if (input.operation === 'hover') return { kind: 'hover', hover: result.hover, basis: 'semantic' };
          if (!Array.isArray(result.locations)) fail('MALFORMED_RESPONSE');
          const matches = [];
          for (const location of result.locations.slice(0, this.limits.maxResults)) {
            matches.push(await abortable(this.owner.resolveLocation(location, document, access, controller.signal), controller.signal));
          }
          await abortable(this.owner.assertCurrent(document, access, controller.signal), controller.signal);
          checkAbort(controller.signal);
          return { kind: 'locations', matches, truncated: result.locations.length > this.limits.maxResults, basis: 'semantic' };
        } catch (error) {
          // A request timeout/cancellation is not a process lifetime policy.
          // An incomplete startup or broken transport must still be cleaned up.
          if (['CONNECTION_CLOSED', 'PROCESS_EXITED', 'MALFORMED_RESPONSE'].includes(error.code)) await this.#stop(entry);
          throw error;
        }
      });
      task = work.finally(() => { entry.users--; });
      entry.tail = task.catch(() => {});
      // Queued cancellation returns immediately, but keeps its admission slot
      // until the bounded queue drains; repeated cancellations cannot grow it.
      return await abortable(task, controller.signal);
    } catch (error) {
      status = controller.signal.aborted ? controller.signal.reason.code : (error.code ?? 'FAILED');
      if (controller.signal.aborted) throw controller.signal.reason;
      throw error;
    } finally {
      clearTimeout(timer);
      if (task) task.finally(() => this.#requests.delete(controller)).catch(() => {});
      else this.#requests.delete(controller);
      signal?.removeEventListener('abort', abort);
      this.#emit({ traceId, stage: 'total', status, cold, elapsedMs: performance.now() - started,
        instances: this.#entries.size });
    }
  }
}

/** Independent service-plugin lifecycle; settings persistence and remote access
 * remain with the resource Host. Import/activate never starts a language process. */
export function createCodeNavigationPlugin(options) {
  const service = new CodeNavigationService(options);
  return { id: 'com.openmuse.code-navigation', service,
    activate: async () => {}, deactivate: () => service.disable() };
}
