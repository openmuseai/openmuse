import importlib.util,pathlib,urllib.request,urllib.error,time,hashlib,json,concurrent.futures,subprocess,os,threading
s=importlib.util.spec_from_file_location('g',str(pathlib.Path(__file__).with_name('release-github.py')));g=importlib.util.module_from_spec(s);s.loader.exec_module(g)
e=pathlib.Path('/Users/mac/src/openmuse-io/Muse-CI/docs/releases/draft-review-git-tree/evidence/web-release');f=json.loads((e/'frozen-version-final.json').read_text());snap=json.loads((e/'github-final-ci-snapshot.json').read_text());stage=pathlib.Path('.data/web-release-qa/ranges');stage.mkdir(exist_ok=True)
class N(urllib.request.HTTPRedirectHandler):
 def redirect_request(self,*args):return None
def sha(p):
 h=hashlib.sha256()
 with p.open('rb') as stream:
  for b in iter(lambda:stream.read(8*1024*1024),b''):h.update(b)
 return h.hexdigest()
metas=[]
for name in ['Android build','iOS build','Linux build']:
 run=next(r for r in snap['runs'] if r['name']==name and r['head_branch']==f['tag']);assert run['conclusion']=='success'
 for meta in g.api(f"repos/openmuseai/openmuse/actions/runs/{run['id']}/artifacts")['artifacts']:
  if meta['name'].startswith(('OpenMuse-android-','OpenMuse-ios-','OpenMuse-linux-')) and meta['name'].endswith(f['clientCommit']):metas.append(meta)
assert len(metas)==6
jobs=[];urls={};sizes={};parts={};totals={};lock=threading.Lock()
for meta in metas:
 dest=e/('github-'+meta['name']+'.zip')
 if dest.exists() and 'sha256:'+sha(dest)==meta['digest']:print('Already verified wrapper',meta['name'],flush=True);continue
 req=urllib.request.Request(meta['archive_download_url']+'?x='+str(time.time_ns()),headers={'Authorization':'Bearer '+g.token})
 try:r=urllib.request.build_opener(N).open(req,timeout=30);raise RuntimeError('Expected signed redirect')
 except urllib.error.HTTPError as ex:
  if ex.code!=302:raise
  url=ex.headers['Location']
 with urllib.request.urlopen(urllib.request.Request(url,method='HEAD'),timeout=30) as r:size=int(r.headers['Content-Length'])
 urls[meta['id']]=url;sizes[meta['id']]=size;totals[meta['id']]=0;parts[meta['id']]=[]
 for offset in range(0,size,4*1024*1024):
  end=min(size-1,offset+4*1024*1024-1);part=stage/(str(meta['id'])+'-'+str(offset)+'.part');parts[meta['id']].append(part);jobs.append((meta,offset,end,part))
 print('Range queue',meta['name'],size,'bytes',flush=True)
def download(job):
 meta,start,end,p=job;length=end-start+1
 if not p.exists() or p.stat().st_size!=length:
  temp=p.with_suffix('.partial')
  if temp.exists() and temp.stat().st_size>length:temp.unlink()
  for attempt in range(12):
   have=temp.stat().st_size if temp.exists() else 0
   if have==length:temp.replace(p);break
   rest=temp.with_suffix('.rest');cfg='url = '+json.dumps(urls[meta['id']])+'\nrange = '+json.dumps(str(start+have)+'-'+str(end))+'\noutput = '+json.dumps(str(rest.resolve()))+'\nsilent\nshow-error\nconnect-timeout = 20\nmax-time = 90\nwrite-out = "%{http_code}"\n'
   result=subprocess.run(['curl','--config','-'],input=cfg,text=True,capture_output=True)
   if result.stdout=='206' and rest.exists() and rest.stat().st_size<=length-have:
    with temp.open('ab') as target,rest.open('rb') as source:target.write(source.read())
   if rest.exists():rest.unlink()
   if temp.exists() and temp.stat().st_size==length:temp.replace(p);break
   if attempt==11:raise RuntimeError('Range download failed: '+meta['name']+' offset '+str(start)+' status '+result.stdout)
 with lock:
  totals[meta['id']]+=length
  if totals[meta['id']]//(64*1024*1024)!=(totals[meta['id']]-length)//(64*1024*1024):print('Downloaded',meta['name'],round(totals[meta['id']]/1048576),'MiB',flush=True)
# Round-robin artifact chunks so mobile verification can start promptly.
jobs.sort(key=lambda x:(x[1],x[0]['name']))
with concurrent.futures.ThreadPoolExecutor(max_workers=128) as pool:
 for _ in pool.map(download,jobs):pass
for meta in metas:
 if meta['id'] not in parts:continue
 dest=e/('github-'+meta['name']+'.zip');temp=dest.with_suffix('.zip.complete')
 with temp.open('wb') as out:
  for p in parts[meta['id']]:
   with p.open('rb') as stream:
    for b in iter(lambda:stream.read(8*1024*1024),b''):out.write(b)
 assert temp.stat().st_size==sizes[meta['id']] and 'sha256:'+sha(temp)==meta['digest'],'Wrapper digest mismatch'
 temp.replace(dest)
 for p in parts[meta['id']]:p.unlink()
 print('Complete official wrapper digest verified',meta['name'],flush=True)
