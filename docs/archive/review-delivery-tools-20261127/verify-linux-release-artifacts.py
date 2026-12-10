import importlib.util,pathlib,urllib.request,urllib.error,time,hashlib,json,zipfile,tarfile,subprocess,io,struct
sp=importlib.util.spec_from_file_location('rg',str(pathlib.Path(__file__).with_name('release-github.py')));g=importlib.util.module_from_spec(sp);sp.loader.exec_module(g)
e=pathlib.Path('/Users/mac/src/openmuse-io/Muse-CI/docs/releases/draft-review-git-tree/evidence/web-release');f=json.loads((e/'frozen-version-final.json').read_text());stage=pathlib.Path('.data/web-release-qa/native-artifacts');stage.mkdir(exist_ok=True)
class NoRedirect(urllib.request.HTTPRedirectHandler):
 def redirect_request(self,*args):return None
def sha(p):
 h=hashlib.sha256()
 with p.open('rb') as q:
  for b in iter(lambda:q.read(8*1024*1024),b''):h.update(b)
 return h.hexdigest()
reportFile=e/'linux-artifact-checks-final.json';receipts=json.loads(reportFile.read_text()) if reportFile.exists() else []
runs=g.api('repos/openmuseai/openmuse/actions/runs?head_sha='+f['clientCommit']+'&per_page=40')['workflow_runs']
run=next(r for r in runs if r['name']=='Linux build' and r['head_branch']==f['tag'])
runId=run['id']
for meta in g.api(f'repos/openmuseai/openmuse/actions/runs/{runId}/artifacts')['artifacts']:
 if not meta['name'].startswith('OpenMuse-linux-') or not meta['name'].endswith(f['clientCommit']):continue
 if any(r['artifactId']==meta['id'] for r in receipts):continue
 dest=e/('github-'+meta['name']+'.zip')
 if not dest.exists():
  req=urllib.request.Request(meta['archive_download_url']+'?x='+str(time.time_ns()),headers={'Authorization':'Bearer '+g.token})
  try:r=urllib.request.build_opener(NoRedirect).open(req)
  except urllib.error.HTTPError as ex:
   if ex.code!=302:raise
   r=urllib.request.urlopen(ex.headers['Location'],timeout=300)
  with r,dest.open('wb') as out:
   while True:
    chunk=r.read(8*1024*1024)
    if not chunk:break
    out.write(chunk)
 if meta.get('digest'):assert 'sha256:'+sha(dest)==meta['digest']
 folder=stage/meta['name'];folder.mkdir(exist_ok=True)
 with zipfile.ZipFile(dest) as z:
  assert z.testzip() is None
  for name in z.namelist():
   parts=pathlib.PurePosixPath(name);assert not parts.is_absolute() and '..' not in parts.parts
   if name.endswith('/'):continue
   target=folder/parts.name
   with z.open(name) as src,target.open('wb') as out:
    while True:
     b=src.read(8*1024*1024)
     if not b:break
     out.write(b)
 info=json.loads((folder/'build-info.json').read_text());assert info['commit']==f['clientCommit'] and info['profile']=='release'
 sums=(folder/'SHA256SUMS').read_text().splitlines();files=[]
 for line in sums:
  digest,name=line.split(maxsplit=1);name=name.lstrip('*');p=folder/name;assert p.is_file() and sha(p)==digest;files.append({'name':name,'bytes':p.stat().st_size,'sha256':digest})
 archive=next(folder.glob('*.tar.gz'));expected=183 if info['architecture']=='arm64' else 62;targets={'OpenMuse/openmuse_linux','OpenMuse/openmuse/dsh/node/bin/node','OpenMuse/data/flutter_assets/packages/openmuse_helix_plugin/assets/engines/helix/hx'};found=[]
 with tarfile.open(archive,'r|gz') as t:
  for m in t:
   if m.name in targets:
    header=t.extractfile(m).read(64);assert header[:4]==b'\x7fELF' and header[4]==2 and struct.unpack('<H',header[18:20])[0]==expected;found.append(m.name)
 assert set(found)==targets
 deb=next(folder.glob('*.deb'))
 with deb.open('rb') as q:
  assert q.read(8)==b'!<arch>\n';control=None
  while True:
   h=q.read(60)
   if not h:break
   name=h[:16].decode().strip().rstrip('/');size=int(h[48:58]);data=q.read(size) if name.startswith('control.tar.') else None
   if data is None:q.seek(size,1)
   if size%2:q.seek(1,1)
   if data is not None:control=subprocess.check_output(['tar','-xOf','-','./control'],input=data).decode();break
 assert control and 'Architecture: '+info['architecture'] in control
 receipts.append({'artifactId':meta['id'],'workflowRun':runId,'sourceCommit':info['commit'],'architecture':info['architecture'],'region':info['region'],'version':info['version'],'workingTreeDirty':info['workingTreeDirty'],'files':files,'elfExecutablesVerified':3,'debControlVerified':True,'builderVerifiedDynamicDependencies':True,'folder':str(folder.resolve())});reportFile.write_text(json.dumps(receipts,indent=2));print('Verified Linux package',info['architecture'],info['region'],len(files),flush=True)
