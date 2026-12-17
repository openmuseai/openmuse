// Build time only. Pin the upstream resolver implementation, use it to
// enumerate the immutable installation, and leave profile resolution live.
import { createHash } from 'node:crypto';
import { readFileSync, writeFileSync, unlinkSync } from 'node:fs';
import { join, sep } from 'node:path';
import { pathToFileURL } from 'node:url';
import assert from 'node:assert/strict';

const root = join(process.cwd(), 'node_modules') + sep;
const anchor = join(root, '@deepseek-ai/dsh/package.json');
const entry = join(root, '@deepseek-ai/dsh-app-boot/lib/index.js');
const original = readFileSync(entry, 'utf8');
assert.equal(createHash('sha256').update(original).digest('hex'),
  '234db45e1b3f8c683b5bc1f551948b2a2ec52a6468c7b6937725a23f1c0e0d96',
  'Review the installation resolver before upgrading DSH');
const signature = 'function collectInstallationScopePackages(installAnchor, skippedBundles) {';
assert.equal(original.split(signature).length, 2);
async function loadResolver(source) {
  const file = entry + '.build.mjs';
  writeFileSync(file, source + '\nexport { collectInstallationScopePackages as resolveScope };\n', {flag: 'wx'});
  try {
    const url = pathToFileURL(file);
    url.searchParams.set('version', createHash('sha256').update(source).digest('hex'));
    return (await import(url)).resolveScope;
  } finally {
    unlinkSync(file);
  }
}
const resolve = await loadResolver(original);
const index = resolve(anchor, new Set());
for (const path of [...index.packageDirs.values(), ...index.declarers.values()]) {
  assert.ok(path.startsWith(root), 'Unexpected external dependency');
}
// Recreate fresh collections for each caller. No home, workspace, grant,
// environment variable or per-lease plugin configuration is indexed.
const fields = ['packageNames', 'packageDirs', 'declarers', 'versions'].map(key => {
  const type = key === 'packageNames' ? 'Set' : 'Map';
  return key + ': new ' + type + '(' + JSON.stringify([...index[key]]) + ')';
});
const patched = original.replace(signature, () => signature + '\n' +
  'if (installAnchor === ' + JSON.stringify(anchor) + ' && skippedBundles.size === 0) return {' + fields.join(',') + '};\n');
const cached = await loadResolver(patched);
assert.deepEqual(cached(anchor, new Set()), index);
const skipped = new Set(['@deepseek-ai/dsh-sdk-minimal']);
assert.deepEqual(cached(anchor, skipped), resolve(anchor, skipped));
writeFileSync(entry, patched);
console.log('Verified installation index', index.packageNames.size);
