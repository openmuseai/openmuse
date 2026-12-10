import pathlib,json,tarfile,subprocess,hashlib,re
base=pathlib.Path('/Users/mac/src/openmuse-io');out=pathlib.Path('.data/web-release-qa/release-assets');e=base/'Muse-CI/docs/releases/draft-review-git-tree/evidence/web-release';sources=json.loads((out/'source-provenance-preview3.json').read_text());repos=[base/'Muse-Client-ReviewDelivery',base/'.review-release-validation/Muse-Plugin-Ecosystem/plugins/markdown',base/'Muse-Repository-Review-Delivery',base/'.review-release-validation/Muse-Plugin-Ecosystem/plugins/genoffice-pptx',base/'.review-release-validation/Muse-Plugin-Ecosystem/plugins/genoffice-pptx/vendor/genoffice',base/'.review-release-validation/Muse-Plugin-Ecosystem/plugins/markdown/vendors/siyuan'];expected={}
for repo,source in zip(repos,sources):
 names=subprocess.check_output(['git','ls-tree','-r','--name-only',source['commit']],cwd=repo,text=True).splitlines()
 for name in names:
  if re.fullmatch(r'(?:LICENSE|LICENCE|COPYING|NOTICE)(?:\..*)?',pathlib.PurePosixPath(name).name,re.I):
   expected[source['folder']+name]=(repo,source['commit'],name)
found=[];entries=0
with tarfile.open(out/'OpenMuse-review-preview3-corresponding-source.tar.gz','r|gz') as t:
 for m in t:
  assert not m.name.startswith('/') and '..' not in pathlib.PurePosixPath(m.name).parts
  assert pathlib.PurePosixPath(m.name).name!='.account'
  if m.name in expected:
   repo,sha,name=expected[m.name];original=subprocess.check_output(['git','show',sha+':'+name],cwd=repo);actual=t.extractfile(m).read();assert actual==original;found.append(m.name)
  entries+=1
assert set(found)==set(expected),'Original license omitted: '+str(set(expected)-set(found))
r={'entries':entries,'originalLicenseAndNoticeFiles':len(found),'allMatchFixedGitSource':True,'privateAccountFiles':False,'unsafePaths':False,'note':'Original license/notice paths were derived from each fixed Git tree; no missing root license was invented or assigned. Review has no root license declaration; its bundled third-party notices are retained. Markdown metadata declares AGPL-3.0-or-later.'};(e/'final-source-archive-check.json').write_text(json.dumps(r,indent=2));print('Verified original source licenses and notices',len(found),'entries',entries)
