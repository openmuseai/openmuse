import importlib.util,pathlib,json,hashlib,subprocess
s=importlib.util.spec_from_file_location('g',str(pathlib.Path(__file__).with_name('release-github.py')));g=importlib.util.module_from_spec(s);s.loader.exec_module(g)
e=pathlib.Path('/Users/mac/src/openmuse-io/Muse-CI/docs/releases/draft-review-git-tree/evidence/web-release');stage=pathlib.Path('.data/web-release-qa/ranges');f=json.loads((e/'frozen-version-final.json').read_text());sizes={'android':83258395,'ios':83244189}
for platform,rid in [('android',46107787204),('ios',46107787279)]:
 meta=next(a for a in g.api(f'repos/openmuseai/openmuse/actions/runs/{rid}/artifacts')['artifacts'] if a['name']==f"OpenMuse-{platform}-{f['clientCommit']}");parts=[stage/(str(meta['id'])+'-'+str(start)+'.part') for start in range(0,sizes[platform],4*1024*1024)]
 if not all(p.exists() and p.stat().st_size==min(4*1024*1024,sizes[platform]-i*4*1024*1024) for i,p in enumerate(parts)):print('Mobile wrapper awaiting chunks',platform,sum(not p.exists() for p in parts),flush=True);continue
 dest=e/('github-'+meta['name']+'.zip');temp=dest.with_suffix('.zip.early.complete');h=hashlib.sha256()
 with temp.open('wb') as out:
  for p in parts:
   b=p.read_bytes();out.write(b);h.update(b)
 assert 'sha256:'+h.hexdigest()==meta['digest'];temp.replace(dest);print('Early complete mobile wrapper verified',platform,flush=True)
 subprocess.run(['python3','.data/verify-mobile-release-artifacts.py',platform],check=True)
