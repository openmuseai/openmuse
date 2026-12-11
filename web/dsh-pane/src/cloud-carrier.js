import {createElement, useEffect, useState} from 'react'
const channel = 'openmuse.dsh.frontend/v1'

export function createCloudCarrierState() {
  const listeners = new Set()
  return {
    current: undefined,
    subscribe(fn) { listeners.add(fn); return () => listeners.delete(fn) },
    accept(state) {
      if (!Number.isSafeInteger(state?.revision) || state.revision < 0 ||
          (this.current && state.revision <= this.current.revision)) return
      this.current = state
      for (const fn of listeners) fn(state)
    },
  }
}

export async function connectCloudCarrier() {
  const bridge = createCloudCarrierState()
  if (parent !== window) {
    const nonce = location.hash.slice(1)
    if (!/^[a-f0-9]{64}$/.test(nonce)) throw Error('INVALID_CLOUD_CARRIER')
    let nextId = 0
    const pending = new Map()
    let ready
    const initial = new Promise(resolve => { ready = resolve })
    const post = message => parent.postMessage(JSON.stringify({channel, nonce, ...message}), location.origin)
    const receive = event => {
      // The authenticated embedding application supplies the bounded task
      // journal. A long valid history must not silently stop synchronization.
      // Untrusted commands remain bounded by the Host's request boundary.
      if (event.source !== parent || event.origin !== location.origin || typeof event.data !== 'string') return
      let message
      try { message = JSON.parse(event.data) } catch { return }
      if (message.channel !== channel || message.nonce !== nonce) return
      if (message.kind === 'snapshot' || message.kind === 'response') {
        if (message.snapshot) { bridge.accept(message.snapshot); ready() }
        if (message.kind === 'response') {
          const waiter = pending.get(message.id)
          if (waiter) { clearTimeout(waiter.timer); pending.delete(message.id); message.error ? waiter.reject(Error(message.error)) : waiter.resolve(message.value) }
        }
      }
    }
    window.addEventListener('message', receive)
    bridge.request = (method, input) => new Promise((resolve, reject) => {
      const id = ++nextId
      const timer = setTimeout(() => { pending.delete(id); reject(Error('CLOUD_CARRIER_TIMEOUT')) }, 120000)
      pending.set(id, {resolve, reject, timer})
      post({kind:'request', id, method, input})
    })
    window.addEventListener('pagehide', () => {
      window.removeEventListener('message', receive)
      for (const waiter of pending.values()) { clearTimeout(waiter.timer); waiter.reject(Error('CLOUD_CARRIER_CLOSED')) }
      pending.clear()
    }, {once:true})
    post({kind:'ready'})
    await initial
  } else {
    const read = await fetch('./snapshot', {credentials:'same-origin', cache:'no-store', redirect:'error'})
    if (!read.ok) throw Error('CLOUD_CARRIER_UNAVAILABLE')
    bridge.accept(await read.json())
    bridge.request = async (method, input) => {
      const response = await fetch('./bridge', {method:'POST', credentials:'same-origin', cache:'no-store', redirect:'error', headers:{'content-type':'application/json'}, body:JSON.stringify({method, input})})
      if (!response.ok) throw Error('CLOUD_CARRIER_REQUEST_FAILED')
      const result = await response.json()
      if (result.snapshot) bridge.accept(result.snapshot)
      return result.value
    }
    const stream = new EventSource('./events')
    stream.onmessage = event => { bridge.accept(JSON.parse(event.data)) }
    window.addEventListener('pagehide', () => stream.close(), {once:true})
  }
  return bridge
}

