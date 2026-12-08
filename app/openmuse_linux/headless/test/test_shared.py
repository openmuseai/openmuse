"""Real HTTP/worker/store acceptance. No model or cloud credentials needed."""
import base64, concurrent.futures, io, json, time, zipfile
from .support import Fixture, docx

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
