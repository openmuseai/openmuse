// Install only the required native optionals from the existing product lock.
// npm install would resolve the whole optional graph again; verify lock integrity
// and unpack these three artifacts without running third-party lifecycle scripts.
import { readFile, mkdir, writeFile, mkdtemp, rm } from 'node:fs/promises';
import { createHash } from 'node:crypto';
import { execFileSync } from 'node:child_process';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
const arch = { arm64: 'arm64', x64: 'x64' }[process.arch];
if (process.platform !== 'linux' || !arch) throw Error('LINUX_ARCH_UNSUPPORTED');
const lock = JSON.parse(await readFile('package-lock.json', 'utf8'));
const names = [`@deepseek-ai/node-addon-system-linux-${arch}`, `@koromix/koffi-linux-${arch}`, `node-addon-require-builtin-linux-${arch}-gnu`];
const scratch = await mkdtemp(join(tmpdir(), 'native-lock-'));
try {
  for (const name of names) {
    const entry = lock.packages[`node_modules/${name}`];
    if (!entry?.resolved?.startsWith('https://registry.npmjs.org/') || !entry.integrity?.startsWith('sha512-')) throw Error('NATIVE_LOCK_MISSING');
    const response = await fetch(entry.resolved, { signal: AbortSignal.timeout(120000), redirect: 'error' });
    if (!response.ok || Number(response.headers.get('content-length')) > 32 * 1024 * 1024) throw Error('NATIVE_DOWNLOAD_FAILED');
    const bytes = Buffer.from(await response.arrayBuffer());
    if (bytes.length > 32 * 1024 * 1024 || 'sha512-' + createHash('sha512').update(bytes).digest('base64') !== entry.integrity) throw Error('NATIVE_INTEGRITY_FAILED');
    const archive = join(scratch, 'native.tgz'); await writeFile(archive, bytes);
    const directory = join('node_modules', name); await mkdir(directory, { recursive: true });
    execFileSync('tar', ['-xzf', archive, '--strip-components=1', '-C', directory]);
    console.log(JSON.stringify({ name, version: entry.version, integrity: entry.integrity }));
  }
} finally { await rm(scratch, { recursive: true, force: true }); }
