import importlib.util,json,pathlib,urllib.request,urllib.parse,hashlib,shutil
sp=importlib.util.spec_from_file_location('rg',str(pathlib.Path(__file__).with_name('release-github.py')));g=importlib.util.module_from_spec(sp);sp.loader.exec_module(g)
evidence=pathlib.Path('/Users/mac/src/openmuse-io/Muse-CI/docs/releases/draft-review-git-tree/evidence/web-release')
r=json.loads((evidence/'github-release-draft.json').read_text());out=pathlib.Path('.data/web-release-qa/release-assets')
shutil.copyfile('docs/release/REVIEW-1.0.3.zh-CN.md',out/'BUILD-GUIDE.zh-CN.md')
shutil.copyfile('/Users/mac/src/openmuse-io/Muse-Repository-Review-Delivery/dist/repository-review-0.2.0.mcpb',out/'repository-review-0.2.0.mcpb')
assets=g.api('repos/openmuseai/openmuse/releases/'+str(r['id']))['assets'];receipts=[]
for p in sorted(out.iterdir()):
 if not p.is_file() or not ('preview3' in p.name or p.name=='repository-review-0.2.0.mcpb'):continue
 sha=hashlib.sha256(p.read_bytes()).hexdigest()
 existing=next((a for a in assets if a['name']==p.name),None)
 if existing:
  if existing.get('digest')!='sha256:'+sha:raise SystemExit('Existing release asset differs: '+p.name)
  item=existing
 else:
  url=r['upload_url'].split('{')[0]+'?name='+urllib.parse.quote(p.name)
  req=urllib.request.Request(url,data=p.read_bytes(),method='POST',headers={'Authorization':'Bearer '+g.token,'Accept':'application/vnd.github+json','Content-Type':'application/octet-stream'})
  with urllib.request.urlopen(req,timeout=1200) as result:item=json.load(result)
  if item.get('digest')!='sha256:'+sha:raise SystemExit('Upload digest mismatch: '+p.name)
 receipts.append({k:item[k] for k in ['id','name','size','digest','browser_download_url']});print('Uploaded and verified:',p.name,item['size'],flush=True)
(evidence/'github-source-assets-final.json').write_text(json.dumps(receipts,indent=2))
