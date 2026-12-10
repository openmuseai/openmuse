import pathlib,subprocess,tarfile,io,json,hashlib,re,shutil
root=pathlib.Path('/Users/mac/src/openmuse-io');out=pathlib.Path('.data/web-release-qa/release-assets');e=root/'Muse-CI/docs/releases/draft-review-git-tree/evidence/web-release';f=json.loads((e/'frozen-version-final.json').read_text())
items=[(root/'Muse-Client-ReviewDelivery',f['clientCommit'],'Muse-Client/'),(root/'.review-release-validation/Muse-Plugin-Ecosystem/plugins/markdown','e584cd73e83439cafffd38d1e077c949dd5f4f4d','Muse-Plugin-Ecosystem/plugins/markdown/'),(root/'Muse-Repository-Review-Delivery',f['reviewPluginCommit'],'Muse-Repository-Review/'),(root/'.review-release-validation/Muse-Plugin-Ecosystem/plugins/genoffice-pptx','5df9dc172131e053f2910c8de57f381d6fab52b6','Muse-Plugin-Ecosystem/plugins/genoffice-pptx/'),(root/'.review-release-validation/Muse-Plugin-Ecosystem/plugins/genoffice-pptx/vendor/genoffice','1e643ac74416dbff8a3e75e283bd88b0c1cba5f9','Muse-Plugin-Ecosystem/plugins/genoffice-pptx/vendor/genoffice/'),(root/'.review-release-validation/Muse-Plugin-Ecosystem/plugins/markdown/vendors/siyuan','d3af9d5782082b379d45a69eedf4ebcfe8ba6889','Muse-Plugin-Ecosystem/plugins/markdown/vendors/siyuan/')]
fixturePath='Muse-Plugin-Ecosystem/plugins/genoffice-pptx/vendor/genoffice/packages/agent-core/tests/sanitize-payload.test.ts'
fixtureSha='70badecdd732789c1106e79c67705c78c249b8eb2aeb28f1270e87e0d2ce656e'
report=[];p=out/'OpenMuse-review-preview3-corresponding-source.tar.gz'
with tarfile.open(p,'w:gz',compresslevel=6) as target:
 for repo,sha,prefix in items:
  proc=subprocess.Popen(['git','archive','--format=tar','--prefix='+prefix,sha],cwd=repo,stdout=subprocess.PIPE);count=0
  with tarfile.open(fileobj=proc.stdout,mode='r|') as src:
   for member in src:
    if member.name.startswith('/') or '..' in pathlib.PurePosixPath(member.name).parts:raise SystemExit('Unsafe source archive path')
    source=src.extractfile(member) if member.isfile() else None;data=source.read() if source else None
    if data and re.search(rb'(?:github_pat_|gh[pousr]_)[A-Za-z0-9_]{30,}',data):
     if member.name!=fixturePath or hashlib.sha256(data).hexdigest()!=fixtureSha:raise SystemExit('Potential credential in tracked source: '+member.name)
    target.addfile(member,io.BytesIO(data) if data is not None else None);count+=1
  if proc.wait()!=0:raise SystemExit('Git archive failed')
  report.append({'folder':prefix,'commit':sha,'entries':count});print('Archived fixed source:',prefix,count,flush=True)
 identity=json.dumps({'tag':f['tag'],'sources':report,'syntheticCredentialFixture':{'file':fixturePath,'sha256':fixtureSha,'reason':'Unchanged public upstream sanitizer unit-test input, explicitly reviewed as synthetic.'},'scope':'Preferred source and original licenses for the shipped Client, Markdown/WASM/runtime, Review plugin and bundled Slides runtime. Registry dependencies retain their original lockfiles and notices.'},indent=2).encode();m=tarfile.TarInfo('SOURCE-IDENTITY.json');m.size=len(identity);target.addfile(m,io.BytesIO(identity))
print('Final source archive',p.stat().st_size,hashlib.sha256(p.read_bytes()).hexdigest(),flush=True)
(out/'source-provenance-preview3.json').write_text(json.dumps(report,indent=2));shutil.copyfile('docs/release/REVIEW-1.0.3.zh-CN.md',out/'BUILD-GUIDE-preview3.zh-CN.md')
