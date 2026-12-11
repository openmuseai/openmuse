import {AppWebEntry} from '@deepseek-ai/dsh-client-web'
import {createCloudTransport, projectCloudSession} from './cloud-transport.js'
import {connectCloudCarrier, installCloudPresentation, installCloudFileActions} from './cloud-carrier.js'

let bridge
try {
  bridge = await connectCloudCarrier()
  globalThis.__OpenMuseHostNavigation = 1
  globalThis.__OpenMuseDshPresentation = 'conversation'
  globalThis.__DSH_TRANSPORT__ = createCloudTransport(bridge)
  globalThis.__OpenMuseCloudCarrier = ctx => installCloudPresentation(ctx, bridge)
  installCloudFileActions(bridge, projectCloudSession)
  const entry = new AppWebEntry(document.getElementById('root'))
  await entry.run(error => { throw error })
  window.addEventListener('pagehide', () => { void entry.dispose() }, {once:true})
} catch (error) {
  // Preserve a visible failure; no fake renderer or silently accepted command.
  console.error('DSH frontend initialization failed')
  const root = document.getElementById('root')
  root.textContent = bridge?.current.unavailableLabel || 'DSH unavailable'
  const retry = document.createElement('button')
  retry.textContent = bridge?.current.retryLabel || 'Retry'
  retry.onclick = () => location.reload()
  root.append(retry)
}
