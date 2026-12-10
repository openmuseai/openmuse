import importlib.util,pathlib,urllib.request,urllib.error,time,hashlib,json,zipfile,io,sys
s=importlib.util.spec_from_file_location('rg',str(pathlib.Path(__file__).with_name('release-github.py')));g=importlib.util.module_from_spec(s);s.loader.exec_module(g)
e=pathlib.Path('/Users/mac/src/openmuse-io/Muse-CI/docs/releases/draft-review-git-tree/evidence/web-release')
rid=sys.argv[1];sha=sys.argv[2];artifacts=g.api('repos/openmuseai/openmuse/actions/runs/'+rid+'/artifacts')['artifacts']
class NoRedirect(urllib.request.HTTPRedirectHandler):
 def redirect_request(self,*args):return None
receipts=[]
for region in ['cn','us']:
 meta=next(a for a in artifacts if a['name']=='OpenMuse-web-'+region+'-'+sha)
 p=e/('github-web-'+region+'-'+sha[:8]+'.zip')
 if p.exists():b=p.read_bytes()
 else:
  req=urllib.request.Request(meta['archive_download_url']+'?x='+str(time.time_ns()),headers={'Authorization':'Bearer '+g.token})
  try:r=urllib.request.build_opener(NoRedirect).open(req);b=r.read()
  except urllib.error.HTTPError as ex:
   if ex.code!=302:raise
   b=urllib.request.urlopen(ex.headers['Location'],timeout=180).read()
  p.write_bytes(b)
 if meta.get('digest'):assert 'sha256:'+hashlib.sha256(b).hexdigest()==meta['digest']
 with zipfile.ZipFile(io.BytesIO(b)) as z:
  byname={pathlib.PurePosixPath(n).name:n for n in z.namelist()}
  archive=z.read(byname['OpenMuse-web.zip']);info=z.read(byname['build-info.txt']).decode();sums=z.read(byname['SHA256SUMS.txt']).decode()
  digest=hashlib.sha256(archive).hexdigest();assert digest in sums and digest in info
  assert 'commit: '+sha in info and 'dataRegion: '+region in info
  with zipfile.ZipFile(io.BytesIO(archive)) as w:
   assert w.testzip() is None
   base='/' if region=='cn' else '/app/'
   assert '<base href="'+base+'">' in w.read('index.html').decode()
   assert any(pathlib.PurePosixPath(n).name in {'NOTICES','NOTICES.Z'} for n in w.namelist())
   for module in ['muse_smart_document_bg.wasm','muse_appflowy_realtime_bg.wasm','muse_dataset_core_bg.wasm']:
    names=[n for n in w.namelist() if n.endswith(module)];assert len(names)==1
    assert w.read(names[0])[:8]==b'\0asm\x01\0\0\0'
  (e/('github-web-'+region+'-build-info-'+sha[:8]+'.txt')).write_text(info)
  receipts.append({'region':region,'artifactId':meta['id'],'workflowRun':int(rid),'sourceCommit':sha,'bytes':len(archive),'sha256':digest,'crcVerified':True,'basePathVerified':True,'wasmModules':3,'noticesPresent':True})
 print('Verified hosted Web package',region,digest,flush=True)
(e/('github-web-artifact-checks-'+sha[:8]+'.json')).write_text(json.dumps(receipts,indent=2))
