"""Local model protocol stub; real DSH -> persistent Bash -> HTTP -> DOCX worker."""
import hashlib, http.server, json, os, pathlib, queue, socketserver, subprocess, threading, time, secrets
from test_shared import Fixture

class Model(http.server.BaseHTTPRequestHandler):
    calls=0; tool_results=0; failures=0
    def log_message(self,*args): pass
    def do_POST(self):
        request=json.loads(self.rfile.read(int(self.headers['Content-Length'])))
        if self.path == '/v1/chat/completions':
            return self.openai(request)
        last=request['messages'][-1]['content']
        has_result=isinstance(last,list) and any(block.get('type')=='tool_result' for block in last)
        if has_result:
            Model.tool_results+=1
            if 'resource' not in json.dumps(last) or 'INVALID' in json.dumps(last): Model.failures+=1
            block={'type':'text','text':'Local tool roundtrip completed.'}; reason='end_turn'; delta={'type':'text_delta','text':block['text']}
            start={'type':'text','text':''}
        else:
            Model.calls+=1
            name=next(tool['name'] for tool in request.get('tools',[]) if tool['name']=='bash' or tool['name'].endswith('__bash'))
            command='openmuse inspect "$OPENMUSE_RESOURCE_REF" "$OPENMUSE_REVISION"'
            start={'type':'tool_use','id':'local_tool_'+secrets.token_hex(6),'name':name,'input':{}}
            delta={'type':'input_json_delta','partial_json':json.dumps({'command':command})}; reason='tool_use'
        frames=[{'type':'message_start','message':{'id':'msg-local','type':'message','role':'assistant','model':request['model'],'content':[],'usage':{'input_tokens':32,'output_tokens':0}}}, {'type':'content_block_start','index':0,'content_block':start}, {'type':'content_block_delta','index':0,'delta':delta}, {'type':'content_block_stop','index':0}, {'type':'message_delta','delta':{'stop_reason':reason,'stop_sequence':None},'usage':{'output_tokens':16}}, {'type':'message_stop'}]
        data=''.join('event: '+frame['type']+'\ndata: '+json.dumps(frame)+'\n\n' for frame in frames).encode()
        self.send_response(200); self.send_header('Content-Type','text/event-stream'); self.send_header('Content-Length',str(len(data))); self.end_headers(); self.wfile.write(data)

    def openai(self, request):
        last = request['messages'][-1]
        if last['role'] == 'tool':
            Model.tool_results += 1
            if 'resource' not in str(last['content']) or 'INVALID' in str(last['content']):
                Model.failures += 1
            delta, reason = {'content': 'Local tool roundtrip completed.'}, 'stop'
        else:
            Model.calls += 1
            function = next(item['function'] for item in request.get('tools', [])
                            if item['function']['name'] == 'bash' or item['function']['name'].endswith('__bash'))
            command = 'openmuse inspect "$OPENMUSE_RESOURCE_REF" "$OPENMUSE_REVISION"'
            delta, reason = {'tool_calls': [
                {'index': 0, 'id': 'fixture_' + secrets.token_hex(6), 'type': 'function',
                 'function': {'name': function['name'], 'arguments': json.dumps({'command': command})}}
            ]}, 'tool_calls'
        sample = {'id': 'chatcmpl-fixture', 'object': 'chat.completion.chunk', 'model': request['model'], 'created': 1}
        events = [
            {**sample, 'choices': [{'index': 0, 'delta': delta, 'finish_reason': None}]},
            {**sample, 'choices': [{'index': 0, 'delta': {}, 'finish_reason': reason}]},
            {**sample, 'choices': [], 'usage': {'prompt_tokens': 32, 'completion_tokens': 16, 'total_tokens': 48}}
        ]
        data = (''.join('data: ' + json.dumps(event) + '\n\n' for event in events) + 'data: [DONE]\n\n').encode()
        self.send_response(200)
        self.send_header('Content-Type', 'text/event-stream')
        self.send_header('Content-Length', str(len(data)))
        self.end_headers()
        self.wfile.write(data)


def managed_fixture_env(origin):
    return {
        'OPENMUSE_MODEL_ALIAS': 'fixture-catalog-model',
        'OPENMUSE_MODEL_BROKER': origin,
        'OPENMUSE_MODEL_TOKEN': secrets.token_hex(32),
        'OPENMUSE_MODEL_CONTEXT': '32768',
        'OPENMUSE_MODEL_OUTPUT': '1024',
    }

