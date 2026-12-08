import test from 'node:test';
import assert from 'node:assert/strict';
import { RemoteAgent } from '../web-client.mjs';
test('browser transport preserves BFF prefix, header auth and resumable SSE cursor',async()=>{
  const calls=[];const remote=new RemoteAgent({endpoint:'https://muse.example/leases/a/',origin:'https://muse.example',bearer:'scoped',fetchImpl:async(url,options)=>{
    calls.push({url:String(url),options});
    return new Response('id: 1\ndata: {"seq":1,"method":"session.status"}\n\n',{headers:{'content-type':'text/event-stream'}});
  }});
  const events=[];for await(const event of remote.events())events.push(event);
  assert.equal(events[0].method,'session.status');assert.equal(remote.cursor,1);
  assert.equal(calls[0].url,'https://muse.example/leases/a/v1/events?after=0');assert.equal(calls[0].options.headers.authorization,'Bearer scoped');
  for await(const _event of remote.events())assert.fail('duplicate must be suppressed');
  assert.match(calls[1].url,/after=1$/);remote.dispose();assert.equal(remote.bearer,'');
});
test('browser transport refuses foreign origin and propagates revoked lease',async()=>{
  assert.throws(()=>new RemoteAgent({endpoint:'https://other.example',origin:'https://muse.example',bearer:'x'}),/UNTRUSTED/);
  const remote=new RemoteAgent({endpoint:'https://muse.example',origin:'https://muse.example',bearer:'x',fetchImpl:async()=>new Response('{}',{status:401})});
  await assert.rejects(()=>remote.prompt('hello'),/AGENT_HTTP_401/);
});
