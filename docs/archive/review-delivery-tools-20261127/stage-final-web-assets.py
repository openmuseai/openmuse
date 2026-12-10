import pathlib,json,zipfile,io,hashlib
out=pathlib.Path('.data/web-release-qa/release-assets');e=pathlib.Path('/Users/mac/src/openmuse-io/Muse-CI/docs/releases/draft-review-git-tree/evidence/web-release');f=json.loads((e/'frozen-version-final.json').read_text());rows=[]
for region in ['cn','us']:
 wrapper=e/('github-web-'+region+'-'+f['clientCommit'][:8]+'.zip')
 with zipfile.ZipFile(wrapper) as z:
  byname={pathlib.PurePosixPath(n).name:n for n in z.namelist()};b=z.read(byname['OpenMuse-web.zip']);name='OpenMuse-web-'+region+'.zip';(out/name).write_bytes(b);(out/('web-'+region+'-build-info.txt')).write_bytes(z.read(byname['build-info.txt']));(out/('web-'+region+'-plugin-assets.json')).write_bytes(z.read(byname['plugin-assets.json']))
  with zipfile.ZipFile(io.BytesIO(b)) as current,zipfile.ZipFile(e/('github-web-'+region+'-c3b52909.zip')) as oldwrapper:
   oldname=next(n for n in oldwrapper.namelist() if n.endswith('/OpenMuse-web.zip'))
   with zipfile.ZipFile(io.BytesIO(oldwrapper.read(oldname))) as old:
    equal=current.read('main.dart.js')==old.read('main.dart.js');print('Same validated Web executable',region,equal)
   if region=='cn':current.extractall(pathlib.Path('.data/web-release-qa/cn'))
  rows.append({'region':region,'file':name,'bytes':len(b),'sha256':hashlib.sha256(b).hexdigest(),'sameMainJSAsValidatedCandidate1':equal})
(e/'final-web-byte-comparison.json').write_text(json.dumps(rows,indent=2))