// Install through a regular client plugin and public services. All layout,
// messages, Markdown, tools, deliverable cards and input stay upstream-owned.
export function installCloudPresentation(ctx, bridge) {
  if (ctx.connection.isLoopback) throw Error('CLOUD_CARRIER_MUST_BE_REMOTE')
  installCloudResourcePreview(ctx, bridge)
  let selected, stopDraft = () => {}, serial = Promise.resolve()
  const update = state => {
    serial = serial.then(async () => {
      if (bridge.current.context !== state.context) return
      ctx.locale.setLocale(state.language === 'zh' ? 'zh' : 'en')
      ctx.theme.setTheme(state.appearance === 'dark' ? 'dark' : 'light')
      // A navigation generation is announced before its task read completes.
      // The previous input still belongs to the old task until loading ends.
      if (state.loading) return
      if (selected !== state.context) {
        stopDraft(); stopDraft = () => {}
        selected = state.context
        await ctx.sessions.refresh()
        if (bridge.current.context !== state.context) return
        ctx.uiWorkspace.openSession(state.sessionId)
        await ctx.sessions.using(state.sessionId, {source:'workspaceOperation'}, async reference => {
          await reference.ready
          if (bridge.current.context !== state.context) return
          const scope = ctx.sessions.scope(state.sessionId)
          const input = ctx.conversation.input.for(scope)
          input.setDraft(state.draft || '')
          let previous = input.state.getSnapshot().draft
          stopDraft = input.state.subscribe(() => {
            const text = input.state.getSnapshot().draft
            if (text === previous) return
            previous = text
            // Never replay a draft or an unacknowledged send on carrier loss.
            bridge.request('draft', {context:state.context, text}).catch(() => {})
          })
        })
      }
      ctx.conversation.blocks.set(state.sessionId, state.loading || !state.canSend ? {reason:state.unavailableLabel} : undefined)
    }).catch(() => { console.error('Cloud frontend presentation failed') })
  }
  const off = bridge.subscribe(update)
  update(bridge.current)
  ctx.effect(() => () => { off(); stopDraft() }, 'openmuse cloud presentation lifecycle')
}

// The backend exposes authorized resource references, not a Host filesystem.
// Register the public sidebar resource port so native cards and chat links
// retain their standard interaction and delegate preview to the owning Host.
function installCloudResourcePreview(ctx, bridge) {
  const id = 'openmuse-cloud-resource'
  const resolve = address => {
    try {
      const url = new URL(address), state = bridge.current
      const parts = url.pathname.split('/').slice(1).map(decodeURIComponent)
      if (url.protocol !== 'dsh-resource:' || url.hostname !== 'file' ||
          parts.length !== 3 || parts[0] !== 'session' || parts[1] !== state.sessionId) return
      return projectResource(state, parts[2])
    } catch { return }
  }
  ctx.effect(() => ctx.sidebarRightTabs.register({id, kind:id,
    patterns:['dsh-resource://file/session/**'], priority:'extension',
    canOpen:address => !!resolve(address), title:() => bridge.current.resourceLabel,
  }), 'cloud resource type')
  function Preview({useTabInfo}) {
    const {tab} = useTabInfo(), [failed, setFailed] = useState(false)
    const open = async () => {
      const state = bridge.current, resource = resolve(tab.contentId)
      if (!resource) { setFailed(true); return }
      setFailed(false)
      try { await bridge.request('openResource', {context:state.context, resource}) }
      catch { if (!tab.signal.aborted) setFailed(true) }
    }
    useEffect(() => { void open() }, [tab.contentId, tab.navigation.revision])
    return createElement('button', {type:'button', onClick:open},
      failed ? bridge.current.retryLabel : bridge.current.resourceLabel)
  }
  ctx.effect(() => ctx.slots.inject('sidebar.right.pane.tab', () =>
    ctx.slots.register({name:'sidebar.right.pane.tab', key:id}, Preview)), 'cloud resource body')
}

function projectResource(state, path) {
  // Filenames are presentation-owned and unique within this view. The actual
  // resource must still be present in the controller's authoritative journal.
  let ordinal = 0
  for (const row of state.records) if (row.method === 'artifact.ready') {
    const name = ++ordinal === 1 ? 'Document.docx' : `Document ${ordinal}.docx`
    if (path === name) return row.params?.resourceRef
  }
}

export function installCloudFileActions(bridge, project) {
  const nativeFetch = globalThis.fetch.bind(globalThis)
  globalThis.fetch = async (input, init) => {
    const url = new URL(input instanceof Request ? input.url : input, location.href)
    if (url.origin !== location.origin) return new Response(null, {status:403})
    if (url.pathname.endsWith('/api/present.host')) {
      return Response.json({name:bridge.current.resourceLabel, available:true, fileManager:null})
    }
    if (url.pathname.endsWith('/api/present.open')) {
      const state = bridge.current
      const seq = Number(url.searchParams.get('seq')), index = Number(url.searchParams.get('index'))
      const event = project(state).records[seq]?.event
      const file = event?.type === 'deliverables/presented' && event.data.files[index]
      if (init?.method !== 'POST' || url.searchParams.get('sessionId') !== state.sessionId || !file?.resourceRef || url.searchParams.has('action') || url.searchParams.has('application')) return new Response(null, {status:422})
      await bridge.request('openResource', {context:state.context, resource:file.resourceRef})
      return new Response(null, {status:200})
    }
    // Upstream extensions cannot escape the semantic capability boundary.
    if (url.pathname.includes('/api/')) return Response.json({error:'UNSUPPORTED_CLOUD_CAPABILITY'}, {status:422})
    return nativeFetch(input, init)
  }
}
