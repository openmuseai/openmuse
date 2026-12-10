import test from 'node:test';
import assert from 'node:assert/strict';
import { OpenSandboxProvider, modelEnvironment } from '../provider.mjs';
const settings = { endpoint: 'http://localhost:8080/v1/', apiKey: 'backend-only', image: 'registry.example/openmuse@sha256:'+'a'.repeat(64), allowedEgress: ['shared.example','model.example'] };
const lease = { leaseRef: 'b'.repeat(64), capability: 'delegated', sharedEndpoint: 'https://shared.example', brokerEndpoint:'https://model.example', brokerToken: 'a'.repeat(64), modelId: 'fixture-model', contextWindow: 1024, outputLimit: 512 };

test('removal survives an ambiguous transport failure followed by already-removed', async () => {
  let attempts = 0;
  const provider = new OpenSandboxProvider({ ...settings, fetchImpl: async (url, options) => {
    assert.equal(options.method, 'DELETE');
    assert.equal(new URL(url).pathname, '/v1/sandboxes/sandbox-1');
    if (++attempts === 1) throw new TypeError('fetch failed');
    return new Response(null, { status: 404 });
  } });
  await provider.delete('sandbox-1');
  assert.equal(attempts, 2);
});

test('removal never hides an authorization denial or retries forever', async () => {
  for (const [status, expectedAttempts] of [[403, 1], [503, 3]]) {
    let attempts = 0;
    const provider = new OpenSandboxProvider({ ...settings, fetchImpl: async () => {
      attempts++; return new Response(null, { status });
    } });
    await assert.rejects(provider.delete('sandbox-1'), new RegExp('PROVIDER_HTTP_' + status));
    assert.equal(attempts, expectedAttempts);
  }
});

test('sends only a catalog alias and a lease-scoped broker capability to the sandbox', () => {
  assert.deepEqual(modelEnvironment(lease), {
    OPENMUSE_MODEL_BROKER: 'https://model.example', OPENMUSE_MODEL_TOKEN: 'a'.repeat(64),
    OPENMUSE_MODEL_ALIAS: 'fixture-model', OPENMUSE_MODEL_CONTEXT: '1024', OPENMUSE_MODEL_OUTPUT: '512',
  });
  assert.throws(() => modelEnvironment({ ...lease, modelId: undefined }), /MANAGED_MODEL_CONFIG_INVALID/);
});
test('Docker lifecycle uses the published API and separate endpoint access headers', async () => {
  const calls=[];
  const provider=new OpenSandboxProvider({...settings,fetchImpl:async(url,options)=>{
    calls.push({url:String(url),...options});
    return new Response(JSON.stringify(calls.length===1?{id:'sandbox-1'}:{endpoint:'private:1234',headers:{'X-EXECD-ACCESS-TOKEN':'endpoint-token'}}),{status:200});
  }});
  const result=await provider.create(lease);const body=JSON.parse(calls[0].body);
  assert.equal(calls[0].url,'http://localhost:8080/v1/sandboxes');
  assert.equal(calls[0].headers['OPEN-SANDBOX-API-KEY'],settings.apiKey);
  assert.equal(body.secureAccess,undefined);assert.equal(body.networkPolicy.defaultAction,'deny');
  assert.equal(body.resourceLimits.memory,'512Mi');
  assert.match(body.metadata['openmuse.lease'], /^[a-zA-Z0-9][a-zA-Z0-9._-]{0,61}[a-zA-Z0-9]$/);
  assert.equal(body.metadata['openmuse.lease'].length,63);
  assert.equal(lease.leaseRef.length,64);
  assert.equal(body.env.OPENMUSE_CAPABILITY,'delegated');assert.equal(body.env.OPEN_SANDBOX_API_KEY,undefined);
  assert.equal(result.headers['X-EXECD-ACCESS-TOKEN'],'endpoint-token');assert.match(result.headers.authorization,/^Bearer [a-f0-9]{64}$/);
});
test('endpoint discovery failure tears down the allocation',async()=>{
  const methods=[];
  const provider=new OpenSandboxProvider({...settings,fetchImpl:async(_url,options)=>{
    methods.push(options.method);
    return methods.length===1?new Response('{"id":"sandbox-1"}'):methods.length===2?new Response('{}',{status:503}):new Response(null,{status:204});
  }});
  await assert.rejects(()=>provider.create(lease),/PROVIDER_HTTP_503/);assert.deepEqual(methods,['POST','GET','DELETE']);
});
test('server proxy keeps a fixed trusted origin and backend authentication without public sandbox ports', async () => {
  const calls=[];
  const provider=new OpenSandboxProvider({...settings,serverProxy:true,fetchImpl:async(url,options)=>{
    calls.push(String(url));
    return new Response(JSON.stringify(calls.length===1?{id:'sandbox-1'}:{endpoint:'localhost:8080/v1/sandboxes/sandbox-1/proxy/8080',headers:{'X-EXECD-ACCESS-TOKEN':'endpoint-token'}}));
  }});
  const result=await provider.create(lease);
  assert.match(calls[1],/use_server_proxy=true$/);
  assert.equal(result.endpoint,'http://localhost:8080/v1/sandboxes/sandbox-1/proxy/8080');
  assert.equal(result.headers['OPEN-SANDBOX-API-KEY'],settings.apiKey);
  assert.equal(result.headers['X-OpenMuse-Agent-Token'], result.headers.authorization.slice(7));
  assert.equal(result.headers['X-EXECD-ACCESS-TOKEN'],'endpoint-token');
  assert.match(result.headers.authorization,/^Bearer [a-f0-9]{64}$/);
  assert.throws(()=>new OpenSandboxProvider({...settings,serverProxy:true,ingressOrigin:'http://localhost:8000'}),/CONFIG_INVALID/);
});
test('invalid lease and mutable image are rejected before provisioning',async()=>{
  assert.throws(()=>new OpenSandboxProvider({...settings,image:'latest'}),/CONFIG_INVALID/);
  assert.throws(()=>new OpenSandboxProvider({...settings,image:'repo@sha256:short'}),/CONFIG_INVALID/);
  assert.doesNotThrow(()=>new OpenSandboxProvider({...settings,image:'sha256:'+'f'.repeat(64)}));
  const p=new OpenSandboxProvider({...settings,fetchImpl:()=>{throw Error('should not send')}});
  await assert.rejects(()=>p.create({...lease,ttlSeconds:901}),/LEASE_CONFIG_INVALID/);
  await assert.rejects(()=>p.create({...lease,memoryMiB:192}),/LEASE_CONFIG_INVALID/);
});
test('gVisor host firewall mode is explicit and never falls back from failed sidecar requests', async () => {
  assert.throws(()=>new OpenSandboxProvider({...settings,networkPolicyMode:'host-firewall'}),/CONFIG_INVALID/);
  let sent;
  const provider=new OpenSandboxProvider({...settings,serverProxy:true,networkPolicyMode:'host-firewall',fetchImpl:async(_url,options)=>{
    if(options.method==='POST'){sent=JSON.parse(options.body);return new Response('{"id":"sandbox-1"}');}
    return new Response('{"endpoint":"localhost:8080/v1/sandboxes/sandbox-1/proxy/8080"}');
  }});
  await provider.create(lease);assert.equal(sent.networkPolicy,undefined);
  assert.equal(sent.env.OPEN_SANDBOX_API_KEY,undefined);
  assert.equal(sent.resourceLimits.memory,'512Mi');
});
