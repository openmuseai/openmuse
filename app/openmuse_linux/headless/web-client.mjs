// Browser-safe transport plugin. A same-origin BFF owns identity/lease routing;
// the lifecycle API key and sandbox endpoint headers never enter the browser.
export class RemoteAgent {
  constructor({ endpoint, bearer, origin = globalThis.location?.origin, fetchImpl = fetch }) {
    this.endpoint = new URL(endpoint, origin);
    if (!origin || this.endpoint.origin !== origin || !bearer) throw Error('UNTRUSTED_AGENT_ORIGIN');
    this.bearer = bearer; this.fetch = fetchImpl; this.cursor = 0;
  }
  async request(path, { body, signal } = {}) {
    const response = await this.fetch(new URL(path, this.endpoint.href.replace(/\/?$/, '/')), { method: body === undefined ? 'GET' : 'POST', redirect: 'error', credentials: 'same-origin', cache: 'no-store', signal, headers: { authorization: `Bearer ${this.bearer}`, 'content-type': 'application/json' }, body: body === undefined ? undefined : JSON.stringify(body) });
    if (!response.ok) { const error = Error(`AGENT_HTTP_${response.status}`); error.status = response.status; throw error; }
    return response;
  }
  async prompt(text, signal) { return (await this.request('v1/prompt', { body: { text }, signal })).json(); }
  async cancel(signal) { return (await this.request('v1/cancel', { body: {}, signal })).json(); }
  async *events(signal) {
    const response = await this.request(`v1/events?after=${this.cursor}`, { signal });
    const reader = response.body.getReader(); const decoder = new TextDecoder(); let buffer = '';
    try {
      while (true) {
        const { value, done } = await reader.read(); if (done) break;
        buffer += decoder.decode(value, { stream: true });
        if (buffer.length > 2 * 1024 * 1024) throw Error('AGENT_EVENT_LIMIT');
        let end;
        while ((end = buffer.indexOf('\n\n')) !== -1) {
          const packet = buffer.slice(0, end); buffer = buffer.slice(end + 2);
          const data = packet.split('\n').filter(line => line.startsWith('data: ')).map(line => line.slice(6)).join('\n');
          if (!data) continue;
          const event = JSON.parse(data);
          if (!Number.isSafeInteger(event.seq) || event.seq <= this.cursor) continue;
          this.cursor = event.seq; yield event;
        }
      }
    } finally { await reader.cancel().catch(() => {}); reader.releaseLock(); }
  }
  dispose() { this.bearer = ''; this.cursor = 0; }
}
