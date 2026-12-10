import importlib.util,pathlib,json,hashlib,shutil,urllib.request,urllib.parse,datetime,sys,concurrent.futures
s=importlib.util.spec_from_file_location('g',str(pathlib.Path(__file__).with_name('release-github.py')));g=importlib.util.module_from_spec(s);s.loader.exec_module(g)
readyOnly='--ready-only' in sys.argv
e=pathlib.Path('/Users/mac/src/openmuse-io/Muse-CI/docs/releases/draft-review-git-tree/evidence/web-release');f=json.loads((e/'frozen-version-final.json').read_text());sha=f['clientCommit'];out=pathlib.Path('.data/web-release-qa/release-assets');release=g.api('repos/openmuseai/openmuse/releases/461255797');assert release['draft'] and release['tag_name']==f['tag']
def digest(p):
 h=hashlib.sha256()
 with p.open('rb') as stream:
  for b in iter(lambda:stream.read(8*1024*1024),b''):h.update(b)
 return h.hexdigest()
web=json.loads((e/('github-web-artifact-checks-'+sha[:8]+'.json')).read_text());assert len(web)==2 and all(r['sourceCommit']==sha for r in web)
linux=[r for r in json.loads((e/'linux-artifact-checks-final.json').read_text()) if r['sourceCommit']==sha];assert (readyOnly or len(linux)==4) and all(not r['workingTreeDirty'] for r in linux)
mobile=[r for r in json.loads((e/'mobile-artifact-checks-final.json').read_text()) if r['sourceCommit']==sha];assert {r['platform'] for r in mobile}=={'android','ios'}
names=[]
for region in ['cn','us']:
 row=next(r for r in web if r['region']==region);name='OpenMuse-web-'+region+'.zip';assert digest(out/name)==row['sha256'];names.extend([name,'web-'+region+'-build-info.txt','web-'+region+'-plugin-assets.json'])
for row in linux:
 folder=pathlib.Path(row['folder'])
 for item in row['files']:
  name=item['name'] if item['name']!='build-info.json' else 'linux-'+row['architecture']+'-'+row['region']+'-build-info.json';source=folder/item['name'];assert digest(source)==item['sha256'];shutil.copyfile(source,out/name);names.append(name)
for row in mobile:
 folder=pathlib.Path(row['folder'])
 for item in row['files']:
  source=folder/item['name'];assert digest(source)==item['sha256'];shutil.copyfile(source,out/item['name']);names.append(item['name'])
 for name in ['build-info.txt','android-apksigner-report.txt','ios-gate-report.md']:
  if (folder/name).exists():
   dest=row['platform']+'-'+name if name=='build-info.txt' else name;shutil.copyfile(folder/name,out/dest);names.append(dest)
snapshot=json.loads((e/'github-final-ci-snapshot.json').read_text());public={'tag':f['tag'],'clientCommit':sha,'reviewPluginCommit':f['reviewPluginCommit'],'at':datetime.datetime.now(datetime.timezone.utc).isoformat(),'verifiedWeb':web,'verifiedLinux':[{k:v for k,v in r.items() if k!='folder'} for r in linux],'verifiedMobile':[{k:v for k,v in r.items() if k!='folder'} for r in mobile],'checks':[{'name':r['name'],'event':r['event'],'status':r['status'],'conclusion':r['conclusion'],'url':r['html_url']} for r in snapshot['runs']],'browserValidation':{'cnLoginAndPairedDesktopWorkspace':True,'consentExplicitlyAuthorized':True,'dshLoaded':True,'standaloneReviewUIUsesDesktopPluginBytes':True,'webShellDirectReviewMcpAppsEntry':False,'usAuthenticatedPairing':'not run'},'runnerTests':json.loads((e/'final-runner-test-counts.json').read_text()),'sourceArchiveCheck':json.loads((e/'final-source-archive-check.json').read_text()),'limits':['Desktop Word/PDF/Spreadsheet engine sources deferred by user; Host-dependent checks remain failed.','Standalone Review UI and paired Web workspace are separate validations; generic Web MCP Apps entry is not delivered.','Android is internally signed; iOS is unsigned. No store release, production Web deployment, independent human approval or MR merge.','Previous physical Android acceptance belongs to the recorded acceptance APK, not to the final CI APK.']}
if not readyOnly:(out/'VERIFICATION-preview3.json').write_text(json.dumps(public,indent=2));names.append('VERIFICATION-preview3.json')
names.extend(['OpenMuse-review-preview3-corresponding-source.tar.gz','source-provenance-preview3.json','BUILD-GUIDE-preview3.zh-CN.md','repository-review-0.2.0.mcpb']);names=sorted(set(names));
if not readyOnly:(out/'SHA256SUMS.txt').write_text(''.join(digest(out/name)+'  '+name+'\n' for name in names));names.append('SHA256SUMS.txt')
assets=release['assets'];receipts=[]
def upload(name):
 p=out/name;sha256=digest(p);existing=next((a for a in assets if a['name']==name),None)
 if existing:
  assert existing.get('digest')=='sha256:'+sha256,'Existing release asset differs: '+name;item=existing
 else:
  url=release['upload_url'].split('{')[0]+'?name='+urllib.parse.quote(name)
  with p.open('rb') as body:
   req=urllib.request.Request(url,data=body,method='POST',headers={'Authorization':'Bearer '+g.token,'Accept':'application/vnd.github+json','Content-Type':'application/octet-stream','Content-Length':str(p.stat().st_size)})
   with urllib.request.urlopen(req,timeout=1800) as response:item=json.load(response)
  assert item.get('digest')=='sha256:'+sha256,'Upload digest mismatch: '+name
 print('Verified release asset',name,p.stat().st_size,flush=True)
 return {k:item[k] for k in ['id','name','size','digest','browser_download_url']}
with concurrent.futures.ThreadPoolExecutor(max_workers=3) as pool:
 for receipt in pool.map(upload,names):
  receipts.append(receipt);(e/('github-partial-assets.json' if readyOnly else 'github-final-assets.json')).write_text(json.dumps(receipts,indent=2))
print('Draft assets ready',len(receipts))
