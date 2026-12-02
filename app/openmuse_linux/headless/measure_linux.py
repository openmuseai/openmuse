"""Complete Linux lease cgroups, observed from a different cgroup.

gVisor runs in a trusted privileged test launcher, not in the production Docker
daemon. No Docker socket enters the guest. Excludes OpenSandbox CP/execd/egress
until explicitly supplied; never describe these numbers as a production minimum.
"""
import argparse, concurrent.futures, hashlib, json, os, pathlib, queue, secrets, socket, statistics, subprocess, threading, time, urllib.request, urllib.error
from test_shared import Fixture
from test_dsh import Model, model_server

HERE=pathlib.Path(__file__).resolve().parent
def docker(*args): return subprocess.check_output(['docker',*args],text=True).strip()
class LinuxSharedFixture(Fixture):
    def __init__(self,image):
        super().__init__(auto_start=False)
        self.container='om104-shared-'+secrets.token_hex(5)
        self.config.update({'listen':'0.0.0.0:8081','dataDir':'/data'})
        self.image=image;self.created=False;self.start()
    def start(self):
        args=['docker','start','-a',self.container] if self.created else ['docker','run','-i','--name',self.container,'--platform','linux/arm64','--memory','256m','--memory-swap','256m','--cpus','1','-p','127.0.0.1::8081','--entrypoint','sh',self.image,'-c','if [ ! -s /tmp/config.json ]; then umask 077; cat > /tmp/config.json; fi; exec /usr/local/bin/openmuse-shared-runtime --config /tmp/config.json']
        self.process=subprocess.Popen(args,stdin=subprocess.PIPE,stdout=subprocess.PIPE,stderr=subprocess.PIPE,text=True)
        if not self.created:self.process.stdin.write(json.dumps(self.config))
        self.process.stdin.close();self.created=True
        ready=self.process.stdout.readline()
        if not ready:raise RuntimeError('LINUX_SHARED_START_FAILED')
        port=json.loads(docker('inspect',self.container))[0]['NetworkSettings']['Ports']['8081/tcp'][0]['HostPort']
        self.endpoint='http://127.0.0.1:'+port
    def stop(self):
        subprocess.run(['docker','stop','-t','5',self.container],stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL);self.process.wait(timeout=10)
    def close(self):
        self.stop();subprocess.run(['docker','rm',self.container],stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL);self.tmp.cleanup()
def agent_api(endpoint,token,path,body=None,extra_headers=None):
    r=urllib.request.Request(endpoint+path,data=None if body is None else json.dumps(body).encode(),headers={'authorization':'Bearer '+token,'content-type':'application/json',**(extra_headers or {})})
    return urllib.request.urlopen(r,timeout=60)

OBSERVER=r'''
import sys,pathlib,json,time
paths=[]
for pid in sys.argv[1:]:
 path=pathlib.Path('/proc/'+pid+'/cgroup').read_text().strip().split(':',2)[2]
 paths.append(pathlib.Path('/cg')/path.lstrip('/'))
while True:
 rows=[]
 for p in paths:
  try:
   def pairs(name):return {k:int(v) for k,v in (l.split() for l in (p/name).read_text().splitlines())}
   rows.append({'memoryCurrent':int((p/'memory.current').read_text()),'memoryPeak':int((p/'memory.peak').read_text()),'memoryStat':pairs('memory.stat'),'cpuStat':pairs('cpu.stat'),'memoryEvents':pairs('memory.events'),'pids':int((p/'pids.current').read_text())})
  except FileNotFoundError:rows.append(None)
 print(json.dumps({'at':time.time(),'groups':rows}),flush=True);time.sleep(.05)
'''

