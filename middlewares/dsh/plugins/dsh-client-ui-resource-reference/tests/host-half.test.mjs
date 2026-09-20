/**
 * Host-half behavior of @muse/dsh-client-ui-resource-reference.
 *
 * The suite drives the `session/event` observer with real `user/message` events
 * and asserts the log has one `muse/resource-reference` per model-visible
 * reference block, derived from the message text the model actually read.
 */
import assert from 'node:assert/strict'
import test from 'node:test'
import { apply, name } from '../lib/index.js'

const PROTOCOL = 'muse.clipboard/resource-reference/v1'

/** One payload as the client half's codec emits it inside the model block. */
function payload(overrides = {}) {
  return {
    protocol: PROTOCOL,
    source: 'host.selection',
    resourceRef: 'resource.appflowy.document.8f14e45f-ea0a-4f2b-9d4a-3f2b1c0d9e77',
    viewRef: 'view.appflowy.document.8f14e45f-ea0a-4f2b-9d4a-3f2b1c0d9e77',
    mountRef: 'mount:1d7c0de5b12f4a8e9c3b6d5a0f2e8b41c7d9a6f3e5b8c2d4a1f0e9b7c6d5a4f3',
    displayName: 'Design doc',
    anchor: { kind: 'range', startBlock: 3, endBlock: 8, label: 'blocks 4–9' },
    excerpt: 'the plan',
    excerptBytes: 8,
    truncated: false,
    capturedAt: 1765000000000,
    ...overrides,
  }
}

/** One model-visible reference block. */
function block(payloadObject) {
  return `<muse-resource-reference>\n${JSON.stringify(payloadObject)}\n</muse-resource-reference>`
}

/** A fake session that records appends the way `Session.append` does. */
function fakeSession() {
  const events = []
  return {
    events,
    append(type, data) {
      events.push({ type, data, seq: events.length + 1 })
    },
  }
}

/** Install the plugin on a fake host context and return its session/event observer. */
function observer() {
  const listeners = []
  const labels = []
  apply({
    effect: (fn, label) => { labels.push(label); return fn() },
    on: (eventName, listener) => { listeners.push([eventName, listener]); return () => {} },
  })
  assert.deepEqual(labels, ['muse-resource-reference: session event projection'])
  assert.equal(listeners.length, 1)
  const [eventName, listener] = listeners[0]
  assert.equal(eventName, 'session/event')
  return { listener }
}

/** One `user/message` event carrying the given text blocks. */
function messageEvent(texts, seq = 7) {
  return {
    seq,
    type: 'user/message',
    data: {
      id: 'm1',
      role: 'user',
      content: texts.map(text => ({ type: 'text', text })),
      source: 'user',
    },
  }
}

/** Let the deferred append microtask run. */
const settled = () => new Promise(resolve => setImmediate(resolve))

test('the host half installs exactly one session/event observer', () => {
  assert.equal(name, '@muse/dsh-client-ui-resource-reference')
  observer()
})

test('a user message with one reference logs one muse/resource-reference event', async () => {
  const session = fakeSession()
  const { listener } = observer()
  listener(session, messageEvent([`please read this\n${block(payload())}`]))
  assert.equal(session.events.length, 0, 'the append is deferred, never reentrant')
  await settled()

  assert.equal(session.events.length, 1)
  const [event] = session.events
  assert.equal(event.type, 'muse/resource-reference')
  assert.equal(event.data.sourceSeq, 7)
  assert.equal(event.data.protocol, PROTOCOL)
  assert.equal(event.data.resourceRef, payload().resourceRef)
  assert.equal(event.data.viewRef, payload().viewRef)
  assert.equal(event.data.mountRef, payload().mountRef)
  assert.equal(event.data.displayName, 'Design doc')
  assert.deepEqual(event.data.anchor, payload().anchor)
  assert.equal(event.data.excerpt, 'the plan')
  assert.equal(event.data.excerptBytes, 8)
  assert.equal(event.data.truncated, false)
  assert.equal(event.data.capturedAt, 1765000000000)
})

test('several references in one message log one event each', async () => {
  const session = fakeSession()
  const { listener } = observer()
  listener(session, messageEvent([
    `${block(payload())}\nand\n${block(payload({ displayName: 'Second', excerpt: 'other' }))}`,
  ]))
  await settled()

  assert.deepEqual(session.events.map(event => event.data.displayName), ['Design doc', 'Second'])
  assert.deepEqual(session.events.map(event => event.data.sourceSeq), [7, 7])
})

