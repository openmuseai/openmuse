"""Real HTTP/worker/store acceptance. No model or cloud credentials needed."""
import base64, concurrent.futures, io, json, os, pathlib, secrets, socket, subprocess, tempfile, time, urllib.request, urllib.error, zipfile

ROOT = pathlib.Path(__file__).resolve().parents[3]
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
        self.binary = binary or str(ROOT / 'target/release/openmuse-shared-runtime')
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
        self.process.terminate(); self.process.wait(timeout=8); self.log.close()
    def close(self):
        self.stop(); self.tmp.cleanup()
    def api(self, method, path, payload=None, principal='a', expected=200):
        token = self.tokens.get(principal, principal)
        request = urllib.request.Request(self.endpoint+path, data=json.dumps(payload).encode() if payload is not None else None, method=method, headers={'Authorization':'Bearer '+token,'Content-Type':'application/json'})
        try:
            with urllib.request.urlopen(request, timeout=20) as response: status=response.status; body=response.read()
        except urllib.error.HTTPError as error: status=error.code; body=error.read()
        result=json.loads(body)
        assert (status in expected if isinstance(expected,tuple) else status==expected), (method,path,status,expected,result)
        return result
    def upload(self, data=None, principal='a'):
        return self.api('POST','/v1/resources',{'workspaceId':'work','mediaType':'application/vnd.openxmlformats-officedocument.wordprocessingml.document','contentBase64':base64.b64encode(data or docx()).decode()},principal)['resource']
    def call(self, resource, method='inspect', **extra):
        return {'protocolMajor':1,'requestId':secrets.token_hex(8),'idempotencyKey':secrets.token_hex(8),'pluginId':'com.openmuse.office-docx','method':method,'resourceRef':resource['resourceRef'],'expectedRevision':resource['revision'],'arguments':{},**extra}

