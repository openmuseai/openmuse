// Fixed Desktop DSH composition for App Store and managed model sessions.
// The conversation store still uses DSH_HOME.
import { mkdtempSync, writeFileSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { createRequire } from 'node:module';
import { fileURLToPath, pathToFileURL } from 'node:url';
// The pinned Node supports execve. Use its built-in internal module loader
// instead of mapping the optional loader addon out of a writable cache.
// execve preserves PID, stdio, parentage and the inherited macOS sandbox.
if (!process.execArgv.includes('--expose-internals')) {
  process.execve(process.execPath, [process.execPath, '--expose-internals', ...process.argv.slice(1)], process.env);
}

const managed = process.env.OPENMUSE_DSH_MANAGED === '1';
const anchor = managed
  ? join(process.env.OPENMUSE_DSH_CLOSURE, 'node_modules', '@deepseek-ai', 'dsh', 'package.json')
  : fileURLToPath(new URL('./@deepseek-ai/dsh/package.json', import.meta.url));
const closure = createRequire(anchor);
const resolve = name => pathToFileURL(closure.resolve(name)).href;
const { boot, initProfile, loadProfileDirectory, loadOverlayPatches } = await import(resolve('@deepseek-ai/dsh-app-boot'));
const { provideCmdline } = await import(resolve('@deepseek-ai/dsh-cmdline'));
const { createLaunchEnvironmentSnapshot, DSH_LAUNCH_ENVIRONMENT_KEY }
  = await import(resolve('@deepseek-ai/dsh-launch-environment'));
const scratch = mkdtempSync(join(tmpdir(), 'openmuse-store-dsh-'));
const storeOnly = /@deepseek-ai\/dsh-(?:otel|session-telemetry-otel|host-product-telemetry-otel|client-product-analytics|plugin-manager|hmr|config-editor|tool-cordis|cordis-host-runner|tool-bash|tool-pwsh|terminal|api-terminal|ptc-|workflow-ptc|tool-workflow|host-open-in-app|client-ui-(?:cordis|plugin-manager|settings-plugins|sidebar-terminal|open-in-app))/;
const allManaged = /(?:@deepseek-ai\/dsh-(?:llm-deepseek(?:-api-key|-account)?|llm-retry|client-ui-settings-models|config-editor|plugin-manager|hmr|otel|session-telemetry-otel|host-product-telemetry-otel|client-product-analytics)$|dsh-model-capabilities)/;
function restrict(value) {
  if (Array.isArray(value)) return value.map(restrict);
  if (!value || typeof value !== 'object') return value;
  const result = Object.fromEntries(Object.entries(value).map(([k,v]) => [k,restrict(v)]));
  if (typeof result.name === 'string') {
    const inStore = !managed || process.env.OPENMUSE_DSH_APP_STORE === '1';
    if (inStore && storeOnly.test(result.name) || managed && allManaged.test(result.name)) result.disabled = true;
    if (managed && result.id === 'llm-pi-ai') {
      result.config = { providers: { 'openmuse-managed': {
        api: 'openai-completions', apiKeyEnv: 'OPENMUSE_DSH_BROKER_CAPABILITY',
        baseURL: process.env.OPENMUSE_DSH_BROKER_ORIGIN,
        models: [{ id: process.env.OPENMUSE_DSH_MODEL_ALIAS,
          contextWindow: Number(process.env.OPENMUSE_DSH_MODEL_CONTEXT),
          maxTokens: Number(process.env.OPENMUSE_DSH_MODEL_OUTPUT) }],
        compat: { maxTokensField: 'max_tokens' },
      } } };
    }
    if (managed && result.id === 'agent-default-model') result.config = {
      provider: 'openmuse-managed', model: process.env.OPENMUSE_DSH_MODEL_ALIAS,
    };
    // Resolve the signed, closed package set here. No writable profile
    // resolver or native Node loader interception is needed.
    if (result.name.startsWith('@')) result.name = resolve(result.name);
  }
  return result;
}
let ctx;
async function stop(code) {
  const timer = setTimeout(() => process.exit(code), 5000);
  timer.unref();
  try { await ctx?.fiber.dispose(); } finally {
    rmSync(scratch, {recursive:true, force:true}); process.exit(code);
  }
}
const parent = process.ppid;
const parentWatch = setInterval(() => { if (process.ppid === 1 || process.ppid !== parent) void stop(0); }, 1000);
parentWatch.unref();
process.on('SIGTERM', () => void stop(0));
process.on('SIGINT', () => void stop(0));
try {
  if (managed && (!process.env.OPENMUSE_DSH_MODEL_ALIAS || !process.env.OPENMUSE_DSH_BROKER_CAPABILITY ||
      !/^http:\/\/127\.0\.0\.1:[0-9]+\/v1$/.test(process.env.OPENMUSE_DSH_BROKER_ORIGIN ?? ''))) {
    throw new Error('MODEL_BROKER_CONFIG_INVALID');
  }
  initProfile(scratch, ['@deepseek-ai/dsh-base', '@deepseek-ai/dsh-web-app']);
  const profile = loadProfileDirectory('OpenMuse Store', scratch, anchor, {userLayer:false});
  if (profile.skippedBundles.length) throw new Error(JSON.stringify(profile.skippedBundles));
  const overlays = [];
  for (let i=2; i<process.argv.length; i+=2) {
    if (process.argv[i] !== '--patch' || !process.argv[i+1]) throw new Error('Invalid Store launcher argument');
    overlays.push(...loadOverlayPatches('OpenMuse Store', process.argv[i+1]));
  }
  const patches = restrict([...profile.layers.flatMap(layer=>layer.patches), ...overlays]);
  if (!managed && process.env.OPENMUSE_STORE_DUMP === '1') {
    console.log(JSON.stringify(patches)); rmSync(scratch,{recursive:true,force:true});
  } else {
    const root = join(scratch,'cordis.yml'); writeFileSync(root,'[]\n');
    const listeners = new Set(); let ready = false;
    ctx = await boot('OpenMuse Store', root, patches, async host => {
      host.provide(DSH_LAUNCH_ENVIRONMENT_KEY, createLaunchEnvironmentSnapshot([{source:'process',values:process.env}]));
      // No profileContext: package management, HMR and configuration editing
      // cannot obtain a writable runtime composition.
      provideCmdline(host,{args:['--host','127.0.0.1','--port','0','--no-open'],exit:code=>void stop(code),
        ready:{onReady(fn){if(ready)fn();else listeners.add(fn);return()=>listeners.delete(fn);}}});
    });
    ready = true; for (const fn of listeners) fn(); listeners.clear();
  }
} catch(error) { console.error(managed ? 'Managed DSH initialization failed' : error); await stop(1); }
