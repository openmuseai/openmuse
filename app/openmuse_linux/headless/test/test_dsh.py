"""Local model protocol stub; real DSH -> persistent Bash -> HTTP -> DOCX worker."""
import json, os, queue, subprocess, threading, time
from .support import Fixture, ROOT, HEADLESS, Model, model_server

def native(rounds=1):
    Model.calls=0;Model.tool_results=0;Model.failures=0
    f=Fixture(); model=model_server(); env={'PATH':os.environ['PATH'],'LANG':'C.UTF-8'}; directory=f.directory/'agent'; directory.mkdir()
    r=f.upload(); lease=f.api('POST','/v1/leases',{'workspaceId':'work','ttlMs':900000})
    cli=HEADLESS/'openmuse.mjs'
    launcher=directory/'openmuse'; launcher.write_text('#!/bin/sh\nexec node '+str(cli)+' "$@"\n'); launcher.chmod(0o700)
    env.update({'PATH':str(directory)+':'+env['PATH'],'HOME':str(directory),'DSH_HOME':str(directory/'.dsh'),'DSH_TELEMETRY_DISABLED':'1','DEEPSEEK_API_KEY':'local-test-placeholder','DEEPSEEK_BASE_URL':'http://127.0.0.1:'+str(model.server_address[1]),'OPENMUSE_ENDPOINT':f.endpoint,'OPENMUSE_CAPABILITY':lease['capability'],'OPENMUSE_RESOURCE_REF':r['resourceRef'],'OPENMUSE_REVISION':r['revision']})
    p=subprocess.Popen(['node',os.environ.get('DSH_BIN', str(ROOT/'target/dsh-closure/node_modules/@deepseek-ai/dsh/lib/bin.js')),'--profile','sdk-minimal'],cwd=directory,env=env,stdin=subprocess.PIPE,stdout=subprocess.PIPE,stderr=open(directory/'stderr.log','w'),text=True,bufsize=1,start_new_session=True)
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
