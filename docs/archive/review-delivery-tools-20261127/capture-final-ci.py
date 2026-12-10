import importlib.util,pathlib,json,concurrent.futures,datetime
s=importlib.util.spec_from_file_location('g',str(pathlib.Path(__file__).with_name('release-github.py')));g=importlib.util.module_from_spec(s);s.loader.exec_module(g)
e=pathlib.Path('/Users/mac/src/openmuse-io/Muse-CI/docs/releases/draft-review-git-tree/evidence/web-release');f=json.loads((e/'frozen-version-final.json').read_text());allruns=g.api('repos/openmuseai/openmuse/actions/runs?head_sha='+f['clientCommit']+'&per_page=50')['workflow_runs']
runs=[r for r in allruns if r['event']=='pull_request' or (r['head_branch']==f['tag'] and r['name'] in ['Web build','Linux build','Android build','iOS build','macOS build','Windows build'] and r['conclusion']!='cancelled')]
def collect(r):
 d={k:r[k] for k in ['id','name','event','head_branch','head_sha','status','conclusion','html_url']};d['jobs']=[{k:j[k] for k in ['id','name','status','conclusion','html_url','steps']} for j in g.api(f"repos/openmuseai/openmuse/actions/runs/{r['id']}/jobs")['jobs']];return d
with concurrent.futures.ThreadPoolExecutor(max_workers=6) as pool:rows=list(pool.map(collect,runs))
report={'at':datetime.datetime.now(datetime.timezone.utc).isoformat(),'tag':f['tag'],'sourceCommit':f['clientCommit'],'runs':rows};(e/'github-final-ci-snapshot.json').write_text(json.dumps(report,indent=2))
for r in rows:
 print(r['id'],r['name'],r['event'],r['status'],r['conclusion'])
 for j in r['jobs']:
  print(' ',j['id'],j['name'],j['conclusion'],[s['name'] for s in j['steps'] if s['status']=='in_progress'])