def model_server(host='127.0.0.1'):
    server=socketserver.ThreadingTCPServer((host,0),Model)
    threading.Thread(target=server.serve_forever,daemon=True).start()
    return server

def native(rounds=1):
    Model.calls=0;Model.tool_results=0;Model.failures=0
    f=Fixture(); model=model_server(); env={'PATH':os.environ['PATH'],'LANG':'C.UTF-8'}; directory=f.directory/'agent'; directory.mkdir()
    r=f.upload(); lease=f.api('POST','/v1/leases',{'workspaceId':'work','ttlMs':900000})
    cli=pathlib.Path(__file__).parent/'openmuse.mjs'
    launcher=directory/'openmuse'; launcher.write_text('#!/bin/sh\nexec node '+str(cli)+' "$@"\n'); launcher.chmod(0o700)
    env.update({'PATH':str(directory)+':'+env['PATH'],'HOME':str(directory),'DSH_HOME':str(directory/'.dsh'),'DSH_TELEMETRY_DISABLED':'1','DEEPSEEK_API_KEY':'local-test-placeholder','DEEPSEEK_BASE_URL':'http://127.0.0.1:'+str(model.server_address[1]),'OPENMUSE_ENDPOINT':f.endpoint,'OPENMUSE_CAPABILITY':lease['capability'],'OPENMUSE_RESOURCE_REF':r['resourceRef'],'OPENMUSE_REVISION':r['revision']})
    p=subprocess.Popen(['node',str(pathlib.Path(__file__).resolve().parents[3]/'target/dsh-closure/node_modules/@deepseek-ai/dsh/lib/bin.js'),'--profile','sdk-minimal'],cwd=directory,env=env,stdin=subprocess.PIPE,stdout=subprocess.PIPE,stderr=open(directory/'stderr.log','w'),text=True,bufsize=1,start_new_session=True)
    lines=[]; incoming=queue.Queue()
    def reader():
        for line in p.stdout: incoming.put(line)
        incoming.put(None)
    threading.Thread(target=reader,daemon=True).start()
    def send(id,method,params): p.stdin.write(json.dumps({'jsonrpc':'2.0','id':id,'method':method,'params':params})+'\n');p.stdin.flush()
    def until(predicate,timeout=30):
        deadline=time.monotonic()+timeout
        while time.monotonic()<deadline:
            try:
                line=incoming.get(timeout=.1)
                if line is None: raise RuntimeError('DSH exited: '+(directory/'stderr.log').read_text()[-2000:])
                frame=json.loads(line);lines.append(frame)
                if frame.get('error'):raise RuntimeError(str(frame['error']))
                if predicate(frame):return frame
            except queue.Empty: pass
        raise TimeoutError(json.dumps(lines[-3:]))
    started=time.monotonic()
    try:
        send(1,'initialize',{'cwd':str(directory),'provider':'deepseek-official','model':'deepseek-chat'});until(lambda v:v.get('id')==1)
        initialized_ms=round((time.monotonic()-started)*1000)
        timings=[]
        for i in range(rounds):
            t=time.monotonic();send(i+2,'session/prompt',{'sessionId':'local-measurement','contentBlocks':[{'type':'text','text':'Inspect the delegated DOCX through openmuse.'}]})
            until(lambda v:v.get('method')=='session.status' and v.get('params',{}).get('status')=='idle',60)
            timings.append(round((time.monotonic()-t)*1000))
        assert Model.tool_results==rounds and Model.failures==0, (Model.calls,Model.tool_results,Model.failures)
        send(rounds+2,'shutdown',{});until(lambda v:v.get('id')==rounds+2);p.wait(timeout=10)
        return {'schema':'openmuse.dsh-e2e/1','profile':'sdk-minimal','dshVersion':'0.2.0-rc.2','model':'local deterministic Anthropic-compatible SSE stub; not real inference','platform':'native macOS ARM64','rounds':rounds,'toolResults':Model.tool_results,'failures':Model.failures,'initializedMs':initialized_ms,'taskMs':timings,'notificationCount':sum('method' in v for v in lines),'exitCode':p.returncode}
    finally:
        if p.poll() is None:
            import signal
            os.killpg(p.pid,signal.SIGKILL);p.wait()
        model.shutdown();model.server_close();f.close()
if __name__=='__main__':
    import argparse
    a=argparse.ArgumentParser();a.add_argument('--rounds',type=int,default=1);opts=a.parse_args();print(json.dumps(native(opts.rounds),indent=2))
