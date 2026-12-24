import { createServer } from 'node:http';
import { readFileSync } from 'node:fs';
import pg from 'pg';
import { gate, Failure } from './gate.mjs';
import { readOrigins } from './origins.mjs';

const { main, native } = readOrigins(process.env);
const db = new pg.Pool({host: 'postgres', database:'postgres', user:'mobile_link_gateway',
  password:readFileSync('/run/secrets/link_password','utf8').trim(),
  max:3, connectionTimeoutMillis:3000, statement_timeout:4000});
db.on('error', () => console.error('database unavailable'));
async function post(origin,path,body,access) {
  const response = await fetch(origin + path, {
    method:'POST', headers:{'content-type':'application/json',
      ...(access ? {authorization:'Bearer '+access} : {})},
    body: JSON.stringify(body), redirect:'error', signal:AbortSignal.timeout(16000)
  });
  if (!response.ok) {
    await response.body?.cancel();
    throw new Failure(response.status === 429 ? 429 : response.status >= 500 ? 502 : 400);
  }
  return response.status === 204 ? {} : response.json();
}
// Session ids only come from an immediate server-to-server grant response.
function sessionId(s) {
  const payload = JSON.parse(Buffer.from(s.access_token.split('.')[1], 'base64url'));
  if (payload.sub !== s.user.id || !payload.session_id) throw new Failure(502);
  return payload.session_id;
}
const service = gate({
  exchange: (provider,code,verifier) => verifier
    ? post(main,'/token?grant_type=pkce',{auth_code:code,code_verifier:verifier})
    : post(native,'/token?grant_type='+provider,{code}),
  requestCode: phone => post(main,'/otp',{phone,channel:'sms',create_user:true}),
  verify: (phone, token) => post(main,'/verify',{phone,token,type:'sms'}),
  logout: session => post(main,'/logout?scope=local',{},session.access_token),
  link: async (provider,source,target) => {
    const result = await db.query('select mobile_social.link_identity($1,$2,$3) as linked',
      [provider, sessionId(source), sessionId(target)]);
    if (result.rows[0]?.linked !== true) throw new Failure(409);
  }
});
setInterval(service.expire, 30000).unref();
const server=createServer(async(req,res) => {
  function reply(status, data) {
    res.writeHead(status, {'content-type':'application/json','cache-control':'no-store'});
    res.end(JSON.stringify(data));
  }
  try {
    if (req.method==='GET' && req.url==='/health') {
      await db.query("select has_function_privilege('mobile_social.link_identity(text,uuid,uuid)','EXECUTE') as ok")
        .then(r=>{if (!r.rows[0].ok) throw new Failure(503);});
      return reply(200,{ok:true});
    }
    if (req.method !== 'POST' || !/^\/(start|send|verify|cancel)$/.test(req.url)) return reply(404,{});
    if (req.headers['content-type']?.split(';')[0] !== 'application/json') return reply(415,{});
    const chunks=[];
    let size=0;
    for await(const chunk of req) {
      size+=chunk.length;
      if(size>8192) throw new Failure(413);
      chunks.push(chunk);
    }
    let data;
    try { data=JSON.parse(Buffer.concat(chunks)); } catch { throw new Failure(400); }
    reply(200,await service.handle(req.url.slice(1),data));
  } catch(err) {
    const status=err instanceof Failure ? err.status : 503;
    console.warn('social request failed',status);
    reply(status,{error:'mobile_social_unavailable'});
  }
});
server.requestTimeout=20000;
server.listen(8080,'0.0.0.0');
