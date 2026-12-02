"""Authenticated remote HTTP/SSE transport and whole-lease lifecycle."""
import json, os, pathlib, queue, secrets, socket, subprocess, threading, time, urllib.request, urllib.error
from test_shared import Fixture, ROOT
from test_dsh import Model, model_server
from measure_linux import agent_api

def run():
    Model.calls=0;Model.tool_results=0;Model.failures=0
    f=Fixture();model=model_server();p=None;stream=None
    checks=[]
    try:
        r=f.upload();lease=f.api('POST','/v1/leases',{'workspaceId':'work','ttlMs':30000})
        directory=f.directory/'http-agent';directory.mkdir(); token=secrets.token_hex(32)
        launcher=directory/'openmuse';launcher.write_text('#!/bin/sh\nexec node '+str(pathlib.Path(__file__).parent/'openmuse.mjs')+' "$@"\n');launcher.chmod(0o700)
        with socket.socket() as s:s.bind(('127.0.0.1',0));port=s.getsockname()[1]
        env={'PATH':str(directory)+':'+os.environ['PATH'],'LANG':'C.UTF-8','HOME':str(directory),'AGENT_PORT':str(port),'AGENT_ACCESS_TOKEN':token,'AGENT_WORKSPACE':str(directory),'DSH_BIN':str(ROOT/'target/dsh-closure/node_modules/@deepseek-ai/dsh/lib/bin.js'),'DEEPSEEK_API_KEY':'local-test-placeholder','DEEPSEEK_BASE_URL':'http://127.0.0.1:'+str(model.server_address[1]),'OPENMUSE_ENDPOINT':f.endpoint,'OPENMUSE_CAPABILITY':lease['capability'],'OPENMUSE_RESOURCE_REF':r['resourceRef'],'OPENMUSE_REVISION':r['revision'],'AGENT_TTL_MS':'30000'}
        p=subprocess.Popen(['node',str(pathlib.Path(__file__).parent/'agent.mjs')],env=env,stdout=subprocess.DEVNULL,stderr=subprocess.PIPE)
        endpoint='http://127.0.0.1:'+str(port)
        for _ in range(100):
            try:
                with urllib.request.urlopen(endpoint+'/health',timeout=.5) as res:
                    if json.load(res)['ready']:break
            except OSError:pass
            if p.poll() is not None:raise RuntimeError(p.stderr.read().decode())
            time.sleep(.05)
        else:raise TimeoutError('readiness')
        checks.append('real-sdk-ready')
        try: agent_api(endpoint,'wrong','/v1/prompt',{'text':'x'});raise AssertionError('auth bypass')
        except urllib.error.HTTPError as e:assert e.code==401
        checks.append('remote-auth')
        incoming=queue.Queue();stream=agent_api(endpoint,token,'/v1/events')
        def reader():
            try:
                for line in stream:
                    if line.startswith(b'data: '):incoming.put(json.loads(line[6:]))
            except OSError:pass
        threading.Thread(target=reader,daemon=True).start()
        with agent_api(endpoint,token,'/v1/prompt',{'text':'Inspect the delegated DOCX'}) as res:assert res.status==202
        while True:
            frame=incoming.get(timeout=20)
            if frame.get('method')=='session.status' and frame['params']['status']=='idle':break
        assert Model.tool_results==1 and Model.failures==0
        checks.append('http-sse-dsh-bash-docx')
        resume = urllib.request.Request(endpoint + '/v1/events?after=' + str(frame['seq']),
                                        headers={'Authorization': 'Bearer ' + token})
        with urllib.request.urlopen(resume, timeout=2) as reopened:
            assert reopened.status == 200 and reopened.headers['Content-Type'] == 'text/event-stream'
        checks.append('idle-sse-reconnect-headers')
        with agent_api(endpoint,token,'/v1/cancel',{}) as res:assert res.status==202
        assert p.wait(timeout=5)==0;checks.append('whole-lease-cancellation')
        f.api('POST','/v1/leases/'+lease['leaseRef']+'/release',{})
        f.api('GET','/v1/resources/'+r['resourceRef'],principal=lease['capability'],expected=401)
        checks.append('capability-revoked-after-release')
        env['AGENT_TTL_MS']='1500';env['AGENT_IDLE_MS']='1000'
        p=subprocess.Popen(['node',str(pathlib.Path(__file__).parent/'agent.mjs')],env=env,stdout=subprocess.DEVNULL,stderr=subprocess.PIPE)
        assert p.wait(timeout=5)==0;checks.append('idle-or-ttl-reaps-runtime')
        return {'schema':'openmuse.agent-acceptance/1','environment':'native macOS ARM64; transport only, not isolation proof','model':'local deterministic SSE stub','checks':[{'id':x,'status':'pass'} for x in checks]}
    finally:
        if p and p.poll() is None:p.terminate();p.wait(timeout=5)
        if stream:
            try:stream.fp.raw._sock.shutdown(socket.SHUT_RDWR)
            except (OSError,AttributeError):pass
            stream.close()
        model.shutdown();model.server_close();f.close()
if __name__=='__main__':print(json.dumps(run(),indent=2))
