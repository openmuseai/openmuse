import test from 'node:test'
import assert from 'node:assert/strict'
import {createCloudTransport,projectCloudSession} from './cloud-transport.js'

function fixture(records=[]) {
  const listeners=new Set(),calls=[]
  const bridge={current:{context:'workspace/1',sessionId:'view-1',workspaceId:'workspace',workspaceTitle:'Cloud',title:'',canSend:true,loading:false,running:false,records},
    subscribe(fn){listeners.add(fn);return()=>listeners.delete(fn)},
    async request(method,input){calls.push({method,input});return {accepted:true}},
    update(update){this.current={...this.current,...update};for(const fn of listeners)fn(this.current)},
  }
  return {bridge,calls,listeners,rpc:createCloudTransport(bridge).rpc}
}
const prompt=(sessionId='view-1',content=[{type:'text',text:'hello'}])=>({args:{request:{sessionId,requestId:'request-1',mode:'queue',content}}})

test('official session journal preserves text, tool identity and real event clocks',()=>{
  const records=[{time:1700000000100,method:'user.text',params:{text:'**hello**'}},
    {time:1700000000200,method:'tool.call',params:{callId:'one',name:'Bash',text:'pwd'}},
    {time:1700000000300,method:'tool.result',params:{callId:'one',text:'/workspace',failed:true}},
    {time:1700000000400,method:'assistant.text',params:{text:'Done'}},
    {time:1700000000500,method:'session.idle',params:{}}]
  const {bridge}=fixture(records),frame=projectCloudSession(bridge.current)
  assert.deepEqual(frame.records.map(r=>r.event.seq),[0,1,2,3,4,5,6,7])
  const user=frame.records.find(r=>r.event.type==='user/message').event
  assert.equal(user.surfaceOp,'append');assert.equal(user.time,records[0].time)
  assert.equal(user.data.content[0].text,'**hello**')
  const tool=frame.records.find(r=>r.event.type==='tool/result').event
  assert.equal(tool.data.message.source.callId,'one');assert.equal(tool.data.message.isError,true)
  assert.equal(frame.assistantStream.revision,0)
})

test('legacy history has no invented run start or timestamp',()=>{
  const {bridge}=fixture([{method:'user.text',params:{text:'old'}},{method:'assistant.text',params:{text:'reply'}}])
  const frame=projectCloudSession(bridge.current)
  assert.equal(frame.records.some(r=>r.event.type==='turn/start'),false)
  assert.equal(frame.records[0].event.time,0)
  assert.equal(frame.records[1].event.data.message.source.model,'')
})

test('stale sessions and unsupported input never reach the cloud bridge',async()=>{
  const {rpc,calls}=fixture()
  for(const p of [prompt('old-view'),prompt('view-1',[{type:'image',data:'secret'}]),{args:{request:{...prompt().args.request,mode:'steer'}}}]){
    assert.equal((await rpc.call('/api','session/prompt',p)).ok,false)
  }
  assert.equal((await rpc.call('/api','settings/mutate',{args:{}})).ok,false)
  assert.equal((await rpc.call('/other','session/prompt',prompt())).ok,false)
  assert.equal(calls.length,0)
})

test('prompt is sent once and authorization refusal is not a successful admission',async()=>{
  const {rpc,bridge,calls}=fixture()
  bridge.request=async(method,input)=>{calls.push({method,input});return {accepted:false}}
  assert.equal((await rpc.call('/api','session/prompt',prompt())).ok,false)
  assert.deepEqual(calls,[{method:'send',input:{context:'workspace/1',text:'hello',requestId:'request-1'}}])
  bridge.update({context:'workspace/2',sessionId:'view-2',records:[{method:'user.text',params:{text:'another task'}}]})
  const abort=new AbortController(),stream=rpc.open('/api','session/follow',{args:{request:{address:{sessionId:'view-2'}}}},abort.signal)
  const opened=(await stream.next()).value
  assert.equal(opened.records.find(r=>r.event.type==='user/message').event.data.source.rpcId,undefined)
  abort.abort();await stream.return()
})

test('follow emits ordered deltas, repairs a changed prefix and releases listeners',async()=>{
  const {rpc,bridge,listeners}=fixture([{method:'user.text',params:{text:'one'}}])
  const abort=new AbortController(),stream=rpc.open('/api','session/follow',{args:{request:{address:{sessionId:'view-1'}}}},abort.signal)
  assert.equal((await stream.next()).value.type,'snapshot')
  const delta=stream.next()
  bridge.update({records:[...bridge.current.records,{method:'assistant.text',params:{text:'two'}}]})
  assert.equal((await delta).value.event.type,'assistant/message')
  const repaired=stream.next()
  bridge.update({records:[{method:'user.text',params:{text:'changed'}}]})
  assert.equal((await repaired).done,true)
  assert.equal(listeners.size,0)
})

test('empty control snapshots do not publish invalid negative sequence deltas',async()=>{
  const {rpc,bridge,listeners}=fixture(),abort=new AbortController()
  const stream=rpc.open('/api','session/control',{},abort.signal)
  assert.equal((await stream.next()).value.type,'baseline')
  const next=stream.next()
  bridge.update({draft:'typing'})
  bridge.update({records:[{method:'user.text',params:{text:'one'}}]})
  assert.equal((await next).value.seq,0)
  abort.abort();await stream.return();assert.equal(listeners.size,0)
})

test('artifact actions are bound to a resource from the addressed journal entry',()=>{
  const {bridge}=fixture([{method:'artifact.ready',params:{resourceRef:'a'.repeat(64)}}])
  const event=projectCloudSession(bridge.current).records[0].event
  assert.equal(event.type,'deliverables/presented')
  assert.equal(event.data.files[0].path,'Document.docx')
  assert.equal(event.data.files[0].resourceRef,'a'.repeat(64))
})

 test('optimistic compatibility rows never alter the canonical journal',()=>{
 const {bridge}=fixture([{method:'user.text',pending:true,params:{text:'hello'}}]);
 assert.equal(projectCloudSession(bridge.current).records.length,0);
 bridge.update({records:[{seq:1,time:1700000000000,method:'user.text',clientRequestId:'request-1',params:{text:'hello'}}]});
 const user=projectCloudSession(bridge.current).records.find(r=>r.event.type==='user/message').event;
 assert.equal(user.seq,2);assert.equal(user.data.source.rpcId,'request-1');
 });

 test('runtime closure settles one active turn without inventing success',()=>{
 const {bridge}=fixture([{method:'user.text',params:{text:'hold'}},{method:'lease.closed'},{method:'lease.closed'}]);
 const ends=projectCloudSession(bridge.current).records.filter(r=>r.event.type==='turn/end');
 assert.equal(ends.length,1);assert.deepEqual(ends[0].event.data.reason,{kind:'aborted',reason:{kind:'legacy'}});
 });
 test('busy queues fail closed while stop delegates once',async()=>{
 const {bridge,rpc,calls}=fixture();bridge.update({running:true});
 assert.equal((await rpc.call('/api','session/prompt',prompt())).ok,false);
 assert.equal((await rpc.call('/api','session/cancel',{args:{request:{sessionId:'view-1'}}})).ok,true);
 assert.deepEqual(calls,[{method:'cancel',input:{context:'workspace/1'}}]);
 });