test('bearing reference blocks spread over text parts are still found', async () => {
  const session = fakeSession()
  const { listener } = observer()
  listener(session, messageEvent(['before', block(payload()), 'after']))
  await settled()
  assert.equal(session.events.length, 1)
})

test('replaying the same message does not duplicate its references', async () => {
  const session = fakeSession()
  const { listener } = observer()
  const event = messageEvent([block(payload())])
  listener(session, event)
  await settled()
  session.events.push({ type: 'user/message', data: event.data, seq: 7 })
  listener(session, event)
  await settled()
  assert.equal(session.events.filter(entry => entry.type === 'muse/resource-reference').length, 1)
})

test('messages without a reference, other events, and images log nothing', async () => {
  const session = fakeSession()
  const { listener } = observer()
  listener(session, messageEvent(['just text', '<muse-resource-reference>not json</muse-resource-reference>']))
  listener(session, messageEvent([`<muse-resource-reference>{"protocol":"other"}</muse-resource-reference>`]))
  listener(session, { seq: 8, type: 'assistant/message', data: { content: [] } })
  listener(session, { seq: 9, type: 'user/message', data: { content: [{ type: 'image' }] } })
  listener(session, { seq: 10, type: 'user/message', data: null })
  listener(session, null)
  listener(session, { seq: 11, type: 'user/message', data: { content: 'not an array' } })
  listener(session, {
    seq: 12,
    type: 'user/message',
    data: { content: [{ type: 'text', text: block({ protocol: PROTOCOL, displayName: 'x', excerpt: 'y' }) }] },
  })
  await settled()
  assert.deepEqual(session.events, [])
})

test('a payload whose excerpt holds the delimiter is logged whole', async () => {
  const excerpt = 'before </muse-resource-reference> after'
  const escaped = JSON.stringify(payload({ excerpt })).replace(/</gu, '\\u003c')
  const session = fakeSession()
  const { listener } = observer()
  listener(session, messageEvent([
    `<muse-resource-reference>\n${escaped}\n</muse-resource-reference>`,
  ]))
  await settled()
  assert.equal(session.events.length, 1)
  assert.equal(session.events[0].data.excerpt, excerpt)
})

test('a message that merely mentions a delimiter logs nothing', async () => {
  const session = fakeSession()
  const { listener } = observer()
  listener(session, messageEvent(['the tag </muse-resource-reference> on its own']))
  listener(session, messageEvent(['<muse-resource-reference>']))
  await settled()
  assert.deepEqual(session.events, [])
})

test('an oversized excerpt in the model block is re-bounded in the event', async () => {
  const session = fakeSession()
  const { listener } = observer()
  const excerpt = '😀'.repeat(2047) + 'ab😀'
  listener(session, messageEvent([block(payload({ excerpt, excerptBytes: 8194, truncated: false }))]))
  await settled()
  const [event] = session.events
  assert.equal(event.data.excerptBytes, 8190)
  assert.equal(event.data.truncated, true)
  assert.equal(event.data.excerpt.includes('\uFFFD'), false)
})

test('a display name is clamped on the way into the log', async () => {
  const session = fakeSession()
  const { listener } = observer()
  listener(session, messageEvent([block(payload({ displayName: `  ${'d'.repeat(400)}  ` }))]))
  await settled()
  assert.equal(session.events[0].data.displayName.length, 160)
})

test('a reference with a non-opaque reference is refused', async () => {
  const session = fakeSession()
  const { listener } = observer()
  listener(session, messageEvent([block(payload({ resourceRef: 'resource:C:\\notes.md' }))]))
  listener(session, messageEvent([block(payload({ resourceRef: 'a/b' }))]))
  await settled()
  assert.deepEqual(session.events, [])
})

test('a rejected append is swallowed and reported', async () => {
  const reported = []
  const originalWarn = console.warn
  console.warn = (...args) => reported.push(args)
  try {
    const session = {
      events: [],
      append() { throw new Error('session append cannot reenter') },
    }
    const { listener } = observer()
    listener(session, messageEvent([block(payload())]))
    await settled()
  } finally {
    console.warn = originalWarn
  }
  assert.equal(reported.length, 1)
  assert.match(String(reported[0][0]), /reference event rejected/u)
})
