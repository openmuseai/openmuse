export function cloudFileName(row, ordinal) {
  return row.fileName ?? (ordinal === 1 ? 'Document.docx' : `Document ${ordinal}.docx`);
}

// Logical DSH carrier. The embedding application owns authentication, consent,
// tasks and leases; neither credentials nor sandbox endpoints enter this page.
export function projectCloudSession(state) {
  let turn = 0, step = 0, time = 0, artifact = 0, turnOpen = false;
  const records = [];
  const append = (type, data, surface = false) => {
    const event = {type, seq: records.length, time, data};
    if (surface) event.surfaceOp = 'append';
    records.push({type: 'event', event});
  };
  for (const [index, row] of state.records.entries()) {
    // DSH owns its submission echo. Flutter's compatibility presentation has
    // a separate optimistic row which must never become a durable DSH event.
    if (row.pending === true) continue;
    time = Number.isSafeInteger(row.time) && row.time > 0 ? row.time : 0;
    const p = row.params ?? {};
    switch (row.method) {
      case 'user.text':
        turn++; step = 1; turnOpen = true;
        // Legacy journals have no event clock. Omit unknown timing boundaries
        // rather than constructing a run starting at the Unix epoch.
        if (time) {
          append('turn/start', {turn});
          append('step/start', {turn, step});
        }
        append('user/message', {id: `cloud-${index}`, role: 'user',
          source: {kind: 'user', ...(row.clientRequestId ? {rpcId: row.clientRequestId} : {})},
          content: [{type:'text',text:p.text ?? ''}]}, true);
        break;
      case 'assistant.text':
        append('assistant/message', {turn,step,stream:[],message:{id:`cloud-${index}`,role:'assistant',source:{kind:'model',provider:'',model:''},content:[{type:'text',text:p.text ?? ''}]}}, true);
        break;
      case 'tool.call':
        append('tool/call', {turn,step,callId:p.callId,name:p.name,arguments:p.text ?? ''});
        break;
      case 'tool.result':
        append('tool/result', {turn,step,message:{id:`cloud-${index}`,role:'tool',source:{kind:'tool',callId:p.callId},toolCallId:p.callId,isError:p.failed===true,content:[{type:'text',text:p.text ?? ''}]}}, true);
        break;
      case 'artifact.ready':
        // Native deliverable cards resolve through the carrier's exact event
        // identity, never by trusting a model-supplied host filesystem path.
        artifact++;
        append('deliverables/presented',{turn,step,callId:`artifact-${index}`,files:[{
          path:cloudFileName(row,artifact),resourceRef:p.resourceRef,
        }]});
        break;
      case 'session.idle': case 'turn.failed':
        append('step/end',{turn,step});
        append('turn/end',{turn,reason:row.method==='session.idle'?{kind:'completed'}:{kind:'error',error:{code:'TURN_FAILED'}}});
        turnOpen = false;
        break;
      case 'lease.closed':
        if (!turnOpen) break;
        append('step/end',{turn,step});
        append('turn/end',{turn,reason:{kind:'aborted',reason:{kind:'legacy'}}});
        turnOpen = false;
        break;
    }
  }
  return {type:'snapshot',header:{version:1,id:state.sessionId,createdAt:0,isSeeded:false,cwd:'/workspace'},
    cursor:records.length-1,records,hasMore:false,
    projections:{asOfSeq:records.length-1,values:{title:state.title ?? '',inbox:{'next-turn':[],'next-step':[]}}},assistantStream:{revision:0}};
}

function summary(state) {
  return {sessionId:state.sessionId,agentAvailable:true,updatedAt:0,running:state.running,
    blank:state.records.length===0,cwd:'/workspace'};
}
function workspace(state) {
  return {workspaceId:state.workspaceId,path:'/workspace',title:state.workspaceTitle,
    sessionIds:[state.sessionId],createdAt:new Date(0).toISOString(),updatedAt:new Date(0).toISOString()};
}

// Coalesced snapshots bound memory even while a slow consumer is suspended.
async function* changes(bridge, signal) {
  let next = bridge.current, wake;
  const off = bridge.subscribe(state => {next=state;wake?.();});
  const abort = () => wake?.();
  signal.addEventListener('abort',abort,{once:true});
  try {while(!signal.aborted) {
    if(next!==undefined){const value=next;next=undefined;yield value;}
    else await new Promise(resolve=>{wake=resolve;if(signal.aborted||next!==undefined)resolve();});
  }} finally {off();signal.removeEventListener('abort',abort);}
}