def run(fixture_factory=Fixture):
    f=fixture_factory(); checks=[]
    def passed(name): checks.append({'id':name,'status':'pass'})
    try:
        f.api('GET','/v1/capabilities',principal='invalid',expected=401); passed('unauthenticated')
        f.api('POST','/v1/resources',{'workspaceId':'work','mediaType':'x','contentBase64':'YQ==','tenantId':'b'},expected=400); passed('tenant-body-injection-rejected')
        resource=f.upload(); uri='/v1/resources/'+resource['resourceRef']
        f.api('GET',uri,principal='b',expected=404); passed('tenant-isolation')
        f.api('POST','/v1/resources',{'workspaceId':'other','mediaType':'x','contentBase64':'YQ=='},expected=403); passed('workspace-scope')
        f.api('POST','/v1/resources',{'workspaceId':'work','mediaType':'x','contentBase64':'YQ=='},principal='reader',expected=403); passed('read-only-grant')
        call=f.call(resource); inspected=f.api('POST','/v1/calls',call); assert 'value' in inspected; passed('real-docx-inspect')
        assert f.api('POST','/v1/calls',call)==inspected; passed('idempotent-replay')
        f.api('POST','/v1/calls',{**call,'arguments':{'x':1}},expected=409); passed('idempotency-conflict')
        f.api('POST','/v1/calls',f.call(resource,expectedRevision='0'*64),expected=409); passed('stale-revision')
        f.api('POST','/v1/calls',f.call(f.upload(b'not-a-docx')),expected=422); passed('invalid-document')
        f.api('POST','/v1/calls',f.call(resource,method='render'),expected=503); passed('unavailable-office-engine')
        f.api('POST','/v1/plugins/com.openmuse.office-docx/state',{'enabled':False},principal='admin')
        f.api('POST','/v1/calls',f.call(resource),expected=503)
        f.api('POST','/v1/plugins/com.openmuse.office-docx/state',{'enabled':True},principal='admin'); passed('plugin-disable-enable')
        write=f.call(resource,method='replace-paragraphs',arguments={'paragraphs':['Edited through shared worker']})
        updated=f.api('POST','/v1/calls',write)['resource']; assert updated['revision']!=resource['revision']
        downloaded=base64.b64decode(f.api('GET',uri)['contentBase64'])
        with zipfile.ZipFile(io.BytesIO(downloaded)) as z: assert b'Edited through shared worker' in z.read('word/document.xml')
        f.api('POST','/v1/calls',f.call(updated)); passed('real-docx-export-roundtrip')
        f.api('POST','/v1/calls',f.call(resource),expected=409); passed('lost-update-rejected')
        lease=f.api('POST','/v1/leases',{'workspaceId':'work','ttlMs':5000})
        f.api('GET',uri,principal=lease['capability'])
        f.api('POST','/v1/leases',{'workspaceId':'work','ttlMs':5000},principal=lease['capability'],expected=403); passed('no-delegation-amplification')
        f.api('POST','/v1/leases/'+lease['leaseRef']+'/release',{},principal='b',expected=404)
        f.api('POST','/v1/leases/'+lease['leaseRef']+'/release',{})
        f.api('GET',uri,principal=lease['capability'],expected=401); passed('lease-revocation')
        short=f.api('POST','/v1/leases',{'workspaceId':'work','ttlMs':50}); time.sleep(.08)
        f.api('GET',uri,principal=short['capability'],expected=401); passed('lease-expiry')
        f.stop(); f.start()
        assert f.api('GET',uri)['resource']==updated
        assert f.api('POST','/v1/calls',write)['resource']==updated
        f.api('GET',uri,principal=lease['capability'],expected=401); passed('restart-persistence-and-token-invalidation')
        competing=[f.call(updated,method='replace-paragraphs',arguments={'paragraphs':[str(i)]}) for i in range(2)]
        def race(c):
            try: return f.api('POST','/v1/calls',c)
            except AssertionError as e: assert e.args[0][2]==409; return None
        with concurrent.futures.ThreadPoolExecutor(2) as pool: results=list(pool.map(race,competing))
        assert sum(r is not None for r in results)==1; passed('concurrent-revision-compare-and-swap')
        large=f.upload(b'x'*(8*1024*1024))
        def digest_call():return f.call(large,pluginId='com.openmuse.file-digest',method='sha256')
        f.api('POST','/v1/calls',{**digest_call(),'timeoutMs':1},expected=504);passed('real-worker-deadline-and-reap')
        own=f.api('POST','/v1/leases',{'workspaceId':'work','ttlMs':30000})
        other=f.api('POST','/v1/leases',{'workspaceId':'work','ttlMs':30000})
        with concurrent.futures.ThreadPoolExecutor(2) as pool:
            blocker=pool.submit(f.api,'POST','/v1/calls',digest_call())
            target=digest_call();pending=pool.submit(f.api,'POST','/v1/calls',target,own['capability'],409)
            cancelled=False
            for _ in range(100):
                f.api('POST','/v1/calls/'+target['requestId']+'/cancel',{},principal=other['capability'],expected=404)
                try:f.api('POST','/v1/calls/'+target['requestId']+'/cancel',{},principal=own['capability']);cancelled=True;break
                except AssertionError as error:assert error.args[0][2]==404;time.sleep(.002)
            assert cancelled,'cancellation window not observed'
            pending.result();blocker.result()
        passed('same-tenant-lease-cancel-isolation-and-real-queue-cancel')
        with concurrent.futures.ThreadPoolExecutor(2) as pool:
            blocker=pool.submit(f.api,'POST','/v1/calls',digest_call())
            pending=pool.submit(f.api,'POST','/v1/calls',digest_call(),own['capability'],(401,409))
            f.api('POST','/v1/leases/'+own['leaseRef']+'/release',{})
            pending.result();blocker.result()
        passed('revoke-racing-real-queued-work')
        return {'schema':'openmuse.acceptance/1','scope':'real shared HTTP service, Rust DOCX subprocess and disk authority','checks':checks}
    finally: f.close()
if __name__=='__main__': print(json.dumps(run(),indent=2))
