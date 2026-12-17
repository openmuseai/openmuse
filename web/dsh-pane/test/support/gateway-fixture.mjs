// Real gateway/task persistence with loopback-only account, provider and model
// substitutes. This is not a sandbox, production account or model acceptance.
import http from 'node:http'
import {once} from 'node:events'
import {randomBytes} from 'node:crypto'
import {createGateway} from '../../../../app/openmuse_linux/headless/gateway.mjs'
const subjects={alice:'00000000-0000-0000-0000-000000000001',bob:'00000000-0000-0000-0000-000000000002'}
const workspaces={alice:'10000000-0000-0000-0000-000000000001',bob:'10000000-0000-0000-0000-000000000002'}
const token=account=>`fixture-account-${account}-000000000000`
const json=(res,value,status=200)=>{res.writeHead(status,{'content-type':'application/json'});res.end(JSON.stringify(value))}
const body=async req=>{let text='';for await(const chunk of req)text+=chunk;return JSON.parse(text)}
export async function startGatewayFixture(webOrigin){
  const metrics={allocations:0,deletions:0,prompts:[],taskReads:0,previewCalls:0}
  const pool=randomBytes(32).toString('hex')
  const delegated=new Map(),agents=new Map(),resource='2'.repeat(64)
  let resourceWorkspace
  const upstream=http.createServer(async(req,res)=>{
    const path=new URL(req.url,'http://fixture').pathname
    const account=Object.keys(subjects).find(a=>req.headers.authorization===`Bearer ${token(a)}`)
    if(path==='/gotrue/user')return account?json(res,{id:subjects[account],role:'authenticated'}):json(res,{error:'UNAUTHENTICATED'},401)
    if(path==='/api/workspace')return account?json(res,{code:0,data:[{workspace_id:workspaces[account],workspace_name:`Fixture ${account}`,role:'Owner'}]}):json(res,{error:'UNAUTHENTICATED'},401)
    if(account && path.endsWith('/bootstrap'))return json(res,{
      capability:'pilot',defaultModelId:'fixture',defaultRunMaxMicropoints:'5000000',
      policy:{version:'test',noticeUrl:'https://notice.example/policy'}})
    if(account && path.endsWith('/models'))return json(res,{items:[{
      id:'fixture',displayName:'Fixture model recipient',priceVersion:1,status:'available',
      limits:{maxOutputTokens:512,maxContextTokens:8192}}]})
    if(account && (path.endsWith('/consents') || path.endsWith('/wallet/activate')))return json(res,{})
    if(account && path.endsWith('/cloud/runs') && req.headers['x-model-platform-pool']===pool)
      return json(res,{run:{id:randomBytes(16).toString('hex')},
        grant:{token:randomBytes(32).toString('hex'),expiresAt:new Date(Date.now()+900000)}})
    if(path.startsWith('/internal/model-platform/v1/runs/') && req.headers.authorization==='Bearer '+pool)
      return json(res,{})
    if(req.headers.authorization!=='Bearer '+ 'fixture-issuer'.padEnd(64,'0')&&!path.startsWith('/v1/'))return json(res,{error:'UNAUTHENTICATED'},401)
    if(path==='/internal/v1/leases'){
      const input=await body(req),leaseRef=randomBytes(32).toString('hex')
      delegated.set(leaseRef,input);return json(res,{leaseRef,capability:randomBytes(32).toString('hex'),expiresAtMs:Date.now()+900000})
    }
    if(path.endsWith('/release'))return json(res,{state:'released'})
    if(path==='/v1/resources/'+resource)return json(res,{resource:{workspaceId:resourceWorkspace,revision:1,mediaType:'application/vnd.openxmlformats-officedocument.wordprocessingml.document'}})
    if(path==='/v1/calls'){metrics.previewCalls++;return json(res,{value:{paragraphs:['Fixture document preview']}})}
    return json(res,{error:'NOT_FOUND'},404)
  })
  upstream.listen(0,'127.0.0.1');await once(upstream,'listening')
  const upstreamOrigin=`http://127.0.0.1:${upstream.address().port}`
  function emit(agent,frame){const event={seq:agent.events.length+1,...frame};agent.events.push(event);for(const stream of agent.streams)stream.write('data: '+JSON.stringify(event)+'\n\n')}
  const runtime=http.createServer(async(req,res)=>{
    const agent=agents.get(req.headers['x-fixture-lease'])
    if(!agent)return json(res,{error:'NOT_FOUND'},404)
    const path=new URL(req.url,'http://fixture').pathname
    if(path==='/health')return json(res,{ready:true})
    if(path==='/v1/events'){
      const after=Number(new URL(req.url,'http://fixture').searchParams.get('after')||0)
      res.writeHead(200,{'content-type':'text/event-stream'});res.flushHeaders()
      for(const event of agent.events)if(event.seq>after)res.write('data: '+JSON.stringify(event)+'\n\n')
      agent.streams.add(res);res.on('close',()=>agent.streams.delete(res));return
    }
    if(path==='/v1/prompt'){
      const input=await body(req);metrics.prompts.push({text:input.text,workspace:agent.workspace})
      json(res,{state:'accepted'},202)
      if(input.text==='Hold fixture turn')return
      setTimeout(()=>{
        if(agent.closed)return
        const event=(type,data)=>emit(agent,{method:'session.event',params:{event:{type,data}}})
        const callId='fixture-call-'+metrics.prompts.length
        event('tool/call',{name:'bash',callId,arguments:'{"command":"pwd"}'})
        resourceWorkspace=agent.workspace
        event('tool/result',{message:{toolCallId:callId,content:[{type:'text',text:JSON.stringify({resourceRef:resource,result:'/workspace'})}]}})
        event('assistant/message',{message:{content:[{type:'text',text:'**Native response '+metrics.prompts.length+'**'}]}})
        emit(agent,{method:'session.status',params:{status:'idle'}})
      },50)
      return
    }
    json(res,{error:'NOT_FOUND'},404)
  })
  runtime.listen(0,'127.0.0.1');await once(runtime,'listening')
  const runtimeOrigin=`http://127.0.0.1:${runtime.address().port}`
  const service=createGateway({cloudOrigin:upstreamOrigin,sharedOrigin:upstreamOrigin,brokerOrigin:upstreamOrigin,modelPlatformOrigin:upstreamOrigin,
    modelPlatformPoolToken:pool,issuerToken:'fixture-issuer'.padEnd(64,'0'),endpointOrigins:[runtimeOrigin],allowedOrigins:[webOrigin],ttlSeconds:900},
    {async create(input){metrics.allocations++;agents.set(input.leaseRef,{workspace:delegated.get(input.leaseRef).workspaceId,events:[],streams:new Set(),closed:false});return {sandboxId:input.leaseRef,endpoint:runtimeOrigin,headers:{'x-fixture-lease':input.leaseRef}}},
      async delete(id){metrics.deletions++;const a=agents.get(id);if(a){a.closed=true;for(const s of a.streams)s.end()}}})
  service.gateway.prependListener('request',req=>{if(/^\/api\/openmuse\/remote-agent\/v1\/tasks\/[a-f0-9]{64}(?:\?|$)/.test(req.url))metrics.taskReads++})
  service.gateway.listen(0,'127.0.0.1');await once(service.gateway,'listening')
  const origin=`http://127.0.0.1:${service.gateway.address().port}`,prefix='/api/openmuse/remote-agent/v1'
  const request=(account,path,data)=>fetch(origin+prefix+path,{method:data===undefined?'GET':'POST',headers:{authorization:'Bearer '+token(account),'content-type':'application/json'},body:data===undefined?undefined:JSON.stringify(data)})
  const taskB=await(await request('alice','/tasks',{workspaceId:workspaces.alice})).json()
  await new Promise(r=>setTimeout(r,5))
  const taskA=await(await request('alice','/tasks',{workspaceId:workspaces.alice})).json()
  return {origin,metrics,taskA,taskB,request,
    retireLeases(){for(const a of agents.values())if(!a.closed)emit(a,{method:'lease.closed'})},
    async close(){await service.close();for(const s of [upstream,runtime]){s.closeAllConnections();s.close()}}}
}
