import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtemp, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { TaskStore } from '../task-store.mjs';
import { projectAgentFrame } from '../task-events.mjs';

test('task transcripts survive reopening and remain scoped to their account and workspace', async () => {
  const directory = await mkdtemp(join(tmpdir(), 'openmuse-task-'));
  try {
    let store = new TaskStore(join(directory, 'tasks.sqlite'));
    const task = store.create('a', 'workspace-a');
    store.append(task.id, { method: 'user.text', params: { text: 'Inspect a document' } });
    store.append(task.id, { method: 'assistant.text', params: { text: 'Done' } });
    assert.equal(store.get(task.id, 'b'), undefined);
    assert.deepEqual(store.list('a', ['workspace-b']), []);
    store.close();
    store = new TaskStore(join(directory, 'tasks.sqlite'));
    assert.equal(store.list('a', ['workspace-a'])[0].title, 'Inspect a document');
    assert.deepEqual(store.events(task.id).map(event => event.seq), [1, 2]);
    store.close();
  } finally { await rm(directory, { recursive: true }); }
});

test('DSH tools project stable identities and completion status', () => {
  const event = (type, data) => ({ method: 'session.event', params: { event: { type, data } } });
  assert.equal(projectAgentFrame(event('tool/call', { name: 'bash', callId: 'one', arguments: '{"command":"openmuse inspect"}' })).params.callId, 'one');
  assert.equal(projectAgentFrame(event('tool/result', { message: { toolCallId: 'one', isError: true, content: [{ type: 'text', text: 'denied' }] } })).params.failed, true);
});

test('recorded event time and sequence are server-owned and survive reopening', async () => {
  const directory = await mkdtemp(join(tmpdir(), 'openmuse-event-clock-'));
  try {
    let store = new TaskStore(join(directory, 'tasks.sqlite'));
    const task = store.create('a', 'workspace-a');
    const before = Date.now();
    const event = store.append(task.id, { method: 'user.text', params: { text: 'hello' }, seq: 99, time: 1 });
    assert.equal(event.seq, 1);
    assert.ok(event.time >= before && event.time <= Date.now());
    store.close();
    store = new TaskStore(join(directory, 'tasks.sqlite'));
    assert.deepEqual(store.events(task.id), [event]);
    store.close();
  } finally { await rm(directory, { recursive: true }); }
});
