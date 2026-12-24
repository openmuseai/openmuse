import test from 'node:test';
import assert from 'node:assert/strict';
import {gate,Failure} from './gate.mjs';
const phone='+8613800000000', code='007777';
const source={user:{id:'social',app_metadata:{provider:'douyin'}},access_token:'private',refresh_token:'private'};
const target={user:{id:'phone',phone,phone_confirmed_at:'confirmed',app_metadata:{provider:'phone',providers:['phone','douyin']}},access_token:'api',refresh_token:'session'};
function fixture(overrides={}) {
  let time=0;
  const linked=[],closed=[];
  const api=gate({now:()=>time,exchange:async()=>source,requestCode:async()=>{},
    verify:async(_,v)=>{if(v!==code) throw new Failure(400);return target;},
    link:async (...args)=>linked.push(args),logout:async s=>closed.push(s),...overrides});
  return {linked,closed,advance:ms=>{time+=ms;api.expire()},run:api.handle,
    start:()=>api.handle('start',{provider:'douyin',code:'auth'})};
}
test('first authorization withholds tokens until both credentials match; phone account wins', async()=>{
  const f=fixture(), r=await f.start();
  assert.deepEqual(Object.keys(r),['ticket']);
  const body={...r,phone,code};
  await assert.rejects(f.run('verify',body),{status:400});
  await f.run('send',body);
  await assert.rejects(f.run('verify',{...body,phone:'+8613900000000'}),{status:400});
  await assert.rejects(f.run('verify',{...body,code:'999999'}),{status:400});
  assert.equal(f.linked.length,0);
  assert.deepEqual(await f.run('verify',body),{...target,linked:true});
  assert.deepEqual(f.linked,[['douyin',source,target]]);
  await assert.rejects(f.run('verify',body),{status:410});
  assert.deepEqual(f.closed,[source]);
});
test('linked identity requires neither a new ticket nor an SMS', async()=>{
  const f=fixture({exchange:async()=>target});
  assert.deepEqual(await f.start(),{...target,linked:true});
});
test('WeChat callback, provider mismatch, region and invalid input',async()=>{
  const f=fixture();
  await assert.rejects(f.run('start',{provider:'wechat',code:'a'}),{status:403});
  await assert.rejects(f.run('start',{provider:'google',code:'a'}),{status:400});
  const wechat=fixture({exchange:async()=>({...source,user:{id:'wx',app_metadata:{provider:'wechat'}}})});
  const r=await wechat.run('start',{provider:'wechat',code:'a',verifier:'a'.repeat(43)});
  await assert.rejects(wechat.run('send',{...r,phone:'+14155550000'}),{status:400});
});
test('resend, expiry and cancellation fail closed',async()=>{
  const f=fixture(),body={...await f.start(),phone,code};
  await f.run('send',body);
  f.advance(59999);
  await assert.rejects(f.run('send',body),{status:429});
  f.advance(1);
  await f.run('send',body);
  f.advance(300000);
  await assert.rejects(f.run('verify',body),{status:400});
  f.advance(240000);
  await assert.rejects(f.run('send',body),{status:410});
  const c=await f.start();
  await f.run('cancel',c);
  await assert.rejects(f.run('send',{...c,phone}),{status:410});
});
test('cancel during verify and simultaneous verify cannot link',async()=>{
  let release;
  const f=fixture({verify:()=>new Promise(r=>release=r)}),body={...await f.start(),phone,code};
  await f.run('send',body);
  const first=f.run('verify',body);
  await assert.rejects(f.run('verify',body),{status:429});
  await f.run('cancel',body);
  release(target);
  await assert.rejects(first,{status:410});
  assert.equal(f.linked.length,0);
});
test('conflicting link never returns a session',async()=>{
  const f=fixture({link:async()=>{throw new Failure(409)}}),body={...await f.start(),phone,code};
  await f.run('send',body);
  await assert.rejects(f.run('verify',body),{status:409});
  assert.deepEqual(f.closed,[target,source]);
});
