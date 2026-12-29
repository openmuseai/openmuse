// Keep non-persistent previews out of DSH's durable attachment store. The hook
// runs on the transient pi-ai request, after history and tool conversion.
import { readFileSync, writeFileSync } from 'node:fs';
import { createHash } from 'node:crypto';
import { resolve } from 'node:path';
const file = resolve(process.argv[2], 'node_modules/@deepseek-ai/dsh-llm-pi-ai/lib/index.js');
const current = readFileSync(file, 'utf8');
const line = '\t\t\t\tconst iterator = toStreamChunks(snapshot.models.streamSimple(model, context, {';
const hook = '\t\t\t\toptions[Symbol.for("openmuse.turnPreviews")]?.(context, model);\n';
const upstream = current.replace(hook, '');
if (createHash('sha256').update(upstream).digest('hex') !==
    'd46dbc30aeb3414190000e6f8aeaaf994246b5e5c651de07639f4a7e92de37ef' ||
    upstream.split(line).length !== 2) {
  throw Error('Review the pinned DSH pi-ai request adapter before upgrading');
}
const patched = upstream.replace(line, hook + line);
if (process.argv.includes('--check')) {
  if (current !== patched) throw Error('Missing turn preview adapter');
} else if (current !== patched) writeFileSync(file, patched);
