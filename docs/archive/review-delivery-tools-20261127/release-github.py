import os,re,json,base64,subprocess,urllib.request
from pathlib import Path
account=Path('/Users/mac/src/openmuse-io/Muse-Client/.account').read_text()
match=re.search(r'openmuse-github-token\s*:\s*["\']?((?:github_pat_|gh[pousr]_)[A-Za-z0-9_]+)',account)
if not match: raise SystemExit('Configured GitHub token not found')
token=match.group(1)
def api(path,data=None,method=None):
 req=urllib.request.Request('https://api.github.com/'+path,data=json.dumps(data).encode() if data is not None else None,method=method,headers={'Authorization':'Bearer '+token,'Accept':'application/vnd.github+json','Content-Type':'application/json','X-GitHub-Api-Version':'2022-11-28'})
 with urllib.request.urlopen(req,timeout=60) as r:
  raw=r.read();return json.loads(raw) if raw else None
def git_env():
 return {**os.environ,'GIT_TERMINAL_PROMPT':'0','GIT_CONFIG_COUNT':'1','GIT_CONFIG_KEY_0':'http.https://github.com/.extraheader','GIT_CONFIG_VALUE_0':'AUTHORIZATION: basic '+base64.b64encode(('x-access-token:'+token).encode()).decode()}
if __name__=='__main__':
 print('GitHub authorization verified:',api('user')['login'])
