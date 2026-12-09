// Trusted local Linux harness. This entrypoint is never exposed to an agent.
import { mkdtempSync, readFileSync, writeFileSync } from 'node:fs';
import { spawnSync } from 'node:child_process';
const bundle = mkdtempSync('/tmp/om104-oci-');
const runsc = '/opt/gvisor/runsc';
let result = spawnSync(runsc, ['spec','--','/usr/local/bin/node','/opt/openmuse/agent.mjs'], { cwd: bundle, stdio: 'inherit' });
if (result.status !== 0) process.exit(result.status || 1);
const spec = JSON.parse(readFileSync(`${bundle}/config.json`));
spec.root = { path: '/', readonly: false };
spec.process.terminal = false;
spec.process.cwd = '/workspace';
spec.process.user = { uid: 1000, gid: 1000 };
spec.process.env = Object.entries({ ...process.env, HOME: '/workspace' }).map(([k,v]) => `${k}=${v}`);
spec.process.capabilities = { bounding: [], effective: [], inheritable: [], permitted: [], ambient: [] };
spec.process.noNewPrivileges = true;
// Share ONLY the outer lease's network namespace. Each outer container has its
// own Docker bridge network; the guest never gets the host Docker socket.
spec.linux.namespaces = spec.linux.namespaces.filter(n => !['network','user','cgroup'].includes(n.type));
delete spec.linux.resources; delete spec.linux.cgroupsPath;
if (process.env.OM_PROBE_EXECD === '1') spec.process.args = ['/bin/sh','-c','/opt/execd > /tmp/execd.log 2>&1 & exec node /opt/openmuse/agent.mjs'];
writeFileSync(`${bundle}/config.json`, JSON.stringify(spec), { mode: 0o600 });
process.execve(runsc, [runsc, '--ignore-cgroups','--platform=systrap','--network=host','--overlay2=all:memory','--root=/tmp/om104-runsc','run','--bundle',bundle,'lease'], process.env);
