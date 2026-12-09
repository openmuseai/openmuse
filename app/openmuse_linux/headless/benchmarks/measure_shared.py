"""Shared service baseline, scoped leases and real on-demand Office work.
Native macOS RSS only; Linux cgroup counterpart is reported separately.
"""
import argparse
import json, pathlib, statistics, subprocess, threading, time
from test.support import Fixture
def measure(iteration):
    f=Fixture();samples=[];done=threading.Event();phase='baseline';leases=[]
    def sample():
        while not done.is_set():
            value=subprocess.check_output(['ps','-o','rss=','-p',str(f.process.pid)],text=True).strip()
            if value:samples.append({'at':time.time(),'phase':phase,'rssKiB':int(value)})
            done.wait(.05)
    thread=threading.Thread(target=sample);thread.start()
    try:
        time.sleep(1)
        for i in range(2):
            leases.append(f.api('POST','/v1/leases',{'workspaceId':'work','ttlMs':30000},principal=['a','b'][i]));phase='leases-'+str(i+1);time.sleep(1)
        phase='office-work';r=f.upload();timings=[]
        for _ in range(30):
            start=time.monotonic();f.api('POST','/v1/calls',f.call(r));timings.append(round((time.monotonic()-start)*1000,2))
        phase='released'
        for lease in leases:f.api('POST','/v1/leases/'+lease['leaseRef']+'/release',{},principal=['a','b'][leases.index(lease)])
        time.sleep(1)
        result={'iteration':iteration,'samples':len(samples),'serviceRssMiBByPhase':{p:round(statistics.median(s['rssKiB'] for s in samples if s['phase']==p)/1024,2) for p in sorted(set(s['phase'] for s in samples))},'serviceRssPeakMiB':round(max(s['rssKiB'] for s in samples)/1024,2),'officeTasks':30,'officeCallMsMedian':statistics.median(timings),'officeCallMsMax':max(timings)}
        return result,samples
    finally:done.set();thread.join();f.close()
if __name__=='__main__':
    parser=argparse.ArgumentParser();parser.add_argument('--output', type=pathlib.Path, required=True)
    out=parser.parse_args().output;out.mkdir(parents=True, exist_ok=True)
    results=[]
    for iteration in range(1,4):
        result,samples=measure(iteration);results.append(result);(out/f'shared-native-{iteration}-samples.json').write_text(json.dumps(samples));print(json.dumps(result),flush=True)
    (out/'shared-native-measurement.json').write_text(json.dumps({'schema':'openmuse.shared-resource-measurement/1','environment':'macOS ARM64 native release Rust binary; ps RSS sampled outside service; not Linux cgroup; worker peaks excluded from service RSS','results':results},indent=2))