export function createCloudTransport(bridge) {
  const fail = message => ({ok:false,error:{code:'gateway/internal',message,details:{}}});
  const current = request => {
    const state=bridge.current;
    const id=request?.sessionId ?? request?.address?.sessionId;
    if(id!==undefined&&id!==state.sessionId)throw Error('CLOUD_SESSION_CHANGED');
    return state;
  };
  const invoke = async (method,data={}) => {
    const s=bridge.current;
    return bridge.request(method,{context:s.context,...data});
  };
  return {
    ownsHost:false,
    rpc:{
      async call(channel,endpoint,payload) {
        if(channel!=='/api')return fail('UNSUPPORTED_CLOUD_CHANNEL');
        const args=payload?.args ?? {},request=args.request;
        try {
          let value;
          switch(endpoint) {
            case 'session/list':value={items:[summary(bridge.current)]};break;
            case 'session/create': {
              const state=bridge.current;
              if(request?.sessionId&&request.sessionId!==state.sessionId)await invoke('newTask');
              value={sessionId:bridge.current.sessionId};break;
            }
            case 'session/page':current(request);value={records:[],hasMore:false};break;
            case 'session/projections':current(request);value=projectCloudSession(bridge.current).projections;break;
            case 'session/canOpenWorkspacePath':value=false;break;
            case 'session/prompt': {
              const state=current(request);
              if(state.loading||state.running||!state.canSend)throw Error('CLOUD_SESSION_UNAVAILABLE');
              if(request.mode!=='queue'||request.content.some(x=>x.type!=='text'))throw Error('UNSUPPORTED_CLOUD_INPUT');
              const text=request.content.map(x=>x.text).join('\n');
              const result=await invoke('send',{text,requestId:request.requestId});
              if(result?.accepted!==true)throw Error('CLOUD_SEND_NOT_ACCEPTED');
              value={accepted:true};break;
            }
            case 'session/cancel':current(request);await invoke('cancel');value={accepted:true};break;
            case 'settings/describe':value={writable:false,hasDocument:false,namespaces:[]};break;
            case 'fileReferences/list':value=[];break;
            default:return fail('UNSUPPORTED_CLOUD_CAPABILITY: '+endpoint);
          }
          return {ok:true,value};
        }catch(error){return fail(error.message);}
      },
      async *open(channel,endpoint,payload,signal) {
        if(channel!=='/api')throw Error('UNSUPPORTED_CLOUD_CHANNEL');
        const request=payload?.args?.request;
        if(endpoint==='$events') {
          yield {type:'ready',clientId:'cloud-frontend',host:{home:'/workspace'}};
          let previousId;
          for await(const state of changes(bridge,signal)) {
            if (previousId && previousId !== state.sessionId) yield {type:'emit',event:'api-session/removed',args:[previousId]};
            yield {type:'emit',event:'api-session/added',args:[summary(state)]};
            yield {type:'emit',event:'api-session/status',args:[state.sessionId,state.running]};
            previousId = state.sessionId;
          }
        }else if(endpoint==='session/control') {
          let first=true;
          for await(const state of changes(bridge,signal)) {
            const projections=projectCloudSession(state).projections;
            if(first){first=false;yield {type:'baseline',value:{projections:{[state.sessionId]:projections}}};}
            else if (projections.asOfSeq >= 0) for(const [key,value]of Object.entries(projections.values))yield {type:'projection',sessionId:state.sessionId,key,value,seq:projections.asOfSeq};
          }
        }else if(endpoint==='workspace/follow') {
          let first=true;
          for await(const state of changes(bridge,signal)) {
            const row=workspace(state);
            if(first){first=false;yield {type:'baseline',value:{items:[row],archivedSessionIds:[],pinnedSessionIds:[]}};}
            else yield {type:'upsert',workspace:row};
          }
        }else if(endpoint==='session/follow') {
          const state=current(request),id=state.sessionId;
          let previous;
          for await(const next of changes(bridge,signal)) {
            if(next.sessionId!==id)continue;
            const frame=projectCloudSession(next);
            if(!previous)yield frame;
            else {
              if(previous.some((row,i)=>JSON.stringify(row)!==JSON.stringify(frame.records[i])))return;
              for(const row of frame.records.slice(previous.length))yield row;
            }
            previous=frame.records;
          }
        }else throw Error('UNSUPPORTED_CLOUD_STREAM: '+endpoint);
      }
    }
  };
}