def run_case(f,model,profile,count,iteration,image,gvisor,tasks,limit,execd=None):
    containers=[];agents=[];samples=[];observer=None;phase='startup';latencies=[]
    lease_refs=[];started=time.monotonic();Model.calls=0;Model.tool_results=0;Model.failures=0
    try:
        for i in range(count):
            principal=['a','b'][i]
            r=f.upload(principal=principal);lease=f.api('POST','/v1/leases',{'workspaceId':'work','ttlMs':900000},principal=principal);lease_refs.append((lease['leaseRef'],principal))
            token=secrets.token_hex(32);name='om104-'+secrets.token_hex(5)
            env={'AGENT_ACCESS_TOKEN':token,'AGENT_IDLE_MS':'900000','AGENT_TTL_MS':'900000','DEEPSEEK_API_KEY':'local-test-placeholder','DEEPSEEK_BASE_URL':'http://host.docker.internal:'+str(model.server_address[1]),'OPENMUSE_ENDPOINT':f.endpoint.replace('127.0.0.1','host.docker.internal'),'OPENMUSE_CAPABILITY':lease['capability'],'OPENMUSE_RESOURCE_REF':r['resourceRef'],'OPENMUSE_REVISION':r['revision']}
            exposed_port='44772' if execd else '8080'
            access_headers={}
            args=['run','-d','--platform','linux/arm64','--name',name,'--memory',str(limit)+'m','--memory-swap',str(limit)+'m','--cpus','1','--pids-limit','256','-p','127.0.0.1::'+exposed_port]
            for k,v in env.items():args+=['-e',k+'='+v]
            command=['/usr/local/bin/node','/opt/openmuse/agent.mjs']
            if execd:
                execd_token=secrets.token_hex(32);access_headers={'X-EXECD-ACCESS-TOKEN':execd_token}
                args+=['-v',str(execd)+':/opt/execd:ro','-e','EXECD_ACCESS_TOKEN='+execd_token,'-e','OM_PROBE_EXECD=1']
                command=['/bin/sh','-c','/opt/execd > /tmp/execd.log 2>&1 & exec node /opt/openmuse/agent.mjs']
            if profile=='gvisor':
                args+=['--privileged','-v',str(gvisor)+':/opt/gvisor:ro','-v',str(HERE/'oci-probe.mjs')+':/opt/oci-probe.mjs:ro','--user','0','--entrypoint','node',image,'/opt/oci-probe.mjs']
            else:args += ['--entrypoint',command[0],image,*command[1:]]
            cid=docker(*args);containers.append(cid)
            port=json.loads(docker('inspect',cid))[0]['NetworkSettings']['Ports'][exposed_port+'/tcp'][0]['HostPort']
            endpoint='http://127.0.0.1:'+port+('/proxy/8080' if execd else '')
            deadline=time.monotonic()+60
            while time.monotonic()<deadline:
                try:
                    with urllib.request.urlopen(urllib.request.Request(endpoint+'/health',headers=access_headers),timeout=1) as response:
                        if json.load(response)['ready']: break
                except (OSError,urllib.error.URLError):pass
                if docker('inspect','--format','{{.State.Running}}',cid)!='true': raise RuntimeError('AGENT_START_FAILED '+docker('logs',cid)[-2000:])
                time.sleep(.1)
            else:raise TimeoutError('agent readiness')
            agents.append((endpoint,token,access_headers))
        ready_ms=round((time.monotonic()-started)*1000)
        pids=[json.loads(docker('inspect',cid))[0]['State']['Pid'] for cid in containers]
        if hasattr(f,'container'):pids.append(json.loads(docker('inspect',f.container))[0]['State']['Pid'])
        observer_name='om104-observer-'+secrets.token_hex(4)
        observer=subprocess.Popen(['docker','run','--rm','--name',observer_name,'--privileged','--pid=host','--cgroupns=host','-v','/sys/fs/cgroup:/cg:ro','--entrypoint','python3',image,'-u','-c',OBSERVER,*map(str,pids)],stdout=subprocess.PIPE,stderr=subprocess.PIPE,text=True)
        def collect():
            for line in observer.stdout:
                row=json.loads(line);row['phase']=phase;samples.append(row)
        thread=threading.Thread(target=collect,daemon=True);thread.start()
        phase='idle';time.sleep(5)
        if not samples:raise RuntimeError('CGROUP_OBSERVER_FAILED')
        # Endpoint authentication is enforced inside each lease.
        for endpoint,token,access_headers in agents:
            try: agent_api(endpoint,'wrong','/v1/prompt',{'text':'x'},access_headers);raise AssertionError('unauthenticated agent')
            except urllib.error.HTTPError as error: assert error.code==401
        phase='tasks'
        def work(agent):
            endpoint,token,access_headers=agent;cursor=0;durations=[]
            stream=agent_api(endpoint,token,'/v1/events',extra_headers=access_headers);incoming=queue.Queue()
            def read():
                try:
                    for line in stream:
                        if line.startswith(b'data: '): incoming.put(json.loads(line[6:]))
                except (OSError,ValueError,AttributeError):pass
                finally:incoming.put({'method':'lease.closed'})
            threading.Thread(target=read,daemon=True).start()
            try:
                for j in range(tasks):
                    t=time.monotonic()
                    with agent_api(endpoint,token,'/v1/prompt',{'text':'Inspect the delegated DOCX through openmuse.'},access_headers) as result: assert result.status==202
                    while True:
                        frame=incoming.get(timeout=60)
                        if frame.get('method')=='lease.closed':raise RuntimeError('LEASE_CLOSED_DURING_TASK')
                        cursor=frame['seq']
                        if frame.get('method')=='session.status' and frame['params']['status']=='idle':break
                    durations.append(round((time.monotonic()-t)*1000))
                return durations
            finally:
                try: stream.fp.raw._sock.shutdown(socket.SHUT_RDWR)
                except (AttributeError,OSError):pass
                # Reader owns response close to avoid racing HTTP chunk teardown.
        if count:
            with concurrent.futures.ThreadPoolExecutor(count) as pool:
                for result in pool.map(work,agents):latencies.extend(result)
        assert Model.tool_results==count*tasks and Model.failures==0,(Model.calls,Model.tool_results,Model.failures)
        phase='post-tasks';time.sleep(3)
        shared_samples=[row['groups'][-1] for row in samples if row['groups'] and row['groups'][-1]] if hasattr(f,'container') else []
        if shared_samples:
            for row in samples: row['shared']=row['groups'].pop()
        idle=[row for row in samples if row['phase']=='idle' and all(row['groups'])][-60:]
        peak=max(sum(g['memoryPeak'] for g in row['groups'] if g) for row in samples)
        current=[sum(g['memoryCurrent'] for g in row['groups']) for row in idle]
        first,last=idle[0],idle[-1]
        cpu=sum(b['cpuStat']['usage_usec']-a['cpuStat']['usage_usec'] for a,b in zip(first['groups'],last['groups']))/1e6/(last['at']-first['at'])
        result={'profile':profile,'tenants':count,'iteration':iteration,'memoryLimitMiBPerTenant':limit,'readyMs':ready_ms,'idleCgroupMedianMiB':round(statistics.median(current)/1048576,2),'sumCgroupPeakMiB':round(peak/1048576,2),'idleCoresTotal':round(cpu,5),'tasks':len(latencies),'taskMsMedian':statistics.median(latencies) if latencies else 0,'taskMsMax':max(latencies,default=0),'toolFailures':Model.failures,'oomKills':max(sum(g['memoryEvents'].get('oom_kill',0) for g in row['groups'] if g) for row in samples),'pidPeak':max(sum(g['pids'] for g in row['groups'] if g) for row in samples)}
        if shared_samples:
            result.update({'sharedCgroupIdleMedianMiB':round(statistics.median(row['shared']['memoryCurrent'] for row in idle)/1048576,2),'sharedCgroupPeakMiB':round(max(g['memoryPeak'] for g in shared_samples)/1048576,2),'sharedOomKills':max(g['memoryEvents'].get('oom_kill',0) for g in shared_samples)})
        result['taskMs']=latencies
        result['imageIds']=sorted(set(json.loads(docker('inspect',cid))[0]['Image'] for cid in containers))
        if hasattr(f,'container'):result['sharedImageId']=json.loads(docker('inspect',f.container))[0]['Image']
        return result,samples
    except Exception as error:
        states=[json.loads(docker('inspect',cid))[0]['State'] for cid in containers]
        return {'profile':profile,'tenants':count,'iteration':iteration,'memoryLimitMiBPerTenant':limit,'status':'failed','phase':phase,'errorType':type(error).__name__,'states':[{'running':s['Running'],'oomKilled':s['OOMKilled'],'exitCode':s['ExitCode']} for s in states]},samples
    finally:
        if observer:
            subprocess.run(['docker','rm','-f',observer_name],stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL);observer.wait(timeout=10)
        for cid in containers: subprocess.run(['docker','rm','-f',cid],stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
        for lease,principal in lease_refs:f.api('POST','/v1/leases/'+lease+'/release',{},principal=principal)

def main():
    p=argparse.ArgumentParser();p.add_argument('--image',default='openmuse-agent:1.0.4-calibration');p.add_argument('--gvisor',type=pathlib.Path,required=True);p.add_argument('--execd',type=pathlib.Path);p.add_argument('--output',type=pathlib.Path,required=True);p.add_argument('--profiles',default='runc,gvisor');p.add_argument('--iterations',type=int,default=3);p.add_argument('--tasks',type=int,default=5);p.add_argument('--limit',type=int,default=512);p.add_argument('--counts',default='1,2');p.add_argument('--shared-image');a=p.parse_args()
    a.output.mkdir(parents=True,exist_ok=True);f=LinuxSharedFixture(a.shared_image) if a.shared_image else Fixture();model=model_server('0.0.0.0')
    root=HERE.parents[2]
    paths=[root/'Cargo.toml',root/'Cargo.lock',root/'third_party/dsh/package-lock.json',root/'crates/openmuse-shared-runtime/Cargo.toml',root/'crates/openmuse-shared-runtime/Dockerfile',*sorted((root/'crates/openmuse-shared-runtime').rglob('*.rs')),*sorted(HERE.glob('*.mjs')),*sorted(HERE.glob('*.py')),*sorted((HERE/'test').glob('*.mjs')),HERE/'Dockerfile',HERE/'package.json',HERE/'manifest.json']
    source={str(path.relative_to(root)):hashlib.sha256(path.read_bytes()).hexdigest() for path in paths}
    (a.output/'source-manifest.json').write_text(json.dumps({'branch':subprocess.check_output(['git','branch','--show-current'],cwd=root,text=True).strip(),'head':subprocess.check_output(['git','rev-parse','HEAD'],cwd=root,text=True).strip(),'workingTreeFiles':source},indent=2))
    # Docker-to-host traffic needs a non-loopback listener. Still local synthetic data.
    if not a.shared_image:
        f.stop();f.config['listen']='0.0.0.0:0';f.config_file.write_text(json.dumps(f.config));f.start();f.endpoint=f.endpoint.replace('0.0.0.0','127.0.0.1')
    results=[]
    try:
        for profile in a.profiles.split(','):
            for count in map(int,a.counts.split(',')):
                for iteration in range(1,a.iterations+1):
                    result,samples=run_case(f,model,profile,count,iteration,a.image,a.gvisor,a.tasks,a.limit,a.execd)
                    (a.output/f'{profile}-{count}-{iteration}-samples.json').write_text(json.dumps(samples))
                    results.append(result);print(json.dumps(result),flush=True)
                    (a.output/'linux-results.json').write_text(json.dumps({'schema':'openmuse.linux-resource-measurement/1','environment':{'architecture':'Linux ARM64 native, Docker Desktop Linux VM','image':json.loads(docker('image','inspect',a.image))[0]['Id'],'sharedImage':json.loads(docker('image','inspect',a.shared_image))[0]['Id'] if a.shared_image else None,'gvisor':'release-20261123.2 systrap OCI','execd':'243d05410628eaae902d838e008a0715886bff04' if a.execd else None,'model':'local deterministic SSE stub; no inference','accounting':'entire outer lease cgroup including Sentry/Gofer/shmem; observer excluded; shared cgroup includes Office workers','excluded':['OpenSandbox control plane','egress sidecar']+([] if a.shared_image else ['shared service (native macOS, measured separately)'])+([] if a.execd else ['execd']),'gvisorHarness':'privileged trusted OCI launcher replaced by runsc via execve; guest uid1000 no capabilities; outer lease network; production egress policy/provider not validated'},'results':results},indent=2))
    finally:model.shutdown();model.server_close();f.close()
if __name__=='__main__':main()
