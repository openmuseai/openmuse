import urllib.request,json,pathlib,hashlib,datetime
base='https://api.github.com/repos/openmuseai/openmuse/releases/tags/v1.0.3-review.3';request=urllib.request.Request(base,headers={'Accept':'application/vnd.github+json','User-Agent':'OpenMuse-release-verification'})
with urllib.request.urlopen(request,timeout=60) as response:r=json.load(response)
assert not r['draft'] and r['prerelease'] and len(r['assets'])==30
assets={a['name']:a for a in r['assets']};out=pathlib.Path('.data/web-release-qa/release-assets');expected=(out/'SHA256SUMS.txt').read_bytes()
with urllib.request.urlopen(assets['SHA256SUMS.txt']['browser_download_url'],timeout=90) as response:actual=response.read()
assert actual==expected and 'sha256:'+hashlib.sha256(actual).hexdigest()==assets['SHA256SUMS.txt']['digest']
for line in actual.decode().splitlines():
 sha,name=line.split(maxsplit=1);assert assets[name]['digest']=='sha256:'+sha
report={'at':datetime.datetime.now(datetime.timezone.utc).isoformat(),'url':r['html_url'],'tag':r['tag_name'],'publishedAt':r['published_at'],'anonymousReleaseAPIReadable':True,'anonymousChecksumDownloadVerified':True,'assetsVerifiedAgainstPublishedChecksums':len(assets)-1,'assetCount':len(assets),'prerelease':r['prerelease']}
e=pathlib.Path('/Users/mac/src/openmuse-io/Muse-CI/docs/releases/draft-review-git-tree/evidence/web-release');(e/'public-release-verification.json').write_text(json.dumps(report,indent=2));(e/'github-release-published.json').write_text(json.dumps(r,indent=2));(e/'github-release-draft.json').write_text(json.dumps(r,indent=2));print(report)
