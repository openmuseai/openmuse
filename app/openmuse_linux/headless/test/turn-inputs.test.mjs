import test from 'node:test';
import assert from 'node:assert/strict';
import { Readable } from 'node:stream';
import { createHash } from 'node:crypto';
import { existsSync, readFileSync } from 'node:fs';
import { TurnInputs, installTurnContext, previewHook } from '../../../../third_party/dsh/plugins/openmuse-dsh-bridge/lib/turn_inputs.mjs';

const id = 'b'.repeat(32);
const payload = Buffer.from('read only');
const files = {items:[{ext:'txt',size:payload.length}]};
const hashes = [createHash('sha256').update(payload).digest('hex')];

function fixture(t) {
  const box = new TurnInputs();
  t.after(()=>box.close());
  async function call(method, suffix='', value={}, status=200, owner='one', session='task') {
    const req = Readable.from([Buffer.isBuffer(value) ? value : Buffer.from(JSON.stringify(value))]);
    req.method = method;
    return box.route(owner, session, '/'+id+suffix, req, (code, data)=>{
      assert.equal(code,status);
      return data;
    });
  }
  return {box,call};
}

test('rejects foreign grants, unrelated sessions and invalid manifests',async t=>{
  const {call,box}=fixture(t);
  await call('POST','',{items:[{ext:'../x',size:1}]},400);
  await call('POST','',{items:[{ext:'txt',size:64*1024*1024+1}]},413);
  await call('POST','',files,201);
  await call('GET','',{},404,'other');
  await call('PUT','/0/0',payload,404,'one','unrelated');
  await call('DELETE','',{},404,'other');
  await assert.rejects(box.submit('other','task',id,'text',assert.fail));
  await call('DELETE');
  await call('GET','',{},404);
});

test('partial and corrupted batches cannot run, retry is idempotent, completion removes files',async t=>{
  const {call,box}=fixture(t);
  await call('POST','',files,201);
  await call('POST','/seal',{hashes},422);
  await call('PUT','/0/0',payload);
  await call('PUT','/0/0',payload);
  await call('PUT','/0/0',Buffer.alloc(payload.length),409);
  await call('POST','/seal',{hashes:['bad']},422);
  await assert.rejects(box.submit('one','task',id,'text',assert.fail));
  await call('POST','/seal',{hashes});
  let file;
  await box.submit('one','task',id,'text',([input])=>{
    file=input;
    assert.deepEqual(readFileSync(file),payload);
    return {accepted:true};
  });
  await assert.rejects(box.submit('one','task',id,'changed',assert.fail));
  box.finish('other');
  assert.equal(existsSync(file),true);
  box.finish('task');
  assert.equal(existsSync(file),false);
  assert.deepEqual(await box.submit('one','task',id,'text',assert.fail),{accepted:true});
  assert.deepEqual(await call('GET'),{state:'accepted',offsets:[]});
  box.sweep(Infinity);
  await call('GET','',{},404);
});

test('expiry, failed dispatch and shutdown invalidate temporary inputs',async t=>{
  const {call,box}=fixture(t);
  await call('POST','',files,201);
  await call('PUT','/0/0',payload);
  await call('POST','/seal',{hashes});
  let file;
  await assert.rejects(box.submit('one','task',id,'text',([input])=>{
    file=input;
    throw Error('lost');
  }));
  assert.equal(existsSync(file),false);
  await assert.rejects(box.submit('one','task',id,'text',assert.fail));
  box.sweep(Infinity);
  await call('POST','',files,201);
  box.close();
  await call('POST','',files,400);
});

test('verified text is bounded and binary inputs expose only the tool handle',async t=>{
  const {call,box}=fixture(t);
  const data=[Buffer.from('汉'.repeat(1800)),Buffer.from('not public'),Buffer.from([255,254])];
  await call('POST','',{items:data.map((buf,i)=>({size:buf.length,ext:['md','png','txt'][i]}))},201);
  for (const [i,buf] of data.entries()) await call('PUT','/'+i+'/0',buf);
  await call('POST','/seal',{hashes:data.map(buf=>createHash('sha256').update(buf).digest('hex'))});
  await box.submit('one','task',id,'query',(paths,context)=>{
    const entries=JSON.parse(context.slice(context.indexOf('\n')+1));
    assert.deepEqual(entries.map(e=>e.path),paths);
    assert.equal(entries[0].text,'汉'.repeat(Math.floor(2048/3)));
    assert.equal(entries[0].truncated,true);
    assert.equal(entries[1].text,undefined);
    assert.equal(entries[2].text,undefined);
    return {accepted:true};
  });
});

test('overlay is scoped to the current turn and leaves the stored message intact',()=>{
  let hook, active=true;
  installTurnContext({on(event,callback){assert.equal(event,'llm/stream');hook=callback;}},
    session=>active && session==='one' ? 'test context' : undefined);
  const ctx={stream(req){return hook.call(ctx,req,()=>req);}};
  const request=Object.freeze({sessionId:'one',tools:[{}],messages:Object.freeze([
    Object.freeze({role:'user',content:'previous'}),
    Object.freeze({role:'user',content:Object.freeze([{type:'text',text:'question'}])})])});
  const decorated=ctx.stream(request);
  assert.equal(decorated.messages[0],request.messages[0]);
  assert.deepEqual(decorated.messages[1].content.map(c=>c.text),['test context\n','question']);
  assert.equal(request.messages[1].content.length,1);
  for (const extra of [{tools:[]},{sessionId:'two'},{messages:[{role:'system'}]}]) {
    const other={...request,...extra};
    assert.equal(ctx.stream(other),other);
  }
  active=false;
  assert.equal(ctx.stream(request),request);
});

test('previews follow the actual prompt even when Desktop adds a user-role reminder',()=>{
  const prompt='Check these attachments';
  const request={sessionId:'s',tools:[{}],messages:[
    {role:'user',content:prompt},
    {role:'user',content:[{type:'text',text:'runtime reminder'}]},
  ]};
  const batch={
    text:'Attachments for this turn. Verified excerpts.',
    promptHash:createHash('sha256').update(prompt).digest('hex'),
    previews:[{number:1,data:'AA=='},{number:2,data:'AQ==',times:[1,5,9]}],
  };
  let hook;
  installTurnContext({on(_event,callback){hook=callback;}},()=>batch);
  const decorated=hook.call({stream:x=>x},request,assert.fail);
  assert.equal(decorated.messages[1],request.messages[1]);
  const pi={messages:decorated.messages.map(m=>({...m}))};
  const original=JSON.stringify(pi);
  decorated[previewHook](pi,{input:['text']});
  assert.equal(JSON.stringify(pi),original);
  decorated[previewHook](pi,{input:['text','image']});
  const content=pi.messages[0].content;
  assert.deepEqual(content.filter(b=>b.type==='image').map(b=>b.data),['AA==','AQ==']);
  assert.match(content[2].text,/left to right at 1, 5, 9s/);
  assert.equal(content.at(-1).text,prompt);
  assert.equal(request.messages[0].content,prompt);
  assert.ok(!JSON.stringify(decorated.messages).includes('AA=='));
});
