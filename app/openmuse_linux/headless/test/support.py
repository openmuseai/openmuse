"""Synthetic shared-service, model and HTTP fixtures for tests and benchmarks."""
import http.server, socketserver, threading
import base64, io, json, os, pathlib, secrets, subprocess, tempfile, urllib.request, urllib.error, zipfile

HEADLESS = pathlib.Path(__file__).resolve().parents[1]
ROOT = HEADLESS.parents[2]
def docx():
    out = io.BytesIO()
    with zipfile.ZipFile(out, 'w', zipfile.ZIP_DEFLATED) as z:
        z.writestr('[Content_Types].xml', '<?xml version="1.0"?><Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/></Types>')
        z.writestr('_rels/.rels', '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/></Relationships>')
        z.writestr('word/document.xml', '<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body><w:p><w:r><w:t>OpenMuse tenant document</w:t></w:r></w:p></w:body></w:document>')
    return out.getvalue()

class Fixture:
    def __init__(self, binary=None, auto_start=True):
        self.tmp = tempfile.TemporaryDirectory(prefix='openmuse104-')
        self.directory = pathlib.Path(self.tmp.name)
        self.binary = binary or os.environ.get('OPENMUSE_SHARED_RUNTIME_BIN') or str(ROOT / 'target/release/openmuse-shared-runtime')
        self.tokens = {name: secrets.token_hex(32) for name in ['a','b','reader','admin']}
        self.config = {'listen':'127.0.0.1:0','dataDir': str(self.directory/'data'), 'adminToken':self.tokens['admin'], 'tenants':[{'tenantId':n if n!='reader' else 'a','token':self.tokens[n],'workspaceIds':['work'],'permissions':['resource.read','resource.write'] if n!='reader' else ['resource.read']} for n in ['a','b']]}
        # Read-only principal is a distinct tenant: duplicate tenant definitions fail closed.
        self.config['tenants'].append({'tenantId':'reader','token':self.tokens['reader'],'workspaceIds':['work'],'permissions':['resource.read']})
        self.config_file = self.directory/'config.json'; self.config_file.write_text(json.dumps(self.config)); self.config_file.chmod(0o600)
        if auto_start:self.start()
    def start(self):
        self.log = open(self.directory/'stderr.log','a')
        self.process = subprocess.Popen([self.binary,'--config',str(self.config_file)], stdout=subprocess.PIPE, stderr=self.log, text=True)
        line = self.process.stdout.readline()
        if not line: raise RuntimeError((self.directory/'stderr.log').read_text())
        self.endpoint = 'http://' + json.loads(line)['address']
    def stop(self):
        self.process.terminate(); self.process.wait(timeout=8); self.process.stdout.close(); self.log.close()
    def close(self):
        self.stop(); self.tmp.cleanup()
    def api(self, method, path, payload=None, principal='a', expected=200):
        token = self.tokens.get(principal, principal)
        request = urllib.request.Request(self.endpoint+path, data=json.dumps(payload).encode() if payload is not None else None, method=method, headers={'Authorization':'Bearer '+token,'Content-Type':'application/json'})
        try:
            with urllib.request.urlopen(request, timeout=20) as response: status=response.status; body=response.read()
        except urllib.error.HTTPError as error:
            with error: status=error.code; body=error.read()
        result=json.loads(body)
        assert (status in expected if isinstance(expected,tuple) else status==expected), (method,path,status,expected,result)
        return result
    def upload(self, data=None, principal='a'):
        return self.api('POST','/v1/resources',{'workspaceId':'work','mediaType':'application/vnd.openxmlformats-officedocument.wordprocessingml.document','contentBase64':base64.b64encode(data or docx()).decode()},principal)['resource']
    def call(self, resource, method='inspect', **extra):
        return {'protocolMajor':1,'requestId':secrets.token_hex(8),'idempotencyKey':secrets.token_hex(8),'pluginId':'com.openmuse.office-docx','method':method,'resourceRef':resource['resourceRef'],'expectedRevision':resource['revision'],'arguments':{},**extra}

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

def agent_api(endpoint,token,path,body=None,extra_headers=None):
    r=urllib.request.Request(endpoint+path,data=None if body is None else json.dumps(body).encode(),headers={'authorization':'Bearer '+token,'content-type':'application/json',**(extra_headers or {})})
    return urllib.request.urlopen(r,timeout=60)
